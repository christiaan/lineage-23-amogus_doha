# doha on mainline Linux: boot 4 (touch, panel variant selection)

Ticket #87. Boot 4 is boot 3 (`INTERCONNECT.md`) plus the two touchscreen
drivers in tree and a board driver that picks the panel and touch pair
from what the boot loader reports, so **one boot image serves both doha
variants** (Tianma + FocalTech FT8719, DS + Himax HX83112A). Built and
validated on the host, **not booted** (2026-12-01). The selector ran on
qemu with a test DT (below); nothing ran on a phone.

## Images

| File | What |
|---|---|
| `~/doha/mainline/boot-mainline-4.img` | boot 4 |
| `~/doha/mainline/boot-mainline-4-fb.img` | same, with `msm.modeset=0` (no DRM; also no touch, see below) |
| `~/doha/mainline/boot-mainline-4.sha256` | checksums of both |
| `~/doha/mainline/boot-mainline-4/` | `Image.gz-dtb`, DTB and initramfs that went into them |

Boots 1-3 are unchanged (their sha256 files still check). Built when
`mainline/build.sh` defaulted to `NAME=boot-mainline-4`; it refuses the
names of earlier boots before any step runs (before, the `initramfs` step
could rewrite an earlier image's directory), and since boot 5
(`BOOT5.md`) it refuses `boot-mainline-4` too. Same initramfs (`init.c`)
and command line as boot 3.

## What's new (patches 0026-0031)

| Patch | Change |
|---|---|
| 0026 | binding `input/touchscreen/focaltech,ft8719-ts.yaml` |
| 0027 | `drivers/input/touchscreen/focaltech_ft8719.c` + Kconfig `TOUCHSCREEN_FOCALTECH_FT8719` |
| 0028 | binding `input/touchscreen/himax,hx83112a-ts.yaml` |
| 0029 | `drivers/input/touchscreen/himax_hx83112a.c` + Kconfig `TOUCHSCREEN_HIMAX_HX83112A` |
| 0030 | `sm6125-motorola-doha.dts`: `spi2` with both touch nodes (FT8719 `okay`, HX83112A `disabled`), both with `panel = <&panel>`, two `tlmm` states, `gpi_dma0` enabled |
| 0031 | `drivers/soc/qcom/motorola-doha-variant.c` + Kconfig `QCOM_MOTOROLA_DOHA_VARIANT`: the variant selector |

The drivers are the ones from `TOUCH.md`, unchanged apart from the Kconfig
dependency (`depends on DRM || !DRM`, as `i2c-hid` has, because they call
the DRM panel-follower code). Config fragment additions, all `=y` because
our init loads no modules: `SPI_QCOM_GENI` and `QCOM_GPI_DMA` (both `m` in
arm64 defconfig; `spi2` lists GPI DMA channels, so with GPI DMA as a
module fw_devlink would hold `spi2` back forever), the two touch drivers
and the selector. `CRC_CCITT` is selected by the FocalTech driver.

## The variant selector

**Where:** `drivers/soc/qcom/motorola-doha-variant.c`, built in (`bool`),
runs at `arch_initcall`. Why there: `drivers/platform/arm64/` would be the
natural home for arm64 board drivers, but its Makefile says it takes only
EC-like drivers; the closest precedent (`chromeos_of_hw_prober.c`) lives in
a vendor-family directory (`drivers/platform/chrome/`) that doesn't fit a
Motorola phone, and a new directory for one file is more patch for
nothing. `drivers/soc/qcom/` already holds Qualcomm platform glue keyed on
the machine (pd-mapper's per-SoC tables), the code consumes what
Qualcomm's ABL hands over, and its Kconfig depends on `ARCH_QCOM`. It
isn't meant for upstream in any directory (`PANEL-SELECT.md`, "Upstream
practice").

**What it does**, only when the root is `motorola,doha`:
1. Reads `/chosen/mmi,panel_name` and the last `msm_drm.dsi_display0=` on
   the command line (up to `:`, ignoring anything after `--`).
2. Maps them with a table: `tm_ft8719_fhd_vid` / `dsi_ft8719_tm_vid_display`
   = Tianma FT8719; `ds_hx83112a_fhd_vid` / `dsi_hx83112a_ds_vid_display` =
   DS HX83112A. `/chosen` wins, the command line is the fallback.
3. Finds the panel node (by either panel compatible) and the two touch
   nodes (by compatible), accepting only nodes whose parents are all
   enabled, so the boot loader's dtbo copies in the disabled `/dtbo-sink`
   are never touched (and there are none with these compatibles today).
4. Applies one OF changeset: panel `compatible`, FT8719 `status`, HX83112A
   `status`, each only if it differs. Kept for good, never reverted.

This runs before `of_platform_default_populate_init()`
(`arch_initcall_sync`); the panel device appears when the DSI host
probes and the touch devices when `spi2` registers, both later still.
Nodes are found by compatible, not by label or path: our DTB has no
`-@` symbols for real nodes (only the sink's hand-written `__symbols__`).

**Log lines** (`dmesg | grep doha-variant`), one of:

| Line | Meaning |
|---|---|
| `doha-variant: Tianma FT8719 panel and touchscreen, from /chosen/mmi,panel_name "tm_ft8719_fhd_vid"` | normal on the Tianma unit; DT unchanged |
| `doha-variant: DS HX83112A panel and touchscreen, from /chosen/mmi,panel_name "ds_hx83112a_fhd_vid"` | normal on the Himax unit; changeset applied |
| `... from msm_drm.dsi_display0 "dsi_..._display"` | ABL did not write `mmi,panel_name` into the mainline DTB (the main guess), the command line was used |
| `unknown mmi,panel_name "..."` / `unknown msm_drm.dsi_display0 "..."` | one source has a value not in the table; the other one decided |
| `boot loader disagrees: msm_drm.dsi_display0 "..." is ...` | both known but different; `/chosen` was used. Report this |
| `unknown panel (mmi,panel_name "...", msm_drm.dsi_display0 "..."), keeping the DT default Tianma FT8719` | neither source known: Tianma pair stays. Report both raw values |
| `no panel node` / `no single usable ... node` / `more than one ...` / `... the DT could not be changed (N)` | DT or changeset problem; Tianma defaults stay |

No line at all means the driver didn't run (config) or the boot is not
`motorola,doha`.

### Checked on qemu

`qemu-system-aarch64 -M virt` (Debian 12's qemu 7.2 in a throwaway
container) with the boot 4 `Image`, a `virt` DTB with `motorola,doha`
added to the root, a test bus holding a panel node and the two touch nodes
(`simple-bus`, so populated nodes show as platform devices), a disabled
`dtbo-sink` with decoy nodes carrying the same compatibles, and a busybox
initramfs. Seven cases, all as intended: no input (warning, defaults);
`/chosen` DS (switched); command line DS (switched); `/chosen` Tianma +
command line DS (disagreement warning, Tianma); unknown `/chosen` +
command line `...:config0` (warning, DS from the command line); unknown
command line (warning, defaults); the key only after `--` (ignored). In
each case only the selected touch node was populated as a device, the
panel compatible matched, the decoys were ignored, and the log had no
kernel warnings. This tests the selector's code and timing, not the
phone's boot loader.

## Touch firmware: initramfs, not `CONFIG_EXTRA_FIRMWARE`

Both controllers have no flash; the drivers `request_firmware()` the
blob at each panel power-up (panel follower). Built-in drivers can only
see firmware in the initramfs at that point (the firmware loader waits
for the initramfs to be unpacked; no root filesystem is mounted yet).
Decision: **the initramfs carries the two files** at
`/lib/firmware/qcom/sm6125/motorola/doha/` (`focaltech-ft8719-a0-0000-doha.bin`,
`ds_Himax_firmware.bin`, from our LineageOS vendor tree
`vendor/motorola/amogus_doha/proprietary/vendor/firmware/`), added at
build time and **never committed to git**. Not `CONFIG_EXTRA_FIRMWARE`,
because that bakes Motorola blobs into the kernel image and makes the
kernel build depend on vendor files; with the initramfs the kernel stays
blob-free, and a later init could also take the files from the phone's
own vendor partition: a failed load is retried at the next panel
power-up (screen off and on), since the driver only caches a firmware
that loaded.

**Boot 4's initramfs has no firmware** (boot 5 adds it, `BOOT5.md`). So on boot 4 touch probes and registers its input device, but at
the first panel power-up it logs `Direct firmware load for
qcom/sm6125/motorola/doha/<file> failed with error -2` and `failed to
load ...: -2`, and never talks to the controller (the drivers load the
firmware before the chip ID check). That is expected for boot 4.

## What to look for

Same procedure as boots 1-3 (`fastboot boot`, RAM only; read
`console-ramoops-0` back on 4.14 as in `FIRST-BOOT.md`). On the Himax
unit `<himax-unit>` only `fastboot boot` and read-only checks, as
`CLAUDE.md` says; ask the owner first.

Tianma unit `<test-unit>`, normal image:
1. The `doha-variant: Tianma FT8719 ...` line, early (well before the
   msm lines). Which source it names tells us whether ABL writes
   `/chosen/mmi,panel_name` into a mainline DTB.
2. `geni_spi 4a88000.spi` probes without errors (`Invalid proto`
   would mean the SE isn't set up for SPI).
3. `input: FocalTech FT8719 Touchscreen as /devices/.../spi2.0/...`
   once the panel driver has probed.
4. After the display comes up: the firmware load failure above (until
   the initramfs has the file).

Himax unit `<himax-unit>`, normal image:
1. `doha-variant: DS HX83112A panel and touchscreen, from ...`.
2. The display shows the msm console with the DS panel driver (boot 2/3
   gave this unit the Tianma init sequence; don't expect a picture from
   those).
3. `input: Himax HX83112A Touchscreen ...`, then the firmware failure.
4. No FocalTech lines at all.

`-fb` image: the `doha-variant` line is the same, but with
`msm.modeset=0` the DSI host never creates the panel device, so the
touch device waits for its `panel` supplier forever (fw_devlink, then
`-EPROBE_DEFER` from the panel follower). No touch in `-fb` is expected.

## Fallbacks

- Selector picks wrong or nothing on a Himax unit: the Tianma defaults
  stay, which is boot 3's behaviour (wrong panel init on that unit). Send
  the `doha-variant` line and `/proc/cmdline`. Quick workaround without a
  rebuild of the code: swap the two touch `status` values and the panel
  `compatible` in the DTS (option A in `PANEL-SELECT.md`).
- Touch trouble: build with `CONFIG_TOUCHSCREEN_*=n` (touch drivers out,
  selector still runs), or remove `panel = <&panel>` from the touch nodes
  so the drivers start at probe on the boot loader's panel power (and see
  `TOUCH.md` for that mode's risks).
- `spi2` or GPI DMA trouble: set `spi2` back to `disabled`.

## Riskiest guesses

1. **ABL's panel name reaches a mainline boot.** Seen on 4.14 and, for
   the Tianma name, on a mainline boot on hardware (2026-12-05, test unit:
   `logs/m1-170b-run1-console-ramoops.txt`, `m1-170c-...`: `from
   /chosen/mmi,panel_name "tm_ft8719_fhd_vid"`). The Himax name is not seen
   on a mainline boot (qemu only). If
   neither `/chosen/mmi,panel_name` nor `msm_drm.dsi_display0=` is there,
   every unit gets the Tianma pair.
2. **The table is complete.** doha's downstream DT lists only these two
   panels; a third panel in the field would log `unknown panel` and get
   the Tianma defaults.
3. **When the firmware goes in.** Downstream reloads it after the
   display's unblank has completed; here it starts (in a work item) after
   the panel's prepare, where the generated panel drivers send the whole
   on-sequence, sleep-out and display-on included. Should be equivalent;
   if downloads fail at power-up but a later reload works, move the start
   to the follower's `panel_enabled` callback.
4. **The SE is in FIFO/SE-DMA mode, not GPI mode.** Either works: GPI DMA
   is built in and enabled. Never seen on hardware.
5. Everything in `TOUCH.md` "Untested" (SPI framing, report length, CRC).

## Validation done (2026-12-01)

Logs: `~/doha/mainline/logs/boot4/`.

- Kernel (clang `r596125`): no warnings in the build log. `W=1` objects
  (`focaltech_ft8719.o`, `himax_hx83112a.o`, `motorola-doha-variant.o`,
  with the panels and `sm6125.o`): no warnings. Image.gz 12.9 MB, DTB
  70.9 KB.
- `make W=1` of the doha DTB: no warnings (the existing DSI
  `#address-cells` warning is ginkgo's; doha's DSI node has the panel
  child). No `unique_unit_address` warning: the two `@0` touch nodes are
  fine because one is disabled.
- `make dt_binding_check` for the two new bindings and `make
  CHECK_DTBS=y DT_CHECKER_FLAGS=-m` on the doha DTB, in the local
  `doha-dtschema:2026.9` image (`INTERCONNECT.md` has the recipe): clean,
  apart from the sink's `motorola,dtbo-stubs`.
- dtbo: the three doha overlays (entries 0-2 of
  `lineage-24.0-20261201-...-adbkey-dtbo.img`) apply with
  `ufdt_apply_overlay`; with `/dtbo-sink`, `__symbols__` and the fixup
  nodes removed, each result is identical to the input. The merged DTBs
  have exactly one node with each touch compatible and one panel node,
  so the selector finds what it should after ABL's overlay too.
- checkpatch `--strict` on 0026-0031: only the missing Signed-off-by,
  the `Co-Authored-By` form and the MAINTAINERS reminders, as for the
  earlier patches.
- Selector on qemu: above.
- Series: `git apply` of 0001-0031 onto `693c2e04e3f1` gives a tree
  identical to branch `doha`. Checked against v7.4 on 2026-12-22 (#363):
  `git apply` of 0001-0031, one after the other, applies clean.
