# Choosing the panel and touch controller on a mainline doha boot

Ticket #87. Open question 1 of `TOUCH.md` ("The two-panel problem") and
the "Panel choice" note in `BOOT2.md`.

**Status: implemented (option C), boot 4, 2026-12-01.** Patch 0031,
`drivers/soc/qcom/motorola-doha-variant.c`; built, tested on qemu with a
test DT. **Tianma path seen on hardware (2026-12-05):** the test unit's
console-ramoops of runs `m1-170b` and `m1-170c` (ANDROID-USERSPACE.md
bring-up table) both print `doha-variant: Tianma FT8719 panel and
touchscreen, from /chosen/mmi,panel_name "tm_ft8719_fhd_vid"`
(`~/doha/mainline/logs/m1-170b-run1-console-ramoops.txt`, `m1-170c-...`);
`boot5/qemu-console.log` has it on qemu. The Himax path is still seen only
on qemu: no Himax unit has run it. What changed from the design below is in
"Implementation"; what to look for in the log is in `BOOT4.md`. The rest
of this file is the research and design as written before the code.

The ROM must work on every Moto G8 Plus (`CLAUDE.md`, "The ROM is for
every Moto G8 Plus"), so one boot image has to drive both hardware
variants:

| | Tianma | Himax ("DS") |
| --- | --- | --- |
| DSI panel | FT8719, mainline compatible `motorola,doha-tianma-ft8719` | HX83112A, `motorola,doha-ds-hx83112a` |
| Touch | FocalTech FT8719, SPI mode 1 | Himax HX83112A, SPI mode 3 |
| Test unit | `<test-unit>` | `<himax-unit>` (a borrowed daily-use phone) |

Both touch controllers sit on `spi2` CS 0 (`TOUCH.md:22-30`), and both
panels would be the one `reg = <0>` child of `mdss_dsi0`, so at most one
of each pair can be enabled in the DT.

## Short answer

Use a small built-in board driver in our mainline tree
(`drivers/platform/doha/`, name is a guess) that runs early, reads the panel
name the boot loader already gives the kernel, and applies one OF
changeset that sets the panel `compatible` and flips the `status` of the
two touch nodes. One DTB, one boot image, no change to the dtbo sink. Details
and what to check on boot 1 are below. It is not upstreamable as is
(see "Upstream practice"); upstream would use one DTS per variant.

## What the boot loader hands the kernel

### Command line: captured, verified

`msm_drm.dsi_display0=<display node>:` is on the command line of every
4.14 boot we have logged, with the name of the display node in
`doha-panel.dtsi`:

| Unit | Panel | Cmdline value | Source |
| --- | --- | --- | --- |
| `<test-unit>` | Tianma | `msm_drm.dsi_display0=dsi_ft8719_tm_vid_display:` | `~/doha/logs/boot24-20261112-h-logcat.txt:66`, many others |
| `<himax-unit>` | Himax | `msm_drm.dsi_display0=dsi_hx83112a_ds_vid_display:` | `~/doha/logs/smoke-v1.2.1/logcat.txt:66` |

The value is a downstream DT label (`~/android/doha-kernel`
`arch/arm64/boot/dts/qcom/doha-panel.dtsi:52-53` and `:66-67`), and the
downstream DSI driver consumes it as a module parameter
(`drivers/gpu/drm/msm/dsi-staging/dsi_display.c:8183`). The trailing
`:` means "no `<configX>` topology index". Both lines have the same
bootloader build family (`MBM-3.0-doha_retail`, builds 210929 and 210802),
so the two units differ only in the panel, not in ABL behaviour.
`mdss_mdp.panel=` (the older, pre-DRM msm_fb form) is **not** on the line:
it appears only in `video/fbdev/msm/` code (`mdss_fb`, `dsi_host_v2.c:1545`)
that doha doesn't use.

The kernel line is built by ABL; the DTB's own `chosen` has only
`bootargs = "rcupdate... quiet"` (`trinket.dtsi:389-391`). Everything
else on the line (`androidboot.*`, `msm_drm.dsi_display0`) is appended by
the boot loader.

### `/chosen/mmi,panel_name`: verified on 4.14, not on mainline

The downstream Himax touch driver reads `mmi,panel_name` from `/chosen`
(`drivers/input/touchscreen/himax_v2_mmi/himax_platform_QCT_SPI.c:210-220`)
and the Himax unit's log shows `himax_parse_dt: mmi,panel_name
ds_hx83112a_fhd_vid` (`~/doha/logs/smoke-v1.2.1/logcat.txt:783`). No DT
source in the downstream tree defines that property (grep of
`arch/arm64/boot/dts/qcom/*.dts*` finds it only inside the `status =`
strings), so the boot loader writes it into the DTB's `/chosen`. Values
seen in the overlay:

| `/chosen/mmi,panel_name` | cmdline display node |
| --- | --- |
| `tm_ft8719_fhd_vid` | `dsi_ft8719_tm_vid_display` |
| `ds_hx83112a_fhd_vid` | `dsi_hx83112a_ds_vid_display` |

(`trinket-doha-touch-overlay.dtsi:23` and `:38`.) The naming pattern is
`dsi_<name minus _fhd_vid, vendor-first>_display`, but only in these two
cases; **guess** that it generalises. A table in the driver is safer than
string surgery.

Whether ABL writes it into a *mainline* DTB is a **guess (likely)**: it
patches `/chosen` in whatever DTB it boots (it also adds the memory-map
and other properties), and the code has no way to know which kernel it is
starting. The Tianma log has no equivalent line (the FocalTech driver
doesn't log it), so for that unit the property is unconfirmed, but the
overlay's `status` string for it depends on the same property.

### How the downstream kernel uses them

- DT: Motorola's three-string `status = "/chosen", "mmi,panel_name",
  "<value>"` in `trinket-doha-touch-overlay.dtsi:23,38` and in the other
  Motorola trinket boards (sofia, rav and so on). It is a patch to
  `__of_device_is_available()` in `drivers/of/base.c:536-576`: status can be a
  path, a property name and a list of accepted values; the node is
  available if the property at that path matches (partial match with
  `contains`). Mainline has nothing like it, so in a mainline kernel those
  overlay statuses are plain unknown strings (the node is not "okay").
- The ABL only applies the dtbo overlays; it does not evaluate this
  status. **Guess**: the evaluation is by the kernel only, as the code is
  in `drivers/of/base.c`, and a boot loader would need libfdt fixups
  to do it.
- `drivers/gpu/drm/msm/dsi-staging/dsi_panel.c:1666-1678` reads
  `mmi,panel_name` from the *panel node* (`qcom,mdss-dsi-panel`) of the
  display that was chosen by the cmdline, only for naming.
  So the cmdline's display node selects the panel; `/chosen` is only used
  by the touch drivers and the three-string status.

### Does ABL pick or patch nodes itself?

- It applies the dtbo overlay that matches the board id to the SoC DTB
  (`FIRST-BOOT.md:33-66`), which is why the dtbo sink exists. The
  overlay's touch nodes are disabled by the three-string status in the
  downstream kernel, and land harmlessly in the disabled `/dtbo-sink`
  stubs in ours. **Guess**: since the boot image has one DTB and ABL only
  selects DTBs by `qcom,msm-id`/`board-id` (our DTB has `<0 0>`), ABL
  cannot select a DTB by panel. This matches Qualcomm ABL's design.
- How ABL decides the panel (which GPIO/ID it reads, where the name comes
  from) is **unknown**. Public Qualcomm ABL source (CodeLinaro
  `abl/tianocore/edk2`, `QcomModulePkg`, mirrored e.g. at
  [git.linaro.org abl](https://git.linaro.org/landing-teams/working/qualcomm/abl.git))
  builds the command line in `UpdateCmdLine()` and I found no public text
  for `dsi_display0` there (web search, 2026-12-01); the string is most
  likely produced by Motorola's `mmi` panel code or Qualcomm's
  `DisplayDxe` per-board panel table. **Guess**. No Motorola ABL source
  for trinket was found. This does not matter for the design: we consume
  what it outputs.

## How mainline handles variants elsewhere

- **Separate DTS per panel, user picks the image.** The common mainline
  answer for phones: `sdm845-xiaomi-beryllium-ebbg.dts` and
  `-tianma.dts` over a shared `-common.dtsi`, also
  `sdm670-google-bonito-tianma.dts`, `sm7325-motorola-dubai-tianma.dts`
  (all in `~/android/doha-mainline-kernel/arch/arm64/boot/dts/qcom/`).
  postmarketOS then has to pick the DTB for the unit it is running on;
  how (device package variants or an initramfs hook) I didn't verify.
  **Guess**: variants are chosen per package, not at runtime.
- **cmdline panel name.** The postmarketOS wiki describes the
  downstream `mdss_mdp.panel=` parameter naming the panel node as how a
  bootloader reports the panel
  ([MSM8916 Mainlining](https://wiki.postmarketos.org/index.php?title=MSM8916_Mainlining&mobileaction=toggle_view_mobile),
  [xiaomi-lavender](https://wiki.postmarketos.org/wiki/Xiaomi_Redmi_Note_7_(xiaomi-lavender))).
  It is used to tell the user/DTB maker which panel they have, not parsed
  by mainline.
- **Second-source probing: Chromebooks.** `i2c-of-prober`
  (`drivers/i2c/i2c-core-of-prober.c`) plus the board driver
  `drivers/platform/chrome/chromeos_of_hw_prober.c`: DT nodes for the
  alternative parts carry `status = "fail-needs-probe"`, a
  board-specific platform driver (matched with `of_machine_is_compatible()`,
  `chromeos_of_hw_prober.c:147-175`) runs at `module_init`, probes the bus
  for the part that answers, and enables that node through an
  `of_changeset` (`i2c-core-of-prober.c:70-75`: `of_changeset_init`,
  `of_changeset_apply`). This is the accepted upstream precedent for
  "one DTB, hardware picked at runtime", but it is I2C only (our touch
  is SPI), it probes the part (we would be asking the boot loader), and
  it lives in a board-specific driver under `drivers/platform/`.
- **Panel ID over DSI.** Upstream has `panel-edp` reading the panel ID
  from the EDID (`panel-edp.c:753-812`), which is a standard, always
  readable ID; DSI command-mode and video-mode phone panels usually need
  a panel-specific unlock sequence before an ID read works (Himax
  generally needs its password/page command first; **guess**). I found
  no mainline precedent for picking a DSI panel driver by ID read at
  boot.
- **Board-id in the DTB.** The 2024 series "Add board-id support for
  multiple DT selection" ([lkml](https://lkml.iu.edu/hypermail/linux/kernel/2401.2/04792.html))
  notes that panel differences would need a new property the boot loader
  must understand, which ours doesn't.
- No upstream example found of a driver that reads the boot loader's
  panel name from the cmdline and edits the DT (search 2026-12-01). It
  would be a first. **Guess** that reviewers would reject it for a
  mainstream tree and ask for per-variant DTS files; for a community
  ROM kernel carried as patches (as ours is) it is fine.

## Options for doha

| | Mechanism | Works on both | Needs | Verdict |
| --- | --- | --- | --- | --- |
| A | Two DTS (`-tianma`, `-himax`), two boot images | only if the flasher picks | user must know the panel; two artifacts | Breaks "every G8 Plus" for a flash-and-go ROM. Fine as a bring-up fallback, boot 2 already is this |
| B | Two DTBs in one boot image, ABL selects | no | ABL picks by msm-id/board-id, not panel | Not possible (guess, see above) |
| C | In-kernel board driver reads `/chosen/mmi,panel_name` or cmdline, applies an OF changeset | yes | ~150 lines, runs before the panel and touch devices are created | **Recommended** |
| D | Probe: try FT8719 then HX83112A over SPI, like `i2c-of-prober` | touch only | per-bus prober for SPI; panel still needs a choice; the wrong chip sees a reset and ID handshake (`TOUCH.md:155-161`) | Good as a second line of defence for touch, not enough alone |
| E | Read panel ID over DSI | panel + touch | panel-specific unlock sequence, a panel on to read it | Rejected: the answer is already given for free by C |
| F | initramfs loads a DT overlay via configfs after boot | late | `CONFIG_OF_OVERLAY`, overlay configfs | Display/touch already bound to the wrong node by then (guess); fallback only |

## Recommendation: option C

### Behaviour

1. A built-in platform/board driver, enabled only when
   `of_machine_is_compatible("motorola,doha")` (what the DTS's board
   compatible is; check `sm6125-motorola-doha.dts`) like
   `chromeos_of_hw_prober.c:147-175`.
2. Read the panel id, in this order:
   1. `/chosen/mmi,panel_name` (`of_property_read_string()`), mapped by a
      table to a variant: `tm_ft8719_fhd_vid` -> Tianma,
      `ds_hx83112a_fhd_vid` -> Himax;
   2. else the display node in `msm_drm.dsi_display0=` on the command line
      (`saved_command_line`, find the key, take text up to `:`), same
      table with `dsi_ft8719_tm_vid_display` and
      `dsi_hx83112a_ds_vid_display`;
   3. else keep the DT defaults (Tianma, as now) and `pr_warn()` with
      both raw values, so a third panel in the field is visible in dmesg.
3. Apply **one** `of_changeset`:
   - panel node: `compatible` = the variant's string;
   - `ft8719` touch node: `status` = "okay" or "disabled";
   - `hx83112a` touch node: the opposite.
   Use `of_changeset_update_property()` (or
   `of_changeset_add_prop_string()`) and `of_changeset_apply()`. Keep the
   changeset for the life of the system (never revert).
4. Log one line: `doha: panel <name> from chosen|cmdline -> <variant>`.

DT side: keep today's nodes; give the touch nodes explicit statuses
(FT8719 `okay`, HX83112A `disabled`) so that without the driver it still
works as the Tianma boot does today. Changing `compatible` on one
`panel@0` node is simpler than two panel nodes with the same `reg`
(duplicate unit-address warning and two endpoints on one DSI port).

### Timing

The changeset must be applied before the devices are created:
- the panel is a `mipi_dsi_device` created when the DSI host probes
  (msm DRM driver), and the touch `spi_device`s when `spi2`'s
  controller registers (`spi-geni-qcom`, `=m` in the defconfig,
  `TOUCH.md:187`);
- `of_platform_default_populate_init()` runs at `arch_initcall_sync`.

So `arch_initcall` (or `postcore_initcall` for margin) is early enough
for both. Note that a change to `status` after the SoC platform devices
were populated would need `of_platform_populate` to be redone for those
nodes; here the nodes are children of buses whose drivers create them
later, so that is not needed (**guess**, check on boot 1: the touch
driver must appear under `/sys/bus/spi/devices/spi2.0`).

### Interaction with the dtbo sink

None. ABL applies the overlay to the DTB before the kernel starts
(`FIRST-BOOT.md:36-62`); the overlay lands in the disabled `/dtbo-sink`,
whose stub labels deliberately avoid the labels of the real nodes
(`TOUCH.md:178-181`). The prober only touches the real panel and touch
nodes by path/label, never the sink. The overlay's three-string touch
`status` values end up on sink stubs, which are inside a disabled node
and are ignored. The prober also doesn't depend on the overlay's board
id (`qcom,board-id = <0 0>`).

If ABL applied no overlay at all (empty dtbo), nothing changes either.

### What to check on boot 1

Boot 1 is the framebuffer-only boot; the checks are the same on each
unit, and need the pstore/USB-serial or the simple-fb console from
`FIRST-BOOT.md`. Prefer a unit in each variant; the Himax one only with
`fastboot boot` (see `CLAUDE.md`, the Himax unit rule).

- `cat /proc/cmdline`: is `msm_drm.dsi_display0=` still there, and which
  value (expect `dsi_ft8719_tm_vid_display:` on `<test-unit>`, the Himax
  one on `<himax-unit>`)? Does anything else name the panel
  (`mmi`, `panel`, `androidboot.*`)?
- `ls /proc/device-tree/chosen/` and `cat
  /proc/device-tree/chosen/mmi,panel_name | tr '\0' ' '`: does ABL write
  the property into the mainline DTB (the main **guess**)? Also
  `strings /proc/device-tree/chosen/bootargs`, and `hexdump` of other
  new properties (`linux,*`, `mmi,*`).
- If only the cmdline is there, option C still works (step 2.ii). If
  neither, fall back to a `doha.panel=` kernel parameter baked into the
  boot image's cmdline per variant (option A for that case only), or
  DSI ID reading (option E).
- `dmesg | grep -i doha` after the driver exists: the one log line, and
  `cat /proc/device-tree/soc@0/.../spi@4a88000/*/status` (or
  `/sys/firmware/devicetree/base/...`) for the two touch nodes.
- `/sys/bus/spi/devices/` shows only `spi2.0`, bound to the matching
  driver. `dmesg` has no `-ENODEV` from the other chip's ID check.
- Do the same dump on the Himax unit **before** trusting the table.
- Check that nothing else in the mainline kernel complains about
  `msm_drm.dsi_display0` (an unknown parameter with a dot is ignored,
  **guess**) and that `quiet` isn't hiding the driver line.

### Sketch

```c
// drivers/platform/doha/doha-hw-select.c, built in (obj-y), no module
struct doha_variant {
	const char *chosen_name;   /* /chosen/mmi,panel_name   */
	const char *cmdline_node;  /* msm_drm.dsi_display0=...: */
	const char *panel_compat;
	bool        himax_touch;
};
static const struct doha_variant variants[] = {
	{ "tm_ft8719_fhd_vid",   "dsi_ft8719_tm_vid_display",
	  "motorola,doha-tianma-ft8719", false },
	{ "ds_hx83112a_fhd_vid", "dsi_hx83112a_ds_vid_display",
	  "motorola,doha-ds-hx83112a",   true  },
};

static int __init doha_hw_select(void)
{
	struct device_node *chosen, *panel, *ft, *hx;
	static struct of_changeset ocs;      /* kept forever */
	const struct doha_variant *v;
	const char *s;

	if (!of_machine_is_compatible("motorola,doha"))   /* guess: board compat */
		return 0;
	v = lookup_chosen(of_find_node_by_path("/chosen"))   /* of_property_read_string */
	    ?: lookup_cmdline(saved_command_line);           /* strstr + strncmp */
	if (!v) { pr_warn("doha: unknown panel, keeping defaults\n"); return 0; }

	panel = of_find_node_by_name(...);   /* by path: /soc@0/display-subsystem/... */
	ft = of_find_node_by_path(...); hx = of_find_node_by_path(...);

	of_changeset_init(&ocs);
	/* of_changeset_update_property() needs a struct property: build with
	 * kzalloc, like drivers/i2c/i2c-core-of-prober.c does for "status" */
	set_str(&ocs, panel, "compatible", v->panel_compat);
	set_str(&ocs, ft, "status", v->himax_touch ? "disabled" : "okay");
	set_str(&ocs, hx, "status", v->himax_touch ? "okay" : "disabled");
	return of_changeset_apply(&ocs);
}
arch_initcall(doha_hw_select);
```

Notes on the sketch: use `of_changeset_update_property()` with newly
allocated properties (the API takes a `struct property *`); the
`i2c-of-prober` change set code is the template
(`i2c-core-of-prober.c:70-75` and its "enable node" helper). Nodes must be
looked up by path after `of_root` exists, which `arch_initcall` satisfies.
Put the label->path lookup in the DTS via `__symbols__` or `aliases`
(`aliases { doha-panel = &panel; ... }`) to avoid hard-coded paths
(**guess**: our DTB is built with `-@`; the dtbo sink needs the symbols,
so it likely is, check in `FIRST-BOOT.md`'s build notes).

### Upstream practice

The prober itself (changeset-based status flip) is accepted upstream for
Chromebooks; the generic idea "bootloader tells the OS which second
source is fitted, via cmdline or `/chosen`" is what the old `mmi,panel_name`
three-string status did, and upstream rejected the equivalent
(**guess**: no such patch is in mainline; I found none). Upstream
phone practice is one DTS per variant. So: keep the DTS side upstream
clean (per-variant `compatible` and touch nodes exist as normal nodes, as
now), keep the selector as a doha-specific patch in `patches/` of our
kernel tree, and don't try to send it.

## Implementation (boot 4)

As recommended, with these differences from the sketch:
- **Location:** `drivers/soc/qcom/` instead of `drivers/platform/doha/`.
  `drivers/platform/arm64/` takes only EC-like drivers (its Makefile says
  so), `drivers/platform/chrome/` is Chromebook-only, and a new directory
  for one file adds nothing; `soc/qcom` already has machine-keyed Qualcomm
  glue and the driver consumes what Qualcomm's ABL passes. Kconfig
  `QCOM_MOTOROLA_DOHA_VARIANT`, `bool`, selects `OF_DYNAMIC`.
- **Node lookup by compatible**, not by path, label or alias: the panel by
  either panel compatible, the touch nodes by theirs. A node only counts
  if all its parents are enabled, which skips anything ABL's overlay puts
  in the disabled `/dtbo-sink`; exactly one usable node per role is
  required, else the DT stays as it is. No `aliases` or `-@` needed (our
  DTB has no symbols for real nodes).
- **Only differing values go into the changeset** (on a Tianma unit it is
  empty). It's a static `of_changeset`, applied once, never reverted.
- **Command line parsing** with `next_arg()` on a copy of
  `saved_command_line`: the last `msm_drm.dsi_display0=` before `--`
  counts, cut at the first `:`.
- **Disagreement:** if both sources are known but differ, `/chosen` is
  used and a warning names the command line's variant; an unknown value
  in one source is warned about and the other source decides.
- Timing as planned: `arch_initcall`. On qemu, only the selected touch
  node became a device and the panel had the new compatible when
  populated (seven cases, `BOOT4.md`).

No `doha.panel=` override parameter was added; if neither boot loader
source shows up on a real mainline boot, that (or per-variant images) is
the next step.

## Open items

- Confirm on a Himax unit that `mmi,panel_name` really is
  `ds_hx83112a_fhd_vid` in the mainline DTB (only seen on 4.14).
- The hardware variants also include units whose panel we have never
  seen (**guess**: the downstream `doha-panel.dtsi:78-84` lists only two
  displays, so the list is probably complete for doha, but the kernel
  tree is the 4.14 one, which may lag the field). The fallback warning
  covers this.
- Other differences between hardware variants (fingerprint sensor,
  single/dual SIM) aren't about panel selection; see `CLAUDE.md`.
- The wrong touch controller doesn't just fail to bind: before the
  changeset exists, the Tianma default means a Himax unit's boot 2 gets
  a wrong panel init (`BOOT2.md:90-98`), which this fixes, together with
  the touch.
