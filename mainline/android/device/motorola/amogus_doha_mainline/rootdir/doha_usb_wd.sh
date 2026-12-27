#!/vendor/bin/sh
# USB watchdog for mainline/android/usb-host-check.sh (doha_android#254,
# backlog 767b). Puts the USB functions back when the host's heartbeat stops,
# so a mode without working adb is left without a replug.
#
# Runs as the init service doha_usb_wd (init.doha.rc), started by root over
# adb with `setprop ctl.start doha_usb_wd`. It used to be a `setsid` child of
# the adb shell, but that stays in adbd's cgroup, and init kills the whole
# cgroup on `ctl.restart adbd` (which a mode switch does too); an init service
# has its own.
#
# Input, all in vendor.doha.usb_wd.* (vendor_doha_usb_wd_prop), set by the host:
#   restore  the functions to go back to, as `svc usb getFunctions` names
#            them (none, mtp, mtp,adb, ptp, rndis, ncm, midi...); read when it
#            fires. adb is always added: the point is to get adb back.
#   secs     fire after this many seconds without a new heartbeat (default 180)
#   hb       the heartbeat: any value; each change restarts the count. The
#            count is loop ticks, not the clock, so a clock change (doha_rtc's
#            date -s) neither fires it early nor holds it off.
#   cancel   1: exit without touching USB.
#   Also read: vendor.doha.usb.unbind (doha_usb_bind.sh unbind-bounded, #254
#   PR 729): `hung` means the UDC unbind write is stuck in the kernel holding
#   the gadget configfs lock. Unset (an image without 729): old behaviour.
# Output: vendor.doha.usb_wd.state = running, cancelled, fired, done-fired,
# hung-return; log lines in /dev/kmsg ("doha_usb_wd: ...").
#
# The restore goes the way the gadget HAL goes: vendor.usb.config, which
# init.doha.rc copies to sys.usb.config. `svc usb setFunctions` is not
# possible from a vendor domain (it is a framework command). "none" first, as
# the HAL's teardown does, and an empty value before it, so that the
# property triggers see a change even if vendor.usb.config already holds
# the value. The framework still believes in the last mode it set; the host
# sends setFunctions again once adb answers.
#
# DOHA_USB_KMSG, DOHA_USB_WD_TICK (s per loop), DOHA_USB_WD_SETTLE (s to wait
# for sys.usb.state) are for the host selftest; unset on the phone.
P=vendor.doha.usb_wd
TICK=${DOHA_USB_WD_TICK:-1}
SETTLE=${DOHA_USB_WD_SETTLE:-10}

log() { echo "doha_usb_wd: $*" >> ${DOHA_USB_KMSG:-/dev/kmsg} 2>/dev/null; }

# config <functions>: the vendor.usb.config value (init.doha.rc's actions)
config() {
    f=${1#adb,}; f=${f%,adb}
    case $f in
    ''|none|adb) echo adb ;;
    mtp) echo ffsmtp,adb ;;
    ptp) echo ffsptp,adb ;;
    rndis|ncm|midi) echo $f,adb ;;
    *) echo adb ;;
    esac
}

# set_wait <config>: set it, wait up to SETTLE s for init to report it
set_wait() {
    setprop vendor.usb.config "$1"
    i=0
    while [ $i -lt $((SETTLE * 5)) ]; do
        [ "$(getprop sys.usb.state)" = "$1" ] && return 0
        sleep 0.2
        i=$((i + 1))
    done
    return 1
}

# hung_return: the UDC unbind is stuck (see below); hand the phone back
hung_return() {
    log "vendor.doha.usb.unbind=hung: not touching vendor.usb.config (init would block on the configfs lock); returning to LineageOS"
    setprop vendor.doha.usb_wd.state hung-return   # literal: doha-test.rc triggers on it
    exit 0
}

restore() {
    c=$1
    setprop vendor.usb.config ""
    set_wait none || log "sys.usb.state is '$(getprop sys.usb.state)', not none"
    # Our own "none" starts doha_usb_unbind (PR 729), which may have hung in
    # the meantime: check again before the mode's UDC write takes gi->lock.
    [ "$(getprop vendor.doha.usb.unbind)" = hung ] && hung_return
    if set_wait "$c"; then log "restored $c"; return 0; fi
    log "sys.usb.state is '$(getprop sys.usb.state)', not $c"
    return 1
}

# getsecs: n = vendor.doha.usb_wd.secs, 1 to 8 digits without a leading zero
# (mksh 32-bit arithmetic reads 08 as bad octal, and 9+ digits can overflow);
# anything else: the default 180, logged once per bad value. Never exit: a
# watchdog that refuses to run is worse than one with the default.
badsecs=
getsecs() {
    n=$(getprop $P.secs)
    case $n in
    '') n=180; return ;;
    *[!0-9]*|0?*) ;;
    *) [ ${#n} -le 8 ] && return ;;
    esac
    [ "$badsecs" = "$n" ] || log "bad secs '$n': using the default 180"
    badsecs=$n; n=180
}

setprop $P.state running
getsecs
log "start secs=$n restore=$(getprop $P.restore)"
last=$(getprop $P.hb); count=0
while :; do
    if [ "$(getprop $P.cancel)" = 1 ]; then
        log "cancelled"; setprop $P.state cancelled; exit 0
    fi
    hb=$(getprop $P.hb)
    if [ "$hb" != "$last" ]; then last=$hb; count=0; fi
    getsecs
    [ $count -ge $n ] && break
    sleep $TICK
    count=$((count + 1))
done
r=$(getprop $P.restore); c=$(config "$r")
log "fire: no heartbeat for $n ticks; restore '$r' as $c"
setprop $P.state fired
# A hung UDC unbind holds gi->lock in gadget_dev_desc_UDC_store. Setting
# vendor.usb.config would make init run the mode's UDC write and link
# removal, which take that lock: init's main thread would block for good, so
# the restore cannot work and must not be tried. Hand the phone back instead:
# doha-test.rc starts doha_return on state=hung-return (the same service that
# `setprop debug.doha.return 1` starts; a release image has neither), so the
# owner does not wait for the full bring-up timer.
[ "$(getprop vendor.doha.usb.unbind)" = hung ] && hung_return
restore "$c" || { log "retry"; restore "$c"; }
setprop $P.state done-fired
log "done, sys.usb.state=$(getprop sys.usb.state)"
exit 0
