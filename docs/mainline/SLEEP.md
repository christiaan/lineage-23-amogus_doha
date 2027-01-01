# Sleep on Android mainline: suspend, alarms, power key, Doze

Ticket #256 (part of #87, milestone M11 of #159). Battery drain and the
SoC-wide sleep state are #232; the alarm crash and its fixes are in
`AUDIO.md` ("After an ADSP restart") and `SENSORS.md` ("ADSP crash at
every suspend"). This page says where natural sleep stands and what is
left to test. State of 2026-12-18, desk review of the logs below; nothing
new was run on the phone for it.

## Where it stands

| Part | State | Evidence |
|---|---|---|
| Android suspends by itself, screen off, cable out | **works** | p1221d owner run (`~/doha/mainline/logs/p1221d/owner-logcat3.txt`): suspend at 13:34:44, one wake at 13:35:31 (Doze's own alarm, see below), asleep again 13:35:33 to 13:46:31, when the power key woke it. 11 minutes in one piece, so no HAL or daemon kept it awake in that window |
| Sleep state | s2idle only | `mem_sleep=[s2idle]`: the firmware offers no PSCI SYSTEM_SUSPEND. CPUs and both clusters reach their deepest states (#232, `SM6125-STATUS.md`), but crystal-off / minimum voltage for the whole SoC is not reached: plan in #232 (`deepsleep-232.md`), measure first |
| Cable in a USB host | stays awake, on purpose | `dwc3-link` wakeup source (#195, patches 0065 and 0290, USB.md "Awake while a computer uses USB"). A charger without data lines should not hold it (not tested) |
| Clock alarm wakes it | **works** | p1221d, 13:33:00, after the fastrpc fix and `suspend.post_resume_min_stay_awake_time_millis=2000` (`device.mk`). The alarmtimer path (Android alarm, PM6125 RTC) is also proven by the Doze alarm at 13:35:31 |
| Power key wakes it | works, 3 times so far | u195f-run2 (#195), p1221a and p1221d (#256). The 10 rounds in a row are not done |
| Doze | starts by itself | Overlay `config_autoPowerModeUseMotionSensor=false` (no significant-motion sensor, p1216b). p1221d with real suspend: INACTIVE 13:27:44, light idle 13:32:45, IDLE_PENDING 13:34:15, deep IDLE 13:35:31. Those are not the normal timeouts (30 + 30 min); the constants of that boot were not recorded, so Doze with the normal timeouts is still open |
| Wake reason | not visible | Android's suspend service logs `failed to read suspend time` and `failed to read wakeup reasons` after every resume: `/sys/kernel/wakeup_reasons` exists only in the Android common kernel. Harmless (statistics and the short-suspend backoff only), but neither batterystats nor we can see what woke the phone. `CONFIG_PM_DEBUG` was off too, so `/sys/power/pm_wakeup_irq` was missing. Fix below |
| Bring-up timer | unaffected | Its RTC alarm (`aie_timer`) and alarmtimer's are separate timers in the RTC core (`alarms-256.md`). Tests must not write `wakealarm` (disarms it) or open `/dev/rtc0` (the timer holds it) |
| Fingerprint wake | not possible yet | needs the fingerprint HAL (#130) |

Two log lines that look like faults but aren't:
- `ath10k_snoc: wow wakeup host reason WOW_REASON_UNSPECIFIED` comes at
  every resume, also when the power key woke the phone: it's printed on
  resume, it doesn't mean Wi-Fi woke it.
- `ISupplicantStaIface.setSuspendModeEnabled failed` at every screen on
  and off: upstream nl80211 has no driver command for it. It doesn't stop
  suspend; whether Wi-Fi then uses more power while asleep is a #232
  question.

## Changes from branch `sleep-256` (on master)

- `mainline/config-android.fragment`: `CONFIG_PM_DEBUG=y`. Gives
  `/sys/power/pm_wakeup_irq` (the IRQ that ended the last suspend) and
  `/sys/power/pm_debug_messages` (logs `PM: Triggering wakeup from IRQ
  n`). Both are off or passive until read or written; `pm_print_times`
  follows `initcall_debug`, which is off. Not porting the Android
  `wakeup_reasons` code: the IRQ number is enough for us.
- `mainline/android/sleep-check.sh`: the unattended step 1 below.
- `mainline/android/wakeup-diff.py before after [-n N]`: compares two
  wakeup-source snapshots, either the debugfs `wakeup_sources` table or
  sleep-check.sh's `<name>-wakeup.txt`. Prints per-source deltas sorted by
  time held, marks sources new in `after` (NEW) or active at the `after`
  snapshot (ACTIVE, debugfs only), and ends with the source that kept the
  phone awake longest. Tests: `mainline/android/tests/test_wakeup_diff.py`.

## Plan

Each step names its phone test. All keep the bring-up timer working: none
writes the RTC alarm or opens `/dev/rtc0`.

1. **Unattended long sleep, cable out, adb over Wi-Fi**
   (`sleep-check.sh --wifi <run> 105`). The cable-in run (p1221z, no
   `--wifi`) never suspended: `dwc3-link` was held 6401 of 6420 s because
   the USB host stays attached, and `udc` stayed `configured` although adb
   and the gadget were off. So the real run goes over Wi-Fi: with the cable
   still in the script checks Wi-Fi is connected, takes the IP, runs `adb
   tcpip 5555`, arms `persist.vendor.doha.adbwifi` (WoWLAN, #220), connects
   and checks root over TCP, prints the battery level and asks the owner to
   unplug. After the unplug it prints the level again, starts the phone
   script and disconnects. In this mode the phone script leaves adbd and
   the gadget alone, and the host makes **no contact** until the end time
   (each poll wakes the phone; an open adb TCP session also holds a wake
   lock), then reconnects, retrying for about 20 minutes. Owner-attended
   command: `mainline/android/sleep-check.sh --wifi p1222x-sleep 105`,
   phone on Wi-Fi with a SIM or none (data off unless it is a SIM with a data plan).
   Without `--wifi` it is the cable-in mode (adb and gadget off), which
   only exercises the script and Doze. Only one instance runs (host
   `flock`, phone `mkdir` lock): p1221z's doubled `log.txt` lines were two
   instances, adbd received the start command twice 6 s apart.
   Image: the next build with `CONFIG_PM_DEBUG` and a bring-up timer
   (`androidboot.doha.timeout`) of at least minutes + 20: 7800 s
   for 105 minutes (125 minutes is 7500 s, rounded up; the drain images
   use 4 h). The phone records its
   counters (`suspend_stats`, `/sys/class/wakeup`, `/proc/interrupts`,
   `qcom_stats`, `dumpsys deviceidle`, `suspend_control_internal`,
   `alarm`) and the Doze constants, sets a DeskClock alarm 105 minutes
   ahead (silent by construction: ringtone empty, no vibration, read back and refused otherwise; volume untouched), fakes unplug for Doze (`dumpsys
   battery unplug`), turns the screen off (cable-in mode only: then turns adb and the USB
   gadget off, which does not release `dwc3-link`). Each time it is awake it logs the
   suspend count and `pm_wakeup_irq`. At the alarm it takes a wake lock,
   saves logcat and dmesg, dismisses the alarm and turns adb back on; the
   host pulls the logs and releases the wake lock. 105 minutes: on p1221z
   (screen off, defaults, `device_idle_constants` unset) Doze reached
   light idle after 0.5 min and deep IDLE after 2.5 min, not after 60
   (cause not looked into), with a maintenance exit at 60 min; 105 keeps
   that window plus about 40 minutes of deep IDLE, and Doze postpones each
   step while an alarm clock is less than 30 minutes away. It also tests the alarm from deep Doze
   (`audio.txt`, logcat).
   - Pass: asleep at least 90 % of the window (boottime minus monotonic),
     Doze at deep IDLE within a few minutes after screen off (p1221z
     measured 2.5) and a maintenance exit at about 60 minutes, the alarm woke the phone on time, every wake has an IRQ.
   - Stop and file a ticket: asleep under 50 % (top wakeup source and
     IRQ named), or a wake source more often than about once a minute.
   - If adb does not come back within 125 minutes: the alarm or the adb
     restart failed. Wait for the timer, then read the `sleep256:` lines
     in pstore from LineageOS. First use of the method: the script leaves
     adbd's cgroup before turning adb off (init kills the whole cgroup);
     if that is refused, the script dies with adb off and the timer brings
     the phone back. That outcome is a script bug, not a sleep result.
   - **Run A (#256, 2026-12-19): the same `--wifi` run with WoWLAN off**
     (`WOW=0 mainline/android/sleep-check.sh --wifi p1222c-sleep 105`),
     to see whether the WLAN firmware assert in suspend seen on p1222a
     (728.99 s, `wlan_process ... cmnos_thread.c:3968`, then the modem SSR
     and a reboot at 733 s) needs the WoWLAN patterns of `doha-adbwifi`.
     Image `p1222a-t7800-enforcing-adbkey` (timer 7800 s), Wi-Fi from the
     host's test AP (`wifi-ap/run-ap.sh start wpa2.conf`, `doha206test`)
     so no owner credentials are needed. Read pstore afterwards for a
     modem/WLAN crash before any reset (#328: the first modem restart after
     a cold boot resets the phone).
     **Result (2026-12-19, run p1222c-sleep): pass.** Cable out 09:36,
     window 6374 s, asleep 6280 s (99 %), 25 suspends, battery 92 % at both
     ends, Wi-Fi adb reachable at every alarm (wake IRQ 104). dmesg has no
     `firmware crashed` and only the boot-time `modem is now up`, so no WLAN
     assert and no modem SSR. Logs `~/doha/mainline/logs/p1222c-sleep/`.
     Correction: `WOW=0` does not turn WoWLAN off. AOSP's
     `wpa_supplicant_template.conf` sets `wowlan_triggers=magic_pkt`, so
     run A stayed associated in WoW through every suspend; `doha-adbwifi`
     only swaps that for `disconnect` plus 3 patterns. Run A also used the
     host test AP, while p1222a ran on a home network (two BSSIDs,
     roams, action-frame wakes, reason 38). So run A does not tell the
     triggers from the AP. The assert is `wlan_ps_sta_health_monitor_timeout`
     (station power-save watchdog). Desk research and ranked hypotheses:
     `~/doha/mainline/m5-orchestration/research/256-wowlan-assert.md`,
     #256 comment 11677. Next: run B (`WOW=1`, test AP); if it passes,
     run C (`WOW=0`, home network).
   - **Run C (#256): phone-only, home network, WoWLAN patches 0176/0177.**
     Image `~/doha/mainline/android/p1219w-t86400-enforcing-adbkey`:
     p1219w-t7800 (kernel branch `wow-256`) with only
     `androidboot.doha.timeout=86400` (24 h) in the cmdline, so nobody has
     to be at the host when the run ends; the logs wait on the phone.
     `PHONE_ONLY=1` makes `sleep-check.sh` set the phone up over USB
     (Bluetooth off and checked, `ble_scan_always_enabled` 0 because the
     BT stack's watchdog killed run B, `doha-adbwifi` armed, adb on 5555),
     start the phone script and exit. The phone script waits for the
     unplug itself (polls `dumpsys battery`, gives up after 30 min), runs
     105 minutes by default, then writes stats, suspend counts, wakeup
     sources, dmesg and `logcat -d` to `/data/local/tmp/sleep256/`, writes
     `DONE` there and **releases** its wake lock so the phone sleeps until
     somebody reads it. Host commands, in order (phone on the image, USB):
     ```
     mainline/android/test-boot.sh run ~/doha/mainline/android/p1219w-t86400-enforcing-adbkey p1219w-c super
     adb -s <test-unit> root; adb -s <test-unit> shell cmd wifi connect-network <SSID> wpa2 <PASS>
     WOW=1 PHONE_ONLY=1 mainline/android/sleep-check.sh p1219w-c-sleep 105
     # unplug when it says so; leave the phone alone
     ```
     Next day: plug the cable in (the USB host wakes the phone; adb is on),
     then `mainline/android/sleep-check.sh collect p1219w-c-sleep` (pulls to
     `~/doha/mainline/logs/p1219w-c-sleep/sleep256/`, prints `DONE`).
     **Pull the logs over USB BEFORE `/vendor/bin/doha_return.sh`**: it wipes
     `/data`, and so does the timer when it fires. The timer is 24 h, not
     minutes + 20: the run is 105 minutes plus the unplug wait, and if it
     hangs hard (kernel or modem reset into nothing, no wake) there is **no
     auto-recovery for 24 h**; the owner can still hold the power key. A
     reset that reboots into the image loses `/data`'s log only if
     userdata is wiped, which the image does only at its return. After a
     crash read pstore (`/sys/fs/pstore/console-ramoops-0`) from
     LineageOS or the image. Check the mobile-data steps in `CLAUDE.md`
     for the SIM in.
2. **Owner, cable out, 2 hours**, the same run as #232's `drain-base`
   measurement (`drain.sh`), with the step 1 snapshots added at start and
   end, Wi-Fi on, a SIM in (data off unless it is a SIM with a data plan, per
   `CLAUDE.md`). Pass: asleep at least 95 %, each wake named. This is the
   real-world figure; step 1 runs with VBUS present.
3. **Owner, power key 10 rounds**, cable out, no adb during the rounds
   (adb over Wi-Fi would wake the phone). Per round: screen off, wait 60
   s, press the key once, check the screen comes on. Afterwards over USB:
   `suspend_stats/success` rose by at least 10 and each `PM: suspend exit`
   is followed by `pm_wakeup_irq` = the `pm8941_pwrkey` IRQ (from
   `/proc/interrupts`). Pass: 10/10.
4. **Owner, alarm with normal Doze** only if step 1 or 2 fails to show
   it: alarm 100 minutes ahead, cable out, owner listens.
5. Later: fingerprint wake with #130; a plain charger (no data lines)
   should let the phone sleep, check once with the owner.

**Ticket status after these:** alarm and a single power-key wake already
pass. #256 is done when step 1 (or 2) passes and step 3 is 10/10;
anything else goes into a fix ticket with this page updated.

## BT on vs off (#334 item 5): `sleep-check.sh btcompare`

One command, one unplug (the cable stays out between the windows):

```
mainline/android/sleep-check.sh btcompare <run> 105            # BT off, then on
BT_ORDER="on off" mainline/android/sleep-check.sh btcompare <run2> 105
```

The phone script runs two equal windows back to back (Wi-Fi adb, alarm at
the end of each, `ble_scan_always_enabled` 0 in both), sets Bluetooth per
window, and logs the battery supply's `charge_counter` and `capacity`
(first `Battery`-type supply, `pmi632-battery`) at each window edge with
the boottime/monotonic clocks. The host pulls once and prints the table
and one `VERDICT:` line (`sleep-check.sh verdict <run>` redoes it from
the logs; `sleep-check.sh selftest` checks the arithmetic on fake values).
The bring-up timer must cover 2 x minutes + 50 min.

What the numbers can and cannot say:

- Since patch 0208 (PR #377) `charge_counter` is a software coulomb
  count (`docs/mainline/PMI632-CHARGER.md`): **suspend is not integrated**
  (the monotonic clock stops, the work doesn't run), only awake time is.
  So the counter delta is the charge drawn while awake (extra wakeups,
  stack work from BT), not BT's suspend draw (the shared LDOs). The table
  therefore also shows asleep share, suspends and awake seconds. An
  external meter is the only direct reading of the suspend draw.
- Counter error: each reading about +-1.5 mAh (the S2 average lags by up
  to one ~82 s FIFO period at ~65 mA awake); the difference is only
  reported beyond +-3 mAh (`CC_ERR` overrides the 1.5).
- No counter (counter 0 or missing, e.g. an image from before 0208): the
  verdict falls back to `capacity`. 1 % = 40 mAh of the 4000 mAh design
  capacity, each reading +-1 step, so a difference counts only beyond 2
  steps = 80 mAh. To see a BT draw difference of 1 / 2 / 5 mA the windows
  need at least 80 / 40 / 16 h each, so a 105 min pair can only show a
  large difference (the script prints this with the run's window length).
- Windows must differ in length by under 5 %, else `UNRELIABLE`. The
  second window starts already in deep Doze while the first goes through
  light idle and the 60 min maintenance window (see the 105 min note in
  `sleep-check.sh`), so run both orders and compare: a BT effect flips
  sign with the order, a Doze effect does not.
- Verdict lines: `BT on|off drained X mAh more than ...`, `NO MEASURABLE
  DIFFERENCE ...`, `UNRELIABLE ...`, `NO DATA ...`.

Not run on the phone yet (no phone in this change; the selftest and
`sh -n` of the phone script pass).

### BT on vs off from saved runs: wake counts only (`sleep-wakes-compare.py`)

Option (b) of #334 comment 12028, no phone and no mAh needed: compare the
wake counts of two saved `sleep-check.sh` run dirs.

```
mainline/android/sleep-wakes-compare.py <BT-on run> <BT-off run>
mainline/android/sleep-wakes-compare.py selftest      # scrubbed fixtures in tests/fixtures/sleep-wakes/
python3 -I mainline/android/sleep-wakes-compare.py ~/doha/mainline/logs/p334b-bt-on ~/doha/mainline/logs/p1219w-c-sleep
```

Result on the two saved runs (both 105 min, Wi-Fi, cable out, s2idle):

| run | wall | suspends | per hour | asleep | wake IRQs | top wakeup sources |
|---|---|---|---|---|---|---|
| BT on (`p334b-bt-on`, host test AP) | 6370 s | 26 (2 failed) | 14.7 | 98.5 % | rtc alarm (104) x26 | `[timerfd]` x40, eventpoll x2 |
| BT off (`p1219w-c-sleep`, owner's network) | 6348 s | 34 | 19.3 | 98.2 % | rtc alarm x23, WLAN_CE_2 (86) x11 | `[timerfd]` x41 |

Delta on - off: -4.6 suspends/hour (x0.76), +0.3 points asleep.
**Verdict: BT costs wakes: no.** Threshold: yes if on has at least 1.25x the
suspends/hour and at least 5 more suspends than off would have, or a
Bluetooth-named wake source only in the on run; no if at most 1.10x and no
such source; otherwise unclear (also unclear under 10 suspends, under 30 min,
or wall times 25 % apart). BT adds no wake IRQ of its own here.

Caveats: the two runs differ in more than BT (test AP vs the owner's network,
and the off run's extra Wi-Fi wakes on WLAN_CE_2 come from that network's
traffic, with the WoWLAN patches of #256), so this says only "BT on doesn't
add wakes at the 105 min scale", not "BT is free". Asleep share is
boottime minus monotonic (the monotonic clock stops in s2idle). Draw in mAh
still needs the fuel gauge (#302) or an external meter, as above.

## Cable in, suspend anyway: drop `dwc3-link` by software (#195, backlog 619, desk 2026-12-23)

Desk reading: patch 0065 and `drivers/usb/{dwc3,gadget}` in
`~/android/doha-mainline-kernel` (v7.4). **Tested on the phone
2026-12-23 (p1223o-5, backlog 620): works**, see "Result of p1223o-5"
at the end of this section.

**Why p1221z never suspended with the cable in.** Its log
(`~/doha/mainline/logs/p1221z-sleep/sleep256/log.txt`, dmesg) shows
`usb state ffsmtp, udc configured` after sleep-check.sh's "adb and USB
gadget off" (`adb_enabled 0` + `svc usb setFunctions`). The gadget never
went off: with adb off, the framework's "no data" mode is MTP with data
locked (`ffsmtp`), still bound to the UDC, and the host keeps it
configured. So no 0065 release event ran. Also, AOSP's `write
/config/usb_gadget/g1/UDC none` can't unbind on mainline:
`gadget_dev_desc_UDC_store()` (drivers/usb/gadget/configfs.c:271)
unbinds only on an **empty** string, treats `none` as a UDC name and
returns EBUSY while bound. Android's kernel accepts `none`; mainline
doesn't. That is the `UDC none ... Device or resource busy` in
ANDROID-USERSPACE.md section 33. Unbinding works there only because
`stop adbd` closes ep0 and f_fs's `ffs_closed()` calls
`unregister_gadget_item()`.

**What releases the source (0065).** `dwc3_link_relax()` is called from:

| Event | Where | Triggered by |
| --- | --- | --- |
| any pullup change | `dwc3_gadget_pullup()` (on and off) | `soft_connect`, UDC unbind/bind, f_fs close |
| disconnect interrupt | `dwc3_gadget_disconnect_interrupt()` | host gone (cable pulled) |
| U3/L2 bus suspend | `dwc3_gadget_suspend_interrupt()` | host suspends the port |
| role change away from device | `dwc3_usb_role_switch_set()` | tcpm, or `usb_role/*/role` |

Nothing re-takes it unless the role is `device` and a host resets, sends
SetAddress or resumes the bus, which needs the pullup on. A
`dwc3_gadget_resume()` after s2idle reconnects only if a gadget driver is
bound (`!dwc->gadget_driver` returns early), so after a
`udc_stop` the link stays down across suspend cycles.

**Writes that cause a release with VBUS still there:**

1. `echo disconnect > /sys/class/udc/4e00000.usb/soft_connect` (root).
   `soft_connect_store()` (udc/core.c:1812) calls
   `usb_gadget_disconnect_locked()`: the link is configured, so
   `gadget->connected` is set and `dwc3_gadget_pullup(0)` runs, which
   relaxes `dwc3-link` (from patch 0290 on 5 s later, #1043). Then
   `usb_gadget_udc_stop_locked()` stops the
   controller (no gadget driver at dwc3 level, so no reconnect on resume).
   The configfs binding stays: `echo connect > .../soft_connect` restarts
   the UDC, pulls up, gives the 5 s grace and the host enumerates again.
   **Preferred.**
2. `echo "" > /config/usb_gadget/g1/UDC` (empty, not `none`): full unbind
   through `gadget_unbind_driver()`, same pullup(0) release. Undo needs a
   rebind (`echo 4e00000.usb > .../UDC`), and Android's init state
   (`sys.usb.state`) no longer matches. Second choice.
3. `echo none > /sys/class/usb_role/4e00000.usb-role-switch/role`
   (`allow_userspace_control` is true in dwc3). Releases the source and
   blocks re-taking it (`dwc3_link_stay_awake()` needs role `device`), but
   the controller stays in device mode (NONE maps to the peripheral
   default and `__dwc3_set_mode()` skips the same mode), so the host keeps
   the link up until the first suspend, then re-enumerates after every
   resume while the phone may suspend mid-enumeration (the #195 flapping
   0065 was written to stop). tcpm also overwrites it on the next type-C
   event. Not a clean test; don't use it.
   **From patch 0263 on (#994, not tested on hardware)** this write also
   disconnects the gadget (UDC `not attached`), as an unplug does. Role
   `device` connects it again, and so does a rebind of the UDC (an adbd
   reopen or a USB mode switch), also while the role is still `none`.

**What it does to adb.** All three cut USB adb: the host sees a
disconnect. adbd gets FUNCTIONFS_DISABLE and reopens its ffs, and
**reopening is the danger**: closing ep0 unbinds the gadget
(`ffs_closed()`), and when adbd sets `sys.usb.ffs.ready=1` again, AOSP's
`sys.usb.config=adb && sys.usb.ffs.ready=1` action writes the UDC, which
binds, pulls up and re-takes `dwc3-link` (section 33 step 6 shows that
action firing on an adbd reopen). Same for any framework mode switch
(`vendor.usb.config` change). So adb has to be off **before** the write,
and nothing may touch USB settings after it.

**Sequence for a cable-in run** (phone-side root script, the way
sleep-check.sh's cable-in mode already runs; adb is gone after step 3):

```
settings put global adb_enabled 0       # adbd stops, config -> ffsmtp (data locked)
sleep 10                                # let init/doha_usb_bind finish the mode switch
echo disconnect > /sys/class/udc/4e00000.usb/soft_connect
sleep 6                                 # 5 s grace since patch 0290 (#1043)
cat /sys/class/udc/4e00000.usb/state    # log it
grep dwc3-link /sys/kernel/debug/wakeup_sources   # active_since must be 0
# ... sleep test, end by the DeskClock alarm or the bring-up timer ...
echo connect > /sys/class/udc/4e00000.usb/soft_connect
settings put global adb_enabled 1       # adbd back; the host enumerates
```

`svc usb setFunctions` from the current script is not needed and is
better left out: it is one more mode switch. If `soft_connect` says
"soft-connect without a gadget driver" (EOPNOTSUPP), the UDC was unbound
at that moment (mode switch still running): wait and retry.
To check in 620: does the framework or `doha_usb_bind` rebind after the
disconnect (UsbDeviceManager seeing the link drop and resetting the
mode)? Re-read `dwc3-link` and `suspend_stats/success` after 3 minutes.
Other wakeup sources held with the cable in (charger, power supply)
are not covered here; the `wakeup-diff.py` output of the run will show
them.

If this fails (a rebind keeps coming back), the fallback is a kernel
patch, not more userspace: a debugfs or module parameter knob in 0065
that makes `dwc3_link_stay_awake()` and `dwc3_link_wake_grace()` no-ops
(test-only, like the dwc3-msm vendor behaviour with the bus suspended).
The link would still drop on each suspend, which is what a suspend test
with the cable in wants.

**Result of p1223o-5 (2026-12-23, backlog 620, owner at the phone).**
Image p1223o-enforcing-adbkey (timer 1800 s), cable in, no SIM. Script
`mainline/android/tools/c620-cable-suspend.sh 3 60` (the sequence above,
then 3 RTC-wake cycles of 60 s with the deadline rule, EXIT/TERM re-arm,
started detached from `adb root` and moved out of adbd's cgroup). Logs:
`~/doha/mainline/logs/p1223o-5/c620/`.
- `adb_enabled 0`: `sys.usb.state=ffsmtp`, UDC still `configured`,
  `dwc3-link` active (as p1221z). `echo disconnect > soft_connect`
  worked first try: UDC `not attached`, `dwc3-link` active_since 0,
  total_time stays at 53360 ms for the whole USB-off window.
- 3 of 3 `PM: suspend entry (s2idle)` / `PM: suspend exit`, success 0->3,
  fail 0. Each wake was IRQ 104 (`pm8xxx_rtc_alarm`) with active source
  `[timerfd]` (Android alarm timers on the same RTC, earlier than ours:
  cycle 1 slept 4 s, cycles 2 and 3 about 55 s each). About 112 s in
  s2idle in all (boottime 87->211 s, monotonic 87.8->100.2 s).
- No rebind: 184 s after the disconnect the UDC was still `not
  attached`, `g1/UDC` still bound, `sys.usb.state=ffsmtp`, `dwc3-link`
  idle. Neither the framework nor `doha_usb_bind` touched it.
- `echo connect` + `adb_enabled 1`: host enumerated again (UDC
  `configured`, `sys.usb.state=adb`), adb back 3.5 min after the start.
  `test-boot.sh return`: data_verdict OK.
So a cable-in suspend test needs no unplug: adb off, `soft_connect`
disconnect, and nothing else touching USB until the end. The kernel
fallback above is not needed. Wake reasons other than our alarm
(timerfd) shorten cycles; a Doze test (backlog 621) can now run with the
cable in.

**`--cable-in` for doze-check.sh and sleep-check.sh (backlog 633, desk
only, never run on the phone).** `mainline/android/doze-check.sh run
--cable-in <run>` and `sleep-check.sh --cable-in <run> [minutes]` use the
sequence above instead of asking for an unplug (default off; the unplug and
Wi-Fi paths are unchanged). doze-check.sh starts `tools/c620-cable-suspend.sh
hold <s>` (adb off, `soft_connect disconnect`, one RTC wake at the end,
`connect` + `adb_enabled 1` on every exit) and pulls its log to
`<run>/c620`; sleep-check.sh's phone script does the same disconnect inside
its own window. Both refuse without `androidboot.doha.timeout` (the helper
also refuses unless the deadline is at least the hold + 60 s away). Selftests:
`doze-check.sh selftest`, `sleep-check.sh selftest`, `tests/c620-selftest.sh`
(fake sysfs tree; also proves the alarm rules and connect-on-exit of c620).
Backlog 651 is the first phone run.

**c620 verdict and lock (PR review nits, #195, backlog 777b2).** The
verdict sums the `suspend_stats/success` rise over the windows in which the
script released its wake lock (cycles: each cycle; hold: the one window), not
over the whole run and no longer from dmesg's `PM: suspend entry` count (the
ring can wrap; it is logged for information only). Limit, not solved: the
RTC is shared with Android's own alarms (`timerfd`) and no
`last_wakeup_reason` is used, so a suspend in our window counts even when
Android's alarm ended it instead of ours (the IRQ is logged per cycle).
Stale-lock takeover is atomic: concurrent runs that see the same dead pid race
on `mkdir <dir>.lock.take.<pid>`, one wins and rewrites the pid file; the
rest exit 1. A run killed in that few-ms window leaves the take dir, and later
runs refuse until it is removed by hand. `tests/c620-selftest.sh` starts two
takeovers at once (3 rounds) and a verdict case with suspends outside the
windows.

## p1223e: deep-sleep patches test plan (#232, desk plan 2026-12-22)

Image `p1223e` = the p1223d kernel (`p1223d`, `98f098e9a`, the PMI632
charger patch 0224 on top of `qg-firstmin-302`) plus patches 0178-0183 of
branch `deepsleep-232`, product ramdisk and cmdline as p1223d. Checked on a
scratch clone (not built): `git apply --check` passes for all six in order
and `git am` applies them without conflict. The kernel config needs
`CONFIG_PM8916_WATCHDOG=y` (`mainline/config-doha.fragment`, same branch).
The run rows (R1, A, B-a, B-b, C, D1, D2) are inlined below from the
"Deep sleep run plan" table of branch `deepsleep-232` (its SLEEP.md);
rows E1 to G stay there. This section fixes what p1223e tests first and
how to back out.

What the patches do:
- 0178: PM6125 PON watchdog (`pm8916_wdt`, `watchdog1`) as a safety net;
  `pm8916_wdt.keep_in_suspend=<s>` (0 = off, default) arms it on the way
  into suspend and stops it on resume.
- 0179: adds the MPM (wakeup-capable interrupt parent) node; TLMM and the
  SPMI arbiter take it as their wakeup parent.
- 0180: the MPM driver writes the wakeup timer; `irq_qcom_mpm.wake_limit_s`
  caps a sleep (0 = off) for tests.
- 0181: psci domain driver: `cpuidle_psci_domain.system_sleep=0|1|2`
  (default 0): domains that only go off in suspend, RPM told via the MPM.
- 0182: adds `system_pd` with `power-domains = <&mpm>`: the MPM domain is
  `system_pd`'s parent, and the CPU cluster domains are its children.
- 0183: the system sleep state (PSCI) used when `system_sleep=2`.

Risks:
- **Not switchable (0179, 0182)**: they are in every boot. If the MPM does
  not probe, TLMM and SPMI interrupts (touch, power key, charger, RTC) are
  gone; if `system_pd` has no MPM parent the psci domain probe fails and
  the clusters lose idle states (more mA, no hang). First thing on every
  p1223e boot, cable in: `deepsleep-check.sh stageA <tag>` (branch deepsleep-232); any FAIL ends
  the run. Without a working RTC interrupt the bring-up timer cannot wake
  the phone from s2idle, so "no wake at all" is the symptom of a broken
  MPM node, not necessarily of the watchdog.
- **0178 PMIC watchdog.** What resets it: nothing after suspend, the
  driver stops it on resume, on a failed arm, on panic or emergency
  restart; hibernation never arms it. It is armed only with
  `keep_in_suspend=N`. The range is 1-127 s, so **a suspend longer than N
  s is reset by the PMIC**: it is for the 30-60 s alarm cycles of rows
  B/C/D, never for `sleep-check.sh` runs (Doze alarms are tens of minutes
  apart) and never for the bring-up timer's long sleep. Leave it at 0
  there. What a hang looks like: phone dark, no USB (adb and fastboot both
  gone), no wake at the alarm; with the net armed the screen stays black
  and the phone reboots by itself after N s plus up to the next wake
  (watch for `Rebooting`/boot logo, then adb on the next boot, not
  necessarily on the image: see below). Without the net (N=0) the
  bring-up timer is the only recovery.
- **Does the bring-up timer still return to LineageOS?** The timer is the
  PM6125 RTC alarm (`aie_timer`), woken from s2idle through the SPMI/RTC
  interrupt; 0179 moves that interrupt behind the MPM, so this is exactly
  what stage A must prove: one suspend with a short alarm (cable out) wakes
  on time. If the MPM or the watchdog hang the SoC, the timer cannot help
  (same as any bus hang, 0188-class). Then: PMIC reset (if armed) or the
  owner holds the power key; the image is only `fastboot boot`ed, so the
  next boot is slot A, LineageOS. Whether a PMIC watchdog reset keeps
  pstore is unknown (it is a cold reset, DDR may not hold): note it in B-b
  and read `console-ramoops-0` after the first one.
- Wake limit and watchdog combined (rows C/D): `keep_in_suspend` must
  exceed `wake_limit_s` and the alarm by at least 30 s (`120` vs `60`,
  as in the table), or the net fires before the intended wake.
- Shipped defaults (init.doha.rc, 2026-12-26): `system_sleep=2` with both
  safety nets **off**: `wake_limit_s=0` (no MPM wake timer: 0180 writes
  "never", 0262 treats 0 as no deadline) and `keep_in_suspend=0` (the
  watchdog is stopped in suspend as before 0178). Why: the two PMIC resets
  of the night of 12-25/26 were false alarms made by the net itself (#232
  c22285), no real suspend hang has been seen, stock Android has neither,
  and the 60 s wake was the biggest fixed battery cost. A real hang now
  needs a long power-key press. To turn the nets back on at run time (root,
  until the next boot; the watchdog first, so it outlasts the first wake):
  `echo 127 > /sys/module/pm8916_wdt/parameters/keep_in_suspend` then
  `echo 60 > /sys/module/irq_qcom_mpm/parameters/wake_limit_s` (the watchdog
  maxes out at 127 s, keep it 30+ s above the limit). To make it stick, put
  the numbers back in init.doha.rc.
- Not tested on other doha variants: PMIC and MPM are board-independent,
  but nothing has run on hardware (touch panel, SIM variants untouched).

Commands (phone `<test-unit>`, test-boot as for every unattended image;
`androidboot.doha.timeout` at least run minutes + 20, the rule above in
this file: 105 minutes = 125 minutes = 7500 s, so the 7800 s image
`p1223e-deepsleep` (boot.img with `androidboot.doha.timeout=7800`, super images
symlinked to `p1223d-enforcing-adbkey`; #232 comment 14435) covers a 105-minute R1; a 120-minute run should use the 9000 s image `p1223e-deepsleep-9000` (8400 s, `p1223e-deepsleep-8400`, meets the minutes*60+1200 rule but leaves only about 11 minutes; #232 comment 14754), which the 14400 s
drain-image timeout covers; the 5 to 30 minute rows are covered by either):

A different timeout needs no kernel build: `mainline/android/repack-timeout.sh
~/doha/mainline/android/p1223e-deepsleep ~/doha/mainline/android/p1223e-deepsleep-9000 9000`
copies the image dir (super symlinks kept), rewrites only `androidboot.doha.timeout` in
the boot.img command line, checks that kernel, ramdisk, dtb and header are
byte-identical after repacking and that `slot_suffix=_b` is still there, and prints
old/new cmdline and sha256 (`repack-timeout.sh selftest` runs it on a copy of
p1223e-deepsleep). Refuses if the target exists.

R1 window with the 9000 s image (timer counts from kernel start): boot to
`boot_completed` about 70 s, preflight and snap about 1 min, sleep-check
setup and the owner's unplug typically 2 to 3 min (the script waits up to 10
min), run 7200 s, reconnect, log pull, post snap and `doha_return.sh` about 4
min. Typical: about 7750 s used, so about 1250 s (21 min) margin; with a
10 min unplug it shrinks to about 11 min, and stage A in the same boot shrinks it further.
8400 s (`p1223e-deepsleep-8400`, about 11 min margin) is the fallback only.
`p1223e-check.sh run` reads `androidboot.doha.timeout` from the phone's
`/proc/cmdline` and refuses (exit 2, before `sleep-check.sh`) when it is below
minutes * 60 + 1200 s (selftest: 7800 s refused for 120 minutes, 8400 s ok).
```
# 120-minute R1 uses the 9000 s image (#232 comment 14754):
mainline/android/test-boot.sh run ~/doha/mainline/android/p1223e-deepsleep-9000 p1223e super

# stage A (row A), cable in, all PASS first; params still at their defaults (0)
mainline/android/deepsleep-check.sh (branch deepsleep-232 only) stageA p1223e-a

# R1: gates off, keep_in_suspend 0 (default, set nothing), silent alarm, owner unplugs when told.
# p1223e-check.sh run = preflight (refuses unless 0178-0183 are in and all params are 0), pre snap,
# sleep-check.sh --wifi p1223e-sleep 105, post snap, PASS/FAIL verdict (asleep < 90 % FAIL,
# < 98.5 % WARN, suspends window/600 + 15 per 6374 s). Same run by hand: WOW=1 sleep-check.sh --wifi p1223e-sleep 105
# Before the owner unplugs (read-only, cable in; only `adb tcpip 5555` is written, --no-tcpip skips it):
# one PASS/FAIL line each for Wi-Fi, adb over TCP, timer (rule and time left), battery >= 60 %, charge_control, mobile data off, image; prints the run line
mainline/android/p1223e-check.sh ready p1223e 120
mainline/android/p1223e-check.sh run p1223e 120   # refuses unless the phone's cmdline timer >= minutes*60 + 1200 s (7800 s image: only up to 105 min; 9000 s image: up to 130 min)
mainline/android/sleep-check.sh collect p1223e-sleep     # PHONE_ONLY runs; pull BEFORE /vendor/bin/doha_return.sh
mainline/android/p1223e-check.sh finish p1223e   # (run does it) re-poll an incomplete pull until the phone log says done

# B-a: fresh boot, no `set`. Open /dev/watchdog1 on the phone and do not feed it
# B-b: fresh boot, then:
mainline/android/deepsleep-check.sh set pm8916_wdt.keep_in_suspend=60  # branch deepsleep-232
mainline/android/deepsleep-check.sh diff p1223e-a p1223e-b  # branch deepsleep-232
```
#### R1 cable-in run brief (#232, desk 2026-12-24)

R1 can run with the cable in and nobody at the phone: `p1223e-check.sh run
<tag> <minutes> --cable-in` calls `sleep-check.sh --cable-in`, which turns adb
off and writes `disconnect` to `/sys/class/udc/4e00000.usb/soft_connect`
(releases `dwc3-link`; proven 3 of 3 in p1223o-5, cable in, no SIM). The
asleep share, suspend count, `vlow`/`vmin`, wakeup sources, MPM, cpuidle and
PMIC watchdog snapshots are valid cable in. **Drain is not measured** (charger
attached, software coulomb counter): the verdict says so and skips the
capacity check; a battery number still needs the cable-out run. Not covered:
a window of 100+ minutes with the charger topping off was never seen in
suspend; read the wakeup-source and `vlow` lines of the first verdict with
that in mind.

Rules this run keeps (skill "Hardware rules"):
- Timer: the phone script's `ci_guard` refuses unless the bring-up timer
  deadline holds window + 5 min; `p1223e-check.sh` refuses earlier unless
  the timer is at least window + 20 min (`minutes*60 + 1200` s, the same
  rule as cable out, stricter than the +10 min of `sleep-check.sh`). 105 min
  needs 7500 s, and a c620 dry run in the same boot adds about 15 min: use
  the 9000 s image (`p1223e-deepsleep-9000`) for both. A bring-up timer image
  is always required.
- RTC: the DeskClock alarm (silent) ends the window, but the phone script
  does not rely on the timer deadline surviving AlarmManager/DeskClock RTC
  writes: `sleep-check.sh --cable-in` arms `rtc0/wakealarm` itself before
  every suspend opportunity to min(next check-in 300 s, window end,
  timer deadline - boottime), never 0, reads it back (one retry; if it will
  not hold, the window ends early and the phone stays awake), and arms it
  again at once after every resume (builtins only: Android re-suspends
  within ~100 ms). The EXIT/TERM/INT trap and the window end re-arm the
  timer deadline. The c620 dry run does the same on every write (`echo 0;
  echo +M`, M = min(wake, deadline - now), read back; EXIT, TERM, INT, HUP
  re-arm it). The window end uses boottime (`up`), not the wall clock.
  `p1223e-check.sh preflight` warns about any held wake lock except
  `sleep256`.
- Never run a USB-off script under adbd: `adb_enabled 0` kills adbd's whole
  cgroup. `sleep-check.sh` starts its phone script detached (`setsid`) and
  the c620 script moves itself into the root cgroup first (refuses, nothing
  touched, if it cannot); both put USB back (`connect`, `adb_enabled 1`) in a
  `trap ... EXIT`.
- First s2idle of a new kernel is never unattended with USB off. **This
  image counts as new until it has suspended once**: p1223e2-r1 never
  suspended, so unless a cable-out R1 or the c620 dry run has already shown
  `suspend_stats success` rising on this exact image, the dry run is
  attended (owner at the phone, hand on the power key) and R1 follows only
  after it passed. With a suspend already seen on this image the dry run may
  run unattended.

Steps (owner: none for the unattended case; test unit `<test-unit>`, USB):
1. Boot the image (9000 s timer), `p1223e-check.sh preflight <tag>` (0178-0183
   present, all parameters 0), screen off, mobile data off (check the SIM).
2. Dry run, about 5 minutes: push `tools/c620-cable-suspend.sh` to
   `/data/local/tmp/c620.sh`, then `adb shell 'setsid sh /data/local/tmp/c620.sh
   hold 300 < /dev/null > /dev/null 2>&1 &'`. USB adb is gone while it holds.
   After 300 s plus a minute, USB adb is back; `cat /data/local/tmp/c620/DONE`
   must end `verdict: PASS` (exit 4 = no suspend proven, 5 = inconclusive,
   2 = refused with nothing touched). `hold` mode has never run on the phone,
   so read the log (`c620/log.txt`, UDC `not attached`, then `connected`
   again) before going on. Not PASS: stop, do not start R1. The dry run
   must also show from the phone log that the wakealarm stays armed across
   the window: `c620/log.txt` has the armed value for every cycle or hold,
   and the later R1 `sleep256/log.txt` has `cable-in: wakealarm armed +N`
   once and, on every `awake:` line, `wakealarm on resume <value> (since_epoch
   <n>), re-armed +M, reads <value>`. An empty value on resume is the
   normal used-up alarm; every line must end with a read-back that is
   `since_epoch + M` and no `NOT held`. Without those lines R1 proves nothing
   about the hang case: stop.
3. R1: `mainline/android/p1223e-check.sh run <tag> 105 --cable-in` (no DOHA_ADB,
   no `ready`: its `p1223e-ready` lock would keep the phone awake). Window 105
   minutes; the host only waits, adb returns when the alarm ends the window,
   then it finishes, snaps and prints the verdict. Plan about 125 minutes of
   timer from the start of step 3, the 9000 s image leaves the margin.
4. Logs: `$DOHA_LOGS/<tag>-sleep/sleep256/`, `$DOHA_LOGS/<tag>/p1223e/`
   (`mode` = cable-in, `verdict.txt`). Return with `doha_return.sh` after the
   pull.
PASS: asleep over 90 %, suspends 0.8x-1.2x of window/60 (cable in, the
health HAL wakes every 60 s, so about 105 for 105 min and at most about 95 %
asleep, see
[R1 cable-in: 60 s wakes](#r1-cable-in-60-s-wakes-232-desk-2026-12-24); far
fewer, e.g. 5, means the alarm is not firing and FAILs). `p1223e-check.sh
verdict` reads `mode` and applies this. Cable out: asleep over 98.5 % (WARN
below) and suspends near `window/600` (health HAL) plus 15 Android alarms per
6374 s (WARN below 0.8x the HAL part or above 1.5x the sum; 26 for 6374 s),
`vlow`/`vmin` unchanged, parameters still 0, no `firmware crashed`.
`drain: not measured`.

B-a (awake) is reset by the device-tree `timeout-sec=60` of the
`watchdog1` node, not by `keep_in_suspend`: that parameter arms the net
only on the way into suspend, so B-a needs no `set` line. B-b (suspend,
no alarm, cable out) is where `keep_in_suspend=60` is set. Each row starts
from a fresh `fastboot boot`; one switch per boot.

Run rows (inlined from `deepsleep-232`'s run plan; "owner" = cable out,
because `dwc3-link` holds the phone awake otherwise, #195):

| Run | Switch | Measure | Pass / fail | Min run | Cable out? |
|---|---|---|---|---|---|
| R1 baseline | none: all params 0, 0178-0183 compiled in | `sleep-check.sh` as above, snap before and after | same as the earlier gates-off runs (thresholds below): asleep over 90 % (expected over 95 %), 0 mA delta, `vlow`/`vmin` stay 0. Asleep under 90 %: fix wakeups first, stop. | 105 min | owner |
| A | none (0179 has no gate) | `deepsleep-check.sh stageA <tag>` (branch deepsleep-232): `mpm` in `/proc/interrupts`, watchdog0 = APSS, cpuidle `state1`, qcom_stats readable; by hand display, touch, power key, volume, plug; then one suspend with a 30 s alarm | all as today. Not booting, no GPIO/PMIC IRQ, or no `state1` = MPM did not probe: stop, nothing else is testable | 10 min cable in, suspend 5 min | cable in for the checks, the one suspend needs the owner |
| B-a | 0178 awake | open `/dev/watchdog1`, stop feeding | reset by the DT `timeout-sec=60`; reset time from pstore reboot reason / uptime. No reset within 60 +15 s = no net: no stage D without the owner holding the power key | 3 min | no |
| B-b | 0178 in suspend: `pm8916_wdt.keep_in_suspend=60` | `deepsleep-check.sh snap` (branch deepsleep-232) before, read pstore after the reboot | PMIC resets a suspend that has no alarm before 90 s; reset by the PMIC (not the timer) both times | 5 min | owner |
| C | 0180 + 0181/0182: `cpuidle_psci_domain.system_sleep=1`, `irq_qcom_mpm.wake_limit_s=60`, `pm8916_wdt.keep_in_suspend=120`; RTC alarm at 30 s (`doha_cycles.sh 10,30`, started as `debug.doha.cycles=10,30`) | dmesg `mpm: sleep N, word W` after each resume, `power-domain-system` usage, cluster counters, `snap` diff | woke by the alarm at 30 s (+-5 s), 10 of 10, `fail` 0. No `mpm:` line at all: try the 0xf011008 doorbell before D | 10 cycles, about 15 min | owner |
| D1 | 0183: `system_sleep=2`, same limits, first alarm 30 s | `power-domain-system` usage up and `rejected` 0, APSS shutdown count, `vlow`/`vmin`; resume works | usage up in at least 8 of 10 suspends, 0 hangs. Hang or `rejected` > 0: back to C, record it | 10 cycles | owner |
| D2 | D1 settings, no alarm (the 60 s limit wakes), then power key, plug, touch (fingerprint: HAL #130 pending, skip) | sleep length vs net (30 s alarm / 60 s limit / 120 s PMIC), `pm_wakeup_irq` | 5 of 5 per source; a PMIC reset = that source failed | 5 wakes per source, about 30 min | owner |

Number rules of `sleep-check.sh` (PR 847, #256; the phone's shell is 32-bit):
the phone script refuses (exit 2) minutes that are not digits, have a
leading zero or more than 6 digits; the cable-in guard also needs a usable
`ro.boot.doha.timeout` (at most 8 digits, no leading zero) and refuses
otherwise.

Timer deadline and robustness of `sleep-check.sh --wifi` (#232, backlog
783a, review comment 18651): right after the unplug (and the after-unplug
hook) it reads `androidboot.doha.timeout` and the phone's `/proc/uptime`
and needs `window + 70 s (alarm rounding, phone's end) + SLEEP_END_MARGIN +
PULL_MARGIN (300 s)` before `timeout - 5 s - uptime`. If that doesn't fit it
shortens the window (printed as `WARN: shortening`; the verdict reads the
real window) down to `SLEEP_MIN_WINDOW` minutes (default 60), below that it
refuses with exit 4 and starts nothing (`p1223e-check.sh run`: "VERDICT: NOT
RUN", exit 4; reboot the image and unplug sooner). Unreadable uptime also
refuses. `SLEEP_END_MARGIN` must be digits and is capped at 300 s. The phone
script releases a stale `sleep256` wake lock at start, and resets the
`dumpsys battery unplug` fake on TERM/INT/abort too. Host adb calls at the end
(log pull, `wake_unlock`, phone script start) have timeouts, so a Wi-Fi drop
can't hang the script with `sleep256` held. Pulled logs of an earlier run
with the same name are moved to `sleep256.stale-*`. An empty or non-numeric
boottime/monotonic in the stats files gives INCONCLUSIVE (`recompute` rc 3,
`p1223e-check.sh verdict` rc 3), never "100 % asleep".

Wake locks and timing of the R1 run (#232, p1223e2-r1 was INVALID): `ready`
takes the wake lock `p1223e-ready` over TCP (to prove the session, and so the
phone doesn't drop into s2idle before the unplug). Held through the window it
kept p1223e2-r1 awake for all 100 minutes (suspend_stats `success` 0,
`/sys/power/wake_lock` "adbwifi p1223e-ready"). `run` now has sleep-check.sh
call `p1223e-check.sh unplugged` once the cable is gone and before the phone
script starts (`SLEEP_AFTER_UNPLUG`): it writes `p1223e-ready` (and a stale
`sleep256`) to `/sys/power/wake_unlock`, reads `/sys/power/wake_lock` back
and refuses to start the window (exit 3, "ABORT: wake lock(s) of ours still
held") while one of ours is there. `adbwifi` is allowed: doha-adbwifi holds
it only while an adb TCP session is open and dropped it 61 s after the host
disconnected in p1223e2-r1 (dmesg 2428 s, window start 2367 s); `finish`
prints when it let go, from the pulled dmesg. The end is timed by the phone,
not the host clock: the phone script's alarm rounds up to the minute and its
`done` line came about 60 s after the host's planned end, and sleep-check.sh's
done-line check matched every line (unquoted `adb shell grep`, fixed), so
the first pull had no end-stats. `finish` polls the phone until its log has
the `done` line, bounded by the bring-up timer (phone boottime < timeout -
60 s), pulls again and releases `sleep256`. `finish` first runs `adb connect` (5 tries)
and refuses (exit 2, no poll, pull or `wake_unlock`) unless the phone at the
address reports the test unit's serial; `run` skips `finish` when sleep-check.sh
exits 2 (another phone answered). The host reconnects only at the planned end
plus `SLEEP_END_MARGIN` (default 120 s): the phone's window ends at the next
whole minute after start + minutes (up to 60 s past the host's planned end) and
its `done` line follows, and an earlier connect (p1223e2-r1 reconnected at the
planned end, about 60 s before the `done` line) keeps WoWLAN and adbwifi awake
for that last stretch, so the asleep figure was understated. The phone clock is not synced
(p1223e2-r1: 9724 s behind the host in epoch time, about 2 h 42 min; the
phone shows CET, the host UTC): `unplugged` and `finish` log `phone - host`
to `<tag>/p1223e/clock.txt`. Phone log times are phone clock.

Order: R1, A, B-a, B-b, C, D1, D2. `p1223e-check.sh` (master) covers only R1;
the other rows use `deepsleep-check.sh` (so far only on branch `deepsleep-232`,
not on master: merge or cherry-pick it before the run), `doha_cycles.sh` and by-hand steps. No D without a passing B. Only A, B-a
and the `snap`/`set` parts work cable in.

The alarm of `sleep-check.sh` is silent by construction (ringtone empty,
no vibration, read back and refused otherwise); no volume is touched. The
script never writes `wakealarm` or opens `/dev/rtc0`, so the bring-up timer
stays armed. Do not write `wakealarm` for the B/C/D cycles either: use
`doha_cycles.sh <n>,<s>` (`debug.doha.cycles`), which keeps the timer deadline armed. The old `u195-cycles.sh` is retired and refuses to run. After a run:
`adb shell cat /sys/fs/pstore/console-ramoops-0` from LineageOS at once
(only one boot is kept), then `doha_return.sh`.

Pass thresholds. R1 (everything compiled in, all gates 0) must match the
earlier gates-off runs, otherwise the always-on parts 0179/0182 broke
something:
- p1222c-sleep (105 min, Wi-Fi, cable out, 2026-12-19): window 6374 s,
  asleep 6280 s (99 %), 25 suspends, wake IRQ 104 (RTC), Wi-Fi adb up at
  every alarm, no `firmware crashed`.
  The 25 split into 10 health HAL chores (every 601 s), 14 AlarmManager
  alarms and the end alarm, see
  [R1 cable-out](#r1-cable-out-where-the-25-suspends-come-from-232-desk-2026-12-24).
- Plan pass: asleep at least 90 % (plan step 1 asks 90, step 2 95 %),
  Doze deep IDLE within a few minutes of screen off (p1221z: 2.5 min) with
  a maintenance exit at about 60 min, alarm on time, every wake has a
  `pm_wakeup_irq`. Stop and file a ticket: asleep under 50 %, or a wake
  source more than once a minute. BT-on comparison run p334b-bt-on:
  98.5 % asleep, 26 suspends.
- 0179 stage A: all `stageA` lines PASS (MPM bound and counting, CPU PM
  domains initialised, power key input, charger online, watchdog0 = APSS,
  cpuidle state1, qcom_stats readable).
- B-a: PMIC reset within 60 +15 s of the last feed; B-b: reset by the PMIC,
  not by the timer, in a suspend without alarm.
- C: woke by the alarm at 30 s (+-5 s) in 10 of 10 suspends, `fail` 0, an
  `mpm: sleep` line per suspend; D1: `power-domain-system` usage up in at
  least 8 of 10 with 0 hangs.

Revert: nothing is persistent and the image is never flashed. Parameters
are lost at reboot. **Do not leave with plain `adb reboot`**: it lands on
slot A and LineageOS hangs on the mainline `/data`. Leave with the
bring-up timer, the PMIC watchdog, the power key held about 10 s, or
`mainline/android/test-boot.sh restart <imagedir>` / `doha_return.sh` (as
root, on the phone), which return to LineageOS with the userdata wipe. The
previous image is `p1223d`, boot it with `fastboot boot` again. Order of
runs and stop rules: the table above. Leave the phone on LineageOS at the end
and follow `CLAUDE.md`'s mobile-data steps after any wipe.

## R1 cable-in: 60 s wakes (#232, desk 2026-12-24)

R1 cable in (tag `p1227-r1`, #232 comment 20433) logged 120 suspends in
6313 s, about one per 60 s, where the R1 brief expected about 25, and was
asleep 94.7 % instead of 98.5 %. **Cause, settled from the logs: the health
HAL's periodic wake alarm, which runs every 60 s whenever a charger is
online.** Not the kernel, not the test script, not the charger IRQs. It is
stock Android behaviour, so the R1 brief's "suspends near 25" (taken from
the cable-out run p1222c-sleep) doesn't apply cable in.

Evidence (`~/doha/mainline/logs/p1227-r1-sleep/sleep256/`):
- Every wake was the RTC alarm IRQ, with an epoll `[timerfd]` wakeup source
  active. `dmesg.txt` has 121 `PM: Triggering wakeup from IRQ 104` lines
  and no other IRQ. IRQ 104 is `pm8xxx_rtc_alarm`: `start-irq.txt` 6,
  `end-irq.txt` 126. In `start-wakeup.txt`/`end-wakeup.txt` one `[timerfd]`
  source went from `wakeup=6` to `wakeup=126` (exactly the 120 wakes), and
  `1c40000.spmi:pmic@0:rtc@6000` from `event=6` to `event=126`.
- The health HAL is the first thing to run after every resume, within
  about 4 ms:
  ```
  [ 1127.892540] PM: suspend exit
  [ 1127.896087] healthd: battery l=95 v=4328 t=23.4 h=2 st=4 c=0 chg=u
  [ 1127.946882] sleep256: awake: suspends 13 boottime 1649 irq 104; wakealarm on resume 4368052 (since_epoch 4367752), re-armed +300, reads 4368052
  ```
  `chg=u` = USB charger online. `dmesg.txt` has 126 `healthd: battery`
  lines over the whole boot.
- The period is exactly 60 s of boottime, not wall-clock aligned: in
  `log.txt` 102 of the 114 `awake:` lines are at `hh:mm:23`, boottime
  1589, 1649, 1709, ... The other 12 (`18:00:01`, `18:34:01`, `17:56:42`,
  ...) are Android alarms: `end-alarm.txt` "Top Alarms" counts about 20
  AlarmManager wakeups (settings, DeskClock, `android`), far fewer than 120,
  so AlarmManager's own timerfd is not the 60 s one.
- The script's alarm never fired: every `awake:` line reads the wakealarm
  as `since_epoch + 300` on resume (still pending, e.g. `4368052` with
  `since_epoch 4367752`), never empty. It re-arms +300 after each resume, so
  with a wake every 60 s its alarm keeps moving ahead. The RTC core keeps
  the sysfs `wakealarm` (`aie_timer`) and alarmtimer's timer in one queue
  and programs the hardware for the earlier one: `alarmtimer_suspend()`
  calls `rtc_timer_start()` with the nearest `CLOCK_*_ALARM` expiry
  (`kernel/time/alarmtimer.c` in `~/android/doha-mainline-kernel-p1227k`,
  around line 286). So the IRQ is the RTC's, the reason is a userspace
  alarm timer, and `wakealarm` reads back unchanged.
- Source: the image ships `android.hardware.health-service.example`
  (`device.mk`, generic AOSP HALs), whose `main.cpp` calls
  `InitHealthdConfig()` with the defaults, `Health::OnInit` copies them
  unchanged. In `hardware/interfaces/health/utils/libhealthloop/`:
  `utils.cpp` has `DEFAULT_PERIODIC_CHORES_INTERVAL_FAST (60 * 1)` and
  `..._SLOW (60 * 10)`. `HealthLoop.cpp` makes the fd with
  `timerfd_create(CLOCK_BOOTTIME_ALARM, TFD_NONBLOCK)`, registers it with
  `EPOLLWAKEUP` (hence the `[timerfd]` wakeup source, named after the
  file), and `AdjustWakealarmPeriods()` picks `charger_online ? fast :
  slow`. `system/core/healthd/include/healthd/healthd.h`: the fast interval
  "is used while the device is not in suspend, or in suspend and connected
  to a charger (to watch for battery overheat due to charging). The default
  value is 60 (1 minute)"; the slow one (600 s) applies in suspend without
  a charger. Upstream copy: [healthd.h](https://android.googlesource.com/platform/system/core/+/ad54cfed4516292654c997910839153264ae00a0/healthd/healthd.h).
  Device trees can override it (`BOARD_PERIODIC_CHORES_INTERVAL_FAST/SLOW`
  in the old healthd; [an old CAF commit](https://gitlab.e.foundation/e/os/android_system_core/-/commit/1f1a6fdac88650c135b1f113330e5c47d85c25e5)
  argues the Qualcomm PMIC's own interrupts make the suspend wake
  unnecessary).
- The asleep share matches: 332 s awake over 120 wakes is about 2.8 s per
  wake (the 2 s `suspend.post_resume_min_stay_awake_time_millis` plus
  suspend/resume), so with a wake every 60 s the ceiling is about
  57.2/60 = 95 %. R1 got 94.7 %. Cable out (p1222c-sleep) the same cost
  over 25 wakes gave 99 %.
- The c620 dry run of the same boot (`p1227-r1/c620/DONE`: `success ... +6`
  in a 300 s hold) fits the same 60 s period.

Ruled out:
- Test script (`sleep-check.sh --cable-in`): its `ci_window` loop only
  polls `suspend_stats/success` and arms +300 (`ci_arm 300`). It has no 60 s
  sleep or charger poll, and its alarm was still pending at every resume
  (above). Not a script bug. (The two script bugs found in R1, the
  10-digit `since_epoch` check and `start-gauge.txt` vs `startgauge.txt`,
  are separate; branch `sleep-script-fixes-990`.)
- Charger or PMIC IRQs: none of the 121 wakes was anything but IRQ 104.
  `pmi632-charger` and `pmi632-battery` have `wakeup=0` at both ends. The
  `pm-adc5` count went up 1303 because the HAL reads voltage and
  temperature at each wake, a result of the wakes, not their cause.
- Wi-Fi, modem, remoteproc: `c800000.wifi`, `6080000.remoteproc`,
  `ab00000.remoteproc` and `b300000.remoteproc` stay at `wakeup=0`. The
  `WLAN_CE_2/3` counts went up about 11000 each, which is traffic while
  awake, not a wake: no WLAN IRQ in `PM: Triggering wakeup`.
- A held wake lock: that would block suspend, not end one every 60 s. The
  window had `fail 3` (`end-stats.txt`), e.g. the immediate `suspend exit`
  at dmesg 1143.09, which is minor.

What it means for the plan:
- Cable in, the floor is one wake per minute while the default health HAL
  runs: expect about `window/60 + Android alarms` suspends (105 min: about
  120) and at most about 95 % asleep. Judge cable-in R1 by "every wake is
  IRQ 104 with `[timerfd]` and a `healthd:` line right after, no other wake
  IRQ, asleep at least 90 %", not by 25 suspends. The 25-suspend and 98.5 %
  figures stay cable-out numbers. The p1223e-check.sh verdict scales
  the expected suspend count by mode (cable in: `window/60`, 0.8x-1.2x, and
  asleep at least 90 %; #232, PR "cable-in sleep verdict").
- To get cable-out-like wake rates with the cable in, the image would need
  its own health HAL with `periodic_chores_interval_fast` raised or -1
  (charger overheat watch then relies on the PMIC/charger driver). Not
  proposed for R1: the cable-out run measures the real case.

The one measurement that settles which fd it is (read-only, about a second,
any cable-in boot of the image, adb root):
```
p=$(pidof android.hardware.health-service.example)
for f in /proc/$p/fd/*; do [ "$(readlink $f)" = "anon_inode:[timerfd]" ] && cat /proc/$p/fdinfo/${f##*/}; done
```
Expected: `clockid: 9` (`CLOCK_BOOTTIME_ALARM`) and `it_interval: (60, 0)`
with the cable in. A cable-out run should show `(600, 0)` and about one
healthd wake per 10 minutes. If the interval is not 60 or the fd isn't
there, this section is wrong and the `[timerfd]` belongs to another process
(same loop over `/proc/*/fdinfo`).

## R1 cable-out: where the 25 suspends come from (#232, desk 2026-12-24)

Question (backlog 996): are the 25 suspends of p1222c-sleep (6374 s, cable
out) a derived number or just 6374/255? **Derived: 10 health HAL chores plus
15 Android alarms.** The data separates the sources; the cable-out bar in
`p1223e-check.sh` is now `window/600 + 15 x window/6374` instead of "25
scaled".

Method (`~/doha/mainline/logs/p1222c-sleep/sleep256/dmesg.txt`): every
`Timekeeping suspended for N seconds` line (nonzero N) is time spent in
s2idle. Adding them up gives boottime at each `PM: Triggering wakeup from
IRQ 104` line (monotonic stamp + sleep so far). The sum is 6280.4 s, the
logged `asleep 6280 s`, and the computed boottimes match the script's `awake:`
lines (2542 vs 2543, 3256 vs 3258, 3644 vs 3645, 6736 vs 6738).
(33 nonzero lines, 25 wakes: the extra 8 are runs of two or three such lines
in a row, e.g. 32.5 + 15.7 + 550.3 s before the wake at boottime 1583, one
wake in total.) Wall time = boottime + 18:13:22.7
(wake 1), which matches the `android.system.suspend-service` "Unknown/empty
wakeup reason" line in `logcat.txt` for each of the 25 (to the second), plus
two suspends that failed at once (18:12:09, 19:25:48; `end-stats.txt` `fail 2`).

The 25 wakes, boottime (s) and wall time:
```
 457 18:13:22  533 18:14:38   982 18:22:07  1583 18:32:08  1869 18:36:54
2184 18:42:09 2542 18:48:07  2785 18:52:10  3256 19:00:01  3386 19:02:11
3644 19:06:29 3670 19:06:55  3987 19:12:12  4134 19:14:39  4435 19:19:40
4588 19:22:13 4796 19:25:41  4936 19:28:01  5189 19:32:14  5471 19:36:56
5524 19:37:49 5790 19:42:15  6391 19:52:16  6610 19:55:55  6736 19:58:01
```
- **Health HAL, 10 wakes**: 982, 1583, 2184, 2785, 3386, 3987, 4588, 5189,
  5790, 6391 (18:22:07, 18:32:08, ... 19:52:16). The spacing is 601 s each time
  (600 s timer plus about 1 s of RTC second rounding per suspend), the train
  starts 601 s after the unplug (`healthd: battery ... chg=` at dmesg 381 s:
  `AdjustWakealarmPeriods(false)` re-arms the timerfd to the slow interval,
  `it_value` = 600 s from then). That is `DEFAULT_PERIODIC_CHORES_INTERVAL_SLOW
  (60 * 10)` of the cable-in section, working as read from source. No other
  source has a 601 s period, so 10 is not a coincidence with 25.
- **End alarm, 1 wake**: 6736 (19:58:01), the DeskClock alarm the script sets
  (`alarm 19:58`, `alarm time reached, boottime 6738`). It is an AlarmManager
  alarm (`com.android.deskclock`, `change_state`), not the RTC `wakealarm`:
  the cable-out script does not write `wakealarm` (see the pass thresholds).
- **AlarmManager, 14 wakes**: everything else. `end-alarm.txt` minus
  `start-alarm.txt` ("Alarm Stats", wakeups per uid): android 11-3 = 8,
  networkstack 4-1 = 3, settings 1-0, deskclock 3-0, calendar 1-1, so
  **15 wakeup alarms delivered, which is the 14 plus the end alarm**
  (exact match). By name ("Top Alarms"): `DeviceIdleController.light` 4,
  `.deep` 3 (Doze steps), `DhcpClient.wlan0.RENEW` 3 (logcat `DhcpClient`
  at 18:36:54, 19:06:55, 19:36:56: every 30 min, hence `W/1800`),
  `com.android.settings.battery.action.PERIODIC_JOB_UPDATE` 1 (19:00:01,
  `BatteryUsageDataLoader` in logcat), deskclock `indicator` and
  `change_state`. The two 73 s wakes at the start (457, 533) fit Doze
  light-idle steps after screen off (wake 533 shows `device_idle` lines in
  logcat; wake 457 is the script's own start); the later ones are irregular
  (24 to 468 s apart).
- Script: the cable-out script arms no RTC alarm of its own.

Cross-checks on the other cable-out runs, same dmesg arithmetic
(`~/doha/mainline/logs/`): p334b-bt-on (26 suspends in 6370 s) has the same
train (769, 1370, 1971, 2571, 3172, 3773, 4374, 4975, 5576, 6177: 10 wakes,
601 s apart) plus 16 others; p1219w-c-sleep (34 suspends in 6348 s, earlier
image) has 10 (964, 1565 ... 6374) plus 24 others, with bursts (4116, 4146,
4152; 4778-4785) that look like app work, not a periodic source. So the HAL
part is stable at `window/600` (10 in 6374 s), the Android alarm part was 15
in p1222c, 16 in p334b-bt-on and 24 in p1219w-c.

The bar (`p1223e-check.sh verdict`, cable out):
- expected suspends = `window/600` (health HAL) + `15 x window/6374`
  (Android alarms, env `HAL_PERIOD`, `ANDROID_ALARMS`); 26 for the 6374 s
  window, 43 for 3 h. WARN below 0.8x the HAL part (the 600 s chore is not
  firing: check it is not a better HAL config before calling it a fault) or
  above 1.5x the sum (38 for 6374 s; the old bar let up to 50 pass; p1219w-c's
  34 still passes). Asleep stays over 98.5 %.
- The count is the same as the old "25 scaled" for the 105 min run (26 vs
  25), so a passing run looks the same. What changes: other window lengths,
  and a run that has no health HAL chores (e.g. an image with the chores
  turned off) now reads as a WARN with the reason named.
- Not separable from these logs: which of the 14 Android alarms came from
  which Doze step beyond the names above (`dumpsys alarm` gives counts per
  tag, not times), and whether the Android part scales linearly with the
  window (Doze maintenance windows get longer, so a 3 h run may have
  relatively fewer). The factor 15 per 6374 s is two runs, not a law.

## Kernel: DPM watchdog (#232, backlog 517)

p1223g-1 hung inside s2idle with nothing to bring it back. Android images
now carry `CONFIG_DPM_WATCHDOG=y` (`config-android.fragment`, next to
`PM_DEBUG`; it also needs `PSTORE` from `config-doha.fragment` and `EXPERT`):
timeout 60 s, warning 30 s. A suspend or resume callback of any device that
does not return in 60 s prints a stack trace at 30 s and panics at 60 s, and
`panic=10` reboots the phone (to LineageOS on a timer image). After the reboot read
`/sys/fs/pstore/console-ramoops-0` for `DPM watchdog`. It is on by default
because it is the safety net; the cost is that a callback that is only slow
(over 30 s) logs a warning and over 60 s panics. It does not cover a hang in
the s2idle loop itself or a stalled bus. Not yet built or run on the phone;
`olddefconfig` on the p1223h `.config` (v7.4) keeps all four symbols and
changes nothing else. First image with it is the one of backlog item 525.

## p1223g-1: phone gone during the RTC-wake cycles (#87, #212, desk analysis 2026-12-22)

What happened (#87 comment 15404): image p1223g-enforcing-adbkey
(`doha.timeout=1800`, `panic=10`) booted at 18:00:40. At uptime 247 s
(18:04:47) a detached script (`~/doha/mainline/logs/p1223g-1/cycles.sh`)
set `sys.usb.config none` and started 4 s RTC-wake cycles, to stop at
uptime 1400 s, restore USB adb and re-arm the timer. The host saw the
USB disconnect at 18:04:47 and **no activity at all on port 1-2
afterwards** (no enumeration, no error -71 as in the p1215b port wedge).
Nothing on USB at 18:44.

How the two alarm writers interact (timer = `doha_timeout.sh` of master
34824df, the p1223g product):
- The timer arms `+left` and blocks in `dd if=/dev/rtc0`, which returns
  only on an RTC interrupt. It re-arms after *every* return, so when a
  test overwrites the alarm with a shorter one (the script's `echo 0;
  echo +4` each cycle), the timer re-arms its deadline after that alarm
  fires (selftest `rearm_log`). A bare `echo 0` with no new value, or an
  alarm that fired while nobody re-armed before the next suspend, leaves
  `dd` blocked for good: no alarm, no timer, also on an awake phone.
  While the phone is in s2idle the timer cannot run at all; it only
  ever runs after something wakes the phone.
- The cycle script re-armed its own +4 s every cycle (disarming the
  timer each time) and the deadline only at the end. With both scripts
  alive, every pair of writes leaves some alarm armed (a racing second
  `+N` gets `-EBUSY` and the earlier one stays), so this alone does not
  lose the alarm. It does if the script dies between `echo 0` and
  `echo +4`, e.g. killed with adbd's cgroup when `sys.usb.config none`
  stops adbd (likely for an adb-shell child even with `setsid nohup`;
  not checked), or if both lose the re-suspend race after a wake
  (unlikely with the 2 s `post_resume_min_stay_awake_time_millis`).
- Clock: `/proc/uptime` is CLOCK_BOOTTIME, it counts suspended time. So
  "uptime 1400" was 1153 s of wall time after the start: **18:24:00**,
  when USB adb should have come back. The timer's deadline (also
  BOOTTIME) was ~18:30:45; the script's end re-arm (`+1815-up`) ~18:31.

Verdict: (a) "still cycling, back later" is ruled out: both the
script's own end (18:24) and the timer (18:31, then ~1-3 min to
LineageOS) passed with nothing on USB. No reboot happened either: a
panic reboots after 10 s and a hard lockup while awake bites qcom_wdt,
and either would have shown LineageOS (or download mode, 05c6) on USB.
So the phone is stuck inside system suspend, where nothing is armed to
get it out: `qcom_wdt` is stopped in suspend, `CONFIG_DPM_WATCHDOG` and
the lockup detectors are off, and the timer is a frozen user task.
Most likely (c): a hang in the s2idle entry or resume path on the first
real s2idle of this kernel (p1223f + 0226, which reparents the
VFE/CPP GDSCs under camss_top, exactly what the test was for, with the
USB gadget torn down). Less likely (b): asleep in s2idle with no alarm
armed. To tell them apart: a short power-key press wakes (b) (screen
on), does nothing on (c). Then hold power + volume down to fastboot,
`fastboot boot` the same p1223g boot.img (keeps `/data` and pstore),
read `/sys/fs/pstore/console-ramoops-0` (last lines: `PM: suspend
entry`, a device callback, or a resume) and `/data/local/tmp/cyc.log`
(how many cycles ran), then `doha_return.sh`.

Fix for the cycle procedure:
1. Every arm writes `min(cycle wake, deadline - now)` as one
   `echo 0; echo +N` pair, deadline = `ro.boot.doha.timeout` minus
   `/proc/uptime` (BOOTTIME, a few s earlier than the timer's own, so
   safe). Never a bare `echo 0`. A `trap` on EXIT/TERM/INT re-arms
   `deadline - now` (SIGKILL can't be trapped, hence 2).
2. Don't run it as a child of adbd when the script turns USB off:
   start it from an init service of the test rc, or move it out of
   adbd's cgroup first (`echo $$ > /sys/fs/cgroup/cgroup.procs`), and
   log its first cycle to kmsg so pstore shows it ran.
3. A net for hangs inside suspend, which no RTC alarm can cover:
   `CONFIG_DPM_WATCHDOG=y` (timeout 60 s) in test kernels, so a device
   suspend/resume callback that hangs panics and `panic=10` reboots to
   LineageOS with the log in pstore. A hang in the s2idle loop itself
   or a stalled bus still needs the power key; for that, a test-only
   option to keep qcom_wdt running in s2idle (cycles shorter than its
   timeout) would be next.
4. The first s2idle of a kernel with a new power-domain patch runs
   with the owner at hand (or with the cable out and him told), not
   unattended with USB off.

Tool replacing `cycles.sh` (#232, backlog 516; edit-only, never built:
**needs image test**): `doha_cycles.sh`
(`mainline/android/device/motorola/amogus_doha_mainline/rootdir/test/`,
installed as `/vendor/bin/doha_cycles.sh` by `device-test.mk`). Start it
from the `doha_cycles` init service of `doha-test.rc`, not an adb child:
`adb shell setprop debug.doha.cycles 20,4` (N,WAKE). Rules 1, 2 and 4 are
built in: every arm is one `echo 0; echo +M` pair, M = min(WAKE, timer
deadline - uptime - 5 s), at least 1; EXIT/TERM/INT re-arm the deadline;
no timer (`ro.boot.doha.timeout`) means it refuses to run; first cycle
and end go to kmsg (`doha_cycles: ...`) and `/data/local/tmp/cyc.log`;
stops at N, the deadline or `debug.doha.timeout_stop=1`. USB stays on.
Turning the gadget off is opt-in and is refused unless
`debug.doha.owner_present=1` (the owner is at hand: rule 4, whatever the
kernel). `DOHA_CYCLES_USB=off` (environment of the run) only sets
`sys.usb.config none`, which Android reverts within ~10 s with a cable
in. For a run with the cable in (the PR 672 camera loop, p1229-1:
without it nothing suspended, "no suspend in 30s") use
`setprop debug.doha.cycles_usb udc` before `debug.doha.cycles` (or
`DOHA_CYCLES_USB=udc`; backlog 1009): `adb_enabled 0` once,
`soft_connect disconnect` before every cycle, `dmesg -w` into
`/data/local/tmp/cyc-dmesg.txt`, and at every exit (end, deadline,
SIGTERM/INT; after the deadline re-arm) `soft_connect connect` and
`adb_enabled 1`. adb is gone during the run: read the logs after it, or
after the timer returns the phone. Default (property empty) is unchanged. Host test: `tests/doha-cycles-selftest.sh` (fake RTC that records
every write, fake clock and suspend_stats). Phone steps are item 525 in
the backlog. Rule 3 (DPM watchdog) is not part of this tool.

Review of PR 606 (#232): the timer and the tool share the one wakealarm,
and the first version still lost cycle alarms. Fixed on both sides:
- Timer clobbering a cycle alarm (blocker): after a cycle alarm woke both,
  the timer's `echo 0; echo +left` could land after the tool's arm, and
  the phone suspended with only the timer's deadline armed. Now the timer
  never overwrites an earlier pending alarm: `arm()` reads `wakealarm`
  (sysfs shows the pending alarm in rtc0 seconds, empty when none) and
  rtc0's `since_epoch` (not `date`: since #201 rtc0 counts from PMIC
  power-on, not wall time). A pending alarm between now and the deadline
  is kept; an empty one gets `+left` alone, with no `echo 0` first, so if
  the tool arms in between, the kernel answers the second write with
  EBUSY and the earlier alarm stays. Only a pending alarm later than the
  deadline, in the past or unreadable is replaced by `0` + `+left`.
- An alarm left at 0 (SIGKILL between the tool's `echo 0` and `echo +M`):
  the timer now waits for the interrupt with `timeout 60 dd ...` (toybox
  `timeout` is in `/system/bin`, toybox `Android.bp` symlinks). So an
  awake phone re-checks and re-arms at least once a minute instead of
  blocking in `dd` for good. The deadline still comes from
  `/proc/uptime`. The tool reads `wakealarm` back after each arm
  (expects rtc0 now + M) and retries once. If the timer slipped in
  between, its `+M` got EBUSY. If the alarm still doesn't hold, it stops
  (exit 4) and re-arms the deadline. It only releases its wakelock after
  a verified arm: if not even the deadline arm holds, `doha_cycles` stays
  held, so the phone stays awake until the timer's bounded wait re-arms.
  A kernel wakelock also outlives a SIGKILL of the tool, which is what
  keeps the phone awake for the timer in the kill case.
- Known window (backlog 551, not closed): the timer keeps a pending
  alarm in `arm()` and only then opens `/dev/rtc0` in `dd`. If that kept
  alarm falls due between the two, the interrupt is gone before `dd`
  reads, and a phone that suspends then has no alarm; it sleeps until
  another wake source or the 60 s `timeout` ends the `dd`. The window is
  the fork and open of `timeout` + `dd` (milliseconds) and needs a cycle
  alarm that is due within those milliseconds. Re-reading `wakealarm`
  just before the wait only moves the window, since `dd` blocks and
  can't be checked once it runs; closing it needs `dd` opened before
  `arm()` (a restructure of the only thing that returns a hung phone).
  So it is accepted: the loss is one missed cycle wake, bounded by 60 s,
  and the deadline is still /proc/uptime.
- The selftest hang (>5 min in review): the old fake wakealarm was a FIFO
  drained by `while :; do cat fifo; done`. Killing that loop left one
  blocked `cat` per case, holding the test's stdout/stderr open, so a
  caller reading through a pipe never got EOF. The fake is now a
  synchronous command (`DOHA_*_RTCW` hook, models EBUSY, logs every write
  with its writer), every case is bounded (30 s, then the case's process
  tree is killed and the case fails), and new cases run the real
  `doha_timeout.sh` next to the tool on one fake wakealarm. Both orders
  after a wake, the timer arming between the tool's `0` and `+M`, and the
  tool SIGKILLed after its `0`: every suspend ends at the +WAKE cycle
  alarm, never at the deadline, never with no alarm. With the old timer
  `arm()`, these cases fail (the second suspend runs to the deadline).
  `doha-timeout-selftest.sh` has cases for keep, replace and the bounded
  wait.

## Recovery after a lost phone: why /data was unreadable (p1223g-1, backlog 528)

Desk read of `~/doha/mainline/logs/p1223g-1/recovery/` (`logcat-kernel.gz`,
`reason.txt`) and #87 comments 15404 and 15537, 2026-12-22. Nothing was run
on the phone.

What happened: the 0226 cycle test (`cycles.sh`, USB off) never came back
on USB. Later a LineageOS boot (slot A) stuck on its boot animation, then
`fastboot boot` of the same mainline image came up with `/data` unmounted
and `adb root` refused, so `/data/local/tmp/cyc.log` was lost to us.

### Why /data was not mounted

Decisive lines of the recovery boot (all from init's `mount_all --late`):

```
fsck.f2fs: Info: checkpoint stop reason: shutdown(1)
fsck.f2fs: Invalid CP CRC offset: 0   (twice, both checkpoint packs)
fsck.f2fs: [f2fs_do_mount:4120] Can't find valid checkpoint
F2FS-fs (mmcblk0p80): Failed to get valid F2FS checkpoint
init: [libfs_mgr] __mount(source=/dev/block/by-name/userdata,target=/data,type=f2fs)=-1: Structure needs cleaning
init: [libfs_mgr] Failed to mount an un-encryptable, interrupted, or wiped partition on /dev/block/by-name/userdata ...
init: Command 'mount_all --late' ... failed: queue_fs_event() failed: Invalid code: -1
```

So the f2fs superblock is intact (features `encrypt extra_attr
project_quota quota verity`, 50887 MB) but both checkpoint packs are
zeroes. Nothing else is wrong: `/metadata` mounted fine, no vold, keymint
or fscrypt error, and no key problem (init never got as far as keys).
After the failed mount init ran every `post-fs-data` command on the
read-only mount point (`mkdir /data/...: Read-only file system`) and
logged `init_user0_failed`, which is the "/data not mounted" path.

Was it LineageOS's partial boot? Most likely not. LineageOS's FBE setup
only writes keys and directories into a mounted `/data`; it never zeroes
checkpoint packs. The pattern "superblock present, `stop reason:
shutdown(1)`, checkpoints zero" is what `doha_return.sh` leaves (PR 553):
`f2fs_io shutdown 2` (that is where `shutdown(1)` comes from; f2fs records
it in the superblock), then `dd` of 64 MiB of zeroes over the start of
userdata. The script's own readback only checks blocks 0-1, and in p1223f-1
it assumed nothing could bring the superblock back. Here the superblock
did come back (the shutdown's stop-reason write evidently landed after the
zeroes, or f2fs rewrote it) while the checkpoints stayed zero. The most
likely chain: the bring-up timer (`doha.timeout=1800`, re-armed by
`cycles.sh` at uptime ~1815 s, ~18:31) woke the phone from s2idle, ran
`doha_return`, wiped `/data` and reset it (`reboot,hardware_reset` is
the reason a sysrq reset gives); the phone then booted slot A. That would
also mean the phone was not hung at all and the "cycle log" was wiped by
design (the sleep section above says the same: pull logs before the
return, the timer wipes `/data` when it fires). Not proven: pstore of the
reset boot was overwritten by the two boots since (`console-ramoops-0`
absent in the recovery boot), so no `doha_return:` kmsg line survives.

LineageOS's stuck boot animation is then the same fault seen from the
other side, not its cause: a superblock that is valid but a checkpoint
that is not gives `EUCLEAN` ("Structure needs cleaning"), and fs_mgr's
"format if wiped" path (`formattable` is set in both fstabs) did not run
for it here; with no superblock at all it formats, as after `fastboot
erase userdata`. (Confirmed from the source, backlog 556: after a failed
mount `fs_mgr.cpp:1713` sets `wiped = partition_wiped(blk_device)`, and
libcutils `partition_utils.cpp:42-68` calls a partition wiped only when
its first 4096 bytes are all `0x00` or all `0xff`; a format follows only
for a `formattable` entry whose mount failed. Block 1, the backup
superblock, is not looked at; the kernel would mount from it, so it must
go too.) What the
mainline image does with it is exactly what the log shows: leaves `/data`
unmounted. `fastboot erase userdata` (or zeroing the whole first
megabytes from recovery) clears it; the bring-up timer would have wiped it
again, which does no good.

Follow-up for `doha_return.sh` (done in backlog 556, needs an image
test): the likely mechanism is in the 7.4 kernel. `f2fs_io shutdown`
records its stop reason from a workqueue (`f2fs_handle_critical_error`
-> `schedule_work(&sbi->s_error_work)` -> `f2fs_record_stop_reason` ->
`f2fs_commit_super`), and `f2fs_commit_super` writes the superblock
through the block device's page cache (`read_mapping_folio` on
`bd_mapping`, then a FUA bio). Run after the dd, it puts a whole
superblock back over the zeroes while the checkpoints stay zero, and the
old 2-block readback could miss it by running first. The script now
waits 1 s and syncs after the shutdown, zeroes blocks 2-16383 first and
blocks 0-1 last (each `conv=fsync`), reads all 64 MiB back and logs
`doha_return: verify: non-zero bytes left in blocks 0-1, 2-16383: <a> <b>`;
any non-zero byte gives `WIPE MISMATCH: ...`, one more wipe and a
`verify after retry` line, and if that fails too the reboot reason
ends in `-nowipe` and the phone reboots to the bootloader instead of slot A
(LineageOS would stick on its boot animation without USB; fastboot is visible
and `fastboot erase userdata` fixes it). Not covered then: a superblock
write after the final check. p1223j-1 hit exactly that; see the next
section for the cause and the read-only lock that closes it. (An earlier
note here said `BLKROSET` couldn't help because the kernel only warns about
bios to a read-only device (`bio_check_ro`). That is true for raw bios, but
`f2fs_commit_super` checks `f2fs_hw_is_readonly()` before it writes.)

### p1223j-1: the superblocks came back during the reboot (#232)

Desk read, 2026-12-22, of `~/doha/mainline/logs/p1223j-1/recovery/userdata-64M.od`
(LineageOS recovery's `od` of userdata's first 64 MiB after the return;
PR 632's wipe: blocks 2-16383 first, blocks 0-1 last, all 64 MiB read back,
one retry, final check after `sync`). LineageOS stuck on its boot animation
again; `fastboot erase userdata` fixed it.

The 64 MiB are all zero except the two superblocks (0x400-0xed0 and
0x1400-0x1ed0, identical). Decoded with `struct f2fs_super_block` of the
p1223j kernel (`include/linux/f2fs_fs.h`):

| field | value |
|---|---|
| magic, version | 0xf2f52010, 1.16 |
| block_count, segment_count | 0xc6c7fb (13,027,323 x 4 KiB = 49.7 GiB), 0x6362 |
| cp_blkaddr, sit, nat, ssa, main | 0x200, 0x600, 0xa00, 0xea00, 0x14e00 |
| uuid | (left out) |
| extensions | 36 (mp, wm, og, ... so, db), hot_ext_count 1 (db) |
| version, init_version | `7.4.0-doha+` both: made by mkfs on the mainline image, never mounted by LineageOS |
| feature | 0x499: encrypt, extra_attr, project_quota, quota_ino, verity |
| encrypt_pw_salt | zero (so not `F2FS_IOC_GET_ENCRYPTION_PWSALT`'s write) |
| qf_ino[3] | 4, 5, 6 |
| s_stop_reason[32] (0xeca) | [0] = 1 (`STOP_CP_REASON_SHUTDOWN`), rest 0 |
| s_errors[16] (0xeea) | all 0 |
| crc | 0 (no `sb_checksum` feature) |

The in-memory `stop_reason[]` is loaded from disk at mount
(`super.c:5275`) and `save_stop_reason` adds 1 per stop, so the image is
the superblock after exactly one shutdown and with no recorded error: the
one our `f2fs_io shutdown 2` makes. The writer:

- `f2fs_do_shutdown(F2FS_GOING_DOWN_NOSYNC)` -> `f2fs_stop_checkpoint` ->
  `f2fs_handle_critical_error`: sets `CP_ERROR_FLAG`, `save_stop_reason`,
  `schedule_work(&sbi->s_error_work)` ("always ... asynchronous").
- `f2fs_record_error_work` -> `f2fs_record_stop_reason` ->
  `f2fs_commit_super(sbi, false)`: for block 1 then block 0,
  `read_mapping_folio(bd_mapping)`, `memcpy` of `sbi->raw_super` into the
  page-cache folio, and a `REQ_PREFLUSH|REQ_FUA` bio. It writes the whole
  in-memory superblock, whatever the disk holds by then.
- Nothing waits for that work: `sleep 1; sync` doesn't flush a workqueue;
  only `f2fs_put_super` (umount) and `f2fs_reconfigure` (remount) call
  `flush_work(&sbi->s_error_work)`. Since the reboot went to slot A and not
  to the bootloader, the script's final check still read zeroes, so the
  write landed after it, while init stopped services, synced and unmounted.
  Why the work ran that late isn't visible (no pstore of that boot was kept),
  and the fix doesn't depend on it.

Ruled out: init's own `F2FS_IOC_SHUTDOWN` (`F2FS_GOING_DOWN_FULLSYNC`,
`reboot.cpp` after `TryUmount`): `bdev_freeze` -> `f2fs_freeze` returns
`-EIO` once `CP_ERROR_FLAG` is set, so it never reaches
`f2fs_stop_checkpoint` (and would have made the count 2).
`f2fs_handle_error` (s_errors would not be 0), the pwsalt ioctl (salt is 0),
and a checkpoint (it writes the CP packs, not blocks 0-1; and
`f2fs_write_checkpoint` returns `-EIO` after a shutdown).

Fix (`doha_return.sh`, needs an image test): right after the wipe the
script runs `blockdev --setro` on userdata (and on the `/data` mount's
source device, if `/proc/mounts` names a different one, such as a dm device),
waits 1 s and only then reads the 64 MiB back. With the partition read-only,
`f2fs_hw_is_readonly()` is true, and then:

- `f2fs_commit_super` returns `-EROFS` before touching the folio (the
  only f2fs path that writes blocks 0-1: stop reason, errors, pwsalt,
  label, resize, sysfs extension list, remount recovery);
- `f2fs_write_checkpoint` returns `-EROFS` at once;
- `f2fs_handle_critical_error` doesn't even queue the work;
- our own `dd` gets `EPERM` (`blkdev_write_iter`), so a retry runs
  `blockdev --setrw` first and locks again after it.

A commit that was already past the check when the lock went on finishes
within the 1 s wait and the readback sees it (then: retry). The flag is
kernel state of that boot only, nothing on the disk; LineageOS starts
read-write. If `blockdev` is missing or `BLKROSET` doesn't stick
(`--getro` is not 1), the script logs `lock: ...`, zeroes blocks 0-1 once
more and resets through sysrq at once (losing the reboot reason, as on the
live-`/data` path), unless `/data` was unmounted (then no f2fs is left).
Kernel log lines to look for after a return: `doha_return: locked: set
read-only (BLKROSET) ...`, and possibly `f2fs_commit_super fails to record
stop_reason, err:-30`, which is the blocked write.

Not implemented, the alternative if the lock fails on hardware: write a
bootloader message to `misc` (`command` "boot-recovery", `recovery`
"recovery\n--wipe_data\n", AOSP `bootloader_message` at offset 0) and
reboot to recovery. LineageOS recovery runs `--wipe_data` from the BCB
without a prompt (`recovery.cpp`: only `--prompt_and_wipe_data` asks). It
writes the `misc` partition, which recovery itself does routinely, but it
depends on the mainline kernel passing `reboot,recovery` to Motorola's
bootloader and on which slot's recovery comes up, so it is a bigger change
than the lock.

### p1223i-1 verdict: the second "lost phone" was the same case (backlog 557)

Desk read, 2026-12-22, of `logs/p1223i-1/`, the host USB log and #87
comments 15537 and 15711. Question: did `doha_return` or the kernel hang
before the reboot (a), or did the wipe finish and the reset boot LineageOS
into a boot animation that never enumerates USB (b), as in p1223g-1?

Verdict: **(b), most likely; (a) is ruled out as far as the host can tell;
not proven.** Deciding evidence:

- `return-start.txt` 19:25:21; host `usb 1-2: USB disconnect` at 19:25:30.
  The gadget went away after 9 s, the time a normal reboot takes. A phone
  stuck in `sync()` or in the wipe keeps the gadget up until a reset
  (p1223f-1 needed the 300 s monitor and a crash-reset at 613 s).
- Host dmesg shows no USB device at all from 19:25:30 to 19:40:35: no
  fastboot, no adb, no MTP. LineageOS on its boot animation over a bad
  `/data` does not enumerate USB (the p1223g-1 case), and a LineageOS boot
  over an intact `/data` would have shown adb within a minute or so. So
  `/data` was bad, which the wipe explains.
- The owner forced fastboot with power+volume-down: the host sees
  `Fastboot doha S` at 19:40:35 (not ~19:50 as said in chat), 15 minutes
  after the return. `fastboot erase userdata` (0.222 s, `fastboot.txt`)
  then a reboot; at 19:41:12 the host sees `moto g(8) family`
  (22b8:2e81), LineageOS booted normally, 37 s later.
- Missing: `pstore-after-return.txt` is "No such file" (the forced reset and
  the LineageOS boots overwrote it), `return.out` is empty (the shell was
  gone), and nobody looked at the screen. So a crash-reset before the wipe
  finished cannot be told from a clean one; both end the same way for the
  owner.

Rule for the next time: a phone that drops USB 5-15 s after `doha_return`
and stays dark is a finished return, not a hang. Don't wait for it: force
fastboot (power+volume-down) and `fastboot erase userdata`. Read pstore
before any other boot if the cause matters.

### Why `adb root` was refused

On keyed (`-adbkey`) builds `doha-adbroot.rc` writes `/data/adbroot/enabled`
at `post-fs-data` (`ANDROID-USERSPACE.md`, "Test builds"); LineageOS's
`adbroot_service` reads that file. With `/data` unmounted both
`adb_root.rc:7` and `doha-adbroot.rc:4` failed (`mkdir() failed on
/data/adbroot: Read-only file system`), so the service stayed off and adbd
kept shell uid 2000. `ro.debuggable=0` is the normal value on these images
(`Could not set 'ro.debuggable' to '0' ... already set`) and is not what
decides; adbd itself started fine. There is no `su` for the same reason:
the root path goes through `/data`. So the root refusal is a consequence of
the unmounted `/data`, not a second fault.

### Proposal: keep the evidence readable without /data (not implemented)

1. **Cycle log to `/dev/kmsg` too.** `cycles.sh` writes every line to
   `/data/local/tmp/cyc.log` only. Also `echo "cyc: ..." > /dev/kmsg` per
   cycle (count, `success`/`fail`, uptime). It lands in the console ring
   and in pstore `console-ramoops-0` (256 KiB, enough for thousands of short
   lines), and in the suspend path's own kernel log. Read pstore from the
   next boot or from LineageOS before any further boot overwrites it:
   each boot of the image or of LineageOS replaces it, which is why the
   recovery boot had nothing.
2. **Write the log to `/metadata/doha/` as well.** `/metadata` is ext4,
   mounted in first stage, survives the userdata wipe (the script leaves it
   alone) and mounted fine in the recovery boot. A line per cycle appended
   with `sync` costs nothing. LineageOS also mounts it, so either OS can
   read it. Keep it small (rotate to the last 100 lines) and delete it in
   the next run's preflight.
3. **Pull logs before suspend, and shorten the blind window.** The runbook
   already says to pull before `doha_return`. For suspend tests add: copy
   the log over adb every N cycles while USB is still on, and arm the timer
   so it fires only after the planned end, not in the middle of the run (the
   `cycles.sh` re-arm at the end was at 1815 s; a run that overruns loses
   `/data`).
4. **Make the timer's return leave evidence.** Before wiping, `doha_return.sh`
   copies `/data/local/tmp/*.log` to `/metadata/doha/last-return/`, and the
   `doha_return:` kmsg lines go to `/metadata` as well, so the pstore ring
   being overwritten does not lose the answer to "did the timer fire?".
5. A recovery boot that finds `/data` unmounted with a valid superblock
   should say so: `adb shell dmesg | grep "Failed to get valid F2FS
   checkpoint"` first; if it matches, go straight to `fastboot erase
   userdata`, not another LineageOS attempt.

### Implemented (backlog 539): proposals 1 and 4

Desk change, needs an image test (not run on a phone):

- `doha_cycles.sh` writes each `cycle N ok|no suspend` line to `/dev/kmsg`
  too (`doha_cycles: cycle 3 ok +4 up=... success=...`), so it is in pstore
  `console-ramoops-0` next to the existing first-cycle and end lines.
- `doha_return.sh` runs `keep_logs` before it stops zygote or wipes: it
  copies `/data/local/tmp/*.log` and `*.txt` (each the last 256 KiB, 2 MiB in
  all, newest-first order not guaranteed) plus the last 256 KiB of `dmesg`
  to `/metadata/doha/NNNN-<date>/`, and keeps the 3 newest dirs. NNNN is a
  counter, not the date: the RTC can read 1970 on a mainline boot. It runs
  under `timeout 5`; any failure (no /metadata, under 4 MiB free, timeout)
  is a `doha_return: keep logs: ...` kmsg line and the wipe goes on. Worst
  case 3 x ~2.25 MiB of the 16 MiB `/metadata` ext4 (`partitions.txt` of
  the 2026-11-10 backup: 16777216 bytes), which also holds aconfig and gsi.
  The services run as `u:r:su:s0`, permissive on these images
  (`doha-test.rc`), so SELinux doesn't stop the write; `/metadata` is
  mounted rw in first stage (`fstab.doha`).
- Reading it afterwards: from the next mainline boot,
  `adb shell ls /metadata/doha` (root adb, as on all test builds). From
  LineageOS the same path works but needs root: `adb root` on the test
  builds (`-adbkey` zips), otherwise the files are `root:root` 0600/0700 dirs
  that the adb shell user can't list. A LineageOS boot does not touch
  `/metadata/doha`. `/metadata` survives `fastboot erase userdata` and the
  return wipe; only a `/metadata` format removes it. Proposals 2, 3 and 5
  stay open.

Refs #87, #232.

## Deep sleep run plan (#232, branch `deepsleep-232`, desk plan 2026-12-22)

Patches 0178-0183 (details: `deepsleep-232.md`, `drain-232.md`). Nothing
here has run on the phone. **One switch per boot, baseline first, each
run starts from a fresh `fastboot boot` of the same image** (slot A
active, bring-up timer on). Rollback is the same for every row: reboot
(or let the timer / PMIC watchdog do it). All switches are module
parameters in `/sys/module/<mod>/parameters/` and none is persistent, so
nothing needs undoing; the image never touches slot A. Keep a
`fastboot boot` image with `androidboot.doha.timeout` of at least run
minutes + 50 (14400 on the drain images). Never write `wakealarm` on a
timer image (it disarms the timer): wake by the Doze/DeskClock alarm of
`sleep-check.sh`, or by `u195-cycles.sh <n> <s> reboot` (re-boots at the
end).

**Measurements.**
- *Counters* (`deepsleep-check.sh snap`, and `sleep-check.sh` writes the
  same files per run): `/sys/kernel/debug/qcom_stats/*` (`vmin`, `vlow`,
  `xo` counts and time, APSS entries in the RPM master stats, patch 0123),
  `/sys/power/suspend_stats/{success,fail}`, `/sys/class/wakeup/*`
  (wakeup_count, total_ms), `/proc/interrupts`, per-CPU `cpuidle/state*`
  `usage`/`rejected`, `pm_genpd_summary` (`power-domain-system`).
  `pm_wakeup_irq` after each wake says which IRQ ended it.
- *Current*: `~/doha/mainline/sim-session/drain.sh start 120` (voltage
  estimate, gauge cross-check; error about +-4 to 5 mA plus 10 % at 120
  min). `charge_counter` / `capacity` from `sleep-check.sh` do NOT
  integrate suspend (patch 0208), so they cannot show a suspend-current
  gain: cross-check only over 8 h (1 % = 40 mAh).

| Run | Patch / switch | What flips it (default) | Measure | Expected (drain-232 / deepsleep-232; guesses, no measurement) | Pass / fail | Min run | Cable out? |
|---|---|---|---|---|---|---|---|
| R0 | LineageOS reference (and step 0 of `deepsleep-232.md` s.6: `grep mpm /proc/interrupts`, rpm stats on 4.14) | none | `drain.sh start 120`, counters | the number to beat; none exists yet | none; gives mA and % asleep | 120 min (480 min halves the error) | owner: unplug within 9 min, plug at printed time |
| R1 | **Baseline**: image `drain-base`-class with deepsleep patches, all gates off (0178-0183 compiled in) | none (all params 0) | `drain.sh start 120`, snap before and after | same mA as `drain-base` (0 mA delta: gates off); asleep over 95 %; vlow/vmin stay 0 | asleep under 90 %: fix wakeups first (rank 6 of drain-232), stop. Within 5 mA of R0: deep sleep not worth its risk, stop after stage A | 120 min | owner |
| A | **0179 MPM node** (no gate possible: TLMM/SPMI wait for it) | none | `deepsleep-check.sh stageA <tag>` cable in: MPM bound, its `qcom_mpm` GIC line requested and the SPMI `periph_irq` on the `mpm` chip (`/sys/kernel/irq/*/chip_name`, hwirq 86; `/proc/interrupts` never shows an `mpm` chip, see the script), watchdog0 = APSS, cpuidle `state1`, qcom_stats readable; by hand: display, touch, power key, volume, plug; then one suspend (cable out, alarm 30 s) | 0 mA; GPIO/PMIC IRQs counted as before (under TLMM and the PMIC chips; the MPM is their wakeup parent or chained parent) | all as today. Not booting, no GPIO/PMIC, or no cpuidle `state1` = MPM did not probe: stop, nothing else is testable | 10 min cable in; suspend 5 min | cable in for the checks; the one suspend needs the owner |
| B-a | **0178 PMIC watchdog**, awake | `pm8916_wdt.keep_in_suspend=60` at boot, or `deepsleep-check.sh set pm8916_wdt.keep_in_suspend=60` (0 = off); open `/dev/watchdog1`, stop feeding | reset time from the pstore reboot reason / uptime | resets 60 s after the last feed | reset within 60 +15 s. No reset = no net: no stage D without the owner holding the power key | 3 min | no |
| B-b | 0178, in suspend | same, value 60 | `deepsleep-check.sh snap` before, after the reboot read pstore | PMIC resets a suspend that has no alarm before 90 s | reset by the PMIC (not the timer) both times | 5 min | **owner** (cable out for suspend) |
| C | **0180 MPM timer + 0181/0182 RPM told** | `cpuidle_psci_domain.system_sleep=1`, `irq_qcom_mpm.wake_limit_s=60`, `pm8916_wdt.keep_in_suspend=120` (0, 0, 0); RTC alarm at 30 s | dmesg `mpm: sleep N, word W` after each resume; `power-domain-system` usage; cluster counters; `snap` diff | `mpm:` line per suspend; cluster counts as R1; mA unchanged (RPM told, XO still held); mA rise = the RPM now sleeps something wrongly | woke by the alarm at 30 s (+-5 s), 10 of 10 suspends, `fail` count 0. No `mpm:` line at all: try the 0xf011008 doorbell before D | 10 cycles (about 15 min) | **owner** |
| D1 | **0183 system state** | `system_sleep=2`, same limits; first alarm 30 s | `power-domain-system` usage up and `rejected` 0 (TZ accepts 0x42000343), APSS shutdown count in master stats, `vlow`/`vmin`; resume works | APSS shutdown count rises per suspend; `vlow` maybe; `vmin` stays 0 while RPM clocks are voted on (little gain alone) | usage up in at least 8 of 10 suspends, 0 hangs. Hang or `rejected` > 0: go back to C, record it | 10 cycles | **owner** |
| D2 | D1, wake sources | same; no alarm (the 60 s limit wakes), then power key, plug, touch, fingerprint (HAL #130 pending: skip) | sleep length vs net (30 s alarm / 60 s limit / 120 s PMIC); `pm_wakeup_irq` | each source wakes it | 5 of 5 per source; sleep length shows which net fired. A PMIC reset = that source failed | 5 wakes per source, about 30 min | **owner** (key, plug, touch) |
| E1 | **drain-clk** (kernel branch `drain-clk`, unused RPM clocks dropped after 120 s) | image `drain-clk-adbkey` + D settings; airplane mode, BT off | `clk_summary`, `vlow`/`vmin` counts, `drain.sh` | most of the 10-30 mA gain; `vlow`/`vmin` rise. Can hang the bus if a clock was needed | counts rise and `drain.sh` shows at least 10 mA below R1 (twice the error); under 5 mA = no gain; 5-10: repeat at 480 min. Hang: the bring-up timer cannot recover a bus hang: first try with the owner nearby | 120 min | **owner** |
| E2 | Wi-Fi, SIM (call), sensors, one at a time on E1 | profiles `wifi`, `radio`; sensors via the HAL | `drain.sh` profile difference, wakeups | each adds mA, none blocks `vmin` | `vmin` count still rises with the feature on; else that feature is the blocker | 60 min each | owner |
| F | Nets off: `wake_limit_s=0`, `keep_in_suspend=0` | params to 0 | `drain.sh`, 50 wakes without a miss | the real number | 50 of 50 | 120 min | owner; a missed wake needs the power key |
| G | cmdline `clk_ignore_unused`, then `pd_ignore_unused`, then `regulator_ignore_unused` removed (drain-232 s.7b), one per boot | `CMDLINE_EXTRA` repack, 3 images | boot, `clk_summary`/`pm_genpd_summary`, `drain.sh` | each frees bootloader leftovers | boots and touch/display/audio work; then as E1 | 120 min each | owner |

Order: R0 (if no number yet), R1, A, B-a, B-b, C, D1, D2, E1, E2, F, G.
Stop rules: no D without a passing B; no E1 without D; run R1's decision
rule before spending the owner's time on B to F. Only A, B-a and the
`snap`/`set` parts work cable in; every row marked owner needs the cable
out (`dwc3-link` holds the phone awake otherwise, #195).

**Risks no parameter switches off** (review 2026-12-22). Two parts are
in the image whatever the parameters say, so a fault there shows up on
every boot of a deepsleep image, R1 included:
- *0179 MPM node*: TLMM (all GPIO interrupts) and the SPMI arbiter (all
  PMIC interrupts: power key, volume, charger, RTC, temp alarm) take the
  MPM as their wakeup parent and wait for it to probe. If it doesn't, the
  power key, charger detection and GPIO IRQs (touch, sensors) are gone.
- *0182 system_pd*: both cluster domains get `system_pd` as parent, and
  `system_pd` the MPM domain. If the MPM domain is missing, the psci
  domain probe fails as a whole ("failed to create CPU PM domains"), and
  the clusters lose their idle states (more mA, not a hang).
So stage A (and R1, which runs first) must first confirm, cable in,
before anything else: the MPM driver is bound and the SPMI irq sits on its chip, "CPU
PM domain topology" initialised (a -517 defer before it is fine), the power key input exists and the
charger reports online. `deepsleep-check.sh stageA` prints these as its
first PASS/FAIL lines. Any FAIL: stop and reboot to slot A (the image is
only `fastboot boot`ed), then drop 0179/0182 or fix the probe order
before any other row; the remaining rows test nothing without them.

**PMIC watchdog net** (0178, after review). A failure while arming
stops it and fails the suspend; a panic or emergency restart while armed
disarms it first; hibernation never arms it. So the worst case of a bad
B-a/B-b run is one reset per suspend longer than `keep_in_suspend`, not
a reset loop into the boot loader. **System state** (0181, after
review): with `system_sleep=2` the system PSCI state is only written
once the MPM domain's power-off (the RPM doorbell) succeeded; if the
doorbell fails the CPU gets the clusters' state as with 1, and the MPM
domain's `rejected` count in `pm_genpd_summary`/`idle_states` goes up:
check it in C and D1.

**Driver.** `mainline/android/deepsleep-check.sh` (new, on this branch)
does the cable-in parts: `snap <tag>`, `set <mod.param=val>...`,
`stageA <tag>` (snap plus PASS/FAIL lines), `diff <tagA> <tagB>`,
`selftest` (stage A verdicts on fixture snaps). It is a
new script, not an extension of `sleep-check.sh` on `power-334`, because
that script is the long cable-out run and power-334 is still changing
it; the two do not touch the same files. For cable-out rows use
`sleep-check.sh --wifi <run> <min>` (its `*-qcom_stats.txt`, suspend and
wakeup snapshots) and `drain.sh`. Not run on a phone: syntax-checked only.
