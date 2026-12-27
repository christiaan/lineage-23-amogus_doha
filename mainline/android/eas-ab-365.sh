#!/bin/bash
# EAS on/off battery A/B on the phone (Forgejo #365, part of #302/#87).
#
#   mainline/android/eas-ab-365.sh <runname> [minutes-per-window]   (default 20)
#   mainline/android/eas-ab-365.sh selftest                         (fake adb, no phone)
#
# Runs on a phone that is UNPLUGGED (refused otherwise): two equal windows
# with the same light load (a ~100 ms busy loop every second, taskset to the
# little cluster), window "on" with /proc/sys/kernel/sched_energy_aware=1,
# window "off" with 0. ORDER=off,on swaps the windows. At each window edge it
# records charge_counter, capacity, charger state and cpufreq time_in_state
# per policy into $DOHA_LOGS/<runname>/. Every minute (POLL secs) it also
# checks that nothing got plugged in. The original sysctl value is restored,
# and the load stopped, in a trap on every exit (EXIT, TERM, INT, HUP).
# Ends with ONE line starting "VERDICT:":
#   "EAS saves X uAh/h" | "EAS COSTS X uAh/h" | NO MEASURABLE DIFFERENCE | UNRELIABLE
#   | INCONCLUSIVE
# Exit codes: 0 verdict given, 1 FAIL (could not set the sysctl), 2 refused or
# UNRELIABLE, 3 INCONCLUSIVE (a reading was unreadable or empty: adb drop, no
# root, no gauge), 4 cleanup failed (sysctl NOT RESTORED or load NOT STOPPED).
# Precedence when several apply: 4 over 1 over 2 over 3. The phone-side load
# also ends by itself (toybox timeout) if adb drops or this script is SIGKILLed.
# Needs adb root (writing the sysctl). Only the test unit is driven.
set -u
. "$(dirname "$0")/lib/doha-test.sh"

DESIGN_MAH=4000
SYSCTL=/proc/sys/kernel/sched_energy_aware
PIDF=/data/local/tmp/eas-ab.pid
LOAD_MARK=eas-ab-load   # in the load's own command line; stop matches on it

# Stop the load: kill the pidfile's pid (only if its cmdline carries the marker,
# a stale pid may be reused), kill any other process with the marker (matched
# on /proc/*/cmdline, never pkill; the marker is built from two pieces here so
# this shell does not match itself), retry 5x, verify nothing is left. The
# pidfile is removed only when the load is gone.
STOP_CMD=': stopload; f=PIDFILE; m=eas-ab-"load"
scan() { for p in /proc/[0-9]*; do n=${p#/proc/}; [ "$n" = $$ ] && continue
 case "$(tr "\0" " " < $p/cmdline 2>/dev/null)" in *$m*) echo $n ;; esac; done; }
for t in 1 2 3 4 5; do
 pid=; [ -r $f ] && pid=$(cat $f)
 case $pid in ""|*[!0-9]*) pid= ;; esac
 [ -n "$pid" ] && case "$(tr "\0" " " < /proc/$pid/cmdline 2>/dev/null)" in *$m*) kill $pid 2>/dev/null ;; esac
 for n in $(scan); do kill $n 2>/dev/null; done
 sleep 1
 [ -z "$(scan)" ] && break
done
if [ -z "$(scan)" ]; then rm -f $f; echo EAS_LOAD_STOPPED; else echo EAS_LOAD_ALIVE; fi'
STOP_CMD=${STOP_CMD//PIDFILE/$PIDF}

# ---- phone commands (the fake adb of the selftest matches the ": tag;") ---
# One battery reading: key=value on one line. The charger state is "any
# power_supply that is not the Battery and has online=1" (pmi632-charger,
# usb, tcpm-source-psy-... on p1222d).
GAUGE_CMD=': gauge; b=; pl=0; for p in /sys/class/power_supply/*; do
 if [ "$(cat $p/type 2>/dev/null)" = Battery ]; then b=$p
 elif [ "$(cat $p/online 2>/dev/null)" = 1 ]; then pl=1; fi; done
 read u _ < /proc/uptime
 echo "cc=$(cat $b/charge_counter 2>/dev/null) cap=$(cat $b/capacity 2>/dev/null) status=$(cat $b/status 2>/dev/null) plugged=$pl up=${u%.*}"'
POLL_CMD=': poll; b=; pl=0; for p in /sys/class/power_supply/*; do
 if [ "$(cat $p/type 2>/dev/null)" = Battery ]; then b=$p
 elif [ "$(cat $p/online 2>/dev/null)" = 1 ]; then pl=1; fi; done
 echo "status=$(cat $b/status 2>/dev/null) plugged=$pl"'
TIS_CMD=': tis; for p in /sys/devices/system/cpu/cpufreq/policy*; do echo "== ${p##*/}"; cat $p/stats/time_in_state; done'
TOPO_CMD=': topo; for p in /sys/devices/system/cpu/cpufreq/policy*; do echo "${p##*/} $(cat $p/related_cpus) max $(cat $p/cpuinfo_max_freq)"; done'

# kv key line: value of key= in a "k=v k=v" line.
kv() { printf '%s\n' "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1; }

# ---- verdict -----------------------------------------------------------------
# eas_verdict dir: reads dir/{on,off}-{start,end}.txt (one GAUGE line each) and
# dir/blips.txt (one line per charger blip seen by the poll). Same rules and
# error bars as sleep-check.sh btcompare's verdict() (#334 item 5), which is
# not callable from here (it lives in a script that runs on source): equal
# windows within 5 %, charge_counter must not rise or jump (charger blip or
# gauge reset), counter and capacity must agree within 5 steps (1 step =
# DESIGN/100 mAh), each reading +-CC_ERR mAh (default 1.5), the difference
# +-2x that. Prints the table and ONE "VERDICT:" line; exit 2 = UNRELIABLE.
eas_verdict() {
	local d=$1 x t r
	if [ -s "$d/blips.txt" ]; then
		echo "VERDICT: UNRELIABLE, charger or non-Discharging state seen during the run ($(head -1 "$d/blips.txt")); rerun"; return 2
	fi
	for x in on off; do for t in start end; do
		[ -s "$d/$x-$t.txt" ] || { echo "VERDICT: INCONCLUSIVE, no reading in $d/$x-$t.txt (adb drop?); rerun"; return 3; }
	done; done
	for x in on off; do for t in start end; do
		r=$(cat "$d/$x-$t.txt")
		# "-" stands for an empty field so awk's columns stay in place
		printf '%s %s %s %s %s\n' "$(kv up "$r")" "$(kv cc "$r")" "$(kv cap "$r")" "$(kv plugged "$r")" "$(kv status "$r")" | sed 's/^ /- /; :a; s/  / - /; ta; s/ $/ -/'
	done; done | awk -v err="${CC_ERR:-1.5}" -v design=$DESIGN_MAH '
	function nz(v) { return v == "-" ? "" : v }
	{ i = NR; up[i] = nz($1); cc[i] = nz($2); cap[i] = nz($3); pl[i] = nz($4); st[i] = nz($5) }
	function bad(m) { print "VERDICT: UNRELIABLE, " m "; rerun"; exit 2 }
	function num(v) { return v ~ /^-?[0-9]+$/ }
	END {
		# rows: 1 on-start, 2 on-end, 3 off-start, 4 off-end
		# UNRELIABLE (2) wins over INCONCLUSIVE (3): a charger seen at an edge
		# is reported even if another edge is unreadable.
		for (i = 1; i <= 4; i++) if (num(pl[i]) && st[i] != "" && (pl[i] != 0 || st[i] != "Discharging"))
			bad("charger or non-Discharging state at a window edge (" st[i] ", plugged " pl[i] ")")
		for (i = 1; i <= 4; i++) if (!num(up[i]) || !num(cc[i]) || !num(cap[i]) || !num(pl[i]) || st[i] == "") {
			print "VERDICT: INCONCLUSIVE, unreadable battery reading at window edge " i " (up=" up[i] " cc=" cc[i] " cap=" cap[i] " plugged=" pl[i] " status=" st[i] "): adb drop or no gauge; rerun"; exit 3 }
		lon = up[2] - up[1]; loff = up[4] - up[3]
		if (lon <= 0 || loff <= 0) { print "VERDICT: INCONCLUSIVE, empty window (uptime did not advance); rerun"; exit 3 }
		printf "EAS on : window %d s, charge_counter %d -> %d uAh, capacity %d -> %d %%\n", lon, cc[1], cc[2], cap[1], cap[2]
		printf "EAS off: window %d s, charge_counter %d -> %d uAh, capacity %d -> %d %%\n", loff, cc[3], cc[4], cap[3], cap[4]
		r = (lon > loff) ? lon / loff : loff / lon
		if (r > 1.05) bad(sprintf("the windows differ in length (%d s vs %d s, more than 5 %%)", lon, loff))
		if (cc[1] <= 0 || cc[2] <= 0 || cc[3] <= 0 || cc[4] <= 0) bad("no charge_counter on this image")
		step = design / 100
		on = (cc[1] - cc[2]) / 1000; off = (cc[3] - cc[4]) / 1000
		con = (cap[1] - cap[2]) * step; coff = (cap[3] - cap[4]) * step
		if (on < 0 || off < 0 || on > design || off > design || on - con > 5 * step || con - on > 5 * step || off - coff > 5 * step || coff - off > 5 * step)
			bad(sprintf("charge_counter went up or jumped (drained %.1f / %.1f mAh): charger blip or gauge reset in a window, or counter and capacity disagree by over 5 steps", on, off))
		e2 = 2 * err
		hon = on * 3600 / lon; hoff = off * 3600 / loff     # mAh per hour
		df = off - on                                        # >0: EAS off drained more
		printf "drain: EAS on %.1f mAh (%.1f mAh/h), EAS off %.1f mAh (%.1f mAh/h); suspend is not counted, the counter follows awake time\n", on, hon, off, hoff
		sv = (hoff - hon) * 1000
		if (df > e2) printf "VERDICT: EAS saves %.0f uAh/h (EAS off drained %.1f mAh more than on over %d s, error +-%.1f mAh)\n", sv, df, lon, e2
		else if (df < -e2) printf "VERDICT: EAS COSTS %.0f uAh/h (EAS on drained %.1f mAh more than off over %d s, error +-%.1f mAh)\n", -sv, -df, lon, e2
		else printf "VERDICT: NO MEASURABLE DIFFERENCE: off - on = %+.1f mAh, within +-%.1f mAh (%+.0f uAh/h); lengthen the windows\n", df, e2, sv
	}'
}

# ---- run ---------------------------------------------------------------------
ORIG= LOAD=0 SLEEPPID= LOADMAX=
stop_load() {
	[ "$LOAD" = 1 ] || return 0
	local i o
	for i in 1 2 3; do
		o=$(AT=30 doha_sh "$STOP_CMD" 2>&1)
		case $o in *EAS_LOAD_STOPPED*) LOAD=0; return 0 ;; esac
	done
	echo "NOT STOPPED: the CPU load may still run on the phone (pidfile $PIDF kept); its own limit ends it within ${LOADMAX:-?} s"
	return 4
}
# restore_sysctl: write ORIG back, retry, read it back; 4 = NOT RESTORED.
restore_sysctl() {
	local i now
	for i in 1 2 3 4; do
		AT=15 doha_sh "echo $ORIG > $SYSCTL" > /dev/null 2>&1
		now=$(AT=15 doha_sh cat $SYSCTL 2>&1 | tail -1 | tr -d ' ')
		if [ "$now" = "$ORIG" ]; then echo "restored $SYSCTL to $ORIG (now $now)"; return 0; fi
		sleep "${RETRY_SLEEP:-1}"
	done
	echo "NOT RESTORED: $SYSCTL should be $ORIG but reads '$now'; set it by hand (echo $ORIG > $SYSCTL)"
	return 4
}
cleanup() {
	local rc=$? r=0
	trap - EXIT
	trap '' TERM INT HUP     # a second signal must not cut the cleanup short
	[ -n "$SLEEPPID" ] && kill "$SLEEPPID" 2> /dev/null
	stop_load || r=4
	if [ -n "$ORIG" ]; then restore_sysctl || r=4; fi
	[ "$r" = 4 ] && rc=4     # a failed cleanup wins over every other result
	exit $rc
}
# nap secs: interruptible by the trap (a plain `sleep` defers it).
nap() { sleep "$1" & SLEEPPID=$!; wait $SLEEPPID 2> /dev/null; SLEEPPID=; }

# little cluster mask: the cpufreq policy with the lowest cpuinfo_max_freq.
little_mask() {
	doha_sh "$TOPO_CMD" | awk '/^policy/ { f = $NF; n = NF - 3
		if (best == "" || f < bf) { bf = f; m = 0; for (i = 2; i <= n + 1; i++) m += 2 ^ $i; best = $1 } }
		END { if (best != "") printf "%x\n", m }'
}

run() {
	local run=$1 min=${2:-20} dir order w val st g rb dl
	case $min in ''|*[!0-9]*) echo "minutes must be a whole number"; return 2 ;; esac
	local win=${WIN_SEC:-$((min * 60))} poll=${POLL:-60}
	order=${ORDER:-on,off}
	doha_root || { echo "INCONCLUSIVE: no adb root (needed to write $SYSCTL), or adb not answering"; return 3; }
	# Unplugged, Discharging: both required, before anything is changed.
	g=$(doha_sh "$POLL_CMD" | tail -1)
	case $(kv plugged "$g") in 0|1) ;; *) echo "INCONCLUSIVE: battery state unreadable ($g)"; return 3 ;; esac
	if [ "$(kv plugged "$g")" != 0 ] || [ "$(kv status "$g")" != Discharging ]; then
		echo "refusing: the phone must be unplugged and Discharging ($g)"; return 2
	fi
	local mask; mask=$(little_mask)
	[ -n "$mask" ] || { echo "INCONCLUSIVE: no cpufreq policy found for the little cluster (unreadable)"; return 3; }
	ORIG=$(doha_sh cat $SYSCTL | tail -1 | tr -d ' ')
	case $ORIG in 0|1) ;; *) echo "INCONCLUSIVE: $SYSCTL reads '$ORIG' (unreadable or unexpected); nothing changed"; ORIG=; return 3 ;; esac
	dir=$(doha_logdir "$run" ${FORCE:+-f}) || return 2
	: > "$dir/blips.txt"
	echo "eas-ab: two windows of $win s, order $order, load on cpus mask 0x$mask, original sysctl $ORIG, logs $dir"
	trap cleanup EXIT; trap 'exit 143' TERM; trap 'exit 130' INT HUP
	# Phone-side bound: toybox timeout ends the load after both windows plus a
	# margin, even if adb drops or this script is SIGKILLed. LOAD=1 is set
	# before the start command, so a signal in between still runs stop_load.
	LOADMAX=$(( 2 * (win + ${SETTLE:-1}) + 300 ))
	LOAD=1
	g=$(AT=30 doha_sh ": startload; : > $PIDF; nohup timeout -k 2 $LOADMAX taskset $mask sh -c ': $LOAD_MARK; while :; do i=0; while [ \$i -lt 4000 ]; do i=\$((i+1)); done; sleep 1; done' > /dev/null 2>&1 & echo \$! > $PIDF; echo EAS_LOAD_STARTED" 2>&1)
	case $g in *EAS_LOAD_STARTED*) ;; *) echo "INCONCLUSIVE: the CPU load did not start ($g)"; return 3 ;; esac
	for w in ${order//,/ }; do
		case $w in on) val=1 ;; off) val=0 ;; *) echo "bad ORDER '$order'"; return 2 ;; esac
		doha_sh "echo $val > $SYSCTL" > /dev/null
		rb=$(doha_sh cat $SYSCTL | tail -1 | tr -d ' ')
		case $rb in 0|1) ;; *) echo "INCONCLUSIVE: $SYSCTL reads '$rb' after setting $val"; return 3 ;; esac
		[ "$rb" = "$val" ] || { echo "FAIL: could not set $SYSCTL=$val (reads $rb)"; return 1; }
		nap "${SETTLE:-1}"
		doha_sh "$GAUGE_CMD" | tail -1 > "$dir/$w-start.txt"
		doha_sh "$TIS_CMD" > "$dir/$w-start-tis.txt"
		dl=$(( $(date +%s) + win ))
		while [ "$(date +%s)" -lt "$dl" ]; do
			nap "$(( dl - $(date +%s) < poll ? dl - $(date +%s) : poll ))"
			st=$(doha_sh "$POLL_CMD" | tail -1)
			if [ "$(kv plugged "$st")" != 0 ] || [ "$(kv status "$st")" != Discharging ]; then
				echo "$(date +%T) window $w: $st" >> "$dir/blips.txt"
			fi
		done
		doha_sh "$GAUGE_CMD" | tail -1 > "$dir/$w-end.txt"
		doha_sh "$TIS_CMD" > "$dir/$w-end-tis.txt"
		echo "window $w: $(cat "$dir/$w-start.txt") -> $(cat "$dir/$w-end.txt")"
	done
	stop_load || return 4
	eas_verdict "$dir" | tee "$dir/verdict.txt"
	rb=${PIPESTATUS[0]}
	return $rb
}

# ---- selftest ------------------------------------------------------------------
# Fake adb state in $d: sysctl (value), poll.flag (poll reports plugged),
# plugged (every reading plugged), gauge.N (the N-th GAUGE line), n (counter).
fake_eas_adb() {
	local d=$1; doha_fake_adb "$d"
	echo 1 > "$d/sysctl"
	mv "$d/bin/adb" "$d/bin/adb.base"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")")
a=("$@")
[ "$1" = -s ] && a=("${a[@]:2}")
if [ "${a[0]}" = shell ]; then
	c="${a[*]:1}"
	case $c in
	"echo "?" > /proc/sys/kernel/sched_energy_aware")
		nw=$(( $(cat "$d/nw" 2>/dev/null || echo 0) + 1 )); echo $nw > "$d/nw"
		for k in $(cat "$d/wfail" 2>/dev/null); do [ "$k" = $nw ] && exit 0; done   # write number $k is lost
		[ -e "$d/restoreslow" ] && [ $nw -ge 3 ] && sleep 2
		echo "$c" | awk '{print $2}' > "$d/sysctl"; echo "set $(cat "$d/sysctl")" >> "$d/log"; exit 0 ;;
	"cat /proc/sys/kernel/sched_energy_aware") [ -e "$d/sysctl_empty" ] || cat "$d/sysctl"; exit 0 ;;
	": poll;"*) np=$(( $(cat "$d/np" 2>/dev/null || echo 0) + 1 )); echo $np > "$d/np"
		# poll.flag: a blip from the 2nd poll on (the 1st is the pre-run check)
		if [ -e "$d/plugged" ] || { [ -e "$d/poll.flag" ] && [ $np -ge 2 ]; }; then echo "status=Charging plugged=1"; else echo "status=Discharging plugged=0"; fi; exit 0 ;;
	": gauge;"*) n=$(( $(cat "$d/n" 2>/dev/null || echo 0) + 1 )); echo $n > "$d/n"
		if [ -e "$d/gauge.$n" ]; then cat "$d/gauge.$n"; else
			case $n in 1) cc=3000000 up=1000 ;; 2) cc=2940000 up=1004 ;; 3) cc=2940000 up=1005 ;; *) cc=2880000 up=1009 ;; esac
			echo "cc=$cc cap=75 status=Discharging plugged=0 up=$up"; fi; exit 0 ;;
	": tis;"*) printf '== policy0\n300000 100\n== policy4\n300000 50\n'; exit 0 ;;
	": topo;"*) [ -e "$d/notopo" ] && exit 0; printf 'policy0 0 1 2 3 max 1804800\npolicy4 4 5 6 7 max 2016000\n'; exit 0 ;;
	": startload;"*) echo "load: $c" >> "$d/log"; touch "$d/starting"
		[ -e "$d/startslow" ] && sleep 2
		touch "$d/load" "$d/pidf"; echo EAS_LOAD_STARTED; exit 0 ;;
	": stopload;"*) echo "stopcall" >> "$d/log"; touch "$d/stopping"
		[ -e "$d/stopslow" ] && sleep 2
		n=$(cat "$d/stopfail" 2>/dev/null || echo 0)
		if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$d/stopfail"; echo EAS_LOAD_ALIVE; exit 0; fi
		echo "killed" >> "$d/log"; rm -f "$d/load" "$d/pidf"; echo EAS_LOAD_STOPPED; exit 0 ;;
	esac
fi
exec "$d/bin/adb.base" "$@"
FAKE
	chmod +x "$d/bin/adb"
}
selftest() {
	local t out rc pid i; t=$(mktemp -d) || return 1; DOHA_PASS=0 DOHA_FAIL=0
	trap "rm -rf '$t'" EXIT; trap 'exit 143' TERM; trap 'exit 130' INT HUP
	local self; self=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
	fake_eas_adb "$t"
	local env=(env DOHA_LOGS="$t/logs" DOHA_ROOT_SLEEP=0 WIN_SEC=2 POLL=1 SETTLE=0 PATH="$t/bin:$PATH")
	# wait_pid pid secs: bounded wait for a background job we started (kill -9 after).
	wait_pid() { local k; for k in $(seq 1 $(( $2 * 10 ))); do kill -0 "$1" 2> /dev/null || break; sleep 0.1; done
		kill -0 "$1" 2> /dev/null && { kill -9 "$1" 2> /dev/null; echo "(timed out waiting for $1)"; }; wait "$1" 2> /dev/null; }
	reset() { rm -f "$t"/gauge.* "$t"/n "$t"/np "$t/plugged" "$t/poll.flag" "$t/load" "$t/pidf" "$t/nw" "$t/wfail" "$t/stopfail" "$t/stopslow" "$t/startslow" "$t/starting" "$t/stopping" "$t/restoreslow" "$t/sysctl_empty" "$t/notopo" "$t/uid"; echo "${1:-1}" > "$t/sysctl"; rm -rf "$t/logs"; : > "$t/log"; }

	# 1. good run: on drained 60 mAh, off 60 mAh -> windows 4 s, same drain? make off drain more
	reset; echo "cc=3000000 cap=75 status=Discharging plugged=0 up=1000" > "$t/gauge.1"
	echo "cc=2950000 cap=74 status=Discharging plugged=0 up=1004" > "$t/gauge.2"
	echo "cc=2950000 cap=74 status=Discharging plugged=0 up=1005" > "$t/gauge.3"
	echo "cc=2880000 cap=73 status=Discharging plugged=0 up=1009" > "$t/gauge.4"
	out=$("${env[@]}" bash "$self" good 2>&1); rc=$?
	doha_expect "good run exit 0" "$rc" 0
	printf '%s\n' "$out" | grep -q "^VERDICT: EAS saves 18000000 uAh/h" && doha_pass "good run: EAS saves (on drained 50 mAh, off 70 mAh in 4 s windows)" || { doha_fail "good run verdict"; printf '%s\n' "$out" | tail -4; }
	doha_expect "good run restored sysctl" "$(cat "$t/sysctl")" 1
	[ -s "$t/logs/good/on-start-tis.txt" ] && doha_pass "time_in_state saved" || doha_fail "time_in_state not saved"
	grep -q "load: .*taskset f " "$t/log" && doha_pass "load pinned to little mask f" || { doha_fail "taskset mask"; grep load "$t/log"; }
	[ ! -e "$t/load" ] && doha_pass "load stopped" || doha_fail "load still running"

	# 2. no difference
	reset; echo "cc=2950000 cap=74 status=Discharging plugged=0 up=1004" > "$t/gauge.2"
	echo "cc=2950000 cap=74 status=Discharging plugged=0 up=1005" > "$t/gauge.3"
	echo "cc=2900000 cap=73 status=Discharging plugged=0 up=1009" > "$t/gauge.4"
	echo "cc=3000000 cap=75 status=Discharging plugged=0 up=1000" > "$t/gauge.1"
	out=$("${env[@]}" bash "$self" same 2>&1)
	printf '%s\n' "$out" | grep -q "^VERDICT: NO MEASURABLE" && doha_pass "equal drain: no measurable difference" || { doha_fail "equal drain"; printf '%s\n' "$out" | tail -3; }

	# 3. charger blip: polled
	reset; : > "$t/n"; touch "$t/poll.flag"
	out=$("${env[@]}" bash "$self" blip 2>&1); rc=$?
	printf '%s\n' "$out" | grep -q "^VERDICT: UNRELIABLE, charger" && doha_pass "poll blip -> UNRELIABLE" || { doha_fail "poll blip"; printf '%s\n' "$out" | tail -3; }
	doha_expect "blip run restored sysctl" "$(cat "$t/sysctl")" 1
	# 3b. counter rose in a window
	reset; echo "cc=3000000 cap=75 status=Discharging plugged=0 up=1000" > "$t/gauge.1"
	echo "cc=3100000 cap=77 status=Discharging plugged=0 up=1004" > "$t/gauge.2"
	out=$("${env[@]}" bash "$self" rose 2>&1)
	printf '%s\n' "$out" | grep -q "^VERDICT: UNRELIABLE, charge_counter went up" && doha_pass "counter rose -> UNRELIABLE" || { doha_fail "counter rose"; printf '%s\n' "$out" | tail -3; }
	# 3c. unequal windows
	reset; echo "cc=2900000 cap=73 status=Discharging plugged=0 up=1020" > "$t/gauge.4"
	out=$("${env[@]}" bash "$self" unequal 2>&1)
	printf '%s\n' "$out" | grep -q "^VERDICT: UNRELIABLE, the windows differ" && doha_pass "unequal windows -> UNRELIABLE" || { doha_fail "unequal"; printf '%s\n' "$out" | tail -3; }

	# 4. plugged -> refused, nothing changed
	reset 1; touch "$t/plugged"
	out=$("${env[@]}" bash "$self" plug 2>&1); rc=$?
	[ "$rc" != 0 ] && printf '%s\n' "$out" | grep -q "^refusing: the phone must be unplugged" && doha_pass "plugged -> refused" || { doha_fail "plugged not refused (rc $rc)"; printf '%s\n' "$out" | tail -3; }
	! grep -q "^set \|taskset" "$t/log" && doha_pass "plugged: sysctl and load untouched" || doha_fail "plugged: phone was changed"

	# 5. SIGTERM during window 2 restores the sysctl
	reset 1
	env DOHA_LOGS="$t/logs" DOHA_ROOT_SLEEP=0 WIN_SEC=30 POLL=1 SETTLE=0 RETRY_SLEEP=0 PATH="$t/bin:$PATH" bash "$self" term > "$t/term.out" 2>&1 &
	pid=$!
	for i in $(seq 1 50); do [ "$(cat "$t/sysctl")" = 1 ] && [ -e "$t/load" ] && break; sleep 0.2; done
	sleep 0.5
	# move into window "off" by flipping order: use ORDER=off first instead
	kill -TERM $pid; wait_pid $pid 20
	doha_expect "SIGTERM (window on) leaves sysctl at original" "$(cat "$t/sysctl")" 1
	reset 1
	env ORDER=on,off DOHA_LOGS="$t/logs" DOHA_ROOT_SLEEP=0 WIN_SEC=2 POLL=1 SETTLE=0 PATH="$t/bin:$PATH" bash "$self" term2 > "$t/term.out" 2>&1 &
	pid=$!
	for i in $(seq 1 100); do [ "$(cat "$t/sysctl")" = 0 ] && break; sleep 0.05; done
	doha_expect "sysctl is 0 in the off window" "$(cat "$t/sysctl")" 0
	kill -TERM $pid; wait_pid $pid 20
	doha_expect "SIGTERM in the off window restores sysctl 1" "$(cat "$t/sysctl")" 1
	[ ! -e "$t/load" ] && doha_pass "SIGTERM stopped the load" || doha_fail "load left running"

	# 7. phone-side bound: the load runs under toybox timeout, longer than both windows
	reset; "${env[@]}" bash "$self" bound > /dev/null 2>&1
	grep -q "timeout -k 2 30[0-9] taskset" "$t/log" && doha_pass "load is wrapped in timeout -k 2 (2*(2+0)+300 s) on the phone" || { doha_fail "no phone-side timeout"; grep load "$t/log"; }
	grep -q "eas-ab-load" "$t/log" && doha_pass "load carries its marker" || doha_fail "no marker in the load command"

	# 8. load start in flight when SIGTERM arrives: LOAD=1 was set first, so stop still runs
	reset 1; touch "$t/startslow"
	env DOHA_LOGS="$t/logs" DOHA_ROOT_SLEEP=0 WIN_SEC=30 POLL=1 SETTLE=0 RETRY_SLEEP=0 PATH="$t/bin:$PATH" bash "$self" mid > "$t/mid.out" 2>&1 &
	pid=$!
	for i in $(seq 1 100); do [ -e "$t/starting" ] && break; sleep 0.05; done
	kill -TERM $pid; wait_pid $pid 20
	[ ! -e "$t/load" ] && [ ! -e "$t/pidf" ] && doha_pass "SIGTERM during the load start still stopped the load" || doha_fail "load left after a signal during start"
	doha_expect "signal during start restored sysctl" "$(cat "$t/sysctl")" 1

	# 9. stop_load: retried, verified, rc 4 + pidfile kept when it survives
	reset 1; echo 1 > "$t/stopfail"
	out=$("${env[@]}" RETRY_SLEEP=0 bash "$self" stop1 2>&1); rc=$?
	doha_expect "one failed stop attempt is retried: rc 0" "$rc" 0
	[ ! -e "$t/load" ] && doha_pass "retried stop got the load" || doha_fail "load survived the retry"
	reset 1; echo 99 > "$t/stopfail"
	out=$("${env[@]}" RETRY_SLEEP=0 bash "$self" stop2 2>&1); rc=$?
	doha_expect "load that survives: rc 4" "$rc" 4
	printf '%s\n' "$out" | grep -q "NOT STOPPED" && doha_pass "NOT STOPPED reported" || doha_fail "no NOT STOPPED message"
	[ -e "$t/pidf" ] && doha_pass "pidfile kept when the load survived" || doha_fail "pidfile removed"
	doha_expect "stop failure still restored sysctl" "$(cat "$t/sysctl")" 1

	# 10. sysctl restore: retried, read back; rc 4 when it stays wrong
	reset 1; echo 3 > "$t/wfail"      # write 1 = on, 2 = off, 3 = first restore attempt (lost)
	out=$("${env[@]}" RETRY_SLEEP=0 bash "$self" rest1 2>&1); rc=$?
	doha_expect "lost first restore write is retried: rc 0" "$rc" 0
	doha_expect "retried restore ends at original" "$(cat "$t/sysctl")" 1
	reset 1; echo "3 4 5 6 7 8" > "$t/wfail"
	out=$("${env[@]}" RETRY_SLEEP=0 bash "$self" rest2 2>&1); rc=$?
	doha_expect "restore that never sticks: rc 4" "$rc" 4
	printf '%s\n' "$out" | grep -q "NOT RESTORED" && doha_pass "NOT RESTORED reported" || { doha_fail "no NOT RESTORED"; printf '%s\n' "$out" | tail -3; }
	# 4 wins over a charger blip (2)
	reset 1; touch "$t/poll.flag"; echo "3 4 5 6 7 8" > "$t/wfail"
	out=$("${env[@]}" RETRY_SLEEP=0 bash "$self" rest3 2>&1); rc=$?
	doha_expect "restore failure (4) wins over UNRELIABLE (2)" "$rc" 4

	# 11. unreadable inputs: INCONCLUSIVE rc 3
	reset 1; echo "cc= cap=75 status=Discharging plugged=0 up=1000" > "$t/gauge.1"
	out=$("${env[@]}" bash "$self" emptycc 2>&1); rc=$?
	doha_expect "empty cc: rc 3" "$rc" 3
	printf '%s\n' "$out" | grep -q "^VERDICT: INCONCLUSIVE" && doha_pass "empty cc: INCONCLUSIVE verdict" || { doha_fail "empty cc verdict"; printf '%s\n' "$out" | tail -3; }
	reset 1; : > "$t/gauge.2"
	out=$("${env[@]}" bash "$self" nogauge 2>&1); rc=$?
	doha_expect "empty gauge reading (adb drop): rc 3" "$rc" 3
	reset 1; touch "$t/sysctl_empty"
	out=$("${env[@]}" bash "$self" emptysysctl 2>&1); rc=$?
	doha_expect "unreadable sysctl: rc 3" "$rc" 3
	! grep -q "^set \|load:" "$t/log" && doha_pass "unreadable sysctl: nothing changed" || doha_fail "phone changed despite unreadable sysctl"
	reset 1; echo 2000 > "$t/uid"
	out=$("${env[@]}" bash "$self" noroot 2>&1); rc=$?
	doha_expect "no adb root: rc 3" "$rc" 3
	reset 1; touch "$t/notopo"
	out=$("${env[@]}" bash "$self" notopo 2>&1); rc=$?
	doha_expect "no cpufreq policy: rc 3" "$rc" 3
	# FAIL (1) beats INCONCLUSIVE (3): sysctl cannot be set while a gauge reading is empty
	reset 1; echo 1 > "$t/wfail"; : > "$t/gauge.2"
	out=$("${env[@]}" ORDER=off,on bash "$self" failset 2>&1); rc=$?
	doha_expect "could not set sysctl (1) wins over unreadable gauge (3)" "$rc" 1
	# UNRELIABLE (2) beats INCONCLUSIVE (3)
	reset 1; touch "$t/poll.flag"; echo "cc= cap=75 status=Discharging plugged=0 up=1000" > "$t/gauge.1"
	out=$("${env[@]}" bash "$self" blip3 2>&1); rc=$?
	doha_expect "charger blip (2) wins over empty cc (3)" "$rc" 2

	# 12. second signal during cleanup does not cut it short (slow stop, TERM + INT + HUP)
	reset 1; touch "$t/stopslow"
	env DOHA_LOGS="$t/logs" DOHA_ROOT_SLEEP=0 WIN_SEC=30 POLL=1 SETTLE=0 RETRY_SLEEP=0 PATH="$t/bin:$PATH" bash "$self" twice > "$t/twice.out" 2>&1 &
	pid=$!
	for i in $(seq 1 100); do [ -e "$t/load" ] && break; sleep 0.05; done
	kill -TERM $pid
	for i in $(seq 1 100); do [ -e "$t/stopping" ] && break; sleep 0.05; done
	kill -TERM $pid; kill -INT $pid; kill -HUP $pid; wait_pid $pid 30
	[ ! -e "$t/load" ] && doha_pass "second TERM/INT/HUP in cleanup: load still stopped" || doha_fail "cleanup cut short, load left"
	doha_expect "second signals: sysctl still restored" "$(cat "$t/sysctl")" 1

	# 13. SIGINT / SIGHUP (the script is started in the background, as agents and cron do)
	for sig in INT HUP; do
		reset 1
		env DOHA_LOGS="$t/logs" DOHA_ROOT_SLEEP=0 WIN_SEC=30 POLL=1 SETTLE=0 RETRY_SLEEP=0 PATH="$t/bin:$PATH" bash "$self" "sig$sig" > "$t/sig.out" 2>&1 &
		pid=$!
		for i in $(seq 1 100); do [ -e "$t/load" ] && break; sleep 0.05; done
		kill -$sig $pid; wait_pid $pid 20
		[ ! -e "$t/load" ] && [ "$(cat "$t/sysctl")" = 1 ] && doha_pass "SIG$sig stopped the load and restored the sysctl" || doha_fail "SIG$sig left the phone changed"
	done

	# 6. other serial refused
	doha_refusal_case "eas-ab" "$self" x
	rm -rf "$t"
	doha_summary eas-ab-365
}

case ${1:-} in
selftest) doha_int_default "$@"; selftest; exit $? ;;
''|-h|--help) sed -n 2,23p "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
doha_int_default "$@"
doha_guard || exit 2
run "$@"
