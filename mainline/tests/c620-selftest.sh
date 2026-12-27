#!/bin/bash
# Host selftest of mainline/android/tools/c620-cable-suspend.sh (backlog 634,
# doha_android#195). The script writes /sys/class/udc/*/soft_connect, the RTC
# wakealarm and adb_enabled as root, so the rules of the skill's "Hardware
# rules" are tested here on a fake sysfs tree, a fake clock and fake
# getprop/settings/input/dumpsys/sleep:
#   - an arm is "echo 0; echo +M" with M = min(WAKE, deadline - now), at
#     least 1, and the RTC is never left at 0
#   - every suspend happens with soft_connect at "disconnect"
#   - `connect` and adb_enabled 1 are written on every exit path (normal,
#     TERM, INT, early TERM), and the deadline is re-armed
#   - no timer deadline, a deadline too close for hold mode, or a second
#     instance: refused, nothing touched
# The script takes its paths from C620_* variables and a hook file
# (C620_HOOK) that models the RTC (+M becomes an absolute time) and the
# suspend (the fake sleep jumps the clock to the armed alarm while the
# wake lock is released). Phone-free: no adb. Usage: bash c620-selftest.sh
# Background shells start with SIGINT (nohup: SIGHUP) ignored and a shell cannot trap
# that: doha_int_default re-execs once with both at their default so the INT/HUP cases
# test the script's trap.
. "$(dirname "$0")/../android/lib/doha-test.sh"
doha_int_default "$@"
d=$(cd "$(dirname "$0")" && pwd)
SCRIPT=${C620_SCRIPT:-$d/../android/tools/c620-cable-suspend.sh}
T0=$(mktemp -d) || exit 1; [ -z "$KEEP" ] || echo "kept $T0"
trap '[ -n "$KEEP" ] || rm -rf "$T0"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }
expect() { [ "$2" = "$3" ] && ok || bad "$1: got '$2', want '$3'"; }

# world DIR TIMEOUT: a fresh fake phone in DIR (TIMEOUT empty = no timer)
world() {
	local w=$1
	rm -rf "$w"; mkdir -p "$w/bin" "$w/sys/suspend_stats" "$w/udc" "$w/rtc" "$w/dbg" "$w/wk"
	echo "100.00 0.00" > "$w/uptime"
	echo 1000100 > "$w/rtc/since_epoch"; echo 0 > "$w/rtc/wakealarm"
	for f in success fail failed_suspend; do echo 0 > "$w/sys/suspend_stats/$f"; done
	echo "(none)" > "$w/sys/suspend_stats/last_failed_dev"
	echo init > "$w/udc/soft_connect"; echo "configured" > "$w/udc/state"
	: > "$w/dbg/wakeup_sources"; : > "$w/calls"; : > "$w/rtclog"; : > "$w/suspends"
	echo 1 > "$w/held"; echo "$2" > "$w/timeout"   # the script holds c620 before the hook is sourced
	cat > "$w/hook.sh" <<'HOOK'
# test seams of c620-cable-suspend.sh, sourced after its functions
hold() { echo c620 > $PW/wake_lock; echo 1 > "$W/held"; cat "$RTC" >> "$W/holdrtc"; }
release() { echo c620 > $PW/wake_unlock; echo 0 > "$W/held"; }
rtc_write() {
	echo "$1" >> "$W/rtclog"
	case $1 in
	+*) [ -e "$W/rtcdrop" ] && return 0
	    read s < "$SINCE"; echo $(( s + ${1#+} )) > "$RTC"; echo "$(( s + ${1#+} )) ${1#+}" >> "$W/rtcabs" ;;
	*) echo "$1" > "$RTC" ;;
	esac
}
spin() { sleep 1; }
HOOK
	cat > "$w/bin/getprop" <<'F'
#!/bin/sh
case $1 in ro.boot.doha.timeout) cat "$W/timeout";; sys.usb.state) echo ffs;; esac
F
	cat > "$w/bin/settings" <<'F'
#!/bin/sh
echo "settings $* | soft_connect=$(cat "$W/udc/soft_connect")" >> "$W/calls"
F
	cat > "$w/bin/input" <<'F'
#!/bin/sh
echo "input $* | soft_connect=$(cat "$W/udc/soft_connect")" >> "$W/calls"
F
	printf '#!/bin/sh\necho "  mWakefulness=Asleep"\n' > "$w/bin/dumpsys"
	printf '#!/bin/sh\necho "[    1.0] dmesg"\nwhile read _; do echo "[    2.0] PM: suspend entry (s2idle)"; done < "$W/suspends"\n' > "$w/bin/dmesg"
	# sleep N: clock += N; if the wake lock is released and an alarm is armed,
	# the phone suspends (soft_connect recorded) and wakes at the alarm. A
	# kill file "SIG UPTIME" delivers that signal to the script at that time.
	cat > "$w/bin/sleep" <<'F'
#!/bin/sh
# barrier (race cases only): the first sleep of each script shell, which is the
# C620_LOCK_PAUSE one, waits until both instances have reached it, so neither can
# finish and release the lock before the other has looked at it. Waits on files,
# not on timing; /bin/sleep is the real one (at most 20 s, then the case fails).
if [ -e "$W/barrier" ] && [ ! -e "$W/at.$PPID" ]; then
	: > "$W/at.$PPID"; i=0
	while [ "$(ls "$W"/at.* 2> /dev/null | wc -l)" -lt 2 ] && [ $i -lt 400 ]; do /bin/sleep 0.05; i=$((i + 1)); done
fi
read u _ < "$W/uptime"; u=${u%.*}; u=$((u + ${1%.*}))
read a < "$W/rtc/wakealarm"; read h < "$W/held"; read s < "$W/rtc/since_epoch"
if [ "$h" = 0 ] && [ "$a" -gt 0 ]; then
	echo "soft_connect=$(cat "$W/udc/soft_connect") state=$(cat "$W/udc/state")" >> "$W/suspends"
	read n < "$W/sys/suspend_stats/success"; echo $((n + 1)) > "$W/sys/suspend_stats/success"
	u=$((a - 1000000)); echo 0 > "$W/rtc/wakealarm"   # RTC fired
fi
echo "$u 0.00" > "$W/uptime"; echo $((u + 1000000)) > "$W/rtc/since_epoch"
if [ "$u" -gt 60000 ]; then touch "$W/runaway"; kill -KILL $PPID; fi
if [ -s "$W/killat" ]; then
	read sig at < "$W/killat"
	# a second line is a second signal, sent at the next sleep after the first
	[ "$u" -ge "$at" ] && { sed -i 1d "$W/killat"; [ -e "$W/connfail" ] && { mv "$W/connfail" "$W/connfail2"; chmod 444 "$W/udc/soft_connect"; }; kill -$sig $PPID; }
elif [ -e "$W/connfail2" ]; then rm "$W/connfail2"; chmod 644 "$W/udc/soft_connect"
fi
exit 0
F
	chmod +x "$w/bin/"*
}
# runc DIR script args...: run the script in the world, rc in DIR/rc
runc() {
	local w=$1 s=$2; shift 2
	( export W=$w PATH=$w/bin:$PATH C620_DIR=$w/out C620_UDC=$w/udc C620_RTC=$w/rtc/wakealarm \
	    C620_SINCE=$w/rtc/since_epoch C620_POWER=$w/sys C620_UPTIME=$w/uptime C620_KMSG=$w/kmsg \
	    C620_DEBUG=$w/dbg C620_WAKEUP=$w/wk C620_CGROUP=$w/cgroup C620_HOOK=$w/hook.sh
	  [ -e "$w/noroom" ] && export C620_NOROOM=1
	  timeout 60 sh "$s" "$@" > "$w/stdout" 2>&1 < /dev/null; echo $? > "$w/rc" )
	rc=$(cat "$w/rc")
}
soft() { cat "$1/udc/soft_connect"; }

# The RTC rules, over the whole run: returns 0 if all hold.
# arms are "0" then "+M" (M >= 1), the log never ends on "0", and no armed
# time is later than the timer deadline (DEADLINE = timeout - 5).
rtc_rules() {
	local w=$1 dl=$2
	awk '
	prev == "0" && $0 !~ /^\+[1-9][0-9]*$/ { print "0 not followed by +M>=1: " $0; e = 1 }
	{ prev = $0 }
	END { if (prev == "0") { print "RTC left at 0"; e = 1 } exit e }' "$w/rtclog" || return 1
	[ -s "$w/rtcabs" ] || { echo "no arm at all"; return 1; }
	# later than the deadline only as the +1 floor (deadline already passed)
	awk -v lim=$((1000000 + dl)) '$1 > lim && $2 != 1 { print "armed " $1 " (+" $2 ") > deadline " lim; e = 1 } END { exit e }' "$w/rtcabs"
}
# connect-on-exit rules: final soft_connect=connect, adb_enabled 1 written after it,
# the deadline re-armed (RTC holds the deadline, not 0), DONE written
exit_ok() {
	local w=$1 dl=$2 r=0
	[ "$(soft "$w")" = connect ] || { echo "soft_connect is '$(soft "$w")', not connect"; r=1; }
	grep -q 'adb_enabled 1 | soft_connect=connect' "$w/calls" || { echo "adb_enabled 1 not written after connect"; r=1; }
	if [ "${3:-}" = past ]; then   # deadline already passed: the floor, +1 from now
		[ "$(tail -1 "$w/rtclog")" = +1 ] || { echo "last arm is $(tail -1 "$w/rtclog"), not the +1 floor"; r=1; }
	else
		[ "$(cat "$w/rtc/wakealarm")" = $((1000000 + dl)) ] || { echo "RTC is $(cat "$w/rtc/wakealarm"), deadline not re-armed"; r=1; }
	fi
	[ -e "$w/out/DONE" ] || { echo "no DONE"; r=1; }
	return $r
}
chk() { # name, command...: ok if the command prints nothing and returns 0
	local n=$1 o; shift
	o=$("$@" 2>&1) && [ -z "$o" ] && ok || bad "$n: $o"
}

# ---- 1. normal cycles: N=2, WAKE=60, timer 1800 (deadline 1795)
w=$T0/a; world "$w" 1800; runc "$w" "$SCRIPT" 2 60
expect cycles_rc "$rc" 0
expect cycles_suspends "$(wc -l < "$w/suspends")" 2
expect cycles_disconnected_at_every_suspend "$(grep -c '^soft_connect=disconnect' "$w/suspends")" 2
expect cycles_adb_off_before_disconnect "$(grep 'adb_enabled 0' "$w/calls" | sed 's/.*| //')" soft_connect=init
chk cycles_rtc_rules rtc_rules "$w" 1795
chk cycles_exit_rules exit_ok "$w" 1795
expect cycles_alarm_logged "$(grep -c 'cycle [12]: armed +60' "$w/out/log.txt")" 2
expect cycles_pairs "$(awk '$0 == "0" { n++ } END { print (n > 0) }' "$w/rtclog")" 1

# ---- 2. deadline clamps the arm: timer 170 (deadline 165), WAKE 60 and 600
w=$T0/b; world "$w" 170; touch "$w/noroom"; runc "$w" "$SCRIPT" 3 600
expect clamp_rc "$rc" 0
chk clamp_rtc_rules rtc_rules "$w" 165
chk clamp_exit_rules exit_ok "$w" 165 past
expect clamp_arm_is_remaining "$(awk '$1 == 1000165 { n++ } END { print (n > 0) }' "$w/rtcabs")" 1

# ---- 3. past the deadline: the arm is floored at +1, never 0
w=$T0/c; world "$w" 100; echo "300.00 0.00" > "$w/uptime"; echo 1000300 > "$w/rtc/since_epoch"
touch "$w/noroom"; runc "$w" "$SCRIPT" 1 60
chk past_deadline_never_zero awk '$0 == "0" { z = NR } { l = $0 } END { if (l == "0") print "ends at 0" }' "$w/rtclog"
expect past_deadline_floor "$([ "$(grep -c '^+1$' "$w/rtclog")" -gt 0 ] && echo yes)" yes

# ---- 4. signals: connect, adb_enabled 1 and the deadline re-arm on every exit path
sigcase() { # name sig uptime expected-rc
	w=$T0/s$1; world "$w" 1800; echo "$2 $3" > "$w/killat"; runc "$w" "$SCRIPT" 3 60
	expect "$1_rc" "$rc" "$4"
	chk "$1_exit_rules" exit_ok "$w" 1795
	chk "$1_rtc_rules" rtc_rules "$w" 1795
}
sigcase term_mid TERM 160 143
sigcase int_mid INT 160 130
sigcase term_early TERM 105 143     # during the sleep right after adb off, before disconnect
expect term_early_no_suspend "$(wc -l < "$T0/sterm_early/suspends")" 0

# ---- 5. hold mode: one RTC wake, USB off meanwhile, restored after
w=$T0/h; world "$w" 1800; runc "$w" "$SCRIPT" hold 300
expect hold_rc "$rc" 0
expect hold_one_suspend "$(wc -l < "$w/suspends")" 1
expect hold_disconnected_when_suspended "$(grep -c '^soft_connect=disconnect' "$w/suspends")" 1
expect hold_armed "$(grep -c 'hold 300 s: armed +300' "$w/out/log.txt")" 1
chk hold_rtc_rules rtc_rules "$w" 1795
chk hold_exit_rules exit_ok "$w" 1795
expect hold_up_again "$(grep -c 'hold: up again' "$w/out/log.txt")" 1
# TERM during the hold
w=$T0/h3; world "$w" 1800; echo "TERM 130" > "$w/killat"; runc "$w" "$SCRIPT" hold 300
expect hold_term_rc "$rc" 143
chk hold_term_exit_rules exit_ok "$w" 1795

# ---- 6. refusals touch nothing
untouched() { # dir
	[ "$(soft "$1")" = init ] || echo "soft_connect touched: $(soft "$1")"
	[ ! -s "$1/calls" ] || echo "settings/input called: $(head -1 "$1/calls")"
	[ ! -s "$1/rtclog" ] || echo "RTC written: $(head -1 "$1/rtclog")"
	[ "$(cat "$1/rtc/wakealarm")" = 0 ] || echo "wakealarm changed"
}
w=$T0/n; world "$w" ""; runc "$w" "$SCRIPT" 3 60
expect no_timer_rc "$rc" 2
chk no_timer_untouched untouched "$w"
expect no_timer_lock_removed "$([ -d "$w/out.lock" ] && echo lock || echo none)" none
# a junk timer value is what init reads as "bad": the timer then uses 1800 (#256),
# so the script does the same (timer32_ cases below); only an empty one refuses
w=$T0/n3; world "$w" 300; runc "$w" "$SCRIPT" hold 300    # deadline 295 - 100 = 195 < 360
expect hold_close_deadline_rc "$rc" 2
chk hold_close_deadline_untouched untouched "$w"
expect hold_close_deadline_logged "$(grep -c 'refusing' "$w/out/log.txt")" 1
w=$T0/n4; world "$w" 1800; runc "$w" "$SCRIPT" hold abc
expect hold_bad_seconds_rc "$rc" 2
chk hold_bad_seconds_untouched untouched "$w"
sleep 100 & lp=$!
w=$T0/n5; world "$w" 1800; mkdir "$w/out.lock"; echo $lp > "$w/out.lock/pid"; runc "$w" "$SCRIPT" 3 60
kill $lp 2> /dev/null
expect second_instance_rc "$rc" 1
chk second_instance_untouched untouched "$w"
expect second_instance_lock_kept "$([ -d "$w/out.lock" ] && echo kept || echo gone)" kept

# ---- 7. an alarm that does not hold: no suspend, USB still restored
w=$T0/d; world "$w" 1800; touch "$w/rtcdrop"; runc "$w" "$SCRIPT" 2 60
expect nohold_rc "$rc" 4
expect nohold_no_suspend "$(wc -l < "$w/suspends")" 0
expect nohold_retried "$(grep -c 'did not hold, retrying' "$w/out/log.txt")" 3   # initial arm, cycle 1, cleanup
expect nohold_stopped "$(grep -c 'cycle 1: alarm .* did not hold, stopping' "$w/out/log.txt")" 1
expect nohold_not_verified "$(grep -c 'deadline re-arm .* NOT verified' "$w/out/log.txt")" 1
expect nohold_connect "$(soft "$w")" connect
expect nohold_rtc_never_ends_nonpaired "$(awk '$0 == "0" { z = 1 } $0 ~ /^\+/ { z = 0 } END { print z + 0 }' "$w/rtclog")" 0

# ---- 8. the test sees the bug: without the connect-on-exit line it fails
m=$T0/mut.sh
grep -v 'echo connect > \$UDC/soft_connect' "$SCRIPT" > "$m"
expect mutation_removed "$(( $(grep -c 'echo connect' "$SCRIPT") - $(grep -c 'echo connect' "$m") ))" 1
w=$T0/m; world "$w" 1800; echo "TERM 160" > "$w/killat"; runc "$w" "$m" 3 60
exit_ok "$w" 1795 > /dev/null 2>&1 && bad "mutation (no connect on exit) was not caught" || ok
# and without the deadline re-arm in cleanup
m2=$T0/mut2.sh
grep -v 'if arm 999999999; then log "end: deadline re-armed' "$SCRIPT" > "$m2"
w=$T0/m2; world "$w" 1800; echo "TERM 160" > "$w/killat"; runc "$w" "$m2" 3 60
exit_ok "$w" 1795 > /dev/null 2>&1 && bad "mutation (no deadline re-arm) was not caught" || ok
# and with a disconnect that never happens (suspend with USB still attached)
m3=$T0/mut3.sh
sed 's#until echo disconnect > \$UDC/soft_connect 2>> \$D/log.txt#until true#' "$SCRIPT" > "$m3"
expect mutation_disconnect_removed "$(cmp -s "$SCRIPT" "$m3" && echo same || echo changed)" changed
w=$T0/m3; world "$w" 1800; runc "$w" "$m3" 2 60
[ "$(grep -c '^soft_connect=disconnect' "$w/suspends")" = 2 ] && bad "mutation (no disconnect) was not caught" || ok

# ---- 9. review fixes of #195 (comment 18446)
# lock: removed on every normal and signal exit; a stale one (pid gone) is taken over
for c in a h sterm_mid sint_mid; do
	expect lock_removed_$c "$([ -e "$T0/$c/out.lock" ] && echo lock || echo none)" none
done
w=$T0/st; world "$w" 1800; mkdir "$w/out.lock"; ( exit 0 ) & dp=$!; wait $dp; echo $dp > "$w/out.lock/pid"
runc "$w" "$SCRIPT" 2 60
expect stale_lock_rc "$rc" 0
expect stale_lock_restored_first "$(head -1 "$w/calls" | cut -d' ' -f1-4)" "settings put global adb_enabled"
expect stale_lock_removed "$([ -e "$w/out.lock" ] && echo lock || echo none)" none
w=$T0/st2; world "$w" 1800; mkdir "$w/out.lock"    # no pid file: not provably stale
runc "$w" "$SCRIPT" 2 60
expect nopid_lock_rc "$rc" 1
# cgroup: the script writes its own pid there; default is the root cgroup; unwritable = refuse
expect cg_pid_written "$([ "$(cat "$T0/a/cgroup")" -gt 1 ] 2> /dev/null && echo yes)" yes
expect cg_default "$(grep -c 'C620_CGROUP:-/sys/fs/cgroup/cgroup.procs' "$SCRIPT")" 1
w=$T0/cg; world "$w" 1800; mkdir "$w/cgroup"; runc "$w" "$SCRIPT" 2 60    # a directory: write fails
expect cg_unwritable_rc "$rc" 2
chk cg_unwritable_untouched untouched "$w"
expect cg_unwritable_lock_removed "$([ -e "$w/out.lock" ] && echo lock || echo none)" none
# HUP, and a second signal during cleanup must not skip the restore
sigcase hup_mid HUP 160 129
sigcase hup_early HUP 105 129
w=$T0/s2x; world "$w" 1800; printf 'TERM 160\nTERM 160\n' > "$w/killat"; runc "$w" "$SCRIPT" 3 60
expect term_twice_rc "$rc" 143
chk term_twice_exit_rules exit_ok "$w" 1795
expect term_twice_killat_used "$(wc -c < "$w/killat" | tr -d ' ')" 0
w=$T0/s2y; world "$w" 1800; printf 'TERM 160\nINT 160\nHUP 160\n' > "$w/killat"; runc "$w" "$SCRIPT" 3 60
chk term_int_hup_exit_rules exit_ok "$w" 1795
# refuse under 30 s and bad numbers, nothing touched
for a in "3 5" "3 29" "0 60" "x 60" "3 x" "3 -5" "hold 10" "hold 29"; do
	w=$T0/r; world "$w" 1800; runc "$w" "$SCRIPT" $a
	expect "refuse_[$a]_rc" "$rc" 2
	chk "refuse_[$a]_untouched" untouched "$w"
done
# 32-bit phone shell (#256): arguments of 9+ digits, leading zeros and products
# that wrap are refused before USB goes off (4294967297 wraps to 1, 99999999 *
# 99999999 + 200 is 1e16 mod 2^32, a small number)
for a in "4294967297 60" "3 4294967296" "3 3000000000" "99999999 99999999" "99999999 60" "3 99999999" "3 060" "03 60" "hold 4294967296" "hold 3000000000" "hold 099999" "hold 99999999" "hold 0300"; do
	w=$T0/r32; world "$w" 1800; runc "$w" "$SCRIPT" $a
	expect "refuse32_[$a]_rc" "$rc" 2
	chk "refuse32_[$a]_untouched" untouched "$w"
done
# the timer value follows init's rule (60..99999999, no leading zero, else 1800):
# the deadline stays 1795 and the alarms never pass it
for tv in abc 4294967400 3000000000 099999999 0800 30 0; do
	w=$T0/t32; world "$w" "$tv"; runc "$w" "$SCRIPT" 2 60
	expect "timer32_[$tv]_rc" "$rc" 0
	chk "timer32_[$tv]_rtc_rules" rtc_rules "$w" 1795
done
w=$T0/t32; world "$w" 99999999; runc "$w" "$SCRIPT" 2 60
expect timer32_max_ok_rc "$rc" 0
chk timer32_max_rtc_rules rtc_rules "$w" 99999994
w=$T0/r; world "$w" 400; runc "$w" "$SCRIPT" 3 60    # 395-100 < 3*70+200
expect cycles_close_deadline_rc "$rc" 2
chk cycles_close_deadline_untouched untouched "$w"
w=$T0/r; world "$w" 1800; runc "$w" "$SCRIPT" 3 30
expect wake_30_ok_rc "$rc" 0
# the deadline is armed before c620 is taken again after a wake: never 0 at that moment
for c in a h; do
	expect "hold_taken_with_alarm_armed_$c" "$(grep -c '^0$' "$T0/$c/holdrtc")" 0
	expect "hold_taken_$c" "$([ -s "$T0/$c/holdrtc" ] && echo yes)" yes
done
# connect is retried when the write fails once
w=$T0/cr; world "$w" 1800; : > "$w/connfail"; echo "TERM 160" > "$w/killat"; runc "$w" "$SCRIPT" 3 60
expect connect_retry_rc "$rc" 143
chk connect_retry_exit_rules exit_ok "$w" 1795
expect connect_retry_logged "$(grep -c 'connect failed (1)' "$w/out/log.txt")" 1
# verdict: PASS with proof, FAIL (rc 4) without
expect verdict_pass "$(grep -c 'verdict PASS: success in our windows +2, needed 2 (success since start +2' "$T0/a/out/log.txt")" 1
expect verdict_hold_pass "$(grep -c 'verdict PASS' "$T0/h/out/log.txt")" 1
expect verdict_in_done "$(grep -c PASS "$T0/a/out/DONE")" 1
expect verdict_fail "$(grep -c 'verdict FAIL' "$T0/d/out/log.txt")" 1
# verdict counts only our own windows: 5 suspends outside them (before the windows,
# no RTC wake of ours) must not make a PASS, and are still logged
w=$T0/vo; world "$w" 1800; touch "$w/rtcdrop"
echo 'to() { case "$*" in *KEYCODE_SLEEP*) echo $(( $(cat $S/success) + 5 )) > $S/success;; esac; "$@"; }' >> "$w/hook.sh"
runc "$w" "$SCRIPT" 2 60
expect verdict_outside_rc "$rc" 4
expect verdict_outside_fail "$(grep -c 'verdict FAIL: success in our windows +0, needed 2 (success since start +5' "$w/out/log.txt")" 1
# stale lock takeover is atomic: two runs start on the same stale lock at once
# (C620_LOCK_PAUSE plus the fake sleep's barrier make both see it before either takes
# it or finishes; each has its own fake cgroup file, a shared one made the loser refuse
# with rc 2 when the other overwrote it): exactly one runs
for r in 1 2 3; do
	w=$T0/race$r; world "$w" 1800; mkdir "$w/out.lock"; ( exit 0 ) & dp=$!; wait $dp; echo $dp > "$w/out.lock/pid"
	mkdir "$w/w1" "$w/w2"; : > "$w/barrier"
	for k in 1 2; do
		( export W=$w PATH=$w/bin:$PATH C620_DIR=$w/out C620_UDC=$w/udc C620_RTC=$w/rtc/wakealarm \
		    C620_SINCE=$w/rtc/since_epoch C620_POWER=$w/sys C620_UPTIME=$w/uptime C620_KMSG=$w/kmsg$k \
		    C620_DEBUG=$w/dbg C620_WAKEUP=$w/wk C620_CGROUP=$w/cgroup$k C620_HOOK=$w/hook.sh C620_LOCK_PAUSE=1
		  timeout 60 sh "$SCRIPT" 2 60 > "$w/stdout$k" 2>&1 < /dev/null; echo $? > "$w/rc$k" ) &
	done
	wait
	expect "race${r}_rcs" "$(cat "$w/rc1" "$w/rc2" | sort | tr '\n' ' ')" "0 1 "
	expect "race${r}_one_restore" "$(grep -c 'adb_enabled 1' "$w/calls" | awk '{ print ($1 >= 1) }')" 1
	expect "race${r}_one_stale_log" "$(grep -c 'stale lock of pid' "$w/out/log.txt")" 1
	expect "race${r}_cleaned" "$(ls -d "$w"/out.lock* 2> /dev/null | wc -l | tr -d ' ')" 0
done
# leftover take dir: refuse naming its path and the rmdir command
w=$T0/tk; world "$w" 1800; mkdir "$w/out.lock"; ( exit 0 ) & dp=$!; wait $dp; echo $dp > "$w/out.lock/pid"
mkdir "$w/out.lock.take.$dp"
runc "$w" "$SCRIPT" 2 60
expect take_left_rc "$rc" 1
expect take_left_msg "$(grep -c "leftover takeover dir $w/out.lock.take.$dp .*rmdir $w/out.lock.take.$dp\$" "$w/kmsg")" 1
expect take_left_msg_stderr "$(grep -c "rmdir $w/out.lock.take.$dp\$" "$w/stdout")" 1
expect take_left_untouched "$(wc -c < "$w/calls" | tr -d ' ')" 0
# unreadable/empty suspend_stats/success: INCONCLUSIVE (rc 5), never a shell arithmetic error
broke='rm -rf $S/success; mkdir $S/success'
inconc() { # name expected-restore(1/0)
	expect "$1_rc" "$rc" 5
	expect "$1_log" "$(grep -c 'verdict INCONCLUSIVE' "$w/out/log.txt")" 1
	expect "$1_done" "$(grep -c INCONCLUSIVE "$w/out/DONE")" 1
	expect "$1_lock" "$([ -e "$w/out.lock" ] && echo lock || echo none)" none
	expect "$1_nosyntax" "$(grep -ci 'arith\|syntax\|bad number' "$w/stdout")" 0
	if [ "$2" = 1 ]; then
		expect "$1_usb" "$(soft "$w")" connect
		expect "$1_adb" "$(grep -c 'adb_enabled 1' "$w/calls" | awk '{ print ($1 >= 1) }')" 1
		expect "$1_rearm" "$(tail -1 "$w/rtclog" | grep -c '^+[1-9]')" 1
	fi
}
w=$T0/bad0; world "$w" 1800; rm -rf "$w/sys/suspend_stats/success"; mkdir "$w/sys/suspend_stats/success"; runc "$w" "$SCRIPT" 2 60; inconc bad_start 0
w=$T0/bad1; world "$w" 1800   # empty file at the start
: > "$w/sys/suspend_stats/success"; runc "$w" "$SCRIPT" 2 60; inconc bad_empty 0
w=$T0/bad2; world "$w" 1800   # unreadable after USB is off, hold mode
echo 'to() { case "$*" in *adb_enabled\ 0*) '"$broke"';; esac; "$@"; }' >> "$w/hook.sh"
runc "$w" "$SCRIPT" hold 60; inconc bad_hold 1
w=$T0/bad3; world "$w" 1800   # unreadable at the first cycle's baseline
echo 'to() { case "$*" in *adb_enabled\ 0*) '"$broke"';; esac; "$@"; }' >> "$w/hook.sh"
runc "$w" "$SCRIPT" 2 60; inconc bad_cycle0 1
w=$T0/bad4; world "$w" 1800   # unreadable after the first window
echo 'release() { echo c620 > $PW/wake_unlock; echo 0 > "$W/held"; '"$broke"'; }' >> "$w/hook.sh"
runc "$w" "$SCRIPT" 2 60; inconc bad_window 1
# any other shell death after USB went down (here an arithmetic syntax error) still
# runs the EXIT trap: USB back, deadline re-armed, lock gone
w=$T0/ar; world "$w" 1800
echo 'release() { echo c620 > $PW/wake_unlock; echo 0 > "$W/held"; x=; : $(( x + )); }' >> "$w/hook.sh"
runc "$w" "$SCRIPT" hold 60
expect arith_death_rc "$([ "$rc" != 0 ] && echo nonzero)" nonzero
expect arith_death_usb "$(soft "$w")" connect
expect arith_death_adb "$(grep -c 'adb_enabled 1' "$w/calls" | awk '{ print ($1 >= 1) }')" 1
expect arith_death_rearm "$(tail -1 "$w/rtclog" | grep -c '^+[1-9]')" 1
expect arith_death_lock "$([ -e "$w/out.lock" ] && echo lock || echo none)" none
# the doha_bringup lock is taken back and c620 dropped at the end
expect bringup_retaken "$(tail -1 "$T0/a/sys/wake_lock")" doha_bringup
expect c620_released_end "$(cat "$T0/a/held")" 0
# mutation: no quick re-arm before hold is caught
m4=$T0/mut4.sh
grep -v '^	rearm_fast \$up$' "$SCRIPT" > "$m4"
expect mutation_rearm_removed "$(cmp -s "$SCRIPT" "$m4" && echo same || echo changed)" changed
w=$T0/m4; world "$w" 1800; runc "$w" "$m4" 2 60
[ "$(grep -c '^0$' "$w/holdrtc")" = 0 ] && bad "mutation (no re-arm before hold) was not caught" || ok

echo "c620-selftest: $pass passed, $fail failed"
[ $fail = 0 ]
