# Doze and RTC alarm wake on the mainline image (#256, backlog 263)

Desk study of the Android 17 source (`~/android/doha-24.0`) and the v7.4
kernel DT plus our patches. Nothing here was run on the phone. The script
that turns it into a check is `mainline/android/doze-check.sh`.

## `dumpsys deviceidle` steps without a SIM or accounts

All are `DeviceIdleController.onShellCommand`; they need only the shell's
DEVICE_POWER permission. None looks at telephony, accounts or the network.

| command | works without SIM/account | note |
|---|---|---|
| `force-idle` (deep) | yes | fails with "not enabled" if `mDeepEnabled` is off; steps INACTIVE, IDLE_PENDING, SENSING, LOCATING, IDLE itself and undoes it (`exitForceIdleLocked`) if it gets stuck. `mForceIdle` makes the charging and screen-on checks irrelevant |
| `force-idle light` | yes | light state only |
| `step [deep or light]` | yes | one state forward; `get deep` shows the state |
| `force-inactive` | yes | only INACTIVE, no stepping |
| `unforce` | yes | leaves force mode, back to ACTIVE |
| `get deep, light, force, screen, charging, network` | yes | read-only |

No sensor, location or SIM is needed: with no motion sensor or fused
location provider the SENSING/LOCATING steps just pass.
Gotcha: `isUpcomingAlarmClock()` (a wake-from-idle alarm closer than
`min_time_to_alarm`, 30 min) makes `becomeInactiveIfAppropriateLocked`
refuse to go idle. So **force-idle first, the alarm second**. Once IDLE, alarm
clocks and allow-while-idle alarms are still delivered.

## `cmd alarm` and a shell-reachable alarm

`AlarmManagerService.ShellCmd` has `set-time`, `set-timezone` and
`get-config-version` only. There is no way to schedule an alarm from the
shell and `am broadcast` cannot carry a PendingIntent. DeskClock is on the
image (device.mk) and handles `android.intent.action.SET_ALARM` (hour and
minutes, `SKIP_UI` makes a delete-after-use alarm): AlarmStateManager sets
`setAlarmClock` and `setExactAndAllowWhileIdle(RTC_WAKEUP)`. Whole minutes
only (SET_TIMER would give seconds, but it uses ELAPSED_REALTIME_WAKEUP, i.e.
`CLOCK_BOOTTIME_ALARM`; same kernel path below). Dismiss with
`DISMISS_ALARM` + label.

## Alarm to kernel to IRQ

1. AlarmManagerService (JNI, `com_android_server_alarm_AlarmManagerService.cpp`)
   arms a `timerfd` on `CLOCK_REALTIME_ALARM` (RTC_WAKEUP) or
   `CLOCK_BOOTTIME_ALARM`.
2. `kernel/time/alarmtimer.c`: the alarm timer runs on hrtimers while the
   phone is awake. At suspend entry `alarmtimer_suspend` takes the earliest
   alarm and arms `rtctimer` in the RTC's `timerqueue` (`rtc_timer_start`);
   resume cancels it. An alarm closer than 2 s aborts the suspend instead.
3. `drivers/rtc/interface.c`: `rtc_timer_enqueue` programs the hardware
   alarm only if the new entry is the earliest; `rtc_timer_do_work` programs the
   next one after an expiry.
4. `rtc-pm8xxx.c` (`qcom,pm8941-rtc`, `pm6125_rtc: rtc@6000`, IRQ
   `<0x0 0x61 0x1 EDGE_RISING>`): `devm_request_any_context_irq(...,
   "pm8xxx_rtc_alarm")`, `devm_pm_set_wake_irq`, `devm_device_init_wakeup`.
   **/proc/interrupts counts it on the line named `pm8xxx_rtc_alarm`**
   (parent `spmi-pmic-arb`), summed over the CPU columns.

**Interaction with the bring-up timer** (`androidboot.doha.timeout`,
`doha_timeout.sh`): the PM6125 RTC has one hardware alarm, but the rtc core
queues the wakealarm (`aie_timer`) and alarmtimer's `rtctimer` together and
programs the earliest. An Android alarm therefore does not displace the
timer's alarm, nor the other way round; the later one is re-armed after the
earlier fires. A deadline *earlier* than the Android alarm wins and reboots the
phone, so a test must leave the deadline later. Any RTC IRQ also ends the timer
script's `dd /dev/rtc0` read; it re-reads the time left and re-arms. The check
never writes `wakealarm` or opens `/dev/rtc0`.

## Power key

`pm6125_pon: pon@800` (`qcom,pm8998-pon`) with child `pon_pwrkey`
(`qcom,pm8941-pwrkey`, `interrupts <0x0 0x8 0x0 EDGE_BOTH>`, `KEY_POWER`),
enabled by patch 0002 (`&pon_pwrkey { status = "okay"; }`). The driver
`pm8941-pwrkey.c` has `wakeup_source_default = true` for the pwrkey data, so
no `wakeup-source` property is needed: `device_init_wakeup` is on and
`enable_irq_wake` is called at suspend. IRQ line name in /proc/interrupts:
`pm8941_pwrkey` (press and release both interrupt). The resin node
(volume down, `pm8941_resin`) has `wakeup_source_default = false`: it
does **not** wake the phone from s2idle.

## dmesg cannot time the wake

printk timestamps use `sched_clock`, which the kernel freezes during suspend
(`sched_clock_suspend`), so `PM: suspend exit` has no wall-clock time. The
script times the wake from `logcat -v epoch` (first DeskClock
AlarmService start at or after the alarm time, never before it; a generic
wake does not count) and uses the RTC IRQ count as the hard evidence.

## USB

With the cable in the USB host keeps dwc3-link held and the phone does not
reach s2idle (sleep-check.sh, #195), so the RTC IRQ cannot grow and the
check FAILs with that hint. The real run is adb over Wi-Fi, cable out:
`DZ_TCP=<ip>:5555 mainline/android/doze-check.sh run <name>`. The script
takes no wake lock and disconnects adb while it waits.

Number rules (PRs 850, 860, #256; the phone's shell is 32-bit): `DZ_LEAD`,
`DZ_GRACE`, `DZ_UNPLUG` and `DZ_CI_WAIT` are whole seconds, 1..99999, no
leading zero (0 is refused too); otherwise `refusing: <name> is not a whole
number of seconds (1..99999, no leading zero)`, exit 2, before force-idle or
the alarm. An `androidboot.doha.timeout` outside init's rule (60..99999999,
no leading zero) also refuses with exit 2 before anything is set.

## The silent-alarm guard

The owner forbids loud sounds from the phone, so the check must not be able
to ring. It does not touch the alarm volume: the alarm stream range on the
p1223b image is 1..7, so 0 was never possible (#256 comment 14078), and the
script no longer calls `media_session`, `cmd audio` or any stream command
(the selftest asserts it). Instead the alarm is silent by construction:

- `SET_ALARM` carries `RINGTONE=silent` (DeskClock's `HandleApiCalls`
  turns that into `Alarm.NO_RINGTONE_URI`, an empty URI) and
  `VIBRATE=false`. `AlarmKlaxon.start()` then starts neither a ringtone
  player nor the vibrator.
- Readback, as proof before the screen goes off: the script runs
  `content query --uri content://com.android.deskclock/instances
  --projection label:ringtone:vibrate` (root) and `grep`s the row labelled
  `doze-check`. Only `ringtone=, vibrate=0` (empty ringtone, no vibration)
  passes.
- It **refuses** (exit 2, before the screen-off and the wait) when the row
  shows a ringtone URI, `vibrate=1`, no `doze-check` row, or the query
  returns nothing or fails: no proof, no alarm. Before returning it
  dismisses the alarm (`DISMISS_ALARM` by label) and runs `deviceidle
  unforce`, via the EXIT trap. The refusal text is `refusing: the DeskClock
  alarm is not shown as silent (empty ringtone, vibrate=0), see
  instances.txt; dismissing it`. The selftest covers loud, vibrate and
  unreadable.

## Expected output of `doze-check.sh run <name>` on p1223d

`DZ_TCP=<ip>:5555 mainline/android/doze-check.sh run <name>` (cable out for
the wait). Every line below goes to stdout and to
`~/doha/mainline/logs/<name>/doze.txt`. The serial and `adb root` guards
print nothing when they pass. A failed `adb root` prints
`adb root refused: a test build is needed` to stderr and exits 2. The
bring-up timer refusal is printed to stdout and to `doze.txt` like the other
lines below, and exits 2. Values marked (varies) change every run; the rest is
fixed text.

1. Bring-up timer check, one of:
   - `bring-up timer: deadline in about <N> s, later than the alarm (+<M> s): ok; it is not touched` (N varies; M is 60..119 depending on the second the run starts)
   - `no androidboot.doha.timeout on the command line: no bring-up timer`
   - otherwise `refusing: the bring-up timer reboots the phone in about <N> s ...` (stdout and `doze.txt`) and exit 2 (needs N of at least 2*60+120+20 = 260 s with the defaults).
2. `RTC IRQ (pm8xxx_rtc_alarm) count before: <n0>` (n0 varies: the sum over the CPU columns of the `pm8xxx_rtc_alarm` line).
3. `force-idle: Now forced in to deep idle mode` (fixed). If deep Doze is not reached, `FAIL doze wake: could not enter deep Doze (deviceidle get deep is not IDLE)`, exit 1.
4. (no output) DeskClock `SET_ALARM`, 2 s settle, `dumpsys alarm` must show a new `com.android.deskclock` entry, else `FAIL doze wake: DeskClock registered no alarm ...`, exit 1.
5. `DeskClock alarm instance: silent (empty ringtone, vibrate=0), alarm stream not touched` (fixed). The guard above, or the refusal.
6. `alarm set for HH:MM (epoch <T>, uptime <U> s), waiting <W> s` (all varies: HH:MM is the first whole minute at least 60 s ahead, T its epoch, U the phone uptime at T, W = T - now + 20, e.g. `alarm set for 23:08 (epoch 1700000100, uptime 1060 s), waiting 80 s` in the selftest).
7. With `DZ_TCP` only: `>>> OWNER: unplug the USB cable now (adb disconnects in 20 s; the phone can only sleep without the cable).` Pull the cable within those 20 s. The script then disconnects adb and waits; it reconnects (up to 6 tries, 5 s apart) after the alarm time.
8. `RTC IRQ count after: <n1>` (varies; n1 must be greater than n0).
9. The verdict, printed as a `PASS`/`FAIL` line. The same line is appended to `doze.txt` as its last line:
   - `PASS doze wake: RTC IRQ <n0> -> <n1>, wake event <d> s after the alarm time (limit 5 s)` (n0, n1, d vary; d from -5.0 to 5.0: the wake event may be up to 5 s before the alarm time). Exit 0.
   - `FAIL doze wake: no pm8xxx_rtc_alarm line in /proc/interrupts (before '<a>', after '<b>')`, exit 1.
   - `FAIL doze wake: RTC IRQ count did not grow (<n0> -> <n1>): the phone never suspended (USB holds it awake: use DZ_TCP over Wi-Fi) or the alarm never reached the RTC`, exit 1.
   - `FAIL doze wake: RTC IRQ count grew (...) but no wake event matching '...' at/after alarm time - 5 s in logcat`, exit 1.
   - `FAIL doze wake: late wake: event <d> s after the alarm time (limit 5 s), RTC IRQ <n0> -> <n1>`, exit 1.
   - `FAIL doze wake: adb gone after the alarm time (phone off, rebooted by the bring-up timer, or Wi-Fi lost)`, exit 1.

A `WARN: the doze-check DeskClock alarm is still registered (...)` on stderr
after the run means the dismiss failed: remove the alarm by hand. Raw files
next to `doze.txt`: `am-start.txt`, `alarm-before.txt`, `instances.txt`,
`logcat-tail.txt`, `dmesg-pm.txt`, `alarm-after.txt`. The selftest
(`doze-check.sh selftest`) runs the same flow against a fake adb and ends
with `doze-check.sh selftest: <n> passed, 0 failed`.

## Power-key wake from s2idle: script drafted, not run

`doze-check.sh` only wakes the phone with the RTC alarm. The power-key wake
(`pm8941_pwrkey` IRQ, see Power key above) has `mainline/android/pwrkey-wake-check.sh`
(`run <runname>` / `selftest`, backlog 716), drafted at the desk and **not run
on the phone**. It reads the `pm8941_pwrkey` count and the pwrkey line of
`wakeup_sources`, arms one clamped safety RTC alarm (read back; re-arms the
bring-up timer's deadline on exit, never opens `/dev/rtc0`, per SLEEP.md),
turns the screen off, asks the owner to press the power key, waits without
an adb session (PW_TCP over Wi-Fi, cable out), then PASSes when the count grew
and the screen is Awake again within PW_ON s. The selftest ends with
`pwrkey-wake-check.sh selftest: <n> passed, 0 failed`. The first s2idle run
with USB off follows the SLEEP.md rule for new kernels. An
`androidboot.doha.timeout` outside init's rule (60..99999999, no leading
zero) refuses with exit 2 before anything is armed (PR 850, #256).
