#!/vendor/bin/sh
# Battery level across reboots (doha_android#302). A PON OCV taken soon
# after a load reads low because the cell hasn't relaxed (p302z: 6 points
# low after 20 min of load and a restart), and nothing the kernel sees at
# the start tells. So the coulomb counter's level at shutdown is kept here
# and given back on the next boot. The driver decides whether to take it
# (cc_saved, CC_SAVED_MAX_AGE_S in qcom_pmi632_charger.c: at most 30 min
# old and close to what the voltage says). Downstream keeps it in PMIC
# SDAM instead, which would need a PMIC write.
#
# Usage: doha_battery.sh save | restore
#   save     on shutdown: "<uAh> <RTC seconds> <boot id>" into the file.
#            Before its count starts (about a minute after boot) the driver
#            reads "pending <uAh> <age s>" while the level restore gave it
#            waits: that one is saved with RTC now - age, so a quick restart
#            keeps the level and its real age (MAXAGE still ends a chain of
#            restarts). Without a level ("none", unreadable): a file this
#            boot's restore never used (saved by another boot; a shutdown
#            before post-fs-data) is kept, one saved by this boot removed.
#   restore  post-fs-data: remove the file (one use only, so a crash later
#            can't bring it back), then write "<uAh> <age s>" to cc_saved.
#            The age comes from the PM6125 RTC, which counts while the
#            phone is off; if it went backwards the PMIC lost power and the
#            saved level is dropped. Also dropped here when older than
#            MAXAGE (the driver checks the same limit), or when saved by
#            this very boot (a stale file can't come from this boot).
#   Charger mode and recovery never reach post-fs-data, so a file saved
#   before them survives to a later boot. The RTC age and the driver's
#   limit make that harmless (an old file is refused); init.doha.rc has no
#   charger-mode actions and /data is normally not mounted there, so the
#   file can't be removed earlier.
# DOHA_BAT_FILE / DOHA_BAT_SYSFS / DOHA_RTC_SYSFS override paths for tests.
F=${DOHA_BAT_FILE:-/data/vendor/doha_battery/level}
DIR=${F%/*}
CC=${DOHA_BAT_SYSFS:-/sys/class/power_supply/pmi632-charger/cc_saved}
RTC=${DOHA_RTC_SYSFS:-/sys/class/rtc/rtc0/since_epoch}
BOOTID=${DOHA_BOOTID:-/proc/sys/kernel/random/boot_id}
MAXAGE=1800

log() { echo "doha_battery: $*" > /dev/kmsg 2> /dev/null; }
isnum() {
    case "$1" in
    ''|*[!0-9]*) return 1 ;;
    esac
    return 0
}

# isint32 VALUE: isnum, and at most 2147483647 (a 10-digit value is compared
# as a STRING). Android's sh does 32-bit signed $(( )) and [ -gt ] (#256):
# two such values that are both >= 0 can be subtracted without wrapping.
MAXI=2147483647
isint32() {
    isnum "$1" || return 1
    [ "${#1}" -le 10 ] || return 1
    [ "${#1}" -lt 10 ] || [ ! "$1" \> "$MAXI" ]
}

case "$1" in
save)
    c=; pu=; pa=; x=; r=; b=
    read c pu pa x < "$CC" 2> /dev/null
    read r < "$RTC" 2> /dev/null
    read b < "$BOOTID" 2> /dev/null
    b=${b:-unknown}
    sr=$r; what=$c
    if [ -n "$r" ] && ! isint32 "$r"; then
        log "RTC '$r' out of 32-bit range, not used"; r=; sr=
    fi
    if [ "$c" = pending ] && isnum "$pu" && isnum "$pa" && [ -z "$x" ] &&
        isint32 "$r"; then
        if [ "${#pa}" -gt 9 ] || [ "$pa" -gt "$MAXAGE" ] ||
            [ "$pa" -gt "$r" ]; then
            what="pending $pu uAh, $pa s old: too old"
            c=
        else
            c=$pu; sr=$((r - pa))
        fi
    elif [ -n "$pu" ]; then
        what="$c $pu${pa:+ $pa}"; c=
    fi
    if ! isnum "$c" || ! isnum "$r"; then
        fb=; read x x fb < "$F" 2> /dev/null
        if [ -e "$F" ] && [ "$fb" != "$b" ]; then
            log "no level to save (${what:-unreadable}), kept the unused saved level"
        else
            rm -f "$F" && sync
            log "no level to save (${what:-unreadable})"
        fi
        exit 0
    fi
    mkdir -p "$DIR"
    t="$F.tmp.$$"
    if echo "$c $sr $b" > "$t" && sync && mv -f "$t" "$F" && sync; then
        if [ "$sr" = "$r" ]; then
            log "saved $c uAh at RTC $r"
        else
            log "saved $c uAh (pending, $pa s old) at RTC $sr"
        fi
    else
        rm -f "$t"
        log "save failed"
    fi
    ;;
restore)
    [ -r "$F" ] || { log "no saved level"; exit 0; }
    c=; sr=; sb=; r=; b=
    read c sr sb < "$F" 2> /dev/null
    read b < "$BOOTID" 2> /dev/null
    rm -f "$F" "$F".tmp.* && sync
    read r < "$RTC" 2> /dev/null
    # Length first: a 20-digit number would make [ -lt ] error or $(( ))
    # wrap negative. Level fits 9 digits; RTC seconds must fit int32 (so r -
    # sr, both >= 0 and r >= sr, cannot overflow; 2038 limit like doha_rtc.sh).
    if ! isnum "$c" || [ "${#c}" -gt 9 ] || ! isint32 "$sr" || ! isint32 "$r"; then
        log "bad saved level or RTC out of 32-bit range, ignored"
        exit 0
    fi
    if [ "$r" -lt "$sr" ]; then
        log "RTC restarted, saved level ignored"
        exit 0
    fi
    if [ -n "$sb" ] && [ "$sb" = "$b" ]; then
        log "saved level is from this boot, ignored"
        exit 0
    fi
    a=$((r - sr))
    if [ "$a" -gt "$MAXAGE" ]; then
        log "saved level is $a s old, ignored"
        exit 0
    fi
    if echo "$c $a" > "$CC" 2> /dev/null; then
        log "gave the driver $c uAh, $a s old"
    else
        log "the driver refused $c uAh, $a s old (see its log)"
    fi
    ;;
esac
