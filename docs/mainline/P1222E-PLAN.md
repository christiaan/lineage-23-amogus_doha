# p1222e: unattended acceptance list (#87, backlog 192)

Written 2026-12-22 at the desk, **nothing here was run**. Inputs: section 12 of
`P1222D-PLAN.md` (branch `p1222d-plan`: the p1222d results), the hardware rules
in the mainline-orchestrator skill, `OWNER-SESSION.md`, and the scripts as they
are on `origin/p1222e-product` (names and flags read from the files, not from
memory). If a script was changed after this was written, the script wins.

## What p1222e is

`p1222e-product` = `p1222d-product` plus these merges (`git log --oneline
origin/p1222d-product..origin/p1222e-product`):

| branch | what changed | p1222d item it answers |
|---|---|---|
| `sepolicy-avc-231` (e390cdc) | policy for the 19 distinct denials | 2: 19 avc denials |
| `usb-tether-254` | gadget `ifname` is `ncm%d` (`ncm0` was EINVAL, netdev stayed `usb0`); `usb-mode-check.sh`, new `run-tether.sh` | 16: tether never started (DHCP + ping, either ifname) |
| `prox-test-268` | frameworks/native patch: SensorService `isUserBuild()` reads `ro.system.build.type`; newer `prox-screenoff-test.sh` | 15: INVALID_OPERATION |
| `test-lib-87` | `lib/doha-test.sh`, fixed `camera-video-check.sh` (parses the real dumpsys range format, case-insensitive labels, rear-property gate), `sd-check.sh`, `nfc-check.sh` | 14: fps parse FAIL, UI part aborted |
| `spk-fw-366` | `device.mk` installs the CS35L41 protection firmware under `/vendor/firmware/cirrus/cs35l41-dsp1-spk-prot-doha-{spk,rcv}.{wmfw,bin}` | new |

Check the image really has them before the run (step 0): the branch list above
is what was merged at writing time, the image name tells which commit built it.

## Rules for the run (not repeated per step)

- Test unit `<test-unit>` only. Never the Himax phone `<himax-unit>`. Every script
  below refuses another serial.
- No SIM, or the data-plan SIM only; mobile data off. **After the wipe in step 1** run
  `adb shell settings put global device_provisioning_mobile_data 0` and
  `adb shell svc data disable`, and check no `ni{MOBILE ... CONNECTED` in
  `dumpsys connectivity` and no global address on `rmnet_data*`
  (`adb shell ip addr`). Check again after step 11 (it wipes).
- No sound above a few percent volume, no tone is played in this run; vibration
  none. Never open Developer options or USB debugging from the shell; no blind
  taps (the camera script finds controls by label and stops if it can't).
- Bring-up timer: image built with `androidboot.doha.timeout=5400`. The timer is
  re-armed by each `fastboot boot` (`test-boot.sh run|restart`), so it is sized to the
  longest segment plus ~2 min of boot (table below), not to the whole run. No script
  of this list writes `/sys/class/rtc/rtc0/wakealarm` (`sleep-check.sh` is not in
  the list). A restart note: use `test-boot.sh restart <imagedir>`, never `adb reboot`.
- Leave the phone on LineageOS: the last step is `doha_return.sh`.
- Stop and ask the owner: an NFC firmware download starting (flash write); any
  avc denial from `doha_spk_prot`, or one that would need a widening of persist
  or `/dev/snd` access; a `PCM Source` other than `ASP`. Don't hide a denial by
  building permissive.
- Logs: `~/doha/mainline/logs/<run>/`. Keep each run's `check.txt`, dmesg, logcat,
  pstore. Set once per shell:

```
IMG=$(ls -d ~/doha/mainline/android/p1222e-*adbkey | tail -1)   # the image dir
SER=<test-unit>
cd ~/doha_android   # on the p1222e-product checkout, or master + the branch's scripts
```

## Time budget (bring-up timer)

| Segment | Boot | Steps | Minutes of phone time | Timer need |
|---|---|---|---|---|
| A | `test-boot.sh run` (wipes) | 1-10 | ~40 | 40 + 2 |
| B | `test-boot.sh restart` (keeps /data) | 11 (camera), 12 (prox), 13 (tether), 14 (avc 2nd pass) | ~35 | 35 + 2 |
| C | 3 x `restart` | 15 (gauge warm restarts) | 3 x ~6 = 18 | 6 + 2 each |
| end | | 16 return | 2 | |

`androidboot.doha.timeout=5400` (the p1222d value) covers every segment with a wide
margin. Total about 95-100 min of phone time, no owner. Owner steps (list at the
end) need their own boot and are not counted.

## Segment A: cold boot and regression (one boot, ~40 min)

### 0. Before touching the phone (host, ~3 min)

```
git -C ~/doha_android log --oneline origin/p1222d-product..origin/p1222e-product | head -20
mainline/android/spk-prot-selftest.sh                 # host only
mainline/android/prox-screenoff-test.sh selftest      # host only
mainline/android/camera-video-check.sh selftest       # host only
mainline/android/usb-tether/run-tether.sh selftest    # host only, touches no interface
mainline/android/nfc-check.sh selftest
mainline/android/usb-mode-check.sh selftest
python3 -I mainline/android/avc-triage.py --selftest
```
Expected: each ends OK / `0 failed` (spk-prot-selftest: 44 passed in p1222d; the
number may grow). Pass: all clean. Also check the image has the flag: `grep -o
'androidboot.doha.timeout=[0-9]*' $IMG/cmdline*` (or the repack note in the image
dir) and `androidboot.slot_suffix=_b`; `docker ps` free (no other build).
`run-tether.sh` changes host network state when `up` runs: read it once (done at
step 13 as in p1222d).

### 1. Cold boot (test-boot.sh run), ~3 min

```
mainline/android/test-boot.sh run $IMG p1222e-a super
adb -s $SER shell settings put global device_provisioning_mobile_data 0
adb -s $SER shell svc data disable
adb -s $SER shell getprop gsm.sim.operator.alpha     # empty = no SIM
adb -s $SER shell ip addr | grep -A3 rmnet_data      # no global address
adb -s $SER shell getprop ro.system.build.type       # needed by step 12
```
Expected: adb answers after ~45 s, `uname -r` `7.4.0-rc5-doha+`, no oops
(`dmesg | grep -ciE 'Oops|BUG:'` = 0). `ro.system.build.type` `userdebug`.
Pass: boot, adb, data off, no oops. Flashes slot B and erases userdata.

### 2. avc denials, the #231 acceptance, ~3 min

```
adb -s $SER shell getenforce
adb -s $SER shell dmesg > ~/doha/mainline/logs/p1222e-a/dmesg-late.txt
adb -s $SER shell logcat -b all -d > ~/doha/mainline/logs/p1222e-a/logcat-late.txt
python3 -I mainline/android/avc-triage.py ~/doha/mainline/logs/p1222e-a/dmesg-late.txt ~/doha/mainline/logs/p1222e-a/logcat-late.txt
```
Expected: `Enforcing`. In p1222d the triage listed three groups from the 19 distinct
denials, besides `shell` (the harness' own `syslog_read`, listed separately by the
script and not counted):
`system_suspend` -> `sysfs` (wakeup_source files), `hal_light_default` ->
`sysfs_backlight`, `nfc` (com.android.nfc) -> `nfc_vendor_data_file`.
Pass: **none of those three groups appears**, and no group from `doha_nfc_sku`,
`doha_battery`, `doha_spk_prot`, `hal_nfc_default`, `sdcard`, tethering.
Any other new group: write it up under "Result" and ask, don't widen. Repeated
at step 14 on the later logs (camera, prox, tether add new code paths).

### 3. check.sh regression sweep, ~4 min

```
mainline/android/check.sh run p1222e-a
mainline/android/check.sh compare p1222d-a p1222e-a -v
```
Expected: p1222d was 13 PASS, 1 FAIL (`avc_denials`), 2 SKIP (wifi, no SIM). Pass:
`avc_denials` is PASS now, no other item changed, no FAIL. Exit status 0.

### 4. NFC, ~4 min

```
mainline/android/nfc-check.sh run p1222e-nfc
```
Expected (script header, items 1-6): `/dev/nq-nci` present, `nfc` service registered and
`mState` in `dumpsys nfc`, IRQ growth over 10 s <= 50 with NFC off and on (a one-off
jump when switching on is normal), no nq-nci errors in dmesg, `allow_fw_dl` reads 0,
firmware version `11.41.1d` as info. Pass: no FAIL. Then repeat the p1222d checks the
script doesn't cover: `adb shell ls -lZ /dev/nq-nci` (`nfc nfc u:object_r:nfc_device`),
`getprop vendor.doha.nfc` (`present`), `getprop ro.boot.product.vendor.sku` (`nfc`),
`logcat -b all -d | grep -E 'phDnldNfc_LoadFW'` shows only "unable to load the
library" (no download). A download starting: stop and ask. Tag test: OWNER.

### 5. Keystore, 30 s

`adb -s $SER shell pm list features | grep keystore` -> `feature:android.hardware.hardware_keystore=500`
and no `strongbox_keystore`. Pass: as stated.

### 6. Speaker protection: state and firmware load lines, no sound, ~4 min

```
mainline/android/spk-prot-selftest.sh
adb -s $SER shell getprop vendor.doha.audio.spkprot
adb -s $SER shell getprop vendor.doha.audio.mixer
adb -s $SER shell logcat -b all -d -s doha-spk-prot
adb -s $SER shell dmesg | grep -iE 'cs35l41|wm_adsp|DSP1|firmware'
adb -s $SER shell tinymix -D 0 'SPK PCM Source'   # (adb root; read only)
adb -s $SER shell ls -lZ /vendor/firmware/cirrus/ | grep spk-prot-doha
```
Difference from p1222d: there the state was `nofw` (nothing staged) and `apply` was
refused. With `spk-fw-366` the four `-doha-{spk,rcv}.{wmfw,bin}` files exist, so
`doha_spk_prot.rc` runs `apply` by itself once `vendor.doha.audio.mixer=ok` and
`vendor.doha.ro.persist=1` (persist mounted read only, Preload Switch on, **no
playback**, `PCM Source` stays `ASP`). So this step is where the amps first load the
DSP firmware.
Expected: four files listed (`vendor_file`); `vendor.doha.audio.mixer` `ok`;
`vendor.doha.audio.spkprot` is **not `nofw`**: `ready` is the goal, `nocal`/`badcal`
(persist calibration missing or invalid) is a valid finding to record, not a driver
fault. dmesg per amp (wording from the driver source in AUDIO.md, not from a run, so
read it loosely): `DSP1: Firmware version: 3`, the `-doha-spk.wmfw` / `-doha-rcv.wmfw`
algorithm lines, the `.bin` coefficient load line; **none** of `Failed to request
firmware`, `Direct firmware load ... failed`, `Firmware status is invalid`.
`SPK PCM Source` reads `ASP`. No avc from `doha_spk_prot` (step 2 recheck).
Pass: files present, state not `nofw`, firmware lines present, no failed request, no
denial, `ASP`. If `PCM Source` is anything else, or any DSP error: set nothing, stop
and write it up. Never `tinymix ... DSP` here (needs the owner and 5-10 % volume;
see AUDIO.md).

### 7. Bluetooth profiles, ~4 min

```
adb -s $SER push mainline/android/bt-profile-check.sh /data/local/tmp/
adb -s $SER shell su 0 sh /data/local/tmp/bt-profile-check.sh 2
adb -s $SER shell dumpsys media.audio_policy | grep -i 'BT SCO'
adb -s $SER shell getprop bluetooth.sco.managed_by_audio
adb -s $SER shell getprop bluetooth.hfp.software_datapath.enabled
```
Expected: verdict PASS across 2 off/on cycles, 0 crashes; policy lists BT SCO ports
(Headset, Headset Mic, Car Kit); both props `true`. Pass: as stated. Headset call: OWNER.

### 8. Modem, IPA, QRTR, Wi-Fi/BT up, ~3 min

```
mainline/android/test-boot.sh modem p1222e-a
```
Expected: remoteproc0 `running`, QRTR service 49 (IPA control) listed, `ipa ... modem
running event` in dmesg (p1222d: at 32 s), wlan0/wlan1 and the BT adapter up. Pass:
all of it. (check.sh in step 3 has the same items; this adds the QRTR listing.) No
modem stop/start (#328 is parked, owner-gated).

### 9. SD slot without a card, 2 min

`dmesg | grep -iE 'mmc1|4784000'`; `ls -ZR /sys/devices/platform/soc@0/4784000.mmc | head`;
`zcat /proc/config.gz | grep -E 'NLS_UTF8|EXFAT'`. Expected: node label
`sysfs_devices_block`, both symbols `y`, no mmc errors. Pass: as stated. Card: OWNER.

### 10. Battery gauge, cold start, 2 min

```
adb -s $SER shell dmesg | grep -E 'PMI632 PON|coulomb|doha_battery'
adb -s $SER shell cat /sys/class/power_supply/pmi632-charger/cc_saved
adb -s $SER shell cat /sys/class/power_supply/battery/charge_counter
```
Expected: `PMI632 PON (log only) ... cold boot`, `doha_battery: no saved level` (first
boot after the wipe), `cc_saved` equal to `charge_counter` (p1222d: 3837372 both), no
avc for `doha_battery`. Pass: as stated. (Needs the cable in, the owner's default.)

## Segment B: the p1222d failures (after one restart, ~35 min)

### 11. Rear camera video, #347 (p1222d item 14), ~10 min

```
adb -s $SER shell setprop persist.vendor.doha.camera.rear 1
mainline/android/test-boot.sh restart $IMG
adb -s $SER shell getprop persist.vendor.doha.camera.rear      # 1
mainline/android/camera-video-check.sh p1222e-cam 20
```
`camera-video-check.sh` refuses (exit 2) when the property isn't 1 and prints the two
commands above. After the restart `/data` is kept, so the property survives
(persistent). Steps run: HAL log line, dumpsys ranges, Aperture records 20 s at the
60 fps option. Expected stdout (`verdict.txt` in
`~/doha/mainline/logs/p1222e-cam/video/`): `PASS hal: fast sensor mode found`;
dumpsys ranges for the rear camera `libcamera/0: 15-30 30-30 60-60` (the front
`libcamera/1: 15-30 30-30`; the fixture of p1222d, not "0 cameras"); the UI part finds
the VIDEO tab and the frame-rate button, reaches `60 FPS`, a recording starts
(`Pause/resume video recording` exists), stops, the last line is `done: 0 FAIL`.
Pass: exit 0, no FAIL, no `s5kgm1` errors in dmesg (the 0221 patch), no camera
provider restart in logcat. A "no <label> label matched" line plus
`screen-no-*.png` means the Aperture UI differs: report, don't tap blind, not a camera
failure. `video-long-238.sh` (185 s clip, moving scene) stays OWNER. Set the
property back only at the end (`return` wipes `/data` anyway).

### 12. Proximity injection, #268 (p1222d item 15), ~3 min

```
mainline/android/prox-screenoff-test.sh a | tee ~/doha/mainline/logs/p1222e-cam/prox-a.txt
```
Needs adb root for sensorservice details (test builds have it). Expected: A1 proximity
sensor listed (ltr2568; the wake-up variant is a WARN in p1222d's phone: record it),
A2 `dumpsys sensorservice hal_bypass_replay_data_injection doha_proxinject` answers
**without `INVALID_OPERATION`**, `HAL_BYPASS_REPLAY_DATA_INJECTION` appears in the dump,
the four injections (near, far, near, far) change the "last proximity event", the
script ends `sensorservice back to NORMAL: 1`; no `PROXIMITY_SCREEN_OFF_WAKE_LOCK`
held, display ON. Pass: no `FAIL`, exit 0. If it fails with INVALID_OPERATION again,
the script prints `ro.build.type` and `ro.system.build.type`: if the latter is not
`userdebug` the frameworks patch is not in the image. No avc for `doha_proxinject`
(label `system_file` in p1222d, step 14's triage shows it). Part B: OWNER.

### 13. USB tether, #254 (p1222d item 16), ~12 min

Read-only first (adb root already on the test build; the script does not run
`adb root` itself):
```
adb -s $SER root; adb -s $SER wait-for-device
mainline/android/usb-mode-check.sh run p1222e-usb0       # before: ifname item
```
Then the gadget change, after `run-tether.sh selftest` passed in step 0 and with the
script read once (it brings a host interface up inside a `--net=host` container):
```
adb -s $SER shell svc usb setFunctions ncm
mainline/android/usb-tether/run-tether.sh wait
mainline/android/usb-mode-check.sh run p1222e-usb1       # ifname must be ncm0
STATIC=192.168.42.1/24 mainline/android/usb-tether/run-tether.sh up   # DHCP first if you prefer: plain `up`
mainline/android/usb-tether/run-tether.sh test
mainline/android/usb-tether/run-tether.sh down
```
adb may drop while the gadget has no adb function; `wait` and a re-`adb devices`
tell. If adb is gone and doesn't return, `test-boot.sh restart $IMG` (reboots to
fastboot over the serial; the timer is the fallback). Host side before/after `down`:
`ip route`, `cat /etc/resolv.conf`, `nmcli dev status` must be identical.
Expected: `usb-mode-check` `ifname` item passes with `ncm0` (ncm%d fix) or `usb0`
(both accepted; `adb shell ip -br link | grep -E 'ncm|usb'`), `functions` item lists
the ncm function linked. `run-tether.sh wait` prints the host interface.
Pass (#254): **a DHCP lease on the host and a ping inside the link**, with either
interface name; host routes, resolv.conf and NetworkManager state unchanged after
`down`; no avc. p1222d failed because tethering was never started, not because of
the name. There is no shell command that starts USB tethering (no `cmd tethering`,
`cmd connectivity`, `svc` subcommand; see the header of `usb-mode-check.sh`), so
starting it is **OWNER**: Settings > Network > Hotspot & tethering > USB tethering
(`adb shell am start -a android.settings.TETHER_SETTINGS`, then a tap). That toggle
uses RNDIS (`usb0`/`rndis0`, matches `usb\d`), not NCM; for RNDIS skip the
`setFunctions ncm` line. With the `ncm%d` image, a bare `setFunctions ncm` also gives a
local-only NCM IpServer on `ncm0` with a DHCP server (needs the branch's
`config_tether_ncm_regexs` overlay); try that first, the toggle as the fallback.
No upstream ping (no data).

### 14. avc second pass and sweep, ~4 min

```
adb -s $SER shell dmesg > ~/doha/mainline/logs/p1222e-cam/dmesg-late.txt
adb -s $SER shell logcat -b all -d > ~/doha/mainline/logs/p1222e-cam/logcat-late.txt
python3 -I mainline/android/avc-triage.py ~/doha/mainline/logs/p1222e-cam/dmesg-late.txt ~/doha/mainline/logs/p1222e-cam/logcat-late.txt
mainline/android/check.sh run p1222e-b
mainline/android/check.sh compare p1222e-a p1222e-b -v
```
Pass: the same as step 2 (the three groups still absent, no `doha_proxinject`,
`camera`, tethering, `usb` denial), `check.sh` no FAIL, no item differing from `-a`
other than counts. (The `p1222e-cam` logs are of the second boot, so `-a` and `-b`
add up to the two boots; run triage with `--` between them for one boot per group
count: `avc-triage.py A-dmesg A-logcat -- B-dmesg B-logcat`.)

## Segment C: gauge, warm restarts (3 x ~6 min)

### 15. Battery gauge across restarts (p1222d item 11)

Per round (cable in, no SIM): note the level and `charge_counter`, then
```
adb -s $SER shell dumpsys battery | grep -E 'level'; adb -s $SER shell cat /sys/class/power_supply/battery/charge_counter
mainline/android/test-boot.sh restart $IMG
adb -s $SER shell dmesg | grep -E 'doha_battery|coulomb counter|PMI632 PON'
adb -s $SER shell ls /data/vendor/doha_battery/ 2>&1
```
Expected each round: `doha_battery: gave the driver N uAh, S s old`, `coulomb counter: saved
level L % ... taken`, start level within 1 point of the one before the restart (p1222d:
96 % three times), and `/data/vendor/doha_battery/level` gone afterwards. Pass: three
rounds as stated, no jump over 1 point. The 20 min busy loop variant of
PMI632-CHARGER.md only if all three pass and time is free. Hold/restart patterns
(12-A) need an unplug: OWNER.

## End

### 16. Return to LineageOS, ~2 min

```
adb -s $SER shell /vendor/bin/doha_return.sh p1222e-end     # wipes userdata, returns to slot A
adb -s $SER wait-for-device
adb -s $SER shell settings put global device_provisioning_mobile_data 0
adb -s $SER shell svc data disable
adb -s $SER shell getprop gsm.sim.operator.alpha
adb -s $SER shell dumpsys connectivity | grep -c 'ni{MOBILE.*CONNECTED'    # 0
adb -s $SER shell ip addr | grep -A3 rmnet_data                             # no global address
```
Pass: LineageOS answers (24.0-2026120x), `device_provisioning_mobile_data` 0, no
connected MOBILE network, no global address on `rmnet_data*`. If it hangs on the boot
animation, the timer or `fastboot erase userdata` (see the skill). Run it even if an
earlier step failed or the list was cut short.

## Results table (fill in after the run)

| # | Item | p1222d | p1222e |
|---|---|---|---|
| 2 | avc, three groups gone | 19 denials | |
| 3 | check.sh | 13 PASS 1 FAIL 2 SKIP | |
| 4 | NFC | PASS | |
| 6 | spk-prot state, firmware load lines | `nofw` | |
| 7 | BT | PASS | |
| 8 | modem/IPA/QRTR | PASS | |
| 10, 15 | gauge | PASS | |
| 11 | camera video | not reproduced | |
| 12 | proximity A | INVALID_OPERATION | |
| 13 | DHCP lease + ping (`ncm0` or `usb0`) | no lease / no ping | |

## OWNER steps (not part of the unattended run)

All need the owner at the phone. The how is in `OWNER-SESSION.md` (written for the
p1222d image: use the p1222e image dir and the scripts of this branch instead). Each
sets its own boot and timer; the fixed rules (data off, volume 0 or lowest step,
vibration at most 1 s) apply. Don't start any without the owner saying so.

| OWNER step | Script / reference | Why not unattended |
|---|---|---|
| microSD card (#367) | `sd-check.sh run <run>`; OWNER-SESSION.md task 1 | card in before boot; hot-plug |
| Haptics felt (#234) | `mainline/android/h234-diag.sh <serial> ff`; task 2 | a person must feel it |
| LED | task list in OWNER-SESSION.md | a person must see it |
| Rear camera moving scene (#347/#238) | `video-long-238.sh <run> 185`; task 3 | scene on screen or in view |
| Bluetooth headset call (#233) | task 4 | headset, microphone |
| NFC tag (#235) | task list in OWNER-SESSION.md; `nfc-check.sh` covers no tag | tag at the antenna |
| Proximity part B, a call (#268) | `prox-screenoff-test.sh b`; never 112 | call to a non-emergency number |
| Gauge hold test 12-A (#302), WoW packet dump (#256) | PMI632-CHARGER.md "Tests"; `sleep-check.sh --wifi`, timer >= 9000 | unplug the cable |
| Wi-Fi P2P / second phone | `wifi-ap/run-p2p.sh`; task list | a second phone |
| Tethering via the Settings toggle (#254) | task list | taps in Settings |
| Himax phone test (#237) | OWNER-SESSION.md | the borrowed daily-use phone, ask first |
| Speaker with DSP source (#366) | AUDIO.md enabling steps | 5-10 % volume, 3 s tones, owner present |
| Modem SSR (#328) | parked | owner-gated |

Without owner: steps 0-16. Refs #87.

## Results (run 2026-12-22, unattended part, test unit <test-unit>)

Image `p1222e-t5400-enforcing-adbkey` (branch `p1222e-product` 339d42e, kernel of
p1222d, timer 5400 s). Known differences from the plan: the image has the old
inputN-based wakeup genfscon lines (e390cdc, not the variant-safe f69f702), and
`camera-video-check.sh` is the version before the cleanup trap (temp files in
`/sdcard` removed by hand). No SIM, mobile data off throughout (provisioning
data 0, `svc data disable`, no connected MOBILE network, no rmnet address).
Boots: `run` (wipe) for segment A, then `restart` for steps 11-14 and for 6 more
restarts in step 15 (the first 3 were repeated, see below). Logs:
`~/doha/mainline/logs/p1222e-run/` (own files) and `p1222e-{a,b,cam,nfc,usb0,usb1}/`.
The host scripts `camera-video-check.sh`, `prox-screenoff-test.sh`,
`run-tether.sh`, `spk-prot-selftest.sh` exist only on `p1222e-product`, and
`avc-triage.py` only on master: another session switched the main checkout to
master mid-run, so the scripts were run from a `git archive` of
`p1222e-product`.

| # | Item | p1222d | p1222e |
|---|---|---|---|
| 0 | host selftests | | PASS (spk-prot 44, nfc 34, usb-mode 33, camera 17, prox, tether, avc-triage) |
| 1 | cold boot | | PASS: adb 43 s, 7.4.0-rc5-doha+, 0 oops, `userdebug` |
| 2 | avc, three groups gone | 19 denials | **FAIL**: 10 denials, 1 group left: `system_suspend -> sysfs:file { read }` (the wakeup `name` files; the old inputN genfscon lines). `hal_light_default -> sysfs_backlight` and `nfc -> nfc_vendor_data_file` are gone; no `doha_*`, `hal_nfc_default`, `sdcard`, tethering denial. Same 10 in step 14. |
| 3 | check.sh | 13 PASS 1 FAIL 2 SKIP | 13 PASS 1 FAIL (`avc_denials`, 10) 2 SKIP; no item changed |
| 4 | NFC | PASS | PASS in substance: 7 PASS, 1 FAIL that is a script gap: `allow_fw_dl` reads `N` (bool module parameter, false) and `nfc-check.sh` only accepts `0`; no firmware download, label `nfc_device`, `vendor.doha.nfc=present`, sku `nfc` |
| 5 | keystore | | PASS (`hardware_keystore=500`, no strongbox) |
| 6 | spk-prot | `nofw` | **PARTIAL/FAIL**: firmware files present (`vendor_file`), `mixer=ok`, `persist=1`; `apply` ran by itself and loaded the CS35L41 firmware on the amp at 1-0041 (`DSP1: Firmware: 400a4 vendor: 0x2 v0.3.0`, `.bin v0.3.0`, no failed request), but state is `calfail` ("CAL_* not writable" path): `DSP1 Preload Switch` Off again, `PCM Source` ASP for SPK and RCV, no `doha_spk_prot` denial. No firmware load line for the second amp (RCV) in dmesg; the script's own `doha-spk-prot` log lines never reached logcat. Needs a look (persist calibration or CAL control write). |
| 7 | BT | PASS | PASS (2 cycles, 0 crashes, SCO ports listed, both props true) |
| 8 | modem/IPA/QRTR | PASS | PASS (remoteproc0 running, service 49, `ipa: received modem running event` at 29 s, wlan0/wlan1 present) |
| 9 | SD slot, no card | | PASS (no mmc errors, `sysfs_devices_block`, EXFAT and NLS_UTF8 `y`) |
| 10 | gauge cold start | PASS | PASS: `no saved level`, counter starts at 97 %, `cc_saved` = `charge_counter` (3877327); the `PMI632 PON` line appears on later boots (cold boot) |
| 11 | camera video | not reproduced | **FAIL (UI, not camera)**: HAL fast mode found, exactly one camera lists `60-60`, 2 cameras after the rear property; Aperture reached VIDEO mode (screenshot checked) but shows no frame-rate button, so "no fps label matched" and the script stopped without tapping blind. No s5kgm1 errors. |
| 12 | proximity A | INVALID_OPERATION | PASS: no INVALID_OPERATION, `HAL_BYPASS_REPLAY_DATA_INJECTION` listed, back to NORMAL, no wake lock, display on. "last proximity event: none" for all four injections: no client has the sensor enabled without a call. WARN: no wake-up proximity variant (ltr2568 non-wakeup only). |
| 13 | tether | no lease / no ping | **PASS**: `ifname` `ncm%d` becomes `ncm0` after `svc usb setFunctions ncm` (before: `ncm%d` with the function not linked, the item failed); `ncm0` tethered, address 10.17.76.24/24 from IpServer; host got a DHCP lease 10.17.76.2 and 5/5 pings with 0 % loss; host routes and resolv.conf unchanged after `down`; no avc. (`nmcli` is not installed on the host.) pcap in `p1222e-run/tether/`. |
| 14 | avc second pass | | same single group as step 2; check.sh `p1222e-b` same as `-a` plus the rear camera (2 cameras) |
| 15 | gauge, restarts | 96 % x3 | PASS (second try): level 95 % before and after each of 3 restarts (3798440, 3797157, 3795830 uAh handed back, 45 s old; `saved level 95 %` taken). Note: the first try restarted before the counter had started (about 64 s) and lost the saved level, and during the first ~60 s after each boot (`coulomb counter start pending: level from VBAT`) Android shows 89-91 % before the counter takes over at 95 %. |
| 16 | return | | not run: phone left on p1222e for the owner session |

Findings to follow up: (a) #231 needs the variant-safe wakeup genfscon lines
(f69f702) in the image, then re-run steps 2 and 14; (b) #366: `calfail` after the
firmware load, and the RCV amp shows no firmware load; (c) #347: Aperture in this
build has no frame-rate button in VIDEO mode, so the fps part has to be done by
hand or the script's label list updated; (d) `nfc-check.sh` should accept `N`;
(e) #302: the VBAT-only level in the first minute.

### Owner session (2026-12-22)

One line each, from the owner session on the p1222e image (test unit):

- Haptics #234: the owner felt nothing although the chip reports DONE with no fault (issuecomment-13629). To analyse at the desk.
- microSD #367: PASS read-only and hot-plug; the write test was not covered on the NTFS card; PR #434 (issuecomment-13630).
- Camera long recording #238: not covered. Aperture crashes about 30 s in on the split-screen stop/resume ("Trying to rebind camera while camera is not in IDLE state"); partial clips are 30 s at 20.6 fps average; PR #435 (issuecomment-13637). The script needs a redesign without the split-screen player.
- Scripts: the setup wizard must be completed in scripts after a wipe (it took the foreground in run 1).
- NFC tag #235: PASS, tag discovered (T2T) and the owner heard the NFC sound (issuecomment-13640).
- LED (`LIGHTS.md`): PASS: `white:status` brightness 255 on, 20 visibly dimmer but on, timer trigger 500/500 ms visibly blinking.
- #302 unplug and re-plug: PASS on the level criteria, with a finding (Not charging at 94 % after the re-plug, expected: charging is not switched on and the limit is 4.2 V) (issuecomment-13661).
- `h234-diag.sh`: its `r` function name clashed with the mksh alias `r`; fixed locally.
