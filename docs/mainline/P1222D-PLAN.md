# Combined test image p1222d: plan on paper (#87, backlog 104 + 105)

Desk work of 2026-12-22, no build, no phone. State of `origin/master` at
`da1cc32` (206 kernel patches, highest 0217; "master" below means that).
Sources: `docs/mainline/MERGE-QUEUE.md` on `origin/merge-queue` ("State after the
2026-12-22 merges"), the branches' diffs, `git merge-tree` pairwise runs and one
real sequential merge of all included branches on a scratch branch (clean apart
from the three doc/device.mk adjacency conflicts listed below, all resolved by
"keep both"; the scratch branch was deleted). Backlog 106 (secilc/checkvintf of
the merged product set) was done afterwards: section 11.

Goal: one build that exercises most branches that have no image build yet, with
few enough variables that a failure still points at one branch. Kernel base is
mainline v7.4-rc5 (`693c2e04e3f1`); the 7.4-final rebase (#363, `kernel-74-363`)
was planned as p1222e (backlog B2); p1222e became a product-fix image on the p1222d kernel, so the rebase moves to a later image.

## 1. Decision per branch

Product = `mainline/android/**`, config fragments, docs. Kernel = `mainline/patches/`.

| Branch | Ticket | In? | Reason |
|---|---|---|---|
| nfc-hal-235 | #235 | include | kernel 0214 + NXP HAL + SKU probe; main item of the phone check. Swaps `NFC_NXP_NCI` for `NFC_NQ_NCI` in `config-android.fragment` |
| qg-warm-302 | #302 | include | kernel 0215/0216 + `doha_battery.sh`; needs cable-in warm reboots only |
| wow-dbg-256 | #256 | include | 0212 (log level, define fix inside it) and 0213 (debug dump, ratelimited, off the hot path). Unplugged run is owner-gated, but the code costs nothing in the other tests |
| ipa-ssr-328 | #328 | include | 0222 changes the modem boot path, so every cold boot exercises it (`check.sh` modem items). If the modem regresses, drop 0222 first: one patch, one file set. The SSR restart test itself is **owner-gated** (parked by the owner) |
| camera-modeb-347 | #347 | include | camera 0040/0041 passed on p347i; kernel 0221 is the one unbuilt part. Needs `ls mainline/patches \| cut -c1-4 \| uniq -d` empty after merge (checked: it is) |
| himax-237 | #237 | include (kernel only) | 0220 is a no-op without `doha.panel=`; checked here only as "Tianma still picked". The Himax-phone test stays separate and owner-gated (CLAUDE.md: borrowed daily-use phone, `fastboot boot` only, ask first) |
| spk-prot-366 | #366 | include | no firmware staged, so only `check` runs (`nofw` expected); `apply` stays refused. Selftest already passes on the host |
| bt-sco-233 | #233 | include | product only (policy XML, props); `bt-profile-check.sh` is the test. No call audio test (needs a call) |
| keystore-feature-293 | #293 | include | one feature file; `pm list features` check |
| enforcing-default-231 | #231 | include | flips the default to enforcing. Test builds have used `SELINUX=enforcing` for weeks (p239a, p253*, p302*), so this changes no behaviour, and an avc denial of the new rules (nfc, battery, spk-prot, sd) would show up in the first boot. `gnss-fix-check.sh` comes with it (outdoors, not in this run) |
| sd-367 | #367 | include | `NLS_UTF8`, `EXFAT_FS`, one genfs label; the card check needs the owner's card (see list) |
| usb-tether-254 | #254 | include | NCM RRO + init rc, `run-tether.sh`; was in combo-1222/p1222c, host selftest only. Not merged to master yet |
| prox-test-268 | #268 | include | adds the test-only binary `doha_proxinject` (system_ext) and `prox-screenoff-test.sh`; part A needs no owner. Risk: it may need sepolicy under enforcing; a denial there is a finding, not a blocker |
| video-long-238 | #238 | include (scripts) | host scripts only, nothing in the image; merged so the scripts are in the checkout. Needs #347's 60 fps mode |
| power-334 | #334 | include (script) | `sleep-check.sh` BT option, host only |
| deepsleep-232 | #232 | **exclude, own image** | 0178-0183 touch the PMIC watchdog, add the MPM node and a system power domain/sleep state (`sm6125.dtsi`). Even with all switches off that changes the idle/wake path every other test relies on (sleep-check, wow, nfc wake, qg rest), and the branch is built on the old base (181 commits, `git am` clean in the dry run, never built). Stages B-D need the owner at the phone with the cable out. Build it as p1222e-ds on top of p1222d once p1222d passes |
| hardening-364 | #364 | exclude | SCS/CFI change the code of the whole kernel; backlog item B1 wanted SCS, but with 14 branches already in, a CFI/SCS fault would hide everything. Second image after p1222d |
| tzmem-exp-258 | #258 | exclude | debug experiment (9001), own `fastboot boot` image |
| qcom-open-daemons pin | #281/#295/#240 | unchanged (`d289f73`) | the four daemon branches are not proven as a union yet (backlog 112); pin bump is its own step |
| p2p-data-255, chroma-239, slot-design-252, simswap-251, sensors-hal-225, data-no-sim-guard-229, pack-257b | | not needed | host-only or already in an earlier pin; no image content to prove |

Not covered by the decision list but never merged: mic-224, ssr-328, usb-254,
sim-dialog-306, camera-ccm-239, int-p1221*/p1222a/b, combo-1222.

## 2. Patch numbers and files per branch

Counts are `git diff origin/master...origin/<branch>` (what the branch adds over
its merge-base; several branches are older than master and show no deletions).

| Branch | Kernel patches | Product / other files touched (device = `mainline/android/device/motorola/amogus_doha_mainline`) |
|---|---|---|
| nfc-hal-235 | 0214 (`drivers/nfc/nq-nci.c`, Kconfig, Makefile) | device.mk, BoardConfig.mk, framework_compatibility_matrix.xml, rootdir/doha_nfc_sku.sh, init.doha.rc, ueventd.doha.rc, sepolicy/vendor/{doha_helpers.te, file.te, file_contexts, hal_nfc_default.te, property.te, property_contexts, service_contexts}, config-android.fragment, config-doha.fragment (comment), NFC.md |
| qg-warm-302 | 0215, 0216 (`qcom_pmi632_charger.c`) | device.mk, rootdir/doha_battery.sh, init.doha.rc, sepolicy/vendor/{doha_helpers.te, file.te, file_contexts, genfs_contexts}, tests/doha_battery-test.sh, ANDROID-USERSPACE.md, PMI632-CHARGER.md |
| wow-dbg-256 | 0212 (debug.h, wmi.c), 0213 (wmi-tlv.c, wmi.c, wmi.h, wow.h) | wifi-ap/wow-packet-decode.py + test, WIFI.md |
| ipa-ssr-328 | 0222 (`drivers/net/ipa/` ipa.h, ipa_main.c, ipa_modem.c/.h, ipa_qmi.c, ipa_smp2p.c) | MODEM.md |
| camera-modeb-347 | 0221 (`s5kgm1.c`); camera (own numbering) 0040, 0041 | camera-video-check.sh, camera/mp4stts.py, CAMERA.md |
| himax-237 | 0220 (`motorola-doha-variant.c`) | HIMAX-TEST-PLAN.md |
| spk-prot-366 | none | container-build.sh, device.mk, rootdir/doha_spk_prot.{sh,rc}, sepolicy/vendor/{doha_helpers.te, file_contexts, property.te, property_contexts, vendor_init.te}, spk-prot-selftest.sh, AUDIO.md |
| bt-sco-233 | none | container-build.sh, device.mk, rootdir/audio/bluetooth_audio_policy_configuration_7_0.xml, bt-profile-check.sh, AUDIO.md |
| keystore-feature-293 | none | device.mk, ANDROID-USERSPACE.md |
| enforcing-default-231 | none | build.sh, check.sh, BoardConfig.mk, gnss-fix-check.sh, sleep-check.sh, ANDROID-USERSPACE.md |
| sd-367 | none | sepolicy/vendor/genfs_contexts, config-android.fragment (`NLS_UTF8`, `EXFAT_FS`), SDCARD.md |
| usb-tether-254 | none | device.mk, overlay-tethering/{Android.bp, AndroidManifest.xml, res/values/config.xml}, rootdir/init.doha.rc, usb-tether/{Dockerfile, run-tether.sh, udhcpc-addr-only.sh}, ANDROID-USERSPACE.md |
| prox-test-268 | none | container-build.sh, device.mk, proxinject/{Android.bp, doha_proxinject.cpp}, prox-screenoff-test.sh |
| video-long-238 | none | video-long-238.sh, video-long-238-check.py, CAMERA.md |
| power-334 | none | sleep-check.sh, SLEEP.md |
| (excluded) deepsleep-232 | 0178-0183 | config-doha.fragment (`PM8916_WATCHDOG=y`), deepsleep-check.sh (branch deepsleep-232), SLEEP.md |

Kernel patch count of the image: master 206 + 0212, 0213, 0214, 0215, 0216, 0220,
0221, 0222 = **214** (the scratch merge gave 214 files, no duplicate number).
Numbers 0214/0221/0222 are unique; the stale clashes in MERGE-QUEUE.md (0204 old
name in camera-modeb-347/spk-prot-366) are renames and vanish in the merge.

## 3. Overlap matrix

Files touched by two or more included branches (all of `device/` paths relative
to the device dir). "keep both" = both sides add independent lines at the same
place; the resolution is the union, in the order listed.

| File | Branches | Conflict? | Resolution |
|---|---|---|---|
| device.mk | nfc-hal, qg-warm, spk-prot, bt-sco, keystore, prox-test, usb-tether | **yes**: nfc-hal-235 is based before master's lights (#236) and ClearKey (#368) blocks, both append at the same spot (`PRODUCT_PACKAGES += android.hardware.light-service.lineage`, `...drm-service.clearkey`) | keep both: master's lights and ClearKey blocks, then NFC block; `doha_nfc_sku.sh` copy line next to `doha_usb_bind.sh`. The other six branches merge clean |
| rootdir/init.doha.rc | nfc-hal, qg-warm, usb-tether | yes, nfc vs qg (both edit `on post-fs-data` and the lines above it) | keep both: `mkdir /data/vendor/nfc` (nfc) and `mkdir /data/vendor/doha_battery` + `doha_battery.sh restore` (qg) in the one `on post-fs-data`; `exec ... doha_battery.sh save` in `on shutdown`; nfc's `on init` block and `on property:vendor.doha.nfc=present` stay. The union tool put qg's comment above nfc's comment: reorder by hand so each comment sits over its own block. usb-tether is clean |
| sepolicy/vendor/doha_helpers.te | nfc-hal, qg-warm, spk-prot | yes (appended domains) | keep all three (`doha_nfc_sku`, `doha_battery`, `doha_spk_prot`) |
| sepolicy/vendor/file_contexts | nfc-hal, qg-warm, spk-prot | yes | keep all: `/dev/nq-nci`, NXP HAL binary, `/data/vendor/nfc`, `doha_nfc_sku.sh`, `doha_battery.sh`, `/data/vendor/doha_battery`, `doha_spk_prot.sh` |
| sepolicy/vendor/file.te | nfc-hal, qg-warm | no | auto-merge |
| sepolicy/vendor/property.te, property_contexts | nfc-hal, spk-prot | no | auto-merge (`vendor_doha_nfc_prop`, `vendor_doha_spkprot_prop`) |
| sepolicy/vendor/genfs_contexts | qg-warm, sd-367 | no | auto-merge (battery sysfs, `4784000.mmc` label) |
| BoardConfig.mk | nfc-hal, enforcing-default | no | `DOHA_SELINUX ?= enforcing` and the NFC vintf lines are apart |
| mainline/config-android.fragment | nfc-hal, sd-367 | no | both append at the end: NFC swap, then the SD block |
| mainline/config-doha.fragment | nfc-hal (comment only), deepsleep (excluded) | no | nothing to resolve while deepsleep is out; when p1222e adds it, its `PM8916_WATCHDOG=y` goes next to the NFC comment, keep both |
| container-build.sh | spk-prot, bt-sco, prox-test | no | bt-sco rewrites the A2DP/HFP property check, spk-prot adds its own checks, prox-test adds a binary check; different hunks |
| sleep-check.sh | power-334, enforcing-default | no | auto-merge |
| docs: AUDIO.md | bt-sco, spk-prot | **yes** | keep both sections (bt-sco 54 lines, spk-prot 339 lines), bt-sco first |
| docs: CAMERA.md | camera-modeb, video-long | **yes** (video-long also conflicts with master) | keep both: video-long's section after #347's mode text |
| docs: ANDROID-USERSPACE.md | qg-warm, keystore, enforcing, usb-tether | no (auto-merge) | check that section numbers are still unique |
| docs: SLEEP.md | power-334, (deepsleep) | only with deepsleep | not in this image |

Pairwise `git merge-tree` of the 16 candidates showed 10 conflicting pairs; all
involve nfc-hal-235 (device.mk against master's own lights/ClearKey commits,
init.doha.rc against qg-warm, doha_helpers.te/file_contexts against spk-prot),
bt-sco vs spk-prot (AUDIO.md) and deepsleep vs power (SLEEP.md). No kernel patch
conflicts with another: each patch touches files no other included patch touches
(`qcom_pmi632_charger.c` only by 0215/0216, ath10k by 0212/0213, ipa by 0222,
`s5kgm1.c` by 0221, `motorola-doha-variant.c` by 0220, `drivers/nfc/` by 0214
which sits after master's 0211 in nxp-nci, the other NFC driver). Hotspots to
read after the merge: device.mk (3 blocks at one anchor), init.doha.rc.

## 4. Kernel branch composition

Local kernel branches in `~/android/doha-mainline-kernel` (read-only here; the
checkout is on `rebase-74-all`). Each is a short stack on an older tip, so they
are not merged as branches; the series is rebuilt from the repo's patch files:

1. Product branch first (section 6), because `mainline/patches/` of it is the
   series.
2. `git branch p1222d 693c2e04e3f1` in the kernel checkout, then
   `git am -3 <doha_android>/mainline/patches/*.patch` in glob order (214 files).
   Order, for reading: master 0001-0217, then 0212, 0213 (wow), 0214 (nfc),
   0215, 0216 (qg), 0220 (himax), 0221 (modeb), 0222 (ipa). Glob order is the
   number order, so branches need no separate ordering. This is the same chain
   MERGE-QUEUE.md's dry run applied cleanly (220 files with deepsleep and
   himax; here without deepsleep).
3. Cross-check against the existing local branches (should have the same
   subjects): `nfc-hal-235` (486dd3d5a, 0214), `qg-warm-302` (5d55343bd, 0215,
   0216), `wow-dbg-256` (530271a0d; note `combo-1222`'s two wow commits are the
   older versions with a separate "define ATH10K_DBG_WOW" fix, the branch has
   it inside 0212), `ipa-ssr-328` (ec5caa6f2), `himax-237` (7b3691f89),
   `s5kgm1-rollback-347b` (797e309b8, = 0221).
   `combo-1222` (593a6284a, 210 commits) is NOT a base: it lacks 0214-0216, 0220-0222 and
   carries the old wow commits.
4. `deepsleep-232` (be63b1e2c, local, 181 ahead of the base): out.

**Needs the owner**: building means `git switch p1222d` in that checkout while
`rebase-74-all` (7.4-final work) is checked out there; and CLAUDE.md allows one
build checkout and no worktree builds. Alternative: build from the same
checkout after #363 work is parked, or `KSRC=` another clone. Disk is 96% full
(42G free); a fresh KOUT is ~4G, and `doha-mainline-kernel-out-{235,236,302r,
347d,74,bt334,combo1222}` are 3.9G each if the owner agrees to delete some.

## 5. Config fragment set

`ANDROID=1`, fragments = `config-doha.fragment` + `config-android.fragment`
(both in the series' repo checkout), no `EXTRA_FRAGMENTS` (no `scs`, no CFI; that was the default before PR 945, which now defaults `ANDROID=1` to `scs cfi`, so these commands need `NO_CFI=1` to reproduce it).
Symbols that the merged fragments must show in `.config` (the #363 guard
checks `=y/=m` lines, so a mismatch fails `config`):

- `CONFIG_NFC_NQ_NCI=y`, `CONFIG_NFC_NXP_NCI` and `_I2C` not set (nfc-hal)
- `CONFIG_NLS_UTF8=y`, `CONFIG_EXFAT_FS=y` (sd-367)
- everything master already asks for (PMI632 charger `=m`, camera module `=m`,
  Rust binder, haptics, `NFC=y`)
- not present: `CONFIG_PM8916_WATCHDOG=y` (deepsleep, excluded)

Afterwards check them in the out dir, the stamp guard does not list symbols
the kernel lacks (only warns): `grep -E 'NFC_NQ_NCI|NFC_NXP_NCI|NLS_UTF8|EXFAT_FS|PMI632|IPA' $KOUT/.config`.
`do_config` must print no `config: ... wanted` lines.

## 6. Build commands

Fresh out dir because the stamp (`$KOUT/.doha-config-stamp`: kernel version,
`KSRC` HEAD, fragment hash, ANDROID flag) refuses a different branch, and an old
out dir keeps old `olddefconfig` choices (the p302r `NFC=m` case).
Check first: `docker ps` shows no `doha-(lineage|24|eos|mainline)-build`; no other build running; disk.

```sh
# 1. product integration branch (doha_android, from origin/master, one branch)
cd ~/doha_android && git fetch -q && git checkout -b int-p1222d origin/master
for b in nfc-hal-235 qg-warm-302 wow-dbg-256 ipa-ssr-328 camera-modeb-347 spk-prot-366 \
         bt-sco-233 keystore-feature-293 enforcing-default-231 prox-test-268 sd-367 \
         usb-tether-254 video-long-238 power-334 himax-237; do
  git merge --no-edit origin/$b || break   # resolve per section 3, then git commit
done
ls mainline/patches | wc -l                     # 214
ls mainline/patches | cut -c1-4 | uniq -d      # empty
# (in the scratch run, the stops were: nfc-hal-235 [device.mk, plus init.doha.rc,
#  doha_helpers.te, file_contexts when qg/spk-prot are merged first], bt-sco-233
#  [AUDIO.md], video-long-238 [CAMERA.md]; keep both each time)

# 2. kernel series (see section 4), in the mainline kernel checkout
cd ~/android/doha-mainline-kernel && git switch -c p1222d 693c2e04e3f1   # owner OK first
git am -3 ~/doha_android/mainline/patches/*.patch

# 3. kernel: fresh KOUT, Android config, then kernel (+ camera modules)
export KOUT=$HOME/android/doha-mainline-kernel-out-p1222d
ANDROID=1 ~/doha_android/mainline/build.sh config
ANDROID=1 ~/doha_android/mainline/build.sh kernel

# 4. product image (one step per call); tree = ~/android/doha-24.0-mainline
export NAME=p1222d-t5400 ADB_KEY=$HOME/.android/adbkey.pub
export CMDLINE_EXTRA="msm.separate_gpu_kms=1 androidboot.slot_suffix=_b androidboot.doha.timeout=5400"
~/doha_android/mainline/android/build.sh sync
~/doha_android/mainline/android/build.sh build
# image dir: ~/doha/mainline/android/p1222d-t5400-enforcing-adbkey/
```

Notes: enforcing is the default once 231 is merged, so no `SELINUX=`; the name gets
`-enforcing` and, from `ADB_KEY`, `-adbkey`. The kernel steps and `ANDROID=1`
follow `docs/mainline/FIRST-BOOT.md` (stale-config guard) and the header of
`mainline/android/build.sh`; the `kernel` step also strips the charger and
camera modules (`mainline/build.sh`, `CONFIG_..._PMI632=m`, `..._DOHA_CAMERA=m`),
so there is no separate `camera` step for a full build. The build takes ~40 min
(backlog); `sync` also runs the qcom-open-daemons Rust tests at the pinned `d289f73`.
Never publish this image: it has firmware, the adb key and the test unit's data.

Pre-flash gate: `check_vintf` and the sepolicy compile must pass in the build
(NFC adds a framework compatibility matrix entry for target level 202604); a
failure there is backlog item 106's finding, fix on the owning branch.

## 7. Phone check list, in run order

Preconditions (CLAUDE.md, SKILL.md): test unit `<test-unit>`, SIM: none in (or
the data-plan SIM only), data off; after the wipe run
`settings put global device_provisioning_mobile_data 0` and `svc data disable`;
never touch Developer options or USB debugging from the shell; no blind taps;
speaker only at a few % volume, short; vibration at most 1 s. Run with
`mainline/android/test-boot.sh run <imagedir> p1222d-a super`, leave on LineageOS at the
end (`doha_return.sh` or the timer). The bring-up timer must stay armed: only
`sleep-check.sh` and the owner's unplugged run write `rtc0/wakealarm` (see SKILL.md).
Logs: `~/doha/mainline/logs/<run>/`; keep every `check.txt`, dmesg, logcat and the pstore after each restart.

| # | Ticket | Step | Script / command | Pass criterion | Owner |
|---|---|---|---|---|---|
| 1 | all | cold boot into the mainline product | `test-boot.sh run <imagedir> p1222d-a super` | adb answers; `uname`, the `.config` symbols of section 5 present; no kernel oops | no |
| 2 | #231 | enforcing, denials | `adb shell getenforce` (Enforcing); `dmesg \| grep -c 'avc: denied'` and `logcat -b all -d \| grep avc` | `Enforcing`; zero denials from `doha_nfc_sku`, `doha_battery`, `doha_spk_prot`, `hal_nfc_default`, `sdcard`, tethering. Any denial: write it up, do not rebuild permissive to hide it | no |
| 3 | all | regression sweep | `mainline/android/check.sh run p1222d-a`, then `check.sh compare p1222c-adbkey p1222d-a` | no FAIL; items that differ from p1222c explained (new ones: nfc, battery) | no |
| 4 | #235 | NFC node and SKU | `dmesg \| grep -i nq-nci`; `ls -lZ /dev/nq-nci`; `getprop vendor.doha.nfc`; `getprop ro.boot.product.vendor.sku`; `pm list features \| grep nfc` (NFC.md "Test steps" 2) | `nfc nfc u:object_r:nfc_device`, `present`, `nfc`, `android.hardware.nfc` + `.hce`; IRQ line at 0 with NFC off; no "no NFC controller answers" | no |
| 5 | #235 | NFC HAL up, no firmware download | `ps -A \| grep nfc`; `logcat -b all -d \| grep -iE 'NxpNci\|NxpTml\|NxpHal\|NfcService\|avc'`; `cmd nfc enable`, `dumpsys nfc`, read `/proc/interrupts`, `cmd nfc disable` | HAL + `com.android.nfc` running; `CORE_RESET`/`CORE_INIT` answered, FW version line printed; `phDnldNfc_LoadFW` "unable to load the library" is the expected line. **If a download starts, stop and ask the owner** (flash-write risk). `dumpsys nfc` on/discovery on; IRQ count rises while on, back to 0 after disable; `disable` returns promptly | no (tag test: owner) |
| 6 | #293 | keystore feature | `pm list features \| grep keystore` | `feature:android.hardware.hardware_keystore` with version 500; no `strongbox_keystore`. Keymint service up: `dumpsys android.security.maintenance` or logcat free of keymint crash | no |
| 7 | #366 | speaker protection check, no sound | `adb shell getprop vendor.doha.audio.spkprot`; `logcat -b all -d -s doha_spk_prot` (the `check` run at post-fs-data); host: `mainline/android/spk-prot-selftest.sh` | `nofw` (no firmware staged) and a logged reason; `apply` refused; the gain cap in doha-audio-init unchanged (`mixer=ok`). No playback in this step. If a low-volume tone is wanted later: few %, 1-2 s | no |
| 8 | #233 | BT profiles and SCO policy | `adb push mainline/android/bt-profile-check.sh /data/local/tmp/ && adb shell su 0 sh /data/local/tmp/bt-profile-check.sh 2`; `dumpsys media.audio_policy \| grep -i 'BT SCO'`; `getprop bluetooth.sco.managed_by_audio bluetooth.hfp.software_datapath.enabled` | script ends without FAIL (profile services up across 2 off/on cycles, no crash); policy lists `BT SCO Headset` ports; both props `true`. No headset call test (needs hardware + owner) | headset call test: yes |
| 9 | #367 | SD slot, no card | `dmesg \| grep -iE 'mmc1\|4784000'`; `ls -ZR /sys/devices/platform/soc@0/4784000.mmc \| head`; `zcat /proc/config.gz \| grep -E 'NLS_UTF8\|EXFAT'`; `getprop` of vold state | label `sysfs_devices_block` on the node; both symbols `y`; no mmc errors with the slot empty. With the owner's card: SDCARD.md test steps 1-6 (detect, mount, write/read sha256, hot-plug, suspend) | card steps: yes |
| 10 | #302 | gauge, cold boot start | `dmesg \| grep -E 'PMI632 PON\|coulomb\|doha_battery'`; `cat /sys/class/power_supply/pmi632-charger/cc_saved`; compare start line with p302z | `PMI632 PON (log only) ... cold boot`; `doha_battery: no saved level` (first boot after wipe); start line as in p302z; `cc_saved` = `charge_counter`; no avc for `doha_battery`/`cc_saved` | no |
| 11 | #302 | 3 warm reboots (cable in, no SIM) | per round: note level + `charge_counter`, `test-boot.sh restart <imagedir>`, then pstore (`console-ramoops-0` via LineageOS read is not needed here; take `dmesg` of the new boot) | each new boot: `doha_battery: gave the driver ... uAh, A s old`, `coulomb counter: saved level N % ... taken`; level within 1 point of the one before the restart, no jump greater than 1; `/data/vendor/doha_battery/level` gone after each. Optional 20 min busy-loop variant (PMI632-CHARGER.md step 2) only if the quick rounds pass | no |
| 12 | #302 | hold/restart robustness (0216) | PMI632-CHARGER.md "Tests" A and B, passive: read `holds`/`QG currents back`/`start pending` lines from the dmesg of the boots above | expected line patterns, nothing contradicting; A needs unplug | A: owner (unplug); B: no |
| 13 | #237 | himax selector, Tianma phone | `dmesg \| grep -i 'doha.panel\|variant'` | no `doha.panel` override logged, Tianma FT8719 panel and FocalTech touch as in p1222c. `doha.panel=tianma` variant: second boot with a cmdline change via repack, only if cheap. The Himax phone test is not part of this image run | Himax phone: yes |
| 14 | #347 | video mode and rollback | `mainline/android/camera-video-check.sh p1222d-cam 20`, then `video-long-238.sh p1222d-vl 185` (moving scene on the host screen) | p347i result reproduced (mode B, 60 fps); no `s5kgm1` errors from 0221; 185 s clip decodes, fps/CPU log kept | screen/scene setup: owner at the desk for `video-long` |
| 15 | #268 | proximity screen-off, part A | `mainline/android/prox-screenoff-test.sh a` (`selftest` on the host first) | no-call part passes per its output; `doha_proxinject` runs under enforcing without denial | part B (call): owner |
| 16 | #254 | USB tether | host: `mainline/android/usb-tether/run-tether.sh selftest`; phone `svc usb setFunctions ncm`; host `run-tether.sh wait\|up\|test\|down` | `ncm0` appears on the phone, host gets an address, ping inside the link only; host default route, NetworkManager, DNS unchanged after `down` and after Ctrl-C | no (host change risk: read the script first) |
| 17 | #87 | modem comes up (0222 on every boot) | part of `check.sh` modem items; `test-boot.sh modem p1222d-a` | modem `running`, QRTR service 49 (IPA control), Wi-Fi and BT up after the modem is up | no |
| 18 | #328 | modem restart (ipa.ssr_debug) | `echo 1 > /sys/module/ipa/parameters/ssr_debug`; `echo stop > /sys/class/remoteproc/remoteproc0/state`, wait, `echo start`, three times after a cold boot; kernel log `ssr-dbg` lines | phone stays up, Wi-Fi/BT up, `clock query: on`, IPA `on` at the first restart, no `runtime suspended` at the clock query. **Parked by the owner: owner-gated, skip until the owner releases it**; the debug-crash path (second part of backlog P2) stays out | **yes (parked)** |
| 19 | #256 | WoW packet dump | owner unplugs, Wi-Fi on, s2idle (`sleep-check.sh --wifi p1222d-sleep 105`); `python3 -I mainline/android/wifi-ap/wow-packet-decode.py dmesg.txt` | `wow wake` lines decode; shows which packet wakes the phone. Needs a timer of at least 105+50 min: run in its own boot with `androidboot.doha.timeout` of 9000 or more | yes |
| 20 | end | return | `adb shell /vendor/bin/doha_return.sh p1222d-end` (wipes userdata, returns to slot A) | phone on LineageOS, adb answers | no |

Without owner: steps 1-11, 13-17, 20. Owner at the phone: 8 (headset), 9 (card),
5 (tag), 12-A, 19, the part B of 15; owner-gated and parked: 18.

## 8. Time budget (bring-up timer)

The timer is per boot (re-armed each `fastboot boot`), counted from boot, and
shared with every test: size it to the longest segment after one boot.

| Segment | Content | Minutes |
|---|---|---|
| A (one boot) | steps 1-10, 13, 17 plus reading logs | 45 |
| B (3 restarts, each a fresh timer) | step 11, ~6 min per round incl. boot and note-taking | 20 |
| C (own boot) | steps 14, 15, 16 (video-long 3 min + setup, prox A, tether) | 35 |
| D (own boot, only if owner is home) | step 19, timer >= 155 min | 160 |
| E (own boot, owner-gated) | step 18 | 15 |

`androidboot.doha.timeout=5400` (90 min) covers A, B and C if started in that
order and C starts within 90 min of its own boot (it does: each segment is its own
boot). D needs a separate image run or a cmdline repack with a longer timeout; E
needs the owner. Add ~2 min of boot to every segment. Total owner-free: about
100-110 min of phone time plus the 40 min build.

## 9. What needs the owner

1. Go-ahead to switch the mainline kernel checkout to `p1222d` (it holds
   `rebase-74-all` now) and to free disk for the fresh KOUT (96% full).
2. Starting the build (backlog B3: container free, `docker ps` first) and the
   push of `int-p1222d` is Forgejo only; nothing goes to GitHub.
3. Physical: unplug for D and the 12-A hold test, SIM in/out (none needed here),
   a microSD card for step 9, a BT headset for the SCO call, a tag for NFC step 5,
   a moving scene on a screen for `video-long`, a call for 15-B.
4. Step 18, modem SSR / `ipa.ssr_debug` (#328): parked by the owner, only on request.
5. Stop and ask: any NFC firmware download in step 5; any avc denial that suggests
   a policy widening (reading persist, `/dev/snd` writes by spk-prot: `apply`
   must stay refused here).
6. Decisions: deepsleep-232 as p1222e-ds after p1222d, hardening-364 as its own
   image, qcom-open-daemons pin bump separate (backlog 112), and whether to merge
   the product-only branches (keystore, bt-sco, sd) to master from this run's result.

## 10. Open points and unverified items

- The scratch merge only proves the merges and the patch count; no `git am`
  on the kernel, no `check_vintf`, no sepolicy compile, no build.
- Section 6's kernel step names (`config`, `kernel`) come from the script header and
  FIRST-BOOT.md; verify with the usage line before running.
- NFC firmware: the image installs no `lib*_fw.so`, so the HAL cannot reflash the chip.
- Step 6's exact output format (`version=500`) is from MERGE-QUEUE/backlog text, not seen on a phone.
- Backlog item numbers: this plan covers 104 and 105; 106 and 112 remain.

## 11. Product merge and host checks (backlog 106, 2026-12-22)

Product branch **`p1222d-product`** on Forgejo (`ff6aca8`): `origin/master`
(`d3ed894`) plus the 15 product branches of section 6, merged in that order,
58 commits, 214 kernel patches, `ls mainline/patches | cut -c1-4 | uniq -d`
empty, no conflict markers left. The image build can use it directly (it
replaces the `int-p1222d` step of section 6). Not a PR: nothing to merge to
master.

Conflicts, all resolved keep-both as section 3 says: nfc-hal-235 `device.mk`
(master's lights block, then NFC; ClearKey stays below), qg-warm-302
`init.doha.rc` (NFC block, then the battery comment over `on post-fs-data`),
spk-prot-366 `device.mk`, `doha_helpers.te`, `file_contexts` (nfc lines, then
spk-prot), bt-sco-233 `AUDIO.md` (bt-sco first), video-long-238 `CAMERA.md`
(modeb text, then video-long). All other merges were clean.

Checks, real host tools from `~/android/doha-24.0-mainline/out`, method of
`sepolicy-vintf-precheck.md`, scratch in `/tmp/spchk/o2`, no `m` build:
- **Sepolicy**: the build's own m4 step (vendor_sepolicy.conf, all device `.te`
  files of the merged dir), `checkpolicy -C -M -L`, `version_policy`,
  `build_sepolicy filter_out`, then `secilc` over plat + system_ext + product +
  mapping + vendor **without `-N`** (the build passes `-N`, so it never checks
  neverallows): compiles, "Checking Neverallows" ran, no violation. Control: one
  `allow untrusted_app kmsg_device:chr_file write` makes the same compile fail
  ("Failed to build policydb"); the same bad rule passes with `-N`, so the failure
  is the neverallow check. Reverted (it only existed in a scratch cil).
  The new domains `doha_nfc_sku`, `doha_battery`, `doha_spk_prot`, `hal_nfc_default`
  and the type `nfc_vendor_data_file` are in the compiled conf.
- **checkfc** on the merged `file_contexts`, `service_contexts` (`-s`) and
  `property_contexts` (`-p`) against that policy: all rc 0. Control: a label with
  an undefined type is rejected (rc 1).
- **VINTF** (`checkvintf --check-compat` with `--dirmap` per partition on a copy
  of the mainline out's vintf dirs, which already hold ClearKey, lights, keymint,
  health, usb etc.): current out COMPATIBLE; + NXP NFC fragment
  (`nfc-service-nxp.xml`: `android.hardware.nfc` v1, `vendor.nxp.nxpnfc_aidl`)
  without the device matrix entry INCOMPATIBLE (control); + the fragment and
  nfc-hal-235's `framework_compatibility_matrix.xml` (assembled with
  `assemble_vintf` onto the existing device matrix) **COMPATIBLE**. ClearKey
  matches the 202604 matrix (`android.hardware.drm` 1-2, `.*` instances). The
  keymint feature (#293) and bt-sco have no VINTF content; the 202604 keymint
  fragments in the out stay COMPATIBLE. Caveat as before: `assemble_vintf` drops
  `optional="true"` from the NXP HAL, so it becomes required: fine while the NFC
  manifest fragment is always installed.
- **Audio policy XML**: `xmllint --xinclude --schema
  hardware/interfaces/audio/7.0/config/audio_policy_configuration.xsd` on the
  device `audio_policy_configuration.xml` with its includes (primary, r_submix,
  the new bt-sco `bluetooth_audio_policy_configuration_7_0.xml`, volumes from
  frameworks/av): **validates**; the module files alone are not valid roots, so
  the top file is the test. Control: renaming one `tagName` of the `BT SCO Headset`
  port fails with the `routeSinkRef` keyref error. Ports in the file: BT SCO,
  BT SCO Headset, BT SCO Headset Mic, BT SCO Car Kit.
- `xmllint` and `checkvintf` come from the 24.0-mainline out (the host has no
  xmllint).

Not covered: the image's `check_vintf` step (the framework matrix as the build
assembles it, system/vendor property ownership tests, `sepolicy_tests`), runtime
denials, whether the sysfs paths of the genfscons exist, the config fragments
(section 5, needs the kernel `config` step), and `proxinject`/`doha_proxinject`
needing enforcing-mode rules (step 15 of the phone list). The build's check is
still the final word; none of the four host checks found a blocker.


## 12. Build and phone run (2026-12-22)

Kernel: worktree on `693c2e04e3f1`, `git am -3` of the 214 files of
`p1222d-product`. **0214 contains two mbox messages** (review-fixed 543-line
`nq-nci.c` first, the old 508-line one second): the second fails add/add, so it
was skipped (`git am --skip`); the built driver has `pm_wakeup_dev_event` and
`allow_fw_dl`. The product patch file should be fixed. **0213 lacks
`#include <linux/hex.h>`**: `wmi.c` does not build with `CONFIG_ATH10K_DEBUG=y`
(`bin2hex` undeclared); I added the include as an extra commit on kernel branch
`p1222d` (`~/android/doha-mainline-kernel`, 215 commits, not in the patches).
KOUT `~/android/doha-mainline-kernel-out-p1222d`; `config` with `ANDROID=1` and
an extra fragment `CONFIG_ATH10K_DEBUG=y`: no "wanted" lines; `.config` has
NFC_NQ_NCI=y, NFC_NXP_NCI off, NLS_UTF8=y, EXFAT_FS=y, QCOM_IPA=y,
INPUT_AW8695=y, PMI632 charger, DOHA_CAMERA=m, Rust binder, ATH10K_DEBUG=y
(PM8916_WATCHDOG=m, not y). Image `p1222d-t5400-enforcing-adbkey` built
(sync: qcom-open-daemons 457 passed; build incl. check_vintf, no failure).
Logs: `~/doha/mainline/logs/p1222d/` (the run itself: `logs/p1222d-a`, link `p1222d/a`).

| # | Item | Result |
|---|---|---|
| 1 | cold boot | PASS, adb after 45 s, 7.4.0-rc5-doha+ |
| 2 | enforcing, denials | Enforcing. 19 denials (`check.sh` avc_denials FAIL, the only item that differs from p1222c): `hal_light_default` search `sysfs_backlight` dir (8), `nfc` (com.android.nfc) search `nfc_vendor_data_file` dir (1), `system_suspend` read of sysfs wakeup_source files (10), `shell` syslog_read (from my dmesg). None from doha_nfc_sku, doha_battery, doha_spk_prot, hal_nfc_default. Not widened. |
| 3 | check.sh | 13 PASS, 1 FAIL (avc), 2 SKIP (wifi, no SIM). `compare p1222d-a p1222c`: only avc_denials differs |
| 4 | NFC node | `/dev/nq-nci` nfc:nfc `nfc_device`, `vendor.doha.nfc=present`, sku `nfc`, features nfc, nfc.any, nfc.hce |
| 5 | NFC HAL | HAL + com.android.nfc running; CORE_RESET_RSP / CORE_INIT_RSP answered, `FW Version: 11.41.1d`; "unable to load the library file" (no download). IRQ `nq-nci` count 154 flat over 10 s with NFC on (`dumpsys nfc` mState=on). `svc nfc disable` took 1.7 s, count +10 on the way down then flat over 10 s; `svc nfc enable` +136 (init), flat afterwards. (`cmd nfc enable` does not exist: use `svc nfc`.) Tag test: owner. |
| 6 | #293 | `feature:android.hardware.hardware_keystore=500`, no strongbox |
| 7 | #366 | `nofw`; spk-prot-selftest 44 passed, 0 failed |
| 8 | #233 | bt-profile-check 2 cycles verdict PASS, 0 crashes; policy lists BT SCO, Headset, Headset Mic, Car Kit; both props true |
| 9 | #367 | node label `sysfs_devices_block`, NLS_UTF8/EXFAT y, no mmc lines or errors, empty slot. Card steps: owner |
| 10 | #302 | `PMI632 PON (log only) ... cold boot`; `doha_battery: no saved level`; cc_saved = charge_counter (3837372 both) |
| 11 | #302 | 3 warm restarts: `gave the driver 3837371 / 3836938 / 3836526 uAh, 52/47/49 s old`, `saved level 96 % ... taken`, starts at 96 % each, `/data/vendor/doha_battery` gone after each |
| 13 | #237 | no `doha.panel` on the command line; touch `FocalTech FT8719` |
| 14 | #347 | **needs `persist.vendor.doha.camera.rear 1` + restart first** (default rear off; my first two runs forgot it, 1 camera, s5k2x5 only). With it: `PASS hal: fast sensor mode found`. dumpsys 60 fps check FAIL by the script's parse (ranges `int32[6]` present, "0 cameras"), and the UI part aborts (no 'Video' label / rec-stop in the camera app, screenshots in `p1222d-cam3/video/`). Not reproduced; `video-long` skipped (owner, scene). |
| 15 | #268 | part A FAIL: `dumpsys sensorservice hal_bypass_replay_data_injection doha_proxinject` answers INVALID_OPERATION, no injection mode, no avc denial (`/system_ext/bin/doha_proxinject` is labeled `system_file`). Sensor ltr2568 listed, no wake-up variant. Part B: owner |
| 16 | #254 | `svc usb setFunctions ncm`: gadget up, host interface appears; the phone's netdev is **`usb0`**, not `ncm0`; no DHCP lease (8 discovers); with phone `usb0` 192.168.42.129/24 and host STATIC 192.168.42.1/24: 5/5 ping lost (pcap kept). Host routes, resolv.conf and NetworkManager state unchanged after `down`. No avc. Not working: needs the Settings USB-tethering toggle (an owner action) or debugging. |
| 17 | #87 | modem remoteproc running, QRTR service 49 (IPA control) seen, `ipa ... modem running event` at 32 s, Wi-Fi (wlan0/1) and BT up |
| 18, 19 | | skipped (owner, parked) |
| 20 | return | `doha_return.sh p1222d-end`: back on LineageOS 24.0-20261201, SIM absent, `svc data disable` and `device_provisioning_mobile_data 0` set, no connected MOBILE network, only a link-local fe80 address on rmnet_data*, no global v4/v6 |

Not done: owner steps (tag, card, headset, 12-A unplug, 15-B call, video-long scene,
19 WoW dump needs a 9000 s timer image), step 18. The WoW dump itself
is built in (ATH10K_DEBUG=y) but untested.

## p1222e build (2026-12-22, build only, no phone)

Product branch `p1222e-product` (Forgejo, `339d42e`) = `p1222d-product` plus, in order:
`sepolicy-avc-231` (the 19 avc denials of p1222d), `usb-tether-254` (whole branch:
`ncm%d` ifname, RRO, run-tether.sh; p1222d-product had none of its commits),
`prox-test-268` (new frameworks/native patch `0001-sensorservice-userdebug-check...`,
applied by build.sh `apply_patches`: "applied frameworks/native" in the sync log; its newer
proxinject and prox-screenoff-test.sh won the add/add conflicts), `test-lib-87` (clean),
`spk-fw-366` (20d8158, CS35L41 firmware into /vendor/firmware/cirrus/; merged mid-build,
so the build was stopped at 56 %, re-synced and resumed incrementally).
Conflicts: init.doha.rc and ANDROID-USERSPACE.md (usb-tether; kept the newer `ncm%d` text).
Kernel patches unchanged (214, no diff to p1222d-product): kernel reused (KOUT
`~/android/doha-mainline-kernel-out-p1222d`, branch p1222d with the hex.h fix).
Host check before the build (method of sepolicy-vintf-precheck.md): vendor policy compiles
with `secilc` without `-N` (neverallows checked); checkfc rc 0 for file, service and
property contexts.
Image: `~/doha/mainline/android/p1222e-t5400-enforcing-adbkey/` (NAME p1222e-t5400, ADB_KEY,
slot suffix _b, doha.timeout 5400): boot.img and super images present; sync ran the
qcom-open-daemons tests (457 passed); build incl. check_vintf ok. Logs
`~/doha/mainline/logs/p1222e/`. Phone step waits for the owner's GO.
