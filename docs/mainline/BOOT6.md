# doha on mainline Linux: boot 6, the first boot on hardware

Ticket #87. Boot 6 is boot 5 (`BOOT5.md`) plus the fixes needed to get
past Motorola's bootloader. It is the first mainline kernel that ran on a
doha: the test unit `<test-unit>` (Tianma FT8719 panel), 2026-12-04,
`fastboot boot` only (RAM, nothing flashed).

## Result

With `FW_DSP=0` (no ADSP/CDSP firmware in the initramfs):

- Kernel to `/init` in 0.77 s. The init ran its whole 180 s timeline, then
  rebooted into LineageOS by itself. `console-ramoops-0` on LineageOS
  then holds the complete mainline console.
- **Display works.** DPU 5.4 (`0x50040000`), DSI and the generated Tianma
  FT8719 panel driver come up and `msm-kmsdrmfb` takes over from
  simplefb at 0.92 s. The init's output is readable on the panel.
  DCS brightness reads back (3342 of 4095).
- **Variant selection works:** `doha-variant: Tianma FT8719 panel and
  touchscreen, from /chosen/mmi,panel_name "tm_ft8719_fhd_vid"`.
- **Touch works:** the FT8719 firmware loads (zero flash) and touches
  arrive with coordinates; the init logs each finger down/up
  (`doha6: touch down x=.. y=..`).
- eMMC in HS200 (58.2 GiB, all partitions), 3.6 GB RAM, cpufreq-hw
  (614-1804 MHz on the little cluster), all TSENS thermal zones, the
  USB gadget (ACM), gpio-keys, the modem/ADSP/CDSP remoteprocs (not
  started: no firmware in this build).

Logs: `~/doha/mainline/logs/hw/` (`boot6*-acm.txt` from the ACM port,
`boot6*-console-ramoops.txt` from pstore).

## What stopped boots 1-5

All three are Motorola bootloader behaviour, not kernel bugs:

1. **Base DTB `model` must be the stock string** "Qualcomm
   Technologies, Inc. TRINKET SoC". With "Motorola Moto G8 Plus" the
   bootloader answers `Booting OKAY`, then resets to fastboot without
   jumping to the kernel (about 1 s, no output, nothing on screen).
   Found by bisecting with a stub kernel (5 s timer wait, then PSCI
   `SYSTEM_RESET`): accepted images end in LineageOS, rejected ones in
   fastboot. `compatible`, `qcom,msm-name` and `qcom,pmic-name` don't
   matter. Patch 0032 (0034 before #157).
2. **The bootloader copies the dtbo overlay's root properties** over the
   base DTB's, so the kernel starts with model "doha" and compatible
   "qcom,trinket-doha", "qcom,trinket-moto", "qcom,trinket". Everything
   that keys on the root compatible misses the board; visible first as
   `msm-mdss: Couldn't find UBWC config data for this platform!` (no
   DRM). `motorola-doha-variant.c` now restores compatible and model at
   `pure_initcall`. Patch 0033 (was 0035).
3. **`console=` on our command line becomes `console=null`.** The kernel
   has no console and `/dev/console` doesn't open. Since #157 the
   command line has no `console=` at all (see below); the init's
   fallback to `/dev/tty1` stays in case.

Boot 6 also renamed the RAM node to `memory` and added the APSS
watchdog. Neither is needed; both were taken out in #157 (below).

## How a failed `fastboot boot` looks, and why ramoops doesn't help then

`fastboot boot` sets the reboot mode to fastboot, so any reset before
the kernel takes over (or the bootloader's own reject) lands in fastboot
again, and a trip through fastboot mode clears the ramoops region. A
reset from a running mainline kernel (PSCI) goes to LineageOS instead,
and then ramoops survives. Entering fastboot with the keys or with
`fb_mode_clear` changes nothing.

## With DSP firmware (`FW_DSP=1`)

The first run failed: ADSP, CDSP and the GPU zap shader all stopped at
`error -22 initializing firmware` (the PAS `init_image` SCM call). The
cause is the SHM bridge (`CONFIG_QCOM_TZMEM_MODE_SHMBRIDGE=y` in arm64
defconfig): this TZ accepts the bridge but then rejects the PAS calls,
the same as sdm670. Patch 0034 (was 0036) puts SM6125 on
`qcom_tzmem`'s list of machines without a working SHM bridge. Then:

- **ADSP and CDSP boot** (`remote processor adsp/cdsp is now up`, still
  `running` at the end of the 180 s run, no crash or reset).
- **The GPU initialises**: SQE and zap load, no `gpu hw init failed`.
- cpufreq scales (1804.8 MHz under load).

The modem isn't started (no rmtfs/tqftpserv yet, see `BOOT5.md`).

## Open problems seen in the logs

- SMMU context faults from the display (SID 0x400, iova `0x5c003000`):
  the splash scanout loses its mapping when MDSS gets its translated
  default domain. Ratelimited, they continue until about 21 s. With
  `-fb` (no DRM) the screen stays white (wrong: the owner saw black in
  #149). Fixed in #149 by mapping the splash 1:1 (the new patch 0035,
  "map the splash 1:1 for MDSS", not the old 0035 mentioned above), see
  `SPLASH-SMMU.md`. The `-fb` screen staying black is a separate,
  still open problem (INTF1 underruns).
- `psci: [Firmware Bug]: failed to set PC mode: -3`: harmless, see
  below.
- The host user isn't in `dialout`, so `/dev/ttyACM0` is read through
  Docker (`docker run --device /dev/ttyACM0 ...`), or after
  `sudo usermod -aG dialout $USER`.

## Small errors from boot 6 (#157)

Tested 2026-12-04 on `<test-unit>` with `fastboot boot`, four runs of
the full 180 s timeline (logs `boot6-157{a,b,c,}-*.txt` in
`~/doha/mainline/logs/hw/`; `boot6-157-*` is the final series without
debug prints). The patch series lost two patches, so 0034-0036 are now
0032-0034.

All of this was seen on one unit only (XT2019-1 reteu, bootloader
`MBM-3.0-doha_retail-f9b10e522bd-210929`). The watchdog, RAM node and
`console=` findings are bootloader behaviour: another variant or
bootloader version could differ. If a G8 Plus resets some 25 s into a
mainline boot, check `WDT_EN` first (old patches 0032-0033, git history
of `mainline/patches/`). `mainline/build.sh` now refuses to overwrite
`boot-mainline-6` and builds `boot-mainline-7` by default.

- **`l5: unsupportable voltage range: 3300000-3104000uV`: fixed**
  (patch 0002). l5 is the SD card's I/O supply, l22 its card supply.
  Our DT gave l22 the PMIC's full range (2.944-3.304 V), so the MMC core
  chose a 3.3 V card voltage and `regulator_set_voltage_triplet()` first
  asked l5 for 3.3-3.6 V, above l5's 3.104 V maximum. The stock kernel
  runs the SD card at 2.95 V (`qcom,vdd-voltage-level = <2950000
  2950000>`, I/O `<1800000 2950000>` in
  `trinket-moto-common-overlay-base.dtsi`), as the other SM6125 boards
  in mainline do. l22 is now 2.944-2.95 V and l5 1.648-2.95 V; the
  message is gone. The test unit has no SD card, so a card itself
  hasn't been tried.
- **`cpufreq_policy_online: ->get() failed` (x4): fixed** (patch 0008).
  This was the gold cluster (CPUs 4-7): it had no cpufreq policy at
  all. The `alternate` clock was `<&gcc GPLL0_OUT_MAIN>`, which
  gcc-sm6125 registers as a fixed-factor `clk_hw`. The qcom clock
  provider only hands out its `clk_regmap` clocks, so `clk_get()`
  returned NULL and the rate was 0 (debug print: `hw=0`). The first
  LUT entry (source 0, the alternate clock) became 0 kHz; the
  bootloader leaves the gold cluster in perf state 0, so `->get()`
  returned 0 and the policy failed for each of CPUs 4-7. Also,
  GPLL0_OUT_MAIN is 300 MHz on SM6125 (GPLL0_OUT_EARLY is 600 MHz:
  `F(100000000, P_GPLL0_OUT_EARLY, 6, ...)`), and the driver halves the
  alternate rate. With `<&gcc GPLL0_OUT_EARLY>` (as SM6115 uses its
  600 MHz GPLL0) the entry is 300 MHz, the downstream `OSM_INIT_RATE`.
  Now: `policy4 cpus 4 5 6 7`, 300-2016 MHz; policy0 300-1804.8 MHz,
  idling at 300 MHz. Not fixed here: gold stayed at 2016 MHz for the
  whole run (it reached it during boot and the idle gold CPUs never ask
  schedutil for less). Later p1229 (Android, screen off, 2026-12-24): silver
  idled at 614.4 MHz, gold at 652.8, 300 MHz never (the energy model from 0217 marks 300 MHz inefficient, schedutil skips it;
  `THERMAL.md` "Why the CPUs idle at 614/653 MHz"). Before, it sat at the bootloader's 300 MHz. To
  look at again once a real userspace runs, together with CPU idle
  states, which `sm6125.dtsi` doesn't have yet.
- **`psci: [Firmware Bug]: failed to set PC mode: -3`: harmless, left
  as is.** The firmware reports OS-initiated (OSI) suspend support, so
  the PSCI driver asks for platform-coordinated (PC) mode at boot, and
  TZ answers `PSCI_RET_DENIED`. Other Qualcomm firmware does the same
  (SC8280XP); upstream lowered the message to info level for that
  reason ([LKML, 2022-10](https://lkml.indiana.edu/hypermail/linux/kernel/2210.3/01834.html)).
  The suspend mode only matters for `CPU_SUSPEND` with idle states, and
  SM6125 has no `idle-states` or `power-domains` for its CPUs yet, so
  nothing uses it. Whether to use OSI is a question for when idle
  states are added (`cpuidle-psci-domain` switches to OSI itself when
  the DT has CPU power domains).
- **APSS watchdog (old patches 0032-0033): not needed, dropped.** With
  the watchdog node disabled, doha ran the whole 180 s and rebooted
  normally (boot 157b). A debug print in `qcom_wdt` probe (boot 157c)
  read `WDT_EN=0`: the bootloader leaves the watchdog off (its bark and
  bite registers hold 0x7ffff and 0xc7fff, about 16 s and 25.6 s, but
  it isn't enabled). `CONFIG_QCOM_WDT=y` left `config-doha.fragment`
  (defconfig's `=m` stays). The node can come back later as a normal
  feature.
- **RAM node `memory` (part of old patch 0034): not needed, dropped.**
  With the SoC dtsi's `memory@40000000` (and no `memory` node) the
  bootloader fills in the RAM and the kernel reports the same `Memory:
  3588896K/4158464K available` (boot 157b).
- **`console=null`: avoided.** The bootloader only rewrites the
  `console=` arguments it finds (our two became two `console=null`);
  it adds none of its own. `stdout-path` is no help: it names a serial
  port, and doha's UART isn't reachable. With no
  `console=` on the command line the kernel enables the first console
  with a tty, the VT: `/proc/consoles` shows `tty0 -WU (EC p)`, the
  "unable to open an initial console" warning is gone, and the init
  writes to `/dev/console` again. `cmdline-doha.txt` drops
  `console=ttyMSM0,115200n8 console=tty0`. The init now also logs
  `/proc/consoles`.

## Next

1. Done in #149 (`SPLASH-SMMU.md`), except the black `-fb` screen.
2. Modem: done in #150 (`MODEM.md`), it boots with rmtfs and tqftpserv
   in the initramfs and its WLAN PD announces WLFW. Wi-Fi scans since #151
   (`WIFI.md`).
3. Audio: speaker playback works since #155 (`AUDIO.md` section 0).
   PMI632 charger (`PMI632-CHARGER.md`).
