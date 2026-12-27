# CPU energy model (EAS) on mainline

Ticket #365 (part of #87). Desk research:
`~/doha/mainline/m5-orchestration/research/energy-model-365.md`.
Patch 0217 (`arm64: dts: qcom: sm6125: Add dynamic-power-coefficient for CPUs`).
Built and checked on the phone in combined image p1222c (ticket comment 12864).

## What the patch does

`qcom-cpufreq-hw` registers an energy model (EM) per policy, but without
`dynamic-power-coefficient` it gives up silently (dev_dbg only), so there
are no perf domains and EAS stays off. The patch adds 100 to cpu0-3
(Kryo 260 silver) and 282 to cpu4-7 (gold). **The values are borrowed
from mainline `sm6115.dtsi`** (same Kryo 260 4+4 layout and the same
`capacity-dmips-mhz` 1024/1638), not measured on SM6125. Per-OPP power
comes from the OSM LUT voltages the driver applies before the EM is
registered. The downstream `trinket.dtsi` costs suggest gold may be
costlier than 282; if a measurement says so, only the gold value moves
and silver stays at 100 as the reference. Nothing here depends on the
hardware variant (panel, SIM, fingerprint).

## Phone checks (after the build)

1. Before/after: `mount -t debugfs debugfs /sys/kernel/debug`, then
   `ls /sys/kernel/debug/energy_model`. Without the patch it is absent or
   empty; with it `cpu0/` and `cpu4/` exist, each with `cpus` (0-3, 4-7),
   `flags` and `ps:<freq>/{frequency,power,cost,inefficient}` for 8 OPPs.
2. Power rises with frequency in each domain, and the ranges of silver's
   top OPPs and gold's lowest OPPs overlap in capacity terms.
3. If no EM appears, boot with `dyndbg="file drivers/opp/of.c +p"`: the
   "Couldn't register Energy Model" message names the cause (e.g. a
   0 mV OSM voltage makes `dev_pm_opp_calc_power` fail).
4. EAS preconditions: all policies on `schedutil` (an `interactive` vendor
   init would disable EAS), `CONFIG_ENERGY_MODEL=y` (recheck in the new
   .config), no SMT. With `sched_verbose`/`sched_debug` on the cmdline,
   "Checking EAS" lines appear only when EAS is refused. Toggling
   `echo 0 > /proc/sys/kernel/sched_energy_aware` then `1` rebuilds the
   domains and logs `sched_energy_present`.
5. Functional: a light periodic load (`stress-ng --cpu 1 --cpu-load 15`)
   should sit on cpu0-3 (`/proc/<pid>/stat` field 39) with EAS, and
   spread to idle gold cores without.
6. Battery (later, needs the #302 fuel gauge): A/B on one build with the
   `sched_energy_aware` toggle, screen-on idle, video, scrolling; mean
   `current_now` over >= 10 min. "Not worth it" is a valid result if the
   delta is within noise.

## Expected energy model for 0217 (desk calculation, 2026-12-22)

Source: mainline tree `~/android/doha-mainline-kernel` at `qg-risk-302`
(`drivers/opp/of.c`, `kernel/power/energy_model.c`,
`kernel/sched/topology.c`). Not checked on a phone.

### Formulas (from the code)
- `dev_pm_opp_calc_power()` (of.c:1478): `power[uW] = coeff * mV^2 *
  MHz / 1e6` (integer, `mV = opp voltage / 1000`, `MHz = Hz / 1e6`,
  coeff = `dynamic-power-coefficient`). Fails with -EINVAL if mV is 0.
  The driver callback ceils each frequency to an OPP, so the table has
  exactly the DT's 8 OPPs per domain.
- `performance` (`em_init_performance`): `arch_scale_cpu_capacity(cpu0)
  * f / fmax`. Final capacities: gold 1024, silver
  `1024 * 1024 * 1804.8 / (1638 * 2016) = 573`. **At the moment the EM is
  registered the capacities may not be normalised yet** (the comment in
  the code says the EM is updated later), so right after boot `performance`
  can briefly use 1024 for silver. Read the files after boot has settled.
- `cost = power * 10 / performance` (integer division). A state is flagged
  `inefficient` (`flags` of the ps, bit 0) when its cost is >= the cost of
  the next higher state; with the numbers below none is.
- Domain `flags` file: `0x1` (EM_PERF_DOMAIN_MICROWATTS). `0x3` would mean
  inefficient states are being skipped, which needs at least one
  inefficient state.
- debugfs layout: `energy_model/cpu0/{cpus,flags}` and
  `energy_model/cpu0/ps:<kHz>/{frequency,power,cost,performance,inefficient}`
  (`performance` exists too; the earlier list in this doc omitted it).
  Directory names use kHz: `ps:300000`, `ps:1804800`, and so on.

### OPP voltages: unknown at desk
The DT tables have no `opp-microvolt`. `qcom-cpufreq-hw` takes the
voltage from the OSM LUT in hardware. The downstream driver does the
same (`drivers/clk/qcom/clk-cpu-osm.c`: `VOLT_REG` 0x114,
`open_loop_volt` in mV read from the OSM registers at probe), and
downstream `trinket.dtsi` / `trinket-regulator.dtsi` hold **no voltage
table** to cite. So the voltages below are **an assumption, not a
source**: a typical Kryo 260 corner ladder from 0.60 V (lowest OPP) to
0.95 V (silver top) and 1.025 V (gold top). The real ones are
firmware-fused and may be off by +-50 mV, which moves `power` by up to
about +-15 %. The phone check gives the truth:
`cat .../ps:*/power` and invert the formula, `mV = sqrt(power * 1e6 /
(coeff * MHz))`.

### Expected cpu0 (silver, coeff 100, capacity 573), assumed voltages
| freq kHz | mV (assumed) | power uW | performance | cost |
|---|---|---|---|---|
| 300000 | 600 | 10800 | 95 | 1136 |
| 614400 | 650 | 25941 | 195 | 1330 |
| 864000 | 700 | 42336 | 274 | 1545 |
| 1017600 | 750 | 57206 | 323 | 1771 |
| 1305600 | 800 | 83520 | 414 | 2017 |
| 1420800 | 850 | 102595 | 451 | 2274 |
| 1612800 | 900 | 130572 | 512 | 2550 |
| 1804800 | 950 | 162811 | 573 | 2841 |

### Expected cpu4 (gold, coeff 282, capacity 1024), assumed voltages
| freq kHz | mV (assumed) | power uW | performance | cost |
|---|---|---|---|---|
| 300000 | 600 | 30456 | 152 | 2003 |
| 652800 | 650 | 77682 | 331 | 2346 |
| 902400 | 700 | 124638 | 458 | 2721 |
| 1056000 | 750 | 167508 | 536 | 3125 |
| 1401600 | 825 | 268902 | 711 | 3782 |
| 1536000 | 875 | 331632 | 780 | 4251 |
| 1804800 | 950 | 459127 | 916 | 5012 |
| 2016000 | 1025 | 597292 | 1024 | 5832 |

Fixed by the formula whatever the voltages: `frequency` values, the
`performance` column (silver 95..573, gold 152..1024, given the 1024/1638
capacities), and `power` scaling linearly with the coefficient (gold is
2.82x silver at equal V and f). Voltage-dependent: `power` and `cost`.

### Pass/fail rules for the phone check
PASS needs all of:
1. `energy_model/cpu0` and `cpu4` exist (nothing else needed: `cpu1-3`,
   `cpu5-7` are covered by `cpus` = `0-3` / `4-7`); `flags` = `0x1`.
2. Exactly 8 `ps:*` directories per domain, with the frequencies in the
   tables above (silver 300000..1804800, gold 300000..2016000).
3. `power` strictly increasing with frequency in both domains, and `cost`
   strictly increasing too (so every `inefficient` file reads 0). A
   state with `inefficient` = 1 means a voltage that does not rise with
   frequency: record it, it is a firmware-LUT finding rather than a
   build bug, but it deserves a ticket note.
4. `performance` matches the table (silver top 573, gold top 1024) once
   boot has settled. Silver top reading 1024 means capacity
   normalisation had not run when the EM was built: record it, check that
   `/sys/devices/system/cpu/cpu0/cpu_capacity` reads 573 and cpu4 1024.
5. Order of magnitude: each `power` within about +-40 % of the tables
   (that covers any realistic voltage ladder). Gold top / silver top
   power ratio between about 2.5 and 4.5 (3.7 here). Outside this, the
   voltage read is suspect (e.g. a stale or zero LUT entry): back-compute mV.
6. Gold's lowest OPP cost (about 2000) is below silver's top cost (about
   2840): that overlap is what lets EAS use gold at low frequency for work
   silver cannot carry.
FAIL: a missing domain (rerun with the `dyndbg` line from check 3 above and
read the "Couldn't register Energy Model" reason), fewer than 8 states,
non-monotonic power, or a `power` of 0.

### EAS log text (topology.c)
Success is silent by default: `sched_energy_set()` prints
`sched_energy_set: starting EAS` only with `sched_debug` on the cmdline
(also `sched_energy_set: stopping EAS`). Authoritative check without the
cmdline: `cat /proc/sys/kernel/sched_energy_aware` is `1` **and** the
perf domains exist; with `sched_debug`, `echo 0 > ...; echo 1 > ...`
logs `starting EAS`. There is no "EAS: enabled" string in this kernel.
Refusals (with `sched_debug`, all prefixed `rd 0-7: Checking EAS`):
`CPUs do not have asymmetric capacities`, `SMT is not supported`,
`frequency-invariant load tracking not yet supported`,
`cpufreq is not ready` (a policy not on schedutil), plus the EM absent
case. Grep: `dmesg | grep -E 'Checking EAS|sched_energy_set|EM:'`.

#### The frequency-invariance check (#232, backlog 691)

`kernel/sched/topology.c:260-265` refuses EAS when `arch_scale_freq_invariant()`
is false. On arm64 that is `topology_scale_freq_invariant`
(`arch/arm64/include/asm/topology.h:26`), which is true if either of two
things holds (`drivers/base/arch_topology.c:47-51`):

1. `cpufreq_supports_freq_invariance()`: a static key
   (`drivers/cpufreq/cpufreq.c:66-69`) that `cpufreq_register_driver()`
   turns on for any driver that is not `setpolicy`
   (`cpufreq.c:3036-3041`). Ours (qcom-cpufreq-hw) sets `.target_index` and
   `.fast_switch` (`drivers/cpufreq/qcom-cpufreq-hw.c:612-625`, no `setpolicy`),
   so the key is on as soon as the driver registers. The scale itself is then
   fed by the core: `arch_set_freq_scale()` at `cpufreq.c:396` (target_index
   path) and `cpufreq.c:2261` (fast_switch path, the schedutil one), which
   calls `topology_set_freq_scale()` (`arch_topology.c:141-160`) with
   `policy->cur` over `arch_scale_freq_ref()`. The driver needs no FIE code
   of its own.
2. Counters (AMU): `supports_scale_freq_counters()` is true only after
   `topology_set_scale_freq_source()` from `arch/arm64/kernel/topology.c:273`
   or `:341`, and only if `freq_counters_valid()` (`:63-70`) finds
   `cpu_has_amu_feat()` (`arch/arm64/kernel/cpufeature.c:1925`) on every CPU
   of the policy. `CONFIG_ARM64_AMU_EXTN=y` in our out dir
   (`~/android/doha-mainline-kernel-out-p1223o-th/.config`), but the AMU is an
   ARMv8.4 feature and the SM6125 cores are `qcom,kryo260`
   (`sm6125.dtsi:51-187`); we have not seen it reported by the phone.
   If it were present, `topology_set_freq_scale()` would return early
   (`arch_topology.c:155`) and the tick would feed the scale instead.

Verdict: **satisfied by path 1 on our image**, from source, as soon as
cpufreq-hw registers (config: `CONFIG_ARM_QCOM_CPUFREQ_HW=y`,
`CONFIG_GENERIC_ARCH_TOPOLOGY=y`, `CONFIG_ENERGY_MODEL=y`, same `.config`).
The refusal `frequency-invariant load tracking not yet supported` should
therefore never appear unless cpufreq-hw failed to probe, in which case
`cpufreq is not ready` and an empty `scaling_available_frequencies` come
with it. AMU use itself is "decided only by the phone": read the `Features` line of
`/proc/cpuinfo` for `amu` (absent means path 1 alone). Which refusal applies, if any: boot with
`sched_debug` and run `dmesg | grep -E 'freq.*invarian|Checking EAS'`; no
line from `Checking EAS` plus `cat /proc/sys/kernel/sched_energy_aware` of 1
means EAS is on. Not seen on the phone with `sched_debug` yet.

## Battery A/B: does EAS save charge? (`eas-ab-365.sh`)
`mainline/android/eas-ab-365.sh <runname> [minutes]` (default 20 per
window; `selftest` runs against a fake adb). Unplug the test unit first:
the script refuses unless every non-battery power_supply has `online=0`
and the battery is `Discharging`. It needs adb root (sysctl write), runs
the same light load (about 100 ms busy per second, `taskset` to the
cpufreq policy with the lowest max frequency = the little cluster) for one
window with `sched_energy_aware=1` and one with `0` (`ORDER=off,on` swaps
them), polls the charger state every minute, and saves charge_counter,
capacity, status and `time_in_state` per policy at the window edges in
`~/doha/mainline/logs/<runname>/`. The original sysctl value is restored
and the load killed in a trap on every exit (also SIGTERM/Ctrl-C).
Verdict, one line: `EAS saves X uAh/h`, `EAS COSTS X uAh/h`, NO MEASURABLE
DIFFERENCE (within +-2x`CC_ERR` mAh, default 1.5 each reading), or
UNRELIABLE with the same rules as `sleep-check.sh btcompare`: windows
differing by over 5 %, a charger blip (counter or capacity rose, or the
poll saw a charger), a gauge reset or counter/capacity disagreement over
5 steps. 20-minute windows resolve roughly +-9 mA; for a smaller effect
use `eas-ab-365.sh <run> 60` or longer. Not run on a phone yet.

A second A/B on the same frame, screen off and no load, for the 300 MHz
skip that this energy model causes (arm A default, arm B
`cpufreq.ignore_inefficient=1` from draft patch 0253, or arm P pinned at
300 MHz): protocol in `THERMAL.md`, "A/B for the 300 MHz skip" (#232,
#365, backlog 1042).
