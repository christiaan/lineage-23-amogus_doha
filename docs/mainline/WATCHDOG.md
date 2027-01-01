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
| One CPU stops dead, the others and `watchdogd` run on | RCU stall panic, restart after about 45 s if the panic itself gets through (#998, "One CPU stops dead" below). Untested |
| Panic | `panic=10`: normal restart after 10 s (was 30, which the bite would have beaten). **Two panics with a dead bus hung before that**, and the bite, meant as the backup, didn't come either. Patch 0300 removes the likely reason (#998) |
| Reboot or shutdown that hangs | **no reset from the watchdog**: init keeps `watchdogd` running during a shutdown, so the counter is fed for as long as the other CPUs run. After 300 s init forces a panic. See "Hung reboot" and "One CPU stops dead" below |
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

No bark or bite came in the 290 s of these two hangs because init keeps
`watchdogd` running during a shutdown. The bite has never been seen to reset
this phone, and in two later hangs it should have (see "Why the panic and the
watchdog didn't help" below). Step 3 of the phone test above is still needed.

## One CPU stops dead (#998)

It happened twice, both times at an `adb reboot bootloader`, both times CPU 1:

- 2026-12-26 (`~/doha/mainline/logs/shutdown-hang-1226/`): the phone hung for
  5 minutes until init forced a crash, which restarted it. The start of the
  hang had been pushed out of pstore.
- 2026-12-30 (`~/doha/mainline/logs/hang-1230/`, p1253-daily): the start is in
  the log. Init's crash didn't restart the phone; it needed the power key.

### Cause of the second hang

| Kernel time | |
|---|---|
| 1516.664 | init sends SIGTERM to wpa_supplicant |
| 1516.701 | init sends SIGTERM to rmtfs, which stops the modem |
| 1516.743 | wlan0 starts to disconnect from the access point |
| 1516.868 | the modem says goodbye on QRTR: its own shutdown is done |
| 1516.88-1516.92 | **CPU 1 stops** (worked back from the RCU stall report: the grace period it never passed is 5252 ticks of 4 ms old at 1537.921) |
| 1517.080 | the modem is off |
| 1517.08-1517.26 | a touch SPI transfer starts that never finishes |
| 1517.13 | the ADSP no longer answers; its own watchdog fires at 1518.38 |

**Proven:** this order, and a gap in ath10k. The Wi-Fi registers are in a part
of the SoC that the modem firmware runs. ath10k stopped using them only after
the modem's WLAN service had disappeared, so after the hardware was down.
Until then its interrupt handler, its NAPI thread and every command from
wpa_supplicant still used them, and the disconnect was going on right then.

**Inferred:** that CPU 1 was stuck in one of those accesses, and that this
blocked SPI and the ADSP too. No log names the access, and the
[control run](#control-run-without-0299-2026-12-31) points
to the Wi-Fi firmware's own DMA instead. What supports it:
- p328-1 (#328) ended the same way with CPU 7, when ath10k was unbound 0.3 s
  after a modem crash.
- Chromebooks with the SC7180 crashed at a reboot on the same registers
  ([kernel commit 170c75d43a77](https://lore.kernel.org/linux-wireless/20230630151842.1.If764ede23c4e09a43a842771c2ddf99608f25f8e@changeid/)).
- The 4.14 driver marks the Wi-Fi firmware as down before the modem stops.

Ruled out as the stuck call: the IPA's modem teardown and the modem stop itself
(both ran in rmtfs' thread, which went on until 1522.13), the SCM call that
takes back the modem's Wi-Fi memory (a later SCM call needed the same lock and
completed), and dropping the modem's clock and bus votes (that comes after the
modem is off, so too late).

**The first hang doesn't fit.** CPU 1 stopped there about 1.1 s before init
began to stop services, so before the modem stop. It may be the same kind of
access with another trigger, or something else. Patch 0298 should name it if
it comes back.

**Fix:** kernel patch 0299. When the modem is about to stop, or has crashed,
ath10k first turns off its interrupts, waits for register accesses in
progress and does no new ones until the Wi-Fi firmware is ready again. Before a
normal stop it also turns that firmware off, which delays the modem stop by 3 s
at most if it doesn't answer (longer if Wi-Fi is being turned on or off at that
moment and the firmware is silent). That covers a reboot, `echo stop` and modem restarts. Not covered: the moment
between a modem crash and the kernel noticing it.

#328 itself (silent resets at a modem restart) had another cause, IPA power
(patch 0222): it also happened with Wi-Fi off.

### Why the panic and the watchdog didn't help

- **Panic.** In the second hang and in p328-1 the last line is `SMP: failed to
  stop secondary CPUs`. The next one should be `Kernel Offset`. Of the panic
  notifiers in between, only the IPA's touches hardware on the bus: it tells
  the IPA microcontroller to save its state for a RAM dump. So it most likely
  hung there (by elimination). Patch 0300 removes that message; we take no
  RAM dumps. In the first hang the modem hadn't been stopped when CPU 1 died,
  the notifier got through, and the phone restarted.
- **Watchdog.** `watchdogd` fed it until the panic. After that nothing did,
  and the bite was due within 30 s, but the phone stayed hung for more than
  10 minutes. In p328-1 the bark did fire, so the counter ran, and the bite
  due a second later didn't reset the phone. Why is unknown. TrustZone handles
  the bite, and may need the same dead bus.
- **Not done: the PMIC's watchdog** (`watchdog1`, patch 0178). It cuts the
  power without help from the SoC, so it could cover all of this. But it has
  never been tested on the phone, and the reset may lose pstore. First run
  test B-a in [SLEEP.md](SLEEP.md); if it resets the phone, arm it at
  shutdown and in a panic.

### Getting out of it

Patches 0299 and 0300 and the two changes below are in p1254 and later, and
worked on the phone on 2026-12-30 ([results](#phone-test-of-the-fix-30-minutes-test-image-with-root-adb)).
They are for every image, the daily one included, and need no root:

- `init.doha.rc` writes 1 to `kernel.panic_on_rcu_stall`.
- Kernel patch 0298: if a CPU doesn't stop at a panic or reboot, print its
  task, its work item and the calls on its shadow call stack.

What happens then, counted from the moment the CPU stops:

| Time | |
|---|---|
| 21 s | the kernel reports the RCU stall, with the CPU's number |
| 31 s | it has waited 10 s for that CPU's backtrace, and panics |
| 32 s | the CPU doesn't stop either: patch 0298 prints what it was running |
| 42 s | restart (`panic=10`), then a normal boot |

If `watchdogd`'s own timer was on the dead CPU, the pings stop too and the
panic is the hardware watchdog's bark after 24-29 s. The lines of patch 0298
are the same.

This only works if the panic gets to its restart. It did on 2026-12-26, with
CPU 1 and the eMMC dead, and ramoops, which is plain RAM, kept the log. It
didn't on 2026-12-30, hence patch 0300. What the user notices if it works: the
screen freezes, and after about 45 s the phone restarts by itself instead of
staying dead for minutes. Unsaved work is lost.

Not covered:
- a CPU that dies while idle (RCU doesn't wait for idle CPUs);
- a hang that stops all CPUs: only the bite is left, and it hasn't been seen to
  work;
- possibly a CPU that dies while it holds its scheduler lock (rq lock). Patch
  0298 doesn't need that lock, but other CPUs can get stuck waiting for it
  before the panic, the one that reports the stall included (it wakes RCU's
  thread if that is starved). Then too only the bite is left.

### Reading it

Do this at the next boot, before a trip through fastboot (that clears
pstore). It works without root:

```
adb shell cat /sys/fs/pstore/console-ramoops-0 > hang.txt
adb shell dumpsys dropbox --print SYSTEM_LAST_KMSG   # later boots; last 64 KB on the daily image
grep -n -A70 'is stuck in' hang.txt
```

- `CPU1 is stuck in kworker/1:2/1234, preempt_count 0`: the CPU and the task.
  For a kworker, `Workqueue:` names the function it was running.
- `task shadow call stack, outermost call first`: read from the top. Each line
  must be something that the line above can call. At the first one that can't
  be, stop: from there on the entries are left over from earlier calls. The
  last good line is the function that hangs or its caller (a small function
  that calls nothing doesn't save its return address).
- More than one CPU listed: those that end in a spinlock wait are most likely
  waiting for the dead one. Look for the one that doesn't.
- `irq shadow call stack` appears only if the CPU was handling an interrupt or
  had soft interrupts off; in the second case it can be all left over.
- `hang.txt` starts well before the stall now (31 s of messages instead of
  300 s), so look there for the first eMMC, SPI or USB error.

### Why not more

- **False panics.** A stall means 21 s without a single pass through the
  scheduler, idle or user space. Our saved logs have two boots with RCU
  stalls, and both were real hangs (this one and p1223e's oops under a
  spinlock). RCU counts in jiffies, which stand still in s2idle, so a long
  sleep doesn't count. A shorter timeout would save seconds and bring that
  risk closer, so it stays at 21 s.
- **No tracing on the daily image.** A trace buffer small enough to print
  into the 256 KiB of ramoops keeps the last seconds only, and on the other
  CPUs those are the 31 s after the hang. A large one in reserved memory
  (`trace_instance=`) needs root to read and room on the command line, which
  is at 503-510 of 511 bytes. The stack answers the main question for free.
- With root, `trap.sh` in the log directory above still adds the last clock,
  USB and eMMC events of the dead CPU.

### Phone test of the restart (5 minutes, test image with root adb)

The kernel's own `test_lockup` module holds one CPU with interrupts off for
120 s. Build it against the out dir of the image on the phone (this only
reads that out dir), with the toolchain variables of `mainline/build.sh`:

```
mkdir /tmp/tl; cp $KSRC/lib/test_lockup.c /tmp/tl/
echo 'obj-m := test_lockup.o' > /tmp/tl/Makefile
make -C $KSRC O=$KOUT ARCH=arm64 LLVM=1 M=/tmp/tl modules
A="adb -s <test-unit>"; $A root; $A shell cat /proc/sys/kernel/panic_on_rcu_stall   # must be 1
$A push /tmp/tl/test_lockup.ko /data/local/tmp/
$A shell 'sync; taskset 2 insmod /data/local/tmp/test_lockup.ko time_secs=120 disable_irq=1'
```

**First wait until `/data/vendor/doha_camera/loading` is gone** (`$A shell ls
/data/vendor/doha_camera/`). The camera loader keeps that guard file for a while
after the cameras report ready. A restart before it is gone counts as a failed
camera attempt, and after three in a row the cameras stay off until an update or
ten more boots (#347).

Note the time of the last command, wait for adb to come back, and read
`console-ramoops-0` as above.

- **PASS**: the phone restarts by itself 35-60 s after the command, and the log
  has `rcu_preempt detected stalls`, `failed to stop secondary CPUs 1`,
  `CPU1 is stuck in insmod/` and a stack with `test_lockup_init`.
- **FAIL**: no restart within 90 s (the module lets go after 120 s, so no power
  key is needed), or a restart without those lines. If the sysctl reads 0,
  look for an `avc: denied` of `vendor_init` on `proc_panic`.

This CPU spins, so its bus still works; the test doesn't cover a dead bus.

For false panics: `grep -c 'rcu.*detected.*stall'` on the kernel log and a look
at `ro.boot.bootreason` (`kernel_panic`) after a day of normal use with long
sleeps; both must show nothing.

### Phone test of the fix (30 minutes, test image with root adb)

It stops the modem 40 times while Wi-Fi is busy. In the even rounds `wlan0`
goes down at the same moment, as in the hang: each time 20 ms earlier, so that
the modem stop hits every step of ath10k's own stop. No SIM, Wi-Fi connected,
USB in.

**Result on 2026-12-30** (p1254, test unit; logs in
`~/doha/mainline/logs/p1254-first/`):

| Test | Result |
|---|---|
| 40 modem stops | 39 rounds passed, no hang. **Round 28 failed**: no Wi-Fi until a reboot (below) |
| Panic with the modem down | passed: adb back after 57 s, pstore complete |
| One CPU stops dead (test above) | passed: restart after 43 s, and pstore names CPU 1, `insmod` and `test_lockup` |
| `adb reboot bootloader` with Wi-Fi connected | 5 of 5, fastboot after 14.1-14.6 s |

In round 28 the modem stopped while a scan was starting. Patch 0299 ended the
wait for the scan's start, and ath10k took that for a started scan. It could
neither finish nor be cancelled, and from then on every scan failed with
`Device or resource busy (-16)`. Patch 0301 makes such a scan fail at once.
`failed to start hw scan: -108` in `dmesg` with Wi-Fi back afterwards is the
good case; the run with 0301 is below.

**Result on 2026-12-30/31** (p1255, which is p1254 plus 0301; test unit, comment
23641 on #998; logs in `~/doha/mainline/logs/p1255-first/`):

| Test | Result |
|---|---|
| 4 and 40 modem stops | 44 of 44 passed: no hang, Wi-Fi back every time |
| Scan start during the modem stop | 3 real hits, each failed with `-108`, the next scan fine |
| `adb reboot bootloader` with Wi-Fi connected | 2 of 2, fastboot after 17.3 and 15.4 s |

So 0301 did what it is for in all 3 hits. Single scan requests around the stop
never hit in 75 rounds; the hits came from a loop of `iw dev wlan0 scan trigger`
and `scan abort`, with the stop 0-300 ms later. A `-108` line alone isn't a hit:
a scan asked after the firmware is down prints the same. A hit was counted only
when the kernel stack showed the scan thread asleep in the `scan.started` wait.

```
cat > /tmp/hang998.sh <<'EOF'
R=/sys/class/remoteproc/remoteproc0
[ "$(cat $R/name)" = modem ] || { echo "remoteproc0 is not the modem"; exit 1; }
G=$(ip route show table all | sed -n 's/^default via \([0-9.]*\) dev wlan0.*/\1/p' | head -n 1)
[ -n "$G" ] || { echo "no Wi-Fi gateway"; exit 1; }
for i in $(seq 1 40); do
    ping -i 0.01 -w 5 $G >/dev/null 2>&1 &
    sleep 2
    if [ $((i % 2)) = 0 ]; then
        ms=$((i * 10 - 20))
        echo "hang998: round $i, wlan0 down $ms ms before the modem stop" > /dev/kmsg
        ip link set wlan0 down &
        sleep $(printf '0.%03d' $ms)
    else
        echo "hang998: round $i, traffic only" > /dev/kmsg
    fi
    echo stop > $R/state
    sleep 5
    svc wifi disable
    echo start > $R/state
    sleep 1
    svc wifi enable
    n=0
    until ping -c 1 -W 1 $G >/dev/null 2>&1; do
        n=$((n + 1)); sleep 1
        [ $n -lt 90 ] || { echo "FAIL round $i: no Wi-Fi"; exit 1; }
    done
    echo "hang998: round $i ok" | tee /dev/kmsg
done
echo "PASS"
EOF
$A root; $A push /tmp/hang998.sh /data/local/tmp/; $A shell sh /data/local/tmp/hang998.sh
$A shell dmesg | grep -E 'hang998|turned the WLAN firmware off|rcu.*stall|timed out|arm-smmu|wdog or kernel'
```

- **PASS**: 40 rounds and `PASS`, and in `dmesg`:
  - every odd round has `modem stopping, turned the WLAN firmware off: 0`. In
    an even round the line is there once or, if `wlan0` was down in time, not
    at all. At least one even round must have it, or the two never
    overlapped: then use other delays;
  - no RCU stall, no SPI or eMMC `timed out`, no `wdog or kernel error` from
    the ADSP, and no `arm-smmu` fault (that would be Wi-Fi firmware that was
    left on and still uses freed memory).
- **FAIL**: adb stops answering, Wi-Fi doesn't come back within 90 s, or that
  line ends in a negative number (the firmware didn't answer within 3 s). After
  a hang, wait 2 minutes for the restart, then hold the power key, and read
  pstore at the next boot.

A PASS says little unless the old image fails. It does: see the control run
[below](#control-run-without-0299-2026-12-31). Such a run may take the power
key, so only with the owner nearby.

Then the panic with the modem down, which is where it hung twice:
`$A shell 'echo stop > /sys/class/remoteproc/remoteproc0/state; sync; echo c >
/proc/sysrq-trigger'`. **PASS**: the phone restarts within 30 s and
`console-ramoops-0` ends with `Rebooting in 10 seconds`. The bus still works in
this test, so it only shows that the normal case isn't broken.

Every `adb reboot bootloader` with Wi-Fi connected is a round too: fastboot
must be there within 30 s.

### Control run without 0299 (2026-12-31)

**Without patch 0299 the phone hung in the first modem stop, 3 times out of 3.
With it, at least 84 modem stops gave no hang** (p1254 and p1255, above). So the
hang comes from Wi-Fi around a modem stop, and 0299 prevents it. **The
explanation above, a CPU stuck in an ath10k register access, isn't confirmed**:
no stack names an `ath10k_` function, and run 3 speaks against it.

Kernel: p1256b's (`a94301105`) with only 0301 and 0299 reverted (local branch
`p998-control`, same `.config`, build-id `01d10ff5...`). ath10k is built in, so
a repacked `boot.img` is enough; it was started with `fastboot boot` over the
installed p1256b. The camera and fingerprint modules in the vendor image belong
to another kernel, so they weren't loaded. Same script as above, no SIM. Round 1
is traffic only, `wlan0` stays up.

| Run | Hang | What the phone did |
|---|---|---|
| 1 | CPU 2, about 80 ms after `stopped remote processor modem`; the ADSP's watchdog fired 0.9 s after that line | RCU stall after 21 s, panic, restart by itself; pstore complete |
| 2 | about 0.4 s after the modem stop began, before the modem was off. Just before it an SMMU fault: a write to address 0 from the Wi-Fi's stream ID (0x81). Then ADSP timeouts | reset about 21 s later, without any panic line in pstore |
| 3 | within a few ms of `stopped remote processor modem` | no restart, see below |

Runs 2 and 3 had extra tracing on (`trap998.sh`), which may have changed how
they ended.

**The stack of run 1:** `CPU2 is stuck in swapper/2/0`, and the last valid
line is `cpuidle_enter_state+0xc4`. That is the call into
`psci_enter_idle_state`; the entries after it are left over. So this CPU was in
`cpu_do_idle`, which is `dsb sy; wfi`. A `wfi` ends at any interrupt, and this
CPU answered none, so it most likely hung in the `dsb`, which waits for the
CPU's earlier writes, to any device. The stack can't say which write.

**Run 3 speaks against a register access.** Its live trace has the last Wi-Fi
interrupt, NAPI poll and ath10k work at 63.57 s. That work marks the firmware
as down, after which ath10k sends no more packets either. All CPUs then went
through idle, so through that `dsb`, many times until the hang at 63.92 s.

**More likely now, not proven: the Wi-Fi firmware was left running.** It does
DMA by itself, and without 0299 nothing turns it off before the modem goes. The
SMMU fault of run 2 shows such DMA. If the bus then blocks, any CPU that
waits for a device access hangs, whatever it was doing. 0299 also turns that
firmware off (`turned the WLAN firmware off: 0`), so it fixes this case too.

**Still open**
- Which part of 0299 matters: no more register accesses, or the firmware turned
  off. Test two kernels, each with one half.
- Done since: p1256b's own kernel, the same as p1257's, passed 40 of 40 rounds
  on 2026-12-31 (`~/doha/mainline/logs/p1256b-hang998/`). With 0299 that makes 124
  modem stops without a hang.
- **The restart isn't reliable with a dead bus**: only 1 of 3 went through the
  panic.

Run 3's end: USB stayed enumerated but dead for 5 minutes, with no disconnect.
After a port reset and a controller rebind on the PC the phone still didn't
answer (error -71), 10 minutes after the hang. So the panic and the hardware
watchdog both failed, and it needs the power key. Its pstore hasn't been read:
do that at the next boot, before any trip through fastboot.

Logs: `~/doha/mainline/logs/p998-control/` (`pstore-r1`, `pstore-r2`,
`dmesg-r*.txt`, `r3-tail.txt.xz`, `idle-disasm.txt`, the scripts and the image).

### Sources

- [ath10k: don't touch the CE interrupt registers after power up](https://lore.kernel.org/linux-wireless/20230630151842.1.If764ede23c4e09a43a842771c2ddf99608f25f8e@changeid/) (SC7180, external abort at reboot)
- [RCU stalls on db845c after that patch](https://lore.kernel.org/linux-wireless/CAMi1Hd2V8PV6j-5GYB7KnCUecBmES+xOkEwRUePORZP+GDKnBw@mail.gmail.com/)
- [ath10k: don't always treat modem stop events as crashes](https://lore.kernel.org/all/20210922233341.182624-1-swboyd@chromium.org/T/)
- [db845c crash at reboot in ath10k's MSA removal](https://lore.kernel.org/lkml/20200602052533.15048-1-john.stultz@linaro.org/)

On the scan that stayed stuck (round 28). None of these is this exact case:

- [ath10k: indicate to mac80211 scan complete with aborted flag for ATH10K_SCAN_STARTING state](https://lists.infradead.org/pipermail/ath10k/2023-June/014589.html) (same `-16`, after a firmware crash; our kernel has it)
- [ath10k: skip wait for delete response if firmware is down](https://lkml.iu.edu/hypermail/linux/kernel/2006.3/03401.html) (that version also refuses new scans then; our kernel doesn't have that part)
- [cfg80211: don't free driver-owned scan requests](https://osv.dev/vulnerability/CVE-2026-98341) (our kernel has that code. From reading it: it leaves the "scan aborted" message unsent if the driver finishes a scan only after the interface is down, and then cfg80211 refuses every scan. 0301 avoids that here, but doesn't fix it in cfg80211)

Found after the control run; neither gives a cause:

- [rmtfs 1.1.1 "fixes a wifi crash on shutdown on the Qualcomm RB1"](https://salsa.debian.org/DebianOnMobile-team/rmtfs/-/merge_requests/6) (QRB2210, a close relative)
- [ath10k: hard crash on reboot in the QMI server exit](https://lore.kernel.org/lkml/8577175552c24b83c80eced09d54e0b3@codeaurora.org/) (only a search summary read, the page refused access)

No report of this hang on the SM6125 or its relatives (SM6115, QCM2290) was
found.
