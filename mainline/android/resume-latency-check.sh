#!/bin/bash
# Resume latency of the PMI632 charger after its own pause ends (doha_android#302, backlog 737;
# p1223q-1 resumed charging but the logger sampled every 30 s, so "below 10 s" stayed unresolved).
# Written at the desk, NOT yet run on the phone. Read-only: reads charger regs/power_supply and
# never writes charge_control, rtc0/wakealarm or the power state node. Drives only the test unit
# (doha_guard). The phone is NEVER suspended: no wake needed, no keyevent, no wakealarm.
#
# Usage: resume-latency-check.sh run <runname> [minutes]  cable IN, phone awake, root adb, keyed
#                                                         image, charger PAUSED (default 15 min, cap 60)
#        resume-latency-check.sh analyze <resume.log>     verdict again, offline
#        resume-latency-check.sh selftest                 fake sysfs for the phone-side script, no phone
# Env: RL_LIMIT_S (10: st1 charging later than this after the dmesg line is FAIL; whole seconds,
# 0..3600, no leading zero, else exit 2), PHONE_DIR, RL_POLL (10: seconds between state polls).
# Precondition: the charger is paused, which needs a battery above 4.3 V (the run plan sets that
# up, docs/mainline/PMI632-CHARGER.md). If it is not paused (no recent "charging paused" in dmesg
# and st1 != 7, also when it stopped being paused between the check and the start) the run prints
# "not paused, nothing to measure" and exits 0.
# Why a phone-side loop: the host cannot sample every 2 s through adb. resume-latency-phone.sh runs
# detached from /data/local/tmp (like discharge-phone.sh) holding a wake lock, samples every 2 s,
# stops 30 s after a new "charging resumed" dmesg line or after the minutes, and the host pulls
# the log. The host wait loop aborts at the cap (minutes + 2 min).
# The host records the phone loop's pid (file run/pid). On EXIT, INT, TERM, HUP or the cap it kills the
# loop by that pid (`adb shell kill`, after checking /proc/<pid>/cmdline) and verifies it is gone;
# the phone's TERM trap writes state=stopped and an E END line and releases the wake lock. A second
# signal during that clean-up is ignored. If the loop cannot be stopped (adb gone) the host says so,
# and a run that would be PASS becomes INCONCLUSIVE (the loop ends by itself within the minutes).
# Output: "RESUME dmesg_at=<kernel s> st1=+Xs input=+Xs status=+Xs" = seconds from the dmesg
# "charging resumed" line to the first sample with st1 low bits 3/4 (charging), the USB
# current_now above 0, status Charging (resolution: the 2 s sample step and whole-second clocks),
# then PASS (st1 within RL_LIMIT_S) or FAIL. Samples use the kernel clock like dmesg (see the phone
# script: boottime would include suspend time and give a false FAIL); a log made on the boottime
# fallback turns a late st1 into INCONCLUSIVE.
# Exit 0 PASS/not paused, 1 FAIL (wins over 3), 2 usage/guard, 3 INCONCLUSIVE (nothing measured, no
# resumed line, unreadable data, no wake lock, clock skew possible) or refused (cable out).
d=$(cd "$(dirname "$0")" && pwd)
. "$d/lib/doha-test.sh"
doha_int_default "$@"
PD=${PHONE_DIR:-/data/local/tmp/doha-resume}
RL_POLL=${RL_POLL:-10}

# RL_LIMIT_S must be whole seconds 0..3600, no leading zero (awk would compare a string otherwise)
limit_ok() {
	local l=${RL_LIMIT_S:-10}
	[[ $l =~ ^(0|[1-9][0-9]{0,3})$ ]] && [ "$l" -le 3600 ] && return 0
	echo "RL_LIMIT_S must be whole seconds 0..3600 without a leading zero: '$l'" >&2; return 1
}

# analyze <log>: prints the RESUME line; returns 1 on FAIL, 3 on INCONCLUSIVE, 2 on a bad RL_LIMIT_S
analyze() {
	limit_ok || return 2
	[ -r "$1" ] || { echo "INCONCLUSIVE log unreadable: $1"; return 3; }
	awk -v lim="${RL_LIMIT_S:-10}" '
	function fmt(t) { return (t < 0) ? "never" : sprintf("+%ds", t - R) }
	$1 == "E" && $2 == "START" { base = $4; clock = $5 }
	$1 == "E" && $2 == "END" { why = $4 }
	$1 == "S" && $2 !~ /^[0-9]+$/ { next }
	$1 == "S" { if (R == "" && $7 != "-" && $7 != base) { R = $7 + 0; ts = ti = tc = -1 }
		if (R != "" && $2 + 0 >= R) {
			if (ts < 0 && ($3 == 3 || $3 == 4)) ts = $2 + 0
			if (ti < 0 && $4 ~ /^[0-9]+$/ && $4 + 0 > 0) ti = $2 + 0
			if (tc < 0 && $5 == "Charging") tc = $2 + 0 } }
	END { if (R == "") { printf "INCONCLUSIVE no new \"charging resumed\" line in the window"
			if (why != "" && why != "timeout" && why != "resumed") printf " (phone loop ended: %s)", why
			print ""; exit 3 }
		printf "RESUME dmesg_at=%ds st1=%s input=%s status=%s", R, fmt(ts), fmt(ti), fmt(tc)
		if (ts < 0) { print " FAIL st1 never reached charging (3/4) in the window"; exit 1 }
		if (ts - R > lim) {
			if (clock != "kernel") { printf " INCONCLUSIVE %d s > %s s but the samples are on the boottime clock (suspend time may be in it)\n", ts - R, lim; exit 3 }
			printf " FAIL %d s > %s s\n", ts - R, lim; exit 1 }
		print " PASS" }' "$1"
}

# ---- phone loop clean-up (host side) ----
RL_STARTED="" RL_PID="" RL_CLEAN="" RL_KILLFAIL="" RL_SLP=""
# rl_cleanup: kill the phone loop by its pid and verify it is gone; once. Sets RL_KILLFAIL if not sure.
rl_cleanup() {
	local i o
	[ -n "$RL_STARTED" ] && [ -z "$RL_CLEAN" ] || return 0
	RL_CLEAN=1
	[[ $RL_PID =~ ^[0-9]+$ ]] || RL_PID=$(AT=15 doha_sh_out "cat $PD/run/pid 2>/dev/null")
	[[ $RL_PID =~ ^[0-9]+$ ]] || { echo "WARN phone loop pid unknown; it ends by itself within its minutes" >&2; RL_KILLFAIL=1; return 0; }
	timeout -k 2 20 adb -s "$DOHA_S" shell "grep -q resume-latency-phone /proc/$RL_PID/cmdline 2>/dev/null && kill $RL_PID; true" < /dev/null > /dev/null 2>&1
	for i in 1 2 3 4 5 6; do
		o=$(AT=15 doha_sh_out "if [ -d /proc/$RL_PID ] && grep -q resume-latency-phone /proc/$RL_PID/cmdline 2>/dev/null; then echo alive; else echo gone; fi") && [ "$o" = gone ] && return 0
		sleep 1
	done
	echo "WARN phone loop $RL_PID not confirmed gone; it ends by itself within its minutes" >&2; RL_KILLFAIL=1
}
# second signal during the clean-up is ignored; the EXIT trap does the clean-up once
rl_exit() { trap '' INT TERM HUP; [ -z "$RL_SLP" ] || kill "$RL_SLP" 2> /dev/null; rl_cleanup; }
rl_sig() { trap '' INT TERM HUP; exit "$1"; }
rl_sleep() { sleep "$1" & RL_SLP=$!; wait "$RL_SLP" 2> /dev/null; RL_SLP=""; }

run() {
	local run=$1 mins=${2:-15} ld out rc st="" dl fails=0
	[[ $mins =~ ^[1-9][0-9]{0,2}$ ]] || { echo "minutes must be a whole number >= 1 without a leading zero: $mins" >&2; return 2; }
	[ "$mins" -le 60 ] || mins=60
	limit_ok || return 2
	doha_guard || return 2
	ld=$(doha_logdir "$run") || return 2
	doha_root || { echo "no root adb: the wake lock and dmesg need root" >&2; return 2; }
	doha_sh "mkdir -p $PD" > /dev/null
	timeout -k 2 60 adb -s "$DOHA_S" push "$d/resume-latency-phone.sh" "$PD/resume-latency-phone.sh" > /dev/null < /dev/null || { echo "push failed" >&2; return 2; }
	out=$(doha_sh "sh $PD/resume-latency-phone.sh check"); rc=$?
	echo "phone check: $out"
	case $out in NOTPAUSED*) echo "not paused, nothing to measure"; return 0 ;; esac
	[[ $rc = 0 && $out == OK* ]] || { echo "REFUSED by the phone check; nothing was written"; return 3; }
	doha_sh "rm -rf $PD/run" > /dev/null
	trap 'rl_sig 130' INT; trap 'rl_sig 143' TERM; trap 'rl_sig 129' HUP; trap rl_exit EXIT
	RL_STARTED=1
	timeout -k 2 30 adb -s "$DOHA_S" shell "nohup setsid sh $PD/resume-latency-phone.sh start $PD/run $mins > /dev/null 2>&1 < /dev/null &" < /dev/null
	dl=$(( $(date +%s) + mins * 60 + 120 ))
	while [ "$(date +%s)" -lt "$dl" ]; do
		rl_sleep "$RL_POLL"
		[[ $RL_PID =~ ^[0-9]+$ ]] || { RL_PID=$(AT=15 doha_sh_out "cat $PD/run/pid 2>/dev/null"); [[ $RL_PID =~ ^[0-9]+$ ]] || RL_PID=""; }
		st=$(AT=15 doha_sh_out "cat $PD/run/state 2>/dev/null") || { fails=$((fails + 1)); st=""; [ "$fails" -ge 5 ] && break; continue; }
		fails=0
		case $st in done|stopped|REFUSED*|NOTPAUSED*|INCONCLUSIVE*) break ;; esac
	done
	case $st in done|stopped|REFUSED*|NOTPAUSED*|INCONCLUSIVE*) RL_STARTED="" ;; esac   # the phone loop ended itself
	rl_cleanup   # at the cap or after adb trouble: kill it by pid, verify
	case $st in
	NOTPAUSED*) echo "not paused, nothing to measure (it stopped being paused after the check)"; return 0 ;;
	REFUSED*) echo "REFUSED by the phone: $st"; return 3 ;;
	esac
	timeout -k 2 60 adb -s "$DOHA_S" pull "$PD/run/resume.log" "$ld/resume.log" > /dev/null 2>&1 < /dev/null
	[ -s "$ld/resume.log" ] || { echo "INCONCLUSIVE no log pulled (state: ${st:-none})" >&2; return 3; }
	[ "$st" = done ] || echo "WARN phone state '${st:-unknown}'; analysing what was pulled"
	analyze "$ld/resume.log" | tee "$ld/verdict.txt"; rc=${PIPESTATUS[0]}
	[ "$rc" = 0 ] && [ -n "$RL_KILLFAIL" ] && { echo "INCONCLUSIVE the phone loop could not be confirmed stopped"; rc=3; }
	return "$rc"
}

# ---- selftest ---------------------------------------------------------------
# Fake sysfs in a temp dir. The charger starts in the pause.log state (p1223q-1: st1=47,
# "Not charging", "charging paused" in dmesg); the fake SLEEP adds its argument to the fake
# uptime and, once the uptime reaches RESUME_AT, flips to the charging state of pause.log
# (st1=04, Charging, "charging resumed" in dmesg stamped with the flip time). Regs lines copied
# from p1223q-1/pause.log.
selftest() {
	local t P=$d/resume-latency-phone.sh out rc
	t=$(mktemp -d "${TMPDIR:-/tmp}/rl-self.XXXXXX") || return 1
	trap 'rm -rf "$t"' RETURN
	DOHA_PASS=0 DOHA_FAIL=0
	mkdir -p "$t/ps/usb" "$t/ps/bat"
	echo USB > "$t/ps/usb/type"; echo 1 > "$t/ps/usb/online"; echo Battery > "$t/ps/bat/type"
	# fake clocks: k = kernel seconds (dmesg stamps, timer_list), uptime = k + skew (boottime
	# includes suspended time); setclock K SKEW
	setclock() { echo "$1" > "$t/k"; echo "$2" > "$t/skew"; echo "$(($1 + $2)).00" > "$t/uptime"; echo "now at ${1}000000000 nsecs" > "$t/tl"; }
	setclock 100 0
	cat > "$t/paused" <<'X'
chg_en=00 pause=00 misc_rt=00 wd_cfg=62 wd_bb=8c st1=47 fcc=28 fv=50 usb_il=01
X
	cat > "$t/charging" <<'X'
chg_en=01 pause=00 misc_rt=08 wd_cfg=62 wd_bb=8c st1=04 fcc=0a fv=3c usb_il=00
X
	cat > "$t/set.sh" <<'X'   # set.sh paused|charging
t=$(dirname "$0"); up=$(cat "$t/k")
if [ "$1" = charging ]; then cp "$t/charging" "$t/ps/usb/regs"; echo Charging > "$t/ps/bat/status"; echo 500000 > "$t/ps/usb/current_now"; echo -228576 > "$t/ps/bat/current_now"; echo "[  $up.713246] qcom-pmi632-charger 1c40000.spmi:pmic@2:charger@1000: charging resumed at 27.4 C" >> "$t/dmesg"
else cp "$t/paused" "$t/ps/usb/regs"; echo "Not charging" > "$t/ps/bat/status"; echo 0 > "$t/ps/usb/current_now"; echo -249481 > "$t/ps/bat/current_now"; echo "[   90.098988] qcom-pmi632-charger 1c40000.spmi:pmic@2:charger@1000: charging paused: battery 4332612 uV above the float voltage 4200000 uV" >> "$t/dmesg"; fi
X
	cat > "$t/sleep.sh" <<'X'
t=$(dirname "$0"); up=$(cat "$t/k"); up=$((up + ${1%.*})); sk=$(cat "$t/skew"); echo "$up" > "$t/k"; echo "$((up + sk)).00" > "$t/uptime"
[ -e "$t/notl" ] || echo "now at ${up}000000000 nsecs" > "$t/tl"
ra=$(cat "$t/resume_at" 2>/dev/null)
[ -n "$ra" ] && [ "$up" -ge "$ra" ] && grep -q 'st1=47' "$t/ps/usb/regs" && bash "$t/set.sh" charging
X
	cat > "$t/dmesg.sh" <<'X'
cat "$(dirname "$0")/dmesg" 2>/dev/null
X
	echo "$t/wl $t/wu" > /dev/null; : > "$t/wl"; : > "$t/wu"
	export CHG_PS=$t/ps UPTIME=$t/uptime DMESG="bash $t/dmesg.sh" SLEEP="bash $t/sleep.sh" INTERVAL=2 WINDOW_S=30 WAKE_LOCK=$t/wl WAKE_UNLOCK=$t/wu KCLOCK=$t/tl
	# paused, resumes at uptime 130: charging seen at the 130 s sample
	: > "$t/dmesg"; bash "$t/set.sh" paused; echo 130 > "$t/resume_at"
	out=$(sh "$P" check); doha_expect check_ok "$out" OK
	sh "$P" start "$t/log" 5 > /dev/null; rc=$?
	doha_expect phone_start_rc "$rc" 0
	doha_expect state_done "$(cat "$t/log/state")" done
	doha_expect wake_lock_taken "$(cat "$t/wl")" resume-latency
	doha_expect wake_lock_released "$(cat "$t/wu")" resume-latency
	out=$(analyze "$t/log/resume.log"); rc=$?; echo "$out"
	doha_expect resume_0s "$(grep -c '^RESUME dmesg_at=130s st1=+0s input=+0s status=+0s PASS' <<<"$out")" 1
	doha_expect analyze_rc "$rc" 0
	doha_expect log_paused_st1_7 "$([ "$(grep -c '^S .* 7 ' "$t/log/resume.log")" -ge 1 ] && echo yes)" yes
	doha_expect stops_after_window "$(grep -c '^E END .* resumed' "$t/log/resume.log")" 1
	# charging only shows later than the line: st1 +14 s after the dmesg stamp -> FAIL
	setclock 100 0; : > "$t/dmesg"; bash "$t/set.sh" paused; echo 130 > "$t/resume_at"
	echo "[  125.000000] qcom-pmi632-charger: charging resumed at 27.4 C" > "$t/dmesg.late"
	out=$(printf 'E START 100 - kernel\nS 126 7 0 Not_charging -1 125\nS 138 4 5 Charging -1 125\nE END 140 resumed\n' > "$t/late.log"; analyze "$t/late.log"); rc=$?
	doha_expect late_fail "$(grep -c 'st1=+13s .*FAIL 13 s > 10 s' <<<"$out"):$rc" 1:1
	# timeout path: never resumes, 1 minute cap: INCONCLUSIVE, exit 3
	setclock 100 0; : > "$t/dmesg"; bash "$t/set.sh" paused; rm -f "$t/resume_at"
	sh "$P" start "$t/log2" 1 > /dev/null
	out=$(analyze "$t/log2/resume.log"); rc=$?
	doha_expect never_resumes "$(grep -c '^INCONCLUSIVE' <<<"$out"):$rc" 1:3
	doha_expect timeout_end "$(grep -c '^E END .* timeout' "$t/log2/resume.log")" 1
	# a charge_control node is never written
	echo on > "$t/ps/usb/charge_control"; cp "$t/ps/usb/charge_control" "$t/cc.before"
	setclock 100 0; : > "$t/dmesg"; bash "$t/set.sh" paused; echo 110 > "$t/resume_at"
	sh "$P" start "$t/log4" 1 > /dev/null
	doha_expect charge_control_untouched "$(cmp -s "$t/cc.before" "$t/ps/usb/charge_control" && echo same)" same
	# not paused: nothing to measure, exit 0, no log, no wake lock
	: > "$t/wl"; : > "$t/dmesg"; bash "$t/set.sh" charging; : > "$t/dmesg"
	out=$(sh "$P" check); rc=$?
	doha_expect not_paused_check "$rc:${out%% *}" 0:NOTPAUSED
	out=$(sh "$P" start "$t/log5" 5); rc=$?
	doha_expect not_paused_start_exit0 "$rc:${out%% *}:$([ -s "$t/log5/resume.log" ] && echo log || echo nolog):$(cat "$t/wl")" 0:NOTPAUSED:nolog:
	# cable out: refused
	echo 0 > "$t/ps/usb/online"
	out=$(sh "$P" check); rc=$?
	doha_expect refuse_cable_out "$rc:${out%% *}" 3:REFUSED
	# the loop must end by the uptime bound even with a clock reading in kernel seconds
	doha_expect e_start_clock "$(sed -n 's/^E START [0-9]* [^ ]* //p' "$t/log/resume.log")" kernel
	# hardware rules: neither script may suspend, arm an alarm or send input
	code=$( { cat "$P"; sed '/^# ---- selftest/,$d' "$d/resume-latency-check.sh"; } | grep -v '^[[:space:]]*#')
	doha_expect every_adb_has_kill_timeout "$(grep -E '(^|[^a-z_-])adb ' <<<"$code" | grep -vE 'timeout -k 2' | grep -cE '^[^#]*[^"]adb -s')" 0
	doha_expect no_power_state "$(grep -c '/sys/power/state' <<<"$code")" 0
	doha_expect no_wakealarm "$(grep -c 'wakealarm' <<<"$code")" 0
	doha_expect no_keyevent "$(grep -c 'keyevent' <<<"$code")" 0
	doha_expect no_charge_control_write "$(grep -cE '>+ *[^ ]*charge_control' <<<"$code")" 0
	selftest_more
	doha_summary
}

# the rest of the selftest: rc 3, clocks, signals, limits, host clean-up (fake adb runs the "phone" locally)
selftest_more() {
	local P=$d/resume-latency-phone.sh H=$d/resume-latency-check.sh out rc sig pid pp i
	echo 1 > "$t/ps/usb/online"
	# wake lock that cannot be written or read back: INCONCLUSIVE, rc 3, the log says why
	setclock 100 0; : > "$t/dmesg"; bash "$t/set.sh" paused; echo 130 > "$t/resume_at"
	out=$(WAKE_LOCK=$t/nodir/wl sh "$P" start "$t/nl" 5); rc=$?
	doha_expect nolock_rc "$rc:${out##*$'\n'}" "3:INCONCLUSIVE wake lock not held"
	out=$(analyze "$t/nl/resume.log"); rc=$?
	doha_expect nolock_analyze "$(grep -c 'loop ended: nolock' <<<"$out"):$rc" 1:3
	# unreadable /proc/uptime: INCONCLUSIVE, rc 3 (was: [ "" -lt N ] error, state=done, rc 0)
	out=$(UPTIME=$t/nouptime sh "$P" start "$t/nu" 5); rc=$?
	doha_expect noclock_rc "$rc:${out##*$'\n'}" "3:INCONCLUSIVE /proc/uptime unreadable"
	doha_expect noclock_analyze "$(analyze "$t/nu/resume.log" > /dev/null; echo $?)" 3
	# FAIL (rc 1) wins over an INCONCLUSIVE-looking end
	printf 'E START 100 120 kernel\nS 130 7 0 Not_charging -1 125\nE END - noclock\n' > "$t/f1.log"
	doha_expect fail_beats_3 "$(analyze "$t/f1.log" > /dev/null; echo $?)" 1
	# suspend time must not cause a FAIL: boottime is 500 s ahead of the kernel clock/dmesg
	setclock 100 500; : > "$t/dmesg"; bash "$t/set.sh" paused; echo 130 > "$t/resume_at"
	sh "$P" start "$t/sk" 5 > /dev/null
	out=$(analyze "$t/sk/resume.log"); rc=$?
	doha_expect skew_pass "$(grep -c 'dmesg_at=130s st1=+0s .*PASS' <<<"$out"):$rc" 1:0
	# timer_list unreadable: boottime fallback; the 500 s skew would be a false FAIL, so INCONCLUSIVE
	setclock 100 500; touch "$t/notl"; rm -f "$t/tl"; : > "$t/dmesg"; bash "$t/set.sh" paused; echo 130 > "$t/resume_at"
	sh "$P" start "$t/bt" 5 > /dev/null
	out=$(analyze "$t/bt/resume.log"); rc=$?
	doha_expect boottime_fallback "$(grep -c 'INCONCLUSIVE .*boottime' <<<"$out"):$rc:$(grep -c '^E START .* boottime$' "$t/bt/resume.log")" 1:3:1
	rm -f "$t/notl"; setclock 100 0
	# RL_LIMIT_S validation
	for i in abc 007 -1 1.5 99999 ""; do
		out=$(RL_LIMIT_S=$i analyze "$t/f1.log" 2>&1); rc=$?
		doha_expect "limit_rejects_'$i'" "$rc" "$( [ -z "$i" ] && echo 1 || echo 2)"
	done
	doha_expect limit_ok_0_and_3600 "$(RL_LIMIT_S=0 analyze "$t/f1.log" > /dev/null; echo $?)$(RL_LIMIT_S=3600 analyze "$t/f1.log" > /dev/null; echo $?)" 11
	# phone TERM/HUP/INT: state=stopped, E END killed, wake lock released, rc 1
	for sig in TERM HUP INT; do
		setclock 100 0; : > "$t/dmesg"; bash "$t/set.sh" paused; rm -f "$t/resume_at"; : > "$t/wu"; rm -rf "$t/ps_$sig"
		SLEEP=sleep INTERVAL=1 env --default-signal=INT,HUP sh "$P" start "$t/ps_$sig" 5 > /dev/null & pp=$!
		for i in 1 2 3 4 5 6 7 8 9 10; do [ "$(cat "$t/ps_$sig/state" 2>/dev/null)" = running ] && break; sleep 0.3; done
		kill -"$sig" "$pp"; wait "$pp"; rc=$?
		doha_expect "phone_$sig" "$rc:$(cat "$t/ps_$sig/state"):$(grep -c '^E END .* killed$' "$t/ps_$sig/resume.log"):$(cat "$t/wu")" "1:stopped:1:resume-latency"
	done
	# host: fake adb in front of PATH, "phone" = local sh. Never the real adb.
	mkdir -p "$t/bin" "$t/phone" "$t/logs"
	cat > "$t/bin/adb" <<'X'
#!/bin/bash
[ "$1" = -s ] && shift 2
case $1 in
devices) printf 'List of devices attached\nTESTUNIT01\tdevice\n' ;;
root|wait-for-device) exit 0 ;;
get-state) echo device ;;
push|pull) cp "$2" "$3" ;;
shell) shift; [ "$*" = "id -u" ] && { echo 0; exit 0; }
	sh -c "$*"; rc=$?
	case $* in *"phone.sh check"*) [ -z "$FAKE_FLIP" ] || bash "$FAKE_T/set.sh" charging ;; esac
	exit $rc ;;
esac
X
	chmod +x "$t/bin/adb"
	hostenv() { env --default-signal=INT,HUP PATH="$t/bin:$PATH" FAKE_T="$t" DOHA_LOGS="$t/logs" PHONE_DIR="$t/phone" DOHA_ROOT_SLEEP=0 DOHA_POLL=0.2 RL_POLL=1 "$@"; }
	hostbg() { exec env --default-signal=INT,HUP PATH="$t/bin:$PATH" FAKE_T="$t" DOHA_LOGS="$t/logs" PHONE_DIR="$t/phone" DOHA_ROOT_SLEEP=0 DOHA_POLL=0.2 RL_POLL=1 "$@"; }   # exec: $! is the script itself
	# host killed by TERM/INT/HUP (and twice): the phone loop is killed by pid and gone
	for sig in TERM INT HUP TERM2; do
		setclock 100 0; : > "$t/dmesg"; bash "$t/set.sh" paused; rm -f "$t/resume_at"; : > "$t/wu"; rm -rf "$t/phone/run"
		SLEEP=sleep INTERVAL=1 hostbg bash "$H" run "h$sig" 5 > "$t/h$sig.out" 2>&1 & pp=$!
		for i in $(seq 40); do [ "$(cat "$t/phone/run/state" 2>/dev/null)" = running ] && [ -s "$t/phone/run/pid" ] && break; sleep 0.3; done
		sleep 2.5; pid=$(cat "$t/phone/run/pid" 2>/dev/null)
		kill -"${sig%2}" "$pp"; [ "$sig" = TERM2 ] && { sleep 0.2; kill -"${sig%2}" "$pp" 2> /dev/null; }
		wait "$pp"; rc=$?
		doha_expect "host_$sig" "$rc:$(kill -0 "$pid" 2>/dev/null && echo alive || echo gone):$(cat "$t/phone/run/state"):$(grep -c '^E END .* killed$' "$t/phone/run/resume.log")" "$(case ${sig%2} in TERM) echo 143;; INT) echo 130;; HUP) echo 129;; esac):gone:stopped:1"
	done
	# not paused any more by the time the phone loop starts: exit 0, not "no log pulled"
	setclock 100 0; : > "$t/dmesg"; bash "$t/set.sh" paused; rm -rf "$t/phone/run"
	out=$(FAKE_FLIP=1 hostenv bash "$H" run hnp 1 2>&1); rc=$?
	doha_expect notpaused_race "$rc:$(grep -c 'not paused, nothing to measure' <<<"$out")" 0:1
	# phone cannot read /proc/uptime: host run is INCONCLUSIVE rc 3, not 0
	setclock 100 0; : > "$t/dmesg"; bash "$t/set.sh" paused; rm -rf "$t/phone/run"
	out=$(UPTIME=$t/nouptime hostenv bash "$H" run hnc 1 2>&1); rc=$?
	doha_expect host_noclock_rc "$rc:$(grep -c '^INCONCLUSIVE' <<<"$out")" 3:1
	# bad minutes / bad limit: usage error before the phone is touched
	doha_expect host_bad_minutes "$(hostenv bash "$H" run hbm 08 > /dev/null 2>&1; echo $?)" 2
	doha_expect host_bad_limit "$(RL_LIMIT_S=1e3 hostenv bash "$H" run hbl 1 > /dev/null 2>&1; echo $?)" 2
}
case ${1:-} in
run) shift; [ $# -ge 1 ] || { echo "usage: $0 run <runname> [minutes]" >&2; exit 2; }; run "$@" ;;
analyze) [ -f "${2:-}" ] || { echo "usage: $0 analyze <resume.log>" >&2; exit 2; }; analyze "$2" ;;
selftest) selftest ;;
*) echo "usage: $0 run <runname> [minutes] | analyze <resume.log> | selftest" >&2; exit 2 ;;
esac
