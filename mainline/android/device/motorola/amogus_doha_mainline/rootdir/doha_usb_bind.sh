#!/vendor/bin/sh
# Binds the USB gadget for the FunctionFS MTP/PTP modes (doha_android#254).
# Started by init.doha.rc once the config's function links are in place
# (sys.usb.config = ffsmtp, ffsptp, with or without ,adb).
#
# A FunctionFS function can only be bound to the UDC after its user has
# written the descriptors to ep0; the endpoints ep1..ep3 appear then. For
# MTP/PTP that user is MtpServer in the framework, which AOSP's stock HAL
# waits for with inotify. Here we poll ep3 (the last one) for up to 5 s.
# That wait proves little: UsbDeviceManager's constructor opens
# /dev/usb-ffs/{mtp,ptp}/ep0 and writes the MTP/PTP descriptors itself
# (nativeOpenControl), so ep1..ep3 exist as soon as UsbService runs, long
# before MtpServer gets the fd. It only shows that UsbService is alive,
# and binding right away is fine (same as AOSP).
#
# If MtpServer never shows up (e.g. no UsbService: FEATURE_USB_ACCESSORY
# missing), the mode can't work. Fall back to adb alone and set
# sys.usb.config back to adb, so the phone stays reachable.
# sys.usb.state may only be set by init: the mode is reported in
# vendor.doha.usb.bound and init.doha.rc copies it (#231). Cleared first, so
# a mode that was bound before fires its trigger again.
state() {
    setprop vendor.doha.usb.bound ""
    setprop vendor.doha.usb.bound "$1"
}
# DOHA_USB_GADGET / DOHA_USB_FFS / DOHA_USB_KMSG override paths for the host
# selftest (mainline/android/tests/doha-usb-bind-selftest.sh); unset on the phone.
G=${DOHA_USB_GADGET:-/config/usb_gadget/g1}
C=$G/configs/b.1

# "unbind" mode (#254, backlog 710; drafted, no init.doha.rc trigger calls it
# yet): the clean UDC unbind. AOSP's `write UDC "none"` fails with EBUSY on
# mainline: configfs.c's UDC store only unregisters the gadget for an empty
# name (after dropping one trailing newline), and any other name, "none"
# included, is taken as a controller to bind and gets -EBUSY while one is
# bound. So write a bare newline, read the file back, and report. Reports
# through the log and the exit status (0 unbound, 1 still bound); the
# vendor.doha.usb.bound state is cleared on success so a later bind of the
# same mode fires its trigger again.
unbind() {
    if echo "" > $G/UDC 2>/dev/null && [ -z "$(cat $G/UDC 2>/dev/null)" ]; then
        setprop vendor.doha.usb.bound ""
        log -t doha_usb_bind "unbound"
        return 0
    fi
    msg="UDC unbind FAILED: $G/UDC still reads '$(cat $G/UDC 2>/dev/null)'"
    log -p e -t doha_usb_bind "$msg"
    echo "doha_usb_bind: $msg" > ${DOHA_USB_KMSG:-/dev/kmsg} 2>/dev/null
    return 1
}
if [ "$1" = unbind ]; then
    unbind
    exit $?
fi

# "verify" mode (init.doha.rc's ncm actions, which write the UDC from init
# itself): read the UDC back; sys.usb.state is set only if the bind took,
# so the HAL's wait times out (an error to the framework) when it did not.
if [ "$1" = verify ]; then
    if [ "$(cat $G/UDC 2>/dev/null)" = "$(getprop sys.usb.controller)" ]; then
        state "$(getprop sys.usb.config)"
    else
        msg="UDC bind FAILED for $(getprop sys.usb.config): $G/UDC reads '$(cat $G/UDC 2>/dev/null)', want '$(getprop sys.usb.controller)'"
        log -p e -t doha_usb_bind "$msg"
        echo "doha_usb_bind: $msg" > ${DOHA_USB_KMSG:-/dev/kmsg} 2>/dev/null
    fi
    exit 0
fi
# One instance only: init ignores "start" of a running oneshot service, so
# a mode switch while this script still polls (ffsmtp -> ffsptp within 5 s)
# would otherwise leave the new mode unbound. The loop re-reads the config
# after every wait and follows it; it leaves only when the config is not an
# ffs one any more (the new mode has its own binder) or the bind is done
# and the config did not change under it (#254, review of #272).
tries=0
while :; do
    cfg=$(getprop sys.usb.config)
    case "$cfg" in
    ffsptp*) dir=ptp ;;
    ffsmtp*) dir=mtp ;;
    *) exit 0 ;;
    esac
    ep=${DOHA_USB_FFS:-/dev/usb-ffs}/$dir/ep3
    i=0
    while [ ! -e "$ep" ] && [ $i -lt 50 ]; do
        sleep 0.1
        i=$((i + 1))
    done
    # the config may have changed while waiting: don't bind a stale one,
    # go round again for the new one (start was a no-op while we ran)
    if [ "$(getprop sys.usb.config)" != "$cfg" ]; then
        log -t doha_usb_bind "config changed from $cfg to $(getprop sys.usb.config) while waiting"
        tries=$((tries + 1))
        [ $tries -lt 10 ] || { log -p e -t doha_usb_bind "gave up after 10 config changes, last $(getprop sys.usb.config)"; exit 0; }
        continue
    fi
    [ -e "$ep" ] || break
    # when the loop followed a switch by itself, init may not have made the
    # new config's links yet (for ",adb" it does that on sys.usb.ffs.ready):
    # don't bind a half-linked gadget, wait up to 2 s for f1 -> ffs.$dir
    # (and f2 for ",adb") (review of #287)
    j=0
    while [ $j -lt 20 ]; do
        case "$(readlink $C/f1 2>/dev/null)" in
        */ffs.$dir) case "$cfg" in *,adb) [ -e $C/f2 ] && break ;; *) break ;; esac ;;
        esac
        sleep 0.1
        j=$((j + 1))
    done
    if [ "$(getprop sys.usb.config)" != "$cfg" ]; then
        tries=$((tries + 1))
        [ $tries -lt 10 ] || { log -p e -t doha_usb_bind "gave up after 10 config changes, last $(getprop sys.usb.config)"; exit 0; }
        continue
    fi
    echo "$(getprop sys.usb.controller)" > $G/UDC
    # a failed write (busy, no such UDC) is not an error to sh: read
    # the UDC name back and say so, and only then claim the state
    if [ "$(cat $G/UDC 2>/dev/null)" = "$(getprop sys.usb.controller)" ]; then
        state "$cfg"
        log -t doha_usb_bind "bound $cfg after $i x 100 ms"
    else
        msg="UDC bind FAILED for $cfg: $G/UDC reads '$(cat $G/UDC 2>/dev/null)', want '$(getprop sys.usb.controller)'"
        log -p e -t doha_usb_bind "$msg"
        echo "doha_usb_bind: $msg" > ${DOHA_USB_KMSG:-/dev/kmsg} 2>/dev/null
    fi
    # a switch that arrived after the check above was ignored by init
    [ "$(getprop sys.usb.config)" = "$cfg" ] && exit 0
    tries=$((tries + 1))
    [ $tries -lt 10 ] || { log -p e -t doha_usb_bind "gave up after 10 config changes, last $(getprop sys.usb.config)"; exit 0; }
done
log -t doha_usb_bind "no $ep after 5 s (MtpServer not running?) for $cfg"
# Fall back to adb alone, whichever mode was asked for, so the phone stays
# reachable (p1215a: without UsbService this left adb off for ~25 min).
# Only vendor.usb.config=adb is set: the normal path (init.doha.rc's
# vendor.usb.config=adb action -> sys.usb.config=adb -> AOSP's adb action)
# then owns the UDC. This script used to link and bind adb by hand too,
# which made two writers of the UDC (the p1215b analysis found it dead
# code that could only race init). Switching away from the failed mode
# runs AOSP's "none" teardown (stop adbd, remove the links) first.
setprop vendor.usb.config adb
log -t doha_usb_bind "fell back to adb"
