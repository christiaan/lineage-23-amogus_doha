# Thermal, cpufreq and the CPU energy model on mainline

Index page for #232 (thermal HAL, cpufreq, CPU idle, suspend drain) and
#365 (energy model). States repeat the linked docs and comments only.
Newest state: ticket #232 (private tracker)
(and 365).

## Status

| Feature | State | Evidence |
|---|---|---|
| TSENS and 15 thermal zones | Read on hardware in the initramfs since boot 6 (all TSENS zones); logged under load on Android once (p1223o-3, see "Load run"; it hit the 60 C abort); PMIC thermistor zones unconfirmed (ADC_TM5 not in the DT) | BOOT6.md line 25; SM6125-STATUS.md "Thermal (tsens)" row; #232 body |
| Android thermal HAL | Read-only AIDL HAL written (qcom-open-daemons daemons/thermal-hal, wired into the mainline product, merged as PR 671 on 2026-12-24), runs in p1261-alpha and reports temperatures to Android (2027-01-01, `dumpsys thermalservice`); no throttling tuned. #232 stays open | SM6125-STATUS.md "Thermal (tsens)" row; ANDROID-USERSPACE.md "State of the running system (m2-172b, for M3)"; #232 body |
| cpufreq-hw scaling | Scales on hardware (614-1804 MHz little cluster, gold 300-2016 MHz after patch 0008); downstream's 12 rows are explained (a size cap, see "Where the 12 rows and the 2016 MHz idle come from" below) | SM6125-STATUS.md "CPU frequency" row; BOOT6.md |
| schedutil lowers the clock under idle | A busy loop on cpu4 leaves 2016 MHz; with screen off and USB adb it keeps jumping between 1.4 and 2.0 GHz and never settles at 300 MHz. Not a cpufreq-hw fault; not a stuck vote either (see below). p1229, Android screen off: silver idles at 614.4 MHz, gold at 652.8 MHz, 300 MHz never: the energy model marks 300 MHz inefficient and schedutil skips it (see "Cause: the energy model" below) | #232 comment 13124, #254 comment 20641 |
| Energy model (patch 0217, `dynamic-power-coefficient` 100 silver / 282 gold, values borrowed from `sm6115.dtsi`, not measured) | PASS on the phone: `energy_model/cpu0` and `cpu4` with 8 states each, power rises with frequency, `sched_energy_aware=1`, `CONFIG_ENERGY_MODEL=y`; merged as PR #382 | #365 comments 12864 and 12910, image `p1222c-adbkey`; ENERGY-MODEL.md |
| EAS battery benefit | Not measured; needs a reliable fuel gauge (#302) | ENERGY-MODEL.md "Phone checks", item 6 |
| CPU idle (PSCI OSI) and suspend system sleep | In progress, see the CPU idle section | SM6125-STATUS.md "CPU idle: PSCI OSI (#232)"; #232 comments |

## Where to read more

- SM6125-STATUS.md: rows "Thermal (tsens)" and "CPU frequency"; [CPU idle: PSCI OSI (#232)](SM6125-STATUS.md#cpu-idle-psci-osi-232).
- ENERGY-MODEL.md (whole page: formulas, phone checks, expected values).
- BOOT6.md (first hardware read of cpufreq and TSENS).
- ANDROID-USERSPACE.md: [14. M2: userspace up without display (#172)](ANDROID-USERSPACE.md#14-m2-userspace-up-without-display-172), [State of the running system (m2-172b, for M3)](ANDROID-USERSPACE.md#state-of-the-running-system-m2-172b-for-m3).
- Tickets: #232 (body: desk plan, downstream trips 110 C with userspace thermal-engine doing the throttling; comment 13124), #365 (comments 12723, 12864, 12910).

## Test scripts

- `mainline/android/check.sh`: read-only smoke run on image p1222c, the image that carried the #365 result (#254 comment 12867: 14 PASS); it has no thermal check of its own.
- `mainline/android/sleep-check.sh`: suspend checks (see SLEEP.md).
- Energy model checks are by hand: `mount -t debugfs debugfs /sys/kernel/debug`, `ls /sys/kernel/debug/energy_model` (ENERGY-MODEL.md "Phone checks").
- `mainline/android/thermal-load-check.sh run <run>`: tsens, cpufreq, GPU devfreq, cpuidle, genpd and qcom_stats under bounded load, hard abort at 60 C (never raised). Run once: see "Load run".
  Limits (PRs 850, 860, #256; the phone's sh is 32-bit): `THL_ABORT_C`
  1..60 (can only be lowered; above 60 is refused), `THL_START_C`,
  `THL_INTERVAL`, `THL_IDLE`, `THL_ONE`, `THL_ALL`: whole numbers of at most
  8 digits, no leading zero; `THL_CPU` 0..30 (default 4); the loop count
  1..31, else 8. Bad values exit 2 before any phone contact. The phone-side
  watchdog counts a reading of 10 or more digits as over the limit, and when
  no thermal zone is readable in a pass it kills the load and logs it (fails
  closed).

## Load run (p1223o-3, 2026-12-23, #232)

Image p1223o-enforcing-adbkey, kernel 7.4.0-doha+, cable in, screen on, no SIM,
`thermal-load-check.sh` defaults (idle 120 s, one busy loop on cpu4 180 s, 8
loops 180 s). Logs: `~/doha/mainline/logs/p1223o-3/` (thermal.tsv, raw.txt).
Verdict FAIL by design: the 60 C abort fired in stage all, load killed.

| Stage | Hottest zone (max) | Other zones (max) | cpufreq | Throttling |
|---|---|---|---|---|
| idle | cpu5 40.1 C | cpuss 36-38, rest 25-36 | policy0 614-1805 MHz, policy4 1536-2016 MHz | none |
| one (cpu4) | cpu4 53.0 C | cpu5 51.4, cpu6/7 46.6, cpuss 44-47 | policy0 614-1805, policy4 2016 | none |
| all (aborted after ~2 s) | cpu5 73.4 C | cpu4 71.2, cpuss2 65.3, cpuss1 65.0, cpu7 60.5, cpu6 59.2, cpuss0 58.2 | policy0 1805, policy4 2016 | none seen (no time) |

- GPU devfreq stayed at 320 MHz in every stage; no zone other than the CPU
  ones passed 47 C.
- cpuidle (idle stage, 120 s): cpu0 state1 `cpu-sleep-0-0` +33.5k entries, 52 s
  resident; cpu4 state1 `cpu-sleep-1-0` +52.9k, 78 s. During "one", unloaded
  cpu0 still gained 133 s in state1; loaded cpu4 gained none. genpd: only
  gpu_gx/gpu_cx on, rest off. qcom_stats vlow/vmin count 0 (screen on).
- The jump from ~41 C to 59-73 C in the first sample (2 s) after starting 8
  loops at max frequency is faster than expected for the die; sensor or real
  fast die heating is not settled. One loop only reached 53 C after 180 s.
  The sample interval (5 s) is the abort's overshoot margin: 73 C was read
  13 C past the limit. A rerun should use `THL_INTERVAL=1`, or fewer loops.
- Nothing throttled because no trip was reached: the CPU zones' first
  passive trip is 90 C (see "Trips and throttling" below), and the run
  stopped at 73 C.

## Trips and throttling (desk, 2026-12-23, #232)

The throttle run of c16921 (trip lowered, one busy loop, 60 C abort, trip
written back on exit/kill, refuses above 55 C) is
`mainline/android/tools/thermal-throttle-check.sh [-z thermal_zoneN] [-t ZONE_TYPE]
[-i TRIP] ...` (default: the one zone of type `cpu4-thermal`, found by scanning, as zone numbers change between boots; none or several = refused,
trip 0 must be `passive`; exit 3 unreadable temperature, 4 trip not restored); its host selftest is
`mainline/tests/thermal-throttle-check-selftest.sh`.

Kernel tree v7.4 with our patches (`~/android/doha-mainline-kernel`,
HEAD 76db477ad); line numbers are in that tree before patch 0237.

The 2 s jump looks like real heating, not a sensor artefact:

- TSENS v2 does its calibration in hardware: both mainline
  (`drivers/thermal/qcom/tsens.c:386-400`, deci-C times 100, generic
  `qcom,tsens-v2` data with `adc = 0`) and downstream
  (`drivers/thermal/tsens2xxx.c:58-82` in the 4.14 tree) read the
  calibrated LAST_TEMP field. Neither applies a per-sensor slope or
  offset in software.
- Sensor-to-zone mapping matches downstream `trinket-thermal.dtsi`
  (sensors 0-4, 6-15; 9-12 are the gold cores, 6-8 cpuss).
- `thermal.tsv`: one loop also jumped 35.6 to 49.8 C on cpu4 within 2 s
  (t=126 to 128), then climbed only 3 C in 180 s. When the loop stopped
  it fell from 53 to 41 C within 3 s (t=306 to 309). A sensor in the
  core reads fast both ways, with a plateau: that is the core-to-package
  gradient. An offset error would also show at idle, and idle reads
  34-40 C.

Why nothing throttled:

- `sm6125.dtsi` (patch 0009) has passive trips at 90 and 95 C and a
  critical trip at 110 C on the CPU zones (cpu5: 3650-3682). The 90 C
  trip maps all cores of the cluster to the cpufreq cooling devices
  (`#cooling-cells = <2>` on every CPU node, line 64 and on;
  `CONFIG_CPU_THERMAL=y`, step_wise is the default governor). The GPU
  zone has 85 C passive and 110 C critical (3788-3810). 73 C is below
  all of them.
- No zone sets `polling-delay-passive`, so thermal_of uses 0
  (`drivers/thermal/thermal_of.c:179-193`), and the zone is only
  re-evaluated on a TSENS up/low interrupt (`thermal_core.c:291-294`).
  step_wise moves one state per evaluation
  (`gov_step_wise.c:52-55`), so between 90 and 110 C the gold cluster
  would drop at most two OPPs before the critical shutdown. Patch 0237
  adds 250 ms passive polling to the CPU and GPU zones, like sm8250 and
  sm6350.
- No LMh: `cpufreq_hw` (`sm6125.dtsi:3406-3420`) has no `dcvsh`
  interrupts, so `qcom-cpufreq-hw.c:456-458` skips LMh and
  `scaling_cur_freq` reports the frequency Linux asked for
  (`qcom-cpufreq-hw.c:148-177`), not the one the hardware runs. A
  hardware limit would not show in the log. Downstream has
  `lmh_dcvs0/1` on one shared SPI 37 with `qcom,plat-mitigation-disable`
  (`trinket-thermal.dtsi:19-37`). Mainline requests one IRQ per domain
  without IRQF_SHARED, and has no SM6125 entry in
  `drivers/thermal/qcom/lmh.c`, so adding it is not a DT one-liner.

Downstream for comparison:

- Kernel step_wise zones at 110 C passive, 10 C hysteresis, each core to
  THERMAL_MAX_LIMIT (`trinket-thermal.dtsi:643-847`); the `*-usr` zones
  (110/115/125 C) only report to userspace.
- The stock `thermal-engine-doha.conf` (vendor blobs,
  `vendor/etc/thermal-engine-doha.conf:61-115`) throttles on the skin
  thermistor `msm_therm` (PMIC ADC): gold cluster floor 1804/1536/1401
  MHz at 42/44/46 C, silver 1612/1420 MHz at 43/50 C, display dimming
  from 48 C. The mainline DT has no ADC_TM5, so there is no msm_therm.
  This is the throttling a phone would feel, and it belongs in the
  thermal HAL work, not in the DT.
  Candidate patch 0238 (2026-12-23, untested on hardware) adds the
  PM6125 thermistors (pa_therm0 AMUX_THM1, quiet_therm AMUX_THM2,
  xo_therm, msm_therm GPIO1 = PM6125 gpio3; all 100k pull-up,
  ratiometric, from downstream `trinket.dtsi` and
  `trinket-doha-common-overlay.dtsi`), enables ADC_TM5
  (`CONFIG_QCOM_SPMI_ADC_TM5=y`) and a `skin-thermal` zone on msm_therm
  with the stock set points above as passive trips (2 C hysteresis,
  1 s passive polling), each pinning one cpufreq cooling state. The
  states assume 8-entry cpufreq-hw tables (ENERGY-MODEL.md); the phone
  check is to read `scaling_available_frequencies` and confirm
  `skin-thermal` reads close to `battery` at idle. pa/quiet/xo get a
  125 C "hot" trip only (downstream: report only). chg_therm (PMI632
  GPIO2) is not in it.
- The mainline 90 C trips are stricter than downstream's kernel trips,
  so they stay.

What protects the hardware today:

- The 110 C (CPU, GPU) and 125 C (others) critical trips. Thermal core
  calls `hw_protection_shutdown`, then `orderly_poweroff(true)`
  (`kernel/reboot.c:1038-1061`). With
  `CONFIG_THERMAL_EMERGENCY_POWEROFF_DELAY_MS=0` there is no backup
  timer (`reboot.c:1016`). `force=true` powers off if the usermode
  poweroff fails, which it does on Android (no `/sbin/poweroff`).
- The TSENS hardware critical threshold (`TM_Sn_CRITICAL_THRESHOLD`,
  TM + 0x60, `tsens-v2.c:43,105`) is programmed by firmware. Linux never
  writes it and masks its interrupt (`tsens.c:674-676`). Its value on
  doha is unknown: the regmap has no `max_register`, so there is no
  debugfs dump, and `CONFIG_DEVMEM` is off.

### LMh (desk, 2026-12-23, #232)

Follow-up to the "No LMh" bullet above. Mainline tree as above
(`~/android/doha-mainline-kernel`, v7.4 + our patches up to 0240);
downstream is the LineageOS 4.14 kernel `~/android/doha-kernel` (branch
`lts`). Result: no DT-only patch. Hardware throttling works without
Linux (firmware runs it); only reporting it needs a small `lmh.c`
change plus DT, and a DT-only try would be wrong (see 3 and 4).

**1. What downstream does, and what the firmware exposes**

- One LLM (limits) block at 0xf550800 serves both clusters, with one
  interrupt, SPI 37. Two `qcom,msm-hw-limits` nodes share it:
  `lmh_dcvs0` (`qcom,affinity = <0>`, OSM domain 0xf521000) and
  `lmh_dcvs1` (affinity 1, OSM domain 0xf523000), both with
  `qcom,plat-mitigation-disable` (`trinket-thermal.dtsi:19-37`). Every
  CPU node points at its cluster's node with `qcom,lmh-dcvs`
  (`trinket.dtsi:70-259`). Driver `drivers/thermal/qcom/msm_lmh_dcvs.c`,
  `CONFIG_QTI_THERMAL_LIMITS_DCVS=y` (`amogus_doha_defconfig:2818`).
- No `qcom,legacy-lmh-enable`, so the driver never sends the
  ALGO_MODE_ENABLE SCM calls (`msm_lmh_dcvs.c:645-681`): the boot
  firmware has LMh running already. Linux only (a) sets the thermal
  ARM/HI/LOW thresholds through SCM from the `lmh-dcvs-00` zone
  (user_space governor, one 95 C trip with 30 C hysteresis, so
  arm 65 C, high 95 C, low 94.5 C; `trinket-thermal.dtsi:583-597`,
  `msm_lmh_dcvs.c:302-336`), only for cluster 0, (b) caps frequency
  through SCM FREQ_CAP as the cpufreq cooling backend
  (`msm_lmh_dcvs.c:372-400`), and (c) reports the hardware limit to the
  scheduler.
- Per-cluster DCVSh state is exposed: each OSM domain's register +0x704
  holds the frequency the hardware actually runs
  (`LIMITS_CLUSTER_REQ_OFFSET`, `msm_lmh_dcvs.c:68,695`). The shared
  interrupt is cleared by writing 0xff to LLM +0x8
  (`msm_lmh_dcvs.c:69,688,220`). Both handlers request SPI 37 with
  `IRQF_SHARED` (`msm_lmh_dcvs.c:749-751`); neither can tell which
  cluster fired, so each reads its own +0x704 and polls every 10 ms
  until the cap is gone (`msm_lmh_dcvs.c:202-250`).
- SM6125 is OSM (`qcom,cpufreq-hw`), not EPSS: mainline already reads
  +0x704 as `reg_current_vote` (`qcom-cpufreq-hw.c:403-412`). So the
  firmware does expose DCVSh per cluster, through one shared interrupt.

**2. Mainline SoCs of the same OSM generation**

| SoC | LMh node | cpufreq-hw interrupts |
|---|---|---|
| sdm845 | two, `qcom,sdm845-lmh` at 0x17d70800/0x17d78800, SPI 33/32, 65/94.5/95 C (`sdm845.dtsi:4056-4078`) | `interrupts-extended = <&lmh_cluster0 0>, <&lmh_cluster1 0>` (`sdm845.dtsi:5568`) |
| sm8150, sc8180x | two, SPI 33/32 (`sm8150.dtsi:4584-4605`, `sc8180x.dtsi:3933-3955`) | sm8150 none (`sm8150.dtsi:4570-4582`): LMh only sets thresholds |
| qcm2290 (agatti) | one, `"qcom,qcm2290-lmh", "qcom,sm8150-lmh"` **at 0xf550800, SPI 37**, 65/94.5/95 C (`agatti.dtsi:2653-2663`) | `<&lmh_cluster 0>`, `dcvsh-irq-0` (`agatti.dtsi:2640-2645`); single cluster |
| sm6115 | none | none (`sm6115.dtsi:3173-3183`) |
| sm6375 | none (EPSS) | direct GIC SPI 30/31, `dcvsh-irq-0/1` (`sm6375.dtsi:1834-1846`); EPSS clears its own interrupt |

Agatti uses the very same LLM block, address and SPI as trinket, but
has one cluster. The sm6125 entries would be:

```
lmh_cluster: lmh@f550800 {
	compatible = "qcom,sm6125-lmh", "qcom,sm8150-lmh";
	reg = <0x0 0x0f550800 0x0 0x400>;
	interrupts = <GIC_SPI 37 IRQ_TYPE_LEVEL_HIGH>;
	cpus = <&cpu0>;
	qcom,lmh-temp-arm-millicelsius = <65000>;
	qcom,lmh-temp-low-millicelsius = <94500>;
	qcom,lmh-temp-high-millicelsius = <95000>;
	interrupt-controller;
	#interrupt-cells = <1>;
};
/* in cpufreq_hw (sm6125.dtsi:3406-3420) */
interrupts-extended = <&lmh_cluster 0>, <&lmh_cluster 1>;
interrupt-names = "dcvsh-irq-0", "dcvsh-irq-1";
```

The cpufreq-hw binding already allows two interrupts for
`qcom,sm6125-cpufreq-hw` (`cpufreq-qcom-hw.yaml:149-166`); the LMh
binding needs a `qcom,sm6125-lmh` entry next to qcm2290
(`qcom-lmh.yaml:28-30`). The `sm8150-lmh` fallback is right: its
match data does not enable the algorithms (only sdm845 has
`LMH_ENABLE_ALGOS`, `lmh.c:33,235`), which
matches downstream not sending them. The 65/94.5/95 C values are what
downstream programs too.

**3. Is `lmh.c` needed?** Yes, and it needs a change:

- On OSM SoCs cpufreq-hw cannot clear the interrupt: `qcom_soc_data`
  has no `reg_intr_clr` (`qcom-cpufreq-hw.c:403-412`), so the handler
  only masks it (`qcom-cpufreq-hw.c:389-401`). The clear is
  `lmh.c`'s `irq_enable` writing 0xff to +0x8 (`lmh.c:53-60`). Pointing
  cpufreq-hw straight at GIC SPI 37 (the sm6375 style) leaves the
  level interrupt asserted.
- Two domains on one line: cpufreq-hw requests each `dcvsh-irq-N`
  without `IRQF_SHARED` (`qcom-cpufreq-hw.c:469-470`), and `lmh.c`
  creates a one-entry domain whose parent handler only raises hwirq 0
  (`lmh.c:41-50,214`). Patch needed in `lmh.c`: a two-entry domain, the
  parent handler raising both (as downstream, the cluster cannot be
  told apart; each policy then compares +0x704 with its request,
  `qcom-cpufreq-hw.c:363-378`), enable/disable of the parent counted
  over both children so one cluster does not mask the other
  (`lmh.c:53-67`), and the threshold SCM calls for both node ids
  (today one node id from `cpus`, `lmh.c:143-154`; downstream sets only
  cluster 0, so cluster 0 only would match downstream).
- What it buys: `scaling_cur_freq` then reads +0x704, the real
  frequency (`qcom-cpufreq-hw.c:135-145,175-176`), and the scheduler
  gets hw pressure (`qcom-cpufreq-hw.c:357`). Throttling itself happens
  without it.

**4. Risk of trying it**

- DT-only, cpufreq-hw pointed at SPI 37: the second domain's
  `request_threaded_irq` fails with -EBUSY, `qcom_cpufreq_hw_lmh_init`
  returns the error (`qcom-cpufreq-hw.c:469-473`) and the gold policy
  has no cpufreq (`qcom-cpufreq-hw.c:591`). The silver one gets an
  uncleared level interrupt: each re-enable fires again, an IRQ and
  work-item loop while throttled or longer.
- `lmh` node that fails to probe (e.g. SCM call missing): cpufreq-hw's
  `platform_get_irq_optional` returns -EPROBE_DEFER since the domain
  is never created (`drivers/of/irq.c:538-540`). That call is in the
  per-policy `qcom_cpufreq_hw_lmh_init` (`qcom-cpufreq-hw.c:447-460`,
  called from `cpu_init`, line 591), not in the driver probe, so the
  driver itself does not defer. `cpufreq_online` fails once for each
  policy; as far as read from `cpufreq.c` it is retried only when that
  CPU goes through hotplug online (`cpuhp_cpufreq_online`, `cpufreq.c:2965`),
  not by a probe retry. So those policies have no cpufreq, and the CPUs
  stay at whatever frequency firmware left (unverified on hardware).
  The code comment at `qcom-cpufreq-hw.c:452-453` ("if there is an
  error, allow cpufreq to be enabled as usual") disagrees with the
  code for this case: only -ENXIO is tolerated. This is the main risk
  of the DT side and has to be tested with the `lmh.c` change, not on
  its own.
- SCM: low. `lmh.c` checks `qcom_scm_lmh_dcvsh_available()` first
  (`lmh.c:156`), and downstream on this firmware sends the same
  LMH_DCVSH threshold calls (`msm_lmh_dcvs.c:302-336`, same svc/cmd and
  node ids as `lmh.c:17-19`). Not sending ALGO_MODE_ENABLE or the
  profile change avoids the calls downstream never makes. No fuse,
  partition or AVB effect: a bad call is at worst a TZ fault and reboot.
- Open: SPI 37 could also be taken by another mainline node later
  (none in `sm6125.dtsi` today), and the 0x400 size is agatti's;
  downstream maps 0x1000 but uses only +0x8.

Next step, if wanted: a kernel item "lmh.c: shared two-cluster domain
+ sm6125 DT" ([build+phone]), checked with a load run that pushes the
gold cores past 95 C or with the 65 C arm threshold lowered for the
test. Not filed as a patch here.

**Drafted as 0244/0245, not in any image, untested** (2026-12-23,
backlog 726/727, branch `lmh-patch-232`; the files are in
`mainline/patches-draft/`, which no build applies). 0244 (`lmh.c`): a
`qcom,sm6125-lmh` match with a new `LMH_SHARED_CLUSTERS` flag (no
`LMH_ENABLE_ALGOS`): two-entry domain, the parent handler raises both
hwirqs, the parent is enabled while any child is (bitmask under a raw
spinlock), thresholds for cluster 0 only (node id from `cpus = <&cpu0>`,
as downstream). Other SoCs keep a one-entry domain. 0245: binding entry,
the section 2 node and `dcvsh-irq-0/1` in `cpufreq_hw`, but **without the
`qcom,sm8150-lmh` fallback** of section 2: a kernel with only the sm8150
match makes a one-entry domain, so `dcvsh-irq-1` would not map. Needs
`CONFIG_QCOM_LMH=y` (in `patches-draft/lmh.fragment`, not in
`config-doha.fragment`, so images stay unchanged; inert without the DT node): with cpufreq-hw built in and LMh as a module, both
policies get -EPROBE_DEFER, `cpufreq_register_driver` then returns
-ENODEV (`cpufreq.c:3048-3053`) and the probe is not retried. Compiled:
`lmh.o` (W=1) and `sm6125-motorola-doha.dtb` build clean on `p1223q`
with clang-r596125; no `dtbs_check`, not booted. Still behind the
section 5 verdict: only after the thermal HAL.

Review risk (PR 735): SPI 37 is level-triggered and cleared only in
the enable callback, so while one cluster is throttled the other
cluster's 10 ms poll re-enables, clears and re-fires the shared line.
Expect extra IRQs and polls, not wrong frequencies. On hardware, check
the `/proc/interrupts` rate of the LMh line during a throttle.

**5. What LMh adds over patch 0237, SCM on a locked TZ, verdict
(desk, backlog 636)**

- Over the passive trips of patch 0237 (250 ms polling, step_wise, 90 C
  trips; see "Trips and throttling"): the hardware limit is a
  firmware-side cap that already acts without Linux (section 1), at the
  95 C high threshold with 65 C arm (the same numbers as
  `agatti.dtsi:2653-2663`). Linux software throttling acts at 90 C, so
  the hardware limit is a backstop above it, not a replacement. The
  Linux side adds only visibility: real frequency in `scaling_cur_freq`
  and hw pressure to the scheduler (section 3). It does not add a
  current (BCL) limit: those algorithms are not enabled from HLOS here
  (the enable calls at `lmh.c:161-182` run only when the match data is
  `LMH_ENABLE_ALGOS`, set only for sdm845 at `lmh.c:235`; no `qcom,legacy-lmh-enable` downstream).
- SCM on a locked TZ: `lmh.c` would send only LMH_DCVSH threshold calls
  (`lmh.c:192-211`; availability check `qcom_scm.c:1819`). Downstream
  sends the same SCM_SVC_LMH/LIMITS_DCVSH call on stock firmware
  (`msm_lmh_dcvs.c:257-283`), so the stock TZ accepts it. Not tested on
  mainline: whether the call is accepted from mainline's secure-world
  entry is unknown until a boot. The profile-change and ALGO_ENABLE
  calls are not sent (`lmh.c:159-189` is skipped for the sm8150
  fallback).
- Verdict: **do not do it now; only after the thermal HAL and the
  load-run numbers.** Throttling works without it, 0237 already
  protects at 90 C, and the only gain is a frequency readback. The
  cost is a two-domain `lmh.c` rewrite and the no-cpufreq failure
  mode from section 4. Revisit if the HAL work shows cpufreq readback
  disagreeing with the hardware, or if gold cores sit above 95 C.
  Feasible technically: no blocker found, no fuse/AVB/GPT risk.

## Design: read-only AIDL thermal HAL (desk, 2026-12-23, #232, backlog 627)

Goal: `android.hardware.thermal.IThermal/default` registered and
reporting the 15 kernel zones. Read-only: it writes no trip, no policy
and no cooling state (limits stay with the kernel's cpufreq/devfreq
cooling and need the owner's approval to change). Desk design, nothing
built or run. AIDL files read: `~/android/doha-24.0/hardware/interfaces/thermal/aidl`
(V3 in the tree: `IThermal`, `Temperature`, `TemperatureThreshold`,
`CoolingDevice`, `ThrottlingSeverity` NONE..SHUTDOWN = 0..6).

### Zone to TemperatureType

The kernel names a zone after its DT node (`/sys/class/thermal/thermal_zoneN/type`
= `cpu4-thermal`, `gpu-thermal`, ...); N changes between boots, so the HAL
scans `type` at start and matches by name. `temp` is millidegrees C.

| Zone `type` | TemperatureType | Name reported |
|---|---|---|
| cpu4-thermal .. cpu7-thermal (gold cores) | CPU | `cpu4`..`cpu7` |
| cpuss0-thermal .. cpuss2-thermal (silver cluster, cools cpu0-3) | CPU | `cpuss0`..`cpuss2` |
| gpu-thermal | GPU | `gpu` |
| display-thermal | DISPLAY | `display` |
| mdm-core-thermal | MODEM | `modem` |
| wlan-thermal | WIFI | `wlan` |
| camera-thermal | CAMERA | `camera` |
| video-thermal, cdsp-thermal, aoss0-thermal | SOC | `video`, `cdsp`, `aoss0` |
| power_supply `pmi632-battery` `temp` (tenths of C, not a thermal zone) | BATTERY | `battery` |
| (nothing) | SKIN | see below |

- BATTERY comes from the PMI632 charger's power_supply `temp` (check the
  node exists on the current image before relying on it; the old Android
  battery service already reads the same node, so this is a
  cross-check, not new data).
- SKIN: there is no thermistor on master (no ADC_TM5, so no `msm_therm`, see
  "Trips and throttling"; patch 0238 adds `skin-thermal` once tested, and
  the HAL should then report it as SKIN instead of a proxy). Stand-in, in order of preference: (1) the
  `display` zone (tsens 14, close to the panel/back of the board); (2)
  BATTERY, which is the coolest large mass and what users feel. Report
  one SKIN entry named `skin-proxy` = max(display, battery) only if the
  measured load run shows display tracking the case; otherwise report no
  SKIN at all. An honest absent SKIN is better than a wrong one: Android
  then falls back to BATTERY/other types. `forecastSkinTemperature`
  returns EX_UNSUPPORTED_OPERATION. To decide, the next load run should
  log display and battery (thermal-load-check.sh already logs display via
  tsens). Since 2026-12-23 (PR 687) this is owner question 1 in "Open
  owner decisions" below, no longer an open item for the implementation.
- CPU per-core zones are all reported (the framework takes the max for
  its CPU headroom). Gold core zones read fast and plateau (see
  "Trips and throttling"): the readings are real, only the time
  constant is short.

### Thresholds from the DT trips

`getTemperatureThresholds` returns, per entry, 7 floats indexed by
ThrottlingSeverity (index 0 NONE is NaN; unused levels NaN), read from
`trip_point_N_temp`/`_type` (the HAL reads them, never writes):

| Zone group | trips (passive / critical) | Severity slots |
|---|---|---|
| CPU zones (cpu4-7, cpuss0-2) | 90, 95 / 110 C | LIGHT NaN, MODERATE NaN, SEVERE 90, CRITICAL 95, EMERGENCY NaN, SHUTDOWN 110 |
| GPU | 85 / 110 C | SEVERE 85, SHUTDOWN 110 |
| aoss0, cdsp, wlan, camera, video, mdm-core, display | 115 / 125 C | CRITICAL 115, SHUTDOWN 125 |
| BATTERY | none in the DT | see below |

- Values are never hard-coded: the HAL walks `trip_point_*`, sorts the
  passive ones ascending and assigns them to the severities above. A DT
  change (e.g. a skin-based policy later) then needs no HAL change.
- BATTERY thresholds: the example HAL's Android-side defaults
  (SEVERE 45, SHUTDOWN 60 C) are not backed by any DT or charger limit
  here; use them only as a documented constant in the HAL, labelled as
  such, or leave NaN. The charger's own JEITA limits (PMI632-CHARGER.md)
  stay in the driver.
- `coldThrottlingThresholds` all NaN (no cold trips in the DT).
- Hysteresis (`trip_point_N_hyst`) is applied by the HAL when it
  leaves a severity (drop only below threshold minus hyst), matching
  the kernel's own behaviour.

### Throttling severity mapping

`Temperature.throttlingStatus` = the highest severity slot whose
threshold the current value is at or above (NONE below the first). With
the table above a CPU zone reads NONE up to 89.9 C, SEVERE from 90,
CRITICAL from 95, SHUTDOWN from 110. Android treats SEVERE as
THERMAL_STATUS_SEVERE (apps asked to shed load), CRITICAL as critical
(battery saver and background limits), SHUTDOWN as the last status
before the kernel powers off at 110 C. Observed so far: idle 25-40 C, one
loop 53 C, 8 loops 73 C in 2 s, so a user never sees anything but NONE
in normal use; the load run with patch 0237 (see
"Trips and throttling") is the only way to test the SEVERE path. The HAL
does not claim throttling it does not see: the kernel's cpufreq cooling
state (below) is the evidence of real throttling and is reported
separately.

### Cooling devices

`getCoolingDevices` is cheap and read-only: scan
`/sys/class/thermal/cooling_device*/type` and `cur_state`.

- cpufreq cooling (`cpufreq-cpu0`.. or the kernel's `thermal-cpufreq-N`
  type) -> CoolingType CPU, `value` = `cur_state`.
- GPU devfreq cooling -> GPU, `value` = `cur_state`.
- `powerLimitMw`, `powerMw`, `timeWindowMs` = 0 (no power model is
  exported; the energy model, ENERGY-MODEL.md, could fill `powerMw`
  later but is not needed).
- Anything else in `cooling_device*` (e.g. `Processor`) is skipped.
- Cooling-device callbacks: only `value` changes; handled with the same
  poll as temperatures.

### Callbacks and polling

- Binder service, one thread pool, state in a mutex-protected list of
  registered callbacks (copy the example's registration logic:
  reject nullptr and duplicates, `unregister` fails with
  EX_ILLEGAL_ARGUMENT for an unknown callback; type-filtered callbacks
  keep their type).
- `getTemperatures*` and `getCoolingDevices*` read sysfs on every call
  (about 16 small file reads; no cache needed).
- Callback path: a poll thread reads all zones every 5 s while at least
  one callback is registered (the framework registers one at boot, so
  effectively always) and sends `notifyThrottling` only when a zone's
  `throttlingStatus` changes, never on plain temperature drift. That is
  slow enough for battery (a handful of reads; wakes the CPU only while
  awake: use `CLOCK_MONOTONIC`, no wakelock, no `CLOCK_BOOTTIME` timer,
  so no suspend blocker and no effect on the suspend/drain work in
  SLEEP.md).
- Faster path, optional second step: `poll()` on `/sys/class/thermal/
  thermal_zoneN/temp` is not supported by the kernel, but the kernel
  netlink thermal events (`thermal` genl multicast group:
  `THERMAL_GENL_EVENT_TZ_TRIP_UP/DOWN`) fire when a trip is crossed.
  Subscribing would make severity changes immediate with no polling
  cost. Needs `CONFIG_THERMAL_NETLINK=y` (check) and one more SELinux
  class (`netlink_generic_socket`, plus the family lookup); keep as an
  upgrade, start with the 5 s poll.
- Dumpsys: implement `dump(fd)` listing zones with type, value, severity
  and thresholds, so `dumpsys android.hardware.thermal.IThermal/default`
  is a useful check.

### SELinux

Reuse the type AOSP already ships: `hal_thermal_default` (domain) and
`hal_thermal_default_exec` in `system/sepolicy/vendor/hal_thermal_default.te`.
Its `file_contexts` line only matches `.../android.hardware.thermal-service.example`
and `thermal@1.x-service`, so either name our binary
`android.hardware.thermal-service.doha`, with a product `file_contexts` line to
`hal_thermal_default_exec`, or keep the example's name. The AIDL service
name needs a `service_contexts`-style entry only if `hal_thermal` is not
already in the platform's `hal_thermal_service`: check
`system/sepolicy/private/service_contexts` for
`android.hardware.thermal.IThermal/default`, it is the existing
`hal_thermal_service` label. Rules to add in
`sepolicy/vendor/hal_thermal_default.te` of the product:

- `allow hal_thermal_default sysfs_thermal:dir r_dir_perms;` and
  `:file r_file_perms`. system_server already has the same on
  `sysfs_thermal`. **Gap:** the platform's genfs_contexts has no
  `/class/thermal` mapping (only the tracefs thermal events), so
  `/sys/class/thermal` is probably `sysfs` (generic) on mainline. The
  product's `genfs_contexts` then needs entries under the tsens device
  path, e.g. `genfscon sysfs /devices/virtual/thermal u:object_r:sysfs_thermal:s0`
  (zones and cooling devices are virtual devices; `/sys/class/thermal`
  symlinks resolve to `/devices/virtual/thermal/...`). Check against the
  existing `sysfs_wakeup` line for tsens (genfs_contexts:58), which shows
  the sysfs path style. Confirm the real path on the phone before adding
  (`readlink -f /sys/class/thermal/thermal_zone0`).
- `allow hal_thermal_default sysfs_batteryinfo:dir r_dir_perms;` and
  `:file r_file_perms` for the battery `temp` (that label is already set
  on the PMI632 power_supply paths, genfs_contexts:37-41).
- Binder: `hal_server_domain(hal_thermal_default, hal_thermal)` already
  grants `binder_call`/`add_service` through `hal_thermal`. The client
  side, `hal_client_domain(system_server, hal_thermal)`, and the dumpstate
  `dump_hal(hal_thermal)` already exist in the platform policy.
- No capabilities, no wakelock, no property access. Run as `user system`
  (the example uses `nobody`; the zone files are world readable on mainline
  but check with `ls -l` first: sysfs `temp` is 0444).
- Expect `avc-triage.py` to find the genfs gap first on the phone;
  that is the only likely denial.

### What Android does with it

- `ThermalManagerService` (system_server) connects to
  `IThermal/default` at boot; without it the thermal APIs return "HAL
  not ready" (`ThermalHalWrapper` falls back to HIDL 2.0 and finds none
  today).
- `PowerManager.getCurrentThermalStatus()` and
  `addThermalStatusListener` expose the worst `throttlingStatus` over the
  SKIN-type temperatures (and, for non-SKIN, only as `getThermalHeadroom`
  inputs). **This is why SKIN matters**: with no SKIN entry the
  framework reports NONE forever and `getThermalHeadroom` returns NaN.
  That is acceptable for read-only phase one, and must be documented as
  such in the image notes.
- Battery saver: `PowerManagerService` reads the thermal status for its
  own policy; BATTERY-type temperatures drive `BatteryService`'s
  over-temperature warnings only through the health HAL, not this HAL.
  So battery saver is not changed by this HAL; it only reacts to the
  status API when a SKIN entry exists.
- `dumpsys thermalservice` lists temperatures and cooling devices
  from the HAL, `cmd thermalservice` can override the status
  (`cmd thermalservice override-status 3`) with no HAL involvement,
  which tests the framework side alone.

### Reuse versus a small service

Options looked at:

1. AOSP `hardware/interfaces/thermal/aidl/default` (258 lines of
   C++): a stub that returns hard-coded fake values (no sysfs at all);
   useful only for the callback and registration skeleton.
2. `hardware/qcom-caf/thermal` (~8300 lines, BSD-3-Clause-Clear): a
   sysfs-backed AIDL HAL. It is built around downstream names (`cpu-1-0`,
   `cpuss-0`, `-usr` zones), a per-SoC sensor table keyed on
   `/sys/devices/soc0/hw_platform`, downstream-only sysfs files
   (`policy`, `trip_point_1_hyst`) and runs as root. Mainline zone names
   differ (`cpu4-thermal`), and no table entry exists for sm6125 here, so
   it needs a patch to a vendor-derived code base. The clean-room
   rule of this project (see the vibrator, GNSS and radio HALs in
   `qcom-open-daemons`) also argues against importing it.
3. `hardware/google/pixel/thermal` is too big and tied to Pixel JSON
   config and its own libs (not considered further).
4. A small service of our own.

**Recommendation: a small Rust service**
`daemons/thermal-hal` in `qcom-open-daemons`, same shape as
`vibrator-hal` (rust_binary, `libbinder_rs`,
`android.hardware.thermal-V3-rust`, `init_rc` and `vintf_fragments` in
the crate, installs `PRODUCT_PACKAGES += thermal-hal-open`). Reasons:
the logic is small (scan zones by name, read trips, map to a table,
compare, notify; est. 600-900 lines with tests); every other mainline
HAL is already this pattern with a host-testable core behind a trait
(fake sysfs tree in a temp dir, like `doha_battery-test.sh`) and a thin
binder layer; the DT trips drive the thresholds, so no tables ship; and
it avoids carrying the CAF code. Copy only the semantics from AOSP's
example (callback registration, error codes). V3 of the AIDL is in this
tree (`-V3-rust`); check that the `thermal-V3-rust` backend is
generated (`Android.bp` in `aidl/` has `rust` enabled) before starting.

### Test plan (for check.sh)

On the phone, read-only:

- `service list | grep IThermal` and `dumpsys android.hardware.thermal.IThermal/default`:
  15 zones, type, value, thresholds as in the tables above.
- `cmd thermalservice` / `dumpsys thermalservice`: HAL connected,
  temperatures listed, `Thermal Status: 0`.
- `getprop`-free: no new properties.
- `logcat -b all | grep -i thermal`: no avc denials; `avc-triage.py`.
- Values match the sysfs `temp` within the poll jitter.
- Under `thermal-load-check.sh` (60 C abort): the HAL's reported value
  tracks; with the 0237 image `p1223o-th` the SEVERE path could be
  exercised with a lowered trip (a runtime `trip_point_0_temp` write,
  done by the test script, not the HAL).
- Host tests: the Rust crate's unit tests with a fake sysfs tree, run by
  `run-host-tests.sh`.

Not tested on other variants: nothing here depends on touch or
fingerprint hardware; the zone list is SoC-level and holds for every
G8 Plus. The battery node depends on the PMI632 driver, also common.

## TSENS hardware critical threshold (desk, 2026-12-23, #232, backlog 637)

Question (#232 c16800): what does mainline program into the TSENS
hardware critical threshold on doha, and who acts at the critical
temperature? Read from `~/android/doha-mainline-kernel` (commit
`d189abba6`) and the downstream 4.14 tree `~/android/doha-kernel`.

Finding: **Linux does not program `TM_Sn_CRITICAL_THRESHOLD` on doha,
mainline or downstream.** The register keeps whatever the boot
firmware left (value unknown, not readable today, see "What protects
the hardware today" above). The DT critical trips are Linux-only.

Evidence:

- Mainline writes the register only in the v0/v0.1 path, which hardcodes
  120 C into `CRIT_THRESH_0` (`tsens.c:1350-1358`, comment 1350-1351).
  doha is `qcom,tsens-v2` (`sm6125.dtsi:1304`), so that path is not
  used. No other `regmap_field_write` of `CRIT_THRESH_*` exists in
  `drivers/thermal/qcom/` (grep `CRIT_THRESH`: only field defs
  `tsens-v2.c:105`, a debug read `tsens.c:568` and the v0 write above).
- Trip programming is upper/lower only: `tsens_set_trips()` enables
  `LOWER` and `UPPER` (`tsens.c:783-784`). `CRITICAL` appears in
  `tsens_set_interrupt_v2()` (`tsens.c:469-471`) but is only called to
  mask it (`tsens.c:674-677`, "unused on Linux"). A `critical` trip in
  a zone is never handed to TSENS: thermal core compares the polled
  temperature with it and calls `hw_protection_shutdown()`.
- The critical IRQ is requested (`sm6125.dtsi:1310-1311`, GIC SPI 190;
  `tsens.c:1370-1373`) and wake-enabled (`tsens.c:1301-1302`), but with
  no threshold from Linux it fires only if firmware set one.
- Downstream `tsens2xxx.c` is the same: it defines the register
  (`tsens2xxx.c:45`), enables the critical interrupt (`:136`), and
  toggles only its mask in `tsens_tm_activate_trip_type()`
  (`:359-370`) and in the critical IRQ thread (`:505-580`, which reads
  the status bit 19, `:55,:565`). `tsens2xxx_set_trip_temp()` writes
  only `UPPER_LOWER_THRESHOLD` (`:410-460`). So the stock kernel also
  relies on the firmware value; our behaviour is not a regression.
- Reset value when nothing sets it: not in any file here (no TSENS
  documentation in either tree). Treat as unknown, not as "disabled".
- Whether the hardware resets the SoC with no Linux: unknown. The
  critical output goes to GIC SPI 190 in the DT, which needs Linux (or
  TZ) to act. Any autonomous reset path would be in TZ/AOSS firmware,
  which we cannot read.

| Zone (tsens sensor) | DT critical trip | Hardware crit value | Who acts |
|---|---|---|---|
| aoss0 (0) | 125 C `sm6125.dtsi:3437` | not written by Linux; firmware value unknown | thermal core shutdown (polled) |
| cdsp (1) | 125 C `:3455` | same | same |
| wlan (2) | 125 C `:3473` | same | same |
| camera (3) | 125 C `:3491` | same | same |
| video (4) | 125 C `:3509` | same | same |
| cpuss0/1/2 (6,7,8) | 110 C `:3545,3581,3617` | same | same |
| cpu4-7 (9-12) | 110 C `:3653,3689,3725,3761` | same | same |
| mdm-core (13) | 125 C `:3779` | same | same |
| display (14) | 125 C `:3797` | same | same |
| gpu (15) | 110 C `:3824` | same | same |
| sensor 5 | no zone | same | nothing in Linux |

Thermal core path: `hw_protection_shutdown` then `orderly_poweroff`
(see above, `kernel/reboot.c:1038-1061`). If Linux hangs, nothing in
Linux acts. The hardware critical threshold, if firmware set one, is
the only backstop.

Proposed (not applied): to make the backstop Linux-controlled, a small
tsens change would write `CRIT_THRESH_n` from the zone's `critical`
trip and unmask `CRITICAL` in `tsens_set_trips()`, with the critical
IRQ handler calling `hw_protection_shutdown()`. This is a driver
change, not a DT change: mainline has no DT property for it. The DT
already carries the numbers (the `critical` trips above) and the IRQ
(`sm6125.dtsi:1310`). Before that, read the register on the phone (kernel
patch 0240, below, backlog 657); if it is a sane value (about 120 C or
above), no change is needed.

### Reading the firmware value: patch 0240 (desk, 2026-12-23, #232, backlog 664)

`0240-thermal-qcom-tsens-show-the-critical-threshold-in-d.patch` is a
**doha debug patch, not for upstream**. It adds a second, read-only table
to the existing tsens debugfs file `sensors` (only `regmap_field_read()`,
no write to any register; no `max_register` and no regmap debugfs needed,
because the driver's own field accessors are used). Checked 2026-12-23:
`git apply --check` on `~/android/doha-mainline-kernel` p1223e2, and
`drivers/thermal/qcom/tsens.o` compiles with no warning (against a
reflink copy of the p1223e2 out dir). Not run on the phone.

Phone step (image with 0240, root, `CONFIG_DEBUG_FS=y` is already set):

```
mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null
cat /sys/kernel/debug/tsens/*/sensors
```

(Use the glob: the directory is named after the tsens platform device.)
Or let the script do both and judge every row (read-only, test unit, adb
root; backlog 680; host selftest 42 checks, not yet run on the phone):

```
mainline/android/tsens-crit-check.sh run <runname>
... | mainline/android/tsens-crit-check.sh parse      # pipe in a saved `cat`
```

It prints one verdict per sensor (`OK` at 120000 mC or more, `LOW`, `ZERO`,
`NEG`, `ERR` for a `read error` row, `HOT` when `crit_status` is 1, `WARN`
when the interrupt is not masked), exits 1 on anything but OK/WARN, and ends
with `driver change needed: yes|no|unknown`.
The second table has one row per sensor:

```
      id crit_mC crit_irq_mask crit_status
```

- `crit_mC`: the `CRIT_THRESH_n` field decoded to milli-Celsius by the
  driver (deciCelsius to mC on v2). 120000 or more: firmware set a sane
  backstop, **no tsens driver change needed**. Much lower (for example
  below the DT critical trips of 110 to 125 C), 0, or a value like
  -273000/negative garbage: firmware set nothing useful, the proposed
  driver change stays on the list.
- `crit_irq_mask`: 1 means the critical interrupt is masked for that
  sensor (Linux masks it, "unused on Linux"), so a 1 is expected.
- `crit_status`: 1 means the sensor is above its critical threshold
  right now; expect 0.

Record the values per sensor in this section (backlog 657 stop
condition).

## Stock thermal-engine rules mapped to mainline (desk, 2026-12-23, #232, backlog 638)

Source: `vendor/etc/thermal-engine-doha.conf` in the vendor blobs
(`~/android/doha-24.0/vendor/motorola/amogus_doha/proprietary/`), all 14 rules
read in full. Table only: no DT change here. Candidates come from PR 675
(patch 0238: msm_therm via ADC_TM5 plus a `skin-thermal` zone, not
merged, not run on the phone; check is backlog item 656) and the thermal
HAL design (PR 670, "Design: read-only AIDL thermal HAL" above; its
implementation is PR 671). All stock rules sample every 1 s, hysteresis
is the stock `*_clr` value.

Reading of `device_perf_floor` (from the algorithm name `ss`, not from
documentation we have): above the set point the engine steps the CPU
maximum down, but never below the floor. So "floor 1804 MHz at 42 C"
means: at 42 C the gold cluster may be capped as low as 1804 MHz. Which
frequency it really sits at between the old maximum and the floor is
the engine's choice, and unknown to us. PR 675 pins the cap to the floor
itself (one cooling state per trip). That is the strictest reading.

| Stock rule | Sensor | Set / clear (C) | Action | Our equivalent | Needed first |
|---|---|---|---|---|---|
| SS-MSM-CLUSTER11 | msm_therm | 42 / 40 | cpu4 (gold) floor 1804800 kHz | `skin-thermal` passive trip 42 C, 2 C hysteresis, cooling map to the gold cpufreq cooling device pinned to the 1804800 state (PR 675) | PR 675 merged after the phone check (656); cpufreq-hw table with 8 entries so that the state index is right; msm_therm reads sane (near battery `temp` at idle) |
| SS-MSM-CLUSTER12 | msm_therm | 44 / 42 | cpu4 floor 1536000 | `skin-thermal` trip 44 C, state of 1536000 (PR 675) | same |
| SS-MSM-CLUSTER13 | msm_therm | 46 / 44 | cpu4 floor 1401600 | `skin-thermal` trip 46 C, state of 1401600 (PR 675) | same |
| SS-MSM-CLUSTER01 | msm_therm | 43 / 41 | cpu0 (silver) floor 1612800 | `skin-thermal` trip 43 C, silver cooling device, state of 1612800 (PR 675) | same |
| SS-MSM-CLUSTER02 | msm_therm | 50 / 48 | cpu0 floor 1420800 | `skin-thermal` trip 50 C, state of 1420800 (PR 675) | same |
| SS-LCD | msm_therm | 48, 49, 50, 51, 52 (clear 46, 48, 49, 50, 51) | `lcd` action, values 20 45 70 90 115 | **No equivalent.** Candidate: thermal HAL severity slots on SKIN (PR 670) so Android's thermal service dims or sheds load itself; or a backlight cooling device (not in our DT, would need a driver binding) | Decision on dimming (Q3). We don't know what the `lcd` values mean (brightness cap steps, 20 to 115, is a guess); the action is run by a Motorola-specific engine plugin we don't have |
| MON-MSM-BATT | msm_therm | 49 / 47 | `battery` action, value 3 (charge limit step) | **No equivalent.** Candidate: charger-side limit through the PMI632 charger driver (a cooling device or `power_supply` `charge_control_*` file), or the HAL severity | Decision (Q4); charger driver on mainline has no thermal cooling device on doha today (to verify) |
| MON-CHG-BATT | chg_therm (PMI632 GPIO2) | 49, 50, 51 (clear 46, 49, 50) | `battery` values 7, 4, 2 | **No equivalent.** PR 675 leaves chg_therm out | chg_therm channel in DT (PMI632 ADC, not PM6125), then same decision as above (Q4) |
| VIRT-MSM-CHG | `mdm-core-usr` trips at 48 (clear 41), source chg_therm | weight 1, math 0 | virtual sensor on charger temperature, no action of its own; consumed by MON-SPKR-GAIN | Nothing | See MON-SPKR-GAIN below |
| MON-SPKR-GAIN | VIRT-MSM-CHG | 48, 49, 50 (clear 44, 48, 49) | `spkr-gain` action, values 1, 2, 3 (speaker gain reduction steps, meaning assumed) | **No equivalent.** Speaker protection belongs to the CS35L41 work (#366), not thermal zones | #366 |
| FRONT_TEMP, BACK_TEMP | virtual: msm_therm 110, chg_therm 85, batt_temp 110, offsets -2 C / -1 C | trip -18 C (always on) | `sys_temp` for the framework | HAL SKIN entry (PR 670 design reports one `skin-proxy` or none) | Q1: whether to compute a weighted skin value like stock does, or report plain `skin-thermal` |
| REPORT-FRONT-TEMP, REPORT-BACK-TEMP | FRONT_TEMP, BACK_TEMP | 45 / 43, every 300 s | `report` to userspace, no throttling | HAL severity slot on SKIN (PR 670/671) | HAL implemented and SKIN mapped to `skin-thermal` (PR 671 after 656) |

What the table shows:

- The CPU rules (5 of the 14) are all on msm_therm and are covered by
  PR 675 in principle. Gaps even after it merges: the stock rule can
  choose a frequency between maximum and floor, ours jumps to the
  floor; our trips are on one zone with step_wise, so below 42 C
  nothing happens, as stock. msm_therm sampling is the ADC_TM5 limit
  interrupt plus 1 s polling, like stock.
- Display dimming and charge limiting have no mainline mechanism at all.
  Both are vendor-engine actions with no kernel counterpart. They
  matter only if the phone gets hot while charging or in sun, and the
  CPU rules and the 90 C trips come first.
- Stock throttles at skin temperatures of 42 to 52 C. Our 90 C CPU trips
  are die temperatures and don't replace that: until PR 675 is in, the
  phone gets hotter on the case than stock allows (only the 110 C
  critical trip protects the hardware, see above).
- msm_therm is one thermistor (PM6125 AMUX/GPIO1). If the 656 phone
  check shows it reads wrong, every row above except the two
  `report` rows is blocked.

### Open owner decisions

1. Skin value for Android: report plain `skin-thermal` (msm_therm) as
   SKIN, or rebuild stock's FRONT/BACK weighted mix (needs chg_therm,
   which is not in the DT)? The design in PR 670 currently has a
   `skin-proxy` or nothing.
2. Floors: is pinning the cap at the stock floor as soon as a trip is
   hit (PR 675) acceptable, or should the 42 to 46 C trips be graded
   (cap between maximum and floor, e.g. via step_wise and several
   cooling states)? Stricter means a slower phone at 42 C skin.
3. Display dimming from 48 C: skip it, leave it to Android's own
   thermal service via HAL severities, or build a backlight cooling
   device? We have no source for the stock `lcd` values (20 to 115).
4. Charge limiting at 49 C and above (msm_therm) and 49 to 51 C
   (chg_therm): skip, HAL severity only, or add a charger cooling
   device? Needs chg_therm in the DT first.
5. Should the thermal HAL severities (SEVERE/CRITICAL/SHUTDOWN) on SKIN
   use stock's 45 C report point, or keep the die-temperature
   thresholds of PR 670 and add SKIN thresholds on top?
6. Is "same as stock" the goal at all for the skin limits? Stock's
   limits come from Motorola's tuning for stock Android with its own
   modem and display load, and the owner may prefer a looser or stricter
   mainline policy.

#### Recommended defaults (desk, 2026-12-23, backlog 669; recommendations, the owner decides)

Each line: recommendation, cost from data in this file, what happens
if the owner says nothing, and what it blocks.

1. **Skin value: report plain `skin-thermal` (msm_therm) as SKIN.**
   Rebuilding stock's FRONT/BACK mix needs chg_therm, which is not in the
   DT (rule table above). Nothing said: HAL keeps `skin-proxy` or no SKIN
   (PR 670). Blocks 671's SKIN mapping; msm_therm must first read sane
   (656).
2. **Floors: pin at the stock floor (PR 675 as written).** It is the
   stock set of limits and keeps patch 0238's one pinned state per trip
   (lower == upper); graded floors would need a cooling range (lower <
   upper) per trip instead of pinned states. The price is real:
   gold at its 1804800 floor has performance 916 of 1024, at 1401600
   only 711 (ENERGY-MODEL.md OPP table), i.e. about 69 % at 46 C skin.
   Nothing said: pinned. Blocks PR 675's merge only if the owner wants
   grading.
3. **Display dimming: skip, leave it to Android's thermal service
   through HAL severities.** The stock `lcd` values (20 to 115) have no
   source and a backlight cooling device needs a driver binding we lack.
   Nothing said: skipped. Blocks nothing.
4. **Charge limiting: HAL severity only for now.** chg_therm is not in
   the DT and the charger driver has no cooling device (rule table, to
   verify); a charger cooling device needs chg_therm in the DT first.
   Nothing said: HAL only. Blocks a later charger cooling item, not 675
   or 671.
5. **HAL severities: keep PR 670's die-temperature thresholds and add
   SKIN thresholds on top, with stock's 45 C only as the lowest
   (LIGHT) slot.** Stock's 45 C point is a `report` rule with no
   throttling, while PR 670 maps SEVERE (apps shed load) to die trips (CPU
   90 C, GPU 85 C); reusing 45 C as SEVERE would make Android shed load at a
   temperature stock merely reports. Nothing said: die thresholds only.
   Blocks 671's SKIN entry together with question 1.
6. **Same as stock is the starting point, not the goal.** Stock's limits
   were tuned for its own modem and display load; mainline has none of
   that data yet (the one load run was tsens only, 60 C abort). Ship
   stock's values via PR 675, then adjust from measured case
   temperatures. Nothing said: stock values. Blocks nothing.

#### Decisions taken by default (2026-12-24)

The owner has not answered the six questions above (#232). Per the
"if the owner says nothing" lines, the recommended defaults are taken as
the working decisions. They are desk decisions about mainline thermal
policy only: none writes to the phone, a PMIC, a persistent partition or
GitHub, and none changes the regular LineageOS build. Q2 is the one with
a user-visible cost (slower phone at 42 C skin), and PR 675 is not
merged yet, so every one is reversible.

| # | Question | Choice | Why | Override |
|---|----------|--------|-----|----------|
| 1 | Skin value for Android | Report plain `skin-thermal` (msm_therm) as SKIN | chg_therm is not in the DT, so stock's FRONT/BACK mix cannot be rebuilt | Say "rebuild the mix" on #232; needs chg_therm in the DT first |
| 2 | Floors | Pin at the stock floor (PR 675 as written) | Stock's own set of limits; keeps patch 0238's one pinned state per trip | Say "graded" on #232; trips then need a cooling range (lower < upper) |
| 3 | Display dimming from 48 C | Skip; Android's thermal service acts on HAL severities | No source for stock `lcd` values, no backlight cooling driver binding | Say "build a backlight cooling device" on #232 |
| 4 | Charge limiting | HAL severity only | chg_therm not in the DT, no charger cooling device | Say "charger cooling device" on #232 (after chg_therm is in the DT) |
| 5 | HAL severities on SKIN | Keep PR 670's die-temperature thresholds; add SKIN thresholds on top, stock's 45 C only as the lowest (LIGHT) slot | Stock's 45 C is a `report` rule, not throttling; as SEVERE it would shed load too early | Say "use 45 C as SEVERE" on #232 |
| 6 | Same as stock the goal? | No: the starting point. Ship stock's values via PR 675, adjust from measured case temperatures | Stock was tuned for its own modem and display load; we have no mainline data yet | Name a looser or stricter policy on #232 |

Caveat for the merge comment of PR 675: these choices fix trip points
(question 2) and the SKIN source (question 1), so the PR still needs a
phone check (items 656, 676) before it counts as validated.

## Still needs the phone (checked against master 2026-12-23, #232, backlog 695)

Re-read every "not run", "not yet" and "not merged" claim above against
master. Only one was stale (the LMh section named the tree "up to 0237";
patch 0240 is in `mainline/patches/` on master, so it now says 0240).
Patch 0238 and the HAL implementation (PR 671) are still not on master:
there is no `0238-*` file in `mainline/patches/`, and `thermal-hal-check.sh`
is the only HAL file under `mainline/` (checked with `ls` and `grep -rli
IThermal mainline`). The rest waits for hardware:

- ~~Patch 0240 table on a booted image~~ **Done 2026-12-23 (item 657, p1223q-chg, #232 c17822):**
  all 16 sensors of `4411000.thermal-sensor` read `crit_mC` 204700 (204.7 C), `irq_mask` 1, status 0:
  OK, so firmware leaves a sane critical backstop and the tsens driver change is **not needed**.
  The script's one ERR is its parser taking the `-----` separator row for a sensor (needs a fix).
- 0238 (msm_therm via ADC_TM5, `skin-thermal`) probe and idle temperatures,
  and the stock rules table's "Needed first" column: item 656.
- sdc2 pinconf and the 0239 pinctrl fix booted on p1223e2: item 670.
- 0240 and 0239 inside the p1223q-chg image next to the 0241 charger work: item 676.
- p1223e2 preflight and deepsleep-check stage A (thermal state during suspend): item 688.
- HAL check (`thermal-hal-check.sh run`) needs the HAL from PR 671, which waits on 656.

## Where the 12 rows and the 2016 MHz idle come from (#232, backlog 983, desk, 2026-12-24)

Records only; nothing built or run. Sources read: the downstream driver
`~/android/doha-kernel/drivers/clk/qcom/clk-cpu-osm.c` (commit f5993081c2af,
node `clock_cpucc` at `arch/arm64/boot/dts/qcom/trinket.dtsi:870`, bases
`0xf521000` and `0xf523000`) and mainline's
`drivers/cpufreq/qcom-cpufreq-hw.c` (our tree `~/android/doha-mainline-kernel`).

**The 12 rows.** `clk-cpu-osm.c:45` defines `OSM_TABLE_REDUCED_SIZE 12`
(`OSM_TABLE_SIZE` is 40). `clk_cpu_osm_driver_trinket_fixup()`
(`:1078-1081`) sets `pwrcl_clk.osm_table_size` and
`perfcl_clk.osm_table_size` to it, so on trinket (our SoC family) the
downstream driver reads only LUT rows 0-11 of each cluster
(`clk_osm_read_lut()`, `:935-975`) and keeps the rows up to the first
repeated frequency (`j`, `:957-960`, `num_entries = j`). So "12" is a cap
on how many rows downstream looks at, not the number of distinct
frequencies. Mainline `qcom_cpufreq_hw_read_lut()` reads up to
`LUT_MAX_ENTRIES` (40) rows, skips a row whose frequency repeats the
previous one (`freq != prev_freq`, `:257`) and ends the table at the first
repeat (`:275`). Both stop at the first repeated frequency, so for a table
whose first repeat lies inside rows 0-11 they build the same list; the 8
operating points per cluster (silver 300000..1804800, gold 300000..2016000,
`ENERGY-MODEL.md`) mean that repeat is at row 8 or earlier. This is
inferred from the two code paths and the 8 states read on the phone
(p1222c); no log dumps the raw LUT rows 8-11, so "rows 8-11 are repeats of
the top frequency" is not read directly. The risk named in `BOOT2.md`
("Riskiest guesses" 1: rows 12-39 holding something that is neither a
repeat nor zero) did not happen: the cluster scales and the energy model
shows 8 states each. Not duplicate-vs-turbo: the driver's turbo test
(`LUT_TURBO_IND`) is not what limits the table here. To read the raw rows,
boot a kernel with `dev_dbg` on in `qcom_cpufreq_hw_read_lut` (the
`index=%d freq=%d, core_count %d` line, `:262`).

**Gold at 2016 MHz.** `BOOT6.md:140-143` saw gold at 2016 MHz for the whole
boot-6 run in the initramfs, which has no governor activity on gold:
idle gold CPUs never ask schedutil for less, so the clock stays at what
boot left. The only Android-time gold readings are in
`~/doha/mainline/logs/p1223o-3/thermal.tsv` (`policy4` `freq` rows;
`p232a` and `p232a-2` have no `scaling_cur_freq`, only cpuidle counters).
In its 18 idle samples (uptime 4-124 s, screen on, no load of ours)
policy4 read 1804800 twelve times, 2016000 four times and 1536000 twice;
it never stayed on one value and never read 300000. That is schedutil
following real Android boot-time load, i.e. a governor effect, not a
stuck vote: a stuck OSM vote would show the same value in every sample.
Whether it reaches 300 MHz on an idle Android screen-off phone is not
recorded; the p232a idle run measured cpuidle only. Check next time a run
samples `policy4/scaling_cur_freq` for a minute with the screen off.
(Answered by p1229, next section.)

## Why the CPUs idle at 614/653 MHz and not 300 MHz (#232, backlog 1012, desk, 2026-12-24)

**Numbers.** p1229-1 (image `p1229-enforcing-adbkey`, Android, screen off,
USB adb), `~/doha/mainline/logs/p1229-1/cpufreq-998.txt`, two reads 60 s
apart of `time_in_state` (10 ms units). policy0 (silver): 300000 = 0 ticks
in both reads; 614400 went 27441 -> 33281 (5840 ticks, 58 of 60 s); every
other row together grew about 0.8 s. policy4 (gold): 300000 = 1 tick in
total (never changing); 652800 went 20790 -> 26172 (53.8 of 60 s), 2016000
grew 1.7 s. So the idle clock is 614.4 MHz (silver) and 652.8 MHz (gold),
the second row of each table, and 300 MHz is only the first row. The log has
no `scaling_min_freq`/`cpuinfo_min_freq`/`related_cpus`.

**300 MHz is a valid operating point.** It is in both rows of `time_in_state`
(so `qcom-cpufreq-hw` accepted LUT row 0), in the DT OPP tables
(`sm6125.dtsi` `opp-300000000`, flagged `opp-suspend`, for both clusters) and
in downstream (`clk-cpu-osm.c` makes a `src == 0` row `OSM_INIT_RATE`
300 MHz and the cpufreq table keeps it). So the table does not lack it, and
there is no row 614/653 that is the lowest valid one.

**What does not set a floor** (read, not measured): nothing under
`mainline/` writes `scaling_min_freq` or any cpufreq node; the product's
power HAL is `android.hardware.power-service.example` (AOSP
`hardware/interfaces/power/aidl/default`), which touches no sysfs; AOSP
`init.rc` only sets `cpu.uclamp.min 1` on the nnapi-hal cpuctl group (and
that write fails, logcat), and `task_profiles.json` has no `UClampMin`
values; the v7.4 tree's `freq_qos_add_request` users that can be built for
arm64 here are `cpufreq_cooling` (a max, not a min) and `dtpm_cpu`; the
`qcom-cpufreq-hw` driver adds no QoS request.

**Ranking.** (1) Governor following real load: schedutil asks for
1.25 x util x max, rounded up to the next table row. Gold at 652.8 needs
only about 15% invariant util on one core to leave 300 MHz; Android with
adb, logd and wakeups can hold that. Schedutil's formula and round-up:
<https://git.zx2c4.com/linux-rng/plain/kernel/sched/cpufreq_schedutil.c>.
Against it: silver sat at 614.4 for 98% of the minute with 0 ticks ever at
300, which looks more like a floor than load. (2) A uclamp.min or
`scaling_min_freq` set by something unlisted (SELinux-denied writes do not
show here): not found in the image sources, but the image's own init files
were not diffed. (3) Not a table, OPP, or HW-LUT problem. Web search
found no report of this on SM6125 (searches for sm6125 614400/652800 and
"schedutil idle above minimum" gave only generic schedutil and uclamp docs:
<https://docs.kernel.org/scheduler/sched-util-clamp.html>).
**Settled by backlog 1034** (next subsection). Read at the time: next phone session, screen off, read:
`scaling_min_freq`, `cpuinfo_min_freq`, `related_cpus`, `cpu.uclamp.min`
of each cpuctl group, `scaling_cur_freq` per second, and a `cpu_frequency`
trace for one minute (does the request come from util?).

**Does it cost power?** Probably some, small. 300 MHz does exist, but
idle-CPU power at 614/653 MHz versus 300 MHz is not measured; a cluster
that is mostly in WFI/cpuidle (see "CPU idle: PSCI OSI") draws little
either way, and the OSM votes a lower corner (voltage) for 300 MHz, so the
saving would be in the active ticks only. Measure with the #365 A/B
script before claiming a number.

### Cause: the energy model marks 300 MHz inefficient and schedutil skips it (#232, backlog 1034, desk, 2026-12-24)

**Verdict.** 300 MHz is never chosen because patch 0217 (the CPU
`dynamic-power-coefficient`, `ENERGY-MODEL.md`) gave the kernel an energy
model, the energy model flags 300 MHz as an *inefficient* state on both
clusters, and since v5.16 schedutil skips inefficient frequencies. It is a
kernel design choice, not a floor, a QoS request or a product setting, and
nothing in `mainline/android` sets it. Confidence: high from code plus two
phone facts; the per-state flag itself has not been read on the phone yet
(check below).

**The code path (v7.4, `~/android/doha-mainline-kernel-p1227k`, p1230k).**
1. `kernel/power/energy_model.c:263-289`: for each state, from the top
   down, `cost = power * 10 / performance`; a state whose cost is >= the
   cost of the next higher one gets `EM_PERF_STATE_INEFFICIENT`.
2. `energy_model.c:488-528` (`em_cpufreq_update_efficiencies`): every
   inefficient state is marked `CPUFREQ_INEFFICIENT_FREQ` in the cpufreq
   table (`cpufreq_table_set_inefficient`, `include/linux/cpufreq.h:1140-1156`,
   which also sets `policy->efficiencies_available`), and the EM domain
   gets `EM_PERF_DOMAIN_SKIP_INEFFICIENCIES` (flag bit 1).
3. `kernel/sched/cpufreq_schedutil.c:230`: `get_next_freq` ends in
   `cpufreq_driver_resolve_freq`, which uses `CPUFREQ_RELATION_LE`
   (`drivers/cpufreq/cpufreq.c:524-525`).
4. `include/linux/cpufreq.h:1074-1112` and `:817-836`: with `_E` and
   efficiencies available, the lowest-at-or-above search walks only the
   efficient rows, so a target of 300000 or less resolves to the next
   efficient row, 614400 (silver) or 652800 (gold). It falls back to
   inefficient rows only when the efficient answer is outside
   `policy->min`/`max` (so `scaling_max_freq=300000` would still give 300).

Upstream: Vincent Donnefort's "inefficient OPPs" series (Arm, 2021, merged
for v5.16), motivated by inefficient little-cluster OPPs on an SD855:
<https://lore.kernel.org/all/20210826103926.6k2dxjramfm4a5yo@vireshk-i7/T/>,
<https://lore.kernel.org/all/YKZEHVcSjhGhwnk0@google.com/T/>.

**Why 300 MHz is the inefficient one.** Performance is proportional to
frequency and power to `V^2 * f`, so the cost is about proportional to
`V^2`: a lower OPP at the same voltage as the next one costs the same,
and the integer `performance` rounds it to slightly more. p1222c read
(ticket comment 12864) cpu0 300 MHz = 10372 uW and cpu4 300 MHz = 29249 uW.
Inverting `power = coeff * mV^2 * MHz / 1e6` gives 588 mV for both
(coeff 100 and 282). If 614.4/652.8 MHz are on the same 588 mV corner:
silver cost(300) = 103720 / 95 = 1091 >= cost(614.4) = 212280 / 195 = 1088;
gold cost(300) = 292490 / 152 = 1924 >= cost(652.8) = 635700 / 331 = 1920.
Both inefficient. At 1017.6 / 1056 MHz the voltage has risen (652 / 672 mV
from the same p1222c powers), so those rows are efficient.

**Phone facts that fit and nothing else explains.**
- p1222c: debugfs `energy_model/cpu0` and `cpu4` read `flags 0x3`, i.e.
  `EM_PERF_DOMAIN_SKIP_INEFFICIENCIES` set, which only happens when at
  least one cpufreq row was marked inefficient (step 2). The
  `ENERGY-MODEL.md` desk table, with guessed voltages rising from 600 mV,
  predicted `0x1`.
- p1230 `cpufreq-trace.txt` / `idle-floor.txt`: in 3528 `cpu_frequency`
  events schedutil asked for every row of both tables (silver 614.4 to
  1804.8, gold 652.8 to 2016) except 300000. Load alone would hit the
  lowest row now and then over a screen-off minute; a skipped row never.
  `time_in_state` 300000 = 0 (silver) and 4 ticks (gold, from before the
  EM was registered at boot or from the `opp-suspend` path, which does not
  go through schedutil).
- `BOOT6.md:140-141`: in the boot-6 initramfs, before 0217 existed (no EM),
  policy0 idled at 300 MHz.

**Candidates ruled out.**
- `nnapi-hal` `cpu.uclamp.min 1.00`: the cgroup file is in **percent**
  (`kernel/sched/core.c:9710-9738`, `UCLAMP_PERCENT_SCALE`), so 1.00 is 1%,
  about 10 of 1024, written by AOSP `init.rc:224`
  (`write /dev/cpuctl/nnapi-hal/cpu.uclamp.min 1`). Not 1024, and it only
  applies while a task of that group runs. Every other group reads 0.00.
- `scaling_min_freq` = `cpuinfo_min_freq` = 300000 (p1230), no
  `freq_qos` min user here (previous section), and the 300 MHz LUT/OPP row
  is valid (previous section).
- RT tasks: `CONFIG_UCLAMP_TASK=y` and nothing in AOSP or `mainline/android`
  writes `sched_util_clamp_min_rt_default`, so RT tasks keep the kernel
  default 1024 and push their cluster to the top row while they run. That
  explains the short bursts at 1804.8/2016 MHz in the trace, not the floor.
- Trace only seeing awake windows: `time_in_state` (which counts all time,
  idle or not) agrees with the trace (614.4 holds 98% of policy0's time).

**Does it cost power, and is there a fix?** By the energy model, no:
at equal voltage a cycle costs the same energy, and 614.4 MHz finishes the
work and returns to idle sooner. What the model leaves out is the clock
while a core sits in WFI: at 300 MHz the OSM runs the cluster from GPLL0
(LUT row 0, source 0) and could gate its own PLL. That saving is small
and unmeasured. There is no runtime knob to turn the skipping off; the
options are a kernel change (stop marking the bottom state inefficient;
the coefficient cannot change it, the cost ratio depends only on voltage) or
accepting it. Recommendation: accept it, no product change. Revisit only
if the #365 A/B power script shows screen-off idle costing measurably more
than on an image without 0217.

**Phone check for the next image** (read-only except the optional
`scaling_max_freq` step, which is restored; USB adb, screen off, root):
```sh
adb root && adb shell mount -t debugfs debugfs /sys/kernel/debug
# 1. which EM states are inefficient, and the OPP voltages behind them
adb shell 'for d in /sys/kernel/debug/energy_model/cpu0 /sys/kernel/debug/energy_model/cpu4; do echo "$d flags $(cat $d/flags)"; for p in $d/ps:*; do echo "$p power $(cat $p/power) cost $(cat $p/cost) ineff $(cat $p/inefficient)"; done; done'
adb shell 'for f in $(find /sys/kernel/debug/opp -name u_volt_target); do echo "$f $(cat $f)"; done'
# 2. uclamp of nnapi-hal (percent) and its members; RT default
adb shell 'cat /dev/cpuctl/nnapi-hal/cpu.uclamp.min; for t in $(cat /dev/cpuctl/nnapi-hal/tasks); do echo "$t $(cat /proc/$t/comm)"; done; cat /proc/sys/kernel/sched_util_clamp_min_rt_default'
# 3. time_in_state and cpuidle deltas over 5 min screen off
adb shell input keyevent 223; sleep 5
adb shell 'P=/sys/devices/system/cpu; s(){ for p in 0 4; do sed "s/^/p$p /" $P/cpufreq/policy$p/stats/time_in_state; done; for c in 0 4; do for i in $P/cpu$c/cpuidle/state*; do echo "c$c $(cat $i/name) $(cat $i/time)"; done; done; }; s > /data/local/tmp/tis0; sleep 300; s > /data/local/tmp/tis1; paste /data/local/tmp/tis0 /data/local/tmp/tis1 | awk "{print \$1, \$2, \$6-\$3}"'
# 4. optional: 300 MHz is reachable when the efficient answer is outside the limit
adb shell 'P=/sys/devices/system/cpu/cpufreq/policy0; echo 300000 > $P/scaling_max_freq; sleep 2; cat $P/scaling_cur_freq; echo 1804800 > $P/scaling_max_freq'
```
Expected: `ps:300000/inefficient` = 1 on cpu0 and cpu4, every other state
0; the OPP voltage of 300 MHz equal to that of 614.4 (silver) and 652.8
(gold); nnapi-hal 1.00 with no or idle members; RT default 1024; in step 3
the 300000 row grows by 0 on policy0 while the cpuidle `time` columns (us)
show most of the 300 s in idle; step 4 reads 300000. A
`ps:300000/inefficient` of 0 on either cluster would refute this section.

### A/B for the 300 MHz skip: which arms exist, and the screen-off protocol (#232, #365, backlog 1042, desk, 2026-12-24)

**Is there a B arm without a rebuild? Only an approximation.** Checked on
p1231k (`drivers/cpufreq/cpufreq.c`, `include/linux/cpufreq.h`,
`kernel/power/energy_model.c`):
- The skip is `policy->efficiencies_available && (relation &
  CPUFREQ_RELATION_E)` (`cpufreq.h:1081`); `efficiencies_available` is set
  only by `cpufreq_table_set_inefficient()` (`:1153`) and read at
  `cpufreq.c:2436`. No sysfs file, module parameter or debugfs file writes
  either. The EM debugfs files (`flags`, `ps:*/inefficient`, ...) are all
  created 0444 (`energy_model.c:101-110`, `flags` via `DEFINE_SHOW_ATTRIBUTE`).
  schedutil has no tunable for it (only `rate_limit_us`).
- Pinning gives a fixed 300 MHz, not "schedutil allowed to pick 300":
  `scaling_max_freq=300000` (the efficient answer, 614.4, is above
  `policy->max`, so resolution falls back to 300), the `powersave` governor
  (`policy->min` with `RELATION_L`, no `_E`) or `userspace` (`RELATION_L`),
  if built into the image (`cat scaling_available_governors`). All three
  hold 300 MHz even while a CPU is busy, so a wakeup burst runs slower and
  longer. That confounds the result: a screen-off wakeup that would have run
  1 ms at 614 MHz runs about 2 ms at 300 MHz. Use it as arm **P** (pin),
  an upper bound on what a 300 MHz floor can save, cheap to run on any
  image.
- A real B arm (schedutil free to pick 300 MHz, work scaling up when the
  load needs it) **needs a kernel patch**. Draft:
  `mainline/patches-draft/0253-cpufreq-add-an-ignore_inefficient-debug-switch-for-A.patch`:
  module parameter `cpufreq.ignore_inefficient` (0644, default 0), read in
  `cpufreq_frequency_table_target()`, so `echo 1 >
  /sys/module/cpufreq/parameters/ignore_inefficient` makes the table search
  treat every row as efficient. The EM, EAS placement and the OPP table stay
  as they are, so only the skip differs. 15 lines, passes `git apply --check`
  on p1231k (2026-12-24). Not compiled (no out dir touched), not run on the
  phone, not in any image. One runtime caveat to check on the phone: schedutil
  caches `cached_raw_freq` and only re-resolves when the raw target changes
  or `need_freq_update` is set, so after the switch write `scaling_max_freq`
  to its own value (sets `need_freq_update`) and wait 10 s before the window.
  Not a fix for the cost of the skip, only a measuring aid: promoting it is
  a product decision after the A/B shows a cost.

Background on the mechanism: Vincent Donnefort's "Inefficient OPPs" series
went through seven versions; `CPUFREQ_RELATION_E` was added in v3, dropped
in v4 (skipped for every dynamic-switching governor) and brought back in v7
as a flag the DVFS governors pass, and the inefficient rows stay in the
table because `cpufreq_cooling` still needs them
(<https://lore.kernel.org/all/YRKfluMP8G41%2FP61@google.com/T/>,
<https://lore.kernel.org/all/20210826103926.6k2dxjramfm4a5yo@vireshk-i7/T/>).
The series' stated motive is that an OPP at the same voltage as the next
higher one costs more energy per cycle, which is the 588 mV case here. I
found no published measurement of its effect on idle power: in cpuidle the
clock matters little, which is why the expected effect is small.

**Protocol (arms: A = skip on, the default; B = `ignore_inefficient=1` on
the 0253 image, or P = pinned at 300 MHz on any image).**
1. Same image and boot for both arms, run in one sitting, order
   A,B,A,B (alternating, so battery state and temperature drift cancel).
   Before each window: `sched_energy_aware` unchanged (1), no
   `scaling_min_freq`/`max` left over from the other arm, wake_lock none of
   ours, Wi-Fi/BT/GNSS state and the radio (airplane mode on; mobile-data rule
   from CLAUDE.md applies to any SIM) identical, screen off with
   `input keyevent 223`, 5 s settle.
2. Window length: 20 min screen off, on battery, with the first 2 min
   discarded (the 5 min of THERMAL "Phone check" step 3 only shows what the
   clock does, it is too short for power: at 20 min `eas-ab-365.sh`'s
   resolution is about +-9 mA, and screen-off idle is well below 50 mA).
   Prefer 60 min if the first pair shows a difference under 5 mA.
3. Repeats: at least 2 windows per arm (4 windows, 80 min); 3 per arm if the
   two A windows differ by more than 5 %. A verdict needs the A-A spread
   smaller than the A-B gap, else report "no measurable difference".
4. Measure, at the window edges and once a minute in between, pulled over
   TCP adb (below): battery `charge_counter` (uAh) and `capacity`, `status`
   and every non-battery `online` (a charger blip voids the window, as in
   `eas-ab-365.sh`); `current_now` averaged over the minute samples (a noisy
   cross-check; the charge counter is the number); per policy
   `stats/time_in_state` and per CPU `cpuidle/state*/time` and `usage`,
   deltas over the window; `/proc/interrupts` total delta (wakeup rate: if B
   changes it, the arms are not equal); the `cpu_frequency` residency from
   `time_in_state` should show 300000 > 0 in B/P and = 0 in A (a B arm that
   shows 0 did not take effect, discard it).
5. Cable-out rules (`.claude/skills/mainline-orchestrator/SKILL.md`,
   "Hardware rules"): current is only meaningful with USB out, so first get
   remote access: start the test AP (`wifi-ap/run-ap.sh start wpa2.conf`),
   connect the phone, read its IP from `dumpsys connectivity`, `adb tcpip
   5555`, `adb connect`, start the sampler over TCP and check that it runs;
   take `echo x > /sys/power/wake_lock` over TCP before the unplug, release
   it after the unplug and check no lock of ours remains before the
   window starts; time the window by the phone's boottime, not the host
   clock; check the logger survives the unplug (it died on 2026-12-21);
   pull the logs before any timer wipe. Ask the owner to move the cable
   only once all that works. Use `mainline/android/eas-ab-365.sh` as the
   frame (it already refuses a charging phone, restores its settings in a
   trap and applies the UNRELIABLE rules); its two windows differ by
   `sched_energy_aware`, so for this test the knob to flip is
   `ignore_inefficient` (or `scaling_max_freq`), and the light 100 ms/s
   load is not wanted: run with no load.
6. Verdict: charge counter uAh/h per arm, mean and spread; the arms'
   difference with the +-2x`CC_ERR` rule of `eas-ab-365.sh`. A cost of the
   skip is only worth a product change if B saves at least about 2 mA of
   screen-off idle (roughly 2-3 % of the sleeping budget); less is "accept"
   as decided in PR 953.
