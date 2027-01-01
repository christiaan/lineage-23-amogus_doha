#!/system/bin/sh
# Cable-in suspend test (doha_android#195, backlog 620): docs/mainline/SLEEP.md
# "Cable in, suspend anyway". adb off, then soft_connect disconnect drops the
# dwc3-link wakeup source with VBUS still there; N RTC-wake s2idle cycles;
# then soft_connect connect + adb_enabled 1 bring USB adb back.
# First s2idle of a kernel with USB off: only with the owner at the phone.
# Run as root, detached. adb_enabled 0 stops adbd and init then kills adbd's
# whole cgroup, setsid or not, so the script writes its pid into the root
# cgroup (C620_CGROUP, default /sys/fs/cgroup/cgroup.procs) first, checks it
# is listed there and refuses (exit 2, nothing touched) if it cannot leave:
# without that it would die at "adb off" with USB still on its way down.
# (A proper init service is backlog 767b.) Run it so:
#   setsid sh /data/local/tmp/c620.sh 3 60 < /dev/null > /dev/null 2>&1 &
# Hold mode (backlog 633): "c620.sh hold SECONDS" does the same USB-off
# sequence but no cycles: it arms one RTC wake SECONDS ahead (clamped to the
# timer deadline), lets the phone suspend on its own (Android's own alarm, as
# in doze-check.sh --cable-in, or a long sleep, as in sleep-check.sh
# --cable-in), and at the end restores USB the same way. It refuses (exit 2,
# nothing touched) unless the timer deadline is at least SECONDS + 60 s away
# (cycles: N*(WAKE+10)+200 s). WAKE and SECONDS below 30 s are refused too.
# Exit 5 = INCONCLUSIVE: a suspend_stats counter was empty or not a number
# (at the start or later), so no verdict is possible; USB is restored as always.
# Exit 4 = no suspend proven: the suspend_stats success count, summed over the
# windows in which this script let the phone suspend (c620 released), did not
# rise by the cycles (1 for hold). Verdict limit: the RTC is shared with
# Android's own alarms (timerfd) and this kernel has no last_wakeup_reason, so a
# suspend in our window counts even if Android's alarm, not ours, ended it
# (the wake IRQ is only logged); the wake lock keeps every suspend out of the
# rest of the run. dmesg "PM: suspend entry" is logged for information only
# (the ring can wrap). The verdict is the last "c620: verdict" log line and in
# DONE. A stale lock (pid gone, e.g. after SIGKILL) is taken over (atomically:
# one of several simultaneous runs wins) and USB is restored first.
# Host selftest: mainline/tests/c620-selftest.sh (C620_* variables point the
# script at a fake sysfs tree; C620_HOOK is a test seam, unset on the phone).
# Alarm rules (skill "Hardware rules", doha_cycles.sh): every arm is
# "echo 0; echo +M" with M = min(WAKE, timer deadline - now), read back, one
# retry; never left at 0 (right after each RTC wake, before c620 is held again,
# the deadline is armed with builtins only); EXIT/TERM/INT/HUP re-arm the
# deadline; cleanup ignores further signals until USB is restored (signals
# ignored at entry, e.g. nohup's HUP, cannot be trapped by a shell).
# Logs in /data/local/tmp/c620/ and kmsg ("c620:" lines, pstore).
MODE=cycles; N=${1:-3}; WAKE=${2:-60}; HOLD=
if [ "${1:-}" = hold ]; then MODE=hold; HOLD=${2:-120}; N=0; fi
D=${C620_DIR:-/data/local/tmp/c620}
UDC=${C620_UDC:-/sys/class/udc/4e00000.usb}
RTC=${C620_RTC:-/sys/class/rtc/rtc0/wakealarm}
SINCE=${C620_SINCE:-/sys/class/rtc/rtc0/since_epoch}
S=${C620_POWER:-/sys/power}/suspend_stats
PW=${C620_POWER:-/sys/power}
UPT=${C620_UPTIME:-/proc/uptime}
KMSG=${C620_KMSG:-/dev/kmsg}
DBG=${C620_DEBUG:-/sys/kernel/debug}
WK=${C620_WAKEUP:-/sys/class/wakeup}
CG=${C620_CGROUP:-/sys/fs/cgroup/cgroup.procs}
now() { read u _ < $UPT; echo ${u%.*}; }
HAVE_TO=$(command -v timeout)
to() { if [ -n "$HAVE_TO" ]; then timeout -k 2 10 "$@"; else "$@"; fi; }
STALE=
if ! mkdir $D.lock 2> /dev/null; then
	p=$(cat $D.lock/pid 2> /dev/null)
	# stale only if the pid file names a pid that is gone
	case "$p" in ''|*[!0-9]*) p=;; esac
	[ -n "${C620_LOCK_PAUSE:-}" ] && sleep $C620_LOCK_PAUSE    # test seam: widen the race
	# Takeover is atomic: of all runs that saw the same stale pid only the one
	# whose mkdir of $D.lock.take.PID succeeds goes on, and it overwrites the pid
	# file in the existing lock dir (the lock dir is never removed, so no third
	# run can slip in with a plain mkdir and skip the USB restore). The take dir
	# is removed once the pid file is ours; a run killed in those few ms leaves
	# it behind and later runs refuse until it is removed by hand.
	if [ -n "$p" ] && ! kill -0 $p 2> /dev/null && mkdir $D.lock.take.$p 2> /dev/null; then
		if [ "$(cat $D.lock/pid 2> /dev/null)" = "$p" ]; then
			echo $$ > $D.lock/pid; STALE=$p
		fi
		rmdir $D.lock.take.$p
	fi
	if [ -z "$STALE" ]; then
		for t in $D.lock.take.*; do
			[ -d "$t" ] || continue
			m="c620: leftover takeover dir $t (a run killed while taking over a stale lock); if no c620 run is active, clear it with: rmdir $t"
			echo "$m" > $KMSG; echo "$m" >&2; exit 1
		done
		echo "c620: second instance, exiting" > $KMSG; exit 1
	fi
fi
echo $$ > $D.lock/pid
trap 'rm -rf $D.lock' EXIT
rm -rf $D; mkdir -p $D
log() { echo "c620: $*" > $KMSG; echo "$(now) $*" >> $D/log.txt; }
refuse() { log "$*, refusing"; exit 2; }
# rd_num FILE: RV = the file's content, only if it is all digits (an empty or
# unreadable counter must not reach $(( )): a syntax error there kills the shell).
# bad_read runs in the main shell (never inside $( )): INCONCLUSIVE, exit 5,
# and the EXIT trap does the normal cleanup (USB back, deadline re-armed, lock released).
# (32-bit shell, #256: also at most 9 digits and no leading zero, or it could wrap)
rd_num() { RV=$(cat "$1" 2> /dev/null); case "$RV" in ''|*[!0-9]*|0?*|??????????*) RV=; return 1;; esac; }
bad_read() { VERDICT=INCONCLUSIVE; log "verdict INCONCLUSIVE: $1 is empty or not a number, no verdict possible"; exit 5; }
echo $$ > $CG 2>> $D/log.txt && grep -qx "$$" $CG 2> /dev/null || refuse "cannot leave adbd's cgroup ($CG)"
if [ -n "$STALE" ]; then
	log "stale lock of pid $STALE (killed run?): restoring USB first"
	printf connect > $UDC/soft_connect 2>> $D/log.txt; sleep 1
	to settings put global adb_enabled 1
fi
T=$(getprop ro.boot.doha.timeout)
# The phone's sh is 32-bit (#256, docs/mainline/ANDROID-USERSPACE.md). The timer
# reads the same value with init's rule (doha_timeout.sh): 60..99999999 s without
# a leading zero, anything else is 1800, so DEADLINE is what the timer really uses.
case "$T" in
'') refuse "no ro.boot.doha.timeout";;
*[!0-9]*|0*|?????????*) log "timeout '$T' is not 60..99999999, the timer uses 1800"; T=1800;;
*) [ "$T" -lt 60 ] && { log "timeout $T is under 60, the timer uses 1800"; T=1800; };;
esac
DEADLINE=$(( T - 5 ))
if [ $MODE = hold ]; then
	# 1..8 digits, no leading zero: HOLD + 60 and the clock sums stay far under 2^31
	case "$HOLD" in ''|*[!0-9]*|0*|?????????*) refuse "bad hold seconds '$HOLD' (1..8 digits, no leading zero)";; esac
	[ $HOLD -ge 30 ] || refuse "hold $HOLD s is under 30 s"
else
	case "$N,$WAKE" in *[!0-9,]*|,*|*,) refuse "bad cycles/wake seconds";; esac
	case "$N" in 0*|?????????*) refuse "bad cycles '$N' (1..8 digits, no leading zero)";; esac
	case "$WAKE" in 0*|?????????*) refuse "bad wake seconds '$WAKE' (1..8 digits, no leading zero)";; esac
	[ $N -ge 1 ] || refuse "cycles $N under 1"
	[ $WAKE -ge 30 ] || refuse "wake $WAKE s is under 30 s"
fi
# C620_NOROOM is a test seam (unset on the phone): skips the guard to test the clamps
room() {
	if [ $MODE = hold ]; then [ $(( DEADLINE - $(now) )) -ge $(( HOLD + 60 )) ]
	# N*(WAKE+10)+200 <= left, written as a division: the product of two 8-digit
	# numbers would wrap (#256)
	else [ $N -le $(( (DEADLINE - $(now) - 200) / (WAKE + 10) )) ]; fi
}
[ -n "${C620_NOROOM:-}" ] || room || refuse "timer deadline only $(( DEADLINE - $(now) )) s away (hold: needs hold + 60, cycles: N*(wake+10)+200)"
hold() { echo c620 > $PW/wake_lock; }
release() { echo c620 > $PW/wake_unlock; }
held() {
	p=$(cat $RTC 2> /dev/null); n=$(cat $SINCE 2> /dev/null)
	case "$p,$n" in ,*|*,|*[!0-9,]*) return 1;; esac
	# 32-bit shell (#256): a 10-digit alarm may not start with 3-9 (4294967296+k
	# would wrap to a small number), the epoch must leave room for + M (M < 1e8)
	case $p in ??????????) case $p in [3-9]*) return 1;; esac;; ???????????*) return 1;; esac
	case $n in ??????????) case $n in [01]*|20[0-3]*|204[0-6]*) ;; *) return 1;; esac;; ??????????*) return 1;; esac
	[ $p -ge $(( n + $1 - 2 )) ] && [ $p -le $(( n + $1 )) ]
}
# test seams, no-ops on the phone: rtc_write turns "+M" into the RTC's
# absolute time in a fake tree; spin runs once per pass of the builtin-only
# wait loops (the fake clock advances there).
rtc_write() { echo $1 > $RTC; }
spin() { :; }
arm() {
	m=$1; l=$(( DEADLINE - $(now) ))
	[ $l -lt $m ] && m=$l
	[ $m -lt 1 ] && m=1
	armed=$m
	rtc_write 0; rtc_write +$m
	held $m && return 0
	log "alarm +$m did not hold, retrying"
	rtc_write 0; rtc_write +$m
	held $m
}
usbstate() { echo "udc_state=$(cat $UDC/state 2> /dev/null) g1_UDC=$(cat /config/usb_gadget/g1/UDC 2> /dev/null) sys.usb.state=$(getprop sys.usb.state) $(grep dwc3-link $DBG/wakeup_sources | tr -s ' \t' ' ')"; }
snap() {
	{ echo "boottime $(now)"; for f in success fail failed_suspend last_failed_dev; do echo "$f $(cat $S/$f)"; done
	  echo "wake_lock $(cat $PW/wake_lock)"; } > $D/$1-stats.txt
	cat $DBG/wakeup_sources > $D/$1-wakeup_sources.txt 2>&1
	for w in $WK/wakeup*; do
		echo "$(cat $w/name) active=$(cat $w/active_count) event=$(cat $w/event_count) wakeup=$(cat $w/wakeup_count) total_ms=$(cat $w/total_time_ms)"
	done > $D/$1-wakeup.txt
}
WIN=0; cleaned=; usb_off=; ncyc=0; armed=0; bring=; VERDICT=
# right after an RTC wake the alarm is 0 and Android may suspend again within
# ~100 ms: arm the deadline (builtins only, $1 = uptime) before taking c620
rearm_fast() {
	l=$(( DEADLINE - ${1%.*} )); [ $l -lt 1 ] && l=1
	rtc_write 0; rtc_write +$l
}
cleanup() {
	[ -n "$cleaned" ] && return
	# a second TERM/INT/HUP must not skip the restore below
	trap '' INT TERM HUP
	hold
	if arm 999999999; then log "end: deadline re-armed +$armed"; else log "end: deadline re-arm +$armed NOT verified"; fi
	snap end
	log "end: before restore $(usbstate) success=$(cat $S/success) fail=$(cat $S/fail)"
	if [ -n "$usb_off" ]; then
		k=0
		until echo connect > $UDC/soft_connect 2>> $D/log.txt; do
			k=$((k + 1)); log "soft_connect connect failed ($k)"
			[ $k -ge 5 ] && break
			sleep 1
		done
		sleep 1
		to settings put global adb_enabled 1
	fi
	to settings put global stay_on_while_plugged_in 2
	to input keyevent KEYCODE_WAKEUP
	sleep 5
	log "end: cycles=$ncyc USB restored, $(usbstate)"
	dmesg > $D/dmesg.txt
	echo "done $(now) ${VERDICT:-no verdict}" > $D/DONE
	sync
	# back to the state the bring-up timer left: its lock held, ours dropped
	if [ -n "$bring" ]; then echo doha_bringup > $PW/wake_lock 2> /dev/null; release; fi
	cleaned=1
	rm -rf $D.lock
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP
hold
[ -n "${C620_HOOK:-}" ] && . "$C620_HOOK"
[ -n "${C620_HOOK:-}" ] || mount -t debugfs debugfs /sys/kernel/debug 2> /dev/null
echo 1 > $PW/pm_debug_messages 2> /dev/null
arm 999999999 || log "initial deadline arm not verified"
log "start N=$N wake=$WAKE hold=$HOLD up=$(now) deadline=$DEADLINE alarm=+$armed $(usbstate)"
snap start
rd_num $S/success || bad_read "suspend_stats/success at start"; S0=$RV; E0=$(dmesg | grep -c 'PM: suspend entry')
to settings put global stay_on_while_plugged_in 0
to input keyevent KEYCODE_SLEEP
usb_off=1
to settings put global adb_enabled 0
sleep 10
log "adb off: $(usbstate) screen $(dumpsys power | grep -o -m1 'mWakefulness=[A-Za-z]*')"
k=0
until echo disconnect > $UDC/soft_connect 2>> $D/log.txt; do
	k=$((k + 1)); [ $k -ge 5 ] && { log "soft_connect disconnect failed 5 times, stopping"; exit 3; }
	sleep 3
done
sleep 6    # dwc3-link is let go of 5 s after the disconnect (patch 0290)
toff=$(now)
log "disconnected: $(usbstate)"
if [ $MODE = hold ]; then
	need=1
	if arm $HOLD; then
		log "hold $HOLD s: armed +$armed, releasing"
		rd_num $S/success || bad_read "suspend_stats/success before the hold window"; hs0=$RV
		release
		echo doha_bringup > $PW/wake_unlock 2> /dev/null && bring=1
		# builtins only (see the cycle loop): wait for the RTC wake at the end
		until read up _ < $UPT; [ $(( ${up%.*} - toff )) -ge $(( armed - 2 )) ]; do spin; done
		rearm_fast $up
		hold
		rd_num $S/success || bad_read "suspend_stats/success after the hold window"; WIN=$(( RV - hs0 ))
		log "hold: up again after $(( $(now) - toff )) s, success=$(cat $S/success)"
	else
		log "hold: alarm +$armed did not hold, not suspending"
	fi
else
need=$N
i=1
while [ $i -le $N ]; do
	rd_num $S/success || bad_read "suspend_stats/success before cycle $i"; s0=$RV; f0=$(cat $S/fail)
	if ! arm $WAKE; then log "cycle $i: alarm +$armed did not hold, stopping"; break; fi
	log "cycle $i: armed +$armed, releasing"
	release
	echo doha_bringup > $PW/wake_unlock 2> /dev/null && bring=1
	# builtins only: Android re-suspends within ~100 ms of the RTC wake
	t0=$(now); s=$s0
	while :; do
		read up _ < $UPT; up=${up%.*}
		read s < $S/success || break    # up is set first: rearm_fast needs it
		[ "$s" != "$s0" ] && break
		[ $(( up - t0 )) -gt $(( WAKE + 30 )) ] && break
		spin
	done
	rearm_fast $up
	hold
	rd_num $S/success || bad_read "suspend_stats/success after cycle $i"; WIN=$(( WIN + RV - s0 ))
	ncyc=$i
	log "cycle $i: success $s0->$(cat $S/success) fail $f0->$(cat $S/fail) waited=$(( $(now) - t0 )) irq=$(cat $PW/pm_wakeup_irq 2> /dev/null) last_failed_dev=$(cat $S/last_failed_dev 2> /dev/null) $(usbstate)"
	sleep 5
	i=$((i + 1))
done
while [ $(( $(now) - toff )) -lt 180 ]; do sleep 5; done
log "3-min check ($(( $(now) - toff )) s after disconnect): $(usbstate) success=$(cat $S/success) wake_lock=$(cat $PW/wake_lock)"
fi
# verdict: only suspends in our own windows count (see the header for the limit);
# the global success delta and the dmesg count are logged for comparison
rd_num $S/success || bad_read "suspend_stats/success at the end"; ds=$(( RV - S0 )); de=$(( $(dmesg | grep -c 'PM: suspend entry') - E0 ))
if [ $WIN -ge $need ]; then VERDICT=PASS; else VERDICT=FAIL; fi
log "verdict $VERDICT: success in our windows +$WIN, needed $need (success since start +$ds, dmesg PM: suspend entry +$de, info only)"
[ $VERDICT = PASS ] || exit 4
exit 0
