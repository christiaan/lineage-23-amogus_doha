#!/bin/bash
# Thermal / frequency / idle log under a bounded CPU load on the mainline
# Android image (doha_android#232, backlog 625). Written at the desk, NOT yet
# run on the phone. Drives only the test unit (doha_guard).
#
# Why: THERMAL.md still says "not yet logged under load on Android", and
# ENERGY-MODEL only covers a cpu4 busy loop. This logs the tsens zones, the
# cpufreq policies, GPU devfreq, cpuidle usage/time and the genpd and
# qcom_stats summaries while the CPUs are loaded in three stages:
#   idle   (THL_IDLE s, default 120, screen woken, no load)
#   one    (THL_ONE  s, default 180, one busy loop on cpu $THL_CPU, default 4)
#   all    (THL_ALL  s, default 180, one busy loop per CPU, taskset-pinned)
#
# Read-only except for the load itself: it reads /sys, wakes the screen
# (input keyevent), mounts debugfs if missing, and starts/kills its own
# busy loops. It never writes a thermal, cpufreq or devfreq node.
#
# SAFETY (owner rule: never above stock-safe levels, no heating):
#  - HARD ABORT: when any thermal zone reads THL_ABORT_C (default 60, can be
#    lowered, never raised above 60) the load is killed at once, the run ends
#    with FAIL and exit 1. The loop reads every THL_INTERVAL s (default 5).
#  - Refuses to start a load stage if a zone already reads THL_START_C or
#    more (default 50), or if no zone gives a number (the abort could not
#    work). Three unreadable samples in a row during a load stage abort it.
#  - The load is bounded on the phone itself: each loop runs under
#    `timeout <stage length + 30>`, and a detached phone-side watchdog reads
#    the same thermal zones every 2 s and kills the loops at the limit (or
#    after the same time bound), so both hold even if adb or this script
#    dies. The script kills the load on every exit path (EXIT, INT, TERM,
#    HUP) and clears its "load running" flag only once the kill is confirmed.
#  - The idle stage fails when it could read no temperature at all.
#
# Usage: thermal-load-check.sh run <runname>
#        thermal-load-check.sh selftest        (fake adb, no phone)
# Env: THL_IDLE THL_ONE THL_ALL (s) THL_INTERVAL (s) THL_CPU THL_ABORT_C THL_START_C.
# Logs in ~/doha/mainline/logs/<runname>/: thermal.tsv (long format: uptime
# stage kind name v1 v2; kinds temp [mC], freq [kHz policy / Hz devfreq],
# idle [usage, time us]) and raw.txt (every sample's genpd summary and
# qcom_stats dump). Needs root (adb root) for debugfs; without it the genpd
# and qcom_stats parts say so and the rest is still logged.
# Exit 0 PASS (all stages finished below the limit), 1 FAIL (abort or
# unreadable temperatures), 2 usage/guard errors.
set -u
. "$(dirname "$0")/lib/doha-test.sh"
doha_int_default "$@"

THL_PIDS=/data/local/tmp/thl.pids
# On the phone; prints T/F/G/I lines then raw "== name" sections.
# shellcheck disable=SC2016 # runs on the phone
THL_READ='for z in /sys/class/thermal/thermal_zone*; do [ -d "$z" ] && echo "T ${z##*/} $(cat $z/type 2>/dev/null) $(cat $z/temp 2>/dev/null)"; done
for p in /sys/devices/system/cpu/cpufreq/policy*; do [ -d "$p" ] && echo "F ${p##*/} $(cat $p/scaling_cur_freq 2>/dev/null)"; done
for d in /sys/class/devfreq/*; do [ -d "$d" ] && echo "G ${d##*/} $(cat $d/cur_freq 2>/dev/null)"; done
for s in /sys/devices/system/cpu/cpu[0-9]*/cpuidle/state[0-9]*; do [ -d "$s" ] || continue; c=${s%/cpuidle/*}; echo "I ${c##*/}/${s##*/}:$(cat $s/name 2>/dev/null) $(cat $s/usage 2>/dev/null) $(cat $s/time 2>/dev/null)"; done
echo "== genpd"; head -80 /sys/kernel/debug/pm_genpd/pm_genpd_summary 2>&1
echo "== qcom_stats"; for f in /sys/kernel/debug/qcom_stats/*; do echo "-- $f"; cat $f 2>&1; done'

thl_now() { if [ -n "${THL_FAKECLOCK:-}" ]; then echo "$THL_FAKECLOCK"; else date +%s; fi; }
thl_sleep() { if [ -n "${THL_FAKECLOCK:-}" ]; then THL_FAKECLOCK=$((THL_FAKECLOCK + ($1 > 0 ? $1 : 1))); else sleep "$1"; fi; }

THL_LOAD_ON=0 THL_MAXSECS=0
THL_WDP=/data/local/tmp/thl.wdpid
# thl_wd_script limit_C secs zone_dir pidfile interval: the phone-side
# watchdog (sh). Reads every zone's temp each interval s; at or above the
# limit it kills the pids in pidfile and ends; it ends (killing them) after
# secs at the latest. Runs detached on the phone, so it still bounds the
# load when the cable is pulled or adb hangs. Values below 1000 are whole
# degrees. A single unreadable zone is skipped, but a pass where no zone is readable kills the load (fail closed, logged to <pidfile>.log). The phone's
# sh is 32-bit (#256): leading zeros are stripped (0xxx would be octal), and a
# value of 10 or more digits (it would wrap in the test) counts as over the
# limit: fail closed, like the host's 64-bit check.
thl_wd_script() {
	local w='end=$(($(date +%s)+@D@)); while [ $(date +%s) -lt $end ]; do ok=0; for z in @Z@/thermal_zone*/temp; do v=$(cat $z 2>/dev/null); case $v in ""|*[!0-9]*) continue ;; esac; ok=$((ok+1)); while case $v in 0?*) true ;; *) false ;; esac; do v=${v#0}; done; case $v in ??????????*) kill $(cat @P@) 2>/dev/null; exit 0 ;; esac; [ $v -lt 1000 ] && v=$((v*1000)); if [ $v -ge @L@000 ]; then kill $(cat @P@) 2>/dev/null; exit 0; fi; done; if [ $ok = 0 ]; then echo "$(date +%s) no readable thermal zone: load killed" >> @P@.log; kill $(cat @P@) 2>/dev/null; exit 0; fi; sleep @I@; done; kill $(cat @P@) 2>/dev/null'
	w=${w//@L@/$1}; w=${w//@D@/$2}; w=${w//@Z@/$3}; w=${w//@P@/$4}; w=${w//@I@/$5}
	printf '%s' "$w"
}
# thl_load_start N secs: N busy loops (N = 1: cpu $THL_CPU, else cpu 0..N-1)
# under `timeout secs+30`; pids in $THL_PIDS; plus the phone-side temperature
# watchdog (same limit as the host, same time bound).
thl_load_start() {
	local n=$1 secs=$2 cpu=${THL_CPU:-4} cmd wd
	wd=$(thl_wd_script "$ABORT_C" $((secs + 30)) /sys/class/thermal "$THL_PIDS" 2)
	cmd="rm -f $THL_PIDS $THL_WDP; n=$n; if [ \$n = 1 ]; then set -- $cpu; else set -- \$(seq 0 \$((n - 1))); fi; for c in \"\$@\"; do nohup timeout $((secs + 30)) taskset \$(printf %x \$((1 << c))) sh -c 'while :; do :; done' > /dev/null 2>&1 & echo \$! >> $THL_PIDS; done; nohup sh -c '$wd' > /dev/null 2>&1 & echo \$! > $THL_WDP; echo started \$(wc -l < $THL_PIDS)"
	THL_LOAD_ON=1 THL_MAXSECS=$((secs + 30))
	doha_sh "$cmd"
}
# thl_load_stop: kill our busy loops and the watchdog by recorded pid, then
# check no loop is left (pkill pattern with [w] does not match its own cmdline,
# nor the adb shell's). THL_LOAD_ON is cleared only on LOAD_GONE; otherwise one
# retry, then say so: the phone-side watchdog/timeout still ends it. Returns 1
# when the stop is not confirmed.
thl_load_stop() {
	[ "$THL_LOAD_ON" = 1 ] || return 0
	local r try
	for try in 1 2; do
		r=$(AT=20 doha_sh "for p in \$(cat $THL_PIDS $THL_WDP 2>/dev/null); do kill \$p 2>/dev/null; done; pkill -f '[w]hile :; do' 2>/dev/null; sleep 1; pgrep -f '[w]hile :; do' > /dev/null 2>&1; if [ \$? = 1 ]; then rm -f $THL_PIDS $THL_WDP; echo LOAD_GONE; else echo LOAD_RUNNING; fi" 2>&1)
		case $r in *LOAD_GONE*) THL_LOAD_ON=0; echo "load stopped (confirmed gone)"; return 0 ;; esac
	done
	echo "load NOT confirmed stopped (adb gone or a loop survived): it may still be running; the phone-side watchdog and timeout end it within ${THL_MAXSECS} s" >&2
	return 1
}

# thl_sample stage: reads the phone, appends to thermal.tsv/raw.txt, sets
# SMAX_MC (hottest zone, mC) and SMAX_Z (its name) and SNUM (zones read).
thl_sample() {
	local stage=$1 raw t k a b c line sec=''
	t=$(( $(thl_now) - T0 )); SMAX_MC=-1 SMAX_Z='' SNUM=0
	if ! raw=$(doha_sh "$THL_READ") || [ -z "$raw" ]; then return 1; fi
	{ echo "## $t $stage"; grep -A200 '^== ' <<< "$raw"; } | doha_redact >> "$L/raw.txt"
	while IFS= read -r line; do
		case $line in
		'== '*) sec=1 ;;
		[TFGI]' '*)
			[ -z "$sec" ] || continue
			read -r k a b c <<< "$line"
			case $k in
			T) # zone type temp
				if [[ $c =~ ^-?[0-9]+$ ]]; then
					# #256: no octal reading of a leading zero; 19+ digits would not compare, count as hot
					if [[ ${c#-} =~ ^[0-9]{19,}$ ]]; then c=9999999999; else c=$(( ${c%%[0-9]*}$((10#${c#-})) )); fi
					[ "${c#-}" -lt 1000 ] && c=$((c * 1000)) # whole degrees -> mC
					SNUM=$((SNUM + 1))
					[ "$c" -gt "$SMAX_MC" ] && { SMAX_MC=$c; SMAX_Z="$a:$b"; }
					printf '%s\t%s\ttemp\t%s:%s\t%s\t-\n' "$t" "$stage" "$a" "$b" "$c" >> "$L/thermal.tsv"
				fi ;;
			F) printf '%s\t%s\tfreq\t%s\t%s\t-\n' "$t" "$stage" "$a" "${b:--}" >> "$L/thermal.tsv" ;;
			G) printf '%s\t%s\tfreq\t%s\t%s\t-\n' "$t" "$stage" "$a" "${b:--}" >> "$L/thermal.tsv" ;;
			I) read -r _ _ _ _ <<< "$line"; local u tm; read -r _ _ u tm <<< "$line"
				printf '%s\t%s\tidle\t%s\t%s\t%s\n' "$t" "$stage" "$a" "${u:--}" "${tm:--}" >> "$L/thermal.tsv" ;;
			esac ;;
		esac
	done <<< "$raw"
	return 0
}

# thl_stage name secs nload: runs one stage; returns 1 on abort/unreadable.
thl_stage() {
	local name=$1 secs=$2 nload=$3 s0 el bad=0 smax=-1 sz='' sm
	echo ">>> stage $name: ${secs} s, load=$nload loop(s), limit ${ABORT_C} C"
	if [ "$nload" -gt 0 ]; then
		# the stage must start cool: a quick read first
		thl_sample "$name-pre" || { doha_fail "thermal load: no sample before stage $name (adb answers nothing)"; return 1; }
		if [ "$SNUM" = 0 ]; then doha_fail "thermal load: no thermal zone gives a number: the $ABORT_C C abort could not work, load not started"; return 1; fi
		if [ "$SMAX_MC" -ge $((START_C * 1000)) ]; then
			doha_fail "thermal load: $SMAX_Z reads $((SMAX_MC / 1000)) C >= start limit $START_C C: not starting stage $name, let it cool"; return 1
		fi
		thl_load_start "$nload" "$secs" || { thl_load_stop; doha_fail "thermal load: could not start the load"; return 1; }
	fi
	s0=$(thl_now)
	while :; do
		if thl_sample "$name" && [ "$SNUM" -gt 0 ]; then
			bad=0
			[ "$SMAX_MC" -gt "$smax" ] && { smax=$SMAX_MC; sz=$SMAX_Z; }
			if [ "$SMAX_MC" -ge $((ABORT_C * 1000)) ]; then
				if thl_load_stop; then sm="load killed"; else sm="load NOT confirmed stopped"; fi
				doha_fail "thermal load: ABORT in stage $name: $SMAX_Z reads $((SMAX_MC / 1000)).$(( (SMAX_MC % 1000) / 100 )) C >= $ABORT_C C, $sm"
				return 1
			fi
		else
			bad=$((bad + 1))
			echo "unreadable sample ($bad in a row)"
			if [ "$bad" -ge 3 ] && [ "$nload" -gt 0 ]; then
				if thl_load_stop; then sm="load killed"; else sm="load NOT confirmed stopped"; fi
				doha_fail "thermal load: ABORT in stage $name: 3 unreadable samples in a row, temperature not watched, $sm"
				return 1
			fi
		fi
		el=$(( $(thl_now) - s0 ))
		[ "$el" -ge "$secs" ] && break
		thl_sleep "$IV"
	done
	thl_load_stop
	if [ "$smax" -lt 0 ]; then
		doha_fail "thermal load: stage $name read no temperature at all: cannot call it below ${ABORT_C} C"
		return 1
	fi
	echo "stage $name done: hottest $sz $((smax / 1000)).$(( (smax % 1000) / 100 )) C"
	STAGE_MAX="$STAGE_MAX $name=$((smax / 1000))C"
	return 0
}

thl_run() {
	local run=$1 n
	ABORT_C=${THL_ABORT_C:-60}; START_C=${THL_START_C:-50}; IV=${THL_INTERVAL:-5}
	local ti=${THL_IDLE:-120} to=${THL_ONE:-180} ta=${THL_ALL:-180}
	# #256: ABORT_C goes into the phone's 32-bit sh as `@L@000` (08 is a bad octal there, so the
	# watchdog would never fire; 0 would kill at once), so whole numbers of at most 8 digits
	# without a leading zero; ABORT_C 1..60
	local v
	for v in ABORT_C START_C IV ti to ta; do
		case ${!v} in ''|*[!0-9]*|0?*|?????????*) echo "limits and times must be whole numbers of at most 8 digits without a leading zero ($v='${!v}')" >&2; return 2 ;; esac
	done
	[ "$ABORT_C" -ge 1 ] || { echo "THL_ABORT_C must be at least 1" >&2; return 2; }
	case ${THL_CPU:-4} in ''|*[!0-9]*|0?*|???*) echo "THL_CPU='${THL_CPU}' must be a cpu number 0..30 without a leading zero" >&2; return 2 ;; esac
	[ "${THL_CPU:-4}" -le 30 ] || { echo "THL_CPU='${THL_CPU}' must be a cpu number 0..30 (1 << 31 is negative in the phone's 32-bit sh)" >&2; return 2; }
	[ "$ABORT_C" -le 60 ] || { echo "THL_ABORT_C=$ABORT_C: the limit can only be lowered, never above 60 C" >&2; return 2; }
	[ "$IV" -ge 1 ] || { echo "THL_INTERVAL must be at least 1" >&2; return 2; }
	doha_guard || return 2
	L=$(doha_logdir "$run") || return 2
	STAGE_MAX=''
	printf 'uptime\tstage\tkind\tname\tv1\tv2\n' > "$L/thermal.tsv"; : > "$L/raw.txt"
	trap 'thl_load_stop; exit 130' INT TERM HUP
	trap 'thl_load_stop' EXIT
	T0=$(thl_now)
	echo "read-only apart from its own busy loops. Hard abort at ${ABORT_C} C, samples every ${IV} s, log $L"
	doha_root > /dev/null 2>&1 || echo "no adb root: genpd and qcom_stats (debugfs) may be unreadable"
	doha_sh 'mountpoint -q /sys/kernel/debug || mount -t debugfs debugfs /sys/kernel/debug; input keyevent KEYCODE_WAKEUP' > /dev/null 2>&1
	n=$(doha_sh 'ls -d /sys/devices/system/cpu/cpu[0-9]* | wc -l' | tail -1)
	[[ $n =~ ^[1-9][0-9]?$ ]] && [ "$n" -le 31 ] || n=8	# #256: the phone shifts 1 << cpu in 32 bits
	if thl_stage idle "$ti" 0 && thl_stage one "$to" 1 && thl_stage all "$ta" "$n"; then
		doha_pass "thermal load: 3 stages finished below ${ABORT_C} C (hottest per stage:$STAGE_MAX)"
	fi
	thl_load_stop
	trap - EXIT INT TERM HUP
	echo "log $L/thermal.tsv, $L/raw.txt"
	[ "$DOHA_FAIL" = 0 ]
}

# ---- selftest ---------------------------------------------------------------
# Fake state files in the fake's dir: serial; temp (mC of the hot zone);
# nokill (stop answers LOAD_RUNNING); hot_after N (reads after which the hot zone reads hot_temp); noread (zones
# give nothing); gone (adb answers nothing); cold_all (all zones 25000).
thl_fake() {
	local d=$1; mkdir -p "$d/bin"; echo TESTUNIT01 > "$d/serial"; echo 45000 > "$d/temp"; echo 0 > "$d/reads"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; root|wait-for-device) exit 0 ;; shell) shift ;; *) exit 0 ;; esac
case "$*" in
*"timeout "*taskset*) echo "started 1" ;;
*LOAD_GONE*) [ -e "$d/gone" ] && exit 1; if [ -e "$d/nokill" ]; then echo LOAD_RUNNING; else echo LOAD_GONE; fi ;;
*thermal_zone*)
	[ -e "$d/gone" ] && exit 1
	n=$(( $(cat "$d/reads") + 1 )); echo "$n" > "$d/reads"
	t=$(cat "$d/temp"); [ -e "$d/hot_after" ] && [ "$n" -gt "$(cat "$d/hot_after")" ] && t=$(cat "$d/hot_temp")
	if [ -e "$d/noread" ]; then echo "T thermal_zone0 cpu-0-0-usr"; else
	echo "T thermal_zone0 cpu-0-0-usr 31000"; echo "T thermal_zone1 gpu-usr $t"; echo "T thermal_zone2 skin 30"; fi
	echo "F policy0 1804800"; echo "F policy4 2208000"; echo "G 5900000.gpu 650000000"
	echo "I cpu0/state0:WFI 120 5000"; echo "I cpu4/state1:cpu-pc 7 900"
	echo "== genpd"; echo "domain status"; echo "== qcom_stats"; echo "-- /sys/kernel/debug/qcom_stats/ddr"; echo "count: 3" ;;
*seq*|*"ls -d"*) echo 8 ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
thl_selftest() {
	local t oldpath=$PATH out; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0; thl_fake "$t"; PATH=$t/bin:$PATH
	THL_FAKECLOCK=0; export DOHA_LOGS=$t/logs DOHA_ROOT_SLEEP=0; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL THL_ABORT_C THL_START_C
	export THL_IDLE=10 THL_ONE=10 THL_ALL=10 THL_INTERVAL=5
	go() { # name; state files prepared by the caller
		: > "$t/log"; echo 0 > "$t/reads"
		out=$( DOHA_PASS=0 DOHA_FAIL=0; thl_run "$1"; echo "rc=$?" ); }
	has() { echo "$out" | grep -qE "$1" && echo ok || echo no; }
	cnt() { grep -cE "$1" "$t/log"; }
	# 1: cool run passes, 3 stages, load started twice and stopped twice
	go ok1
	doha_expect pass_rc "$(has 'rc=0')" ok
	doha_expect pass_line "$(has '^PASS thermal load: 3 stages finished below 60 C')" ok
	doha_expect pass_two_loads "$(cnt 'timeout .*taskset')" 2
	doha_expect pass_loads_stopped "$(cnt 'LOAD_GONE')" 2
	doha_expect watchdog_started "$(cnt 'nohup sh -c .end=.*lim|nohup sh -c .end=.*thermal_zone\*/temp.*-ge 60000')" 2
	doha_expect watchdog_limit "$(grep -c -- '-ge 60000' "$t/log" | awk '{print ($1>0)}')" 1
	doha_expect stop_by_pidfile_no_selfmatch "$(grep LOAD_GONE "$t/log" | grep -c 'while :; do')" 0
	doha_expect stop_pattern_bracket "$(grep LOAD_GONE "$t/log" | grep -c "pkill -f '\[w\]hile")" 2
	doha_expect load_bounded "$(grep 'taskset' "$t/log" | grep -c 'timeout 40 taskset')" 2
	doha_expect tsv_temp "$(grep -c "temp.thermal_zone1:gpu-usr.45000" "$t/logs/ok1/thermal.tsv" | awk '{print ($1>0)}')" 1
	doha_expect tsv_whole_degrees "$(grep -c "temp.thermal_zone2:skin.30000" "$t/logs/ok1/thermal.tsv" | awk '{print ($1>0)}')" 1
	doha_expect tsv_freq "$(grep -c 'freq.policy4.2208000' "$t/logs/ok1/thermal.tsv" | awk '{print ($1>0)}')" 1
	doha_expect tsv_devfreq "$(grep -c 'freq.5900000.gpu.650000000' "$t/logs/ok1/thermal.tsv" | awk '{print ($1>0)}')" 1
	doha_expect tsv_idle "$(grep -c 'idle.cpu0/state0:WFI.120.5000' "$t/logs/ok1/thermal.tsv" | awk '{print ($1>0)}')" 1
	doha_expect raw_genpd "$(grep -c 'domain status' "$t/logs/ok1/raw.txt" | awk '{print ($1>0)}')" 1
	doha_expect raw_qcom_stats "$(grep -c 'qcom_stats/ddr' "$t/logs/ok1/raw.txt" | awk '{print ($1>0)}')" 1
	# 2: a zone reaches 60 C during load: abort, load killed, exit 1
	echo 5 > "$t/hot_after"; echo 60000 > "$t/hot_temp"; THL_FAKECLOCK=0
	go hot1
	doha_expect abort_rc "$(has 'rc=1')" ok
	doha_expect abort_line "$(has '^FAIL thermal load: ABORT in stage one: thermal_zone1:gpu-usr reads 60.0 C >= 60 C, load killed')" ok
	doha_expect abort_kills_load "$(cnt 'LOAD_GONE')" 1
	doha_expect abort_no_pass "$(echo "$out" | grep -c '^PASS')" 0
	doha_expect abort_no_second_stage "$(cnt 'timeout .*taskset')" 1
	# 59.9 C does not abort (the next stage then refuses to start while hot: start limit)
	echo 59900 > "$t/hot_temp"; THL_FAKECLOCK=0; go hot2
	doha_expect below_limit_no_abort "$(has 'ABORT')" no
	doha_expect below_limit_stage_done "$(has 'stage one done: hottest thermal_zone1:gpu-usr 59.9 C')" ok
	# 3: already hot before the load: refuse to start it
	rm "$t/hot_after"; echo 52000 > "$t/temp"; THL_FAKECLOCK=0; go warm1
	doha_expect warm_refuses "$(has 'FAIL thermal load: .*52 C >= start limit 50 C: not starting stage one')" ok
	doha_expect warm_no_load "$(cnt 'timeout .*taskset')" 0
	echo 45000 > "$t/temp"
	# 4: temperatures unreadable: no load at all
	touch "$t/noread"; THL_FAKECLOCK=0; go nr1
	doha_expect noread_refuses "$(has 'FAIL thermal load: stage idle read no temperature at all')" ok
	doha_expect noread_idle_no_pass "$(echo "$out" | grep -c '^PASS')" 0
	doha_expect noread_rc1 "$(has 'rc=1')" ok
	doha_expect noread_no_load "$(cnt 'timeout .*taskset')" 0
	rm "$t/noread"
	# 5: lowered limit works, raising above 60 is refused
	THL_ABORT_C=40 THL_FAKECLOCK=0 go low1
	doha_expect lowered_limit_aborts "$(has 'ABORT in stage idle: .* >= 40 C')" ok
	out=$( THL_ABORT_C=70 thl_run raise1 2>&1; echo "rc=$?" )
	doha_expect raise_refused "$(has 'never above 60 C')" ok; doha_expect raise_rc2 "$(has 'rc=2')" ok
	# 6: stop not confirmed (loop survives / adb gone): flag stays, says so, retries
	echo 5 > "$t/hot_after"; echo 60000 > "$t/hot_temp"; touch "$t/nokill"; THL_FAKECLOCK=0
	go nk1
	doha_expect nokill_says_not_stopped "$(has 'ABORT in stage one: .*load NOT confirmed stopped')" ok
	doha_expect nokill_not_claimed_killed "$(has 'load killed')" no
	doha_expect nokill_retries "$(cnt 'LOAD_GONE' | awk '{print ($1>=2)}')" 1
	doha_expect nokill_final_stop_retried "$(cnt 'LOAD_GONE' | awk '{print ($1>=4)}')" 1
	rm "$t/nokill" "$t/hot_after"; THL_FAKECLOCK=0
	# 6b: phone-side watchdog script against fake sysfs (real sh)
	local z="$t/zones" pf="$t/pids" sp
	mkdir -p "$z/thermal_zone0" "$z/thermal_zone1"; echo 30000 > "$z/thermal_zone0/temp"
	wdrun() { # temp_file_content secs: returns after the watchdog ended
		echo "$1" > "$z/thermal_zone1/temp"; sleep 30 & sp=$!; echo "$sp" > "$pf"
		sh -c "$(thl_wd_script 60 "$2" "$z" "$pf" 1)" & wdp=$!; }
	wdrun 61000 20; sleep 2.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_kills_hot_mC "$r" killed; kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null
	wdrun 61 20; sleep 2.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_kills_whole_degrees "$r" killed; kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null
	wdrun 59900 20; sleep 2.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_spares_below_limit "$r" alive; kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null
	wdrun 40000 2; sleep 4.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_time_bound_kills "$r" killed; kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null
	wdrun xyz 20; sleep 2.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_one_bad_zone_skipped "$r" alive; kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null
	# no zone readable in a pass: fail closed, kill and log
	rm -f "$pf.log"; echo xyz > "$z/thermal_zone0/temp"; wdrun xyz 20; sleep 2.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_all_unreadable_kills "$r" killed
	doha_expect watchdog_all_unreadable_logged "$(grep -c 'no readable thermal zone' "$pf.log" 2>/dev/null)" 1
	kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null; echo 30000 > "$z/thermal_zone0/temp"
	rm -f "$pf.log"; wdrun 30000 20; rm -f "$z"/thermal_zone*/temp; sleep 2.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_no_zone_files_kills "$r" killed; kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null
	echo 30000 > "$z/thermal_zone0/temp"
	# #256: values the phone's 32-bit sh would wrap or read as octal. 10+ digits and 0-padded
	# degrees (085 = 85 C) must kill; a zero-padded value below the limit must not
	wdrun 4294967295 20; sleep 2.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_kills_wrapping_10_digits "$r" killed; kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null
	wdrun 0085 20; sleep 2.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_kills_zero_padded_hot "$r" killed; kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null
	wdrun 0045 20; sleep 2.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_spares_zero_padded_cool "$r" alive; kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null
	wdrun 0 20; sleep 2.5; kill -0 "$sp" 2>/dev/null && r=alive || r=killed
	doha_expect watchdog_zero_reading_ok "$r" alive; kill "$sp" "$wdp" 2>/dev/null; wait 2>/dev/null
	# #256: bad limits and times refuse before any phone contact
	for v in THL_ABORT_C=08 THL_ABORT_C=0 THL_ABORT_C=3000000000 THL_START_C=050 THL_IDLE=123456789 THL_CPU=31 THL_CPU=32 THL_CPU=04 THL_CPU=x; do
		: > "$t/log"; out=$( export "$v"; thl_run "num_${v%%=*}" 2>&1; echo "rc=$?" )
		doha_expect "num_${v}_rc" "$(has 'rc=2')" ok
		doha_expect "num_${v}_no_adb" "$(wc -c < "$t/log" | tr -d ' ')" 0
	done
	# 6c: INT/TERM/HUP mid-load (started with INT/HUP ignored, like nohup/&):
	# the script must kill the load (stop command reaches the phone) and exit
	local sig pid i rc
	for sig in INT TERM HUP; do
		: > "$t/log"; echo 0 > "$t/reads"
		env -u THL_FAKECLOCK THL_IDLE=0 THL_ONE=20 THL_INTERVAL=1 bash -c 'trap "" INT HUP; exec bash "$0" run "$1"' "$0" "sig$sig" > "$t/sig.out" 2>&1 &
		pid=$!
		for i in $(seq 100); do grep -q taskset "$t/log" && break; sleep 0.1; done
		kill -$sig "$pid" 2>/dev/null; wait "$pid"; rc=$?
		doha_expect "sig_${sig}_load_started" "$(cnt 'taskset' | awk '{print ($1>0)}')" 1
		doha_expect "sig_${sig}_stop_sent" "$(cnt 'LOAD_GONE' | awk '{print ($1>0)}')" 1
		doha_expect "sig_${sig}_exits_early" "$([ "$rc" != 0 ] && echo ok)" ok
	done
	# 7: bad arguments and the guard
	out=$( THL_INTERVAL=0 thl_run bad1 2>&1; echo "rc=$?" ); doha_expect interval0_rc2 "$(has 'rc=2')" ok
	out=$( THL_IDLE=x thl_run bad2 2>&1; echo "rc=$?" ); doha_expect nonnumeric_rc2 "$(has 'rc=2')" ok
	# 8: never writes thermal/cpufreq/devfreq nodes; only expected command kinds
	grep -E '(>|tee) */sys/(class/(thermal|devfreq)|devices/system/cpu)|setprop|svc |settings put' "$t/log" > "$t/bad" || true
	doha_expect never_writes_nodes "$([ -s "$t/bad" ] && head -3 "$t/bad" || echo clean)" clean
	PATH=$oldpath; unset THL_FAKECLOCK
	doha_refusal_case thermal-load-check.sh "$0" run selftestrun
	rm -rf "$t"; doha_summary "thermal-load-check.sh selftest"
}

case ${1:-} in
selftest) thl_selftest; exit $? ;;
run) [ -n "${2:-}" ] || { echo "usage: $0 run <runname>" >&2; exit 2; }
	thl_run "$2"; exit $? ;;
*) echo "usage: $0 run <runname> | selftest" >&2; exit 2 ;;
esac
