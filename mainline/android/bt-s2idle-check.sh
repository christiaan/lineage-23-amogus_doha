#!/bin/bash
# Bluetooth setup/failure racing s2idle (doha_android#334, backlog 735).
# This is the p334a test (HAL early return after an initializationComplete
# error + kernel patch 0189) as a script that lives on master, so the next
# image can rerun it. The phone half is the old p334a.sh, the host half the
# old p334a-host.sh; both are in this one file (bts_phone_script below).
#
# Steps (each prints "STEP <name>: PASS|FAIL|WARN ..."; PASS needs BT ON again
# and `bluetooth_gd_timer` not held in the suspend_control wakelock table):
#   0  baseline          enable BT, wait for ON
#   A  HAL kill -9       HAL restarts, BT comes back
#   B  serdev unbind/bind + doha_btaddr   (a new QCA setup is required)
#   C1-C6  `enable` followed 0.2 s (0.4 s in C6) later by a forced s2idle; PASS
#          also needs echo mem rc=0 with suspend_stats/success risen since just
#          before it, and a new QCA setup since the enable (BT ON read after the
#          resume)
#   10 rfkill block right before s2idle (from the "Test sketch for a later
#      phone slot" in docs/mainline/BLUETOOTH.md): after the wake the
#      gd_timer must stay inactive and the phone must suspend again at
#      once. WARN, never FAIL, while unproven: a bad result prints WARN with
#      the reason and does not change the verdict.
# VERDICT: PASS when steps 0, A, B, C1-C6 all pass (WARN does not count).
#
# Hardware rules (doha_android/CLAUDE.md, mainline):
#  - drives only the test unit (doha_guard), needs adb root;
#  - writes only BT toggles (cmd bluetooth_manager, HAL kill, serdev
#    unbind/bind, rfkill soft block), the screen/stay-on settings (restored), the
#    Bluetooth on/off state as at the start (restored), the `bts` wake lock
#    (released on every exit once the deadline is re-armed),
#    adbd and the USB gadget for the suspend rounds (restored), and rtc0's
#    wakealarm (below);
#  - no sound is played.
#
# RTC alarm (docs/mainline/SLEEP.md, timer images). The bring-up timer
# (androidboot.doha.timeout) and this script share the one rtc0 wakealarm.
# Before every suspend the phone script arms min(BTS_WAKE, deadline - boottime
# - 90 s), read back (since_epoch + N, +-3 s); an alarm that does not read back
# means NO suspend and that step FAILs. An alarm the timer deadline clamps below 30 s is refused.
# The timer is REQUIRED: without androidboot.doha.timeout, or when the phone
# cannot work out the deadline, both halves refuse (exit 2, no suspend, no
# wakealarm write). A new alarm is written straight over the old one; only if
# the RTC refuses that (EBUSY) is 0 written, with the new value right behind it
# in the same command. The alarm is never left at 0: right after every wake the
# deadline is re-armed (before the Bluetooth checks), and on every exit (EXIT,
# TERM, HUP, INT; further signals are ignored meanwhile) the final write is the
# timer's deadline (timeout - uptime - 5 s, at least 5 s), as in
# pwrkey-wake-check.sh; the script then runs /vendor/bin/doha_return.sh itself
# (root) once the host has collected, or after 30 min. The host refuses unless
# the deadline is at least BTS_MAXRUN + 300 s away, and the phone checks again.
#
# Detaching: the host starts the phone half with `setsid nohup` under adbd, and
# round C stops adbd. That only survives because the script moves itself into
# the root cgroups at start (the cgroup.procs loop in main), so init does not
# kill it with adbd's cgroup. p334a proved it once; if a new image changes
# cgroups or init, recheck this before trusting a run.
#
# Usage: bt-s2idle-check.sh run <runname>     (phone on a test image with adbkey,
#                                              USB in; blocks up to ~45 min)
#        bt-s2idle-check.sh selftest          (fake adb and fake phone, no phone)
# Env: BTS_WAKE (s, default 20), BTS_MAXRUN (s, default 2100: later C rounds
#      are skipped, counted FAIL), BTS_POLL (host poll seconds, default 15).
# Logs: ~/doha/mainline/logs/<runname>/ (summary.txt, bt-s2idle.log, per-step
# logs, check.txt with the STEP lines).
set -u
. "$(dirname "$0")/lib/doha-test.sh"

BTS_WAKE=${BTS_WAKE:-20} BTS_MAXRUN=${BTS_MAXRUN:-2100} BTS_POLL=${BTS_POLL:-15}

# ---- phone script (sh/mksh; runs as root, detached) -------------------------
# BTS_SOURCE_ONLY=1 defines the functions without running (the selftest
# sources it and replaces the I/O functions: bts_rtc_write, bts_suspend_now,
# bts_return, sleep, now, uptime).
bts_phone_script() {
	cat <<'PHONE'
#!/system/bin/sh
# bt-s2idle-check.sh, phone half. Arguments: WAKE MAXRUN. See the host script.
WAKE=${1:-20}; MAXRUN=${2:-2100}
R=${BTS_ROOT:-}
D=$R/data/local/tmp/bt-s2idle
L=$D/bt-s2idle.log
SUM=$D/summary.txt
RTC=$R/sys/class/rtc/rtc0/wakealarm
RTCN=$R/sys/class/rtc/rtc0/since_epoch
S=$R/sys/power/suspend_stats
UDC=$R/sys/class/udc/4e00000.usb
G=$R/config/usb_gadget/g1/UDC
KEEP=$R/data/local/tmp/bt-s2idle.keep
HAL=android.hardware.bluetooth-service.default
DRV=$R/sys/bus/serial/drivers/hci_uart_qca
REARM_DEAD=0 FAILS=0 WARNS=0 DEADLINE='' STAYON='' ADBD_OFF=0 FINISHED=0 RF='' BT0='' SCR0='' RESTORED=0 STAYON_SET=0

# ---- I/O the selftest replaces ----
bts_rtc_write() { echo "$1" > $RTC; }
# the kernel refuses (EBUSY) a new alarm while one is pending, unless the old one
# is cleared: only then 0 is written, and the new value follows in the same
# command, the second write twice, so the alarm is not left at 0.
bts_rtc_swap() { echo 0 > $RTC; echo "$1" > $RTC || echo "$1" > $RTC; }
bts_wake_lock() { echo "$1" > $R/sys/power/wake_lock; }
bts_wake_unlock() { echo "$1" > $R/sys/power/wake_unlock; }
bts_suspend_now() { echo mem > $R/sys/power/state; }
bts_return() { sh $R/vendor/bin/doha_return.sh "$1"; }
now() { date +%s; }
uptime() { read up _ < $R/proc/uptime; echo ${up%.*}; }

log() { echo "$(uptime) $(now) $*" >> $L; echo "bt-s2idle: $*" > $R/dev/kmsg 2>/dev/null; sync; }
hold() { bts_wake_lock bts; }
unhold() { bts_wake_unlock bts; }
sum() { echo "$*" >> $SUM; log "SUMMARY $*"; }
dmesg_after() { dmesg | awk -F'[][]' -v T="$1" '$2+0 > T'; }
bt_state() { dumpsys bluetooth_manager 2>/dev/null | grep -iE '^ *state:' | head -1 | sed 's/^ *[Ss]tate: *//'; }
bt_on() { dumpsys bluetooth_manager 2>/dev/null | grep -iE '^ *state:' | grep -qE ' ON *$'; }
bt_off() { dumpsys bluetooth_manager 2>/dev/null | grep -iE '^ *state:' | grep -qE ' OFF *$'; }
# wait_on MAXSEC: sets WON to seconds waited, returns 0 if BT ON.
wait_on() { t=$(now); WON=0
	while :; do
		bt_on && return 0
		WON=$(( $(now) - t )); [ $WON -ge $1 ] && return 1
		sleep 1
	done; }
wait_off() { t=$(now); WOFF=0
	while :; do
		bt_off && return 0
		WOFF=$(( $(now) - t )); [ $WOFF -ge $1 ] && return 1
		sleep 1
	done; }
# gd_timer held = its row in the wakelock table says Active (absent = not held)
gd_line() { dumpsys suspend_control_internal 2>/dev/null | grep bluetooth_gd_timer | head -1 | tr -s ' '; }
# gd_state: free | HELD | UNKNOWN. An empty or failing dumpsys (service missing)
# says nothing, so it is UNKNOWN (INCONCLUSIVE), never free.
gd_state() {
	gdo=$(dumpsys suspend_control_internal 2>/dev/null) || { echo UNKNOWN; return; }
	[ -n "$gdo" ] || { echo UNKNOWN; return; }
	if echo "$gdo" | grep bluetooth_gd_timer | head -1 | grep -q '| *Active '; then echo HELD; else echo free; fi
}
# gd_held: true unless the table was read and the timer is free
gd_held() { [ "$(gd_state)" != free ]; }
setups() { dmesg | grep -c 'QCA setup on UART is completed'; }
hal_pid() { pidof $HAL; }
btinfo() { ls $R/sys/class/bluetooth 2>&1 | tr '\n' ' '; }
# step_result NAME OKFLAG(1/0) DETAIL: BT ON and gd_timer not held both needed
step_result() {
	g=$(gd_state)
	r=PASS; { [ "$2" = 1 ] && [ $g = free ]; } || { r=FAIL; FAILS=$((FAILS+1)); }
	[ $g = UNKNOWN ] && r="FAIL INCONCLUSIVE(no suspend_control table)"
	sum "STEP $1: $r bt_state=[$(bt_state)] gd_timer=$g ($(gd_line | cut -c1-90)) $3"
}
# step_warn NAME OKFLAG DETAIL: like step_result, but a bad result is WARN.
step_warn() {
	g=$(gd_state)
	r=PASS; { [ "$2" = 1 ] && [ $g = free ]; } || { r=WARN; WARNS=$((WARNS+1)); }
	sum "STEP $1: $r bt_state=[$(bt_state)] gd_timer=$g $3"
}

# ---- RTC ----
# deadline_left: seconds to the bring-up timer's deadline (timeout - uptime),
# empty when there is no timer or uptime/timeout can't be read.
deadline_left() {
	tmo=$(tr ' ' '\n' < $R/proc/cmdline | sed -n 's/androidboot.doha.timeout=//p')
	u=$(uptime)
	[ -n "$tmo" ] || return 1
	# 32-bit shell (#256): uptime at most 9 digits; the timeout follows init's own
	# rule (doha_timeout.sh): 60..99999999 s without a leading zero, else 1800
	case $u in ''|*[!0-9]*|??????????*) return 1 ;; esac
	case $tmo in
	''|*[!0-9]*|0*|?????????*) tmo=1800 ;;
	*) [ "$tmo" -lt 60 ] && tmo=1800 ;;
	esac
	echo $(( tmo - u ))
}
# rtc_held N: the wakealarm reads back as since_epoch + N (+-3).
rtc_held() {
	n=$(cat $RTCN 2>/dev/null); a=$(cat $RTC 2>/dev/null)
	case $n$a in ''|*[!0-9]*) return 1 ;; esac
	# 32-bit shell (#256): a 10-digit alarm may not start with 3-9 (4294967296+k
	# would wrap to a small number), the epoch must leave room for + N (N < 1e8)
	case $a in ??????????) case $a in [3-9]*) return 1 ;; esac ;; ??????????*) return 1 ;; esac
	case $n in ??????????) case $n in [01]*|20[0-3]*|204[0-6]*) ;; *) return 1 ;; esac ;; ??????????*) return 1 ;; esac
	[ "$a" -ge $(( n + $1 - 3 )) ] && [ "$a" -le $(( n + $1 + 3 )) ]
}
# arm_alarm N: write +N straight over the old alarm (like c620-cable-suspend.sh
# and doha_cycles.sh, those clear first because this RTC answers EBUSY while an
# alarm is pending). Never write 0 first: only when the direct write does not
# read back is the alarm cleared, and then +N follows in the same command.
arm_alarm() {
	bts_rtc_write +$1 2>/dev/null
	rtc_held $1 && return 0
	bts_rtc_swap +$1 2>/dev/null
	rtc_held $1 && { log "alarm +$1 needed clear+set (direct write refused)"; return 0; }
	return 1
}
# arm_next: the alarm for the next suspend, min(WAKE, deadline - 90 s).
arm_next() {
	w=$WAKE; dl=$(deadline_left) || { log "arm_next: no deadline, refusing to suspend"; return 1; }
	min=5; [ $(( dl - 90 )) -lt $w ] && { w=$(( dl - 90 )); min=30; }	# clamped by the deadline: 30 s at least
	[ $w -ge $min ] || { log "arm_next: only ${w}s of alarm fit before the timer deadline"; return 1; }
	arm_alarm $w && { ALARM=$w; return 0; }
	log "arm_next: alarm +${w}s did not read back (got '$(cat $RTC 2>/dev/null)')"; return 1
}
# rearm_deadline: leave the alarm at the timer's deadline, never 0 on a timer image.
# rc 0 re-armed, 1 no deadline (alarm untouched), 3 re-arm failed AND the phone
# was told to return (rearm_fallback): the caller must stop, see rearm_abort.
rearm_deadline() {
	dl=$(deadline_left) || { log "RE-ARM IMPOSSIBLE: no deadline, wakealarm left as it is (never written 0)"; return 1; }
	left=$(( dl - 5 )); [ $left -lt 5 ] && left=5
	arm_alarm $left && log "timer deadline re-armed: +${left}s (read back)" && return 0
	log "RE-ARM FAILED: +${left}s did not read back (got '$(cat $RTC 2>/dev/null)')"
	rearm_fallback
}
# rearm_fallback: the alarm may be 0, so the bring-up timer could not wake an
# s2idle phone. (a) hold a wake lock so it can't suspend, (b) retry the swap a
# few more times, (c) still failing: return to LineageOS through the timer
# service's own property (we run as root).
rearm_fallback() {
	REARM_DEAD=1
	hold
	r=0
	while [ $r -lt 5 ]; do
		sleep 2; r=$((r+1))
		dl=$(deadline_left) || break
		left=$(( dl - 5 )); [ $left -lt 5 ] && left=5
		arm_alarm $left && { log "timer deadline re-armed on fallback try $r: +${left}s"; REARM_DEAD=0; return 0; }
	done
	log "RE-ARM FAILED for good: wake lock held, setprop debug.doha.return 1"
	setprop debug.doha.return 1
	return 3
}
# rearm_abort: after rc 3 from rearm_deadline: record the verdict, leave (the
# EXIT trap restores the rest but keeps the wake lock; the phone is returning).
rearm_abort() {
	sum "STEP rearm: FAIL deadline re-arm failed, phone returned"
	echo "VERDICT: FAIL (deadline re-arm failed, phone returned)" >> $SUM
	echo DONE > $D/DONE; sync; FINISHED=1
	exit 4
}
# rearm_checked: rearm_deadline, aborting the run when it had to give up.
rearm_checked() { rearm_deadline; [ $? = 3 ] && rearm_abort; return 0; }
restore_usb() {
	if [ $ADBD_OFF = 1 ]; then
		echo 0 > $UDC/soft_connect 2>/dev/null
		echo 4e00000.usb > $G 2>/dev/null
		echo connect > $UDC/soft_connect 2>/dev/null
		start adbd; ADBD_OFF=0
	fi
}
# screen_state: Awake, Asleep, Dozing ... (empty when unreadable)
screen_state() { dumpsys power 2>/dev/null | grep -o 'mWakefulness=[A-Za-z]*' | head -1 | sed 's/.*=//'; }
# restore_state: rfkill unblocked, stay-on, Bluetooth and screen as at the start.
restore_state() {
	[ $RESTORED = 1 ] && return 0
	RESTORED=1
	[ -n "$RF" ] && { echo 0 > $RF/soft; log "restore: rfkill soft 0"; RF=''; }
	if [ $STAYON_SET = 1 ]; then
		case $STAYON in
		''|null) settings delete global stay_on_while_plugged_in >/dev/null 2>&1 ;;
		*) settings put global stay_on_while_plugged_in "$STAYON" >/dev/null 2>&1 ;;
		esac
	fi
	case $BT0 in
	OFF) cmd bluetooth_manager disable >/dev/null 2>&1; log "restore: BT off (was $BT0)" ;;
	ON) cmd bluetooth_manager enable >/dev/null 2>&1; log "restore: BT on (was $BT0)" ;;
	'') ;;
	*) log "restore: BT was [$BT0], left as it is" ;;
	esac
	if [ -n "$SCR0" ]; then
		sc=$(screen_state)
		if [ "$SCR0" = Awake ] && [ "$sc" != Awake ]; then input keyevent KEYCODE_WAKEUP; log "restore: screen woken (was $SCR0, now $sc)"
		elif [ "$SCR0" != Awake ] && [ "$sc" = Awake ]; then input keyevent KEYCODE_SLEEP; log "restore: screen off (was $SCR0)"; fi
	fi
}
# sig_exit CODE: ignore every further signal at once, then exit (the EXIT trap
# runs cleanup).
sig_exit() { trap '' TERM HUP INT; exit $1; }
# runs on every exit and on TERM/HUP/INT: re-arm first, then restore, then
# release our wake lock (the re-armed deadline brings the phone back).
cleanup() {
	[ $FINISHED = 2 ] && return 0
	FINISHED=2
	trap '' TERM HUP INT
	[ $REARM_DEAD = 1 ] || rearm_deadline	# same fallback inside; after rearm_abort it already ran
	restore_usb
	restore_state
	[ $REARM_DEAD = 1 ] || unhold	# a failed re-arm keeps the lock until the phone returns
	return 0
}

# do_suspend: arm the alarm, drop our wake lock, echo mem, take it back.
# Returns 1 without suspending when the alarm can't be armed and read back.
do_suspend() {
	SOK=0; SRC=''; SS0=''; SS1=''
	arm_next || return 1
	SS0=$(cat $S/success)
	unhold
	bts_wake_unlock doha_bringup 2>/dev/null
	bts_suspend_now; SRC=$?
	hold
	SS1=$(cat $S/success)
	# a real suspend: rc 0 AND suspend_stats/success rose since just before
	SOK=0; case $SS0$SS1 in ''|*[!0-9]*) ;; *) [ $SRC = 0 ] && [ $SS1 -gt $SS0 ] && SOK=1 ;; esac
	# cover the timer between suspends: deadline back in at once after the wake
	rearm_checked
	log "echo mem rc=$SRC success $SS0->$SS1 ok=$SOK fail=$(cat $S/fail) alarm=${ALARM}s resume=$(cat $R/sys/kernel/wakeup_reasons/last_resume_reason 2>/dev/null | tr '\n' ' ')"
	return 0
}

main() {
	# 32-bit shell (#256): WAKE and MAXRUN are 1..8 digits without a leading zero
	# (the host checks too); refused before anything is touched
	badarg=
	case $WAKE in ''|0*|*[!0-9]*|?????????*) badarg="wake '$WAKE'" ;; esac
	case $MAXRUN in ''|0*|*[!0-9]*|?????????*) badarg="$badarg maxrun '$MAXRUN'" ;; esac
	if [ -n "$badarg" ]; then
		mkdir -p $D; : > $SUM
		sum "REFUSED: bad argument ($badarg): 1..8 digits, no leading zero (32-bit shell)"
		echo "VERDICT: FAIL (refused)" >> $SUM
		echo DONE > $D/DONE; return 2
	fi
	trap cleanup EXIT
	trap 'sig_exit 143' TERM
	trap 'sig_exit 129' HUP
	trap 'sig_exit 130' INT
	for p in $R/sys/fs/cgroup/cgroup.procs $R/dev/cg2_bpf/cgroup.procs $R/acct/cgroup.procs $R/dev/cpuctl/cgroup.procs $R/dev/cpuset/cgroup.procs; do
		[ -w $p ] && echo $$ > $p 2>/dev/null
	done
	mkdir -p $D $R/dev
	: > $SUM
	T0=$(uptime)
	hold
	touch $KEEP
	log "start wake=$WAKE maxrun=$MAXRUN uname=$(uname -r)"
	# the deadline guard: nothing is suspended unless the timer is far enough away
	dl=$(deadline_left) || {
		sum "REFUSED: no bring-up timer (androidboot.doha.timeout) or no readable uptime: not suspending"
		echo "VERDICT: FAIL (refused)" >> $SUM
		echo DONE > $D/DONE; FINISHED=1; wait_keep; return 2
	}
	DEADLINE=$dl
	if [ $dl -lt $(( MAXRUN + 300 )) ]; then
		sum "REFUSED: bring-up timer deadline in ${dl}s, need $(( MAXRUN + 300 ))s (maxrun + 300)"
		echo "VERDICT: FAIL (refused)" >> $SUM
		echo DONE > $D/DONE; FINISHED=1; wait_keep; return 2
	fi
	log "timer deadline in ${dl}s"
	mountpoint -q $R/sys/kernel/debug || mount -t debugfs debugfs $R/sys/kernel/debug
	echo 8 > $R/proc/sys/kernel/printk 2>/dev/null

	# ---- 0: stay-on off (else PowerManager keeps the phone awake while
	# VBUS charges, #334 comment 11835), baseline
	STAYON=$(settings get global stay_on_while_plugged_in); STAYON_SET=1
	BT0=$(bt_state); SCR0=$(screen_state)
	log "start state: BT [$BT0] screen [$SCR0] stay_on [$STAYON]"
	svc power stayon false
	settings put global stay_on_while_plugged_in 0
	cmd bluetooth_manager enable >/dev/null 2>&1
	wait_on 60; ok0=$?
	log "baseline: BT ON after ${WON}s rc=$ok0; gd_timer: $(gd_line); hci: $(btinfo); HAL pid $(hal_pid); QCA setups $(setups)"
	dumpsys bluetooth_manager > $D/bt_manager.baseline.txt 2>&1
	dumpsys suspend_control_internal > $D/suspend_control.baseline.txt 2>&1
	dmesg | tail -40 > $D/dmesg.baseline.txt
	step_result 0-baseline $([ $ok0 = 0 ] && echo 1 || echo 0) "wait=${WON}s"

	# ---- A: HAL kill -9
	logcat -c
	pid0=$(hal_pid); ta=$(now)
	if [ -n "$pid0" ]; then
		kill -9 $pid0
		log "A: killed $HAL pid $pid0"
		sleep 2
		wait_on 60; okA=$?
		pid1=$(hal_pid); tA=$(( $(now) - ta ))
		log "A: BT ON=$([ $okA = 0 ] && echo yes || echo no) after ${tA}s total, HAL pid $pid0 -> $pid1"
	else
		log "A: no HAL pid found"; okA=1; pid1=""; tA=0
	fi
	logcat -d -b all > $D/logcat.A.txt 2>&1
	fdA=$(grep -c FD_SET $D/logcat.A.txt); hiA=$(grep -c 'hci interface' $D/logcat.A.txt)
	sleep 3
	[ -n "$pid1" ] && [ "$pid1" != "$pid0" ] || okA=1
	step_result A-halkill $([ $okA = 0 ] && echo 1 || echo 0) "time_to_on=${tA}s pid $pid0->$pid1 FD_SET=$fdA 'hci interface'=$hiA"

	# ---- B: controller loss: unbind/bind the serdev, then doha_btaddr
	logcat -c
	dev=""
	for e in $DRV/*; do
		n=${e##*/}
		case $n in bind|unbind|uevent|module|'*') ;; *) [ -e "$e" ] && dev=$n ;; esac
	done
	log "B: serdev=[$dev]"
	if [ -n "$dev" ]; then
		s0=$(setups); cbu=$(uptime)
		echo $dev > $DRV/unbind; log "B: unbind rc=$?"
		sleep 3
		echo $dev > $DRV/bind; log "B: bind rc=$?"
		sleep 1
		setprop ctl.start doha_btaddr
		wait_on 60; okB=$?
		# BT may still read ON for a moment after the unbind: require a new QCA setup
		[ $(setups) -gt $s0 ] || { okB=1; log "B: no new QCA setup in dmesg"; }
		log "B: BT ON=$([ $okB = 0 ] && echo yes || echo no) after ${WON}s, setups $s0 -> $(setups)"
		dmesg_after $cbu | grep -E 'QCA|Bluetooth|hci' > $D/dmesg.B.txt
	else
		okB=1; WON=0
	fi
	logcat -d -b all > $D/logcat.B.txt 2>&1
	step_result B-serdev $([ $okB = 0 ] && echo 1 || echo 0) "serdev=$dev wait=${WON}s FD_SET=$(grep -c FD_SET $D/logcat.B.txt)"

	# ---- C: BT setup racing s2idle (adbd stopped, gadget dropped)
	input keyevent KEYCODE_SLEEP
	sleep 3
	log "stop adbd: UDC state $(cat $UDC/state 2>/dev/null) g1/UDC=[$(cat $G 2>/dev/null)]"
	ADBD_OFF=1
	stop adbd
	sleep 3
	echo "" > $G 2>/dev/null
	echo disconnect > $UDC/soft_connect 2>/dev/null
	sleep 2
	i=1
	for d in 0.2 0.2 0.2 0.2 0.2 0.4; do
		[ $(( $(uptime) - T0 )) -gt $MAXRUN ] && { log "round $i skipped: runtime guard"; sum "STEP C$i-s2idle-delay$d: FAIL skipped (runtime guard)"; FAILS=$((FAILS+1)); i=$((i+1)); continue; }
		cmd bluetooth_manager disable >/dev/null 2>&1
		wait_off 30; offok=$?
		log "C$i: disable -> OFF=$([ $offok = 0 ] && echo yes || echo no) after ${WOFF}s"
		sleep 2
		cu=$(uptime); cdate=$(date +'%m-%d %H:%M:%S.000'); su=$(setups)
		cmd bluetooth_manager enable >/dev/null 2>&1
		sleep $d
		fresh=no; sok=0
		if do_suspend; then
			rc=$SRC; sok=$SOK
			# ON must be read after the resume (wait_on starts here) and the
			# enable must have produced a new QCA setup since the cycle began
			wait_on 90; okC=$?
			[ $(setups) -gt $su ] && fresh=yes
		else
			rc=none; okC=1; WON=0
			log "C$i: no suspend, alarm not armed"
		fi
		[ $offok = 0 ] || okC=1
		[ $sok = 1 ] || { okC=1; log "C$i: no real suspend (rc=$rc, success $SS0->$SS1)"; }
		[ $fresh = yes ] || { okC=1; log "C$i: no new QCA setup since the enable"; }
		log "C$i: BT ON=$([ $okC = 0 ] && echo yes || echo no) ${WON}s after resume; hci: $(btinfo)"
		sleep 3
		dmesg_after $cu | grep -E 'QCA|Bluetooth|hci' > $D/dmesg.C$i.txt
		logcat -d -b all -t "$cdate" > $D/logcat.C$i.txt 2>&1
		step_result C$i-s2idle-delay$d $([ $okC = 0 ] && echo 1 || echo 0) "wait_after_resume=${WON}s echo_mem_rc=$rc suspend_success=$sok fresh_setup=$fresh FD_SET=$(grep -c FD_SET $D/logcat.C$i.txt) dmesg_bt_lines=$(wc -l < $D/dmesg.C$i.txt)"
		i=$((i+1))
	done

	# ---- 10: rfkill soft block right before s2idle (WARN only while unproven)
	rf=""
	for e in $R/sys/class/rfkill/rfkill*; do
		[ -e "$e/type" ] && [ "$(cat $e/type)" = bluetooth ] && rf=$e
	done
	if [ $(( $(uptime) - T0 )) -gt $MAXRUN ]; then
		sum "STEP 10-rfkill-s2idle: WARN skipped (runtime guard)"; WARNS=$((WARNS+1))
	elif [ -z "$rf" ]; then
		sum "STEP 10-rfkill-s2idle: WARN no bluetooth rfkill node"; WARNS=$((WARNS+1))
	else
		cmd bluetooth_manager enable >/dev/null 2>&1
		wait_on 60 || log "10: BT not ON before the block"
		cu=$(uptime); cdate=$(date +'%m-%d %H:%M:%S.000')
		gd_held && log "10: gd_timer already held before the block"
		RF=$rf
		echo 1 > $rf/soft
		sleep 0.5
		ok10=1; why=""
		if do_suspend; then
			[ "$SOK" = 1 ] || { ok10=0; why="$why first echo mem rc=$SRC (success $SS0->$SS1);"; }
			# a held gd_timer would keep the phone awake: give it 10 s, like the sketch
			t=0; while gd_held && [ $t -lt 10 ]; do sleep 1; t=$((t+1)); done
			gd_held && { ok10=0; why="$why gd_timer still held 10 s after the wake;"; }
			logcat -d -b all -t "$cdate" > $D/logcat.10.txt 2>&1
			log "10: after wake: $(grep -cE 'HCI socket device disconnected|Timed out waiting for' $D/logcat.10.txt) disconnect/timeout lines in logcat"
			# suspend again at once (within ~10 s of the wake)
			if do_suspend; then
				[ "$SOK" = 1 ] || { ok10=0; why="$why second suspend failed (rc=$SRC);"; }
			else
				ok10=0; why="$why second suspend not armed;"
			fi
		else
			ok10=0; why="$why suspend not armed;"
		fi
		echo 0 > $rf/soft; RF=''
		wait_on 90 || { ok10=0; why="$why BT not back ON ${WON}s after unblock;"; }
		dmesg_after $cu | grep -E 'QCA|Bluetooth|hci' > $D/dmesg.10.txt
		step_warn 10-rfkill-s2idle $ok10 "$why"
	fi

	# ---- end: restore, report, wait for the host, return to the normal image
	if [ $FAILS = 0 ]; then echo "VERDICT: PASS" >> $SUM; else echo "VERDICT: FAIL ($FAILS steps)" >> $SUM; fi
	log "$(tail -1 $SUM) warnings=$WARNS"
	rearm_checked
	restore_usb
	restore_state
	sleep 5
	log "adbd restored: UDC state $(cat $UDC/state 2>/dev/null) g1/UDC=[$(cat $G 2>/dev/null)]"
	logcat -d -b all > $D/logcat.txt 2>&1
	dmesg > $D/dmesg.txt 2>&1
	dumpsys bluetooth_manager > $D/bt_manager.end.txt 2>&1
	dumpsys suspend_control_internal > $D/suspend_control.end.txt 2>&1
	cat $R/sys/kernel/debug/wakeup_sources > $D/wakeup_sources.txt 2>&1
	cat $S/* > $D/suspend_stats.txt 2>/dev/null
	echo DONE > $D/DONE
	sync
	FINISHED=1
	wait_keep
	log "collected=$([ -e $KEEP ] && echo no || echo yes), returning"
	bts_return bt-s2idle
	return 0
}
# wait_keep: the host deletes KEEP once it has pulled the logs; at most 30
# min, and never past the timer deadline (less 60 s).
wait_keep() {
	lim=1800; dl=$(deadline_left) && [ $(( dl - 60 )) -lt $lim ] && lim=$(( dl - 60 ))
	k=0
	while [ -e $KEEP ] && [ $k -lt $lim ]; do sleep 5; k=$((k+5)); done
}
[ -n "${BTS_SOURCE_ONLY:-}" ] || main
PHONE
}

# ---- host half ---------------------------------------------------------------
bts_run() {
	local run=$1 L out clk up tmo left need r t n
	doha_guard || return 2
	# the phone shell is 32-bit (#256): 1..8 digits, no leading zero, before USB or RTC
	local v
	for v in BTS_WAKE BTS_MAXRUN; do
		[[ ${!v} =~ ^[1-9][0-9]{0,7}$ ]] || { echo "refusing: $v='${!v}' must be 1..8 digits without a leading zero (the phone's shell is 32-bit)" >&2; return 2; }
	done
	L=$(doha_logdir "$run") || return 2
	doha_root || { echo "adb root refused: a test build is needed" >&2; return 2; }
	clk=$(doha_sh 'read up _ < /proc/uptime; echo ${up%.*}'); up=${clk%%[!0-9]*}
	tmo=$(doha_sh 'tr " " "\n" < /proc/cmdline | sed -n s/androidboot.doha.timeout=//p')
	case $up in ''|*[!0-9]*) echo "cannot read the phone's uptime ('$clk')" >&2; return 2 ;; esac
	need=$(( BTS_MAXRUN + 300 ))
	case $tmo in
	'') echo "refusing: no androidboot.doha.timeout on the command line (boot a timer image): the test never suspends without the timer" >&2; return 2 ;;
	*[!0-9]*) echo "odd androidboot.doha.timeout '$tmo'" >&2; return 2 ;;
	*) # the timer's own rule (doha_timeout.sh): 60..99999999 s, no leading zero, else 1800
		[[ $tmo =~ ^[1-9][0-9]{0,7}$ ]] && [ "$tmo" -ge 60 ] || tmo=1800
		left=$(( tmo - up ))
		if [ "$left" -lt "$need" ]; then
			echo "refusing: the bring-up timer reboots the phone in about $left s (timeout $tmo, uptime $up); need $need s (BTS_MAXRUN $BTS_MAXRUN + 300)" >&2
			return 2
		fi ;;
	esac
	bts_phone_script > "$L/bt-s2idle.sh"
	timeout -k 2 120 adb -s "$DOHA_S" push "$L/bt-s2idle.sh" /data/local/tmp/bt-s2idle.sh < /dev/null > /dev/null || { echo "push failed" >&2; return 2; }
	doha_sh "rm -rf /data/local/tmp/bt-s2idle; setsid nohup sh /data/local/tmp/bt-s2idle.sh $BTS_WAKE $BTS_MAXRUN >/dev/null 2>&1 &" > /dev/null
	echo "launched $(date -u +%T), waiting for DONE (adb drops during rounds C and 10)"
	n=$(( (BTS_MAXRUN + 600) / (BTS_POLL > 0 ? BTS_POLL : 1) + 1 )); r=''
	for t in $(seq 1 "$n"); do
		sleep "$BTS_POLL"
		r=$(AT=10 doha_sh 'test -e /data/local/tmp/bt-s2idle/DONE && echo FOUND' 2> /dev/null)
		case $r in *FOUND*) break ;; esac
	done
	case $r in *FOUND*) ;; *) echo "no DONE: the phone returns to LineageOS by itself (image timer)" >&2; return 1 ;; esac
	timeout -k 2 300 adb -s "$DOHA_S" pull /data/local/tmp/bt-s2idle/. "$L/" < /dev/null > /dev/null && doha_sh 'rm -f /data/local/tmp/bt-s2idle.keep' > /dev/null || echo "pull failed or timed out: the keep flag stays, the phone waits for up to 30 min" >&2
	[ -s "$L/summary.txt" ] || { echo "no summary.txt pulled" >&2; return 1; }
	out=$L/check.txt
	grep -E '^(STEP|VERDICT|REFUSED)' "$L/summary.txt" | cut -c1-300 | doha_redact | tee "$out"
	echo "collected to $L; the phone now returns to LineageOS"
	grep -q '^VERDICT: PASS' "$L/summary.txt"
}

# ---- selftest ----------------------------------------------------------------
# Part 1 runs the phone script's main() in a subshell with fake commands
# (shell functions) and a fake clock and sysfs tree. Part 2 runs the host half
# against a fake adb. (Phone-script variables are lower-case or short, so the
# selftest's own are upper-case: ST is the temp dir.)
bts_selftest() {
	local ST oldpath=$PATH out=""
	ST=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0
	unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	export DOHA_LOGS=$ST/logs DOHA_ROOT_SLEEP=0 DOHA_POLL=0 BTS_POLL=0

	# ph_run: one run of the phone script on a fake phone. Case knobs (env):
	# TMO (timer seconds, "none"), NORB (alarm never reads back), GDFROM (gd_timer
	# held from that suspend on), GD10 (held after the rfkill suspend), SUSP_RC,
	# NOSERDEV, KILLAT (send TERM when the fake clock passes it), WAKEN, MAXRUNN.
	ph_run() {
		rm -rf "$ST/ph"
		mkdir -p "$ST/ph/sys/class/rtc/rtc0" "$ST/ph/sys/power/suspend_stats" "$ST/ph/sys/kernel/wakeup_reasons" \
			"$ST/ph/sys/bus/serial/drivers/hci_uart_qca/serial0-0" "$ST/ph/sys/class/rfkill/rfkill0" "$ST/ph/sys/class/udc/4e00000.usb" \
			"$ST/ph/config/usb_gadget/g1" "$ST/ph/proc/sys/kernel" "$ST/ph/sys/class/bluetooth/hci0" "$ST/ph/data/local/tmp" "$ST/ph/dev" "$ST/ph/sys/kernel/debug" "$ST/ph/vendor/bin"
		echo 5000 > "$ST/ph/sys/class/rtc/rtc0/since_epoch"; : > "$ST/ph/sys/class/rtc/rtc0/wakealarm"
		echo 0 > "$ST/ph/sys/power/suspend_stats/success"; echo 0 > "$ST/ph/sys/power/suspend_stats/fail"
		echo bluetooth > "$ST/ph/sys/class/rfkill/rfkill0/type"; echo 0 > "$ST/ph/sys/class/rfkill/rfkill0/soft"
		echo configured > "$ST/ph/sys/class/udc/4e00000.usb/state"; echo 4e00000.usb > "$ST/ph/config/usb_gadget/g1/UDC"
		echo "${BTSTART:-ON}" > "$ST/ph/bt"; : > "$ST/ph/events"; echo Awake > "$ST/ph/screen"
		if [ "${TMO:-3600}" = none ]; then echo "x y" > "$ST/ph/proc/cmdline"; else echo "x androidboot.doha.timeout=${TMO:-3600} y" > "$ST/ph/proc/cmdline"; fi
		[ -n "${NOSERDEV:-}" ] && rmdir "$ST/ph/sys/bus/serial/drivers/hci_uart_qca/serial0-0"
		(
		export BTS_SOURCE_ONLY=1 BTS_ROOT=$ST/ph
		# shellcheck disable=SC1090
		. <(bts_phone_script)
		CLK=500 HALPID=100 SETUPS=1 NSUSP=0 KILLAT=${KILLAT:-} KILLSIG=${KILLSIG:-TERM}
		ev() { echo "$*" >> "$ST/ph/events"; }
		soft() { cat "$ST/ph/sys/class/rfkill/rfkill0/soft"; }
		uptime() { echo $CLK; }
		now() { echo $((1000000 + CLK)); }
		sleep() {
			CLK=$(( CLK + ${1%.*} ))
			if [ -n "$KILLAT" ] && [ "$CLK" -ge "$KILLAT" ]; then KILLAT=''; builtin kill -$KILLSIG $BASHPID; fi
			return 0
		}
		sync() { :; }
		mountpoint() { return 0; }
		mount() { :; }
		uname() { echo 4.19-fake; }
		svc() { ev "svc $*"; }
		settings() {
			case $1 in
			get) echo "${STAYVAL-7}" ;;
			*) ev "settings $*"
				# a second signal while the first one's cleanup runs
				if [ -n "${KILL2:-}" ] && [ $FINISHED = 2 ]; then builtin kill -$KILL2 $BASHPID; fi ;;
			esac
		}
		input() {
			ev "input $*"
			case $2 in KEYCODE_SLEEP) echo Asleep > "$ST/ph/screen" ;; KEYCODE_WAKEUP) echo Awake > "$ST/ph/screen" ;; esac
		}
		bts_wake_lock() { ev "wl lock $1"; }
		bts_wake_unlock() { ev "wl unlock $1"; }
		logcat() { case "$*" in -d*) echo "I HCI socket device disconnected" ;; esac; }
		stop() { ev "stop $*"; }
		start() { ev "start $*"; }
		setprop() { ev "setprop $*"; SETUPS=$((SETUPS + 1)); }
		pidof() { echo $HALPID; }
		kill() { if [ "$1" = -9 ]; then HALPID=$((HALPID + 1)); ev "kill -9 $2"; else builtin kill "$@"; fi; }
		cmd() {
			case $2 in
			enable) [ "$(soft)" = 1 ] || { [ "$(cat "$ST/ph/bt")" = ON ] || { echo ON > "$ST/ph/bt"; [ -n "${NOSETUP:-}" ] || SETUPS=$((SETUPS + 1)); }; } ;;
			disable) echo OFF > "$ST/ph/bt" ;;
			esac
		}
		dumpsys() {
			case $1 in
			bluetooth_manager)
				# the stack restarts by itself once rfkill is unblocked
				[ -e "$ST/ph/blocked" ] && [ "$(soft)" = 0 ] && { rm -f "$ST/ph/blocked"; echo ON > "$ST/ph/bt"; }
				echo "  state: $(cat "$ST/ph/bt")" ;;
			power) echo "  mWakefulness=$(cat "$ST/ph/screen")" ;;
			suspend_control_internal)
				[ -n "${NODUMP:-}" ] && { [ "$NODUMP" = fail ] && return 1; return 0; }
				if [ -e "$ST/ph/gdheld" ]; then echo "  bluetooth_gd_timer | Active | 1"; else echo "  bluetooth_gd_timer | Inactive | 0"; fi ;;
			esac
		}
		dmesg() { local i=0; while [ $i -lt $SETUPS ]; do echo "[ $((CLK - 1)).0] hci_qca: QCA setup on UART is completed"; i=$((i+1)); done; }
		# EBUSY=1: like the real RTC, a new alarm over a pending one is refused
		bts_rtc_write() {
			[ -n "${NORB:-}" ] && return 0
			case $1 in
			0) : > "$ST/ph/sys/class/rtc/rtc0/wakealarm"; ev "alarm 0" ;;
			+*) if [ -n "${EBUSY:-}" ] && [ -s "$ST/ph/sys/class/rtc/rtc0/wakealarm" ] && [ "$(cat "$ST/ph/sys/class/rtc/rtc0/wakealarm")" != 0 ]; then
					ev "ebusy $1"; return 1
				fi
				echo $((5000 + ${1#+})) > "$ST/ph/sys/class/rtc/rtc0/wakealarm"; ev "alarm $1 clk=$CLK" ;;
			esac
		}
		bts_rtc_swap() { [ -n "${NORB:-}" ] && return 0; bts_rtc_write 0; bts_rtc_write "$1"; }
		bts_suspend_now() {
			NSUSP=$((NSUSP + 1)); ev "suspend $NSUSP blocked=$(soft)"
			[ -n "${NOSUCC:-}" ] || echo $(( $(cat "$ST/ph/sys/power/suspend_stats/success") + 1 )) > "$ST/ph/sys/power/suspend_stats/success"
			CLK=$((CLK + 20))
			[ "$(soft)" = 1 ] && { touch "$ST/ph/blocked"; echo OFF > "$ST/ph/bt"; [ -n "${GD10:-}" ] && touch "$ST/ph/gdheld"; }
			[ -n "${GDFROM:-}" ] && [ $NSUSP -ge "$GDFROM" ] && touch "$ST/ph/gdheld"
			[ -n "${KILLSUSP:-}" ] && [ "$NSUSP" = "$KILLSUSP" ] && builtin kill -$KILLSIG $BASHPID
			return "${SUSP_RC:-0}"
		}
		bts_return() { ev "return $1"; }
		WAKE=${WAKEN:-20} MAXRUN=${MAXRUNN:-2100}
		main
		) > "$ST/ph/out" 2>&1 < /dev/null
		echo "rc=$?" >> "$ST/ph/out"
		cp "$ST/ph/data/local/tmp/bt-s2idle/summary.txt" "$ST/ph/summary.txt" 2> /dev/null || : > "$ST/ph/summary.txt"
	}
	sm() { grep -E "$1" "$ST/ph/summary.txt" | head -1; }
	has() { grep -qE "$2" "$ST/ph/$1" && echo ok || echo no; }
	cnt() { grep -cE "$1" "$ST/ph/events"; }
	lastalarm() { grep '^alarm' "$ST/ph/events" | tail -1; }
	last_usb() { grep -E '^(start|stop) adbd' "$ST/ph/events" | tail -1; }

	# 1. everything passes
	ph_run
	doha_expect ph_pass_rc "$(has out '^rc=0$')" ok
	doha_expect ph_pass_verdict "$(sm '^VERDICT')" "VERDICT: PASS"
	doha_expect ph_nine_steps "$(grep -cE '^STEP (0-|A-|B-|C[1-6]-).*: PASS' "$ST/ph/summary.txt")" 9
	doha_expect ph_step10_pass "$(has summary.txt '^STEP 10-rfkill-s2idle: PASS')" ok
	doha_expect ph_step10_blocks_before_suspend "$(grep -c 'suspend 7 blocked=1' "$ST/ph/events")" 1
	doha_expect ph_eight_suspends "$(cnt '^suspend')" 8
	doha_expect ph_alarm_clamp_20 "$(grep -c '^alarm +20 ' "$ST/ph/events")" 8
	doha_expect ph_timer_rearmed "$(lastalarm | sed -E 's/clk=[0-9]+//; s/ +$//')" "alarm +$(( 3600 - $(grep '^alarm' "$ST/ph/events" | tail -1 | sed 's/.*clk=//') - 5 ))"
	doha_expect ph_alarm_never_left_0 "$(lastalarm | grep -c '^alarm 0')" 0
	doha_expect ph_adbd_restored "$(last_usb)" "start adbd"
	doha_expect ph_stayon_restored "$(grep -c 'settings put global stay_on_while_plugged_in 7' "$ST/ph/events")" 1
	doha_expect ph_returns_at_end "$(cnt '^return bt-s2idle')" 1
	doha_expect ph_done_marker "$(cat "$ST/ph/data/local/tmp/bt-s2idle/DONE")" DONE

	# 2. bluetooth_gd_timer held from the 5th suspend (C5): C5, C6 FAIL, verdict FAIL
	GDFROM=5 ph_run
	doha_expect ph_gd_c5_fail "$(has summary.txt '^STEP C5-.*: FAIL .*gd_timer=HELD')" ok
	doha_expect ph_gd_c4_pass "$(has summary.txt '^STEP C4-.*: PASS .*gd_timer=free')" ok
	doha_expect ph_gd_verdict "$(sm '^VERDICT')" "VERDICT: FAIL (2 steps)"
	# 3. held only after the rfkill block: step 10 is a WARN, the verdict stays PASS
	GD10=1 ph_run
	doha_expect ph_gd10_warn "$(has summary.txt '^STEP 10-rfkill-s2idle: WARN .*gd_timer=HELD')" ok
	doha_expect ph_gd10_verdict "$(sm '^VERDICT')" "VERDICT: PASS"
	# 3b. the suspend after the block fails: WARN with the reason
	SUSP_RC=1 ph_run
	doha_expect ph_rc_step10_warn "$(has summary.txt '^STEP 10-rfkill-s2idle: WARN .*first echo mem rc=1')" ok
	# 4. alarm does not read back: nothing is suspended, C rounds FAIL
	NORB=1 ph_run
	doha_expect ph_norb_no_suspend "$(cnt '^suspend')" 0
	doha_expect ph_norb_c_fail "$(grep -cE '^STEP C[1-6]-.*: FAIL' "$ST/ph/summary.txt")" 6
	doha_expect ph_norb_step10_warn "$(has summary.txt '^STEP 10-rfkill-s2idle: WARN .*not armed')" ok
	doha_expect ph_norb_verdict "$(has summary.txt '^VERDICT: FAIL')" ok
	# 4b. the re-arm itself fails (RTC refuses every write): wake lock held,
	# retried, then the phone is sent back and the verdict says so (#334)
	doha_expect ph_norb_wakelock_taken "$([ "$(cnt "^wl lock bts")" -ge 2 ] && echo ok)" ok
	doha_expect ph_norb_wakelock_held "$(grep '^wl ' "$ST/ph/events" | tail -1)" "wl lock bts"
	doha_expect ph_norb_return_prop "$(cnt '^setprop debug.doha.return 1')" 1
	doha_expect ph_norb_verdict_rearm "$(has summary.txt '^VERDICT: FAIL \(deadline re-arm failed, phone returned\)')" ok
	doha_expect ph_norb_rc4 "$(has out '^rc=4$')" ok
	[ -e "$ST/ph/data/local/tmp/bt-s2idle/DONE" ] && n=ok || n=no
	doha_expect ph_norb_done_file "$n" ok
	# the same through cleanup: TERM mid-run with a dead RTC
	KILLSIG=TERM KILLAT=520 NORB=1 ph_run
	doha_expect ph_norb_term_return_prop "$(cnt '^setprop debug.doha.return 1')" 1
	doha_expect ph_norb_term_lock_kept "$(grep '^wl ' "$ST/ph/events" | tail -1)" "wl lock bts"
	doha_expect ph_norb_term_rc "$(has out '^rc=143$')" ok
	# 5. timer deadline too close: refused before any suspend or alarm write
	TMO=2000 ph_run
	doha_expect ph_close_refused "$(has summary.txt '^REFUSED: bring-up timer deadline in 1500s, need 2400s')" ok
	doha_expect ph_close_no_suspend "$(cnt '^(suspend|stop adbd|svc)')" 0
	doha_expect ph_close_rc "$(has out '^rc=2$')" ok
	# 6. no timer on the command line: refused, no suspend, no wakealarm write at all
	TMO=none ph_run
	doha_expect ph_notimer_refused "$(has summary.txt '^REFUSED: no bring-up timer')" ok
	doha_expect ph_notimer_rc "$(has out '^rc=2$')" ok
	doha_expect ph_notimer_no_suspend "$(cnt '^(suspend|stop adbd|svc)')" 0
	doha_expect ph_notimer_no_alarm_write "$(cnt '^alarm')" 0
	# 6a. 32-bit phone shell (#256): a timer value outside 60..99999999 is 1800 as in
	# init (so 2000 s of timer is refused as in case 5, 4294967400 would wrap to
	# 104 and be refused the same way, not leave "a lot of room"), a bad argument is
	# refused before anything is touched
	TMO=4294967400 ph_run
	doha_expect ph_bigtimer_as_1800 "$(has summary.txt '^REFUSED: bring-up timer deadline in 1300s')" ok
	doha_expect ph_bigtimer_no_suspend "$(cnt "^(suspend|stop adbd|svc)")" 0
	TMO=0900 ph_run
	doha_expect ph_octaltimer_as_1800 "$(has summary.txt '^REFUSED: bring-up timer deadline in 1300s')" ok
	for bad in "WAKEN=4294967316" "WAKEN=020" "WAKEN=x" "MAXRUNN=4294967296" "MAXRUNN=0100"; do
		( export "$bad" TMO=99999999; ph_run )
		doha_expect "ph_badarg_[$bad]_refused" "$(has summary.txt '^REFUSED: bad argument')" ok
		doha_expect "ph_badarg_[$bad]_rc" "$(has out '^rc=2$')" ok
		doha_expect "ph_badarg_[$bad]_untouched" "$(cnt '^(suspend|stop adbd|svc|alarm|input|settings|wl lock)')" 0
	done
	TMO=99999999 MAXRUNN=99999 ph_run
	doha_expect ph_maxtimer_runs "$(has out '^rc=0$')" ok
	# 6b. deadline re-armed right after each wake, final alarm never 0
	ph_run
	doha_expect ph_rearm_after_each_wake "$(awk '/^suspend/{s=1;next} s&&/^alarm \+/{n++;s=0} END{print n}' "$ST/ph/events")" 8
	doha_expect ph_final_alarm_event_not_0 "$(lastalarm | grep -c '^alarm 0')" 0
	doha_expect ph_final_alarm_nonempty "$([ -s "$ST/ph/sys/class/rtc/rtc0/wakealarm" ] && echo ok || echo empty)" ok
	# 7. TERM while round C is running: deadline re-armed, adbd restored, rc 143
	KILLAT=530 ph_run
	doha_expect ph_term_rc "$(has out '^rc=143$')" ok
	doha_expect ph_term_rearmed "$(lastalarm | grep -cE '^alarm \+[0-9]+ clk=')" 1
	doha_expect ph_term_alarm_nonzero "$([ -s "$ST/ph/sys/class/rtc/rtc0/wakealarm" ] && echo ok || echo empty)" ok
	doha_expect ph_term_alarm_value "$(cat "$ST/ph/sys/class/rtc/rtc0/wakealarm")" "$(( 5000 + 3600 - $(lastalarm | sed 's/.*clk=//') - 5 ))"
	doha_expect ph_term_adbd_restored "$(last_usb)" "start adbd"
	doha_expect ph_term_no_return "$(cnt '^return')" 0
	# 8. no serdev: B fails
	NOSERDEV=1 ph_run
	doha_expect ph_noserdev_b_fail "$(has summary.txt '^STEP B-serdev: FAIL')" ok
	# 9. the alarm follows a close deadline: wake = deadline - 90 s, not 20 s... (WAKEN=500, timer 3600)
	WAKEN=900 MAXRUNN=100 TMO=1500 ph_run
	doha_expect ph_wake_clamped "$(grep '^alarm +' "$ST/ph/events" | head -1 | sed -E 's/ clk=.*//')" "alarm +$(( 1500 - $(grep '^alarm +' "$ST/ph/events" | head -1 | sed 's/.*clk=//') - 90 ))"
	# 10. every C round needs a real suspend: rc=0 AND suspend_stats/success risen
	NOSUCC=1 ph_run
	doha_expect ph_nosucc_c_fail "$(grep -cE '^STEP C[1-6]-.*: FAIL .*suspend_success=0' "$ST/ph/summary.txt")" 6
	doha_expect ph_nosucc_verdict "$(has summary.txt '^VERDICT: FAIL \(6 steps\)')" ok
	SUSP_RC=1 ph_run
	doha_expect ph_rc1_c_fail "$(grep -cE '^STEP C[1-6]-.*: FAIL .*echo_mem_rc=1 suspend_success=0' "$ST/ph/summary.txt")" 6
	ph_run
	doha_expect ph_pass_has_success "$(grep -cE '^STEP C[1-6]-.*: PASS .*echo_mem_rc=0 suspend_success=1 fresh_setup=yes' "$ST/ph/summary.txt")" 6
	# 11. BT reads ON but no new QCA setup after the enable: not proof
	NOSETUP=1 ph_run
	doha_expect ph_nosetup_c_fail "$(grep -cE '^STEP C[1-6]-.*: FAIL .*fresh_setup=no' "$ST/ph/summary.txt")" 6
	# 12. an empty or failing suspend_control dumpsys is not "free"
	NODUMP=empty ph_run
	doha_expect ph_dump_empty_inconclusive "$(grep -cE '^STEP .*FAIL INCONCLUSIVE.*gd_timer=UNKNOWN' "$ST/ph/summary.txt")" 9
	doha_expect ph_dump_empty_verdict "$(has summary.txt '^VERDICT: FAIL')" ok
	NODUMP=fail ph_run
	doha_expect ph_dump_fail_inconclusive "$(grep -cE '^STEP .*FAIL INCONCLUSIVE.*gd_timer=UNKNOWN' "$ST/ph/summary.txt")" 9
	doha_expect ph_dump_fail_step10_warn "$(has summary.txt '^STEP 10-rfkill-s2idle: WARN')" ok
	# 13. alarm: direct overwrite accepted -> 0 is never written; RTC answering
	# EBUSY -> 0 is written only with the new value right behind it
	ph_run
	doha_expect ph_direct_never_writes_0 "$(cnt '^alarm 0')" 0
	EBUSY=1 ph_run
	doha_expect ph_ebusy_verdict "$(sm '^VERDICT')" "VERDICT: PASS"
	doha_expect ph_ebusy_clears_seen "$([ "$(cnt '^alarm 0')" -gt 0 ] && echo ok)" ok
	doha_expect ph_ebusy_0_always_followed "$(awk '/^alarm 0/{z=1;next} z&&!/^alarm \+/{bad++} {z=0} END{print bad+0}' "$ST/ph/events")" 0
	doha_expect ph_ebusy_final_nonzero "$(cat "$ST/ph/sys/class/rtc/rtc0/wakealarm")" "$(( 5000 + 3600 - $(lastalarm | sed 's/.*clk=//') - 5 ))"
	# the alarm is refused when the deadline leaves under 30 s
	WAKEN=900 MAXRUNN=10 TMO=420 ph_run
	doha_expect ph_alarm_under_30_refused "$(cnt '^suspend')" 0
	# 14. signals: INT, HUP, TERM in round C and TERM/INT in step 10 right after
	# the rfkill block: rfkill soft 0, BT and screen as at the start, `bts`
	# lock released, deadline re-armed, adbd back
	sigchk() { # label rc
		doha_expect "ph_${1}_rc" "$(has out "^rc=$2\$")" ok
		doha_expect "ph_${1}_rfkill_0" "$(soft_now)" 0
		doha_expect "ph_${1}_lock_released" "$(grep '^wl ' "$ST/ph/events" | tail -1)" "wl unlock bts"
		doha_expect "ph_${1}_alarm_nonzero" "$([ -s "$ST/ph/sys/class/rtc/rtc0/wakealarm" ] && [ "$(cat "$ST/ph/sys/class/rtc/rtc0/wakealarm")" != 0 ] && echo ok)" ok
		doha_expect "ph_${1}_adbd_back" "$(last_usb)" "start adbd"
		doha_expect "ph_${1}_screen" "$(cat "$ST/ph/screen")" Awake
		doha_expect "ph_${1}_bt_restored" "$(cat "$ST/ph/bt")" ON
	}
	soft_now() { cat "$ST/ph/sys/class/rfkill/rfkill0/soft"; }
	KILLSIG=INT KILLSUSP=3 ph_run;  sigchk int_c 130
	KILLSIG=HUP KILLSUSP=3 ph_run;  sigchk hup_c 129
	KILLSIG=TERM KILLSUSP=7 ph_run; sigchk term_rfkill 143
	doha_expect ph_term_rfkill_was_blocked "$(grep -c 'suspend 7 blocked=1' "$ST/ph/events")" 1
	KILLSIG=INT KILLSUSP=7 ph_run;  sigchk int_rfkill 130
	KILLSIG=HUP KILLSUSP=8 ph_run;  sigchk hup_rfkill2 129
	# a signal while BT is disabled in round C: BT is back on, screen woken
	KILLSIG=TERM KILLAT=520 ph_run; sigchk term_early 143
	# 15. a second signal while the first one's cleanup runs
	KILL2=INT KILLSIG=TERM KILLSUSP=7 ph_run; sigchk second_sig 143
	KILL2=TERM KILLSIG=HUP KILLSUSP=7 ph_run; sigchk second_sig_hup 129
	KILL2=HUP KILLSIG=INT KILLSUSP=3 ph_run;  sigchk second_sig_int 130
	# 16. the start state is restored: BT off at the start, screen asleep
	BTSTART=OFF ph_run
	doha_expect ph_bt_off_restored "$(cat "$ST/ph/bt")" OFF
	doha_expect ph_normal_lock_released "$(grep '^wl ' "$ST/ph/events" | tail -1)" "wl unlock bts"
	doha_expect ph_normal_screen_restored "$(cat "$ST/ph/screen")" Awake
	doha_expect ph_normal_rfkill_0 "$(soft_now)" 0
	STAYVAL=null ph_run
	doha_expect ph_stayon_null_deleted "$(grep -c 'settings delete global stay_on_while_plugged_in' "$ST/ph/events")" 1
	doha_expect ph_stayon_null_not_written "$(grep -c 'settings put global stay_on_while_plugged_in null' "$ST/ph/events")" 0
	# 17. REFUSED paths: lock released, nothing else touched
	TMO=2000 ph_run
	doha_expect ph_refused_lock_released "$(grep '^wl ' "$ST/ph/events" | tail -1)" "wl unlock bts"
	TMO=none ph_run
	doha_expect ph_refused_notimer_lock_released "$(grep '^wl ' "$ST/ph/events" | tail -1)" "wl unlock bts"
	doha_expect ph_refused_no_bt_touch "$(cnt '^(input|settings|svc)')" 0
	# the phone script is plain sh
	doha_expect ph_script_sh_syntax "$(bts_phone_script | sh -n 2>&1 | wc -l)" 0
	doha_expect ph_script_bash_syntax "$(bts_phone_script | bash -n 2>&1 | wc -l)" 0
	doha_expect ph_script_no_dev_rtc "$(bts_phone_script | grep -c '/dev/rtc')" 0

	# ---- part 2: host half against a fake adb
	mkdir -p "$ST/h/bin"
	echo TESTUNIT01 > "$ST/h/serial"
	cat > "$ST/h/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in
devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;;
root|wait-for-device) exit 0 ;;
push) exit 0 ;;
pull) cp -r "$d/pulled/." "${3%/}/"; exit 0 ;;
shell) shift ;;
*) exit 0 ;;
esac
case "$*" in
true) exit 0 ;;
"id -u") cat "$d/uid" 2> /dev/null || echo 0 ;;
*"read up"*) cat "$d/up" 2> /dev/null || echo 100 ;;
*"/proc/cmdline"*) cat "$d/tmo" 2> /dev/null ;;
*"/DONE"*) [ -e "$d/nodone" ] || echo FOUND ;;
esac
exit 0
FAKE
	chmod +x "$ST/h/bin/adb"
	PATH=$ST/h/bin:$PATH
	hrun() { # name; summary text on stdin
		rm -rf "$ST/h/pulled" "$ST/h/log"; mkdir -p "$ST/h/pulled"; cat > "$ST/h/pulled/summary.txt"
		out=$( ( bts_run "$1" ) 2>&1; echo "rc=$?" )
	}
	hhas() { echo "$out" | grep -qE "$1" && echo ok || echo no; }
	rm -f "$ST/h/uid" "$ST/h/nodone"; echo 3600 > "$ST/h/tmo"
	hrun h1 <<< "$(printf 'STEP 0-baseline: PASS x\nSTEP 10-rfkill-s2idle: WARN y\nVERDICT: PASS\n')"
	doha_expect host_pass_rc "$(hhas 'rc=0$')" ok
	doha_expect host_steps_printed "$(hhas 'STEP 10-rfkill-s2idle: WARN y')" ok
	doha_expect host_launches_with_args "$(grep -c 'setsid nohup sh /data/local/tmp/bt-s2idle.sh 20 2100' "$ST/h/log")" 1
	doha_expect host_pushes_script "$(grep -c ' push .*bt-s2idle.sh /data/local/tmp/bt-s2idle.sh' "$ST/h/log")" 1
	doha_expect host_keep_removed "$(grep -c 'rm -f /data/local/tmp/bt-s2idle.keep' "$ST/h/log")" 1
	doha_expect host_check_txt "$([ -s "$DOHA_LOGS/h1/check.txt" ] && echo ok)" ok
	hrun h2 <<< "$(printf 'STEP C3-x: FAIL gd\nVERDICT: FAIL (1 steps)\n')"
	doha_expect host_fail_rc "$(hhas 'rc=1$')" ok
	echo 2000 > "$ST/h/tmo"; echo 100 > "$ST/h/up"
	hrun h3 <<< "$(printf 'VERDICT: PASS\n')"
	doha_expect host_close_refused "$(hhas 'refusing: the bring-up timer reboots the phone in about 1900 s')" ok
	doha_expect host_close_rc "$(hhas 'rc=2$')" ok
	doha_expect host_close_no_push "$(grep -cE ' (push|shell .*setsid)' "$ST/h/log")" 0
	: > "$ST/h/tmo"; echo 100 > "$ST/h/up"
	hrun h3b <<< "$(printf 'VERDICT: PASS\n')"
	doha_expect host_notimer_refused "$(hhas 'refusing: no androidboot.doha.timeout')" ok
	doha_expect host_notimer_rc "$(hhas 'rc=2$')" ok
	doha_expect host_notimer_no_push "$(grep -cE ' (push|shell .*setsid)' "$ST/h/log")" 0
	echo 3600 > "$ST/h/tmo"; echo 1 > "$ST/h/uid"
	hrun h4 <<< "$(printf 'VERDICT: PASS\n')"
	doha_expect host_noroot_rc "$(hhas 'rc=2$')" ok
	doha_expect host_noroot_no_push "$(grep -cE ' (push|shell .*setsid)' "$ST/h/log")" 0
	rm -f "$ST/h/uid"; touch "$ST/h/nodone"
	( export BTS_MAXRUN=10 BTS_POLL=0; hrun h5 <<< "$(printf 'VERDICT: PASS\n')"; echo "$out" > "$ST/h/h5.out" )
	doha_expect host_nodone_rc "$(grep -cE 'rc=1$' "$ST/h/h5.out")" 1
	rm -f "$ST/h/nodone"
	doha_expect host_push_timeout_k "$(declare -f bts_run | grep -c "timeout -k 2 120 adb -s")" 1
	doha_expect host_pull_timeout_k "$(declare -f bts_run | grep -c "timeout -k 2 300 adb -s")" 1
	doha_expect host_no_bare_adb_calls "$(declare -f bts_run | grep -E '^[^#]*(doha_adb|[^-]adb -s|adb push|adb pull)' | grep -vc 'timeout -k 2')" 0
	# adb lost during the pull: the host says so and fails
	cp "$ST/h/bin/adb" "$ST/h/bin/adb.good"
	# 32-bit phone shell (#256): bad BTS_WAKE / BTS_MAXRUN refused before anything is pushed
	for bad in "BTS_WAKE=4294967316" "BTS_WAKE=020" "BTS_MAXRUN=3000000000" "BTS_MAXRUN=x"; do
		: > "$ST/h/log"
		out=$( ( export "$bad"; bts_run h32 ) 2>&1; echo "rc=$?" )
		doha_expect "host_badarg_[$bad]_rc" "$(hhas 'rc=2$')" ok
		doha_expect "host_badarg_[$bad]_msg" "$(hhas 'refusing: BTS_.*32-bit')" ok
		doha_expect "host_badarg_[$bad]_nothing_pushed" "$(grep -c ' push \|setsid' "$ST/h/log")" 0
	done
	sed -i 's/^pull) .*/pull) exit 1 ;;/' "$ST/h/bin/adb"
	hrun h6 <<< "$(printf 'VERDICT: PASS\n')"
	doha_expect host_pull_fail_rc "$(hhas 'rc=1$')" ok
	doha_expect host_pull_fail_msg "$(hhas 'pull failed or timed out')" ok
	doha_expect host_pull_fail_keep_kept "$(grep -c 'rm -f /data/local/tmp/bt-s2idle.keep' "$ST/h/log")" 0
	mv "$ST/h/bin/adb.good" "$ST/h/bin/adb"
	PATH=$oldpath
	doha_refusal_case bt-s2idle-check.sh "$0" run selftestrun
	rm -rf "$ST"; doha_summary "bt-s2idle-check.sh selftest"
}

doha_int_default "$@"
case ${1:-} in
selftest) bts_selftest; exit $? ;;
run) [ -n "${2:-}" ] || { echo "usage: $0 run <runname>" >&2; exit 2; }
	bts_run "$2"; exit $? ;;
*) echo "usage: $0 run <runname> | selftest" >&2; exit 2 ;;
esac
