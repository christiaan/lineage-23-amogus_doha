#!/bin/bash
# Host-side USB gadget mode check for the mainline Android image
# (doha_android#254, #87). Run it on the desk machine with the TEST UNIT
# (<test-unit>) plugged in; the daily-use phone <himax-unit> is refused by
# doha_guard. Written at the desk; the selftest uses fake commands only.
#
# Usage: usb-host-check.sh run [runname]   (runname: also saves the output to
#                                           $DOHA_LOGS/<runname>/usb-host.txt)
#        usb-host-check.sh selftest        (PATH fakes, no phone, no host change)
# Env: USB_SETTLE (s after each svc call, default 6), USB_ENUM_WAIT (s for the
#      host to list the new id, default 20), USB_NET_WAIT (s for a host
#      address, default 25), USB_ADB_WAIT (s for adb to come back, default 40),
#      USB_RESTORE_WINDOW (s of extra retry for adb after the restore, default
#      30), USB_WD_SECS (phone-side watchdog: restore after this many s without
#      a host heartbeat, default 180), USB_WD_GRACE (s the host waits past
#      USB_WD_SECS for the watchdog's restore, default 60), USB_MIN_LEFT (floor
#      of the bring-up timer rule, default 900).
#
# Modes, switched with `adb shell svc usb setFunctions <f>`. The ids are this
# image's own, set in init.doha.rc (rootdir/init.doha.rc), not AOSP defaults:
#   mtp   18d1:4ee2  host lists it; MTP reachable (gio mount -l, else jmtpfs)
#   ptp   18d1:4ee6  host lists it
#   rndis 18d1:4ee4  host lists it; host address + ping if a tether stack serves it
#   ncm   18d1:4eeb  host lists it; host address + ping
# "Host lists" means a device in /sys/bus/usb/devices with 18d1:<id> AND this
# phone's serial: another Google-id device
# never counts. The host network interface must sit on that same USB device
# (/sys/class/net/<if>/device), and the ping goes out of it (ping -I).
#
# adb may drop in a mode (usb-unbind-check.sh saw it in mtp), and then a
# restore sent over adb never arrives. So the restore does not depend on adb:
#  1. Refused (exit 2, nothing switched) unless: adb is root, the image is the
#     mainline one (ro.product.device amogus_doha_mainline, kernel not 4.14;
#     the ids above are its own), and the bring-up timer
#     (androidboot.doha.timeout) has at least max(USB_MIN_LEFT, worst-case run
#     time + 300 s) left. Rule: the timer is the last net when both adb and the
#     watchdog fail (a wedged gadget, the watchdog killed), and a mode without
#     adb cannot be left by anything else but a replug, so an image without the
#     timer (or with too little left to outlast this run) is refused.
#  2. A phone-side watchdog restores the previous functions when the host's
#     heartbeat (sent before every switch) is USB_WD_SECS old, and exits when
#     the host cancels it. It is the init service doha_usb_wd of PR 777
#     (backlog 767b; /vendor/bin/doha_usb_wd.sh, inputs in vendor.doha.usb_wd.*,
#     see that script), started with `setprop ctl.start doha_usb_wd`: its own
#     cgroup. There is no setsid fallback (a setsid child stays in adbd's
#     cgroup and dies with `ctl.restart adbd`): an image without the script is
#     refused (exit 2, nothing switched). It is started before the first
#     switch, then adbd is restarted (setprop ctl.restart adbd, as in
#     usb-unbind-check.sh's survival probe) and the service must still run,
#     else refused: a real mode switch restarts adbd too.
#  3. After the first adb loss no further mode is switched (each would go over
#     the dead link); the run goes straight to the restore.
#  4. The restore sends setFunctions over adb only if adb answers; else it
#     waits for the watchdog. The watchdog is cancelled only after adb answers
#     again. A second INT/TERM/HUP during the restore is ignored.
# Per mode PASS / FAIL / SKIP / INCONCLUSIVE. INCONCLUSIVE = nothing wrong
# seen, but the host got no address (needs DHCP on the host, or USB tethering
# on in the phone's Settings): the script never runs dhclient or sudo and
# never changes host network config. Exit: 0 all pass/skip, 1 any FAIL,
# 2 refused, 3 only INCONCLUSIVE.
# Before the first switch it reads the current functions (`svc usb
# getFunctions`, else `getprop sys.usb.config`) and logs them. Only a comma
# list of known function names is kept; anything else (usage text, errors),
# empty, `none` or `adb` alone restores `none` (the doc's way back to adb only,
# 18d1:4ee7). Not done: file copy, tether data, MIDI, charging only.
set -u
. "$(dirname "$0")/lib/doha-test.sh"
DOHA_SKIP=0 USB_INC=0 USB_CHANGED=0 USB_WD=0 USB_VID=18d1 USB_RESTORE=none USB_TMP=''
MAINLINE_DEV=amogus_doha_mainline
WDSVC=/vendor/bin/doha_usb_wd.sh WDP=vendor.doha.usb_wd
USB_SYSFS=${USB_SYSFS:-/sys}
WD_SECS=${USB_WD_SECS:-180}
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }
doha_inc() { USB_INC=$((USB_INC + 1)); echo "INCONCLUSIVE $*"; }

usb_pid() { case $1 in none) echo 4ee7 ;; mtp) echo 4ee2 ;; ptp) echo 4ee6 ;; rndis) echo 4ee4 ;; ncm) echo 4eeb ;; esac; }
# usb_wait secs cmd...: poll until cmd succeeds.
usb_wait() {
	local dl=$(( $(date +%s) + $1 )); shift
	while :; do
		"$@" && return 0
		[ "$(date +%s)" -ge "$dl" ] && return 1
		sleep "${DOHA_POLL:-2}"
	done
}
# usb_have tool: command -v, minus the names in USB_HIDE (selftest: pretend a
# tool is not installed).
usb_have() { case ",${USB_HIDE:-}," in *",$1,"*) return 1 ;; esac; command -v "$1" > /dev/null 2>&1; }
# usb_dev pid: the sysfs path of THIS phone's USB device with 18d1:pid (serial
# must be the test unit's); 1 if none.
usb_dev() {
	local p
	for p in "$USB_SYSFS"/bus/usb/devices/*; do
		[ -r "$p/idVendor" ] && [ -r "$p/idProduct" ] && [ -r "$p/serial" ] || continue
		[ "$(cat "$p/idVendor")" = "$USB_VID" ] && [ "$(cat "$p/idProduct")" = "$1" ] && [ "$(cat "$p/serial")" = "$DOHA_S" ] || continue
		readlink -f "$p"; return 0
	done
	return 1
}
usb_listed() { usb_dev "$1" > /dev/null; }
# usb_others pid: serials of other devices with 18d1:pid (for the FAIL text).
usb_others() {
	local p
	for p in "$USB_SYSFS"/bus/usb/devices/*; do
		[ -r "$p/idVendor" ] && [ -r "$p/idProduct" ] || continue
		[ "$(cat "$p/idVendor")" = "$USB_VID" ] && [ "$(cat "$p/idProduct")" = "$1" ] || continue
		[ "$(cat "$p/serial" 2> /dev/null)" = "$DOHA_S" ] || cat "$p/serial" 2> /dev/null || echo '?'
	done | paste -sd, -
}
# usb_host_if devpath: the host network interface on that USB device.
usb_host_if() {
	local n p
	for n in "$USB_SYSFS"/class/net/*; do
		p=$(readlink -f "$n/device" 2> /dev/null) || continue
		case $p in "$1"/*) echo "${n##*/}"; return 0 ;; esac
	done
	return 1
}
# usb_base_mode f: f without adb entries ("mtp,adb" -> mtp, "adb" -> none).
usb_base_mode() {
	local b
	b=$(tr ',' '\n' <<< "$1" | grep -vx 'adb' | paste -sd, -)
	echo "${b:-none}"
}
# usb_valid f: 0 if f is a comma list of known function names (the value is
# handed to setFunctions and to the phone-side shell).
usb_valid() {
	local x
	[[ $1 =~ ^[a-z_]+(,[a-z_]+)*$ ]] || return 1
	for x in ${1//,/ }; do
		case $x in none|adb|mtp|ptp|rndis|ncm|midi|uvc|accessory|audio_source) ;; *) return 1 ;; esac
	done
}
# usb_read_orig: read the current functions before the first switch, set
# USB_RESTORE (the value to go back to) and say what was read. 1 if adb failed.
usb_read_orig() {
	local o src=getFunctions
	o=$(doha_sh_out svc usb getFunctions) || return 1
	o=$(head -n 1 <<< "$o" | tr -d ' \t')
	if ! usb_valid "$o"; then
		[ -n "$o" ] && echo "note: getFunctions printed '$o', not a function list; ignored"
		src='getprop sys.usb.config'
		o=$(doha_sh_out getprop sys.usb.config) || return 1
		o=$(head -n 1 <<< "$o" | tr -d ' \t')
		if ! usb_valid "$o"; then [ -n "$o" ] && echo "note: sys.usb.config is '$o', not a function list; ignored"; o=''; fi
	fi
	if [ -z "$o" ]; then
		USB_RESTORE=none
		echo "note: could not read the current functions (no valid getFunctions or sys.usb.config); will restore none"
	elif [ "$(usb_base_mode "$o")" = none ]; then
		USB_RESTORE=none
		echo "note: current functions '$o' (via $src); will restore none (adb only)"
	else
		USB_RESTORE=$o
		echo "note: current functions '$o' (via $src); will restore '$o' at the end"
	fi
}

# ---- phone-side watchdog: the init service doha_usb_wd ----------------------
# The heartbeat is any new value (a host timestamp).
usb_hb() { doha_sh_out "setprop $WDP.hb $(date +%s%N)" > /dev/null; }
usb_wd_alive() { [ "$(doha_sh_out "getprop init.svc.doha_usb_wd")" = running ]; }
usb_wd_log() { echo "dmesg | grep doha_usb_wd"; }
# usb_wd_start: start the init service, then the survival probe. 0 ok; 1 the
# service died with the adbd restart; 2 it did not start or adb failed; 3 adb
# did not come back after the adbd restart; 4 the image lacks the service.
usb_wd_start() {
	local i k
	k=$(doha_sh_out "if [ -e $WDSVC ]; then echo yes; else echo no; fi") || return 2
	case $k in yes) ;; no) return 4 ;; *) return 2 ;; esac
	# cancel 0 and state '' first: a run killed before its cancel left them
	doha_sh_out "setprop $WDP.cancel 0 && setprop $WDP.state '' && setprop $WDP.restore $USB_RESTORE && setprop $WDP.secs $WD_SECS && setprop $WDP.hb $(date +%s%N) && setprop ctl.start doha_usb_wd" > /dev/null || return 2
	USB_WD=1
	# ctl.start returns before init has forked the service
	for i in 1 2 3 4 5; do sleep "${DOHA_PROBE_SLEEP:-1}"; usb_wd_alive && break; done
	usb_wd_alive || return 2
	AT=5 doha_sh 'setprop ctl.restart adbd' > /dev/null 2>&1
	sleep "${DOHA_PROBE_SLEEP:-1}"
	doha_wait_adb 30 || return 3
	doha_root || return 3
	usb_hb || return 3
	usb_wd_alive || return 1
}
# usb_wd_cancel: stop the watchdog and print its log. 1 if adb failed.
usb_wd_cancel() {
	local i l=''
	[ "$USB_WD" = 1 ] || return 0
	doha_sh_out "setprop $WDP.cancel 1" > /dev/null || return 1
	for i in 1 2 3 4 5; do
		l=$(doha_sh_out "getprop $WDP.state") || return 1
		case $l in cancelled|done*|hung-return) break ;; esac
		sleep 1
	done
	# still running and not restoring: should not happen; stop it so it cannot fire later
	[ "$l" = running ] && doha_sh_out "setprop ctl.stop doha_usb_wd" > /dev/null
	l="state=$l"$'\n'$(doha_sh_out "dmesg | grep 'doha_usb_wd:' | tail -n 20") || return 1
	USB_WD=0
	sed 's/^/watchdog: /' <<< "$l"
	case $l in *hung-return*) echo "note: the watchdog saw vendor.doha.usb.unbind=hung (UDC unbind stuck), did NOT restore USB and started doha_return: the phone is rebooting to LineageOS" ;; esac
	case $l in *fire*) echo "note: the phone-side watchdog fired during the run (no heartbeat for $WD_SECS s: adb was lost)" ;; esac
}

# usb_restore: on every exit path once a switch was sent. Never sends over a
# dead link; cancels the watchdog only after adb answers again.
usb_restore() {
	trap '' INT TERM HUP QUIT PIPE # a second signal must not abort the restore
	if [ "$USB_CHANGED" != 1 ]; then usb_wd_cancel > /dev/null 2>&1; return 0; fi
	local f=$USB_RESTORE ok=1 pid how cur t0 back=0 others
	t0=$(date +%s)
	if AT=5 doha_sh_out true > /dev/null; then
		usb_hb
		doha_sh svc usb setFunctions "$f" > /dev/null 2>&1
		sleep "${USB_SETTLE:-6}"
		how="setFunctions $f"
	else
		echo "note: adb is down before the restore: nothing sent over the dead link; the phone-side watchdog restores '$f' $WD_SECS s after the last heartbeat"
		how="the phone-side watchdog"
	fi
	# Switching functions restarts adbd: a retry window first (p1223f-1 saw
	# "not answering" a few seconds before adb was back), then the watchdog.
	if doha_wait_adb "${USB_ADB_WAIT:-40}" || doha_wait_adb "${USB_RESTORE_WINDOW:-30}"; then back=1
	else
		echo "note: adb not back after $(( $(date +%s) - t0 )) s; waiting up to $(( WD_SECS + ${USB_WD_GRACE:-60} )) s for the phone-side watchdog"
		how="the phone-side watchdog"
		doha_wait_adb $(( WD_SECS + ${USB_WD_GRACE:-60} )) && back=1
	fi
	if [ "$back" = 1 ]; then
		# bounded on the phone (svc can block on a mainline image, p1225-r1), then sys.usb.config as usb_read_orig does
		cur=$(doha_sh_out timeout -k 1 5 svc usb getFunctions | head -n 1 | tr -d ' \t')
		usb_valid "$cur" || cur=$(doha_sh_out getprop sys.usb.config | head -n 1 | tr -d ' \t')
		if usb_valid "$cur" && [ "$(usb_base_mode "$cur")" != "$(usb_base_mode "$f")" ]; then
			echo "note: functions are '$cur', not '$f': sending setFunctions $f once more (adb answers now)"
			usb_hb; doha_sh svc usb setFunctions "$f" > /dev/null 2>&1; sleep "${USB_SETTLE:-6}"
			doha_wait_adb "${USB_ADB_WAIT:-40}" || back=0
		fi
	fi
	if [ "$back" = 1 ]; then
		doha_pass "restore: adb answers after $how (after $(( $(date +%s) - t0 )) s)"
		usb_wd_cancel || echo "note: could not cancel the watchdog (it restores '$f' again, harmless)"
	else
		doha_fail "restore: adb does NOT answer, $(( $(date +%s) - t0 )) s incl. the watchdog window (watchdog log: $(usb_wd_log); replug the cable, or restart the image with test-boot.sh restart; never plain adb reboot on mainline; the bring-up timer is the last net)"; ok=0
	fi
	pid=$(usb_pid "$(usb_base_mode "$f")")
	if [ -z "$pid" ]; then echo "note: restore: no known host id for '$f', host listing not checked"
	elif usb_wait "${USB_ENUM_WAIT:-20}" usb_listed "$pid"; then doha_pass "restore: host lists $USB_VID:$pid ($f) with serial $DOHA_S"
	else others=$(usb_others "$pid"); doha_fail "restore: host does not list $USB_VID:$pid ($f) with serial $DOHA_S${others:+ (other $USB_VID:$pid devices: $others)}"; ok=0; fi
	USB_CHANGED=0 # only now: a signal before this point still restores
	[ "$ok" = 1 ]
}
usb_sig() { trap '' INT TERM HUP QUIT PIPE; trap - EXIT; usb_restore; usb_tmp_rm; exit "$1"; }
usb_tmp_rm() { [ -n "$USB_TMP" ] && rm -rf "${USB_TMP:?}"; USB_TMP=''; }

# usb_mtp_reachable devpath: 0 this phone's MTP entry, 1 none, 2 no usable
# tool (no jmtpfs; gio without gvfs-mtp and without an mtp:// mount), 3 MTP
# entries exist but none is this phone (gio: the serial, or usb:BUS,DEV of
# this phone's device; jmtpfs: its bus and device number).
usb_mtp_reachable() {
	local l bus dev
	bus=$(cat "$1/busnum" 2> /dev/null); dev=$(cat "$1/devnum" 2> /dev/null)
	if usb_have gio && { [ -e "${USB_GVFS_MOUNTS:-/usr/share/gvfs/mounts}/mtp.mount" ] || gio mount -l 2> /dev/null | grep -qi 'mtp://'; }; then
		# gio alone is no MTP client: it needs gvfs-mtp (mtp.mount) or an
		# existing mtp:// mount, else "no mount" says nothing about the phone.
		l=$(gio mount -l 2> /dev/null | grep -i 'mtp://')
		[ -n "$l" ] || return 1
		grep -qi "$DOHA_S" <<< "$l" && return 0
		[ -n "$bus" ] && grep -qi "$(printf 'usb:%03d,%03d' "$bus" "$dev")" <<< "$l" && return 0
		return 3
	elif usb_have jmtpfs; then
		l=$(jmtpfs --listDevices 2> /dev/null | grep -i '0x18d1')
		[ -n "$l" ] || return 1
		[ -n "$bus" ] && grep -qE "^ *$bus, *$dev," <<< "$l" && return 0
		return 3
	fi
	return 2
}
# usb_net_check phone_iface_regex devpath: sets USB_RES (PASS/FAIL/
# INCONCLUSIVE) and USB_DET. Host side: the interface on this phone's USB
# device with an address (never configured by us); phone side: its address on
# a matching interface (re-read while waiting); then a ping out of that
# interface.
usb_net_check() {
	local re=$1 dp=$2 paddr='' host_if='' host_addr='' dl
	dl=$(( $(date +%s) + ${USB_NET_WAIT:-25} ))
	while :; do
		host_if=$(usb_host_if "$dp") && host_addr=$(ip -4 -br addr show dev "$host_if" 2> /dev/null | awk '$3 != "" { split($3, a, "/"); print a[1]; exit }')
		paddr=$(doha_sh_out ip -4 -br addr | awk -v re="$re" '$1 ~ re && $3 != "" { split($3, a, "/"); print a[1]; exit }')
		[ -n "$host_addr" ] && [ -n "$paddr" ] && break
		[ "$(date +%s)" -ge "$dl" ] && break
		sleep "${DOHA_POLL:-2}"
	done
	if [ -z "$host_if" ]; then
		USB_RES=INCONCLUSIVE
		USB_DET="no host network interface on this phone's USB device after ${USB_NET_WAIT:-25} s (host driver cdc_ncm / rndis_host loaded?; phone address: ${paddr:-none})"
		return
	fi
	if [ -z "$host_addr" ]; then
		USB_RES=INCONCLUSIVE
		USB_DET="host $host_if (on this phone) has no IPv4 address after ${USB_NET_WAIT:-25} s (phone address: ${paddr:-none}); not configured by this script. Do: let NetworkManager or dhcpcd configure it, or add an address by hand (ip addr add <net>/24 dev $host_if), then rerun; for rndis, turn USB tethering on in the phone's Settings first"
		return
	fi
	if [ -z "$paddr" ]; then
		USB_RES=INCONCLUSIVE
		USB_DET="host $host_if has $host_addr but the phone shows no address on a $re interface (tether stack not serving it?)"
		return
	fi
	if ping -c 2 -W 2 -I "$host_if" "$paddr" > /dev/null 2>&1; then
		USB_RES=PASS USB_DET="host $host_if $host_addr pings the phone at $paddr (out of $host_if)"
	else
		USB_RES=FAIL USB_DET="host $host_if $host_addr cannot ping the phone at $paddr (out of $host_if)"
	fi
}

# usb_set mode: heartbeat, switch, let the host re-enumerate, wait for adb.
# 1 if adb is gone (before the switch: nothing sent).
usb_set() {
	usb_hb || return 1
	USB_CHANGED=1
	doha_sh svc usb setFunctions "$1" > /dev/null 2>&1
	sleep "${USB_SETTLE:-6}"
	doha_wait_adb "${USB_ADB_WAIT:-40}"
}
# usb_mode mode: one mode, one result line. 1 = adb lost (stop switching).
usb_mode() {
	local mode=$1 pid res=PASS det='' fails='' notes='' r dp others
	pid=$(usb_pid "$mode")
	if ! usb_set "$mode"; then
		doha_fail "$mode: adb did not come back after setFunctions $mode: no further mode is switched"; return 1
	fi
	if usb_wait "${USB_ENUM_WAIT:-20}" usb_listed "$pid"; then dp=$(usb_dev "$pid"); notes="host lists $USB_VID:$pid with serial $DOHA_S"
	else dp=''; others=$(usb_others "$pid"); fails="host does not list $USB_VID:$pid with serial $DOHA_S${others:+ (other $USB_VID:$pid devices: $others, not this phone)}"; fi
	case $mode in
	mtp)
		usb_mtp_reachable "$dp"; r=$?
		case $r in
		0) notes="$notes; this phone's MTP device listed by the host" ;;
		3) fails="${fails:+$fails; }host lists an MTP device, but not this phone (no entry with $DOHA_S or its bus/device number)" ;;
		1) fails="${fails:+$fails; }host tools do not list the MTP device" ;;
		2) [ -n "$fails" ] || res=INCONCLUSIVE
			det="no MTP tool on host (need jmtpfs, or gio with gvfs-mtp): MTP reachability not checked; USB enumeration is the only evidence" ;;
		esac ;;
	ncm|rndis)
		if [ -z "$dp" ]; then :
		else
			if [ "$mode" = ncm ]; then usb_net_check '^ncm[0-9]+$' "$dp"; else usb_net_check '^(usb|rndis)[0-9]+$' "$dp"; fi
			case $USB_RES in
			PASS) notes="$notes; $USB_DET" ;;
			FAIL) fails="${fails:+$fails; }$USB_DET" ;;
			INCONCLUSIVE) res=INCONCLUSIVE det=$USB_DET ;;
			esac
		fi ;;
	esac
	if [ -n "$fails" ]; then doha_fail "$mode: $fails${notes:+ ($notes)}"
	elif [ "$res" = INCONCLUSIVE ]; then doha_inc "$mode: $notes; $det"
	else doha_pass "$mode: $notes"; fi
	return 0
}

# usb_need: seconds the bring-up timer must have left (worst case + 300 s).
usb_need() {
	local per t
	per=$(( ${USB_SETTLE:-6} + ${USB_ADB_WAIT:-40} + ${USB_ENUM_WAIT:-20} + ${USB_NET_WAIT:-25} + 10 ))
	t=$(( 4 * per + 5 + ${USB_SETTLE:-6} + ${USB_ADB_WAIT:-40} + ${USB_RESTORE_WINDOW:-30} + WD_SECS + ${USB_WD_GRACE:-60} + ${USB_ENUM_WAIT:-20} + 120 + 300 ))
	[ "$t" -lt "${USB_MIN_LEFT:-900}" ] && t=${USB_MIN_LEFT:-900}
	echo "$t"
}
# usb_refuse: the checks of rule 1; prints REFUSED and returns 2.
usb_refuse() {
	local uid dev kern tmo up left need
	uid=$(doha_sh_out id -u) || { echo "REFUSED: adb shell failed"; return 2; }
	[ "$uid" = 0 ] || { echo "REFUSED: adb is not root (uid ${uid:-?}); run 'adb root' first (needed for the adbd-restart survival probe), this script does not"; return 2; }
	dev=$(doha_sh_out getprop ro.product.device) && kern=$(doha_sh_out uname -r) || { echo "REFUSED: adb shell failed"; return 2; }
	case $kern in 4.14*|'') echo "REFUSED: not the mainline image (kernel '${kern:-unreadable}'); the USB ids checked are the mainline image's own"; return 2 ;; esac
	[ "$dev" = "$MAINLINE_DEV" ] || { echo "REFUSED: not the mainline image (ro.product.device '$dev', want $MAINLINE_DEV)"; return 2; }
	tmo=$(doha_sh_out 'cat /proc/cmdline' | tr ' ' '\n' | sed -n 's/^androidboot.doha.timeout=//p')
	up=$(doha_sh_out 'cat /proc/uptime' | awk '{ print int($1) }')
	case $tmo$up in ''|*[!0-9]*) echo "REFUSED: no androidboot.doha.timeout (or no uptime) readable: without the bring-up timer a mode that drops adb and outlives the watchdog is stuck until a replug"; return 2 ;; esac
	[ "$(doha_sh_out getprop init.svc.doha_timeout)" = running ] && [ "$(doha_sh_out getprop debug.doha.timeout_stop)" != 1 ] || { echo "REFUSED: the bring-up timer is not running (init.svc.doha_timeout not 'running', or debug.doha.timeout_stop is 1): a stopped timer is no last net"; return 2; }
	[ -n "$tmo" ] && [ -n "$up" ] || { echo "REFUSED: no androidboot.doha.timeout (or no uptime) readable: no bring-up timer as the last net"; return 2; }
	left=$((tmo - up)); need=$(usb_need)
	[ "$left" -ge "$need" ] || { echo "REFUSED: bring-up timer has $left s left (< $need s: this run's worst case + 300 s, at least ${USB_MIN_LEFT:-900}); it must outlast the run as the last net"; return 2; }
	echo "note: bring-up timer $left s left (need $need s)"
	return 0
}

usb_run() {
	local run=${1:-} m t pr
	case $WD_SECS in ''|*[!0-9]*|?????????*|0|0?*) echo "REFUSED: USB_WD_SECS='$WD_SECS' is not a number of 1..99999999 (the phone shell is 32-bit, #256); nothing was touched"; return 2 ;; esac
	doha_guard || return 2
	if [ -n "$run" ]; then
		t=$(doha_logdir "$run") || return 2
		exec > >(tee "$t/usb-host.txt") 2>&1
	fi
	usb_refuse || return 2
	usb_read_orig || { echo "REFUSED: adb failed reading the current functions"; return 2; }
	USB_TMP=$(mktemp -d) || return 2
	trap usb_restore EXIT
	trap 'usb_sig 130' INT
	trap 'usb_sig 143' TERM
	trap 'usb_sig 129' HUP
	trap 'usb_sig 131' QUIT
	usb_wd_start; pr=$?
	case $pr in
	0) echo "note: phone-side watchdog: init service doha_usb_wd"
		echo "note: phone-side watchdog running (restores '$USB_RESTORE' after $WD_SECS s without a heartbeat) and it outlived an adbd restart" ;;
	1) echo "REFUSED: the init service doha_usb_wd did not survive an adbd restart (not expected: it has its own cgroup; see $(usb_wd_log)); no USB switch done"
		USB_WD=0; usb_tmp_rm; return 2 ;;
	4) echo "REFUSED: image lacks $WDSVC (the init service doha_usb_wd of PR 777, the only watchdog this script uses; no setsid fallback, it dies with adbd's cgroup); flash an image with 777, no USB switch done"; usb_tmp_rm; return 2 ;;
	2) echo "REFUSED: could not start the phone-side watchdog; no USB switch done"; usb_tmp_rm; return 2 ;;
	*) echo "REFUSED: adb did not come back after the survival probe's adbd restart; no USB switch done (the watchdog only re-applies '$USB_RESTORE', the current functions)"; USB_WD=0; usb_tmp_rm; return 2 ;;
	esac
	echo "limits: checks host enumeration (this phone's serial), MTP listing and (ncm/rndis) host address plus ping only; no file copy, no tether data, no host network changes."
	if usb_listed 4ee7; then doha_pass "baseline: host lists $USB_VID:4ee7 (adb only) with serial $DOHA_S"
	else echo "note: host does not list $USB_VID:4ee7 with serial $DOHA_S at start (phone not in adb-only mode)"; fi
	for m in mtp ptp rndis ncm; do usb_mode "$m" || break; done
	usb_restore
	usb_tmp_rm
	usb_end
}
usb_end() {
	echo "usb-host-check: $DOHA_PASS passed, $DOHA_FAIL failed, $DOHA_SKIP skipped, $USB_INC inconclusive"
	[ "$DOHA_FAIL" = 0 ] || return 1
	[ "$USB_INC" = 0 ] || return 3
	return 0
}

# ---- selftest ---------------------------------------------------------------
# Fake phone and host, state files in the fake dir:
#  mode (current functions), orig (getFunctions output), prop, uid, dev, kern,
#  cmdline, uptime; dropon=<mode> (adb dies when that mode is set), revive=<s>
#  (adb comes back after that many s, the watchdog having restored its value;
#  without it adb stays dead), wddies (the watchdog dies with the adbd
#  restart), wdnostart, nosvc (the image lacks the init service doha_usb_wd), nomtp, othermtp, noaddr, nopingnet, noenum (the phone's
#  USB id does not change), otherdev (a second 18d1:4ee2 device, other serial).
#  Fake sysfs: sys/devices/usb1/1-3 (this phone), sys/class/net/enx0a1b.
usb_fake() {
	local d=$1; mkdir -p "$d/bin"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
dead() { [ -e "$d/dead" ]; }
# adb back after the revive time: the watchdog restored its value
if [ -e "$d/dead" ] && [ "$(cat "$d/dead")" != forever ] && [ "$(date +%s)" -ge "$(cat "$d/dead")" ]; then
	rm -f "$d/dead"
	if [ "$(cat "$d/wdstate" 2>/dev/null)" = alive ]; then cat "$d/wdrestore" > "$d/mode"; printf 'fire\ndone\n' >> "$d/wdlog"; echo fired > "$d/wdstate"; fi
fi
sysmode() {
	local b p dv=$d/sys/devices/usb1/1-3
	b=$(tr , '\n' < "$d/mode" | grep -vx adb | head -n 1)
	case ${b:-none} in none) p=4ee7 ;; mtp) p=4ee2 ;; ptp) p=4ee6 ;; rndis) p=4ee4 ;; ncm) p=4eeb ;; *) p=0000 ;; esac
	[ -e "$d/noenum" ] || echo $p > "$dv/idProduct"
	rm -rf "$d/sys/class/net/enx0a1b"
	case $b in ncm|rndis) mkdir -p "$d/sys/class/net/enx0a1b"; ln -s "$dv/1-3:1.0" "$d/sys/class/net/enx0a1b/device" ;; esac
}
[ "$1" = -s ] && shift 2
case $1 in
fakeinit) sysmode; exit 0 ;;
devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' TESTUNIT01; exit 0 ;;
get-state) dead && { echo "error: device offline" >&2; exit 1; }; echo device; exit 0 ;;
push) dead && { echo "error: closed" >&2; exit 1; }; cp "$2" "$d/pushed"; exit 0 ;;
shell) shift ;;
*) exit 0 ;;
esac
if dead; then echo "error: device offline"; echo "error: device offline" >&2; exit 1; fi
# the command goes to a real shell syntax check (the phone's sh would reject it)
if ! sh -n -c "$*" 2> /dev/null; then echo "sh: syntax error" >&2; echo "$*" >> "$d/syntaxerr"; exit 2; fi
c="$*"; case $c in *"; echo DOHA_EOT") c=${c%"; echo DOHA_EOT"}; trap 'echo DOHA_EOT' EXIT ;; esac
case "$c" in
"id -u") cat "$d/uid" ;;
"getprop ro.product.device") cat "$d/dev" ;;
"uname -r") cat "$d/kern" ;;
"cat /proc/cmdline") cat "$d/cmdline" ;;
"cat /proc/uptime") cat "$d/uptime" ;;
"timeout -k 1 5 svc usb getFunctions") echo b >> "$d/bounded"; if [ -e "$d/orig" ]; then cat "$d/orig"; fi ;;
"svc usb getFunctions") if [ -e "$d/orig" ]; then cat "$d/orig"; fi ;;
"getprop init.svc.doha_timeout") cat "$d/svc_timeout" ;;
"getprop debug.doha.timeout_stop") cat "$d/tstop" 2>/dev/null ;;
"getprop sys.usb.config") cat "$d/prop" 2>/dev/null ;;
"setprop ctl.restart adbd") echo restart >> "$d/probe"; [ -e "$d/wddies" ] && echo dead > "$d/wdstate" ;;
"if [ -e /vendor/bin/doha_usb_wd.sh ]; then echo yes; else echo no; fi") if [ -e "$d/wdsvc" ]; then echo yes; else echo no; fi ;;
"setprop vendor.doha.usb_wd.cancel 0 && "*)
	echo "$c" >> "$d/wdsvclog"; : > "$d/wdlog"
	sed -n 's/.*usb_wd\.restore \([^ ]*\) .*/\1/p' <<< "$c" > "$d/wdrestore"; sed -n 's/.*usb_wd\.secs \([^ ]*\) .*/\1/p' <<< "$c" > "$d/wdsecs"
	[ -e "$d/wdnostart" ] || { echo alive > "$d/wdstate"; echo start >> "$d/wdlog"; } ;;
"getprop init.svc.doha_usb_wd") if [ "$(cat "$d/wdstate" 2>/dev/null)" = alive ]; then echo running; else echo stopped; fi ;;
"setprop vendor.doha.usb_wd.hb "*) echo hb >> "$d/hbs" ;;
"setprop vendor.doha.usb_wd.cancel 1") [ "$(cat "$d/wdstate" 2>/dev/null)" = alive ] && { echo cancelled > "$d/wdstate"; echo cancelled >> "$d/wdlog"; } ;;
"getprop vendor.doha.usb_wd.state") case $(cat "$d/wdstate" 2>/dev/null) in alive) echo running ;; cancelled) echo cancelled ;; fired) echo done-fired ;; esac ;;
"dmesg | grep 'doha_usb_wd:' | tail -n 20") sed 's/^/doha_usb_wd: /' "$d/wdlog" ;;
"setprop ctl.stop doha_usb_wd") echo stop >> "$d/wdsvclog" ;;
"svc usb setFunctions "*) m=${c##* }; echo "$m" > "$d/mode"; sysmode
	if [ -e "$d/dropon" ] && [ "$(cat "$d/dropon")" = "$m" ]; then
		if [ -e "$d/revive" ]; then echo $(( $(date +%s) + $(cat "$d/revive") )) > "$d/dead"; else echo forever > "$d/dead"; fi
	fi ;;
true) : ;;
"ip -4 -br addr") echo "lo UNKNOWN 127.0.0.1/8"
	case $(cat "$d/mode") in ncm*) echo "ncm0 UP 192.168.42.129/24" ;; rndis*) echo "usb0 UP 192.168.42.129/24" ;; esac ;;
esac
exit 0
FAKE
	cat > "$d/bin/gio" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")")
case $(cat "$d/mode") in mtp*) [ -e "$d/nomtp" ] && exit 0
	if [ -e "$d/othermtp" ]; then echo "Mount(0): Pixel 7 -> mtp://Google_Pixel_7_ABC123/"
	else echo "Mount(0): moto g(8) plus -> mtp://motorola_moto_g_8_plus_TESTUNIT01/"; fi ;; esac
exit 0
FAKE
	cat > "$d/bin/ip" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")")
[ "$*" = "-4 -br addr show dev enx0a1b" ] && [ -d "$d/sys/class/net/enx0a1b" ] && [ ! -e "$d/noaddr" ] && echo "enx0a1b UP 192.168.42.10/24"
exit 0
FAKE
	cat > "$d/bin/ping" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/pings"
[ -e "$d/nopingnet" ] && exit 1
case " $* " in *" -I enx0a1b "*) exit 0 ;; esac; exit 1
FAKE
	chmod +x "$d/bin/"*
}
# usb_wd_selftest <doha_usb_wd.sh>: runs the service script on the host
usb_wd_selftest() {
	local w=$1 p=$t/wdp pid i
	mkdir -p "$p/bin"
	printf '#!/bin/sh\ncat "%s/props/$1" 2>/dev/null\n' "$p" > "$p/bin/getprop"
	cat > "$p/bin/setprop" <<FAKE
#!/bin/sh
printf '%s' "\$2" > "$p/props/\$1"; echo "\$1=\$2" >> "$p/setlog"
[ "\$1" = vendor.usb.config ] && [ "\$2" = none ] && [ -e "$p/hungafternone" ] && printf hung > "$p/props/vendor.doha.usb.unbind"
[ "\$1" = vendor.usb.config ] && [ -n "\$2" ] && [ ! -e "$p/stuck" ] && printf '%s' "\$2" > "$p/props/sys.usb.state"
exit 0
FAKE
	chmod +x "$p/bin/"*
	doha_expect wdp_syntax "$(sh -n "$w" 2>&1 | wc -l)" 0
	# wdp [prop=value...]: fresh props, script in the background ($pid)
	wdp() {
		local a; rm -rf "$p/props" "$p/setlog" "$p/kmsg" "$p/stuck" "$p/hungafternone"; mkdir -p "$p/props"
		for a in "$@"; do case $a in stuck) touch "$p/stuck" ;; hungafternone) touch "$p/hungafternone" ;; unbind=*) printf '%s' "${a#*=}" > "$p/props/vendor.doha.usb.unbind" ;; *) printf '%s' "${a#*=}" > "$p/props/vendor.doha.usb_wd.${a%%=*}" ;; esac; done
		PATH=$p/bin:$PATH DOHA_USB_KMSG=$p/kmsg DOHA_USB_WD_TICK=0.1 DOHA_USB_WD_SETTLE=1 sh "$w" & pid=$!
	}
	cfgs() { grep '^vendor.usb.config=' "$p/setlog" 2> /dev/null | cut -d= -f2 | tr '\n' ' '; }
	st() { cat "$p/props/vendor.doha.usb_wd.state" 2> /dev/null; }
	wdp restore=mtp,adb secs=3 hb=1; wait "$pid"
	doha_expect wdp_fires "$(cfgs):$(st)" " none ffsmtp,adb :done-fired"
	doha_expect wdp_logs "$(grep -c 'fire: no heartbeat' "$p/kmsg"):$(grep -c 'restored ffsmtp,adb' "$p/kmsg")" 1:1
	for i in "none:adb" "ptp:ffsptp,adb" "adb,ncm:ncm,adb" "rndis,adb:rndis,adb" "adb:adb" "x;reboot:adb" ":adb"; do
		wdp "restore=${i%%:*}" secs=0; wait "$pid"
		doha_expect "wdp_map_${i%%:*}" "$(cfgs)" " none ${i#*:} "
	done
	wdp restore=mtp secs=x; sleep 0.5; printf 1 > "$p/props/vendor.doha.usb_wd.cancel"; wait "$pid"
	doha_expect wdp_bad_secs_default "$(cfgs):$(st)" ":cancelled"
	wdp restore=mtp secs=3 hb=1; for i in $(seq 1 15); do printf '%s' "$i" > "$p/props/vendor.doha.usb_wd.hb"; sleep 0.1; done
	printf 1 > "$p/props/vendor.doha.usb_wd.cancel"; wait "$pid"
	doha_expect wdp_heartbeat_holds "$(cfgs):$(st)" ":cancelled"
	wdp restore=mtp secs=0 unbind=hung; wait "$pid"
	doha_expect wdp_unbind_hung "$(cfgs):$(st):$(grep -c 'unbind=hung' "$p/kmsg")" ":hung-return:1"
	# unbind turns hung only after the wd's own "none" (PR 729): no config set after it
	wdp restore=mtp secs=0 hungafternone; wait "$pid"
	doha_expect wdp_hung_after_none "$(cfgs):$(st):$(grep -c 'unbind=hung' "$p/kmsg")" " none :hung-return:1"
	for i in 08:08 123456789:123456789 -5:-5 1x:1x; do
		wdp restore=mtp "secs=${i%%:*}" hb=1; sleep 0.5; printf 1 > "$p/props/vendor.doha.usb_wd.cancel"; wait "$pid"
		doha_expect "wdp_secs_bad_${i%%:*}" "$(cfgs):$(st):$(grep -c "bad secs '${i#*:}': using the default 180" "$p/kmsg"):$(grep -c 'start secs=180' "$p/kmsg")" ":cancelled:1:1"
	done
	wdp restore=mtp secs=00000003 hb=1; sleep 0.5; printf 1 > "$p/props/vendor.doha.usb_wd.cancel"; wait "$pid"
	doha_expect wdp_secs_leading_zero_default "$(grep -c 'bad secs' "$p/kmsg")" 1
	wdp restore=mtp secs=99999999 hb=1; sleep 0.5; printf 1 > "$p/props/vendor.doha.usb_wd.cancel"; wait "$pid"
	doha_expect wdp_secs_8_digits_ok "$(grep -c 'bad secs' "$p/kmsg"):$(grep -c 'start secs=99999999' "$p/kmsg")" 0:1
	wdp restore=mtp secs=0 unbind=done; wait "$pid"
	doha_expect wdp_unbind_done "$(cfgs):$(st)" " none ffsmtp,adb :done-fired"
	wdp restore=mtp secs=3 hb=1 stuck; wait "$pid"
	doha_expect wdp_retry "$(cfgs):$(grep -c '^doha_usb_wd: retry' "$p/kmsg"):$(st)" " none ffsmtp,adb  none ffsmtp,adb :1:done-fired"
}
usb_selftest() {
	local t out rc f pid i t0 el; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0
	doha_watchdog 600
	usb_fake "$t"; mkdir -p "$t/gvfs"; touch "$t/gvfs/mtp.mount"
	# reset [state...]: fresh fake phone (mainline, root, timer 5000 s at
	# uptime 100, adb only); words: name (touch) or name=value.
	reset() {
		local f
		for f in syntaxerr tstop log mode orig prop dead dropon revive wddies wdnostart wdstate wdlog wdrestore wdsvclog hbs probe pings pushed nomtp othermtp noaddr nopingnet noenum bounded; do rm -f "${t:?}/$f"; done
		rm -rf "$t/sys"; mkdir -p "$t/sys/devices/usb1/1-3/1-3:1.0" "$t/sys/bus/usb/devices" "$t/sys/class/net"
		ln -s ../../../devices/usb1/1-3 "$t/sys/bus/usb/devices/1-3"
		printf '18d1\n' > "$t/sys/devices/usb1/1-3/idVendor"; echo TESTUNIT01 > "$t/sys/devices/usb1/1-3/serial"
		echo 1 > "$t/sys/devices/usb1/1-3/busnum"; echo 7 > "$t/sys/devices/usb1/1-3/devnum"
		: > "$t/wdsvc"; echo none > "$t/mode"; echo 0 > "$t/uid"; echo $MAINLINE_DEV > "$t/dev"; echo 7.1.0-doha > "$t/kern"
		echo running > "$t/svc_timeout"; echo "console=ttyMSM0 androidboot.doha.timeout=5000 quiet" > "$t/cmdline"; echo "100.00 50.00" > "$t/uptime"
		USB_HIDE=''
		for f in "$@"; do case $f in
			notool) USB_HIDE=gio,jmtpfs ;;
			nosvc) rm -f "$t/wdsvc" ;;
			otherdev) mkdir -p "$t/sys/devices/usb1/1-4"; ln -s ../../../devices/usb1/1-4 "$t/sys/bus/usb/devices/1-4"
				echo 18d1 > "$t/sys/devices/usb1/1-4/idVendor"; echo 4ee2 > "$t/sys/devices/usb1/1-4/idProduct"; echo OTHERPIXEL > "$t/sys/devices/usb1/1-4/serial" ;;
			orig=*) echo "${f#orig=}" > "$t/orig"; echo "${f#orig=}" > "$t/mode" ;;
			*=*) echo "${f#*=}" > "$t/${f%%=*}" ;;
			*) touch "$t/$f" ;;
		esac; done
		PATH=$t/bin:$PATH adb fakeinit
	}
	# go [state...]: run `bash $0 run` against the fakes (a separate process:
	# traps, EXIT and doha_int_default as in a real run).
	fenv() {
		env -u S -u SERIAL -u DOHA_SERIAL -u ANDROID_SERIAL PATH="$t/bin:$PATH" USB_SYSFS="$t/sys" USB_GVFS_MOUNTS="$t/gvfs" USB_HIDE="$USB_HIDE" \
			USB_SETTLE="${SETTLE:-0}" USB_ENUM_WAIT=2 USB_NET_WAIT=2 USB_ADB_WAIT=2 USB_RESTORE_WINDOW=1 USB_WD_SECS=3 USB_WD_GRACE=2 \
			DOHA_POLL=0.2 DOHA_ROOT_SLEEP=0 DOHA_PROBE_SLEEP=0 "$@"
	}
	# bg: fenv in the background as its own process ($! is the script's pid:
	# the subshell execs env, env execs bash)
	bg() { ( exec env -u S -u SERIAL -u DOHA_SERIAL -u ANDROID_SERIAL PATH="$t/bin:$PATH" USB_SYSFS="$t/sys" USB_GVFS_MOUNTS="$t/gvfs" USB_HIDE="$USB_HIDE" \
			USB_SETTLE="$1" USB_ENUM_WAIT=2 USB_NET_WAIT=2 USB_ADB_WAIT=2 USB_RESTORE_WINDOW=1 USB_WD_SECS=3 USB_WD_GRACE=2 \
			DOHA_POLL=0.2 DOHA_ROOT_SLEEP=0 DOHA_PROBE_SLEEP=0 bash "$0" run > "$t/sigout" 2>&1 < /dev/null ) & pid=$!; }
	go() { reset "$@"; out=$(fenv bash "$0" run 2>&1 < /dev/null); rc=$?; }
	has() { grep -c -- "$1" <<< "$out"; }
	sent() { grep -c "shell svc usb setFunctions $1\$" "$t/log"; }

	# 1: all pass; watchdog and probe before the first switch; ping out of the phone's iface
	go; doha_expect pass_rc "$rc" 0
	doha_expect pass_mtp "$(has '^PASS mtp: host lists 18d1:4ee2 with serial TESTUNIT01')" 1
	doha_expect pass_ptp "$(has '^PASS ptp:')" 1
	doha_expect pass_ncm_ping "$(has '^PASS ncm:.*enx0a1b.*pings the phone at 192.168.42.129')" 1
	doha_expect pass_ping_bound "$(grep -c -- '-I enx0a1b' "$t/pings")" "$(grep -c . "$t/pings")"
	doha_expect pass_restore "$(has '^PASS restore: ')" 2
	doha_expect pass_ends_with_none "$(cat "$t/mode")" none
	doha_expect pass_wd_cancelled "$(cat "$t/wdstate")" cancelled
	doha_expect pass_probe_before_switch "$(grep -n -e 'ctl.restart adbd' -e 'setFunctions mtp$' "$t/log" | head -n 1 | grep -c ctl.restart)" 1
	doha_expect pass_hb_per_switch "$([ "$(grep -c . "$t/hbs")" -ge 5 ] && echo y)" y
	# 2: MTP
	go nomtp; doha_expect nomtp_rc "$rc" 1
	doha_expect nomtp_fail "$(has '^FAIL mtp:.*MTP device')" 1
	doha_expect nomtp_others_pass "$(has '^PASS ptp:')" 1
	go notool; doha_expect notool_rc "$rc" 3
	doha_expect notool_inc "$(has '^INCONCLUSIVE mtp: host lists 18d1:4ee2.*no MTP tool on host')" 1
	doha_expect notool_not_fail "$(has '^FAIL')" 0
	go othermtp; doha_expect othermtp_rc "$rc" 1
	doha_expect othermtp_fail "$(has '^FAIL mtp:.*not this phone')" 1
	# 2b: another Google-id device with 4ee2 while this phone does not enumerate
	go otherdev noenum; doha_expect otherdev_rc "$rc" 1
	doha_expect otherdev_mtp_fail "$(has '^FAIL mtp: host does not list 18d1:4ee2 with serial TESTUNIT01 (other 18d1:4ee2 devices: OTHERPIXEL')" 1
	doha_expect otherdev_no_pass "$(has '^PASS mtp')" 0
	# 3: restore value
	go orig=ptp; doha_expect orig_rc "$rc" 0
	doha_expect orig_logged "$(has "current functions 'ptp'.*restore 'ptp'")" 1
	doha_expect orig_restored "$(cat "$t/mode")" ptp
	doha_expect orig_restore_pass "$(has '^PASS restore: host lists 18d1:4ee6')" 1
	doha_expect orig_wd_value "$(cat "$t/wdrestore")" ptp
	go orig=mtp,adb; doha_expect origadb_restored "$(cat "$t/mode")" mtp,adb
	go; doha_expect none_logged "$(has 'could not read the current functions')" 1
	# the post-restore read is bounded on the phone (timeout 5 s) and falls back to sys.usb.config
	go orig=ptp; doha_expect restore_read_bounded "$(wc -l < "$t/bounded")" 1
	go "orig=" prop=ptp; doha_expect restore_read_fallback "$(has "current functions 'ptp' (via getprop sys.usb.config)"):$(cat "$t/mode")" 1:ptp
	go "orig=usage: svc usb setFunctions"; doha_expect garbage_restores_none "$(cat "$t/mode")" none
	doha_expect garbage_noted "$(has 'not a function list; ignored')" 1
	doha_expect garbage_not_sent "$(grep -c 'setFunctions usage' "$t/log")" 0
	# 4: network
	go noaddr; doha_expect noaddr_rc "$rc" 3
	doha_expect noaddr_ncm "$(has '^INCONCLUSIVE ncm:.*enx0a1b (on this phone) has no IPv4 address')" 1
	doha_expect noaddr_not_fail "$(has '^FAIL')" 0
	go nopingnet; doha_expect noping_rc "$rc" 1
	doha_expect noping_fail "$(has '^FAIL ncm:.*cannot ping')" 1
	# 5: refusals, nothing switched
	for f in "uid=2000:adb is not root" "kern=4.14.357-lineage:not the mainline image" "dev=amogus_doha:ro.product.device 'amogus_doha'" \
		"cmdline=console=ttyMSM0:no androidboot.doha.timeout" "uptime=4500.0 1.0:bring-up timer has 500 s left" \
		"svc_timeout=stopped:bring-up timer is not running" "tstop=1:bring-up timer is not running" "wddies:the init service doha_usb_wd did not survive" "wdnostart:could not start the phone-side watchdog" \
		"nosvc:image lacks /vendor/bin/doha_usb_wd.sh.*no setsid fallback"; do
		go ${f%%:*}
		doha_expect "refused ${f%%:*}" "$rc:$(has "REFUSED: .*${f#*:}"):$(grep -c 'setFunctions' "$t/log")" "2:1:0"
	done
	# 6: adb drops after the mtp switch and never comes back: no further
	# switch, no restore over the dead link, FAIL (not a hang)
	t0=$(date +%s); go dropon=mtp; el=$(( $(date +%s) - t0 ))
	doha_expect drop_rc "$rc" 1
	doha_expect drop_mtp_fail "$(has '^FAIL mtp: adb did not come back')" 1
	doha_expect drop_no_more_switches "$(sent ptp)$(sent rndis)$(sent ncm)$(sent none)" 0000
	doha_expect drop_nothing_over_dead_link "$(has 'adb is down before the restore: nothing sent')" 1
	doha_expect drop_restore_fail "$(has '^FAIL restore: adb does NOT answer')" 1
	doha_expect drop_bounded "$([ "$el" -lt 40 ] && echo y)" y
	# 7: adb drops after ptp, the phone-side watchdog restores (fake: adb back
	# after 3 s with the watchdog's value)
	go dropon=ptp revive=4; doha_expect wdfire_rc "$rc" 1
	doha_expect wdfire_ptp_fail "$(has '^FAIL ptp: adb did not come back')" 1
	doha_expect wdfire_mtp_pass "$(has '^PASS mtp:')" 1
	doha_expect wdfire_no_more "$(sent rndis)$(sent ncm)" 00
	doha_expect wdfire_restore_pass "$(has '^PASS restore: adb answers after the phone-side watchdog')" 1
	doha_expect wdfire_mode "$(cat "$t/mode")" none
	doha_expect wdfire_logged "$(has 'watchdog fired during the run')" 1
	# 7b: the init service path
	go; doha_expect svc_rc "$rc" 0
	doha_expect svc_noted "$(has 'phone-side watchdog: init service doha_usb_wd')" 1
	doha_expect svc_no_setsid_no_push "$(grep -c "setsid sh" "$t/log"):$([ -e "$t/pushed" ] && echo pushed)" 0:
	doha_expect svc_started_once "$(grep -c 'setprop ctl.start doha_usb_wd$' "$t/wdsvclog")" 1
	doha_expect svc_args "$(cat "$t/wdrestore"):$(cat "$t/wdsecs")" none:3
	doha_expect svc_probe_before_switch "$(grep -n -e 'ctl.restart adbd' -e 'setFunctions mtp$' "$t/log" | head -n 1 | grep -c ctl.restart)" 1
	doha_expect svc_hb_per_switch "$([ "$(grep -c . "$t/hbs")" -ge 5 ] && echo y)" y
	doha_expect svc_cancelled "$(cat "$t/wdstate"):$(has '^watchdog: state=cancelled')" cancelled:1
	doha_expect svc_not_stopped "$(grep -c stop "$t/wdsvclog")" 0
	doha_expect svc_pass_restore "$(has '^PASS restore: ')" 2
	go orig=ptp; doha_expect svc_orig "$(cat "$t/wdrestore"):$(cat "$t/mode")" ptp:ptp
	go dropon=ptp revive=4; doha_expect svc_wdfire_rc "$rc" 1
	doha_expect svc_wdfire_restore "$(has '^PASS restore: adb answers after the phone-side watchdog')" 1
	doha_expect svc_wdfire_logged "$(has 'watchdog fired during the run'):$(has '^watchdog: state=done-fired')" 1:1
	doha_expect svc_wdfire_mode "$(cat "$t/mode")" none
	go dropon=mtp; doha_expect svc_drop_hint "$(has 'watchdog log: dmesg | grep doha_usb_wd')" 1
	# the product files that make it an init service
	f=$(dirname "$0")/device/motorola/amogus_doha_mainline
	doha_expect svc_product_files "$(grep -c '^service doha_usb_wd /vendor/bin/doha_usb_wd.sh$' "$f/rootdir/init.doha.rc"):$(grep -c 'rootdir/doha_usb_wd.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_usb_wd.sh' "$f/device.mk"):$(grep -c '^/vendor/bin/doha_usb_wd\\.sh .*doha_usb_wd_exec' "$f/sepolicy/vendor/file_contexts"):$(grep -c '^vendor\.doha\.usb_wd\. .*vendor_doha_usb_wd_prop' "$f/sepolicy/vendor/property_contexts")" 1:1:1:1
	# 7c: the service script itself, with fake getprop/setprop (files) and
	# init's copy of vendor.usb.config to sys.usb.state
	usb_wd_selftest "$f/rootdir/doha_usb_wd.sh"
	# 8: signals in a background run (ignored INT/HUP at entry: doha_int_default)
	sigrun() { # signal(s) wait-pattern expected-rc label
		local i
		reset; bg 1
		for i in $(seq 1 100); do grep -q "setFunctions $2\$" "$t/log" 2> /dev/null && break; sleep 0.2; done
		for f in $1; do kill -"$f" "$pid" 2> /dev/null; sleep 0.3; done
		wait "$pid"; rc=$?; out=$(cat "$t/sigout")
		doha_expect "sig_$4_rc" "$rc" "$3"
		doha_expect "sig_$4_restored" "$(cat "$t/mode"):$(has '^PASS restore: adb answers'):$(cat "$t/wdstate")" none:1:cancelled
	}
	sigrun INT mtp 130 int; doha_expect sig_int_no_more "$(sent ptp)" 0
	sigrun TERM ptp 143 term
	sigrun HUP mtp 129 hup
	# a second (and third) signal during the restore cannot abort it
	reset; bg 2
	for i in $(seq 1 100); do grep -q 'setFunctions mtp$' "$t/log" 2> /dev/null && break; sleep 0.2; done
	kill -INT "$pid"
	for i in $(seq 1 100); do grep -q 'setFunctions none$' "$t/log" 2> /dev/null && break; sleep 0.2; done
	kill -INT "$pid"; sleep 0.3; kill -TERM "$pid"; sleep 0.3; kill -HUP "$pid"
	wait "$pid"; rc=$?; out=$(cat "$t/sigout")
	doha_expect sig_double_rc "$rc" 130
	doha_expect sig_double_restored "$(cat "$t/mode"):$(has '^PASS restore: adb answers'):$(cat "$t/wdstate")" none:1:cancelled
	mkdir -p "$t/hb"; printf '#!/bin/sh\necho "$*" >> "%s/hb/calls"\nexit 1\n' "$t" > "$t/hb/adb"; chmod +x "$t/hb/adb"
	for sv in 3000000000 99999999999 0 x 00 060; do
		rm -f "$t/hb/calls"
		USB_WD_SECS=$sv PATH="$t/hb:$PATH" DOHA_LOGS="$t/logs" timeout -k 2 20 bash "$0" run > "$t/hb/out" 2>&1; rc=$?
		doha_expect "host_refuses_wd_secs_$sv" "$rc:$(grep -c REFUSED "$t/hb/out"):$(cat "$t/hb/calls" 2> /dev/null | wc -l)" 2:1:0
	done
	# refusal: other phone attached, and the daily-use serial
	doha_refusal_case usb-host-check.sh "$0" run selftestrun
	rm -rf "${t:?}"; doha_summary "usb-host-check.sh selftest"
}

case ${1:-} in
run) doha_int_default "$@"; usb_run "${2:-}"; exit $? ;;
selftest) doha_int_default "$@"; usb_selftest; exit $? ;;
*) echo "usage: $0 run [runname] | selftest" >&2; exit 2 ;;
esac
