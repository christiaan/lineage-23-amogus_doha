# Upstreaming the doha mainline patches (#258)

Desk study, 2026-12-20. Nothing has been sent, and nothing will be without
the owner's go-ahead: whether to send at all, and under which name and
address, is the owner's decision.

## What this is

`mainline/patches/` holds 230 patches as of 2026-12-24 (numbered 0001-0243 and 0250;
0129-0134, 0178-0183, 0218 and 0219 do not exist, and 0238 is in open PR
675, not on master) on top of Linus' tree, currently 7.4 (v7.4 final, 87b69755cfd3; v7.4 booted on the test unit in p1223h to p1223k and p1223o, uname `7.4.0-doha+`, see KERNEL-74-MOVE.md; 0129-0134 were
upstream in 7.4 and are dropped). They bring up the Moto G8
Plus (SM6125) on mainline. Upstreaming helps in two ways: other SM6125 owners
get a working kernel, and we carry fewer patches at every rebase.

Each patch is sorted into one category:

- **DT**: nodes in `sm6125.dtsi`, `pmi632.dtsi` or the doha board DT.
- **DT binding**: YAML bindings and compatible strings.
- **driver fix**: a bug fix in a driver that is already upstream.
- **new driver/feature**: a new driver, a new SoC variant of one, or a new feature.
- **hack / not upstreamable**: Motorola-specific, debug-only, or from private
  clean-room material.
- **check upstream**: someone else's patch that may be merged by now.

"Upstreamable" is yes (could go as it is, after a style check), after cleanup
(squash, rework or a dependency first), or no.

## How "already upstream" was checked, and its limits

The kernel tree `~/android/doha-mainline-kernel` had one remote (Linus'
tree) and a shallow history: our patches sit on `87b69755cfd3` (v7.4, 2026-12-20; before the move: `693c2e04e`, 7.4-rc5).
Until 2026-12-21 it had no linux-next remote; since then it has
`linux-next`, `bluetooth-next` and `bluetooth` (shallow), but only series A
was rechecked against them (see "Series A status"). Against that
base none of the SM6125 pieces we add exists yet (interconnect, videocc,
IPA/PAS/tsens/cpufreq-hw/venus/cci SM6125 compatibles, pd-mapper entry, the
PMI632 charger and LCDB, AW8695, S5K2X5, q6voice). Before sending anything,
fetch linux-next and `git log` the files touched, as others post SM6125 and
PMI632 work too. Patches 0129-0134 (fastrpc, upstream in v7.4; drop on the move, KERNEL-74-MOVE.md) were written by Qualcomm (Vinayak Katoch, Anandu
Krishnan E) and carry Greg Kroah-Hartman's Signed-off-by, so they were
applied to char-misc; 0135 is our rework of other people's unmerged posting.
All are marked "check upstream" for that reason.

Maintainers: `scripts/get_maintainer.pl` ran read-only on the patches; the
Subsystem column gives the tree. The usual SoC reviewers are Bjorn Andersson
and Konrad Dybcio (linux-arm-msm) for DT, clock, remoteproc, soc/qcom and
interconnect, about a third of the patches. Others: Mark Brown / Liam
Girdwood / Srinivas Kandagatla (ASoC), Jeff Johnson (ath10k), Bryan
O'Donoghue (camss), Dmitry Torokhov (input), Sebastian Reichel (power
supply), Marcel Holtmann / Luiz von Dentz (Bluetooth).

## Blockers that apply to many patches

- **Squashing.** Many patches are fixes on top of our own earlier patches
  (e.g. 0043, 0084, 0121 on 0003; 0081-0082 on 0073; 0066, 0144, 0145 on
  0055). Upstream wants each new driver in its final form, so these are
  squashed before sending.
- **Firmware.** The touch drivers (0027, 0029) need firmware that must be in
  linux-firmware; that needs the vendor's permission. The same goes for the
  S5K2X5 driver (0157-0168): the sensor needs Samsung's code from a file. The
  camera sensors' tables (0158, 0196, 0204) come from clean-room captures; they
  are public since 2027-01-01 (settings only).
- **Not our code** (by the `From:` line of each patch; see the Author column).
  0094-0099 are Stephan Gerhold's, 0100-0101 Vincent Knecht's (reworked by
  Gerhold) and 0102 Otto Pflüger's, all via Richard Acayan's tree; 0103-0108
  are Richard Acayan's own; 0129-0134 are Qualcomm's (Vinayak Katoch: 0129,
  0130, 0134; Anandu Krishnan E: 0131-0133, 0133 with Co-developed-by
  Srinivas Kandagatla); 0137 is Shawn Guo's (Qualcomm). 0135 is ours but a
  rework based on Shawn Guo's lore posting, and 0138 is ours but borrows
  most of its code from Guo's unmerged v2, so it needs his credit and cannot
  go alone. Credit stays, and the authors should post their own patches.
- **Author and sign-off before sending.** 0073 and 0074 (AW8695 haptics)
  have author "Claude <noreply@anthropic.com>", the only two. Before
  sending, the author must become the owner and he must add his
  Signed-off-by. In general 201 of 226 patches have no Signed-off-by from
  the owner (the other authors' patches keep theirs; 25 have one), and 186 carry a
  `Co-Authored-By: Claude ...` trailer (counted 2026-12-24 on
  `git archive origin/master mainline/patches`: `ls *.patch | wc -l` = 226,
  `grep -l -i '^Signed-off-by:.*\(baartse\|christiaan\)' *.patch | wc -l` = 25,
  `grep -l -i '^Co-Authored-By:.*Claude' *.patch | wc -l` = 186): every patch needs the owner's
  Signed-off-by, and the trailer has to be reviewed against the kernel's
  rules on AI assistance (`Documentation/process/coding-assistants.rst`;
  `Assisted-by:` is the tag there) before anything is sent.
- **Tested only on doha.** Fixes to shared drivers (ath10k, camss, serial,
  Bluetooth) have been tried on one phone and one firmware; the cover letters
  must say so.
- **Dependencies.** DT nodes go after the binding and driver they use are
  accepted or in the same series for the same tree; the board DT goes last.

## Counts

| Category | Patches |
|---|---|
| new driver/feature | 59 |
| DT | 54 |
| driver fix | 37 |
| DT binding | 17 |
| hack / not upstreamable | 9 |
| check upstream | 7 |

Upstreamable: yes 51, after cleanup 124, no 8.

## First candidate series

**Series A: Bluetooth, WCN3950 bring-up (0186 and 0189), to linux-bluetooth.**

- 0186 `hci_qca`: add WCN3950 to the two `qca_power_off()` switches that
  already list WCN3988/3990/3991/3998. A few lines, no new binding, no
  dependency on any other doha patch.
- 0189 `hci_sync`: stop marking a configured controller unconfigured when
  setup fails. It is a core change, so it is the part that may draw
  discussion, but it is a single file with a clear failure sequence.
- Both come from #331 and #334 and have been tested on the phone. Bluetooth
  fixes can be reviewed without any SM6125 context, so a first-time sender
  learns the process (`git send-email`, `b4`, checkpatch, Fixes tags) with a
  small risk. If 0189 gets stuck, 0186 stands alone.

### Series A status (2026-12-21): ready, not sent

The v1 series is in `~/doha/mainline/upstream/bt-258-v1/` (outside the
repo, like the images): cover letter, the two patches, `to-cc.txt`,
`FIXES-NOTES.txt` and `SEND-CHECKLIST.txt`, the owner's steps before
sending. Kernel branch `upstream-bt-258` in `~/android/doha-mainline-kernel`.

- **Base:** bluetooth-next `master` `0c7c851510a2` (2026-12-18), the tree
  MAINTAINERS names for both files. Both patches also apply to linux-next
  `next-20261218`. The kernel checkout now has the remotes `linux-next`,
  `bluetooth-next` and `bluetooth` (shallow, `--depth=1`).
- **Still needed:** neither change is in linux-next, bluetooth-next or
  bluetooth.git. The only upstream WCN3950 board (QRB2210 RB1) uses a power
  sequencer, which is why nobody hit 0186's bug.
- **Checks:** `checkpatch.pl --strict` clean except the missing
  Signed-off-by (on purpose, see below) and "unknown commit id" (shallow
  checkout; ids checked in a full clone). clang `r596125`, arm64 defconfig
  plus `BT_HCIUART_QCA`, `W=1`: `hci_qca.o`, `btqca.o`, `hci_sync.o` build
  without warnings (scratch out dir `~/android/scratch-258/out`). No
  bindings touched.
- **Tags:** 0186 `Fixes: d5712c511cb3` (WCN3950 support, v6.15), no
  stable tag. 0189 `Fixes: 0cb7365850ba` and `6945795bc81a` (both v6.5,
  Johan Hovold's quirk fixes; reasoning in `FIXES-NOTES.txt`) and
  `Cc: stable # 6.5`, which the owner may drop. Found with the method of
  linux-next's `agents/skills/find-fixes` in a full clone of Linus' tree
  (`~/android/scratch-258/linux-blobless.git`; kernel.org ignored the blob
  filter, so it is a full 5G clone that can be deleted).
- **Changelogs rewritten for upstream:** no Forgejo ticket numbers, no
  `Co-Authored-By`, test results and the untested RB1 path stated, and a
  sentence that an AI assistant wrote them.
- **Recipients** (`get_maintainer.pl`): To Marcel Holtmann, Luiz Augusto
  von Dentz, linux-bluetooth; Cc Bartosz Golaszewski (Qualcomm BT driver),
  linux-arm-msm, linux-kernel, plus the authors of the fixed commits,
  Dmitry Baryshkov and Johan Hovold.

**Authorship and trailers.** `Documentation/process/coding-assistants.rst`
(v7.4 and next-20261218) says an AI must not add Signed-off-by: only a
human can certify the DCO, and the human submitter reviews the code and
takes responsibility. It defines no attribution tag (no `Assisted-by:`
in this tree); `generated-content.rst` asks for transparency in the
changelog and cover letter instead. So the patches have:

- `From: Christiaan <christiaan@baartse.nl>` (the owner as author);
- a sentence in each changelog and the cover letter that the change was
  written with an AI coding assistant (Claude) and tested on the phone;
- no `Co-Authored-By: Claude` (not a kernel tag; `Co-developed-by` needs
  the co-developer's own Signed-off-by, which an AI can't give);
- a line `XXX-OWNER: replace this line with your Signed-off-by after
  review` where the owner's `Signed-off-by` goes. Claude did not add it.
  checkpatch reports it missing until he does.

**Checklist for the owner before sending** (full version in
`SEND-CHECKLIST.txt`): read both patches until he can defend every line;
pick the name to send under (maintainers prefer a full name); replace the
`XXX-OWNER` lines with his Signed-off-by and regenerate with
`git format-patch --cover-letter -v1 --base=0c7c85151`; keep, reword or drop
the AI sentence (or add `Assisted-by:` if the maintainers want one); keep
or drop `Cc: stable` on 0189; refetch bluetooth-next and rebase; rerun
checkpatch; send himself with `git send-email` or `b4 send`, a test mail to
himself first. Claude never sends mail.

Second wave, all small and independent (each is its own mail, to its own
maintainers): 0045 (cs48l32 CS48L31 ID), 0139 (wcd-common interrupt loop),
0126 (wcd937x ADC clock), 0166 (cci remove), 0187 and 0188 (qcom-geni),
0034 (tzmem), 0061 (gcc-sm6125 USB GDSC), 0060 (ath10k key removal).

Then **Series B**, the SM6125 SoC bindings and table entries: 0004-0007,
0015 and 0062, with the matching DT nodes after them. The big sm6125.dtsi
and board DT series come last, once the drivers are in.

Before any of this: the owner decides to send, and with which name and
address (208 of 226 patches already carry his name and address as author, counted 2026-12-24 with `grep -l '^From: Christiaan <christiaan@baartse.nl>' *.patch | wc -l`; 2 more have the author "Claude").

## Table

| No | Subject | Author | Category | Subsystem | Upstreamable | Notes |
|---|---|---|---|---|---|---|
| 0001 | dt-bindings: arm: qcom: add Motorola Moto G8 Plus (doha) | Christiaan | DT binding | arm/qcom (DT) | yes | New board compatible; goes with 2 and 30-series board DT |
| 0002 | arm64: dts: qcom: add Motorola Moto G8 Plus (doha) first-boot DT | Christiaan | DT | arm64 qcom DT | after cleanup | First-boot board DT; the dtbo-sink include is a Motorola-boot hack and must stay out |
| 0003 | drm/panel: add generated drivers for the Moto G8 Plus (doha) panels | Christiaan | new driver/feature | drm/panel | after cleanup | Panel drivers generated from the downstream DTB; compile-tested only at that point. Himax HX83112A may already exist upstream (check) |
| 0004 | dt-bindings: remoteproc: qcom,sm6115-pas: add SM6125 ADSP, CDSP and MPSS | Christiaan | new driver/feature | remoteproc (PAS) | yes | Binding for SM6125 ADSP/CDSP, with 5 |
| 0005 | remoteproc: qcom_q6v5_pas: add SM6125 ADSP, CDSP and MPSS | Christiaan | new driver/feature | remoteproc (PAS) | yes | Small table entry; needs 34 for the firmware to start |
| 0006 | dt-bindings: thermal: qcom-tsens: add SM6125 | Christiaan | DT binding | thermal / cpufreq / interconnect | yes | One-line compatible additions; send with the DT node they enable |
| 0007 | dt-bindings: cpufreq: qcom-hw: add SM6125 | Christiaan | DT binding | thermal / cpufreq / interconnect | yes | One-line compatible additions; send with the DT node they enable |
| 0008 | arm64: dts: qcom: sm6125: add cpufreq-hw node | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | SoC nodes; check each against current sm6125.dtsi in linux-next, other people post SM6125 nodes too |
| 0009 | arm64: dts: qcom: sm6125: add tsens and thermal zones | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | SoC nodes; check each against current sm6125.dtsi in linux-next, other people post SM6125 nodes too |
| 0010 | arm64: dts: qcom: sm6125: add SMP2P and the ADSP, CDSP and modem | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | SoC nodes; check each against current sm6125.dtsi in linux-next, other people post SM6125 nodes too |
| 0011 | arm64: dts: qcom: sm6125: add WCN3990 Wi-Fi node | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | SoC nodes; check each against current sm6125.dtsi in linux-next, other people post SM6125 nodes too |
| 0012 | arm64: dts: qcom: sm6125: add the Adreno 610 GPU | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | SoC nodes; check each against current sm6125.dtsi in linux-next, other people post SM6125 nodes too |
| 0013 | dt-bindings: display: panel: add Motorola Moto G8 Plus (doha) panels | Christiaan | DT binding | display/panel | after cleanup | Vendor-specific panel binding; upstream prefers a generic binding per controller |
| 0014 | arm64: dts: qcom: sm6125-motorola-doha: enable DSI panel, GPU, DSPs, Wi-Fi | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0015 | soc: qcom: pd-mapper: add SM6125 | Christiaan | new driver/feature | soc/qcom pd-mapper | yes | Table entry |
| 0016 | dt-bindings: interconnect: add Qualcomm SM6125 NoC | Christiaan | new driver/feature | interconnect/qcom | yes | SM6125 NoC provider; 16 is the binding. Check for another posting first |
| 0017 | interconnect: qcom: add SM6125 interconnect provider driver | Christiaan | new driver/feature | interconnect/qcom | yes | SM6125 NoC provider; 16 is the binding. Check for another posting first |
| 0018 | arm64: dts: qcom: sm6125: add interconnect nodes | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Depends on 16/17 (interconnects) and 24 (bwmon) |
| 0019 | arm64: dts: qcom: sm6125: add interconnects to the QUP serial engines | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Depends on 16/17 (interconnects) and 24 (bwmon) |
| 0020 | arm64: dts: qcom: sm6125: add interconnects and OPP tables to SDHCI | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Depends on 16/17 (interconnects) and 24 (bwmon) |
| 0021 | arm64: dts: qcom: sm6125: add interconnects to the USB controller | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Depends on 16/17 (interconnects) and 24 (bwmon) |
| 0022 | arm64: dts: qcom: sm6125: add interconnects to MDSS | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Depends on 16/17 (interconnects) and 24 (bwmon) |
| 0023 | arm64: dts: qcom: sm6125: add interconnect to the GPU | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Depends on 16/17 (interconnects) and 24 (bwmon) |
| 0024 | dt-bindings: interconnect: qcom-bwmon: document SM6125 CPU BWMON | Christiaan | DT binding | thermal / cpufreq / interconnect | yes | One-line compatible additions; send with the DT node they enable |
| 0025 | arm64: dts: qcom: sm6125: add CPU bandwidth monitor | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Depends on 16/17 (interconnects) and 24 (bwmon) |
| 0026 | dt-bindings: input: touchscreen: add FocalTech FT8719 SPI touchscreen | Christiaan | DT binding | input/touchscreen | after cleanup | Bindings for the zero-flash SPI touch ICs; needs firmware-name and licence story for the firmware blob |
| 0027 | Input: add FocalTech FT8719 zero-flash SPI touchscreen driver | Christiaan | new driver/feature | input/touchscreen | after cleanup | Zero-flash touch drivers: the firmware must be redistributable (linux-firmware), which needs the vendor permission |
| 0028 | dt-bindings: input: touchscreen: add Himax HX83112A SPI touchscreen | Christiaan | DT binding | input/touchscreen | after cleanup | Bindings for the zero-flash SPI touch ICs; needs firmware-name and licence story for the firmware blob |
| 0029 | Input: add Himax HX83112A zero-flash SPI touchscreen driver | Christiaan | new driver/feature | input/touchscreen | after cleanup | Zero-flash touch drivers: the firmware must be redistributable (linux-firmware), which needs the vendor permission |
| 0030 | arm64: dts: qcom: sm6125-motorola-doha: add touchscreens | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0031 | soc: qcom: add Motorola Moto G8 Plus (doha) panel variant selection | Christiaan | hack / not upstreamable | soc/qcom | no | Picks the panel from the bootloader command line; Motorola-specific |
| 0032 | arm64: dts: qcom: sm6125-motorola-doha: boot with Motorola's bootloader | Christiaan | hack / not upstreamable | arm64 qcom DT | no | Boots with Motorola's own overlay/compatible; only for our boot chain |
| 0033 | soc: qcom: motorola-doha-variant: restore the root compatible and model | Christiaan | hack / not upstreamable | soc/qcom | no | Companion of 31 |
| 0034 | firmware: qcom: tzmem: disable SHM bridge on SM6125 | Christiaan | driver fix | firmware/qcom tzmem | yes | SHM bridge breaks PAS init on SM6125; same fix as sdm670. Small, tested on hardware; first wave |
| 0035 | arm64: dts: qcom: sm6125-motorola-doha: map the splash 1:1 for MDSS | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0036 | arm64: dts: qcom: sm6125: add the QUP wrap1 SE4 UART | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | QUP UART node |
| 0037 | arm64: dts: qcom: sm6125-motorola-doha: enable Bluetooth | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0038 | arm64: dts: qcom: sm6125-motorola-doha: add the rmtfs memory region | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0039 | arm64: dts: qcom: sm6125: let ath10k assign the WLAN MSA memory | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Lets ath10k assign the WLAN MSA itself; read the patch again to see which DT property it relies on and whether it is documented upstream |
| 0040 | wifi: ath10k: don't send quiet mode to WCN3990-family firmware | Christiaan | driver fix | wifi/ath10k | yes | Skip quiet-mode WMI command that crashes WCN3950 firmware. Small |
| 0041 | dt-bindings: regulator: add Qualcomm PMI632 LCDB | Christiaan | DT binding | regulator | after cleanup | PMI632 LCDB binding |
| 0042 | regulator: add Qualcomm PMI632 LCDB driver | Christiaan | new driver/feature | regulator | after cleanup | PMI632 LCDB driver; check linux-next for an existing LCDB/PMI632 driver |
| 0043 | drm/panel: motorola-doha: power up in the stock order, check power mode | Christiaan | driver fix | drm/panel | after cleanup | Fold into 3 before sending: a new driver is sent in its final form, not as a patch history |
| 0044 | arm64: dts: qcom: sm6125-motorola-doha: use the PMI632 LCDB for the panel bias | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0045 | ASoC: cs48l32: accept the CS48L31 silicon ID | Christiaan | driver fix | ASoC cs48l32 | yes | Accept CS48L31 device ID. Tiny; Cirrus maintainers |
| 0046 | arm64: dts: qcom: sm6125-motorola-doha: add the audio codec and amplifiers | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0047 | arm64: dts: qcom: sm6125: add the ADSP's APR audio services | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | after cleanup | APR/LPASS audio nodes; depend on the audio driver patches (91, 94 onward); 89 should be squashed into 85 |
| 0048 | ASoC: dt-bindings: qcom,sm8250: add the Motorola Moto G8 Plus sound card | Christiaan | DT binding | ASoC qcom | after cleanup | Board compatible for the sound card, with 49 |
| 0049 | ASoC: qcom: add a machine driver for the Motorola Moto G8 Plus | Christiaan | new driver/feature | ASoC qcom | after cleanup | Board machine driver; squash 87/117/127 into 49. Alternative: reuse sm8250 driver with a quirk table |
| 0050 | arm64: dts: qcom: sm6125-motorola-doha: add the sound card | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0051 | firmware: qcom: scm: add QSEECOM app and library load, unload and phys sends | Christiaan | new driver/feature | firmware/qcom scm | after cleanup | QSEECOM app load; needs a user (what is the app for?) before upstream will take it |
| 0052 | firmware: qcom: add a QSEECOM trusted app load test for doha | Christiaan | hack / not upstreamable | firmware/qcom | no | Test module for 51 |
| 0053 | iio: adc: qcom-spmi-adc5: add the 100k battery thermistor channel | Christiaan | new driver/feature | iio/adc qcom-spmi-adc5 | yes | Adds the BAT_THERM 100k channel. Small |
| 0054 | dt-bindings: power: supply: add the Qualcomm PMI632 charger | Christiaan | DT binding | power/supply | after cleanup | With 55 |
| 0055 | power: supply: add a minimal Qualcomm PMI632 charger driver | Christiaan | new driver/feature | power/supply | after cleanup | Minimal PMI632 charger; qcom_smbx exists and an SMB5 series was posted, so talk to Casey Connolly/Sebastian Reichel before sending. Squash 66/144/145 |
| 0056 | arm64: dts: qcom: pmi632: add the battery thermistor channel and the charger | Christiaan | DT | arm64 qcom DT (pmi632.dtsi) | yes | Needs 53 |
| 0057 | arm64: dts: qcom: sm6125-motorola-doha: PMI632 type-C, VBUS and charger | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0058 | wifi: ath10k: start WCN3990 station vdevs after the BSS peer | Christiaan | driver fix | wifi/ath10k | after cleanup | Order of vdev start vs BSS peer on WCN3990; touches core, test on other chips is not possible, say so |
| 0059 | wifi: ath10k: take the MAC address from androidboot.wifimacaddr | Christiaan | hack / not upstreamable | wifi/ath10k | no | Reads androidboot.wifimacaddr from the command line; Motorola-specific. Better solved in the bootloader shim or via DT local-mac-address |
| 0060 | wifi: ath10k: complete pairwise key removal on the WMI TLV event | Christiaan | driver fix | wifi/ath10k | yes | Pairwise key removal stalls 3 s on TLV firmware; also reported on QCA6174/QCA9379 |
| 0061 | clk: qcom: gcc-sm6125: Use retention for the USB power domain | Christiaan | driver fix | clk/qcom gcc-sm6125 | yes | Retention for USB GDSC. Small |
| 0062 | dt-bindings: net: qcom,ipa: add the SM6125 compatible | Christiaan | DT binding | net/ipa | yes | SM6125 compatible, IPA v4.2 |
| 0063 | arm64: dts: qcom: sm6125: add the IPA, its SMP2P entries and IMEM tables | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Needs 62 |
| 0064 | arm64: dts: qcom: sm6125-motorola-doha: enable the IPA | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0065 | usb: dwc3: keep the system awake while a host uses the device link | Christiaan | hack / not upstreamable | usb/dwc3 | after cleanup | Wakelock in the glue is an Android policy; the proper fix may be a wakeup-source/pm_stay_awake pattern in the glue or userspace. Expect pushback; rework first |
| 0066 | power: supply: qcom_pmi632_charger: pet the charger watchdog | Christiaan | new driver/feature | power/supply | after cleanup | Minimal PMI632 charger; qcom_smbx exists and an SMB5 series was posted, so talk to Casey Connolly/Sebastian Reichel before sending. Squash 66/144/145 |
| 0067 | dt-bindings: clock: qcom: add the SM6125 video clock controller | Christiaan | DT binding | clock / media venus | yes | videocc binding and venus compatible |
| 0068 | clk: qcom: add the SM6125 video clock controller driver | Christiaan | new driver/feature | clk/qcom | yes | videocc-sm6125; sibling of existing sm6125 clock drivers |
| 0069 | dt-bindings: media: qcom,sc7180-venus: add SM6125 | Christiaan | DT binding | clock / media venus | yes | videocc binding and venus compatible |
| 0070 | arm64: dts: qcom: sm6125: add videocc and Venus | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Needs 67-69 |
| 0071 | arm64: dts: qcom: sm6125-motorola-doha: enable Venus | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0072 | soc: qcom: add Motorola unit information for the modem (SMEM item 134) | Christiaan | hack / not upstreamable | soc/qcom | no | Motorola SMEM unit info for the modem; Motorola-only |
| 0073 | Input: add Awinic AW8695 haptic driver | Claude | new driver/feature | input/misc + binding | after cleanup | AW8695 haptic driver with binding (one patch). Includes a Motorola vendor-driver quirk; clean up first. Author is "Claude <noreply@anthropic.com>": before sending, set the author to the owner and add his Signed-off-by |
| 0074 | arm64: dts: qcom: sm6125-motorola-doha: add AW8695 haptics | Claude | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack. Author is "Claude <noreply@anthropic.com>": before sending, set the author to the owner and add his Signed-off-by |
| 0075 | wifi: ath10k: handle the HTC suspend NACK and wakeup control messages | Christiaan | driver fix | wifi/ath10k | after cleanup | WoW suspend handling for WCN3990; squash 76 into 75; 77 is a policy (wake-lock) and probably must go |
| 0076 | wifi: ath10k: log the WoW wake reason at info level | Christiaan | driver fix | wifi/ath10k | after cleanup | WoW suspend handling for WCN3990; squash 76 into 75; 77 is a policy (wake-lock) and probably must go |
| 0077 | wifi: ath10k: keep the system awake briefly after a WoW wake | Christiaan | driver fix | wifi/ath10k | after cleanup | WoW suspend handling for WCN3990; squash 76 into 75; 77 is a policy (wake-lock) and probably must go |
| 0078 | dt-bindings: usb: qcom,pmic-typec: Allow wakeup-source | Christiaan | DT binding | usb/typec qcom-pmic-typec | yes | wakeup-source property |
| 0079 | usb: typec: tcpm: qcom: Wake the system on cable events | Christiaan | new driver/feature | usb/typec qcom-pmic-typec | yes | Wake on cable events; small, with 78 |
| 0080 | arm64: dts: qcom: sm6125-motorola-doha: Wake on USB plug-in | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Needs 78/79 |
| 0081 | Input: aw8695 - disable the PWM and level protection at init | Christiaan | driver fix | input/misc aw8695 | after cleanup | Squash into 73 |
| 0082 | Input: aw8695 - start RAM playback in the vendor driver's order | Christiaan | driver fix | input/misc aw8695 | after cleanup | Squash into 73 |
| 0083 | arm64: dts: qcom: sm6125: add CPU idle states and CPU/cluster power domains | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | after cleanup | CPU idle states; needs measurements on the series, state numbers from downstream |
| 0084 | drm/panel: motorola-doha-ft8719: send the brightness bytes in the panel's order | Christiaan | driver fix | drm/panel | after cleanup | Fold into 3 before sending: a new driver is sent in its final form, not as a patch history |
| 0085 | arm64: dts: qcom: sm6125: add the LPASS RX/TX/VA macros and SoundWire masters | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | after cleanup | APR/LPASS audio nodes; depend on the audio driver patches (91, 94 onward); 89 should be squashed into 85 |
| 0086 | arm64: dts: qcom: sm6125-motorola-doha: add the WCD9370 codec | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0087 | ASoC: qcom: motorola-doha: add the WCD9370 capture back end | Christiaan | new driver/feature | ASoC qcom | after cleanup | Board machine driver; squash 87/117/127 into 49. Alternative: reuse sm8250 driver with a quirk table |
| 0088 | arm64: dts: qcom: sm6125-motorola-doha: link the built-in microphones | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0089 | arm64: dts: qcom: sm6125: drop the LPASS clocks this ADSP rejects | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | after cleanup | APR/LPASS audio nodes; depend on the audio driver patches (91, 94 onward); 89 should be squashed into 85 |
| 0090 | arm64: dts: qcom: sm6125: feed the VA macro from the TX core clocks | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | after cleanup | APR/LPASS audio nodes; depend on the audio driver patches (91, 94 onward); 89 should be squashed into 85 |
| 0091 | ASoC: codecs: lpass-va-macro: add SM6125 support | Christiaan | new driver/feature | ASoC codecs lpass-va-macro | yes | SM6125 VA macro support, small |
| 0092 | arm64: dts: qcom: sm6125: use the SM6125 VA macro compatible | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | after cleanup | APR/LPASS audio nodes; depend on the audio driver patches (91, 94 onward); 89 should be squashed into 85 |
| 0093 | arm64: dts: qcom: sm6125: SoundWire port counts and TX port params as the hardware | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | after cleanup | APR/LPASS audio nodes; depend on the audio driver patches (91, 94 onward); 89 should be squashed into 85 |
| 0094 | ASoC: qdsp6: Add shared session management for q6voice services | Stephan Gerhold | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Stephan Gerhold's patch, picked from the msm8916-mainline tree via Richard Acayan; not ours to send. Ask them, or wait for them to post |
| 0095 | ASoC: qdsp6: Add driver for Q6 Multimode Voice Manager (q6mvm) | Stephan Gerhold | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Stephan Gerhold's patch, picked from the msm8916-mainline tree via Richard Acayan; not ours to send. Ask them, or wait for them to post |
| 0096 | ASoC: qdsp6: Add driver for Q6 Core Voice Processor (q6cvp) | Stephan Gerhold | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Stephan Gerhold's patch, picked from the msm8916-mainline tree via Richard Acayan; not ours to send. Ask them, or wait for them to post |
| 0097 | ASoC: qdsp6: Add driver for Q6 Core Voice Stream (q6cvs) | Stephan Gerhold | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Stephan Gerhold's patch, picked from the msm8916-mainline tree via Richard Acayan; not ours to send. Ask them, or wait for them to post |
| 0098 | ASoC: qdsp6: Add voice call functionality in Q6 Voice driver | Stephan Gerhold | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Stephan Gerhold's patch, picked from the msm8916-mainline tree via Richard Acayan; not ours to send. Ask them, or wait for them to post |
| 0099 | ASoC: qdsp6: Add Q6 Voice DAI driver (v2.1) | Stephan Gerhold | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Stephan Gerhold's patch, picked from the msm8916-mainline tree via Richard Acayan; not ours to send. Ask them, or wait for them to post |
| 0100 | ASoC: qdsp6: q6voice: Add getter/setter for rx and tx ports | Vincent Knecht | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Vincent Knecht's patch, reworked by Stephan Gerhold, picked from the msm8916-mainline tree via Richard Acayan; not ours to send. Ask them, or wait for them to post |
| 0101 | ASoC: qdsp6: q6voice-dai: Add controls for voice rx and tx ports | Vincent Knecht | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Vincent Knecht's patch, reworked by Stephan Gerhold, picked from the msm8916-mainline tree via Richard Acayan; not ours to send. Ask them, or wait for them to post |
| 0102 | ASoC: qdsp6: q6voice-dai: Add VoiceMMode1 DAI | Otto Pflüger | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Otto Pflüger's patch (msm8953-mainline tree), via Richard Acayan; not ours to send. Ask them, or wait for them to post |
| 0103 | ASoC: qdsp6: q6core: add support for registering topologies | Richard Acayan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Richard Acayan's patch, carried with his Signed-off-by; not ours to send. Part of the q6voice series; his message marks it No-submit (topologies are useless upstream without q6afe support, and dt-bindings are missing) |
| 0104 | ASoC: qdsp6: q6cvp: add commands in cvd 2.3 | Richard Acayan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Richard Acayan's patch, carried with his Signed-off-by; not ours to send. Part of the q6voice series |
| 0105 | ASoC: qdsp6: q6voice: add cvd 2.3 initialization sequence | Richard Acayan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Richard Acayan's patch, carried with his Signed-off-by; not ours to send. Part of the q6voice series |
| 0106 | ASoC: qdsp6: q6cvp: add topology ID parameters to session functions | Richard Acayan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Richard Acayan's patch, carried with his Signed-off-by; not ours to send. Part of the q6voice series |
| 0107 | ASoC: qdsp6: q6voice: pass new topology property to q6cvp | Richard Acayan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Richard Acayan's patch, carried with his Signed-off-by; not ours to send. Part of the q6voice series |
| 0108 | ASoC: qdsp6: q6voice-dai: add ALSA controls for the topology ID | Richard Acayan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Richard Acayan's patch, carried with his Signed-off-by; not ours to send. Part of the q6voice series |
| 0109 | ASoC: qdsp6: q6voice-dai: allow TX_CODEC_DMA_TX_3 as voice uplink port | Christiaan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Our fixes on top of the q6voice series; go upstream only with it |
| 0110 | ASoC: qdsp6: q6voice: build on 7.4 | Christiaan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Our fixes on top of the q6voice series; go upstream only with it |
| 0111 | arm64: dts: qcom: sm6125: add q6voice APR services | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | after cleanup | APR/LPASS audio nodes; depend on the audio driver patches (91, 94 onward); 89 should be squashed into 85 |
| 0112 | arm64: dts: qcom: sm6125-motorola-doha: add the VoiceMMode1 front end | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0113 | ASoC: dt-bindings: cirrus,cs48l32: add VOUT_MIC and MICBIAS1 settings | Christiaan | DT binding | ASoC cirrus,cs48l32 | after cleanup | VOUT_MIC supply; with 114 |
| 0114 | ASoC: cs48l32: set VOUT_MIC voltage and regulate MICBIAS1 from DT | Christiaan | new driver/feature | ASoC cs48l32 | after cleanup | VOUT_MIC regulation |
| 0115 | arm64: dts: qcom: sm6125-motorola-doha: regulate the Cirrus mic bias as stock | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0116 | ASoC: qdsp6: q6voice: check the v3 CVP session for an error pointer | Christiaan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Our fixes on top of the q6voice series; go upstream only with it |
| 0117 | ASoC: qcom: motorola-doha: support the receiver amplifier | Christiaan | new driver/feature | ASoC qcom | after cleanup | Board machine driver; squash 87/117/127 into 49. Alternative: reuse sm8250 driver with a quirk table |
| 0118 | arm64: dts: qcom: sm6125-motorola-doha: add the earpiece to the card | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0119 | ASoC: qdsp6: q6voice: no TX processing by default | Christiaan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Our fixes on top of the q6voice series; go upstream only with it |
| 0120 | ASoC: qdsp6: q6cvp: send the real port media format | Christiaan | new driver/feature | ASoC qdsp6 (voice) | after cleanup | Our fixes on top of the q6voice series; go upstream only with it |
| 0121 | drm/panel: motorola-doha: the backlight scale is linear | Christiaan | driver fix | drm/panel | after cleanup | Fold into 3 before sending: a new driver is sent in its final form, not as a patch history |
| 0122 | arm64: dts: qcom: sm6125-motorola-doha: give the codec its 32 kHz clock | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0123 | arm64: dts: qcom: sm6125: add the RPM master stats | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | RPM master stats node |
| 0124 | watchdog: qcom: report the time left, stop for suspend if only the kernel feeds | Christiaan | driver fix | watchdog qcom-wdt | after cleanup | Suspend handling and time left; two changes in one, split first |
| 0125 | arm64: dts: qcom: sm6125: add the APSS watchdog | Christiaan | DT | arm64 qcom DT + qcom-wdt.yaml | yes | APSS watchdog node, split the binding line |
| 0126 | ASoC: codecs: wcd937x: don't turn off the other ADCs with one | Christiaan | driver fix | ASoC codecs wcd937x | yes | ADC enable bug found with a mixer sequence; clear story, easy to test |
| 0127 | ASoC: qcom: motorola-doha: make the receiver amplifier optional | Christiaan | new driver/feature | ASoC qcom | after cleanup | Board machine driver; squash 87/117/127 into 49. Alternative: reuse sm8250 driver with a quirk table |
| 0128 | arm64: dts: qcom: sm6125-motorola-doha: don't require the receiver amp | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0129 | misc: fastrpc: fix NULL rpdev dereference when session alloc fails | Vinayak Katoch | dropped (upstream in v7.4) | misc/fastrpc | after cleanup | Upstream in v7.4 (same code): commit 85f055e32, same code. Was: Vinayak Katoch (Qualcomm), from Srinivas Kandagatla's 2026-11/12 pull to Greg Kroah-Hartman (Link: patch.msgid.link, Greg's Signed-off-by), so probably in char-misc by now. Check whether merged; do not resend |
| 0130 | misc: fastrpc: fix init ordering race in rpmsg probe | Vinayak Katoch | dropped (upstream in v7.4) | misc/fastrpc | after cleanup | Upstream in v7.4 (same code): commit 367972113, same code. Was: Vinayak Katoch (Qualcomm), from Srinivas Kandagatla's 2026-11/12 pull to Greg Kroah-Hartman (Link: patch.msgid.link, Greg's Signed-off-by), so probably in char-misc by now. Check whether merged; do not resend |
| 0131 | misc: fastrpc: remove dead context drain in fastrpc_user_free() | Anandu Krishnan E | dropped (upstream in v7.4) | misc/fastrpc | after cleanup | Upstream in v7.4 (same code): commit e8ac43ce9, same code. Was: Anandu Krishnan E (Qualcomm), from Srinivas Kandagatla's 2026-11/12 pull to Greg Kroah-Hartman (Link: patch.msgid.link, Greg's Signed-off-by), so probably in char-misc by now. Check whether merged; do not resend |
| 0132 | misc: fastrpc: drop the DSP-response reference on channel removal | Anandu Krishnan E | dropped (upstream in v7.4) | misc/fastrpc | after cleanup | Upstream in v7.4 (same code): commit 5cb8f2410, same code. Was: Anandu Krishnan E (Qualcomm), from Srinivas Kandagatla's 2026-11/12 pull to Greg Kroah-Hartman (Link: patch.msgid.link, Greg's Signed-off-by), so probably in char-misc by now. Check whether merged; do not resend |
| 0133 | misc: fastrpc: fix context leak and hang on signal-interrupted invoke | Anandu Krishnan E | dropped (upstream in v7.4) | misc/fastrpc | after cleanup | Upstream in v7.4 (same code): commit 28b1f55cb, same code. Was: Anandu Krishnan E, with Co-developed-by Srinivas Kandagatla (Qualcomm), from Srinivas Kandagatla's 2026-11/12 pull to Greg Kroah-Hartman (Link: patch.msgid.link, Greg's Signed-off-by), so probably in char-misc by now. Check whether merged; do not resend |
| 0134 | misc: fastrpc: make put_work scheduling lock-free | Vinayak Katoch | dropped (upstream in v7.4) | misc/fastrpc | after cleanup | Upstream in v7.4 (same code): commit d2aa638ce, same code. Was: Vinayak Katoch (Qualcomm), from Srinivas Kandagatla's 2026-11/12 pull to Greg Kroah-Hartman (Link: patch.msgid.link, Greg's Signed-off-by), so probably in char-misc by now. Check whether merged; do not resend |
| 0135 | misc: fastrpc: keep in-flight calls and users across a channel removal | Christiaan | check upstream | misc/fastrpc | after cleanup | Ours: a rework by the owner based on Shawn Guo's posting (Link: lore, 20261213) and the Qualcomm 20261216 series, both cited in the message. The proper fixes are on the list, unmerged; drop this when they land. Credit them if it is ever sent |
| 0136 | ASoC: qdsp6: q6dsp-lpass-clocks: default to a valid clock attribute | Christiaan | driver fix | ASoC qdsp6 | after cleanup | Needed for the DSP restart work; send with 140-150 or drop |
| 0137 | ASoC: qcom: q6dsp-lpass-clocks: Restore clocks after a DSP restart | Shawn Guo | driver fix | ASoC qdsp6 | after cleanup | Shawn Guo's patch (Qualcomm), carried as he posted it (Signed-off-by him only; no Link: line in the patch). Not ours to send: check his posting on lore and whether it is merged. Needed for the DSP restart work; send with 140-150 or drop |
| 0138 | ASoC: qdsp6: q6afe: keep the clock controller across DSP restarts | Christiaan | driver fix | ASoC qdsp6 | after cleanup | Most of the code is Shawn Guo's unmerged v2 for q6prm ("Keep the clock controller across DSP restarts", Link: lore 20261130). Cannot go alone or under our name only: needs his credit (Co-developed-by with his Signed-off-by, or his patch as the base). Send with or after his series. Needed for the DSP restart work; send with 140-150 or drop |
| 0139 | ASoC: codecs: wcd-common: don't loop on a failed interrupt status read | Christiaan | driver fix | ASoC codecs wcd-common | yes | Leave interrupt loop on read error. Tiny; first wave of loose fixes |
| 0140 | ASoC: qcom: lpass macros: survive a DSP restart | Christiaan | new driver/feature | ASoC / soundwire | after cleanup | DSP restart survival; touches many drivers, large and new design: RFC first |
| 0141 | soundwire: qcom: survive a DSP restart | Christiaan | new driver/feature | ASoC / soundwire | after cleanup | DSP restart survival; touches many drivers, large and new design: RFC first |
| 0142 | ASoC: codecs: wcd937x: reset the codec around a DSP restart | Christiaan | new driver/feature | ASoC / soundwire | after cleanup | DSP restart survival; touches many drivers, large and new design: RFC first |
| 0143 | ASoC: codecs: lpass macros: forget the old card's routes on a new card | Christiaan | new driver/feature | ASoC / soundwire | after cleanup | DSP restart survival; touches many drivers, large and new design: RFC first |
| 0144 | power: supply: qcom_pmi632_charger: report only unless allowed | Christiaan | new driver/feature | power/supply | after cleanup | Minimal PMI632 charger; qcom_smbx exists and an SMB5 series was posted, so talk to Casey Connolly/Sebastian Reichel before sending. Squash 66/144/145 |
| 0145 | power: supply: qcom_pmi632_charger: don't report 0 % for a bad reading | Christiaan | new driver/feature | power/supply | after cleanup | Minimal PMI632 charger; qcom_smbx exists and an SMB5 series was posted, so talk to Casey Connolly/Sebastian Reichel before sending. Squash 66/144/145 |
| 0146 | soundwire: qcom: block register access first when the DSP goes | Christiaan | new driver/feature | ASoC / soundwire | after cleanup | DSP restart survival; touches many drivers, large and new design: RFC first |
| 0147 | soundwire: qcom: notice a DSP restart during the probe | Christiaan | new driver/feature | ASoC / soundwire | after cleanup | DSP restart survival; touches many drivers, large and new design: RFC first |
| 0148 | soc: qcom: apr: let drivers wait for a reply that won't come | Christiaan | new driver/feature | soc/qcom apr + ASoC qdsp6 | after cleanup | Part of the DSP restart work |
| 0149 | ASoC: qdsp6: don't wait for replies from a DSP that is gone | Christiaan | new driver/feature | soc/qcom apr + ASoC qdsp6 | after cleanup | Part of the DSP restart work |
| 0150 | ASoC: qdsp6: q6voice: don't wait for replies from a DSP that is gone | Christiaan | new driver/feature | soc/qcom apr + ASoC qdsp6 | after cleanup | Part of the DSP restart work |
| 0151 | media: qcom: camss: set up the ISPIF and PHY clock mux on SDM660 again | Christiaan | driver fix | media qcom camss | after cleanup | Resource-table driven ISPIF/PHY setup (SDM660); ask the camss maintainers whether the resource-table approach fits |
| 0152 | media: qcom: camss: power CAMSS up before a VFE's own domain | Christiaan | driver fix | media qcom camss | after cleanup | Resource-table driven ISPIF/PHY setup (SDM660); ask the camss maintainers whether the resource-table approach fits |
| 0153 | dt-bindings: media: add the SM6125 camera subsystem | Christiaan | DT binding | media qcom camss | yes | SM6125 camss binding |
| 0154 | media: qcom: camss: add SM6125 | Christiaan | new driver/feature | media qcom camss | after cleanup | SM6125 camss; uses the gen1 VFE 4.8 path |
| 0155 | dt-bindings: i2c: qcom-cci: add SM6125 | Christiaan | DT binding | i2c qcom-cci | yes | SM6125 compatible |
| 0156 | arm64: dts: qcom: sm6125: add CAMSS and CCI | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | Needs 153-155 |
| 0157 | dt-bindings: media: add the Samsung S5K2X5 image sensor | Christiaan | new driver/feature | media i2c (s5k2x5) | after cleanup | Sensor driver. Blocked by 158: see that line |
| 0158 | media: i2c: s5k2x5: add the register settings | Christiaan | hack / not upstreamable | media i2c (s5k2x5) | no | Register tables observed on the I2C bus from the vendor driver (clean-room; the recordings stay private). Public since 2027-01-01, not for upstream |
| 0159 | media: i2c: add a driver for the Samsung S5K2X5 | Christiaan | new driver/feature | media i2c (s5k2x5) | after cleanup | Sensor driver. Blocked by 158: see that line |
| 0160 | soc: qcom: add a switch for the Moto G8 Plus's camera nodes | Christiaan | hack / not upstreamable | soc/qcom | no | Camera switch specific to this board |
| 0161 | arm64: dts: qcom: sm6125-motorola-doha: describe the front camera | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0162 | media: qcom: camss: let a CSID without a VFE of its own power up | Christiaan | driver fix | media qcom camss | after cleanup | Our camss fixes; send with or after 154 |
| 0163 | media: i2c: s5k2x5: the test pattern register works | Christiaan | new driver/feature | media i2c (s5k2x5) | after cleanup | Sensor driver. Blocked by 158: see that line |
| 0164 | media: qcom: camss: count the users of a VFE's power domain | Christiaan | driver fix | media qcom camss | after cleanup | Our camss fixes; send with or after 154 |
| 0165 | media: qcom: camss: only allow a CSID without a VFE next to an ISPIF | Christiaan | driver fix | media qcom camss | after cleanup | Our camss fixes; send with or after 154 |
| 0166 | i2c: qcom-cci: resume the controller before halting it in remove | Christiaan | driver fix | i2c qcom-cci | yes | Resume before halt in remove. Small, own story; loose fix |
| 0167 | media: i2c: s5k2x5: document what system sleep does to a stream | Christiaan | new driver/feature | media i2c (s5k2x5) | after cleanup | Sensor driver. Blocked by 158: see that line |
| 0168 | media: i2c: s5k2x5: report the pixel array and crop rectangles | Christiaan | new driver/feature | media i2c (s5k2x5) | after cleanup | Sensor driver. Blocked by 158: see that line |
| 0169 | media: qcom: camss: vfe: send frame sync events | Christiaan | driver fix | media qcom camss | after cleanup | Our camss fixes; send with or after 154 |
| 0170 | interconnect: qcom: icc-rpm: don't repeat bandwidth the RPM already has | Christiaan | driver fix | interconnect/qcom icc-rpm | after cleanup | Cache last bandwidth vote; measured numbers in the message. Send with 171/172 |
| 0171 | cpufreq: qcom-hw: use the suspend OPP | Christiaan | driver fix | cpufreq qcom-hw | after cleanup | Use opp-suspend |
| 0172 | arm64: dts: qcom: sm6125: vote DDR bandwidth with the CPU frequency | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | after cleanup | DDR bandwidth in the CPU OPP table; needs 170/171 and 25 |
| 0173 | arm64: dts: qcom: sm6125-motorola-doha: front camera rotation is 90 | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0174 | media: qcom: camss: vfe-gen1: toggle the drop period once per register update | Christiaan | driver fix | media qcom camss | after cleanup | Our camss fixes; send with or after 154 |
| 0175 | wifi: ath10k: snoc: recover cleanly when FW comes back with Wi-Fi off | Christiaan | driver fix | wifi/ath10k snoc | after cleanup | Recovery after firmware comes back |
| 0176 | wifi: ath10k: wmi-tlv: tell WCN3990 firmware a WoW is a system suspend | Christiaan | driver fix | wifi/ath10k | after cleanup | WoW details for WCN3990; part of 75-77 group |
| 0177 | wifi: ath10k: wow: set WCN3990's action frame wakeups as qcacld does | Christiaan | driver fix | wifi/ath10k | after cleanup | WoW details for WCN3990; part of 75-77 group |
| 0184 | arm64: dts: qcom: sm6125: add the uart9 sleep pin state, pull TX up and RTS down | Christiaan | DT | arm64 qcom DT (sm6125.dtsi) | yes | uart9 sleep pin state; with 185 |
| 0185 | arm64: dts: qcom: sm6125-motorola-doha: add the BT UART's RX wake interrupt | Christiaan | DT | arm64 qcom DT (doha board) | after cleanup | Board DT; send once, in one series, after the drivers it needs have a maintainer ack |
| 0186 | Bluetooth: hci_qca: power off WCN3950 like the other WCN399x | Christiaan | driver fix | Bluetooth hci_qca | yes | Power off WCN3950 like the other WCN399x; a few lines. First series (A) |
| 0187 | serial: qcom-geni: mux RX back to the UART after requesting the wake IRQ | Christiaan | driver fix | serial qcom-geni | yes | Pin mux after wake IRQ request; clear root cause. Own story, loose fix |
| 0188 | serial: qcom-geni: ack interrupts that arrive while the port suspends | Christiaan | driver fix | serial qcom-geni | yes | Ack interrupts while the port is off; send with 187 |
| 0189 | Bluetooth: hci_sync: don't mark a configured controller unconfigured when setup fails | Christiaan | driver fix | Bluetooth hci_sync | after cleanup | Core behaviour change in the setup path; quirk handling needs review. First series (A), second patch |
| 0226 | clk: qcom: gcc-sm6125: make camss_top_gdsc the parent of the VFE0, VFE1 and CPP GDSCs | Christiaan | driver fix | clk qcom gcc-sm6125 | yes | Same `.parent` as mmcc-msm8998/sdm660; closes the rare `camss_top_gdsc status stuck at 'on'` suspend warning. Untested on hardware. No Fixes: tag (tree history is shallow) |

## Upstream fix candidates after the table (added 2026-12-23, #232)

The table above stops at 0189. Later patches that are plain upstream bug
fixes get a line here.

- **0239 `pinctrl: qcom: sm6125: Fix SDC and UFS reset register offsets`**:
  upstream fix candidate (driver fix, pinctrl/qcom, upstreamable: yes, send
  as it is; `Fixes: 0c3ae641a27a`, the commit that added the driver, which
  already has the wrong values). The SDC_QDSD and UFS_RESET `ctl_reg`
  values were copied from downstream `pinctrl-trinket.c`, where they are
  relative to one 0x400000 base, but mainline adds them to a per-tile base:
  sdc2 0x58b000 -> 0x8b000 (south tile), sdc1 0x18d000 -> 0x8d000 and
  ufs_reset 0x190000 -> 0x90000 (west tile). Checked against downstream
  `pinctrl-trinket.c` (`reg = <0x400000 0xc00000>`, WEST 0x100000, SOUTH
  0x500000, so phys 0x58d000, 0x590000, 0x98b000) and `sm6125.dtsi`
  (tlmm `reg` west 0x500000, south 0x900000, east 0xd00000, 4 MiB each).
  Found from the p1223e boot oops (#232 comment 17340): sdc2 pointed 0x18b000
  bytes past the south mapping. **Images:** every image from p1223e2 on
  carries it (also `p1223q`, `811d181c4`); earlier images wrote the wrong
  registers for sdc1 and ufs_reset (and for sdc2, into whatever was mapped
  there). **Status 2026-12-23:** merged as PR 688; p1223e2 booted clean with
  it (#232 comment 17471), so the oops is gone on hardware. The SD card and
  eMMC pull/drive check of #232 comment 17340 is read-only item 670.

  | field | value |
  |---|---|
  | patch, kernel commit | 0239, `b14f2b7ae` (p1223e2), `811d181c4` (p1223q) |
  | subject | `pinctrl: qcom: sm6125: Fix SDC and UFS reset register offsets` |
  | Fixes | `0c3ae641a27a` ("drivers: qcom: pinctrl: Add pinctrl driver for sm6125", Martin Botka's V3 patch of 2021-05); verified against a full upstream history (`~/android/scratch-258/linux-blobless.git`): v5.14-rc1 |
  | Cc | `stable@vger.kernel.org` (a bug in a released driver: sdc2 access faults, sdc1 and ufs_reset hit the wrong block) |
  | maintainers (`scripts/get_maintainer.pl --nogit --nogit-fallback`, run 2026-12-23) | Bjorn Andersson, Bartosz Golaszewski (Qualcomm pinctrl), Linus Walleij (pin control); lists linux-arm-msm, linux-gpio |
  | applies to | every SM6125 board, not only doha: the wrong values are in the driver itself (`git show v7.4:drivers/pinctrl/qcom/pinctrl-sm6125.c`: line 1211 `UFS_RESET(ufs_reset, 0x190000)`, lines 1212-1213 `0x18d000`, lines 1216-1218 `0x58b000`). Any board whose sdhci-msm applies the sdc2 pinctrl state hits the same fault; the offsets were copied from the downstream trinket driver, where they are relative to one 0x400000 base, while mainline adds them to a per-tile base |
  | state upstream | still broken in v7.4 and in linux-next 20261221 (`742bc5bf1`, same three values) |

  **Checked lore/linux-next on 2026-12-23: no fix.** The kernel tree's
  `linux-next` at 20261221 still has the old values, and a web search of
  lore.kernel.org and the usual mirrors for the subject and for "sm6125 SDC
  UFS reset offsets" found no posting (only the same bug class fixed for
  sc7280 and sm8350, and an unrelated cleanup removing unused macros from
  some pinctrl drivers; recheck against that cleanup before sending, as it
  touches the same macros). The search engine is not lore's own search, so
  repeat `lore.kernel.org/all/?q=sm6125+pinctrl` by hand right before a send.

  **Recommendation: send alone, early, as a single fix.** It is independent
  of every other patch in this table (one file, six values, no binding, no
  new driver), a fix is reviewed faster than a series, and it carries a
  `Cc: stable`, so it should not wait for the DT and driver series. The
  precondition "after item 670's boot proves sdc2 no longer oopses" is met
  as far as the oops goes (p1223e2, c17471); wait only for item 670's
  read-only pinconf check if the owner wants the pull and drive values
  confirmed in the message. The owner decides whether and when to send; the
  #258 series prep stays frozen (c13240), this is a table row only.
