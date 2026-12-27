#!/vendor/bin/sh
# Wall clock across reboots (doha_android#201). The PM6125 RTC is
# read-only for Linux (rtc-pm8xxx without an nvmem offset cell, and the
# owner ruled out PMIC/SDAM writes), so after every boot the clock reads
# 1970 + the RTC's count since PMIC power-on. Here the difference is kept
# in a file instead: offset = wall clock - RTC seconds.
#
# Usage: doha_rtc.sh restore | save | loop
#   restore  post-fs-data: set the clock to RTC + offset
#   save     write the offset now (also on shutdown)
#   loop     save whenever Android has changed the time (NITZ, NTP, user)
#
# File: <offset> <rtc at save> <wall at save>. The wall time is a lower
# bound: if the RTC count went backwards the PMIC lost power since the
# save, the offset is useless, and the clock is set to the saved wall time
# (about when the phone was last on). Nothing earlier than the build date
# (ro.vendor.build.date.utc: a vendor property, so a vendor domain may
# always read it, #231) is ever saved or restored. A missing, empty,
# garbled or out-of-range file counts as "no saved offset".
#
# Races: writes go to a unique temp file, are synced, then mv'd over the
# file (atomic), so a reader never sees a half-written file and two
# writers at worst replace each other with equally valid content. init.rc
# also stops the loop service before the shutdown save.
# DOHA_RTC_FILE / DOHA_RTC_SYSFS / DOHA_RTC_MIN override paths for tests.
F=${DOHA_RTC_FILE:-/data/vendor/doha/rtc_offset}
DIR=${F%/*}
RTC=${DOHA_RTC_SYSFS:-/sys/class/rtc/rtc0/since_epoch}
MIN=${DOHA_RTC_MIN:-$(getprop ro.vendor.build.date.utc)}
[ -n "$MIN" ] || MIN=0

rtc() { read r < "$RTC" 2> /dev/null && echo "$r"; }
# log never fails: the script's exit status must not depend on /dev/kmsg.
log() { { echo "doha_rtc: $*" > /dev/kmsg; } 2> /dev/null; return 0; }

# 32-BIT ARITHMETIC: Android's /system/bin/sh is mksh, whose $(( )) is 32-bit
# signed and wraps silently (echo $((3155760000)) prints -1139207296; seen on
# the phone, #256). So every number that reaches $(( )) or [ -lt ] is first
# checked by isnum (at most 10 digits, and a 10-digit value is compared as a
# STRING against 2147483647), and every sum or difference below is shown not
# to leave -2147483648..2147483647 for such inputs. No literal in this file
# may exceed 2147483647 (the selftest greps for that). Consequence: the
# helper is 2038-limited. From 2038-01-19 03:14:08 UTC the wall time no
# longer passes isnum, so save and restore REFUSE (return 1, nothing written,
# clock left alone); they never wrap into a bogus 1901 date.
MAXI=2147483647
Y60=1893456000     # 60 years in seconds: the bound for the saved offset
HOUR=3600

# isnum VALUE [-]: decimal digits only, no leading zeros (the shell would
# read them as octal), at most 2147483647 so 32-bit $(( )) cannot wrap (a
# leading '-' only with "-" as 2nd argument, and is not counted; the
# digits are checked before any arithmetic sees the value).
isnum() {
    case "$1" in
    -) return 1 ;;
    -*) [ "$2" = - ] || return 1; v=${1#-} ;;
    *) v=$1 ;;
    esac
    case "$v" in
    ''|*[!0-9]*|0?*) return 1 ;;
    esac
    [ ${#v} -le 10 ] || return 1
    # same length: string order is numeric order. No arithmetic here.
    [ ${#v} -lt 10 ] || [ ! "$v" \> "$MAXI" ]
}
isnum "$MIN" || MIN=0

# load: read and validate the file into so/sr/sw; 1 if absent or invalid.
# Out of range (offset beyond +-60 years, sw below MIN; all three at most
# 2147483647 via isnum) counts as no saved value. No arithmetic here.
load() {
    [ -r "$F" ] || return 1
    so=; sr=; sw=
    read so sr sw < "$F" 2> /dev/null
    if isnum "$so" - && isnum "$sr" && isnum "$sw" &&
        [ "$so" -ge -$Y60 ] && [ "$so" -le $Y60 ] && [ "$sw" -ge "$MIN" ]; then
        return 0
    fi
    log "bad offset file, ignored"
    return 1
}

# save [loop]: write the offset file if it changed by more than 2 s. An
# unchanged file is still refreshed (its "last on" time) always at the
# shutdown save, and from the loop at most once per hour (flash wear).
save() {
    r=$(rtc); [ -n "$r" ] || return 1
    isnum "$r" || return 1
    w=$(date +%s)
    isnum "$w" || return 1
    [ "$w" -ge "$MIN" ] || return 1
    o=$((w - r))    # w, r in 0..MAXI: no wrap
    [ "$o" -ge -$Y60 ] && [ "$o" -le $Y60 ] || return 1    # load would refuse it
    if load; then
        # |o - so| <= 2 as a range test: so is within +-Y60, so so+-2 is safe
        if [ "$o" -ge $((so - 2)) ] && [ "$o" -le $((so + 2)) ]; then
            if [ "$1" = loop ]; then
                age=$((w - sw))
                [ "$age" -ge 0 ] && [ "$age" -lt $HOUR ] && return 0
            fi
        fi
    fi
    mkdir -p "$DIR" || return 1
    t="$F.tmp.$$"
    rm -f "$F".tmp.* 2> /dev/null
    if echo "$o $r $w" > "$t" && sync && mv -f "$t" "$F"; then return 0; fi
    rm -f "$t"
    return 1
}

case "$1" in
restore)
    mkdir -p "$DIR"
    load || { log "no saved offset"; exit 0; }
    r=$(rtc); [ -n "$r" ] || exit 1
    isnum "$r" || exit 1
    if [ "$r" -ge "$sr" ]; then
        # r + so wraps if > MAXI (so >= 0 only; with so < 0 the sum is in range)
        if [ "$so" -ge 0 ] && [ "$r" -gt $((MAXI - so)) ]; then
            log "saved time past 2038, refused"; exit 1
        fi
        t=$((r + so))
    else t=$sw; log "RTC restarted"; fi
    [ "$t" -ge "$MIN" ] || { log "saved time $t before build date, ignored"; exit 0; }
    if date -u -s "@$t" > /dev/null 2>&1; then log "clock set to $t"; exit 0; fi
    log "date -s failed"; exit 1
    ;;
save)
    save; exit $?
    ;;
loop)
    while :; do
        save loop
        sleep 30
    done
    ;;
esac
