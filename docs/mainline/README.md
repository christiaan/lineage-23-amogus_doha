# docs/mainline: index

Index of the mainline-kernel and Android docs for doha (#87). Each line gives
the topic, the tickets it covers, the state from `SM6125-STATUS.md` (the
"Mainline status" table; "no row" means the doc has no row of its own
there), and the date of the newest commit touching the file
(`git log -1 --format=%cs -- <file>`). Start with
[SM6125-STATUS.md](SM6125-STATUS.md).

## Boot and kernel

- [FIRST-BOOT.md](FIRST-BOOT.md): boot 1, the first mainline boot attempt. Tickets #363, #87, #157. State: base SoC DT upstream, boots on 7.4 final (p74a). 2026-12-23.
- [BOOT2.md](BOOT2.md): boot 2, cpufreq, TSENS, remoteprocs, Wi-Fi, GPU and DSI panel in our patches 0004-0015. Tickets #154, #87. State: "ours" rows. 2026-12-22.
- [INTERCONNECT.md](INTERCONNECT.md): boot 3, SM6125 interconnect driver and NoC paths (0016-0025). Tickets #87, #310, #232. State: "ours". 2026-12-23.
- [BOOT4.md](BOOT4.md): boot 4, touch drivers and panel variant selection. Tickets #87. State: FT8719 touch works; HX83112A untested (#237). 2026-12-23.
- [BOOT5.md](BOOT5.md): boot 5, firmware in the initramfs and the boot report. Tickets #150, #87, #176, #132. No row. 2026-12-05.
- [BOOT6.md](BOOT6.md): boot 6, the first boot on hardware with TSENS read in the initramfs. Tickets #157, #149, #87, #155, #151, #150. State: boots; TSENS row "ours". 2026-12-05.
- [DTBS-CHECK.md](DTBS-CHECK.md): dt-schema check of the doha DTB. Tickets #237, #232, #258. No row. 2026-12-23.
- [CHECKPATCH.md](CHECKPATCH.md): checkpatch ledger of the 20 newest kernel patches and the drafts. Tickets #232, #258. No row. 2026-12-24.
- [WATCHDOG.md](WATCHDOG.md): hardware watchdog. Tickets #252, #87, #76, #256, #212, #157. No row. 2026-12-22.
- [SPLASH-SMMU.md](SPLASH-SMMU.md): splash screen and apps_smmu. Tickets #149, #87. No row. 2026-12-04.
- [SLOT-SWITCH-252.md](SLOT-SWITCH-252.md): booting mainline from slot B without a PC (design). Tickets #302, #252, #215. State: design only, nothing written to the phone; #252 is on master (#388). 2026-12-22.
- [RECOVERY.md](RECOVERY.md): recovery inside the boot image. Tickets #1080, #257. State: installed on the test unit; updates by sideload keep /data; factory reset from Settings works. 2026-12-31.
- [KERNEL-74-MOVE.md](KERNEL-74-MOVE.md): desk comparison of the p1222d kernel patches against the v7.4 rebase (#363), patch by patch.

## Display, touch and camera

- [PANEL-SELECT.md](PANEL-SELECT.md): choosing the panel and touch controller at boot (option C). Tickets #87. State: implemented in boot 4 (patch 0031). 2026-12-23.
- [TOUCH.md](TOUCH.md): FocalTech FT8719 and Himax HX83112A drivers. Tickets #176, #87, #154. State: FT8719 works; Himax untested (#237). 2026-12-23.
- [LCDB.md](LCDB.md): PMI632 LCDB panel bias. Tickets #154, #87, #285, #231. No row of its own; the panel rows depend on it. 2026-12-16.
- [CAMERA.md](CAMERA.md): camera and video research (#221), and the results on the phone. Tickets #239, #347, #127, #253, #238, #221, #357. State: "ours, streams" (camera row). 2026-12-23.
- [REAR-CAMERAS.md](REAR-CAMERAS.md): rear cameras, desk study. Tickets #127, #239. Covered by the camera row (rear driver patches 0195-0198). 2026-12-23.
- [GPU-ISP.md](GPU-ISP.md): software ISP on the GPU. Tickets #239, #317, #87. No row of its own; the camera row is "ours, streams". 2026-12-20.
- [VIDEO.md](VIDEO.md): Venus video decode and encode. Tickets #238, #223, #87, #239, #221. State: works (H.264 decode and encode); HEVC through Codec2 stalls, cause candidates and v4l2_codec2 patch 0005 (backlog 1031). 2026-12-24.
- [HIMAX-TEST-PLAN.md](HIMAX-TEST-PLAN.md): review of the HX83112A panel and touch code for the Himax variant, and the test plan for that unit (#237). State: panel and touch work there; suspend, five fingers and the facts passed with himax-6a; sound failed there, himax-6d tries again and has not run yet. 2026-12-30.

## Audio and peripherals

- [AUDIO.md](AUDIO.md): audio on mainline: APR, ADSP, codec, speaker and call audio. Tickets #224, #189, #194, #155, #268, #266, #87. State: works (#155, #189; call audio #266, #268). 2026-12-23.
- [HAPTICS.md](HAPTICS.md): AW8695 haptics and the vibrator HAL. Tickets #234, #227. State: driver works (felt on the Himax phone); the test unit's motor is broken; boosted clicks felt on the Himax phone, not as stronger; not tested through Android. 2026-12-28.
- [LIGHTS.md](LIGHTS.md): lights HAL and notification LED. Tickets #236, #285, #204, #159. State: status LED master (#381), p1222c PASS; LED not yet looked at. 2026-12-22.
- [NFC.md](NFC.md): NXP PN553 NFC. Tickets #235, #232, #224. State: partial; powers up and answers NCI reset. 2026-12-23.
- [SENSORS.md](SENSORS.md): sensors via the ADSP SSC and the AP side. Tickets #132, #225, #156, #87, #224, #268, #256. State: SSC lists sensors (works, listing); AP side partial. 2026-12-23.
- [GNSS.md](GNSS.md): GNSS on mainline Android. Tickets #227, #231, #24. No row. 2026-12-22.
- [SDCARD.md](SDCARD.md): microSD slot: source review of the card path and the test to run once a card is available (#367).

## Radio

- [MODEM.md](MODEM.md): the modem: rmtfs, tqftpserv, QRTR. Tickets #151, #150, #251, #222, #268, #267, #281. State: modem boots (#150). 2026-12-23.
- [sm6125-adsp.md](sm6125-adsp.md): the SM6125 ADSP, what exists and what to write. Tickets #87, #156. State: ADSP row passed on p74a. 2026-12-04.

## Wi-Fi, Bluetooth and USB

- [WIFI.md](WIFI.md): Wi-Fi (WCN3950, ath10k snoc). Tickets #255, #328, #231, #190, #220, #206, #188. State: works (scan, Android HAL, connect). 2026-12-23.
- [BLUETOOTH.md](BLUETOOTH.md): Bluetooth (WCN3950 on uart9). Tickets #199, #331, #231, #87, #334, #202, #182. State: works (#152). 2026-12-23.
- [USB.md](USB.md): gadget functions, tethering, Wi-Fi Direct. Tickets #255, #254, #244, #250, #23. State: USB partial; unplug release passed. 2026-12-23.

## Power and sleep

- [SLEEP.md](SLEEP.md): suspend, alarms, power key, Doze. Tickets #256, #232, #334, #195, #130, #87, #377. State: suspend partial; idle states and cluster params in (p232a). 2026-12-23.
- [PMI632-CHARGER.md](PMI632-CHARGER.md): PMI632 charger (SMB5) and fuel gauge (QG). Tickets #302, #153, #87, #345, #334, #132. State: "ours, charger off by default" (#153). 2026-12-23.
- [THERMAL.md](THERMAL.md): thermal, cpufreq and the CPU energy model. Tickets #232, #365, #382, #302, #254, #172, #14. State: TSENS and cpufreq "ours"; scales on hardware. 2026-12-23.
- [ENERGY-MODEL.md](ENERGY-MODEL.md): CPU energy model (EAS). Tickets #87, #365, #302. No row (see THERMAL). 2026-12-23.
- [DOZE-ALARM.md](DOZE-ALARM.md): Doze and RTC alarm wake on the mainline image, from a desk study of the Android source (#256).

## Security

- [HARDENING.md](HARDENING.md): kernel CFI and shadow call stack. Tickets #364. State: permissive CFI+SCS booted twice, PASS (p1223d-cfi-1 c14773, p1223f-cfi-1 c15156); enforcing not tried. 2026-12-23.
- [SELINUX-ENFORCING.md](SELINUX-ENFORCING.md): ledger of the SELinux denials seen on the enforcing mainline images (#231).
- [SEPOLICY.md](SEPOLICY.md): how to compile and neverallow-check the mainline sepolicy on the host, without a full build (#231).

## Packaging and updates

- [PACKAGING.md](PACKAGING.md): packaging and updates for the mainline image. Tickets #252, #302, #259, #257, #231, #87, #256. State: docs and scripts; OTA design is a proposal (#252 on master); section 8: sideload zip from LineageOS recovery, first install and data-keeping update pass on the test unit (FocalTech/FPC only). 2027-01-01.
- [FIRMWARE.md](FIRMWARE.md): vendor firmware: the phone's own partitions (Android image), extraction (kernel-only images). Tickets #155, #151, #87, #180, #150, #259, #234, #1091. No row; each firmware is covered in its subsystem row. 2027-01-01.
- [ANDROID-USERSPACE.md](ANDROID-USERSPACE.md): Android 17 userspace on a mainline kernel (HALs, radio service, milestones M1-M7). Tickets #302, #195, #254, #194, #176, #231, #201, #222. State: radio service runs (#222); other milestones mixed, see the flags below. 2026-12-23.
- [LINEAGE-PARITY.md](LINEAGE-PARITY.md): what behaves differently for a user from the regular LineageOS 24.0 build, with the fix for each row. From the built images, not checked on the phone. #87. 2026-12-26.
- [RIL-WORKLIST.md](RIL-WORKLIST.md): every radio HAL method (real, stub OK, not supported) crossed with when Android calls it, and the gaps by ticket. Tickets #360, #281, #295. 2026-12-23.

## Upstreaming

- [UPSTREAM.md](UPSTREAM.md): upstreaming the doha mainline patches. Tickets #334, #331, #258. State: research; owner to sign and send. 2026-12-23.
- [UPSTREAM-READINESS.md](UPSTREAM-READINESS.md): upstream readiness of the passed kernel patches. Tickets #268, #266, #153, #302, #189, #155, #152. No row (see the upstreaming row). 2026-12-23.

## Process

- [SM6125-STATUS.md](SM6125-STATUS.md): the subsystem status table for SM6125 on mainline; the source of the states above. Tickets #232, #237, #190, #153, #234, #268, #236. 2026-12-23.
- [WRITE-AUDIT.md](WRITE-AUDIT.md): audit of every flash, erase and sysfs write verb in the mainline scripts; no unguarded risky write found. Tickets #257, #87. No row. 2026-12-23.
- [BRANCH-AUDIT.md](BRANCH-AUDIT.md): audit of the remote branches not merged into master, with delete candidates for the owner.
- [MERGE-QUEUE.md](MERGE-QUEUE.md): which branches are merged, waiting for a PR or a hardware test, waiting for the owner, or superseded.
- [OWNER-SESSION.md](OWNER-SESSION.md): checklist for the owner-assisted session that needs one flash and one boot of the mainline image.
- [P1222D-PLAN.md](P1222D-PLAN.md): plan for the combined test image p1222d: which branches go in, and the merges done on paper.
- [P1222E-PLAN.md](P1222E-PLAN.md): unattended acceptance list for the p1222e image.
- [P1223F.md](P1223F.md): scope of the p1223f combined image, which replaces p1223d as the image to flash.
- [P1223K.md](P1223K.md): p1223j and p1223k, two phone runs that both got stuck at the return to Android (resolved 2026-12-23 by return-bcb-232, PR 657). Tickets #87, #232. No row. 2026-12-23.

- Tools: `mainline/kernel/patch-number-check.sh [--merge-set a,b,c] [branches]` reads `mainline/patches/` on every origin branch (no checkout) and reports CLASH (one number, two subjects), DUP (one subject, two numbers), GAP and MULTI (several mbox messages in one file); exit 1 on a clash inside the merge set; `--help`, `--selftest`. Ticket #87, 2026-12-22.

- Host selftests: `bash mainline/tests/run-host-tests.sh` runs every selftest of `mainline/` (115 entries on 2026-12-24, `LIST=1 bash mainline/tests/run-host-tests.sh | wc -l`, including `ssc-core-test`, the host test of `ssc_core.cpp`, run alone with `ONLY='^ssc-core'`: the `selftest` mode of the `*-check.sh` scripts, `tests/*-selftest.sh`, the Python `--selftest`s, the two `unittest discover` suites (`mainline/android/tests`, `mainline/tests`), `kernel/upstream-prep.sh --selftest`, `build.sh selftest`, `patch-number-check.sh --selftest`, the C test of the charge-counter driver code) from an explicit list, one `PASS`/`FAIL`/`SKIP` line each, a total line, exit 1 on any FAIL. The last full run (2026-12-24, #87 comment 19641, 109 entries then: 103 PASS, 6 SKIP, 0 FAIL) took about 32 minutes in two halves (687 s + 1242 s; `ssc-core-test` and `build-userspace-selftest` were added afterwards and are not timed), and about 49 minutes under heavy load, so use an outer `timeout` of at least 3600 s (4200 s when loaded). A run stopped by TERM/INT/HUP (e.g. that timeout) prints an `INCOMPLETE: stopped after N of about M tests` line, no `total:` line, and exits 3 (PR 844); a caller must treat a missing `total:` line as a failed run. Per-test times, halves and exit codes: `mainline/tests/README.md`. Needs gcc, python3 and docker (docker is only asked, the usb-tether and wifi-ap tests shim it); desk only. Safety: a shim `adb` and `fastboot` come first on `PATH` and fail loudly, and a test that reaches one is reported as FAIL, so nothing here can touch a phone. SKIP with a reason when the inputs are missing: `kernel/move-74-verify` (needs `~/android/doha-mainline-kernel` and `origin/p1222d-product`), `repack-timeout` (needs an image dir, `SELFTEST_SRC=`); both ran on 2026-12-22. Listed but kept out of the script, run by hand on 2026-12-23 (item 683, no Android build running; commands from the repo root, `-j8`/`nice -n 10`): `TREE=~/android/doha-24.0-mainline bash mainline/android/camera/test/run.sh` PASS ("ok: all camera HAL checks", ASAN+UBSAN, about 2 minutes, needs the camera tree, so not in the script); `bash mainline/tests/sepolicy-hostcheck.sh <checkout> <outdir>` PASS with checkpolicy built per SEPOLICY.md section 1 (m4 exit 0, checkpolicy `-c 30` exit 0 with neverallow checks, only the known `hal_vm_capabilities_default` `omitting avrule` warning; needs checkpolicy and `~/android/doha-24.0/system/sepolicy`, so not in the script); `vdec-dmabuf --selftest CLIP.h264` PASS on the host build (`gcc -O2 -Wall -Wextra -Werror`, sha256(abc) correct, 30 access units in both clips made by `run.sh gen`, which needs docker and network for apt); `tools/debug/smoke-test.sh` NOT RUN, it drives a real phone with adb root (it has no default serial now: it refuses to run unless `ANDROID_SERIAL=<test-unit>`, and refuses the Himax unit `<himax-unit>`; only that guard has a selftest, `smoke-test-serial-selftest.sh`). Variables: `TIMEOUT` (per test, default 300 s), `ONLY` (regex on the test name). Add a new selftest to the list in the script. Ticket #87.

### Host-test coverage audit (2026-12-23, #87, backlog 647)

Every `test_*.py` (`mainline/tests`, `mainline/android/tests`, `mainline/android/wifi-ap/tests`) and the fixture script `wifi-ap/tests/test-wow-packet-decode.py` is now run by `run-host-tests.sh` (the `wifi-ap` directory and `wow-packet-decode.py` were missing before; all pass). Name-grep candidates that turned out covered through another selftest: `discharge-phone.sh` (fake sysfs in `discharge-run.sh selftest`), `lib/camera-thresholds.sh`, `lib/camera-ui.sh`, `lib/camera-dump.sh` (sourced by the `camera-video-check` and `video-long-238` selftests), `tools/c620-cable-suspend.sh` (`c620-selftest`), `tools/plug-log.sh` (`plug-log-selftest`), `tools/u195-cycles.sh` (retired, #683), `tests/test_*.py` (unittest discover). Scripts with no selftest, riskiest first (all `tools/*.sh` get a `bash -n` syntax check in `tools-syntax`):

| Script | Runs as | Touches | Why no selftest |
|---|---|---|---|
| `android/mesa/build-mesa.sh` | host | build tree output only | needs the Android tree and toolchain |
| `android/video-recorder-app/build-apk.sh` | host | deletes its own out dir | needs a LineageOS tree (JDK, aapt2) |
| `userspace/build-userspace.sh` | host | build tree output only | needs a cross toolchain and sources |

Nothing in the list writes sysfs as root without a selftest: the boot-time root scripts under `rootdir/` (`doha_*.sh`, `doha-*.sh`, `modem/*.sh`, `test/*.sh`) each have one. The four listed-but-not-in-the-script tests ran 2026-12-23 (three PASS, `tools/debug/smoke-test.sh` needs the phone), see above.

## Links not checked

All 37 relative file links in `docs/mainline/*.md` point at existing files; none is broken. The 23 anchor links (`file.md#section`, same-file `#section`) all match a heading (checked 2026-12-22; `mainline/tests/doc-anchor-check.py`, run by `run-host-tests.sh`).

## Flags

The stale "not built", "untested" and "not run yet" flags listed here before
were checked on 2026-12-23 (#87, backlog 682) against `SM6125-STATUS.md`, the
logs and the patch files:

- `ANDROID-USERSPACE.md` PMI632 charger notice: fixed by PR 698 (dated fact).
- `ANDROID-USERSPACE.md` section 23 (USB modes): was "Written, not built, not
  run"; built and run on p1215e and p1221a, so the header now says so. NCM
  tethering with a host is still untested, and the section says that.
- `SENSORS.md` hexagonrpcd service (S3) and AIDL sensors HAL (S4/S5): were "not
  built or run"; both are in p1215e and passed the S6 checks (7 sensors
  running), so the headings now say so. The remaining gaps (HAL proximity,
  light, gyro and mag with a client, figure-eight, S7) are listed in "S6
  results".
- `WIFI.md` 0176: still true, kept as a dated fact. The patch header of
  `0176` says "Untested on hardware yet" although run C passed
  (2026-12-19). Rewording the commit text is a separate item (a patch edit).
