# Moving the mainline kernel from p1222d to v7.4 (Forgejo #363)

Desk comparison, 2026-12-22 (backlog 117). No build, no phone. Source of the 7.4
side: kernel branch `rebase-74-all` (8f08a52dc, 208 commits on `v7.4` =
87b69755cfd3, 2026-12-20), exported with
`git format-patch v7.4..rebase-74-all` (numbers 0001-0208 are sequential there,
so they are not our numbers). The p1222d side: `origin/p1222d-product:mainline/patches`
(214 files). Matching is by `git patch-id --stable`, then by subject.
Background: `rebase-74.md` and `rc5-refs-363.md` in
`~/doha/mainline/m5-orchestration/research/`.

## Summary

| Status on rebase-74-all | Patches |
|---|---|
| same patch-id | 203 |
| changed during rebase, or older there | 4 (0212, 0213, 0214, 0215) |
| dropped, upstream in v7.4 (fastrpc): drop on the move | 6 (0129-0134) |
| missing from rebase-74-all | 1 (0222, ipa-ssr-328) |
| only on rebase-74-all | 1 (its 0208 "define ATH10K_DBG_WOW") |

Why the four differ: none was changed by the rebase itself (all applied
without conflict). rebase-74-all was built from the branch versions of
2026-12-22 morning; p1222d has the later review versions (nfc-hal-235 review
fixes, wow-dbg-256 hex dump, qg-warm-302 "level too old" check). So the p1222d
files are the newer ones and are the ones to keep. The 7.4-only commit 0208
(`8f08a52dc`, defines `ATH10K_DBG_WOW`, which the WoW commit used undeclared)
is not needed: p1222d's 0212 already adds the enum line in wmi.h.

## Per-patch table (p1222d numbers)

| p1222d | Subject | 7.4 status |
|---|---|---|
| 0001 | dt-bindings: arm: qcom: add Motorola Moto G8 Plus (doha) | same patch-id |
| 0002 | arm64: dts: qcom: add Motorola Moto G8 Plus (doha) first-boot | same patch-id |
| 0003 | drm/panel: add generated drivers for the Moto G8 Plus | same patch-id |
| 0004 | dt-bindings: remoteproc: qcom,sm6115-pas: add SM6125 | same patch-id |
| 0005 | remoteproc: qcom_q6v5_pas: add SM6125 ADSP, CDSP and | same patch-id |
| 0006 | dt-bindings: thermal: qcom-tsens: add SM6125 | same patch-id |
| 0007 | dt-bindings: cpufreq: qcom-hw: add SM6125 | same patch-id |
| 0008 | arm64: dts: qcom: sm6125: add cpufreq-hw node | same patch-id |
| 0009 | arm64: dts: qcom: sm6125: add tsens and thermal zones | same patch-id |
| 0010 | arm64: dts: qcom: sm6125: add SMP2P and the ADSP, CDSP | same patch-id |
| 0011 | arm64: dts: qcom: sm6125: add WCN3990 Wi-Fi node | same patch-id |
| 0012 | arm64: dts: qcom: sm6125: add the Adreno 610 GPU | same patch-id |
| 0013 | dt-bindings: display: panel: add Motorola Moto G8 Plus | same patch-id |
| 0014 | arm64: dts: qcom: sm6125-motorola-doha: enable DSI | same patch-id |
| 0015 | soc: qcom: pd-mapper: add SM6125 | same patch-id |
| 0016 | dt-bindings: interconnect: add Qualcomm SM6125 NoC | same patch-id |
| 0017 | interconnect: qcom: add SM6125 interconnect provider | same patch-id |
| 0018 | arm64: dts: qcom: sm6125: add interconnect nodes | same patch-id |
| 0019 | arm64: dts: qcom: sm6125: add interconnects to the QUP | same patch-id |
| 0020 | arm64: dts: qcom: sm6125: add interconnects and OPP | same patch-id |
| 0021 | arm64: dts: qcom: sm6125: add interconnects to the USB | same patch-id |
| 0022 | arm64: dts: qcom: sm6125: add interconnects to MDSS | same patch-id |
| 0023 | arm64: dts: qcom: sm6125: add interconnect to the GPU | same patch-id |
| 0024 | dt-bindings: interconnect: qcom-bwmon: document SM6125 | same patch-id |
| 0025 | arm64: dts: qcom: sm6125: add CPU bandwidth monitor | same patch-id |
| 0026 | dt-bindings: input: touchscreen: add FocalTech FT8719 | same patch-id |
| 0027 | Input: add FocalTech FT8719 zero-flash SPI touchscreen | same patch-id |
| 0028 | dt-bindings: input: touchscreen: add Himax HX83112A SPI | same patch-id |
| 0029 | Input: add Himax HX83112A zero-flash SPI touchscreen | same patch-id |
| 0030 | arm64: dts: qcom: sm6125-motorola-doha: add | same patch-id |
| 0031 | soc: qcom: add Motorola Moto G8 Plus (doha) panel | same patch-id |
| 0032 | arm64: dts: qcom: sm6125-motorola-doha: boot with Motorola's | same patch-id |
| 0033 | soc: qcom: motorola-doha-variant: restore the root compatible | same patch-id |
| 0034 | firmware: qcom: tzmem: disable SHM bridge on SM6125 | same patch-id |
| 0035 | arm64: dts: qcom: sm6125-motorola-doha: map the splash 1:1 | same patch-id |
| 0036 | arm64: dts: qcom: sm6125: add the QUP wrap1 SE4 UART | same patch-id |
| 0037 | arm64: dts: qcom: sm6125-motorola-doha: enable Bluetooth | same patch-id |
| 0038 | arm64: dts: qcom: sm6125-motorola-doha: add the rmtfs memory | same patch-id |
| 0039 | arm64: dts: qcom: sm6125: let ath10k assign the WLAN MSA | same patch-id |
| 0040 | wifi: ath10k: don't send quiet mode to WCN3990-family | same patch-id |
| 0041 | dt-bindings: regulator: add Qualcomm PMI632 LCDB | same patch-id |
| 0042 | regulator: add Qualcomm PMI632 LCDB driver | same patch-id |
| 0043 | drm/panel: motorola-doha: power up in the stock order, | same patch-id |
| 0044 | arm64: dts: qcom: sm6125-motorola-doha: use the PMI632 | same patch-id |
| 0045 | ASoC: cs48l32: accept the CS48L31 silicon ID | same patch-id |
| 0046 | arm64: dts: qcom: sm6125-motorola-doha: add the audio | same patch-id |
| 0047 | arm64: dts: qcom: sm6125: add the ADSP's APR audio | same patch-id |
| 0048 | ASoC: dt-bindings: qcom,sm8250: add the Motorola Moto | same patch-id |
| 0049 | ASoC: qcom: add a machine driver for the Motorola Moto | same patch-id |
| 0050 | arm64: dts: qcom: sm6125-motorola-doha: add the sound | same patch-id |
| 0051 | firmware: qcom: scm: add QSEECOM app and library load, | same patch-id |
| 0052 | firmware: qcom: add a QSEECOM trusted app load test for | same patch-id |
| 0053 | iio: adc: qcom-spmi-adc5: add the 100k battery | same patch-id |
| 0054 | dt-bindings: power: supply: add the Qualcomm PMI632 | same patch-id |
| 0055 | power: supply: add a minimal Qualcomm PMI632 charger | same patch-id |
| 0056 | arm64: dts: qcom: pmi632: add the battery thermistor | same patch-id |
| 0057 | arm64: dts: qcom: sm6125-motorola-doha: PMI632 type-C, | same patch-id |
| 0058 | wifi: ath10k: start WCN3990 station vdevs after the BSS peer | same patch-id |
| 0059 | wifi: ath10k: take the MAC address from | same patch-id |
| 0060 | wifi: ath10k: complete pairwise key removal on the WMI TLV | same patch-id |
| 0061 | clk: qcom: gcc-sm6125: Use retention for the USB power domain | same patch-id |
| 0062 | dt-bindings: net: qcom,ipa: add the SM6125 compatible | same patch-id |
| 0063 | arm64: dts: qcom: sm6125: add the IPA, its SMP2P entries | same patch-id |
| 0064 | arm64: dts: qcom: sm6125-motorola-doha: enable the IPA | same patch-id |
| 0065 | usb: dwc3: keep the system awake while a host uses the device | same patch-id |
| 0066 | power: supply: qcom_pmi632_charger: pet the charger watchdog | same patch-id |
| 0067 | dt-bindings: clock: qcom: add the SM6125 video clock | same patch-id |
| 0068 | clk: qcom: add the SM6125 video clock controller driver | same patch-id |
| 0069 | dt-bindings: media: qcom,sc7180-venus: add SM6125 | same patch-id |
| 0070 | arm64: dts: qcom: sm6125: add videocc and Venus | same patch-id |
| 0071 | arm64: dts: qcom: sm6125-motorola-doha: enable Venus | same patch-id |
| 0072 | soc: qcom: add Motorola unit information for the modem (SMEM | same patch-id |
| 0073 | Input: add Awinic AW8695 haptic driver | same patch-id |
| 0074 | arm64: dts: qcom: sm6125-motorola-doha: add AW8695 | same patch-id |
| 0075 | wifi: ath10k: handle the HTC suspend NACK and wakeup | same patch-id |
| 0076 | wifi: ath10k: log the WoW wake reason at info level | same patch-id |
| 0077 | wifi: ath10k: keep the system awake briefly after a WoW | same patch-id |
| 0078 | dt-bindings: usb: qcom,pmic-typec: Allow wakeup-source | same patch-id |
| 0079 | usb: typec: tcpm: qcom: Wake the system on cable events | same patch-id |
| 0080 | arm64: dts: qcom: sm6125-motorola-doha: Wake on USB plug-in | same patch-id |
| 0081 | Input: aw8695 - disable the PWM and level protection at init | same patch-id |
| 0082 | Input: aw8695 - start RAM playback in the vendor driver's | same patch-id |
| 0083 | arm64: dts: qcom: sm6125: add CPU idle states and CPU/cluster | same patch-id |
| 0084 | drm/panel: motorola-doha-ft8719: send the brightness bytes in | same patch-id |
| 0085 | arm64: dts: qcom: sm6125: add the LPASS RX/TX/VA | same patch-id |
| 0086 | arm64: dts: qcom: sm6125-motorola-doha: add the | same patch-id |
| 0087 | ASoC: qcom: motorola-doha: add the WCD9370 capture | same patch-id |
| 0088 | arm64: dts: qcom: sm6125-motorola-doha: link the | same patch-id |
| 0089 | arm64: dts: qcom: sm6125: drop the LPASS clocks this | same patch-id |
| 0090 | arm64: dts: qcom: sm6125: feed the VA macro from the | same patch-id |
| 0091 | ASoC: codecs: lpass-va-macro: add SM6125 support | same patch-id |
| 0092 | arm64: dts: qcom: sm6125: use the SM6125 VA macro | same patch-id |
| 0093 | arm64: dts: qcom: sm6125: SoundWire port counts and | same patch-id |
| 0094 | ASoC: qdsp6: Add shared session management for | same patch-id |
| 0095 | ASoC: qdsp6: Add driver for Q6 Multimode Voice | same patch-id |
| 0096 | ASoC: qdsp6: Add driver for Q6 Core Voice Processor | same patch-id |
| 0097 | ASoC: qdsp6: Add driver for Q6 Core Voice Stream | same patch-id |
| 0098 | ASoC: qdsp6: Add voice call functionality in Q6 Voice | same patch-id |
| 0099 | ASoC: qdsp6: Add Q6 Voice DAI driver (v2.1) | same patch-id |
| 0100 | ASoC: qdsp6: q6voice: Add getter/setter for rx and tx | same patch-id |
| 0101 | ASoC: qdsp6: q6voice-dai: Add controls for voice rx | same patch-id |
| 0102 | ASoC: qdsp6: q6voice-dai: Add VoiceMMode1 DAI | same patch-id |
| 0103 | ASoC: qdsp6: q6core: add support for registering | same patch-id |
| 0104 | ASoC: qdsp6: q6cvp: add commands in cvd 2.3 | same patch-id |
| 0105 | ASoC: qdsp6: q6voice: add cvd 2.3 initialization | same patch-id |
| 0106 | ASoC: qdsp6: q6cvp: add topology ID parameters to | same patch-id |
| 0107 | ASoC: qdsp6: q6voice: pass new topology property to | same patch-id |
| 0108 | ASoC: qdsp6: q6voice-dai: add ALSA controls for the | same patch-id |
| 0109 | ASoC: qdsp6: q6voice-dai: allow TX_CODEC_DMA_TX_3 as | same patch-id |
| 0110 | ASoC: qdsp6: q6voice: build on 7.4 | same patch-id |
| 0111 | arm64: dts: qcom: sm6125: add q6voice APR services | same patch-id |
| 0112 | arm64: dts: qcom: sm6125-motorola-doha: add the | same patch-id |
| 0113 | ASoC: dt-bindings: cirrus,cs48l32: add VOUT_MIC and | same patch-id |
| 0114 | ASoC: cs48l32: set VOUT_MIC voltage and regulate | same patch-id |
| 0115 | arm64: dts: qcom: sm6125-motorola-doha: regulate the | same patch-id |
| 0116 | ASoC: qdsp6: q6voice: check the v3 CVP session for an error | same patch-id |
| 0117 | ASoC: qcom: motorola-doha: support the receiver amplifier | same patch-id |
| 0118 | arm64: dts: qcom: sm6125-motorola-doha: add the earpiece | same patch-id |
| 0119 | ASoC: qdsp6: q6voice: no TX processing by default | same patch-id |
| 0120 | ASoC: qdsp6: q6cvp: send the real port media format | same patch-id |
| 0121 | drm/panel: motorola-doha: the backlight scale is | same patch-id |
| 0122 | arm64: dts: qcom: sm6125-motorola-doha: give the codec its 32 | same patch-id |
| 0123 | arm64: dts: qcom: sm6125: add the RPM master stats | same patch-id |
| 0124 | watchdog: qcom: report the time left, stop for | same patch-id |
| 0125 | arm64: dts: qcom: sm6125: add the APSS watchdog | same patch-id |
| 0126 | ASoC: codecs: wcd937x: don't turn off the other ADCs with one | same patch-id |
| 0127 | ASoC: qcom: motorola-doha: make the receiver | same patch-id |
| 0128 | arm64: dts: qcom: sm6125-motorola-doha: don't require | same patch-id |
| 0129 | misc: fastrpc: fix NULL rpdev dereference when session | drop on the move: already upstream in v7.4 (fastrpc), identical diff (compile result 2026-12-22) |
| 0130 | misc: fastrpc: fix init ordering race in rpmsg probe | drop on the move: already upstream in v7.4 (fastrpc), identical diff (compile result 2026-12-22) |
| 0131 | misc: fastrpc: remove dead context drain in | drop on the move: already upstream in v7.4 (fastrpc), identical diff (compile result 2026-12-22) |
| 0132 | misc: fastrpc: drop the DSP-response reference on channel | drop on the move: already upstream in v7.4 (fastrpc), identical diff (compile result 2026-12-22) |
| 0133 | misc: fastrpc: fix context leak and hang on | drop on the move: already upstream in v7.4 (fastrpc), identical diff (compile result 2026-12-22) |
| 0134 | misc: fastrpc: make put_work scheduling lock-free | drop on the move: already upstream in v7.4 (fastrpc), identical diff (compile result 2026-12-22) |
| 0135 | misc: fastrpc: keep in-flight calls and users across a | same patch-id |
| 0136 | ASoC: qdsp6: q6dsp-lpass-clocks: default to a valid clock | same patch-id |
| 0137 | ASoC: qcom: q6dsp-lpass-clocks: Restore clocks after | same patch-id |
| 0138 | ASoC: qdsp6: q6afe: keep the clock controller across | same patch-id |
| 0139 | ASoC: codecs: wcd-common: don't loop on a failed | same patch-id |
| 0140 | ASoC: qcom: lpass macros: survive a DSP restart | same patch-id |
| 0141 | soundwire: qcom: survive a DSP restart | same patch-id |
| 0142 | ASoC: codecs: wcd937x: reset the codec around a DSP | same patch-id |
| 0143 | ASoC: codecs: lpass macros: forget the old card's | same patch-id |
| 0144 | power: supply: qcom_pmi632_charger: report only | same patch-id |
| 0145 | power: supply: qcom_pmi632_charger: don't report 0 % | same patch-id |
| 0146 | soundwire: qcom: block register access first when the | same patch-id |
| 0147 | soundwire: qcom: notice a DSP restart during the | same patch-id |
| 0148 | soc: qcom: apr: let drivers wait for a reply that | same patch-id |
| 0149 | ASoC: qdsp6: don't wait for replies from a DSP that | same patch-id |
| 0150 | ASoC: qdsp6: q6voice: don't wait for replies from a | same patch-id |
| 0151 | media: qcom: camss: set up the ISPIF and PHY clock | same patch-id |
| 0152 | media: qcom: camss: power CAMSS up before a VFE's own | same patch-id |
| 0153 | dt-bindings: media: add the SM6125 camera subsystem | same patch-id |
| 0154 | media: qcom: camss: add SM6125 | same patch-id |
| 0155 | dt-bindings: i2c: qcom-cci: add SM6125 | same patch-id |
| 0156 | arm64: dts: qcom: sm6125: add CAMSS and CCI | same patch-id |
| 0157 | dt-bindings: media: add the Samsung S5K2X5 image | same patch-id |
| 0158 | media: i2c: s5k2x5: add the register settings | same patch-id |
| 0159 | media: i2c: add a driver for the Samsung S5K2X5 | same patch-id |
| 0160 | soc: qcom: add a switch for the Moto G8 Plus's camera | same patch-id |
| 0161 | arm64: dts: qcom: sm6125-motorola-doha: describe the | same patch-id |
| 0162 | media: qcom: camss: let a CSID without a VFE of its | same patch-id |
| 0163 | media: i2c: s5k2x5: the test pattern register works | same patch-id |
| 0164 | media: qcom: camss: count the users of a VFE's power | same patch-id |
| 0165 | media: qcom: camss: only allow a CSID without a VFE | same patch-id |
| 0166 | i2c: qcom-cci: resume the controller before halting | same patch-id |
| 0167 | media: i2c: s5k2x5: document what system sleep does | same patch-id |
| 0168 | media: i2c: s5k2x5: report the pixel array and crop | same patch-id |
| 0169 | media: qcom: camss: vfe: send frame sync events | same patch-id |
| 0170 | interconnect: qcom: icc-rpm: don't repeat bandwidth the | same patch-id |
| 0171 | cpufreq: qcom-hw: use the suspend OPP | same patch-id |
| 0172 | arm64: dts: qcom: sm6125: vote DDR bandwidth with the CPU | same patch-id |
| 0173 | arm64: dts: qcom: sm6125-motorola-doha: front camera rotation | same patch-id |
| 0174 | media: qcom: camss: vfe-gen1: toggle the drop period once | same patch-id |
| 0175 | wifi: ath10k: snoc: recover cleanly when FW comes back with | same patch-id |
| 0176 | wifi: ath10k: wmi-tlv: tell WCN3990 firmware a WoW is | same patch-id |
| 0177 | wifi: ath10k: wow: set WCN3990's action frame wakeups | same patch-id |
| 0184 | arm64: dts: qcom: sm6125: add the uart9 sleep pin state, pull | same patch-id |
| 0185 | arm64: dts: qcom: sm6125-motorola-doha: add the BT UART's RX | same patch-id |
| 0186 | Bluetooth: hci_qca: power off WCN3950 like the other WCN399x | same patch-id |
| 0187 | serial: qcom-geni: mux RX back to the UART after requesting | same patch-id |
| 0188 | serial: qcom-geni: ack interrupts that arrive while the port | same patch-id |
| 0189 | Bluetooth: hci_sync: don't mark a configured controller | same patch-id |
| 0190 | dt-bindings: leds: qcom,spmi-flash-led: add the PMI632 | same patch-id |
| 0191 | leds: qcom-flash: support the PMI632's 2-channel flash | same patch-id |
| 0192 | arm64: dts: qcom: sm6125-motorola-doha: add the rear | same patch-id |
| 0193 | power: supply: qcom_pmi632_charger: send uevents when the | same patch-id |
| 0194 | power: supply: qcom_pmi632_charger: battery current from the | same patch-id |
| 0195 | dt-bindings: media: add the Samsung S5KGM1 image | same patch-id |
| 0196 | media: i2c: s5kgm1: add the register settings | same patch-id |
| 0197 | media: i2c: add a driver for the Samsung S5KGM1 | same patch-id |
| 0198 | soc: qcom: motorola-doha-camera: enable the rear | same patch-id |
| 0199 | arm64: dts: qcom: sm6125-motorola-doha: describe the | same patch-id |
| 0200 | power: supply: qcom_pmi632_charger: level from OCV and | same patch-id |
| 0201 | power: supply: qcom_pmi632_charger: ignore QG samples that | same patch-id |
| 0202 | power: supply: qcom_pmi632_charger: hold the coulomb count | same patch-id |
| 0203 | arm64: dts: qcom: sm6125-motorola-doha: add the notification | same patch-id |
| 0204 | media: i2c: s5kgm1: add the 1920x1080 mode settings | same patch-id |
| 0205 | media: i2c: s5kgm1: add the 1920x1080 60 fps mode | same patch-id |
| 0206 | media: i2c: s5kgm1: keep the frame rate on a repeated | same patch-id |
| 0207 | power: supply: qcom_pmi632_charger: check the PON OCV against | same patch-id |
| 0208 | power: supply: qcom_pmi632_charger: bound the coulomb count's | same patch-id |
| 0209 | arm64: dts: qcom: sm6125-motorola-doha: the notification LED | same patch-id |
| 0210 | arm64: dts: qcom: sm6125-motorola-doha: add the NXP | same patch-id |
| 0211 | NFC: nxp-nci: i2c: keep the IRQ disabled while the | same patch-id |
| 0212 | wifi: ath10k: log WoW UNSPECIFIED wakeup at debug level | changed during rebase: p1222d is newer (adds the `ATH10K_DBG_WOW` enum line in wmi.h, which 7.4-all has as separate 0208; wording fix). Files: wmi.c, wmi.h (p1222d) vs wmi.c (7.4-all) |
| 0213 | wifi: ath10k: debug: dump the wake packet of WoW action-frame | changed: p1222d hex-encodes by hand (`bin2hex`, `#include <linux/hex.h>`, `ATH10K_WOW_DUMP_MAX`) instead of `%*phN`, and gates the dump on `ATH10K_DBG_WOW`. Files wmi-tlv.c, wmi.c, wmi.h, wow.h. This is the version the 7.4 trial branch `move-74-check` now carries (replaced 2026-12-22; it had the old `%*phN` one from rebase-74-all). 0212 there has the p1222d patch-id |
| 0214 | NFC: add an NQ-compatible /dev/nq-nci for Android's NXP HAL | changed: p1222d has the review fixes (nq-nci.c, 543 lines); 7.4-all has the older file. Files Kconfig, Makefile, nq-nci.c |
| 0215 | power: supply: qcom_pmi632_charger: take the level saved | changed: p1222d adds the "saved level too old" check (`CC_SAVED_MAX_BOOT_S`). File qcom_pmi632_charger.c |
| 0216 | power: supply: qcom_pmi632_charger: make the coulomb count's | same patch-id |
| 0217 | arm64: dts: qcom: sm6125: Add dynamic-power-coefficient for | same patch-id |
| 0220 | soc: qcom: doha-variant: add a doha.panel=tianma | same patch-id |
| 0221 | media: i2c: s5kgm1: restore the old mode's control ranges | same patch-id |
| 0222 | net: ipa: hold IPA power for the modem at every modem boot | MISSING from rebase-74-all (ipa-ssr-328 patch, newer than that branch) |

(Subjects of long patches are cut at the first line of the `Subject:` header.)

Check the table: `mainline/kernel/move-74-verify.sh [--ref REF|--tree] [--selftest]` recomputes every row (patch-id and subject against `rebase-74-all`, `v7.4` and `rc5..v7.4`; default ref `origin/p1222d-product`) and prints one `MISMATCH` line per wrong row, else `doc matches`.

## p1223d chain (2026-12-22, backlog 1222b)

**v7.4 state (checked 2026-12-22 with `git ls-remote --tags` on kernel.org):**
`v7.4` final is out, tag object `bff023e2cc93`, commit `87b69755cfd3`
(2026-12-20), the base this doc already uses. Latest rc was `v7.4-rc7`. Nothing
to re-pin; re-check only for `v7.4.1` stable if a rebuild needs it.

**Re-check 2026-12-24 (backlog 953, #363):** `git ls-remote --tags
https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git
'refs/tags/v7.4.*'` lists no `v7.4.N`: only `v7.4` (tag `bff023e2cc93`) and
the rcs. The previous stable line is `v7.3.9`. So there is nothing to diff
against our patches' paths or to dry-run `git am` onto; the rebase check is
moot until `v7.4.1` exists. Stable x.y.1 usually lands about two weeks after
the release (v7.4 is four days old), so re-ask in early January.

The p1223d kernel (branch `p1223d` in `~/android/doha-mainline-kernel`) is
master's series plus three patches, in this exact order at the top:

1. 0221 `ba8ceb214` s5kgm1: restore the old mode's control ranges (on master)
2. 0222 `891f7695e` ipa: hold IPA power for the modem at every modem boot
   (ipa-ssr-328; master carries the older 0222, so the branch file replaces it)
3. 0223 `efeea05eb` aw8695: play the looped waveform as the vendor long
   vibration (aw8695-order-234, **still unmerged**, not on master)
4. 0224 `98f098e9a` pmi632: keep and show the saved level before the count
   starts (on master since PR 487)

0225 (`57af6fe5b`, pmi632 keep showing the saved level once shown, on master
since PR 512) is **not in p1223d**: it sits on kernel branch `qg-latch-302`
directly after 0224 (that branch also carries 0223 below it). Applying it to
p1223d is one `git am` on top of 0224. Master has 0224 and 0225 but not 0223,
so master's own series skips 0223 (numbers stay, see step 4).

Counts from `move-74-verify.sh --queue` against `origin/p1222d-product`
(log on the desk host: `~/doha/mainline/logs/move74-1222b.log`):
- default queue (master + named branches): 4 missing (0222 other version,
  0223, 0224, 0225), 0 renumbered. Master's 214 old files are all "in table".
- `--queue --branches ALL`: 27 missing, 11 renumbered (was 63 and 15 on
  2026-12-22 earlier; merged and deleted branches dropped out). Missing now:
  0222 (other version), 0223, 0224, 0225, camera-modeb-347 0204/0205 (other
  version), combo-1222 0212/0213 (old copies), deepsleep-232 0178-0183;
  renumbered: mic-224 0083-0091 and combo-1222 0210 (table 0217).
- The table itself (214 rows, p1222d numbers) is unchanged; 0222-0225 are
  extra to it. After the move, `git format-patch v7.4..doha-74` should give
  208 table patches plus 0222 (branch version), 0223, 0224 and, once taken,
  0225.

## Open ticket branches against rebase-74-all

Compared by patch-id with each branch's `mainline/patches` (newest, all pushed
2026-12-22), for the patches that master does not have.

| Branch | Patches not on master | In rebase-74-all at the newest version? |
|---|---|---|
| deepsleep-232 | 0178-0183 (PMIC watchdog, MPM, cpuidle, system power domain/sleep state) | **No**, none of the six (not applied in the rebase; they need a trial) |
| nfc-hal-235 | 0214 | **Older version only** (7.4-all 0200 has the pre-review file); p1222d has the newer one |
| wow-dbg-256 | 0212, 0213 | 0212: older (p1222d == branch). 0213: **newer than both** p1222d and 7.4-all (branch differs from each) |
| ipa-ssr-328 | 0222 | **No** |
| qg-warm-302 | 0215, 0216 | 0216 yes (same id). 0215: older there; the branch equals p1222d |
| camera-modeb-347 | 0204, 0205, 0221 | 0221 yes. 0204, 0205 (S5KGM1 1080p settings and 1920x1080@60 mode) **no** |
| himax-237 | 0220 | yes (same id) |

## Queue patches that are not in the table (2026-12-22)

The 214-row table covers `origin/p1222d-product`, which equals master's
`mainline/patches` (214 files, nothing newer on master). `move-74-verify.sh
--queue` compares every patch file on master and on the ticket branches with
it by `git patch-id --stable`. Status "in table" = same patch-id as the
table's patch of that number, "renumbered" = same id as the table's patch with
another number, "missing" = no such id.

| Branch | Patch | Status | Meaning for the 7.4 move |
|---|---|---|---|
| master | all 214 | in table | nothing newer than the table |
| em-365 | 0217 | in table (branch deleted, merged into master) | already row 0217 |
| wow-dbg-256 | 0212, 0213 | in table | the p1222d versions; the "0213 is newer" remark above is outdated, p1222d now equals the branch |
| nfc-hal-235 / nfc-fwdl-235 | 0210, 0211, 0214 | in table | |
| lights (in master, no own branch) | 0203, 0209 | in table | |
| aw8695-order-234 | 0223 (aw8695: play the looped waveform as the vendor long vibration) | **missing** | new patch, not in the table, p1222d or rebase-74-all. Also on `p1223b-product` and `p1223c-product`. Needs a 7.4 trial |
| ipa-ssr-328 | 0222 | **missing** (other version) | the branch has the review fixes (mutex around the modem proxy flag); the table's 0222 is the older file. Take the branch version |

Same scan over all other origin branches (2026-12-22): missing are
`deepsleep-232` 0178-0183 and `camera-modeb-347` 0204/0205 (both already named
above), `spk-prot-366` 0204/0205 (other version of the S5KGM1 patches),
`ssr-328` 0175 (ath10k snoc, keep MSA assigned; its 0176 is the table's 0175,
renumbered), and old copies on `combo-1222` (0212, 0213, renumbered 0210 = table
0217) and `test-lib-87` (0213, 0214, from before the review fixes). `mic-224`
0083-0091 are the table's 0085-0093 renumbered (nine patches, same ids). The list above
is not complete: a later `--queue --branches ALL` run (review of #476,
2026-12-22) gave 63 missing and 15 renumbered, also naming
`mainline-wdt-87` 0032-0034, 0065 on `navbar-245`, `radio-222`,
`qg-fix-302`, `rear-1080-347` and `regress-362` 0204/0205, and 0223 on
`p1223b/c-product`. Totals change as branches come and go: rerun
`move-74-verify.sh --queue --branches ALL` (about 3 minutes cold) for the
current list instead of trusting a number here. Of the targeted queue
branches, only 0223 (aw8695-order-234) and the refreshed 0222
(ipa-ssr-328) are missing from the table.

The 7.4 trial also carries `em-365`'s 0217 (same id as p1222d 0217, so already
on p1222d).

Checked (2026-12-22, backlog 581, desk, no build): the newest branch versions
apply on v7.4. Detached worktree on `v7.4` (87b69755c), series
`origin/p1223k-product:mainline/patches` (222 patches; 0129-0134 are already
absent there) with camera-modeb-347's 0204 and 0205 replacing product's, plus
deepsleep-232's 0178-0183 on top; `git am` in number order, then `--3way` as
fallback only if the plain apply failed. Result: **228 commits on v7.4, all
clean, no 3-way fallback, no fuzz (`git am` allows none), no reject.** Per
branch:
- nfc 0214 (nfc-hal-235, nfc-fwdl-235, nfc-enxio-fix-235): clean. Same blob as
  p1223k-product's, so it was already in the series.
- wow 0213 (wow-dbg-256): clean, same blob as product's.
- qg 0215 (qg-firstmin-302-impl, qg-warm-302, qg-latch-302): clean, same blob.
- ipa 0222 (ipa-ssr-328, ipa-ssr-328-rebased): clean, same blob.
- deepsleep 0178-0183 (deepsleep-232, -rebased): all six clean. Not in
  product's series, so applied on top (in number order, after 0177).
- camera 0204/0205 (camera-modeb-347): clean. These differ from product's
  blobs (fb9dc9c vs d1c6578, 802c3cd vs 90bbaca), so they replaced them.
- `net/bluetooth/hci_sync.c`, 0189: clean (no hunk touched by rc5..v7.4).
The tree was a throwaway worktree, removed afterwards; nothing was built, so
"applies" says nothing about compiling.

**Phone re-check list after the move to v7.4** (#363 comment 13292): the
patches that touch files changed in rc5..v7.4 need a test on the phone, not
just a build:
- `drivers/misc/fastrpc.c` (0135)
- ath10k `core.c` (the ath10k patches around it)
- `drivers/watchdog/qcom-wdt.c` (0124)
- `net/bluetooth/hci_sync.c` (0189)
- `sm8250.yaml` changed upstream but only in the docs (bindings), so no
  phone test.

**Running the re-check** (backlog 201, desk-written, not yet run on the phone):
`mainline/android/move74-recheck.sh run` on the test unit, with the v7.4
image booted. It is read-only (`ls`, `cat /proc/interrupts`, `dmesg`,
`btmgmt info`; never opens `/dev/watchdog*`, which would arm it) and prints
PASS/FAIL/SKIP for fastrpc (nodes, rpmsg channels, dmesg), Wi-Fi ath10k
(wlan0, firmware boot lines, errors), watchdog (`/dev/watchdog0`, bark IRQ),
Bluetooth (hci0, controller) and a global Oops/WARNING:/BUG: scan. Exit 1 on
any FAIL. The cdsp node missing is a SKIP, not a FAIL. `move74-recheck.sh
selftest` runs it against a fake adb and fixtures from the real p1222d dmesg
(`mainline/android/tests/fixtures/move74/`), no phone needed.

Since 2026-12-22 (#363) it reads `uname -r` and works on both the rc5 and
the v7.4 kernel: it checks the doha config symbols in `/proc/config.gz`,
shows the loaded module count (info, not the 1029 built), labels fastrpc
0129-0134 as ours (rc5) or upstream (v7.4), and looks for the 0224/0225 qg
"saved level" line (SKIP when absent). A kernel that is neither 7.4.0-rcN nor
7.4.0 is a FAIL.

## Mechanical steps for the move after p1222d

The patches are not read by any build script (`mainline/build.sh` says "with
`mainline/patches` applied"; the kernel checkout is prepared by hand, see
FIRST-BOOT.md). So the move is a kernel branch plus docs.

1. **Kernel branch.** In `~/android/doha-mainline-kernel`, work on a new
   branch in a separate checkout (never switch the main checkout's
   branch), started with `git checkout -b doha-74 v7.4`. Apply the p1222d `mainline/patches/*.patch` except 0129-0134 with
   `git am` in glob order. Expect 208 commits (214 - 6). No 0208 and no
   other 7.4-only commit. Expected: no conflicts (rebase-74.md applied the
   same series clean; the four newer files and 0222 were not yet tried).
   If any step fails, fix it there and note it under "Changed".
2. **Open branches.** Apply the newest versions of the open branches' patches
   on top as they merge, see the branch table above (deepsleep-232,
   camera-modeb-347 0204/0205 and ipa-ssr-328 first need a trial on 7.4).
3. **Compare.** `git format-patch v7.4..doha-74 -o /tmp/x`, then
   `git patch-id --stable` against `mainline/patches`: every patch must be
   "same" except the ones you changed on purpose.
4. **Patch dir: keep the numbers.** Do not renumber. Docs, comments
   (`doha-adbwifi.sh` names 0077) and tickets cite patch numbers, and
   p1222d already has gaps (0178-0183 absent on p1222d, 0218-0219 unused).
   Delete only `0129-*` to `0134-*` from `mainline/patches/` (git rm).
   Keep the other 208 files byte for byte (patch-id equality is enough; the
   rebase only shifts `index` lines and offsets, `git am` does not need
   them updated). New patches get the next free number (0223 and up).
   If the files are regenerated anyway, use `git format-patch
   --start-number` per patch, or rename to the old number, to keep numbers.
5. **Base pin in docs and build inputs** (the 21 "must change" lines in
   `rc5-refs-363.md`, none in scripts):
   - base commit `693c2e04e3f1` -> `87b69755cfd3` (`v7.4`, 2026-12-20) in
     FIRST-BOOT.md:32,165; BOOT2.md:229; BOOT4.md:222; INTERCONNECT.md:199,265;
     UPSTREAM.md:30; DTBS-CHECK.md:51 (master only).
   - `v7.4-rc5` / `7.4-rc5` -> `v7.4` / `7.4` in FIRST-BOOT.md:33, UPSTREAM.md:10,149,
     ANDROID-USERSPACE.md:67,441, AUDIO.md:7,1680, CAMERA.md:18,187,
     PMI632-CHARGER.md:7,1196, REAR-CAMERAS.md:12, TOUCH.md:6, DTBS-CHECK.md:4.
     Re-verify the code-state claims (AUDIO 1680, CAMERA 187, PMI632 1196,
     UPSTREAM 149) against the v7.4 tree.
   - FIRST-BOOT.md:272 expected boot banner `7.4.0-rc5-doha` -> `7.4.0-doha`
     (take the real string from `uname -r` of the first v7.4 build).
   - Series checks (BOOT2, BOOT4, INTERCONNECT): re-run the `git am` or
     `git apply` onto `87b69755cfd3` and update the counts and result.
   - UPSTREAM.md: it listed 183 patches (0001-0189), stale already; the count
     is now 221 (0001-0236, counted 2026-12-23); update the count and add the six fastrpc entries as "merged upstream in v7.4"
     (commits 85f055e32, 367972113, e8ac43ce9, 5cb8f2410, 28b1f55cb,
     d2aa638ce; 0135 stays ours).
   - Leave the five dated `7.4.0-rc5-doha+` history lines in
     ANDROID-USERSPACE.md (586, 691, 909, 1232, 1352).
   - Build inputs: none name the base. `build.sh` reads `kernel.release`,
     the fragments say "7.4". Build into a fresh out dir (the config check in
     rebase-74.md: an old out dir's `.config` has stale NFC `=m` lines).
   - Public copy: the same docs go into doha-mainline at the next sync.
6. **Verify.** Fresh-config build (`mainline/build.sh`, ANDROID=1), then boot
   the regression check from `rebase-74.md` (ath10k and hci_sync changes
   first), then update this file's table to "tested".
7. **After the move.** The master docs still carry the rc5 base until the
   merge: do the doc edits on the same branch as the patch-dir change, so
   one PR flips pin, patches and docs together. (2026-12-22: owner decided
   to build on v7.4 final. v7.4 has booted in p1223h to p1223k and
   p1223o, uname `7.4.0-doha+`; the step 5 edits are in PR 673, which re-applies PR 541 after the PR 669 revert.)

## Apply check on v7.4 (2026-12-22)

Desk test of the "Mechanical steps" above, no build. Detached worktree on
`v7.4` (87b69755cfd3). Series: `origin/p1222d-product:mainline/patches` minus
0129-0134, with these branch versions replacing p1222d's (patch-ids differ):
camera-modeb-347 0204 and 0205, ipa-ssr-328 0222; plus deepsleep-232
0178-0183 (new on top, not in p1222d). 0221 is the same on both. Applied in
number order with `git am -3`.

Result: 214 commits on v7.4 (208 + 6), **all apply, none needed the 3-way
fallback**, no hunk failed. Kernel tree kept as local branch `move-74-check`
in `~/android/doha-mainline-kernel` (b74275804, not pushed).

Correction (2026-12-22): the first run of this check used the wrong copy of
0214 (NFC nq-nci). The old file held two mbox messages with the same subject;
the FIRST was the review-fixed one (has `pm_wakeup_dev_event` and
`allow_fw_dl`), the SECOND was stale, and the check applied the stale one.
The file is now fixed (a single message) on `nfc-hal-235` and `p1222d-product`.
`move-74-check` was rebuilt with the fixed 0214 (`git am` without fallback,
later commits cherry-picked): `nq-nci.c` has both markers, and the tree differs
from the first run only in `drivers/nfc/nq-nci.c`. No further patch-dir defect
is known, so nothing needs replacing when the patch dir is moved.

## Config diff rc5 -> v7.4 (2026-12-22, backlog 241)

Question: does moving the base from `v7.4-rc5` to `v7.4` rename or drop a
symbol the fragments set, or add a default-y prompt that bloats the image?

Method (no build, no container, nothing in the real out dirs touched):
shared clone of `~/android/doha-mainline-kernel` at `v7.4`, the 208 patches of
`mainline/patches` without 0129-0134 applied with `git am -3` (all applied),
the `.config` of `~/android/doha-mainline-kernel-out-p1222d` copied into a
scratch `O=` dir (a p1222e `.config` is not named anywhere in
`P1222E-PLAN.md`; p1222e is p1222d plus merges, so p1222d's ANDROID=1 config
is the closest built one, 7.4.0-rc5, compiler clang 22.0.2 r596125), then
`make ARCH=arm64 LLVM=1 olddefconfig` with the AOSP clang/rustc/bindgen of
`mainline/build.sh`, then `scripts/diffconfig old new`.

Result: **removed 0, renamed 0, changed 0, new 1.** `olddefconfig` made no
prompt-less question and no new `y`/`m`; the only line is

| line | explanation |
|---|---|
| `+CC_OPT_WNO_UNSEQUENCED_VOLATILE ""` | New hidden `def_string` in `scripts/Kconfig.toolchain` (no prompt), from `78630b946` "kbuild: Move clang's -Wunsequenced-volatile to W=2" (2026-12-17, after rc5). It is a compiler-flag probe like the other `CC_OPT_WNO_*` symbols. The value is empty because the AOSP clang 22.0.2 has no `-Wno-unsequenced-volatile`, so no flag is added. No size or behaviour effect. |

Nothing is left unexplained. Consequences for `config-doha.fragment`,
`config-android.fragment`: **none needed.** No fragment symbol was renamed,
removed or re-defaulted between rc5 and v7.4 (`build.sh config`'s
`verify_config` would also have flagged a changed value). Proposed edits:
none. Caveat: this compares the config of an rc5 build, so it covers rc5 ->
v7.4 only, and a fragment change since that build (the p1222e merges) is not
in it; the first real fresh-config build on v7.4 (step 6) stays the final
check.

## Result 2026-12-22 (compile of the moved series, comment 14691)

The series was moved onto v7.4 and compiled. No phone, no boot yet.

- Branch `move74-p1223f` in `~/android/doha-mainline-kernel`, tip `ccdc9ad7f`,
  **211 commits** on `v7.4` (`87b69755cfd3`). It started from `qg-latch-302`
  (p1223d + 0225), base `693c2e04e` (v7.4-rc5 + merges).
- Of the 217 commits in that range, 0129-0134 (fastrpc) were dropped: v7.4
  already has them with identical diffs. The other 211 rebased unchanged
  (`git range-diff`).
- Config: no `y`/`m` symbol dropped. New: `ACPI_WMI=m`, `WMI_BMOF=m`.
- Build: Image, dtbs and modules with `W=1`, LLVM clang-r596125, rustc 1.91.1,
  exit 0, 1029 modules. 1112 `W=1` warnings, none in a file the doha patches
  touch. Out dir `~/android/doha-mainline-kernel-out-74`, log
  `~/doha/mainline/logs/move74-compile-1222.log`.

So 0129-0134 are "drop on the move" in the table above. Nothing is tested on
hardware.

Done (2026-12-22, checked 2026-12-25 against the logs in `~/doha/mainline/logs/`):

1. Delete `0129-*` to `0134-*` and 5. flip the base pin and `rc5` mentions: PR 673 (below).
2. Image from the move branch, fresh out dir: p1223h (`p1223h-build.log`; `p1223h-kconfig.log` shows
   defconfig, merge, olddefconfig in a fresh out dir, so step 6 below is done too).
3. Boot test on the test unit: p1223h, p1223k, p1223o (`7.4.0-doha+`, `p1223h-sync.log`).
4. `mainline/android/move74-recheck.sh` on the booted phone: `p1223j-1/move74.out`, "22 passed, 0 failed,
   2 skipped".

Switching the product kernel from rc5 to v7.4 was decided 2026-12-22 (the "owner's decision" wording here was
the orchestrator's; see the hold note below).

## Product branch `move74-drop-363` (2026-12-22, steps 1 and 5)

Prepared (PR 673), merged once the first 7.4 image booted: `git rm` of 0129-0134 and the base pin / `rc5` wording
flipped in the docs (FIRST-BOOT, UPSTREAM, ANDROID-USERSPACE, AUDIO, CAMERA,
PMI632-CHARGER, REAR-CAMERAS, TOUCH). The first 7.4 image
booted on 2026-12-22 (`7.4.0-doha+`, log `~/doha/mainline/logs/p1223h-sync.log`:
"ok: sync (7.4.0-doha+, Mesa 26.1.0-devel (875160ed32cc) +0001)"; also p1223k
and p1223o). The "do not merge" hold was the orchestrator's, not the owner's
(owner, 2026-12-24). Left as dated records on purpose:
the BOOT2/BOOT4/INTERCONNECT series checks, DTBS-CHECK.md (runs on rc5), the
five `7.4.0-rc5-doha+` history lines, P1222D/P1222E plans.

Step 5 claims re-checked against `git show v7.4:` (2026-12-22): AUDIO.md
(`cs_amp_write_cal_coeffs()` called only by the HDA drivers and cs35l56, not
the ASoC cs35l41) holds; CAMERA.md (`camss_probe()` allocates the ISPIF only
for 8x16, 8x39, 8x53 and 8x96, not `CAMSS_660`) holds; PMI632-CHARGER.md
(`qcom_smbx.c` exists with only pmi8998 and pm660 compatibles, no PMI632
charger) holds; UPSTREAM.md
(`Documentation/process/coding-assistants.rst` forbids an AI adding
Signed-off-by) holds. The boot banner base is `7.4.0-doha+` in p1223h
(`p1223h-sync.log`), p1223k-1 and p1223o-1 (`uname.txt`), so FIRST-BOOT.md's `7.4.0-doha` prefix is right.
