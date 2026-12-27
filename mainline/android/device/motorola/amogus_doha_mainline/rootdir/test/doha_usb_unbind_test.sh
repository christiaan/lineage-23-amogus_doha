#!/system/bin/sh
# Phone side of usb-unbind-check.sh (#254, PR 729): mtp, wait, back to the adb-only mode (blank setFunctions).
# Started by the doha_usb_unbind_test init service (doha-test.rc) on a host's
# `setprop ctl.start`, never from an adb shell: a USB function switch makes init
# restart adbd and kill its whole cgroup, so an adb child (setsid or not) dies
# mid-test (p1226-r2); an init service has its own cgroup.
#   doha_usb_unbind_test.sh [hold_s timeout_s dir]
# Without arguments: "hold,timeout" from vendor.doha.usb_ub.args, default 8,20.
# Logs to <dir>/log.txt (default /data/local/tmp/udc-unbind, appended, synced after
# "done"), every step line also to /dev/kmsg as "doha_unbind_test: ...", and the
# state to vendor.doha.usb_ub.state: running, then done (ran to the end) or fail
# (refused its arguments). Nothing here puts adb back: the init service
# doha_usb_wd (heartbeat after every step) is the only restore.
# POSIX sh only (mksh-safe, 32-bit arithmetic, #256). DOHA_UB_KMSG and CFG are
# overrides for the host selftest.
if [ $# -ge 2 ]; then hold=$1 tmo=$2; else
	a=$(getprop vendor.doha.usb_ub.args); a=${a:-8,20}; hold=${a%%,*} tmo=${a#*,}
fi
d=${3:-/data/local/tmp/udc-unbind}; l=$d/log.txt; n=0; km=${DOHA_UB_KMSG:-/dev/kmsg}
# refuse a hold or timeout over 8 digits (or not a number, or timeout 0) before USB goes off
ok() { case $1 in ''|*[!0-9]*|?????????*|0?*) return 1 ;; esac; }
# lg: one line to the log and to kmsg (the second witness, in the same ring as
# 729's own "doha_usb_bind: unbind done" line)
lg() { echo "$*" >> $l; echo "doha_unbind_test: $*" >> $km 2> /dev/null; }
mkdir -p $d
setprop vendor.doha.usb_ub.state running
if ! ok "$hold" || ! ok "$tmo" || [ "$tmo" -lt 1 ] || [ "$hold" -gt 60 ]; then
	lg "refused hold=$hold tmo=$tmo: hold 0..60, tmo 1..99999999 (USB untouched)"; lg done
	sync; setprop vendor.doha.usb_ub.state fail; exit 2
fi
hb() { n=$((n + 1)); setprop vendor.doha.usb_wd.hb "p$n-$(date +%s)"; }
ft=$tmo; [ "$ft" -gt 5 ] && ft=5
# bounded: svc getFunctions can print nothing or block on a mainline image (p1225-r1), so it gets at most 5 s,
# then sys.usb.state, sys.usb.config and the configfs function links stand in. A value counts only if it is a
# comma list of known function names (the host's usb_valid, plus the init names ffsmtp / ffsptp): an error
# text such as "nosuchservice" is not one.
valid() {
	v=$1
	case $v in ''|,*|*,|*,,*) return 1 ;; esac
	while [ -n "$v" ]; do
		x=${v%%,*}
		case $x in none|adb|mtp|ptp|rndis|ncm|midi|uvc|accessory|audio_source|ffsmtp|ffsptp) ;; *) return 1 ;; esac
		case $v in *,*) v=${v#*,} ;; *) v= ;; esac
	done
}
# cfs: the function links of the gadget config as a getFunctions-style list: ffs.adb -> adb, mtp.gs0 -> mtp
# (other links: the part before the dot), adb last.
cfs() {
	c= a=
	for x in ${CFG:-/config/usb_gadget/g1/configs/b.1}/*; do
		[ -L "$x" ] || continue
		x=${x##*/}
		case $x in ffs.*) x=${x#ffs.} ;; *) x=${x%%.*} ;; esac
		if [ "$x" = adb ]; then a=adb; else c=$c${c:+,}$x; fi
	done
	echo "$c${c:+${a:+,}}$a"
}
fn() {
	o=$(timeout -k 1 $ft svc usb getFunctions 2>&1 | tr -d '\r\n ')
	if valid "$o"; then echo "$o"; return; fi
	for src in "getprop sys.usb.state" "getprop sys.usb.config" cfs; do
		o=$($src 2>/dev/null | tr -d '\r\n ')
		if valid "$o"; then echo "$o"; return; fi
	done
	echo
}
st() { lg "$1 udc=$(cat /sys/class/udc/*/state 2>/dev/null | head -1) funcs=$(fn) dwc3=$(dmesg | grep -c dwc3)"; }
hasadb() { fn | grep -q adb; }
lg "start t=$(date +%s)"; hb; st before; hb
lg "step mtp begin"
timeout -k 2 $tmo svc usb setFunctions mtp; lg "step mtp rc=$?"; hb
sleep $hold; st mid; hb
lg "step mtp,adb begin"
# Back to the adb-only mode: a BLANK function list. `setFunctions mtp,adb` is refused by
# UsbService.setCurrentFunctions (Preconditions.checkArgument(areSettableFunctions): adb is not a
# settable function, only one of mtp/ptp/rndis/midi/ncm/uvc is), and svc has no catch for the
# IllegalArgumentException, so its crash handler SIGKILLs itself: rc=137 after 0.75 s (p1229-1, #254).
# adbd is added by the framework whenever adb is enabled. The log marker keeps the name "mtp,adb".
timeout -k 2 $tmo svc usb setFunctions; lg "step mtp,adb rc=$?"; hb
i=0; while [ $i -lt 5 ] && ! hasadb; do sleep 3; hb; i=$((i + 1)); done
sleep 3; st final; hb
lg done
sync
setprop vendor.doha.usb_ub.state done
