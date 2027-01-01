#!/system/bin/sh
# Screen on while the cable is in: only with the bring-up timer (#1043).
# Started by doha-test.rc at sys.boot_completed=1.
#
# With androidboot.doha.timeout the phone is under test for a short time and
# scripts tap and look at the screen: set "stay on while plugged in" for USB,
# as before. adb itself doesn't need that: the kernel stays awake while a
# host uses USB (dwc3-link, patches 0065 and 0290).
#
# Without the timer the image is for daily use, and the screen must go off by
# itself. The setting lives in /data, so one that an earlier image wrote is
# still there: put it back to 0, once. Only the value that "svc power stayon
# usb" writes (2). The switch in Developer options writes another one (all
# plug types, 15), which is the user's choice. The property remembers that it
# was done, so a 2 that somebody sets later stays. It is in /data too, so a
# wipe clears both.
PROP=persist.vendor.doha.stayon
KMSG=${DOHA_STAYON_KMSG:-/dev/kmsg}
log() { echo "doha_stayon: $*" > "$KMSG" 2> /dev/null; }

if [ -n "$(getprop ro.boot.doha.timeout)" ]; then
	svc power stayon usb
	setprop $PROP set
	exit 0
fi
[ "$(getprop $PROP)" = done ] && exit 0
v=$(settings get global stay_on_while_plugged_in 2> /dev/null)
case $v in
2)
	settings put global stay_on_while_plugged_in 0 || { log "reset failed, trying again at the next boot"; exit 1; }
	log "stay_on_while_plugged_in 2 -> 0"
	;;
null|[0-9]|[0-9][0-9]) ;;
*)
	log "can't read the setting ('$v'), trying again at the next boot"
	exit 1
	;;
esac
setprop $PROP done
