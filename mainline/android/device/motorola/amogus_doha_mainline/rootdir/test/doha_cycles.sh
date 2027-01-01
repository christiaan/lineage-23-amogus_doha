#!/system/bin/sh
# RTC-wake s2idle cycles for test images (doha_android#87/#232, backlog 516).
# Replaces the one-off cycles.sh of p1223g-1 (docs/mainline/SLEEP.md,
# "Fix for the cycle procedure"). Started by the doha_cycles init service
# (doha-test.rc) on debug.doha.cycles=N,WAKE, never from an adb shell:
#   doha_cycles.sh N,WAKE [LIMIT]   or   doha_cycles.sh N WAKE [LIMIT]
# N cycles of WAKE seconds each; LIMIT = stop at that uptime (optional).
# POSIX sh only (mksh-safe): no local, no arrays.
#
# Alarm rules (the timer doha_timeout.sh is the bring-up safety net):
#  - every arm is one "echo 0; echo +M" pair with M = min(WAKE, deadline -
#    now), never below 1, deadline = ro.boot.doha.timeout - 5 s margin in
#    /proc/uptime (BOOTTIME) terms. The alarm is never left at 0.
#  - every arm is read back (wakealarm = rtc0 since_epoch + M, sysfs shows
#    rtc0 seconds) and retried once: doha_timeout.sh may write its "+left"
#    between our "echo 0" and "+M" (then ours gets EBUSY). If it still does
#    not hold, stop cycling, re-arm the deadline and exit 4. The wakelock is
#    only released after a verified arm; if even the deadline arm can't be
#    verified, doha_cycles stays held, so the phone stays awake and the
#    timer's bounded wait re-arms it (a kernel wakelock outlives SIGKILL too).
#  - EXIT/TERM/INT re-arm "deadline - now" (SIGKILL can't be trapped).
#  - without ro.boot.doha.timeout there is no timer to hand back to: refuse.
# USB stays on by default. Two opt-in modes, both refused unless
# debug.doha.owner_present=1 (first s2idle of a kernel or power patch: owner
# at hand, SLEEP.md fix 4); set by DOHA_CYCLES_USB in the environment, else by
# the property debug.doha.cycles_usb (the init service has no environment):
#  - off: sys.usb.config none for the run, adb at the end. Android reverts
#    it within ~10 s while a cable is in, so with a cable nothing suspends.
#  - udc (backlog 1009, #254/#232): for a run with the cable in. adb_enabled
#    0 once, then `disconnect` written to the UDC's soft_connect before every
#    cycle's arm (so a reconnect by Android is undone each cycle), and a
#    `dmesg -w` into DOHA_CYCLES_DMESG (no adb to read it live). Restored on
#    every exit path after the deadline re-arm: soft_connect `connect`,
#    adb_enabled 1, the dmesg stopped; the wakelock is released after that.
#    The camera loop of p1229-1 (200 cycles) needed it; phone steps in
#    SLEEP.md. Stops at N, LIMIT, the
# deadline or debug.doha.timeout_stop=1. First cycle and the end go to kmsg
# (pstore shows it ran), everything to /data/local/tmp/cyc.log.
# DOHA_CYCLES_* overrides exist for the host selftest
# (tests/doha-cycles-selftest.sh); unset, the paths are the device ones.
RTC=${DOHA_CYCLES_RTC:-/sys/class/rtc/rtc0/wakealarm}
UPTIME=${DOHA_CYCLES_UPTIME:-/proc/uptime}
STATS=${DOHA_CYCLES_STATS:-/sys/power/suspend_stats}
WAKE_DIR=${DOHA_CYCLES_WAKE:-/sys/power}
KMSG=${DOHA_CYCLES_KMSG:-/dev/kmsg}
LOG=${DOHA_CYCLES_LOG:-/data/local/tmp/cyc.log}
MARGIN=${DOHA_CYCLES_MARGIN:-5}
NOSUSPEND=${DOHA_CYCLES_NOSUSPEND:-30}
GRACE=${DOHA_CYCLES_GRACE:-6}
SINCE=${DOHA_CYCLES_SINCE:-/sys/class/rtc/rtc0/since_epoch}
# selftest only: a command that models the sysfs node (EBUSY, history)
RTCW=$DOHA_CYCLES_RTCW
UDC=${DOHA_CYCLES_UDC:-/sys/class/udc/4e00000.usb}
DMESGF=${DOHA_CYCLES_DMESG:-/data/local/tmp/cyc-dmesg.txt}
USBMODE=${DOHA_CYCLES_USB:-$(getprop debug.doha.cycles_usb)}
[ -n "$USBMODE" ] || USBMODE=on

now() { read up _ < $UPTIME; echo "${up%.*}"; }
log() { echo "$*" >> $LOG 2> /dev/null; }
# cycle lines also go to kmsg (pstore), so they outlive a lost /data (backlog
# 539, SLEEP.md "Recovery after a lost phone")
clog() { log "$*"; echo "doha_cycles: $*" >> $KMSG 2> /dev/null; }
klog() { echo "doha_cycles: $*" >> $KMSG 2> /dev/null; log "$*"; }
hold() { echo doha_cycles > $WAKE_DIR/wake_lock 2> /dev/null; }
release() { echo doha_cycles > $WAKE_DIR/wake_unlock 2> /dev/null; }
wa() {
    if [ -n "$RTCW" ]; then $RTCW "$1"; else echo "$1" > $RTC; fi 2> /dev/null
}
# held M: the wakealarm reads back as rtc0 now + M (2 s slack for the reads)
held() {
    p=$(cat $RTC 2> /dev/null); n=$(cat $SINCE 2> /dev/null)
    case "$p,$n" in ,*|*,|*[!0-9,]*) return 1;; esac
    # 32-bit shell (#256): above 2047483647 (MAXINT less the longest M of
    # 99999999 s; rtc0 seconds get there in 2034) n + M would wrap: not held
    case "$p" in ???????????*) return 1;; ??????????) [ "$p" \> 2047483647 ] && return 1;; esac
    case "$n" in ???????????*) return 1;; ??????????) [ "$n" \> 2047483647 ] && return 1;; esac
    [ $p -ge $(( n + $1 - 2 )) ] && [ $p -le $(( n + $1 )) ]
}
# arm WAKE: one pair of writes, +min(WAKE, deadline - now), at least 1, read
# back; one retry. Fails when the alarm does not hold.
arm() {
    m=$1
    l=$(( DEADLINE - $(now) ))
    [ $l -lt $m ] && m=$l
    [ $m -lt 1 ] && m=1
    armed=$m
    wa 0; wa "+$m"
    held $m && return 0
    log "alarm +$m did not hold (read '$(cat $RTC 2> /dev/null)' at $(cat $SINCE 2> /dev/null)), retrying"
    wa 0; wa "+$m"
    held $m
}
# udc mode: soft_connect written by us (usb_dis), put back by usb_restore
usb_dis() { echo disconnect > $UDC/soft_connect 2> /dev/null || log "soft_connect disconnect failed"; }
usb_restore() {
    [ -n "$udc_used" ] || return 0
    udc_used=
    [ -n "$dpid" ] && kill $dpid 2> /dev/null
    echo connect > $UDC/soft_connect 2> /dev/null || log "soft_connect connect failed"
    timeout 10 settings put global adb_enabled 1 > /dev/null 2>&1 || log "settings put adb_enabled 1 failed or timed out"
}
cleaned=
cleanup() {
    [ -n "$cleaned" ] && return
    cleaned=1
    [ -n "$usb_off" ] && setprop sys.usb.config adb
    if arm 999999999; then   # = deadline - now: the timer's wake
        usb_restore
        release
        klog "end cycles=$ncyc rearmed=+$armed up=$(now) success=$(cat $STATS/success 2> /dev/null)"
    else
        usb_restore
        klog "end cycles=$ncyc deadline re-arm +$armed not verified, keeping wakelock doha_cycles (timer re-arms within its wait) up=$(now)"
    fi
}

case "$1" in
*,*) N=${1%%,*}; WAKE=${1#*,}; LIMIT=$2;;
*) N=$1; WAKE=$2; LIMIT=$3;;
esac
# 32-bit shell arithmetic (#256, ANDROID-USERSPACE.md): every number that
# reaches -ge or $(( )) is 1-8 digits (nat) first; 9 digits or more is refused
# (exit 2, nothing armed), not wrapped. WAKE and T also have no leading 0
# ($((..)) would read 0060 as octal). 99999999 s is also doha_timeout's cap.
nat() { case "$1" in ''|*[!0-9]*|?????????*) return 1;; esac; }
nolz() { case "$1" in 0?*) return 1;; esac; }
nat "$N" && nat "$WAKE" && nolz "$WAKE" || { klog "bad args '$*' (digits only, at most 8), not running"; exit 2; }
[ "$N" -ge 1 ] && [ "$WAKE" -ge 1 ] || { klog "bad args '$*', not running"; exit 2; }
nat "$MARGIN" && nat "$NOSUSPEND" || { klog "bad margin '$MARGIN' or no-suspend '$NOSUSPEND' (digits only, at most 8), not running"; exit 2; }
if ! nat "$LIMIT"; then [ -n "$LIMIT" ] && klog "bad limit '$LIMIT' (digits only, at most 8), ignored"; LIMIT=; fi

T=${DOHA_CYCLES_TIMEOUT:-$(getprop ro.boot.doha.timeout)}
nat "$T" && nolz "$T" || { klog "no usable ro.boot.doha.timeout '$T' (digits only, at most 8): no timer to hand back to, not running"; exit 2; }
DEADLINE=$(( T - MARGIN ))
case "$USBMODE" in
on|off|udc) ;;
*) klog "bad USB mode '$USBMODE' (on, off or udc), not running"; exit 2;;
esac
if [ "$USBMODE" != on ] && [ "$(getprop debug.doha.owner_present)" != 1 ]; then
    klog "USB $USBMODE refused: debug.doha.owner_present is not 1 (owner must be present)"
    exit 3
fi

ncyc=0 armed=0 usb_off= udc_used= dpid= rc=0
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
hold
if [ "$USBMODE" = off ]; then usb_off=1; setprop sys.usb.config none; fi
if [ "$USBMODE" = udc ]; then
    udc_used=1
    dmesg -w > $DMESGF 2>&1 &
    dpid=$!
    timeout 10 settings put global adb_enabled 0 > /dev/null 2>&1 || log "settings put adb_enabled 0 failed or timed out"
    usb_dis
    # the kernel stays awake for 5 s after the disconnect (patch 0290, #1043);
    # an alarm armed now could fire before the first suspend
    sleep $GRACE
fi
log "start up=$(now) deadline=$DEADLINE N=$N wake=$WAKE success=$(cat $STATS/success 2> /dev/null) fail=$(cat $STATS/fail 2> /dev/null)"
i=1
while [ $i -le $N ]; do
    [ "$(getprop debug.doha.timeout_stop)" = 1 ] && { log "timeout_stop"; break; }
    t0=$(now)
    if [ $(( DEADLINE - t0 )) -le 0 ]; then log "deadline reached"; break; fi
    if [ -n "$LIMIT" ] && [ "$t0" -gt "$LIMIT" ]; then log "limit $LIMIT reached"; break; fi
    s0=$(cat $STATS/success 2> /dev/null)
    [ -n "$udc_used" ] && usb_dis
    if ! arm $WAKE; then
        klog "cycle $i: alarm +$armed did not hold after a retry, stopping"
        rc=4; break
    fi
    [ $i = 1 ] && klog "first cycle: wake +$armed, up=$t0, deadline=$DEADLINE"
    release
    echo doha_bringup > $WAKE_DIR/wake_unlock 2> /dev/null
    s=$s0
    while [ "$s" = "$s0" ]; do
        sleep 1
        s=$(cat $STATS/success 2> /dev/null)
        [ $(( $(now) - t0 )) -gt $NOSUSPEND ] && break
    done
    hold
    if [ "$s" = "$s0" ]; then clog "cycle $i no suspend in ${NOSUSPEND}s"; else clog "cycle $i ok +$armed up=$(now) success=$s"; fi
    ncyc=$i
    i=$(( i + 1 ))
    sleep 1
done
exit $rc
