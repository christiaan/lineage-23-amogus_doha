#!/bin/bash
# Host selftest of rootdir/test/doha_cycles.sh (doha_android#87/#232, backlog
# 516): the RTC-wake s2idle cycle tool, alone and together with the real
# bring-up timer doha_timeout.sh on one shared wakealarm. Runs under `sh`
# with DOHA_CYCLES_* / DOHA_TIMEOUT_* overrides into a temp dir and a fake
# clock. Touches no phone and no host sysfs.
#
# The fake wakealarm is synchronous: both scripts write through
# bin/fakertc (their *_RTCW hook), which models the sysfs node under a lock:
# "0" clears, "+N" sets rtc0-now + N or fails with EBUSY while an alarm is
# pending, and every write goes to alog ("cyc +4", "tmo 0", "cyc +4 EBUSY").
# The scripts read rtc_state (epoch or empty, like sysfs) and since (rtc0's
# since_epoch; the fake rtc0 counts like the uptime). Fake `sleep` (cycles
# only) is a suspend when a new arm by cycles is waiting: it checks that an
# alarm is pending (else event NOALARM: the p1223g-1 fault), advances the
# clock to it, clears it (fired) and counts a suspend in suspend_stats
# (FAKE_SUSPEND=0: never suspends). With the timer running, a suspend first
# waits until the timer is back in its dd (no suspend with the timer mid-arm),
# and ORDER picks who runs first after a wake (tmofirst / cycfirst).
# Every case is bounded: a case that does not end in CASE_LIMIT s (real) is
# killed with its whole process tree and fails. No FIFO, no orphans: an
# earlier version drained a FIFO with `while :; do cat fifo; done`, and
# killing that loop left one blocked `cat` per case holding the test's
# stdout/stderr, so a caller reading through a pipe never saw EOF (the hang
# >5 min in review).
# Run: bash mainline/android/tests/doha-cycles-selftest.sh  (SH=bash to pick the
# shell; not busybox sh, whose built-in sleep bypasses the fake clock)
SH=${SH:-sh}
CASE_LIMIT=${CASE_LIMIT:-30}
here=$(cd "$(dirname "$0")" && pwd)
rt=$here/../device/motorola/amogus_doha_mainline/rootdir/test
script=$rt/doha_cycles.sh timer=$rt/doha_timeout.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1
killtree() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do killtree "$c" "$2"; done; kill "-$2" "$1" 2>/dev/null; }
trap 'for p in $(jobs -p); do killtree $p 9; done; rm -rf "$t"' EXIT
mkdir "$t/bin" "$t/tbin" "$t/props" "$t/stats" "$t/wake"

# advance the fake clock (uptime + rtc0) to $1 s
cat > "$t/bin/clk" <<'D'
#!/bin/sh
echo "$1.00 0.00" > "$TD/uptime.new" && mv "$TD/uptime.new" "$TD/uptime"
echo "$1" > "$TD/since"
D
cat > "$t/bin/fakertc" <<'D'
#!/bin/sh
# fakertc WHO VALUE: one write to the wakealarm node
who=$1 v=$2
exec 9> "$TD/rtc.lock"; flock 9
n=$(cat "$TD/since"); cur=$(cat "$TD/rtc_state")
case "$v" in
0) : > "$TD/rtc_state"; echo "$who 0" >> "$TD/alog"; rc=0;;
+*) if { [ "$who" = cyc ] && [ -n "$BUSY_VAL" ] && [ "${v#+}" = "$BUSY_VAL" -o "$BUSY_VAL" = all ]; } ||
		{ [ -n "$cur" ] && [ "$cur" -ge "$n" ]; }; then
		echo "$who $v EBUSY" >> "$TD/alog"; rc=1
	else
		echo $(( n + ${v#+} )) > "$TD/rtc_state"; echo "$who" > "$TD/rtc_who"
		echo "$who $v" >> "$TD/alog"; rc=0
	fi;;
*) echo "$who $v EINVAL" >> "$TD/alog"; rc=1;;
esac
flock -u 9
if [ "$who $v" = "cyc 0" ]; then
	k=$(grep -c '^cyc 0$' "$TD/alog")
	# killed between its "echo 0" and its value (SIGKILL: no trap runs); the
	# phone stays awake (doha_cycles' wakelock is still held) until the
	# timer's bounded wait runs out, which the kick stands for
	[ "$k" = "$KILL_AT" ] && { kill -9 $PPID; touch "$TD/kick"; }
	# the timer's bounded wait ends right now and it arms "+left" in between
	if [ "$k" = "$SNEAK_AT" ]; then
		b=$(grep -c '^tmo +' "$TD/alog"); touch "$TD/kick"
		for i in $(seq 100); do [ "$(grep -c '^tmo +' "$TD/alog")" -gt "$b" ] && break; /bin/sleep 0.05; done
	fi
fi
exit $rc
D
# cycles' sleep: a suspend after each new arm by cycles, else 1 s awake
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
/bin/sleep 0.01
n=$(cat "$TD/nsleep" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$TD/nsleep"
[ "$n" -ge 400 ] && kill -9 $PPID   # runaway guard
[ -n "$STOP_AT" ] && [ "$n" = "$STOP_AT" ] && echo 1 > "$TD/props/debug.doha.timeout_stop"
[ -n "$HANG_AT" ] && [ "$n" = "$HANG_AT" ] && { touch "$TD/hanging"; exec /bin/sleep 20; }
# with the timer running: wait (bounded) until it is back in its dd
tmo_in_dd() {
	for i in $(seq 100); do
		[ "$(cat "$TD/ndd" 2>/dev/null || echo 0)" -gt "$(cat "$TD/efire")" ] && return 0
		/bin/sleep 0.05
	done
	echo "timer not back in dd" >> "$TD/events"
}
na=$(grep -c '^cyc +[0-9]*$' "$TD/alog"); ns=$(cat "$TD/nsusp" 2>/dev/null || echo 0)
if [ "$FAKE_SUSPEND" != 0 ] && [ "$na" -gt "$ns" ]; then
	echo "$na" > "$TD/nsusp"
	[ -n "$TMO" ] && tmo_in_dd
	exec 9> "$TD/rtc.lock"; flock 9
	up=$(cat "$TD/since"); a=$(cat "$TD/rtc_state")
	if [ -z "$a" ]; then
		echo "NOALARM suspend at $up" >> "$TD/events"; clk $(( up + 1 ))
	else
		[ "$a" -lt "$up" ] && a=$up
		echo "suspend $(( a - up )) by $(cat "$TD/rtc_who")" >> "$TD/events"
		echo "udcstate $(cat "$TD/udc/soft_connect" 2>/dev/null)" >> "$TD/events"
		clk "$a"; : > "$TD/rtc_state"
		echo $(( $(cat "$TD/stats/success") + 1 )) > "$TD/stats/success"
		cat "$TD/ndd" 2>/dev/null > "$TD/efire" || echo 0 > "$TD/efire"
		echo $(( $(cat "$TD/fires") + 1 )) > "$TD/fires"
	fi
	flock -u 9
	[ "$ORDER" = tmofirst ] && [ -n "$TMO" ] && tmo_in_dd
	exit 0
fi
read up r < "$TD/uptime"; clk $(( ${up%.*} + $1 ))
D
# the timer's blocking read of /dev/rtc0 (under the fake toybox timeout):
# returns 0 when an alarm fires (ORDER=cycfirst: only once cycles has armed
# again), 124 (its WAIT ran out) on a kick (SNEAK_AT, KILL_AT) or after 20 s
# real (only if a case goes wrong)
cat > "$t/tbin/dd" <<'D'
#!/bin/sh
f0=$(cat "$TD/fires"); i=0   # before counting in: a suspend may follow at once
c=$(cat "$TD/ndd" 2>/dev/null || echo 0); echo $((c+1)) > "$TD/ndd"
while :; do
	[ -e "$TD/kick" ] && { rm -f "$TD/kick"; exit 124; }
	if [ "$(cat "$TD/fires")" != "$f0" ]; then
		if [ "$ORDER" = cycfirst ]; then
			for j in $(seq 100); do
				[ -n "$(cat "$TD/rtc_state")" ] && [ "$(cat "$TD/rtc_who")" = cyc ] && break
				/bin/sleep 0.05
			done
		fi
		exit 0
	fi
	i=$((i+1)); [ $i -ge 1000 ] && exit 124
	/bin/sleep 0.02
done
D
cat > "$t/tbin/timeout" <<'D'
#!/bin/sh
shift; exec "$@"
D
cat > "$t/tbin/sleep" <<'D'
#!/bin/sh
/bin/sleep 0.02
D
# udc mode helpers (cycles only): settings and `dmesg -w` are recorded, dmesg
# stays alive like the real one until killed
cat > "$t/bin/settings" <<'D'
#!/bin/sh
echo "settings $*" >> "$TD/events"
D
cat > "$t/bin/dmesg" <<'D'
#!/bin/sh
echo "dmesg $*" >> "$TD/events"; echo $$ > "$TD/dmesg.pid"
echo "[    1.000000] fake dmesg line"
exec /bin/sleep 60
D
cat > "$t/bin/timeout" <<'D'
#!/bin/sh
shift; exec "$@"
D
for d in bin tbin; do
	cat > "$t/$d/getprop" <<'D'
#!/bin/sh
cat "$TD/props/$1" 2>/dev/null; true
D
	cat > "$t/$d/setprop" <<'D'
#!/bin/sh
echo "$2" > "$TD/props/$1"; echo "setprop $*" >> "$TD/events"
D
done
chmod +x "$t/bin"/* "$t/tbin"/*
ALOG=$t/alog

# run_bg ARGS...: start doha_cycles.sh (TMO=1: start the timer first and wait
# until it blocks in its dd). Env knobs pass through.
run_bg() {
	rm -rf "$t/props"/* "$t"/wake/* "$t/events" "$t/nsleep" "$t/nsusp" "$t/hanging" "$t/kmsg" "$t/tkmsg" \
		"$t/cyc.log" "$t/ndd" "$t/kick" "$t/out" "$t/tout"
	echo 0 > "$t/stats/success"; echo 0 > "$t/stats/fail"; echo 0 > "$t/fires"; echo 0 > "$t/efire"
	rm -rf "$t/udc" "$t/dmesg.out"; mkdir "$t/udc"; echo connect > "$t/udc/soft_connect"
	[ -n "$PROPUSB" ] && echo "$PROPUSB" > "$t/props/debug.doha.cycles_usb"
	: > "$ALOG"; : > "$t/rtc_state"; : > "$t/rtc_who"; : > "$t/events"
	TD=$t "$t/bin/clk" "${UP:-100}"
	[ -n "$OWNER" ] && echo 1 > "$t/props/debug.doha.owner_present"
	[ -z "${TOUT+x}" ] && TOUT=1800
	[ -n "$TOUT" ] && echo "$TOUT" > "$t/props/ro.boot.doha.timeout"
	export TD=$t ORDER STOP_AT HANG_AT FAKE_SUSPEND BUSY_VAL KILL_AT SNEAK_AT TMO
	tpid=
	if [ -n "$TMO" ]; then
		PATH=$t/tbin:$t/bin:$PATH DOHA_TIMEOUT_RTC=$t/rtc_state DOHA_TIMEOUT_RTCW="$t/bin/fakertc tmo" \
		 DOHA_TIMEOUT_DEV=/dev/zero DOHA_TIMEOUT_UPTIME=$t/uptime DOHA_TIMEOUT_SINCE=$t/since \
		 DOHA_TIMEOUT_WAKE=$t/wake DOHA_TIMEOUT_RETURN=/bin/true DOHA_TIMEOUT_KMSG=$t/tkmsg \
		 DOHA_TIMEOUT_SYSRQ=$t/sysrq $SH "$timer" 1800 > "$t/tout" 2>&1 &
		tpid=$!
		for i in $(seq 100); do [ -s "$t/ndd" ] && break; /bin/sleep 0.05; done
	fi
	PATH=$t/bin:$PATH DOHA_CYCLES_RTC=$t/rtc_state DOHA_CYCLES_RTCW="$t/bin/fakertc cyc" \
	 DOHA_CYCLES_SINCE=$t/since DOHA_CYCLES_UPTIME=$t/uptime \
	 DOHA_CYCLES_STATS=$t/stats DOHA_CYCLES_WAKE=$t/wake DOHA_CYCLES_KMSG=$t/kmsg \
	 DOHA_CYCLES_LOG=$t/cyc.log DOHA_CYCLES_USB=${USB-on} DOHA_CYCLES_UDC=$t/udc DOHA_CYCLES_DMESG=$t/dmesg.out $SH "$script" "$@" > "$t/out" 2>&1 &
	pid=$!
}
# fin: wait for doha_cycles (bounded), then stop the timer
fin() {
	local i
	for i in $(seq $(( CASE_LIMIT * 10 ))); do kill -0 $pid 2>/dev/null || break; /bin/sleep 0.1; done
	if kill -0 $pid 2>/dev/null; then
		killtree $pid 9; doha_fail "case did not end within ${CASE_LIMIT} s (killed)"
	fi
	wait $pid 2>/dev/null; rc=$?
	if [ -n "$tpid" ]; then
		/bin/sleep ${GRACE:-0.3}   # let the timer react to the last alarm write
		killtree $tpid 9; wait $tpid 2>/dev/null; tpid=
	fi
}
clr() { unset UP OWNER TOUT USB PROPUSB STOP_AT HANG_AT FAKE_SUSPEND BUSY_VAL KILL_AT SNEAK_AT TMO ORDER GRACE; }
cw() { grep '^cyc ' "$ALOG"; }
# cycles' writes: every 0 is followed by +N (N>=1), no +N without its 0, last is +N
pairs_ok() {
	cw | awk 'BEGIN{z=0;ok=1} $2=="0"{if(z)ok=0; z=1; next} $2~/^\+[0-9]+$/{if(!z||substr($2,2)+0<1)ok=0; z=0; next} {ok=0} END{if(z||!ok)exit 1}'
}
# w: cycles' successful +N writes
w() { cw | awk 'NF==2 && $2!="0"{printf "%s ", $2}'; }
# every suspend woke at most MAX s later, from a cycles alarm; none without an alarm
susp_ok() { # max
	awk -v m="$1" '/^NOALARM/{bad=1} /^suspend/{if($2>m||$4!="cyc")bad=1} END{exit bad}' "$t/events"
}
nsusp() { grep -c '^suspend' "$t/events"; }

# 1. WAKE shorter than the deadline: +WAKE each cycle, pairs only
clr; run_bg 3,4; fin
exp="+4 +4 +4 +$(( 1795 - $(cut -d. -f1 "$t/uptime") )) "
doha_expect "wake < deadline: +WAKE per cycle, then the deadline re-arm" "$(w)" "$exp"
pairs_ok; doha_expect "every 0 is followed by +N (N>=1), last write +N" "$?" 0
doha_expect "rc 0 after N cycles" "$rc" 0
doha_expect "alarm left at the deadline (rtc0 1795)" "$(cat "$t/rtc_state")" 1795
grep -q 'doha_cycles: first cycle' "$t/kmsg"; doha_expect "first cycle logged to kmsg" "$?" 0
grep -q 'doha_cycles: end cycles=3' "$t/kmsg"; doha_expect "end logged to kmsg" "$?" 0
grep -q 'cycle 3 ok' "$t/cyc.log"; doha_expect "cyc.log has the cycles" "$?" 0
doha_expect "wakelock released at the end" "$(cat "$t/wake/wake_unlock")" doha_cycles
doha_expect "USB untouched by default" "$(grep -c usb "$t/events")" 0

# 2. WAKE longer than the time left: +left, never +WAKE
clr; UP=1780; run_bg 2,100; fin
g=$(w); case "$g" in *"+100"*) r=has100;; *) r=no100;; esac
doha_expect "WAKE > deadline-now: never writes +WAKE" "$r" no100
doha_expect "WAKE > deadline-now: writes +left (1795-1780=15)" "${g%% *}" "+15"
pairs_ok; doha_expect "pairs only (WAKE>left)" "$?" 0

# 3. deadline already past: +1 and stop
clr; UP=1900; run_bg 5,4; fin
doha_expect "deadline past: only +1 written (the re-arm)" "$(w)" "+1 "
grep -q 'deadline reached' "$t/cyc.log"; doha_expect "deadline past: stops, logged" "$?" 0
pairs_ok; doha_expect "pairs only (deadline past)" "$?" 0

# 4. SIGTERM mid-loop: trap re-arms deadline-now, no bare 0
clr; HANG_AT=3; run_bg 10,4; for i in $(seq 100); do [ -e "$t/hanging" ] && break; /bin/sleep 0.1; done
kill -TERM $pid; pkill -TERM -P $pid; fin
pairs_ok; doha_expect "SIGTERM: alarm never left at 0" "$?" 0
doha_expect "SIGTERM: last write is the deadline re-arm" "$(cw | tail -1)" "cyc +$(( 1795 - $(cut -d. -f1 "$t/uptime") ))"
grep -q 'doha_cycles: end' "$t/kmsg"; doha_expect "SIGTERM: end logged" "$?" 0

# 5. no suspend in 30 s: logged, loop goes on
clr; FAKE_SUSPEND=0; run_bg 2,4; fin
doha_expect "no suspend: logged for both cycles" "$(grep -c 'no suspend in 30s' "$t/cyc.log")" 2
grep -q 'end cycles=2' "$t/kmsg"; doha_expect "no suspend: loop goes on to the end" "$?" 0
pairs_ok; doha_expect "pairs only (no suspend)" "$?" 0

# 6. debug.doha.timeout_stop=1 ends it
clr; STOP_AT=3; run_bg 20,4; fin
grep -q 'timeout_stop' "$t/cyc.log"; doha_expect "timeout_stop ends the loop" "$?" 0
n=$(grep -c 'cycle .* ok' "$t/cyc.log"); [ "$n" -lt 20 ]; doha_expect "timeout_stop: fewer than N cycles" "$?" 0
pairs_ok; doha_expect "pairs only (timeout_stop)" "$?" 0

# 7. USB off: refused without the owner property, runs with it and restores USB
clr; USB=off; run_bg 2,4; fin
doha_expect "USB off without owner_present: exit 3" "$rc" 3
doha_expect "USB off refused: nothing written to the alarm" "$(cat "$ALOG")" ""
grep -q 'USB off refused' "$t/kmsg"; doha_expect "USB off refused: logged to kmsg" "$?" 0
doha_expect "USB off refused: USB not touched" "$(grep -c usb "$t/events")" 0
clr; USB=off; OWNER=1; run_bg 2,4; fin
grep -q 'setprop sys.usb.config none' "$t/events"; doha_expect "USB off with owner_present: gadget off" "$?" 0
grep -q 'setprop sys.usb.config adb' "$t/events"; doha_expect "USB off: restored to adb at the end" "$?" 0
pairs_ok; doha_expect "pairs only (USB off)" "$?" 0

# 7b. udc mode (backlog 1009): soft_connect off before every cycle's suspend,
# restored on every exit, dmesg captured, same alarm rules
clr; USB=udc; run_bg 2,4; fin
doha_expect "udc without owner_present: exit 3" "$rc" 3
doha_expect "udc refused: no alarm write, no settings, soft_connect untouched" "$(cat "$ALOG"):$(grep -c 'settings\|dmesg' "$t/events"):$(cat "$t/udc/soft_connect")" ":0:connect"
grep -q 'USB udc refused' "$t/kmsg"; doha_expect "udc refused: logged to kmsg" "$?" 0
clr; USB=udc; OWNER=1; run_bg 3,4; fin
doha_expect "udc: rc 0, 3 suspends" "$rc:$(nsusp)" "0:3"
doha_expect "udc: gadget disconnected at every suspend" "$(grep -c '^udcstate disconnect' "$t/events")" 3
doha_expect "udc: soft_connect back to connect at the end" "$(cat "$t/udc/soft_connect")" connect
doha_expect "udc: adb_enabled 0 first, 1 at the end" "$(grep '^settings' "$t/events" | tr '\n' '|')" "settings put global adb_enabled 0|settings put global adb_enabled 1|"
doha_expect "udc: sys.usb.config not touched" "$(grep -c 'setprop sys.usb.config' "$t/events")" 0
grep -q 'fake dmesg line' "$t/dmesg.out"; doha_expect "udc: dmesg -w captured to the file" "$?" 0
doha_expect "udc: dmesg -w killed at the end" "$(kill -0 "$(cat "$t/dmesg.pid")" 2>/dev/null && echo alive || echo gone)" gone
susp_ok 4; doha_expect "udc: every suspend ends at a cycle alarm" "$?" 0
pairs_ok; doha_expect "pairs only (udc)" "$?" 0
doha_expect "udc: alarm left at the deadline (1795), wakelock released" "$(cat "$t/rtc_state"):$(cat "$t/wake/wake_unlock")" "1795:doha_cycles"
# the property selects it too (the init service has no environment)
clr; USB=; PROPUSB=udc; OWNER=1; run_bg 2,4; fin
doha_expect "udc via debug.doha.cycles_usb: disconnected at both suspends, restored" "$(grep -c '^udcstate disconnect' "$t/events"):$(cat "$t/udc/soft_connect")" "2:connect"
clr; USB=; PROPUSB=udc; run_bg 2,4; fin
doha_expect "udc via property without owner_present: exit 3" "$rc" 3
# deadline reached and SIGTERM: restored, alarm never left at 0
clr; USB=udc; OWNER=1; UP=1780; run_bg 5,10; fin
doha_expect "udc, deadline: restored after the deadline re-arm" "$(cat "$t/udc/soft_connect"):$(cw | tail -1 | cut -d' ' -f2 | cut -c1)" "connect:+"
pairs_ok; doha_expect "pairs only (udc deadline)" "$?" 0
clr; USB=udc; OWNER=1; HANG_AT=3; run_bg 10,4; for i in $(seq 100); do [ -e "$t/hanging" ] && break; /bin/sleep 0.1; done
doha_expect "udc, hung mid-run: gadget is off" "$(cat "$t/udc/soft_connect")" disconnect
kill -TERM $pid; pkill -TERM -P $pid; fin
doha_expect "udc, SIGTERM: soft_connect connect, adb_enabled 1" "$(cat "$t/udc/soft_connect"):$(grep -c 'adb_enabled 1' "$t/events")" "connect:1"
pairs_ok; doha_expect "udc, SIGTERM: alarm never left at 0" "$?" 0
doha_expect "udc, SIGTERM: last write is the deadline re-arm" "$(cw | tail -1)" "cyc +$(( 1795 - $(cut -d. -f1 "$t/uptime") ))"
# no alarm holds: the wakelock stays, but the gadget is restored anyway
clr; USB=udc; OWNER=1; BUSY_VAL=all; run_bg 3,4; fin
doha_expect "udc, nothing arms: exit 4, gadget restored, wakelock kept" "$rc:$(cat "$t/udc/soft_connect"):$(cat "$t/wake/wake_unlock" 2>/dev/null)" "4:connect:"
clr; USB=bogus; run_bg 2,4; fin
doha_expect "bad USB mode: refused (exit 2), no alarm write" "$rc:$(cat "$ALOG")" "2:"

# 8. guards: no timer = no run; bad args
clr; TOUT=; run_bg 2,4; fin
doha_expect "no ro.boot.doha.timeout: refuses (exit 2), no alarm write" "$rc:$(cat "$ALOG")" "2:"
clr; run_bg abc; fin
doha_expect "bad args: refuses (exit 2), no alarm write" "$rc:$(cat "$ALOG")" "2:"
clr; run_bg 2 4 ; fin
pairs_ok && grep -q 'end cycles=2' "$t/kmsg"; doha_expect "'N WAKE' form works too" "$?" 0

# 8b. 32-bit shell (#256): a 9+ digit number would wrap on the phone's mksh
# (a host shell cannot show it), so each argument and override is refused up
# front: exit 2, no alarm write. 8 digits still run.
for bad in 4294967297,4 2,4294967297 2,3000000000 3000000000,4 2,08 2,0 123456789,4; do
	clr; run_bg $bad; fin
	doha_expect "32-bit: args $bad refused (exit 2), no alarm write" "$rc:$(cat "$ALOG")" "2:"
done
clr; run_bg 2,4 3000000000; fin
grep -q "bad limit '3000000000'" "$t/kmsg"; doha_expect "32-bit: 10-digit LIMIT logged and ignored" "$?" 0
doha_expect "32-bit: 10-digit LIMIT ignored, run goes on" "$rc" 0
clr; TOUT=3000000000; run_bg 2,4; fin
doha_expect "32-bit: 10-digit ro.boot.doha.timeout refused (exit 2), no alarm write" "$rc:$(cat "$ALOG")" "2:"
clr; TOUT=0900; run_bg 2,4; fin
doha_expect "32-bit: ro.boot.doha.timeout with a leading 0 refused" "$rc:$(cat "$ALOG")" "2:"
for v in DOHA_CYCLES_MARGIN DOHA_CYCLES_NOSUSPEND; do
	clr; export $v=3000000000; run_bg 2,4; fin; unset $v
	doha_expect "32-bit: $v 10 digits refused (exit 2), no alarm write" "$rc:$(cat "$ALOG")" "2:"
done
clr; run_bg 2,99999999; fin
doha_expect "32-bit: WAKE of 8 digits runs (capped to the deadline)" "$rc" 0
# 9. the alarm does not hold (finding 2b): read back, one retry, then stop
# with exit 4. Cycle arms (+4) always EBUSY, the deadline arm works: the
# deadline is re-armed and verified, the wakelock released.
clr; BUSY_VAL=4; run_bg 5,4; fin
doha_expect "cycle alarm not held: exit 4" "$rc" 4
doha_expect "cycle alarm not held: one retry, then the deadline" "$(cw | tr '\n' ' ')" "cyc 0 cyc +4 EBUSY cyc 0 cyc +4 EBUSY cyc 0 cyc +1695 "
grep -q 'cycle 1: alarm +4 did not hold after a retry, stopping' "$t/kmsg"; doha_expect "cycle alarm not held: logged to kmsg" "$?" 0
doha_expect "cycle alarm not held: no suspend" "$(nsusp)" 0
doha_expect "cycle alarm not held: deadline armed, wakelock released" "$(cat "$t/rtc_state"):$(cat "$t/wake/wake_unlock")" "1795:doha_cycles"
# nothing holds, not even the deadline: the wakelock is kept (never released
# with an unverified alarm), so the timer's bounded wait gets to re-arm
clr; BUSY_VAL=all; run_bg 5,4; fin
doha_expect "no alarm holds: exit 4" "$rc" 4
grep -q 'not verified, keeping wakelock doha_cycles' "$t/kmsg"; doha_expect "no alarm holds: logged to kmsg" "$?" 0
doha_expect "no alarm holds: wakelock never released" "$(cat "$t/wake/wake_unlock" 2>/dev/null)" ""
doha_expect "no alarm holds: no suspend" "$(nsusp)" 0

# 10. with the real doha_timeout.sh on the same wakealarm (finding 1). After
# each wake both run; whoever arms first, every suspend must end at the cycle
# alarm (+4, set by cycles), never at the timer's later deadline, and never
# with no alarm. The timer keeps the pending earlier cycle alarm.
for o in tmofirst cycfirst; do
	clr; TMO=1 ORDER=$o; run_bg 5,4; fin
	doha_expect "timer+cycles ($o): rc 0" "$rc" 0
	doha_expect "timer+cycles ($o): 5 suspends" "$(nsusp)" 5
	susp_ok 4; doha_expect "timer+cycles ($o): each suspend ends at the cycle alarm, none unarmed" "$?" 0
	doha_expect "timer+cycles ($o): timer never cleared a pending alarm" "$(grep -c '^tmo 0' "$ALOG")" 0
	pairs_ok; doha_expect "timer+cycles ($o): cycles' writes are pairs" "$?" 0
	doha_expect "timer+cycles ($o): alarm left at cycles' deadline (1795)" "$(cat "$t/rtc_state")" 1795
	grep -q 'not back in dd' "$t/events"; doha_expect "timer+cycles ($o): timer stayed in its loop" "$?" 1
done
# the timer's wait ends between cycles' "0" and "+4" (2nd cycle) and it arms
# its deadline in between: cycles' +4 gets EBUSY, the read-back sees the
# deadline, the retry wins, and the suspend still ends at +4
clr; TMO=1 SNEAK_AT=2; run_bg 4,4; fin
doha_expect "timer in between: rc 0" "$rc" 0
cw | grep -q '^cyc +4 EBUSY$'; doha_expect "timer in between: cycles' +4 got EBUSY" "$?" 0
grep -q 'did not hold.*retrying' "$t/cyc.log"; doha_expect "timer in between: read-back caught it, retried" "$?" 0
doha_expect "timer in between: 4 suspends" "$(nsusp)" 4
susp_ok 4; doha_expect "timer in between: every suspend ends at the cycle alarm" "$?" 0
# cycles SIGKILLed between "0" and "+4" (finding 2a): the alarm is empty, its
# wakelock stays held (phone awake), and when the timer's bounded wait runs
# out it re-arms the deadline. ORDER=tmofirst: after each suspend wait until
# the timer is back in its dd (so it has re-armed), else it could arm between
# cycles' next "0" and "+4" (the case above) and cost a retry, which moves
# the 3rd "0" and the suspend count (flaked 1 run in ~6)
clr; TMO=1 ORDER=tmofirst KILL_AT=3 GRACE=1; run_bg 5,4; fin
doha_expect "cycles killed after 0: rc 137" "$rc" 137
doha_expect "cycles killed after 0: its last write is the bare 0" "$(cw | tail -1)" "cyc 0"
doha_expect "cycles killed after 0: 2 suspends before" "$(nsusp)" 2
doha_expect "cycles killed after 0: the timer re-armed its deadline" "$(tail -1 "$ALOG" | cut -d' ' -f1):$([ -n "$(cat "$t/rtc_state")" ] && echo armed)" "tmo:armed"

# backlog 539: every cycle line also reaches kmsg (pstore), not only cyc.log
clr; run_bg 3,4; fin
doha_expect "kmsg: one line per cycle" "$(grep -c '^doha_cycles: cycle [0-9] ok' "$t/kmsg")" 3
grep -q '^doha_cycles: cycle 3 ok +4 ' "$t/kmsg"; doha_expect "kmsg: cycle line has the cyc.log text" "$?" 0

doha_summary "doha_cycles.sh selftest"
