# USB on mainline Android: gadget functions, tethering, Wi-Fi Direct

Index page for #254 (USB modes), #244 (suspend and plug-in wake) and #255
(hotspot and Wi-Fi Direct). It collects states and points to the detailed
text; it adds no new results. Verify the newest state in the tickets:
the ticket itself (private tracker).
Overall row: `SM6125-STATUS.md`, "USB (dwc3 + QUSB2 PHY)".

**Link speed (backlog 978, 2026-12-24): doha is USB 2.0 only, so mainline
needs no QMP USB3 PHY.** Downstream `trinket-doha-common-overlay.dtsi:23-31`
(`~/android/doha-kernel`, read only) sets `&usb_qmp_phy { status = "disabled"; }`
and, in `&usb0`'s dwc3 node, `usb-phy = <&qusb_phy0>, <&usb_nop_phy>` and
`maximum-speed = "high-speed"`; the SoC-level `trinket-usb.dtsi:100` default
is `super-speed`, which the overlay overrides. The spec sites agree (web,
2026-12-24): [GSMArena](https://m.gsmarena.com/motorola_moto_g8_plus-9916.php)
"USB Type-C 2.0, OTG", [PhoneArena](https://www.phonearena.com/phones/Motorola-Moto-G8-Plus_id11269),
[Ubergizmo](https://www.ubergizmo.com/products/lang/ru_ru/devices/motorola-moto-g8-plus).
DisplayPort alt mode is not used either (no SS lanes). The earlier "doha binds
`usb_qmp_phy`, so SS is used" guess was wrong: the node exists in the SoC
dtsi but the doha overlay disables it.

## Status

| Feature | State | Evidence |
|---|---|---|
| Plug-in wake from suspend (#244) | Passed, 5 of 5 rounds (kernel nfc-235, dwc3 SetAddress fix); PR #250 merged | #244 comment 10210, logs `~/doha/mainline/logs/combo-run6/plug.txt` |
| Awake while a computer uses USB, screen off (#195, #1043) | Works since patch 0065 (`dwc3-link`): USB adb stayed up with the screen off, and the source is released at unplug (2026-12-13). Patch 0290 repairs the 5 s for enumeration: compiled, not tested on the phone. See "Awake while a computer uses USB" below | ANDROID-USERSPACE.md section 14 (`u195f`), SLEEP.md "Plan" 1 (p1221z: held 6401 of 6420 s) |
| UsbDeviceManager exists (`/sys/class/udc` patch) | Passed: `dumpsys usb` has device_manager, `svc usb setFunctions` applies | image `p1215e-adbkey`, logs `~/doha/mainline/logs/p1215e/` (ANDROID-USERSPACE.md "p1215e results") |
| `svc usb setFunctions mtp`, `ptp`, `rndis`, `none` | Applied each time, host ids 4ee2 / 4ee6 / 4ee4, adb stayed up; `setFunctions none` gives 4ee7 | image `p1215e-adbkey`, same section |
| MTP download from the phone | Passed, 1 MB sha256 matches | image `p1215e-adbkey`, run `p1215e` |
| MTP upload to the phone | Passed after using the real parent folder id (earlier failure was a libmtp client problem) | image `p1215e-adbkey`, run `p1215e-2`, logs `~/doha/mainline/logs/p1215e-2/` |
| MTP, PTP and NCM and back, while SELinux enforcing | Passed; one `doha_usb_bind` denial, made a `dontaudit` | images `p1221a-t600`, `p1221a-full`, `p1221a-full2` (ANDROID-USERSPACE.md "Phone runs of p1221a") |
| RNDIS tethering | Phone side only: `usb0` UP with an address on `p1215e-adbkey`; host side needs root, so no ping | ANDROID-USERSPACE.md "p1215e results" |
| NCM tethering config (`ncm\d` RRO, function name `ncm0`) | Edit only on branch `usb-tether-254`, not built or tested; not on master | #254 comment 12742 |
| NCM function present in the gadget | Read-only check passed: `ncm.gs6/ifname` reads `(unnamed net_device)` (not bound), UDC `4e00000.usb`; functions not switched, so tethering itself is untested | #254 comment 12867, image `p1222c-adbkey`, logs `~/doha/mainline/logs/p1222c/` |
| `usb-mode-check.sh` on an untethered image (p1223m2-2) | The `ncm%d` ifname template (`ncm.gs6 ncm%d`, no netdev yet, `svc usb getFunctions` `<none>`, UDC `4e00000.usb` bound) means the NCM function exists in the gadget (`functions.txt`: `ncm.gs6` present, but not linked into config `b.1`, only `f1` is; only the UDC `4e00000.usb` is bound) and no tether is active: PASS, not a FAIL. Tethering itself was not tested in this run (the earlier FAIL was the script's false fail, fixed in `f8c15d7`). `ncm0` appears only with tethering on (seen in the p1222e tether run, `~/doha/mainline/logs/p1222e-usb1/verdict.txt`: iface `ncm0`, address 10.17.76.24/24). `usb-mode-check.sh selftest`: "34 passed, 0 failed" | #254 comment 16591, logs `~/doha/mainline/logs/p1223m2-2-usb/` (`ifname.txt`, `svc.txt`, `verdict.txt`) |
| Host-side tether script (`run-tether.sh`) | Desk only: restores the host on every exit path, selftests pass, phone not touched; branches `usb-tether-254` and `test-lib-87`, not on master | #254 comments 12745 and 13120 |
| Wi-Fi Direct: P2P service, discovery both ways, group formation (#255) | PASS for discovery in both directions and group formation (phone became P2P client) | WIFI.md "Wi-Fi Direct (#255) peer test", image `p255c`, run `p255d`, logs `~/doha/mainline/logs/p255d/` |
| Wi-Fi Direct data inside the group | Not tested; open | WIFI.md (same section), #255 comment 13119 |
| Hotspot stop condition (second phone loads a page) | Not done, needs the owner | #255 comment 13119 |

## Where to read more

ANDROID-USERSPACE.md:
- [23. USB modes: MTP, PTP, tethering, charging only (#254)](ANDROID-USERSPACE.md#23-usb-modes-mtp-ptp-tethering-charging-only-254): design (HAL, init, sepolicy), known gaps. Its first paragraph said "written, not built" when written; since 2026-12-23 it names the p1215e and p1221a runs, and the later sections below carry the results.
- [Test plan](ANDROID-USERSPACE.md#test-plan-phone-plugged-into-a-host-pick-the-mode-in-the-notification-or-settings--connected-devices--usb)
- [p1215b: host port wedged after boot](ANDROID-USERSPACE.md#p1215b-host-port-wedged-after-boot-desk-analysis-2026-12-15)
- [USB: why UsbDeviceManager was missing (p1215c)](ANDROID-USERSPACE.md#usb-why-usbdevicemanager-was-missing-p1215c-254)
- [Follow-ups (usb-254-followup)](ANDROID-USERSPACE.md#follow-ups-usb-254-followup)
- [p1215e results](ANDROID-USERSPACE.md#p1215e-results-2026-12-15-254-commit-bc9058c) and [p1215e MTP upload](ANDROID-USERSPACE.md#p1215e-mtp-upload-2026-12-15-254)
- [p1215f: bind race and ncm state](ANDROID-USERSPACE.md#p1215f-bind-race-and-ncm-state-review-follow-ups-of-272)
- [USB lost after the screen timeout (run m2-172b)](ANDROID-USERSPACE.md#usb-lost-after-the-screen-timeout-run-m2-172b)
- [Phone runs of p1221a, enforcing](ANDROID-USERSPACE.md#phone-runs-of-p1221a-enforcing-2026-12-17) and [Desk audit](ANDROID-USERSPACE.md#desk-audit-2026-12-17-branch-enforcing-231) (`doha_usb_bind` groups)

WIFI.md (Wi-Fi Direct and hotspot, #255):
- [Wi-Fi Direct (#255)](WIFI.md#wi-fi-direct-255) (design, phone test steps)
- [fix and rerun, images p255b, p255c](WIFI.md#wi-fi-direct-255-fix-and-rerun-2026-12-21-images-p255b-p255c-test-unit)
- [peer test, run p255d](WIFI.md#wi-fi-direct-255-peer-test-2026-12-22-image-p255c-run-p255d-test-unit)
- [data path: host peer script and phone steps](WIFI.md#wi-fi-direct-data-path-host-peer-script-and-phone-steps-255)

Tickets: #244 (comments 10210, 10222), #254 (comments 12742, 12745, 12867,
13120), #255 (comments 12736, 12744, 13119).

## Test scripts

- `mainline/android/device/motorola/amogus_doha_mainline/rootdir/doha_usb_bind.sh`: binds the UDC for MTP and PTP (not a test; the thing under test).
- `.../rootdir/test/doha-usb-dmesg.sh`: early USB kernel lines to pstore, keyed builds only.
- `mainline/android/check.sh`: the read-only smoke that produced the p1222c result.
- `mainline/android/wifi-ap/run-p2p.sh` (Wi-Fi Direct peer on the host).
- `mainline/android/tools/plug-log.sh`: plug-in wake logger used for #244.
- `mainline/android/usb-host-check.sh`: host-side mode check, see "Host check" below.
- PR 843 (#254, #256): `usb-unbind-check.sh`, `usb-host-check.sh` and `simswap-251.sh` refuse `HOLD`, `PHONE_TMO`, `USB_WD_SECS` and `SIMSWAP_GUARD_SECS` outside 1..99999999 (hold 0 allowed) or with a leading zero (octal), with rc 2, before USB goes off or any adb call. The phone-side watchdog ignores a heartbeat of 11 or more digits or over 2147483647 instead of acting on a wrapped age.
- On branches, not master: `run-tether.sh` (`usb-tether-254`, `test-lib-87`).

## Awake while a computer uses USB (#195, #1043)

A USB device link does not survive system suspend: dwc3 disconnects, and the
computer has to enumerate the phone again. So the kernel holds the wakeup
source `dwc3-link` while a computer uses the link. The screen has nothing to do
with it: it goes off at its own timeout and the copy or adb goes on.

| Situation | `dwc3-link` |
|---|---|
| Computer resets or addresses the phone (type-C role `device`) | held |
| Computer suspends the port, or the cable is pulled, with the phone configured | released at once |
| Type-C role leaves `device` (what every unplug ends in) | released at once |
| Cable in, resume from sleep, gadget bound: a computer may enumerate | 5 s |
| Bus idle before the phone is configured (before the first reset, between a computer's attempts) | what is left of the 5 s; if it was held, 5 s more (0290) |
| Gadget unbound or `soft_connect` `disconnect` while it was held (function switch, `adb root`) | 5 s, then released (0290; at once before) |
| Charger | never held; only the 5 s after the attach and after each resume |
| On battery | never |

Patch 0065 (2026-12-13) introduced it, so ticket #1043's "the USB driver holds
nothing awake" was already out of date; that text came from the old comment at
`doha_stayon`. What 0065 did get wrong is the 5 s: an idle bus counted as "the
computer suspended the port" and ended them at once, and the bus is always idle
between the pullup and the first reset. The saved `wakeup_sources` of the test
unit show it: in all of them `event_count` equals `active_count`, i.e. no reset
ever arrived while the 5 s were running. Patch 0290 fixes that and three
smaller cases (its commit message lists them).

**Test images and images for daily use.** `doha_stayon` (keyed images,
`rootdir/test/doha_stayon.sh`) keeps the **screen** on with the cable in only
when the image has the bring-up timer (`androidboot.doha.timeout`). Without the
timer it puts `stay_on_while_plugged_in` back to 0 once, only if it has the
value that the old helper wrote (2), and remembers that in
`persist.vendor.doha.stayon` (`done`). The Developer options switch writes 15,
which is left alone. An image without the adb key has no helper at all: if
`/data` comes from a keyed image, run `settings put global
stay_on_while_plugged_in 0` by hand.

**Upstream** (searched 2026-12-30): nothing merged that keeps a system awake for
a connected gadget. The closest is an
[RFC for dwc3 of March 2023](https://lkml.iu.edu/hypermail/linux/kernel/2303.2/09337.html)
(`snps,gadget-keep-connect-sys-sleep`), which refuses system suspend with
`-EBUSY` unless the link is in U3; the thread as read there ends without a
decision. Mainline's
[system wakeup for dwc3](https://code.opensuse.org/kernel/kernel-source/blob/56c36f4826bd8e8f1d72bb696e89674a807518e4/f/patches.suse/usb-dwc3-Properly-set-system-wakeup.patch)
is the other way round: it lets a gadget wake a sleeping system. Vendor kernels do
it in the glue: [dwc3-msm](https://android.googlesource.com/kernel/msm.git/+/e3d20b6a0b0ced654fd9e035cda7b1c74a7d1281/drivers/usb/dwc3/dwc3-msm.c)
stays awake from its resume to its low power mode. Userspace is not the better
place: Android has no wakelock of its own for this, and by the time it hears of
the link (`UsbDeviceManager`) the enumeration is over.

### Phone test (#1043, not run yet)

Needs a keyed image with kernel `p1249k` or later and **without** the bring-up
timer, mobile data off. On the test unit `wall_charge` stays off. Steps 1 to 4
need nobody, 5 to 7 need somebody at the cable. Logger: `tools/plug-log.sh`
(`susp` = suspends so far, `cnt`/`ev` = activations/events of `dwc3-link`,
`active_ms` = held now if over 0). Its numbers stay below 2^31; compare them on
the host, because Android's sh does 32-bit arithmetic.

```
S=<serial>; A="adb -s $S"; cd ~/doha_android
$A root; $A wait-for-device
$A shell 'uname -r; cat /proc/cmdline | tr " " "\n" | grep doha.timeout; echo "timer rc $?"'   # rc 1 = no timer
# 1. the setting
$A shell 'settings get global stay_on_while_plugged_in; getprop persist.vendor.doha.stayon'
# 2. screen off by itself, adb stays, no suspend
$A shell 'settings get system screen_off_timeout'          # note it, put it back at the end
$A shell 'settings put system screen_off_timeout 30000; input keyevent KEYCODE_WAKEUP; cat /sys/power/suspend_stats/success'
sleep 120
$A shell 'dumpsys power | grep -m1 mWakefulness=; cat /sys/power/suspend_stats/success'
# 3. large copy with the screen off (about 1 to 2 minutes over USB 2)
head -c 2G /dev/urandom > /tmp/u1043; sha256sum /tmp/u1043
time $A push /tmp/u1043 /data/local/tmp/u1043
$A shell 'sha256sum /data/local/tmp/u1043; rm /data/local/tmp/u1043; dumpsys power | grep -m1 mWakefulness=; cat /sys/power/suspend_stats/success'
# 4. gadget unbound and bound again with the screen off
for i in 1 2 3 4 5; do $A unroot; sleep 3; $A wait-for-device; $A root; sleep 3; timeout 60 adb -s $S wait-for-device && echo "round $i ok"; done
$A shell 'dumpsys power | grep -m1 mWakefulness=; cat /sys/power/suspend_stats/success'
# 5. start the logger, then: cable out 2 min, in a computer 1 min, five times
$A push mainline/android/tools/plug-log.sh /data/local/tmp/
$A shell 'setsid sh /data/local/tmp/plug-log.sh -n < /dev/null > /dev/null 2>&1 &'
# 6. cable out, into a wall charger, 5 min, out, back into the computer
# 7. suspend the computer (systemctl suspend) with the cable in, 5 min, wake it
$A pull /data/local/tmp/plug.txt /tmp/u1043-plug.txt
# clean up
$A shell 'pkill -f plug-log.sh; settings put system screen_off_timeout <noted value>'; rm /tmp/u1043
```

PASS:
1. `0` (or `null` on a fresh `/data`) and `done`. After `settings put global
   stay_on_while_plugged_in 2` and a reboot it is still `2`; set it back to 0.
2. `mWakefulness=Asleep` or `Dozing`, adb answers, `success` unchanged.
3. Both sums equal, `Asleep` or `Dozing`, `success` unchanged. Do the same
   once by MTP from a file manager (unlock the phone, choose "File transfer",
   start a copy of over a minute, let the screen go off).
4. `round 1 ok` to `round 5 ok`, `success` unchanged. A weak check: the rebind
   is faster than a suspend, so an older kernel would pass it too.
5. Cable out: `active_ms=0` in the first line with `role=none`, and `susp`
   goes up. Cable in: adb is back without touching the phone, `susp` stops
   going up, and `active_ms` is over 5000 while the computer uses it. Each
   attach raises `cnt` by exactly 1: the hold of the attach was still there
   when the reset came. By 2 is a FAIL of 0290: the idle bus ended the hold and
   the reset took a new one. Don't use `ev` for this, an attach raises it twice
   without any reset.
6. `role=device`, `active_ms=0` from 10 s after the attach, `susp` goes up.
7. `active_ms=0` within 10 s after the computer sleeps, and `susp` goes up.

Then measure the sleep current on battery as in the last run (#1043 names 36 mA)
and compare: neither the kernel change nor the helper acts without a cable, so a
difference has another cause.

## Host check: `usb-host-check.sh` (#254)

Desk-written, not yet run on the phone. Run it on the host with the test unit
(`<test-unit>`, adb on) plugged in; the daily-use phone is refused:

```
mainline/android/usb-host-check.sh run [runname]   # runname saves usb-host.txt in the logs dir
mainline/android/usb-host-check.sh selftest        # fake adb/sysfs/gio/ip/ping, no phone
```

Refused (exit 2, nothing switched) unless adb is root, the image is the
mainline one (`ro.product.device` `amogus_doha_mainline`, kernel not 4.14) and
the bring-up timer (`androidboot.doha.timeout`) has at least the run's worst
case + 300 s left (900 s minimum). Rule: adb may drop in a mode
(`usb-unbind-check.sh` saw it in `mtp`), and a mode without adb can only be
left by a replug or the timer, so the timer must outlast the run. Before the
first switch it starts a phone-side watchdog that restores the previous
functions when the host's heartbeat (sent before every switch) is
`USB_WD_SECS` (180 s) old: the init service `doha_usb_wd` (see below). An image
without `/vendor/bin/doha_usb_wd.sh` is refused (no `setsid` fallback). Then it
restarts adbd (`setprop ctl.restart adbd`, the survival probe of PR 736): if
the watchdog died with it, the run is refused.

For each of `mtp`, `ptp`, `rndis`, `ncm` it runs `adb shell svc usb
setFunctions <mode>` and checks that the host lists the id (`18d1:4ee2`,
`4ee6`, `4ee4`, `4eeb`; this image's own ids from `init.doha.rc`, not AOSP
defaults) on a USB device with this phone's serial (`/sys/bus/usb/devices`):
another Google-id device never counts. After the first adb loss no further
mode is switched. MTP is also looked up with `gio mount -l` (only if
gvfs-mtp is installed or an `mtp://` mount exists) else `jmtpfs
--listDevices`. With no usable MTP tool on the host (p1223f-1: gio without
gvfs-mtp) the mode is **INCONCLUSIVE** "no MTP tool on host", with the
enumeration kept as evidence; FAIL only if a tool exists and lists nothing,
or the id does not enumerate. The entry must be this phone's (serial, or its
bus/device number), else FAIL "not this phone". For `ncm` and `rndis` it
takes the host interface on this phone's USB device
(`/sys/class/net/<if>/device`), waits for an IPv4 address on it and on the
phone's `ncm<N>` / `usb<N>`/`rndis<N>`, and pings out of that interface
(`ping -I`). It never runs `dhclient` or `sudo` and never changes host
network settings: with no address it reports **INCONCLUSIVE** and says what
to do (let NetworkManager configure the interface, or add an address by hand;
for `rndis` turn USB tethering on in the phone's Settings). Before the first
switch it reads and logs the current functions (`svc usb getFunctions`, else
`getprop sys.usb.config`; only a comma list of known function names is kept,
else `none`). At the end, on every exit path, it restores that value: over
adb only if adb answers, else it waits for the watchdog; the watchdog is
cancelled only after adb answers again, and a second INT/TERM/HUP during the
restore is ignored. Then it checks that the host lists the matching id
(`18d1:4ee7` for `none`). Switching restarts adbd, so the restore gets a
retry window (`USB_RESTORE_WINDOW`, 30 s, after the `USB_ADB_WAIT` poll)
before it waits for the watchdog (p1223f-1 printed "not answering" a few
seconds before adb was back). Exit 0 = all PASS/SKIP, 1 = any FAIL,
2 = refused, 3 = only INCONCLUSIVE. Review fixes: #254 comments 18267, 18268.
Not covered: file copy, tether data, MIDI, charging only. `ncm,adb` has no
on-device evidence yet: #254 comment 12867 only shows the NCM function exists
in the gadget, it was never switched on.

`adb` is not a settable function for `svc usb setFunctions`: a list with it
(`mtp,adb`) makes `svc` crash itself (IllegalArgumentException in
`UsbService.setCurrentFunctions`, the app_process crash handler SIGKILLs the
process, rc 137; #254 comment 20696, found by `usb-unbind-check.sh`'s old
`mtp,adb` step, fixed in PR 914). Use a single function, or none/blank for
the default, to which the framework adds adb. `getFunctions` may still print
`mtp,adb`; that is what is applied, not something to pass back.

`usb-unbind-check.sh` phone side as an init service (#254, PR 729 test step 4;
PASS on p1231, 2026-12-24 (#254, PR 729 comment 21152)): the old `setsid` child of the adb shell
lived in adbd's cgroup, init killed it on the adbd restart of a real function
switch, and p1226-r2 ended INCONCLUSIVE twice. Now the phone side is the
test-only init service `doha_usb_unbind_test` (`rootdir/test/doha-test.rc`, script
`doha_usb_unbind_test.sh` in `/vendor/bin`, installed by `device-test.mk`, so only
in keyed test builds; permissive `su` domain like `doha_cycles`, no policy of its
own). The host sets `vendor.doha.usb_ub.args hold,timeout`, clears
`vendor.doha.usb_ub.state` and the log, and `setprop ctl.start`s it after
`doha_usb_wd` is armed and proven across `ctl.restart adbd`. The service logs to
`/data/local/tmp/udc-unbind/log.txt` and `/dev/kmsg` (`doha_unbind_test: ...`, with
`step mtp begin` / `step mtp,adb begin` markers) (the second step is a blank `svc usb setFunctions`: `mtp,adb` is refused by `UsbService.setCurrentFunctions` because adb is not a settable function, and `svc` then SIGKILLs itself, rc 137: p1229-1) and ends with
`vendor.doha.usb_ub.state=done` (`fail`: refused arguments). The host then checks
state done, a fresh log, both step rcs 0, 729's `doha_usb_bind: unbind done (rc 0)`
line in dmesg between the two markers, dwc3 dmesg count grew, UDC configured and
adb in the functions. State empty and no log while adb answers is **INCONCLUSIVE**
"service not started" (exit 3); a log that stops while adb answers is FAIL (a hung
step; the watchdog stays armed). Open: that a service started by `ctl.start`
survives the real switch is inferred from AOSP init (kill by cgroup) and from
`doha_usb_wd` surviving `ctl.restart adbd`, not yet shown on the phone; `svc`
from an init service in `su` is the `doha_stayon` precedent. The host's own
enumeration check (18d1:4ee2 seen on the host) is not part of the script.
The phone script reads functions only as a comma list of known
function names (`svc usb getFunctions`, then `sys.usb.state`, `sys.usb.config`,
the configfs links `ffs.adb` -> `adb`, `mtp.gs0` -> `mtp`).

Watchdog as an init service (#254, backlog 767b; it survived `ctl.restart adbd`
on p1231, 2026-12-24): a `setsid` child of the adb shell stays in adbd's cgroup, and init
kills that cgroup on `ctl.restart adbd`, so `usb-host-check.sh` refuses an image
without the service before any USB switch is done. The product now has `service doha_usb_wd`
(`init.doha.rc`, oneshot, disabled, own domain `doha_usb_wd` in
`sepolicy/vendor/doha_helpers.te`). The host sets `vendor.doha.usb_wd.restore`
(functions as `svc usb getFunctions` names them), `.secs`, `.hb` (heartbeat: any
new value), `.cancel 0`, then `setprop ctl.start doha_usb_wd`; it cancels with
`.cancel 1` and reads `.state` (running, cancelled, fired, done-fired,
hung-return) and the
`doha_usb_wd:` lines in dmesg. The script counts loop ticks, not the clock, so
`date -s` cannot fire it. Ticks stop while the phone is suspended, so a
restore is delayed by the time asleep; the bring-up timer stays the last safety
net. It restores through `vendor.usb.config` (empty, then
`none`, then `<mode>,adb`, each waited for in `sys.usb.state`), the gadget HAL's
path: a vendor domain cannot run `svc`, nor set `sys.usb.config`. The framework
keeps believing in the last mode; the host's restore sends `setFunctions` again
once adb answers. Rules: set on `vendor_doha_usb_wd_prop` (its inputs and
state), set on `vendor_usb_config_prop` (the restore), get on
`usb_control_prop` (`sys.usb.state`), kmsg write, vendor toolbox exec; the
host's setprops come from `su`, which needs none. If
`vendor.doha.usb.unbind` is `hung` (PR 729's `doha_usb_bind.sh unbind-bounded`:
the UDC write is stuck holding the gadget configfs lock) the watchdog does not
touch `vendor.usb.config`, since init would block on that lock, logs to kmsg,
sets `.state` to `hung-return`, and `doha-test.rc` (`on property:
vendor.doha.usb_wd.state=hung-return`) starts `doha_return`, the service behind
`setprop debug.doha.return 1`: the phone returns to LineageOS at once instead
of at the timer. No sepolicy change (init starts it); an unset property (image
without 729) keeps the old restore. Untested on the phone. The check also refuses unless
`init.svc.doha_timeout` is `running` and `debug.doha.timeout_stop` is not 1.

## OTG / host role: `otg-check.sh` (#254, backlog 1026)

`mainline/android/otg-check.sh run <runname>` reports the Type-C role state
of the test unit over adb (no root, no adapter needed); `selftest` runs it
against fake sysfs trees. Patch 0057 sets `power-role = "dual"`,
`data-role = "dual"`, `vbus-supply = <&pmi632_vbus>` (1 A) and dwc3
`dr_mode = "otg"`, but the source/host side has never been tried
(SM6125-STATUS.md, "OTG (source/host) not tried").

What it reads, with one allowlisted phone-side snippet (plus a dmesg grep for
`typec`/`usb_role`/`dwc3`/`vbus`, informational): `/sys/class/typec/port*`
(`data_role`, `power_role`, `port_type`, `power_operation_mode`, whether
`port*-partner` exists), `/sys/class/usb_role/*/role` (the dwc3 role switch),
the regulators named `*vbus*`/`*otg*` (state, microvolts, users) and
`/sys/bus/usb/devices` (`usbN` = root hub; anything else = a device the host
controller enumerated). Verdicts:

- No partner: PASS "no partner", the normal state with nothing attached.
- Partner with data role device: PASS, we are the device (the adb cable to a
  PC); OTG is not exercised.
- Partner with data role host: PASS only if a USB device is enumerated, else
  FAIL. A source role with the VBUS regulator disabled, or a `usb_role` that
  disagrees with the typec `data_role`, is a FAIL.
- No `/sys/class/typec` (old kernel): SKIP for typec, the rest is still read.
  Neither typec nor `usb_role` readable: INCONCLUSIVE (rc 3).

It writes nothing: no role file, no VBUS, no `svc usb`. There is deliberately
no `--try-host` mode: a role swap can drop the adb link, so the owner-run OTG
test comes later. Not run on the phone yet; the parsing of the sysfs formats
(`host [device]`) is from the kernel ABI docs, untested on this kernel.

Owner step for later (one cable): plug an OTG adapter with a USB stick or
keyboard into the phone, run `otg-check.sh run otg1` while it is plugged and
again unplugged, and compare. Without a partner the run is the baseline.
