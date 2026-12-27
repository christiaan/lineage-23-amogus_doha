#!/system/bin/sh
# Bring-up safety net timer (doha_android#212, M1 #170). Usage:
# doha_timeout.sh <seconds>. Reboots (reason doha-timeout) once <seconds>
# of CLOCK_BOOTTIME have passed.
#
# A plain "sleep" uses CLOCK_MONOTONIC, which stops in s2idle, so a phone
# that suspended with nothing to wake it never reached the reboot (#195).
# Here /proc/uptime (CLOCK_BOOTTIME) gives the deadline, the PMIC RTC
# alarm (wakealarm, relative "+N" so the RTC's offset-based time from
# #201 doesn't matter) wakes the phone at the deadline, and the script
# waits for that alarm by reading /dev/rtc0: the read returns from the
# alarm interrupt, so the script runs as soon as tasks thaw after the
# wake and takes a kernel wakelock before Android can suspend again. A
# polling "sleep" would still have most of its (monotonic) time left and
# miss that window.
#
# Before rebooting it runs doha_return.sh, which wipes userdata (#215). If
# the phone is still up 180 s later, it resets it with sysrq (#231).
#
# The wakealarm is shared with test tools (doha_cycles.sh, #232): arm()
# keeps a pending alarm that is still in the future and not later than the
# deadline (a cycle wake; the timer re-arms after it fires). An empty alarm
# gets "+left" alone, without the "echo 0" first, so a tool that arms in
# between wins (the kernel answers EBUSY to the second write) instead of
# being overwritten by the later deadline. Only an alarm later than the
# deadline, already past or unreadable is replaced by "0" + "+left". The
# alarm time in sysfs is in rtc0's own seconds, so "now" is rtc0's
# since_epoch, not date. The wait for the interrupt is bounded ($WAIT s,
# toybox timeout): if a tool died between its "echo 0" and its new value,
# nothing would ever fire, so an awake phone re-checks and re-arms at least
# that often (the deadline itself is still /proc/uptime).
#
# Stopped by debug.doha.timeout_stop=1: init disarms the alarm and stops
# the service (init.doha.rc).
# A timeout that is not a whole number of at least 60 s is replaced by the
# default (1800 s) and a line goes to kmsg. Never "not armed": without the
# timer a hung phone needs a human, which this script exists to avoid.
# The DOHA_TIMEOUT_* overrides exist for the host selftest
# (tests/doha-timeout-selftest.sh); unset, the paths are the device ones.
RTC=${DOHA_TIMEOUT_RTC:-/sys/class/rtc/rtc0/wakealarm}
DEV=${DOHA_TIMEOUT_DEV:-/dev/rtc0}
UPTIME=${DOHA_TIMEOUT_UPTIME:-/proc/uptime}
WAKE=${DOHA_TIMEOUT_WAKE:-/sys/power}
RETURN=${DOHA_TIMEOUT_RETURN:-/vendor/bin/doha_return.sh}
KMSG=${DOHA_TIMEOUT_KMSG:-/dev/kmsg}
SYSRQ=${DOHA_TIMEOUT_SYSRQ:-/proc/sysrq-trigger}
SINCE=${DOHA_TIMEOUT_SINCE:-/sys/class/rtc/rtc0/since_epoch}
WAIT=${DOHA_TIMEOUT_WAIT:-60}
# selftest only: a command that models the sysfs node (EBUSY, history)
RTCW=$DOHA_TIMEOUT_RTCW
MIN=${DOHA_TIMEOUT_MIN:-60}
DEFAULT_T=${DOHA_TIMEOUT_DEFAULT:-1800}
T=$1
# A non-numeric or negative T is read as 0 by mksh and bash (dash aborts), which
# would fire at once and wipe /data. Use the default for it, and for anything
# under $MIN s (the smallest real use is minutes). Not arming is worse: with no
# timer, a hung phone needs a human to power-cycle it. Also bad: 9 or more
# digits (shell arithmetic overflows on a huge T: -lt errors, now+T wraps, and
# 99999999 s is over 3 years anyway) and a leading 0 ($((..)) reads 0060 as
# octal, 08 errors; the cmdline never needs leading zeros). The -lt test only
# runs on a T that passed the pattern.
# The overrides are selftest-only, but they get the same bound: 1-8 digits (a
# lone 0 is fine for MIN), else the built-in value and a kmsg line. Phone
# arithmetic is 32-bit (#256), so nothing 9 digits or longer reaches -lt.
case "$MIN" in ''|*[!0-9]*|0?*|?????????*)
    echo "doha_timeout: bad minimum '$MIN', using 60" >> $KMSG 2> /dev/null; MIN=60;; esac
case "$DEFAULT_T" in ''|*[!0-9]*|0*|?????????*)
    echo "doha_timeout: bad default '$DEFAULT_T', using 1800" >> $KMSG 2> /dev/null; DEFAULT_T=1800;; esac
case "$WAIT" in ''|*[!0-9]*|0*|?????????*) WAIT=60;; esac
bad=
case "$T" in
''|*[!0-9]*|0*|?????????*) bad=1;;
*) [ "$T" -lt "$MIN" ] && bad=1;;
esac
if [ -n "$bad" ]; then
    echo "doha_timeout: bad timeout '$T', using the default $DEFAULT_T s" >> $KMSG 2> /dev/null
    T=$DEFAULT_T
fi

now() { read up _ < $UPTIME; echo "${up%.*}"; }
hold() { echo doha_timeout > $WAKE/wake_lock 2> /dev/null; }
release() { echo doha_timeout > $WAKE/wake_unlock 2> /dev/null; }
wa() {
    if [ -n "$RTCW" ]; then $RTCW "$1"; else echo "$1" > $RTC; fi 2> /dev/null
}
# arm LEFT: make sure an alarm at most LEFT s away is pending (see above).
# Succeeds when the wakealarm reads back non-empty.
# big VALUE: true if VALUE is above 2047483647 (digits only; 11+ digits is
# big). That is MAXINT minus the largest wait (99999999 s), so n + a below
# cannot wrap; rtc0 seconds reach it in 2034 and the alarm is then simply
# replaced as for any alarm we cannot judge. String compare, no arithmetic.
big() {
    case "$1" in
    ??????????) [ "$1" \> 2047483647 ];;
    ???????????*) return 0;;
    *) return 1;;
    esac
}
arm() {
    a=$1; [ $a -lt 2 ] && a=2
    p=$(cat $RTC 2> /dev/null); n=$(cat $SINCE 2> /dev/null)
    case "$p" in
    '') wa "+$a";;
    *[!0-9]*) wa 0; wa "+$a";;
    *)  case "$n" in
        ''|*[!0-9]*) wa 0; wa "+$a";;
        *) if big "$p" || big "$n"; then wa 0; wa "+$a"
           else [ $p -ge $n ] && [ $p -le $(( n + a )) ] || { wa 0; wa "+$a"; }; fi;;
        esac;;
    esac
    [ -n "$(cat $RTC 2> /dev/null)" ]
}

end=$(( $(now) + T ))
while :; do
    left=$(( end - $(now) ))
    if [ $left -le 0 ]; then
        hold
        echo 0 > $RTC 2> /dev/null
        # Wipe userdata first so LineageOS boots (#215), then reboot.
        {
            sh $RETURN doha-timeout ||
                setprop sys.powerctl reboot,doha-timeout-noreturn
        } &
        # Both need a working init. If it is stuck, or refuses the reboot
        # (#231: the first enforcing boots), the hardware watchdog doesn't
        # help, since watchdogd goes on feeding it. So reset the phone
        # through the kernel. A normal shutdown kills this script first.
        sleep 180
        echo "doha_timeout: no reboot 180 s after the deadline, resetting" >> $KMSG
        echo b > $SYSRQ
        exit 1
    fi
    release
    # Wait for the alarm interrupt, at most $WAIT s; fall back to polling if
    # the RTC alarm or /dev/rtc0 is unusable (then only an awake phone
    # reboots in time).
    if arm $left && [ -c $DEV ] &&
            timeout $WAIT dd if=$DEV of=/dev/null bs=8 count=1 2> /dev/null; then
        hold
    else
        sleep 5
    fi
done
