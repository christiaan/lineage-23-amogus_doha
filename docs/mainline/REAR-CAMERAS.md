# Rear cameras on mainline: desk study (#239)

Desk study, 2026-12-18. Nothing flashed, built or traced. Labels:
**source** (file:line or URL), **guess**. Companion to `CAMERA.md` (front
camera bring-up, sections 2, 3.5 and 5 have the first overview, this note
goes deeper on the rear side). Clean-room: this note holds only what public
or DT sources say; sensor register tables and I2C addresses must come from
the #127 observation method (`docs/clean-room/camera-raw.md`, private) by a
documenter, never be copied into patches by the implementer.

Trees: downstream DT `~/android/doha-kernel/arch/arm64/boot/dts/qcom/trinket-doha-camera-overlay.dtsi`
(`DT` below), mainline `~/android/doha-mainline-kernel` (v7.4, `ML`),
`~/android/doha-24.0/out/target/product/amogus_doha/vendor/etc/camera/camera_config_doha.xml` (`XML`).

## 1. Per camera

| | Main 48 MP (slot 0) | Depth 5 MP (slot 2) | Ultra-wide 16 MP (slot 3) |
|---|---|---|---|
| Sensor (XML lib name) | Samsung S5KGM1 `mot_s5kgm1sp_doha`, f/1.7 4.71 mm (XML:89-111) | Samsung S5K5E9 `mot_s5k5e9`, f/2.2 1.98 mm (XML:137-158) | OmniVision OV16885 `mot_ov16885`, f/2.2 2.24 mm (XML:160-181) |
| CSIPHY / CSID | 0 / 0 (DT:434, XML CSIDCore 0) | 1 / 1 (DT:531) | **2 / 2, shared with the front camera** (DT:576) |
| Lanes | LaneMask 0x1f: 4 data + clock (XML:99) | LaneMask 0x7: clock + 2 data (XML:145) | 0x1f: 4 data (XML:169) |
| CCI master | 0 (DT:`qcom,cci-master`) | 1 (same bus as the front sensor at 0x10) | 0 (same bus as the main sensor) |
| MCLK | MCLK0 (gpio 34) | MCLK2 (gpio 36) | MCLK3 (gpio 44) |
| Reset GPIO | tlmm 48 | tlmm 46 | tlmm 41 |
| Supplies | VIO = L12A 1.8 V; AVDD tlmm 49 and DVDD tlmm 45 (GPIO load switches, voltages unknown); AF supply tlmm 47 (DT:453-457) | VIO L12A; AVDD tlmm 132, DVDD tlmm 84 (DT:549-552) | VIO L12A; AVDD 132, DVDD 84 (both shared with depth), plus mux gpio 27 (DT:593-597) |
| Actuator | DW9767 (`mot_dw9767`, XML:90), CCI master 0 | none | none |
| OIS | none (DT has no OIS node, `camera-stack.md`) | none | none |
| Flash | PMI632 (DT:439) | none | PMI632 (DT:580, XML:164) |
| EEPROM | cell 0 | cell 2 | cell 3 |
| I2C address | **unknown**, DT names none (`camera-stack.md`:174) | unknown | unknown |
| Upstream driver | **no** | **no** | **no** |

Upstream check (source): `git grep -il s5kgm1|gm1|ov16885|s5k5e9` over
`drivers/media/i2c` and the media bindings in ML finds nothing. Nearest
siblings in ML: `s5kjn1.c`, `s5kjn5.c`, `s5k3m5.c`, `s5k5baf.c` (other
parts), `ov5675.c`, `ov5695.c`. A web search (lore, patchwork, 2026-12-18)
found no S5KGM1, OV16885 or S5K5E9 patches either (it surfaced S5K3M5,
S5KJN5, S5K3T2, S5K3L6: https://lwn.net/Articles/1094272/ and neighbours;
snippets only, not opened). So all three are written from scratch.
Actuator: `dw9768.c` (ML) has compatibles `dongwoon,dw9768` and
`giantec,gt9769`; DW9767 is guess-compatible (CAMERA.md section 2), needs a
register trace. `dw9714.c`, `dw9719.c`, `ak7375` exist too.

Laser AF: ST VL53L0 per DT (`stmvl53l0@29` on `qupv3_se3_i2c`, gpios
tlmm 57 xshutdown, 70 vana, 58 int; DT:67-70) and VL53L1 per the blobs, so
it is not on CCI and not a V4L2 camera. Mainline has `drivers/iio/proximity/vl53l0x-i2c.c`
and `vl53l1x-i2c.c`. It is a separate item (SENSORS.md); libcamera has no
use for it in the simple pipeline. Skip for the camera work.

## 2. What mainline DT needs (guess where marked)

Pattern: the front camera in `sm6125-motorola-doha.dts` (ML, lines 345-420):
`camera@10` under `&cci_i2c1`, MCLK clock with `assigned-clock-rates`,
`reset-gpios`, `vdda/vddd/vddio` supplies, a `port` with `data-lanes` and
`link-frequencies` pointing at a camss `port@N` endpoint, nodes `disabled`
and enabled by `motorola-doha-camera.ko`.

- Main: `&cci_i2c0` node; camss `port@0` with `data-lanes = <0 1 2 3>`
  (front uses `<0 1 2 3>` on the camss side and `<1 2 3 4>` on the sensor
  side, DT lines 355 and 385); MCLK0 (gcc), reset gpio 48, AVDD gpio 49 and
  DVDD gpio 45. **Those two switches are already the front camera's
  `vreg_cam_front_avdd/dvdd`** (ML lines 145-160, gpio 49 and 45): rename
  them `vreg_cam_avdd/dvdd` and share one node; two `regulator-fixed` on
  one GPIO would conflict (guess: shared rail, matches DT, needs
  schematic). AF supply gpio 47 as a third regulator for the DW9767 node.
  `camss` `port@0` exists in sm6125.dtsi (disabled, lines 2477-2489).
- Depth: `&cci_i2c1` (second device next to the front one: needs a
  different address from 0x10, unknown); camss `port@1`, `data-lanes = <0 1>`;
  MCLK2, reset 46, AVDD 132, DVDD 84 (a second rail pair).
- Ultra-wide: `&cci_i2c0`; camss `port@2` **shared with the front camera**.
  Gpio 27 switches CSIPHY2 between front (low, ML line 1071: "low selects
  the front camera") and ultra-wide (high, guess). Needs a mux that the
  graph knows: options (guess) a `video-mux`-like node that CAMSS sees as
  two inputs, or each sensor driver driving gpio 27 in its power-on. The
  second is simple but only valid while the two are never on at once; the
  first is right but more work. VFE/CSID side: both would use CSID2.
- CCI buses: main and ultra-wide share master 0, depth and front share
  master 1, so four distinct 7-bit addresses must be known first. Note the
  VCM and EEPROMs live on the same buses (EEPROM addresses unknown).
- MCLK: `GCC_CAMSS_MCLK0/2/3_CLK` exist in `gcc-sm6125.c` (CAMERA.md 3.3);
  pinctrl for each MCLK pin, new `cam_*` states in the DT.
- PMI632 flash: `leds-qcom-flash.c`, outside this scope (PMI632-CHARGER.md:421).

## 3. libcamera: several cameras on one CAMSS

source (`external/libcamera/src/libcamera/pipeline/simple/simple.cpp` in the
24.0 tree): `locateSensors()` collects every `MEDIA_ENT_F_CAM_SENSOR`
entity (lines 1300-1360) and `match()` makes one `Camera` per sensor
(1429-1530). Concurrency is by shared pads (header comment, lines 155-170):
two cameras are mutually exclusive if their shortest paths share a pad,
and `start()` fails if a pad is taken. So several sensors on one CAMSS
work, one Camera each.
CAMSS's graph (ML `camss.c`:5190-5280) links every CSIPHY to every CSID, every CSID to
every ISPIF line and every ISPIF line to every VFE line. guess: the
shortest paths of different cameras differ in CSIPHY/CSID but can end in
the same ISPIF/VFE line, so only one camera streams at a time. That is fine
for the Android HAL (one back camera open at a time, as the front camera
already works), but a dual-camera or logical multi-camera request would
need work (not planned). The libcamera Android layer would list four
cameras; ids need `doha-camera-features.xml` per sensor (existing front
entry is the model; patch 0009 `libcamera-add-the-Samsung-S5K2X5` shows
what a sensor needs: a helper, pixel array and properties).
Each new sensor also needs its libcamera `CameraSensorHelper` (gain
model, black level) and softISP tuning (colour matrix, patch 0027).

## 4. Effort and order

Scale as CAMERA.md (S <= 2 days, M ~ 1 week, L several weeks).

| Camera | Needs | Effort | Why |
|---|---|---|---|
| Main S5KGM1 | trace (addr, chip ID, power sequence, binned mode tables), driver, DT, DW9767 (try dw9768) | L (driver + AF: L, first RAW frame: M-L) | most valuable (every photo app); 4 lanes like the front; no mux; rails already modelled |
| Depth S5K5E9 | same, no actuator | M | 2 lanes, simplest; little user value alone, but proves a second camera on the HAL (guess: public driver knowledge is thin, no datasheet) |
| Ultra-wide OV16885 | trace, driver, PHY2 mux, second rail pair | L | needs the mux decision and sharing with the front camera |

Recommended order: **main, then depth (cheap proof of multi-camera and
the second CCI master), then ultra-wide.** Do AF (DW9767) after the first
main RAW frame; softISP has no AF logic (CAMERA.md section 6), so an
app-visible fixed focus is the realistic first state (guess).
Variant caveat: only XT2019-1 was checked; other SKUs may have other
sensors (CAMERA.md section 2).

## 5. First step

A documenter session (clean-room, `tools/camera-obs/`, #127 method) on the
test unit with the downstream kernel: open camera id 0 in the stock HAL and
record, for slot 0 only, the CCI ioctl trace: slave address, chip ID
register and value, power-up order and delays (supplies, MCLK, reset),
and the register list of one binned mode (12 MP) plus the stream on/off
registers, into a private `camera-raw/` table like the front camera's.
Same run gives the DW9767 address and its write format. Implementer next:
a probe-only `s5kgm1.c` that powers the sensor and reads the chip ID
(DT node disabled, enabled by `motorola-doha-camera.ko` like the front
one), to confirm lanes, rails and shared GPIOs before streaming.
Open points: I2C addresses (all), lane order of the main camera
(`LaneAssign` 0x4320 equals the front's, XML:100, so `data-lanes = <1 2 3 4>`
is the guess), voltages of the load switches.
