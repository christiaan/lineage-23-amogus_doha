# Mainline touchscreen drivers for doha (FT8719, HX83112A)

Forgejo #87, hand-off item 1. Two new SPI input drivers for doha's two
in-cell touch controllers, with DT bindings and the DT nodes, in the
mainline tree (`~/android/doha-mainline-kernel`, branch `doha`,
v7.4). The protocol code is ported from the downstream drivers that
run on our LineageOS builds. **The FT8719 driver works on hardware**
(test unit, Tianma): touches in the test init (boot 6, `BOOT6.md`) and in
Android 17 (#176, `ANDROID-USERSPACE.md` section 15, owner check). The
HX83112A driver works since patch 0282, in a RAM-only test image on
2026-12-27 (HIMAX-TEST-PLAN.md); not run under Android.

**In tree since boot 4** (`BOOT4.md`, 2026-12-01), built in (`=y`):

| Patch | What |
| --- | --- |
| 0026 | binding `Documentation/devicetree/bindings/input/touchscreen/focaltech,ft8719-ts.yaml` |
| 0027 | `drivers/input/touchscreen/focaltech_ft8719.c`, `TOUCHSCREEN_FOCALTECH_FT8719` (Tianma panel) |
| 0028 | binding `.../input/touchscreen/himax,hx83112a-ts.yaml` |
| 0029 | `drivers/input/touchscreen/himax_hx83112a.c`, `TOUCHSCREEN_HIMAX_HX83112A` (DS panel) |
| 0030 | the nodes in `sm6125-motorola-doha.dts` |
| 0031 | the panel/touch variant selector (`PANEL-SELECT.md`) |

The out-of-tree copy that used to be in `mainline/touch/` (sources,
`Kbuild`, `build.sh`, the bindings and `doha-touch-nodes.dtsi`) was
removed when the drivers moved in tree; the patches are the only source
now (the old files are in git history). The only change on the way in:
the Kconfig entries depend on `DRM || !DRM` (as `i2c-hid` does) instead
of `DRM_PANEL || !DRM_PANEL`, since the panel follower code is in
`drm.ko` when DRM is a module.

## Hardware (from the downstream DT)

`trinket-doha-touch-overlay.dtsi` in `~/android/doha-kernel` (branch `lts`):

| | FT8719 (Tianma, our test unit <test-unit>) | HX83112A (DS, unit <himax-unit>) |
| --- | --- | --- |
| Bus | `qupv3_se2_spi` = mainline `spi2` (`spi@4a88000`), CS 0 | same |
| SPI | mode 1, 8 MHz (driver cap 10 MHz) | mode 3, 10 MHz |
| IRQ | tlmm 88, falling edge | same |
| Reset | tlmm 87, active low | same |
| Supplies | none listed (`FTS_POWER_SOURCE_CUST_EN 0`); the panel powers the touch block | none (`himax,vdd_1v8_always_on`) |
| Size | 1080 x 2280 | 1080 x 2280 |
| Firmware | `focaltech-ft8719-a0-0000-doha.bin`, 64920 bytes | `ds_Himax_firmware.bin`, 131072 bytes |

Pinctrl (`trinket-pinctrl.dtsi:1492-1565`): active gpio88/87 8 mA pull-up,
suspend 2 mA pull-down. The downstream panel driver also drives tlmm 87
(`qcom,platform-tp-reset-gpio` in `doha-panel.dtsi`); the mainline panel
drivers don't, so the touch drivers own it.

Both controllers are **zero flash**: the touch firmware lives in the
vendor partition and the host writes it into the controller's RAM after
every reset or panel power-up. That's why both drivers keep a
`request_firmware()` path. The blobs are in our LineageOS vendor tree
(`vendor/motorola/amogus_doha/proprietary/vendor/firmware/`); the
`himax-HX83112A-doha.csv` next to them is self-test limits, not needed.
Downstream, Motorola's userspace wrote the FocalTech file name into a
sysfs node; in mainline the name comes from the DT `firmware-name`.

## Existing mainline drivers and pending series

Checked before writing new drivers (lore and the web, 2026-12-01):

- `edt-ft5x06.c` supports `focaltech,ft8719` since 2024 (Joel Selvaraj, for
  the Poco F1 EBBG panel), but only on I2C with the FT5x06 register map;
  Joel's own standalone FTS driver series (2023) was dropped because of
  that. doha's FT8719 is on SPI with FocalTech's packet protocol (status /
  command / data packages, CRC-16 on reads) and has no flash. No pending
  FocalTech SPI series found.
- `himax_hx83112b.c` (I2C, Job Noorman) has the same event format (56-byte
  event stack, big-endian points, byte-sum checksum) and the same AHB
  register bridge, and the new driver follows it there. It has no SPI
  transport and no zero-flash firmware loading. The Himax HID-over-SPI
  series (HX83102J, 2023-2024) is a different, HID-based protocol and isn't
  merged.
- Upstream route, later: extend `himax_hx83112b.c` into a core plus I2C
  and SPI transports and a zero-flash loader, rather than a second Himax
  driver. For now a separate driver keeps the out-of-tree build simple.

## What was ported

**FocalTech** (`focaltech_0flash_mmi_doha`, the module doha's LineageOS
loads):
- SPI framing (`focaltech_spi_v1_1.c`): one-byte package type, first byte
  sent alone with a 30 us gap, 150 us chip-select-high time, busy polling
  through status packages, the length bytes the application firmware wants
  after each command, CRC-16 (CCITT, init 0xffff, LSB first = the kernel's
  `crc_ccitt()`) on every read.
- Firmware download (`focaltech_flash_ft8719.c`): reset into the ROM boot
  loader, check boot ID 0x87 0x19, write program RAM in 64 KiB packets (or
  4 KiB if the boot loader lacks fast download), compare the controller's
  ECC with the host's, start the application, wait for chip ID 0x87 in
  register 0xa3.
- Touch reports: the same 90-byte read as downstream (2 header bytes, 10
  points of 6 bytes, the 28-byte gesture area the downstream build reads
  too, so the CRC window matches what runs today); multitouch through
  `input_mt` slots by contact ID, pressure and touch major as downstream.
- Recovery: a report starting `0xef 0xef 0xef` means the controller fell
  back to its boot loader; the driver reloads the firmware.
- Sleep: register 0xa5 = 3, then reset held low (doha has no
  `focaltech,always_on_vio`).

**Himax** (`himax_v2_mmi` with `HX_ZERO_FLASH` and the HX83112 IC file):
- SPI framing: write `0xf2 reg data...`, read `0xf3 reg 0x00` then data;
  AHB access through bus registers 0x00/0x08/0x0c with burst mode (0x13,
  0x0d) for longer transfers.
- Detection: pin reset, "safe mode" password (0x31/0x32), TCON and ADC
  reset, IC ID 0x83112a at 0x900000d0.
- Firmware download (`himax_mcu_firmware_update_0f` / `himax_zf_part_info`):
  partition table at 64 KiB in the image; part 0 is the code (48 KiB to
  SRAM 0x08000000, its hardware CRC must come out 0); the other 7 parts are
  config blocks gathered into one 5152-byte buffer at 0x10006a00, checked
  against a software CRC-32C (the kernel's `crc32c()`, no final inversion).
  Checked offline against the blob: CRC-32C over the code part is 0, which
  confirms the CRC variant.
- Start: flash reload register cleared, firmware control register cleared,
  pin reset starts the firmware.
- Events: as `himax_hx83112b`, with burst read switched off around the
  event stack read as downstream does. Five all-zero events in a row
  (downstream's ESD check) trigger a firmware reload.
- Stop: IRQ off, reset held low (downstream suspend only disables the IRQ;
  the panel then powers off).

**Both**: `touchscreen_parse_properties()` (size, inversion, swap),
`input_mt` with `INPUT_MT_DROP_UNUSED`, reset and IRQ from DT, optional
`vcc`/`iovcc` supplies (doha has none; the regulator core gives dummies),
SPI mode forced in the driver as downstream did, threaded IRQ with
`IRQF_NO_AUTOEN` until firmware runs, firmware cached after the first
load. Power-up and power-down follow the panel through the DRM **panel
follower** API when the node has `panel = <&...>` (as `i2c-hid` does),
otherwise probe starts the controller and system suspend/resume stop and
restart it. Firmware loading runs from a work item so it doesn't delay the
panel.

## What was dropped, and why

Not needed for touch to work, or Android/Motorola-specific:
- procfs/sysfs debug and factory-test nodes, the APK debug channel, raw
  data dumps, self-test (`himax_debug.c`, `focaltech_ex_fun.c`, the csv).
- Double-tap-to-wake gestures and Motorola's sensor-class wrapper
  (`FOCALTECH_SENSOR_EN`, `HIMAX_V2_SENSOR_EN`, `HX_SMART_WAKEUP`); palm
  sensor. Gesture wake would need an always-on panel supply and wake IRQ;
  a follow-up if wanted.
- Charger (USB) notifier and the "charger mode" register, glove/cover
  modes, the pen notifier. These tune touch for noise; worth adding back if
  touch gets noisy while charging (FocalTech register 0x8b, Himax
  `HX_USB_DETECT_GLOBAL`).
- ESD check thread and point-report-check timer (FocalTech): replaced by
  the 0xef recovery above.
- Flash-based firmware update paths, embedded firmware arrays, the
  `msm_drm` notifier (replaced by the panel follower), pinctrl state
  switching in the driver (the DT "default" state is enough), the
  Motorola module loader (`himax_modular_table.h`).

## The two-panel problem

Both controllers sit on CS 0 of `spi2`. The SPI core refuses a second
device on a chip select in use, so the two nodes can't both be enabled and
"probe both, bind the present one" can't work as such. Downstream, the
Motorola kernel evaluated a three-string status (`"/chosen",
"mmi,panel_name", "tm_ft8719_fhd_vid"`) against `/chosen/mmi,panel_name`
from the boot loader; mainline has nothing like it.

**Solved since boot 4** by the variant selector
(`drivers/soc/qcom/motorola-doha-variant.c`, patch 0031, design in
`PANEL-SELECT.md`): in the DT the FT8719 node is `okay` and the HX83112A
node `disabled` (the Tianma default, matching `panel@0`); early in boot
the selector reads `/chosen/mmi,panel_name` or the command line's
`msm_drm.dsi_display0=` and flips both statuses and the panel compatible
on DS units. What to look for in the log: `BOOT4.md`.

Second line of defence, unchanged: each driver checks its chip's ID
before it starts the controller (at the first panel power-up, since both
nodes follow the panel), so a wrong choice fails with `-ENODEV` and a
clear message. The wrong controller then only sees a reset and the other
chip's ID handshake (for the Himax driver that includes its stop-MCU
register writes), which **should** be harmless; untested.

## DT integration (done in patch 0030)

- `spi2` and `gpi_dma0` enabled, the two nodes, two `tlmm` states
  (`ts_int_default`, `ts_reset_default`). Label names avoid the
  downstream labels kept in the dtbo sink (`ts_int_active` and friends),
  so ABL's overlay still lands on the stubs (checked with
  `ufdt_apply_overlay`, `BOOT4.md`).
- Both nodes have `panel = <&panel>;`, so the drivers start the
  controller (and load the firmware) at each panel power-up. Side
  effects: the touch device only probes once the panel driver has probed
  (fw_devlink treats `panel` as a supplier), and in the `-fb` image
  (`msm.modeset=0`, no panel device) touch never probes.
- Config (`mainline/config-doha.fragment`, all built in because our init
  loads no modules): `SPI_QCOM_GENI`, `QCOM_GPI_DMA` (`spi2` lists GPI
  DMA channels; as a module, fw_devlink would hold `spi2` back), both
  touch drivers; `CRC_CCITT` is selected.

## Firmware

Built-in drivers load the firmware before any root filesystem is
mounted, so the two blobs must be **in the initramfs** at
`/lib/firmware/qcom/sm6125/motorola/doha/` (names as in the DT's
`firmware-name`), copied in at build time from our LineageOS vendor tree
and never committed to git. `CONFIG_EXTRA_FIRMWARE` was rejected: it puts
Motorola blobs into the kernel image and makes the kernel build depend
on vendor files. A failed load is retried at the next panel power-up, so
a later init could also supply the files from the phone's vendor
partition and blank/unblank the screen. Boot 4's initramfs doesn't have
them; boot 5's does (`mainline/firmware/stage-firmware.sh`, `BOOT5.md`).

**In the Android product (M4, #176):** the M2 image had the blobs
nowhere, so touch never started (`failed to load ...: -2` at 2 s, at
the panel re-init when SurfaceFlinger takes over, and on every wake).
The product (`device.mk`) now copies both blobs from the vendor tree
into the first-stage ramdisk at `/lib/firmware/qcom/sm6125/motorola/doha/`
(the load at the first panel power-up, ~2 s, before init runs) and into
`/vendor/firmware/qcom/sm6125/motorola/doha/` (since #1091, kernel patch 0306,
without that directory: `/lib/firmware/` and `/vendor/firmware/` themselves, as in
the regular build), with
`firmware_class.path=/vendor/firmware` on the command line for any load
after first-stage init has freed the ramdisk. The drivers keep the blob
in RAM after the first load, so blank/unblank (panel unprepare/prepare,
which since #154 really cycles the LCDB bias) reloads the controller
from memory. Results: `ANDROID-USERSPACE.md` section 15.

## Build and checks

`mainline/build.sh` builds the drivers into the kernel and compiles
both objects with `W=1` in its `panels` step. Results (2026-12-01, boot
4): 0 warnings with `W=1`, checkpatch `--strict` clean apart from the
usual Signed-off-by/MAINTAINERS notes, `make dt_binding_check` for both
bindings clean, `dtbs_check` on the doha DTB clean apart from the sink.

## Untested, and the guesses most likely to be wrong

Everything on hardware. In rough order of risk:
- **Start after panel prepare.** With `panel = <&panel>` the drivers
  start the controller from a work item after the panel's prepare
  (downstream: after the unblank completed). If the controller needs the
  display fully on first, move the start to `panel_enabled`. Without the
  `panel` property they would instead depend on the boot loader's panel
  power staying on.
- **FocalTech report read length and CRC.** The read with no command
  carries a CRC; the length (90 bytes) copies the downstream build, which
  is assumed to be what the controller's CRC window expects.
- **Himax SPI framing at boot.** Downstream retried every SPI read 3 times
  and ignored many errors; this driver fails the start on the first SPI
  error. If starts fail intermittently, add retries.
- **Reset ownership.** Mainline panel drivers don't touch tlmm 87. If the
  panel needs the touch reset released for the display to come up (it is
  part of the panel's own power sequence downstream), the panel driver
  needs it too, shared with the touch driver.
- **SPI mode forced in the driver** (mode 1 FocalTech, mode 3 Himax) as
  downstream; DT `spi-cpha`/`spi-cpol` are ignored.
- **Compatible strings** `focaltech,ft8719-ts` and `himax,hx83112a-ts` are
  provisional: `focaltech,ft8719` is already the I2C part in
  `edt-ft5x06.yaml` and `himax,hx83112a` the panel. Upstream review may
  ask for `focaltech,ft8719` on SPI with `edt-ft5x06.yaml` extended.

First test: boot 5 has the firmware in its initramfs (FT8719 unit): check
its report (`BOOT5.md`, `touch log:` and `input:` lines) for the download
after the panel comes up. `evtest` needs a later initramfs with a shell.

## Next steps

- ~~Firmware in the initramfs~~: done in boot 5 (`BOOT5.md`).
- ~~FT8719 on hardware~~: done (boot 6, #176).
- Hardware test of the HX83112A on the Himax unit (`fastboot boot` only,
  with the owner's go-ahead).
