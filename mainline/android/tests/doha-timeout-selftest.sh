#!/bin/bash
# Host selftest of rootdir/test/doha_timeout.sh (doha_android#87/#252, backlog
# 503): the bring-up safety net that returns the test phone to LineageOS. The
# script runs under `sh` with its DOHA_TIMEOUT_* path overrides (RTC wakealarm,
# /dev/rtc0, uptime, wakelock dir, doha_return.sh, kmsg, sysrq) pointing into a
# temp dir, and a fake clock: `sleep N` and the blocking `dd` read of the RTC
# advance the uptime file (dd by the armed "+N", like the alarm interrupt).
# /dev/zero stands in for the char device /dev/rtc0. Fake setprop. Touches no
# phone, and never the host's sysrq, kmsg or wakelocks.
# Run: bash mainline/android/tests/doha-timeout-selftest.sh  (SH="busybox sh" to pick the shell)
# Shell under test for the script (default sh; e.g. "busybox sh", bash). The
# argument guard tests run with the real 60 s minimum, the rest with it set to 0
# so they can keep short timers.
SH=${SH:-sh}
# busybox ash prefers its built-in sleep/dd over the fakes in PATH: shadow them
# with functions, then source the script (positional args kept).
WRAP='sleep() { "$TD/bin/sleep" "$@"; }; dd() { "$TD/bin/dd" "$@"; }; timeout() { "$TD/bin/timeout" "$@"; }; s=$1; shift; . "$s"'
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../device/motorola/amogus_doha_mainline/rootdir/test/doha_timeout.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
mkdir "$t/bin" "$t/wake"
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
echo "sleep $1" >> "$TD/log"
read up r < "$TD/uptime"; echo "$(( ${up%.*} + $1 )).00 0.00" > "$TD/uptime"
echo $(( ${up%.*} + $1 )) > "$TD/since"
n=$(cat "$TD/nsleep" 2>/dev/null || echo 0); echo $((n+1)) > "$TD/nsleep"
[ "$n" -ge 200 ] && kill -9 $PPID   # runaway loop guard
exit 0
D
cat > "$t/bin/dd" <<'D'
#!/bin/sh
# the blocking read of /dev/rtc0: returns when the alarm fires. DD_ALARM (set
# for the first call only) simulates someone re-arming the alarm under us;
# DD_CLEAR=1 someone writing a bare 0 (killed before its new value) before
# the first call. A "+N" alarm waits N s; an epoch alarm (sysfs form, rtc0
# seconds = the fake since_epoch) waits until then and is then cleared (fired,
# sysfs reads empty). No alarm: blocks until the fake timeout (TO_W s, rc 124).
c=$(cat "$TD/ndd" 2>/dev/null || echo 0); echo $((c+1)) > "$TD/ndd"
[ "$c" = 0 ] && [ "$DD_CLEAR" = 1 ] && echo 0 > "$RTCF"
a=$(cat "$RTCF" 2>/dev/null); shown=$a
read up r < "$TD/uptime"; now=${up%.*}
case "$a" in
+*) a=${a#+};;
''|0) a=;;
*) a=$(( a - now )); [ $a -lt 0 ] && a=0; echo > "$RTCF";;
esac
[ "$c" = 0 ] && [ -n "$DD_ALARM" ] && a=$DD_ALARM
[ "$DD_FAIL" = 1 ] && { echo "dd armed=$shown failed" >> "$TD/log"; exit 1; }
if [ -z "$a" ]; then
	echo "dd armed=$shown blocked ${TO_W}s" >> "$TD/log"
	echo "$(( now + TO_W )).00 0.00" > "$TD/uptime"; echo $(( now + TO_W )) > "$TD/since"
	exit 124
fi
echo "dd armed=$shown waited=$a" >> "$TD/log"
echo "$(( now + a )).00 0.00" > "$TD/uptime"; echo $(( now + a )) > "$TD/since"
exit 0
D
# toybox timeout: run the command (the fake dd models the time limit)
cat > "$t/bin/timeout" <<'D'
#!/bin/sh
TO_W=$1; export TO_W; shift; exec "$@"
D
cat > "$t/bin/setprop" <<'D'
#!/bin/sh
echo "setprop $*" >> "$TD/log"
D
chmod +x "$t/bin"/*
cat > "$t/return_ok.sh" <<'D'
echo "return $*" >> "$TD/log"
D
cat > "$t/return_fail.sh" <<'D'
echo "return-failing $*" >> "$TD/log"
exit 1
D
RTCF=$t/wakealarm
# run SECONDS [return-script]: clock starts at UP seconds
run() {
	rm -f "$t/log" "$t/ndd" "$t/nsleep" "$t/kmsg" "$t/sysrq" "$t"/wake/*
	[ "$RTCF" = /dev/null ] || rm -f "$RTCF" 2>/dev/null
	echo "${UP:-1000}.55 9999.00" > "$t/uptime"; echo "${UP:-1000}" > "$t/since"
	[ -z "${ALARM0+x}" ] || echo "$ALARM0" > "$RTCF"
	( TD=$t RTCF=$RTCF DD_ALARM=$DD_ALARM DD_FAIL=$DD_FAIL DD_CLEAR=$DD_CLEAR PATH=$t/bin:$PATH \
	  DOHA_TIMEOUT_RTC=$RTCF DOHA_TIMEOUT_DEV=${DEV:-/dev/zero} \
	  DOHA_TIMEOUT_UPTIME=$t/uptime DOHA_TIMEOUT_WAKE=$t/wake \
	  DOHA_TIMEOUT_RETURN=${RET-$t/return_ok.sh} DOHA_TIMEOUT_KMSG=$t/kmsg \
	  DOHA_TIMEOUT_SYSRQ=$t/sysrq DOHA_TIMEOUT_SINCE=${SINCEF-$t/since} DOHA_TIMEOUT_WAIT=${WAITS:-60} DOHA_TIMEOUT_MIN=${MINT-0} DOHA_TIMEOUT_DEFAULT=${DEFT-1800} $SH -c "$WRAP" x "$script" "$@" > /dev/null 2>&1 ); rc=$?
	# the doha_return/setprop part runs in a background subshell: let it finish
	for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
		grep -q '^return\|^setprop' "$t/log" 2>/dev/null && break
		/bin/sleep 0.1
	done
}
# the return script runs in a background subshell, racing the fake "sleep 180":
# list the log with "sleep 180" (always after the deadline) moved last
lg() {
	{ grep -v '^sleep 180$' "$t/log"; grep '^sleep 180$' "$t/log"; } 2>/dev/null | tr '\n' '|'
}
clr() { unset DEFT MINT UP ALARM0 DD_ALARM DD_FAIL DD_CLEAR DEV RET SINCEF WAITS; }

# normal: T=30, RTC alarm armed "+30", dd returns after 30 s, then it fires:
# return script with reason, kmsg+sysrq after the 180 s sleep, exit 1
clr; run 30; doha_expect normal_rc "$rc" 1
doha_expect normal_log "$(lg)" "dd armed=+30 waited=30|return doha-timeout|sleep 180|"
doha_expect normal_alarm_disarmed "$(cat "$RTCF")" "0"
doha_expect normal_sysrq "$(cat "$t/sysrq")" "b"
doha_expect normal_kmsg "$(cut -c1-39 "$t/kmsg")" "doha_timeout: no reboot 180 s after the"
doha_expect normal_wakelock_held "$(cat "$t/wake/wake_lock")" "doha_timeout"
doha_expect normal_no_setprop "$(grep -c setprop "$t/log")" 0
# the deadline comes from the integer part of /proc/uptime (1000.55): T=30 -> 1030
doha_expect fakeclock_end "$(cut -d. -f1 "$t/uptime")" 1210

# T = 0 is bad even with the minimum lowered (leading 0): default armed, no
# immediate fire
clr; run 0; doha_expect zero_log "$(lg | cut -d'|' -f1)" "dd armed=+1800 waited=1800"

# argument guard, real 60 s minimum: a bad T (garbage, negative, empty, none,
# under 60, not whole) arms the default 1800 s and logs it to kmsg; it must not
# fire at once (mksh/bash would read garbage as 0) nor stay unarmed
guard() { # name arg
	clr; MINT=60 run "$2"
	doha_expect "guard_${1}_armed" "$(lg | cut -d'|' -f1)" "dd armed=+1800 waited=1800"
	doha_expect "guard_${1}_kmsg" "$(head -1 "$t/kmsg")" "doha_timeout: bad timeout '$2', using the default 1800 s"
}
guard garbage abc; guard negative -5; guard empty ""; guard 59 59
guard float 1.5; guard mixed 60x
# overflow and octal: 9+ digits and a leading 0 are bad too
guard huge20 99999999999999999999; guard maxint 9223372036854775807
guard digits9 123456789; guard octal0060 0060; guard octal08 08; guard zero 0
# 8 digits is armed as given; the deadline is now + T (1000 + 99999999 + 180 s
# of the fake post-fire sleep)
clr; MINT=60 run 99999999; doha_expect guard_8digits_arms "$(lg | cut -d'|' -f1)" "dd armed=+99999999 waited=99999999"
doha_expect guard_8digits_nolog "$(grep -c 'bad timeout' "$t/kmsg")" 0
doha_expect guard_8digits_deadline "$(cut -d. -f1 "$t/uptime")" 100001179
clr; MINT=60 run; doha_expect guard_noarg_armed "$(lg | cut -d'|' -f1)" "dd armed=+1800 waited=1800"
# 60 and 600 keep their own value and log nothing about a bad timeout
clr; MINT=60 run 60; doha_expect guard_60_arms "$(lg | cut -d'|' -f1)" "dd armed=+60 waited=60"
doha_expect guard_60_nolog "$(grep -c 'bad timeout' "$t/kmsg")" 0
clr; MINT=60 run 600; doha_expect guard_600_arms "$(lg | cut -d'|' -f1)" "dd armed=+600 waited=600"
doha_expect guard_600_nolog "$(grep -c 'bad timeout' "$t/kmsg")" 0

# 32-bit shell (#256): the overrides get the same 8-digit bound as T (selftest
# only; on the phone they are unset). A 10-digit DEFAULT or MIN falls back to
# 1800 / 60 and is logged; before, MIN wrapped and a bad T could pass -lt.
clr; DEFT=3000000000 MINT=60 run abc
doha_expect ovr_default_bad_armed "$(lg | cut -d'|' -f1)" "dd armed=+1800 waited=1800"
doha_expect ovr_default_bad_kmsg "$(grep -c "bad default '3000000000'" "$t/kmsg")" 1
clr; MINT=3000000000 run 30
doha_expect ovr_min_bad_kmsg "$(grep -c "bad minimum '3000000000'" "$t/kmsg")" 1
doha_expect ovr_min_bad_falls_to_60 "$(lg | cut -d'|' -f1)" "dd armed=+1800 waited=1800"
# a wakealarm or since_epoch above 2047483647 (rtc0 in 2034; n + a would wrap
# on the phone) is replaced like any alarm we cannot judge, never compared
clr; UP=2100000000 ALARM0=2100000010 run 30
doha_expect alarm_after_2034_replaced "$(lg | cut -d'|' -f1)" "dd armed=+30 waited=30"
clr; UP=4000000000 ALARM0=4000000010 run 30
doha_expect alarm_11digit_replaced "$(lg | cut -d'|' -f1)" "dd armed=+30 waited=30"
# a bad MIN/DEFAULT line goes to kmsg; T of 8 digits is the bound for a timer
# (9 digits: guard_digits9 above)

# short remainder is raised to 2: "+2" for T=1
clr; run 1; doha_expect min_alarm_2 "$(lg | cut -d'|' -f1)" "dd armed=+2 waited=2"

# alarm value is the time left, not T: first dd returns early (alarm
# re-armed by another test script, waited 10 of 30), the script re-arms for
# the remainder (20) and the deadline holds
clr; DD_ALARM=10 run 30; doha_expect rearm_log "$(lg)" "dd armed=+30 waited=10|dd armed=+20 waited=20|return doha-timeout|sleep 180|"
# alarm changed to later than the deadline: the clock overshoots, script fires
clr; DD_ALARM=100 run 30; doha_expect rearm_late_log "$(lg)" "dd armed=+30 waited=100|return doha-timeout|sleep 180|"

# shared wakealarm (#232 review, finding 1): a pending alarm (sysfs epoch form,
# rtc0 seconds; the fake since_epoch starts at UP=1000) that is in the future
# and not later than the deadline is kept, not overwritten by the deadline: a
# doha_cycles wake at 1010 with the deadline at 1030 is waited for, then the
# timer arms its own remainder (+20) once the alarm has fired (reads empty)
clr; ALARM0=1010 run 30; doha_expect keep_earlier_log "$(lg)" "dd armed=1010 waited=10|dd armed=+20 waited=20|return doha-timeout|sleep 180|"
# a pending alarm later than the deadline is replaced by the deadline
clr; ALARM0=5000 run 30; doha_expect replace_later_log "$(lg)" "dd armed=+30 waited=30|return doha-timeout|sleep 180|"
# a pending alarm already in the past is replaced
clr; ALARM0=990 run 30; doha_expect replace_past_log "$(lg)" "dd armed=+30 waited=30|return doha-timeout|sleep 180|"
# an alarm exactly at the deadline is kept (it is the deadline)
clr; ALARM0=1030 run 30; doha_expect keep_at_deadline_log "$(lg)" "dd armed=1030 waited=30|return doha-timeout|sleep 180|"
# since_epoch unreadable: can't compare, so the deadline is armed as before
clr; SINCEF=$t/nonexistent ALARM0=1010 run 30; doha_expect nosince_rearms "$(lg | cut -d'|' -f1)" "dd armed=+30 waited=30"
# finding 2a: a tool killed between its "echo 0" and its value leaves no alarm;
# the wait is bounded (WAIT=60 s), so the awake timer re-arms the remainder
# (300 - 60 = +240) instead of blocking for good, and still fires on time
clr; DD_CLEAR=1 run 300; doha_expect empty_alarm_bounded "$(lg)" "dd armed=0 blocked 60s|sleep 5|dd armed=+235 waited=235|return doha-timeout|sleep 180|"
doha_expect empty_alarm_deadline "$(cut -d. -f1 "$t/uptime")" 1480
# the bound is the WAIT value, independent of the deadline
clr; WAITS=100 DD_CLEAR=1 run 300; doha_expect empty_alarm_wait100 "$(lg | cut -d'|' -f1)" "dd armed=0 blocked 100s"

# rtc fallbacks: dd fails -> poll with sleep 5 until the deadline (T=12:
# 5+5+5 s of sleeping; dd armed "+12" once, then +7, +2 until it passes)
clr; DD_FAIL=1 run 12
doha_expect dd_fail_polls "$(grep -c '^sleep 5' "$t/log")" 3
doha_expect dd_fail_fires "$(lg | grep -o 'return doha-timeout|sleep 180|$')" "return doha-timeout|sleep 180|"
# DEV not a char device (plain file): no dd at all, poll only
clr; touch "$t/notchar"; DEV=$t/notchar run 6
doha_expect notchar_nodd "$(grep -c '^dd' "$t/log")" 0
doha_expect notchar_polls "$(lg)" "sleep 5|sleep 5|return doha-timeout|sleep 180|"
# wakealarm node unwritable (a directory): arm fails, polling, still fires
clr; mkdir "$t/dirnode"; RTCF=$t/dirnode run 6; RTCF=$t/wakealarm
doha_expect unwritable_alarm "$(lg)" "sleep 5|sleep 5|return doha-timeout|sleep 180|"
# wakealarm reads back empty after the write (/dev/null): arm counts as failed
clr; RTCF=/dev/null run 6; RTCF=$t/wakealarm
doha_expect alarm_readback_empty "$(lg)" "sleep 5|sleep 5|return doha-timeout|sleep 180|"

# return path: doha_return.sh missing or failing -> setprop reboot fallback
clr; RET=$t/nonexistent run 5
doha_expect return_missing "$(lg | grep -o 'setprop.*')" "setprop sys.powerctl reboot,doha-timeout-noreturn|sleep 180|"
clr; RET=$t/return_fail.sh run 5
doha_expect return_fails "$(lg | grep -o 'return-failing.*')" "return-failing doha-timeout|setprop sys.powerctl reboot,doha-timeout-noreturn|sleep 180|"
doha_expect return_fails_sysrq "$(cat "$t/sysrq")" "b"
# return OK: no setprop
clr; run 5; doha_expect return_ok_no_setprop "$(grep -c setprop "$t/log")" 0

# the script has no timeout_stop handling of its own: that is init's job
# (init.doha.rc stops the service), so no test here for the property.
doha_summary "doha_timeout.sh selftest"
