# Draft patches (not applied by any build)

Patches here are drafts: untested on hardware, kept out of
`mainline/patches/` so `git am mainline/patches/*.patch` (FIRST-BOOT.md),
`build.sh` and the drift checks never put them into an image.

Numbers still count: `kernel/patch-number-check.sh` reads this directory
too, so a draft's number is reserved and the next free number is above
the highest draft. The next free number is the maximum over master, every open
PR branch's `mainline/patches/` and this directory, plus one (check with
`git ls-tree` on each open PR branch before numbering).

Test one on a kernel branch:

    git am mainline/patches-draft/NNNN-*.patch

Extra kernel config a draft needs is in `<name>.fragment` here
(`lmh.fragment` for 0244/0245); append it to the config by hand for the
test. To promote a draft, `git mv` it to `mainline/patches/`, move its
fragment lines into `config-doha.fragment`, and update the docs.

## 0244: lmh.c, one shared interrupt for both clusters (#232, backlog item 726)

Drafted 2026-12-23, untested on hardware, not in any image. `git apply
--check` clean on kernel `p1223q`; `lmh.o` built with `W=1` (backlog 726).
Not booted. Adds a `qcom,sm6125-lmh` match with a new `LMH_SHARED_CLUSTERS`
flag (and no `LMH_ENABLE_ALGOS`, which becomes `BIT(0)`; the flags are now a
bitmask in the match data). On SM6125 one LMh block (0xf550800) serves both
CPU clusters with one interrupt, SPI 37, cleared by writing LLM +0x8.
Mainline cpufreq-hw on OSM SoCs cannot clear it and requests each
`dcvsh-irq-N` without `IRQF_SHARED`, so it has to come through `lmh.c`'s
domain, which had one entry. With the flag: a two-entry domain, the parent
handler raises both hwirqs (the cluster cannot be told apart, as downstream),
the parent is enabled while any child is (a bitmask under a raw spinlock),
and the thresholds stay cluster 0 only (node id from `cpus = <&cpu0>`, as
downstream). Every other SoC keeps a one-entry domain and its old
enable/disable sequence. Config: `lmh.fragment` (`CONFIG_QCOM_LMH=y`).
Background and the downstream comparison: `docs/mainline/THERMAL.md`, "LMh".

### Risks and test

- **Risk: an interrupt storm.** SPI 37 is level-triggered and cleared only
  in `lmh_enable_interrupt`. If a policy never re-enables its child while
  the other does, or both stay enabled while the hardware limit persists,
  the line re-fires (IRQ plus work-item loop while throttled). Unverified.
- **Risk: SCM.** Low: `qcom_scm_lmh_dcvsh_available()` is checked first and
  the threshold calls are those downstream sends (same svc/cmd and node id).
  No fuse, partition or AVB effect; a bad call is at worst a TZ fault and
  reboot.
- **Risk: no `lmh` driver, no cpufreq.** Inert on its own (no node in the
  DT without 0245); see 0245 for the dependency in the other direction.
- Not covered by the draft: the thresholds for cluster 1 (neither does
  downstream).
- Phone test, with 0245: boot, `dmesg | grep -i lmh`, `cat
  /proc/interrupts | grep -i lmh`, both policies present in
  `/sys/devices/system/cpu/cpufreq/`, `scaling_cur_freq` equal to the real
  frequency; then a load run that pushes the gold cores past 95 C (or the
  65 C arm threshold lowered for the test) and a look at the interrupt count
  and that the cap goes away. Test unit only: not tried on other variants
  (the SoC is the same on all of them).

## 0245: sm6125 LMh node and cpufreq dcvsh interrupts (#232, backlog item 727)

Drafted 2026-12-23, untested on hardware, not in any image. `git apply
--check` clean on `p1223q` (0245 touches only the binding yaml and
`sm6125.dtsi`, so it applies without 0244); `sm6125-motorola-doha.dtb`
builds with dtc, no `dtbs_check`, not booted. Adds `qcom,sm6125-lmh` to
`qcom-lmh.yaml`, an `lmh_cluster: lmh@f550800` node (SPI 37, 0x400 bytes,
`cpus = <&cpu0>`, 65/94.5/95 C as downstream and agatti) and
`interrupts-extended = <&lmh_cluster 0>, <&lmh_cluster 1>` with
`dcvsh-irq-0/1` in `cpufreq_hw`, so cpufreq-hw reports the real frequency
(+0x704) and passes the hardware limit to the scheduler. **No
`qcom,sm8150-lmh` fallback** (unlike the sketch in THERMAL.md): a kernel
with only the sm8150 match makes a one-entry domain, `dcvsh-irq-1` would
not map and the gold policy would fail.

Needs 0244 in the same kernel and `CONFIG_QCOM_LMH=y`, built in like
cpufreq-hw (`lmh.fragment`): cpufreq-hw looks the interrupt up per policy,
gets -EPROBE_DEFER while the domain is missing, and when every policy fails
`cpufreq_register_driver` returns -ENODEV and is not retried, so a module
loaded later leaves the CPUs without cpufreq. `config-doha.fragment` is
unchanged, so images stay as they are.

### Risks and test

- **Risk: no cpufreq at all.** 0245 without 0244 (or without the config
  line): both policies fail as above, and the CPUs stay at whatever
  frequency firmware left. Only -ENXIO is tolerated by
  `qcom_cpufreq_hw_lmh_init`, not a deferral. Never take 0245 alone.
- Open: the 0x400 size is agatti's (downstream maps 0x1000 but uses only
  +0x8), and SPI 37 could be claimed by another node later (none in
  `sm6125.dtsi` today).
- Context: 0245 is the only draft that changes `sm6125.dtsi`; 0246/0247/0249
  touch `interconnect/qcom/sm6125.c`, 0248/0251/0252 only the doha DTS, so
  no hunk clash with the other drafts. Its `cpufreq_hw` hunk (~line 3415)
  needs `cpufreq_hw` as in v7.4, and a later promoted patch that edits that
  node would need a rebase.
- checkpatch: one warning, "DT binding docs and includes should be a
  separate patch" (`docs/mainline/CHECKPATCH.md`).
- Phone test: as 0244. In addition, a boot with only 0245's DT and without
  `CONFIG_QCOM_LMH` shows the failure mode; do that only on a throwaway
  boot image (`fastboot boot`).

## 0246: SNOC QoS (#232, backlog item 748)

Drafted 2026-12-23, untested on hardware, not in any image. Marks the
ten system NoC masters AP-owned whose QoS port, mode and priority
come from downstream `trinket-bus.dtsi` (all "fixed", prio 2), so the
SNOC probe writes their default priority and urgent-forwarding bit.
BIMC stays unwritten (offset 0x8000 is sourced; its four bypass masters
need no write, only apps_proc and tcu_0 are "fixed" and are a later
step, see `INTERCONNECT.md` "BIMC QoS"), the MM virt nodes are 0247; see
`docs/mainline/INTERCONNECT.md` and the patch's commit message. No
config fragment. Checked: `git apply --check` on kernel `p1223q`,
`git am` of 0244-0246 on it, `sm6125.o` builds with `W=1` and no
warnings.

### Risks and test

- **Risk: a bus hang at SNOC probe.** No interface clock is enabled
  around the writes: downstream names none, and mainline QCM2290
  writes nine of the same SNOC ports (22, 20, 2, 0, 3, 12, 17, 23, 24;
  prio 2, offset 0x15000, no intf_clocks) with none. Port 1 (QUP1) has
  no direct precedent: on QCM2290 port 1 is mas_qpic. SM6115 lists
  `cpu_axi`, `ufs_axi`, `usb_axi` and `ipa` for this NoC but marks no
  node AP-owned. `xm_ufs_mem` (port 25) is left out: doha uses eMMC,
  and its AXI clock is likely off at SNOC probe. If a port's AXI clock
  is off, the write hangs the bus. Residual risk: the writes run once,
  in the SNOC's `qnoc_probe` (core_initcall; it may defer until the SMD
  RPM is up), and if that defers past late_initcall,
  `clk_disable_unused` may already have gated the SDC2, USB or IPA AXI
  clocks. A hang looks like: boot logo and nothing else, no USB;
  `console-ramoops-0` read on the next boot either has no record of the
  failed boot (hang before ramoops registered) or ends at the
  `qnoc-sm6125`/`1880000.interconnect` probe with no line from later
  drivers.
- **First boot only with `fastboot boot`** of a bring-up-timer image
  (`androidboot.doha.timeout`) built with it, never flashed. Recovery
  from a hang: hold power for about 15 s; the phone then boots slot A
  (LineageOS), and the failed boot's console is in pstore
  `console-ramoops-0`. (Power + volume down opens the bootloader menu
  on Moto, it does not boot the flashed image.)
- **Checks on a boot that comes up:**
  - `/sys/kernel/debug/interconnect/interconnect_summary` is unchanged
    against the same image without 0246 (none of these masters has an
    RPM ID, so no vote may move);
  - no `qnoc-sm6125` probe error in `dmesg`.
- Then the usual SD card, eMMC, USB, QUP (touch, I2C) and display checks,
  since those masters are the ones whose priority changed.

## 0247: MM virt QoS (#232, backlog item 755)

Drafted 2026-12-23, untested on hardware, not in any image. Apply
after 0246 (it edits the comment 0246 writes). Marks AP-owned the four
MM virt masters whose port, mode and priority match downstream
`trinket-bus.dtsi`: `qxm_mdp0` (port 5), `qxm_vfe0` (10), `qxm_venus0`
(9), all "bypass", and `qxm_venus_arm9` (13, "fixed", prio 4); all
with urgent forwarding. The MM virt providers have no registers of
their own: these are SNOC ports, written through the SNOC regmap at
0x15000 (see "MM virt QoS registers" in
`docs/mainline/INTERCONNECT.md`). Probe writes priority 0 (4 for the
ARM9) and sets urgent forwarding, as downstream does. CPP and JPEG
stay unwritten. No config fragment. Checked: `git apply --check` of
0244-0247 in order on an export of kernel `p1223q`, `git am` of
0244-0247 on it, `sm6125.o` builds with `W=1` and no warnings.

### Risks and test

- **Risk: a display underrun or a hang at first MDSS probe.** The MDP
  port (5) is written while the bootloader's splash is still being
  scanned out, before MDSS probes. Urgent forwarding on and priority 0
  is what downstream writes at the same point of its boot, so a change
  of behaviour is not expected, but the boot default of this register
  is unknown. Watch the splash during the `qnoc-sm6125` probe and the
  first frame after MDSS takes over: tearing, a blank or blue screen,
  or `underrun` lines from `msm_dpu` in `dmesg`.
- **Risk: a bus hang at probe.** No interface clock is enabled around
  the writes: downstream names none for these masters and writes them
  before the display, camera and video drivers turn on their AXI
  clocks; mainline QCM2290 writes the same four ports with none. VFE
  (port 10) and Venus (9, 13) have no consumer in the doha DT, so their
  AXI clocks are likely off at that point (the bootloader has no reason
  to enable them, and if the SNOC probe defers past late_initcall,
  `clk_disable_unused` has gated them anyway). If such a write
  needs the clock, the bus hangs: boot logo and nothing else, no USB;
  `console-ramoops-0` on the next boot either has no record of the
  failed boot or ends at the `qnoc-sm6125`/`1880000.interconnect`
  probe. A narrower first test drops VFE and Venus and keeps only
  `qxm_mdp0`.
- **First boot only with `fastboot boot`** of a bring-up-timer image
  (`androidboot.doha.timeout`) built with 0246 and 0247, never flashed.
  Recovery from a hang as for 0246 (hold power about 15 s; the phone
  boots slot A, the failed boot's console is in `console-ramoops-0`).
  Test 0246 alone first, so a hang can be pinned to one patch.
- **Checks on a boot that comes up:**
  - `/sys/kernel/debug/interconnect/interconnect_summary` is unchanged
    against the same image without 0247 (no RPM vote may move);
  - no `qnoc-sm6125` probe error and no DPU underrun in `dmesg`;
  - display: the boot animation and a few minutes of scrolling under
    GPU load (the case downstream's settings are for), no flicker.

## 0248: VL53L0X ToF node (#87, backlog item 976)

Drafted 2026-12-24, untested on hardware, not in any image. Adds
`proximity@29` to `&i2c3` of `sm6125-motorola-doha.dts` (`st,vl53l0x`,
XSHUT tlmm 57, INT tlmm 58, VANA tlmm 70 as a `regulator-fixed`), from
downstream `trinket-doha-camera-overlay.dtsi:66-81`. Checked on kernel
`p1223q` (not master's series exactly): the doha DTB built with cpp and dtc,
`dt-validate` against `st,vl53l0x.yaml` and the rest of the bindings prints
only the known `dtbo-sink` line (a deliberately misspelled property makes
it complain, so the node is checked); `checkpatch.pl --strict` only
the missing Signed-off-by. `dt_binding_check` and `make dtbs` were not run:
no flex/bison on the host. Phone step left: read the chip id over I2C to
tell VL53L0 from VL53L1 (`SENSORS.md` section 4).

## 0249: BIMC apps_proc and tcu_0 QoS (#232, backlog item 995)

Drafted 2026-12-24, untested on hardware, not in any image. Marks
`apps_proc` (BIMC port 0, "fixed", prio 0) and `tcu_0` (port 4,
"fixed", prio 6) AP-owned: two `.qos.ap_owned = true` lines, values
already in the table and equal to downstream `trinket-bus.dtsi`
(`:120-133`, `:188-201`, both `qcom,ap-owned`). The other four BIMC
masters are "bypass" downstream and stay as they are. Independent of
0246 and 0247 (other nodes). Probe then runs `qcom_icc_set_bimc_qos()`
(`icc-rpm.c`) once per node: four `M_BKE_HEALTH` writes and
`M_BKE_EN` = 1 at 0x8000 + port offset. Precedent: QCM2290
`mas_appss_proc` (same port, mode and prio) and msm8916 `mas_tcu0`;
details in the patch's commit message and "BIMC QoS" in
`docs/mainline/INTERCONNECT.md`. Number 0249 was free on master, every
open PR branch and this directory on 2026-12-24 (0243-0248 taken).
Checked: patch is `git format-patch` of the two lines on kernel
`p1229k`'s HEAD (`ee7b9504a`). No compile check: the host has no
`flex`, so `make olddefconfig` can't run outside the build container.
No config fragment.

### Risks and test

- **Risk: wrong QoS on the CPU master starves display or GPU.**
  `apps_proc` is the CPU traffic into the memory controller and `tcu_0`
  the SMMU table walker. A priority or BKE (bandwidth-enforcer) health
  setting that differs from the boot default can let CPU traffic win
  over the MDP and GPU masters (which are bypass here): it would show
  as display underruns (`msm_dpu` `underrun` lines in `dmesg`, flicker
  or a blue screen), GPU or UI jank under load, or SMMU translation
  slowness (slow DMA, USB or storage throughput drop). Downstream
  writes these same values, so a regression is not expected, but the
  boot default of the registers is unknown.
- **Risk: a bus hang at probe** if the BIMC register block is not
  accessible when `qnoc-sm6125` probes: boot logo and nothing else, no
  USB; `console-ramoops-0` on the next boot ends at the
  `qnoc-sm6125`/`1880000.interconnect` probe (the BIMC provider is the
  `4480000` one). No interface clock is enabled, as downstream and
  QCM2290.
- **First boot only with `fastboot boot`** of a bring-up-timer image,
  never flashed; recovery as for 0246 (hold power about 15 s). Test it
  after 0246 and 0247 passed, so a hang pins to one patch.
- **Phone test plan:**
  1. Boot; no `qnoc-sm6125` probe error in `dmesg`.
  2. `interconnect_summary` unchanged against the same image without
     0249 (neither node has an RPM ID: no vote may move).
  3. Display: boot animation plus a few minutes of scrolling under GPU
     load, no flicker, no `underrun` in `dmesg`.
  4. Memory speed: rerun the #310 memory-bandwidth tool and compare;
     a drop beyond noise points at the QoS write.
  5. `sleep-check.sh` (s2idle in and out) passes as before.

## 0250: wm_adsp controls after a card rebind (#366): promoted

Promoted 2026-12-24 to `mainline/patches/` after image p1230 passed
(#254 comment 20796, #366 comment 20798): after one ADSP restart the
speaker-protection state ended `ready` with 44 `DSP1 Protection`
controls present. The patch re-queues each control's add work in
`wm_adsp2_component_probe()` and cancels it in
`wm_adsp2_component_remove()`; cause and check in
`docs/mainline/AUDIO.md`. No config fragment.

## 0251: SX933x SAR driver and node (#226, backlog item 1006)

Drafted 2026-12-24, untested on hardware, not in any image. A standalone,
read-only IIO driver `drivers/iio/proximity/sx933x.c` (`semtech,sx9331`),
its binding `semtech,sx9331.yaml` and `proximity@28` in `&i2c3` of
`sm6125-motorola-doha.dts` (NIRQ tlmm 43, `vreg_l21a`, the 83-pair init
table copied unchanged from downstream as `semtech,reg-init`). Why not
`sx_common`: 16-bit registers and 32-bit values (`SENSORS.md` section 4).
The driver reads INFO (0x42d8, expects 0x3113), soft-resets, writes
CLKGEN and the table, sends PHEN and COMPEN, and offers DIFF and USEFUL of
phases 0-4 as `in_proximityN_{diff,useful}_raw`; the IRQ only releases
NIRQ. No events. The compatible assumes SX9331 (five phases); the part
number is unconfirmed. Number 0251 was free on master, every open PR branch
and this directory on 2026-12-24 (0250 highest). Needs
`CONFIG_SX933X=m` (or y) by hand at first; `config-doha.fragment` sets `=y` since 2026-12-26. Checked: `git apply
--check` on kernel `p1227k`'s HEAD, also after 0248; the doha DTB builds
with cpp and dtc and contains the node; `checkpatch.pl --strict` only the
missing Signed-off-by and the "binding should be a separate patch" note
(one draft by design). Not compiled: no `flex`/`bison` and no arm64
cross compiler on the host, and no idle build container. No
`dt_binding_check`.

### Risks and test

- **Risk: the register table is downstream's, not checked against the
  datasheet.** A wrong write could leave the part scanning wrongly (wrong
  readings, no harm) but the SAR sensor is the modem's only input here.
- **Risk: probe disturbs the shared i2c3 bus** (the VL53L0X, 0248, and the
  CS35L41 amps live on it): a stuck transfer would slow or break them.
  The probe is a handful of 6-byte transfers.
- **Risk: IRQ storm.** The handler only reads IRQSRC; if NIRQ isn't
  released, the falling-edge line stays quiet rather than storming.
- **No effect on the modem is expected:** the modem gets SAR data from
  the ADSP/vendor side, not from this driver. Check that the call, LTE
  attach and `vendor.ril.radio.sar_sensor_distance` behave as before.
- **Phone test plan** (`fastboot boot` image only): (1) before loading
  the driver, `i2cget`-style read of 0x42d8 at 0x28 on i2c-1/3 (two address
  bytes, four data bytes) gives 0x00003113; any other value, stop and fix
  the compatible. (2) Load with `CONFIG_SX933X=m`: `dmesg` shows no
  "unexpected chip id" or "init failed". (3) Read
  `/sys/bus/iio/devices/iio:deviceN/in_proximity*_raw`, then bring a hand
  near the sensor edge of the phone: DIFF of the used phase moves. (4)
  `/proc/interrupts` count rises on a touch or release. (5) Make a call and
  an LTE attach with the driver bound: unchanged.

## 0252: FPC1020 sideband driver and the doha fingerprint node (#130, backlog item 1024)

Drafted 2026-12-24, untested on hardware, not in any image. A small
platform driver `drivers/misc/fpc1020-tee.c` (`fpc,fpc1020`,
`CONFIG_FPC1020_TEE`), its binding `misc/fpc,fpc1020.yaml`, the new `fpc`
vendor prefix, and in `sm6125-motorola-doha.dts` two fixed regulators
(`fp_1p8` on tlmm 128, `fp_3p3` on tlmm 127), the `fingerprint` node
(IRQ tlmm 92, reset tlmm 93, active low) and four pin states. The sensor's
SPI bus belongs to TrustZone, so the driver only powers the sensor,
releases reset and passes the IRQ on. It gives the closed FPC HAL the
interface it opens (`docs/clean-room/fingerprint-fpc.md` section B, which
the driver is written from): `/sys/class/fingerprint/fpc1020/` with `irq`
(level, `sysfs_notify` on each rising edge for `POLLPRI`), `irq_cnt`,
`hw_reset` (100 µs released, 5 ms asserted, 5 ms released), `modalias`
`fpc1020` and `vendor` `fpc`. The IRQ is a wake IRQ. Left out: `dev_enable`
(Motorola's notifier to the touch driver; nothing on mainline listens).

The node is enabled on every unit: the boot loader doesn't say FPC or Egis,
so userspace reads `fps_id` from the `hw` partition and loads the module
only on FPC units (`docs/clean-room/fingerprint-mainline.md`, "Variant
ident"; that reader isn't written yet). Build it as a module
(`CONFIG_FPC1020_TEE=m`, by hand at first; `config-doha.fragment` sets `=y` since 2026-12-26). Number 0252 was free on
master, every open PR branch and this directory on 2026-12-24 (0251
highest). Checked: `git apply --check` on kernel `p1230k`'s HEAD, also after
0248 and 0251; `fpc1020-tee.o` compiles with no warnings (clang r596125,
`W=1`, `.config` from `doha-mainline-kernel-out-p1230k`, AOSP prebuilt
flex/bison); the doha DTB builds and contains the node. `checkpatch.pl
--strict`: the missing Signed-off-by, `Co-Authored-By` spelling, MAINTAINERS
and "binding should be a separate patch" (one draft by design). Not checked:
modpost (no `vmlinux` symbols in a module-only build), `dt_binding_check`
(no dtschema on the host). Logs: `~/doha/mainline/logs/0252/`.

### Risks and test

- **Phone check ready:** `mainline/android/fpc-sideband-check.sh run <name>` (read-only; `--reset` pulses `hw_reset` once, off by default; exit 4 on an Egis unit) reports driver bound, the five sysfs nodes, `irq`/`irq_cnt`, wake IRQ, the `fp_1p8`/`fp_3p3` regulators, dmesg and the PR 951 `fps_id` properties. Selftest with fake trees; not yet run on the phone.
- **Untested names and timings.** The sysfs names, modes and reset timing
  come from the clean-room doc's description of the 4.14 driver, not from
  a mainline run. The HAL runs as `system`, so init still has to `chown
  system:system /sys/class/fingerprint/fpc1020/irq` as stock does (the
  attributes are root-only, `0400`/`0200`).
- **Guesses in the DT.** The 1.8 V / 3.3 V values only come from the
  downstream pin names, the regulators' inputs aren't known, and the IRQ
  pull-down and reset `bias-disable` are guesses (downstream sets no bias
  on the IRQ pin). Downstream keeps both LDOs on for good; here they are on
  only while the driver is bound, so the sensor is unpowered until then.
- **Egis units.** Both sensors use the same four lines. If the driver were
  built in or loaded on an Egis unit, it would power the ET516 and pulse its
  reset; probably harmless, never tested. Hence module only, loaded per
  `fps_id`.
- **Wake-ups.** A noisy IRQ line would keep the phone awake (`pm_wakeup_event`
  1 s per edge). `irq_cnt` and `/proc/interrupts` show it.
- **No TA here.** Capture needs Route A (0051/0052 plus a HAL); this patch
  alone gives no working fingerprint.
- **Phone test plan** (`fastboot boot` image only, test unit, no `/data`
  or `persist` writes): (1) `insmod fpc1020-tee.ko`: probe without error,
  `ls /sys/class/fingerprint/fpc1020/` lists the five files, `cat modalias
  vendor` gives `fpc1020` and `fpc`. (2) `cat irq` gives `0` with no finger;
  `/proc/interrupts` shows `fpc1020` on tlmm 92 with a stable count over a
  minute (no storm). (3) `echo 1 > hw_reset`, then `cat irq`: still `0` or a
  single edge, and `irq_cnt` grows by at most one. (4) Optional, after the
  sensor has been set up by the TA (Route A test image): a finger on the
  sensor raises `irq_cnt`; with the screen off and the phone suspended
  (`/sys/power/wakeup_count` before and after) a touch wakes it. (5)
  `rmmod` and `insmod` again: no warnings, the class device comes back.
  Pass for (1)-(3) is enough to promote the DT part; (4) needs the TA work.

## 0253: cpufreq.ignore_inefficient debug switch (#232/#365, backlog item 1042)

Drafted 2026-12-24, `git apply --check` clean on p1231k, not compiled, not
run on hardware, not in any image. A 0644 module parameter that makes the
cpufreq table search ignore the energy model's inefficient flags, so the
same image can run the screen-off A/B for the 300 MHz skip (protocol in
`docs/mainline/THERMAL.md`, "A/B for the 300 MHz skip"). Default off:
behaviour unchanged. No config fragment needed.
