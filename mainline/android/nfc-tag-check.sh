#!/bin/bash
# NFC tag check per screen state (doha_android#235). Written at the desk,
# NOT yet run on the phone. The owner holds an NFC tag to the phone when the
# script says so. Drives only the test unit (doha_guard).
#
# Usage: nfc-tag-check.sh run <runname>   (logs: ~/doha/mainline/logs/<runname>/)
#        nfc-tag-check.sh selftest        (fake adb, no phone)
# Env: NFC_TAG_WAIT (seconds to wait per state, default 20),
#      NFC_TOGGLE=1 (also toggle NFC off and on again for the wakeup comparison),
#      NFC_NOPROMPT=1 (don't wait for Enter before each state).
#
# Expected behaviour, read in the 24.0 tree (packages/modules/Nfc/NfcNci,
# NfcService.java MSG_SCREEN_STATE_CHANGED + NativeNfcManager.cpp
# doSetScreenState): tag polling is only switched on for ON_UNLOCKED (the
# SCREEN_POLLING_TAG_MASK is added only for ON_UNLOCKED, or when an NFC
# unlock handler enabled lockscreen polling: not on a stock build).
# With the deviceUnlockListener flag, isDeviceLocked is isKeyguardLocked
# (not isDeviceLocked), and ON_UNLOCKED with the keyguard still showing
# (swipe-only lock) does not poll. So tag polling runs only in ON_UNLOCKED
# with the keyguard dismissed: before step 1 the script reads
# `dumpsys window policy` isKeyguardShowing=, asks the owner to unlock and
# waits (NFC_UNLOCK_WAIT, default 30 s); still showing = INCONCLUSIVE
# (not FAIL), exit 0, and no tag window is run.
#  1. screen on, unlocked (ON_UNLOCKED): discovery expected. PASS = logcat
#     "notifyTagDiscovered: discovered=1" / "onTagRfDiscovered: true" AND the
#     nq-nci IRQ count rises (p1222e: 138 -> 208, T2T tag).
#  2. screen on, locked (ON_LOCKED, keyguard up): polling mask is absent, so
#     NO discovery expected. PASS = none seen. (If the phone has no lock, a
#     wake lands in ON_UNLOCKED: SKIP, the state is unreachable.)
#  3. screen off (OFF_LOCKED, or OFF_UNLOCKED without a lock): the HAL
#     disables DH polling and only listens (card emulation). NO discovery
#     expected. PASS = none seen.
# After step 3 it also READS (informational, never PASS/FAIL; #235, backlog
# 704) the NFC wakeup state: the nq-nci IRQ's /sys/kernel/irq/<n>/wakeup, the
# NFC line(s) of debugfs wakeup_sources (absent when debugfs isn't mounted:
# it does not mount it), /sys/power/suspend_stats/{success,fail} and
# /sys/power/pm_wakeup_irq (the IRQ of the last wake, compared with the NFC
# IRQ). It never suspends, and writes nothing to rtc0/wakealarm.
# With NFC_TOGGLE=1 (opt-in, #235) it also does the NFC-off half: `svc nfc disable`,
# the same wakeup read, `svc nfc enable` (restored on every exit path, see
# tag_nfcoff). Without it NFC is never toggled.
# Only writes: `input keyevent KEYCODE_SLEEP|WAKEUP` (key events, no taps)
# and `logcat -c`. Never toggles NFC without NFC_TOGGLE=1 (must already be on), never unlocks:
# unlock the phone by hand before starting, and again at the end if locked.
set -u
. "$(dirname "$0")/lib/doha-test.sh"
DOHA_SKIP=0
DOHA_INCONC=0
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }
TAG_RE='notifyTagDiscovered: discovered=1|onTagRfDiscovered: true'

tag_wake() { doha_sh input keyevent KEYCODE_WAKEUP > /dev/null 2>&1; }
# tag_inconc msg: a window that could not be judged (adb or a read failed).
tag_inconc() { DOHA_INCONC=$((DOHA_INCONC + 1)); echo "INCONCLUSIVE $*"; }
# tag_wake_end: the last wake. A failed one (adb gone) is reported: the screen may be off.
tag_wake_end() { tag_wake || { tag_inconc "end wake: KEYCODE_WAKEUP failed (adb unreachable?): the screen may still be off"; return 1; }; }
tag_state() { doha_sh dumpsys nfc | sed -n 's/^ *mScreenState=//p' | head -1; }
tag_nfc_on() { doha_sh dumpsys nfc | sed -n 's/^ *mState=//p' | head -1; }
tag_wakefulness() { doha_sh dumpsys power | sed -n 's/^ *mWakefulness=//p' | head -1; }
# tag_keyguard: true|false, or ? when adb failed or the line is missing/empty
# (never taken for "dismissed").
tag_keyguard() {
	local o k
	o=$(doha_sh_out dumpsys window policy) || { echo '?'; return 0; }
	k=$(printf '%s\n' "$o" | sed -n 's/^ *isKeyguardShowing=//p' | head -1 | tr -d '\r ')
	case $k in true|false) echo "$k" ;; *) echo '?' ;; esac
}
# tag_irq: the summed nq-nci IRQ count; rc 1 (nothing printed) when adb failed or it is unreadable.
tag_irq() {
	local o n
	o=$(doha_sh_out 'grep nq-nci /proc/interrupts') || return 1
	n=$(printf '%s\n' "$o" | awk '/nq-nci/ { s = 0; for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) s += $i; print s; exit }')
	[ -n "$n" ] || return 1
	echo "$n"
}
# tag_hits: TAG_RE lines of logcat -d; rc 1 when the read itself failed (adb gone), so
# that an empty answer is not taken for "no discovery".
tag_hits() {
	local o
	o=$(doha_sh_out logcat -d) || return 1
	printf '%s\n' "$o" | grep -E "$TAG_RE" | head -2
	return 0
}
# tag_wakeup: informational reads of the NFC wakeup state (see header).
tag_rd() { doha_sh "cat $1 2>/dev/null" | tr -d '\r' | head -1; }
tag_wakeup() {
	local n w ws ok fl pw
	n=$(doha_sh 'grep nq-nci /proc/interrupts' | awk '/nq-nci/ { sub(":", "", $1); print $1; exit }')
	if [ -n "$n" ]; then w=$(tag_rd "/sys/kernel/irq/$n/wakeup"); echo "info wakeup: nq-nci irq $n wakeup=${w:-absent}"
	else echo "info wakeup: no nq-nci line in /proc/interrupts"; fi
	ws=$(doha_sh 'grep -iE "nfc|nq-nci" /sys/kernel/debug/wakeup_sources 2>/dev/null' | tr -d '\r' | head -2)
	echo "info wakeup: wakeup_sources NFC line: ${ws:-none (or debugfs not mounted)}"
	ok=$(tag_rd /sys/power/suspend_stats/success); fl=$(tag_rd /sys/power/suspend_stats/fail)
	echo "info wakeup: suspend_stats success=${ok:-?} fail=${fl:-?}"
	pw=$(tag_rd /sys/power/pm_wakeup_irq)
	if [ -z "$pw" ]; then echo "info wakeup: pm_wakeup_irq empty (no wake IRQ recorded)"
	elif [ "$pw" = "$n" ]; then echo "info wakeup: last wake IRQ $pw is the NFC IRQ"
	else echo "info wakeup: last wake IRQ $pw is not the NFC IRQ (${n:-?})"; fi
}
# tag_nfcoff (NFC_TOGGLE=1 only, #235): the NFC-off half of the wakeup check. The NFC-on
# read is taken first, then `svc nfc disable`, wait for mState=off, the same
# irq/<n>/wakeup read, and `svc nfc enable` again. TAG_NFC_RESTORE=1 from before the
# disable until NFC is confirmed on again: tag_end_wake (every EXIT/INT/TERM/HUP path)
# re-enables NFC while it is set, so the user's prior state (on, required at entry)
# is restored whatever happens. PASS only for enabled then disabled; the file absent
# (either read) is INCONCLUSIVE.
TAG_NFC_RESTORE=0
tag_nfc_restore() {
	[ "$TAG_NFC_RESTORE" = 1 ] || return 0
	doha_sh svc nfc enable > /dev/null 2>&1 || { echo "WARNING: 'svc nfc enable' failed (adb gone?): NFC may still be off, run it by hand"; return 1; }
	TAG_NFC_RESTORE=0
}
tag_nfcoff() {
	local n won woff i max=${NFC_TOGGLE_WAIT:-10}
	n=$(doha_sh 'grep nq-nci /proc/interrupts' | awk '/nq-nci/ { sub(":", "", $1); print $1; exit }')
	[ -n "$n" ] || { tag_inconc "nfc-off wakeup: no nq-nci line in /proc/interrupts"; return 0; }
	won=$(tag_rd "/sys/kernel/irq/$n/wakeup")
	TAG_NFC_RESTORE=1
	doha_sh svc nfc disable > /dev/null 2>&1
	for i in $(seq 1 "$max"); do [ "$(tag_nfc_on)" = off ] && break; sleep "${DOHA_POLL:-1}"; done
	if [ "$(tag_nfc_on)" != off ]; then tag_nfc_restore; tag_inconc "nfc-off wakeup: mState did not reach off within $max s: not judged (NFC re-enabled)"; return 0; fi
	woff=$(tag_rd "/sys/kernel/irq/$n/wakeup")
	tag_nfc_restore
	echo "info wakeup: nq-nci irq $n wakeup NFC on=${won:-absent}, NFC off=${woff:-absent}"
	if [ -z "$won" ] || [ -z "$woff" ]; then tag_inconc "nfc-off wakeup: irq/$n/wakeup file absent (on='${won:-absent}' off='${woff:-absent}')"
	elif [ "$won" = enabled ] && [ "$woff" = disabled ]; then doha_pass "nfc-off wakeup: enabled with NFC on, disabled with NFC off"
	else doha_fail "nfc-off wakeup: expected enabled then disabled, got '$won' then '$woff'"; fi
}
TAG_GUARDED=0
tag_end_wake() { trap - EXIT; tag_nfc_restore; if [ "$TAG_GUARDED" = 1 ]; then tag_wake || echo "WARNING: could not wake the screen (adb failed): the phone may be asleep"; fi; }
trap tag_end_wake EXIT
trap 'tag_end_wake; exit 130' INT
trap 'tag_end_wake; exit 143' TERM
trap 'tag_end_wake; exit 129' HUP

# tag_settle: give NfcService time to apply the new screen state.
tag_settle() { sleep "${NFC_SETTLE:-3}"; }
# tag_window label want(yes|no) : prompt, clear logcat, wait, judge.
tag_window() {
	local lb=$1 want=$2 wait=${NFC_TAG_WAIT:-20} a b dl hit='' h st logfail=0 irqok=1
	st=$(tag_state)
	echo "[$lb] NfcService mScreenState=${st:-?}"
	if [ -z "${NFC_NOPROMPT:-}" ]; then echo "Press Enter, then hold the tag to the phone ($lb)."; read -r _ || true; fi
	# a failed clear leaves lines of the earlier window in logcat: no verdict then
	doha_sh_out logcat -c > /dev/null || { tag_inconc "$lb: logcat -c failed (adb unreachable?): not judged"; return 0; }
	a=$(tag_irq) || a=''
	if [ "$want" = yes ]; then echo ">>> HOLD THE TAG TO THE PHONE NOW ($wait s) <<<"
	else echo ">>> HOLD THE TAG TO THE PHONE NOW ($wait s); no discovery is expected in this state <<<"; fi
	dl=$(( $(date +%s) + wait ))
	while [ "$(date +%s)" -lt "$dl" ]; do
		h=$(tag_hits) || logfail=1
		[ -n "$h" ] && hit=$h
		[ -n "$hit" ] && [ "$want" = yes ] && break
		sleep "${DOHA_POLL:-1}"
	done
	if [ -z "$hit" ]; then h=$(tag_hits) && logfail=0 || logfail=1; hit=$h; fi
	doha_sh logcat -d | grep -E 'libnfc_nci|NfcService|NxpHal' | doha_redact > "$L/logcat-$lb.txt"
	b=$(tag_irq) || b=''
	echo "irq $lb: ${a:-?} -> ${b:-?}"
	case $a in ''|*[!0-9]*) irqok=0 ;; esac
	case $b in ''|*[!0-9]*) irqok=0 ;; esac
	if [ "$want" = yes ]; then
		if [ -n "$hit" ] && [ "$irqok" = 0 ]; then tag_inconc "$lb: tag in logcat but the nq-nci IRQ count is unreadable: cannot confirm"
		elif [ -n "$hit" ] && [ "$b" -gt "$a" ]; then doha_pass "$lb: tag discovered (log + IRQ +$((b - a)))"
		elif [ -n "$hit" ]; then doha_fail "$lb: tag in logcat but the IRQ count did not rise ($a -> $b)"
		elif [ "$logfail" = 1 ]; then tag_inconc "$lb: logcat unreadable at the end of the window (adb unreachable?): not judged"
		elif [ "$irqok" = 0 ]; then doha_fail "$lb: no tag discovered within $wait s (no log line; IRQ unreadable)"
		elif [ "$b" -gt "$a" ]; then doha_fail "$lb: IRQ rose (+$((b - a))) but no notifyTagDiscovered in logcat"
		else doha_fail "$lb: no tag discovered within $wait s (no log line, no IRQ)"; fi
	else
		if [ -n "$hit" ]; then doha_fail "$lb: tag discovered although NfcService should not poll in this state: $(echo "$hit" | head -1 | cut -c1-120)"
		elif [ "$logfail" = 1 ]; then tag_inconc "$lb: logcat unreadable (adb unreachable?): cannot tell that no discovery happened"
		elif [ "$irqok" = 0 ]; then tag_inconc "$lb: nq-nci IRQ count unreadable ($a -> $b): cannot confirm no discovery"
		else doha_pass "$lb: no discovery, as expected"
			[ "$b" -gt "$a" ] && echo "note $lb: IRQ rose +$((b - a)) (informational)"; fi
	fi
}

tag_run() {
	local run=$1 st w kg
	doha_guard || return 2
	TAG_GUARDED=1
	L=$(doha_logdir "$run") || return 2
	echo "Read-only apart from KEYCODE_WAKEUP/KEYCODE_SLEEP key events and logcat -c. Unlock the phone yourself before starting."
	[ "$(tag_nfc_on)" = on ] || { doha_fail "NFC is not on (dumpsys nfc mState='$(tag_nfc_on)'): not toggling it, run 'svc nfc enable' first"; tag_end; return $?; }
	# 1. ON_UNLOCKED, keyguard dismissed (else NfcService doesn't poll)
	tag_wake; tag_settle; st=$(tag_state)
	# only an explicit isKeyguardShowing=false counts as unlocked; "?" (adb failed or
	# empty read) is unknown and treated like "still showing"
	kg=$(tag_keyguard)
	if [ "$st" = ON_UNLOCKED ] && [ "$kg" != false ]; then
		echo ">>> UNLOCK THE PHONE NOW: the keyguard is still showing or unreadable (${NFC_UNLOCK_WAIT:-30} s) <<<"
		local dl=$(( $(date +%s) + ${NFC_UNLOCK_WAIT:-30} ))
		while [ "$(date +%s)" -lt "$dl" ] && [ "$kg" != false ]; do sleep "${DOHA_POLL:-1}"; kg=$(tag_keyguard); done
		tag_settle; st=$(tag_state); kg=$(tag_keyguard)
	fi
	if [ "$st" = ON_UNLOCKED ] && [ "$kg" = true ]; then
		tag_inconc "on-unlocked: keyguard still showing (isKeyguardShowing=true): NfcService doesn't poll then; unlock and rerun"
	elif [ "$st" = ON_UNLOCKED ] && [ "$kg" != false ]; then
		tag_inconc "on-unlocked: keyguard state unreadable (adb or dumpsys window policy failed): not run; rerun"
	elif [ "$st" = ON_UNLOCKED ]; then tag_window on-unlocked yes
	else doha_fail "on-unlocked: screen state is '${st:-?}', not ON_UNLOCKED: unlock the phone first"; fi
	# 2. ON_LOCKED: sleep, wake: the keyguard comes up if there is a lock
	doha_sh input keyevent KEYCODE_SLEEP > /dev/null 2>&1; sleep 1; tag_wake; tag_settle; st=$(tag_state)
	if [ "$st" = ON_LOCKED ]; then tag_window on-locked no
	else doha_skip "on-locked: screen state after wake is '${st:-?}' (no lock set, so ON_LOCKED is unreachable)"; fi
	# 3. screen off
	doha_sh input keyevent KEYCODE_SLEEP > /dev/null 2>&1; tag_settle
	w=$(tag_wakefulness); st=$(tag_state)
	if [ "$w" != Asleep ]; then doha_fail "screen-off: mWakefulness='$w', not Asleep"
	else case $st in OFF_LOCKED|OFF_UNLOCKED) echo "screen-off: state $st (no lock set means OFF_UNLOCKED; polling is off in both)"; tag_window screen-off no ;;
		*) doha_fail "screen-off: NfcService mScreenState='${st:-?}', not OFF_*" ;; esac; fi
	tag_wakeup | tee "$L/wakeup.txt"
	if [ -n "${NFC_TOGGLE:-}" ]; then tag_nfcoff > "$L/nfcoff.txt"; cat "$L/nfcoff.txt" | tee -a "$L/wakeup.txt"; tag_nfc_restore; fi  # no pipe into tag_nfcoff: it sets the counters and TAG_NFC_RESTORE
	tag_wake_end
	tag_end
}
tag_end() {
	echo "nfc-tag-check: $DOHA_PASS passed, $DOHA_FAIL failed, $DOHA_SKIP skipped, $DOHA_INCONC inconclusive" | tee "${L:-/dev/null}/summary.txt" 2> /dev/null
	[ "$DOHA_FAIL" = 0 ]
}

# ---- selftest ---------------------------------------------------------------
# Fake adb state files: scr (on_unlocked|on_locked|off_locked|off_unlocked),
# lock (a lock is set: wake lands in on_locked), nonfc (NFC off), tag_<state>
# (a tag "is discovered" while the phone is in that screen state: the real
# p1222e log lines appear and the IRQ rises), nolog (IRQ but no log lines),
# noirq (log lines but no IRQ), kg (keyguard showing; kgunlock: it goes away
# at the 3rd isKeyguardShowing read), wake_en/wake_dis (irq wakeup file reads
# enabled/disabled; neither: file absent), wsrc (wakeup_sources has an NFC
# line, fixture wakeup-sources.txt), wirq (pm_wakeup_irq = the NFC IRQ, else
# empty), awake (stays Awake after SLEEP).
tag_fake() {
	local d=$1 f=$(dirname "$0")/tests/fixtures/nfc-tag; mkdir -p "$d/bin"
	echo TESTUNIT01 > "$d/serial"; echo on_unlocked > "$d/scr"; echo 138 > "$d/irq"; cp -r "$f" "$d/fx"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; root|wait-for-device) exit 0 ;; shell) shift ;; *) exit 0 ;; esac
s=$(cat "$d/scr"); tag=; [ -e "$d/tag_$s" ] && tag=1
# doha_sh_out appends "; echo DOHA_EOT": strip it, echo the marker at the end
eot=; case "$*" in *"; echo DOHA_EOT") eot=1; set -- "${*%; echo DOHA_EOT}" ;; esac
# failure injection: adb fails (rc 1, no output, no marker)
case "$*" in
"logcat -d") [ -e "$d/logdead" ] && exit 1; [ -e "$d/logdead_off" ] && case $s in off_*) exit 1 ;; esac
	[ -e "$d/slowoff" ] && case $s in off_*) exec sleep 30 ;; esac ;;
"logcat -c") [ -e "$d/clrdead" ] && exit 1; [ -e "$d/clrdead_off" ] && case $s in off_*) exit 1 ;; esac ;;
"grep nq-nci /proc/interrupts") [ -e "$d/irqdead" ] && exit 1 ;;
"dumpsys window policy") [ -e "$d/kgdead" ] && exit 1; [ -e "$d/kgempty" ] && { [ -n "$eot" ] && echo DOHA_EOT; exit 0; } ;;
"input keyevent KEYCODE_WAKEUP") c=$(cat "$d/wkc" 2>/dev/null || echo 0); echo $((c + 1)) > "$d/wkc"
	[ -e "$d/wakedead" ] && [ "$c" -ge 2 ] && exit 1 ;;
esac
case "$*" in
true) ;;
"id -u") echo 0 ;;
"input keyevent KEYCODE_WAKEUP") case $s in off_*) if [ -e "$d/lock" ]; then echo on_locked > "$d/scr"; else echo on_unlocked > "$d/scr"; fi ;; esac ;;
"input keyevent KEYCODE_SLEEP") if [ -e "$d/lock" ]; then echo off_locked > "$d/scr"; else echo off_unlocked > "$d/scr"; fi ;;
"svc nfc disable") [ -e "$d/stuck" ] || touch "$d/nonfc" ;;
"svc nfc enable") [ -e "$d/enabledead" ] && exit 1; rm -f "$d/nonfc" ;;
"dumpsys nfc") if [ -e "$d/nonfc" ]; then echo mState=off; else echo mState=on; fi
	echo "mScreenState=$(echo "$s" | tr a-z A-Z)" ;;
"dumpsys window policy") if [ -e "$d/kg" ]; then echo "  isKeyguardShowing=true"
	elif [ -e "$d/kgunlock" ]; then c=$(cat "$d/kgc" 2>/dev/null || echo 0); echo $((c + 1)) > "$d/kgc"; [ "$c" -lt 2 ] && echo "  isKeyguardShowing=true" || echo "  isKeyguardShowing=false"
	else echo "  isKeyguardShowing=false"; fi ;;
"dumpsys power") case $s in off_*) [ -e "$d/awake" ] && echo "  mWakefulness=Awake" || echo "  mWakefulness=Asleep" ;; *) echo "  mWakefulness=Awake" ;; esac ;;
"logcat -c") : > "$d/cleared" ;;
"logcat -d") echo "12-22 11:00:00.000   442  1471 E NxpTml  : NFCC - Error in Read....."
	[ -n "$tag" ] && [ ! -e "$d/nolog" ] && cat "$d/fx/logcat-tag.txt" ;;
"cat /sys/kernel/irq/164/wakeup 2>/dev/null") [ -e "$d/nonfc" ] && { [ -e "$d/off_en" ] && echo enabled; [ -e "$d/off_dis" ] && echo disabled; exit 0; }
	[ -e "$d/wake_en" ] && echo enabled; [ -e "$d/wake_dis" ] && echo disabled ;;
'grep -iE "nfc|nq-nci" /sys/kernel/debug/wakeup_sources 2>/dev/null') [ -e "$d/wsrc" ] && cat "$d/fx/wakeup-sources.txt" ;;
"cat /sys/power/suspend_stats/success 2>/dev/null") echo 12 ;;
"cat /sys/power/suspend_stats/fail 2>/dev/null") echo 0 ;;
"cat /sys/power/pm_wakeup_irq 2>/dev/null") [ -e "$d/wirq" ] && echo 164 ;;
"grep nq-nci /proc/interrupts")
	n=$(cat "$d/irq"); [ -n "$tag" ] && [ ! -e "$d/noirq" ] && n=$((n + 70)); echo $n > "$d/irq"
	printf ' 164: %10s          0          0          0          0          0          0  msmgpio          85 Level     nq-nci\n' "$n" ;;
esac
[ -n "$eot" ] && echo DOHA_EOT
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
# tag_sigcase DIR SIG RC: `run` for real, INT/HUP ignored at entry, fake logcat -d hangs
# while the screen is off; send SIG there; expect exit RC promptly and the screen awake.
tag_sigcase() {
	local d=$1 sg=$2 want=$3 pid i t0 rc
	clr; touch "$d/lock" "$d/tag_on_unlocked" "$d/slowoff"; : > "$d/log"; echo on_unlocked > "$d/scr"; echo 138 > "$d/irq"; rm -f "$d/wkc"
	AT=3 bash -c 'trap "" INT HUP; exec bash "$0" run "$1"' "$0" "sig$sg" > "$d/sig.out" 2>&1 &
	pid=$!
	for i in $(seq 1 150); do grep -q '^screen-off: state' "$d/sig.out" && break; sleep 0.1; done
	sleep 0.5; cat "$d/scr" > "$d/scr.before"
	t0=$(date +%s); kill -"$sg" "$pid"; wait "$pid"; rc=$?
	rm -f "$d/slowoff"
	doha_expect "sig_${sg}_asleep_before" "$(cat "$d/scr.before")" off_locked
	doha_expect "sig_${sg}_rc" "$rc" "$want"
	doha_expect "sig_${sg}_prompt" "$([ $(( $(date +%s) - t0 )) -le 10 ] && echo fast || echo slow)" fast
	doha_expect "sig_${sg}_awake" "$(cat "$d/scr")" on_locked
	doha_expect "sig_${sg}_no_verdict" "$(grep -c -E '^(PASS|FAIL) screen-off' "$d/sig.out")" 0
	pkill -f "sleep 30" -P "$pid" 2> /dev/null; true
}
tag_selftest() {
	local t oldpath=$PATH out; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0 DOHA_INCONC=0; tag_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_ROOT_SLEEP=0 DOHA_LOGS=$t/logs DOHA_POLL=1 NFC_TAG_WAIT=1 NFC_SETTLE=0 NFC_NOPROMPT=1 NFC_UNLOCK_WAIT=2; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	local n=0
	go() { n=$((n + 1)); : > "$t/log"; echo on_unlocked > "$t/scr"; echo 138 > "$t/irq"; rm -f "$t/wkc"
		out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0 DOHA_INCONC=0; tag_run "run$n"; echo "rc=$?" ); }
	has() { echo "$out" | grep -qE "$1" && echo ok || echo no; }
	clr() { rm -f "$t"/tag_* "$t"/lock "$t"/nonfc "$t"/off_en "$t"/off_dis "$t"/stuck "$t"/enabledead "$t"/noirq "$t"/nolog "$t"/awake "$t"/kg "$t"/kgunlock "$t"/kgc "$t"/wake_en "$t"/wake_dis "$t"/wsrc "$t"/wirq "$t"/logdead "$t"/logdead_off "$t"/slowoff "$t"/clrdead "$t"/clrdead_off "$t"/irqdead "$t"/kgdead "$t"/kgempty "$t"/wakedead "$t"/wkc; }
	# lock set, tag only in on_unlocked (the expected behaviour): all PASS
	clr; touch "$t/lock" "$t/tag_on_unlocked"; go a
	doha_expect exp_rc "$(has 'rc=0')" ok
	doha_expect exp_counts "$(has '3 passed, 0 failed, 0 skipped')" ok
	doha_expect exp_unlocked_pass "$(has 'PASS on-unlocked: tag discovered \(log \+ IRQ \+70\)')" ok
	doha_expect exp_locked_pass "$(has 'PASS on-locked: no discovery, as expected')" ok
	doha_expect exp_off_pass "$(has 'PASS screen-off: no discovery, as expected')" ok
	doha_expect exp_state_shown "$(has 'screen-off: state OFF_LOCKED')" ok
	doha_expect exp_hold_prompt "$(has 'HOLD THE TAG TO THE PHONE NOW')" ok
	doha_expect exp_woken_at_end "$(cat "$t/scr")" on_locked
	doha_expect exp_logs "$([ -s "$t/logs/run1/logcat-on-unlocked.txt" ] && echo y)" y
	# no tag anywhere: step 1 FAILs, the others PASS
	clr; touch "$t/lock"; go b
	doha_expect notag_unlocked_fails "$(has 'FAIL on-unlocked: no tag discovered')" ok
	doha_expect notag_rc "$(has 'rc=1')" ok
	doha_expect notag_others_pass "$(has '2 passed, 1 failed')" ok
	# log without IRQ and IRQ without log
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/noirq"; go c; doha_expect noirq_fails "$(has 'FAIL on-unlocked: tag in logcat but the IRQ')" ok
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/nolog"; go d; doha_expect nolog_fails "$(has 'FAIL on-unlocked: IRQ rose .* no notifyTagDiscovered')" ok
	# discovery while locked or off is a FAIL (would contradict the NfcService reading)
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/tag_on_locked"; go e; doha_expect locked_disc_fails "$(has 'FAIL on-locked: tag discovered although')" ok
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/tag_off_locked"; go f; doha_expect off_disc_fails "$(has 'FAIL screen-off: tag discovered although')" ok
	# no lock set: on-locked SKIP, screen-off is OFF_UNLOCKED and passes
	clr; touch "$t/tag_on_unlocked"; go g
	doha_expect nolock_skip "$(has 'SKIP on-locked')" ok
	doha_expect nolock_off_pass "$(has 'PASS screen-off: no discovery')" ok
	doha_expect nolock_rc "$(has 'rc=0')" ok
	# screen does not go to sleep: FAIL, no tag window
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/awake"; go h; doha_expect awake_fails "$(has "FAIL screen-off: mWakefulness='Awake'")" ok
	# NFC off: refuses, does not toggle
	clr; touch "$t/nonfc"; go i
	doha_expect nfcoff_fails "$(has 'FAIL NFC is not on')" ok
	doha_expect nfcoff_no_svc "$(grep -c 'svc nfc' "$t/log")" 0
	# NFC_TOGGLE=1: on read enabled, off read disabled: PASS, NFC restored, enable last
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/wake_en" "$t/off_dis"; NFC_TOGGLE=1 go t1
	doha_expect tog_pass "$(has 'PASS nfc-off wakeup: enabled with NFC on, disabled with NFC off')" ok
	doha_expect tog_counts "$(has '4 passed, 0 failed, 0 skipped')" ok
	doha_expect tog_restored "$([ -e "$t/nonfc" ] && echo off || echo on)" on
	doha_expect tog_enable_after_disable "$(grep -E 'svc nfc' "$t/log" | sed 's/; echo DOHA_EOT//; s/^-s [A-Z0-9]* //' | tr '\n' ,)" 'shell svc nfc disable,shell svc nfc enable,'
	# still enabled with NFC off: FAIL, still restored
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/wake_en" "$t/off_en"; NFC_TOGGLE=1 go t2
	doha_expect tog_fail "$(has 'FAIL nfc-off wakeup: expected enabled then disabled')" ok
	doha_expect tog_fail_restored "$([ -e "$t/nonfc" ] && echo off || echo on)" on
	# file absent: INCONCLUSIVE
	clr; touch "$t/lock" "$t/tag_on_unlocked"; NFC_TOGGLE=1 go t3
	doha_expect tog_absent "$(has 'INCONCLUSIVE nfc-off wakeup: irq/164/wakeup file absent')" ok
	doha_expect tog_absent_restored "$([ -e "$t/nonfc" ] && echo off || echo on)" on
	# mState never reaches off: INCONCLUSIVE, enable still sent
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/wake_en" "$t/stuck"; NFC_TOGGLE=1 NFC_TOGGLE_WAIT=2 go t4
	doha_expect tog_stuck "$(has 'INCONCLUSIVE nfc-off wakeup: mState did not reach off')" ok
	doha_expect tog_stuck_enable "$(grep -c 'svc nfc enable' "$t/log")" 1
	# default (no NFC_TOGGLE): NFC never toggled even on the happy path
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/wake_en"; go t5
	doha_expect notog_no_svc "$(grep -c 'svc nfc' "$t/log")" 0
	# TERM while waiting for mState=off (disable did not take): the trap re-enables NFC
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/wake_en" "$t/stuck"; : > "$t/log"; echo on_unlocked > "$t/scr"; rm -f "$t/wkc"
	NFC_TOGGLE=1 NFC_TOGGLE_WAIT=60 bash -c 'trap "" INT HUP; exec bash "$0" run sigtog' "$0" > "$t/tog.out" 2>&1 &
	local tp=$! j
	for j in $(seq 1 150); do grep -q 'svc nfc disable' "$t/log" && break; sleep 0.1; done
	sleep 1; kill -TERM "$tp"; wait "$tp"; local trc=$?
	doha_expect togsig_rc "$trc" 143
	doha_expect togsig_enable "$(grep -c 'svc nfc enable' "$t/log")" 1
	doha_expect togsig_restored "$([ -e "$t/nonfc" ] && echo off || echo on)" on
	clr
	# keyguard still showing at step 1: INCONCLUSIVE, no tag window, not FAIL
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/kg"; go k
	doha_expect kg_inconclusive "$(has 'INCONCLUSIVE on-unlocked: keyguard still showing')" ok
	doha_expect kg_no_fail "$(has '0 failed')" ok
	doha_expect kg_rc "$(has 'rc=0')" ok
	doha_expect kg_prompted "$(has 'UNLOCK THE PHONE NOW')" ok
	doha_expect kg_no_window "$(echo "$out" | grep -c 'on-unlocked: tag')" 0
	# keyguard shown, owner unlocks during the wait: normal PASS
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/kgunlock"; go l
	doha_expect kgu_pass "$(has 'PASS on-unlocked: tag discovered')" ok
	doha_expect kgu_prompted "$(has 'UNLOCK THE PHONE NOW')" ok
	# keyguard dismissed (default fake): no prompt
	clr; touch "$t/lock" "$t/tag_on_unlocked"; go m
	doha_expect kgd_no_prompt "$(has 'UNLOCK THE PHONE NOW')" no
	# wakeup reads: informational, enabled + NFC wakeup source + NFC woke last
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/wake_en" "$t/wsrc" "$t/wirq"; go n
	doha_expect wk_enabled "$(has 'info wakeup: nq-nci irq 164 wakeup=enabled')" ok
	doha_expect wk_source "$(has 'wakeup_sources NFC line: nq-nci')" ok
	doha_expect wk_stats "$(has 'suspend_stats success=12 fail=0')" ok
	doha_expect wk_irq_nfc "$(has 'last wake IRQ 164 is the NFC IRQ')" ok
	doha_expect wk_counts_unchanged "$(has '3 passed, 0 failed, 0 skipped')" ok
	doha_expect wk_logged "$([ -s "$t/logs/run$n/wakeup.txt" ] && echo y)" y
	# wakeup file absent, no source, no wake IRQ: still informational only
	clr; touch "$t/lock" "$t/tag_on_unlocked"; go o
	doha_expect wk_absent "$(has 'nq-nci irq 164 wakeup=absent')" ok
	doha_expect wk_nosrc "$(has 'NFC line: none')" ok
	doha_expect wk_noirq "$(has 'pm_wakeup_irq empty')" ok
	doha_expect wk_absent_rc "$(has 'rc=0')" ok
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/wake_dis"; go q
	doha_expect wk_disabled "$(has 'wakeup=disabled')" ok
	# only key events, logcat -c and reads
	clr; touch "$t/lock" "$t/tag_on_unlocked"; go j
	grep -vE '^(-s [A-Z0-9]+ )?(devices|get-state|root|wait-for-device|shell (true|id -u|input keyevent KEYCODE_(SLEEP|WAKEUP)|dumpsys (nfc|power|window policy)|logcat (-c|-d)|grep nq-nci /proc/interrupts|cat \/sys\/(kernel\/irq\/164\/wakeup|power\/(suspend_stats\/(success|fail)|pm_wakeup_irq)) 2>\/dev\/null|grep -iE "nfc\|nq-nci" \/sys\/kernel\/debug\/wakeup_sources 2>\/dev\/null)(; echo DOHA_EOT)?)$' "$t/log" > "$t/bad" || true
	doha_expect only_allowed_commands "$([ -s "$t/bad" ] && head -3 "$t/bad" || echo clean)" clean
	doha_expect no_taps "$(grep -cE 'input (tap|swipe|text)' "$t/log")" 0
	# adb lost during a "no discovery expected" window: never a PASS
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/logdead_off"; go r
	doha_expect adbloss_off_not_pass "$(has 'PASS screen-off')" no
	doha_expect adbloss_off_inconc "$(has 'INCONCLUSIVE screen-off: logcat unreadable')" ok
	doha_expect adbloss_off_counts "$(has '2 passed, 0 failed, 0 skipped, 1 inconclusive')" ok
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/logdead"; go s
	doha_expect adbloss_all_not_pass "$(has 'PASS ')" no
	doha_expect adbloss_all_inconc "$(echo "$out" | grep -c '^INCONCLUSIVE')" 3
	# logcat -c failing: no verdict (stale lines would count)
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/clrdead_off"; go u
	doha_expect clrdead_inconc "$(has 'INCONCLUSIVE screen-off: logcat -c failed')" ok
	doha_expect clrdead_not_pass "$(has 'PASS screen-off')" no
	# unreadable IRQ: INCONCLUSIVE, not a note; a tag line without IRQ is not a PASS
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/irqdead"; go v
	doha_expect irqdead_off_inconc "$(has 'INCONCLUSIVE screen-off: nq-nci IRQ count unreadable')" ok
	doha_expect irqdead_locked_inconc "$(has 'INCONCLUSIVE on-locked: nq-nci IRQ count unreadable')" ok
	doha_expect irqdead_yes_inconc "$(has 'INCONCLUSIVE on-unlocked: tag in logcat but the nq-nci IRQ count is unreadable')" ok
	doha_expect irqdead_no_pass "$(has 'PASS ')" no
	# an empty or failed keyguard read is not "unlocked": no tag window
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/kgempty"; go w
	doha_expect kgempty_inconc "$(has 'INCONCLUSIVE on-unlocked: keyguard state unreadable')" ok
	doha_expect kgempty_no_window "$(echo "$out" | grep -c 'on-unlocked: tag')" 0
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/kgdead"; go x
	doha_expect kgdead_inconc "$(has 'INCONCLUSIVE on-unlocked: keyguard state unreadable')" ok
	doha_expect kgdead_no_window "$(echo "$out" | grep -c 'on-unlocked: tag')" 0
	# the end wake fails: reported, not silent
	clr; touch "$t/lock" "$t/tag_on_unlocked" "$t/wakedead"; go y
	doha_expect endwake_reported "$(has 'INCONCLUSIVE end wake: KEYCODE_WAKEUP failed')" ok
	# signals while the screen is off and a window is stuck in a slow logcat read, with
	# INT and HUP ignored at entry (`&`, nohup): `run` must reset them, the screen ends awake
	for sg in TERM:143 HUP:129 INT:130; do tag_sigcase "$t" "${sg%:*}" "${sg#*:}"; done
	PATH=$oldpath
	doha_refusal_case nfc-tag-check.sh "$0" run selftestrun
	rm -rf "$t"; doha_summary "nfc-tag-check.sh selftest"
}

case ${1:-} in
selftest) doha_int_default "$@"; tag_selftest; exit $? ;;
run) doha_int_default "$@"; [ -n "${2:-}" ] || { echo "usage: $0 run <runname>" >&2; exit 2; }
	tag_run "$2"; exit $? ;;
*) echo "usage: $0 run <runname> | selftest" >&2; exit 2 ;;
esac
