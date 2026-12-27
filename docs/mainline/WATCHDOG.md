# Hardware watchdog

A phone that hung completely used to need the owner's power key: the
bring-up timer (`doha_timeout`, #212) is a process and dies with the rest.
Since image p1219a the SM6125's own watchdog resets it. Part of #87; no
ticket of its own. **Built, not tested on the phone yet** (test below).

`doha_timeout.sh` replaces a timeout that is not a plain whole number (no leading 0, under 9 digits) of at least
60 s (`androidboot.doha.timeout`, the argument) by the default 1800 s
(`DOHA_TIMEOUT_DEFAULT`): it logs `doha_timeout: bad timeout ..., using the
default 1800 s` to kmsg and arms the timer anyway (#252). Without the guard
mksh (Android's sh) and bash read garbage or a negative number as 0 and
reboot at once, wiping `/data`. Never "not arming": with no timer a hung
phone needs a human to power-cycle it. Host selftest:
`tests/doha-timeout-selftest.sh` (needs an image test for the device shell).

## Hardware

| | Value | Source |
|---|---|---|
| Registers | `0xf017000`, KPSS layout (RST 0x4, EN 0x8, STS 0xc, bark 0x10, bite 0x14) | `trinket.dtsi`, `watchdog_v2.c` |
| Interrupts | SPI 3 bark (to Linux), SPI 4 bite | `trinket.dtsi` |
| Clock | sleep clock, 32764 Hz; 20-bit counter, so 32 s at most | `watchdog_v2.c`, `qcom-wdt.c` |
| At boot | off (`WDT_EN=0`, read on our unit only, #157) | `BOOT6.md` |
| Stock | bark 22 s, bite 25 s, fed every 9.4 s, off in suspend | `trinket-moto-common-overlay.dtsi` |

What a bite does is decided by TrustZone's settings, not by Linux: with
the "secure debug image" (SDI) or download mode on, a Qualcomm phone stays
in a dump mode instead of booting. Mainline's `qcom_scm` turns both off at
probe (`download_mode` is 0), with the same call the 4.14 kernel makes at
every reboot; none of our 4.14 logs shows it failing. A bite should
then be a warm reset. The 4.14 release kernel is built to end a panic with
a bite (`CONFIG_QCOM_FORCE_WDOG_BITE_ON_PANIC=y`), and its panic of
2026-11-14 (#76) came back by itself with the log in pstore. That log
doesn't have the line "Causing a watchdog bite!", so it doesn't prove the
bite was what reset it.

## What feeds it, and what is covered

`watchdogd 5 25` (AOSP, `init.doha.rc`, from `on init`): a ping every 5 s,
reset 30 s after the last one. One second before that the bark interrupt
panics the kernel, for a backtrace in pstore if it still takes interrupts.

| Situation | Result |
|---|---|
| Kernel or all of userspace stuck, awake | reset within 30 s |
| Panic | `panic=10`: normal restart after 10 s (was 30, which the bite would have beaten); the bite is the backup |
| Reboot or shutdown that hangs | **not shown to reset**: Android 17's init kills `watchdogd` at shutdown, the counter stays armed ("watchdog did not stop!"), yet the two hung reboots of p1236 got no bark or bite in 290 s (#252). See "Hung reboot" below |
| Framework hang, adb gone, black screen, USB dead | **not covered**, `watchdogd` still runs; that's the bring-up timer's job |
| Suspend (s2idle), any length | counter off, can't fire |
| Hang after the driver's late suspend step or before its early resume step | **not covered**, counter off. Same for a phone that never wakes up |
| Hang before `on init` (kernel boot, first-stage mount) | **not covered**: the watchdog isn't on yet |
| Long boot, formatting `/data` | safe: `watchdogd` runs next to init |
| fastboot, LineageOS | not affected, a reset turns it off |

A third, separate piece is `doha_usb_wd`, a phone-side init service
(`init.doha.rc`, script `doha_usb_wd.sh`). It is neither the hardware
watchdog nor the bring-up timer: it only puts the USB functions back when
the host stops sending a heartbeat during a `usb-host-check.sh` mode
switch, so a mode without working adb does not need a replug. When it
fires it sets `vendor.usb.config` (the way the gadget HAL does) back to
the functions in `vendor.doha.usb_wd.restore`, with adb always added; it
waits up to 10 s per step for `sys.usb.state` to follow. The host drives it
through two properties: `vendor.doha.usb_wd.hb` (each change restarts the
count of `vendor.doha.usb_wd.secs` ticks, default 180) and
`vendor.doha.usb_wd.cancel` (1: exit without touching USB). Limits: it does
not reset the phone, and a long suspend delays the restore. If
`vendor.doha.usb.unbind` is `hung` (the UDC unbind is stuck holding the
gadget configfs lock) it does not touch `vendor.usb.config`, which would
block init; it sets `vendor.doha.usb_wd.state` to `hung-return` and ends,
and the test image returns to LineageOS. See [USB.md](USB.md).

The kernel can also feed a watchdog that the bootloader left on
(`CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED`, on). Ours is off, so this does
nothing here; it would only notice a dead kernel, not a dead userspace.
On a phone whose bootloader does leave it on, it covers the time until
`watchdogd` starts.

Suspend: `watchdogd` is frozen first and the counter stops last, so a slow
freeze (up to 20 s) comes on top of the last ping; hence 5 s and not 10 s
between pings. Resume starts the counter again at 30 s.

## Where the phone lands

A bite gives no reboot reason, so the bootloader starts the **active slot**.

- **Slot A active** (after `test-boot.sh run`, the normal case): LineageOS.
  Nobody wiped `/data`, so it hangs on its boot animation, but its adbd
  answers and the key is trusted. The host finishes the job without hands:
  first read pstore (the next step clears it), then `test-boot.sh back`.
  It needs a working USB cable; without one the phone waits there.
- **Slot B active** (after `test-boot.sh restart`): `boot_b` was never
  flashed and holds an old 4.14 boot image, as far as documented, so the
  phone ends in fastboot or in a loop. This may also be why slot B
  "sometimes doesn't boot" (#252). Set slot A active before unattended
  runs, or flash the mainline `boot.img` to `boot_b` as part of #252.

Considered and not done:
- Reset to fastboot (preset the PMIC's reboot reason): the host can fix
  that too, but fastboot clears pstore, and the log is why we want this.
- A wipe command for LineageOS's recovery in `misc`, set at every mainline
  boot: would need no host, but every reset would wipe, recovery's boot
  replaces pstore, and a failed wipe leaves the phone in recovery.
- Once mainline is the daily system in its own slot with its own boot
  image, a reset just restarts it with `/data` kept. That's the real fix.

## Phone test (about 15 minutes, needs USB and root adb)

Slot A must be active (`fastboot getvar current-slot` says `a`; `run`
checks it). Keep the bring-up timer on. Stop at the first step that fails.

```
D=~/doha/mainline/android/p1219a-adbkey; R=p1219a-run1; A="adb -s <test-unit>"
mainline/android/test-boot.sh run $D $R super; $A root
W=/sys/class/watchdog/watchdog0
```

1. **Feeder.** `$A shell "cat $W/identity $W/state $W/timeout; pidof
   watchdogd; for i in 1 2 3 4 5 6 7 8; do cat $W/timeleft; sleep 2; done"`.
   Expect `qcom_wdt`, `active`, `30`, one pid, and a time left that moves
   between about 24 and 30. If it falls below 20, run `$A shell setprop
   debug.doha.return 1` at once and stop.
2. **Suspend.** Replace the 5400 s timer by one of 10 minutes; it holds the
   single RTC alarm (don't write `wakealarm` yourself), wakes the phone and
   returns it to LineageOS:
   `$A shell 'setprop debug.doha.timeout_stop 1; sleep 3; setsid sh
   /vendor/bin/doha_timeout.sh 600 >/dev/null 2>&1 & sleep 4; cat
   /sys/class/rtc/rtc0/wakealarm; svc power stayon false; input keyevent
   KEYCODE_SLEEP'`. It must print an alarm time; if not, stop.
   Then no adb traffic for 11 minutes. In LineageOS, pstore must show
   `PM: suspend entry (s2idle)` with the exit several minutes later (if
   Android kept waking up, the test says nothing: look for what woke it),
   then `doha_return` and `reboot,doha-timeout`. A log that stops without
   those lines is a watchdog reset, so a failure.
3. **Deliberate hang.** On a fresh `run`:
   `$A shell 'sync; echo 0 > /proc/sys/kernel/panic; echo c >
   /proc/sysrq-trigger'`. With `panic` at 0 the kernel stops forever after
   the crash and can't restart itself, so only the watchdog can bring the
   phone back. (Don't use `stop watchdogd` for this: then the bark panics
   first, and a reset could also come from Linux.)
   Expect adb gone at once, the reset within 30 s, and LineageOS's adbd
   about a minute later.
4. **Recovery.** `$A shell cat /sys/fs/pstore/console-ramoops-0 >
   ~/doha/mainline/logs/$R/hang.txt`; it should end with `sysrq triggered
   crash` and `end Kernel panic`, without `Rebooting in`. Then
   `test-boot.sh back` and CLAUDE.md's mobile-data steps.

If the phone isn't back 3 minutes after step 3, the bite didn't give a
normal reset. `lsusb` with `05c6:900e` or `05c6:9008` means the dump mode
described above. Either way it takes the owner once: hold the power key
for 10-15 s. So do step 3 only when the owner is reachable.

## Real hangs so far (2026-12-17, #256)

Five bus hangs (one in the owner's alarm test on p1221a, four provoked on
p1221c) all ended without a key press, with LineageOS's adb back 56-59 s after
the four provoked ones. That does **not** prove the watchdog: those resets seem
to come 20-22 s after the hang, while the bite was due at 25-30 s, and no bark
was logged. Something else, such as a bus timeout in the firmware, may have
reset the phone. Step 3 above is still needed.

## Hung reboot: safety net in the kernel (#252, p1238k)

Two `adb reboot`s of p1236 hung for good in IPA's `.shutdown`
(`ipa_remove`), behind a modem stop or crash notifier that never returned
(`~/doha/mainline/logs/reboot-hang-analysis.md`, #252 comment 22151). The
trigger was fixed in userspace (qod 182da62, `rmnet_ipa0` up), and p1237
then did 5 of 5 clean reboots. From kernel p1238k on:

- 0259-0261 bound every IPA wait on the modem stop/crash and teardown path
  to 1 s (`gsi_trans_commit_wait`, the channel quiesce in `gsi_channel_stop`,
  `ipa_cmd_pipeline_clear_wait`), each with a `dev_err` naming the channel,
  the command opcodes or the caller. A repeat costs about 5 s of stuck
  commands and a log line instead of a 15 s power-key hold. A transaction
  that times out stays committed with its TREs and payloads reserved (only
  the waiter's reference is dropped), so a late completion frees it
  normally; TX work a timed-out stop left behind is not reported to the
  network stack's BQL afterwards (`dql_completed()` would BUG on a new
  netdev after a modem restart).
- `CONFIG_DETECT_HUNG_TASK=y`, 60 s, no panic (`config-android.fragment`),
  with `init.doha.rc` writing `hung_task_timeout_secs` 60 after AOSP's
  init.rc writes 0. Any task blocked 60 s puts its stack in pstore, so an
  unbounded wait elsewhere names itself in the next hang's log.
  Look for "blocked for more than 60 seconds" and the IPA lines
  "timed out after 1000 ms", "last transaction not done after 1000 ms"
  and "pipeline clear: no tagged status".

The watchdog bite after a hung reboot is still unproven (step 3).

