> This file is the #221 camera and video research (written before the
> Venus work). Its Venus section (7) predates #223's hardware result; see
> `VIDEO.md` for what was built and tested. The camera part is being built
> since #239: section 3.5 has what exists and corrects section 3, section
> 3.6 is how to try it on the phone, section 3.7 has the first run (the
> front camera gives good RAW frames at 30 fps), and section 3.8 the fixes
> after a review. Section 6.1 is the Android side: the camera HAL. The rear
> main camera (#347) is in the last section, "C4".

# Mainline camera and video (M12): what it would take (#221)

Research, 2026-12-13. Read-only: nothing flashed, no repo touched. Labels:
**observed** (seen on the device or in our own captures), **source** (read
in a file), **guess** (inference). Effort scale as in ANDROID-USERSPACE.md
section 9: S <= 2 days, M ~ 1 week, L several weeks, XL months.

Trees read: downstream `~/android/doha-kernel` (4.14 lts), mainline
`~/android/doha-mainline-kernel` (v7.4, 2026-12-20), LineageOS
`~/android/doha-24.0` (`out/target/product/amogus_doha/vendor/...`).

## 1. Summary

| Layer | State on mainline | Effort |
|---|---|---|
| CAMSS for SM6125 | No binding/node. But SM6125's camera IP generation is identical to SDM660/630, which mainline already supports (`qcom,sdm660-camss`). | M (resources + DT), L to first good frame |
| Sensor drivers (4) | None of the four exists upstream. Actuator: DW9767 is close to the upstream dw9768 driver (guess). | L per sensor (S5K2X5 first, groundwork exists) |
| Image processing | libcamera software ISP exists and works on Qualcomm (slow-ish). Android: libcamera has a HAL3 adapter; others run it on Qualcomm phones too (section 6), ours is in section 6.1. | L (integration) + XL if quality matters |
| Venus (video) | No SM6125 data. sm6115/qcm2290 is the closest; clock controller (videocc) is missing. | M |
| Total | | XL (months), almost all of it in sensors + HAL |

Recommendation: section 8. Short form: do Venus first (cheap, visible),
then CAMSS + front camera RAW as the first camera milestone; leave the
Android HAL and the other three sensors until that works.

## 2. Cameras and sensors (doha, checked on XT2019-1 only)

Variant note: only XT2019-1 units (our test unit `<test-unit>`, and the
Himax unit read-only) were available. Per `camera-stack.md`
("Sensors per variant"), the ROM ships ONE config for every board
revision: `camera_config_doha.xml`, selected by build prop
`persist.vendor.camera.customer.config` (source, camera-stack.md). The
config has no second-source entries for doha, so no other module is probed.
Whether an XT2019-2 or another SKU uses other sensors cannot be derived
from files (guess: same). Sibling Motorola devices (sofia, sofiar, sofiap,
rav) use other sensors (ov16e10, ov16a1q, ov02a, s5k4h7, ov8856); not doha.

Source of the table: `out/target/product/amogus_doha/vendor/etc/camera/camera_config_doha.xml`
(sensor/actuator/EEPROM/flash names, lens info), vendor libs under
`vendor/motorola/amogus/proprietary/vendor/lib/` (`libmmcamera_mot_*`,
`libactuator_mot_dw9767.so`), DT
`~/android/doha-kernel/arch/arm64/boot/dts/qcom/trinket-doha-camera-overlay.dtsi`
(lines 261-620). The four sensor subdevs are observed on a running unit
(camera-stack.md): `mot_s5kgm1sp_doha`, `mot_s5k2x5sp`, `mot_s5k5e9`,
`mot_ov16885`.

| Slot | Role | Sensor (lib name) | CSIPHY/CSID, CCI master, mount | Actuator | Flash | Mainline sensor driver |
|---|---|---|---|---|---|---|
| 0 | rear main | Samsung S5KGM1 (`mot_s5kgm1sp_doha`), 48 MP class, f/1.7 4.71 mm | 0/0, master 0, 90 deg, lanes 4 (mask 0x1f) | DW9767 (`mot_dw9767`) | PMI632 | none. Nearest: `s5kjn1.c`, `s5k3m5.c` (different sensors) |
| 1 | front | Samsung S5K2X5 (`mot_s5k2x5sp`), 25 MP class, f/2.0 3.81 mm | 2/2, master 1, 270 deg | none | none | none |
| 2 | rear depth (BACK_AUX) | Samsung S5K5E9 (`mot_s5k5e9`), 5 MP, f/2.2 1.98 mm | 1/1, master 1, 90 deg | none | none | none (`s5k5baf.c` is another part) |
| 3 | rear ultra-wide / video (BACK_AUX) | OmniVision OV16885 (`mot_ov16885`), 16 MP, f/2.2 2.24 mm | 2/2, master 0, 0 deg | none | PMI632 | none |
| - | laser AF | ST VL53L0 per DT (`stmvl53l0@29`), VL53L1 per blobs, AP I2C `0x29` on `qupv3_se3_i2c`, not CCI | | | | `drivers/iio/proximity/vl53l0x-i2c.c`, `vl53l1x-i2c.c` exist; see SENSORS.md |

Notes.
- source: The downstream DT names no sensor and no I2C address; the sensor
  libraries carry them (camera-stack.md "Kernel DT"). Front sensor: slave
  address 0x20 (8-bit), CCI custom I2C mode (camera-raw.md:212-215, observed
  via ioctl trace). Other sensors' addresses are not yet recorded; they
  have to come from the same ioctl-trace method (#127) or from `strings`
  on the sensor libs (no disassembly needed).
- source: Front and ultra-wide both use CSIPHY/CSID 2 (shared PHY; the
  front sensor sits behind a mux, GPIO `CAM_MIPI_SEL`, tlmm 27 in the DT
  `qcom,gpio-custom1`; lines 335-340 of the overlay). A mainline DT must
  model that mux (gpio-controlled), otherwise slot 1 and 3 cannot work.
- source: Per-sensor supplies are GPIO-switched LDO enables (AVDD, DVDD,
  AF) plus `cam_vio` = L12A 1.8 V; MCLK0..3 from GCC (24 MHz). On mainline
  these become `gpio-regulator`/fixed-regulator nodes. Exact GPIO numbers:
  rear 34/48/47/49/45, front 35/42/49/45/27, depth 36/46/132/84, video
  44/41/132/84/27 (overlay lines 273-600). Note tlmm 49, 45, 27 and 132/84
  are shared between slots (shared AVDD/DVDD rails): guess, needs a schematic.
- source: There is one DW9767 actuator (CCI master 0) and one flash (PMI632
  flash/torch/switch). There is no OIS node (camera-stack.md).
- observed: Per-module EEPROMs (4) hold calibration (lens shading, AF
  limits, dual-camera). The software ISP does not need them; they are
  optional quality data.
- Mainline drivers: `drivers/media/i2c` has dw9714, dw9719, dw9768
  (compatibles `dongwoon,dw9768`, `giantec,gt9769`: dw9768.c:531-532), ak7375.
  guess: the DW9767 differs only slightly from the DW9768 (same vendor
  family, VCM driver) and may work with the dw9768 driver plus a
  compatible/quirk; needs its datasheet or a register trace.
  Flash: `drivers/leds/flash/leds-qcom-flash.c` exists; PMI632 support in
  our tree is a separate item (PMI632-CHARGER.md:421 mentions the
  flash interlock).
- Marketing names (48 MP main, 16 MP ultra-wide, 5 MP depth, 25 MP front)
  come from outside the tree (camera-stack.md says so too).

## 3. CAMSS for SM6125

### 3.1 What exists upstream (source, `drivers/media/platform/qcom/camss/camss.c`)

Compatibles at camss.c:5813-5825: qcm2290, sa8775p, sc7280, sc8280xp,
**sdm660**, sdm670, sdm845, sm6150, sm6350, sm8250, sm8550, sm8650 (and more).
No sm6125, no sm6115 compatible of its own (sm6115 would use qcm2290).
`camss.c:5666-5675` is `sdm660_resources`: `CAMSS_660`, `csid_ops_4_7`
(CSID `csid-v5.0`/gen 4.7), ISPIF resource `ispif_res_660`, VFE
(`vfe_res_660`, VFE 4.8), CSIPHY 3-phase 1.0 (`camss-csiphy-3ph-1-0.c`).
Files: `camss-csid-4-7.c`, `camss-ispif.c`, `camss-vfe-4-8.c`,
`camss-csiphy-3ph-1-0.c`. The sdm630 DT node exists:
`arch/arm64/boot/dts/qcom/sdm630.dtsi:2026` (`qcom,sdm660-camss`) with
the CCI at `sdm630.dtsi:2175` (`qcom,msm8996-cci`).
Binding: `Documentation/devicetree/bindings/media/qcom,sdm660-camss.yaml`
(42 clocks).

### 3.2 Which upstream SoC is closest (source)

Downstream trinket (SM6125) camera DT `trinket-camera.dtsi`:
- CSIPHY `qcom,csiphy-v3.5` (lines 27, 58, 89), 3 PHYs at 0x1628000,
  0x1629000, 0x162a000.
- CSID `qcom,csid-v5.0` (lines 120-222), 4 CSIDs at 0x5c30000 + n*0x400.
- ISPIF `qcom,ispif-v3.0` (line 368), 0x5c31000.
- VFE `qcom,vfe48` x2 (lines 448, 526), 0x5c10000 and 0x5c14000.
- CCI `qcom,cci` 0x5c0c000, CPP, JPEG, JPEG DMA at 0x5c1c000/0x5ca0000.
Downstream SDM660 `sdm660-camera.dtsi` uses the same strings (csiphy-v3.5,
csid-v5.0, ispif-v3.0, vfe48). The SDM660 mainline cover letter (lore,
Angelo Del Regno 2020) names the hardware "3x CSI PHY 3-Phase v1.0, 4x CSID
v5.0, 2x ISPIF v3.0, 2x VFE 4.8"
(https://lore.kernel.org/lkml/20201018125237.16717-1-kholk11@gmail.com/).
So SM6125 is an **SDM660-generation CAMSS** (4 CSID, ISPIF, VFE 4.8),
not the QCM2290/SM6115 one.
Not SM6115/QCM2290: those use CSID 340/VFE 340 (Spectra 520 era, ticket
series by Loic Poulain, `camss-csid-340.c`, `camss-vfe-340.c`; and SM6115 has
no ISPIF). (https://lwn.net/Articles/1018052/ and lore series
"Add CAMSS support for qcm2290".) The task brief guessed SM6115/QCM2290;
that guess does not hold, SDM660 is the model.

### 3.3 What differs / what must be written (guess unless noted)

1. `sm6125_resources` in camss.c: copy of `sdm660_resources` with SM6125
   clock names and rates (rates from downstream `trinket-camera.dtsi`).
   Binding `qcom,sm6125-camss.yaml`. Effort S-M.
2. Base addresses differ (source): SDM660 camss at 0xca00020/0xca30000,
   CCI 0xca0c000; SM6125 at 0x5c00000 region (`msm-cam` reg `0x5c00000`,
   trinket-camera.dtsi:17), CSIPHY at 0x1628000-0x162a000 (SM6125 has the
   PHYs outside the camss block; check against sdm660's
   `0x0ca34000`..). The CSIPHY clock-mux and ISPIF reg-names have to be
   mapped to what camss.c expects.
3. Clocks: source: `drivers/clk/qcom/gcc-sm6125.c` already has the CAMSS
   clocks (81 `CAMSS` references, `GCC_CAMSS_CCI_*`, `CSI0..3`, `CPHY_CSID*`,
   `MCLK0` ..., `VFE0/1`, `TOP_AHB`) and GDSCs `camss_top/vfe0/vfe1`
   (gcc-sm6125.c:3784-3858). No camera clock controller is needed. That is a
   large saving over e.g. SM6350/SDM845 which need camcc.
4. IOMMU: SM6125 camera has SMMU context banks (`vfe`, `jpeg`, `cpp`...,
   trinket-camera.dtsi:255-280, `msm-arm-smmu-trinket.dtsi`). Stream IDs
   must go into `iommus` (SDM660 CAMSS node has none, since its VFE
   goes through its own mmss SMMU; SM6125's goes through apps_smmu). guess;
   this is the likeliest source of first-frame trouble (an SMMU fault
   instead of image data).
5. Interconnect: `INTERCONNECT.md:74,206` says VFE is "bypass" and there are
   no camera consumers yet. Mainline camss for sdm660 has no ICC; fine.
6. CSIPHY settle count / lane mapping: front sensor uses
   `settle_cnt` 14, lane assign 0x4320, mask 0x1f, 4 lanes (camera-raw.md:
   386-392, observed). The sdm660 csiphy driver computes settle from pixel
   rate; compare against these values.
7. DT: CCI node (`qcom,msm8996-cci`, two masters, pin states from the
   overlay's CAM_* pinctrl), camss node, 4 sensors, actuator, flash.
   MCLK pinctrl (tlmm 34/35/36/44).
8. CPP (post-processor) and JPEG HW: no mainline drivers at all for
   SDM660-gen CPP or JPEG. Not needed for RAW + softISP; the JPEG
   encode is then software. Skip (guess: acceptable).

CAMSS verdict: M for the resource table + binding + DT, plus L of bring-up
risk (SMMU, regulators, PHY). Upstreaming a new SoC is a plus: AngeloGioacchino
did SDM660, Fairphone folks did SM6350 (https://lwn.net/Articles/1043258/).

### 3.4 Variant note
CAMSS is silicon, identical across variants. Sensor fit is what can vary.

### 3.5 What was built, and what section 3 had wrong (#239, 2026-12-17)

Kernel patches 0151-0169 (0168 and 0169 are for libcamera: pixel array and
crop rectangles, frame sync events). It works on the phone (sections 3.7 and 3.8). Labels:
**source** (compared line by line with the vendor kernel), **guess**.

The claim of 3.2 holds (source): the CSIPHY lane settings, the CSID, ISPIF
and VFE register offsets, the lane numbering and the VBIF settings of
SM6125 are those of SDM660. The claim that "mainline already supports" it
does not: in v7.4 the SDM660 code path can't stream, because
`camss_probe()` doesn't allocate the ISPIF for `CAMSS_660` and the CSIPHY
clock mux isn't mapped. Patch 0151 fixes both.

What differs from SDM660 (source):

| | SDM660 | SM6125 |
|---|---|---|
| Registers | 0xca00000, CSIPHY 0xc824000 | 0x5c00000, CSIPHY 0x1628000 |
| Interrupts | CSID 296-299, CSIPHY 78-80, ISPIF 309, VFE 314/315 | 208-211, 72-74, 212, 214/215 |
| CCI | SPI 295 | SPI 207, GPIO 37-40 |
| Clocks | MMCC, 42 | GCC, 41; the CSIPHYs have a clock of their own besides the timer |
| Power domains | the VFE GDSCs are children of the top one | no parent in `gcc-sm6125`: the driver must switch the top one on first (0152) and it must be listed |
| VDD_CX | no vote | needed: nominal for 320 MHz CSIPHY and 480 MHz VFE (`required-opps`, domain `cx`) |
| VFE QoS / danger-safe | 0xaaa5aaa5... / 0xcccc1111 | 0xfff8fff8 / 0xcccc0011 |
| IOMMU | MMSS SMMU, four streams | apps SMMU, 0x420 and 0x421 mask 0x2 |
| Bus votes | none | VFE to DDR, CPU to camera registers |
| CSI supply | | L18A, shared with the DSI PHY |

So 3.3 item 2 was wrong about the PHYs (SDM660 has them outside the block
too), item 4 about SDM660 having no `iommus`, and item 5 about the
interconnect not mattering. Item 6: downstream's lanes 0, 2, 3, 4 are
mainline's `data-lanes = <0 1 2 3>`; slot 1 is the clock lane.

The pieces:

- `qcom,sm6125-camss` and `qcom,sm6125-cci`, with bindings.
- `s5k2x5.c`: chip ID check (0x2185), the power sequence of #127, one mode
  (2880x2160 RAW10 GRBG, 30 fps), exposure, analogue gain, vertical blanking,
  test pattern. Its tables are in `s5k2x5-regs.h`, patch 0158: settings as observed
  on the I2C bus, meaning mostly unknown (published by decision of the port's author,
  2027-01-01; `camera-raw.md` itself stays private). The sensor's code is in a firmware
  file (3.9). The one write to the sensor's OTP control range is
  left out.
- The front camera in doha's device tree, nodes disabled.
- `motorola-doha-camera.ko`, which enables them. An enabled node without a
  driver would hold back the interconnect's `sync_state` for good
  (`INTERCONNECT.md`), and an enabled one with a bad driver could hang
  every boot. No image ships the modules.

Guesses from before the first run (section 3.7 has the answers):

1. **Link frequency 750 MHz**, from the PLL settings. The PLL formula of the
   related S5KJN1 gives twice that, which a D-PHY can't do; the stock
   software names a pixel clock that fits neither. It only sets the settle
   time here: the clock rates listed are fixed to what the vendor kernel
   uses. With 750 MHz the settle count is 17, downstream used 14. If
   frames don't come or have CRC errors, try other values in the device tree
   and driver together.
2. The stream IDs reach the right context (SMMU faults otherwise).
3. Nothing else needs a clock or a vote that we don't know about.
4. The test pattern register 0x0600 (it works on the S5KJN1).
5. Gain code 0x20 is 1x.

### 3.6 Trying it on the phone

Boot an Android test image built from the same kernel output folder as the
modules. `push` compares the running kernel's build ID with the one
`mainline/build.sh` stored next to the modules and refuses others
(`FORCE=1` overrides). After a change in a module, run
`ANDROID=1 KOUT=... mainline/build.sh camera`: it leaves the kernel alone, so
the modules keep matching the image. Then, from `mainline/camera/`:

```
./camera-host.sh push
./camera-host.sh load       # nothing touches the hardware yet
./camera-host.sh state      # clocks and domains before
./camera-host.sh cci        # enables the CCI, reads the chip ID
./camera-host.sh camss      # probes CAMSS, no register access yet
./camera-host.sh setup      # media graph
./camera-host.sh capture 5  # powers CAMSS and streams
./camera-host.sh pull /tmp/cam
./camera-host.sh tpg 0      # CSID0's test generator, needs no sensor
```

Each step ends with `ok:` or `FAILED:` and writes its name to the kernel
log first, so pstore shows how far a hang got. Load order:
`mainline/camera/modules.txt`.

Where a hang is most likely, worst first:

1. `cci`: the CCI's version register is the first access to the camera
   block (0x5c0c000). It hangs if the top GDSC or an AHB clock is off.
2. `capture`: starting the stream (not opening the node) powers the CSIPHY,
   CSID, ISPIF and VFE in turn and resets each. A missing reset interrupt gives a timeout
   message, not a hang.
3. Starting the stream: an SMMU fault is logged, the frames stay empty.
4. `rmmod` of `i2c-qcom-cci` before patch 0166: it wrote a register with the
   clocks and power domain off. With it the unload works (section 3.8).
   Unloading the sensor driver or CAMSS wasn't tried, so reboot instead.
   `motorola-doha-camera` can't be unloaded.

`media-ctl` and `v4l2-ctl` are static arm64 builds of v4l-utils 1.30.1, in
`~/doha/mainline/camera-tools/` (`build.sh` there rebuilds them). `raw10.py`
prints a histogram and writes a debayered PNG for each frame; it was checked
against the lit-room frame of #127.

### 3.7 First run: it works (#239, 2026-12-17)

Image `p1221l-enforcing-adbkey`, test unit (XT2019-1), two boots, no hang.
Logs and frames: `~/doha/mainline/logs/p1221l/` (not
published). All of this is **observed**.

| Step | Result |
|---|---|
| `cci` | chip ID 0x2185 at the first try |
| `camss`, `setup` | `/dev/media0` with the sensor |
| `capture`, first try | `Failed to power up pipeline: -22`, no frames: see below |
| `capture 5`, with patch 0162 | 5 frames, 38880000 bytes, 29.98 fps, no SMMU fault |
| Dim room, default settings | median 70, black level 64, noise between frames 1.7 (standard deviation) |
| Blanking 8610, exposure 10760, gain 512 | a clear, sharp picture, partly overexposed (17% saturated), 12.5 fps as calculated (8610 + 2160 lines) |
| 60 frames | 29.98 fps; the last one has sequence number 59, so none was dropped |
| 10 times start and stop, 10 frames each | all complete, about 30 fps, no kernel message; CAMSS is suspended and its GDSCs are off afterwards |
| Sound and Wi-Fi afterwards | work: the amplifier's voltage sense shows a quiet 1 kHz tone (also while the camera streams) and nothing when a silent one is played; Wi-Fi off, on and scan |

**The fix** (patch 0162): `csid_set_power()` first powers the VFE with the
CSID's own number. There are four CSIDs and two VFEs, and for CSID2 that
returned -EINVAL. The same goes for SDM660 upstream. The trace events `clk`
and `rpm` showed it: the CSIPHY came up, and then nothing of the CSID.

The guesses of section 3.5:

1. **Link frequency 750 MHz: good enough.** A PN9 test pattern frame has
   no wrong bit in 6.2 million pixels (each must follow from the one
   before it), so the settle count of 17 is fine. The real frequency is not
   measured.
2. Stream IDs: right, no SMMU fault.
3. No clock or vote is missing for this path. Not tried: the PIX line, the
   other PHYs, CSID3, and suspend with a stream running (VFE1, CSID0 and
   CSID1: section 3.8).
4. Test pattern register 0x0600: works. 2 gives colour bars, 3 fading
   bars, 4 PN9. 1 (solid colour) gives black, as the colours aren't set.
   The bars' colours confirm the GRBG order.
5. Gain code 0x20 is 1x, the gain is code / 32: from 32 to 64 to 128 the
   signal above black goes 17.5, 34.8, 69.4. Exposure is linear as well.

The first frame of a stream can be brighter than the rest, seen with the
long exposure; software should skip it.

Not tested: other units, other doha variants.

Next: the ultra-wide camera's half of the shared PHY switch (it needs a real
mux instead of a pin state), libcamera's software ISP (step C3 in section 8),
and loading the modules at boot once the camera is used by something.

### 3.8 Fixes after the review (#239, 2026-12-17)

Image `p1221l-enforcing-adbkey` again, with new modules, one boot of 12
minutes, no hang, no oops, no SMMU fault. Logs:
`~/doha/mainline/logs/p1221l-fix/`.

| Patch | What was wrong (source) | Test (observed) |
|---|---|---|
| 0164 | `ispif_reset()` switches both VFE domains on and off, but `camss-vfe.c` kept one link pointer without a count: with a VFE already on, its last user passed NULL to `device_link_del()`. Always with CSID0/1, with CSID2 when another line of the VFE streams | see below; the old modules were not run in this state |
| 0165 | 0162 also let a CSID without a VFE succeed on SoCs where it is part of one | builds; CSID2 still works. Other SoCs not tested |
| 0166 | `cci_remove()` halted the CCI without resuming it | `rmmod i2c_qcom_cci` with the CCI suspended and the top GDSC off: returns 0, no timeout, clocks and GDSC off afterwards |
| 0167 | comment only: what system sleep does to a stream | not tested |

**Second user of a VFE** (0164). A second, unlinked line (`msm_vfe0_video1`
or `msm_vfe1_video0`) streams without getting a frame while the front
camera starts and stops. Opening the node isn't enough: CAMSS powers up at
STREAMON. Five rounds for each of the two nodes, each in three orders: the
second stream starts first and stops last, starts later and stops last,
starts first and stops first. All 30 captures were complete. As long as
the second stream ran, the domain of its VFE stayed on, and after each
round both VFE domains were off. Each stop of the
second stream logs `VFE sof timeout` and `VFE reg update timeout`, as no
frame ever comes. One of the 30 captures had a gap of about a second (22.6
instead of 30 fps), in an order where the other line of the same VFE was
stopped meanwhile. The length fits those two timeouts; the cause wasn't
looked into.

**CSID test generator.** CSIDs of this generation have one that needs no
sensor or PHY. `camera-host.sh tpg CSID [VFE]` takes five 1920x1080 RAW10
frames of it. CSID0 to VFE0, CSID1 to VFE0 and CSID1 to VFE1 each gave five
identical frames in which every byte of a line is one more than the one
before it, as pattern 1 should. So for the rear and the depth camera
everything behind the PHY works; CSIPHY0, CSIPHY1 and the sensors are
untested.

**Front camera.** 5 and 60 frames and 10 starts and stops of 10 frames, all
complete. Streams to `/dev/null` ran at 29.96-29.99 fps. Some written to
`/data` missed a frame: in the 5 frame run the gap (67 ms) came when the four
buffers were used up, probably because `v4l2-ctl` was still writing. The
sequence number doesn't show that: CAMSS only counts frames it delivers. So
judge the frame rate with `--stream-to=/dev/null`.

**Suspend while streaming.** Not tested: the test image stays awake on USB.
From the code: the sensor is powered off in suspend and is in standby
afterwards, so a stream gives no more frames until userspace stops and starts
it. imx355 and ov08x40 do the same, and the driver keeps it that way
(0167).

### 3.9 Samsung's code is not in the drivers (#87, 2027-01-01)

Both sensors have a processor of their own, and the stock software sends it code
at each start: four blocks for the front one (224, 5536, 1144 and 3848 bytes), one
of 1260 bytes for the rear one. The register tables had them as writes to 0x6f12.
The owner decided that our sources don't carry that code, as they go to GitHub.
Tested on the test unit that day with two modules that could leave blocks out:

| | Without the code | Now |
|---|---|---|
| Rear, S5KGM1 | works in both modes: 19 starts, all frames complete, 30 and 60 fps, test patterns bit-identical, brightness and noise the same | left out. A start is 0.15 to 0.4 s faster |
| Front, S5K2X5 | no frame at all, also with only one block left out, and with 22 other settings tried | loaded from `/vendor/firmware/s5k2x5.bin` (`FIRMWARE.md`) |

- The settings stay in the tables, in the same order. In the front table
  `S5K2X5_FW_CODE` marks where a block goes. The host test
  `mainline/tests/s5k2x5-fw-test.sh` runs the driver's own start code: with the
  file, all 6081 steps (writes and waits) are the same as with the code in the
  table. The rear tables lost exactly the 630 writes of the block.
- s5k5baf.c is the example in mainline for a sensor whose code comes from a file.
- **A start that fails** has to leave the other camera alone. CAMSS didn't do
  that: it starts the VFE, ISPIF, CSID and CSIPHY before the sensor and left them
  running when the sensor refused, so the next start through the same VFE line
  would have done nothing but give a kernel warning. Found by reading, fixed in
  patch 0307. It stops them as after a normal stream, which takes up to a second
  and logs `VFE sof timeout`.

**Works on the test unit** (p1263, 2027-01-01): photos 3 of 3 with each camera,
6 of 6 switches, 1080p video with both (rear 18.4 fps, front 26.5), no camera
fault in the log. With an empty file instead of `s5k2x5.bin` the front camera stops
with an error (the camera app shows a black preview and no message), the rear one
works right after (0307), and the front one again once the file is back, without a
restart. Not tested: another unit, and sleep with the camera open.

## 4. Existing groundwork (observed)
#127: RAW10 from the S5K2X5 on 4.14 without Qualcomm libs
(`docs/clean-room/camera-raw.md`, which is private and not in this
repository; `camraw` in qcom-open-daemons#8):
output 2880 wide, `V4L2_PIX_FMT_SGBRG10` capture format reported by the
driver (camera-raw.md:344, GRBG per the ticket), CCI addr 0x20, MCLK 24 MHz,
register init lists (camera-raw.md:297-321, 650-705). Sensor knowledge
carries over to a V4L2 sensor driver; the camera_v2 plumbing does not.

## 5. Sensor drivers: what each needs (guess unless noted)

Each driver: register init lists per mode, power sequence, exposure/gain
controls, test pattern, lane config. None of the four has an upstream
driver (checked `drivers/media/i2c`, `grep` of the tree for s5k2x5,
s5kgm1, ov16885, s5k5e9 found nothing).
- S5K2X5 (front): register lists already captured (camera-raw.md). Bayer
  order, mode 2880 wide. Effort M-L. Best first target.
- S5K5E9 (depth, 5 MP): simple, widely documented in other drivers (Samsung
  5E-class). M. Little user value (depth only).
- OV16885 (16 MP ultra-wide): OmniVision, no public datasheet; init list
  only from the vendor library (reverse engineering needed). L.
- S5KGM1 (48 MP main, quad-Bayer): the key camera; large init tables, PDAF
  (not needed for a first version), remosaic modes. L-XL. Binning to 12 MP
  is the usable first mode.
- Reverse engineering method: strace-like ioctl capture of the stock HAL's
  sensor init (as done in #127) or `strings`/table extraction from
  `libmmcamera_mot_*.so`. Clean-room constraint (layer-2 interface
  description) applies, same as the existing camera-raw.md workflow.
- Actuator DW9767: try dw9768.c (S); EEPROM: nvmem `at24`-like generic
  (S) if needed.

Effort total sensors: L-XL (several weeks per sensor, parallelisable only
with more hardware access).

## 6. Image processing: libcamera softISP and the Android HAL

Sources (web, secondary): FOSDEM 2026 libcamera softISP slides
(https://fosdem.org/2026/events/attachments/TKSK3G-libcamera-softisp/slides/263009/libcamera_r0fvfbu.pdf,
search snippet; the PDF itself is not fetchable: 2026-12-25 `curl` and
WebFetch got 404 from fosdem.org and archive.fosdem.org. The talk's auto
transcript, https://ftp.fau.de/fosdem/2026/ud2120/TKSK3G-libcamera-softisp.vtt,
was read instead, see below) say the CPU softISP is upstream
with AWB, AGC and gamma, and "works on all tested Qualcomm platforms",
too heavy for low-end ARM (TI AM64x, i.MX8M); a GPU softISP is in
development (OnePlus 6 / SDM845 listed as tested with the GPU path).
Ideas on Board / Linaro, "Qualcomm's very first open ISP driver"
(https://ideasonboard.com/news/qualcomm-first-open-isp-driver): softISP
described as the stop-gap, with raw capture + software processing;
Qualcomm's own OPE (offline engine) series exists for newer SoCs
(not SDM660-gen).
postmarketOS: Fairphone 6 main camera works with mainline qcom-camss +
libcamera softISP (https://byteiota.com/fairphone-6-postmarketos-camera-works-no-blobs-needed/,
secondary blog). OnePlus 6: libcamera 0.3 softISP running by default; "image
quality and performance not quite where we want them" (Mobian
qcom-support issue 7,
https://salsa.debian.org/Mobian-team/devices/qcom-support/-/issues/7).
Early (Dec 2023) number: ~0.45 fps on an early build; roughly +50% from
later debayer optimisations (https://lists.libcamera.org/pipermail/libcamera-devel/2023-December/039745.html).
I found no current fps/CPU numbers for a mid-range phone; assume preview
at reduced resolution (e.g. 1080p binned) is possible and full-res stills
are slow (guess). SM6125 CPU is an 8-core Kryo 260 (4 performance + 4 efficiency cores, up to
2 GHz; Qualcomm, https://www.qualcomm.com/smartphones/products/6-series/snapdragon-665-mobile-platform),
semi-custom Cortex-A73 (Gold) and Cortex-A53 (Silver) cores (WikiChip,
https://en.wikichip.org/wiki/SM6125; Android Authority,
https://www.androidauthority.com/qualcomm-snapdragon-730-665-972231/; the
Qualcomm page itself does not name the Cortex cores), weaker than SDM845.
Our tree agrees: `sm6125.dtsi` has eight `qcom,kryo260` cpu nodes and no
`arm,cortex-a*` string. The device's `TARGET_CPU_VARIANT := cortex-a73`
(`BoardConfig.mk`) is the AOSP name for the same cores.

FOSDEM talk, read from its transcript (2026-12-25, #239): it gives no
fps table. Numbers it does say: CPU softISP "six FPS" on a Raspberry Pi
3-class board (sensor 30 fps capable), "cannot get 30 frames per second"
with the CPU ISP on a Qualcomm Kona (SM8250) dev board, a GPU softISP "runs
really, really fast in comparison" (no figure). Transcript is auto-generated,
so sensor names are garbled. Nothing on A53/A73-class phones: our measured
5-30 fps below stays the only number for SM6125. The only GPU figure found is
a libcamera patch cover letter ("15x" debayer with CCM on, Qualcomm RB5 /
IMX512; https://patchwork.libcamera.org/cover/25124/), not from the slides.

Android HAL: libcamera ships an Android camera HAL3 adaptation layer.
**Corrected 2026-12-17**: this section said nobody was known to run it on a
Qualcomm phone. It does run: raspberry-vanilla has it behind the AIDL
camera provider on Android 17 (Raspberry Pi), and the mainline work for the
Pixel 4a (sunfish, SM7150) uses the same code with CAMSS and the software
ISP (source: both repositories; sections 6.1 and 6.2).
Alternative without the HAL: none for Android apps (they need the camera2
HAL). A linux-only validation path (`cam`, `qcam` in the base system) is
enough for the first milestones.

Quality/CPU verdict: usable (slow) for stills and a low-res preview;
no 3A beyond basic AWB/AGC, no autofocus logic for the VCM (libcamera AF
algorithm is not in softISP, guess), no lens shading from the EEPROMs unless
added. Do not promise 4K video or HDR.

### 6.1 The front camera in Android (#239)

Built 2026-12-17 (image `p1221n`; `p1221m` before the review had no camera,
its provider could not register); first run on the phone and fixes in 6.1.1. Labels as above; what was
measured on the PC says so.

```
camera app -> camera service (permission, privacy indicator)
  -> provider service, AIDL V1 ("libcamera/0"), user cameraserver
    -> camera.libcamera.so: camera3 HAL: YUV scaling, JPEG
      -> libcamera.so: simple pipeline, software ISP on 2 CPU threads
         + ipa_softisp.so: exposure, gain, white balance
        -> CAMSS /dev/video2.., /dev/media0, /dev/v4l-subdev*
```

Where the code comes from: `raspberry-vanilla/android_external_libcamera`
(pinned in `userspace/pins.txt`; libcamera 0.8.0, LGPL-2.1-or-later, with
the AIDL provider from AOSP, Apache-2.0) and the patches in
`mainline/android/camera/patches/`. 0001 updates the parts we build to the
upstream version that was measured on the phone, 0002-0008 are from the
Pixel 4a work (their authors are in the patches), and 0009-0026 are ours
(0014-0018: fixes after the review, 0019-0022: after the first phone test,
see 6.1.1, 0023-0025: after the review of those, see 6.1.2, 0026: the
photo/video switch fault of 6.1.3). `build.sh
sync` puts it all into `device/motorola/amogus_doha_mainline-camera`. The
generated files (0013) come from libcamera's meson build.

**Turning it off.** `adb root; adb shell setprop persist.vendor.doha.camera 0`
and a reboot: no camera module is loaded any more, and Android has no
camera. `1` turns it on again, at once. On by default. The property is in
`/data`, so a wipe turns the camera on again. `androidboot.doha.camera=0` on
the kernel command line always keeps it off: build the image with it in
`CMDLINE_EXTRA`, or put it in the header of `boot.img` (a command line of at
most 511 bytes; `container-build.sh` checks that).

**Start.** `doha-camera` (rootdir/camera) runs when Android has booted:
it checks the build ID of the kernel against the modules' one, loads them,
switches on the CCI, waits for the sensor, switches on CAMSS, and then init
starts the provider. Each step is in the kernel log (`doha-camera:`).

Before the first module, `doha-camera` writes the marker
`/data/vendor/doha_camera/loading`, checks that it is on the disk (else it
stops), and removes it when the provider has run for 60 s without a restart.
The marker counts the attempts without such a good run (#347): a hang or other
restart, a step that failed, or a provider that stops or doesn't start in that
minute (not started again in that boot). The next boot tries again. After three
in a row the camera stays off (`vendor.doha.camera.state` is `blocked`), and it
gets one more attempt after an update (another `ro.vendor.build.date.utc`) or
after ten blocked boots, so no root is needed; `rm` the marker as root and
reboot to try at once. A good run resets the count, and switching the phone off
after `ready` isn't counted.
Not caught: a hang after that minute, e.g. in a later recording, and a wipe of
`/data` (also by `doha_return.sh`) removes the marker. The kernel command line
is for those.

**What the pictures show.** The software ISP makes one picture per frame,
and the HAL makes all streams of an app from it:

| App asks for | Source | View |
|---|---|---|
| no photo or video above 1440x1080 (previews up to 1920x1440 count as small) | the whole frame binned 2x2 to 1440x1080 (previews scaled up from it) | the whole view |
| a photo above 1440x1080 | full 2872x2160 for the requests with that photo, binned for the others | the whole view |
| a video (or other non-preview stream) above 1440x1080, no large photo | 1:1 from the middle, the size of the largest stream, e.g. 1920x1200 | 2/3 of the width, about half of the height |

A stream with another shape than 4:3 is cropped, not squashed. So a 1080p
video is sharper but shows less: the view can jump when an app goes from
photo to a 1080p video. The sensor itself only runs its 2880x2160 mode, so
photos are 6 MP. AE keeps frames at 33.3 ms at most (30 fps) if the app's
range reaches 30 fps, and raises the gain instead (0022); a range entirely
under 30 fps, e.g. [10, 24], is kept as the app set it (0024). The results'
crop region is the part of the sensor's view the picture shows (0025).

Speed: with libcamera's software ISP on two little cores, a 1:1 1080p crop
and a 1440x1080 one ran at 30 fps on the phone; recorded full size frames
took 68 ms each (observed 2026-12-17, with libcamera's test programs). On a PC
the binned picture takes 5.0 ms of CPU time, the 1080p crop 5.5 ms and the
full one 16.5 ms, so the preview should also reach 30 fps, less what the HAL's
scaling costs, and a photo holds it up for a few frames (guess). The NEON
code gives the same bytes as the plain C++ (checked with qemu, 60 recorded
frames), and the HAL's cropping and scaling was checked with the phone's
libyuv under qemu.

**Access.** The nodes are `camera_device`, which the platform policy gives to
camera HALs only; Venus keeps `video0` and `video1`. Only `doha-camera` may
load the modules, and the provider can't.

The SELinux rules, checked in the built policy but not on the phone:

| Who | Needs | From |
|---|---|---|
| provider | add and find its service: the label of `ICameraProvider/libcamera/0` is `hal_camera_service` | ours, `service_contexts`; the rule is the platform's |
| provider | binder calls to and from the camera service, fds of it and of apps | platform `hal_camera.te` |
| provider | `camera_device`, `video_device` read and write, `dmabuf_system_heap_device` read | platform `hal_camera.te` |
| provider | fds of the graphics allocator | platform `hal_camera.te` |
| provider | find the mapper and the allocator and call it (`hal_client_domain`), or libui aborts at the first picture | ours, `hal_camera_default.te` |
| provider | read sysfs directories and `sysfs_camera`, `sys_nice` | ours, `hal_camera_default.te` |
| provider | `use` the composer's fds: the acquire fence of a preview buffer is the composer's release fence (a `sync_file`) | ours, `hal_camera_default.te`; the platform gives cameraserver, codec2 and apps the same |
| `doha-camera` | `sys_module`, `module_load` from `vendor_camera_module_file`, `kernel:key search` | ours, `doha_camera.te` |
| `doha-camera` | read `/sys/kernel/notes`, write the module's `camss` switch, stat the nodes, write the kernel log | ours, `doha_camera.te` |
| `doha-camera` | its marker in `doha_camera_data_file`, its properties; read the switches | ours, `doha_camera.te` |
| `vendor_init` | set `vendor.doha.camera.hal_restarted` (`onrestart` of the provider) | ours, `doha_camera.te` |

**What an app can send.** The camera service checks the types in a request,
not the values. The HAL takes only the stream and thumbnail sizes it offers,
and leaves out a GPS position, time or method that EXIF can't hold. A buffer
that doesn't fit its stream comes back as failed instead of being overrun.

**Tests on the PC** (`mainline/android/camera/test/`): `run.sh` builds the
HAL's checks, JPEG encoder and EXIF code with the sanitizers, `loader-test.sh`
runs `doha-camera.sh` against a made-up phone. Neither runs the HAL itself.

**To check on the phone**, in this order: `dumpsys media.camera` lists
`libcamera/0` and a front camera, no `avc: denied` for `hal_camera_default` or
`doha_camera`; the marker is gone about a minute after `ready` in the kernel log;
preview; a photo of the full and of a smaller size, both opening with a
thumbnail; a video; the provider's count of open files
(`ls /proc/<pid>/fd | wc -l`) doesn't grow over a minute of preview.

**Not there:**
- the GPU software ISP (a property to choose it was planned): libcamera's GPU
  code only writes RGB, so every frame would still need a conversion to NV12 on
  the CPU, and Mesa would have to load in the provider;
  research, a GPU NV12 output and a plan in `GPU-ISP.md` (#317);
- zoom: the software ISP has no crop control, so apps only get 1x;
- flash, autofocus (the hardware has none), the three rear cameras;
- a colour matrix and lens shading: colours are plain and corners darker;
- a hardware video encoder: recording uses the software H.264 encoder, 1080p
  may drop frames (guess);
- sensor variants: only XT2019-1 units were looked at. If another sensor
  answers, or none, `doha-camera` stops before CAMSS, there is no camera, and
  the next boots don't try again.

### 6.1.1 First phone test and its fixes (#239, 2026-12-17)

Image `p1221n` on the phone (logs `~/doha/mainline/logs/p1221n/`): Aperture
showed a preview, took photos and recorded, but (observed):

| Fault | Cause (source) | Fix (image `p1221o`, not run on the phone yet) |
|---|---|---|
| provider crashed 3 times on close (`close: ... 1 inflight buffers`, SEGV in libyuv `UVScale`) | `stop()` freed the request descriptors, and so unmapped the destination buffers, while a post-processing job still wrote into one; nothing ever flushed the post-processors (upstream and the Pixel 4a fork have the same code) | 0019: flush, close and configureStreams stop the camera, fail the queued jobs, wait up to 1 s for the running one and for all results; the provider ends (`Fatal`) rather than unmap under a job that runs after two waits |
| deadlock going from photo to video | a post-processing thread sent a result holding the descriptors' lock; the camera service waited in `setErrorState` for its lock, held by its flush, which waited in `repeatingRequestEnd` for the provider's only binder thread, which waited in `processCaptureRequest` for the descriptors' lock | 0019: no callback with a HAL lock held, one sender at a time; ERROR_BUFFER sent just before its result; the provider starts its binder thread pool |
| `sensor timestamp (0) ... doesn't match shutter timestamp`, which put the camera service into its error state | 0005 gave the shutter the current time but the metadata kept 0; with the software ISP a cancelled capture completed its outputs as if written | 0019: metadata has the shutter's timestamp, `partial_result` 1 with any metadata; 0020: the outputs of a failed capture are cancelled, so the request fails with ERROR_REQUEST |
| `avc: denied { read }` of `default_prop`, 44 times | each session read `ro.camera.req/res.fmq.size`, which vendor code can't | 0021: only the `ro.vendor.camera.` names |
| `avc: denied { use }` of `hal_graphics_composer_default` fds | acquire fences of preview buffers | rule above |
| orientation 90, stock had 270 | the DT had `rotation = <270>`; the binding's rotation is the counter-clockwise correction, and a frame is upright after a quarter turn counter-clockwise (`docs/clean-room/camera-raw.md`) | kernel patch 0173: `rotation = <90>`; Android gets 270, the buffers stay unmirrored and apps mirror the preview |
| preview about 16 fps, provider 130-180 % CPU | a 1600x1200 preview with a video stream made a 1:1 crop source (no binning, middle of the view only); AE lengthened frames to the 66.7 ms end of the [15, 30] fps range | 0022: binned source unless a photo or video is above 1440x1080; AE frame duration capped at 33.3 ms |

Host checks: `test/run.sh` passes; the changed files compile without
warnings with the tree's clang and `-Wthread-safety`. The flush and close
paths were not run on the PC.

**Phone checks for `p1221o`**, beyond the list above: 20 close/reopen cycles
and 10 photo/video switches with no tombstone, no `inflight buffers` and no
`sensor timestamp` line in logcat; no `avc: denied` for `hal_camera_default`;
`dumpsys media.camera` says orientation 270 and a portrait selfie preview is
upright and mirrored, the saved photo upright and not mirrored; preview at
about 30 fps in a dim room (the frame counter of `dumpsys media.camera`) with
the provider's CPU below the 130-180 % of `p1221n`; the log line `N streams
from 2872x2160` for photo and for video with a 720p or smaller video.

Orientation, checked by the owner in daylight on 2026-12-18: the front camera's
video is upright and not mirrored, and the scene is recognisable. With patch
0173 (`rotation = <90>`, Android orientation 270) no further rotation or mirror
fix is needed.

### 6.1.2 Fixes after the review of the phone test fixes (#239, 2026-12-18)

The review of PR #311 left five small points, fixed on branch `camera-239b`
(image `p1221p`, run on the phone 2026-12-18, see below):

| Point | Fix |
|---|---|
| a provider that stopped in its first minute left the camera off for good, as a hang does | `doha-camera.sh`: such a stop removes the marker and is counted; the camera stays off only after three boots in a row (6.1, Start). A hang or a failed module step still keeps the marker. `test/loader-test.sh` covers it |
| `stop()` went on when results were still unsent after its wait, and freed descriptors and streams that a sending thread could still use | 0023: unsent results count as a failed drain, so `stop()` waits a second time and then ends the provider, as for a post-processing job that hangs |
| the 33.3 ms cap fixed the rate of a range under 30 fps at its high end ([10, 15] became 15 fps) | 0024: the cap only for ranges that reach 30 fps; others go to libcamera as [1/max, 1/min] |
| `ANDROID_SCALER_CROP_REGION` said the whole view also for the 1:1 middle crop | 0025: the simple pipeline reports the software ISP's output window, mapped onto the sensor's analog crop, as `ScalerCrop` |
| the docs said 1436x1080 | it is 1440x1080: `halfSize()` is the 2872x2160 maximum aligned up to 2880 and halved, the same as the debayer's binning of the 2880x2160 frame |

Host checks: the series applies to the pinned libcamera as `build.sh` does
it; `test/loader-test.sh` passes. The HAL changes were not compiled (0040 and 0041 were later, see "Compile check" in the C4 section).

**Phone checks for the next image**, besides those of 6.1.1: the HAL
compiles and starts; `dumpsys media.camera` or a logcat of the results shows
a crop region of about 2/3 of the active width for a 1080p video and about
the whole active array for preview and photo; an app range such as [10, 24]
fps (Open Camera's FPS setting, if it offers one) gives frames between 41.7
and 100 ms in the dark; 20 close/reopen cycles with no `Fatal` from `stop()`;
and once, `kill` of the provider in its first minute leaves
`hal_failures` at 1 and no marker, and the camera works after a reboot.

**Result on the phone (`p1221p`, 2026-12-18, logs
`~/doha/mainline/logs/p1221p/`):** the HAL compiles and starts (the image is
`p1221o` plus 0023-0025 and the new `doha-camera.sh`). Crop region in the
latest result (`dumpsys media.camera`): preview and photo `[16 8 5744 4320]`
(whole active array `8 8 5760 4320`), video `[968 968 3840 2400]` (2/3 of the
width; the 1920x1200 video stream, also while recording). A throwaway Camera2
app (`fpstool/`, local only) asked for AE range [10, 24] (the HAL advertises
[15, 30] and [30, 30] only): frames came every 100.0-100.7 ms in a dim room,
so the cap holds; the 41.7 ms end was not seen (the scene was never bright
enough to reach it). 20 close/reopen cycles and 10 photo/video switches: same
provider pid throughout, 0 tombstones, 0 ANR, no `Fatal`, no `inflight
buffers`, no `sensor timestamp` line, no `avc:` in logcat or dmesg. `kill -9`
of the provider 3 s into its first minute: `hal_failures` 1, marker gone,
state `failed` ("the HAL stopped (1 of 3 boots in a row)"); after
`test-boot.sh restart` the provider ran and Aperture worked. Not re-measured
here: fps and CPU of the 6.1.1 checks, and the orientation check by eye.

### 6.1.3 Photo/video switch refused, and 1080p video (#239, 2026-12-18)

**Fault** (phone measurement `p1221q`, image `p1221p`, logs
`~/doha/mainline/logs/p1221q-stall/logcat-cycles.txt`; once also in
`p1221p/logcat.txt` at 08:15:06.966). In the photo/video switch phase a
reconfigure was refused, and Aperture showed no frames until it was
force-stopped (CameraX gives up with `ERROR_GRAPH_CONFIG`):

```
08:16:24.505 E LibcameraDeviceSession: preProcessConfigurationLocked: stream 6 configuration changed!
08:16:24.505 E AidlCamera3-Device: configureStreams: Transaction error:
08:16:24.505 E Camera3-Device: Camera 0: configureStreamsLocked: Unable to configure streams with HAL: Function not implemented (-38)
```

**Cause** (measured: the log; inferred: which stream 6 was). The AIDL
session in libcamera's provider (`src/android/hal/device/LibcameraDeviceSession.cpp`,
`preProcessConfigurationLocked`, copied from AOSP's HIDL 3.2 wrapper) keeps
each stream in `mStreamMap` and refuses an id that comes back with another
type, size, format or data space. The camera service keeps an id across a
session change only for an output it didn't change: stream 6 had served 65
buffers before (`Stream 6 dequeueBuffer latency histogram (65) samples`
right after), and only the JPEG reader got a new surface, so it was the
kept preview. But the entry in `mStreamMap` is the `camera3_stream_t`
given to the HAL, and 0012 sets `data_space` of every
IMPLEMENTATION_DEFINED stream to JFIF in `configure_streams`. The stored
data space was therefore JFIF, the new request still said what the app
asked, and every kept IMPLEMENTATION_DEFINED stream (preview, video)
looked changed. A switch only failed when CameraX kept the preview surface,
which is why most switches passed. LineageOS's own common AIDL wrapper
(`hardware/lineage/interfaces/camera/aidl/device/CameraDeviceSession.cpp`,
~line 988) compares only type, size and physical camera, and takes format
and data space from each new request, because HALs may override them.

**Fix: 0026.** The session compares type and size only and resets format
and data space from the request at each configure, as it already did for
usage and rotation, so the HAL decides on them again. It also reports the
requested data space back when the HAL kept it: the HAL is device version
3.3, so the session hands it the legacy form (`mapToLegacyDataspace`) and
returned that as an override, which the camera service logged as
`configureStreams: Stream 1: DataSpace override not allowed for format 0x21`
at each JPEG configure (it ignores such overrides, so that was only log
noise).

Host check: the series applies to the pinned libcamera as `build.sh` does
it. 0026 was not compiled (the AIDL session is not in `test/hal-test.cpp`).

**Phone checks for the next image:** the provider compiles and starts; 30
or more photo/video switches in Aperture, also with a photo or a recording
between them, with no `configuration changed`, no `-38` and no
`DataSpace override` line; preview and video still look right after each
switch (the HAL sets JFIF again at each configure).

**Phone result of 0026 (image `p1221r`, 2026-12-18, logs
`~/doha/mainline/logs/p1221r/`):** the provider compiles and starts
(started lazily by Aperture; it has no `init.svc_debug_pid` property, so
the pid came from `pidof`: 2441 throughout, no restart). 36 photo/video
switches in Aperture (9 with a 4 s recording, 12 with a photo in between)
and 20 close/reopen cycles: `configuration changed` 0, `(-38)` 0,
`DataSpace override` 0, `avc: denied` 0, `Fatal` 0, tombstones 0, and
every switch showed frames (`Frames produced` never 0; `switch.txt`).
Mean RGB of a photo before and after the switches: 39.3/42.2/40.9 and
43.5/46.4/45.1 (same hue, about 4 levels brighter, same dim scene, so
not a colour shift; no strict same-exposure comparison). The provider fd
count needs root (`adb root` only at the end), so it was not measured.

**1080p recording is limited by the software H.264 encoder, not the HAL**
(measured, `p1221q`, issue #239 comment of 2026-12-18): a perfetto trace
of two 10 s recordings shows the camera service's request thread waiting a
median 35 ms per frame for the video buffer from the encoder's surface,
while an `avc.encoder` thread runs at about 100 %; the HAL's
`processBatchCaptureRequests` takes 0.8 ms on average. The mp4s average
26 fps with about 35 single-frame skips. A control without the encoder
(1920x1080 and 1600x1200 into ImageReaders, 20 s) held 30.0 fps, longest
gap 34 ms. The cure is the hardware encoder (#238), or offering at most
720p video until then (the owner's choice).

**With the hardware encoder** (`p1221u-long`, 2026-12-18, #238 results in
VIDEO.md): the preview freeze after a stop (`Can't dequeue next output
buffer: Connection timed out`, seen on every stop with the software
encoder) did not happen in ten 5 s recordings, and a 179 s recording held
29.3 fps; three ~1 s timestamp jumps, explained in 6.1.4.

### 6.1.4 The ~1 s jumps in recordings: CAMSS drops a whole drop period (#239, 2026-12-18)

**Fault** (measured): 1080p recordings have gaps of 1.000 or 1.034 s (30
or 31 frame periods) in the video track now and then, besides single
67 ms gaps: three in 179 s on `p1221u-long`, the same on `p1221o`/`p1221p`
with the software encoder.

**Where they come from** (measured, image `p1221u`, logs
`~/doha/mainline/logs/p1221u-ts/`; `p1221u-long/t1-logcat.txt` too):

- Not the muxer or A/V sync: the AAC track is continuous (8395 packets,
  no gap over 25 ms). Not timestamp arithmetic: the encoder's
  `onInputBufferReleased` lines in `p1221u-long` pause for 1.026, 1.035
  and 1.025 s of wall clock at exactly the frames after the jumps, with
  continuous frame indices, so no frames reached the encoder for 1 s.
- Not the HAL or libcamera: a perfetto trace with the v4l2 tracepoints
  during a 180 s Aperture recording (`rec1.pftrace`, `rec1-v4l2.csv`,
  `media/rec1.mp4`, one 1.0006 s jump at 17.25 s) shows libcamera queuing
  raw buffers on the CAMSS node (`/dev/video2`) all through the gap (four
  buffers in the driver), yet the next buffer comes back 1.000 s after
  the one before with the next sequence number (680, 681). The VFE wrote
  no frame for 30 frame periods.
- Trigger: every gap, the 1 s one and all 46 single 67 ms ones, follows
  a frame at whose done interrupt the driver's pending list was empty
  (libcamera queued the buffer back 1-3 ms after the interrupt; with the
  encoder busy the software ISP returns raw buffers just in time). The
  ImageReader control without encoder (`ctl/`, 3 min, `ctl-ts.txt`,
  `ctl-trace.txt`) never had an empty list and had no gap at all: 5335
  frames, sequence continuous, 29.975 fps.
- Mechanism (inferred from the source,
  `drivers/media/platform/qcom/camss/camss-vfe-gen1.c`): with no next
  buffer the done interrupt sets drop pattern 1, the buffer that comes
  a moment later sets pattern 3, and each `vfe_output_frame_drop()`
  toggles the drop period between 30 and 31 so the hardware takes the
  new pattern. Two calls in one frame give the hardware back its old
  period, and a write master that keeps counting its 31/32 frame period
  skips the rest of it: 29 or 30 frames, which is the 1.000/1.034 s seen.

**Fix candidates** (not run on the phone):
1. Kernel patch 0174: toggle the period only once until the register
   update interrupt, so the period the hardware gets always differs from
   its current one. Needs a test image: the check is a 3 min Aperture
   1080p recording with no gap over 67 ms (`rec.sh` and `slack2.awk` in
   the log folder count gaps and empty-list frames).
2. More raw buffers in libcamera's simple pipeline
   (`kNumInternalBuffers`, was 4; 6 cost ~16 MB more) so the list
   rarely runs empty; that also removes most single 67 ms drops. Done in
   patch 0034 (result below).

**Phone result (image `p1221x`, 2026-12-18, logs `~/doha/mainline/logs/p1221x/phone/`):**
two 3 min Aperture 1080p recordings on the CPU path (colour matrix switched off):
no ~1 s gap (p1221u had 3 per 3 min), 29.94 fps average, V4L2 sequence numbers
continuous. Single 67 ms drops fell from 36-46 per 3 min to 2 and 7 (plus two
double drops of 100 ms); each still follows a frame with an empty pending list,
which is now rare. 10 photo/video switches and 5 close/reopen cycles clean.
Remaining drops: candidate 2 (6 internal buffers in the simple pipeline; done, see below).

**Phone result of 6 internal buffers (image `p1221z`, patch 0034, 2026-12-18,
logs `~/doha/mainline/logs/p1221z/phone/`):** two 3 min Aperture 1080p
recordings on the CPU path (no colour matrix), same method as `p1221x`
(`recp.sh`, perfetto v4l2 trace, `mp4stts.py`): 29.97 and 29.96 fps average
(5377 and 5378 frames in 179.4 s), **no ~1 s gap**, and only 1 and 2
single 67 ms drops (`p1221x`: 29.94 fps, 2 and 7). Longest delta 66.7 ms in
both. libcamera provider CPU about 215 % of one core (`top`, 6 samples
at 5 s; `rec*-top.txt`) with the Aperture app at ~67 % and the
`media.c2` service ~20 %. On these two recordings 6 buffers removed most of the remaining
drops (a small sample: 3 drops against 9). The photo/video switch and reopen checks were not repeated.

### 6.1.5 Long recording with playback (#238): Aperture crashes on the split-screen launch (p1222e, 2026-12-22)

**Result: the long recording is not covered yet.** `video-long-238.sh` (branch
`video-long-238`, with `video-long-238-check.py`; not on master yet) was
run twice on the `p1222e` image (test unit), rear camera aimed at a video
on a monitor, and both runs ended after about 30 s instead of 175 s or
more. Logs: `~/doha/mainline/logs/p1222e-long/` (run 1, script output only) and
`p1222e-long2/` (run 2 script output; its `logcat-all.txt` and
`clips/Camera/` cover both runs, run 1's `am_crash` is at line 2949).

- **Cause** (measured, both runs the same): starting the player in
  split-screen (`WINMODE=4`) puts Aperture's `CameraLauncher` through
  `STOP_ACTIVITY_ITEM`; CameraService logs "Stop camera streaming", and
  about 0.2 s after the stop (no resume in between) Aperture (CameraX, a
  kotlinx coroutine) crashes with
  `java.lang.IllegalArgumentException: Trying to rebind camera while camera is not in IDLE state`
  (`am_crash`, `org.lineageos.aperture`). Run 1: clip started 10:57:04,
  `am_crash` at 10:57:35.515. Run 2: clip started 11:00:45, `am_crash`
  at 11:01:16.677. The recording stops with the app, so each clip is
  only the 30 s before the crash. This is an Aperture/CameraX lifecycle
  fault, not a camera HAL or kernel fault: the camera streamed normally
  until the stop.
- **Run 1 had a second problem**: the LineageOS setup wizard was never
  finished after the image's wipe and came to the front, so Aperture
  was no longer on top at all. Before run 2 `device_provisioned=1`,
  `user_setup_complete=1` were set and `org.lineageos.setupwizard`
  disabled. The test scripts must do that after every wipe.
- **The partial clips** (`p1222e-long2/clips/Camera/`, checked with
  `video-long-238-check.py mp4`, 1920x1080, ~46 MB each):

  | clip | frames | duration | avg fps | median interval | max gap | drops > 50 ms |
  |---|---|---|---|---|---|---|
  | 2026-12-22-10-57-04-179.mp4 (run 1) | 617 | 29.99 s | 20.57 | 33.5 ms | 100.3 ms | 281 |
  | 2026-12-22-11-00-45-490.mp4 (run 2) | 620 | 29.96 s | 20.70 | 33.5 ms | 100.0 ms | 278 |

  No gap over 120 ms (no ~1 s CAMSS jump, 6.1.4), but the frame timing
  is worse than the 29.3 fps of `p1221u-long`: 20.6 fps on average with
  280 single drops in 30 s, jitter 50 % of the median (limit 35 %).
  Both runs agree. Cause not found yet: the scene (a monitor), the
  parallel player decoding at the same time, and the first 30 s of a
  recording are all different from the earlier test. A run without the
  player would tell.
- **Next steps**: (1) run `video-long-238.sh` with `WINMODE=1`
  (fullscreen player after the recording, or no parallel player) to
  see whether the 175 s clip holds without the stop/resume; (2) if the
  playback must run in parallel, try `WINMODE=5` (freeform), which
  might keep Aperture resumed, or record with something that is not
  CameraX (a small camera2 `MediaRecorder` test app);
  (3) put the setup-wizard completion into the test scripts' post-wipe
  step; (4) repeat the frame-timing check on a long clip.
- **Redesign (backlog 229)**: `video-long-238.sh` now records solo, 180 s,
  with no player and no windowing mode (the `WINMODE` variable is gone).
  It finishes the setup wizard first, checks every 3 s that the Aperture
  pid is unchanged and `dumpsys media.camera` lists Aperture as a client
  (first miss = FAIL with `t+N s`), stops, pulls the clip and runs
  `video-long-238-check.py mp4`. Selftest (fake adb): pass, Aperture dies,
  no camera client, short clip, rear camera not loaded (SKIP). Not run on
  the phone yet; the `dumpsys media.camera` client line is matched by
  package name only, its exact format is unconfirmed.
- **Options (backlog, #238)**: `--no-player` stays the default; `--player`
  brings the split-screen decode back (`WINMODE=1|4|5`, only with
  `--player`; default 4, run 2 of p1222e used 4 and crashed Aperture).
  Every run also sets `device_provisioning_mobile_data 0` and `svc data
  disable` right after the wizard flags, because `device_provisioned=1`
  alone does not stop provisioning mobile data. `video-long-238.sh clip
  <file.mp4> [min-s]` prints an ffprobe frame-timing summary for any clip
  (median and max gap, jitter against the 35 % limit, duration, PASS/FAIL;
  the same summary follows the pulled clip in a run).

### 6.2 Sources of the HAL

- https://github.com/raspberry-vanilla/android_external_libcamera, branch
  `android-17.0`, 5ca8580d5622dd3aa5eec31bf0d202e465f8f1cc
- Pixel 4a mainline libcamera (sunfish),
  f6c028c881b3a046a300bdc07a9c87f2bfb56f04, and mateusseiboth's
  a5f381093055e0f733ce5805a7c2233a46b8223c
- https://git.libcamera.org/libcamera/libcamera.git,
  8b48f906ecdd66c3e00b24394856163a17320510

## 7. Venus (video encode/decode)

Source: mainline `drivers/media/platform/qcom/venus/core.c`: compatibles
msm8916/39/96/98, qcm2290 (`qcm2290_res`, core.c:1182-1232), sc7180, sdm660,
sdm845, sc7280, sm8250. SM6115 uses `qcom,sm6115-venus` +
fallback `qcom,qcm2290-venus` (binding
`qcom,qcm2290-venus.yaml`; DT `sm6115.dtsi:1856-1905`). `qcm2290_res`:
AR50_LITE, HFI 4xx, firmware `qcom/venus-6.0/venus.mbn`, 1 vcodec, clocks
core/iface/bus/throttle + vcodec0, max_load 352800 (= 1080p30 + 720p30).

Downstream trinket (source, `trinket.dtsi:831`, `trinket-vidc.dtsi`):
- Venus at 0x5a00000, 0x200000 long (same base as SM6115, which has
  0x5a00000 size 0xf0000).
- `qcom,trinket-vidc`, bus "vidc-ar50-ddr"; allowed clock rates start
  133330000 / 240000000 / 300000000, the same OPP set as the SM6115 venus
  node (sm6115.dtsi `opp-133333333`, 240000000, 300000000). So the
  codec core is the same generation (guess: AR50_LITE, HFI 4xx).
- Firmware via PIL `qcom,venus@5ae0000` (`trinket.dtsi:2390`, firmware name
  `venus`); on the phone in the `modem` partition (`venus.mdt`,
  BLOB-INVENTORY.md:107). Mainline expects `venus.mbn` (single file);
  our `mdt+b0x` need packaging (qcom-mdt-loader handles split files, check
  `venus.mdt` naming; same pattern as other PIL images in the tree).
  `venus_mem` is already reserved at 0x52e00000, 5 MiB (sm6125.dtsi:330).
- Clock/power: SM6125 has a **videocc** at 0x5b00000
  (`qcom,videocc-trinket`, `trinket.dtsi:831`), providing
  `VIDEO_CC_VENUS_CTL_CORE_CLK`, `_AHB_CLK`, `_CTL_AXI_CLK`, vcodec0
  core/axi, and the `venus_gdsc`/`vcodec0_gdsc`. Mainline has no
  `videocc-sm6125.c` (`drivers/clk/qcom/videocc-*.c` list: sc7180, sc7280,
  sdm845, sm6350, sm7150, sm8150, ...; no sm6125). SM6115 instead takes the
  video clocks from GCC, so its Venus DT cannot be copied one-to-one.
  Needs: new videocc driver (derive from `videocc-sm7150.c`/`-sm6350.c`
  using downstream `videocc-trinket.c`, S-M) and the `clocks`/
  `power-domains` of a venus node (the existing `qcm2290_res` has 4 +
  2 clock names, mapped from videocc).
- Needed: `venus_res` for sm6125 (new entry, probably copy of qcm2290_res
  with different `max_load`, `cp_*`, firmware name), binding `qcom,sm6125-venus`,
  DT node with SMMU stream IDs (from `trinket-vidc.dtsi` context banks:
  `venus_ns`, secure ones skipped) and interconnect (none consumers yet,
  INTERCONNECT.md:206). guess: the firmware version on the device may
  be older than `min_fw` 6.0.55 and fail the check, or the HFI may differ.
- Android side: Codec2 V4L2 HAL (`android.hardware.media.c2` + a
  V4L2-based Codec2 component, as in Chrome OS / AOSP `v4l2_codec2`).
  AOSP has `external/v4l2_codec2` (stateful V4L2 decoder/encoder); Venus
  is a stateful V4L2 device, good fit (guess; not tested on our tree).
  Effort M for the Android side, M for the kernel, so M-L total.
- The big win: hardware decode of H.264/HEVC/VP9 for video playback.

## 8. Effort and recommendation

| Step | What | Effort | Risk |
|---|---|---|---|
| V1 | `videocc-sm6125` + Venus resource/DT, firmware, `v4l2-ctl` decode test | M | medium (firmware, SMMU) |
| V2 | Codec2 V4L2 HAL in the Android tree | M | medium |
| C1 | CAMSS SM6125 resources, binding, DT (CCI, camss, regulators, MCLK, mux GPIO) | M | high (SMMU, PHY) |
| C2 | S5K2X5 driver + rear/front DT, `cam`/`libcamera` capture RAW10 (first camera milestone) | M-L | medium (groundwork exists) |
| C3 | libcamera on the board: softISP preview, stills | M | medium |
| C4 | S5KGM1 main (binned mode), DW9767 AF, flash | L | high |
| C5 | OV16885 ultra-wide, S5K5E9 depth, shared PHY mux | L each | medium |
| C6 | libcamera Android HAL (AIDL) integration, dmabuf zero-copy | L-XL | high (corrected 2026-12-17: it does run on the Pixel 4a, section 6) |
| Total | | **XL**, ~3-6 months of part-time work | |

Proposed first camera milestone: **front S5K2X5 streaming RAW10 through
mainline CAMSS into `cam`/`libcamera` (C1 + C2)**, because the sensor
knowledge exists and CAMSS reuse of SDM660 is cheap. Success: `yavta` or
`cam -c1 --capture` gets frames with a plausible raw histogram, then the
softISP shows a preview.

Order: Venus (V1) can start any time and is independent (needs no sensor,
payoff on the UI quickly); camera is better started after the display,
GPU, audio and modem work (M3, M5, M7-M9) matter more for a usable phone
(ANDROID-USERSPACE.md section 9 ordering notes: "a phone without
M8/M9 is not a phone"). So keep M12 behind M6-M9 in priority, but V1 is
cheap enough to do earlier, and C1+C2 is a bounded experiment. Decide on
C4-C6 only after C3 shows acceptable preview speed. Open risks:
(1) no datasheets for the sensors, (2) no known Android libcamera HAL on
Qualcomm, (3) CPU softISP speed on 8x A53/A73-class cores, (4) PMI632
flash and the shared PHY mux are small items that are easy to forget.

## 9. Open questions / not checked
- XT2019-2 / other SKU sensors (no unit). Still open: section 2 (line 43)
  says it can't be derived from the DT.
- ~~Exact I2C addresses and chip IDs for slots 0, 2, 3~~: slot 0 is
  answered. Rear main S5KGM1 is at 0x10 on `cci_i2c0` (DT, line 1039) and
  its chip ID is 0x08d1 at the first try (lines 1143, 1223). Still open:
  slots 2 (S5K5E9) and 3 (OV16885), addresses and chip IDs (REAR-CAMERAS.md
  line 30 says unknown).
- Whether the DW9767 works with dw9768.c. Yes, with patches
  0284-0289 (p1249, section "Autofocus of the rear camera"). Off by default,
  so still fixed focus; autofocus is written, not run on a phone.
- SM6125 CPU class and softISP fps: fps is now measured, the CPU class is
  not. Front 5.5 MP gave 15-30 fps (line 1229); rear 12 MP started at
  30 fps, then 5-10 fps, CPU bound (line 1229, 1270); 1080p video through
  the hardware encoder gave 19.4 fps (line 1270). The CPU class is sourced
  now: Kryo 260, semi-custom A73 + A53 (line 435).
- ~~Venus firmware version on the device vs mainline `min_fw`~~: answered.
  The stock firmware is VIDEO.VE.5.4 (`media_codecs_c2.xml` line 6). The
  qcm2290 entry's `min_fw` 6.0.55 would reject it, so the sc7180 fallback
  (venus-5.4 family) is used instead (VIDEO.md lines 20-25).
- Web evidence is secondary (blogs, search snippets); the FOSDEM PDF is
  gone (404 on 2026-12-25), so the talk's transcript was used instead (line
  414). Settled in #239: no slide numbers can be cited.

## Flash LED (#253), first phone test 2026-12-20

Kernel branch `flash-253b` (off `bt-331`; patches 0190-0192, from the older
`flash-253`). Test image `p253b-adbkey` (p1222f's boot.img with this kernel,
`LEDS_CLASS_FLASH=y`, `LEDS_QCOM_FLASH=y`), logs `~/doha/mainline/logs/p253b/`.

- The PMI632 flash module reports subtype **0x5**, which `leds-qcom-flash`
  refused ("not yet supported"). Patch 0191 maps it to the PMI8998 register
  layout with two channels (what the downstream PMI632 driver does). With
  it the probe succeeds and `/sys/class/leds/white:flash` appears.
- Torch at `brightness=1` (the lowest level): module enable 0x80 and channel
  enable 0x03 are set, but ITARGET (0xd343) stays 0, i.e. no current. Mean
  luma of the rear camera preview (Aperture screencap) off/on/off: 95.52 /
  95.56 / 95.53, no change. The test is **inconclusive**: level 1 of 255 of
  500 mA is below one current step. Next: a few levels higher (needs the
  owner's OK, the test plan said lowest only), watching ITARGET.
- A test image with another kernel needs the camera modules of that build:
  `doha-camera` refuses modules with another build ID. For a `fastboot boot`
  test, push `$KOUT/doha-camera-modules` to `/data/local/tmp`, `chcon -R
  u:object_r:vendor_camera_module_file:s0`, bind-mount it over
  `/vendor/lib/modules/doha-camera`, and `start vendor.doha_camera`.
- Capture without the owner: Aperture (`am start -a
  android.media.action.STILL_IMAGE_CAMERA`), `screencap`, mean luma of the
  preview area (ImageMagick, `-alpha off`).

Second phone test 2026-12-20 (`~/doha/mainline/logs/p253c/`, torch levels
13/26/64 of 255): ITARGET (0xd343/0xd344) = 0x01/0x04/0x0b, module enable
0xd346 = 0x80, channel enable 0xd34c = 0x03; so level 1 was below one
current step. Preview luma off/on/off only moves +0.1/+0.23/+0.55 (scene
mean ~68.6), no clear light yet at 25% of max. Read the registers from
`/sys/kernel/debug/regmap/0-03/registers` (mount debugfs first). Comment
#253 issuecomment-11913.

Third phone test 2026-12-20 (`~/doha/mainline/logs/p253d/`, run p253d,
#253 comment 11949): the owner watched the torch light **white** at
brightness 26 and 64 (of 255), 3 s each, `flash_fault` 0. The
camera-luma test above was too insensitive to see it. **Torch is
verified by eye.**

Not verified:
- **Strobe/flash mode is untested.** Don't rely on it until checked.
- The thermal thresholds (0x56-0x58), TORCH_CLAMP (0xea), IRESOLUTION and
  the OTST derating currents come from the PMI8998 register map that
  patch 0191 reuses. They are not verified on the PMI632: only
  0x43/0x44/0x46/0x4c (ITARGET, module enable, channel enable) are
  confirmed by register dumps.
- The DT limits (torch 500 mA, flash 1000 mA, 1.28 s) in 0192 are
  conservative choices, not read from a source file we can cite.

## C4: rear main camera S5KGM1, driver and device tree (#347, 2026-12-21)

Step 3 of #347: the driver, written from the layer-2 description
(`docs/clean-room/camera-raw-rear.md`) and its tables, on the model of the
front camera's. Built; first phone test below ("First phone test"). Kernel branch
`rear-cam-347` (off `qg-302`), patches 0195-0199:

| Patch | What |
|---|---|
| 0195 | binding `samsung,s5kgm1` (the S5K2X5's, renamed) |
| 0196 | `s5kgm1-regs.h`: init (639 writes; 9 since 2027-01-01, see 3.9) and 4000x3000 mode (342) tables, settings only; the OTP write 0x0a02 is left out, the 3000 us wait after the soft reset (0x6010) kept |
| 0197 | `s5kgm1.c` (`CONFIG_VIDEO_S5KGM1=m`): chip ID 0x08d1, one mode 4000x3000 RAW10 4 lanes, exposure, analogue gain, vblank, hblank, pixel rate, link frequency, test pattern, pixel array and crop rectangles |
| 0198 | `motorola-doha-camera.ko rear=1`: enables the rear sensor node and its CAMSS endpoint |
| 0199 | DT: sensor on `cci_i2c0` at 0x10, MCLK0 (gpio 34), reset gpio 48, CSIPHY 0; the shared supplies renamed |

Build: `ANDROID=1 KOUT=~/android/doha-mainline-kernel-out-347
mainline/build.sh config` then `kernel` (out dir copied from
`out-qg`, config made on the branch); no warnings in the build log (the
`kernel` step ran at the default warning level: `build.sh` did not pass `W=1`
to make until #87's fix, so "W=1 clean" was not checked for these files), `checkpatch` clean apart from the MAINTAINERS note,
`dt_binding_check` of the binding clean, `dtbs_check` of the doha DTB
shows nothing about the camera nodes (only the known audio, APR and
dtbo-sink complaints). The `doha-dtschema:2026.9` image was gone and was
rebuilt as INTERCONNECT.md describes. `s5kgm1.ko` is in
`mainline/camera/modules.txt`, so the next Android image carries it too;
nothing loads it.

Decisions, and what they rest on:

- **Lanes**: `lane_assign` 0x4320 and lane mask 0x1f, the same as the
  front camera's: data on PHY lanes 0, 2, 3, 4, clock on lane 1. Mainline
  counts the data lanes without the clock lane, so the endpoint is the
  front one's: `data-lanes = <0 1 2 3>`, `clock-lanes = <7>` on CAMSS
  `port@0`, `<1 2 3 4>` on the sensor.
- **Rear camera off by default.** CAMSS waits for the sensors of all its
  enabled endpoints. With the rear node always on, a rear sensor that
  doesn't probe (or a missing `s5kgm1.ko`) would stop the working front
  camera. So the sensor and its CAMSS endpoint are `disabled`, and
  `motorola-doha-camera.ko rear=1` (load time only) enables both before
  the CCI and CAMSS. Without the parameter nothing changes for the front
  camera and the Android image.
- **Shared supplies**: the vendor DT gives the front and the rear sensor
  the same AVDD (gpio 49) and DVDD (gpio 45) switches, so
  `vreg_cam_front_avdd/dvdd` became `vreg_cam_avdd/dvdd` (regulator names
  `cam_avdd`, `cam_dvdd`) and both sensors use them; refcounting keeps
  them on while either sensor is powered.
- **Power sequence** as observed: reset asserted, AVDD, DVDD, VIO (L12A),
  reset released, MCLK0 24 MHz; off in reverse. Waits are the front
  driver's (longer than the stock ones). The stock sequence also switches
  the actuator supply (gpio 47) on first; the driver doesn't (see below).
- **Link frequency 600 MHz** (guess): the output PLL (24 MHz / 3 * 150 =
  1200 MHz) taken as the lane rate, the same reading as the front's 750 MHz.
  A 4000-pixel RAW10 line in 5024 pixel clocks at 482 MHz needs at least
  960 Mbit/s per lane, so 600 Mbit/s (applying 0x0312 as a divider) is too
  slow; 1200 Mbit/s is the only fit. CAMSS's settle count follows from it.
- **Pixel rate 482 MHz** (guess): 24 MHz / 6 * 241 / 8 * 4, giving
  30.0 fps with the mode's 5024 x 3196.
- **Bayer order GRBG** (guess, as the front sensor): the capture doesn't
  say. Test pattern 2 (colour bars) shows it.
- Exposure 8 .. VTS - 8 (default 1000 lines, our choice), analogue gain
  0x20 (1x, assumed) .. 0x200, VTS up to 0xffff, test pattern register
  0x0600 (CCS, as the front sensor). The stock per-frame block also writes
  four digital gains (0x020e..0x0215, 1x) under group hold; the driver
  doesn't.
- Pixel array 8032x6032 with the window 8000x6000 at (16, 16) (the mode's
  window in binned units, doubled; the far margins are assumed).
- `rotation = <270>`, `orientation = <1>`: stock mount angle 90, and
  libcamera's Android HAL reports 360 - rotation (patch 0173's reasoning).
- **DW9767 actuator left out**: its init and region tables were not
  captured (camera-raw-rear.md, Actuator). It sits on the same bus (7-bit
  0x0c); its supply is gpio 47. Fixed focus until then.

To check on the phone (in this order of risk):

1. Chip ID read: `cci` step. If it fails, try AVDD/DVDD with the AF supply
   (gpio 47) on as well, as the stock sequence does.
2. The front camera still works without `rear=1` (renamed regulators).
3. Frames arrive at all (link frequency/settle count, lanes); then the
   frame rate (pixel rate), stride of a 4000-pixel line (5000 bytes; the
   script takes the VFE's size image), Bayer order with test pattern 2,
   PN9 (4) for bit errors, gain 0x20 = 1x and linearity as in section 3.7.
4. Orientation on a lit picture.

Test commands (section 3.6, test unit, Android test image built from
`out-347` so that the modules' build ID matches; the image build itself is
the next step):

```
cd mainline/camera
KOUT=~/android/doha-mainline-kernel-out-347 ./camera-host.sh push
CAM=rear ./camera-host.sh load
CAM=rear ./camera-host.sh cci        # chip ID 0x08d1; enables the rear camera only
CAM=rear ./camera-host.sh camss
CAM=rear ./camera-host.sh setup      # csiphy0 -> csid0 -> ispif0 -> vfe0_rdi0, 4000x3000
CAM=rear ./camera-host.sh ctrl test_pattern=2
CAM=rear ./camera-host.sh capture 5
./camera-host.sh pull /tmp/rear --width 4000 --height 3000 --stride <bytesperline> --rotate 270
```

The Android image's `doha-camera` service loads the front camera's modules
at boot and holds CAMSS: set `persist.vendor.doha.camera 0` and reboot
before these steps. There is no `cam` binary in the image; through
libcamera (`cam -l`, `cam -c<id> --capture=5 --file=...`) the rear
camera needs `rear=1` in `doha-camera.sh`, a libcamera sensor helper and
a softISP tuning file for `s5kgm1`, like patch 0009 and `s5k2x5.yaml` of
the front camera: step 4 of #347.

### C4 first phone test (#347, 2026-12-21)

Image `p347a-t2400-enforcing-adbkey` (p302r's boot.img repacked with the
`out-347` `Image.gz` and DTB, timer 2400 s), test unit <test-unit>, one
boot plus one restart (`persist.vendor.doha.camera 0`). Logs, raw frames
and a 1/4-size preview: `~/doha/mainline/logs/p347a/` (a lit or dark room
scene: keep local). All **observed**, one unit.

| Step | Result |
|---|---|
| `cci` (`rear=1`) | chip ID **0x08d1** at the first try, without the AF supply (gpio 47) |
| `camss` | first try `no CAMSS media device`: see below; then OK |
| `setup`, `capture` | csiphy0 -> csid0 -> ispif0 -> vfe0_rdi0, 4000x3000, 5 frames of 15000000 bytes (5000 bytes per line), 29.95 fps, no SMMU fault, no kernel message |
| Test pattern 2 | 8 bars, white, yellow, cyan, green, magenta, red, blue, black, 500 pixels each, exact 0/1023 values: **GRBG confirmed** (blue at odd row/even column, red at even row/odd column) |
| Normal frame, defaults (exposure 1000, gain 0x20) | dark scene: black level 64, mean G 76.4, R 73.8, B 69.0, max 105 |
| Exposure 3100, gain 256 | mean G 377, R 312, B 189, median 287, 99% 726, none saturated: G > R > B, a plausible raw spectrum before white balance |
| Front camera after the regulator rename | no `rear=1`, fresh boot: chip ID 0x2185, `/dev/media0`, 5 frames of 7776000 bytes, 30.03 fps, mean G 72.9 R 70.7 B 67.7 (dark) |

**`camss` waited for the front sensor.** The front camera's CAMSS endpoint
is enabled whenever CAMSS is, so with only `s5kgm1` loaded CAMSS stayed
deferred (`devices_deferred`: "supplier 3-0010 not ready"; 3-0010 is the
front sensor, which `rear=1` enables too). Loading `s5k2x5.ko` made CAMSS
probe and both sensors answer. Kernel unchanged; `camera-phone.sh` now
loads `s5k2x5` in the rear run too. (An alternative for later: disable the
front sensor and endpoint on `rear=1`, so that a rear run needs no front driver.)

Open: the vblank minimum is 196 and the exposure maximum 3188, so the
sensor's own limits are as set; with the default exposure of 1000 one
5-frame run measured 24 fps for its last interval (the test pattern run
30), not understood, one sample. Orientation on a lit scene with
a known layout, PN9 bit errors, the real link frequency (600 MHz is
what the control reports; the pixel rate gave 29.95 fps), gain
linearity, and the actuator (fixed focus) are not tested. The
`ctrl` run with test pattern 4 was not done.

### C4 libcamera support for the rear camera (#347, step 4, 2026-12-21)

**Built, not tested on the phone.**

- libcamera patch `mainline/android/camera/patches/0037` (after 0036):
  sensor helper `s5kgm1` (black level 4096 = 64 at 10 bit, from the
  captures; gain `AnalogueGainLinear{1, 0, 0, 32}`: the driver's register
  0x0204 runs 0x20 = 1x to 0x200 = 16x, the 1/32 step is the front sensor's,
  not measured on this one; exposure margin 8, the driver's), sensor
  properties (unit cell 0.8 um, test patterns 0/2/3/4 as the front,
  delays 2 frames as the front, unmeasured), lens f/1.7 4.71 mm (vendor
  camera data), `s5kgm1.yaml` softISP tuning (as `s5k2x5.yaml`, with the same
  borrowed IMX708 colour matrix, so the colours are only plain) and
  `s5kgm1-nocolour.yaml`. The nocolour copy is needed: the HAL's
  `ipa-nocolour` directory replaces libcamera's whole search path, which is
  what the CPU ISP uses by default.
- `doha-camera.sh`: new property `persist.vendor.doha.camera.rear`
  (labelled like the other camera switches; default unset = front only,
  unchanged). With `1` (then reboot) it also loads `s5kgm1.ko`, passes
  `rear=1` to `motorola-doha-camera.ko` and waits for the rear sensor and
  its subdev. `s5k2x5.ko` is loaded in both cases, which CAMSS needs.
  Not the default: a rear sensor that fails to probe would hold CAMSS, and so
  the working front camera, back. Make it the default once the rear camera
  has worked through libcamera. `loader-test.sh` covers it on the PC.
- Image: `s5kgm1.ko` and the two tuning files are in the packages and in
  `container-build.sh`'s list.
- **Link frequency / pixel rate: no change.** The 482 MHz pixel rate at 10
  bit over 4 lanes is 1205 Mbit/s per lane, the control's 600 MHz is 1200:
  0.4 % apart, both derived (PLL 1200 MHz; the VFE input clocks of the
  capture, 266.88 + 265.44 MHz, are no pixel rate). Nothing checks the pair:
  CAMSS's `camss_get_link_freq` takes the LINK_FREQ control when there
  is one (the pixel rate is only the fallback, and would give 602.5 MHz), and
  libcamera's simple pipeline reads neither. So the kernel driver is
  unchanged, and the 30 fps (29.95 measured) stays tied to the 482 MHz.
- To test: `setprop persist.vendor.doha.camera.rear 1`, reboot; `cam -l`
  should list two cameras, then a capture of each; check the exposure and
  gain the AGC picks (gain 32 steps), the colour, the orientation, and that
  the front camera still works with the rear one loaded. Without it the
  front is as before. There is still no actuator (fixed focus).
- Build: kernel `~/android/doha-mainline-kernel-out-347a` (Android config, a
  reflink copy of `out-qg`; `config` + `kernel` took 30 s), image
  `~/doha/mainline/android/p347b-t2400-enforcing-adbkey` (timer 2400 s,
  `ADB_KEY`, enforcing). Checked in the product tree: both tuning files,
  `s5kgm1.ko`, and `libcamera.so` knows `s5kgm1`.

### C4 libcamera phone test (#347, p347b, 2026-12-21)

Image `p347b-t2400-enforcing-adbkey` on test unit <test-unit> (`test-boot.sh
run`, then `persist.vendor.doha.camera.rear 1` and `test-boot.sh restart`;
returned with `doha_return.sh`). Logs and a 1/4-size preview:
`~/doha/mainline/logs/p347b/` (room scene: keep local). **Observed**, one unit.

- **Front only (default)**: `cam -l` lists the front camera; 5+ frames, 2872x2160 ABGR.
- **`rear=1`**: `cam -l` lists two cameras (the order of the list changes
  between runs: select by name, `-c '/base/soc@0/cci@5c0c000/i2c-bus@0/camera@10'`
  is the rear). `s5kgm1 2-0010: chip ID 0x08d1` and `s5k2x5 3-0010: chip ID
  0x2185` at boot, CAMSS enabled, no CAMSS deferral, no SMMU fault from the
  camera (the only `arm-smmu` fault in dmesg is the display's `c600000.iommu`
  at 1.95 s). `dumpsys media.camera`: 2 devices (Back, Front).
- **Rear through `cam`**: 4000x3000 ABGR (48384000 bytes, stride 16128), 12
  frames. 30 fps for the first frames (30.40, 29.61, 30.13), then 5-10 fps: the
  CPU softISP at 12 MP cannot keep up (the front's 5.5 MP did 15-30 fps).
  The AGC ran: exposure 10423-11705 us, gain 32 (1x), the room lit by one lamp.
  Mean of a saved frame R 38.5, G 38.8, B 38.6 of 255: grey, as the tuning has
  no colour curve. Orientation not checked by me: the preview PNG is for the owner.
- **Front with the rear loaded**: 12 frames, 15 fps at 66.6 ms exposure and
  gain 16 (a dim room), 30 fps in the first frames. Still works.
- **`cam` caveat**: the image has no `cam`; the test used the old
  `camera-tools/libcamera/out` build (v0.8.0+79, before patch 0037). It has no
  `s5kgm1` helper (warnings "No static properties", "Failed to create camera
  sensor helper"), so the rear numbers above (gain, exposure) are from a
  fallback. It also has no signed IPA, so it used a stale hard-coded path (its
  `/data/local/tmp/libcamera` IPA was empty: no softISP for the first `cam -l`,
  then the `out/` one). The image's own libcamera could not be used with this `cam`
  (symbol mismatch).
- **Android path (the image's libcamera, with patch 0037)**: starting the
  camera intent opened Aperture on camera 0 = rear
  (`org.lineageos.aperture`, "Device 0 is open"). The HAL picked
  `/vendor/etc/libcamera/ipa-nocolour/softisp/s5kgm1.yaml`, configured 2
  streams from 3992x3000 (NV12), input `4000x3000-GRBG-10-CSI2P stride 5000`,
  `Debayer processed 30 frames in 1295288us, 43176 us/frame` (23 fps, CPU).
  No "sensor helper" warning for the HAL. Logged errors: `Camera ... not
  described in the HAL configuration file` for both cameras (as the front
  before) and the AWB `colourGains` warning.
- Not tested: orientation, colour, gain linearity, long exposure, the real
  gain step (1/32 is the front's), photo capture and video on the rear.

#### C4 rear photo and video (p347c, 2026-12-21)

Image `p253k-t2400-enforcing-adbkey`, test unit <test-unit>, `rear=1`, setup
wizard skipped (`device_provisioned 1`, `user_setup_complete 1`, and
`pm disable-user org.lineageos.setupwizard`). Logs and 1/4-size copies:
`~/doha/mainline/logs/p347c/` (room scene: keep local). **Observed**, one unit.
Aperture driven by `am start -a android.media.action.STILL_IMAGE_CAMERA` and taps.

- **Photo works on the rear**: the intent opens camera id 1 first (HAL log
  `Input 4000x3000-GRBG-10-CSI2P`, 44 ms/frame debayer). Shutter tap to JPEG
  in /sdcard/DCIM/Camera: ~0.5 s. JPEG 2000x1500 (Aperture's choice from the
  offered 3992x3000 ... 320x240), 1.3 MB, EXIF `manufacturer=libcamera`.
  (Why not 12 MP, and the fix: "C4 12 MP photos" below.)
  The flip button gave id 0: 2872x2160 (the front sensor, 24 ms/frame), 2.0 MB.
- **Video works**: 1920x1080 H.264 through the hardware `c2.v4l2.avc.encoder`
  (Codec2) plus the AAC encoder, ~5.5 s, 7.3 MB, 106 frames = **19.4 fps**
  (CPU softISP bound at 12 MP; the 30 fps request is not met). Start tap to
  stop tap 6.1 s. No camera, Codec2 or OMX error in logcat.
- **Facing labels are right; only the camera ids change between boots**
  (checked from the logs after the run). p347c `dumpsys-cam.txt`:
  libcamera/0 = `Facing: Front`, no flash, pixel array 5776x4336 (S5K2X5);
  libcamera/1 = `Facing: Back`, flash, 8032x6032 (S5KGM1). In p253k the order
  was the other way round. The labels come from the DT `orientation`
  (front 0 in patch 0161, back 1 in patch 0199). The HAL's `cameraAdded()`
  hands out the next free id in the order libcamera adds the cameras, which
  is not fixed. The torch follows the facing (patch 0038 gates on
  `CAMERA_FACING_BACK`), so it is always on the S5KGM1. Apps see the facing,
  so they're fine; only tests or scripts that hard-code "id 0 = rear" break.
  A possible fix: give stable ids in the HAL (back first, or sort by sensor
  path). Low priority.
- dmesg: no SMMU or CAMSS error (only a SELinux "could not stat genpd devlink"
  line); no avc denial in logcat or dmesg.
- Returned with `doha_return.sh p347c-done`: LineageOS 24.0 up, no SIM, data
  off, no MOBILE network, only a link-local rmnet address.

#### C4 12 MP photos from the camera app (#347, libcamera patch 0074, 2026-12-30)

**Works on the phone** (test unit, 2026-12-30, p1251-install with the new
library mounted over the old one): CameraX logs `bestSizes=[3992x2994, 1600x1200]`,
and four photos of an indoor scene are 3992x2994 and 5.1 MB, equally sharp. Two
were 1 s apart, the last was followed at once by Home; the HAL kept its pid, no
tombstone, 50 MB resident. Not measured: how long the preview stands still. Not
tried: the front camera with this patch, noisy pictures in little light. Logs:
`~/doha/mainline/logs/p1251-first/photo12.txt`, `logcat-photo12.txt`.

Restarting the HAL by hand within a minute of the start makes `doha-camera` count
a failed boot and stop it (`vendor.doha.camera.state=failed`); `setprop ctl.start
vendor.camera.provider-libcamera` brings it back.

**Cause.** The app asked for a 4:3 photo and our largest size isn't one. The
software ISP needs a border of 8 pixels, so a 4000x3000 picture becomes
3992x3000. CameraX 1.7.0-rc01 (the version in Aperture) calls a size 4:3 when it
is so exactly, or when a side is a multiple of 16 and the other one fits
(`AspectRatioUtil.hasMatchingAspectRatio()`). `SupportedOutputSizesSorter` puts
all sizes of the wanted shape before the others. In the log of p1250-first:
`candidateSizes = [3992x3000, 2000x1500, ...]`, then
`bestSizes=[2000x1500, 1600x1200]`.

| Largest size | 4:3 for CameraX? | Photo until now |
|---|---|---|
| rear 3992x3000 | no: not exact, and neither side is a multiple of 16 | 2000x1500 |
| front 2872x2160 | yes: 2160 is a multiple of 16, and 2872 x 3/4 = 2154 is within 16 of it | 2872x2160 |

Hardware level (LIMITED), frame durations and stream combinations play no part: a
preview plus a photo of the largest size is allowed for a LIMITED camera, and the
front camera gets it. Android's own rules for photo sizes expect a HAL to
offer a 4:3 size when the sensor's largest one is just off it.

**Change.** The HAL also offers the largest exact 4:3 size for JPEG: 3992x2994 on
the rear camera (12.0 MP), 2872x2154 on the front one. The front keeps 2872x2160
in the camera app, which comes first in the same group. The size is computed from
the sensor's, so it holds for every G8 Plus.

**Preview and video.** The new size is offered for JPEG only, so the lists for
preview and video are the same as before, and so is the source of the photo mode:
`2 streams from 3992x3000`, binned for each frame without a photo.
What does change is the photo itself:

- Its frame is no longer binned (about 43 ms in p347b) and the JPEG has four times
  the pixels. The HAL returns frames in order, so the preview stands still for that
  long at each photo, as with the front camera. How long: not measured.
- Aperture's video mode has no photo stream. Another app that takes a 12 MP photo
  during a video gets that same pause.

**Memory.** `jpeg.maxSize` was already for 3992x3000: 17,964,000 bytes, so it stays.
The app's photo buffers grow from about 4.7 to 17.9 MB each (allocated when used,
one per photo; at most 8 by CameraX's and the HAL's limits), and the HAL's copy
of the cut picture from 4.5 to 17.9 MB while the camera is open.

**Does the JPEG fit?** Our encoder with made-up noise, 3992x2994 in a buffer of
17.9 MB: at quality 95 (Aperture's default) even pure noise fits (17.4 MB). At
quality 100 (Aperture set to best quality) a very noisy picture (15 of 255 steps
in every pixel and colour) takes 17.5 MB, and more noise than that
doesn't fit: the photo then fails with `does not fit in`. That was already so per
pixel for the smaller photos; real pictures should stay far below it (the
2000x1500 one of p347c was 1.3 MB).

**Checked on the PC:** the patch applies after 0001-0073; `camera_capabilities.cpp`
passes the compiler's syntax check; CameraX's rule, copied to C++, takes 3992x2994 and refuses
3992x3000; `test/run.sh` passes. Not compiled for Android.

**Phone test** (5 minutes, an image with patch 0074):

```
adb logcat -c
adb shell am start -a android.media.action.STILL_IMAGE_CAMERA
# rear camera, 4:3. Wait 5 s, take 5 photos one after the other, then one more
# and press Home at once. Open the app again: one photo with the front camera,
# 10 s of video with the rear one.
adb logcat -d > cam12.txt
grep -E "bestSizes=|streams from" cam12.txt
grep -E "does not fit in|Post-processing still running|not returned after|Fatal" cam12.txt
grep -E "lowmemorykiller|DEBUG +: (pid|signal)" cam12.txt
adb shell 'ls -lt /sdcard/DCIM/Camera | head'
adb shell 'dumpsys meminfo $(pidof android.hardware.camera.provider-V1-libcamera-service) | grep -E "TOTAL"'
```

PASS when all of these hold:

- Photo mode, rear: `bestSizes=[3992x2994, 1600x1200]` and `2 streams from 3992x3000`.
- Pulled to the PC, `identify` gives 3992x2994 for the rear photos (or the turned
  size in EXIF) and 2872x2160 for the front one. All open, with a thumbnail, and
  the rear ones show more detail than before at 100%.
- The preview is as smooth as before, except for a short stop at each photo.
- The video is 1920x1080 at the same rate as before.
- The second and third `grep` find nothing.

FAIL, and what to bring back:

- Still 2000x1500: the `candidateSizes` line. 3992x2994 must be in the list of
  `ImageCaptureConfig`.
- A photo is missing or the app says it failed: `cam12.txt` and the quality setting.
- `Post-processing still running after 1000 ms`: the JPEG takes over a second. At two
  of those in a row the HAL ends itself, and the camera restarts.
- The preview stops for more than about a second per photo.

Photos in 16:9 were still 1920x1080 (2 MP) on both cameras with this patch, because
that was the only 16:9 size above 720p that we offered. See patch 0079 below.

Sources:
[CameraX AspectRatioUtil](https://github.com/androidx/androidx/blob/androidx-main/camera/camera-core/src/main/java/androidx/camera/core/impl/utils/AspectRatioUtil.java),
[SupportedOutputSizesSorter](https://github.com/androidx/androidx/blob/androidx-main/camera/camera-core/src/main/java/androidx/camera/core/internal/SupportedOutputSizesSorter.java),
read in the [1.7.0-rc01 sources](https://dl.google.com/dl/android/maven2/androidx/camera/camera-core/1.7.0-rc01/camera-core-1.7.0-rc01-sources.jar)
(`SupportedSurfaceCombination` is in `camera-camera2` of the same version);
Android's rules for JPEG sizes: `scaler.availableStreamConfigurations` in
`system/media/camera/docs/metadata_definitions.xml` of the tree.

#### Photos in the dark, and 16:9 photos (#347, libcamera patches 0075-0080, 2026-12-31)

**Tested on the PC only, not on the phone.** Both cameras get all of this.

**What limited a dark photo** (from the code):

| | Mainline until now | Regular build (its `dumpsys media.camera`: `~/doha/logs/boot24-20261112-dbg`, `~/doha/mainline/logs/c4-347`) | Now |
|---|---|---|---|
| Longest exposure | 33.2 ms: the HAL kept each frame at 33.3 ms if the app's range reached 30 fps (0024) | preview requests have [7, 30] fps, so up to 1/7 s; the sensor's own limit is 0.33 s | 1/8 s in photo mode |
| Highest analogue gain | 16 | 16 (ISO 100-1600) | 16 |
| Digital gain | none: the AGC calculated it, nothing used it | not known; surely some (guess) | up to 4 |
| Noise reduction | none | yes, five modes listed | colours of photos, from gain 4 |
| Black level in the dark | about half an 8-bit level too high, so a green cast | not known | corrected |

Vertical blanking was no limit: libcamera's AGC sets it already, up to 0.68 s per
frame, and the front camera ran at 66.6 ms with it (p347b).

**What changed:**

- **0075, HAL:** the range is [8, 30] instead of [15, 30], and is used in full if the
  app has a photo stream, no video encoder stream, and requests without a video
  intent (`VIDEO_RECORD`, `VIDEO_SNAPSHOT`). All else keeps 33.3 ms. The intent
  is for apps that record from a preview stream through the GPU: CameraX's stream
  sharing passes on the template of its video. A request without a range gets
  [15, 30]. **Limit:** an app that records that way, has a photo stream too, and
  asks for a preview intent and [8, 30] can't be told from a photo app. Its
  video drops to 8 fps in the dark; [30, 30] in its requests avoids that.
- **0076, exposure:** in the dark first gain 4 at 30 fps, then up to 1/15 s, gain 8,
  1/8 s, gain 16, then up to 4x in the software ISP. So the preview gets slower
  only from gain 4 on. The steps are in the four tuning files (`AeExposureMode`,
  `maxDigitalGain`). Digital gain also makes dark video brighter, at 30 fps.
  Light after a covered lens: the preview was white for 6.9 s in the simulation
  before these patches (at 30 fps), would be for 20.3 s with frames of 1/8 s, and
  is now for 4.1 s. The AGC stops at what can be had, and goes down without
  its filter if the picture is much too bright. That also holds in good light:
  a sudden bright view gets dark enough in fewer, larger steps.
- **0077, green cast:** the CPU ISP uses the upper 8 of 10 bits and always rounded
  down. In the dark that took most from red and blue, and misled the white balance
  too. The GPU ISP gets the better white balance; its shader isn't corrected.
- **0078, colour noise:** a filter for photos only, on the colours only. It measures
  the noise in the picture, so it isn't tuned to a sensor. The EXIF data now has
  the real ISO (it always said 100), and the camera's sensitivity range is
  100-6400 to match, digital gain included (it was a fixed 32-2400). Android's
  separate range for gain after the raw data is only for cameras with raw streams.
- **0079, 16:9:** 3968x2232 (8.9 MP) on the rear camera, 2848x1602 on the front.
  Not 3992x2246: CameraX takes a size as 16:9 only if it is so exactly, or nearly
  with a side that is a multiple of 16. It costs 0.6% of the width.
- **0080, autofocus:** the first search measured its first position at the default
  exposure, nearly black in the dark. With 0076 the difference with the next
  positions grew, and `focus-scan.sh` failed at a 20th of the light, where it
  passed before. It now waits for the exposure that the AGC asked for, about
  0.5 s longer at the start, and focuses down to a 100th of the light (it was
  a 20th). The limit for "nothing to focus on" went from 1.2 to 1.15.

**On the PC** (`test/colour-start.sh`, colour chart; light 1 needs gain 5 at 1/30 s;
mean red, green, blue of the picture):

| Light | Before | Now, video (30 fps) | Now, photo |
|---|---|---|---|
| 0.3 | 105 109 102, gain 16 | 110 113 109, 1/30 s, gain 16 | 112 115 110, 1/15 s, gain 8 |
| 0.1 | 54 59 51 | 105 109 102, 1/30 s, gain 16 | 111 114 109, 1/8 s, gain 14 |
| 0.05 | 33 40 32 | 81 86 78, 1/30 s, gain 16 | 109 112 106, 1/8 s, gain 16 |
| 0.015 | 11 20 12 | 39 45 40, 1/30 s, gain 16 | 87 92 84, 1/8 s, gain 16 |
| 0.007 | 5 12 7 | 25 31 29, 1/30 s, gain 16 | 54 60 53, 1/8 s, gain 16 |

The noise in that test now follows the recordings with gain 1 and 8 (`p347a`); at gain
16 it is extrapolated. On a full size recording made 50 times darker the colour noise
went from 17 to 2.3 of 255. The filter took 17 ms for 12 MP on the PC. On the phone
that is maybe 5 to 10 times as long (guess), in the thread that also makes the JPEG.

**Checked:** 0001-0080 apply as in `build.sh`; the changed files of the HAL,
libcamera and the IPA compile with clang 19 on the PC (not with the Android build;
two other HAL files need Android's headers); `run.sh`, `colour-start.sh` (now also
with checks in the dark) and `focus-scan.sh` pass.

**On the phone (p1257, 2026-12-31):** the owner photographed the same nearly dark
room with the test unit and with a G8 Plus that runs the regular camera software,
and found mainline "way better" in the dark. Logs and pictures: `~/doha/mainline/logs/p1257-first/`
(`dark/cmp.png`, regular on the left), numbers in #347 comment 23833.

- Mainline: 1/8 s, ISO 6400 (every limit reached), finer noise, colours near
  neutral. Regular: 1/12 s, ISO 7808, coarser noise, strongly orange.
- The first photo was out of focus on both phones, the second sharp on both.
- Our fault: dark areas are blue instead of black, and a few bright dots stay. See
  "Blue shadows and coloured dots" below.
- The colour noise filter took 98 to 131 ms for 12 MP at gain 64.
- Dim room light: photos of 3992x2994 and 3968x2232 (rear), 2872x2160 and
  2848x1602 (front). 1080p video 19.2 fps rear, as before, and 28.4 fps front.
  The front preview in photo mode went to 15.7 fps, as the steps of 0076 mean it to.
- Not compared yet: a room in the evening with a lamp on.

**Risks to look at:** 1/8 s by hand blurs, and moving people do from 1/15 s on. The
steps in the tuning files are where to change that. The autofocus gets 8 frames per
second in the dark, so a search takes longer: `focus-scan.sh` doesn't simulate that.

**Phone test** (20 minutes, an image with these patches). The owner sets up one dark
scene and doesn't touch it between the two builds: a room in the evening with the
main light off and one small lamp in a corner, curtains closed. In view, at 1 to 2 m:
something with fine print, something red, something blue, and a grey or white sheet of
paper. The phone stands against something, at a marked place.

```
# on the regular build and on mainline, each time:
adb logcat -c
adb shell am start -a android.media.action.STILL_IMAGE_CAMERA
# Rear camera, 4:3, no flash, no night mode. Wait 5 s, then 3 photos from the marked
# place and 3 held by hand. Set 16:9: 1 photo. Front camera: 1 photo.
# With the rear camera in photo mode, in the dark and then with the main light on:
adb shell dumpsys media.camera | grep -A1 -E "sensor.(exposureTime|frameDuration) \\("
# Then 10 s of video in the dark.
mkdir -p dark-$BUILD && cd dark-$BUILD    # BUILD=regular or BUILD=mainline
adb shell ls -t /sdcard/DCIM/Camera | head -9 | tr -d '\r' |
  while read -r f; do adb pull "/sdcard/DCIM/Camera/$f" < /dev/null; done
for f in *.jpg; do identify -format '%f %wx%h\n' "$f"
  identify -verbose "$f" | grep -iE "exif:(ExposureTime|PhotographicSensitivity|ISOSpeed)"; done
ffprobe -v error -show_entries stream=avg_frame_rate,nb_frames,duration -of compact *.mp4
adb logcat -d > logcat.txt
grep -E "colour noise|streams from|bestSizes=" logcat.txt
grep -E "does not fit in|Post-processing still running|not returned after|Fatal" logcat.txt
```

PASS on mainline:

- Dark photos: exposure up to 1/8 s, and as bright as the regular build's or nearly
  so. Grey paper looks grey, not green, and there are no blotches of colour.
- `Gain ..., colour noise ... smoothed in N ms` for each dark photo, N under 300.
- A hand over the lens for 5 s in a lit room, then away: a normal preview within
  about 4 s.
- With the main light on: `frameDuration` 33.3 ms, the preview as smooth as before,
  no `colour noise` line for a photo in good light.
- Dark video has the same frame rate as before these patches in the same light
  (about 20 fps on the CPU ISP, not 8).
- The 16:9 photo is 3968x2232, the front one 2848x1602 if set to 16:9.
- The last `grep` finds nothing. The rear camera still focuses in the dark, and in good
  light at most about 0.5 s later after opening than before.

What to bring back: both directories, and the owner's view of the photos side by side,
the ones held by hand too: too blurred means lower steps in the tuning files.

Sources: [libcamera series "frame duration control, faster AGC with digital gain,
temporal denoise"](https://lists.libcamera.org/pipermail/libcamera-devel/2026-August/061642.html)
(refused for having been written with AI; it has the same order of exposure, analogue
and digital gain, and applies the digital gain to the colour gains. Its noise
reduction is for the GPU only. No code was taken);
[digital gain for libipa's AGC](https://lists.libcamera.org/pipermail/libcamera-devel/2026-November/063618.html)
(only the titles read: rkisp1). I found no noise reduction for the CPU ISP. In that
first thread libcamera's maintainer refuses code written with AI and says a policy is
coming, so these patches probably can't go upstream as they are.
CameraX's `AspectRatioUtil` as for 0074.

#### Blue shadows and coloured dots in the dark (#347, libcamera patches 0081 and 0082, 2026-12-31)

**Tested on the PC and on the owner's two photos, not on the phone.**

**Cause of the blue:** noise around the black level is cut off below it, so its mean
stays above black. The colour gains and the steep start of the gamma curve make
most of that in blue, the channel with the highest gain in warm light. A model of
the photo's path through the software ISP with that alone gives the brightness
groups of the photo and their noise: gains of about 1.4 (red) and 3.1 (blue), noise
of 3.3 to 3.6 levels of 10 bits (3.3 expected at gain 16), and less than 1 level of
light in the darkest part. An error in the black level of one channel isn't needed
to explain it; one of a few tenths of a level can't be excluded.

**Is the whole picture too blue?** Of `17-59-34-924.jpg`, mean red, green, blue:

| | Photo | Without the floor (0081 applied to the photo) | Regular build |
|---|---|---|---|
| All | 19 17 27 | 18 19 20 | 23 11 11 |
| Darkest 5% | 10 9 24 | 9 12 14 | 5 4 5 |
| Black table | 12 12 26 | 10 14 16 | 6 4 6 |
| Wall | 25 24 31 | 23 25 25 | 34 18 12 |
| White object | 30 30 31 | 29 31 27 | 45 22 13 |
| Wooden box | 31 25 24 | 29 26 20 | 51 20 11 |

So the blue is the floor: 15 levels in black, 6 on the wall, 1 to 4 on the brightest
objects. The white balance isn't too blue, and isn't misled by noise (its sums
aren't cut off): it makes the lamp light neutral. The regular build leaves it
orange. The table keeps a little green and blue.

**Why the chart test didn't show it:** it had no black in it, and made RGB, where the
matrix comes before the gamma. The HAL asks for NV12. `colour-start -y -g -L 0.002`
(grey steps, NV12) now gives 21 19 27, the same as the phone's first photo.

**0081** subtracts the floor from U and V, per block of 2x2 pixels where the colour
matrix is applied, less with more brightness. U and V have a sign, so nothing is cut
off there. A lookup table alone can't do it: one that makes black neutral makes
dark grey yellow, and the best one found left 6 levels of blue. The amount follows from
the sensor's noise (`blackNoise` in `s5kgm1.yaml` and `s5k2x5.yaml`), the gains
and the tone curve, so it isn't tuned to this scene. The noise of the rear camera is
measured at gain 1 and 8. The front camera has the same values; only gain 1 is
measured there. Only with the colour matrix, and only on the CPU ISP.

| Simulation, 1/8 s, gain 16 x 4 | Before | Now |
|---|---|---|
| Mean of the grey steps, photo | 21 19 27 | 21 20 22 |
| Mean of the grey steps, preview | 24 14 35 | 20 18 22 |
| Largest cast of dark grey (U, V), photo / preview | 5.5 / 11.9 | 0.8 / 2.3 |
| The same in cool light | 3.4 / 9.4 | 0.8 / 1.2 |
| Recording `p347a/bright` made 670 times darker, darkest 5%, photo | 12 9 20 | 12 11 14 |
| The same, preview | 17 6 30 | 13 10 17 |

The colour chart in light 1 and 10 stays the same to the bit, the recording at gain 4
to within 2 levels. **Cost:** 9 more vector instructions per 32 pixels, also in good
light: at most 0.5 ms of the 52 ms of a 1080p frame (calculated with llvm-mca for
the A53 and A73, not measured). The NEON code gives the picture of the scalar code
to within 1 level, but for 8 of 14 million random values.

**0082, dots:** they are hot pixels: 2598 are at the same place in both photos. The
colour noise filter kept them, as no neighbour is like them. After the interpolation
a hot pixel is exactly 3x3 pixels, with nothing beside it. A far lamp can be as
small, but the lens spreads its light. So a dot loses its colour only if there is no
luma or colour beyond the noise right beside those 3x3 pixels; in doubt it stays.
(The first version limited each sample to those 3 away. The review found that far
lamps lost their colour; in the test below it changed all of them.)

- The two photos: 79% of the 2598 are gone. Of the dots of more than 60 levels
  about 275 are left of 940.
- Coloured lamps (red, green, blue, amber; weak to overexposed) drawn into one of the
  photos, with the noise of the sensor and a blur of 0.8 pixels (sigma, assumed):

| Size of the lamp in pixels | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---|---|---|---|---|---|
| Keeps its colour | 95.7% | 98.9% | 100% | 100% | 100% | 99.7% |

- Those that lose it are mostly weak and blue or red. With more blur, as by hand at
  1/8 s, fewer do (98.4% at 1 pixel and a blur of 1).
- It takes about a third of the time of the filter on the PC, so maybe 30 to 45 ms
  more per dark photo on the phone (guess). The log line now has the number of dots.
- The brightness of a dot stays, so a red or green one becomes a small grey dot.

**White balance, not changed:** a slightly warm look needs recordings, one dark scene
isn't enough. Photos to take, rear camera, both builds, from the same place, with a
sheet of white paper, something grey, something of wood and a face or hand in view:

1. a living room in the evening with the usual lamps (warm, 2700 K);
2. the same with one small lamp only;
3. a kitchen or desk with a white LED lamp (4000 K);
4. by a window in daylight without lamps, and outside in the shade;
5. a warm lamp and a window in one picture;
6. a wooden table or a coloured wall that fills the picture (grey world's weak point).

**On the phone:** a photo of the same dark room: black objects without blue, in the preview
too; few coloured dots; the wood and red things still have their colour; 1080p video
still at 19 fps; `... dots smoothed in N ms` under 200;
far lamps and LEDs in the dark still have their colour. Front camera: dark areas
without a cast, as its noise is assumed.

Sources: [purple-black after clipping noise and white balance, US 9686448](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/9686448),
[colour bias of clipped raw noise, arXiv 2607.11090](https://arxiv.org/pdf/2607.11090),
[dcraw sets negative values to 0](https://ninedegreesbelow.com/photography/dcraw-float-c-code.html),
[why to keep them](https://www.dpreview.com/forums/post/67156672),
[black point errors, J. Kasson](https://blog.kasson.com/?p=38036). All read as search
summaries only. libcamera's own [black level series](https://patchwork.libcamera.org/cover/26996/)
is about other errors, going by its summary.

### C4 second rear mode: 1920x1080 at 60 fps (#347, p347f, 2026-12-21)

**Built; tested on the phone 2026-12-21 (p347f, see "Phone result" below).** Capture 2 (`camera-raw-rear.md`, private)
found a second stock mode, "mode B", used by the stock camera for all 60 fps
video: 1920x1080 RAW10, with its own line length, frame length and binning
(mode A is 4000x3000). Its window is the
centre 3840x2160 of mode A's 4000x3000 window (both in units of the 2x2
binned quad Bayer array), scaled down by two each way.

Kernel branch `rear-1080-347` (off `qg-level-302`), two patches after 0201
(0202/0203 are taken by the open QG and lights branches; 0196/0197 are not
amended, as they were tested in that form):

| Patch | What |
|---|---|
| 0204 | `s5kgm1-regs.h`: mode B's register list (342 writes, same PLL entries as mode A), settings only; adds mode B's line/frame length macros (`S5KGM1_1920X1080_HTS/VTS`) |
| 0205 | `s5kgm1.c`: a mode table (size, line and frame length, crop rectangle, register list), `set_fmt` takes the nearest mode (`v4l2_find_nearest_size`), `enum_frame_size` lists both, `V4L2_SEL_TGT_CROP` is the mode's crop, hblank, vblank and exposure ranges follow the mode; renames mode A's macros to `S5KGM1_4000X3000_HTS/VTS` |
| 0206 | review fixes (see below) |

**Review fixes (PR #357 review, branch `s5kgm1-fixes-347`, kernel branch of
the same name off `rear-1080-347`, 2026-12-21; build only, not run on the
phone):** 0206 is a separate driver commit (0205 was already tested as p347f,
so it is kept as it was except for the macro rename). In `set_fmt` the mode
is still stored before the control updates (vblank's handler reads it) but is
restored when an update fails, and the controls are only touched when the mode
changes, so a user-set lower frame rate survives a repeated `set_fmt`. The
control handler's lock is the subdev state lock (`state_lock` is set from it
in probe), which the `__v4l2_ctrl_*` calls rely on. The macro rename moved
from 0204 into 0205: at the old 0204 the tree did not build
(`S5KGM1_HTS` undeclared; checked at the old commit and the new one).
`camera-phone.sh` now accepts only the sizes the driver lists (rear 4000x3000
and 1920x1080, front 2880x2160). Out dir `doha-mainline-kernel-out-347d`
(reflink copy of 347c, `build.sh config` on the branch): Image and modules
build, `CONFIG_VIDEO_S5KGM1=m`. A phone run of p347f's steps on this build is
still to do.

Numbers (derived, not measured):

- **Pixel rate 482 MHz in both modes.** The PLL registers (0x0300..0x0312)
  are identical in the two lists, so the pixel clock is too:
  482 MHz / (5024 x 3196) = 30.02 fps (mode A, measured 29.95),
  482 MHz / (2512 x 3194) = 60.07 fps (mode B; the stock app asked for 60).
- **Link frequency 600 MHz in both modes.** The capture's CSIPHY setup is
  identical in all runs (4 lanes, settle count 14, lane mask 0x1f), so the
  lane rate is the same 1200 Mbit/s. A mode B line, 1920 x 10 bit / 4 lanes
  every 2512 / 482 MHz = 5.21 us, needs 921 Mbit/s per lane (mode A: 959).
- **Blanking and exposure per mode:** hblank 1024 (A) / 592 (B), read
  only; vblank minimum = stock frame length - height (196 / 2114), so the
  stock rates are the maximum; exposure 8 .. VTS - 8 (3188 / 3186 at the
  default VTS), default 1000 lines.
- **Crop rectangle** in pixels of the 8032x6032 array: A (16, 16)
  8000x6000, B (176, 856) 7680x4320. `CROP_DEFAULT` and `CROP_BOUNDS` stay
  mode A's window.

Build: `ANDROID=1 KOUT=~/android/doha-mainline-kernel-out-347c
mainline/build.sh config` then `kernel` (out dir a reflink copy of
`out-302l`, config made on the branch): no doha or camera module warnings,
`CONFIG_VIDEO_S5KGM1=m`, `CONFIG_NVMEM_SPMI_SDAM=m` (not `=y`).
`checkpatch --strict`: only the usual signature notes. Image
`~/doha/mainline/android/p347f-t2400-enforcing-adbkey` (timer 2400 s,
`ADB_KEY`, enforcing).

**What libcamera picks** (read in the patched source, not run):

- The simple pipeline makes one configuration per sensor size and picks the
  smallest capture size whose **software ISP output** can hold the largest
  processed stream (`SimpleCameraConfiguration::validate()`). The CPU
  debayer keeps a 2-pixel border on each side of the width
  (`DebayerCpu::sizes()`: 4000 -> 3992), so mode B gives at most
  1916x1080. A processed 1920x1080 stream (`cam -s width=1920,height=1080`)
  therefore still runs on mode A; 1916x1080 or smaller with a 16:9 or wider
  shape runs on mode B; a raw stream (`role=raw`) of 1920x1080 runs on mode B.
- **The Android HAL never asks for mode B.** Patches 0012/0022 make every
  NV12/JPEG stream from one libcamera stream: the full size (3992x3000)
  unless a video above half the sensor size (2000x1500) wants a 1:1 crop.
  Aperture's 1080p video (preview plus 1920x1080 video) is under that, so the
  source is 3992x3000, binned per request: mode A, as in p347c (19.4 fps).
  Photos use mode A as before.
- **No 60 fps for Android apps:** `camera_capabilities.cpp` caps every
  stream's minimum frame duration at 30 fps, patch 0024 keeps the AE target
  ranges at or under 30, and the frame duration limits come from the default
  mode. Aperture would therefore not offer 1080p60. Using mode B from Android
  needs a HAL change (choose a 1080p source for a video-only set without a
  photo, accept 1916 wide or crop, drop the 30 fps cap for that set); not
  done here, as nothing on the phone shows yet that mode B streams.
  Since done in libcamera patch 0040, see "C4 mode B from the Android HAL"
  below.
- No libcamera patch changes for the second mode: the sensor helper (gain,
  black level) and the static properties are per sensor, not per mode.

**Phone test** (test unit; `persist.vendor.doha.camera 0` and reboot for
the kernel steps, as in the first phone test; `cam` is the old
`camera-tools` build):

```
cd mainline/camera
KOUT=~/android/doha-mainline-kernel-out-347c ./camera-host.sh push
CAM=rear ./camera-host.sh load
CAM=rear ./camera-host.sh cci
CAM=rear ./camera-host.sh camss
CAM=rear SIZE=1920x1080 ./camera-host.sh setup
CAM=rear SIZE=1920x1080 ./camera-host.sh capture 60   # v4l2-ctl --verbose: ~60 fps, 2400 bytes per line
CAM=rear SIZE=1920x1080 ./camera-host.sh ctrl test_pattern=2
CAM=rear SIZE=1920x1080 ./camera-host.sh capture 5    # 8 bars of 240 pixels
./camera-host.sh pull /tmp/rear1080 --width 1920 --height 1080 --stride <bytesperline> --rotate 270
CAM=rear ./camera-host.sh setup; CAM=rear ./camera-host.sh capture 30   # mode A still 30 fps
```

Then through libcamera (`persist.vendor.doha.camera.rear 1`, reboot):
`cam -c <rear path> -s role=raw,width=1920,height=1080 --capture=120`
(sensor rate; the AGC may lengthen frames in a dim room, so in daylight),
`cam -c <rear path> -s width=1916,height=1080 --capture=120` (processed,
mode B), and `-s width=1920,height=1080` (expected: mode A, as above).
Aperture 1080p video (30 fps): expect no change from p347c (HAL log
`Input 4000x3000-GRBG-10-CSI2P`, ~19 fps in the mp4), photo and the
photo/video switch still working, and no 60 fps choice.

**Phone result (p347f, 2026-12-21, test unit, logs `~/doha/mainline/logs/p347f/`).**
Mode B works, one unit. Mode A is unchanged.

- **Kernel path, mode B** (`SIZE=1920x1080`): v4l2-ctl 60 frames, steady
  delta 16.64 ms = **60.1 fps**, bytesperline **2400**, 2592000 bytes per
  frame; hblank 592 (read only), vblank min 2114, exposure max 3186, as
  derived. Test pattern 2: 8 bars of 240 pixels in the expected order (white,
  yellow, cyan, green, magenta, red, blue, black). A live 1920x1080 frame was
  pulled and debayered (`rear1080-small.png`, not inspected).
- **Mode A afterwards:** 4000x3000, bytesperline 5000, **30.02 fps**; a
  4000x3000 frame pulled. No module warnings or errors in dmesg.
- **libcamera** (old `camera-tools` `cam`, no patch 0037, so no sensor helper
  and uncalibrated softISP tuning; mode selection comes from the pipeline
  handler, which 0037 does not touch, so the result holds): `role=raw
  1920x1080` ran on mode B at **60 fps** (59.7-62 in the first frames, 60.07
  steady, 120 frames). Processed `1916x1080` ran on mode B (sensor format
  1920x1080 in the link setup; 30 fps for the first frames, median 15 fps:
  dim room, longer exposures, and the CPU debayer). Processed `1920x1080`
  ran on **mode A** (log: "Sensor format 1920x1080 not supported for this
  pipeline", links 4000x3000), 30 fps. All as predicted above.
- **Aperture regression** (the image's own libcamera, rear=1): photo saved
  (2000x1500 JPEG), 1080p video saved (1920x1080 track, 151 frames in 7.5 s =
  **20 fps**, as p347c), HAL log `Input 4000x3000-GRBG-10-CSI2P`, stream
  3992x3000 NV12, so mode A; no avc denials from the camera. No 60 fps choice,
  as expected.
- Needed on this image: `persist.vendor.doha.camera 0` for the kernel steps
  leaves `/data/vendor/doha_camera/loading` behind (the module loading by
  `camera-host.sh`), after which `doha-camera` refuses to load ("the last
  attempt hung or failed"; since #347 only after three such boots); remove that file before restarting for the
  libcamera test. `cam` also needed `/vendor/lib64/egl` in `LD_LIBRARY_PATH`
  and the `out/` IPA module and tuning (`env.sh` in the log folder).
- Ended with `doha_return.sh p347f-done`: LineageOS booted, no SIM, no mobile
  network and no rmnet address.

#### C4 mode B from the Android HAL (#347, libcamera patch 0040, 2026-12-21)

**Written, not built or run** (desk work; the container was busy). Both
changed HAL files pass a host `g++ -std=c++20 -fsyntax-only -Wall -Wextra`
with the Android.bp flags and include dirs on the patched tree; no Soong
build, no link.

Where the HAL chose the sensor mode and the cap (patched source):

- **Size:** `CameraDevice::configureStreams()` (patches 0012/0022) gives
  libcamera one NV12 stream for all processed streams: `maxSize()`
  (3992x3000) unless a large video wants a 1:1 crop. The simple pipeline
  then takes the smallest sensor mode whose processed output holds that
  size (`SimpleCameraConfiguration::validate()`), so always mode A.
- **Frame rate:** `CameraCapabilities::initializeStreamConfigurations()`
  configures each size and reads `FrameDurationLimits` (the softISP IPA's
  libipa AGC reports the sensor mode's frame length range; before patch
  0041 always the init-time mode's, see below), then caps every
  size's minimum frame duration at 30 fps (upstream, from the IPU3
  Chromebooks). `AE_AVAILABLE_TARGET_FPS_RANGES` is `{min, max}, {max,
  max}` with max the rate of the largest YUV size: 30. (The earlier note
  "the frame duration limits come from the default mode" was imprecise:
  they come from the mode each probed size lands on, and the 30 fps cap
  hides the difference.)

Patch 0040 (`android: video from a faster sensor mode, 60 fps for 1080p`):

- `initializeFastSource()`: at HAL start, list the sensor modes (the raw
  stream's sizes: 1920x1080 and 4000x3000), configure an NV12 stream at
  the full size and read its shortest frame, then for each smaller mode
  try NV12 sizes from the mode's own size down by up to 16 pixels (the
  ISP's border, which libcamera doesn't report) and keep the first whose
  shortest frame is under 90 % of the full size's. For the S5KGM1 that
  should be **1916x1080 at 16.64 ms**, rounded to 16666666 ns (60 fps).
  A camera with one mode (the front S5K2X5) gets nothing, so it is
  unchanged.
- `configureStreams()`: a stream set **without a JPEG stream** whose NV12
  streams all fit the mode (each at most 1920x1080 **and within 2% of its
  16:9 aspect ratio**) gets the 1916x1080 source (`fitsFastSource()`); the
  HAL scales each stream from it (1920x1080 up by 4 pixels of width). A
  4:3 stream such as a 1440x1080 preview would be cropped from the 16:9
  view and lose field of view, so any such stream keeps the whole set on
  the full size source (review fix). Sets with a photo, or with a stream
  above 1920x1080 (Aperture's 1600x1200 preview), keep it too.
- Static metadata: every 16:9 YUV and IMPLEMENTATION_DEFINED size up to
  1920x1080 advertises 16666666 ns as its minimum frame duration; JPEG
  sizes keep 33333333. `AE_AVAILABLE_TARGET_FPS_RANGES` gets `[60, 60]`
  after the two existing ranges, which the request templates read, so
  preview, still and video templates stay at [15, 30] and [30, 30].
- Requests: unchanged. `[60, 60]` becomes `FrameDurationLimits`
  16666..16666 us, which the AGC clamps to the configured mode, so a 60
  fps request on mode A still runs at 30. On mode B without an app range
  of 60 (template [15, 30] or [30, 30]) the sensor runs at 30 fps.

**Compile check of the HAL with patches 0001-0041 (0042 below) (item 134, 2026-12-22).**
The series applies to the pinned libcamera (`5ca8580d`) with `git apply`
as `build.sh` does, and libcamera's own meson build compiles the files
that 0040 and 0041 change. Host, not the Android toolchain: Ubuntu 24.04
container, gcc 13.3, meson 1.3.2, with libcamera's own Android headers
(`android_platform=generic`, so nothing was mounted from the AOSP tree).
Packages: `meson ninja-build g++ pkg-config python3-yaml python3-ply
python3-jinja2 libyaml-dev libgnutls28-dev openssl libyuv-dev libjpeg-dev
libexif-dev libevent-dev libdrm-dev libudev-dev`. Steps: copy the pinned
tree (`git archive`) to a scratch dir, apply the 41 patches, then in the
container `meson setup ../b -Dandroid=enabled -Dpipelines=simple
-Dipas=softisp -Dcam=disabled -Dqcam=disabled -Dgstreamer=disabled
-Dlc-compliance=disabled -Dtest=false -Ddocumentation=disabled` and `ninja
<object>` for `camera_capabilities.cpp.o`, `camera_device.cpp.o`
(`src/android/libcamera-hal.so.p/`), `softisp.cpp.o`
(`src/ipa/softisp/ipa_softisp.so.p/`) and `pipeline_simple_simple.cpp.o`
(`src/libcamera/libcamera.so.0.8.0.p/`).
Result: **all four objects compile, no error, no warning.** Not linked,
not run, and not the clang/Soong build. One scratch-only workaround, not
in the branch: the pin's meson `formats_h` target passes two
`drm_fourcc.h` files but its `gen-formats.py` takes one, so the scratch
copy appended `include/linux/local/linux/drm_fourcc.h` to the upstream one
and dropped the second argument. That mismatch is in the pinned tree, not
in 0040 or 0041.
Fixed since by patch 0042, a backport of upstream libcamera `fc7ee8f1`
(`gen-formats.py` takes several fourcc headers): the pin has the split
headers (`cc00c969`) but lacks that commit, and both headers are needed
(35 formats only in the upstream one, 21 Bayer/MJPEG only in
`include/linux/local`). With 0001-0042 on a clean `git archive` of the pin,
same container and commands, no workaround: the four objects build, no
warning.

**Phone test** (test unit, rear=1; image with 0040):

1. HAL start, `logcat -s libcamera`: one Info line for the rear camera,
   `Streams up to 1920x1080 from 1916x1080 of a faster sensor mode,
   16666666 ns per frame`; none for the front camera. No `Camera
   configuration adjusted` or configure errors; provider start time
   roughly as before (the probe adds about 5 configures for the rear
   camera, none for the front).
2. `dumpsys media.camera`, rear camera: `aeAvailableTargetFpsRanges`
   `[15 30] [30 30] [60 60]`; `availableMinFrameDurations` 16666666 for
   0x22/0x23 at 1920x1080 and smaller, 33333333 for 0x21 (JPEG) and for
   sizes above 1920x1080. Front camera: no `[60 60]`.
3. Aperture video, 1080p, **60 fps** (the frame rate choice should now be
   offered): HAL log `Stream #...` sizes all at most 1920x1080, `2 streams
   from 1916x1080` (or 1 stream), `Input 1920x1080-GRBG-10-CSI2P stride
   2400`; CameraX's `aeTargetFpsRange=[60, 60]`. Pull the mp4 and count
   frames / duration (`ffprobe -count_frames`): the goal is ~60 fps; with
   the CPU debayer it may stop lower (p347f: processed 1916x1080 ran at
   15-30 fps in a dim room), so repeat in daylight and once with
   `persist.vendor.doha.camera.gpu_isp 1`. Note the provider's CPU load.
4. Aperture video 1080p 30 fps: record which source the HAL picks (with
   Aperture's 1600x1200 preview it stays `from 3992x3000`, ~20 fps as in
   p347f; a 16:9 preview of at most 1920x1080 gives `from 1916x1080` at
   30 fps) and the mp4 rate.
5. Photos unchanged: Aperture photo `2 streams from 3992x3000`, `Input
   4000x3000-GRBG-10-CSI2P`, a 2000x1500 JPEG; a photo taken during a
   60 fps recording (if Aperture offers it) must not fail: a set with a
   JPEG stream uses the full size source, at 30 fps.
6. Photo/video switch, front camera photo and video, torch: as before.

Steps 1-3 and the file timing are scripted: `mainline/android/camera-video-check.sh
<run> [seconds]` (checks the HAL line and the `[60 60]` range, drives
Aperture by label from `uiautomator dump` (no tap position anywhere: a
missing label aborts with a screencap; it taps the VIDEO tab, opens
Aperture's secondary top bar with "Pro settings", cycles the
frame-rate button to "60 FPS", and starts and stops with the shutter, each
step checked on the next dump); it refuses to run unless
`persist.vendor.doha.camera.rear` is 1 (set it, then `test-boot.sh restart`).
**Aperture's fps control (source read 2026-12-22, #347):** the button
(`videoFrameRateButton`, text "AUTO FPS" or "<n> FPS") sits in the secondary
top bar, which every mode switch collapses; only "Pro settings" reopens it,
so p1222e's "no fps label" was a closed bar, not a missing control. It is
visible in VIDEO mode only and enabled only when the camera is idle (not
still opening) and the selected quality offers more than one fixed rate: `Camera.supportedFrameRateRanges` (the AE target
ranges) keeps only ranges with min == max and maps them to 24/30/60/120
(per-quality overlays can add or remove). Our rear HAL's `15-30 30-30 60-60`
gives 30 and 60, so 60 fps is reachable from the UI on the rear camera; the
front one (`15-30 30-30`) has one rate and a disabled button. Each tap moves
to the next supported rate in sorted order, so from AUTO the first tap gives
30, then 60, then 30 again: AUTO never comes back through the button (stored
in the `video_framerate` preference); quality is a
separate button (SD/HD/FHD/QHD/UHD from CameraX). Not yet run on the phone.

p1222d-cam, -cam2 and -cam3 failed because the dumpsys range is printed as
flat numbers (`[15 30 30 30 ]` / `[60 60 ]`, not `[60 60]`) and because the
labels are upper case ("VIDEO", so the tab was never tapped and the shutter
took photos); both are fixed with fixtures in
`mainline/android/tests/fixtures/camera-video/`; it times the mp4 with
`mainline/camera/mp4stts.py` and lists the provider's CPU from `top`).
Steps 4-6 are still by hand.

Driver follow-up from the 0206 review: patch 0221 (was 0214, renumbered: nfc-hal-235 uses 0214) restores the old mode's
hblank/vblank/exposure ranges when `set_fmt` fails halfway
(`s5kgm1_update_controls(old_mode)`, error ignored). Written, not built.

Risks: 60 fps output depends on the softISP keeping up at 1916x1080
(untested at that rate); `[60, 60]` caps the exposure at 16.6 ms, so dim
scenes get more gain and noise; mode B's view is the centre 3840x2160 of
mode A's binned 4000x3000, so 1080p video on mode B is ~4 % narrower than
before; `SENSOR_ROLLING_SHUTTER_SKEW` stays the fixed 33.3 ms, longer than
a 16.7 ms frame (the spec wants it shorter than the frame duration, which
CTS may flag); the 16-pixel border search is a heuristic tied to how the
simple pipeline picks modes.

**p347g (0040 alone): no fast mode found.** The HAL's probe ran (logcat:
configures 3992x3000, then 1920x1080 down to 1904x1064; from 1912x1080 on
the input was `1920x1080-GRBG-10-CSI2P`, so mode B), but logged no `Streams
up to` line, and `aeAvailableTargetFpsRanges` stayed `[15 30 30 30]`. Cause:
the softISP IPA took the sensor's `IPACameraSensorInfo` only at `init()` (mode
A) and kept it for every `configure()`, so its AGC reported mode A's
`FrameDurationLimits` (and exposure range, line duration, and the LSC window
from its crop) on mode B too. The 16-pixel border search was fine.

**Patch 0041** (`libcamera: software_isp: the IPA learns each configuration's
sensor mode`): `IPAConfigInfo` in `softisp.mojom` gains `sensorInfo`, the
simple pipeline fills it with the configured mode's info, and
`IPASoftIsp::configure()` stores it in the context before the algorithms
configure. The four generated files in `meson_generated/` (softisp IPA
interface, serializer, proxy) are regenerated with the tree's own
`utils/codegen/ipc` (`parser.py`, then `generate.py generate -g libcamera
--libcamera_generate_{header,serializer,proxy_h,proxy_cpp}`; needs `ply` and
`jinja2`, e.g. in a venv). Run on the unchanged mojom, that gives the shipped
files byte for byte.

## Torch through the camera HAL (#253), 2026-12-20

Approach: libcamera patch 0038 (the stock Android path, no new HAL): the rear
camera reports `FLASH_INFO_AVAILABLE` when `/sys/class/leds/white:flash` is
writable, and the module's `set_torch_mode` writes brightness 26 (of 255, the
level seen lit) or 0 there. The provider also writes 0 at start, so a crash
doesn't leave it on. Strobe/flash mode is never used. Rights: kernel built-in
`LEDS_QCOM_FLASH` (config-doha.fragment), ueventd gives the node to
`cameraserver` (the provider's uid), SELinux labels the LED's device
directory `sysfs_leds` and lets `hal_camera_default` write it.

**The QS tile still can't work**: the HAL exposes only the front camera
(S5K2X5, `Facing: Front`), and SystemUI's flashlight picks a camera with a
flash unit that faces back. So the patch gates on `CAMERA_FACING_BACK`; the
tile works once a rear camera is exposed: since #347 that is
`persist.vendor.doha.camera.rear 1` (default still 0; making it the default
is an open decision, so the tile needs rear=1 for now). Not pretending the front
camera has the LED.

Tested (run p253g, a test-only image that dropped the facing gate, logs
`~/doha/mainline/logs/p253g/`): `CameraManager.setTorchMode("0", ...)` from an
app_process program: LED node 26 for ~2.4 s, then 0; camera service logged
torch on/off; no avc denials. Without the ueventd rule the provider's
`access(W_OK)` failed (node was root 0644): p253f showed no flash unit.

Rebased on master after #347 (2026-12-21): the torch patch is now 0038, after
the S5KGM1 patch 0037 (both touch `camera_capabilities.cpp`; the series
applies to the pinned libcamera). Image `p253h-t2400-enforcing-adbkey` in
`~/doha/mainline/android/` (timer 2400 s, `ADB_KEY`, enforcing). Kernel:
branch `rear-cam-347` as is (it already holds the flash patches 0190-0192 as
0e41ed475/448342cf1/e03043ae2 and the rear camera 0195-0199; `flash-253b` is
off `bt-331` and is not needed), out dir
`~/android/doha-mainline-kernel-out-253h` (copy of 347a, reconfigured:
`LEDS_QCOM_FLASH=y`, `LEDS_CLASS_FLASH=y`, `VIDEO_S5KGM1=m`). The tile needs
`setprop persist.vendor.doha.camera.rear 1` and `test-boot.sh restart`;
making rear=1 the default is an open decision. Not yet tested on the phone.

### Torch p253h phone test (2026-12-21)

Image `p253h-t2400-enforcing-adbkey`, rear=1, logs `~/doha/mainline/logs/p253h/`.
**Observed**, one unit. The HAL side works, the QS tile does not appear:

- `dumpsys media.camera`: device 1 `Has a flash unit: true`, `Facing: Back`;
  `/sys/class/leds/white:flash/brightness` is `-rw-rw---- cameraserver
  cameraserver`. S5KGM1 probed (chip ID 0x08d1). No avc denial from the camera,
  the LED or SystemUI (only mediaprovider's `/data/local/tmp`).
- **No flashlight tile**: SystemUI's `FlashlightControllerImpl` sets
  `mHasFlashlight` from `PackageManager.FEATURE_CAMERA_FLASH` and never looks
  at the camera without it. `doha-camera-features.xml` declares only
  `camera.any`/`camera.front` (`pm list features`), so `dumpsys` shows
  `mCameraId=null`, and `cmd statusbar set-tiles ...flashlight...` drops the
  tile (`sysui_qs_tiles` reverts). So the tile needs `android.hardware.camera.flash`
  (and the back camera, `android.hardware.camera`) declared when rear=1. Not
  done in the image: the file is static and declaring a back camera with rear=0
  breaks CameraX (#239). Needs a rear-dependent feature file or rear=1 as default.
- The tile/torch was **not** toggled: I tried a bind-mounted features file
  plus `stop; start` of the framework, and the phone went to LineageOS
  recovery (cause not collected), so the run ended there. LineageOS needed
  `fastboot erase userdata` (mainline-formatted /data, zygote restart loop);
  doha_return.sh was not used. Mobile data check after boot: no SIM, no MOBILE
  network, no rmnet address.

### Torch: rear-dependent features file (p253i, 2026-12-21)

The tile needs `android.hardware.camera` and `android.hardware.camera.flash`
(p253h), but a declared back camera breaks CameraX with rear=0 (#239). So the
image ships two features files and `doha-camera.rc` picks one at boot:
`/vendor/etc/doha-camera/features-0.xml` (front only, same as the file in
`permissions/`) and `features-1.xml` (`doha-camera-features-rear.xml`: camera.any,
front, camera, flash; no autofocus, the sensor has no AF driver). An
`on post-fs-data` command does `mount none
/vendor/etc/doha-camera/features-${persist.vendor.doha.camera.rear:-0}.xml
/vendor/etc/permissions/doha-camera-features.xml bind`; init expands the
property when the command runs. SELinux: `allow init vendor_file:file mounton`
(vendor `init.te`; the stock policy only allows mounton on vendor_file dirs).

Why the order holds (system/core/rootdir/init.rc of the tree): `late-init`
triggers `post-fs-data` and later `zygote-start` as separate events, so zygote
starts only after the whole post-fs-data action list ran. Inside that list the
stock `load_persist_props` (line ~766, followed by a wait for
`ro.persistent_properties.ready`) comes before our command, because
`/vendor/etc/init/*.rc` is parsed after init.rc and same-trigger commands keep
parse order. Don't use `on load_persist_props_action`: it is a nested
`trigger`, queued behind `zygote-start`. A `on property:...rear=1` trigger would
also be queued behind it, a race with system_server's read of
`/vendor/etc/permissions` (SystemConfig reads it once at start).
Not yet tested on the phone: check `pm list features` shows camera.flash and
`dumpsys statusbar`/`cmd statusbar set-tiles` keeps the flashlight tile.

A framework restart (`stop; start`) falls into recovery through RescueParty
(p253h) unless `setprop persist.sys.disable_rescue true` is set first. A reboot
is the plain way to apply a features change, since the mount is done in init.

#### p253i phone test (2026-12-21): features mount denied by SELinux

Image `p253i-t2400-enforcing-adbkey`, logs `~/doha/mainline/logs/p253i/`.
**Observed**, one unit, rear=0 only: the bind mount never happened.
`pm list features` shows camera.any and camera.front (same as the static file,
so rear=0 is fine), but `doha-camera.rc`'s mount failed at boot:
`Command 'mount none /vendor/etc/doha-camera/features-0.xml ...
doha-camera-features.xml bind' ... failed: mount() failed: Permission denied`,
`avc: denied { mounton } for comm="init" path="/vendor/etc/permissions/doha-camera-features.xml"
scontext=u:r:init:s0 tcontext=u:object_r:vendor_configs_file:s0 tclass=file`.
The file's type is `vendor_configs_file`, not `vendor_file`, so the rule in
`sepolicy/vendor/init.te` (`allow init vendor_file:file mounton`) is the wrong
type. Fix: `allow init vendor_configs_file:file mounton;`. rear=1, the tile
and the LED toggle were not run (the mount can't work without the fix).
Phone returned to LineageOS with `doha_return.sh`; no SIM, no MOBILE network,
no rmnet address.

#### p253j phone test (2026-12-21): mount works, tile still does not toggle the LED off

Image `p253j-t2400-enforcing-adbkey` (init.te: `allow init vendor_configs_file:file
mounton`; no neverallow), logs `~/doha/mainline/logs/p253j/`. **Observed**, one unit:

- rear=0: bind mount present (`mount` lists `doha-camera-features.xml`, erofs),
  `pm list features` camera.any + camera.front only, no init mounton failure, no avc.
- rear=1 (`setprop persist.vendor.doha.camera.rear 1`, `test-boot.sh restart`): mount
  OK, `pm list features` has camera.any, camera.front, **camera.flash** but not
  `android.hardware.camera` (cause not checked; the tile needs only camera.flash).
  `dumpsys media.camera`: device 1 `Facing: Back`, `Has a flash unit: true`. No avc.
- The flashlight tile **appears** in quick settings (with the setup wizard disabled as in
  ANDROID-USERSPACE.md section on the GPU frame times). Tapping it lights the LED
  (`white:flash/brightness` 26, camera service logs `Torch for camera id 1 turned on for
  client PID 1145`), but every further tap logs "turned on" again and the LED stays at 26:
  the tile never switches it off. `dumpsys activity service SystemUIService` shows
  `mCameraId=null mFlashlightEnabled=false mTorchAvailable=false` even though SystemUI
  set the torch, so SystemUI gets no `onTorchModeChanged` (or its camera-id lookup
  fails) and believes the torch is off. Not understood yet; I wrote 0 to the LED node
  by hand (it never stayed on more than ~1 min, the 3 s limit was missed). Open: why the
  torch callback does not reach SystemUI (check CameraService torch status
  notification, `FlashlightControllerImpl.getCameraId` with the S5KGM1 logical-camera
  rule).
- Phone returned to LineageOS 24.0 with `doha_return.sh p253j-done`; no SIM, no MOBILE
  network, no rmnet address.

#### Torch: causes of p253j and the fix (p253k, 2026-12-21)

Found in the source, not yet tested on the phone:

- **The tile only ever turns the torch on**: the HAL never reported the torch
  status. `hal_set_torch_mode` (patch 0038) wrote the LED but did not call
  `torch_mode_status_change`, which `camera_common.h` requires ("the framework
  calling set_torch_mode() successfully must trigger TORCH_MODE_STATUS_AVAILABLE_OFF
  or TORCH_MODE_STATUS_AVAILABLE_ON callback"). The camera service keeps
  `mTorchStatusMap` only from that callback (`CameraService::onTorchStatusChangedLocked`;
  it starts at `AVAILABLE_OFF` when the device is added), so SystemUI only ever got
  `onTorchModeChanged(1, false)`. The tile on LineageOS 24 does not use
  `FlashlightControllerImpl` (whence its idle `mCameraId=null` in the dump) but
  `flashlight/data/repository/FlashlightRepository.kt`: `setEnabled` calls
  `setTorchMode` only if `enabled != currentState.enabled`, and its state stays
  "off", so every tap asks for "on". Fix: patch 0038 keeps the provider's callbacks
  from `set_callbacks` and reports `AVAILABLE_ON`/`AVAILABLE_OFF` after each
  successful LED write (the provider's `sTorchModeStatusChange` passes it on to
  `ICameraProviderCallback::torchModeStatusChange`).
- **No `android.hardware.camera` with rear=1**: the logcat of p253j says
  `SystemConfig: Skipping feature addition for compile-time disabled feature:
  android.hardware.camera`. Soong (`build/soong/systemfeatures/system_features.go`,
  `uniquePossibleFeatureXmlPaths`) compiles the `<unavailable-feature>` entries of
  every PRODUCT_COPY_FILES xml in `*/etc/permissions` into `RoSystemFeatures`
  (`FEATURE_CAMERA: return false`), so the static front-only file disabled the
  feature at build time and no bind mount can bring it back. Fix:
  `doha-camera-features.xml` in `permissions/` is now a `prebuilt_etc` module
  (`rootdir/camera/Android.bp`), which that scan does not read; same content, and
  `features-0.xml` still removes the feature at run time with rear=0.

Image `p253k-t2400-enforcing-adbkey` (same kernel and env as p253j). Phone test:
rear=1: `pm list features` has `android.hardware.camera` and `camera.flash`;
tile tap on then off (`dumpsys media.camera` torch events "on" then "off", LED
26 then 0, tile state follows); with rear=0 `android.hardware.camera` stays
absent and CameraX (#239) still starts.

#### p253k phone test (2026-12-21): the tile switches the torch on and off

Image `p253k-t2400-enforcing-adbkey`, test unit <test-unit>, logs
`~/doha/mainline/logs/p253k/`. **Observed**, one unit (FPC/Tianma variant;
other units not tested). Setup wizard skipped as in p253j; the tile was added
with `cmd statusbar set-tiles flashlight,wifi,...` (writing `sysui_qs_tiles`
alone did not show it) and tapped with `input tap` on its position.

- **rear=0**: `pm list features` has camera.any and camera.front only (no
  `android.hardware.camera`). Aperture starts, `Device 0 is open` (Front), no CameraX
  error or exception in the logcat.
- **rear=1** (`test-boot.sh restart`): `pm list features` now has
  `android.hardware.camera`, `.any`, `.flash`, `.front`: the `prebuilt_etc` move works.
  `dumpsys media.camera` (once the provider is up, ~35 s after boot: before that it
  lists 0 devices): device 0 `Facing: Back`, `Has a flash unit: true`; device 1 Front.
- **Tile, 2 rounds**: tap on -> `white:flash/brightness` 26, tile `checked=true`;
  tap off (1 s later) -> 0, tile `checked=false`. Camera service: `Torch for camera
  id 0 turned on/off/on/off for client PID 1122`. The off tap was needed only once per
  round; no manual write to the LED. No avc (logcat and dmesg), no ANR/hang/provider
  death. The p253j bug (never off) is fixed by the status callback.
- Not seen: `FlashlightControllerImpl`'s dump still says `mCameraId=null` (the tile
  uses the FlashlightRepository, as noted above).
- Returned with `doha_return.sh p253k-done`; LineageOS 24.0 up, no SIM, no MOBILE
  network, no rmnet address except a link-local fe80.

#### C4 stable camera ids (#347, libcamera patch 0039, image p347e)

The HAL's `cameraAdded()` used to give ids in the order libcamera added the
cameras (p253k: 0 = back, p347c: 0 = front). Patch 0039 holds the internal
cameras back until `init()` has returned from `CameraManager::start()`, then
gives ids by `properties::Location`: Back, Front, others (by libcamera id).
Hotplugged cameras later get the next free id.

- **The ids are dense, not "front = 1"**: the AIDL provider
  (`LibcameraProvider::initialize`) lists ids 0 .. `numCameras()` - 1 and
  `LibcameraDevice` rejects a bigger id, so a front-only HAL (`rear=0`) with
  only id 1 would fail the provider's start. So `rear=1`: 0 = back, 1 = front;
  `rear=0`: 0 = front. (Checked in the source, not yet on the phone.)
- **Phone run 2026-12-21 (image p347e, test unit <test-unit>; logs
  `~/doha/mainline/logs/p347e/`): passes.** `rear=0`: one camera, id 0
  `Facing: Front`, no flash, pixel array 5776x4336. `rear=1`, three
  `test-boot.sh restart` runs, identical every time: id 0 `Facing: Back`,
  flash, 8032x6032; id 1 `Facing: Front`, no flash, 5776x4336. Aperture
  opened through `android.media.action.STILL_IMAGE_CAMERA` connected to
  `CONNECT device 0` (the rear) and previewed (cameraserver client list:
  Camera ID 0, org.lineageos.aperture). Open: libcamera logs
  `Camera '/base/soc@0/cci@5c0c000/i2c-bus@N/camera@10' not described in
  the HAL configuration file` (HALConfig, both sensors, at HAL start; no
  effect seen). Not run: the earlier plan's front-only Aperture photo.
- Test plan (image `p347e-t2400-enforcing-adbkey`): 3 boots with `rear=1`:
  `dumpsys media.camera` must list id 0 `Facing: Back` (S5KGM1, flash) and id 1
  `Facing: Front` (S5K2X5) every time; then once `setprop
  persist.vendor.doha.camera.rear 0` + reboot: only id 0, `Facing: Front`, and
  Aperture opens it (front preview and photo). Camera API 1 `Camera.open()`
  and CameraX (#239) are covered by Aperture's lens switch with `rear=1`.

### Rear camera by default? Conditions and decision (#347, #239, backlog 1028, 2026-12-24)

Today `persist.vendor.doha.camera.rear` unset means front only
(`doha-camera.sh`: `REAR=1` only when the property is exactly `1`; the
features mount in `doha-camera.rc` defaults to `features-0.xml`; `check.sh`
expects 1 camera when unset). The reason is in "C4 libcamera support": a rear
sensor that fails to probe holds CAMSS, and with it the working front camera.
This section lists what flipping the default needs, what the logs show, and
the decision. Everything is **observed on one unit** (XT2019-1, test unit).

| # | Condition to flip | Met? | Evidence |
|---|---|---|---|
| 1 | Rear probes on N boots in a row with no failure (N = 10 fresh boots, not `restart`s of the framework) | **Not met** | Clean probes were seen on about 8 loads: p347b, p347c (p253k), p347e (3 restarts), p347f, p347g, p347i. Each time chip ID `0x08d1`, no CAMSS deferral, no camera SMMU fault. But they are mostly `test-boot.sh restart`s, not counted cold boots, and no run records the boot count. |
| 2 | Front still streams with the rear loaded | **Met** | p347b: 12 frames, 15 fps (66.6 ms exposure, dim room), 30 fps early frames (the "Front with the rear loaded" bullet above). p347c: front photo 2872x2160. p347e: Aperture lens switch. |
| 3 | Rear streams through libcamera and the HAL | **Met** (30 fps at 12 MP only for the first frames) | p347b `cam`: 4000x3000, 12 frames, 5-10 fps after the first three (CPU softISP). p347c: Aperture photo 2000x1500 and 1080p H.264 video at 19.4 fps. p347f/p347g kernel: mode B 1920x1080 at 60.07 fps, mode A 30.02 fps. |
| 4 | Rear 60 fps video through the HAL (`camera-video-check.sh`) | **Not met** | Patches 0040-0042 build on the host (item 134); p347i (`check.sh` no FAIL, 2 cameras) found the fast mode; p1222e: `camera-video-check.sh` stopped at "no fps label matched" (Aperture has no frame-rate button in that run), so no recorded 60 fps clip yet. `camera-modeb-347` content has had no phone run on master's hashes (SM6125-STATUS.md camera row). Not needed for the default, but nothing proves the 60 fps path. |
| 5 | Suspend cycles clean with both sensors loaded | **Not met** | The p1229 PR 672 result (#254 comment 20641) is GDSC nesting: 1 x `capture 5` + 10 x `capture 10`, 200 suspend cycles with 0 `camss_top_gdsc status stuck at`, 0 WARNING. It pushed `s5kgm1.ko`, but the log (`camera-1.txt`) does not say the rear was loaded (`rear=1`) for the loop, and the capture used the front. p1229-cfi (#364 comment 20740): camera row was open + preview with `check.sh` "1 device", so rear off; its 15 suspends were front only. Nothing suspends with the rear's regulators and GDSC paths in use. |
| 6 | A failing rear probe cannot take the front down | **Not met** | Never tested with a forced failure (e.g. `insmod s5kgm1` with the wrong I2C address, or a module that returns an error): is CAMSS held in deferral and the front lost? The design answer is yes ("CAMSS waits for the sensors of all its enabled endpoints", C4 driver section). The only reassurance is the 0199 review point: the p347a front run on a fresh boot without `rear=1` streamed. Other G8 Plus variants may have a different rear sensor part or none (not checked; only one unit exists), which is the real risk for a shipped default. |
| 7 | No extra idle power | **Not met, never measured** | No run compares idle current or `/sys/kernel/debug/pm_genpd`/regulator state of the rear's supplies with and without `rear=1`. Both sensors are loaded but idle; each should sit in power-off after probe (the driver powers down), unverified. Suspend drain on mainline is itself not measured yet (SM6125-STATUS.md "Suspend / sleep stats"). |
| 8 | Boot time cost small | **Not met, never measured** | `doha-camera.sh` waits for the rear subdev when `REAR=1`; the one extra probe (about 5 extra HAL configures per the 0040 test plan, one more sensor power cycle) has no timing in any log. |
| 9 | Product side effects handled | **Partly** | With rear on, `features-1.xml` declares `android.hardware.camera` and flash (needed by the torch tile, p253k works). Camera ids change: id 0 is Back (stable ids, patch 0039, p347e passes). Scripts and tests that expect 1 camera when unset (`check.sh`, `p74a`/`p1222c` fixtures, `doha-camera-selftest.sh`, `loader-test.sh`) would need new expectations. DW9767 actuator not driven (fixed focus), colour only plain (borrowed IMX708 matrix). |

**Decision (orchestrator, 2026-12-24): not yet. The default stays front only.**
Reason: conditions 1, 5, 6, 7 and 8 have no evidence at all, and a regression
there costs the camera that works today (CAMSS held by a bad rear probe) on
hardware variants we cannot test, for a camera whose software ISP gives
5-19 fps. Rear-by-default also needs the test expectations above rewritten.
Conditions 2 and 3 are met. No product change is made. Whoever flips it makes
`REAR=1` unless the property is `0`, defaults the features mount to
`features-1.xml`, makes `check.sh` expect 2 unless `0`, and extends
`doha-camera-selftest.sh` (unset = rear modules loaded, `0` = front only) and
`loader-test.sh`, in one separate commit.

**Ready-to-run phone test plan** (one image with `rear=1` set, test unit; run in
order, stop at the first failure; each step is 1 owner-free `test-boot.sh`
session):
1. Cold boots: `setprop persist.vendor.doha.camera.rear 1`, then 10 x
   (`adb reboot`, wait for adb, `dmesg | grep -E 's5kgm1|s5k2x5|camss'`,
   `dumpsys media.camera | grep -c 'Device id'` = 2, no `deferred`, no SMMU
   fault). Records boot count; pass = 10 of 10.
2. Both cameras stream after each of the last 3 boots: `cam -l`, then
   `cam -c <front> --capture=30` and `cam -c <rear> --capture=30` (select by
   the `camera@10` path, the list order changes).
3. Suspend: `doha_cycles 200,8` (USB off, as p1229) with the rear loaded and
   no client, then a front and a rear capture afterwards; pass = 0 `camss_top_gdsc
   status stuck at`, 0 WARNING, `pm_genpd_summary` top GDSC `off-0`. Repeat with a
   capture of each camera between every 20 cycles.
4. Failure containment: `rmmod`/reboot with `s5kgm1.ko` made to fail (push a
   module with a bad chip-ID check, or hold the rear regulator off with the
   `regulator` debugfs), boot with `rear=1`: does the front still list and
   stream? If CAMSS stays deferred, `doha-camera.sh` needs a fall-back (retry
   with `rear=0` after the wait times out) before the default can flip.
5. Idle power: screen off on a cable-free run (owner, unplugged), 30 min each
   with `rear=0` and `rear=1`, same image; compare battery `current_now`
   median or `dumpsys batterystats` drain, plus the rear regulators'
   `enable_count` and `pm_genpd_summary` camss domains. Pass = difference
   within noise (a 30 min run each, 3 repeats).
6. Boot time: `getprop` of `ro.boottime.*` / logcat `boot_progress_enable_screen`
   across the 10 cold boots of step 1 and 10 of `rear=0`; pass = median
   within 1 s.
7. 60 fps (optional, not blocking): `camera-video-check.sh` with the UI labels
   fixed (needs a labelled fps control in Aperture), or the by-hand fps step.
Then flip the default per the Decision paragraph.

### Front camera colour check tool and p239a baseline (#239, 2026-12-22)

`mainline/android/camera/chroma-check.py` (`python3 -I`, pure python; the
host has no numpy/PIL, so ImageMagick `magick` converts the input to PPM)
prints, for a still: overall mean RGB and chroma (BT.601 Cb/Cr offset from
128), grey-world gains (G=1), the centre 50 % and an NxN grid (`--grid`);
with `--chart TLx,TLy,TRx,TRy,BRx,BRy,BLx,BLy` (pixel corners of the 24
patch area of a landscape ColorChecker) per-patch mean sRGB vs the
reference values and deltaE2000. `--selftest` runs generated grey, tinted
and synthetic-chart images plus published deltaE2000 test pairs. Image
statistics only; no images are committed.

Baseline on the p239a stills (2160x2872, same near-grey wall; logs
`~/doha/mainline/logs/p239a/phone/media/`). "chroma of mean" is the chroma
of the whole-image mean colour (a global cast); "mean chroma" is the mean
of the per-pixel chroma magnitude (saturation; the number to compare with
the +70 % in the #239 comment, which used a different averaging, so only
ratios within one definition are comparable):

| still | mean RGB | chroma of mean | mean chroma | grey-world R / B gain |
|---|---|---|---|---|
| t-gpuccm (GPU, matrix) | 123.2 126.9 128.3 | 2.39 | 5.03 | 1.030 / 0.989 |
| t-gpuccm2 | 123.3 126.9 128.4 | 2.38 | 5.17 | 1.029 / 0.988 |
| t-gpunoccm (GPU, no matrix) | 125.0 127.1 128.1 | 1.41 | 2.65 | 1.017 / 0.992 |
| t-gpunoccm2 | 125.0 127.1 128.2 | 1.46 | 2.78 | 1.017 / 0.991 |
| t-cpu (CPU, no matrix) | 123.5 125.1 124.9 | 0.81 | 2.85 | 1.013 / 1.001 |
| gpuccm (other, darker scene) | 100.1 103.5 104.9 | 2.21 | 5.64 | 1.034 / 0.986 |

The matrix roughly doubles per-pixel saturation on this scene and leaves a
small global cast (R about 3 % low, B about 1 % high vs green); the
no-matrix stills have a smaller cast (R 1.7 % low). The scene has no
reference colours, so this says nothing about accuracy: still open is a
daylight shot with a ColorChecker in frame, run with `--chart`.

### Colour flashes at the start with the matrix on (#347, 2026-12-26)

**Seen (owner, p1243-install, rear, CPU software ISP):** with
`persist.vendor.doha.camera.ccm=1` photos look somewhat better, but the
preview "flashed all sorts of colors" when it started. Not seen with the
matrix off. The log
(`~/doha/mainline/logs/rear-1226/colour-flash.txt`) has no white balance
values, only `No gains curve defined`.

**Cause (measured on the PC with libcamera's own code).** The white balance
starts at gains of 1.0 for red and blue, because the tuning file has no gains
curve (that is what the log line says). The rear camera needs about 1.25 and
2.5 indoors. libcamera then moves only 20 % of the way per measurement, and the
software ISP measures one frame in four, so it takes about 40 frames, in
visible steps. All that time the picture has a green-yellow cast. The matrix
raises saturation, so it doubles the cast. At 10 fps, 40 frames is 4 seconds.
Every change of mode starts again at 1.0.

Not the cause:

- The colour temperature estimate does jump (libcamera calculates a smoothed
  value, then doesn't use it), but our tuning files have one matrix, so the
  matrix is always the same. Fix that upstream before adding a second matrix.
- The tables aren't swapped halfway through a frame: `DebayerCpu::process()`
  updates them before its threads start, and waits for the threads.
- The matrix tables don't overflow (16-bit sums, clamped before the gamma).

**Fix:** libcamera patches 0043 and 0044, only in the tuning files with the
matrix (rear and front, so also the front camera on the GPU ISP).

- `startupFrames: 6` (new in `Awb`): the first 6 measurements are used as they
  are, as the exposure control already does for its first 10. libcamera did
  this for the software ISP until its white balance code was shared between
  platforms (upstream `d5d00b9c`, August 2026).
- Only for measurements that are bright enough (at least 4 of 255 levels above
  black in each channel). The first frame is often dark, and rounding then gives
  too much blue: without this check the next frames turned blue.
- `colourGains` 1.4 / 2.1: what the first frames use. Between our indoor
  recordings (red 1.2-1.3, blue 2.0-2.6, both cameras) and a guess for
  daylight, which we have never measured.

No frames are dropped and nothing waits, so the camera doesn't start slower.
With the matrix off nothing changes: in 3 runs of 60 frames, all gains and
exposures and the 41 saved pictures per run were identical before and after the
patches.

`mainline/android/camera/test/colour-start.sh` shows it: the real statistics,
exposure, white balance, matrix and CPU debayer, with a simple model of the
sensor (2 frames of delay, noise, clipping). By default the scene is a
generated chart; the numbers below are for a recorded rear frame
(`p347a/bright`, `-i`). "Worst" is the largest colour difference with
the settled picture (Lab a, b: 5 is small, 20 an obvious tint), "settled" the
first frame from which it stays below 5.

| Scene | No matrix: worst, settled | Matrix, before | Matrix, after |
|---|---|---|---|
| As recorded (dim, indoors) | 14, 26 | 27, 38 | 10, 6 |
| Same, light much warmer | 25, 30 | 49, 42 | 26, 10 |
| Same, light like daylight | 7, 22 | 14, 34 | 7, 5 |
| 10x darker | 21, 30 | 44, 42 | 9, 10 |
| 40x brighter | 35, 26 | 70, 38 | 13, 2 |
| 40x brighter, much warmer | 44, 30 | 78, 42 | 47, 2 |
| As recorded, 5 frames of delay instead of 2 | 14, 29 | 27, 41 | 10, 12 |

What stays: in light far from the starting gains, the first 2 to 12 frames
still have a cast, then it goes away in one step.

**Later the same day:** most of the flashing had another cause, the exposure.
See "The picture jumps between dark and white at the start" below.

**Not proven:** that this is what the owner saw. The simulation gives one cast
that moves from green-yellow to neutral, not "all sorts of colors", and
nothing has run on the phone. **So the matrix stays off by default with the CPU
ISP.** There is a second reason: it costs 1080p recording its 30 fps (21-27 fps
measured on the front camera, GPU-ISP.md section 14; not measured on
the rear). To switch it on by default, change `bool ccm = mode && ...` in patch
0036 to `true`.

**Phone test** (next image with 0043 and 0044):
`setprop persist.vendor.doha.camera.ccm 1`, restart the camera provider, open
Aperture on the rear camera a few times: indoors, in daylight, and from a dark
to a bright scene. Good: the colours are right within about half a second
and don't change in steps. `logcat -s libcamera` must show `Colour matrix on`,
and no longer `No gains curve defined`; if that line is still there, the
new tuning file isn't used. Then switch between photo and video, and try the
front camera. Last, record 1080p with the matrix on and check the frame rate.

Upstream (checked 2026-12-26): no fix. libcamera's master (`9b18b442`) has the
same code. Sources:
[softisp port to the shared white balance, `d5d00b9c`](https://git.libcamera.org/libcamera/libcamera.git/commit/?id=d5d00b9c3c5d6d6d22faf2fc98f5e37df89ab52e),
[Mali-C55 port, `8cbee07`](https://git.libcamera.org/libcamera/libcamera.git/commit/?id=8cbee07),
which dropped the 4 fast frames it had,
[rkisp1: start with the gains of a default colour temperature](https://lists.libcamera.org/pipermail/libcamera-devel/2025-January/048366.html)
(the `colourGains` part of our fix),
[agc: make startup frames configurable](https://lists.libcamera.org/pipermail/libcamera-devel/2026-December/064436.html)
(the same idea for the exposure, not merged),
[white balance from neutral pixels](https://lists.libcamera.org/pipermail/libcamera-devel/2026-September/061846.html)
(better gains, not a faster start). 0043 could go upstream; not sent.

### The picture jumps between dark and white at the start (#347, 2026-12-26)

**Seen** in a screen recording of image p1244 (0043 and 0044 in, matrix on,
rear camera over a desk; `~/doha/mainline/logs/rear-1226/p1244-start1.mp4`).
The camera picture appears at 3.9 s. In the 2.8 s until the end of the recording
the mean of the picture goes (0-255) 35, 180, 23, 140, 14, 180, 130, 180, 140:
almost black, overexposed, and back, a new step about every 0.3 s. It hasn't
settled when the recording stops. The dark steps are green-yellow, the
bright ones nearly neutral. So this is the exposure, and it's probably what
the owner called "flashed all sorts of colors".

**Cause (found in the code, reproduced on the PC).** To calculate the next
exposure, libcamera must know with which exposure the measured frame was made.
The simple pipeline handler looked that up by the number of the *request*,
in a list that is filled by the number of the *sensor frame*. The sensor makes
30 frames a second and the CPU software ISP 10-14 pictures, so after a second
the two are more than 15 apart, and the list had 16 places. The exposure
control then calculates with the exposure of some other frame. Its first 10
measurements are used as they are, without smoothing, so every mistake is
visible.

**Fix:**

- Patch 0045: look the exposure up by the sensor frame, in a list of 64.
- Patch 0046: a dark picture was measured too dark (each of the 64 brightness
  classes counted as its lowest value), so the first new exposure was too long.

`colour-start.sh` can now make the ISP slower than the sensor (`-p` sensor frames
per picture, `-d` requests in flight). Number of the first picture from which
the brightness stays within 10 levels of the final one, with the recorded frame
`p347a/bright` (the numbers vary with `-p`; 12 pictures is about 1 second):

| Light (`-L`) | `-p` / `-d` | Before (0044) | After (0048) |
|---|---|---|---|
| As recorded | 2.2 / 4 | 33 | 22 |
| As recorded | 2.2 / 8 | 66 | 30 |
| As recorded | 3 / 8 | 81 | 29 |
| 5x brighter | 2.2 / 8 | 66 | 12 |
| 40x brighter | 3 / 8 | 85 | 12 |
| 10x darker | 2.2 / 8 | 26 | 30 |

What stays: the exposure still needs 2 to 4 measurements, and the software ISP
measures one picture in four. **Not proven:** the phone. The simulation shows
the same kind of jumps as the recording, not the same ones.

libcamera's master (checked 2026-12-26) still looks the exposure up by request, so
0045 could go upstream; not sent.

### Colours that pop: contrast, saturation and a cheaper matrix (#347, 2026-12-26)

**Why the picture was flat.** The black level is right (64: in the dark recordings the
darkest percent is 0 to 0.5 above it). Two things were missing:

- The colour matrix was off by default with the CPU ISP, because of its
  cost. Without it the mean chroma of the recorded frame is 9; with it 15.
- There was no contrast curve at all, only a gamma of 2.2, and no
  saturation setting. libcamera has controls for them, but the Android HAL
  never sets them and the tuning file couldn't.

We have no vendor numbers for either: the stock camera's gamma, contrast and
colour settings are in the ISP configuration, which the clean-room captures
don't include. A search for a public matrix of the S5KGM1 found nothing, so the
matrix is still the borrowed one of the IMX708.

**Patch 0048** lets the tuning file set `gamma`, `contrast` and `saturation`
(under `Adjust`). For the rear camera: gamma 2.5, contrast 1.2, and
saturation 1.15 with the matrix. The front camera is unchanged. Chosen by eye
on one recorded frame, developed with the real CPU debayer:

| `p347a/bright` | Darkest 1 % (L) | Middle (L) | Mean chroma | Chroma, 95 % |
|---|---|---|---|---|
| No matrix, before (default) | 12 | 63 | 9.4 | 19 |
| No matrix, after (default) | 8 | 62 | 10.8 | 22 |
| `ccm=1`, before | 13 | 63 | 15.5 | 31 |
| `ccm=1`, after | 8 | 62 | 20.4 | 39 |

Pictures: `~/doha/mainline/logs/rear-1226/colour-compare.png` (side by side),
`colour-before.png`, `colour-ccm1-now.png`, `colour-after.png` and
`colour-after-nomatrix.png`. That frame is out of focus (something close to
the lens), so `colour-desk-compare.png` shows a sharp one (`p347f/rear4000`)
too. It's too dark for the 8 bits that the CPU ISP reads, so it was developed with the
same steps in numpy. They show a room: keep local. Too strong or too weak: change
the three numbers in `s5kgm1.yaml`.

**Patch 0047** makes the matrix cheaper on the CPU. NV12 has one colour per 2x2
pixels, so the matrix now runs once per 2x2 block instead of four times.
The picture differs from the old one by 0.7 on average in Lab (99 %: 2.9), about what
can't be seen. NEON and plain code agree to within 1 level (checked with
qemu), and with the matrix off the picture is bit for bit the same.
Cost of the matrix per 32 pixels, from the instruction timing tables of
llvm-mca, code built with the NDK's clang:

| Core | Before, extra cycles | After, extra cycles |
|---|---|---|
| Cortex-A53 (small) | 928 | 328 |
| Cortex-A73 (big) | 386 | 105 |

If the rest of the 47 ms per frame (21.3 fps, p239a) stays the same, 1080p with the matrix
comes out near 30 fps. That is an estimate. **The matrix stays off by default
until a recording on the phone shows 30 fps**; then change `bool ccm = mode &&
...` in patch 0036 to `true`. The GPU ISP has had the matrix at 29.98 fps since
p239a (front camera, GPU-ISP.md section 14).

**Phone test (under 2 minutes):** `setprop persist.vendor.doha.camera.ccm 1`,
restart the camera provider, screen recording on, open Aperture on the rear
camera over a lit desk. Good: at most two or three brightness steps, steady
within about 2 seconds, no return to black. Take a photo. Record 10 seconds of 1080p and
check the frame rate. Repeat the recording with `ccm 0`.

### Autofocus of the rear camera (#347, 2026-12-26)

**It works on the phone** (test unit, 2026-12-30, p1250-install plus patch 0073,
indoor light, cable in). By hand with `focus_absolute`: a room with most detail
beyond 2 m is sharpest at 480, a letter at a short distance at 640; the lens
repeats its positions in both directions. The camera app on the first scene ends
at 480 and 475 by itself, within about 2.5 s of opening it, and is as sharp as
the best position by hand (64 to 67 against 60). In 10 s it searched once more
and came back to 474. The motor is off again after closing the app. The
owner's check the same day: text at 10 to 15 cm gets sharp by itself, and a tap
on something farther away focuses there. Not tried yet: video, little light. So far away is about 480, not 512 as the distance
scale assumes. Logs: `~/doha/mainline/logs/p1249-first/lens-*`,
`p1250-first/af*`.

**State (2026-12-30): all three parts work on the phone, and it is on by
default** (`persist.vendor.doha.camera.lens=1` in `device.mk`, from p1252 on):
moving the lens by hand, autofocus in libcamera and in the Android HAL. Kernel
patches 0284-0289, `dw9768.ko` in the camera modules, libcamera patches
0049-0073. With the property on 0 and a reboot the kernel offers no lens, and
libcamera and the HAL offer no focus controls. A motor that doesn't answer
should only cost the focus: the driver's probe doesn't touch the chip, and
`CameraLens::init()` and `SimpleCameraData::startLens()` go on without it (read
in the source, not tried).

**Measured on the phone (p1249, test unit; `~/doha/mainline/logs/p1249-first/`).**
The registers read `fb 03 00 02 00 00 00 03`, position 512. A higher position
focuses nearer. The sharpness of a letter close to the lens (distance not
measured), once up and once down:

| Position | 256 | 320 | 384 | 448 | 512 | 576 | 640 | 704 | 768 |
|---|---|---|---|---|---|---|---|---|---|
| Up | 21.3 | 21.9 | 23.1 | 25.0 | 28.7 | 37.5 | 45.1 | 38.0 | 30.3 |
| Down | | 22.0 | 23.1 | 25.1 | 28.9 | 37.5 | 45.2 | 38.0 | |

One peak, and no visible hysteresis. The position for far away is not measured.

**The hardware.** The lens motor is a Dongwoon DW9767 on the sensor's I2C bus
(7-bit 0x0c, supply gpio 47; `docs/clean-room/camera-raw-rear.md`). Without
power the lens rests on its springs. The stock driver type is `BIVCM`
(bidirectional), so the rest position is probably inside the focus range,
and not at one end. That would explain why photos are sharp without any
focus: at f/1.7 and 4.71 mm the depth of field is large at a few metres. Things
close to the lens are blurred (`p347a`: a cable right in front of it).

**What was wrong in the plan of 2026-12-26:**

- *"Stay within the positions the stock camera used (48-399 of 1023)."* Those
  numbers are steps, not positions: the open 4.14 driver looks each one up in a
  table (`msm_actuator_bivcm_move_focus`), and we don't have that table. The
  only real position seen is 335, which the stock camera sets once per session
  (`CFG_SET_POSITION` is written as is).
- *`dw9768` with just another compatible.* That driver goes to position 0 at
  every power-up and before every power-down. On a bidirectional motor 0
  is full current the wrong way, against the end stop.
- *A lens in the device tree is harmless until it is used.* The sensor waits for
  the lens named in `lens-focus`, and CAMSS for the sensor, so a motor without a
  driver takes both cameras away. And libcamera opens the lens when it looks for
  cameras and never closes it, which keeps the motor powered for good.
- *There is no focus algorithm upstream.* Since October there is one on the
  libcamera list, see part 2. The old parts 3 and 4 are now one part.
- The separate register check (old part 1) is in the driver now: it reads
  before it writes, and refuses a chip that doesn't look right.

**Part 1, what was made:**

| Patch | What |
|---|---|
| 0284 | Binding: `dongwoon,dw9767` |
| 0285 | `dw9768`: no I2C write to a chip without power (a similar fix is on the list since 2026-12-29) |
| 0286 | `dw9768`: the DW9767, with the limits below |
| 0287 | V4L2: the sensor has power whenever the lens has, as a sensor without power can block their shared I2C bus |
| 0288 | `motorola-doha-camera.ko lens=1` enables the motor; without it `lens-focus` is removed and all is as before |
| 0289 | Device tree: the motor, its supply on gpio 47, `lens-focus` |
| libcamera 0049 | Closes the lens after the search for cameras (Marco Ziliani's RFC patch 1/2, unchanged) |

**Limits for the motor**, all in the kernel, so no app or HAL can go past them:

- Range 256-768 around the middle (512), so at most half the current either way.
- In use, a move of more than 64 is split, with about 7 ms between the steps.
  At power-up and before power-down it moves in steps of 16.
- Before power-down the lens goes back to its rest position, so that it
  doesn't snap back.
- Power is off when nobody has the lens open (1 second later), in system
  suspend, and after a failed start. The supply stays off for at least 100 ms.
- The driver only accepts 512, the middle, as the position after power-up. From
  another one the first move could push the lens against its end stop. So
  otherwise it logs the registers, writes nothing and leaves the power off.

**Assumed, not known:** that the DW9767 has the DW9768's registers, that 512 is
"no current", and the resonance settings (the driver's defaults; wrong ones
make the lens ring or settle slowly). No datasheet, register dump or other
driver for it was found. Its relatives DW9763, GT9764 and GT9769 do have these
registers, and a GT9764 owner reports that the position reads 512 there.
Whether all G8 Plus units have this motor is also unknown; the log line
from step 2 will tell for each phone.

**Checked on the PC:** the touched objects and the device tree compile without
warnings (`W=1`, p1247k's config plus `VIDEO_DW9768=m`); the driver's moves,
refusals and power-off against a simulated chip; `camera_lens.cpp` (syntax only);
the loader's selftests. All symbols the two modules need are exported by p1247k. Not
checked: the final link of `dw9768.ko`, a full
kernel or libcamera build, the binding with `dt_binding_check`.

**Phone test of part 1** (about 10 minutes; needs an image with the patches above,
`adb root`, and `v4l2-ctl` from `~/doha/mainline/camera-tools/bin`). Put
something with fine print 10-15 cm from the lens on one side of the picture,
and something with detail 2 m or more away on the other. The phone must not
move during step 4.

```
# 1. Switch the motor on
adb root; adb wait-for-device
adb push ~/doha/mainline/camera-tools/bin/v4l2-ctl /data/local/tmp/
adb shell setprop persist.vendor.doha.camera.lens 1
adb reboot; adb wait-for-device
# (wait a minute after the lock screen, then)
adb root; adb wait-for-device

# 2. What the chip says, and is the motor off again?
adb shell 'dmesg | grep -iE "dw9768|camera-lens|doha-camera"'
adb shell 'cat /sys/bus/i2c/devices/*-000c/power/runtime_status'
adb shell 'dumpsys media.camera | grep "Number of camera devices"'

# 3. The lens node; open the camera app on the rear camera
L=$(adb shell 'for s in /sys/class/video4linux/v4l-subdev*; do
  grep -q dw9768 $s/name && echo /dev/${s##*/}; done' | tr -d '\r'); echo "$L"
adb shell am start -a android.media.action.STILL_IMAGE_CAMERA

# 4. Hold the lens open and move it: middle, both ways, back
# (redirect on the exec line itself: Android's sh closes an earlier `exec 3<>`)
adb shell "nohup sh -c 'exec sleep 300 3<>$L' >/dev/null 2>&1 &"
adb shell 'sleep 3; cat /sys/bus/i2c/devices/*-000c/power/runtime_status'  # must be: active
for p in 512 472 432 392 352 312 272 256 384 512 552 592 632 672 712 752 768 640 512; do
  adb shell "/data/local/tmp/v4l2-ctl -d $L -c focus_absolute=$p"
  sleep 2; adb exec-out screencap -p > lens-$p.png
done

# 5. Let go: is the motor off a few seconds later?
adb shell "pkill -f '[s]leep 300'"; sleep 3
adb shell 'cat /sys/bus/i2c/devices/*-000c/power/runtime_status'
adb shell 'dmesg | grep -iE "dw9768|cci" | tail'

# 6. Sharpness per position (crop to the near object, then to the far one)
for f in lens-*.png; do echo "$f $(magick $f -crop 400x400+X+Y +repage \
  -colorspace Gray -morphology Convolve Laplacian:0 \
  -format '%[fx:standard_deviation]' info:)"; done
```

PASS when all of these hold:

- Step 2: a line `registers 0-7: ..., position 512`, no `unknown registers`, `runtime_status` is `suspended`, and both
  cameras are there.
- Step 4: no error from `v4l2-ctl`. The near object is sharpest at another
  position than the far one, and their sharpness goes up and down once over the
  range. Listen: a soft tick is fine.
- Step 5: `suspended` again, no I2C or CCI errors, and the picture is as it was
  before the test.
- After that, one suspend with the lens held: repeat the first command of
  step 4 with `sleep 1200` (the sleep check takes about 600 s), close the camera
  app, check that `runtime_status` is `active`, and run
  `mainline/android/sleep-check.sh <run> 10`. The holder must still be there
  afterwards (`pgrep -f '[s]leep 1200'`) and `runtime_status` must be `active`
  again; otherwise the lens wasn't held and the test says nothing. Then look
  for new errors in `dmesg`. The app opens the rear camera again.

Stop, and switch it off again (below), if the lens rattles or buzzes, if the
picture keeps shaking at one position, or if the driver refuses the chip. With
`unknown registers` the eight bytes in the log are the result to bring back.
Write down: the register line, the position where 2 m and further is sharpest,
and the one where 10 cm is sharpest. The test unit was dropped hard, so if only the picture test fails
there, repeat it on another phone before blaming the driver.

Off again: `setprop persist.vendor.doha.camera.lens 0`, reboot. If both cameras
still stay off (three failed boots), also `rm /data/vendor/doha_camera/loading`.

**Part 2: autofocus in libcamera.** Built on Milan Zamazal's series
"Autofocus basics for software ISP" (v5, 2026-12-14; no v6 on 2026-12-30, not
merged):

| Patch | What |
|---|---|
| 0050-0066 | The 17 patches, with their authors. Only the 7th (0056) needed a merge by hand |
| 0067 | Three bugs from the review (Petr Hodina): a 32-bit difference, the end of the fine search, a reference to the old mode |
| 0068 | Contrast statistics in 8x8 zones, for each frame during a scan |
| 0069 | The lens is open only while the camera streams; each frame knows its lens position |
| 0070 | Our own search, and the controls |
| 0071 | The generated interface files |

*Why our own search.* The one of the series steps through the whole range,
then in steps of 1 around the peak, with one step for every 4th frame. Fed with the
curve above it needs 80 steps: 16 s at 20 pictures a second, 27 s at
12. That is with a lens that rests at 0. Ours rests at 512, and with that the
search ended at the far end. Its statistics are also only filled in by the
plain path of the CPU debayer, not by the one with a lens shading table or colour
matrix. The software ISP no longer calls that search; its code stays in for
a later rebase.

*How ours works* (`src/ipa/softisp/algorithms/af_search.cpp`):

- It waits until the exposure has settled, then measures the contrast at
  positions 64 apart, starting where the lens is and going uphill. It stops when
  the contrast is clearly lower on both sides, or at the end of the range, and
  puts the lens at the top of a parabola through the best three.
- The contrast is divided by the brightness. It counts in the middle quarter of
  the picture, or in the window the user tapped.
- A frame counts only if the lens was at rest during its whole exposure (30 ms
  after the driver is done). Pictures wait in a queue, so an older one
  can still show the previous position.
- In continuous mode it scans again when contrast or brightness stays changed,
  or for another region. A scan is never cut short for a region: that waits for
  the next one, 60 frames later at the earliest, and a region that hardly moved
  (70% overlap) is the same one. So an app whose region follows something can't
  keep a scan, and a photo that waits for it, from ending.
- A new tap (trigger) with another region starts a running scan again, only in
  its first 60 frames.
- A lock before the scan has measured anything puts the lens back where it was.
- With nothing to focus on, the lens goes to its rest position. Without a usable
  frame for 60 frames it gives up.
- The position stays within the driver's range (256-768), checked again in the
  kernel. At the end of a session the lens is closed, and the
  driver takes it back to rest and switches it off.

**Part 3: the Android HAL** (0072). For a camera with a lens: AF modes off, auto,
continuous picture and continuous video, trigger and cancel, the states,
one focus region (tap to focus), nearest distance 10 dioptres, and manual
distance with the AF mode off; the lens is reported as moving until it is there.
Continuous focus is the default. For a camera
without a lens the reported features, requests and results are the same as before.

**What it costs.** The statistics pass over a 3992x3000 frame on the PC, best of
80: 1.19 ms before and the same without a lens, 1.58 ms with focus. It normally
runs on every 4th frame, and on every frame during a scan. The one figure from the
phone is 8.4 ms per pass (GPU-ISP.md section 12). Scaled from that, an estimate:
about 9 ms per frame extra during a scan of a second or a few, 0.7 ms after it.

*GPU ISP* (`gpu_isp 1`; our images use the CPU ISP unless that is set). Its fast
shader takes the exposure statistics in the middle half of the width and height
(0.29 ms). The focus must see all of the picture for a tap near the edge, so it
gets a pass of its own: together 1.91 ms on every 4th frame, 1.58 ms on the
other frames of a scan. So with the lens on, the GPU ISP loses
part of what the fast shader gained.

**Guesses, to be checked:**

- The scale in `s5kgm1.yaml` (`map`): 0 dioptres at 512, 10 at 768. It only
  matters for the distances that apps see or set by hand; the search doesn't use it.
- That far away is sharp at 512 or below.
- 30 ms for the lens to come to rest.
- That the contrast of the middle has one peak in real scenes. A near object in
  front of a detailed background has two, and the search takes the first one it finds.

**Tested on the PC:** `camera/test/focus-scan.sh` runs the real statistics, CPU
debayer and focus code in a closed loop with a model of the lens, blurred as
measured above. All 37 scenarios end as they should, also with a region that
keeps moving, a lock at the start of a scan, and the statistics as the GPU ISP
takes them (without a GPU). Time to focus:

| Pictures per second | 30 | 20 | 12 |
|---|---|---|---|
| From the start of the camera | 1.1-1.6 s | 1.7-2.6 s | 2.6-4.1 s |

`colour-start.sh` (exposure and colour, no lens) and `run.sh` (HAL checks, now with
the AF states) pass. The Android modules (`libcamera`, `ipa_softisp`,
`camera.libcamera`, the tuning files) compile in the build container; no image was
built. Not tested: the GPU ISP itself with the lens on,
the pipeline handler's part (0069) and the HAL's translation of requests, which only
run on a phone. The IPU3 part of the series was not compiled: that module
doesn't build in our pinned version, in code that we didn't touch, and Android
doesn't use it.

**Phone test of parts 2 and 3** (about 10 minutes, an image with patches
0049-0072). Needed: something with fine print, and a view with detail at 3 m or more.

```
# 1. Switch the motor on, wait a minute after the lock screen
adb root; adb wait-for-device
adb shell setprop persist.vendor.doha.camera.lens 1
adb reboot; adb wait-for-device; sleep 90; adb root; adb wait-for-device

# 2. What the cameras report: rear 0 1 3 4 (order may differ), front 0
adb shell dumpsys media.camera | grep -A1 -E "afAvailableModes|minimumFocusDistance"
lens() { adb shell 'cat /sys/bus/i2c/devices/*-000c/power/runtime_status'; }
lens                                     # suspended

# 3. Camera app, rear camera. Don't tap the picture.
adb logcat -c
adb shell am start -a android.media.action.STILL_IMAGE_CAMERA
sleep 5; lens                            # active
#   a. point at the far view, wait 5 s, take a photo
#   b. fine print at 10-15 cm, wait 5 s, take a photo
#   c. back to the far view, wait 5 s, take a photo
#   d. print on one side, far view on the other: tap the print, wait 3 s,
#      photo; tap the far side, wait 3 s, photo
#      then the same with something small near a corner of the picture
#   e. record 20 s of video, going from far to near and back

# 4. Close the app
adb shell input keyevent HOME; sleep 5; lens     # suspended
adb shell 'dmesg | grep -iE "dw9768|cci" | tail'
adb logcat -d | grep -iE "lens|focus" | tail -20

# 5. The front camera: a photo, and "lens" while it is open: suspended

# 6. Off again, reboot, one photo with each camera
adb shell setprop persist.vendor.doha.camera.lens 0; adb reboot
```

PASS when all of these hold:

- Step 2: the rear camera lists four AF modes and 10.0, the front one only mode 0.
- 3a, 3b and 3c: the photo is sharp where it was pointed, without a tap,
  within 5 seconds, and the picture doesn't keep pumping when the phone is still.
- 3d: each photo is sharp on the side that was tapped.
- 3e: the video gets sharp again after each change and doesn't stutter for longer
  than the scan.
- The lens is `active` only while the rear camera is open, and there are no new
  I2C or CCI errors, no `Can't move the lens` and no `No frame with the lens at`.
- Step 6: both cameras work as before.

FAIL, and what to bring back:

- Far is blurred and near is sharp, or the other way round: the focus is outside
  256-768, or the search stopped too early. Note the position from part 1's step 4
  where the far view is sharpest.
- It scans again and again with the phone still: `kSceneChange` in
  `af_search.cpp` is too tight. Bring a video of the screen.
- `No frame with the lens at`: frames never count as steady.
- For the search itself, contrast by contrast: in the provider's `.rc` file set
  `LIBCAMERA_LOG_LEVELS` to `*:INFO,IPASoftIspAfSearch:DEBUG` and build again.

Stop and switch it off (step 6) if the lens rattles or buzzes. The test unit was
dropped hard; if only the sharpness fails, repeat it on another phone.

Sources:
[dw9768 driver](https://git.zx2c4.com/linux-dev/tree/drivers/media/i2c/dw9768.c),
[dw9768: guard set_ctrl()](https://lore.kernel.org/linux-media/20261229-dw9768-pm-set-ctrl-v1-0-f53e7ef63983@gmail.com/),
[DW9763 has the DW9768's registers](https://lore.kernel.org/linux-media/20261121-dw9763-v1-1-f215290602f0@gmail.com/),
[GT9764, position reads 512](https://lore.kernel.org/linux-media/tencent_E823072BF5C3CEE0CA3D57468F40DF200805@qq.com/),
[Giantec AN971, power timing](https://www.giantec-semi.com/juchen1123/uploads/pdf/AN971_VCM%20Driver.pdf),
[power link between lens and sensor](https://lore.kernel.org/linux-media/20260922-sensors_pm-v1-1-05adf2098b5e@adishatz.org/),
[lens power with the stream](https://lore.kernel.org/linux-media/20261208193448.28807-1-johannes.goede@oss.qualcomm.com/),
[Autofocus basics for software ISP, v5](https://lists.libcamera.org/pipermail/libcamera-devel/2026-December/064452.html)
and [its test on four phones](https://lists.libcamera.org/pipermail/libcamera-devel/2026-December/064626.html),
its reviews: [1](https://lists.libcamera.org/pipermail/libcamera-devel/2026-December/064521.html),
[2](https://lists.libcamera.org/pipermail/libcamera-devel/2026-December/064522.html),
[3](https://lists.libcamera.org/pipermail/libcamera-devel/2026-December/064523.html),
[4](https://lists.libcamera.org/pipermail/libcamera-devel/2026-December/064486.html),
[Android's AF states](https://developer.android.com/reference/android/hardware/camera2/CaptureResult#CONTROL_AF_STATE),
[close the lens when not in use](https://lists.libcamera.org/pipermail/libcamera-devel/2026-October/063061.html),
[software_isp: Add focus control](https://patchwork.libcamera.org/patch/26241/) (older, manual only),
[an earlier exposure oscillation in the software ISP](https://patchwork.libcamera.org/cover/24533) (another cause, already in our version),
[colour matrix in the software ISP, and its cost](https://lists.libcamera.org/pipermail/libcamera-devel/2025-February/048616.html).

## Long recording with playback (#238), script written 2026-12-22

`mainline/android/video-long-238.sh <run> [seconds]` (host driven; `selftest`
runs without a phone) covers the three items #238 lists as not yet tested:
a moving scene, a recording over a minute, decode during recording. **Not run
on the phone yet.**
`--app [--apk <file>]` (2026-12-22, not run on the phone either) records with
the DohaVideoRecorder test app (`mainline/android/video-recorder-app/`)
instead of Aperture: install check, `pm grant CAMERA`, `am start --ei seconds
D`, then it waits for `DONE ok` in `logcat -s DohaRec` (timeout D + 30 s) and
pulls the `FILE` path. A `FAIL:` line, a `STOP (` reason other than
`time up` (e.g. `activity paused`), `DONE failed`, a timeout, a gone app pid
or a missing camera client in `dumpsys media.camera` is a FAIL. Selftest
cases with a fake adb cover each; `--player` is refused with `--app`.

- **Scene:** the phone cannot film its own screen, so the owner must point
  the rear camera at something that moves for about four minutes (the script
  waits 15 s at the start). The checks look only at frame timing and size,
  not at the picture.
- **Recording:** Aperture, 185 s by default. Aperture has no intent that
  records unattended, so the video tab, record and stop controls are found by
  label in `uiautomator dump` (as in `camera-video-check.sh` on #347's
  branch); a missing label saves a screencap and ends the run, no blind taps.
  Everything else uses `am`/`cmd`/`dumpsys`.
- **Decode during recording:** 30 s in, the tagged clip is opened with an
  `ACTION_VIEW` intent in split-screen (`WINMODE=4`) so Aperture stays on
  screen. Settled from Aperture's source (`packages/apps/Aperture`, no
  `onPause`/`onStop` of its own): `CameraActivity` calls
  `cameraController.bindToLifecycle(this)` (CameraX `LifecycleCameraController`),
  and CameraX closes the camera and ends a `VideoCapture` recording when the
  lifecycle goes below STARTED, i.e. STOPPED. An activity that is visible but
  not focused (the other half of split-screen, since Android 10 multi-resume)
  stays STARTED/RESUMED and keeps recording; fullscreen (`WINMODE=1`) stops it,
  and freeform (5) is no better because we do not know a focus-only loss
  keeps the camera (cameraserver may evict by priority), so split-screen stays
  the route. No picture-in-picture (Aperture has no PiP support). The script
  checks `dumpsys media.camera` for Aperture 3 s after the player starts and
  FAILs with that reason if the camera is gone. Not confirmed on the phone. The clip is made with ffmpeg (testsrc2, a pure red block
  top left, tagged BT.709 limited, no audio); the host has no ffmpeg, so it
  falls back to `~/doha/mainline/logs/color-238/v1080-709.mp4` (or `CLIP=`;
  that clip must hold a red block for the colour check to find). Media volume
  goes to 0 before the player starts and back afterwards.
- **Logged** every 5 s in `sample.txt`: `top` (8 busiest), all thermal zones,
  battery temperature; plus `cam-<s>.txt` from `dumpsys media.camera`.
  `cpu-camera.txt` lists the camera and codec processes over time.
  `media-codec.txt` should show `c2.v4l2.avc.decoder`.
- **Checks** (`video-long-238-check.py`, `PASS`/`FAIL` lines): duration >= 175
  s, size 1920x1080, no frame interval > 120 ms (known-good `p1221z`: only 67 ms
  drops, 1-2 per 3 min; `p1221x` had 100.1 ms double drops, which must pass;
  the 1 s CAMSS jumps of `p1221u` fail), interval stdev < 35 % of the
  median (30 fps and 60 fps both pass; 60 fps is checked on #347's script),
  average fps reported. Colour: six screencaps while the clip plays, at least
  2000 pixels of pure red (r>=235, g,b<=25). Screencap instead of
  `screenrecord` because the host has no ffmpeg to decode a recording and the
  pixels are the same; the shifted red of an untagged clip, (255,58,0),
  fails the check.
- Logs: `~/doha/mainline/logs/<run>/video-long/`.

## `camss_top_gdsc status stuck at 'on'` after a suspend (#87, p1223f, 2026-12-22)

**Seen once.** `~/doha/mainline/logs/p1223f-1/dmesg-b1b.txt` line 2233
(kernel 7.4.0-rc5-doha, `p1223f` = 57af6fe5b): `camss_top_gdsc status stuck
at 'on'`, `WARNING: drivers/clk/qcom/gdsc.c:192 at gdsc_toggle_logic`,
`kworker` on `pm` / `genpd_power_off_work_fn`, `gdsc_disable` returned
-ETIMEDOUT (x0 = 0xffffff92). One warning (the "4 hits" in the backlog were
four lines of the same trace). It is the first s2idle cycle of that boot: `PM:
suspend entry` 549.25, freeze done 549.36, the warning at 549.75, tasks
restarted 549.89, `PM: suspend exit` 549.90. The second cycle (578.1-578.7)
is clean, and nothing about CAMSS, CCI, the sensor or an SMMU fault follows up
to the end of the log (911 s).

**What was running.** Nothing on the camera. logcat-b1b (wall time 17:43:14)
shows only the boot-time libcamera enumeration at 17:34:55 (stream
configuration, no capture) and no camera open after it; the suspend came
right after the test script set `sys.usb.config=none`. So all of CAMSS
(camss, its virtual power domain devices, the CCI) was runtime suspended.

**New.** `grep -l gdsc_toggle ~/doha/mainline/logs/*/dmesg*` finds only this
file. Boots with CAMSS loaded logged 47 suspend cycles in all (p1222c-sleep
27, p1222d-sleep 18, p1223f-1 b1b 2), all on 7.4.0-rc5: 1 of 47.

**Why a domain with idle devices is switched at all** (source,
`drivers/pmdomain/core.c` at p1223f): `genpd_finish_resume()` calls
`genpd_sync_power_on()` for every attached device in resume_noirq, runtime
suspended or not, and `genpd_complete()` queues `genpd_power_off_work_fn` once
the domain's `prepared_count` drops to 0. `pm_wq` is `WQ_UNBOUND` (no
longer freezable), so after every suspend `camss_top`, `camss_vfe0` and
`camss_vfe1` are switched on in resume_noirq and off again by separate
works that may run at the same time on different CPUs. The warning comes
from the top one of these power-off works, in the `complete` phase.

**Hypotheses, ranked.**

1. **The top GDSC is collapsed while a VFE GDSC is still on (likely).**
   In `gcc-sm6125.c` `camss_vfe0_gdsc`, `camss_vfe1_gdsc` and `cam_cpp_gdsc`
   have no `.parent`, while SDM660 (`mmcc-sdm660.c`) has
   `.parent = &camss_top_gdsc.pd` on its VFE GDSCs; the hardware nests
   them the same way (section 3.3; the vendor kernel switches top on first).
   With a parent, genpd refuses to switch top off while a child is on
   (`sd_count`), so that order is guaranteed. Without it, only our patch 0152
   orders them, and that only covers runtime PM through `vfe_get()`/`vfe_put()`,
   not the system resume path above. The rare rate fits a race: from
   `dpm_list` order, the CCI (probed before CAMSS) completes last, so the
   top work is normally queued after the VFE works and finds them done;
   only when a VFE work is late (another CPU, preempted) does top try first.
   Not proven: we have no trace of which work ran first, and whether the
   GDSC hardware really refuses a parent collapse with a child on, rather
   than finishing within the 2 ms poll, is not documented anywhere we have.
2. **A clock inside the domain is still on (less likely).** All CAMSS
   devices were runtime suspended (genpd checks that before
   `_genpd_power_off`), and the critical camera clocks (`gcc_camera_ahb_clk`,
   `gcc_camera_xo_clk`) are configuration-side clocks that are on in every
   cycle, so they would make it fail every time, not 1 in 47.
3. **Missing `VOTABLE` / `HW_CTRL` / `ALWAYS_ON` (unlikely).** sm6115 and
   qcm2290 define their `gcc_camss_top_gdsc` with the same flags as ours
   (`PWRSTS_OFF_ON`, nothing else), the downstream `trinket-gdsc.dtsi` gives
   it no `qcom,support-hw-trigger` or voting register, and a missing flag
   would also fail every time. Upstream `git log -S camss_top_gdsc` on
   gcc-sm6125 has no fix for it.

**Severity: low.** After the failed power-off genpd keeps the domain
marked on; the next attempt (at the latest the next suspend's noirq or
complete phase) succeeded without a warning, and the 578 s cycle was clean.
At worst the top GDSC stayed on for the ~28 s the phone was awake between
the two cycles. One risk is left: `SW_COLLAPSE` stays written, so if the
hardware finishes the collapse later on its own while genpd still believes
the domain is on, a camera open in that window would touch CCI/CAMSS
registers with the GDSC off (section 3.6: the CCI hangs then). Not seen.

**What decides it.** An A/B suspend loop on the phone with CAMSS loaded and
the camera idle: 200 RTC-wake s2idle cycles, count the warnings in dmesg,
with `function_graph` on `gdsc_disable` (CPU and timestamp of each GDSC's
power-off) during the loop. Hypothesis 1 predicts that every warning has the
top's `gdsc_disable` starting before both VFE ones end, and that with
`.parent = &camss_top_gdsc.pd` on `camss_vfe0_gdsc`/`camss_vfe1_gdsc`/`cam_cpp_gdsc`
the count drops to 0 (the baseline should show about 4 at 1/47).

**The fix if it holds** (candidate patch 0226 written 2026-12-22, untested on
hardware; the A/B loop above decides it): add `.parent = &camss_top_gdsc.pd` to
the three GDSCs in `gcc-sm6125.c`, as SDM660 does; that also makes 0152's
reordering a belt-and-braces measure rather than the only guard.
