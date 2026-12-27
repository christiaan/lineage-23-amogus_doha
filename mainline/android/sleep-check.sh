#!/bin/bash
# Unattended natural-sleep check for Android on mainline (#256,
# docs/mainline/SLEEP.md, step 1). The USB cable stays in, but a USB host
# keeps the phone awake (dwc3-link, #195), so the phone turns adb and the
# USB gadget off by itself, sleeps, wakes for a DeskClock alarm at the end,
# turns adb back on and holds the wake lock "sleep256" until this script
# has pulled the logs.
#
# Silence (owner: no loud sounds from the phone; #334/#367). The alarm is
# silent by construction, not by volume (the alarm stream can't reach 0 on
# this image and is never touched): SET_ALARM carries RINGTONE=silent and
# VIBRATE=false, and the phone script reads the new alarm instance back
# (content query, root) and, unless ringtone is empty and vibrate=0, dismisses
# the alarm, writes DONE and exits 2 before the phone sleeps. An unreadable
# instance refuses too. The alarm is dismissed on every exit path (same
# approach as doze-check.sh's dz_silent).
#
# btcompare (#334 item 5): ONE command, one unplug, two equal windows of
# <minutes> each, back to back, Bluetooth off in the first and on in the
# second (BT_ORDER="on off" swaps them: run both orders to cancel the bias
# that the second window starts already in deep Doze). Implies --wifi. Each
# window ends with the alarm; the script then prints one VERDICT line from
# the sysfs charge_counter delta (uAh) or, on an image without a counter,
# from the capacity delta with the error bars stated. "verdict <run>"
# redoes the arithmetic on pulled logs; "selftest" checks it on fake values.
# See docs/mainline/SLEEP.md ("BT on vs off") for what the numbers can say.
# BT=on|off in the environment sets Bluetooth before the run (default: as is).
# Usage: mainline/android/sleep-check.sh [--wifi|--cable-in] <runname> [minutes]   (default 105)
#        mainline/android/sleep-check.sh btcompare <runname> [minutes]   (BT on/off, below)
#        mainline/android/sleep-check.sh verdict <runname>   |   selftest
#        mainline/android/sleep-check.sh recompute <rundir> [--min-asleep N]   (offline, run-dir files only)
#        PHONE_ONLY=1 mainline/android/sleep-check.sh <runname> [minutes]
#        mainline/android/sleep-check.sh collect <runname>
# PHONE_ONLY=1 (#256 run C): no host, no session during or after the run.
# The host sets the phone up over USB (BT off, Wi-Fi adb for the WoWLAN
# helper), starts the phone script and exits. The phone script waits for
# the owner to unplug the cable (it polls the battery service, up to 30
# min), runs, writes everything to /data/local/tmp/sleep256/ at the end,
# writes the marker file DONE there and RELEASES its wake lock, so the
# phone sleeps until someone plugs the cable in and runs "collect".
# Needs a bring-up timer of at least minutes + 50 (30 min unplug wait,
# 20 min margin): 86400 s (24 h) in p1219w-t86400. Implies --wifi.
# "collect <run>" pulls the log dir over USB to ~/doha/mainline/logs/<run>/
# (run it BEFORE /vendor/bin/doha_return.sh: that wipes /data).
#   (WIFI=1 in the environment is the same as --wifi)
# Needs: a test image whose bring-up timer (androidboot.doha.timeout) is
# at least minutes + 20 (7800 s for 105 minutes; the drain images have 4 h);
# adb root.
# Cable-in mode: the phone turns adb and the USB gadget off by itself.
# That does NOT let it sleep, though: the USB host keeps dwc3-link held
# (#195; p1221z, 105 min: asleep 0 s, udc stayed "configured"). Only useful
# to check the script and the Doze steps.
# --cable-in (backlog 633, #195/#256): the cable-in mode above PLUS the
# `soft_connect disconnect` of tools/c620-cable-suspend.sh (docs/mainline/
# SLEEP.md "Cable in, suspend anyway"), so dwc3-link lets go and the phone
# really suspends with the cable in: no unplug, no --wifi. The phone script
# writes `disconnect` after adb is off, and `connect` + adb_enabled 1 on every
# exit (end, INT, TERM). It needs the bring-up timer (checked on the host and
# again on the phone, which refuses before it touches USB; minutes + 5 min
# of margin). It doesn't touch the RTC alarm (DeskClock's alarm is the wake;
# the timer's deadline stays as it is). Default off; not combined with
# --wifi, btcompare or PHONE_ONLY. Selftest only so far: never run on the phone.
# --wifi mode (the real test): adb over Wi-Fi, the owner unplugs the cable
# when asked. The device script then leaves adbd and the gadget alone. The
# host doesn't talk to the phone during the run (every poll wakes it), then
# reconnects at the end time and retries; the alarm wakes the phone and the
# wake lock holds it. Needs Wi-Fi connected, and wants the image's
# doha-adbwifi service (persist.vendor.doha.adbwifi, #220: arms WoWLAN so
# the reconnect can wake a sleeping phone). WOW=0 in the environment skips
# that (run A of #256: WoWLAN off).
# 105 minutes: measured on p1221z (cable in, screen off 16:58, constants
# unset = defaults): light idle after 0.5 min, deep IDLE after 2.5 min (not
# 60: the build's Doze timeouts are short, cause not looked into), then a
# maintenance exit exactly 60 min later (18:00:40), after which Doze went
# back to idle for the rest of the run. 105 stays because it holds that
# 60 min maintenance window plus about 40 min of deep IDLE after it, and
# Doze postpones each step while an alarm clock is less than 30 minutes
# away (the alarm is the last 30 minutes of the run).
# UNPLUG_WAIT_MIN (default 60, max 240): how long the host waits for the unplug
# (the prompt line says it). After a late unplug the bring-up timer deadline is
# checked again (wifi_fit): if the window no longer fits, the run is REFUSED
# (exit 4) before anything is started on the phone. The image's timer must
# cover the wait too: minutes + 50 min + the wait actually used.
# Doesn't touch the RTC alarm or /dev/rtc0 (the bring-up timer's). If the
# alarm fails to wake the phone, the timer still returns it to LineageOS;
# the device script's progress lines ("sleep256:") are then in pstore.
set -u
S=${DOHA_SERIAL:-TESTUNIT01}
# Serial guard (only the test unit <test-unit> is driven): lib/doha-test.sh.
. "$(dirname "$0")/lib/doha-test.sh"

# ---- #334 item 5: BT on/off verdict from the logs of "btcompare" ----------
# Reads <dir>/{off,on}-{start,end}-{stats,gauge}.txt. Prints one table row per
# window and ends with ONE line starting "VERDICT:".
# Error bars: charge_counter is a software count (patch 0208; suspend is NOT
# integrated, the count follows the awake time, and each S2 average lags by
# up to one ~82 s FIFO period), so each reading gets +-CC_ERR mAh (default
# 1.5, about 65 mA x 82 s) and the difference +-2x that. capacity is
# count / 4000 mAh in whole percent: one step = 40 mAh, each reading +-1
# step, so the difference is only certain beyond 2 steps = 80 mAh.
verdict() {
	d=$1
	for x in off on; do for t in start end; do
		[ -r "$d/$x-$t-stats.txt" ] && [ -r "$d/$x-$t-gauge.txt" ] ||
			{ echo "VERDICT: NO DATA (missing $d/$x-$t-stats.txt or gauge)"; return 1; }
	done; done
	for x in off on; do
		for t in start end; do
			awk 'NR == 1 { printf "%s %s ", $2, $4 } $1 == "success" { printf "%s ", $2 }' "$d/$x-$t-stats.txt"
			sed -n 's/^charge_counter=\([0-9]*\) capacity=\([0-9]*\).*/\1 \2/p' "$d/$x-$t-gauge.txt" | tr '\n' ' '
		done
		echo
	done | awk -v err="${CC_ERR:-1.5}" -v design=4000 '
	function row(n, i,    b, m, len, asl) {
		len = eb[i] - sb[i]; asl = len - (em[i] - sm[i])
		printf "BT %-3s: window %d s, asleep %d s (%.0f %%), %d suspends, charge_counter %d -> %d uAh, capacity %d -> %d %%\n",
			n, len, asl, len ? 100 * asl / len : 0, es[i] - ss[i], scc[i], ecc[i], scap[i], ecap[i]
	}
	{ n = split($0, a, " "); i = NR
	  sb[i] = a[1]; sm[i] = a[2]; ss[i] = a[3]; scc[i] = a[4]; scap[i] = a[5]
	  eb[i] = a[6]; em[i] = a[7]; es[i] = a[8]; ecc[i] = a[9]; ecap[i] = a[10] }
	END {
		row("off", 1); row("on", 2)
		l1 = eb[1] - sb[1]; l2 = eb[2] - sb[2]
		if (l1 <= 0 || l2 <= 0) { print "VERDICT: NO DATA (empty window)"; exit 1 }
		step = design / 100
		if (l1 > l2) r = l1 / l2; else r = l2 / l1
		if (r > 1.05) {
			printf "VERDICT: UNRELIABLE, the windows differ in length (%d s vs %d s, more than 5 %%); rerun\n", l1, l2; exit 2 }
		hascc = (scc[1] > 0 && ecc[1] > 0 && scc[2] > 0 && ecc[2] > 0)
		if (hascc) {
			o = (scc[1] - ecc[1]) / 1000; n = (scc[2] - ecc[2]) / 1000; df = n - o; e2 = 2 * err
			co = (scap[1] - ecap[1]) * step; cn = (scap[2] - ecap[2]) * step
			if (o < 0 || n < 0 || o > design || n > design || o - co > 5 * step || co - o > 5 * step || n - cn > 5 * step || cn - n > 5 * step) {
				printf "VERDICT: UNRELIABLE, charge_counter went up or jumped (drained %.1f / %.1f mAh): charger blip or gauge reset in a window (or counter and capacity disagree by over 5 steps); rerun\n", o, n; exit 2 }
			aw1 = em[1] - sm[1]; aw2 = em[2] - sm[2]
			printf "counter: BT off drained %.1f mAh in %d s awake, BT on %.1f mAh in %d s awake (suspend is not counted)\n", o, aw1, n, aw2
			if (df > e2 || df < -e2)
				printf "VERDICT: BT %s drained %.1f mAh %s than BT %s over %d s (error +-%.1f mAh): %s\n",
					(df > 0 ? "on" : "off"), (df > 0 ? df : -df), "more", (df > 0 ? "off" : "on"), l1, e2,
					"this is awake-time charge; BT suspend draw itself is not visible to the software counter"
			else
				printf "VERDICT: NO MEASURABLE DIFFERENCE in counted charge: BT on - off = %+.1f mAh, within +-%.1f mAh; BT suspend draw (not counted in suspend) is still unmeasured\n", df, e2
		} else {
			o = (scap[1] - ecap[1]); n = (scap[2] - ecap[2]); df = n - o
			if (o < 0 || n < 0) {
				printf "VERDICT: UNRELIABLE, capacity went up in a window (off %+d %%, on %+d %%): charger blip; rerun\n", -o, -n; exit 2 }
			printf "capacity fallback (no charge_counter): BT off -%d %%, BT on -%d %%; 1 %% = %d mAh, each reading +-1 step, difference certain only beyond 2 steps = %d mAh\n", o, n, step, 2 * step
			printf "minimum window to see a BT draw difference of 1 / 2 / 5 mA with this gauge: %d / %d / %d h per window (this run: %.1f h)\n", 2 * step, step, 2 * step / 5, l1 / 3600
			if (df > 2 || df < -2)
				printf "VERDICT: BT %s drained %d %% (%d mAh) more than BT %s over %.1f h (capacity steps, error +-%d mAh)\n",
					(df > 0 ? "on" : "off"), (df > 0 ? df : -df), (df > 0 ? df : -df) * step, (df > 0 ? "off" : "on"), l1 / 3600, 2 * step
			else
				printf "VERDICT: NO MEASURABLE DIFFERENCE by capacity: BT on - off = %+d %% (%+d mAh), within +-%d mAh; windows of %.1f h are too short to see a few mA (need >= %d h per window for 5 mA)\n",
					df, df * step, 2 * step, l1 / 3600, 2 * step / 5
		}
	}'
}
# wifi_reconnect_at <t0> <min> <cmp>: epoch at which the host may reconnect. The phone's window
# ends at the next whole minute after start + min (sleep256.sh rounds up, up to 60 s past the
# host's t0 + min*60) and its done line follows seconds later (p1223e2-r1: ~60 s after the host's
# planned end). A host connect earlier holds WoWLAN + adbwifi awake for that tail (#232, 781a),
# so wait SLEEP_END_MARGIN (default 120 s) past the planned end.
wifi_reconnect_at() { echo $(( $1 + $2 * 60 * ($3 + 1) + $3 * 180 + $(sleep_end_margin) )); }
# sleep_end_margin: SLEEP_END_MARGIN (default 120 s), digits only (rc 1 otherwise), capped at 300 s:
# a huge value would push the reconnect and the log pull past the bring-up timer (#232, c18651).
sleep_end_margin() {
	local m=${SLEEP_END_MARGIN:-120}
	case $m in ''|*[!0-9]*) return 1 ;; esac
	m=$((10#$m)); [ $m -gt 300 ] && m=300
	echo $m
}
# pull_margin: PULL_MARGIN in seconds, default 300; a non-number (a typo would make wifi_fit's
# arithmetic abort the script) warns on stderr and falls back to the default (#232, c18651 nit).
pull_margin() {
	case ${PULL_MARGIN:-300} in
	*[!0-9]*) echo "warning: PULL_MARGIN '$PULL_MARGIN' is not a number of seconds, using 300" >&2; echo 300 ;;
	*) echo $((10#${PULL_MARGIN:-300})) ;;
	esac
}
# wifi_fit <timeout s> <phone uptime s> <min> <cmp> [floor min]: does the window fit before the
# bring-up timer deadline (timeout - 5 s - uptime)? Needs the window(s) + 70 s (alarm rounding 60 s,
# phone's end 10 s) + SLEEP_END_MARGIN + PULL_MARGIN (default 300 s, the log pull). Prints the
# minutes that fit: rc 0 = <min> fits or was shortened to a value >= floor (SLEEP_MIN_WINDOW,
# default 60); rc 1 = less than the floor fits, refuse (#232, c18651 finding 1).
wifi_fit() {
	local left=$(( $1 - 5 - $2 )) want=$3 cmp=$4 floor=${5:-60} m per fit
	m=$(sleep_end_margin) || return 2
	per=$(( 60 * (cmp + 1) ))
	fit=$(( (left - 70 - cmp * 180 - m - $(pull_margin)) / per ))
	if [ $fit -ge $want ]; then echo $want; return 0; fi
	echo $fit
	[ $fit -ge $floor ]
}
# unplug_wait_min: how long the --wifi host waits for the owner to unplug the cable
# (UNPLUG_WAIT_MIN, whole minutes, default 60, capped at 240; rc 1 on a non-number or 0).
# The old fixed 10 min made the 12-24 overnight arm die before the owner got to it (#232).
unplug_wait_min() {
	local m=${UNPLUG_WAIT_MIN:-60}
	case $m in ''|*[!0-9]*) return 1 ;; esac
	m=$((10#$m)); [ $m -lt 1 ] && return 1
	[ $m -gt 240 ] && m=240
	echo $m
}
# stale_aside <outdir>: pulled logs of an earlier run of the same name are moved aside, so a
# failed pull can never leave them to be read as this run's (c18651 finding 4).
stale_aside() {
	[ -e "$1/sleep256" ] || return 0
	local n="$1/sleep256.stale-$(date +%s)-$$"
	mv "$1/sleep256" "$n" && echo "moved the earlier run's logs aside: $n"
}

selftest() {
	t=$(mktemp -d); DOHA_PASS=0 DOHA_FAIL=0
	# cable-in (backlog 633): the phone script's own functions, with fake paths and commands
	cin=$(mktemp -d); mkdir "$cin/bin" "$cin/udc"
	sed -n '/^# BEGIN silent-alarm/,/^# END cable-in/p' "$0" > "$cin/fn.sh"
	printf '#!/bin/sh\necho "settings $* | soft_connect=$(cat "$FAKEUDC/soft_connect")" >> "$FAKELOG"\n' > "$cin/bin/settings"
	printf '#!/bin/sh\necho "am $*" >> "$FAKELOG"\n' > "$cin/bin/am"
	printf '#!/bin/sh\ncase $* in *"alarm.SEARCH"*) :;; esac\n' > "$cin/bin/content"
	printf '#!/bin/sh\ncase $1 in ro.boot.doha.timeout) cat "$FAKETMO";; esac\n' > "$cin/bin/getprop"
	printf '#!/bin/sh\necho "dumpsys $*" >> "$FAKELOG"\n' > "$cin/bin/dumpsys"
	printf '#!/bin/sh\n:\n' > "$cin/bin/sleep"; chmod +x "$cin/bin/"*
	ci() { # script body in a fresh sh; stdout = "rc=N"; calls in $cin/calls
		: > "$cin/calls"; echo init > "$cin/udc/soft_connect"
		echo 100.5 > "$cin/upt"; echo 1790000000 > "$cin/since"; echo 5 > "$cin/susp"; : > "$cin/rtc"
		( export PATH=$cin/bin:$PATH FAKELOG=$cin/calls FAKEUDC=$cin/udc UDC=$cin/udc FAKETMO=$cin/tmo D=$cin RTC=$cin/rtc SINCE=$cin/since UPT=$cin/upt SUSP=$cin/susp; log() { echo "log: $*" >> "$cin/calls"; }
		  up() { echo 100; }
		  . "$cin/fn.sh"; eval "$1" ) > "$cin/out" 2>&1; echo "rc=$?"
	}
	echo 3600 > "$cin/tmo"
	# guard: deadline (timer - 5 - uptime) must hold the window plus 5 min
	doha_expect cin_guard_ok "$(ci 'ci_guard 30')" rc=0
	echo 1800 > "$cin/tmo"; doha_expect cin_guard_short "$(ci 'ci_guard 30')" rc=1   # 1695 s left < 30 min + 5 min
	doha_expect cin_guard_short_logged "$(grep -c 'refusing' "$cin/calls")" 1
	echo 2205 > "$cin/tmo"; doha_expect cin_guard_exact "$(ci 'ci_guard 30')" rc=0     # 2100 s left = exactly 30 min + 5 min
	echo 2204 > "$cin/tmo"; doha_expect cin_guard_one_short "$(ci 'ci_guard 30')" rc=1
	echo > "$cin/tmo"; doha_expect cin_guard_no_timer "$(ci 'ci_guard 30')" rc=1
	echo abc > "$cin/tmo"; doha_expect cin_guard_junk_timer "$(ci 'ci_guard 30')" rc=1
	# #854: a 10-digit timer wraps in 32-bit mksh (4294976296 -> 9000 would pass); 09000 is octal; refuse all, before any change
	for v in 4294976296 3000000000 100000000 09000 -5; do echo $v > "$cin/tmo"; doha_expect cin_guard_bound_$v "$(ci 'ci_guard 30')" rc=1; done
	echo 99999999 > "$cin/tmo"; doha_expect cin_guard_max_timer "$(ci 'ci_guard 30')" rc=0
	echo 3600 > "$cin/tmo"; doha_expect cin_guard_huge_minutes "$(ci 'ci_guard 71582788')" rc=1   # *60 wraps to a small number
	doha_expect cin_guard_minutes_7_digits "$(ci 'ci_guard 1000000')" rc=1
	# the argument check at the top of the phone script, run alone (it stops before the lock and any phone write)
	sed -n '/^M=\$1; W=/,/^\[ \${#M} -le 6 \]/p' "$0" | sed 's|> /dev/kmsg|>> /dev/null|' > "$cin/args.sh"; echo ': ok; echo passed' >> "$cin/args.sh"
	for v in 4294976296 71582789 0105 1x -1 1000000; do doha_expect "m_bound_$v" "$(sh "$cin/args.sh" $v 0 > /dev/null 2>&1; echo rc=$?)" rc=2; done
	for v in 105 999999 0; do doha_expect "m_ok_$v" "$(sh "$cin/args.sh" $v 0 2>&1 | tail -1)" passed; done
	echo 3600 > "$cin/tmo"
	doha_expect cin_guard_touches_nothing "$(grep -c -E 'settings|soft_connect' "$cin/calls")" 0
	# disconnect, then restore: connect before adb_enabled 1
	doha_expect cin_disconnect_rc "$(ci 'ci_disconnect')" rc=0
	doha_expect cin_disconnect_written "$(cat "$cin/udc/soft_connect")" disconnect
	doha_expect cin_restore "$(ci 'ci_disconnect; ci_restore; echo "$(cat "$UDC/soft_connect")"')" rc=0
	doha_expect cin_restore_connect_then_adb "$(cat "$cin/udc/soft_connect"): $(grep -c 'adb_enabled 1 | soft_connect=connect' "$cin/calls")" "connect: 1"
	# restore without a disconnect does nothing, and runs only once
	ci 'ci_restore' > /dev/null
	doha_expect cin_restore_noop "$(cat "$cin/udc/soft_connect"):$(grep -c settings "$cin/calls")" "init:0"
	ci 'ci_disconnect; ci_restore; ci_restore' > /dev/null
	doha_expect cin_restore_once "$(grep -c 'adb_enabled 1' "$cin/calls")" 1
	# the traps: connect and adb_enabled 1 on EXIT, TERM and INT, the alarm dismissed
	for sg in "exit:exit 0" "term:kill -TERM \$BASHPID" "int:kill -INT \$BASHPID"; do
		ci "ci_traps; ci_disconnect; ${sg#*:}" > /dev/null
		doha_expect "cin_trap_${sg%%:*}_connect" "$(cat "$cin/udc/soft_connect")" connect
		doha_expect "cin_trap_${sg%%:*}_adb_on" "$(grep -c 'adb_enabled 1 | soft_connect=connect' "$cin/calls")" 1
		doha_expect "cin_trap_${sg%%:*}_dismissed" "$([ "$(grep -c DISMISS_ALARM "$cin/calls")" -ge 1 ] && echo yes)" yes
	done
	doha_expect cin_trap_term_rc "$(ci 'ci_traps; ci_disconnect; kill -TERM $BASHPID')" rc=143
	doha_expect cin_trap_int_rc "$(ci 'ci_traps; ci_disconnect; kill -INT $BASHPID')" rc=130
	# R1 wakealarm (#232): the window arms it itself, never 0, min(check-in, window end, deadline - boottime)
	fakertc='ci_rtc_write() { case $1 in 0) : > $RTC; echo "rtc 0" >> $FAKELOG;; +*) echo $(( $(cat $SINCE) + ${1#+} )) > $RTC; echo "rtc $1" >> $FAKELOG;; esac; }'
	rtcd='echo $(( $(cat $RTC) - $(cat $SINCE) ))'
	echo 3600 > "$cin/tmo"   # deadline = 3595 s boottime
	ci "$fakertc; ci_guard 30; ci_arm 300; $rtcd" > /dev/null
	doha_expect cin_arm_checkin "$(tail -1 "$cin/out")" 300
	doha_expect cin_arm_cleared_first "$(grep '^rtc' "$cin/calls" | tr '\n' ' ')" "rtc 0 rtc +300 "
	ci "$fakertc; ci_guard 30; echo 3500.2 > \$UPT; ci_arm 300; $rtcd" > /dev/null
	doha_expect cin_arm_deadline_cap "$(tail -1 "$cin/out")" 95
	ci "$fakertc; ci_guard 30; ci_arm 300 130; $rtcd" > /dev/null
	doha_expect cin_arm_window_end_cap "$(tail -1 "$cin/out")" 30
	ci "$fakertc; ci_guard 30; echo 3700.0 > \$UPT; ci_arm 300; $rtcd" > /dev/null
	doha_expect cin_arm_never_zero "$(tail -1 "$cin/out"):$(grep '^rtc' "$cin/calls" | tail -1)" "1:rtc +1"
	ci "$fakertc; ci_arm 300" > /dev/null
	doha_expect cin_arm_no_deadline "$(grep -c '^rtc' "$cin/calls"):$(grep -c 'no timer deadline' "$cin/calls")" "0:1"
	# R1 (#232): an RTC that was never set reads 1970 (since_epoch 7 digits); the alarm reads back 7 digits too
	ci "echo 4367435 > \$SINCE; $fakertc; ci_guard 30; ci_arm 300; $rtcd" > /dev/null
	doha_expect cin_arm_1970_rtc "$(tail -1 "$cin/out"):$(grep -c 'NOT held' "$cin/calls")" "300:0"
	ci 'echo 4367435 > $SINCE; echo 4367735 > $RTC; ci_held 300; echo held=$?' > /dev/null
	doha_expect cin_held_7_digit "$(tail -1 "$cin/out")" held=0
	ci 'echo 4367435 > $SINCE; echo 4367735 > $RTC; ci_held 400; echo held=$?' > /dev/null
	doha_expect cin_held_7_digit_off "$(tail -1 "$cin/out")" held=1
	for v in 0 04367435 -5 43x 12345678901; do ci "echo $v > \$SINCE; echo 4367735 > \$RTC; ci_held 300; echo held=\$?" > /dev/null
		doha_expect "cin_held_bad_epoch_$v" "$(tail -1 "$cin/out")" held=1; done
	ci 'echo 3000000000 > $SINCE; echo 1000000300 > $RTC; ci_held 300; echo held=$?' > /dev/null
	doha_expect cin_held_epoch_wrap_refused "$(tail -1 "$cin/out")" held=1
	ci "$fakertc; ci_guard 30; ci_arm 4294967300" > /dev/null
	doha_expect cin_arm_10_digit_refused "$(grep -c '^rtc' "$cin/calls"):$(grep -c 'bad check-in' "$cin/calls")" "0:1"
	# the write does not stick (a competing writer): retry once, then refuse
	ci 'ci_rtc_write() { echo "rtc $1" >> $FAKELOG; }; ci_guard 30; ci_arm 300' > /dev/null
	doha_expect cin_arm_not_held "$(grep -c '^rtc' "$cin/calls")" 4
	doha_expect cin_arm_not_held_rc "$(ci 'ci_rtc_write() { :; }; ci_guard 30; ci_arm 300')" rc=1
	# window: a resume where DeskClock/AlarmManager left a later alarm; logged, re-armed at once
	spinw='ci_spin() { read u _ < $UPT; u=${u%.*}; u=$((u+1)); echo $u > $UPT; [ $u = 108 ] && { echo 7 > $SUSP; echo $(( $(cat $SINCE) + 99999 )) > $RTC; }; }'
	ci "$fakertc; $spinw; ci_guard 30; ci_window 130; echo w=\$?; ci_rearm; echo \$(( \$(cat \$RTC) - \$(cat \$SINCE) ))" > /dev/null
	doha_expect cin_window_rc "$(grep '^w=' "$cin/out")" w=0
	doha_expect cin_window_logs_alarm_on_resume "$(grep -c 'wakealarm on resume 1790099999 (since_epoch 1790000000), re-armed +' "$cin/calls")" 1
	doha_expect cin_window_armed_logged "$(grep -c 'cable-in: wakealarm armed +30 ' "$cin/calls")" 1
	doha_expect cin_window_never_zero_final "$(grep '^rtc' "$cin/calls" | tail -1 | grep -c 'rtc +')" 1
	doha_expect cin_window_deadline_rearmed "$(tail -1 "$cin/out"):$(grep -c 'bring-up deadline re-armed' "$cin/calls")" "$((3595 - $(cut -d. -f1 "$cin/upt"))):1"
	# the window gives up (no suspend without a wake) when the alarm will not hold
	doha_expect cin_window_not_held "$(ci 'ci_rtc_write() { :; }; ci_guard 30; ci_window 130')" rc=1
	doha_expect cin_window_not_held_logged "$(grep -c 'NOT held, ending the window early' "$cin/calls")" 1
	# traps re-arm the deadline (EXIT, TERM, INT) once the window wrote the alarm; no write otherwise
	for sg in "exit:exit 0" "term:kill -TERM \$BASHPID" "int:kill -INT \$BASHPID"; do
		ci "$fakertc; ci_traps; ci_guard 30; ci_arm 50 130; ${sg#*:}" > /dev/null
		doha_expect "cin_trap_${sg%%:*}_rearm" "$(grep '^rtc' "$cin/calls" | tail -1):$(echo $(( $(cat "$cin/rtc") - $(cat "$cin/since") )))" "rtc +3495:3495"
	done
	ci "$fakertc; ci_traps; ci_guard 30; exit 0" > /dev/null
	doha_expect cin_trap_no_alarm_no_write "$(grep -c '^rtc' "$cin/calls")" 0
	# phone script text: window end in boottime (up), no wall-clock loop, the window loop is the cable-in one
	doha_expect phone_window_boottime "$(sed -n '/^win() {/,/^settings put global stay_on/p' "$0" | grep -c 'date +%s) -lt')" 0
	doha_expect phone_window_uses_ci_window "$(sed -n '/^win() {/,/^settings put global stay_on/p' "$0" | grep -c 'ci_window \$ue')" 1
	# 783a: the faked battery state is reset on EXIT, TERM and INT, once, and only if it was faked
	for sg in "exit:exit 0" "term:kill -TERM \$BASHPID" "int:kill -INT \$BASHPID"; do
		ci "ci_traps; batt_unplug; ${sg#*:}" > /dev/null
		doha_expect "batt_trap_${sg%%:*}_reset" "$(grep -c 'dumpsys battery reset' "$cin/calls")" 1
	done
	ci 'ci_traps; batt_unplug; batt_restore; exit 0' > /dev/null
	doha_expect batt_reset_once "$(grep -c 'dumpsys battery reset' "$cin/calls")" 1
	ci 'ci_traps; kill -TERM $BASHPID' > /dev/null
	doha_expect batt_untouched_without_unplug "$(grep -c 'dumpsys battery' "$cin/calls")" 0
	# without ci_disconnect the traps leave USB alone
	ci 'ci_traps; exit 0' > /dev/null
	doha_expect cin_trap_untouched "$(cat "$cin/udc/soft_connect"):$(grep -c 'adb_enabled' "$cin/calls")" "init:0"
	# the disconnect comes after adb is off in the real script (order in the phone script text)
	doha_expect cin_disconnect_after_adb_off "$(grep -n -E 'adb_enabled 0|ci_disconnect$' "$0" | sed -n 's/^[0-9]*:\s*//p' | tr '\n' '|' | grep -c 'settings put global adb_enabled 0|.*ci_disconnect')" 1
	rm -rf "$cin"
	mk() { # label boottime mono success cc cap
		printf 'boottime %s monotonic %s date 0\nsuccess %s\n' "$2" "$3" "$4" > "$t/$1-stats.txt"
		echo "charge_counter=$5 capacity=$6 voltage_now=4000000 boottime=$2 monotonic=$3" > "$t/$1-gauge.txt"
	}
	chk() { # name expected-substring; runs verdict, expects it on the VERDICT line
		out=$(verdict "$t" 2>&1); v=$(echo "$out" | grep '^VERDICT:')
		case $v in *"$2"*) echo "ok   $1: $v";; *) echo "FAIL $1: wanted '$2', got:"; echo "$out"; doha_note_fail;; esac
	}
	# window 6300 s, asleep 6000 s each
	mk off-start 1000 1000 10 3800000 95; mk off-end 7300 1300 40 3790000 95
	mk on-start 7400 1400 40 3790000 95;  mk on-end 13700 1700 70 3780000 94
	chk "counter, equal" "NO MEASURABLE DIFFERENCE in counted charge"
	mk on-end 13700 1700 70 3770000 94
	chk "counter, on 10 mAh vs 20 mAh" "BT on drained 10.0 mAh more than BT off"
	mk on-start 7400 1400 40 3800000 95; mk on-end 13700 1700 70 3795000 95; mk off-end 7300 1300 40 3780000 94
	chk "counter, off more" "BT off drained 15.0 mAh more than BT on"
	mk off-start 1000 1000 10 0 95; mk off-end 7300 1300 40 0 94
	mk on-start 7400 1400 40 0 94; mk on-end 13700 1700 70 0 93
	chk "capacity, equal" "NO MEASURABLE DIFFERENCE by capacity"
	mk on-end 13700 1700 70 0 88
	chk "capacity, on 5 steps more" "BT on drained 5 % (200 mAh) more than BT off"
	mk on-end 20000 1700 70 0 88
	chk "unequal windows" "UNRELIABLE"
	# 1 % fallback thresholds: 80 / 40 / 16 h per window for 1 / 2 / 5 mA
	mk on-end 13700 1700 70 0 93
	out=$(verdict "$t" 2>&1)
	case $out in *"80 / 40 / 16 h per window"*) echo "ok   fallback thresholds 80/40/16 h";; *) echo "FAIL thresholds: $out"; fail=1;; esac
	# difference of exactly 2 steps is still inside the error bar; 3 is not
	mk on-end 13700 1700 70 0 92; chk "capacity, 2 steps = no verdict" "NO MEASURABLE DIFFERENCE by capacity"
	mk on-end 13700 1700 70 0 90; chk "capacity, 3 steps" "BT on drained 3 % (120 mAh) more than BT off"
	mk on-end 13700 1700 70 0 96; chk "capacity rose (charger blip)" "UNRELIABLE"
	# counter: edge cases (window 6300 s)
	mk off-start 1000 1000 10 3800000 95; mk off-end 7300 1300 40 3790000 95
	mk on-start 7400 1400 40 3790000 95;  mk on-end 13700 1700 70 3780000 94
	mk on-end 13700 1700 70 3850000 95; chk "counter rose (charger blip)" "UNRELIABLE"
	mk on-end 13700 1700 70 100000 94;  chk "counter reset to small value" "UNRELIABLE"
	mk on-end 13700 1700 70 0 94;       chk "counter reset to 0, falls back to capacity" "by capacity"
	# BT_ORDER "on off": the on window comes first in time; labels, not order, count
	mk on-start 1000 1000 10 3800000 95; mk on-end 7300 1300 40 3770000 94
	mk off-start 7400 1400 40 3790000 95; mk off-end 13700 1700 70 3780000 95
	chk "on-first order" "BT on drained 20.0 mAh"
	rm -f "$t/on-end-gauge.txt"
	chk "missing file" "NO DATA"
	rm -rf "$t"
	# silent alarm (#334/#367): run the phone script's own functions with fake am/content/sleep
	t=$(mktemp -d); mkdir "$t/bin"
	sed -n '/^# BEGIN silent-alarm/,/^# END silent-alarm/p' "$0" > "$t/fn.sh"
	printf '#!/bin/sh\necho "am $*" >> "$FAKELOG"\n' > "$t/bin/am"
	printf '#!/bin/sh\necho "content $*" >> "$FAKELOG"\ncase $(cat "$FAKERING") in\nsilent) echo "Row: 0 label=sleep256, ringtone=, vibrate=0";;\nloud) echo "Row: 0 label=sleep256, ringtone=content://x, vibrate=0";;\nvib) echo "Row: 0 label=sleep256, ringtone=, vibrate=1";;\nmixed) echo "Row: 0 label=sleep256, ringtone=, vibrate=0"; echo "Row: 1 label=sleep256, ringtone=, vibrate=1";;\nother) echo "Row: 0 label=other, ringtone=, vibrate=0";;\nfail) echo boom >&2; exit 1;;\nesac\n' > "$t/bin/content"
	printf '#!/bin/sh\n:\n' > "$t/bin/sleep"; chmod +x "$t/bin/"*
	sa() { # mode: prints "rc=N" and leaves the calls in $t/calls
		: > "$t/calls"; echo "$1" > "$t/ring"
		( export PATH=$t/bin:$PATH FAKELOG=$t/calls FAKERING=$t/ring; log() { echo "$*" >> "$t/calls"; }
		  . "$t/fn.sh"; set_alarm 7 5; echo "rc=$?" ) 2>&1 | tail -1
	}
	doha_expect silent_ok "$(sa silent)" rc=0
	doha_expect silent_no_dismiss "$(grep -c DISMISS_ALARM "$t/calls")" 0
	doha_expect silent_extras "$(grep -c 'SET_ALARM.*HOUR 7.*MINUTES 5.*RINGTONE silent.*VIBRATE false' "$t/calls")" 1
	doha_expect silent_logged "$(grep -c 'alarm instance: silent' "$t/calls")" 1
	for k in loud vib mixed other fail; do
		doha_expect "refuse_$k" "$(sa $k)" rc=1
		doha_expect "refuse_${k}_dismissed" "$(grep -c DISMISS_ALARM "$t/calls")" 1
	done
	doha_expect no_volume_command "$(grep -c -E 'media_session|--stream|cmd audio' "$t/calls")" 0
	rm -rf "$t"
	# every mode refuses before the log dir or any adb call (fake adb lists only TESTOTHER1)
	for m in "collect selftestrun" "selftestrun" "--wifi selftestrun" "btcompare selftestrun" "--cable-in selftestrun"; do
		doha_refusal_case "sleep-check ${m% *}" "$0" $m || doha_note_fail
	done
	# unplug wait (#232): default 60, override, cap, bad values
	doha_expect unplug_wait_default "$(unset UNPLUG_WAIT_MIN; unplug_wait_min)" "60"
	doha_expect unplug_wait_set "$(UNPLUG_WAIT_MIN=90 unplug_wait_min)" "90"
	doha_expect unplug_wait_cap "$(UNPLUG_WAIT_MIN=9999 unplug_wait_min)" "240"
	doha_expect unplug_wait_zero "$(UNPLUG_WAIT_MIN=0 unplug_wait_min; echo rc=$?)" "rc=1"
	doha_expect unplug_wait_junk "$(UNPLUG_WAIT_MIN=x unplug_wait_min; echo rc=$?)" "rc=1"
	# a late unplug that leaves too little before the timer is refused (rc 1 from wifi_fit)
	wifi_fit 14400 11000 105 0 >/dev/null; doha_expect late_unplug_refused "$?" "1"
	# recompute (backlog 749): the real p1222c-sleep run as fixture, no adb
	fx=$(dirname "$0")/fixtures/sleep256-p1222c
	out=$(recompute "$fx" 2>&1); rc=$?
	doha_expect recompute_window "$(echo "$out" | sed -n 1p)" "window 6374 s, asleep 6280 s (99 %)"
	doha_expect recompute_suspends "$(echo "$out" | sed -n 2p)" "25 suspends, longest awake gap 26 s"
	doha_expect recompute_pass "$(echo "$out" | grep -c '^PASS asleep 98.5 % >= 90 %')" 1
	doha_expect recompute_rc "$rc" 0
	doha_expect recompute_min_fail "$(recompute "$fx" 99.5 2>&1 | grep -c '^FAIL asleep')" 1
	t=$(mktemp -d); cp -r "$fx" "$t/r"; rm "$t/r/end-stats.txt"
	doha_expect recompute_trunc_stats "$(recompute "$t/r" 2>&1 | cut -c1-11; echo "rc=${PIPESTATUS[0]}")" "INCOMPLETE:
rc=3"
	cp "$fx/end-stats.txt" "$t/r/"; sed -i '/ done,/d' "$t/r/log.txt"
	doha_expect recompute_trunc_log "$(recompute "$t/r" 2>&1 | cut -c1-11)" "INCOMPLETE:"
	doha_expect recompute_cli "$(bash "$0" recompute "$fx" --min-asleep 50 | grep -c '^PASS asleep')" 1
	doha_expect recompute_usage "$(bash "$0" recompute 2>&1 | head -1 | cut -c1-6; echo "rc=${PIPESTATUS[0]}")" "usage:
rc=2"
	rm -rf "$t"
	# 781a: the host reconnects after the phone's end (planned end + margin), not at the planned end
	doha_expect wifi_reconnect_default "$(wifi_reconnect_at 1000 105 0)" $((1000 + 6300 + 120))
	doha_expect wifi_reconnect_margin "$(SLEEP_END_MARGIN=90 wifi_reconnect_at 1000 105 0)" $((1000 + 6300 + 90))
	doha_expect wifi_reconnect_btcompare "$(wifi_reconnect_at 0 10 1)" $((1200 + 180 + 120))
	doha_expect wifi_reconnect_after_phone_end "$(r=$(wifi_reconnect_at 1000 105 0); [ $r -ge $((1000 + 6300 + 60)) ] && echo ok)" ok
	# 783a (c18651): margin capped and validated, timer deadline fit, stale files, empty clocks, traps
	doha_expect margin_cap "$(SLEEP_END_MARGIN=99999 sleep_end_margin)" 300
	doha_expect margin_reconnect_capped "$(SLEEP_END_MARGIN=99999 wifi_reconnect_at 1000 105 0)" $((1000 + 6300 + 300))
	doha_expect margin_leading_zero "$(SLEEP_END_MARGIN=090 sleep_end_margin)" 90
	doha_expect pull_margin_default "$(unset PULL_MARGIN; pull_margin)" 300
	doha_expect pull_margin_set "$(PULL_MARGIN=120 pull_margin)" 120
	doha_expect pull_margin_junk "$(PULL_MARGIN=abc pull_margin 2> /dev/null)" 300
	doha_expect pull_margin_junk_warns "$(PULL_MARGIN=abc pull_margin 2>&1 > /dev/null | grep -c 'not a number')" 1
	doha_expect pull_margin_junk_fit "$(PULL_MARGIN=5m wifi_fit 7000 100 60 0 2> /dev/null)" "$(PULL_MARGIN=300 wifi_fit 7000 100 60 0)"
	doha_expect margin_junk "$(SLEEP_END_MARGIN=abc sleep_end_margin; echo "rc=$?")" "rc=1"
	doha_expect margin_empty_default "$(SLEEP_END_MARGIN= sleep_end_margin)" 120
	# 9000 s image, 120 min: left = 9000-5-up, overhead 70+120+300 = 490 s
	doha_expect fit_ok "$(wifi_fit 9000 600 120 0; echo "rc=$?")" "120
rc=0"
	doha_expect fit_exact "$(wifi_fit 9000 $((9000 - 5 - 7200 - 490)) 120 0; echo "rc=$?")" "120
rc=0"
	doha_expect fit_one_minute_short "$(wifi_fit 9000 $((9000 - 5 - 7200 - 490 + 1)) 120 0; echo "rc=$?")" "119
rc=0"
	doha_expect fit_shortened "$(wifi_fit 9000 1500 120 0; echo "rc=$?")" "116
rc=0"
	doha_expect fit_floor "$(wifi_fit 9000 $((9000 - 5 - 3600 - 490)) 120 0; echo "rc=$?")" "60
rc=0"
	doha_expect fit_below_floor "$(wifi_fit 9000 $((9000 - 5 - 3600 - 490 + 1)) 120 0; echo "rc=$?")" "59
rc=1"
	doha_expect fit_past_deadline "$(wifi_fit 9000 9100 120 0 >/dev/null; echo "rc=$?")" "rc=1"
	doha_expect fit_floor_env "$(wifi_fit 9000 1500 120 0 117 >/dev/null; echo "rc=$?")" "rc=1"
	doha_expect fit_btcompare "$(wifi_fit 9000 0 30 1; echo "rc=$?")" "30
rc=0"
	doha_expect fit_margin_counts "$(SLEEP_END_MARGIN=300 wifi_fit 9000 1500 120 0)" 113
	doha_expect fit_bad_margin_rc "$(SLEEP_END_MARGIN=x wifi_fit 9000 0 120 0 > /dev/null; echo "rc=$?")" "rc=2"
	t=$(mktemp -d); mkdir -p "$t/o/sleep256"; echo old > "$t/o/sleep256/log.txt"
	stale_aside "$t/o" > /dev/null
	doha_expect stale_gone "$([ -e "$t/o/sleep256" ] && echo there || echo gone)" gone
	doha_expect stale_kept "$(cat "$t"/o/sleep256.stale-*/log.txt)" old
	doha_expect stale_none "$(stale_aside "$t/none"; echo "rc=$?")" "rc=0"
	rm -rf "$t"
	# empty monotonic or boottime in the stats = INCONCLUSIVE, never 100 % asleep
	t=$(mktemp -d); fx=$(dirname "$0")/fixtures/sleep256-p1222c
	for w in end start; do
		cp -r "$fx" "$t/r"; sed -i '1s/ monotonic [0-9]* / monotonic /' "$t/r/$w-stats.txt"
		doha_expect "recompute_empty_mono_$w" "$(recompute "$t/r" 2>&1 | grep -c '^INCONCLUSIVE'; echo "rc=${PIPESTATUS[0]}")" "1
rc=3"
		rm -rf "$t/r"; cp -r "$fx" "$t/r"; sed -i '1s/^boottime [0-9]*/boottime /' "$t/r/$w-stats.txt"
		doha_expect "recompute_empty_boot_$w" "$(recompute "$t/r" 2>&1 | grep -c '^INCONCLUSIVE')" 1
		rm -rf "$t/r"
	done
	rm -rf "$t"
	# the phone script text: stale sleep256 lock released at start (after the one-instance mkdir,
	# before the log dir is wiped), battery reset through the trap, timeouts on the host's adb calls
	doha_expect phone_releases_stale_lock "$(sed -n '/^mkdir \/data\/local\/tmp\/sleep256.lock/,/^rm -rf \$D/p' "$0" | grep -c 'echo sleep256 > /sys/power/wake_unlock')" 1
	doha_expect host_pull_timeout "$(grep -c '^	*timeout -k 2 [0-9]* \$A pull' "$0")" 2
	doha_expect host_unlock_timeout "$(grep -c "^	*timeout -k 2 [0-9]* \$A shell 'echo sleep256 > /sys/power/wake_unlock'" "$0")" 1
	doha_selftest_end
}
# ---- #232 (backlog 749): offline verdict of a "run" ---------------------------
# recompute <rundir> [--min-asleep N]: reads only files of the run dir
# (<rundir>/sleep256/ or the sleep256 dir itself: start-stats.txt,
# end-stats.txt, log.txt) and prints what "run" printed ("window .. asleep ..")
# plus the suspend count, the longest awake gap and one PASS/FAIL line against
# the R1 thresholds (asleep >= N %, default 90, as p1223e-check.sh; at least one
# suspend). Awake gap = longest stretch of CLOCK_MONOTONIC (it stops in
# suspend) between start, the "awake:" lines of log.txt and the end.
# INCOMPLETE (rc 3) when a file is missing or log.txt has no "done" line: the
# run did not finish, the numbers would be wrong. No adb, no phone.
recompute() {
	local d=$1 min=${2:-90}
	[ -d "$d/sleep256" ] && d=$d/sleep256
	local x
	for x in start-stats end-stats log; do
		[ -r "$d/$x.txt" ] || { echo "INCOMPLETE: missing $d/$x.txt (run did not finish or was not pulled)"; return 3; }
	done
	grep -q '^[0-9:]* done' "$d/log.txt" || { echo "INCOMPLETE: no 'done' line in $d/log.txt (run did not finish)"; return 3; }
	# the clocks must be numbers: an empty monotonic would read as 100 % asleep
	local l
	for x in start end; do
		l=$(sed -n 1p "$d/$x-stats.txt")
		set -- $l
		{ [ "${1:-}" = boottime ] && [ "${3:-}" = monotonic ] && case "${2:-x}${4:-x}" in *[!0-9]*) false;; *) true;; esac; } ||
			{ echo "INCONCLUSIVE: no usable boottime/monotonic in $d/$x-stats.txt ('$l'): asleep time cannot be computed"; return 3; }
	done
	{ sed -n 1p "$d/start-stats.txt"; sed -n 's/^[0-9:]* awake:.*boottime \([0-9]*\) monotonic \([0-9]*\).*/awake \1 \2/p' "$d/log.txt"
	  sed -n 1p "$d/end-stats.txt"; awk '$1 == "success" { print "succ", $2, FILENAME }' "$d/start-stats.txt" "$d/end-stats.txt"; } |
	awk -v min="$min" '
		/^boottime/ { c++; b[c] = $2; m[c] = $4; next }
		/^awake/ { aw[++na] = $3; next }
		/^succ/ { s[++ns] = $2 }
		END { if (c < 2 || ns < 2) { print "INCOMPLETE: unreadable stats files"; exit 3 }
			len = b[2] - b[1]; asl = len - (m[2] - m[1]); n = s[2] - s[1]
			pc = len > 0 ? 100 * asl / len : 0
			prev = m[1]; mx = 0
			for (i = 1; i <= na; i++) { if (aw[i] - prev > mx) mx = aw[i] - prev; prev = aw[i] }
			if (m[2] - prev > mx) mx = m[2] - prev
			printf "window %d s, asleep %d s (%.0f %%)\n", len, asl, pc
			printf "%d suspends, longest awake gap %d s\n", n, mx
			if (len <= 0) { print "FAIL window length " len; exit 1 }
			rc = 0
			if (pc < min) { printf "FAIL asleep %.1f %% < %d %%\n", pc, min; rc = 1 }
			else printf "PASS asleep %.1f %% >= %d %%\n", pc, min
			if (n <= 0) { print "FAIL no suspend happened"; rc = 1 }
			else printf "PASS %d suspends\n", n
			exit rc }'
}
if [ "${1:-}" = selftest ]; then doha_int_default "$@"; selftest; exit $?; fi
if [ "${1:-}" = recompute ]; then
	m=90; [ "${3:-}" = --min-asleep ] && m=${4:-90}
	{ [ $# -eq 2 ] || [ $# -eq 4 ]; } && [ -n "${2:-}" ] || { echo "usage: $0 recompute <rundir> [--min-asleep N]"; exit 2; }
	recompute "$2" "$m"; exit $?
fi
if [ "${1:-}" = verdict ]; then
	[ $# -eq 2 ] || { echo "usage: $0 verdict <runname>"; exit 2; }
	verdict "$DOHA_LOGS/$2/sleep256"; exit $?
fi
if [ "${1:-}" = collect ]; then
	[ $# -eq 2 ] || { echo "usage: $0 collect <runname>"; exit 2; }
	doha_guard "$S" || exit 2; S=$DOHA_S   # before anything is created or any adb call
	out=$(doha_rundir "$2") || exit 2
	adb -s "$S" wait-for-device
	adb -s "$S" pull /data/local/tmp/sleep256 "$out" > /dev/null || { echo "pull failed"; exit 1; }
	cat "$out/sleep256/DONE" 2> /dev/null || echo "NO DONE marker: the run did not finish (read log.txt)"
	tail -3 "$out/sleep256/log.txt"
	# Enforcing is the default (#231): the cable-out suspend is one of its
	# open checks, so report the mode and the denials of this run.
	echo "selinux: $(adb -s "$S" shell getenforce | tr -d '\r'); avc denials in dmesg: $(adb -s "$S" shell 'dmesg | grep -c "avc: *denied"' | tr -d '\r') (shell-domain ones are known and harmless; any other while Enforcing is a failure)"
	echo "pulled to $out/sleep256; the phone still holds nothing. Now: mainline/android/test-boot.sh return <run> (host attached: wipe, bootloader, fastboot erase userdata; a plain doha_return.sh reboot hangs LineageOS, #232)"
	exit 0
fi
wifi=${WIFI:-0}
phone_only=${PHONE_ONLY:-0}
[ $phone_only = 1 ] && wifi=1
ci=0
[ "${1:-}" = --cable-in ] && { ci=1; shift; }
[ "${1:-}" = --wifi ] && { wifi=1; shift; }
cmp=0; order=${BT_ORDER:-off on}
if [ "${1:-}" = btcompare ]; then
	cmp=1; wifi=1; shift
	case $order in "off on"|"on off") ;; *) echo 'BT_ORDER must be "off on" or "on off"'; exit 2;; esac
	[ $phone_only = 1 ] && { echo "btcompare does not combine with PHONE_ONLY"; exit 2; }
fi
[ $# -ge 1 ] || { echo "usage: $0 [--wifi|--cable-in|btcompare] <runname> [minutes]"; exit 2; }
[ $ci = 1 ] && [ $(( wifi + cmp )) != 0 ] && { echo "--cable-in does not combine with --wifi, btcompare or PHONE_ONLY"; exit 2; }
run=$1; min=${2:-105}
case $min in ''|*[!0-9]*) echo "bad minutes '$min'"; exit 2;; esac
sleep_end_margin > /dev/null || { echo "SLEEP_END_MARGIN '${SLEEP_END_MARGIN:-}' is not a number of seconds"; exit 2; }
[ "${SLEEP_END_MARGIN:-0}" -le 300 ] 2> /dev/null || echo "note: SLEEP_END_MARGIN ${SLEEP_END_MARGIN} s is capped at 300 s"
doha_guard "${S:-}" || exit 2; S=$DOHA_S   # every mode, before the log dir is made or any adb call
out=$(doha_rundir "$run") || exit 2
# A second host instance (p1221z: adbd got the start command twice, 6 s
# apart, so every line in log.txt was doubled and the two scripts raced)
exec 9> /tmp/sleep-check.lock
flock -n 9 || { echo "another sleep-check.sh is running"; exit 2; }
stale_aside "$out"   # after the lock: a refused second instance must not move the first one's logs
A="adb -s $S"
$A root > /dev/null; sleep 3; $A wait-for-device
dev=$(mktemp)
cat > "$dev" <<'EOF'
#!/system/bin/sh
M=$1; W=$2; P=${3:-0}; C=${4:-0}; ORDER=${5:-off on}; CI=${6:-0}; D=/data/local/tmp/sleep256
# M*60 + date (1.77e9) must stay under 2^31 in 32-bit mksh: at most 6 digits, no leading zero
case "$M" in ''|*[!0-9]*|0[0-9]*) echo "sleep256: bad minutes '$M'" > /dev/kmsg; exit 2;; esac
[ ${#M} -le 6 ] || { echo "sleep256: bad minutes '$M'" > /dev/kmsg; exit 2; }
# one instance only: mkdir is atomic (the host removes a stale lock)
mkdir /data/local/tmp/sleep256.lock 2> /dev/null || { echo "sleep256: second instance, exiting" > /dev/kmsg; exit 1; }
# a sleep256 wake lock left by an earlier run whose host died would keep the phone awake all window
echo sleep256 > /sys/power/wake_unlock 2> /dev/null
rm -rf $D; mkdir -p $D
# adbd's stop below kills its whole cgroup, setsid or not: leave it.
echo $$ > /sys/fs/cgroup/cgroup.procs 2> /dev/null
batt() { dumpsys battery | awk '/^  level:/ { l = $2 } /^  status:/ { s = $2 } /^  AC powered:/ { a = $3 } /^  USB powered:/ { u = $3 } /^  Charge counter:/ { c = $3 } END { printf "level %s status %s ac %s usb %s charge_counter %s uAh", l, s, a, u, c }'; }
log() { echo "sleep256: $*" > /dev/kmsg; echo "$(date +%T) $*" >> $D/log.txt; }
up() { read u _ < /proc/uptime; echo ${u%.*}; }
mono() { awk '/^now at/ { print int($3 / 1000000000); exit }' /proc/timer_list; }
snap() {
	{ echo "boottime $(up) monotonic $(mono) date $(date +%s)"
	  for f in success fail failed_suspend last_failed_dev; do
		echo "$f $(cat /sys/power/suspend_stats/$f)"; done
	  echo "wake_lock $(cat /sys/power/wake_lock)"; } > $D/$1-stats.txt
	for w in /sys/class/wakeup/wakeup*; do
		echo "$(cat $w/name) active=$(cat $w/active_count) event=$(cat $w/event_count) wakeup=$(cat $w/wakeup_count) total_ms=$(cat $w/total_time_ms)"
	done > $D/$1-wakeup.txt
	cat /proc/interrupts > $D/$1-irq.txt
	grep -r . /sys/kernel/debug/qcom_stats > $D/$1-qcom_stats.txt 2>&1
	dumpsys deviceidle > $D/$1-deviceidle.txt
	dumpsys suspend_control_internal > $D/$1-suspend.txt 2>&1
	dumpsys alarm > $D/$1-alarm.txt
}
# Battery gauge (#334 item 5): sysfs charge_counter (uAh; 0 or missing when
# the image has no counter) and capacity at the window edges, with the clocks.
gauge() {
	b=
	for p in /sys/class/power_supply/*; do
		[ "$(cat $p/type 2> /dev/null)" = Battery ] && { b=$p; break; }
	done
	echo "charge_counter=$(cat $b/charge_counter 2> /dev/null) capacity=$(cat $b/capacity 2> /dev/null) voltage_now=$(cat $b/voltage_now 2> /dev/null) boottime=$(up) monotonic=$(mono)" > $D/$1gauge.txt
}
# Bluetooth on|off for one window of the comparison, waiting for the setting.
btset() {
	settings put global ble_scan_always_enabled 0
	if [ "$1" = on ]; then v=1; cmd bluetooth_manager enable > /dev/null 2>&1
	else v=0; cmd bluetooth_manager disable > /dev/null 2>&1; fi
	n=0
	while [ "$(settings get global bluetooth_on)" != $v ] && [ $n -lt 30 ]; do n=$((n + 1)); sleep 1; done
	sleep 10
	log "Bluetooth $1: bluetooth_on=$(settings get global bluetooth_on)"
}
# BEGIN silent-alarm (the selftest extracts this block)
# alarm_silent: 0 if every instance labelled sleep256 has an empty ringtone and
# vibrate=0 (row: "Row: 0 label=..., ringtone=, vibrate=0") and one exists.
alarm_silent() {
	r=$(content query --uri content://com.android.deskclock/instances --projection label:ringtone:vibrate 2> /dev/null | grep 'label=sleep256')
	[ -n "$r" ] && ! echo "$r" | grep -qv 'ringtone=, vibrate=0'
}
alarm_dismiss() {
	am start -a android.intent.action.DISMISS_ALARM \
		--es android.intent.extra.alarm.SEARCH_MODE android.all > /dev/null 2>&1
}
# set_alarm H M: silent alarm; refuses (dismissing it) when it isn't provably silent.
set_alarm() {
	am start -a android.intent.action.SET_ALARM \
		--ei android.intent.extra.alarm.HOUR $1 \
		--ei android.intent.extra.alarm.MINUTES $2 \
		--es android.intent.extra.alarm.MESSAGE sleep256 \
		--es android.intent.extra.alarm.RINGTONE silent \
		--ez android.intent.extra.alarm.VIBRATE false \
		--ez android.intent.extra.alarm.SKIP_UI true > /dev/null
	sleep 2
	if ! alarm_silent; then
		log "refusing: the DeskClock alarm is not shown as silent (empty ringtone, vibrate=0); dismissing it"
		alarm_dismiss
		return 1
	fi
	log "DeskClock alarm instance: silent (empty ringtone, vibrate=0), alarm stream not touched"
}
# END silent-alarm
# BEGIN cable-in
# --cable-in (CI=1): soft_connect disconnect once adb is off, so dwc3-link lets go
# and the phone can suspend with the cable in; connect + adb_enabled 1 on every
# exit. UDC is overridable for the host selftest only.
UDC=${UDC:-/sys/class/udc/4e00000.usb}
ci_off=
# The RTC wakealarm is shared with the bring-up timer (its deadline, timer - 5 s). The window
# arms it itself before every suspend opportunity: min(next check-in, deadline - boottime),
# never 0, so a hang in suspend with USB off still wakes by the deadline even if AlarmManager
# or DeskClock overwrote the alarm. All paths overridable for the host selftest only.
RTC=${RTC:-/sys/class/rtc/rtc0/wakealarm}
SINCE=${SINCE:-/sys/class/rtc/rtc0/since_epoch}
UPT=${UPT:-/proc/uptime}
SUSP=${SUSP:-/sys/power/suspend_stats/success}
DL=; ci_armed=; cs=
ci_rtc_write() { echo $1 > $RTC; }
ci_spin() { :; }
# isnum VALUE MAXDIGITS (#256, mksh $(( )) is 32-bit): digits only, no leading
# zero (octal), at most MAXDIGITS of them, so the arithmetic below cannot wrap.
isnum() {
	case "$1" in ''|*[!0-9]*|0[0-9]*) return 1;; esac
	[ ${#1} -le $2 ]
}
# ci_guard MIN: refuse unless the bring-up timer deadline (timer - 5 s - uptime)
# holds the window plus 5 min; 1 = refused, nothing touched.
ci_guard() {
	tmo=$(getprop ro.boot.doha.timeout)
	# init accepts 60..99999999 (8 digits); a 10-digit value would wrap to a small deadline
	isnum "$tmo" 8 || { log "cable-in: no usable ro.boot.doha.timeout ('$tmo'), refusing"; return 1; }
	isnum "$1" 6 || { log "cable-in: minutes '$1' not 1..6 digits, refusing"; return 1; }
	DL=$(( tmo - 5 ))
	left=$(( DL - $(up) ))
	if [ $left -lt $(( $1 * 60 + 300 )) ]; then
		log "cable-in: timer deadline only $left s away, needs $(( $1 * 60 + 300 )) s, refusing"
		return 1
	fi
}
# ci_held M: the wakealarm reads back as since_epoch + M (+-2). 32-bit shell: both are
# positive integers of up to 10 digits without a leading zero (octal in $(( ))). A 10-digit
# alarm may not start with 3-9 and a 10-digit epoch must be 1e9..2047, or the sums could wrap.
# Shorter epochs are fine: a phone whose RTC was never set reads 1970 (R1: since_epoch 4367435).
ci_held() {
	p=; q=; read p < $RTC; read q < $SINCE
	case "$p,$q" in ,*|*,|*[!0-9,]*) return 1;; esac
	case $p in ??????????) case $p in [3-9]*) return 1;; esac;; ???????????*) return 1;; esac
	case $q in 0*|???????????*) return 1;; ??????????) case $q in [01]*|20[0-3]*|204[0-6]*) ;; *) return 1;; esac;; esac
	case $p in 0*) return 1;; esac
	[ $p -ge $(( q + $1 - 2 )) ] && [ $p -le $(( q + $1 )) ]
}
# ci_arm NEXT [UE]: wakealarm = min(NEXT, UE - boottime, deadline - boottime), at least 1 (never 0),
# read back (one retry). Builtins only: right after an RTC wake Android may suspend again within
# ~100 ms with the alarm already used up. 1 = not held (caller must not suspend).
ci_arm() {
	ci_armed=x
	isnum "$1" 8 || { log "cable-in: bad check-in '$1'"; return 1; }
	isnum "$DL" 8 || { log "cable-in: no timer deadline known, wakealarm not written"; return 1; }
	u=; read u _ < $UPT; u=${u%.*}
	isnum "$u" 9 || { log "cable-in: unreadable uptime '$u'"; return 1; }
	m=$1; l=$(( DL - u )); [ $l -lt $m ] && m=$l
	if [ -n "${2:-}" ]; then l=$(( $2 - u )); [ $l -lt $m ] && m=$l; fi
	[ $m -lt 1 ] && m=1
	ci_armed=$m
	ci_rtc_write 0; ci_rtc_write +$m
	ci_held $m && return 0
	ci_rtc_write 0; ci_rtc_write +$m
	ci_held $m
}
# ci_rearm: back to the bring-up deadline (EXIT/TERM trap and window end), only once we wrote the alarm.
ci_rearm() {
	[ -n "$ci_armed" ] || return 0
	if ci_arm 99999999; then log "cable-in: bring-up deadline re-armed +$ci_armed"; else log "cable-in: deadline re-arm +$ci_armed NOT verified"; fi
}
# ci_wait: until the suspend count differs from $last (cs = the new count) or 5 s of
# boottime passed; builtins only. 0 = a suspend happened, 1 = none.
ci_wait() {
	t0=; read t0 _ < $UPT; t0=${t0%.*}
	isnum "$t0" 9 || return 1
	while :; do
		cs=; read cs < $SUSP; u=; read u _ < $UPT; u=${u%.*}
		isnum "$u" 9 || return 1
		[ -n "$cs" ] && [ "$cs" != "$last" ] && return 0
		[ $(( u - t0 )) -ge 5 ] && return 1
		ci_spin
	done
}
# ci_window UE: the cable-in window until boottime UE. Arm before each suspend opportunity,
# after every resume log what the alarm read (it should be used up or still ours, never a
# surprise) and arm again at once. 1 = the alarm would not hold: stop suspending.
ci_window() {
	last=; read last < $SUSP
	ci_arm 300 $1 || { log "cable-in: wakealarm +$ci_armed NOT held, ending the window early (no suspend without a wake)"; return 1; }
	log "cable-in: wakealarm armed +$ci_armed (deadline $DL, window end boottime $1)"
	while :; do
		u=; read u _ < $UPT; u=${u%.*}
		isnum "$u" 9 || { log "cable-in: unreadable uptime, ending the window"; return 1; }
		[ $u -ge $1 ] && return 0
		ci_wait; w=$?
		wp=; wq=; read wp < $RTC; read wq < $SINCE
		ci_arm 300 $1 || { log "cable-in: wakealarm +$ci_armed NOT held, ending the window early (no suspend without a wake)"; return 1; }
		if [ $w = 0 ]; then
			last=$cs
			log "awake: suspends $cs boottime $(up) irq $(cat /sys/power/pm_wakeup_irq 2> /dev/null); wakealarm on resume ${wp:-empty} (since_epoch $wq), re-armed +$ci_armed, reads $(cat $RTC 2> /dev/null)"
		fi
	done
}
ci_disconnect() {
	ci_off=1
	k=0
	until echo disconnect > $UDC/soft_connect 2>> $D/log.txt; do
		k=$((k + 1)); [ $k -ge 5 ] && { log "soft_connect disconnect failed 5 times"; return 1; }
		sleep 3
	done
	log "cable-in: soft_connect disconnect written"
}
ci_restore() {
	[ -n "$ci_off" ] || return 0
	ci_off=
	echo connect > $UDC/soft_connect 2>> $D/log.txt
	sleep 1
	settings put global adb_enabled 1
}
# batt_fake: set once `dumpsys battery unplug` ran; reset on every exit path (end, INT, TERM,
# abort), as ci_restore does for USB (c18651 finding 6).
batt_fake=
batt_unplug() { batt_fake=1; dumpsys battery unplug; }
batt_restore() {
	[ -n "$batt_fake" ] || return 0
	batt_fake=
	dumpsys battery reset
}
ci_traps() {
	trap 'ci_rearm; alarm_dismiss; ci_restore; batt_restore' EXIT
	trap 'alarm_dismiss; exit 143' TERM
	trap 'alarm_dismiss; exit 130' INT
}
# END cable-in
ci_traps
[ "$CI" = 1 ] && { ci_guard $M || { echo "aborted: cable-in guard $(date)" > $D/DONE; exit 2; }; }
mount -t debugfs debugfs /sys/kernel/debug 2> /dev/null
# "PM: Triggering wakeup from IRQ n" in the log (CONFIG_PM_DEBUG, #256)
echo 1 > /sys/power/pm_debug_messages 2> /dev/null
{ echo "device_idle_constants=$(settings get global device_idle_constants)"
  device_config list device_idle; getprop | grep -i 'suspend\|small_battery'; } > $D/config.txt
if [ "$P" = 1 ]; then
	# Phone-only: the owner unplugs the cable now. The battery service
	# shows the real state until "dumpsys battery unplug" below.
	log "waiting for the cable to be unplugged (up to 30 min)"
	n=0; g=0
	while [ $g -lt 3 ]; do
		if dumpsys battery | grep -Eq '^  (AC|USB|Wireless|Dock) powered: true'; then g=0; else g=$((g + 1)); fi
		n=$((n + 1))
		if [ $n -gt 900 ]; then
			log "cable not unplugged after 30 min, aborting"
			echo "aborted: no unplug $(date)" > $D/DONE
			exit 1
		fi
		sleep 2
	done
	log "cable gone, starting in 5 s"
	sleep 5
fi
win() {
L=$1
e=$(( $(date +%s) + M * 60 )); e=$(( e - e % 60 + 60 ))
# window end in boottime (the wall clock can be stepped by the network or DeskClock)
ue=$(( $(up) + e - $(date +%s) ))
set -- $(date -d @$e '+%H %M')
set_alarm $((10#$1)) $((10#$2)) || {
	echo "aborted: alarm not silent $(date)" > $D/DONE
	exit 2
}
B0=$(batt)
batt_unplug
snap ${L}start
gauge ${L}start
input keyevent KEYCODE_SLEEP
sleep 5
if [ "$W" = 1 ]; then
	log "${L}start (wifi): alarm $1:$2, screen $(dumpsys power | grep -o -m1 'mWakefulness=[A-Za-z]*'), adb stays on, battery $B0"
else
	log "${L}start: alarm $1:$2, screen $(dumpsys power | grep -o -m1 'mWakefulness=[A-Za-z]*'), adb and USB gadget off, battery $B0"
	settings put global adb_enabled 0
	svc usb setFunctions > /dev/null 2>&1
	[ "$CI" = 1 ] && { ci_disconnect || { echo "aborted: soft_connect disconnect failed $(date)" > $D/DONE; exit 3; }; }
fi
# cable-in: the alarm is ours before the first suspend opportunity (ci_window keeps it)
[ "$CI" = 1 ] && { ci_arm 300 $ue || { echo "aborted: wakealarm not held $(date)" > $D/DONE; exit 3; }; }
sleep 10
log "usb state $(getprop sys.usb.state), udc $(cat /sys/class/udc/*/state 2> /dev/null)"
last=$(cat /sys/power/suspend_stats/success)
if [ "$CI" = 1 ]; then
	ci_window $ue || log "cable-in: window ended early at boottime $(up)"
else
	while [ $(up) -lt $ue ]; do
		sleep 5
		s=$(cat /sys/power/suspend_stats/success)
		[ "$s" = "$last" ] && continue
		log "awake: suspends $s boottime $(up) monotonic $(mono) irq $(cat /sys/power/pm_wakeup_irq 2> /dev/null)"
		last=$s
	done
fi
echo sleep256 > /sys/power/wake_lock
[ "$CI" = 1 ] && ci_rearm
log "${L}alarm time reached, boottime $(up) monotonic $(mono)"
sleep 10
dumpsys audio > $D/audio.txt
alarm_dismiss
snap ${L}end
gauge ${L}end
log "${L}battery at end: $(batt)"
}
settings put global stay_on_while_plugged_in 0
if [ "$C" = 1 ]; then
	# BT comparison: the same window twice, Bluetooth set per window; the
	# wake lock of the first is released so the phone sleeps again.
	first=1
	for x in $ORDER; do
		[ $first = 1 ] || { echo sleep256 > /sys/power/wake_unlock; sleep 2; }
		first=0
		btset $x
		win "$x-"
	done
else
	win ""
fi
logcat -d -b all > $D/logcat.txt
dmesg > $D/dmesg.txt
batt_restore
ci_restore
[ "$W" = 1 ] || settings put global adb_enabled 1
if [ "$P" = 1 ]; then
	# Nobody comes to release the lock: marker first, then release, so the
	# phone sleeps until the logs are collected.
	sync
	echo "done $(date), $(cat /sys/power/suspend_stats/success) suspends, log.txt complete" > $D/DONE
	log "done, wake lock sleep256 released, DONE written; collect over USB"
	sync
	echo sleep256 > /sys/power/wake_unlock
else
	log "done, holding wake lock sleep256 until the host releases it"
fi
EOF
timeout -k 2 20 $A shell rmdir /data/local/tmp/sleep256.lock > /dev/null 2>&1   # stale lock of an earlier run
$A push "$dev" /data/local/tmp/sleep256.sh > /dev/null && rm -f "$dev"
if [ $wifi = 1 ]; then
	# Cable still in: Wi-Fi, IP, adb over TCP.
	st=$(timeout -k 2 20 $A shell cmd wifi status | tr -d '\r')
	echo "$st" | grep -q '^Wifi is connected' || { echo "Wi-Fi is not connected: $(echo "$st" | head -2)"; exit 1; }
	ip=$($A shell ip -4 addr show wlan0 | tr -d '\r' | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | head -1)
	[ -n "$ip" ] || { echo "no IPv4 address on wlan0"; exit 1; }
	T=$ip:5555
	# WoWLAN so a reconnect can wake the sleeping phone (#220); harmless if
	# the image lacks the service
	# WOW=0 (#256 "run A"): leave WoWLAN unarmed, to see whether the WLAN
	# firmware crash in suspend (p1222a) needs it. The phone then can't be
	# woken by the reconnect; the alarm wakes it and the host retries.
	[ "${WOW:-1}" = 0 ] || $A shell setprop persist.vendor.doha.adbwifi 1
	$A tcpip 5555 > /dev/null; sleep 3; $A wait-for-device
	adb connect $T | tail -1
	sleep 2
	doha_guard_tcp "$T" || { adb disconnect "$T" > /dev/null 2>&1; exit 2; }
	[ "$(adb -s $T shell id -u 2> /dev/null | tr -d '\r')" = 0 ] || { echo "adb over Wi-Fi ($T) doesn't answer as root"; exit 1; }
	echo "adbwifi service: $(adb -s $T shell 'getprop persist.vendor.doha.adbwifi; dmesg | grep -c doha-adbwifi' | tr '\r\n' '  ')(prop, kernel log lines; 0 lines = image lacks it)"
	echo "adb over Wi-Fi works: $T"
	echo "battery before unplug: $($A shell dumpsys battery | grep -E '^  (level|status):' | tr -d '\r\n')"
	echo
	# BT=on|off (#334 item 5): set Bluetooth before the run so a suspend
	# draw measured with it on can be compared with one with it off. Unset:
	# leave it as it is. (phone-only mode below always turns it off.)
	if [ $cmp = 1 ]; then
		echo "btcompare: two windows of $min min, Bluetooth order: $order (set by the phone script)"
	elif [ -n "${BT:-}" ] && [ $phone_only != 1 ]; then
		case $BT in on) bw=1; bc=enable;; off) bw=0; bc=disable;; *) echo "BT must be on or off"; exit 2;; esac
		$A shell cmd bluetooth_manager $bc > /dev/null 2>&1
		n=0
		while [ "$($A shell settings get global bluetooth_on | tr -d '\r')" != $bw ]; do
			n=$((n + 1)); [ $n -gt 30 ] && { echo "Bluetooth did not turn $BT"; exit 1; }
			sleep 1
		done
		sleep 5
		echo "Bluetooth $BT: bluetooth_on=$bw, $($A shell dumpsys bluetooth_manager | grep -m1 -i 'state:' | tr -d '\r')"
	else
		echo "Bluetooth left as is: bluetooth_on=$($A shell settings get global bluetooth_on | tr -d '\r')"
	fi
	if [ $phone_only = 1 ]; then
		# BT off: its stack watchdog killed run B (p1222d) and its wake lock kept the phone awake
		$A shell settings put global ble_scan_always_enabled 0
		$A shell cmd bluetooth_manager disable > /dev/null 2>&1
		$A shell svc bluetooth disable > /dev/null 2>&1
		n=0
		while [ "$($A shell settings get global bluetooth_on | tr -d '\r')" != 0 ]; do
			n=$((n + 1)); [ $n -gt 15 ] && { echo "Bluetooth did not turn off"; exit 1; }
			sleep 1
		done
		echo "Bluetooth off: bluetooth_on=0, $($A shell dumpsys bluetooth_manager | grep -m1 -i 'state:' | tr -d '\r')"
		tmo=$($A shell 'tr " " "\n" < /proc/cmdline | sed -n s/androidboot.doha.timeout=//p' | tr -d '\r')
		[ "${tmo:-0}" -ge $(( (min + 50) * 60 )) ] || { echo "bring-up timer $tmo s is shorter than $(( (min + 50) * 60 )) s (minutes + 50)"; exit 1; }
		echo "bring-up timer $tmo s"
	else
	uw=$(unplug_wait_min) || { echo "UNPLUG_WAIT_MIN '${UNPLUG_WAIT_MIN}' is not a number of minutes >= 1"; exit 1; }
	echo "=== UNPLUG THE USB CABLE NOW (leave the phone alone, screen on; waiting up to $uw min) ==="
	n=0
	while adb devices | grep -q "^$S"; do
		n=$((n + 1)); [ $n -gt $(( uw * 12 )) ] && { echo "cable not unplugged after $uw min"; exit 1; }
		sleep 5
	done
	echo "$(date +%T) cable gone"
	sleep 5
	adb -s $T shell id -u > /dev/null 2>&1 || { adb connect $T > /dev/null; sleep 2; }
	doha_guard_tcp "$T" || { adb disconnect "$T" > /dev/null 2>&1; exit 2; }
	echo "battery after unplug: $(adb -s $T shell dumpsys battery | grep -E '^  (level|status|USB powered):' | tr -d '\r\n')"
	A="adb -s $T"
	# SLEEP_AFTER_UNPLUG (#232, p1223e2-r1): a command run with the TCP
	# target after the cable is gone and before the phone script starts,
	# e.g. p1223e-check.sh releasing the wake lock its `ready` took (held
	# through the whole run, that lock kept p1223e2-r1 from suspending at
	# all). Non-zero: the run is not started.
	if [ -n "${SLEEP_AFTER_UNPLUG:-}" ]; then
		$SLEEP_AFTER_UNPLUG "$T" || { echo "after-unplug step failed: run NOT started (cable is out; the bring-up timer returns the phone)"; adb disconnect "$T" > /dev/null 2>&1; exit 3; }
	fi
	# Bring-up timer deadline (#232, c18651 finding 1): the unplug wait (up to UNPLUG_WAIT_MIN, default 60 min) and the
	# time since `ready` came out of the timer. Recompute what is left now; the window, the
	# alarm rounding, SLEEP_END_MARGIN and the log pull must fit, else shorten the window
	# (not below SLEEP_MIN_WINDOW minutes) or refuse. Nothing is on the phone yet that needs
	# undoing (its wake locks went with the after-unplug step; the phone script isn't started).
	tmo=$(timeout -k 2 20 adb -s $T shell 'tr " " "\n" < /proc/cmdline | sed -n s/androidboot.doha.timeout=//p' < /dev/null 2> /dev/null | tr -d '\r')
	upt=$(timeout -k 2 20 adb -s $T shell 'read u _ < /proc/uptime; echo ${u%.*}' < /dev/null 2> /dev/null | tr -d '\r')
	case "$upt" in ''|*[!0-9]*) echo "cannot read the phone's uptime over Wi-Fi: the bring-up timer deadline can't be checked, run NOT started"; adb disconnect "$T" > /dev/null 2>&1; exit 4;; esac
	case "$tmo" in
	'') echo "note: no androidboot.doha.timeout on the command line: no bring-up timer deadline to check" ;;
	*[!0-9]*) echo "androidboot.doha.timeout '$tmo' is not a number, run NOT started"; adb disconnect "$T" > /dev/null 2>&1; exit 4 ;;
	*)	fitmin=$(wifi_fit "$tmo" "$upt" "$min" $cmp "${SLEEP_MIN_WINDOW:-60}"); frc=$?
		if [ $frc != 0 ]; then
			echo "REFUSED: bring-up timer $tmo s, phone uptime $upt s: $(( tmo - 5 - upt )) s to the deadline fit only $fitmin min (need window + 70 s + SLEEP_END_MARGIN $(sleep_end_margin) s + log pull $(pull_margin) s), below the ${SLEEP_MIN_WINDOW:-60}-minute floor. Run NOT started, no wake lock is held by us; reboot the image (test-boot.sh restart) and unplug sooner (the late unplug ate the timer budget; UNPLUG_WAIT_MIN only sets how long the host waits, the timer needs minutes + 50 at the start and what is left after the unplug must still fit the window)."
			adb disconnect "$T" > /dev/null 2>&1
			exit 4
		fi
		if [ "$fitmin" -lt "$min" ]; then
			echo "WARN: shortening the window from $min to $fitmin min so the log pull ends before the bring-up timer (timer $tmo s, uptime $upt s now)"
			min=$fitmin
		else
			echo "bring-up timer: $(( tmo - 5 - upt )) s to the deadline, the $min-minute window and the pull fit"
		fi ;;
	esac
	fi
fi
if [ $ci = 1 ]; then
	tmo=$($A shell 'tr " " "\n" < /proc/cmdline | sed -n s/androidboot.doha.timeout=//p' | tr -d '\r')
	case "${tmo:-}" in ''|*[!0-9]*) echo "refusing --cable-in: no androidboot.doha.timeout on the command line"; exit 2;; esac
	[ "$tmo" -ge $(( min * 60 + 600 )) ] || { echo "refusing --cable-in: bring-up timer $tmo s is shorter than $(( min * 60 + 600 )) s (minutes + 10 min)"; exit 2; }
	echo "cable-in: USB gadget soft-disconnected on the phone, no unplug; bring-up timer $tmo s"
fi
timeout -k 2 20 $A shell "setsid sh /data/local/tmp/sleep256.sh $min $wifi $phone_only $cmp \"$order\" $ci < /dev/null > /dev/null 2>&1 &" < /dev/null ||
	{ echo "could not start the phone script (adb timed out or failed): run NOT started"; adb disconnect "${T:-}" > /dev/null 2>&1; exit 1; }
if [ $phone_only = 1 ]; then
	# Phone-only: the phone script waits for the unplug by itself.
	n=0
	until $A shell grep -q waiting /data/local/tmp/sleep256/log.txt 2> /dev/null; do
		n=$((n + 1)); [ $n -gt 10 ] && { echo "phone script did not start"; exit 1; }
		sleep 2
	done
	adb disconnect "$T" > /dev/null 2>&1
	echo "$(date +%T) phone script waiting for the unplug; run $min min after that."
	echo "=== UNPLUG THE CABLE NOW and leave the phone alone. Afterwards: $0 collect $run ==="
	exit 0
fi
t0=$(date +%s)
if [ $wifi = 1 ]; then
	# No contact until the end time: every poll would wake the phone.
	# (An open adb TCP session holds a wake lock too: disconnect.)
	sleep 5; adb disconnect $T > /dev/null
	end=$(wifi_reconnect_at $t0 $min $cmp)   # btcompare: two windows, plus rounding; plus the phone's rounding and done line
	echo "$(date +%T) started, $min min; no contact until $(date -d @$end +%T) (the phone's end plus a margin: an earlier reconnect keeps the last minute awake), then reconnecting to $T"
	sleep $((end - $(date +%s)))
	n=0; ok=0
	while [ $n -lt 60 ]; do   # about 20 minutes
		adb connect $T > /dev/null 2>&1
		if timeout -k 2 15 adb -s $T shell true > /dev/null 2>&1; then ok=1; break; fi
		n=$((n + 1)); sleep 15
	done
	[ $ok = 1 ] || { echo "no adb over Wi-Fi after 20 min: the alarm or Wi-Fi failed (IP changed?). Wait for the bring-up timer, then read pstore (sleep256: lines)."; exit 1; }
	doha_guard_tcp "$T" || { adb disconnect "$T" > /dev/null 2>&1; exit 2; }   # the phone that answers is still the test unit
	n=0
	# One quoted string: adb shell joins its arguments, so separate words
	# lose their quotes and the phone ran `grep -q ^[0-9:]* done log.txt`,
	# which matches every line (empty match): p1223e2-r1 pulled before the
	# end (#232).
	until timeout -k 2 15 $A shell "grep -q '^[0-9:]* done' /data/local/tmp/sleep256/log.txt" 2> /dev/null; do
		n=$((n + 1)); [ $n -gt 18 ] && break; sleep 10
	done
else
	echo "$(date +%T) started, $min min; waiting for adb (up to $((min + 20)) min)"
	sleep 60
	if ! timeout -k 2 $(( (min + 20) * 60 )) $A wait-for-device; then
		echo "no adb: the alarm or the adb restart failed. Wait for the bring-up timer, then read pstore (sleep256: lines) from LineageOS."
		exit 1
	fi
	sleep 20
fi
# timeouts: a Wi-Fi drop here must not hang the script with sleep256 still held (finish of
# p1223e-check.sh never runs until we return). One retry of the pull.
timeout -k 2 120 $A pull /data/local/tmp/sleep256 "$out" > /dev/null 2>&1 || {
	echo "WARN: log pull failed or timed out, retrying once"; sleep 5
	timeout -k 2 120 $A pull /data/local/tmp/sleep256 "$out" > /dev/null 2>&1 || echo "WARN: log pull failed: no logs pulled (the phone still has them in /data/local/tmp/sleep256)"; }
timeout -k 2 20 $A shell 'echo sleep256 > /sys/power/wake_unlock' < /dev/null > /dev/null 2>&1 || echo "WARN: could not release sleep256 (adb timed out): release it by hand"
[ -r "$out/sleep256/log.txt" ] || { echo "INCONCLUSIVE: no log.txt pulled to $out/sleep256"; exit 1; }
cat "$out/sleep256/log.txt"
if [ $cmp = 1 ]; then verdict "$out/sleep256"; exit $?; fi
for t in start end; do sed -n 1p "$out/sleep256/$t-stats.txt"; done |
	awk '{ b[NR] = $2; m[NR] = $4 } END {
		if (NR < 2 || b[1] !~ /^[0-9]+$/ || b[2] !~ /^[0-9]+$/ || m[1] !~ /^[0-9]+$/ || m[2] !~ /^[0-9]+$/) { print "INCONCLUSIVE: boottime/monotonic missing or empty in the stats files"; exit }
		d = b[2] - b[1]; s = d - (m[2] - m[1]);
		printf "window %d s, asleep %d s (%.0f %%)\n", d, s, d ? 100 * s / d : 0 }'
grep -h 'I device_idle' "$out/sleep256/logcat.txt" | tail -8
