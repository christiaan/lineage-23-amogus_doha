#!/bin/bash
# #232 deep sleep, cable-in parts (docs/mainline/SLEEP.md, "Deep sleep run
# plan"). Read-only apart from `set`. Never writes rtc0/wakealarm (the
# bring-up timer's) and never suspends the phone: with the cable in the USB
# host keeps it awake (#195), so suspend runs are sleep-check.sh --wifi.
#
#   deepsleep-check.sh snap <tag>      counters, params, IRQ chips, watchdogs
#                                      -> ~/doha/mainline/logs/ds232/<tag>/
#   deepsleep-check.sh set <param=val> ...   write module parameters, e.g.
#                                      cpuidle_psci_domain.system_sleep=1
#   deepsleep-check.sh stageA <tag>    snap + pass/fail lines for stage A
#   deepsleep-check.sh diff <tagA> <tagB>   what moved between two snaps
#   deepsleep-check.sh selftest        stage A verdicts on fixture snaps
# Needs adb root. Parameters are 0644 under /sys/module/<mod>/parameters/;
# a reboot puts every one back (nothing is persistent).
set -u
S=${DOHA_SERIAL:-TESTUNIT01}
A="adb -s $S"
L=$HOME/doha/mainline/logs/ds232
snap() {
	d=$L/$1; mkdir -p "$d"
	$A root > /dev/null; $A wait-for-device
	$A shell '
mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null
echo "== cmdline"; cat /proc/cmdline
echo "== params"; grep -r . /sys/module/pm8916_wdt/parameters /sys/module/irq_qcom_mpm/parameters /sys/module/cpuidle_psci_domain/parameters 2>&1
echo "== watchdogs"; grep -r . /sys/class/watchdog/*/identity 2>&1
echo "== probe"
for d in /sys/bus/platform/drivers/*mpm*/*; do [ -L "$d" ] && [ "${d##*/}" != module ] && echo "bound $d"; done
echo "cpu_pd $(ls -d /sys/kernel/debug/pm_genpd/power-domain-cpu[0-9]* 2>/dev/null | wc -l)"
{ dmesg; logcat -b kernel -d 2>/dev/null; } | grep -E "CPU PM domain|qcom.mpm|mpm.*fail" | sed "s/^/log /"
echo "== inputs"; cat /sys/class/input/input*/name 2>&1
echo "== supplies"; for p in /sys/class/power_supply/*; do echo "$p type=$(cat $p/type) online=$(cat $p/online 2>/dev/null) present=$(cat $p/present 2>/dev/null)"; done
echo "== mpm irq"
n=0; for i in /sys/kernel/irq/*; do [ "$(cat $i/chip_name 2>/dev/null)" = mpm ] && { n=$((n + 1)); echo "desc irq=${i##*/} hwirq=$(cat $i/hwirq) actions=$(cat $i/actions)"; }; done
echo "mpm_descs $n"; grep qcom_mpm /proc/interrupts | sed "s/^ */proc /"
echo "== suspend_stats"; for f in success fail failed_suspend last_failed_dev; do echo "$f $(cat /sys/power/suspend_stats/$f)"; done
echo "== wakeup_sources"; for w in /sys/class/wakeup/wakeup*; do echo "$(cat $w/name) active=$(cat $w/active_count) wakeup=$(cat $w/wakeup_count) total_ms=$(cat $w/total_time_ms)"; done
echo "== qcom_stats"; grep -r . /sys/kernel/debug/qcom_stats 2>&1
echo "== cpuidle"; for c in /sys/devices/system/cpu/cpu*/cpuidle/state*; do echo "$c $(cat $c/name) usage=$(cat $c/usage) rejected=$(cat $c/rejected 2>/dev/null) time=$(cat $c/time)"; done
echo "== genpd"; cat /sys/kernel/debug/pm_genpd/pm_genpd_summary 2>&1 | head -60
echo "== genpd states"; grep -r . /sys/kernel/debug/pm_genpd/*/idle_states 2>&1 | head -40
echo "== battery"; for p in /sys/class/power_supply/*; do [ "$(cat $p/type)" = Battery ] && echo "$p capacity=$(cat $p/capacity) charge_counter=$(cat $p/charge_counter 2>&1) voltage_now=$(cat $p/voltage_now)"; done
echo "== dmesg mpm"; dmesg | grep -E "mpm: sleep|pm8916|psci|power-domain-system" | tail -20
' > "$d/snap.txt" 2>&1
	echo "snap -> $d/snap.txt"
}
# verdict <snap.txt>: stage A pass/fail lines; exit 1 on any FAIL.
verdict() {
	f=$1; bad=0
	sect() { awk -v s="== $1" '$0 == s { g = 1; next } /^== / { g = 0 } g' "$f"; }
	chk() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; bad=1; fi; }
	# First: did the MPM probe? 0179 (SPMI/TLMM interrupts) and 0182
	# (system_pd parented to the MPM domain) have no switch, see SLEEP.md.
	# The device under the rpm node is remoteproc:interrupt-controller (no
	# dot). /proc/interrupts never lists an " mpm" chip: the one irq taken
	# straight from the MPM domain is the SPMI periph_irq (pin 86), chained
	# and so hidden there, and TLMM GPIO irqs show their outermost chip,
	# TLMM's (MPM = wakeup parent only). /sys/kernel/irq/N/chip_name shows it.
	chk "mpm driver bound" "sect probe | grep -q '^bound .*/drivers/[^/]*mpm[^/]*/[^/]'"
	chk "mpm GIC irq requested (qcom_mpm in /proc/interrupts)" "sect 'mpm irq' | grep -q '^proc .*qcom_mpm'"
	chk "SPMI periph_irq on the mpm chip (sysfs desc hwirq=86)" "sect 'mpm irq' | grep -q '^desc .* hwirq=86 '"
	# A -517 defer comes first and is fine: the last line counts. The early
	# lines can be gone from dmesg (snap reads the kernel logcat too); with
	# no line at all, 8 cpu genpds in debugfs prove the topology.
	cpm=$(sect probe | grep 'CPU PM domain' | tail -1)
	cpd=$(sect probe | awk '/^cpu_pd /{print $2}')
	chk "CPU PM domains up (last log line 'Initialized', or 8 cpu genpds)" "case \"\$cpm\" in *Initialized*) true ;; '') [ \"\${cpd:-0}\" -ge 8 ] ;; *) false ;; esac"
	chk "power key input (PMIC via SPMI)" "sect inputs | grep -qi 'pwrkey'"
	chk "charger supply present (cable in: online=1)" "sect supplies | grep -v Battery | grep -q 'online=1'"
	chk "watchdog0 is the APSS one" "sect watchdogs | grep -q 'watchdog0/identity:.*[Qq]com\\|watchdog0/identity:.*APSS\\|watchdog0/identity:.*msm'"
	chk "cpuidle state1 exists" "grep -q 'cpu0/cpuidle/state1' $f"
	chk "qcom_stats readable" "grep -q 'qcom_stats/' $f"
	echo "(display, touch, power key, RTC wakealarm, plug: by hand; suspend cycle needs the owner, plan row A)"
	return $bad
}
# fixture: fx <file> [variant]; variants break one marker each
fx() {
	{ echo "== watchdogs"; echo "/sys/class/watchdog/watchdog0/identity:qcom_wdt"
	  echo "== probe"; [ "${2:-}" = unbound ] || echo "bound /sys/bus/platform/drivers/qcom_mpm/remoteproc:interrupt-controller"
	  echo "cpu_pd ${3:-8}"
	  case ${2:-} in
	  nolog) ;;
	  fail) echo "log [0.14] CPUidle PSCI: failed to create CPU PM domains ret=-22" ;;
	  *) echo "log 02-19 21:14:59.982 0 0 E CPUidle PSCI: failed to create CPU PM domains ret=-517"
	     echo "log 02-19 21:15:01.373 0 0 I CPUidle PSCI: Initialized CPU PM domain topology using OSI mode" ;;
	  esac
	  echo "== inputs"; echo pm8941_pwrkey
	  echo "== supplies"; echo "/sys/class/power_supply/pmi632-charger type=USB online=1 present="
	  echo "== mpm irq"; [ "${2:-}" = unrouted ] || echo "desc irq=12 hwirq=86 actions="
	  echo "mpm_descs 1"; echo "proc 10:  5  0  0  0  0  0  0  0  GICv3 229 Edge      qcom_mpm"
	  echo "== qcom_stats"; echo "/sys/kernel/debug/qcom_stats/vlow:0"
	  echo "== cpuidle"; echo "/sys/devices/system/cpu/cpu0/cpuidle/state1 cpu-sleep-0-0 usage=1"
	} > "$1"
}
selftest() {
	t=$(mktemp -d); np=0 nf=0
	ex() { # name, variant, cpu_pd, want FAIL count, want FAIL text ('' = none)
		fx "$t/s" "$2" "$3"; out=$(verdict "$t/s"); n=$(echo "$out" | grep -c '^FAIL')
		if [ "$n" = "$4" ] && { [ -z "$5" ] || echo "$out" | grep -q "^FAIL $5"; }; then echo "PASS $1"; np=$((np + 1))
		else echo "FAIL $1 (got $n FAIL lines)"; echo "$out" | grep '^FAIL' | sed 's/^/    /'; nf=$((nf + 1)); fi
	}
	ex "p1223e2-1 shape: -517 defer then Initialized, mpm desc, qcom_mpm" "" 8 0 ""
	ex "no CPU PM lines left in the logs, 8 cpu genpds" nolog 8 0 ""
	ex "no CPU PM lines and no cpu genpds" nolog 0 1 "CPU PM"
	ex "CPU PM domains failed for good" fail 8 1 "CPU PM"
	ex "MPM not bound" unbound 8 1 "mpm driver bound"
	ex "SPMI irq not on the mpm chip" unrouted 8 1 "SPMI"
	rm -rf "$t"; echo "selftest: $np passed, $nf failed"; [ $nf = 0 ]
}
case "${1:-}" in
snap) [ $# -eq 2 ] || { sed -n 2,17p "$0"; exit 2; }; snap "$2" ;;
set)
	shift; $A root > /dev/null; $A wait-for-device
	for kv in "$@"; do
		p=${kv%%=*}; v=${kv#*=}; m=${p%%.*}; n=${p#*.}
		$A shell "echo $v > /sys/module/$m/parameters/$n && echo $p=\$(cat /sys/module/$m/parameters/$n)"
	done ;;
stageA) [ $# -eq 2 ] || { sed -n 2,17p "$0"; exit 2; }; snap "$2"; verdict "$L/$2/snap.txt" ;;
selftest) selftest ;;
diff)
	[ $# -eq 3 ] || { sed -n 2,17p "$0"; exit 2; }
	diff <(grep -E 'usage=|total_ms=|qcom_stats|^success|^capacity|charge_counter' "$L/$2/snap.txt") <(grep -E 'usage=|total_ms=|qcom_stats|^success|^capacity|charge_counter' "$L/$3/snap.txt") ;;
*) sed -n 2,17p "$0"; exit 2 ;;
esac
