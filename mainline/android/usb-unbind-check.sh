#!/bin/bash
# #254, test step 4 of PR 729 (docs/mainline/ANDROID-USERSPACE.md, USB section):
# does the clean UDC unbind on the HAL "none" step survive a real mode switch?
#
#   usb-unbind-check.sh run <runname> [--force-old-path]
#                                       needs root adb, a mainline image with the
#                                       init service doha_usb_wd (PR 777) and the
#                                       bring-up timer (>= 15 min left), else
#                                       refused (exit 2, nothing changed)
#   usb-unbind-check.sh selftest        fake adb, no phone
#
# Needs the image of 729 (the init.doha.rc action that runs doha_usb_bind.sh
# unbind on vendor.usb.config=none); on an older image the run is refused,
# unless --force-old-path (then it exercises the old path). Also refused on
# anything but the mainline image (ro.product.device amogus_doha_mainline and a
# kernel that is not 4.14), since the 4.14 LineageOS image has no such unbind.
# The trigger is the one a real mode change uses: `svc usb setFunctions mtp`
# makes the HAL set vendor.usb.config=none (its teardown), which is the
# property 729's action waits for.
#
# The restore is the init service doha_usb_wd of PR 777 (own cgroup, outside
# adbd's; inputs vendor.doha.usb_wd.{restore,secs,hb,cancel}, state in
# .state). There is no setsid fallback: an image without
# /vendor/bin/doha_usb_wd.sh, or without a running doha_timeout service (the
# bring-up timer, the last net), is refused (exit 2) before anything is
# changed. Before USB goes off the service is armed (restore adb, secs
# $USB_WD_SECS), checked running (init.svc and .state), adbd is restarted
# once and the service must still run. The phone-side switch script
# heartbeats it after every step; if that script (or init, blocked by a hung
# unbind) stalls, the service restores adb after the silence. After the
# verdict, with adb answering, the service is cancelled; if adb does not
# answer it is left to fire. NOTE: init must process the service's setprop
# while 729's exec is stuck: not proven here, check on the phone.
#
# USB adb drops while the phone is in mtp (no adb function), and the switch makes
# init restart adbd and kill its cgroup, so the host cannot drive it and an adb
# child (setsid or not) dies mid-run (INCONCLUSIVE in p1226-r2). The phone side is
# the test-only init service doha_usb_unbind_test (rootdir/test/doha-test.rc,
# script rootdir/test/doha_usb_unbind_test.sh, installed in keyed builds only; an
# image without it is refused). The host sets vendor.doha.usb_ub.args
# "<hold>,<timeout>", clears vendor.doha.usb_ub.state and the log, and starts it
# with `setprop ctl.start doha_usb_unbind_test`. The service sets mtp, waits, sets
# adb-only back (blank setFunctions; "mtp,adb" is not settable, p1229-1), and logs each step's rc and the UDC/functions/dwc3 state to
# /data/local/tmp/udc-unbind/log.txt, every step line to /dev/kmsg
# ("doha_unbind_test: ...", the same ring as 729's own "doha_usb_bind: unbind done
# (rc N)"), and ends with vendor.doha.usb_ub.state=done (fail: refused its
# arguments). It has no restore of its own: the watchdog is it. Every svc call
# there is `timeout -k 2`, as is every adb call on the host.
# PASS needs: state done; the log's start time not older than the host's; both step
# rcs 0; the mid state shows the switch (UDC not configured or no adb among the
# functions); 729's unbind line (rc 0) in dmesg between the "step mtp begin" and
# "step mtp,adb begin" markers; the dwc3 dmesg count grew; and after the switch back
# the UDC is configured with adb. A wrong state or step rc, a mid state without a
# switch, a failed unbind line or a stale log is a FAIL; a dwc3 count that did not
# grow (or an unreadable one), or no markers in dmesg (ring wrapped), is
# INCONCLUSIVE. A service that never ran (state empty and no log while adb
# answers) is INCONCLUSIVE "service not started", not FAIL.
# The host polls up to DOHA_UNBIND_WAIT s (60) for state done, once, never
# retrying; no return: exit 5 with the host-port hint (the host port may wedge).
# INT/TERM/HUP: a second signal is ignored while the cleanup runs. Before the
# switch started the service is cancelled; after, it is left to restore (or
# cancelled if the log already says done and adb answers).
# One MTP round trip is not part of this (test step 2 covers it).
# Exit: 0 pass, 1 a check failed, 2 refused, 3 inconclusive, 4 refused after
# the watchdog was armed and adb is unreachable (it could not be cancelled and
# will run a restore switch at its deadline), 5 phone did not come back.
# Logs: $DOHA_LOGS/<runname>/usb-unbind/{before,log,after}.txt, verdict.txt
set -u
. "$(dirname "$0")/lib/doha-test.sh"
MIN_LEFT=${MIN_LEFT:-900}
MAINLINE_DEV=amogus_doha_mainline
UBSVC=/vendor/bin/doha_usb_unbind_test.sh UBP=vendor.doha.usb_ub UBN=doha_usb_unbind_test
PHONE_SH=$(dirname "$0")/device/motorola/amogus_doha_mainline/rootdir/test/doha_usb_unbind_test.sh
FORCE=
WAIT=${DOHA_UNBIND_WAIT:-60}
HOLD=${HOLD:-8}
RDIR=/data/local/tmp/udc-unbind
WDSVC=/vendor/bin/doha_usb_wd.sh WDP=vendor.doha.usb_wd
WD_SECS=${USB_WD_SECS:-180}
PHONE_TMO=${PHONE_TMO:-20}
USB_WD=0 PHONE_STARTED=0

# adb wrappers with `timeout -k 2` (lib/doha-test.sh's have no -k: a child that
# ignores TERM keeps a plain timeout open). Defined after the lib, so they win.
doha_adb() { timeout -k 2 "${AT:-60}" adb -s "${DOHA_S:?doha_serial not called}" "$@" < /dev/null; }
doha_sh() {
	local o rc
	o=$(timeout -k 2 "${AT:-30}" adb -s "${DOHA_S:?doha_serial not called}" shell "$@" 2>&1 < /dev/null); rc=$?
	[ -n "$o" ] && printf '%s\n' "$o" | tr -d '\r'
	return $rc
}
doha_sh_out() {
	local o
	o=$(timeout -k 2 "${AT:-30}" adb -s "${DOHA_S:?doha_serial not called}" shell "$*; echo DOHA_EOT" 2> /dev/null < /dev/null | tr -d '\r')
	case $o in DOHA_EOT|*$'\n'DOHA_EOT) ;; *) return 1 ;; esac
	o=${o%DOHA_EOT}; o=${o%$'\n'}
	[ -n "$o" ] && printf '%s\n' "$o"
	return 0
}
doha_root() {
	timeout -k 2 30 adb -s "${DOHA_S:?}" root > /dev/null 2>&1 < /dev/null
	sleep "${DOHA_ROOT_SLEEP:-3}"
	timeout -k 2 60 adb -s "$DOHA_S" wait-for-device < /dev/null || return 2
	doha_wait_adb 30 || return 2
	[ "$(doha_sh id -u)" = 0 ]
}
# the lib's doha_guard runs a bare `adb devices`
usb_guard() {
	doha_serial "${1:-${SERIAL:-}}" || return 2
	if ! timeout -k 2 15 adb devices 2> /dev/null < /dev/null | tr -d '\r' | awk -v s="$DOHA_S" '$1 == s && $2 == "device" { f = 1 } END { exit !f }'; then
		echo "refusing: test unit $DOHA_S is not attached (state 'device'); no other phone is driven" >&2; return 2
	fi
	export ANDROID_SERIAL=$DOHA_S
}

# The phone-side script: the repo file the init service runs (selftest and syntax lint cover it)
phone_script() { cat "$PHONE_SH"; }

# field <file> <line-prefix> <key>: value of key=... on the last line starting with prefix
field() { awk -v p="$2" -v k="$3" '$1 == p { for (i = 2; i <= NF; i++) if (index($i, k "=") == 1) v = substr($i, length(k) + 2) } END { print v }' "$1"; }
# stepc <file> <mode>: rc of `step <mode> rc=N`
stepc() { sed -n "s/^step $2 rc=\\([0-9]*\\)\$/\\1/p" "$1" | tail -n 1; }

# time_left: seconds the bring-up timer has left (timeout - uptime), or "none"
time_left() {
	local tmo up
	tmo=$(doha_sh 'cat /proc/cmdline' | tr ' ' '\n' | sed -n 's/^androidboot.doha.timeout=//p')
	up=$(doha_sh 'cat /proc/uptime' | awk '{ print int($1) }')
	case $tmo in ''|*[!0-9]*) echo none; return ;; esac
	case $up in ''|*[!0-9]*) echo none; return ;; esac
	echo $((tmo - up))
}

# ---- the doha_usb_wd service (PR 777) ----------------------------------------
wd_alive() {
	[ "$(doha_sh_out "getprop init.svc.doha_usb_wd")" = running ] && [ "$(doha_sh_out "getprop $WDP.state")" = running ]
}
# wd_arm: 0 running; 2 not started
wd_arm() {
	local i
	USB_WD=1
	doha_sh_out "setprop $WDP.cancel 0 && setprop $WDP.state '' && setprop $WDP.restore adb && setprop $WDP.secs $WD_SECS && setprop $WDP.hb $(date +%s%N) && setprop ctl.start doha_usb_wd" > /dev/null || return 2
	# ctl.start returns before init has forked the service
	for i in 1 2 3 4 5; do sleep "${DOHA_PROBE_SLEEP:-1}"; wd_alive && return 0; done
	return 2
}
wd_hb() { doha_sh_out "setprop $WDP.hb $(date +%s%N)" > /dev/null; }
# wd_cancel: stop the service and print its log. 1 if adb failed.
wd_cancel() {
	local i l=''
	[ "$USB_WD" = 1 ] || return 0
	doha_sh_out "setprop $WDP.cancel 1" > /dev/null || return 1
	for i in 1 2 3 4 5; do
		l=$(doha_sh_out "getprop $WDP.state") || return 1
		case $l in cancelled|done*|hung-return) break ;; esac
		sleep 1
	done
	[ "$l" = running ] && doha_sh_out "setprop ctl.stop doha_usb_wd" > /dev/null
	l="state=$l"$'\n'$(doha_sh_out "dmesg | grep 'doha_usb_wd:' | tail -n 20") || return 1
	USB_WD=0
	echo "watchdog: $l"
	# state hung-return: the unbind hung, the watchdog did not restore USB and started doha_return (as usb-host-check.sh)
	case $l in *hung-return*) echo "note: the watchdog saw vendor.doha.usb.unbind=hung (UDC unbind stuck), did NOT restore USB and started doha_return: the phone is rebooting to LineageOS" ;; esac
}

# usb_sig <signo>: INT/TERM/HUP. A second signal is ignored while this runs.
usb_sig() {
	trap '' INT TERM HUP QUIT PIPE
	exec >&3 2>&1 # the interrupted command may have had stdout redirected (> /dev/null)
	echo "interrupted (signal $1)"
	if [ "$PHONE_STARTED" != 1 ]; then
		[ "$USB_WD" = 1 ] && { wd_cancel || echo "note: could not cancel the watchdog doha_usb_wd (no switch was started; it restores adb after $WD_SECS s, harmless)"; }
	else
		local out; out=$(AT=5 doha_sh_out "cat $RDIR/log.txt") || out=
		case $out in
		*done) wd_cancel || echo "note: phone script done, could not cancel the watchdog (harmless)" ;;
		*) echo "phone-side script may still be running; the watchdog doha_usb_wd is left armed and restores adb after $WD_SECS s without a heartbeat (dmesg | grep doha_usb_wd); the bring-up timer is the last net" ;;
		esac
	fi
	exit $((128 + $1))
}

run() {
	local tag=$1 force=${2:-} d cnt state dm fin left out part end hostt vd udc funcs dev kern pr vr w
	case $tag in ''|*/*|.*) echo "bad runname '$tag'" >&2; return 2 ;; esac
	if [ "$(doha_sh id -u)" != 0 ]; then
		echo "REFUSED: adb is not root (uid $(doha_sh id -u)); run 'adb root' first, this script does not"; return 2
	fi
	dev=$(doha_sh getprop ro.product.device); kern=$(doha_sh uname -r)
	case $kern in 4.14*|'') echo "REFUSED: not the mainline image (kernel '${kern:-unreadable}'; the 4.14 LineageOS kernel has no UDC unbind to test)"; return 2 ;; esac
	if [ "$dev" != "$MAINLINE_DEV" ]; then
		echo "REFUSED: not the mainline image (ro.product.device '$dev', want $MAINLINE_DEV)"; return 2
	fi
	left=$(time_left)
	if [ "$left" = none ]; then
		echo "REFUSED: no androidboot.doha.timeout (or no uptime) readable: no bring-up timer to return the phone"; return 2
	fi
	if [ "$left" -lt "$MIN_LEFT" ]; then
		echo "REFUSED: bring-up timer has $left s left (< $MIN_LEFT s); a USB switch gone wrong needs it as the net"; return 2
	fi
	if [ "$(doha_sh_out getprop init.svc.doha_timeout)" != running ] || [ "$(doha_sh_out getprop debug.doha.timeout_stop)" = 1 ]; then
		echo "REFUSED: the bring-up timer is not running (init.svc.doha_timeout not 'running', or debug.doha.timeout_stop is 1): a stopped timer is no last net"; return 2
	fi
	w=$(doha_sh_out "if [ -e $WDSVC ]; then echo yes; else echo no; fi") || w=
	if [ "$w" != yes ]; then
		echo "REFUSED: image lacks $WDSVC (the init service doha_usb_wd of PR 777, the only restore this script uses; no setsid fallback); flash an image with 777 and 729, no USB switch done"; return 2
	fi
	w=$(doha_sh_out "if [ -e $UBSVC ]; then echo yes; else echo no; fi") || w=
	if [ "$w" != yes ]; then
		echo "REFUSED: image lacks $UBSVC (the test-only init service $UBN, in keyed test builds only); flash a keyed test build of this tree, no USB switch done"; return 2
	fi
	vd=$(doha_sh 'cat /vendor/etc/init/*.rc /vendor/etc/init/hw/*.rc 2>/dev/null | grep -c "doha_usb_bind.sh unbind"')
	if ! [ "${vd:-0}" -ge 1 ] 2>/dev/null && [ "$force" != --force-old-path ]; then
		echo "REFUSED: image lacks PR 729 unbind trigger (no 'doha_usb_bind.sh unbind' in /vendor/etc/init or init/hw); flash the 729 image, or --force-old-path to test the old path"; return 2
	fi
	FORCE=$force
	d=$DOHA_LOGS/$tag/usb-unbind; mkdir -p "$d"
	{
		echo "-- bring-up timer $left s left"
		if [ "${vd:-0}" -ge 1 ] 2>/dev/null; then echo "-- image has the 729 unbind action"
		else echo "WARN image lacks the 729 unbind action, --force-old-path: this run tests the old path"; fi
	} | tee "$d/before.txt"
	# arm the restore and prove it runs, adbd restart included, before USB goes off
	trap 'usb_sig 2' INT; trap 'usb_sig 15' TERM; trap 'usb_sig 1' HUP
	wd_arm; pr=$?
	if [ $pr != 0 ]; then
		echo "REFUSED: the init service doha_usb_wd did not start (init.svc.doha_usb_wd / $WDP.state not running); no USB switch done"
		wd_cancel > /dev/null 2>&1; return 2
	fi
	echo "-- watchdog doha_usb_wd running (restore adb, $WD_SECS s without heartbeat)"
	AT=5 doha_sh 'setprop ctl.restart adbd' > /dev/null 2>&1
	sleep "${DOHA_PROBE_SLEEP:-1}"
	if ! { doha_wait_adb "${DOHA_ADB_BACK:-30}" && doha_root && wd_hb; }; then
		# the watchdog is armed and would force a none -> adb switch at its deadline:
		# cancel it if adb answers (a short wait first), else say it will run
		if doha_wait_adb "${DOHA_CANCEL_WAIT:-15}" && wd_cancel; then
			echo "REFUSED: adb did not come back as root after the adbd restart; no USB switch done, watchdog doha_usb_wd cancelled"; return 2
		fi
		echo "NO SWITCH DONE BY THIS SCRIPT, BUT the watchdog doha_usb_wd is still armed and adb is unreachable (cancel impossible): it will run a restore switch (vendor.usb.config none -> adb) about $WD_SECS s after its last heartbeat; expect a brief USB drop, then adb again. Do not start another USB test until adb answers"; return 4
	fi
	if ! wd_alive; then
		echo "REFUSED: the init service doha_usb_wd did not survive an adbd restart (not expected: it has its own cgroup); no USB switch done"
		wd_cancel > /dev/null 2>&1; return 2
	fi
	echo "-- watchdog survived an adbd restart"
	hostt=$(doha_sh_out 'date +%s') || hostt=
	case $hostt in ''|*[!0-9]*) echo "REFUSED: cannot read the phone's clock, no USB switch done"; wd_cancel > /dev/null 2>&1; return 2 ;; esac
	wd_hb
	PHONE_STARTED=1
	# the init service runs the phone side (own cgroup: it survives the adbd restart of the switch)
	doha_sh_out "setprop $UBP.state '' && setprop $UBP.args $HOLD,$PHONE_TMO && rm -rf $RDIR && setprop ctl.start $UBN" > /dev/null
	echo "init service $UBN started (mtp, ${HOLD} s, mtp,adb); waiting up to $WAIT s for adb and state done"
	end=$(( $(date +%s) + WAIT )); out= part= cnt=0 state= polls_left=1
	while [ $polls_left = 1 ]; do
	polls_left=0
	while [ "$(date +%s)" -lt "$end" ]; do
		if out=$(AT=5 doha_sh_out "echo state=\$(getprop $UBP.state); cat $RDIR/log.txt 2>/dev/null" 2> /dev/null); then
			state=$(printf '%s\n' "$out" | sed -n 's/^state=//p' | head -n 1)
			out=$(printf '%s\n' "$out" | sed '1d')
			[ -n "$out" ] && part=$out
			[ -z "$state$out" ] && cnt=$((cnt + 1)) || cnt=0
			# adb answers, yet the service left no state and no log: it never ran
			[ $cnt -ge 3 ] && break
			case $state in done|fail) break ;; esac
		fi
		out=; sleep "${DOHA_POLL:-2}"
	done
	if [ $cnt -ge 3 ]; then
		# a slow ctl.start may still run the service (USB then switches): look for up to DOHA_LATE_WAIT s
		# before giving up, and keep the watchdog armed if it did start
		lend=$(( $(date +%s) + ${DOHA_LATE_WAIT:-10} )) late=
		while [ "$(date +%s)" -lt "$lend" ]; do
			late=$(AT=5 doha_sh_out "echo svc=\$(getprop init.svc.$UBN) state=\$(getprop $UBP.state)" 2> /dev/null) || late=
			case $late in *svc=running*|*svc=restarting*|*state=?*) break ;; esac
			late=; sleep "${DOHA_POLL:-2}"
		done
		if [ -n "$late" ]; then
			echo "-- service $UBN started late ($late): watchdog doha_usb_wd stays armed, continuing with the normal wait"
			cnt=0; polls_left=1
		fi
	fi
	done
	if [ $cnt -ge 3 ]; then
		echo "INCONCLUSIVE service not started: adb answers but $UBP.state is empty and there is no log after ctl.start $UBN (is it in this image's doha-test.rc? init.svc.$UBN: $(doha_sh_out "getprop init.svc.$UBN")); nothing was switched"
		wd_cancel || echo "note: could not cancel the watchdog (it restores adb again, harmless)"
		return 3
	fi
	case $state in done|fail) ;; *)
		[ -n "$part" ] && printf '%s\n' "$part" > "$d/log.txt"
		if [ -n "$part" ] && AT=5 doha_sh_out true > /dev/null 2>&1; then
			echo "FAIL phone script did not finish within $WAIT s although adb answers (state '${state:-?}', log: $d/log.txt, last line: $(printf '%s\n' "$part" | tail -n 1)); a step probably hung. The watchdog doha_usb_wd is left armed and restores adb after $WD_SECS s without a heartbeat (dmesg | grep doha_usb_wd); the bring-up timer is the last net"
			return 1
		fi
		echo "FAIL phone did not come back within $WAIT s (no retry). Host port may be wedged: sudo -n /usr/local/sbin/doha83-usb-port reset <bus> (or replug), read pstore; the watchdog doha_usb_wd (left armed) and the bring-up timer finish the return"
		return 5 ;;
	esac
	printf '%s\n' "$out" > "$d/log.txt"
	doha_sh_out 'cat /sys/class/udc/*/state; f=$(timeout -k 1 5 svc usb getFunctions 2>/dev/null | tr -d "\r\n "); [ -n "$f" ] || f=$(getprop sys.usb.state); [ -n "$f" ] || f=$(getprop sys.usb.config); echo "$f"' > "$d/after.txt" 2>&1 || {
		echo "FAIL adb answered the log but not the final state read; the watchdog doha_usb_wd is left armed (restores adb after $WD_SECS s)"; return 5; }
	doha_sh_out "dmesg | grep -e 'doha_unbind_test: step mtp' -e 'doha_usb_bind: .*unbind'" > "$d/dmesg.txt" 2>&1 || : > "$d/dmesg.txt"
	verdict "$d" "$hostt" "$state" | tee "$d/verdict.txt"; vr=${PIPESTATUS[0]}
	wd_cancel || echo "note: could not cancel the watchdog (it restores adb again, harmless)"
	return "$vr"
}

# verdict <dir> <host start epoch on the phone>: prints the checks, returns 0 pass, 1 fail, 3 inconclusive
verdict() {
	local d=$1 hostt=$2 state=${3:-} um fail=0 inc=0 sw st rc1 rc2 mu mf bd md fd udc funcs
	st=$(sed -n 's/^start t=//p' "$d/log.txt" | head -n 1)
	rc1=$(stepc "$d/log.txt" mtp); rc2=$(stepc "$d/log.txt" mtp,adb)
	mu=$(field "$d/log.txt" mid udc); mf=$(field "$d/log.txt" mid funcs)
	bd=$(field "$d/log.txt" before dwc3); md=$(field "$d/log.txt" mid dwc3); fd=$(field "$d/log.txt" final dwc3)
	udc=$(sed -n 1p "$d/after.txt"); funcs=$(sed -n 2p "$d/after.txt")
	echo "before: $(grep '^before' "$d/log.txt")"
	echo "mid:    $(grep '^mid' "$d/log.txt")"
	echo "final:  $(grep '^final' "$d/log.txt")"
	echo "steps: mtp rc=${rc1:-?}, mtp,adb rc=${rc2:-?}  dwc3 dmesg lines: ${bd:-?} -> ${md:-?} -> ${fd:-?}  log start t=${st:-?} (host start $hostt)"
	if [ "$state" = done ]; then echo "PASS $UBP.state done"; else echo "FAIL $UBP.state '${state:-empty}', want done"; fail=1; fi
	case $st in ''|*[!0-9]*) echo "FAIL log has no start time: not from this run"; fail=1 ;;
	*) if [ "$st" -ge "$hostt" ]; then echo "PASS log is from this run (start $st >= $hostt)"; else echo "FAIL log start $st is older than this run ($hostt): stale log, no proof of a switch"; fail=1; fi ;; esac
	if [ "$rc1" = 0 ]; then echo "PASS step mtp rc=0"; else echo "FAIL step mtp rc='${rc1:-missing}', want 0"; fail=1; fi
	if [ "$rc2" = 0 ]; then echo "PASS step mtp,adb rc=0"; else echo "FAIL step mtp,adb rc='${rc2:-missing}', want 0"; fail=1; fi
	if [ -z "$mf$mu" ]; then echo "FAIL no mid state in the log: no proof the switch happened"; fail=1
	else
		# an empty funcs (svc getFunctions timed out) proves nothing: only a
		# non-empty funcs without adb counts; empty funcs needs a udc that changed
		sw=0; [ -n "$mu" ] && [ "$mu" != configured ] && sw=1
		if [ -n "$mf" ]; then case $mf in *adb*) ;; *) sw=1 ;; esac; fi
		if [ $sw = 1 ]; then echo "PASS mid state shows the switch (udc '$mu', funcs '$mf')"
		elif [ -z "$mf" ] && [ "$mu" = configured ]; then echo "INCONCLUSIVE mid state has no funcs (svc getFunctions failed or timed out) and udc still configured: cannot tell whether the switch happened"; inc=1
		else echo "FAIL mid state shows no switch (udc '$mu' configured, funcs '$mf' still has adb)"; fail=1; fi
	fi
	# 729's unbind line between the two step markers, in dmesg's own order (the last pair counts)
	um=$(awk '/doha_unbind_test: step mtp begin/ { p = 1; u = ""; next }
		/doha_unbind_test: step mtp,adb begin/ && p == 1 { p = 2; r = u; next }
		/doha_usb_bind: unbind done \(rc 0\)/ && p == 1 { u = "yes"; next }
		/doha_usb_bind: .*unbind/ && p == 1 { u = "failed" }
		END { if (p == 2) print (r == "" ? "no" : r); else print "nomark" }' "$d/dmesg.txt" 2> /dev/null)
	case $um in
	yes) echo "PASS 729's unbind line (rc 0) is in dmesg between the step markers" ;;
	failed) echo "FAIL dmesg has a failed unbind line between the step markers (doha_usb_bind: UDC unbind FAILED or rc != 0)"; fail=1 ;;
	no) if [ "$FORCE" = --force-old-path ]; then echo "INCONCLUSIVE no unbind line between the step markers (--force-old-path: the old path has none)"; inc=1
		else echo "FAIL no 'doha_usb_bind: unbind done (rc 0)' line in dmesg between the step markers: 729's unbind did not run on the none step"; fail=1; fi ;;
	*) echo "INCONCLUSIVE the step markers are not both in dmesg (ring wrapped or unreadable)"; inc=1 ;;
	esac
	case $bd$fd in *[!0-9]*|'') echo "INCONCLUSIVE dwc3 dmesg counts unreadable ('$bd' -> '$fd')"; inc=1 ;;
	*) if [ "$fd" -gt "$bd" ]; then echo "PASS dwc3 dmesg lines grew ($bd -> $fd)"; else echo "INCONCLUSIVE dwc3 dmesg lines did not grow ($bd -> $fd; the ring may have wrapped, or no switch)"; inc=1; fi ;; esac
	if [ "$udc" = configured ]; then echo "PASS UDC state configured after the switch back"; else echo "FAIL UDC state '$udc' after the switch back, want configured"; fail=1; fi
	case $funcs in *adb*) echo "PASS svc usb getFunctions has adb ($funcs)" ;; *) echo "FAIL svc usb getFunctions '$funcs' has no adb"; fail=1 ;; esac
	if [ $fail = 1 ]; then echo "VERDICT: FAIL"; return 1; fi
	if [ $inc = 1 ]; then echo "VERDICT: INCONCLUSIVE"; return 3; fi
	echo "VERDICT: PASS"
}

selftest() {
	local t rc pid i j n0 t0 el; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0
	mkdir -p "$t/bin" "$t/logs"
	export DOHA_UB_KMSG=$t/kmsg # the phone script's /dev/kmsg, never the host's
	cat > "$t/bin/adb" <<'FAKE'
#!/bin/bash
# fake adb. Files in $FAKE_DIR: uid, cmdline, uptime, rcn (count of 729 rc lines),
# dev, kern, tsvc (init.svc.doha_timeout), tstop, wdsvc (touch: image has doha_usb_wd.sh),
# ubsvc (touch: image has doha_usb_unbind_test.sh), dm (dmesg: ok nomark fail late none), wdnostart, wddies (watchdog dies with the adbd restart), slowrestart / slowcat (sleep),
# mode (back noswitch rc124 nodwc stale slow never hung notstarted statefail), state (udc state after the switch).
echo "adb $*" >> "$FAKE_DIR/calls"
[ "$1" = devices ] && { printf 'List of devices attached\nTESTUNIT01\tdevice\n'; exit 0; }
[ "$1" = -s ] && shift 2
case $1 in
push) echo "$3" > "$FAKE_DIR/pushed"; exit 0 ;;
shell) shift; c="$*" ;;
*) exit 0 ;;
esac
eot=0; case $c in *"; echo DOHA_EOT") eot=1; c=${c%; echo DOHA_EOT} ;; esac
wd() { cat "$FAKE_DIR/wdstate" 2>/dev/null; }
[ -e "$FAKE_DIR/offuntil" ] && [ "$(date +%s)" -lt "$(cat "$FAKE_DIR/offuntil")" ] && exit 1
case $c in
"id -u") cat "$FAKE_DIR/uid" ;;
"cat /proc/cmdline") cat "$FAKE_DIR/cmdline" ;;
"cat /proc/uptime") cat "$FAKE_DIR/uptime" ;;
*"grep -c"*unbind*) cat "$FAKE_DIR/rcn" ;;
"getprop ro.product.device") cat "$FAKE_DIR/dev" ;;
"uname -r") cat "$FAKE_DIR/kern" ;;
"getprop init.svc.doha_timeout") cat "$FAKE_DIR/tsvc" ;;
"getprop debug.doha.timeout_stop") cat "$FAKE_DIR/tstop" 2>/dev/null ;;
"if [ -e /vendor/bin/doha_usb_wd.sh ]; then echo yes; else echo no; fi") if [ -e "$FAKE_DIR/wdsvc" ]; then echo yes; else echo no; fi ;;
"setprop vendor.doha.usb_wd.cancel 0 && "*) echo "$c" >> "$FAKE_DIR/armlog"; echo "$c" > "$FAKE_DIR/arm"
	[ -e "$FAKE_DIR/wdnostart" ] || { echo alive > "$FAKE_DIR/wdstate"; : > "$FAKE_DIR/started_wd"; } ;;
"getprop init.svc.doha_usb_wd") if [ "$(wd)" = alive ]; then echo running; else echo stopped; fi ;;
"getprop vendor.doha.usb_wd.state") case $(wd) in alive) echo running ;; cancelled) echo cancelled ;; hung-return) echo hung-return ;; esac ;;
"setprop vendor.doha.usb_wd.hb "*) echo hb >> "$FAKE_DIR/hbs" ;;
"setprop vendor.doha.usb_wd.cancel 1") : > "$FAKE_DIR/cancelstart"; [ -e "$FAKE_DIR/slowcancel" ] && sleep 1.5; if [ "$(wd)" = alive ]; then if [ -e "$FAKE_DIR/hungret" ]; then echo hung-return > "$FAKE_DIR/wdstate"; else echo cancelled > "$FAKE_DIR/wdstate"; fi; fi; echo cancel >> "$FAKE_DIR/cancels" ;;
"setprop ctl.stop doha_usb_wd") echo stop >> "$FAKE_DIR/cancels" ;;
"dmesg | grep 'doha_usb_wd:' | tail -n 20") echo "doha_usb_wd: log" ;;
"setprop ctl.restart adbd") echo restart >> "$FAKE_DIR/probe"; [ -e "$FAKE_DIR/adbgone" ] && echo $(( $(date +%s) + $(cat "$FAKE_DIR/adbgone") )) > "$FAKE_DIR/offuntil"; [ -e "$FAKE_DIR/slowrestart" ] && sleep 4; [ -e "$FAKE_DIR/wddies" ] && echo dead > "$FAKE_DIR/wdstate" ;;
"date +%s") date +%s ;;
"if [ -e /vendor/bin/doha_usb_unbind_test.sh ]; then echo yes; else echo no; fi") if [ -e "$FAKE_DIR/ubsvc" ]; then echo yes; else echo no; fi ;;
"getprop init.svc.doha_usb_unbind_test") echo stopped ;;
"echo svc=\$(getprop init.svc.doha_usb_unbind_test) state=\$(getprop vendor.doha.usb_ub.state)")
	if [ "$(cat "$FAKE_DIR/mode")" = latestart ] && [ -e "$FAKE_DIR/late1" ]; then : > "$FAKE_DIR/lateseen"; echo "svc=running state="; else : > "$FAKE_DIR/late1"; echo "svc=stopped state="; fi ;;
"setprop vendor.doha.usb_ub.state '' && "*) : > "$FAKE_DIR/started"; echo "$c" >> "$FAKE_DIR/launch"; date +%s > "$FAKE_DIR/launcht" ;;
*"doha_unbind_test: step mtp"*)
	m=$(cat "$FAKE_DIR/dm" 2>/dev/null || echo ok)
	[ "$m" = nomark ] && exit 0
	echo "[  1.0] doha_unbind_test: step mtp begin"
	[ "$m" = ok ] && echo "[  1.1] doha_usb_bind: unbind done (rc 0) after 3 x 100 ms"
	[ "$m" = fail ] && echo "[  1.1] doha_usb_bind: UDC unbind FAILED: UDC still reads 4e00000.usb"
	echo "[  9.0] doha_unbind_test: step mtp,adb begin"
	[ "$m" = late ] && echo "[  9.1] doha_usb_bind: unbind done (rc 0) after 3 x 100 ms" ;;
"echo state=\$(getprop vendor.doha.usb_ub.state); cat /data/local/tmp/udc-unbind/log.txt 2>/dev/null"|"cat /data/local/tmp/udc-unbind/log.txt")
	n=$(cat "$FAKE_DIR/polls" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$FAKE_DIR/polls"
	[ -e "$FAKE_DIR/slowcat" ] && sleep 1.5
	m=$(cat "$FAKE_DIR/mode")
	[ "$m" = never ] && { echo "error: device offline" >&2; exit 1; }
	sl=1; case $c in "cat "*) sl=0 ;; esac
	[ "$m" = latestart ] && { [ -e "$FAKE_DIR/lateseen" ] && m=ok || m=notstarted; }
	[ "$m" = notstarted ] && { [ $sl = 1 ] && echo "state="; [ $eot = 1 ] && echo DOHA_EOT; exit 0; }
	if [ $sl = 1 ]; then case $m in hung) echo state=running ;; statefail) echo state=fail ;; *) echo state=done ;; esac; fi
	[ "$m" = slow ] && [ $n -lt 4 ] && { echo "error: closed" >&2; exit 1; }
	t=$(cat "$FAKE_DIR/launcht"); [ "$m" = stale ] && t=1
	b=10 mi=12 f=14 mu=not-attached mf=mtp r1=0
	[ "$m" = noswitch ] && { mi=10 f=10 mu=configured mf=mtp,adb; }
	[ "$m" = nodwc ] && { mi=10 f=10; }
	[ "$m" = nofuncs ] && { mf=; mu=configured; }
	[ "$m" = nofuncs2 ] && mf=
	[ "$m" = rc124 ] && r1=124
	if [ "$m" = hung ]; then printf 'start t=%s\nbefore udc=configured funcs=mtp,adb dwc3=10\nstep mtp rc=124\n' "$t"
	else printf 'start t=%s\nbefore udc=configured funcs=mtp,adb dwc3=%s\nstep mtp rc=%s\nmid udc=%s funcs=%s dwc3=%s\nstep mtp,adb rc=0\nfinal udc=%s funcs=mtp,adb dwc3=%s\ndone\n' "$t" $b $r1 "$mu" "$mf" $mi "$(cat "$FAKE_DIR/state")" $f; fi ;;
"cat /sys/class/udc/*/state; f="*) cat "$FAKE_DIR/state"; echo "mtp,adb" ;;
*) : ;;
esac
[ $eot = 1 ] && echo DOHA_EOT
exit 0
FAKE
	chmod +x "$t/bin/adb"
	scene() { # mode uid timeout uptime rcn state
		rm -f "${t:?}"/{dm,polls,late1,lateseen,started,launch,pushed,probe,wdstate,arm,armlog,started_wd,hbs,cancels,wdnostart,wddies,slowrestart,slowcat,slowcancel,hungret,cancelstart,tstop,launcht,adbgone,offuntil}; : > "$t/calls"
		echo amogus_doha_mainline > "$t/dev"; echo 7.1.0-doha > "$t/kern"; echo running > "$t/tsvc"; : > "$t/wdsvc"; : > "$t/ubsvc"
		echo "$1" > "$t/mode"; echo "$2" > "$t/uid"; echo "$4 100.0" > "$t/uptime"; echo "$5" > "$t/rcn"; echo "$6" > "$t/state"
		if [ "$3" = none ]; then echo "console=ttyMSM0 quiet" > "$t/cmdline"; else echo "console=ttyMSM0 androidboot.doha.timeout=$3 quiet" > "$t/cmdline"; fi
	}
	bgrun() { # name: background run, $pid is the script itself
		( exec env FAKE_DIR=$t PATH="$t/bin:$PATH" DOHA_LOGS="$t/logs" DOHA_POLL=0.2 DOHA_LATE_WAIT=2 DOHA_UNBIND_WAIT=30 DOHA_ROOT_SLEEP=0 DOHA_PROBE_SLEEP=0 USB_WD_SECS=7 bash "$0" run "$1" > "$t/out" 2>&1 ) & pid=$!
	}
	genv() { FAKE_DIR=$t PATH="$t/bin:$PATH" DOHA_LOGS="$t/logs" DOHA_POLL=0.2 DOHA_LATE_WAIT=2 DOHA_UNBIND_WAIT=${W:-3} DOHA_ROOT_SLEEP=0 DOHA_PROBE_SLEEP=0 USB_WD_SECS=7 "$@"; }
	go() { genv bash "$0" run "$1" ${2:-} > "$t/out" 2>&1; rc=$?; }
	has() { grep -q -- "$1" "$t/out" && echo 1 || echo 0; }
	nl() { [ -e "$t/$1" ] && echo 1 || echo 0; }

	scene back 0 1500 100 1 configured; go ok1
	doha_expect back_rc "$rc" 0
	doha_expect back_verdict_pass "$(has 'VERDICT: PASS')" 1
	# the phone side is the init service: args and state set, log cleared, ctl.start; nothing pushed, no adb child
	doha_expect back_service_start "$(grep -c "setprop vendor.doha.usb_ub.state '' && setprop vendor.doha.usb_ub.args 8,20 && rm -rf /data/local/tmp/udc-unbind && setprop ctl.start doha_usb_unbind_test\$" "$t/launch")" 1
	doha_expect back_nothing_pushed "$(nl pushed)$(grep -c -e setsid -e 'sh /data/local/tmp' "$t/calls")" 00
	doha_expect back_state_done "$(has 'PASS vendor.doha.usb_ub.state done')" 1
	doha_expect back_unbind_line "$(has "PASS 729's unbind line")" 1
	doha_expect back_dmesg_saved "$(grep -c step "$t/logs/ok1/usb-unbind/dmesg.txt")" 2
	doha_expect back_host_no_setfunctions "$(grep -c setFunctions "$t/calls")" 0
	doha_expect back_dwc3_delta "$(has 'dwc3 dmesg lines: 10 -> 12 -> 14')" 1
	doha_expect back_no_warn "$(has WARN)" 0
	doha_expect back_proofs "$(grep -c -E '^PASS (vendor.doha.usb_ub.state done|log is from|step mtp rc=0|step mtp,adb rc=0|mid state|729.s unbind line|dwc3 dmesg lines grew)' "$t/out")" 7
	# the watchdog: armed with restore adb and secs, started once, running and probed
	# (adbd restart) before the first launch, cancelled at the end
	doha_expect wd_args "$(sed -n 's/.*usb_wd\.restore \([^ ]*\) .*usb_wd\.secs \([^ ]*\) .*/\1:\2/p' "$t/arm")" adb:7
	doha_expect wd_ctl_start "$(grep -c 'setprop ctl.start doha_usb_wd$' "$t/armlog")" 1
	doha_expect wd_no_setsid_probe "$(grep -c 'sleep 120' "$t/calls")" 0
	doha_expect wd_before_switch "$(grep -n -e 'ctl.start doha_usb_wd' -e 'ctl.restart adbd' -e 'ctl.start doha_usb_unbind_test' "$t/calls" | cut -d: -f1 | tr '\n' ' ' | awk '{ print ($1 < $2 && $2 < $3) }')" 1
	doha_expect wd_cancelled "$(cat "$t/wdstate"):$(has '^watchdog: state=cancelled')" cancelled:1
	doha_expect wd_hb_before_launch "$([ "$(grep -c . "$t/hbs")" -ge 2 ] && echo y)" y

	scene slow 0 1500 100 1 configured; W=10 go slow1
	doha_expect slow_rc "$rc" 0
	doha_expect slow_polled_through_drop "$([ "$(cat "$t/polls")" -ge 4 ] && echo 1 || echo 0)" 1

	scene never 0 1500 100 1 configured; go never1
	doha_expect never_rc "$rc" 5
	doha_expect never_hint "$(has 'doha83-usb-port reset')" 1
	doha_expect never_no_retry "$(grep -c 'ctl.start doha_usb_unbind_test' "$t/calls")" 1
	doha_expect never_wd_left "$(cat "$t/wdstate"):$(nl cancels)" alive:0

	# a hung unbind: the log stops at step 1, adb answers
	scene hung 0 1500 100 1 configured; go hung1
	doha_expect hung_rc "$rc" 1
	doha_expect hung_msg "$(has 'did not finish within 3 s although adb answers')" 1
	doha_expect hung_wd_left "$(cat "$t/wdstate"):$(nl cancels)" alive:0
	doha_expect hung_not_exit5 "$(has 'did not come back')" 0

	# the service never ran: adb answers, no state, no log: INCONCLUSIVE, not FAIL; nothing to wait for
	scene notstarted 0 1500 100 1 configured; W=30 go nostart1
	doha_expect nostart_rc_msg "$rc:$(has 'INCONCLUSIVE service not started')" 3:1
	doha_expect nostart_not_fail "$(has 'FAIL'):$(has 'VERDICT')" 0:0
	doha_expect nostart_wd_cancelled "$(cat "$t/wdstate")" cancelled
	# the service starts late (after the first 3 empty polls, inside the late-check window): watchdog kept, normal verdict
	scene latestart 0 1500 100 1 configured; W=30 go late1
	doha_expect late_rc_verdict "$rc:$(has 'started late'):$(has 'VERDICT: PASS'):$(has 'INCONCLUSIVE')" 0:1:1:0
	doha_expect late_wd_cancelled_after_verdict "$(cat "$t/wdstate")" cancelled
	# the service ran but refused its arguments (state fail): FAIL
	scene statefail 0 1500 100 1 configured; go sfail1
	doha_expect statefail_rc_msg "$rc:$(has "FAIL vendor.doha.usb_ub.state 'fail', want done")" 1:1
	# an image without the test service: refused before the watchdog is armed
	scene back 0 1500 100 1 configured; rm -f "$t/ubsvc"; go noub1
	doha_expect noub_rc_msg "$rc:$(has 'REFUSED: image lacks /vendor/bin/doha_usb_unbind_test.sh')" 2:1
	doha_expect noub_nothing "$(nl started)$(nl started_wd)$(nl probe)$(nl arm)" 0000
	# 729's unbind line: failed, outside the markers, no markers, none (forced old path)
	scene back 0 1500 100 1 configured; echo fail > "$t/dm"; go dmf1
	doha_expect dm_failed_rc_msg "$rc:$(has 'FAIL dmesg has a failed unbind line')" 1:1
	scene back 0 1500 100 1 configured; echo late > "$t/dm"; go dml1
	doha_expect dm_late_rc_msg "$rc:$(has "FAIL no 'doha_usb_bind: unbind done (rc 0)' line")" 1:1
	scene back 0 1500 100 1 configured; echo nomark > "$t/dm"; go dmn1
	doha_expect dm_nomark_rc_msg "$rc:$(has 'INCONCLUSIVE the step markers are not both in dmesg')" 3:1
	scene back 0 1500 100 0 configured; echo late > "$t/dm"; go dmo1 --force-old-path
	doha_expect dm_forced_old_rc_msg "$rc:$(has 'INCONCLUSIVE no unbind line between the step markers')" 3:1

	scene back 2000 1500 100 1 configured; go root1
	doha_expect noroot_rc "$rc" 2
	doha_expect noroot_msg "$(has 'REFUSED: adb is not root')" 1
	doha_expect noroot_nothing_started "$(nl started)$(nl started_wd)" 00

	scene back 0 1000 200 1 configured; go timer1       # 800 s left
	doha_expect timer_rc "$rc" 2
	doha_expect timer_msg "$(has 'REFUSED: bring-up timer has 800 s left')" 1
	doha_expect timer_nothing "$(nl started)$(nl started_wd)" 00
	scene back 0 none 100 1 configured; go timer2
	doha_expect notimer_rc "$rc" 2
	scene back 0 1500 100 1 configured; echo stopped > "$t/tsvc"; go tsvc1
	doha_expect tsvc_rc_msg "$rc:$(has 'bring-up timer is not running')" 2:1
	doha_expect tsvc_nothing "$(nl started)$(nl started_wd)" 00
	scene back 0 1500 100 1 configured; echo 1 > "$t/tstop"; go tstop1
	doha_expect tstop_rc_msg "$rc:$(has 'bring-up timer is not running')" 2:1

	# no doha_usb_wd.sh: refused, also with --force-old-path; nothing armed, no probe, no launch
	scene back 0 1500 100 1 configured; rm -f "$t/wdsvc"; go nowd1
	doha_expect nowd_rc_msg "$rc:$(has 'REFUSED: image lacks /vendor/bin/doha_usb_wd.sh')" 2:1
	doha_expect nowd_nothing "$(nl started)$(nl started_wd)$(nl probe)$(nl arm)" 0000
	scene back 0 1500 100 0 configured; rm -f "$t/wdsvc"; go nowd2 --force-old-path
	doha_expect nowd_force_rc "$rc" 2
	# service does not start / dies with the adbd restart: refused, no launch
	scene back 0 1500 100 1 configured; : > "$t/wdnostart"; go wdnostart1
	doha_expect wdnostart_rc_msg "$rc:$(has 'doha_usb_wd did not start')" 2:1
	doha_expect wdnostart_no_launch "$(nl started)$(nl launch)" 00
	scene back 0 1500 100 1 configured; : > "$t/wddies"; go wddies1
	doha_expect wddies_rc_msg "$rc:$(has 'did not survive an adbd restart')" 2:1
	doha_expect wddies_no_launch "$(nl started)$(nl pushed)" 00

	# adb does not come back after the adbd restart: no launch. Back within the cancel
	# wait: the watchdog is cancelled, rc 2. Never back: it stays armed, rc 4 and the
	# message says it will restore
	scene back 0 1500 100 1 configured; echo 4 > "$t/adbgone"
	DOHA_ADB_BACK=1 DOHA_CANCEL_WAIT=10 go gone1
	doha_expect gone_cancel_rc_msg "$rc:$(has 'watchdog doha_usb_wd cancelled'):$(has 'no USB switch done')" 2:1:1
	doha_expect gone_cancel_state "$(cat "$t/wdstate"):$(nl started)$(nl launch)" cancelled:00
	scene back 0 1500 100 1 configured; echo 9999 > "$t/adbgone"
	DOHA_ADB_BACK=1 DOHA_CANCEL_WAIT=2 go gone2
	doha_expect gone_armed_rc "$rc" 4
	doha_expect gone_armed_msg "$(has 'still armed and adb is unreachable'):$(has 'run a restore switch'):$(has 'about 7 s')" 1:1:1
	doha_expect gone_armed_state "$(cat "$t/wdstate"):$(nl started)$(nl launch)$(nl cancels)" alive:000

	scene back 0 1500 100 0 configured; go old1
	doha_expect no729_rc "$rc" 2
	doha_expect no729_msg "$(has 'REFUSED: image lacks PR 729 unbind trigger')" 1
	doha_expect no729_nothing_started "$(nl started)$(nl arm)$(nl probe)" 000
	scene back 0 1500 100 0 configured; go old2 --force-old-path
	doha_expect force_old_warn "$(has 'WARN image lacks the 729')" 1
	doha_expect force_old_runs "$rc" 0

	scene back 0 1500 100 1 configured; echo 4.14.357-lineage > "$t/kern"; go lin1
	doha_expect lineage_kernel_rc "$rc" 2
	doha_expect lineage_kernel_msg "$(has 'REFUSED: not the mainline image')" 1
	doha_expect lineage_kernel_nothing "$(nl probe)$(nl started)$(nl arm)" 000
	scene back 0 1500 100 1 configured; echo amogus_doha > "$t/dev"; go lin2
	doha_expect lineage_dev_rc "$rc" 2
	doha_expect lineage_dev_msg "$(has "ro.product.device 'amogus_doha'")" 1

	# proof checks: a PASS needs the switch to have happened
	scene back 0 1500 100 1 not-attached; go bad1
	doha_expect udc_bad_rc "$rc" 1
	doha_expect udc_bad_fail "$(has "FAIL UDC state 'not-attached'")" 1
	scene noswitch 0 1500 100 1 configured; go nosw1
	doha_expect noswitch_rc_msg "$rc:$(has 'FAIL mid state shows no switch')" 1:1
	doha_expect noswitch_not_pass "$(has 'VERDICT: PASS')" 0
	doha_expect noswitch_wd_cancelled "$(cat "$t/wdstate")" cancelled
	# the watchdog ended in hung-return: reported with its own note, no stop of the service, no "cancelled"
	scene back 0 1500 100 1 configured; : > "$t/hungret"; go hungret1
	doha_expect hungret_note "$(has '^watchdog: state=hung-return'):$(has 'did NOT restore USB and started doha_return'):$(nl cancels)" 1:1:1
	scene rc124 0 1500 100 1 configured; go rc1
	doha_expect rc124_rc_msg "$rc:$(has "FAIL step mtp rc='124'")" 1:1
	# an empty mid funcs (getFunctions timed out) is not proof of the switch
	scene nofuncs 0 1500 100 1 configured; go nof1
	doha_expect nofuncs_rc_msg "$rc:$(has 'INCONCLUSIVE mid state has no funcs'):$(has 'PASS mid state')" 3:1:0
	scene nofuncs2 0 1500 100 1 configured; go nof2   # empty funcs but udc changed: still proof
	doha_expect nofuncs_udc_rc "$rc:$(has "PASS mid state shows the switch (udc 'not-attached', funcs '')")" 0:1
	scene nodwc 0 1500 100 1 configured; go nod1
	doha_expect nodwc_rc "$rc" 3
	doha_expect nodwc_msg "$(has 'INCONCLUSIVE dwc3 dmesg lines did not grow')" 1
	doha_expect nodwc_verdict "$(has 'VERDICT: INCONCLUSIVE'):$(has 'VERDICT: PASS')" 1:0
	scene stale 0 1500 100 1 configured; go stale1
	doha_expect stale_rc_msg "$rc:$(has 'FAIL log start 1 is older than this run')" 1:1

	# signals, real traps. 1) during the adbd-restart probe (switch not started):
	# the watchdog is cancelled, signals during the (slow) cleanup are ignored, rc 128+15
	scene back 0 1500 100 1 configured; : > "$t/slowrestart"; : > "$t/slowcancel"
	bgrun sig1
	for i in $(seq 1 50); do [ -e "$t/probe" ] && break; sleep 0.1; done
	kill -TERM "$pid"
	for i in $(seq 1 100); do [ -e "$t/cancelstart" ] && break; sleep 0.1; done
	kill -TERM "$pid"; kill -INT "$pid"; kill -HUP "$pid"; wait "$pid"; rc=$?
	doha_expect sig_pre_rc "$rc" 143
	doha_expect sig_pre_wd_cancelled "$(cat "$t/wdstate"):$(has 'interrupted (signal 15)'):$(has '^watchdog: state=cancelled')" cancelled:1:1
	doha_expect sig_pre_nothing_launched "$(nl started)$(nl launch)" 00
	# 2) after the launch, as a nohup-style background job with INT/HUP ignored
	# (doha_int_default re-execs): left armed, message, signals during the (slow)
	# cleanup ignored
	for i in INT HUP; do
		scene never 0 1500 100 1 configured; : > "$t/slowcat"
		( trap '' INT HUP; FAKE_DIR=$t PATH="$t/bin:$PATH" DOHA_LOGS="$t/logs" DOHA_POLL=0.2 DOHA_UNBIND_WAIT=30 DOHA_ROOT_SLEEP=0 DOHA_PROBE_SLEEP=0 USB_WD_SECS=7 nohup bash "$0" run sig2$i > "$t/out" 2>&1 & echo $! > "$t/pid" )
		sleep 0.3; pid=$(cat "$t/pid")
		for j in $(seq 1 60); do [ -e "$t/started" ] && break; sleep 0.1; done
		n0=$(cat "$t/polls"); kill -"$i" "$pid"
		for j in $(seq 1 100); do [ "$(cat "$t/polls")" -gt "$n0" ] && break; sleep 0.1; done
		{ kill -TERM "$pid"; [ "$i" = INT ] || kill -INT "$pid"; [ "$i" = HUP ] || kill -HUP "$pid"; } 2> /dev/null
		for j in $(seq 1 60); do kill -0 "$pid" 2> /dev/null || break; sleep 0.2; done
		doha_expect "sig_post_${i}_exited" "$(kill -0 "$pid" 2> /dev/null && echo alive || echo gone)" gone
		doha_expect "sig_post_${i}_msg" "$(has "interrupted (signal $([ $i = INT ] && echo 2 || echo 1))"):$(has 'left armed and restores adb')" 1:1
		doha_expect "sig_post_${i}_wd_left" "$(cat "$t/wdstate")" alive
	done
	# the log already says done and adb answers: the cleanup cancels
	scene back 0 1500 100 1 configured; : > "$t/slowcat"
	bgrun sig3
	for j in $(seq 1 60); do [ -e "$t/started" ] && break; sleep 0.1; done
	kill -TERM "$pid" 2> /dev/null; wait "$pid"; rc=$?
	doha_expect sig_done_cancels "$({ [ $rc = 143 ] || [ $rc = 0 ]; } && echo ok):$(cat "$t/wdstate")" ok:cancelled

	# the phone script itself: valid sh, no fallback, every svc under timeout -k
	phone_script > "$t/p.sh"
	doha_expect phone_script_syntax "$(sh -n "$t/p.sh" 2>&1 | wc -l)" 0
	doha_expect phone_script_no_fallback "$(grep -c -E 'setFunctions adb|fallback' "$t/p.sh")" 0
	doha_expect phone_script_timeouts "$(grep -c 'svc usb' "$t/p.sh"):$(grep 'svc usb' "$t/p.sh" | grep -vc 'timeout -k [12]')" 3:0
	# run it with a fake svc that ignores TERM and hangs on setFunctions mtp (a hung unbind)
	mkdir -p "$t/pb" "$t/pd"
	printf '#!/bin/sh\ncase "$*" in "usb setFunctions mtp") trap "" TERM; sleep 30 ;; "usb getFunctions") echo mtp,adb ;; esac\n' > "$t/pb/svc"
	printf '#!/bin/sh\necho "$*" >> "%s/props"\n' "$t" > "$t/pb/setprop"
	printf '#!/bin/sh\necho dwc3 x\n' > "$t/pb/dmesg"
	chmod +x "$t/pb/"*; rm -f "$t/props"
	t0=$(date +%s)
	PATH="$t/pb:$PATH" timeout -k 2 60 sh "$t/p.sh" 0 1 "$t/pd" > /dev/null 2>&1
	el=$(( $(date +%s) - t0 ))
	doha_expect phone_hung_unbind_rc "$(stepc "$t/pd/log.txt" mtp)" 137
	doha_expect phone_hung_unbind_ends "$(tail -n 1 "$t/pd/log.txt"):$([ $el -lt 40 ] && echo fast)" done:fast
	doha_expect phone_heartbeats "$([ "$(grep -c 'usb_wd.hb' "$t/props")" -ge 6 ] && echo y)" y
	doha_expect phone_log_start "$(grep -c '^start t=[0-9]' "$t/pd/log.txt")" 1
	# kmsg gets every log line with the prefix, the markers among them; state running then done
	doha_expect phone_kmsg_lines "$(grep -c '^doha_unbind_test: ' "$t/kmsg"):$(grep -c -e '^doha_unbind_test: step mtp begin$' -e '^doha_unbind_test: step mtp,adb begin$' -e '^doha_unbind_test: done$' "$t/kmsg"):$(wc -l < "$t/pd/log.txt")" "$(wc -l < "$t/pd/log.txt"):3:$(wc -l < "$t/pd/log.txt")"
	doha_expect phone_state_props "$(grep 'usb_ub.state' "$t/props" | tr '\n' ' ')" "vendor.doha.usb_ub.state running vendor.doha.usb_ub.state done "
	doha_expect phone_no_restore "$(grep -c -e 'usb_wd.restore' -e 'usb.config' "$t/props")" 0

	# getFunctions that prints nothing, or blocks (p1225-r1): bounded, and the props / configfs stand in
	mkdir -p "$t/pf" "$t/pf2"
	printf '#!/bin/sh\ncase "$*" in "usb getFunctions") trap "" TERM; exec sleep 30 ;; esac\n' > "$t/pf/svc"
	printf '#!/bin/sh\ncase "$1" in sys.usb.state) echo mtp,adb ;; esac\n' > "$t/pf/getprop"
	cp "$t/pb/setprop" "$t/pb/dmesg" "$t/pf/"; chmod +x "$t/pf/"*
	t0=$(date +%s)
	PATH="$t/pf:$PATH" timeout -k 2 60 sh "$t/p.sh" 0 8 "$t/pf2" > /dev/null 2>&1
	el=$(( $(date +%s) - t0 ))
	doha_expect phone_blocked_getfunctions_bounded "$(tail -n 1 "$t/pf2/log.txt"):$([ $el -lt 40 ] && echo fast)" done:fast
	doha_expect phone_blocked_getfunctions_fallback "$(grep -c '^before .*funcs=mtp,adb ' "$t/pf2/log.txt")" 1
	printf '#!/bin/sh\ncase "$1" in sys.usb.config) echo ffsmtp,adb ;; esac\n' > "$t/pf/getprop"
	printf '#!/bin/sh\nexit 0\n' > "$t/pf/svc"
	rm -rf "$t/pf2"; mkdir -p "$t/pf2"
	PATH="$t/pf:$PATH" timeout -k 2 60 sh "$t/p.sh" 0 8 "$t/pf2" > /dev/null 2>&1
	doha_expect phone_empty_getfunctions_config_prop "$(grep -c '^before .*funcs=ffsmtp,adb ' "$t/pf2/log.txt")" 1
	printf '#!/bin/sh\nexit 0\n' > "$t/pf/getprop"
	mkdir -p "$t/cfg"; : > "$t/cfg/MaxPower"; : > "$t/cfg/bmAttributes"; ln -sf /x "$t/cfg/ffs.adb"; ln -sf /y "$t/cfg/mtp.gs0"
	rm -rf "$t/pf2"; mkdir -p "$t/pf2"
	CFG="$t/cfg" PATH="$t/pf:$PATH" timeout -k 2 60 sh "$t/p.sh" 0 8 "$t/pf2" > /dev/null 2>&1
	doha_expect phone_empty_getfunctions_configfs "$(grep -c '^before .*funcs=mtp,adb ' "$t/pf2/log.txt")" 1
	# an error text in lower case is not a function list: all sources empty -> funcs= (not "nosuchservice")
	printf '#!/bin/sh\ncase "$*" in "usb getFunctions") echo nosuchservice ;; esac\n' > "$t/pf/svc"
	printf '#!/bin/sh\ncase "$1" in sys.usb.state) echo nosuchservice ;; esac\n' > "$t/pf/getprop"
	rm -rf "$t/pf2" "$t/cfg"; mkdir -p "$t/pf2" "$t/cfg"; ln -sf /x "$t/cfg/ffs.adb"
	CFG="$t/cfg" PATH="$t/pf:$PATH" timeout -k 2 60 sh "$t/p.sh" 0 8 "$t/pf2" > /dev/null 2>&1
	doha_expect phone_error_text_ignored "$(grep -c 'nosuchservice' "$t/pf2/log.txt"):$(grep -c '^before .*funcs=adb ' "$t/pf2/log.txt")" 0:1
	printf '#!/bin/sh\nexit 0\n' > "$t/pf/svc"; printf '#!/bin/sh\ncase "$1" in sys.usb.state) echo foo,adb ;; esac\n' > "$t/pf/getprop"
	rm -rf "$t/pf2" "$t/cfg"; mkdir -p "$t/pf2" "$t/cfg"
	CFG="$t/cfg" PATH="$t/pf:$PATH" timeout -k 2 60 sh "$t/p.sh" 0 8 "$t/pf2" > /dev/null 2>&1
	doha_expect phone_unknown_name_ignored "$(grep -c '^before .*funcs= ' "$t/pf2/log.txt")" 1
	# the rc search covers /vendor/etc/init/hw (PR 729's action is in hw/init.doha.rc)
	doha_expect rc_search_hw "$(grep -c 'vendor/etc/init/hw/\*.rc' "$0")" 1

	# 32-bit (#256): the phone shell wraps, so a hold or timeout over 8 digits (or 0, or text) must
	# be refused by the phone script before svc runs, and by the host before adb is touched.
	# Run with bash (64-bit here: the guard has to be the digit count, not the arithmetic).
	printf '#!/bin/sh\necho "$*" >> "%s/svc.log"\ncase "$*" in "usb getFunctions") echo mtp,adb ;; esac\n' "$t" > "$t/pb/svc"; chmod +x "$t/pb/svc"
	for hv in "3000000000 20" "99999999999 20" "4294967297 20" "x 20" "8 3000000000" "8 0" "8 -1" "61 20" "99999999 20"; do
		rm -rf "$t/pd2" "$t/svc.log"; mkdir -p "$t/pd2"
		set -- $hv
		PATH="$t/pb:$PATH" timeout -k 2 20 bash "$t/p.sh" "$1" "$2" "$t/pd2" > /dev/null 2>&1; rc=$?
		doha_expect "phone_refuses_[$1][$2]" "$rc:$(grep -c '^refused' "$t/pd2/log.txt" 2> /dev/null):$(cat "$t/svc.log" 2> /dev/null | wc -l)" 2:1:0
	done
	doha_expect phone_refusal_state "$(grep 'usb_ub.state' "$t/props" | tail -n 1)" "vendor.doha.usb_ub.state fail"
	# no arguments: "hold,timeout" come from vendor.doha.usb_ub.args
	printf '#!/bin/sh\necho "$*" >> "%s/props"\ncase "$*" in "vendor.doha.usb_ub.args") echo 0,3 ;; esac\n' "$t" > "$t/pb/getprop"; chmod +x "$t/pb/getprop"
	rm -rf "$t/pd2"; mkdir -p "$t/pd2"; : > "$t/svc.log"
	( cd "$t/pd2" && PATH="$t/pb:$PATH" timeout -k 2 30 bash "$t/p.sh" > /dev/null 2>&1 )
	doha_expect phone_args_from_prop "$(grep -c 'usb setFunctions mtp$' "$t/svc.log")" 1
	# p1229-1 regression: the real svc dies with rc 137 (self-SIGKILL after an uncaught
	# IllegalArgumentException from UsbService) on a function list that contains adb. Fake that:
	# the phone script must never ask for one, and its second step must come back rc 0.
	printf '#!/bin/sh\necho "$*" >> "%s/svc.log"\ncase "$*" in "usb setFunctions"*adb*) kill -9 $$ ;; "usb getFunctions") echo mtp,adb ;; esac\n' "$t" > "$t/pb/svc"
	rm -rf "$t/pd2"; mkdir -p "$t/pd2"; : > "$t/svc.log"
	PATH="$t/pb:$PATH" timeout -k 2 30 bash "$t/p.sh" 0 3 "$t/pd2" > /dev/null 2>&1
	doha_expect phone_no_adb_in_setfunctions "$(grep -c '^usb setFunctions.*adb' "$t/svc.log")" 0
	doha_expect phone_back_step_rc0 "$(stepc "$t/pd2/log.txt" mtp,adb):$(stepc "$t/pd2/log.txt" mtp)" 0:0
	doha_expect phone_back_step_blank "$(grep -c '^usb setFunctions$' "$t/svc.log")" 1
	rm -f "$t/pb/getprop"
	rm -rf "$t/pd2" "$t/svc.log"; mkdir -p "$t/pd2"
	PATH="$t/pb:$PATH" timeout -k 2 30 bash "$t/p.sh" 0 99999999 "$t/pd2" > /dev/null 2>&1
	doha_expect phone_accepts_8_digits "$(grep -c '^step mtp rc=' "$t/pd2/log.txt")" 1
	mkdir -p "$t/hb"; printf '#!/bin/sh\necho "$*" >> "%s/hb/calls"\nexit 1\n' "$t" > "$t/hb/adb"; chmod +x "$t/hb/adb"
	for ev in HOLD=3000000000 PHONE_TMO=99999999999 USB_WD_SECS=4294967297 USB_WD_SECS=0 MIN_LEFT=3000000000 DOHA_UNBIND_WAIT=x DOHA_UNBIND_WAIT=08 HOLD=007 HOLD=61; do
		rm -f "$t/hb/calls"
		env "$ev" PATH="$t/hb:$PATH" DOHA_LOGS="$t/logs" timeout -k 2 20 bash "$0" run hostbound > "$t/hb/out" 2>&1; rc=$?
		doha_expect "host_refuses_$ev" "$rc:$(grep -c REFUSED "$t/hb/out"):$(cat "$t/hb/calls" 2> /dev/null | wc -l)" 2:1:0
	done
	doha_refusal_case "usb-unbind-check run" "$0" run selftestrun || doha_note_fail
	rm -rf "${t:?}"
	doha_summary selftest
}

doha_int_default "$@"
if [ "${1:-}" = selftest ]; then selftest; exit $?; fi
for v in MIN_LEFT WAIT HOLD WD_SECS PHONE_TMO; do
	eval "x=\$$v"
	case $x in ''|*[!0-9]*|?????????*|0?*) bad=1 ;; 0) bad=0; [ $v = HOLD ] || bad=1 ;; *) bad=0 ;; esac
	[ $v = HOLD ] && [ "$bad" = 0 ] && [ "$x" -gt 60 ] && bad=2
	[ $bad = 0 ] || { echo "REFUSED: $v='$x' is not a number of 1..99999999 (HOLD 0..60; the phone shell is 32-bit, #256); nothing was touched" >&2; [ "${1:-}" = run ] && exit 2; }
done
[ "${1:-}" = run ] && { [ $# -eq 2 ] || { [ $# -eq 3 ] && [ "$3" = --force-old-path ]; }; } || { sed -n 2,10p "$0"; exit 2; }
usb_guard || exit 2
exec 3>&1
run "$2" "${3:-}"
