#!/bin/bash
# Charging check for the mainline Android image (doha_android#302, backlog
# 234). Written at the desk, NOT yet run on the phone. Read-only: it only
# reads /sys/class/power_supply/* over adb and never writes sysfs (no
# charge_control, no limits). Drives only the test unit (doha_guard).
#
# Why: on the p1222e image the status read "Not charging" at 94 % on the
# cable. Charging is off unless `charge_control` is switched on
# (qcom_pmi632_charger allow_control on: cmdline, or the Kconfig default of patch 0254) and the float limit is 4.2 V, so
# above ~85 % nothing charges (docs/mainline/PMI632-CHARGER.md). This logs
# what the nodes say, so the next re-plug test shows which case it is.
#
# Usage: charge-check.sh run <runname> [duration_s] [interval_s]
#        charge-check.sh recompute <rundir>  (SIGN line again from charge.tsv, offline)
#        charge-check.sh selftest        (fake adb, no phone)
# Env: CHG_DURATION (s, default 120), CHG_INTERVAL (s, default 10),
#      CHG_LIMIT_UV (default 4200000: the float limit, below it the phone
#      must charge). Logs: ~/doha/mainline/logs/<runname>/charge.tsv.
#
# Nodes are found by glob and sorted by their `type` file, not by name
# (pmi632-battery has type Battery, pmi632-charger type USB; the p1222e
# image has no node called battery/). Per sample it logs: status,
# charge_control (and charge_behaviour / charge_control_*_threshold /
# charge_control_limit where they exist), online, voltage_now, current_now,
# capacity, health. Values that do not exist print as "-".
#
# Procedure (the re-plug is yours, the script only asks): start it with the
# cable in, unplug and re-plug when it prints the instruction. Over USB adb
# drops while the cable is out: those samples are logged as "adb gone" and the
# run goes on once adb is back.
#
# After the verdict a REASON line says which case applies (control off / refused
# above 4.3 V / float limit 4.2 V, from allow_control (sysfs parameter, else /proc/cmdline), charge_control
# and the voltage); an instruction block for the re-plug test at ~85 % is printed.
#
# Verdict "Not charging below 4.2 V after re-plug", from the LAST sample in
# which adb answered:
#   SKIP  USB not online (or no charger node: online unknown)
#   FAIL  USB online, status "Not charging" or "Discharging", voltage below
#         CHG_LIMIT_UV
#   FAIL  status Charging, charge_control "on", voltage above 4.3 V and
#         current_now above +50 mA on each of the last 3 samples (2 if only
#         2 were read; with 1 the last sample alone decides and the line says
#         so): charge does not stop above the limit
#   INCONCLUSIVE  the same, but current_now unreadable ('-') on a sample
#         the rule needs and no sample shows a lower current
#   PASS  status Charging/Full, or voltage at/above the limit
#   INCONCLUSIVE  not Charging/Full, charge_control not "on" and the voltage above
#         4.3 V: the driver refuses "on" there, so nothing was learned (a
#         PASS at 93 % on 2026-12-22 came from this case; #302, backlog 322).
#         Discharge below 4.25 V and rerun. Without allow_control on (sysfs
#         parameter, or cmdline on images without patch 0254) charge_control cannot be switched on at all.
# No battery node, or no readable voltage/status = FAIL (can't judge).
# Exit 0 for PASS/SKIP/INCONCLUSIVE, 1 for FAIL, 2 for usage/guard errors.
set -u
. "$(dirname "$0")/lib/doha-test.sh"

CHG_KEYS='type present online status health capacity voltage_now current_now charge_control charge_behaviour charge_control_start_threshold charge_control_end_threshold charge_control_limit regs'
# On the phone: one block per node, "== name" then key=value lines.
# shellcheck disable=SC2016 # runs on the phone: no host expansion wanted
CHG_REMOTE='for d in /sys/class/power_supply/*; do [ -d "$d" ] || continue; echo "== ${d##*/}"; for k in '$CHG_KEYS'; do [ -r "$d/$k" ] && echo "$k=$(cat "$d/$k" 2>/dev/null)"; done; done; echo "== cmdline"; echo "line=$(cat /proc/cmdline 2>/dev/null)"; echo "== param"; for k in allow_control charge_on_boot; do [ -r /sys/module/qcom_pmi632_charger/parameters/$k ] && echo "$k=$(cat /sys/module/qcom_pmi632_charger/parameters/$k 2>/dev/null)"; done; echo "== screen"; echo "wake=$(dumpsys power 2>/dev/null | sed -n "s/^ *mWakefulness=//p" | head -1)"'

# chg_parse: raw sample on stdin; sets arrays B (battery) and C (charger)
# and CHG_BN / CHG_CN (node names). Battery = type Battery, charger = first
# node of type USB*/Mains whose type is not Battery.
chg_parse() {
	local line name='' k v
	CHG_BN='' CHG_CN='' CHG_ALLOW=0
	declare -gA B C
	B=() C=()
	declare -A N
	while IFS= read -r line; do
		case $line in
		'== '*) name=${line#== } ;;
		*=*) [ -n "$name" ] && N[$name.${line%%=*}]=${line#*=} ;;
		esac
	done
	local key
	for key in "${!N[@]}"; do
		[ "${key##*.}" = type ] || continue
		name=${key%.type}
		case ${N[$key]} in
		Battery) [ -z "$CHG_BN" ] && CHG_BN=$name ;;
		USB*|Mains|AC) { [ -z "$CHG_CN" ] || [[ $name < $CHG_CN ]]; } && CHG_CN=$name ;;
		esac
	done
	CHG_SCREEN=${N[screen.wake]:--}; CHG_SCREEN=${CHG_SCREEN%%[[:space:]]*}
	# allow_control: the module parameter in sysfs is the truth when readable
	# (kernel patch 0254, CHARGER_QCOM_PMI632_CONTROL_DEFAULT, defaults it to 1
	# with nothing on the cmdline); else fall back to the cmdline.
	CHG_COB=${N[param.charge_on_boot]:--}
	case ${N[param.allow_control]-} in
	[1yY]*) CHG_ALLOW=1 ;;
	[0nN]*) ;;
	*) case " ${N[cmdline.line]-} " in *' qcom_pmi632_charger.allow_control='[1yY]' '*) CHG_ALLOW=1 ;; esac ;;
	esac
	for k in $CHG_KEYS; do
		[ -n "$CHG_BN" ] && { v=${N[$CHG_BN.$k]-}; [ -n "$v" ] && B[$k]=$v; }
		[ -n "$CHG_CN" ] && { v=${N[$CHG_CN.$k]-}; [ -n "$v" ] && C[$k]=$v; }
	done
	return 0
}
g() { local -n a=$1; echo "${a[$2]:--}"; }

# chg_verdict: from B/C, prints "PASS|FAIL|SKIP|INCONCLUSIVE detail".
chg_verdict() {
	local lim=${CHG_LIMIT_UV:-4200000} st v on
	if [ -z "$CHG_BN" ]; then echo "FAIL no battery node (type Battery) under /sys/class/power_supply"; return; fi
	if [ -z "$CHG_CN" ]; then echo "SKIP no USB charger node: online state unknown"; return; fi
	on=$(g C online); st=$(g B status); v=$(g B voltage_now)
	if [ "$on" != 1 ]; then echo "SKIP USB not online (online=$on)"; return; fi
	case $v in ''|-|*[!0-9]*) echo "FAIL voltage_now unreadable ('$v')"; return ;; esac
	case $st in
	Charging|Full)
		local cc i; cc=$(g C charge_control); [ "$cc" = - ] && cc=$(g B charge_control); i=$(g B current_now)
		# Rows to judge: the last 3 samples (2 if only 2 were read), each "status cc uV uA".
		# One sample alone (CHG_HIST empty or 1 row) falls back to the last sample, and says so.
		local -a rows=("${CHG_HIST[@]}"); [ "${#rows[@]}" -le 3 ] || rows=("${rows[@]: -3}"); local r rs rc rv ri bad=0 unk=0 q=0 note=''
		[ "${#CHG_HIST[@]}" -ge 1 ] || rows=("${st// /_} $cc $v $i")
		for r in "${rows[@]}"; do
			read -r rs rc rv ri <<< "$r"
			if [ "$rs" = Charging ] && [ "$rc" = on ] && [[ $rv =~ ^[0-9]+$ ]] && [ "$rv" -gt 4300000 ]; then
				if [[ $ri =~ ^-?[0-9]+$ ]]; then
					if [ "$ri" -gt 50000 ]; then q=$((q + 1)); else bad=1; fi
				else unk=1; fi
			else bad=1; fi
		done
		[ "${#rows[@]}" -ge 2 ] || note=" (only one sample: the repeat check needs 2 rows, last sample alone)"
		if [ "$bad" = 1 ]; then echo "PASS status $st at $v uV"
		elif [ "$unk" = 1 ]; then
			echo "INCONCLUSIVE status Charging with charge_control on at $v uV (> 4300000 uV) but current_now unreadable ('$i'): cannot tell whether charging stopped; rerun with a readable current_now"
		else echo "FAIL charge does not stop: status Charging with charge_control on above 4300000 uV and current_now above 50000 uA on the last ${#rows[@]} sample(s) (last: $v uV, $i uA)$note"; fi ;;
	"Not charging"|Discharging)
		local cc; cc=$(g C charge_control); [ "$cc" = - ] && cc=$(g B charge_control)
		if [ "${cc%% *}" != on ] && [ "$v" -gt 4300000 ]; then
			echo "INCONCLUSIVE status '$st' at $v uV, charge_control '$cc': voltage above the driver's 4.3 V limit: discharge below 4.25 V and rerun$([ "$CHG_ALLOW" = 1 ] || echo '; allow_control is off (sysfs parameter N / not on the cmdline): charge_control cannot be switched on in this image')"
			return
		fi
		if [ "$v" -ge "$lim" ]; then echo "PASS status '$st' at/above the limit ($v >= $lim uV)"
		else echo "FAIL status '$st' with USB online at $v uV (< $lim uV); charge_control=$(g C charge_control)"; fi ;;
	*) echo "FAIL unexpected status '$st'" ;;
	esac
}

# chg_st1: charger state from the `regs` line of the charger node (st1 = CHGR
# STATUS_1, low 3 bits: 0 inhibit, 1 trickle, 2 pre, 3 full-on (constant
# current), 4 taper, 5 terminate, 6 pause, 7 disable; PMI632-CHARGER.md, "Sign
# of the charging current"). Prints the number, or "-" when unreadable.
chg_st1() {
	local r; r=$(g C regs); [ "$r" = - ] && r=$(g B regs)
	r=$(sed -n 's/.*\<st1=\([0-9a-f][0-9a-f]\).*/\1/p' <<< "$r")
	[ -n "$r" ] && echo $((16#$r & 7)) || echo -
}

# chg_sign: from CHG_SIGN ("st1 uA" rows, one per sample), prints "PASS|FAIL|
# INCONCLUSIVE detail" for the sign of current_now while charging. The charger
# has no battery-current register of its own (the only IBAT source is QG, the
# same one current_now reads), so the test is a difference: the charge state
# (st1 3 or 4) adds the charge current to the battery current, the states
# without charge (5, 6, 7, 0) do not. Same load assumed (screen off).
# chg_med: median of the integers on the argument list (even count: mean of the middle two).
chg_med() {
	local a; a=($(printf '%s\n' "$@" | sort -n)); local n=${#a[@]}
	[ "$n" -gt 0 ] || { echo -; return; }
	echo $(( (a[(n - 1) / 2] + a[n / 2]) / 2 ))
}

chg_sign() {
	local r s i cp scr nc=0 ni=0 sc=0 si=0 pos=0 d=${CHG_SIGN_MIN_UA:-30000} mn=${CHG_SIGN_MIN_N:-10}
	local lo=${CHG_SIGN_SOC_MIN:-30} hi=${CHG_SIGN_SOC_MAX:-80} caps=() soc_note=
	local cs=() ns=() csa=() nsa=() # per-group current_now lists; *a = screen Asleep only
	for r in "${CHG_SIGN[@]}"; do
		read -r s i cp scr <<< "$r"
		[[ $s =~ ^[0-7]$ ]] && [[ $i =~ ^-?[0-9]+$ ]] || continue
		[[ ${cp:-} =~ ^[0-9]+$ ]] && caps+=("$cp")
		case $s in
		3|4) nc=$((nc + 1)); sc=$((sc + i)); cs+=("$i"); [ "${scr:-}" = Asleep ] && csa+=("$i"); [ "$i" -gt 0 ] && pos=$((pos + 1)) ;;
		0|5|6|7) ni=$((ni + 1)); si=$((si + i)); ns+=("$i"); [ "${scr:-}" = Asleep ] && nsa+=("$i") ;;
		esac
	done
	if [ $((nc + ni)) = 0 ]; then echo "INCONCLUSIVE no sample with a readable st1 (charger regs attribute) and current_now"; return; fi
	# state-of-charge window (#302, backlog 745): near full the charger tapers and the charge
	# current falls under the gauge's resolution (p1223q-2: 95 %, +7.6 mA), so no verdict there
	if [ "${#caps[@]}" -gt 0 ]; then
		local med; med=$(printf '%s\n' "${caps[@]}" | sort -n | sed -n "$(( (${#caps[@]} + 2) / 2 ))p")
		if [ "$med" -lt "$lo" ] || [ "$med" -gt "$hi" ]; then
			echo "INCONCLUSIVE capacity $med % outside window (taper current too small): window $lo-$hi % (CHG_SIGN_SOC_MIN/MAX), median of ${#caps[@]} samples; rerun between $lo and $hi %"; return
		fi
	else soc_note=" (capacity not recorded: window $lo-$hi % not checked)"; fi
	local o; o=$(chg_sign_core); echo "$o$soc_note"
}

chg_sign_core() {
	if [ "$nc" -gt 0 ] && [ "$ni" -gt 0 ]; then
		# a mean of 2 samples is noise (#302 c17402 chg2 PASSed on 2): both groups need $mn
		if [ "$ni" -lt "$mn" ]; then echo "INCONCLUSIVE too few no-charge samples ($ni, need $mn; $nc in charge state): run until st1 has been 5/6/7/0 for $mn samples"; return; fi
		if [ "$nc" -lt "$mn" ]; then echo "INCONCLUSIVE too few charge-state samples ($nc, need $mn; $ni without charge)"; return; fi
		# the verdict uses the MEDIAN of each group (#302, backlog 757): one load spike (p1223q-2: a
		# Dozing sample at -317 mA among 70 at about -129 mA) moves a mean by milliamps, a median not at all
		local cu=$((sc / nc)) bu=$((si / ni)) mdl=$(( $(chg_med "${cs[@]}") - $(chg_med "${ns[@]}") ))
		local dl=$((cu - bu)) ao=- aon=
		if [ "${#csa[@]}" -gt 0 ] && [ "${#nsa[@]}" -gt 0 ]; then ao=$(( $(chg_med "${csa[@]}") - $(chg_med "${nsa[@]}") )); aon=" over ${#csa[@]}+${#nsa[@]} samples"; fi
		local m="baseline_ua=$bu charge_ua=$cu delta_ua=$dl median_delta_ua=$mdl asleep_only_median_delta_ua=$ao$aon; the median decides, the rest is informational"
		if [ "$mdl" -gt "$d" ]; then echo "PASS current_now is $mdl uA higher (median) in charge state (st1 3/4, $nc samples) than without charge (st1 0/5/6/7, $ni samples): positive = into the battery ($m)"
		elif [ "$mdl" -lt $((-d)) ]; then echo "FAIL current_now is $((-mdl)) uA LOWER (median) in charge state than without charge: the sign is inverted while charging (or the load changed; repeat) ($m)"
		else echo "INCONCLUSIVE current_now differs by only $mdl uA (median) between charge state and no charge (threshold $d): charge current below the gauge's resolution or the load changed ($m)"; fi
	elif [ "$nc" -gt 0 ]; then
		if [ "$pos" -ge "$mn" ]; then echo "PASS current_now positive in $pos of $nc samples in charge state (st1 3/4)"
		elif [ "$pos" -gt 0 ]; then echo "INCONCLUSIVE current_now positive in only $pos of $nc charge-state samples (need $mn) and no sample without charge to compare"
		else echo "INCONCLUSIVE current_now never positive in charge state (st1 3/4, $nc samples) and no sample without charge to compare: load above the charge current, or the sign is wrong; run until st1 reaches 5 (terminate)"; fi
	else echo "INCONCLUSIVE no sample in charge state (st1 3/4), $ni without charge: nothing to compare"; fi
}

# chg_reason: from B/C and CHG_ALLOW, prints which reason explains "Not
# charging" on the cable (PMI632-CHARGER.md, "To switch charging on"). Rules:
#   control off  : charge_control is not "on" (on the charger or battery node)
#                  and allow_control is off (sysfs parameter N, or not on the cmdline; it is
#                  read-only at run time) or the voltage allows "on" (<= 4.3 V)
#   refused >4.3V: charge_control is off and the battery is above 4.3 V: the
#                  driver refuses "on" there, so switching it on cannot work
#   fault latched: charge_control reads "off fault: ..." (any voltage)
#   float 4.2 V  : charge_control is "on" (or "on paused: ...") and the battery is at/above the
#                  float limit (CHG_LIMIT_UV, 4.2 V): charging is done
# Anything else (on, below the limit, not charging) is reported as unexplained.
chg_reason() {
	local cc v lim=${CHG_LIMIT_UV:-4200000} st on pr
	cc=$(g C charge_control); [ "$cc" = - ] && cc=$(g B charge_control)
	v=$(g B voltage_now); st=$(g B status); on=$(g C online); pr=$(g C present)
	echo "charger node: present=$pr online=$on; allow_control=$CHG_ALLOW; charge_on_boot=$CHG_COB; charge_control=$cc; voltage_now=$v"
	case $st in Charging|Full) echo "REASON none: status $st"; return ;; esac
	[ "$on" = 1 ] || { echo "REASON none: USB not online"; return; }
	case $v in ''|-|*[!0-9]*) echo "REASON unknown: voltage_now unreadable"; return ;; esac
	# the file reads "<state>[ <reason>]": "on paused: ..." is still state on, "off fault: ..."
	# is state off with a latched fault (PMI632-CHARGER.md, "charge_control state machine")
	case $cc in
	on|on\ *)
		if [ "$v" -ge "$lim" ]; then echo "REASON float limit 4.2 V: charge_control '$cc', $v uV >= $lim uV, likely charge termination (not yet seen on hardware; a paused or watchdog state would read the same)"
		else echo "REASON unexplained: charge_control '$cc', $v uV < $lim uV, status '$st' (watchdog/suspend, temperature zone?)"; fi ;;
	off\ fault:*)
		echo "REASON fault latched: charge_control '$cc' at $v uV; the driver switched charging off by itself (its monitor faults above 4.3 V too) and keeps the text until the next write; 'off' clears it, 'on' is taken only at <= 4.3 V" ;;
	*)
		if [ "$v" -gt 4300000 ]; then
			echo "REASON refused above 4.3 V: charge_control '$cc' at $v uV; the driver refuses 'on' above 4.3 V$([ "$CHG_ALLOW" = 1 ] || echo ' (and allow_control is off: sysfs parameter N / not on the cmdline)')"
		else
			echo "REASON control off: charge_control '$cc'$([ "$CHG_ALLOW" = 1 ] && echo ', allow_control=1 is set so it can be switched on at '"$v"' uV unless the driver refuses for battery temperature (2..58 C) or a missing battery' || echo ' and allow_control is off (sysfs parameter N / not on the cmdline; read-only at run time: needs a rebuild)')"
		fi ;;
	esac
}

chg_replug_test() {
	cat <<'EOT'
>>> OWNER: re-plug test at about 85 % (battery below 4.2 V, so charging is possible):
  1. Battery at about 85 %: check the level first (this script prints it every sample).
  2. As root, switch charging on BY HAND (this script never writes): 
       adb shell 'echo on > /sys/class/power_supply/pmi632-charger/charge_control'
     then read it back (cat the same file): it must say "on". It needs allow_control on
     (sysfs parameter or cmdline; printed below as allow_control=) and a battery below 4.3 V.
  3. Unplug and plug in again while this script runs.
  4. Expected: status Charging, current_now about +500000 uA (500 mA, USB 2.0
     input), online=1 and present=1 on the charger node. Status "Not charging" at
     this level means charge_control reads off, or a fault: see the REASON line.
EOT
}

# Time source: real clock and sleep, except in selftest, which sets
# CHG_FAKECLOCK to a virtual second counter that chg_sleep advances, so the
# sample count of a run does not depend on how fast the machine is (a 0 s
# interval still advances 1 s, as a real busy loop would reach the next second).
chg_now() { if [ -n "${CHG_FAKECLOCK:-}" ]; then echo "$CHG_FAKECLOCK"; else date +%s; fi; }
chg_sleep() { if [ -n "${CHG_FAKECLOCK:-}" ]; then CHG_FAKECLOCK=$((CHG_FAKECLOCK + ($1 > 0 ? $1 : 1))); else sleep "$1"; fi; }

chg_run() {
	local run=$1 dur=${2:-${CHG_DURATION:-120}} iv=${3:-${CHG_INTERVAL:-10}} L raw t0 now el
	local good='' n=0 gone=0 res; CHG_HIST=() CHG_SIGN=()
	case $dur$iv in ''|*[!0-9]*) echo "duration and interval must be whole seconds" >&2; return 2 ;; esac
	doha_guard || return 2
	L=$(doha_logdir "$run") || return 2
	echo "read-only: only reads /sys/class/power_supply/*, never writes sysfs. ${dur} s, every ${iv} s."
	chg_replug_test
	echo ">>> OWNER: with the cable in, unplug it and plug it in again now (the verdict looks at the last sample)."
	printf 'uptime\tadb\tstatus\tcharge_control\tbehaviour\tstart_thr\tend_thr\tlimit\tonline\tvoltage_now\tcurrent_now\tcapacity\thealth\tst1\tscreen\n' > "$L/charge.tsv"
	t0=$(chg_now)
	while :; do
		if raw=$(doha_sh "$CHG_REMOTE") && [ -n "$raw" ] && grep -q '^== ' <<< "$raw"; then
			chg_parse <<< "$raw"; good=1; n=$((n + 1))
			printf '%s\tok\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(( $(chg_now) - t0 ))" "$(g B status)" \
				"$(g C charge_control)" "$(g B charge_behaviour)" "$(g B charge_control_start_threshold)" \
				"$(g B charge_control_end_threshold)" "$(g B charge_control_limit)" "$(g C online)" \
				"$(g B voltage_now)" "$(g B current_now)" "$(g B capacity)" "$(g B health)" "$(chg_st1)" "${CHG_SCREEN:--}" | tee -a "$L/charge.tsv"
			local _cc; _cc=$(g C charge_control); [ "$_cc" = - ] && _cc=$(g B charge_control)
			CHG_HIST+=("$(g B status | tr ' ' _) $_cc $(g B voltage_now) $(g B current_now)")
			CHG_SIGN+=("$(chg_st1) $(g B current_now) $(g B capacity) ${CHG_SCREEN:--}")
			LAST_B=$(declare -p B); LAST_C=$(declare -p C); LAST_BN=$CHG_BN LAST_CN=$CHG_CN LAST_ALLOW=$CHG_ALLOW
		else
			gone=$((gone + 1))
			printf '%s\tadb gone\n' "$(( $(chg_now) - t0 ))" | tee -a "$L/charge.tsv"
		fi
		now=$(chg_now); el=$((now - t0))
		[ "$el" -ge "$dur" ] && break
		chg_sleep "$iv"
	done
	echo "samples: $n read, $gone without adb; log $L/charge.tsv"
	if [ -z "$good" ]; then doha_fail "Not charging below 4.2 V after re-plug: no sample could be read (adb never answered)"; return 1; fi
	eval "${LAST_B/declare -A/declare -gA}"; eval "${LAST_C/declare -A/declare -gA}"; CHG_BN=$LAST_BN CHG_CN=$LAST_CN CHG_ALLOW=$LAST_ALLOW
	echo "nodes: battery=${CHG_BN:-none} charger=${CHG_CN:-none}"
	local reason sign; reason=$(chg_reason); sign="SIGN (charge current sign, informational): $(chg_sign)"
	echo "$reason"; echo "$sign"
	res=$(chg_verdict)
	# kept with the run so it can be recomputed or checked later (#302, backlog 734)
	printf '%s\n%s\nVERDICT %s\n' "$reason" "$sign" "$res" > "$L/verdict.txt"
	case $res in
	PASS*) doha_pass "Not charging below 4.2 V after re-plug: ${res#PASS }" ;;
	SKIP*) echo "SKIP Not charging below 4.2 V after re-plug: ${res#SKIP }" ;;
	INCONCLUSIVE*) echo "INCONCLUSIVE Not charging below 4.2 V after re-plug: ${res#INCONCLUSIVE }" ;;
	*) doha_fail "Not charging below 4.2 V after re-plug: ${res#FAIL }" ;;
	esac
	[ "$DOHA_FAIL" = 0 ]
}

# chg_recompute: reruns chg_sign over <rundir>/charge.tsv (st1 and current_now
# columns, plus capacity for the SOC window; no phone needed) and prints the SIGN line as a run prints it.
chg_recompute() {
	local f=$1/charge.tsv s i c cp scr; CHG_SIGN=()
	[ -r "$f" ] || { echo "no $f" >&2; return 2; }
	while IFS=$'\t' read -r _ c _ _ _ _ _ _ _ _ i cp _ s scr; do
		[ "$c" = ok ] && CHG_SIGN+=("${s:--} $i ${cp:--} ${scr:--}")
	done < <(tail -n +2 "$f")
	echo "SIGN (charge current sign, informational): $(chg_sign)"
}

# ---- selftest ---------------------------------------------------------------
# State files in the fake's dir: stat, volt, online, cc, nobat, nochg, gone
# (adb answers nothing), goneonce (first call only).
chg_fake() {
	local d=$1; mkdir -p "$d/bin"
	echo TESTUNIT01 > "$d/serial"; echo "quiet qcom_pmi632_charger.allow_control=1 foo=bar" > "$d/cmdline"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; root|wait-for-device) exit 0 ;; shell) shift ;; *) exit 0 ;; esac
q() { # next line of $d/$1.q if there is one, else the whole file $d/$1 (queues feed multi-sample runs)
	if [ -s "$d/$1.q" ]; then head -1 "$d/$1.q"; sed -i 1d "$d/$1.q"; else cat "$d/$1"; fi; }
case "$*" in
*power_supply*)
	[ -e "$d/gone" ] && exit 1
	if [ -e "$d/goneonce" ]; then rm "$d/goneonce"; exit 1; fi
	echo "== bms"; echo "type=Unknown"
	[ -e "$d/nochg" ] || { echo "== pmi632-charger"; echo type=USB; echo "online=$(cat "$d/online")"; echo "present=$(cat "$d/present" 2>/dev/null || echo 1)"
		echo "status=$(cat "$d/stat")"; echo "charge_control=$(cat "$d/cc")"
		{ [ -s "$d/st1.q" ] || [ -e "$d/st1" ]; } && echo "regs=chg_en=01 st1=$(q st1) icl=0a"; }
	[ -e "$d/nobat" ] || { echo "== pmi632-battery"; echo type=Battery; echo "status=$(cat "$d/stat")"
		echo "voltage_now=$(q volt)"; echo "current_now=$(q curr 2>/dev/null || echo -215000)"; echo capacity=85; echo health=Good; }
	echo "== cmdline"; echo "line=$(cat "$d/cmdline")"
	if [ -e "$d/ac" ] || [ -e "$d/cob" ]; then echo "== param"; [ -e "$d/ac" ] && echo "allow_control=$(cat "$d/ac")"; [ -e "$d/cob" ] && echo "charge_on_boot=$(cat "$d/cob")"; fi
	echo "== screen"; echo "wake=$(cat "$d/wake" 2>/dev/null)" ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
chg_selftest() {
	local t oldpath=$PATH out; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0; chg_fake "$t"; PATH=$t/bin:$PATH
	export CHG_SIGN_SOC_MIN=0 CHG_SIGN_SOC_MAX=100 # the fake battery sits at 85 %: window off for the older cases
	CHG_FAKECLOCK=0; export DOHA_LOGS=$t/logs; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	go() { # stat volt online name [args]
		echo "$1" > "$t/stat"; echo "$2" > "$t/volt"; echo "$3" > "$t/online"; echo "${CC:-off}" > "$t/cc"; shift 3
		out=$( DOHA_PASS=0 DOHA_FAIL=0; chg_run "$@"; echo "rc=$?" ); }
	has() { echo "$out" | grep -qE "$1" && echo ok || echo no; }
	# FAIL: online, not charging, 4.1 V
	go "Not charging" 4100000 1 f1 0 0
	doha_expect fail_rc "$(has 'rc=1')" ok
	doha_expect fail_line "$(has 'FAIL Not charging below 4.2 V after re-plug: status .Not charging. with USB online at 4100000')" ok
	doha_expect fail_names_control "$(has 'charge_control=off')" ok
	go Discharging 4000000 1 f2 0 0; doha_expect fail_discharging "$(has 'rc=1')" ok
	# PASS: charging
	go Charging 4100000 1 p1 0 0
	doha_expect pass_charging_rc "$(has 'rc=0')" ok
	doha_expect pass_charging_line "$(has 'PASS Not charging below 4.2 V after re-plug: status Charging')" ok
	# PASS: at the limit while "Not charging"
	go "Not charging" 4285000 1 p2 0 0
	doha_expect pass_limit "$(has 'PASS .*at/above the limit')" ok
	# INCONCLUSIVE: 4.35 V, driver refuses "on" above 4.3 V
	CC=off go "Not charging" 4350000 1 i1 0 0
	doha_expect inconcl_rc "$(has 'rc=0')" ok
	doha_expect inconcl_line "$(has "^INCONCLUSIVE Not charging below 4.2 V after re-plug: .*voltage above the driver's 4.3 V limit: discharge below 4.25 V and rerun")" ok
	doha_expect inconcl_no_pass "$(echo "$out" | grep -c '^PASS')" 0
	doha_expect inconcl_allow_set_no_missing "$(has 'cannot be switched on in this image')" no
	echo "quiet foo=bar" > "$t/cmdline"; CC=off go "Not charging" 4350000 1 i2 0 0
	doha_expect inconcl_no_param "$(has 'INCONCLUSIVE .*allow_control is off.*charge_control cannot be switched on in this image')" ok
	# real run p1223c-2 (2026-12-22): 93 %, 4.327 V, "hands-off", allow_control=1 missing: was a PASS
	local fx row; fx=$(dirname "$0")/tests/fixtures/charge/p1223c-2-charge.tsv
	row=$(tail -1 "$fx")
	local fst fcc fv; IFS=$'\t' read -r _ _ fst fcc _ _ _ _ _ fv _ <<< "$row"
	CC=$fcc go "$fst" "$fv" 1 i3 0 0
	doha_expect fixture_inconclusive "$(has '^INCONCLUSIVE ')" ok
	doha_expect fixture_no_pass "$(echo "$out" | grep -c '^PASS')" 0
	echo "quiet qcom_pmi632_charger.allow_control=1 foo=bar" > "$t/cmdline"
	# synthetic fixtures (same TSV columns as the real run; first line is a # comment)
	local fxd=$(dirname "$0")/tests/fixtures/charge f
	fxrun() { # name fixture: last row -> fake state
		IFS=$'\t' read -r _ _ fst fcc _ _ _ _ _ fv fi _ <<< "$(tail -1 "$fxd/$2")"
		echo "$fi" > "$t/curr"; CC=$fcc go "$fst" "$fv" 1 "$1" 0 0; rm -f "$t/curr"; }
	fxrun x1 synthetic-charging-below-limit.tsv
	doha_expect syn_charging_pass "$(has '^PASS .*status Charging')" ok
	doha_expect syn_charging_rc "$(has 'rc=0')" ok
	fxrun x2 synthetic-full-terminated.tsv
	doha_expect syn_full_pass "$(has '^PASS .*status Full')" ok
	# no-stop: feed the fixture's last 3 rows as a 3-sample run (voltage and current queues)
	nsrun() { # name fixture rows...: queues from the fixture's last 3 rows, 3 samples
		local nm=$1 fxn=$2 lv; : > "$t/volt.q"; : > "$t/curr.q"; rm -f "$t/curr"
		while IFS=$'\t' read -r _ _ s1 c1 _ _ _ _ _ fv fi _; do echo "$fv" >> "$t/volt.q"; echo "$fi" >> "$t/curr.q"; fst=$s1 fcc=$c1 lv=$fv; done < <(tail -3 "$fxd/$fxn")
		CC=$fcc go "$fst" "$lv" 1 "$nm" 2 1; rm -f "$t/volt.q" "$t/curr.q"; }
	nsrun x3 synthetic-no-stop-above-limit.tsv
	doha_expect syn_nostop_fail "$(has '^FAIL .*charge does not stop')" ok
	doha_expect syn_nostop_rc "$(has 'rc=1')" ok
	doha_expect syn_nostop_samples "$(has 'last 3 sample')" ok
	# one noisy row (4.35 V, +600 mA) between rows that behave: not a FAIL
	pq() { # name volts currents (comma lists), status/cc from CC: 3-sample run
		tr , '\n' <<< "$2" > "$t/volt.q"; tr , '\n' <<< "$3" > "$t/curr.q"; rm -f "$t/curr"
		CC=on go Charging 4350000 1 "$1" 2 1; rm -f "$t/volt.q" "$t/curr.q"; }
	pq n1 4350000,4350000,4350000 -20000,600000,-20000
	doha_expect nostop_noisy_row_no_fail "$(has '^PASS ')" ok
	pq n2 4350000,4350000,4350000 600000,600000,-20000
	doha_expect nostop_last_row_ok_no_fail "$(has '^PASS ')" ok
	pq n3 4350000,4350000,4350000 600000,-20000,600000
	doha_expect nostop_first_row_ok_no_fail "$(has '^PASS ')" ok
	# one sample only (duration 0): falls back to the last sample, and says so
	echo 600000 > "$t/curr"; CC=on go Charging 4350000 1 n4 0 0
	doha_expect nostop_single_sample_fail "$(has '^FAIL .*charge does not stop.*only one sample')" ok
	# unreadable current where the rule needs it: INCONCLUSIVE with a reason, not PASS
	echo - > "$t/curr"; CC=on go Charging 4350000 1 n5 0 0
	doha_expect nostop_unreadable_inconclusive "$(has '^INCONCLUSIVE .*current_now unreadable')" ok
	doha_expect nostop_unreadable_no_pass "$(echo "$out" | grep -c '^PASS')" 0
	pq n6 4350000,4350000,4350000 600000,-,600000
	doha_expect nostop_unreadable_row_inconclusive "$(has '^INCONCLUSIVE .*current_now unreadable')" ok
	pq n7 4350000,4350000,4350000 600000,600000,xx
	doha_expect nostop_garbage_last_inconclusive "$(has '^INCONCLUSIVE ')" ok
	# a known-low current beats an unreadable one
	pq n8 4350000,4350000,4350000 -,-20000,600000
	doha_expect nostop_unreadable_but_low_pass "$(has '^PASS ')" ok
	# Charging above 4.3 V with charge_control off, or with no current: not the no-stop case
	echo 600000 > "$t/curr"; CC=off go Charging 4350000 1 x4 0 0; doha_expect nostop_needs_on "$(has '^PASS ')" ok
	echo 0 > "$t/curr"; CC=on go Charging 4350000 1 x5 0 0; doha_expect nostop_needs_current "$(has '^PASS ')" ok
	echo - > "$t/curr"; CC=off go Charging 4350000 1 x6 0 0; doha_expect unreadable_irrelevant_if_off "$(has '^PASS ')" ok; rm -f "$t/curr"
	# SIGN line: difference of current_now between charge state (st1 3/4) and no charge
	sg() { # name "st1 list" "uA list": comma lists, one sample each
		local n; n=$(tr , '\n' <<< "$2" | wc -l)
		tr , '\n' <<< "$2" > "$t/st1.q"; tr , '\n' <<< "$3" > "$t/curr.q"; rm -f "$t/curr"
		CC=on go Charging 4100000 1 "$1" $((n - 1)) 1; rm -f "$t/st1.q" "$t/curr.q"; }
	rp() { local i o=; for ((i = 0; i < $2; i++)); do o+=$1,; done; echo "${o%,}"; } # rp item n
	sg sg1 "$(rp 03 12),$(rp 05 10)" "$(rp -200000 12),$(rp -300000 10)"
	doha_expect sign_pass_diff "$(has '^SIGN .*PASS current_now is 1[0-9]{5} uA higher')" ok
	doha_expect sign_prints_means "$(has 'PASS .*\(baseline_ua=-300000 charge_ua=-200000 delta_ua=100000 median_delta_ua=')" ok
	sg sg1b "$(rp 03 20),$(rp 05 2)" "$(rp -200000 20),$(rp -300000 2)"
	doha_expect sign_two_nocharge_inconclusive "$(has '^SIGN .*INCONCLUSIVE too few no-charge samples \(2, need 10')" ok
	sg sg1c "$(rp 03 20),$(rp 05 9)" "$(rp -200000 20),$(rp -300000 9)"
	doha_expect sign_nine_nocharge_inconclusive "$(has '^SIGN .*INCONCLUSIVE too few no-charge samples \(9,')" ok
	sg sg1d "$(rp 03 9),$(rp 05 12)" "$(rp -200000 9),$(rp -300000 12)"
	doha_expect sign_nine_charge_inconclusive "$(has '^SIGN .*INCONCLUSIVE too few charge-state samples \(9,')" ok
	sg sg1e "$(rp 03 10),$(rp 05 10)" "$(rp -200000 10),$(rp -300000 10)"
	doha_expect sign_ten_each_pass "$(has '^SIGN .*PASS current_now is 100000 uA higher')" ok
	sg sg2 "$(rp 04 10),$(rp 05 10)" "$(rp -300000 10),$(rp -150000 10)"
	doha_expect sign_inverted_fail "$(has '^SIGN .*FAIL current_now is 150000 uA LOWER')" ok
	doha_expect sign_info_only_rc "$(has 'rc=0')" ok
	sg sg3 "$(rp 04 10),$(rp 05 10)" "$(rp -200000 10),$(rp -205000 10)"
	doha_expect sign_small_diff_inconclusive "$(has '^SIGN .*INCONCLUSIVE current_now differs by only')" ok
	sg sg4 04,04,04,03 -130000,-230000,-80000,-60000
	doha_expect sign_neg_only_inconclusive "$(has '^SIGN .*INCONCLUSIVE current_now never positive.*no sample without charge')" ok
	sg sg5 03,04,04,04 -130000,40000,-80000,-60000
	doha_expect sign_one_positive_inconclusive "$(has '^SIGN .*INCONCLUSIVE current_now positive in only 1 of 4')" ok
	sg sg5b 03,04,04,04,04,04,04,04,04,04,04 40000,40000,40000,40000,40000,40000,40000,40000,40000,40000,-60000
	doha_expect sign_ten_positive_pass "$(has '^SIGN .*PASS current_now positive in 10 of 11')" ok
	sg sg6 05,05,07,05 -100000,-100000,-100000,-100000
	doha_expect sign_no_charge_state "$(has '^SIGN .*INCONCLUSIVE no sample in charge state')" ok
	go Charging 4100000 1 sg7 0 0   # fake without a regs line: st1 unreadable
	doha_expect sign_no_regs "$(has '^SIGN .*INCONCLUSIVE no sample with a readable st1')" ok
	# verdict.txt, st1/screen columns, recompute (backlog 734)
	local vt=$t/logs/sg_rc
	tr , '\n' <<< "03,03,03,05,05,05" > "$t/st1.q"; tr , '\n' <<< "500000,500000,500000,100000,100000,100000" > "$t/curr.q"; rm -f "$t/curr"
	echo Awake > "$t/wake"; CC=on go Charging 4100000 1 sg_rc 5 1; rm -f "$t/st1.q" "$t/curr.q"
	doha_expect verdict_file_sign "$(grep -c '^SIGN ' "$vt/verdict.txt")" 1
	doha_expect verdict_file_reason "$(grep -c '^REASON ' "$vt/verdict.txt")" 1
	doha_expect verdict_file_final "$(grep -c '^VERDICT PASS' "$vt/verdict.txt")" 1
	doha_expect tsv_header_cols "$(head -1 "$vt/charge.tsv" | awk -F'\t' '{print $14"," $15}')" st1,screen
	doha_expect tsv_st1_screen "$(sed -n 2p "$vt/charge.tsv" | awk -F'\t' '{print $14"," $15}')" 3,Awake
	doha_expect tsv_st1_last "$(tail -1 "$vt/charge.tsv" | awk -F'\t' '{print $14}')" 5
	echo Asleep > "$t/wake"; go Charging 4100000 1 sg_sl 0 0; rm -f "$t/wake"
	doha_expect tsv_screen_asleep "$(sed -n 2p "$t/logs/sg_sl/charge.tsv" | awk -F'\t' '{print $15}')" Asleep
	doha_expect tsv_st1_unreadable "$(sed -n 2p "$t/logs/sg_sl/charge.tsv" | awk -F'\t' '{print $14}')" -
	doha_expect recompute_same_sign "$(chg_recompute "$vt")" "$(grep '^SIGN ' "$vt/verdict.txt")"
	CHG_SIGN_MIN_N=3 doha_expect recompute_env_pass "$(CHG_SIGN_MIN_N=3 chg_recompute "$vt" | grep -c 'PASS current_now is 400000')" 1
	doha_expect recompute_no_dir "$(chg_recompute "$t/nonexistent" 2>/dev/null; echo "rc=$?")" "rc=2"
	out=$(bash "$0" recompute "$vt" 2>&1; echo "rc=$?"); doha_expect recompute_cli "$(has '^SIGN .*INCONCLUSIVE too few')" ok
	# SOC window (backlog 745): default 30-80 %, median capacity of the counted samples
	local ft=$t/fix; mkdir -p "$ft/w55" "$ft/w97" "$ft/old"
	soc_tsv() { # dir capacity-or-"-": 10 charge + 10 no-charge samples, delta 100 mA
		local d=$1 c=$2 k; printf 'uptime\tadb\tstatus\tcharge_control\tbehaviour\tstart_thr\tend_thr\tlimit\tonline\tvoltage_now\tcurrent_now\tcapacity\thealth\tst1\tscreen\n' > "$d/charge.tsv"
		for k in 1 2 3 4 5 6 7 8 9 10; do printf '%s\tok\tCharging\ton\t-\t-\t-\t-\t1\t4100000\t-200000\t%s\tGood\t3\tAsleep\n' "$k" "$c"; done >> "$d/charge.tsv"
		for k in 11 12 13 14 15 16 17 18 19 20; do printf '%s\tok\tFull\ton\t-\t-\t-\t-\t1\t4100000\t-300000\t%s\tGood\t5\tAsleep\n' "$k" "$c"; done >> "$d/charge.tsv"; }
	soc_tsv "$ft/w55" 55; soc_tsv "$ft/w97" 97; soc_tsv "$ft/old" -
	local dflt='env -u CHG_SIGN_SOC_MIN -u CHG_SIGN_SOC_MAX'
	doha_expect soc_55_verdict "$($dflt bash "$0" recompute "$ft/w55" | grep -c 'PASS current_now is 100000 uA higher')" 1
	doha_expect soc_97_inconclusive "$($dflt bash "$0" recompute "$ft/w97" | grep -c 'INCONCLUSIVE capacity 97 % outside window (taper current too small)')" 1
	doha_expect soc_97_window_off "$(CHG_SIGN_SOC_MAX=100 chg_recompute "$ft/w97" | grep -c 'PASS current_now is 100000')" 1
	doha_expect soc_55_low_window "$(CHG_SIGN_SOC_MIN=60 chg_recompute "$ft/w55" | grep -c 'INCONCLUSIVE capacity 55 % outside window')" 1
	doha_expect soc_old_tsv_says_so "$($dflt bash "$0" recompute "$ft/old" | grep -c 'PASS .*capacity not recorded: window 30-80 % not checked')" 1
	# median verdict (backlog 757): real p1223q-2 data (95 %, 70 charge + 26 no-charge Asleep samples, one Dozing spike)
	local fx; fx=$(dirname "$0")/selftest-data/charge-p1223q-2.tsv; mkdir -p "$ft/q2"; cp "$fx" "$ft/q2/charge.tsv"
	doha_expect q2_default_window "$($dflt bash "$0" recompute "$ft/q2" | grep -c 'INCONCLUSIVE capacity 95 % outside window')" 1
	local q2; q2=$(CHG_SIGN_SOC_MAX=100 chg_recompute "$ft/q2")
	doha_expect q2_inconclusive_both_numbers "$(grep -c 'INCONCLUSIVE current_now differs by only 15640 uA (median).*delta_ua=7610 median_delta_ua=15640 asleep_only_median_delta_ua=15946 over 70+26 samples' <<< "$q2")" 1
	vs_tsv() { # dir charge-uA-list no-charge-uA-list (comma lists): charge rows st1 3, no-charge rows st1 5, all Asleep, 50 %
		local d=$1 x; mkdir -p "$d"; head -1 "$ft/w55/charge.tsv" > "$d/charge.tsv"
		for x in $(tr , ' ' <<< "$2"); do printf '1\tok\tCharging\ton\t-\t-\t-\t-\t1\t4100000\t%s\t50\tGood\t3\tAsleep\n' "$x"; done >> "$d/charge.tsv"
		for x in $(tr , ' ' <<< "$3"); do printf '1\tok\tFull\ton\t-\t-\t-\t-\t1\t4100000\t%s\t50\tGood\t5\tAsleep\n' "$x"; done >> "$d/charge.tsv"; }
	vs_tsv "$ft/step" "$(rp -100000 12)" "$(rp -300000 12)"
	doha_expect median_step_pass "$($dflt bash "$0" recompute "$ft/step" | grep -c 'PASS current_now is 200000 uA higher (median).*median_delta_ua=200000 asleep_only_median_delta_ua=200000 over 12+12 samples')" 1
	vs_tsv "$ft/spike" "$(rp -200000 9),$(rp -2000000 3)" "$(rp -300000 10)"
	doha_expect median_spike_pass "$($dflt bash "$0" recompute "$ft/spike" | grep -c 'PASS current_now is 100000 uA higher (median).*delta_ua=-350000 median_delta_ua=100000')" 1
	vs_tsv "$ft/inv" "$(rp -300000 12)" "$(rp -100000 12)"
	doha_expect median_inverted_fail "$($dflt bash "$0" recompute "$ft/inv" | grep -c 'FAIL current_now is 200000 uA LOWER (median)')" 1
	# replay with a +7.6 mA bias (#302, backlog 790): same noisy load in both groups (16 samples each, spread
	# +-40 mA), charge group = load + true charge current + 7610 uA. The verdict must follow the true current.
	nz() { local o=(-40000 20000 -10000 35000 0 -25000 15000 -5000) i x=; for ((i = 0; i < $2; i++)); do x+=$(($1 + o[i % 8])),; done; echo "${x%,}"; }
	bias_case() { # name true-uA expected-grep
		vs_tsv "$ft/$1" "$(nz $((-130000 + $2 + 7610)) 16)" "$(nz -130000 16)"
		doha_expect "bias_$1" "$($dflt bash "$0" recompute "$ft/$1" | grep -c "$3")" 1; }
	bias_case chg60 60000 'PASS current_now is 67610 uA higher (median)'
	bias_case dis60 -60000 'FAIL current_now is 52390 uA LOWER (median)'
	bias_case zero 0 'INCONCLUSIVE current_now differs by only 7610 uA'
	bias_case neg20 -20000 'INCONCLUSIVE current_now differs by only -12390 uA'
	bias_case pos22 22000 'INCONCLUSIVE current_now differs by only 29610 uA'
	bias_case pos23 23000 'PASS current_now is 30610 uA higher'
	bias_case neg38 -38000 'FAIL current_now is 30390 uA LOWER'
	bias_case neg37 -37000 'INCONCLUSIVE current_now differs by only -29390 uA'
	# sign flips: a charge group that swings between +100 mA and -100 mA has no sign; a run whose
	# charge current flips from +60 mA to -60 mA halfway lands between the two and is no verdict
	vs_tsv "$ft/swing" "$(rp 100000 8),$(rp -100000 8)" "$(rp 0 16)"
	doha_expect bias_swing_inconclusive "$($dflt bash "$0" recompute "$ft/swing" | grep -c 'INCONCLUSIVE current_now differs by only 0 uA')" 1
	vs_tsv "$ft/flip" "$(nz -70000 8),$(nz -190000 8)" "$(nz -130000 16)"
	doha_expect bias_flip_inconclusive "$($dflt bash "$0" recompute "$ft/flip" | grep -c 'INCONCLUSIVE current_now differs by only')" 1
	# the minimum: 10 + 10 samples and 30.001 mA is a verdict, 9 + 10 never is (the count is checked before the delta)
	vs_tsv "$ft/min10" "$(nz -99999 10)" "$(nz -130000 10)"
	doha_expect min_10_pass "$($dflt bash "$0" recompute "$ft/min10" | grep -c 'PASS current_now is 30001 uA higher (median) in charge state (st1 3/4, 10 samples)')" 1
	vs_tsv "$ft/min9" "$(nz -70000 9)" "$(nz -130000 10)"
	doha_expect min_9_inconclusive "$($dflt bash "$0" recompute "$ft/min9" | grep -c 'INCONCLUSIVE too few charge-state samples (9, need 10')" 1
	# nohup run (no tty, stdin closed), as the orchestrator starts it
	doha_expect nohup_recompute "$(nohup bash "$0" recompute "$ft/chg60" < /dev/null 2>/dev/null | grep -c 'PASS current_now is 67610')" 1
	# a live run: the fake battery is at 85 %, so the default window refuses a verdict
	tr , '\n' <<< "$(rp 03 10),$(rp 05 10)" > "$t/st1.q"; tr , '\n' <<< "$(rp -200000 10),$(rp -300000 10)" > "$t/curr.q"; rm -f "$t/curr"
	CHG_SIGN_SOC_MIN=30 CHG_SIGN_SOC_MAX=80 CC=on go Charging 4100000 1 soc_run 19 1; rm -f "$t/st1.q" "$t/curr.q"
	doha_expect soc_run_85_inconclusive "$(has '^SIGN .*INCONCLUSIVE capacity 85 % outside window')" ok
	# SKIP: USB offline
	go Discharging 4100000 0 s1 0 0
	doha_expect skip_rc "$(has 'rc=0')" ok
	doha_expect skip_line "$(has '^SKIP Not charging below 4.2 V after re-plug: USB not online')" ok
	doha_expect skip_no_fail "$(echo "$out" | grep -c '^FAIL')" 0
	# columns and the node names come from the glob
	go Charging 4100000 1 c1 0 0
	doha_expect nodes_found "$(has 'nodes: battery=pmi632-battery charger=pmi632-charger')" ok
	doha_expect tsv_row "$(grep -c "ok.Charging.off.-.-.-.-.1.4100000.-215000.85.Good" "$t/logs/c1/charge.tsv")" 1
	# missing nodes
	touch "$t/nobat"; go Charging 4100000 1 m1 0 0
	doha_expect nobat_fails "$(has 'FAIL .*no battery node')" ok; rm "$t/nobat"
	touch "$t/nochg"; go Charging 4100000 1 m2 0 0
	doha_expect nochg_skips "$(has '^SKIP .*no USB charger node')" ok; doha_expect nochg_rc "$(has 'rc=0')" ok; rm "$t/nochg"
	# adb gone for the whole run: FAIL; gone once: carries on
	touch "$t/gone"; go Charging 4100000 1 g1 0 0
	doha_expect adbgone_fails "$(has 'FAIL .*no sample could be read')" ok; rm "$t/gone"
	touch "$t/goneonce"; go Charging 4100000 1 g2 1 0
	doha_expect gap_logged "$(has 'adb gone')" ok; doha_expect gap_then_pass "$(has 'PASS ')" ok
	# the three reasons (voltage decides between the last two)
	CC=off go "Not charging" 4350000 1 r1 0 0
	doha_expect reason_refused "$(has 'REASON refused above 4.3 V')" ok
	CC=off go "Not charging" 4250000 1 r2 0 0
	doha_expect reason_off "$(has 'REASON control off: charge_control .off., allow_control=1 is set')" ok
	echo "quiet foo=bar" > "$t/cmdline"; CC=off go "Not charging" 4100000 1 r3 0 0
	doha_expect reason_off_no_param "$(has 'REASON control off: .*allow_control is off')" ok
	echo "quiet qcom_pmi632_charger.allow_control=0 x" > "$t/cmdline"; CC=off go "Not charging" 4350000 1 r3b 0 0
	doha_expect reason_param0_refused "$(has 'REASON refused above 4.3 V.*allow_control is off')" ok
	echo "quiet qcom_pmi632_charger.allow_control=1 foo=bar" > "$t/cmdline"
	CC=on go "Not charging" 4290000 1 r4 0 0
	doha_expect reason_float "$(has "REASON float limit 4.2 V: charge_control 'on'")" ok
	CC=on go "Not charging" 4000000 1 r5 0 0
	doha_expect reason_unexplained "$(has 'REASON unexplained')" ok
	CC="on paused: battery hot" go "Not charging" 4290000 1 r4b 0 0
	doha_expect reason_on_paused_float "$(has "REASON float limit 4.2 V: charge_control 'on paused")" ok
	doha_expect reason_on_paused_not_off "$(has 'REASON (control off|refused)')" no
	CC="on paused: battery hot" go "Not charging" 4000000 1 r5b 0 0
	doha_expect reason_on_paused_unexplained "$(has 'REASON unexplained: charge_control .on paused')" ok
	CC="off fault: battery voltage above the float voltage (4317429)" go "Not charging" 4317429 1 r9 0 0
	doha_expect reason_fault_above "$(has 'REASON fault latched')" ok
	doha_expect reason_fault_not_refused "$(has 'REASON refused above 4.3 V')" no
	CC="off fault: battery missing" go "Not charging" 4000000 1 r9b 0 0
	doha_expect reason_fault_below "$(has 'REASON fault latched')" ok
	CC="on paused: x" go "Not charging" 4350000 1 r9c 0 0
	doha_expect reason_on_paused_verdict "$(has '^INCONCLUSIVE ')" no
	doha_expect reason_on_paused_verdict_pass "$(has '^PASS Not charging below 4.2 V after re-plug: status .Not charging. at/above the limit')" ok
	CC=on go Charging 4000000 1 r6 0 0
	doha_expect reason_none_charging "$(has 'REASON none: status Charging')" ok
	go Discharging 4000000 0 r7 0 0
	doha_expect reason_offline "$(has 'REASON none: USB not online')" ok
	go Charging 4000000 1 r8 0 0
	doha_expect node_line "$(has 'charger node: present=1 online=1; allow_control=1; charge_on_boot=-; charge_control=off')" ok
	# patch 0254 images: Kconfig default, nothing on the cmdline, sysfs says Y
	echo "quiet foo=bar" > "$t/cmdline"; echo Y > "$t/ac"; echo Y > "$t/cob"; CC=off go "Not charging" 4100000 1 r10 0 0
	doha_expect sysfs_y_no_cmdline "$(has 'allow_control=1; charge_on_boot=Y; charge_control=off')" ok
	doha_expect sysfs_y_reason "$(has 'REASON control off: .*allow_control=1 is set')" ok
	# sysfs N wins over a cmdline that says 1
	echo "quiet qcom_pmi632_charger.allow_control=1 x" > "$t/cmdline"; echo N > "$t/ac"; CC=off go "Not charging" 4350000 1 r11 0 0
	doha_expect sysfs_n_wins "$(has 'allow_control=0; charge_on_boot=Y')" ok
	rm "$t/ac" "$t/cob"; echo "quiet qcom_pmi632_charger.allow_control=1 foo=bar" > "$t/cmdline"
	doha_expect instr_block "$(has 're-plug test at about 85 %')" ok
	# bad arguments
	out=$( chg_run bad1 x 1; echo "rc=$?" ); doha_expect badarg_rc2 "$(has 'rc=2')" ok
	# read-only: only the one power_supply read, and nothing that writes
	grep -vE '^(-s [A-Z0-9]+ )?(devices|get-state|root|wait-for-device|shell for d in /sys/class/power_supply/.*)$' "$t/log" > "$t/bad" || true
	doha_expect only_reads "$([ -s "$t/bad" ] && head -3 "$t/bad" || echo clean)" clean
	grep -E '(>|tee|echo [a-z]+ *>) */sys|setprop|svc |settings put' "$t/log" > "$t/bad" || true
	doha_expect never_writes "$([ -s "$t/bad" ] && head -3 "$t/bad" || echo clean)" clean
	PATH=$oldpath; unset CHG_FAKECLOCK
	doha_refusal_case charge-check.sh "$0" run selftestrun 0 0
	rm -rf "$t"; doha_summary "charge-check.sh selftest"
}

case ${1:-} in
selftest) chg_selftest; exit $? ;;
run) [ -n "${2:-}" ] || { echo "usage: $0 run <runname> [duration_s] [interval_s]" >&2; exit 2; }
	chg_run "$2" "${3:-}" "${4:-}"; exit $? ;;
recompute) [ -n "${2:-}" ] || { echo "usage: $0 recompute <rundir>" >&2; exit 2; }
	chg_recompute "$2"; exit $? ;;
*) echo "usage: $0 run <runname> [duration_s] [interval_s] | recompute <rundir> | selftest" >&2; exit 2 ;;
esac
