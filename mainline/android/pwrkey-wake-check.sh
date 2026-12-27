#!/bin/bash
# Power-key wake check from s2idle for the mainline Android image
# (doha_android#256, backlog 716). Written at the desk, NOT yet run on the
# phone. Drives only the test unit (doha_guard). Source review behind the
# power key path: docs/mainline/DOZE-ALARM.md ("Power key").
#
# What it does: reads the `pm8941_pwrkey` IRQ count in /proc/interrupts and
# the pwrkey line of debugfs wakeup_sources (informational), arms ONE clamped
# RTC alarm as the safety wake, turns the screen off, prints ">>> OWNER: press
# the power key once now" and waits WITHOUT talking to the phone (an open adb
# session holds it awake). Then:
#   PASS  the pwrkey count grew, the phone suspended in between (suspend_stats
#         success or dmesg "PM: suspend entry" grew, no reboot) and the screen
#         is Awake again within PW_ON s
#   INCONCLUSIVE  count grew and screen Awake but no proof of a suspend (a press
#         on an awake phone gives the same); counted as a failure (exit 1)
#   FAIL  the count did not grow (no press, never suspended: USB holds the
#         phone awake, or the key does not wake s2idle), or the screen stayed off
# Exit 0 PASS, 1 FAIL, 2 usage/guard/setup errors. The owner presses the key;
# the script only reads, apart from key events (KEYCODE_SLEEP, KEYCODE_WAKEUP
# on exit if the screen was on) and the safety alarm below.
#
# Safety alarm (docs/mainline/SLEEP.md, timer images). The bring-up timer and
# this script share the one rtc0 `wakealarm`; a suspended phone with no alarm
# armed never wakes (p1223g-1). So: the alarm is armed at now + A, with A =
# PW_WAIT clamped to the timer deadline (androidboot.doha.timeout minus uptime)
# minus 90 s (so the timer fires after the alarm), and the script refuses (exit 2) when the deadline is under
# PW_WAIT + 60 s away. The alarm is written `0` then `+A`, read back (rtc0
# `since_epoch` + A, +-3 s: rtc0 counts from PMIC power-on, not wall time); an
# alarm that does not read back refuses, nothing is suspended. On every exit
# (EXIT/INT/TERM/HUP trap) the cleanup reads /proc/uptime and the cmdline
# timeout afresh (the timer's own deadline is its start uptime + timeout, so
# timeout - uptime is a few s early, safe) and wants an alarm at most
# left = deadline - uptime - 5 s away (at least 5 s: a deadline already
# passed then wakes the timer, which reboots on its next loop). A pending
# alarm already that early is left alone (it only wakes the timer, which
# re-arms itself); otherwise `0` + `+left`, read back. If uptime or the
# timeout can't be read the alarm is NOT touched; that and a failed read-back
# print a loud RE-ARM line with the time to fall back on the power key.
# With no timer the alarm is cleared. /dev/rtc0 is never opened. With no timer
# (no androidboot.doha.timeout) the alarm is the only safety net: still armed.
# A suspend with USB off needs the first-s2idle rule of SLEEP.md: do not run
# this on a kernel that has never suspended unattended.
#
# USB: the cable keeps the phone out of s2idle (sleep-check.sh, #195): then the
# count can't grow (FAIL with that hint). The real test is adb over Wi-Fi with
# the cable out: PW_TCP=<ip>:5555. The script guards it (doha_guard_tcp), asks
# for the cable to be pulled, disconnects adb and reconnects after the wait.
#
# Usage: pwrkey-wake-check.sh run <runname>      pwrkey-wake-check.sh selftest
# Env: PW_WAIT (s, default 90, >= 30), PW_ON (default 10), PW_TCP, PW_UNPLUG (s, 20);
#      whole numbers, anything else is refused (exit 2).
#      Logs: ~/doha/mainline/logs/<runname>/pwrkey.txt
set -u
. "$(dirname "$0")/lib/doha-test.sh"

PW_WAIT=${PW_WAIT:-90} PW_ON=${PW_ON:-10} PW_UNPLUG=${PW_UNPLUG:-20}
IRQ_NAME=pm8941_pwrkey
# pw_sleep secs: in the background + wait, so INT/TERM/HUP run the trap at
# once instead of after the whole sleep (cleanup kills the sleeper).
PW_SLEEP_PID=''
pw_sleep() { ${PW_SLEEP:-sleep} "$1" & PW_SLEEP_PID=$!; wait "$PW_SLEEP_PID"; PW_SLEEP_PID=''; }
pw_note() { printf '%s\n' "$*" | tee -a "${PW_LOG:-/dev/null}"; }

# pw_irq_total: sum of the per-CPU counts on the $IRQ_NAME line; "none" if absent.
pw_irq_total() {
	doha_sh cat /proc/interrupts | awk -v n="$IRQ_NAME" '
		$0 ~ n { f = 1; for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) s += $i }
		END { if (f) print s + 0; else print "none" }'
}
# pw_ws: informational pwrkey line of wakeup_sources (absent without debugfs).
pw_ws() { doha_sh 'grep -i pwrkey /sys/kernel/debug/wakeup_sources 2>/dev/null' | tr -d '\r' | head -2; }
# pw_rtc: rtc0 since_epoch; pw_alarm: pending wakealarm (empty when none).
pw_rtc() { doha_sh cat /sys/class/rtc/rtc0/since_epoch | tr -d '\r'; }
pw_alarm() { doha_sh cat /sys/class/rtc/rtc0/wakealarm | tr -d '\r'; }
# pw_arm secs: wakealarm 0 then +secs; 0 if it reads back as since_epoch+secs (+-3).
pw_arm() {
	local s=$1 n a
	doha_sh "echo 0 > /sys/class/rtc/rtc0/wakealarm; echo +$s > /sys/class/rtc/rtc0/wakealarm" > /dev/null 2>&1
	n=$(pw_rtc); a=$(pw_alarm)
	case $n$a in ''|*[!0-9]*) return 1 ;; esac
	[ "$a" -ge $(( n + s - 3 )) ] && [ "$a" -le $(( n + s + 3 )) ]
}
# pw_susp: "<suspend_stats success> <count of 'PM: suspend entry' in dmesg>", x when unreadable.
PW_SUSP_CMD='s=$(cat /sys/power/suspend_stats/success 2>/dev/null); n=$(dmesg 2>/dev/null | grep -c "PM: suspend entry"); echo "${s:-x} ${n:-x}"'
pw_susp() { doha_sh "$PW_SUSP_CMD" | tail -1; }
# pw_suspended before after: 0 when either counter grew (the phone really suspended).
pw_suspended() {
	local s0 d0 s1 d1
	read -r s0 d0 <<< "$1"; read -r s1 d1 <<< "$2"
	case $s0$s1 in ''|*[!0-9]*) ;; *) [ "$s1" -gt "$s0" ] && return 0 ;; esac
	case $d0$d1 in ''|*[!0-9]*) ;; *) [ "$d1" -gt "$d0" ] && return 0 ;; esac
	return 1
}
# pw_verdict irq0 irq1 wakeful suspended(yes|no): prints "PASS|FAIL|INCONCLUSIVE detail".
pw_verdict() {
	local a=$1 b=$2 w=$3 sp=${4:-no}
	case $a$b in *none*) echo "FAIL no $IRQ_NAME line in /proc/interrupts (before '$a', after '$b')"; return ;; esac
	if [ "$b" -le "$a" ]; then
		echo "FAIL $IRQ_NAME count did not grow ($a -> $b): no key press, the phone never suspended (USB holds it awake: use PW_TCP over Wi-Fi) or the key does not wake s2idle"
		return
	fi
	case $w in
	Awake) if [ "$sp" = yes ]; then echo "PASS $IRQ_NAME $a -> $b, suspended in between (suspend_stats/dmesg), screen Awake within ${PW_ON} s"
		else echo "INCONCLUSIVE $IRQ_NAME $a -> $b and the screen is Awake, but no proof the phone suspended (suspend_stats success and 'PM: suspend entry' did not grow, or the phone rebooted): a press on an awake phone does the same; use PW_TCP with the cable out"; fi ;;
	*) echo "FAIL $IRQ_NAME count grew ($a -> $b) but the screen is not Awake within ${PW_ON} s (mWakefulness='${w:-unknown}')" ;;
	esac
}

PW_SCREEN_WAS_ON='' PW_MODE='' PW_DL_EPOCH=''
# pw_owner_by: host HH:MM by which the phone should be back on LineageOS
# (timer deadline + 5 min for doha_return and the boot).
pw_owner_by() { date -d "@$(( ${PW_DL_EPOCH:-$(date +%s)} + 300 ))" +%H:%M; }
# pw_rearm: cleanup's re-arm of the bring-up timer's deadline (header).
pw_rearm() {
	local clk up tmo left n a
	clk=$(doha_sh 'read up _ < /proc/uptime; echo ${up%.*}'); up=${clk%%[!0-9]*}
	tmo=$(doha_sh 'tr " " "\n" < /proc/cmdline | sed -n s/androidboot.doha.timeout=//p')
	case $up in ''|*[!0-9]*) up='' ;; esac
	case $tmo in ''|*[!0-9]*|0*|?????????*) tmo='' ;; esac	# init's rule (#256): anything else is not a deadline we can compute with
	[ -z "$tmo" ] || [ "$tmo" -ge 60 ] || tmo=''
	if [ -z "$up" ] || [ -z "$tmo" ] || [ "$up" != "$clk" ]; then
		pw_note "RE-ARM SKIPPED: cannot read uptime ('$clk') or androidboot.doha.timeout ('$tmo'); wakealarm left untouched. Phone may sleep past the timer; owner: hold power 15 s if it does not return to LineageOS by $(pw_owner_by)"
		return 1
	fi
	left=$(( tmo - up - 5 )); [ "$left" -lt 5 ] && left=5
	n=$(pw_rtc); a=$(pw_alarm)
	case $n in ''|*[!0-9]*) n='' ;; esac
	if [ -n "$n" ] && [ -n "$a" ] && [ "$a" -ge "$n" ] 2> /dev/null && [ "$a" -le $(( n + left )) ]; then
		pw_note "cleanup: pending alarm in $(( a - n )) s is not later than the timer deadline ($left s): left in place"
		return 0
	fi
	if pw_arm "$left"; then
		pw_note "cleanup: timer deadline re-armed: +$left s (read back)"
		return 0
	fi
	pw_note "RE-ARM FAILED: wakealarm did not read back +$left s (got '$(pw_alarm)'). Phone may sleep past the timer; owner: hold power 15 s if it does not return to LineageOS by $(pw_owner_by)"
	return 1
}
# pw_clear: cleanup of the no-timer case. Never writes 0 unless the cmdline is read
# afresh (rc 0, non-empty) and has no androidboot.doha.timeout; a timer image gets the
# re-arm instead, an unreadable cmdline leaves the alarm alone. The clear is read back.
pw_clear() {
	local c rc a
	c=$(doha_sh 'cat /proc/cmdline'); rc=$?
	if [ "$rc" -ne 0 ] || [ -z "$c" ]; then
		pw_note "RE-ARM SKIPPED: cannot re-read /proc/cmdline (rc=$rc); wakealarm left untouched (never cleared blind). Owner: hold power 15 s if the phone does not wake"
		return 1
	fi
	case $c in *androidboot.doha.timeout=*) pw_note "cleanup: the cmdline now shows a bring-up timer: re-arming instead of clearing"; pw_rearm; return ;; esac
	doha_sh "echo 0 > /sys/class/rtc/rtc0/wakealarm" > /dev/null 2>&1
	a=$(pw_alarm)
	case $a in ''|0) pw_note "cleanup: wakealarm cleared (read back)"; return 0 ;; esac
	pw_note "CLEAR FAILED: wakealarm reads back '$a' after writing 0 (no timer image, so it only wakes the phone later)"
	return 1
}
# shellcheck disable=SC2329 # runs from the EXIT/INT/TERM/HUP traps
pw_cleanup() {
	local i
	trap - EXIT
	trap '' INT TERM HUP	# a second signal must not land between 'echo 0' and '+left'
	[ -n "$PW_SLEEP_PID" ] && kill "$PW_SLEEP_PID" 2> /dev/null
	# a signal can land between the sleeper's fork and PW_SLEEP_PID=$!: kill every job
	# of this shell, or the orphaned sleeper keeps the caller's pipe open for its whole wait
	# shellcheck disable=SC2046
	kill $(jobs -p) 2> /dev/null
	[ -n "${DOHA_S:-}" ] || return 0
	if [ -n "${PW_TCP:-}" ] && [ "$DOHA_S" = "$PW_TCP" ]; then
		for i in 1 2 3; do doha_adb_up && break; adb connect "$PW_TCP" > /dev/null 2>&1; sleep 2; done
	fi
	case $PW_MODE in
	timer) pw_rearm ;;
	none) pw_clear ;;
	esac
	if [ -n "$PW_SCREEN_WAS_ON" ]; then doha_sh 'input keyevent KEYCODE_WAKEUP' > /dev/null 2>&1; fi
	return 0
}

pw_run() {
	local run=$1 L clk up up2 cmd rc tmo left A irq0 irq1 ws0 ws1 su0 su1 sp res i w line v
	for v in PW_WAIT PW_ON PW_UNPLUG; do
		case ${!v} in ''|*[!0-9]*|0?*|??????*) echo "refusing: $v='${!v}' is not a whole number of seconds" >&2; return 2 ;; esac
	done
	if [ "$PW_WAIT" -lt 30 ] || [ "$PW_ON" -lt 1 ]; then echo "refusing: need PW_WAIT >= 30 and PW_ON >= 1 (PW_WAIT=$PW_WAIT PW_ON=$PW_ON)" >&2; return 2; fi
	doha_guard || return 2
	L=$(doha_logdir "$run") || return 2
	PW_LOG=$L/pwrkey.txt; : > "$PW_LOG"
	if [ -n "${PW_TCP:-}" ]; then
		adb connect "$PW_TCP" > /dev/null 2>&1 || true
		doha_guard_tcp "$PW_TCP" || return 2
	fi
	doha_root || { echo "adb root refused: a test build is needed" >&2; return 2; }
	trap pw_cleanup EXIT
	trap 'pw_cleanup; exit 130' INT
	trap 'pw_cleanup; exit 143' TERM
	trap 'pw_cleanup; exit 129' HUP
	PW_SCREEN_WAS_ON=$(doha_sh 'dumpsys power' | grep -m1 -o 'mWakefulness=Awake')
	clk=$(doha_sh 'read up _ < /proc/uptime; echo ${up%.*}'); up=${clk%%[!0-9]*}
	case $up in '') echo "cannot read the phone's uptime ('$clk')" >&2; return 2 ;; esac
	# a failed or empty read must refuse: only a good read without the timeout means "no timer"
	cmd=$(doha_sh 'cat /proc/cmdline'); rc=$?
	if [ "$rc" -ne 0 ] || [ -z "$cmd" ]; then echo "cannot read the phone's /proc/cmdline (rc=$rc): not guessing 'no timer'; nothing armed" >&2; return 2; fi
	tmo=$(printf '%s\n' "$cmd" | tr ' ' '\n' | sed -n 's/^androidboot.doha.timeout=//p')
	A=$PW_WAIT
	if [ -n "$tmo" ]; then
		# init's rule (doha_timeout.sh): 60..99999999, no leading zero, else it uses 1800. Refuse
		# instead of guessing which deadline the phone really has; a wrong guess would arm the
		# safety alarm past (or the arithmetic would run on) a deadline that is not the real one (#256).
		case $tmo in ''|*[!0-9]*|0*|?????????*) echo "odd androidboot.doha.timeout '$tmo' (init takes 60..99999999 without a leading zero, else 1800)" >&2; return 2 ;; esac
		[ "$tmo" -ge 60 ] || { echo "odd androidboot.doha.timeout '$tmo' (below 60: init uses 1800)" >&2; return 2; }
		left=$(( tmo - up ))
		if [ "$left" -lt $(( PW_WAIT + 60 )) ]; then
			pw_note "refusing: the bring-up timer reboots the phone in about $left s (androidboot.doha.timeout=$tmo, uptime $up); need at least $(( PW_WAIT + 60 )) s"
			return 2
		fi
		[ "$A" -gt $(( left - 90 )) ] && A=$(( left - 90 ))
		if [ "$A" -lt 30 ]; then pw_note "refusing: only $A s of safety alarm fit before the bring-up timer (need 30)"; return 2; fi
		PW_MODE=timer PW_DL_EPOCH=$(( $(date +%s) + left ))
		pw_note "bring-up timer: deadline in about $left s; safety alarm clamped to $A s, the deadline is re-armed on exit"
	else
		PW_MODE=none
		pw_note "no androidboot.doha.timeout on the command line: no bring-up timer; safety alarm $A s is the only wake, cleared on exit"
	fi
	irq0=$(pw_irq_total); ws0=$(pw_ws); su0=$(pw_susp)
	pw_note "$IRQ_NAME count before: $irq0; wakeup_sources: ${ws0:-none (or debugfs not mounted)}"
	if ! pw_arm "$A"; then
		pw_note "refusing: the safety RTC alarm (+$A s) did not read back from wakealarm; nothing suspended"
		return 2
	fi
	pw_note "safety alarm armed and read back: +$A s"
	if [ -n "${PW_TCP:-}" ]; then
		# From here on everything (cleanup too) talks over Wi-Fi: the cable
		# goes out during the wait. Checked while DOHA_S is still USB, so a
		# refusal here still re-arms over the cable.
		if ! [ "$(timeout -k 2 15 adb -s "$PW_TCP" get-state 2> /dev/null | tr -d '\r')" = device ]; then
			pw_note "refusing: adb over Wi-Fi ($PW_TCP) is not up; nothing suspended"
			return 2
		fi
		DOHA_S=$PW_TCP
	fi
	if ! doha_sh 'input keyevent KEYCODE_SLEEP' > /dev/null 2>&1; then
		pw_note "refusing: KEYCODE_SLEEP failed, the screen is still on; nothing suspended (cleanup re-arms)"
		return 2
	fi
	pw_note ">>> OWNER: press the power key ONCE now (within $A s, after the phone has gone dark)."
	if [ -n "${PW_TCP:-}" ]; then
		pw_note ">>> OWNER: unplug the USB cable now (adb disconnects in $PW_UNPLUG s; the phone can only sleep without the cable)."
		pw_sleep "$PW_UNPLUG"
		adb disconnect "$PW_TCP" > /dev/null 2>&1
		pw_sleep $(( A > PW_UNPLUG ? A - PW_UNPLUG + 10 : 10 ))
		for i in 1 2 3 4 5 6; do adb connect "$PW_TCP" > /dev/null 2>&1; doha_adb_up && break; pw_sleep 5; done
	else
		pw_sleep $(( A + 10 ))
	fi
	if ! doha_adb_up; then
		doha_fail "pwrkey wake: adb gone after the wait (phone off, rebooted by the bring-up timer, or Wi-Fi lost)" | tee -a "$PW_LOG"
		return 1
	fi
	w=''
	for i in $(seq 1 "$PW_ON"); do
		w=$(doha_sh 'dumpsys power' | grep -m1 -o 'mWakefulness=[A-Za-z]*'); w=${w#mWakefulness=}
		[ "$w" = Awake ] && break
		pw_sleep 1
	done
	irq1=$(pw_irq_total); ws1=$(pw_ws); su1=$(pw_susp)
	up2=$(doha_sh 'read up _ < /proc/uptime; echo ${up%.*}'); sp=no
	case $up2 in ''|*[!0-9]*) ;; *) [ "$up2" -ge "$up" ] && pw_suspended "$su0" "$su1" && sp=yes ;; esac
	pw_note "suspend counters (suspend_stats success, dmesg entries) before: '$su0' after: '$su1'; uptime $up -> '$up2'; suspended: $sp"
	doha_sh 'cat /sys/power/pm_wakeup_irq 2>/dev/null' | tr -d '\r' > "$L/pm_wakeup_irq.txt"
	doha_sh 'dmesg | grep -E "PM: suspend|rtc|wakeup|pwrkey"' | doha_redact > "$L/dmesg-pm.txt"
	pw_note "$IRQ_NAME count after: $irq1; wakeup_sources: ${ws1:-none}; last wake IRQ: $(cat "$L/pm_wakeup_irq.txt")"
	res=$(pw_verdict "$irq0" "$irq1" "$w" "$sp")
	line="pwrkey wake: ${res#* }"
	case $res in
	PASS*) doha_pass "$line"; echo "PASS $line" >> "$PW_LOG" ;;
	INCONCLUSIVE*) doha_fail "INCONCLUSIVE $line"; echo "INCONCLUSIVE $line" >> "$PW_LOG" ;;
	*) doha_fail "$line"; echo "FAIL $line" >> "$PW_LOG" ;;
	esac
	[ "$DOHA_FAIL" = 0 ]
}

# ---- selftest ---------------------------------------------------------------
# Fake adb. State files: irq0/irq1 (count before/after), irqnone, wakeful
# (mWakefulness after the wait, default Awake), cmdline, norb (wakealarm never
# reads back), gone (adb answers nothing after the wait), up (uptime, default
# 1000), noup (uptime unreadable). bin/fakesleep models the wait: fire (the
# safety alarm fires: wakealarm empty), late (alarm moved past the deadline),
# up_after (new uptime), noup_after, norb_after, term/hup (signal the script).
pw_fake() {
	local d=$1; mkdir -p "$d/bin"
	echo TESTUNIT01 > "$d/serial"; echo 5000 > "$d/rtc"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in
devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) [ -e "$d/gone" ] && exit 1; echo device; exit 0 ;;
root|wait-for-device|connect|disconnect) exit 0 ;; shell) shift ;; *) exit 0 ;; esac
[ -e "$d/gone" ] && exit 1
case "$*" in
true) exit 0 ;;
"id -u") echo 0 ;;
"getprop ro.serialno") cat "$d/serial" ;;
"dumpsys power") echo "  mWakefulness=$(cat "$d/wakeful" 2> /dev/null || echo Awake)" ;;
"cat /proc/interrupts")
	[ -e "$d/irqnone" ] && { echo "  1:  0  0  GICv3  27 Level  arch_timer"; exit 0; }
	n=$(cat "$d/irqcalls" 2> /dev/null || echo 0); echo $((n + 1)) > "$d/irqcalls"
	v=$(cat "$d/irq$n" 2> /dev/null || cat "$d/irq1")
	echo " 95:  $((v / 2)) $((v - v / 2)) 0 0 0 0 0 0  spmi-pmic-arb  8 Edge  pm8941_pwrkey" ;;
*"read up"*) [ -e "$d/noup" ] && { echo '?'; exit 0; }; cat "$d/up" 2> /dev/null || echo 1000 ;;
"cat /proc/cmdline") [ -e "$d/nocmd" ] && exit 1; [ -e "$d/emptycmd" ] && exit 0; cat "$d/cmdline" 2> /dev/null || echo "console=x quiet" ;;
*"/proc/cmdline"*) sed -n 's/.*androidboot.doha.timeout=\([0-9]*\).*/\1/p' "$d/cmdline" 2> /dev/null ;;
*"wakealarm; echo +"*) s=${*##*echo +}; s=${s%% *}; echo "$s" >> "$d/armed"
	[ -e "$d/norb" ] || echo $(( $(cat "$d/rtc") + s )) > "$d/alarm" ;;
*"echo 0 > /sys/class/rtc/rtc0/wakealarm") echo cleared >> "$d/armed"; [ -e "$d/noclear" ] || : > "$d/alarm" ;;
*KEYCODE_SLEEP) [ -e "$d/sleepfail" ] && exit 1 ;;
*suspend_stats*) n=$(cat "$d/suspcalls" 2> /dev/null || echo 0); echo $((n + 1)) > "$d/suspcalls"
	cat "$d/susp$n" 2> /dev/null || cat "$d/susp1" ;;
"cat /sys/class/rtc/rtc0/since_epoch") cat "$d/rtc" ;;
"cat /sys/class/rtc/rtc0/wakealarm") cat "$d/alarm" 2> /dev/null ;;
*wakeup_sources*) echo "pm8941_pwrkey  1  1  0  0  0  0  0  0" ;;
*pm_wakeup_irq*) echo 95 ;;
*dmesg*) echo "[ 1.0] PM: suspend exit" ;;
esac
exit 0
FAKE
	cat > "$d/bin/fakesleep" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "sleep $1" >> "$d/sleeps"
[ -e "$d/fire" ] && : > "$d/alarm"
[ -e "$d/late" ] && echo 99999 > "$d/alarm"
[ -e "$d/up_after" ] && cp "$d/up_after" "$d/up"
[ -e "$d/noup_after" ] && touch "$d/noup"
[ -e "$d/norb_after" ] && touch "$d/norb"
[ -e "$d/nocmd_after" ] && touch "$d/nocmd"
[ -e "$d/tmo_after" ] && echo "x androidboot.doha.timeout=1300 y" > "$d/cmdline"
[ -e "$d/susp_after" ] && cp "$d/susp_after" "$d/susp1"
[ -e "$d/term" ] && { rm -f "$d/term"; kill -TERM "$PPID"; sleep 5; }
[ -e "$d/hup" ] && { rm -f "$d/hup"; kill -HUP "$PPID"; sleep 5; }
exit 0
FAKE
	chmod +x "$d/bin/adb" "$d/bin/fakesleep"
}
pw_selftest() {
	local t oldpath=$PATH out
	t=$(mktemp -d) || return 1
	doha_watchdog "${PW_SELFTEST_TIMEOUT:-240}"
	DOHA_PASS=0 DOHA_FAIL=0; pw_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_LOGS=$t/logs PW_SLEEP=$t/bin/fakesleep DOHA_ROOT_SLEEP=0 DOHA_POLL=0 PW_ON=2; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL PW_TCP
	has() { echo "$out" | grep -qE "$1" && echo ok || echo no; }
	go() { cat "$t/log" >> "$t/all" 2> /dev/null; : > "$t/log"; rm -f "$t/irqcalls" "$t/suspcalls" "$t/armed" "$t/alarm" "$t/sleeps"
		out=$( ( DOHA_PASS=0 DOHA_FAIL=0; pw_run "$1" ) 2>&1; echo "rc=$?" ); }
	base() { echo 4 > "$t/irq0"; echo 6 > "$t/irq1"; echo "3 1" > "$t/susp0"; echo "4 2" > "$t/susp1"
		rm -f "$t/nocmd" "$t/emptycmd" "$t/noclear" "$t/sleepfail" "$t/wakeful" "$t/gone" "$t/norb" "$t/irqnone" "$t/cmdline" \
		"$t/up" "$t/noup" "$t/fire" "$t/late" "$t/up_after" "$t/noup_after" "$t/norb_after" "$t/nocmd_after" "$t/tmo_after" "$t/susp_after" "$t/term" "$t/hup"; }
	tmr() { echo "x androidboot.doha.timeout=$1 y" > "$t/cmdline"; }
	# 776b: the dmesg counter must survive zero matches (grep -c exits 1 but prints 0)
	printf '#!/bin/sh\necho "$FAKE_DMESG"\n' > "$t/bin/dmesg"; chmod +x "$t/bin/dmesg"
	doha_expect susp_zero_entries "$(FAKE_DMESG= bash -c "$PW_SUSP_CMD" | awk '{print $2}')" 0
	doha_expect susp_one_entry "$(FAKE_DMESG='[1] PM: suspend entry (deep)' bash -c "$PW_SUSP_CMD" | awk '{print $2}')" 1
	# PASS: count grew, screen Awake; no timer: alarm 90 s then cleared
	base; go ok1
	doha_expect pass_rc "$(has 'rc=0')" ok
	doha_expect pass_line "$(has 'PASS pwrkey wake: pm8941_pwrkey 4 -> 6, suspended in between.*screen Awake')" ok
	doha_expect asks_owner "$(has '>>> OWNER: press the power key ONCE')" ok
	doha_expect alarm_read_back "$(has 'safety alarm armed and read back: \+90 s')" ok
	doha_expect no_timer_alarm_cleared "$(tr '\n' ' ' < "$t/armed")" "90 cleared "
	doha_expect sleep_before_prompt "$(grep -n -E 'KEYCODE_SLEEP|wakealarm' "$t/log" | sed 's/.*\(KEYCODE_SLEEP\|wakealarm\).*/\1/' | tr '\n' ' ')" "wakealarm wakealarm KEYCODE_SLEEP wakealarm wakealarm "
	doha_expect keycode_wakeup_restored "$(grep -c 'KEYCODE_WAKEUP$' "$t/log")" 1
	# timer: deadline re-armed on exit, alarm clamped
	base; echo 'x androidboot.doha.timeout=1300 y' > "$t/cmdline"; go t1
	doha_expect timer_clamped "$(has 'safety alarm clamped to 90 s')" ok
	doha_expect timer_earlier_kept "$(tr '\n' ' ' < "$t/armed")" "90 "
	doha_expect timer_earlier_kept_msg "$(has 'pending alarm in 90 s is not later than the timer deadline .295 s.: left in place')" ok
	# safety alarm fired during the wait, uptime moved on: fresh deadline armed
	base; tmr 1300; touch "$t/fire"; echo 1200 > "$t/up_after"; go s1
	doha_expect stale_uptime_fresh_rearm "$(tr '\n' ' ' < "$t/armed")" "90 95 "
	doha_expect stale_uptime_msg "$(has 'timer deadline re-armed: \+95 s .read back.')" ok
	# alarm later than the deadline: replaced
	base; tmr 1300; touch "$t/late"; echo 1250 > "$t/up_after"; go s2
	doha_expect late_alarm_replaced "$(tr '\n' ' ' < "$t/armed")" "90 45 "
	# deadline already passed: +5 so the timer fires promptly
	base; tmr 1300; touch "$t/fire"; echo 1400 > "$t/up_after"; go s3
	doha_expect passed_deadline_plus5 "$(tr '\n' ' ' < "$t/armed")" "90 5 "
	# uptime unreadable in cleanup: alarm untouched, loud line
	base; tmr 1300; touch "$t/fire" "$t/noup_after"; go s4
	doha_expect noup_untouched "$(tr '\n' ' ' < "$t/armed")" "90 "
	doha_expect noup_loud "$(has 'RE-ARM SKIPPED: .*wakealarm left untouched.*hold power 15 s if it does not return to LineageOS by [0-9][0-9]:[0-9][0-9]')" ok
	# read-back of the re-arm fails: RE-ARM FAILED
	base; tmr 1300; touch "$t/fire" "$t/norb_after"; go s5
	doha_expect rearm_failed_logged "$(has 'RE-ARM FAILED: .*hold power 15 s if it does not return to LineageOS by [0-9][0-9]:[0-9][0-9]')" ok
	doha_expect rearm_failed_in_log "$(grep -c 'RE-ARM FAILED' "$DOHA_LOGS"/s5/pwrkey.txt 2> /dev/null)" 1
	# TCP mode, TERM during the wait: cleanup talks to the TCP serial at once
	base; tmr 1300; touch "$t/fire" "$t/term"; echo 1100 > "$t/up_after"; PW_TCP=10.9.9.9:5555 go c1
	doha_expect term_rc "$(has 'rc=143')" ok
	doha_expect term_one_sleep "$(wc -l < "$t/sleeps")" 1
	doha_expect tcp_cleanup_rearm "$(tr '\n' ' ' < "$t/armed")" "90 195 "
	doha_expect tcp_cleanup_serial "$(grep 'wakealarm; echo +195' "$t/log" | awk '{ print $2 }')" 10.9.9.9:5555
	doha_expect tcp_sleep_cmd_tcp "$(grep 'KEYCODE_SLEEP' "$t/log" | awk '{ print $2 }')" 10.9.9.9:5555
	# HUP runs the cleanup
	base; tmr 1300; touch "$t/fire" "$t/hup"; go h1
	doha_expect hup_rc "$(has 'rc=129')" ok
	doha_expect hup_rearm "$(tr '\n' ' ' < "$t/armed")" "90 295 "
	# bad PW_WAIT / PW_ON: refused before any phone contact
	base; PW_WAIT=abc go v1
	doha_expect bad_wait_refused "$(has 'refusing: PW_WAIT=.abc. is not a whole number')" ok
	doha_expect bad_wait_rc "$(has 'rc=2')" ok
	doha_expect bad_wait_no_adb "$(wc -c < "$t/log")" 0
	base; PW_WAIT=20 go v2
	doha_expect short_wait_refused "$(has 'need PW_WAIT >= 30')" ok
	base; PW_ON=1x go v3
	doha_expect bad_on_refused "$(has 'refusing: PW_ON=')" ok
	base; echo "x androidboot.doha.timeout=1230 y" > "$t/cmdline"; PW_WAIT=150 go t2
	doha_expect timer_clamp_below_wait "$(has 'clamped to 140 s')" ok
	# #256: a timeout outside init's rule (leading zero, 9+ digits, below 60) refuses before anything is armed
	for v in 0090 3000000000 30; do
		base; tmr "$v"; go to_$v
		doha_expect "tmo_${v}_rc" "$(has 'rc=2')" ok
		doha_expect "tmo_${v}_msg" "$(has "odd androidboot.doha.timeout '$v'")" ok
		doha_expect "tmo_${v}_nothing_armed" "$(grep -c -E 'wakealarm|KEYCODE_SLEEP' "$t/log")" 0
	done
	# timer too close: refused, nothing armed or suspended
	base; echo 'x androidboot.doha.timeout=1100 y' > "$t/cmdline"; go t3
	doha_expect close_refused "$(has 'refusing: the bring-up timer reboots')" ok
	doha_expect close_rc "$(has 'rc=2')" ok
	doha_expect close_untouched "$(grep -c -E 'KEYCODE_SLEEP|wakealarm' "$t/log")" 0
	# FAIL: no growth
	base; echo 4 > "$t/irq1"; go f1
	doha_expect nogrow_rc "$(has 'rc=1')" ok
	doha_expect nogrow_line "$(has 'FAIL pwrkey wake: pm8941_pwrkey count did not grow .4 -> 4.*USB')" ok
	# FAIL: count grew, screen stayed off
	base; echo Asleep > "$t/wakeful"; go f2
	doha_expect screenoff_line "$(has "FAIL pwrkey wake: .*screen is not Awake within 2 s .mWakefulness='Asleep'")" ok
	base; touch "$t/irqnone"; go f3
	doha_expect noline "$(has 'FAIL .*no pm8941_pwrkey line')" ok
	# alarm not read back: refused, never suspended
	base; touch "$t/norb"; go r1
	doha_expect noreadback_msg "$(has 'refusing: the safety RTC alarm .*did not read back')" ok
	doha_expect noreadback_rc "$(has 'rc=2')" ok
	doha_expect noreadback_no_sleep "$(grep -c 'KEYCODE_SLEEP' "$t/log")" 0
	doha_expect noreadback_cleared "$(tail -1 "$t/armed")" cleared
	# adb gone after the wait
	base; touch "$t/gone"; go g1
	doha_expect gone_rc "$(has 'rc=1|rc=2')" ok
	# (1) cmdline read fails or is empty: refused, nothing armed, never "no timer"
	base; touch "$t/nocmd"; go k1
	doha_expect nocmd_rc "$(has 'rc=2')" ok
	doha_expect nocmd_msg "$(has "cannot read the phone's /proc/cmdline")" ok
	doha_expect nocmd_nothing_armed "$(grep -c -E 'wakealarm|KEYCODE_SLEEP' "$t/log")" 0
	base; touch "$t/emptycmd"; go k2
	doha_expect emptycmd_rc "$(has 'rc=2')" ok
	doha_expect emptycmd_nothing_armed "$(grep -c -E 'wakealarm|KEYCODE_SLEEP' "$t/log")" 0
	# (2) no-timer cleanup: cmdline unreadable then -> alarm not written 0; timer appeared -> re-arm; clear read back
	base; touch "$t/nocmd_after"; go k3
	doha_expect cleanup_nocmd_untouched "$(tr '\n' ' ' < "$t/armed")" "90 "
	doha_expect cleanup_nocmd_loud "$(has 'RE-ARM SKIPPED: cannot re-read /proc/cmdline')" ok
	base; touch "$t/tmo_after" "$t/fire"; echo 1100 > "$t/up_after"; go k4
	doha_expect cleanup_timer_appeared_no_zero "$(tr '\n' ' ' < "$t/armed")" "90 195 "
	base; touch "$t/noclear"; go k5
	doha_expect clear_failed_loud "$(has "CLEAR FAILED: wakealarm reads back")" ok
	base; go k6
	doha_expect clear_read_back "$(has 'wakealarm cleared .read back.')" ok
	base; tmr 1300; go k7
	doha_expect timer_never_zero_in_cleanup "$(tr '\n' ' ' < "$t/armed")" "90 "
	# (3) PASS needs a suspend: counters flat -> INCONCLUSIVE; reboot -> INCONCLUSIVE; dmesg-only proof ok
	base; echo "3 1" > "$t/susp1"; go p1
	doha_expect nosuspend_inconclusive "$(has 'FAIL INCONCLUSIVE pwrkey wake: .*no proof the phone suspended')" ok
	doha_expect nosuspend_rc "$(has 'rc=1')" ok
	doha_expect nosuspend_no_pass "$(has 'PASS pwrkey wake')" no
	base; echo "x x" > "$t/susp0"; echo "x x" > "$t/susp1"; go p2
	doha_expect unreadable_counters_inconclusive "$(has 'INCONCLUSIVE')" ok
	base; echo "3 1" > "$t/susp0"; echo "3 2" > "$t/susp1"; go p3
	doha_expect dmesg_entry_proof "$(has 'PASS pwrkey wake: .*suspended in between')" ok
	base; echo 5000 > "$t/up"; echo 20 > "$t/up_after"; go p4
	doha_expect rebooted_inconclusive "$(has 'INCONCLUSIVE')" ok
	# (4) KEYCODE_SLEEP failure: refused, cleanup still re-arms
	base; tmr 1300; touch "$t/sleepfail"; go z1
	doha_expect sleepfail_rc "$(has 'rc=2')" ok
	doha_expect sleepfail_msg "$(has 'refusing: KEYCODE_SLEEP failed')" ok
	doha_expect sleepfail_rearmed "$(tr '\n' ' ' < "$t/armed")" "90 "
	# never opens rtc0 device
	cat "$t/log" >> "$t/all"
	doha_expect never_opens_dev_rtc "$(grep -c '/dev/rtc' "$t/all")" 0
	PATH=$oldpath
	doha_refusal_case pwrkey-wake-check.sh "$0" run selftestrun
	rm -rf "$t"; doha_summary "pwrkey-wake-check.sh selftest"
}

case ${1:-} in
selftest) doha_int_default "$@"; pw_selftest; exit $? ;;
run) [ -n "${2:-}" ] || { echo "usage: $0 run <runname>" >&2; exit 2; }
	pw_run "$2"; exit $? ;;
*) echo "usage: $0 run <runname> | selftest" >&2; exit 2 ;;
esac
