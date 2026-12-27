# doha on mainline Linux: SM6125 interconnect (boot 3)

Ticket #87, hand-off item 3. Boot 3 is boot 2 (`BOOT2.md`) plus an
interconnect (NoC bandwidth) driver for SM6125 and the consumer paths
that vote through it. Everything here is **built and validated on the
host, not booted** (2026-12-01). Labels as in `FIRST-BOOT.md`:
**sourced** = taken from our GPL kernel `~/android/doha-kernel` (branch
`lts`), **guess** = not verified for doha.

## Images

| File | What |
|---|---|
| `~/doha/mainline/boot-mainline-3.img` | boot 3: boot 2 plus the interconnect driver, NoC nodes, consumer paths and the CPU bandwidth monitor |
| `~/doha/mainline/boot-mainline-3-fb.img` | same, with `msm.modeset=0` (no DRM; see "When bandwidth drops") |
| `~/doha/mainline/boot-mainline-3.sha256` | checksums of both |
| `~/doha/mainline/boot-mainline-3/` | `Image.gz-dtb`, DTB and initramfs that went into them |

Boot 1 and boot 2 images are unchanged. Built with `mainline/build.sh`
when its default was `NAME=boot-mainline-3`; it now defaults to the
newest boot (`BOOT5.md`) and refuses the names of boots 1 to 4. Same
initramfs and command line as boot 2. The
config fragment adds `CONFIG_INTERCONNECT_QCOM_SM6125=y` (also the
Kconfig default with `ARCH_QCOM`) and `CONFIG_QCOM_ICC_BWMON=y` (a
module in arm64 defconfig, and our init loads no modules).

## Patches (0016-0025)

| Patch | Change |
|---|---|
| 0016 | binding `qcom,sm6125.yaml` (`qcom,sm6125-{bimc,cnoc,snoc}`, children `-clk-virt`, `-mmrt-virt`, `-mmnrt-virt`) and `dt-bindings/interconnect/qcom,sm6125.h` |
| 0017 | `drivers/interconnect/qcom/sm6125.c` (+ Kconfig, Makefile): 81 nodes on 6 providers |
| 0018 | `sm6125.dtsi`: `system_noc` (`0x1880000`, with `clk_virt`, `mmrt_virt`, `mmnrt_virt`), `config_noc` (`0x1900000`), `bimc` (`0x4480000`) |
| 0019 | all 17 QUP serial engines: `qup-core`, `qup-config`, and `qup-memory` for I2C |
| 0020 | SDHC1/SDHC2: `sdhc-ddr`, `cpu-sdhc` and OPP tables (sdhci-msm votes through the OPP table) |
| 0021 | USB (`usb-ddr`, `apps-usb`) |
| 0022 | MDSS (`mdp0-mem` via MMRT, `cpu-cfg`) |
| 0023 | GPU (`gfx-mem`) and `opp-peak-kBps` per GPU OPP |
| 0024 | bwmon binding: `qcom,sm6125-cpu-bwmon` |
| 0025 | CPU BWMON node `pmu@1b8e200` with the DDR level table |

No public SM6125 interconnect work was found to reuse: GitLab
`sm6125-mainline/linux` (all three branches), Codeberg
`sm61x5-mainline/linux` (`barni2000/7.3-develop`, `sm61x5/7.2.3`, the
newest SM6125 tree, with its own GPU node but no NoC driver) and its
GitHub mirror `omnipha/linux-sm61x5` only carry upstream's `sm6115.c`.
A web search found no lore series either. So the driver is new, modelled
on mainline `sm6115.c` (SM6115/bengal is the closest relative: same NoC
base addresses, same RPM bus clocks).

## What comes from where

| Item | Source |
|---|---|
| Topology (which master links to which slave), bus widths, QoS ports, QoS mode and priorities, "forwarding" (urgent forwarding) | sourced: `arch/arm64/boot/dts/qcom/trinket-bus.dtsi`; cross-checked mechanically against the driver (links, widths, ports, priorities, RPM ownership all match) |
| RPM master/slave IDs (`ICBID_*` numbers) | sourced: `include/dt-bindings/msm/msm-bus-ids.h` |
| Which nodes vote to the RPM | sourced: downstream sends RPM votes only for nodes without `qcom,ap-owned` (`msm_bus_fabric_adhoc.c`); only those carry RPM IDs here: masters ANOC_SNOC 110, BIMC_SNOC 21, QUP_CORE_0/1 170/171; slaves EBI 0, BIMC_SNOC 2, SNOC_BIMC 24, SNOC_CNOC 25, IMEM 26, QDSS_STM 30, A0NOC_SNOC 141, GPU_CDSP_BIMC 266 |
| Bus clocks: BIMC = RPM mem 0, CNOC = bus 1, SNOC = bus 2, MMNRT = mmaxi 0, MMRT = mmaxi 1, QUP virt = QUP clk | sourced: trinket `clk-smd-rpm.c`; identical to SM6115, and mainline `rpmcc-sm6125` already hands exactly these to interconnect (`sm_qnoc_icc_clks`) |
| `ab_coeff` 153 (BIMC), 142 (MMNRT), 139 (MMRT) | sourced: `qcom,util-fact` |
| QoS offsets 0x8000 (BIMC), 0x15000 (SNOC, MM virt) | SNOC sourced (`qcom,base-offset`, `qcom,qos-off` 0x1000 = mainline's QNOC stride); BIMC 0x8000 sourced: downstream `msm_bus_bimc_adhoc.c:30` `M_REG_BASE(b) = b + 0x8000` (QCM2290's `qcm2290.c` cites the same macro); unused until a BIMC master is marked AP-owned, see "BIMC QoS" below |
| Register sizes 0x60200 / 0x8200 / 0x80000 | sourced: `ad_hoc_bus` `reg` |
| SDHC bandwidths | sourced: `sdhc1`/`sdhc2` `qcom,msm-bus,vectors-KBps`, picked by the transfer rate each clock gives (`qcom,bus-bw-vectors-bps`) |
| SDHC CX levels | sourced: `gcc-trinket.c` `rate_max` of the SDCC clocks (SDCC1: LOW_SVS to 100 MHz, NOM to 384; SDCC2: SVS to 100 MHz) |
| USB | the dwc3-qcom driver's fixed votes (240/700 MB/s HS, 40 MB/s register) equal the downstream `usb0` vectors |
| MDSS `cpu-cfg` endpoint | sourced: downstream `mdss_reg` votes `MSM_BUS_SLAVE_DISPLAY_THROTTLE_CFG` (700); trinket has no display config slave |
| GPU OPP `opp-peak-kBps` | sourced: `trinket-gpu.dtsi` `grp3d` vectors indexed by each power level's `qcom,bus-freq` (320 MHz: 5448000 ... 900/950 MHz: 14432000) |
| CPU BWMON | sourced: `qcom,cpu-cpu-ddr-bwmon` (`qcom,bimc-bwmon4`, monitor `0x01b8e200`, global `0x01b8e100`, SPI 421); DDR levels from `ddr4_bw_opp_table` (200-1804 MHz x 8 bytes) |

## Design choices

- **No QoS programming.** No node is marked `ap_owned`, as in mainline
  `sm6115.c`, so the driver never writes a QoS register; the QoS values
  are in the tables for later. Downstream does program them (fixed
  priorities for QUP, SDC, USB, crypto; bypass for MDP, VFE, Venus).
  Writing NoC registers blind was the riskier option; the cost is that
  the boot-time defaults stay, which may matter for display underruns
  under heavy GPU load.
- **GPU path folded.** Downstream routes the GPU through a clockless
  virtual fabric (`qnm_gpu` -> `slv_gpu_cdsp_bimc` ->
  `mas_gpu_cdsp_bimc`, BIMC port 1 shared with the CDSP). The driver has
  one BIMC master `qnm_gpu` (`MASTER_GRAPHICS_3D`) that carries the RPM
  slave ID 266 of `slv_gpu_cdsp_bimc`, so the RPM gets the same vote.
  The QoS-only SNOC port `mas_qnm_gpu_qos` (no connections) is left out.
- **No interface clocks.** SM6115's SNOC/CNOC take GCC AXI clocks for QoS
  access; trinket's downstream lists none, and without QoS writes they
  wouldn't be used, so the SM6125 binding has no `clocks`.
- **BWMON added.** Without it nothing votes CPU-to-DDR bandwidth (the
  CPUs aren't interconnect consumers otherwise), and DDR would sit at
  the floor once the providers trim unused votes.
- **Remoteprocs: no paths.** `qcom_q6v5_pas` doesn't use interconnects;
  the DSPs vote their own bandwidth to the RPM.

## When bandwidth drops (sync_state)

At boot, `rpmcc-sm6125` hands the six bus clocks over at their maximum
and the interconnect core keeps every node at INT_MAX until
`sync_state`. Our config has `CONFIG_FW_DEVLINK_SYNC_STATE_TIMEOUT`
unset, i.e. **strict**: `sync_state` only runs once every enabled
consumer has probed (in the doha DT: GPU, MDSS, SDHC1, SDHC2, USB,
`uart4`, BWMON). Then each bus drops to the sum of the votes (at least
19.2 MHz, `keep_alive`).

- Normal image: all consumers are built in, so the drop happens a few
  seconds into boot. If anything goes wrong with bandwidth, it shows up
  right then (display glitch, eMMC errors, slow console).
- `-fb` image: with `msm.modeset=0` the MDSS and GPU drivers never
  probe, so `sync_state` never runs and every bus stays at maximum, as
  in boot 2. That is deliberate: the bootloader's MDP keeps scanning
  out the splash framebuffer and has no vote of its own. Expect
  `sync_state() pending due to ...` lines there; they're harmless.
- If a consumer fails to probe in the normal image, the same holds:
  buses stay high and the failure is visible elsewhere in the log.

## What to check on boot

The boot 3 initramfs has no shell, so the kernel log is the evidence
(screen, `/dev/ttyACM0`, ramoops as in `BOOT2.md`):

| Check | Good | Bad |
|---|---|---|
| Providers | no errors from `qnoc-sm6125` (six providers probe silently) | `qnoc-sm6125 ...: probe ... failed`, `Cannot ioremap`, `error -ENXIO` |
| RPM votes | nothing | `qcom_icc_rpm_smd_send mas N error` / `slv N error`: the RPM rejects an ID; note N |
| Consumers | GPU, MDSS, MMC, USB, UART probe as in boot 2 | `failed to get interconnect path`, `-EPROBE_DEFER` that never resolves |
| sync_state | display keeps working, eMMC keeps working after ~5-10 s | screen flicker or underrun (`dpu ... underrun`), `mmc0: ... timeout`, a hang a few seconds in: then boot the `-fb` image, which never drops bandwidth |
| BWMON | no `qcom-bwmon` errors | IRQ storm or errors: the register address guess was wrong |

Once a later initramfs has a shell (or the init is extended to `cat`
files), read:

```sh
mount -t debugfs none /sys/kernel/debug
cat /sys/kernel/debug/interconnect/interconnect_summary   # per-node avg/peak votes
cat /sys/kernel/debug/interconnect/interconnect_graph      # topology (graphviz)
cat /sys/kernel/debug/clk/clk_summary | grep -i -E 'bimc|snoc|cnoc|mmrt|mmnrt|qup'
```

In the summary, `ebi` should carry the BWMON, MDSS (`mdp0-mem`) and
eMMC votes; `qxm_mdp0` a few hundred MB/s with the panel on; `qnm_gpu`
0 while the GPU is idle.

## Riskiest guesses

1. **RPM accepts the votes.** The IDs are the ones downstream votes
   with, and the request format is the same (`bmas`/`bslv` resources,
   key `bw`, in both `msm-bus-board.h` and mainline `icc-rpm.h`), but
   whether this RPM firmware takes every one of them from the AP was
   never seen on hardware. A rejection makes `icc_set_bw` fail and can
   break a consumer's probe. It would show as `qcom_icc_rpm_smd_send`
   errors.
2. **Bus rates after sync_state.** If a consumer under-votes (DPU's
   bandwidth model for this panel, eMMC in HS400), the drop at
   `sync_state` can cause display underruns or eMMC timeouts.
   Fallbacks: the `-fb` image (no drop, but no DRM), or boot 2 (no
   interconnect at all). Building boot 3 without the driver is not a
   fallback: the consumers would wait for the missing provider forever.
3. **BWMON address.** Mainline's unified BWMON v4 layout assumes the
   global block is 0x100 below the monitor block; trinket's downstream
   node says monitor `0x01b8e200`, global `0x01b8e100`, which fits, but
   SM6115 has its monitor at `0x01b8e300`. Wrong registers would mean a
   stuck or storming IRQ 421. Fallback: delete `pmu@1b8e200` (then DDR
   follows only device votes).
4. **SDHC CX levels.** The new OPP tables make sdhci-msm vote VDDCX
   (NOM at 192/384 MHz); boot 2 left CX alone. If the eMMC misbehaves
   at the switch to HS400 after boot 3 only, look here.
5. **The GPU slave vote** (RPM slave 266 on the folded GPU master) is a
   construction of ours; downstream sends it from a separate node.

## Validation done (2026-12-01)

Logs: `~/doha/mainline/logs/boot3/` (`kernel.log`, `panels.log` = W=1
objects, `dtb-w1.log`, `dt_binding_check.log`, `dt-validate.log`).

- Kernel (clang `r596125`): no warnings in the build log. `W=1` build
  of `sm6125.o` (with the panel drivers): no warnings. Image.gz 12.9 MB,
  DTB 70.0 KB.
- `make W=1` of all five SM6125 DTBs (doha, ginkgo, willow,
  laurel-sprout, pdx201): only the existing DSI `#address-cells`
  warning.
- `make dt_binding_check` for `qcom,sm6125.yaml` and
  `qcom,msm8998-bwmon.yaml`: clean. `dt-validate -m` with the full
  processed schema on the five DTBs: the only complaint is
  `motorola,dtbo-stubs` (the sink). Tooling: local Docker image
  `doha-dtschema:2026.9`, built from `debian:12` plus `python3-pip
  python3-venv python3-dev swig make gcc libc6-dev flex bison bc
  libyaml-dev pkg-config cpp`, with a venv holding `dtschema==2026.9`
  and `yamllint` (`swig` and `python3-dev` are needed for `pylibfdt`).
  `dt_binding_check` ran in it with the kernel tree mounted read-only
  and `O=` in `/tmp`.
- dtbo: the three doha overlays (entries 0-2 of
  `lineage-24.0-20261201-...-adbkey-dtbo.img`) apply to the boot 3 DTB
  with `ufdt_apply_overlay`; with `/dtbo-sink`, `__symbols__` and the
  fixup nodes removed, each result is property-for-property identical
  to the input.
- Driver tables cross-checked by script against `trinket-bus.dtsi`.
- checkpatch `--strict` on 0016-0025: only the missing Signed-off-by
  (left to the owner, as for 0001-0015), the `Co-Authored-By` form,
  MAINTAINERS reminders and the short Kconfig help (same as
  `INTERCONNECT_QCOM_SM6115`).
- Series: `git apply` of 0001-0025 onto `693c2e04e3f1` gives a tree
  identical to branch `doha`. Checked against v7.4 on 2026-12-22 (#363):
  `git apply` of 0001-0025, one after the other, applies clean.

## MM virt QoS registers (2026-12-23, #232)

Do the MM virt fabrics (MDP, VFE, Venus) have QoS registers of their
own? No separate block, but their QoS ports are real: they are SNOC
ports.

- Downstream `trinket-bus.dtsi`: `fab-mmrt_virt` and `fab-mmnrt_virt`
  name `mmrt_virt-base`/`mmnrt_virt-base`, and the `ad_hoc_bus` `reg`
  maps both (like `qup_virt-base` and `fab-gpu_vert-base`) to the
  SNOC's `0x1880000 0x60200`. They carry the SNOC's
  `qcom,base-offset = <0x15000>` and `qcom,qos-off = <0x1000>` and,
  unlike QUP virt and GPU virt, no `qcom,bypass-qos-prg`, so
  downstream programs their AP-owned masters at msm_bus init:
  `mas-qxm-mdp0` (qport 5, "bypass"), `mas-qxm-vfe0` (10, "bypass"),
  `mas-qxm-venus0` (9, "bypass"), `mas-qxm-venus-arm9` (13, "fixed",
  prio 4), all with `qcom,forwarding`; plus `mas-qxm-cpp` (15, prio 3)
  and `mas-qxm-jpeg` (4, prio 1) without forwarding.
- Patch 0018: `interconnect-mmrt`/`interconnect-mmnrt` are children of
  the SNOC node with no `reg`. Patch 0017 gives both descs
  `sys_noc_regmap_config` and `qos_offset = 0x15000`, so icc-rpm's
  probe finds no memory resource and takes the parent's (SNOC) regmap
  (`dev_get_regmap(dev->parent, NULL)` in `icc-rpm.c`). A write lands at
  SNOC + 0x15000 + 0x1000 * port + 0x8, the address downstream uses;
  not a wrong address. QCM2290 (`qcm2290.c`) and SM6115 (`sm6115.c`)
  have the same shape; QCM2290 marks the same four ports (5, 9, 10, 13)
  AP-owned there, with no interface clocks.
- What a "bypass" port gets: nothing mode-specific on either side. For
  QNOC fabrics (downstream `qcom,bus-type = <3>`) downstream
  `msm_bus_qnoc_adhoc.c` `msm_bus_noc_qos_init()` ignores
  `qcom,qos-mode`; it writes the default priority (`qcom,prio`, 0 if
  absent) and the urgent-forwarding bit to `QOS_MAINCTL_LOW`, and
  clears the limiter and regulator enables. Mainline
  `qcom_icc_set_qnoc_qos()` (all SM6125 NoCs but BIMC are
  `QCOM_ICC_QNOC`) writes `areq_prio` and `urg_fwd_en` to the same
  register and leaves limiter and regulator at their reset values. The
  NOC-type path (`qcom_icc_set_noc_qos`, with a real bypass mode
  value) is not used here.

So the draft is possible: `mainline/patches-draft/0247` marks the four
masters above AP-owned (their table values already match downstream:
prio 0 and forwarding on for MDP, VFE, Venus; prio 4 and forwarding on
for the ARM9). CPP and JPEG stay unwritten: no camera driver yet, and
QCM2290 has no port-15 precedent. None of the four has an RPM ID in
0017, so no RPM vote changes.

## BIMC QoS (#232, backlog 979, 2026-12-24)

The old caveat "BIMC offset not sourced" is closed: the offset is sourced
(0x8000, see the table above). Downstream `trinket-bus.dtsi` has six masters on
`fab_bimc` (no `qcom,bypass-qos-prg` on that fabric):

| Master | qport | `qcom,qos-mode` | Line |
|---|---|---|---|
| `mas_apps_proc` | 0 | **fixed**, prio 0 (`qcom,ap-owned`) | `:120-133` |
| `mas_snoc_bimc_rt` | 2 | bypass | `:136-146` |
| `mas_snoc_bimc_nrt` | 3 | bypass | `:149-159` |
| `mas_snoc_bimc` | 6 | bypass | `:162-172` |
| `mas_gpu_cdsp_bimc` | 1 | bypass | `:175-185` |
| `mas_tcu_0` | 4 | **fixed**, prio 6 (`qcom,ap-owned`) | `:188-201` |

So four of the six BIMC masters are bypass downstream and need nothing
ported: mainline's `qcom_icc_set_bimc_qos()` writes only BKE_EN = 0 for a
bypass port, the reset value, and the `sm6125.c` table already has these
four as `NOC_QOS_MODE_BYPASS`. The first version of this item assumed
all six were bypass; `apps_proc` and `tcu_0` are "fixed", so BIMC is not
entirely moot: marking them `.qos.ap_owned` would write their health
registers and BKE_EN = 1 (prio 0 and 6, table values already match). That
is a possible follow-up draft, not written: CPU and SMMU-TCU priority at
the memory controller is a tuning change with a hang risk like 0246's.

Drafted 2026-12-24 as `mainline/patches-draft/0249` (#232, backlog 995):
untested, not in any image; risk and test plan in
`mainline/patches-draft/README.md`.

## Deferred

- QoS programming (`ap_owned`), once the driver has been seen to work.
  SNOC part drafted as `mainline/patches-draft/0246` (2026-12-23,
  #232), MM virt part as `0247` (same day, see below): both untested,
  not in any image; risks and test in `mainline/patches-draft/README.md`.
- `scm` crypto path (`MASTER_CRYPTO_CORE0` -> EBI; SM6115 has one),
  IPA, Venus, camera, UFS paths: no consumers in the doha DT yet.
- CPU frequency-based DDR voting (downstream `cpu*-cpu-ddr-lat`
  memlat governors); mainline has no RPM-SoC equivalent beyond BWMON.
- An init that mounts debugfs and dumps `interconnect_summary` into
  the log.

## Memory speed and big-core speed (#310, patches 0170-0172)

2026-12-17, test unit (XT2019-1 only), kernel branch `membw-310`. Memory
looked three to eight times slower than on the 4.14 LineageOS kernel.
Findings, logs and tools: `~/doha/mainline/m5-orchestration/research/membw-310.md`
(local). CPU clocks were never the problem (1800 / 2016 MHz both).

**Cause 1: DDR stayed at its lowest rate.** Only bwmon voted for the CPUs
and it can't leave its lowest level (one core moves at most ~1.3 GB/s at
200 MHz; the next level needs 1.6 GB/s). Slow memory keeps the traffic low,
and low traffic keeps memory slow. Fix: OPP tables for both clusters with
a DDR vote per CPU frequency, from downstream's `cpu0/cpu4-cpu-ddr-latmon`
LPDDR4X map (0172, the same mechanism as upstream sdm845/sc7180). 0170
makes each vote cheap (icc-rpm no longer resends bandwidth the RPM already
has: 0.70 ms to 0.013 ms median, ~580 votes/s when scrolling). 0171 uses
the suspend OPP (300 MHz) in s2idle. Side effect: no fast switching for
cpufreq any more, so schedutil runs in a kthread.

**Cause 2: the Spectre v4 mitigation on the big cores.** Every kernel entry
and exit calls the firmware (SMCCC `ARCH_WORKAROUND_2`, ~13 us each): a
system call takes 26-31 us on a big core, 0.3 us on a little one (not
affected). The 4.14 kernel is built without it (`CONFIG_ARM64_SSBD` not
set). **Decision (owner, 2026-12-17): off in the test images.**
`mainline/cmdline-doha.txt` has `ssbd=force-off`. This removes the
kernel's Spectre v4 protection on the big cores and makes
`PR_SPEC_STORE_BYPASS` unavailable. To turn it on again, delete
`ssbd=force-off` from that file (or build with the kernel default
`ssbd=kernel`); the big cores then run at about half the speed of the
little ones again.

| One core, idle phone | 4.14 | before | after |
|---|---|---|---|
| big: read / write / copy MB/s | 9194 / 12070 / 5678 | 1219 / 1135 / 581 | 9280 / 11815 / 5206 |
| big: latency, system call | 182 ns, 0.17 us | 672 ns, 26-31 us | 186 ns, 0.30 us |
| little: read / write / copy MB/s | 2370 / 8931 / 2226 | 595 / 1545 / 481 | 1836 / 7687 / 1715 |
| camera debayer, big core, ms/frame | - | 257 | 49.6 (212 with the votes only) |

Little cores stay ~20% under 4.14 because their table tops out at 1017 MHz
DDR (downstream's choice; 4.14 pins 1804).

**Idle cost:** about +25 mW awake with the screen off (241/227 mW before,
266/254 mW after; meter +-15 mW), until the RPM is told about CPU sleep
(#232). s2idle: 5 of 5 cycles, both clusters and DDR at 300 MHz suspended.

**Command line:** with `ssbd=force-off`, bring-up timer
(`androidboot.doha.timeout`), `slot_suffix=_b` and the camera switch the line
is about 475 of 511 bytes; `container-build.sh` fails above 511.

**Not fixed, seen on the way:** SystemUI spins at 50-100% of a big core on the
lock screen after a boot that wasn't unlocked once (stack:
`NoRemeasureMotionLayout.onMeasure` in a loop). Unlocking once stops it.
Userspace, not kernel; it skews idle power tests.

**Series check:** `git am` of `0001`-`0172` onto `693c2e04e3f1` gives a tree
identical to kernel branch `membw-310`. Checked against v7.4 on 2026-12-22
(#363): `git am` of `0001`-`0172` stops at `0129` (fastrpc, already upstream
in v7.4); without `0129`-`0134` (all six fastrpc, upstream in v7.4) the rest
applies clean. Only the XT2019-1 test unit was tested; a
unit with a different OSM frequency table would log `failed to update OPP`.
