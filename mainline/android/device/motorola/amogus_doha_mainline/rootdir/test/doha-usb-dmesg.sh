#!/system/bin/sh
# Copies the early USB lines of the kernel log to kmsg, twice per boot
# (doha_android#254). The console ring in pstore only covers the last
# ~70 s before a crash or shutdown, and the USB bring-up (about 55-70 s
# after boot) was lost from p1215b's. Re-emitted at sys.usb.configfs=1
# (the gadget is set up, bring-up lines are in the ring) and again at
# sys.boot_completed=1, the lines sit in the newest part of the ring
# and survive in pstore. audit:/avc: lines are left out: they mention
# ffs/gadget/udc by name and, in p1215c, filled the 60-line cap so the
# dwc3/udc lines were gone (early-usb-nonavc.txt).
#
# At most 60 lines, each cut to 200 characters and prefixed "early-usb: "
# so they can be told from the originals (which keep their own time
# stamps inside the text). /dev/kmsg writes are rate limited
# (printk_devkmsg=ratelimit: 5 lines per 5 s, the rest dropped), so the
# limit is lifted for the copy and put back afterwards.
LIM=${DOHA_PRINTK_DEVKMSG:-/proc/sys/kernel/printk_devkmsg}
old=$(cat $LIM 2>/dev/null)
case $old in *\[*) old=${old#*\[}; old=${old%%\]*} ;; esac
# Put the limit back on every way out, also when init or a person kills the
# script mid-copy (INT/TERM/HUP), or the limit stays "on" until reboot. A
# trap only runs once the foreground command is done, so the copy runs in the
# background and the shell waits for it ("wait" is interrupted by a signal).
pid=
restore() {
	[ -z "$pid" ] || { kill $pid 2>/dev/null; pid=; }
	[ -z "$old" ] || echo "$old" > $LIM 2>/dev/null
	old=
}
trap restore EXIT
trap 'restore; exit 0' INT TERM HUP
[ -z "$old" ] || echo on > $LIM 2>/dev/null
{ dmesg | grep -iE 'dwc3|udc|gadget|ffs|configfs|functionfs|usb-ffs|android_usb' |
	grep -vE 'audit:|avc:' |
	head -60 | cut -c1-200 | sed 's/^/early-usb: /' > "${DOHA_KMSG:-/dev/kmsg}"; } &
pid=$!
wait $pid
restore
exit 0
