# SM6125 on mainline: subsystem status for doha

Ticket #87. This is a survey of what mainline Linux has for the SoC in the
Moto G8 Plus (SM6125, "trinket"), measured against what doha's hardware
needs. It started as a desk survey (2026-12-01, nothing built or booted);
the table was reconciled with the tickets and test logs on 2026-12-22 (the
last column). Sources of the survey part: torvalds/linux master
(files fetched from GitHub on 2026-12-01), the lore thread titles that turned
up in web search, and our own GPL downstream kernel `~/android/doha-kernel`
(cited as `file:line` under `arch/arm64/boot/dts/qcom/`). Items I did not
verify are marked **guess**. The ADSP is covered separately in
`sm6125-adsp.md` and the fingerprint reader elsewhere, so both are only
cross-referenced here.

Status labels: **upstream** (in torvalds master), **partial** (some pieces
upstream, others missing), **out-of-tree** (only in a downstream or
postmarketOS fork, not checked in detail), **missing** (nothing found),
**ours** (written for doha in `mainline/patches/`; the last column says
whether it has run on hardware).

Last column, "Ticket / branch / state" (2026-12-22): **passed** = ran on
the test phone, with the image or log named; **master** = merged; **branch**
= pushed to Forgejo, review only, not built or not run; **owner** = waiting
for the owner and what. Image names are in `~/doha/mainline/android/`, logs
in `~/doha/mainline/logs/<image>/`. `check.sh` is `mainline/android/check.sh`.

Update 2026-12-01 (boot 2, `BOOT2.md`): cpufreq, TSENS, the three
remoteprocs, Wi-Fi, the GPU and the DSI panel are now described in our
patches 0004-0015, mostly by reusing SM6115's bindings and drivers.
The table below marks those rows **ours**.

Update 2026-12-01 (boot 3, `INTERCONNECT.md`): the SM6125 interconnect
driver, NoC nodes and consumer paths are patches 0016-0025.

Update 2026-12-01 (boot 4, `BOOT4.md`): both SPI touch drivers are in
tree with their bindings and DT nodes (patches 0026-0030), and a board
driver picks the panel and touch pair from the boot loader's panel name,
so one image covers both variants (0031, `PANEL-SELECT.md`).

Update 2026-12-01 (boot 5, `BOOT5.md`): no kernel change beyond two
config lines; the initramfs carries the touch, GPU (SQE, zap), ADSP and
CDSP firmware (staged at build time, not in git), and the init writes a
bounded report (remoteproc states, thermal, cpufreq, interconnect
summary, deferred devices, firmware and error lines) into the kernel
log, readable from ramoops on LineageOS after a `fastboot boot` test.

## What doha actually has

Read from the downstream device tree (`trinket-doha-*.dtsi`, `doha-panel.dtsi`):

- Storage is eMMC on `sdhc_1` (4744000.sdhci; `docs/LINEAGE24.0-PORT.md:94`).
  `trinket.dtsi` also describes UFS, but doha does not boot from it.
- Panels: Tianma FT8719 (`dsi_ft8719_tm_video`) and Dongshan HX83112A
  (`dsi_hx83112a_ds_video`), both video-mode DSI.
- Touch is on SPI, not I2C: `qupv3_se2_spi`, with `focaltech,fts_doha` for the
  FT8719 panel and `himax,hxcommon` for the HX83112A, sharing reset gpio 87 and
  irq gpio 88 (`trinket-doha-touch-overlay.dtsi`).
- Charging and gauge are on a PMI632, not the PM6125: `pmi632_charger`
  (`qcom,qpnp-smb5`), `pmi632_qg` (`qcom,qpnp-qg`), `pmi632_typec` and
  `qcom,qpnp-vibrator-ldo` come from `pmi632.dtsi` and are tuned in
  `trinket-doha-common-overlay.dtsi:34-53`.
- Audio is not the Qualcomm internal codec. Doha uses a Cirrus Logic
  `cs48l32` audio DSP/codec on SPI (`qupv3_se8_spi`, `trinket-doha-audio-overlay.dtsi:341`)
  plus two `cs35l41` smart amplifiers (receiver and speaker, I2C addresses 0x40
  and 0x41, line 238 onwards). The sound card is Motorola's
  `qcom,sm6150-moto-asoc-snd`. The ADSP speaks APR (`qcom,q6core-audio`,
  `trinket-audio.dtsi:34`), not AudioReach/GPR.
- Haptics: `awinic,aw8695_haptic` (`trinket-doha-haptic-overlay.dtsi:32`).
- NFC: `qcom,nq-nci` at I2C 0x28 (NXP NQ-series; `trinket-doha-nfc-overlay.dtsi`).
- Sensors: `Semtech,sx933x` capacitive proximity (SAR) and `st,stmvl53l0_i2c`
  laser ranger (`trinket-doha-sensor-overlay.dtsi`).
- Wi-Fi and Bluetooth: WCN3990 family (`icnss` node at C800000,
  `bt_wcn3990`, `trinket.dtsi:2057,2967`); the Bluetooth core reports a
  WCN3950 (`BLUETOOTH.md`).
- Display stack: `qcom,dsi-ctrl-hw-v2.3` and `qcom,dsi-phy-v2.0` (14 nm).
- CPU frequency: downstream uses OSM (`qcom,clk-cpu-osm-trinket`, `trinket.dtsi:870`).

## Status table

| Subsystem | Doha hardware | Mainline status | Source | Work needed | Ticket / branch / state |
|---|---|---|---|---|---|
| Base SoC DT | SM6125 | upstream | `sm6125.dtsi` (1645 lines); boards ginkgo, willow, laurel-sprout, Sony pdx201 | New `sm6125-motorola-doha.dts` | master; boots on 7.4 final (p74a, 14 PASS) |
| GCC, dispcc, gpucc | SM6125 | upstream + ours | `drivers/clk/qcom/gcc-sm6125.c`, `dispcc-sm6125.c`, `gpucc-sm6125.c`; gpucc node in patch 0012 | Done | master; in every booted image |
| RPM clocks, rpmpd | RPM over glink-smd | upstream | `rpmcc-sm6125`, `sm6125-rpmpd` in `sm6125.dtsi:200,207`; `clk-smd-rpm.c` `rpm_clk_sm6125` | rpmpd has only VDDCX/VDDMX; no LPI domains (see ADSP doc) | master; in every booted image |
| Interconnect | SM6125 NoCs (BIMC, CNOC, SNOC + QUP/MMRT/MMNRT virtual) | ours | `qcom,sm6125.yaml` + `sm6125.c` (patches 0016/0017, from `trinket-bus.dtsi`, modelled on `sm6115.c`), NoC nodes (0018), paths for QUP, SDHC, USB, MDSS, GPU (0019-0023), CPU BWMON (0024/0025); see `INTERCONNECT.md` | Boot it (boot 3); check RPM votes and bus rates after `sync_state`; QoS programming later | master (0016-0025); in the kernel that boots as p74a |
| PM6125 regulators | PM6125 via RPM | upstream | `qcom_smd-regulator.c` `rpm_pm6125_regulators` | Per-board supplies in the doha DT | master; in every booted image |
| PM6125 pon, resin, rtc, adc, gpio, temp | PM6125 | upstream | `pm6125.dtsi`: pon, pwrkey, resin, temp-alarm, adc5, adc-tm5, rtc, gpio | None beyond the DT | master; in every booted image |
| PMI632 (typec, vbus, vib, lpg, adc, gpio) | PMI632 | upstream; typec, vbus, adc in ours (#153) | `pmi632.dtsi` included by the doha DT since patch 0057; `bat_therm` channel added (0053, 0056) | LPG status LED: see the LED row. Vibrator: see Haptics | master; LPG: #236 (LED row) |
| Charger and fuel gauge | PMI632 SMB5 + QG | ours, charger off by default (#153) | `qcom_pmi632_charger.c` (patch 0055): read-only until switched on, 4.2 V / 500 mA caps, software zones, voltage-based capacity plus a software coulomb count that bounds its hold and start paths (0207, 0208, #302); no QG driver | Attended charging test (`PMI632-CHARGER.md`); a real QG driver | #302: 0207 passed cable-in on p302w (check.sh exit 0); `qg-warm-302` is superseded (patches 0215/0216 and the saved-level host test are on master, PR 495; MERGE-QUEUE.md), and 0224, 0225 (PRs 487, 512) and 0241, 0242 (PRs 696, 702) are on master; owner: unplugged runs, phone test of warm start |
| eMMC (SDC1), SD (SDC2) | eMMC + SD | upstream | `sm6125.dtsi:728,756` (`qcom,sm6125-sdhci`) | Pin and regulator setup (copy ginkgo) | eMMC: master, boots. SD: #367 `sd-367` is superseded (its commits are on master, MERGE-QUEUE.md), `sd-check.sh` on master (PR 852), still no phone run; owner: a card |
| USB (dwc3 + QUSB2 PHY) | USB 2 HS PHY, QMP USB3 PHY | partial (suspend: GDSC retention, patch 0061, and dwc3 wakeup source, patch 0065, #195; unplug release passed 2026-12-13, plug-in wake: patches 0078-0080 and the 0065 SetAddress fix, #244, owner test 5/5 passed 2026-12-14; enumeration grace: patch 0290, #1043, compiled only) | `sm6125.dtsi:1196` dwc3; `:685` qusb2 (`msm8996-qusb2-phy`); no QMP USB3 node | No SSPHY needed: doha is USB 2.0 only. Downstream `trinket-doha-common-overlay.dtsi:23-31` sets `&usb_qmp_phy` `status = "disabled"`, `usb-phy = <&qusb_phy0>, <&usb_nop_phy>` and `maximum-speed = "high-speed"`; GSMArena, PhoneArena and Ubergizmo list USB 2.0 Type-C (web, 2026-12-24; see `USB.md`) | master; owner plug-in test 5/5 (#244); `svc usb setFunctions mtp` switched and back on p232a; #254 `usb-tether-254` merged into master: p1222c read-only PASS, tethering untested; USB 2.0 only (PR 924); [USB index](USB.md) |
| Type-C role switching | PMI632 typec | upstream; works on doha (#153) | `qcom_pmic_typec.c`; doha DT patch 0057 | Sink/UFP with a PC checked; OTG (source/host) not tried | master (#153) |
| Display controller | MDSS/DPU 5.4 | upstream; enabled in ours | `dpu_5_4_sm6125.h`; `sm6125.dtsi` (mdss, dpu, dsi-ctrl, 14 nm dsi-phy, dispcc); doha DT enables it in patch 0014 | Panel bias: PMI632 LCDB driver (0041-0044, #154), blank/unblank cycles the bias (`LCDB.md`) | passed: p74a `display` PASS (1 DSI connector) |
| Panel: Dongshan HX83112A | DSI video | ours | generated `panel-motorola-doha-hx83112a.c` (patch 0003), binding in 0013; selected at boot by `motorola-doha-variant.c` (0031) | **works** (2026-12-27, initramfs image `himax-237a` on the Himax unit): the selector read `mmi,panel_name`, the owner saw the console. Blank/unblank and brightness not tried | owner: borrowed Himax phone again (#237) |
| Panel: Tianma FT8719 | DSI video | ours | generated `panel-motorola-doha-ft8719.c` (patch 0003), binding in 0013, wired in the doha DT (0014), stock power order and LCDB bias (0043-0044) | Runs (p74a: `display` PASS, FT8719 touch present) | passed: p74a, p1222c |
| GPU Adreno 610 | A610 | ours | msm drm: `a6xx_catalog.c:741` (0x06010000, `a610_zap.mdt`); GPU, GMU wrapper, gpucc, GPU SMMU and OPPs in patch 0012; `gfx-mem` path and per-OPP DDR bandwidth in 0023 | Zap/SQE firmware in the boot 5 initramfs (`BOOT5.md`) and in the Android product's `/vendor/firmware`; **runs SurfaceFlinger and HWUI under Mesa freedreno** (M5, `ANDROID-USERSPACE.md` section 16), no faults or hangs in a 14-minute run | passed: p74a `gles` PASS (freedreno FD610) |
| Mesa | freedreno a6xx | upstream, plus one backported fix (BO metadata) | Mesa 26.1 built with meson + NDK for Android (`mainline/android/mesa/`) | **Works**: GLES 3.2 (`FD610`) for SurfaceFlinger and HWUI (M5, #180); turnip loads but exposes Vulkan 1.0 only on A610 | passed: p74a `gles` PASS, GLES 3.2 Mesa 26.1.0-devel |
| Modem (MPSS) | Q6 | **boots** (#150) | `qcom,sm6125-mpss-pas` (patches 0004/0005), node + smp2p + glink edge (0010), pd-mapper table (0015), rmtfs carveout at the stock buffer's address (0038); firmware, EFS copies, `rmtfs -r` and `tqftpserv` in the initramfs, ~45 QMI services incl. WLFW | `MODEM.md` ("Bringing the modem online (#222)"); the modem goes **online** once SMEM item 134 is filled (patch 0072, tested without SIM); SIM registration unchecked, IPA data, SMS, EFS writes (rmtfs on the real partitions) not done | passed: p74a `modem_fw` PASS; radio not checked (no SIM). #328 SSR: patch 0222 merged (PR 530, MERGE-QUEUE.md), p1223d phone run passed (#87 c14589), `ssr-check.sh` on master (PRs 497, 901); Wi-Fi after a modem restart: candidate patch 0243 in PR 902, needs a phone test |
| ADSP | Q6 | ours | `qcom,sm6125-adsp-pas`, node with FastRPC (0010); see `sm6125-adsp.md` | Firmware in the boot 5 initramfs (`BOOT5.md`, ADSP and CDSP auto-boot); APR/audio nodes | passed: p74a `audio_card` and `sensors` PASS |
| CDSP | Q6 | ours | `qcom,sm6125-cdsp-pas`, node with FastRPC (0010) | Firmware | master; no separate check |
| IPA v4.2 | IPA + GSI | **probes, modem handshake done** (#197) | `ipa@5840000` with the `qcom,sc7180-ipa` fallback (0062-0064), `ipa_fws` loaded by the AP from the initramfs, `CONFIG_QCOM_IPA=y`, `CONFIG_RMNET=y` | `MODEM.md`; `rmnet_ipa0` is DOWN, no data session tested | master; #328 patch 0222 merged (PR 530), p1223d phone run passed (#87 c14589, MERGE-QUEUE.md) |
| Wi-Fi (WCN3950) | ath10k snoc | **works** (#151 scan, #186 Android HAL and supplicant, #190 connect) | node at 0xc800000 (0011), supplies in the doha DT (0014), MSA region hyp-assigned by ath10k (0039), no quiet mode on WCN3990 firmware (0040); `firmware-5.bin` and `board-2.bin` (from `bdwlan_doha_ipa.bin`) in the initramfs | `WIFI.md`; connects to a WPA network in Android (#190, patch 0058). Phone hang at a modem stop (#998, open): fixed by patches 0299-0301, passed on p1255, the test unit's image on 2026-12-31 (44 modem stops without a hang); the control run without 0299 is not done (`WATCHDOG.md`), the phone's own MAC address from the boot loader (#188, patch 0059), no 3 s key-removal wait on disconnect (#206, patch 0060); adb over Wi-Fi wakes the phone from suspend (#220, 0075-0077); only the XT2019-1 test unit tried. Left: the ARP/EAPOL wake patterns have not fired yet and the 10-minute idle check is pending (#220), hotspot stop condition (a second phone joining) and data inside a Wi-Fi Direct group (#255; Wi-Fi Direct discovery and group formation against a host peer pass, hotspot start passes), harmless HAL log noise (`WIFI.md`); a DFS channel (5520 MHz) was scanned but association on one was not tested | passed earlier (#190); p74a `wifi` SKIP (no network). #255 hotspot: host scripts on master (#390), no real card test; #256 `wow-dbg-256` patches 0212/0213 are on master (MERGE-QUEUE.md); owner: second phone |
| Bluetooth (WCN3950) | UART, `hci_qca` | **works** (#152) | uart9 (0036), `qcom,wcn3950-bt` child with the four supplies (0037), `hci0` up with the bootloader's BD address, radio checked both ways | `BLUETOOTH.md`; Android HAL (#182) and profiles (#199: HID, A2DP, AVRCP, HFP signalling); SCO call audio over slimbus not done (#233, open) | passed: p74a `bluetooth_toggle`; #334 p334a 9/9 (BT after s2idle). #233 `bt-sco-233` edit only, not built; owner: headset |
| Audio (ADSP side) | APR + q6afe/q6asm | **works** (#155, #189) | `apr` node with q6core, q6afe, q6asm, q6adm copied from sm6115 (patch 0047); ADSP firmware answers APR, no q6 patch needed (`AUDIO.md` section 0) | Used by the Android audio HAL since M8a (#189); see `sm6125-adsp.md` | passed: p74a `audio_card` |
| Audio codec | Cirrus cs48l32 (a CS48L31 on doha) + 2x cs35l41 | ours, speaker works (#155, #189) | cs48l32 accepts the CS48L31 ID (0045), doha DT (0046), machine driver `motorola-doha.c` (0049), card node (0050); speaker playback confirmed by ear by the owner (2026-12-05), built-in mic capture path in Android (M8a) | Built-in mics, earpiece and headset jack (WCD937x) are M8b (#224, open); cs35l41 protection firmware not loaded (`AUDIO.md`); only tested on the XT2019-1 unit | passed (speaker by ear, 2026-12-05). #366 `spk-prot-366` is superseded (commits on master, MERGE-QUEUE.md); `CAL_*` write passed on p1223c (MERGE-QUEUE.md, `calfail-366`); route wait (PR 896) and play check (PR 900) open |
| Call audio | modem to ADSP voice path (q6voice) | **works** (#266, #268, 2G CS calls) | out-of-tree q6voice series (Gerhold, Knecht, Pflüger, Acayan; patches 0094-0108) plus ours: TX_CODEC_DMA_TX_3 uplink (0109), 7.4 build (0110), APR services @9/@a/@b (0111), VoiceMMode1 front end (0112), fixes 0116, 0119, 0120, 0150 | Sound both ways in real 2G calls (2026-12-16, prepaid SIM), earpiece and speakerphone. Left: echo over a longer call, incoming calls, playback during a call, ADSP crash in a call (`AUDIO.md` section 5); VoLTE not started (#240) | passed in 2G calls (2026-12-16). #268 `prox-test-268` merged into master, not run on a call; owner: SIM calls. #295 emergency-check.sh on master (the `ecall-295` branch is gone), host tests only; owner: SIM. #281 host tests only (the `dsds-d1b-281` branch is gone); owner: go-ahead |
| Video (Venus) | Venus AR50 + videocc | **works** (#223) | `videocc-sm6125` (0067-0068), `qcom,sm6125-venus` with the `sc7180-venus` fallback (0069), nodes (0070), doha enable (0071); H.264 decode and encode checked on hardware; Venus decodes HEVC and VP9 too (2026-12-24, #238), but Android registers the H.264 and VP9 decoders only (PR 937 merged); HEVC stays off until PR 952 (open) passes on an image, and WIP PR 956 (open) turns it on | Codec2 HAL in Android (#238); `gcc_video_axi0_clk` has no consumer and needs none (downstream trinket does not use it either; `VIDEO.md`) | master; #238 `video-long-238` is superseded (on master, `video-long-238.sh` checks only `c2.v4l2.avc.decoder`), HEVC and VP9 clips made (PR 926); owner: video scene |
| Camera | CAMSS (CSID 5.0 downstream) | **ours, streams** (#239, #347) | CAMSS binding, driver entry and DT node with CCI (patches 0153, 0154, 0156), S5K2X5 front sensor driver (0157-0159), S5KGM1 rear driver (0195-0198, 1920x1080 at 60 fps mode 0204-0206); libcamera software ISP and a camera HAL; the rear camera is off unless `persist.vendor.doha.camera.rear` is 1 | `CAMERA.md`; front gives good RAW frames at 30 fps; the other two sensors have no driver; the CPU soft-ISP reaching 60 fps is open | #347: p347i `check.sh` no FAIL, 2 cameras; `camera-modeb-347` commits (incl. review fix 731929e) are on master under other hashes (`git cherry`), no phone run of that content. #239 `chroma-239` on master (#387). p74a: 1 camera (rear off by default) |
| Thermal (tsens) | tsens-v2 | ours | `qcom,sm6125-tsens` (0006), node and 15 zones (0009) | Read on hardware in the initramfs since boot 6 (`BOOT6.md`: all TSENS zones); logged under load on Android once (p1223o-3, 2026-12-23: tsens only, FAIL by design at the 60 C abort, `THERMAL.md` "Load run"); PMIC thermistor zones are in PR 675 (patch 0238, open), not built or run; the read-only Android thermal HAL is merged (PR 671), host-tested only (`THERMAL.md`) | master; #232 open (no throttling tuned); [thermal index](THERMAL.md) |
| CPU frequency | OSM | ours | OSM uses the `qcom,cpufreq-hw` v1 layout (same offsets as downstream `clk-cpu-osm.c`); `qcom,sm6125-cpufreq-hw` (0007), node (0008) | Scales on hardware (614-1804 MHz little cluster, gold cluster: patch 0008 only fixed its missing policy, 300-2016 MHz after the fix, but it stayed at 2016 MHz; `BOOT6.md`); the LUT versus downstream's 12 rows is unexplained; CPU idle states: see "CPU idle: PSCI OSI (#232)" | master; #365 energy model: master (#382), passed p1222c (EM for cpu0 and cpu4); [cpufreq and energy model index](THERMAL.md) |
| Suspend / sleep stats | RPM stats | partial | `rpm-stats` node at `sm6125.dtsi:1262`; PSCI present | Idle states and CPU/cluster domains are in (patch 0083, p232a: all CPUs enter state1, cluster GDHS and PC used; PSCI section below). rpm-stats and a suspend drain measurement are not done | idle: passed p232a (5 min screen off). R1 cable-in sleep passed (p1227-r1: 120 suspends in 6313 s); its 60 s wakes are the health HAL's alarm while a charger is online, not the kernel (`SLEEP.md` "R1 cable-in: 60 s wakes", PRs 930, 932, 935). #232 `deepsleep-232` still has 5 commits not on master; owner: unplugged runs (#232, #256) |
| Touch: FocalTech FT8719 | SPI | ours | `focaltech_ft8719.c` + binding (patches 0026/0027), node on `spi2` (0030); see `TOUCH.md` | **Works**: test init (boot 6) and Android 17, owner tapped (#176) | passed: p74a `touch` PASS (FT8719) |
| Touch: Himax HX83112A | SPI | ours | `himax_hx83112a.c` + binding (0028/0029), node (0030), enabled on DS units by the selector (0031); blob in the Android product (#176) | **works** with 0282 (2026-12-27, initramfs image `himax-237d` on the Himax unit): 50 touches over the whole screen, no reloads (HIMAX-TEST-PLAN.md). Multi-touch, suspend and Android not tried | passed: himax-237d |
| Haptics | AW8695 | ours | `aw8695.c` + binding (patch 0073), DT node (0074), `CONFIG_INPUT_AW8695=y`; waveform blob `aw8695_haptic_doha.bin` in `/vendor/firmware` (#234, section below) | **The driver works**: vibration felt on the borrowed Himax phone (test image from RAM, 2026-12-28). The test unit's own motor is broken or disconnected (76 ohm or more instead of 22), so nothing is felt there. The AIDL vibrator HAL runs (oneshot 300 ms ok on p1215a, #87 state comment). Boosted clicks (0283) not run on a phone yet | #234 stays open: clicks through Android on a phone with a working motor; [haptics index](HAPTICS.md) |
| NFC | NXP PN553 | partial | upstream `nxp-nci` (built in), DT node on `i2c1` (0210), IRQ kept off while the chip is off (0211); see `NFC.md` | Powers up and answers NCI reset/init over netlink (p235a, #235); p1222c: IRQ registered, no storm. NXP's AIDL NFC HAL is wired in `device.mk` on master (`nfc-hal-235` is superseded), not run on the phone | #235: p1222c PASS (kernel part); owner: NXP firmware download |
| Sensors (ADSP SSC) | LSM6DSO, MMC5603x, TSL2540, LTR2568 behind the ADSP | works (listing) | FastRPC (0010, `QCOM_FASTRPC=y`) + hexagonrpcd + the persist registry: the SSC lists 57 sensors over QRTR (#156, `SENSORS.md` section 0) | A consumer (libssc/iio-sensor-proxy or Android `sensors.ssc.so`); each phone's own registry, writable | passed: p74a `sensors` PASS (15 listed) |
| Sensors (AP side) | SX933x, VL53L0X | partial | `vl53l0x-i2c.c` upstream; `sx9324/sx9360` exist, no sx933x | Prox: standalone IIO driver (`sx_common` can't host it: 16-bit register addresses, 32-bit values; patch 0251, `SENSORS.md` section 4); ranger: DT only | no ticket or test in the 2026-12-22 state |
| Fingerprint | FPC1020 / Egis ET516 | ours: patches 0051, 0252, 0302-0304 (userspace TA through qseecom, no vendor library), our HALs; `docs/clean-room/fingerprint-mainline.md`, "Status" | Enrol and unlock work on the test unit, FPC (2026-12-31, image p1256b, enforcing; `fingerprint-check.sh` 30 PASS, 0 FAIL, 2 INCONCLUSIVE). Unlock, suspend, after a reboot (PIN first) and lockout tested 2026-12-31. Untested: removing a finger, Egis units | #130: merged; log `~/doha/mainline/logs/p1256b-1` | PASS on FPC for enrol, unlock, suspend, after reboot and lockout; removing a finger and Egis not tested |
| Linux 7.4 final (#363) | kernel base | **boots, check.sh PASS** (image p74a, `7.4.0-doha+`) | kernel branch `rebase-74-all` (208 commits, none upstream in 7.4 except the six fastrpc patches dropped as 0129-0134; the branch is gone, the base pin v7.4 and the fastrpc drop are on master via PRs 673 and 674); build.sh stale-config guard on master (#386) | `~/doha/mainline/logs/p74a/check.txt`: 14 PASS, 2 SKIP (wifi: no network; modem_sim: no SIM), 0 FAIL; `selinux_mode` Permissive. 8 patches are in linux-next only (drop or rework at 7.5) | #363 open: p74a passed; `kernel-74-363` has no commit left to merge (PR 515 merged, MERGE-QUEUE.md) |
| Status LED (#236) | PMI632 LPG, white status LED | ours | lights HAL + LPG | `white:status` present, ILights/default in VINTF (p1222c) | master (#381); p1222c PASS; owner: look at the LED (#236 open) |
| ClearKey DRM (#368) | none (software) | ours | AIDL drm HAL | `IDrmFactory/clearkey` listed (p1222c) | master (#383); p1222c PASS |
| SELinux enforcing (#231) | n/a | ours | test scripts ran enforcing (p1219c, p1221a, p1221c per the #231 review); p74a and p1222c are Permissive | the image boots enforcing by default (ANDROID-USERSPACE.md section 24, `SELINUX=permissive` opts out); the 2026-12-22/23 images ran enforcing with 0 domain denials (SELINUX-ENFORCING.md table) | `enforcing-default-231` is superseded (on master, section 24); owner: GNSS outdoors; [GNSS index](GNSS.md) |
| Kernel hardening (#364) | n/a | ours | SCS and CFI fragments | p1223f-cfi-1: PASS (CFI failures 0, SCS corruption 0, tainted 0, `hardening-check.sh` all PASS, #364 c15156); CFI is still in permissive mode (`CFI_PERMISSIVE=y`); enforcing CFI compiles with no warnings (#364 c20383), not booted | merged to master (HARDENING.md, PRs 496 and 709); `origin/hardening-364` is gone |
| Keystore feature flag (#293) | n/a | ours | `device.mk` KeyMint V5 feature | `check.sh` `PASS hardware_keystore >= 500` since p1223d-1 (`logs/p1223d-1/check.tsv`, ANDROID-USERSPACE.md, KeyMint feature paragraph); keystore2 logs suggest StrongBox is absent (not proven, `pm list features` never checked) | on master: `device.mk:424-433` ships the feature file (backlog items 275, 410); `keystore-feature-293` is superseded (MERGE-QUEUE.md); hardware-backed keys deferred |
| Packaging / OTA (#257, #252) | n/a | **first install and update by sideload work** (test unit, 2027-01-01) | PACKAGING.md, RECOVERY.md; `slot-fallback.sh` (print-only) | OTA design is a proposal | #252 master (#388); `install-set.sh` master (PR 461); `pack-257b` has 8 commits not on master (overlaps PR 461, MERGE-QUEUE.md); owner: decisions and OTA question |
| SIM hot-swap (#251) | n/a | script | `simswap-251.sh` selftest | **works by hand** with the owner: SIM put in and taken out while Android runs, no crash, no restart prompt (p1216d 2026-12-16, p1221a 2026-12-17; #251 comments 10862, 10867, 11157). So no power-off is needed for a SIM swap; the mobile-data rules still hold. After a removal it stays `ABSENT`, no longer `CARD_IO_ERROR` (da4e72d, checked on p1256b 2026-12-31). Left: putting a SIM back in after a removal, without a reboot between. Only the script was never run on the phone | master (#389); owner: SIMs, procedure in `MODEM.md` (SIM hot-swap run) |
| Upstreaming (#258) | n/a | research | tzmem SHM bridge cause | | `tzmem-exp-258` debug patch 9001 off by default, not run; owner: sign and send |

Other public work: GitLab `sm6125-mainline/linux` (branches `develop`,
`master`, `semfault/develop`; last `develop` commit 2022-12-13 on a Linux 6.1
base, from `sm6125-adsp.md`). postmarketOS ships it as
`linux-postmarketos-qcom-sm6125` 6.1-r3 (pkgs.postmarketos.org). Its device
pages for ginkgo, willow and laurel-sprout were not readable (bot protection),
so which of Wi-Fi, modem and GPU work on those phones is **unchecked**. The
upstream DPU for SM6125 came from a SoMainline series (patchew
`20230723-sm6125-dpu-v4-0-a3f287dd6c07@somainline.org`), which is why DPU and
the Sony panel are in master.

## Haptics: AW8695 (#234)

- Driver: `drivers/input/misc/aw8695.c` with binding
  `awinic,aw8695.yaml` (patch 0073), node on doha's DT (0074),
  `CONFIG_INPUT_AW8695=y`. It registers an input device
  (`aw8695-haptics`) with force feedback.
- Firmware: Motorola's RAM waveform image `aw8695_haptic_doha.bin`, the
  DT's `firmware-name`, requested without a directory, so it goes to
  `/vendor/firmware/` (`device.mk`, copied from the 4.14 vendor tree
  `vendor/motorola/amogus_doha/proprietary/vendor/firmware/`; a copy is
  also in `~/doha/mainline/firmware-extra/`). Never committed.
- Test: `mainline/android/h234-diag.sh [serial] ff` (adb
  root): measures the motor's resistance, checks the probe in dmesg, finds
  the input node and plays an effect (at most 1000 ms) with `h234-ff`, a static aarch64 tool (no `fftest` in the image,
  `sendevent` can't do EVIOCSFF).
- Status: works. Vibration was felt on the borrowed Himax phone
  (2026-12-28), with the kernel driven directly. The test unit has no
  working motor, so vibration through Android (`vibrator-hal-open`) hasn't
  been felt yet. Details: [HAPTICS.md](HAPTICS.md).

## CPU idle: PSCI OSI (#232)

Kernel branch `idle-232c` (local kernel tree only): `785c45cde` (idle
states, cpu_pd0-7, cluster_0/1_pd, SM6115 values) plus `d777862df`
(downstream cluster params) and `0770c3936` (DEBUG: rate-limited print
of refused CPU_SUSPENDs with the raw PSCI code). Patches in
`~/doha/mainline/patches-232/` (`232c-*`), out dir
`~/android/doha-mainline-kernel-out-232c` (same `.config` as out-232),
image `~/doha/mainline/android/i232c-adbkey` (combo-1214d boot.img
repacked, `timeout=1020`, combo-1214d supers on slot B; never publish),
logs `~/doha/mainline/logs/i232c-run1/`.

**Cluster suspend params.** In this kernel the domain state *replaces*
the CPU's state (`__psci_enter_domain_idle_state`: `state =
ds->state`), so the DT value is the whole power_state, not something
OR'ed with 0x40000003. Downstream trinket `lpm-levels.c` builds it as
`is_reset<<30 | aff_lvl<<24 | cluster_mode<<4 | cpu_mode`; `aff_lvl`
goes to 1 for *every* non-default cluster level (cluster
`psci-mode-shift` is 4), cpu PC is mode 3 with `qcom,is-reset`, cluster
modes are 1 (L2 WFI, default), 2 (GDHS), 4 (PC). So GDHS = 0x41000023
and PC = 0x41000043, the same for both clusters. The SM6115 values
(0x40000022 / 0x40000042 GDHS without affinity bit and with the wrong
cpu mode, 0x41000044 PC with cpu mode 4) don't match; the 0x40000023
guess for GDHS from run 1 also lacked the affinity bit. (System level:
shift 8, mode 3, would be 0x42000343; not modelled.)

**Result (run i232c-run1, 2026-12-15, <test-unit>, ~10 min screen off,
USB connected, uptime 137-740 s).** No hang, no kernel WARNING. TZ now
enters the cluster states:

| domain state | param | usage | rejected | time (s) |
|---|---|---|---|---|---|
| cluster0 GDHS | 0x41000023 | 9511 | 23745 | 13.1 |
| cluster0 PC | 0x41000043 | 135306 | 269140 | 234.6 |
| cluster1 GDHS | 0x41000023 | 66801 | 7628 | 70.5 |
| cluster1 PC | 0x41000043 | 68168 | 5830 | 125.0 |

(run 1 with the SM6115 params: cluster0 GDHS 55 / 109341, PC 0 /
1988132, cluster1 0 entered.) CPU state1 time over the 740 s: cpu0
227 s, cpu1-3 654-659 s, cpu4-7 476-578 s.

**PSCI codes of the refusals** (all 410533 counted in the boot):
- 403166 (98 %) return **0 (SUCCESS)** without powering down: TZ
  aborts the collapse (wakeup pending) and returns, which arm64's
  `cpu_suspend()` turns into -EOPNOTSUPP, so cpuidle counts it as
  rejected. Mostly the cpu-only 0x40000003 state, also cluster states.
  This is the "cpu-only state refused" seen in runs 1-2: not a refusal,
  an early wake. cpu0 has most (336228; its interrupt load, ~21k WFI/s).
- 7367 (2 %) **-3 DENIED**, only for cluster states (both params, both
  clusters): the OSI race where another CPU of the cluster woke between
  genpd's last-man decision and the SMC; the PSCI spec makes TZ deny
  that.
- No -2 INVALID_PARAMETERS and no -1 NOT_SUPPORTED: the params are
  accepted.

Verdict: the downstream composites are right; cluster GDHS and PC work.
Next: drop the DEBUG commit, put `d777862df` in the series, then the
suspend drain measurement (USB unplugged) and rpm-stats (the qcom_stats
debugfs files printed nothing in this run).

**Product image p232a (2026-12-15, <test-unit>).** Product-1215 plus
patch 0083 (idle states, CPU/cluster domains, downstream cluster params),
image `~/doha/mainline/android/p232a-adbkey`, logs
`~/doha/mainline/logs/p232a/` (first boot, pstore only) and
`p232a-2/` (smoke). The first boot's USB failure (host port 1-2, error
-71, also with LineageOS) was the host port, not 0083: on the new port
(bus 1 port 3) the phone enumerated, adb was up 88 s after the boot
command, and the host port log shows no -71 for the whole run. pstore of
the first boot showed boot_completed at 117 s and the bring-up timer
return at 1517 s.
- Idle: all 8 CPUs enter their cpu-sleep state (state1), cluster0/1
  genpds enter S0 (GDHS) and S1 (PC). After a 5 min screen-off (uptime
  ~441 s, USB connected, adb still answering): cluster0 S0 14944 /
  S1 13486 uses (S1 262.7 s), cluster1 S0 7726 / S1 5116 uses (S1
  236.4 s); cpu state1 time 329-372 s per CPU; rejected 1-14 % of
  entries (cpu0 5059 of 37113; mostly early wakes, as in i232c).
- `svc usb setFunctions mtp` gave 18d1:4ee2 and back to adb 18d1:4ee7;
  the sensor service has 7 h/w sensors, 7 running. Wifi not checked
  (`cmd wifi status` printed nothing). No kernel WARNING or BUG in
  dmesg. (dmesg had no psci/cpuidle lines at all; the idle mode is
  shown by the genpd tree and the cpuidle states.)
- Not done: suspend drain with USB unplugged, rpm-stats, other panel
  variants. Return to LineageOS worked, data off, no SIM.

## TLMM pin table audit (#232)

Desk audit (2026-12-23, nothing built or booted) after patch 0239 (PR 688,
#232 comment 17340) found the SDC1, SDC2 and UFS_RESET offsets in
upstream's `drivers/pinctrl/qcom/pinctrl-sm6125.c` copied from downstream
`pinctrl-trinket.c` without taking off the tile base. Script:
`mainline/kernel/pinctrl-check.py DRIVER.c sm6125.dtsi --downstream
pinctrl-trinket.c --downstream-dtsi trinket-pinctrl.dtsi --downstream-mpm
mpm-trinket.c` (its `--selftest` is in `run-host-tests.sh`: the pre-0239
values must fail, the current ones pass, plus a synthetic tile overflow).
It expands each `[N] = PINGROUP/SDC_QDSD_PINGROUP/UFS_RESET(...)` with the
file's own macros and compares, per group name, the absolute address of
ctl/io/intr_cfg/intr_status/intr_target (mainline: tlmm `reg` of the
group's tile + offset; downstream: its single reg base 0x400000,
`trinket-pinctrl.dtsi:18`, + offset, tiles from `pinctrl-trinket.c:29-31`)
and every bit field.

Result on `~/android/doha-mainline-kernel` at b14f2b7ae (0239 applied)
against `~/android/doha-24.0/kernel/motorola/msm-4.14`: **no further
mismatch**. All 141 groups have the same addresses and bit layout as
downstream, all 133 GPIOs are on the same tile (west/south/east), no offset
reaches the 0x400000 tile size (highest 0x84000, gpio132), the used mux
slots of every GPIO match downstream's (names differ, the pattern of empty
and used slots doesn't), and `sm6125_mpm_map` (`pinctrl-sm6125.c:1221`)
holds the same 63 GPIO-to-MPM pairs as `mpm-trinket.c:25`. Without 0239
the script reports sdc2 at 0x58b000 past the south tile and sdc1 and
ufs_reset 0x100000 too high in the west tile.

**Upstream question, not a bug: gpio 133 and ngpios 134 vs 133.** The
numbering differs on purpose. Downstream puts the SDC groups at pins
133-139 and UFS_RESET last at 140, with `.ngpios = 133`
(`pinctrl-trinket.c:402-409`, `:1558`). Mainline puts `ufs_reset` right
after the GPIOs at pin 133, the SDC groups at 134-140, and `.ngpios = 134`
(`pinctrl-sm6125.c:389-396`, `:1243`), matching `gpio-ranges = <&tlmm 0 0
134>` (`sm6125.dtsi:835`). That is the upstream convention for every
Qualcomm TLMM with a UFS reset pad: sm8250 (`ufs_reset` 180, ngpios 181),
sdm845 (150/151), sm8150 (175/176), sm6115 (113/114), sc7180 (119/120),
sm6350 and sm6375 (156/157). It makes the UFS reset line usable through
the gpio API. What it costs, checked in `pinctrl-msm.c`:
- gpio 133 gets no interrupt: `msm_gpio_irq_init_valid_mask`
  (`pinctrl-msm.c:1039-1054`) clears every group whose
  `intr_detection_width` is not 1 or 2, and UFS_RESET's is -1. So its
  `intr_cfg_reg = 0` (which would alias gpio0's ctl register in the west
  tile) is never written for an IRQ, and it isn't in the MPM map.
- reading it as a GPIO uses `in_bit = -1` (`msm_gpio_get`,
  `pinctrl-msm.c:626`), as in all the other drivers above; nothing in our
  DT asks for `&tlmm 133`, and doha's `gpio-reserved-ranges`
  (`sm6125-motorola-doha.dts:1169`) don't need to cover it.
- Nothing else depends on downstream's numbering: DT pinctrl states name
  groups (`"sdc2_clk"`, `"ufs_reset"`), not pin numbers.
So nothing to fix; it would only be worth asking upstream if the
`in_bit = -1` read were to be cleaned up for all of them at once.

### sdc1 / sdc2 pin configuration (#232, backlog 662)

Desk comparison (2026-12-23, nothing built or booted) of what 0239 now
really writes to the SDC registers, because before it the sdc2 write hit
foreign MMIO and "the right pull and drive values [were] never applied"
(#232 c17340). Ours: `sm6125.dtsi:840-878` (states), `:1473-1475` (sdhc_2
use), `sm6125-motorola-doha.dts:945-961` (cd pins), `:963-975` (sdhc nodes).
Downstream: `trinket-pinctrl.dtsi:1309-1370` (sdc1), `:1372-1418` (sdc2),
`:1420-1445` (cd), used from `trinket-moto-common-overlay-base.dtsi:79-113`
(doha's overlay; `trinket-idp.dtsi:98-131` is the reference board).

| Pin | State | Ours | Downstream | Verdict |
|---|---|---|---|---|
| sdc2_clk | on | 16 mA, no pull | 16 mA, no pull | same, keep |
| sdc2_clk | off | 2 mA, no pull | 2 mA, no pull | same, keep |
| sdc2_cmd | on / off | 10 / 2 mA, pull-up | 10 / 2 mA, pull-up | same, keep |
| sdc2_data | on / off | 10 / 2 mA, pull-up | 10 / 2 mA, pull-up | same, keep |
| gpio98 (card detect pin) | on | gpio, 2 mA, pull-up | gpio, 2 mA, pull-up | same, keep |
| gpio98 | off | gpio, 2 mA, no pull | gpio, 2 mA, no pull | same, keep |
| `cd-gpios` | | `&tlmm 98 GPIO_ACTIVE_HIGH` | doha overlay `GPIO_ACTIVE_HIGH` (`:112`); the IDP board has ACTIVE_LOW (`trinket-idp.dtsi:131`) | same as doha, keep |
| sdc1 clk/cmd/data/rclk | on / off | **no state**: `sdhc_1` (`sm6125.dtsi:1398`) has no pinctrl | clk 16/2 mA no pull; cmd and data 10/2 mA pull-up; rclk pull-down both states (`trinket-pinctrl.dtsi:1309-1370`), used by `&sdhc_1` (`overlay-base:91-94`) | differs by absence, keep (below) |

Pull bits and drive codes are the same numbers on both sides (the 0239
register layout is the downstream one, `pinctrl-check.py`), and the
downstream "off" states are applied in mainline's `sleep` state
(`pinctrl-names = "default", "sleep"`; downstream's name for the first is
"active"). Mainline `sdhci-msm` switches no pin state itself, so `sleep` is
only applied by the PM core around system suspend, as the old downstream
driver did around card power-off.

**Verdict: no DT change, no patch.**
- sdc2: all pins match downstream value for value, including the cd pin and
  its polarity. SD at 50 MHz (SDR25/HS) and SDR104 (208 MHz) get the
  downstream 16 mA clock and 10 mA cmd/data; nothing is lower than stock.
- sdc1 (eMMC): nothing writes its pad register, so 0239 changes nothing
  there (the pre-0239 wrong offset was never written either). The eMMC pads
  keep what the bootloader set to boot from them, and eMMC has worked on
  every image so far. Adding a state would write registers that no image
  has written, for no known fault, so don't add one unless p1223e2 shows
  eMMC errors at HS400 (below). If it does, the candidate is a copy of the
  downstream values (patch number 0242 is free on origin/master and its
  branches as of this date), referenced by `sdhc_1`:
  clk 16 mA no pull, cmd and data 10 mA pull-up, rclk pull-down.

**p1223e2 boot check** (item 670, read-only; this is the proof for the
"keep" rows):
1. dmesg: no `msm_config_group_set` oops; `mmc1:` / `4784000.mmc` probed
   (sdhc_2; no card needed) and the eMMC `mmc0` / `mmcblk0` present.
2. dmesg for `mmc0`: no `CRC`, `timeout`, `tuning failed`, `-110` or
   `-84` lines, and the speed mode line (`new HS400 Enhanced strobe MMC
   card` or `HS400`, not a fallback to HS200 / DDR52 / high speed).
3. `/sys/kernel/debug/pinctrl/*/pinconf-groups` (mount debugfs first):
   sdc2_clk 16 mA no pull, sdc2_cmd / sdc2_data 10 mA pull-up; gpio98
   pull-up while on (if the node is missing, say so).
4. `mmc0/ios` (debugfs) for clock, timing spec and vdd; `mmc1/ios` idle.
   Card detect: record the gpio98 level from `/sys/kernel/debug/gpio` with
   no card in; `cd-gpios` is ACTIVE_HIGH as on stock, so a "card present"
   mmc1 with the tray empty would mean the polarity or pull is wrong.
   An inserted card is #367, the owner's.
5. Three `adb reboot` cycles with no new oops or mmc errors.

## Notes on the main gaps

**Interconnect.** Nothing in mainline describes SM6125's bus topology;
SM6125 boards get away without it only because the bus clocks stay at the
rate rpmcc hands over. Patches 0016-0025 add an SM6125 driver (topology and
RPM IDs from downstream `trinket-bus.dtsi`, structure from `sm6115.c`), the
NoC nodes and paths for QUP, SDHC, USB, MDSS, GPU and a CPU BWMON. QoS is
not programmed yet. Details, sources and risks: `INTERCONNECT.md`.

**Charger and fuel gauge.** The PMI632 SMB5 charger has our own driver
(patch 0055, #153; charging off by default) and the same driver reads the
PMI632's QG fuel gauge block, read-only: battery current from the QG ADC
(0194), level from the power-on OCV plus a software coulomb count, with
`charge_counter` in uAh (0200, 0207, 0208; `PMI632-CHARGER.md`, "Level from
OCV and software charge counting"). 0194 and 0200-0208 ran on the phone
(p302q to p302z). Still missing: no real QG driver (no QG hold, IRQ or SDAM
write), and the charging sign of `current_now` is not verified. The level
saved across a reboot, by patch (`PMI632-CHARGER.md`, "Level saved across a
reboot" and 0224): 0215 and 0216 (take the saved level, harden the count)
ran on the phone, on the p1222e image (kernel p1222d: 3 restarts, 95 %
before and after, saved level handed back 45 s old and taken; #302, PR 433);
0224 (keep and show it before the count starts) ran on p1223d-1 (saved level
survives a restart inside the first minute, 97 % throughout, one 85 % sample
at 42 s); 0225 (latch the shown level) ran on p1223f-1 (3 restarts, 96 %
min = max over the first 120 s, saved level survives a quick restart). The
Host tests cover 0215, 0216 and 0224 (`qg-saved-level-test.c`): 0224 at saved
levels 35, 60 and 85 % (shown level is the saved one for the whole first
minute, no step above one point at 60 s) and chain ages 1799, 1800 and 1801 s.
The phone still ran only 97 %, and no chain near 1800 s. Patches
0239 (SDC/UFS reset pad offsets, a pinctrl fix) and 0240 (tsens critical
threshold in debugfs) are not charger patches; 0241 and 0242 (pause above
the float voltage instead of a fault; pet the watchdog while paused) ran on
p1223q-1: paused at 196 s, `charging resumed` at 437 s (240 s, over the
3 min bite time), `st1` 47 -> 04 Charging within 30 s with `chg_en=01
usb_il=00`, no `watchdog pet failed` or WARN. One run, one pause.
The other pieces (typec, vbus regulator, ADC, LPG, vibrator) cover USB role
switching and the battery thermistor, so a first boot is possible; a daily
phone is not, until #302 is done.

**Touch.** Both panels use SPI touch controllers with vendor-specific
protocols. Mainline has none of them (the FocalTech and Himax drivers are I2C
and for other chips). Without touch the phone is unusable, so this blocks
use immediately after display. Two new drivers ported from the GPL
downstream sources are in our patches since boot 4 (`TOUCH.md`,
`BOOT4.md`), with a board driver that enables the right one. The FocalTech one works (table row);
the Himax one works in a RAM-only test image (#237, the Himax unit is a borrowed
daily-use phone).

**Panels.** DPU and DSI are upstream, but both of doha's panels need a
DRM panel driver. `panel-himax-hx83112a.c` handles one different module; the
FT8719 driver is the EBBG one. The `linux-mdss-dsi-panel-driver-generator`
tool (used for that Himax driver) converts the downstream
`dsi-panel-*.dtsi` init sequences, which is the fast way.

**Modem, Wi-Fi, calls.** All three Q6 subsystems boot on doha: ADSP and
CDSP since boot 6 (`BOOT6.md`), the modem with `rmtfs` and `tqftpserv`
since #150 (`MODEM.md`). Wi-Fi (the WCN3950's WLAN core over ath10k
snoc, firmware in the modem's WLAN PD) registers `wlan0`, scans (#151) and connects (#190) (`WIFI.md`). Voice audio works in 2G
calls since 2026-12-16 with an out-of-tree q6voice port (#266, #268);
mainline itself still has no voice service.

**Audio.** The codec is Cirrus, not Qualcomm: `cs48l32` and `cs35l41` have
upstream drivers, but the Motorola sound card machine driver does not. The
machine driver is ours (`motorola-doha.c`, patch 0049; see the table). The
simple-card idea in the first survey was not used.

**GPU.** Kernel and Mesa support the A610 (`a6xx_catalog.c` has a610 with
zap firmware `a610_zap.mdt`), and `gpucc-sm6125` exists. What is missing is
the DT node and the interconnect. The zap firmware comes from the vendor
partition. Android's gralloc/hwcomposer path (drm_hwcomposer, minigbm) is
outside this survey. (Update 2026-12-05: the DT node, interconnect path and
firmware are done, and Android 17 renders on the A610 with Mesa freedreno;
see the table above and `ANDROID-USERSPACE.md` section 16.)

**CPU frequency and thermal.** Both nodes exist since boot 2 (see the
table rows); the survey's original worry was that without them the CPUs stay
at the bootloader's point and there are no thermal zones.

## Suggested order after first boot

First boot itself needs only the existing upstream pieces: a new
`sm6125-motorola-doha.dts` with the simple-framebuffer, eMMC (SDC1), PM6125
regulators, pon/pwrkey and USB (copy ginkgo, adapted to doha's regulators), and
a serial console.

1. **Storage and USB gadget.** eMMC, PM6125 regulators and PMI632 typec in
   peripheral mode, so adb or a network gadget works. All upstream.
2. **Display.** Enable MDSS/DPU/DSI and add the Tianma FT8719 and Dongshan
   HX83112A panel drivers (generator tool). Until then use simple-framebuffer.
3. **Touch.** Two new SPI drivers, FocalTech first (the test unit has
   it). Written, in tree with the variant selector (boot 4).
4. **Interconnect, GPU, thermal, cpufreq.** Needed together for a smooth
   UI and to avoid overheating. GPU, thermal and cpufreq nodes are done
   (boot 2); the interconnect driver and paths too (boot 3,
   `INTERCONNECT.md`).
5. **Modem remoteproc, then Wi-Fi, Bluetooth and calls.** The modem boots
   (#150, `MODEM.md`) and Wi-Fi connects and works (#151, #190, `WIFI.md`); Bluetooth needed only
   the serdev node (done, #152, `BLUETOOTH.md`).
6. **ADSP and audio**, including the cs48l32/cs35l41 machine driver; speaker
   and headset first, then call audio.
7. **Charger and fuel gauge.** In progress (#302, see the table row and the
   notes above); a mainline phone without a usable level is hard to live with.
8. **Later:** Venus (video), CAMSS, the AP-side sensors (the SSC ones
   list over QRTR since #156), haptics, NFC, CDSP,
   suspend/idle tuning.

What blocks a usable phone, in order: touch, charger/gauge, modem/Wi-Fi, audio
(and call audio), then display panels if the framebuffer is not enough.
