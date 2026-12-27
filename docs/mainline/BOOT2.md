# doha on mainline Linux: boot 2

Ticket #87. Boot 2 is boot 1 (`FIRST-BOOT.md`) plus the SoC blocks
that need no firmware or userspace to probe: the DSI panel, the GPU,
cpufreq, TSENS thermal zones, and the remote processors (modem, ADSP,
CDSP) and Wi-Fi described in the DT. Everything here is **built and
validated on the host, not booted** (2026-12-01; the phone was not
connected, and boot 1 hasn't been tried either). Try boot 1 first: if
it doesn't get as far as `init`, boot 2 won't either.

Labels as in `FIRST-BOOT.md`: **sourced** = taken from our GPL kernel
`~/android/doha-kernel` (branch `lts`) or the phone's firmware files;
**guess** = not verified for doha.

## Images

| File | What |
|---|---|
| `~/doha/mainline/boot-mainline-2.img` | boot 2: DSI panel driven by the msm DRM driver |
| `~/doha/mainline/boot-mainline-2-fb.img` | same kernel and DTB, plus `msm.modeset=0`: no DRM driver, console stays on the bootloader framebuffer like boot 1 |
| `~/doha/mainline/boot-mainline-2.sha256` | checksums of both |
| `~/doha/mainline/boot-mainline-2/` | `Image.gz-dtb`, DTB and initramfs that went into them |

Boot 1 (`boot-mainline.img` and the files next to it) is unchanged.
Built with `mainline/build.sh all` and patches 0001-0015, back when
its default was `NAME=boot-mainline-2`. The script now defaults to the
newest boot (`BOOT5.md`) and refuses the names of every earlier one, so
these images can't be overwritten. The initramfs is boot 1's (same
`init.c`): banner, device lists, ACM gadget, reboot after 180 s.

Command line: boot 1's `cmdline-doha.txt` plus `msm.separate_gpu_kms=1`
(build.sh `CMDLINE_EXTRA`), so the display gets its own DRM device and
doesn't wait for, or fail with, the GPU.

## What boot 2 adds

Kernel tree `~/android/doha-mainline-kernel`, branch `doha`, exported
as `mainline/patches/0004`-`0015`:

| Patch | Change |
|---|---|
| 0004 | binding: `qcom,sm6125-{adsp,cdsp,mpss}-pas` in `qcom,sm6115-pas.yaml` (CX power domain only) |
| 0005 | `qcom_q6v5_pas.c`: the three SM6125 compatibles, reusing the generic ADSP/CDSP data and the SC8180X/SM6115 modem data |
| 0006, 0007 | bindings: `qcom,sm6125-tsens`, `qcom,sm6125-cpufreq-hw` |
| 0008 | `sm6125.dtsi`: cpufreq-hw node, CPUs as cooling devices |
| 0009 | `sm6125.dtsi`: TSENS and 15 thermal zones |
| 0010 | `sm6125.dtsi`: SMP2P (3 edges) and the modem, ADSP, CDSP remoteprocs with GLINK edges and FastRPC |
| 0011 | `sm6125.dtsi`: WCN3990 Wi-Fi node |
| 0012 | `sm6125.dtsi`: Adreno 610, GMU wrapper, GPU clock controller, GPU SMMU |
| 0013 | binding for the two doha panels (`motorola,doha-panel.yaml`) |
| 0014 | `sm6125-motorola-doha.dts`: MDSS/DSI + Tianma panel, LCDB placeholders, GPU, remoteprocs, Wi-Fi |
| 0015 | in-kernel pd-mapper: SM6125 uses SM6115's protection domain table |

No public SM6125 series for any of this was found: torvalds master and
GitLab `sm6125-mainline/linux` (all branches) have none of these
nodes; linux-next wasn't checked separately. lore
and patchwork refused automated search (403/bot wall), so a pending
series can't be ruled out. SM6115 (bengal) turned out to share almost
every address and interrupt with SM6125, and was the template.

### Per block

| Block | DT values | Source |
|---|---|---|
| cpufreq | `qcom,cpufreq-hw` (OSM v1 layout), domains at `0xf521000` / `0xf523000`, alternate clock GPLL0 main | sourced: `clock_cpucc` in `trinket.dtsi` and `clk-cpu-osm.c` (same register offsets: LUT 0x110/0x114, 32-byte rows, perf state 0x920; lowest entry 300 MHz from GPLL0) |
| TSENS | TM `0x4411000`, SROT `0x4410000`, uplow SPI 275, critical SPI 190, 16 sensors | sourced: `tsens0` in `trinket.dtsi`; sensor use from `trinket-thermal.dtsi` (sensor 5 unused there too) |
| Thermal trips | CPU: passive 90/95 C, critical 110 C; GPU: passive 85, critical 110; others: passive 115, critical 125 | guess: SM6115's mainline values; downstream leaves policy to userspace |
| Modem | `0x6080000`, wdog SPI 307, smp2p 435/428 SPI 70 mbox 14, glink SPI 68 mbox 12, `modem_mem`, CX | sourced: `pil_modem`, `qcom,smp2p-modem`, `glink_modem` in `trinket.dtsi` |
| ADSP | `0xab00000`, wdog SPI 396, smp2p 443/429 SPI 393 mbox 10, glink SPI 391 mbox 8, `adsp_pil_mem`, CX; FastRPC SIDs 0x43/0x44 | sourced (see `sm6125-adsp.md`); register size 0x4040 and FastRPC context bank split are guesses |
| CDSP | `0xb300000`, wdog SPI 265, smp2p 94/432 SPI 263 mbox 30, glink SPI 261 mbox 28, `cdsp_mem`, CX; FastRPC SIDs 0xc01-0xc06 | sourced: `qcom,turing`, `qcom,smp2p-cdsp`, `glink_cdsp`, fastrpc cb1-6 |
| Wi-Fi | `0xc800000`, CE SPIs 358-369, SID 0x80 mask 0x1, `wlan_msa_mem`, supplies L8/L16/L17/L23 | sourced: `icnss` in `trinket.dtsi`; `qcom,msa-fixed-perm` is a guess (SM6115 has it) |
| GPU | `0x5900000` SPI 177, gpucc `0x5990000`, SMMU `0x59a0000` SPIs 163, 167-174, OPPs 320-950 MHz on LOW_SVS..TURBO_NO_CPR, zap region `gpu_mem` | sourced: `trinket-gpu.dtsi`, `msm-arm-smmu-trinket.dtsi`, `gpucc-trinket.c` rate/corner table |
| Display | DSI0 `vdda` L18, panel reset TLMM 90 (active low), TE TLMM 89, `vddio` L9, Tianma FT8719 compatible | sourced: `doha-panel.dtsi`, `trinket-pinctrl.dtsi` `sde_dsi_active`/`sde_te_active` |
| LCD bias | two always-on `regulator-fixed` (`lcdb_ldo`, `lcdb_ncp`, 5.5 V nominal) | **choice**, see below; voltage label is a guess (downstream range 4.0-6.0 V) |

### The PMI632 LCDB decision

**Superseded by #154** (`LCDB.md`): patches 0041-0044 add a PMI632 LCDB
driver and replace the two fixed regulators; blank/unblank now cycles
the bias. The text below is the boot 2 decision as it was.

The panel's positive/negative bias comes from the PMI632 LCDB block
(`qcom,qpnp-lcdb-regulator` downstream, SPMI `0xec00`). Mainline has no
driver for it; `qcom-labibb-regulator` is for the different LAB/IBB
block of PMI8998. Options were a minimal LCDB driver or placeholders.
Boot 2 uses **placeholders**: two always-on fixed regulators that the
panel driver can enable and disable without effect. This relies on the
bootloader leaving the LCDB on after its splash screen, which it must,
since the panel is lit when the kernel starts. Consequences: the bias
stays on while the panel is blanked (a little power), and a panel
power cycle never cycles the bias. A real driver can replace the two
nodes later without touching the panel node. Writing one blind, with
no way to test it, risked switching the bias off with a wrong register
write, which would black the screen and lose the console.

### Panel choice

The DT names the Tianma FT8719 (`motorola,doha-tianma-ft8719`), the
panel in the test unit `<test-unit>`. The Himax unit needs
`motorola,doha-ds-hx83112a` instead; downstream, ABL picks the panel
and tells the kernel on the command line, which a mainline DT can't
follow. Until there's detection (two DTBs, or a bootloader-cmdline
based choice), **don't boot boot 2 on a Himax unit** expecting a
picture; use the `-fb` image there.

## Procedure

Same as boot 1 (`fastboot boot`, RAM only, writes nothing):

```sh
adb reboot bootloader
fastboot boot ~/doha/mainline/boot-mainline-2.img
# if the screen goes black once msm probes:
fastboot boot ~/doha/mainline/boot-mainline-2-fb.img
```

Read back `console-ramoops-0` on 4.14 exactly as in `FIRST-BOOT.md`.

Extra command-line switches for narrowing down a failure (rebuild with
`CMDLINE_EXTRA="msm.separate_gpu_kms=1 <switch>" mainline/build.sh bootimg`):
`cpufreq.off=1` (no frequency scaling) and `msm.modeset=0` (no DRM,
the `-fb` image). There's no such switch for TSENS; for a thermal
problem, drop the zones from the DTS.

## Success criteria, per block

What the log (screen, `/dev/ttyACM0` or ramoops) should show. The
boot 2 initramfs has no shell, so only the kernel log counts.

| Block | Success | Expected and harmless |
|---|---|---|
| Display | `[drm] Initialized msm ... for 5e00000.display-subsystem`, `msm_dpu ... bound`, then `fb0: msmdrmfb frame buffer device`; the console redraws once and keeps scrolling | the screen blanks for a moment during the mode set |
| Display (fail) | screen stays black or garbled after the msm lines | then boot the `-fb` image and send the log |
| GPU | `adreno 5900000.gpu: ...` binds and a second `Initialized msm ... for 5900000.gpu` | no zap/SQE firmware is loaded, since nothing opens the GPU in boot 2 |
| cpufreq | no `qcom-cpufreq-hw` errors; `cpufreq: ...` messages absent is fine | the phone may run slower or faster than boot 1 |
| TSENS | no `qcom-tsens` / `thermal` errors, no shutdown | |
| Remoteprocs | `remoteproc remoteprocN: adsp is available` (also cdsp, modem) | `Direct firmware load for qcom/sm6125/motorola/doha/adsp.mdt failed with error -2` and `Boot failed: -2` for ADSP and CDSP (they auto-boot; the modem doesn't). No firmware means no SCM call, so nothing reaches the DSPs |
| Wi-Fi | not probed: `ath10k_snoc` is a module and boot 2 loads none | |
| pd-mapper | nothing visible until a DSP runs | |

Things that would be a real failure: a reset or hang right after the
cpufreq, TSENS, SMMU or msm lines (the last line in ramoops tells
which), an unexpected power-off (a critical thermal trip from a bogus
sensor reading), or `Unable to handle kernel` oopses in any of these
drivers.

## Firmware for later boots

Boot 2's initramfs carries no firmware. To actually run the DSPs and
Wi-Fi (boot 3), the init needs to mount the phone's firmware partitions
**read-only** and start the remoteprocs. All file names below were
listed from the stock `NON-HLOS.bin` (`~/doha/stock-reteu-417/fw/`),
which on doha is an **ext4** image (not FAT) mounted as
`/vendor/firmware_mnt` in Android; on the phone it's partition
`modem_a`/`modem_b`.

| Needed by | Files | On the phone | Mainline path |
|---|---|---|---|
| Modem | `modem.mdt`, `modem.b00`-`b29` | `modem_X:/image/` | `/lib/firmware/qcom/sm6125/motorola/doha/` |
| ADSP | `adsp.mdt`, `adsp.b00`-`b27` | same | same |
| CDSP | `cdsp.mdt`, `cdsp.bNN` | same | same |
| GPU zap shader | `a610_zap.mdt`, `a610_zap.b00`-`b02` | same | same |
| GPU microcode | `a630_sqe.fw` | `/vendor/firmware/a630_sqe.fw` (in our 24.0 proprietary-files list), or linux-firmware | `/lib/firmware/qcom/a630_sqe.fw` |
| Wi-Fi (served to the modem) | `wlanmdsp.mbn` | `modem_X:/image/` | the path `tqftpserv` serves (it maps the modem's `/readonly/firmware/image/` requests to `/lib/firmware/...`; check its README) |
| Wi-Fi board data | `bdwlan.bin`, `bdwlan.bNN` | `modem_X:/image/` | packed into `ath10k/WCN3990/hw1.0/board-2.bin` with `ath10k-bdencoder`, variant `Motorola_doha` (the DT's `qcom,calibration-variant`) |
| Wi-Fi host side | `firmware-5.bin` | not on the phone | linux-firmware `ath10k/WCN3990/hw1.0/` |
| Modem EFS | `modemst1`, `modemst2`, `fsg` partitions | raw partitions | served by `rmtfs` (needs `qcom,rmtfs-mem` in the DT, not added yet) |

The phone keeps the split `.mdt`/`.bNN` form, so the DT's
`firmware-name`s end in `.mdt` and the files can be used as they are
(a symlink from the mainline path to the mounted `image/` directory is
enough). Upstream would want squashed `.mbn` files (`pil-squasher`).
The ADSP sensors PD also needs the `dsp_X` partition (ext4, the
Hexagon shared libraries), mounted read-only. Mount ext4 with
`ro,noload` so no journal is replayed onto the phone.

Userspace for boot 3: `rmtfs` (Linaro), `tqftpserv`, and for the
sensors `hexagonrpcd`. The protection domain mapper is now in the
kernel (patch 0015), and QRTR's name service is in the kernel too.

## Riskiest guesses

1. **The OSM lookup table**: downstream reads only 12 rows on trinket
   (`OSM_TABLE_REDUCED_SIZE`), mainline reads up to 40 and stops at the
   first repeated frequency. If rows 12-39 hold neither a repeat nor
   zeroes, mainline would add bogus frequencies and could hang the CPU
   when it selects one. SM6115 (whose downstream also uses the
   reduced table, **guess**) works upstream with the same code.
   Fallback: `cpufreq.off=1`.
2. **DSI bring-up**: the generated panel init sequences, the 14 nm PHY
   settings and the clock rates were never run. A wrong value gives a
   black or garbled screen after the msm driver takes over the
   framebuffer. Fallback: the `-fb` image.
3. **LCDB left on by the bootloader** (see above). If ABL turns the
   bias off before jumping to the kernel (unlikely, the splash is
   visible), the panel stays dark with DSI working.
4. **GPU clocks**: downstream also enables
   `GCC_SYS_NOC_COMPUTE_SF_AXI_CLK` for the GPU; the mainline binding
   allows six clocks and SM6115 runs without it. Only matters once
   something uses the GPU.
5. **Thermal trips from SM6115**: a sensor reading far off would trip
   a critical point and power the phone off (not reboot).
6. **ADSP FastRPC context banks** (0x43/0x44 split into two banks) and
   the PAS register size 0x4040 (from SM6115).
7. **Wi-Fi `qcom,msa-fixed-perm`**: taken from SM6115; if the modem
   doesn't own the MSA permissions on trinket, ath10k will fault on MSA
   access once Wi-Fi is started (boot 3, not boot 2).

## Validation done (2026-12-01)

- Kernel: clang `r596125`, no warnings in the build log; `Image.gz`
  12.9 MB (boot 1: 12.1 MB), DTB 65.7 KB. `make W=1` of the doha DTB:
  only the existing `sm6125.dtsi` DSI `#address-cells` warning.
  `qcom_q6v5_pas.o` and `qcom_pd_mapper.o` build with `W=1`, no
  warnings. checkpatch on 0004-0015: clean apart from "new file,
  update MAINTAINERS?" for the panel binding.
- `dt-validate -m` (dtschema 2026.9 from pip in a Debian 12 container,
  schemas from this tree) on the doha DTB: the only complaint is
  `motorola,dtbo-stubs` (the sink, expected), no undocumented
  compatibles. Same check on the ginkgo, willow, laurel-sprout and
  pdx201 DTBs (they share `sm6125.dtsi`): clean.
  `dt-doc-validate` on every touched binding and `make
  dt_binding_check` for them: clean.
- dtbo: all three doha overlays from the 24.0 `dtbo.img`
  (`lineage-24.0-20261201-...-dtbo.img`) apply to the boot 2 DTB with
  AOSP's `ufdt_apply_overlay`; decompiled and sorted, the result
  differs from the input only inside `/dtbo-sink`, `__symbols__` and
  the fixup nodes (0 lines elsewhere).
- Series check: `git am` of `0001`-`0015` onto `693c2e04e3f1` gives a
  tree identical to branch `doha`. Checked against v7.4 on 2026-12-22
  (#363): `git am` of `0001`-`0015` onto v7.4 applies clean.

## Deferred

- Interconnect: the GPU, DPU and remoteprocs carry no interconnect
  paths in boot 2. Done in boot 3 (patches 0016-0025,
  `INTERCONNECT.md`), except the remoteprocs, which vote their own
  bandwidth.
- IPA (mobile data), `qcom,rmtfs-mem`, Bluetooth (WCN3990 over UART),
  APR/audio nodes on the ADSP, Venus.
- Panel detection between Tianma and Himax; the generated drivers
  report 0x0 mm, while downstream says 65x129 mm (fix in patch 0003
  later).
- A real PMI632 LCDB driver (done in #154, `LCDB.md`).
- The touchscreen (another agent, out-of-tree modules, `TOUCH.md`).
