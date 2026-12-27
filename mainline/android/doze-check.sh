#!/bin/bash
# Doze wake check for the mainline Android image (doha_android#256, backlog
# 263). Written at the desk, NOT yet run on the phone. Drives only the test
# unit (doha_guard). The source review behind every choice below is in
# docs/mainline/DOZE-ALARM.md.
#
# What it does: `dumpsys deviceidle force-idle` (deep Doze, needs no SIM or
# account), one DeskClock alarm (RTC_WAKEUP, whole minute, 60-120 s ahead) set
# through Android's own SET_ALARM intent, screen off, then it waits without
# talking to the phone (an open adb session holds it awake) and judges the wake:
#   PASS  the pm8xxx_rtc_alarm IRQ count in /proc/interrupts grew, and
#         DeskClock's own alarm event (logcat, wall clock) came in
#         [T, T+DZ_TOL] (T = alarm time, DZ_TOL default 5; nothing before T)
#   FAIL  count did not grow (never suspended, or the alarm never reached the
#         RTC), or the wake came late
# Exit 0 PASS, 1 FAIL, 2 usage/guard/setup errors.
#
# Usage: doze-check.sh run [--cable-in] <runname>      doze-check.sh selftest (fake adb)
# Env: DZ_LEAD (s, default 60: the alarm is the first whole minute at least
#      this far ahead), DZ_TOL (default 5), DZ_GRACE (s waited after the
#      alarm time, default 20), DZ_TCP=host:port (adb over Wi-Fi, see below),
#      DZ_WAKE_RE (logcat pattern for the wake event).
#      Logs: ~/doha/mainline/logs/<runname>/doze.txt (+ raw dumps).
# Needs: a test build (adb root) and DeskClock on the image (device.mk).
#
# Alarm mechanism. `cmd alarm` has only set-time, set-timezone and
# get-config-version (AlarmManagerService.ShellCmd, A17 source): no way to
# schedule an alarm from the shell. `am broadcast` can't carry a PendingIntent.
# So the alarm comes from DeskClock: `am start -a android.intent.action.
# SET_ALARM --ei ...HOUR/MINUTES --ez ...SKIP_UI true`. That makes a one-shot
# alarm (deleteAfterUse with SKIP_UI) and AlarmStateManager calls
# setAlarmClock + setExactAndAllowWhileIdle(RTC_WAKEUP). Whole minutes only,
# hence the 60-120 s lead. Order matters: force-idle FIRST, alarm second.
# DeviceIdleController refuses to go idle while a wake-from-idle alarm is
# less than min_time_to_alarm (30 min) away (isUpcomingAlarmClock), so an
# alarm set first would keep Doze out. Set while already IDLE, the alarm is
# delivered through Doze (alarm clocks and allow-while-idle alarms are). The
# alarm is set with the screen still on (an activity start on a dark screen is
# less reliable); force-idle holds with the screen on (mForceIdle).
#
# RTC path: AlarmManager arms CLOCK_REALTIME_ALARM (RTC_WAKEUP) timerfds. The
# kernel's alarmtimer arms the RTC only at suspend entry (alarmtimer_suspend:
# the earliest alarm becomes rtc_timer `rtctimer`, cancelled again at resume),
# via rtc_timer_start() into the same rtc->timerqueue that holds the /dev/rtc0
# and wakealarm alarm (aie_timer). The PM6125 RTC (qcom,pm8941-rtc) has ONE
# hardware alarm, set to the EARLIEST queue entry; after it fires
# rtc_timer_do_work() programs the next one. So an Android alarm does NOT
# displace the bring-up timer's alarm (nor the reverse): both sit in the queue,
# the earlier wakes the phone, the later is re-armed. If the bring-up deadline
# falls BEFORE the Android alarm, though, the timer fires first and reboots the
# phone: runs must leave the deadline later than the test. The script reads
# androidboot.doha.timeout and the uptime and refuses (exit 2) with less than
# 2*DZ_LEAD+120+DZ_GRACE s left. It NEVER writes /sys/class/rtc/rtc0/wakealarm
# or touches /dev/rtc0 (the timer's). Side effect: any RTC alarm IRQ ends the
# timer script's /dev/rtc0 read, it re-evaluates the time left and re-arms its
# own alarm.
#
# Why logcat and not dmesg for the wake time: printk timestamps come from
# sched_clock, which the kernel freezes in suspend (sched_clock_suspend), so
# "PM: suspend exit" has no wall-clock time. logcat -v epoch does. The wake
# time is therefore the first matching event at or after the alarm time T: the
# DeskClock alarm firing (default DZ_WAKE_RE: AlarmStateManager starts
# com.android.deskclock/.alarms.AlarmService, e.g. the events-buffer line
# "am_foreground_service_start: [0,com.android.deskclock/.alarms.AlarmService,..."
# seen in ~/doha/mainline/logs/p1221z-sleep/sleep256/logcat.txt). A generic
# wake (screen on, touch, charger, another RTC_WAKEUP alarm) does not count,
# and an event before T is ignored. An upper bound on the wake, a few hundred
# ms late at most. The
# RTC IRQ count is the hard evidence the RTC did it. dmesg's PM lines are saved.
#
# USB: the USB host keeps dwc3-link held and the phone never reaches s2idle
# with the cable in (sleep-check.sh, #195). Then the RTC IRQ count can't grow:
# FAIL with that hint (the alarm itself still rings). The real test is adb over
# Wi-Fi with the cable out: DZ_TCP=<ip>:5555 (doha-adbwifi service). The
# script guards the serial over USB first, connects the TCP endpoint
# (doha_guard_tcp checks it is the test unit), asks for the cable to be pulled,
# disconnects adb (an adb session holds a wake lock) and reconnects after the
# alarm. This script takes no wakelock in either mode.
#
# --cable-in (backlog 633; DZ_CABLE_IN=1 is the same): no unplug. The USB
# cable stays in and the phone helper tools/c620-cable-suspend.sh (hold mode,
# lib/doha-test.sh doha_cable_in_start) turns adb off and does `soft_connect
# disconnect` so dwc3-link lets go; it keeps the phone's USB off for the wait,
# then connects USB, turns adb back on and holds the wake lock "c620" until
# this script has pulled its log (DIR/c620). It needs the bring-up timer (this
# script refuses without it, and the helper refuses unless the deadline is at
# least hold + 60 s away), and it arms ONE RTC wake at the end of the hold
# (the only RTC write: by the phone, and it re-arms the deadline on every
# exit). Android's alarm still comes first and is what the verdict judges;
# the RTC IRQ count includes the helper's own end wake, so the late-wake rule
# (first wake event within DZ_TOL of the alarm) is the evidence, and a missed
# alarm shows as a wake only at the end of the hold. Default off: without the
# flag the unplug path below is unchanged. Not combined with DZ_TCP. Selftest
# only so far: never run on the phone.
#
# Restored on every exit (trap): `dumpsys deviceidle unforce`, the doze-check
# alarm dismissed (DISMISS_ALARM, which also stops it ringing), the screen
# woken again if it was on at the start. After cleanup the script checks
# DeskClock's alarm is gone and prints WARN if not.
#
# Silence (the owner forbids loud sounds from the phone). Not by volume: on
# the p1223b image the alarm stream range is [1..7], it can't reach 0, and the
# stream is never touched. The alarm is silent by construction: it is set with
# RINGTONE=silent (HandleApiCalls.getAlertFromIntent -> Alarm.NO_RINGTONE_URI,
# an empty URI) and VIBRATE=false, and AlarmKlaxon.start() plays a ringtone
# only if the instance's ringtone is not NO_RINGTONE_URI and vibrates only if
# mVibrate: with both off it starts neither player nor vibrator (DeskClock
# source, packages/apps/DeskClock). It also reads the new alarm instance back
# (content query on DeskClock's instances table, root) and, unless it shows an
# empty ringtone and vibrate=0, dismisses the alarm before it can ring and
# refuses (exit 2). A readback that fails also refuses: no proof, no alarm.
set -u
. "$(dirname "$0")/lib/doha-test.sh"

DZ_LEAD=${DZ_LEAD:-60} DZ_TOL=${DZ_TOL:-5} DZ_GRACE=${DZ_GRACE:-20}
DZ_LABEL=doze-check
DZ_WAKE_RE=${DZ_WAKE_RE:-com\.android\.deskclock/\.alarms\.AlarmService|Starting alarm}
IRQ_NAME=pm8xxx_rtc_alarm
# dz_sleep: the sleep runs in the background and the shell `wait`s for it, so a
# trapped signal runs its handler at once instead of after a long foreground
# sleep (bash defers traps until the foreground command ends; a `timeout`
# wrapper's SIGKILL follow-up would then skip cleanup). dz_cleanup kills it.
DZ_SLEEP_PID=''
dz_sleep() { ${DZ_SLEEP:-sleep} "$1" & DZ_SLEEP_PID=$!; wait "$DZ_SLEEP_PID"; DZ_SLEEP_PID=''; return 0; }
dz_note() { printf '%s\n' "$*" | tee -a "${DZ_LOG:-/dev/null}"; }

# dz_irq_total: sum of the per-CPU counts on the line named $IRQ_NAME in
# /proc/interrupts; "none" if there is no such line.
dz_irq_total() {
	doha_sh cat /proc/interrupts | awk -v n="$IRQ_NAME" '
		$0 ~ n { f = 1; for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) s += $i }
		END { if (f) print s + 0; else print "none" }'
}
# dz_clock: "<uptime_s> <epoch_s>" read in one shell call.
# shellcheck disable=SC2016 # runs on the phone
dz_clock() { doha_sh 'read up _ < /proc/uptime; echo ${up%.*} $(date +%s)'; }

# dz_verdict irq0 irq1 target_epoch logcat_epoch_text: prints "PASS|FAIL detail".
# The wake event is the first logcat line matching $DZ_WAKE_RE stamped at or
# after target (never before it); it must be within DZ_TOL s of it.
dz_verdict() {
	local a=$1 b=$2 t=$3 txt=$4 w d
	case $a$b in *none*) echo "FAIL no $IRQ_NAME line in /proc/interrupts (before '$a', after '$b')"; return ;; esac
	if [ "$b" -le "$a" ]; then
		echo "FAIL RTC IRQ count did not grow ($a -> $b): the phone never suspended (USB holds it awake: use DZ_TCP over Wi-Fi) or the alarm never reached the RTC"
		return
	fi
	w=$(printf '%s\n' "$txt" | awk -v t="$t" -v re="$DZ_WAKE_RE" \
		'$1 ~ /^[0-9]+\.[0-9]+$/ && $1 >= t && $0 ~ re { print $1; exit }')
	if [ -z "$w" ]; then
		echo "FAIL RTC IRQ count grew ($a -> $b) but no wake event matching '$DZ_WAKE_RE' at/after the alarm time in logcat"
		return
	fi
	d=$(awk -v w="$w" -v t="$t" 'BEGIN { printf "%.1f", w - t }')
	if awk -v d="$d" -v tol="$DZ_TOL" 'BEGIN { exit !(d <= tol) }'; then
		echo "PASS RTC IRQ $a -> $b, wake event ${d} s after the alarm time (limit ${DZ_TOL} s)"
	else
		echo "FAIL late wake: event ${d} s after the alarm time (limit ${DZ_TOL} s), RTC IRQ $a -> $b"
	fi
}

DZ_SCREEN_WAS_ON='' DZ_FORCED='' DZ_SET='' DZ_ALARMS0=0 DZ_CI=''
# dz_silent: 0 if there is at least one DeskClock instance labelled $DZ_LABEL
# and EVERY such row has an empty ringtone and vibrate=0. All, not any: a stale
# loud instance with the same label (an earlier run) would be dismissed by our
# cleanup too (DISMISS_ALARM matches by label) but could ring before that, so
# one loud row refuses the run. Row format: "Row: 0 label=..., ringtone=, vibrate=0".
dz_silent() {
	local rows
	rows=$(doha_sh "content query --uri content://com.android.deskclock/instances --projection label:ringtone:vibrate" 2> /dev/null | grep "label=$DZ_LABEL")
	[ -n "$rows" ] && ! printf '%s\n' "$rows" | grep -qv 'ringtone=, vibrate=0'
}
# shellcheck disable=SC2329 # runs from the EXIT trap
dz_cleanup() {
	trap - EXIT INT TERM HUP
	local left rc
	[ -n "${DOHA_S:-}" ] || return 0
	[ -z "$DZ_SLEEP_PID" ] || kill "$DZ_SLEEP_PID" 2> /dev/null
	# DZ_TCP mode: the USB serial is gone once the cable is out; talk to the
	# TCP endpoint from here on, whatever stage the run was interrupted at
	[ -z "${DZ_TCP:-}" ] || DOHA_S=$DZ_TCP
	if ! doha_adb_up && [ -n "${DZ_TCP:-}" ]; then adb connect "$DZ_TCP" > /dev/null 2>&1; sleep 2; fi
	if [ -n "$DZ_CI" ]; then
		# adb is off during the hold; one try at the end in case it is back
		# (e.g. a failed doha_cable_in_end), then restore like any other exit
		if ! doha_adb_up; then
			echo "NOTE: interrupted during the cable-in hold: adb is off. The phone restores USB by itself when its hold ends (or the bring-up timer reboots it); then run by hand: adb shell 'echo c620 > /sys/power/wake_unlock; dumpsys deviceidle unforce'" >&2
			return 0
		fi
		doha_sh 'echo c620 > /sys/power/wake_unlock' > /dev/null 2>&1
	fi
	if [ -n "$DZ_FORCED" ]; then
		doha_sh 'dumpsys deviceidle unforce' > /dev/null 2>&1 || echo "WARNING: deviceidle unforce failed: run it by hand" >&2
	fi
	if [ -n "$DZ_SET" ]; then
		doha_sh "am start -a android.intent.action.DISMISS_ALARM --es android.intent.extra.alarm.SEARCH_MODE android.label --es android.intent.extra.alarm.MESSAGE $DZ_LABEL" > /dev/null 2>&1
		dz_sleep 2
		# adb failure is not "0 entries": say so
		left=$(doha_sh 'dumpsys alarm'); rc=$?
		case $left in error:*) rc=1 ;; esac
		if [ "$rc" -ne 0 ]; then
			echo "WARN: cannot verify the doze-check DeskClock alarm is gone (adb failed, rc=$rc): it and force-idle may still be on the phone, dismiss and unforce by hand" >&2
		else
			left=$(printf '%s\n' "$left" | grep -c com.android.deskclock)
			if [ "${left:-0}" -gt "$DZ_ALARMS0" ]; then
				echo "WARN: the doze-check DeskClock alarm is still registered ($left entries, $DZ_ALARMS0 before): dismiss it by hand" >&2
			fi
		fi
	fi
	if [ -n "$DZ_SCREEN_WAS_ON" ]; then doha_sh 'input keyevent KEYCODE_WAKEUP' > /dev/null 2>&1; fi
	return 0
}

dz_run() {
	local run=$1 L clk up now T h m tgt_up rest tmo irq0 irq1 txt res i wait line hold v
	# #256: whole seconds, at most 5 digits, no leading zero (bash would read 08 as bad octal,
	# and a huge DZ_LEAD makes the alarm time `date -d @T` formats on the phone wrap)
	for v in DZ_LEAD DZ_GRACE DZ_UNPLUG DZ_CI_WAIT; do
		eval "i=\${$v:-1}"
		case $i in *[!0-9]*|0|0?*|??????*) echo "refusing: $v is not a whole number of seconds (1..99999, no leading zero)" >&2; return 2 ;; esac
	done
	doha_guard || return 2
	if [ -n "${DZ_CABLE_IN:-}" ] && [ -n "${DZ_TCP:-}" ]; then echo "--cable-in does not combine with DZ_TCP (Wi-Fi adb is the unplug path)" >&2; return 2; fi
	L=$(doha_logdir "$run") || return 2
	DZ_LOG=$L/doze.txt; : > "$DZ_LOG"
	if [ -n "${DZ_TCP:-}" ]; then
		adb connect "$DZ_TCP" > /dev/null 2>&1 || true
		doha_guard_tcp "$DZ_TCP" || return 2
	fi
	doha_root || { echo "adb root refused: a test build is needed" >&2; return 2; }
	# INT/TERM: clean up, then leave (returning would continue the run)
	trap dz_cleanup EXIT
	trap 'dz_cleanup; exit 130' INT
	trap 'dz_cleanup; exit 143' TERM
	trap 'dz_cleanup; exit 129' HUP
	DZ_SCREEN_WAS_ON=$(doha_sh 'dumpsys power' | grep -m1 -o 'mWakefulness=Awake')
	clk=$(dz_clock); up=${clk% *}; now=${clk#* }
	case $up$now in ''|*[!0-9]*) echo "cannot read the phone's clock ('$clk')" >&2; return 2 ;; esac
	T=$(( (now + DZ_LEAD + 59) / 60 * 60 ))
	tgt_up=$(( up + T - now ))
	# bring-up timer: its deadline must be later than this test
	tmo=$(doha_sh 'tr " " "\n" < /proc/cmdline | sed -n s/androidboot.doha.timeout=//p')
	if [ -n "$tmo" ]; then
		# init's rule (doha_timeout.sh): 60..99999999, no leading zero, else it uses 1800. Refuse
		# instead of guessing which deadline the phone really has (#256).
		case $tmo in ''|*[!0-9]*|0*|?????????*) echo "odd androidboot.doha.timeout '$tmo' (init takes 60..99999999 without a leading zero, else 1800)" >&2; return 2 ;; esac
		[ "$tmo" -ge 60 ] || { echo "odd androidboot.doha.timeout '$tmo' (below 60: init uses 1800)" >&2; return 2; }
		rest=$(( tmo - up ))
		if [ "$rest" -lt $(( 2 * DZ_LEAD + 120 + DZ_GRACE )) ]; then
			dz_note "refusing: the bring-up timer reboots the phone in about $rest s (androidboot.doha.timeout=$tmo, uptime $up); the deadline must be later than the alarm (+$(( T - now )) s) plus margin"
			return 2
		fi
		dz_note "bring-up timer: deadline in about $rest s, later than the alarm (+$(( T - now )) s): ok; it is not touched"
	elif [ -n "${DZ_CABLE_IN:-}" ]; then
		echo "refusing --cable-in: no androidboot.doha.timeout on the command line (the helper needs the timer deadline to size its alarm and re-arm it)" >&2
		return 2
	else
		dz_note "no androidboot.doha.timeout on the command line: no bring-up timer"
	fi
	irq0=$(dz_irq_total)
	dz_note "RTC IRQ ($IRQ_NAME) count before: $irq0"
	# Doze first (an alarm set first would keep it out), then the alarm
	DZ_FORCED=1  # before the call: a signal inside it must still unforce
	res=$(doha_sh 'dumpsys deviceidle force-idle')
	dz_note "force-idle: $res"
	if [ "$(doha_sh 'dumpsys deviceidle get deep')" != IDLE ]; then
		doha_fail "doze wake: could not enter deep Doze (deviceidle get deep is not IDLE)" | tee -a "$DZ_LOG"
		return 1
	fi
	h=$(doha_sh "date -d @$T +%H"); m=$(doha_sh "date -d @$T +%M")
	case $h$m in ''|*[!0-9]*) echo "cannot format the alarm time ('$h' '$m')" >&2; return 2 ;; esac
	h=$((10#$h)); m=$((10#$m))
	i=$(doha_sh 'dumpsys alarm' | grep -c com.android.deskclock); DZ_ALARMS0=$i
	DZ_SET=1  # before the call, same reason
	doha_sh "am start -a android.intent.action.SET_ALARM --ei android.intent.extra.alarm.HOUR $h --ei android.intent.extra.alarm.MINUTES $m --es android.intent.extra.alarm.MESSAGE $DZ_LABEL --es android.intent.extra.alarm.RINGTONE silent --ez android.intent.extra.alarm.VIBRATE false --ez android.intent.extra.alarm.SKIP_UI true" > "$L/am-start.txt" 2>&1
	dz_sleep 2
	doha_sh 'dumpsys alarm' > "$L/alarm-before.txt"
	if [ "$(grep -c com.android.deskclock "$L/alarm-before.txt")" -le "$i" ]; then
		doha_fail "doze wake: DeskClock registered no alarm (dumpsys alarm shows no new com.android.deskclock entry), see am-start.txt" | tee -a "$DZ_LOG"
		return 1
	fi
	doha_sh 'content query --uri content://com.android.deskclock/instances' > "$L/instances.txt" 2>&1
	if ! dz_silent; then
		dz_note "refusing: the DeskClock alarm is not shown as silent (empty ringtone, vibrate=0), see instances.txt; dismissing it"
		return 2
	fi
	dz_note "DeskClock alarm instance: silent (empty ringtone, vibrate=0), alarm stream not touched"
	wait=$(( T - now + DZ_GRACE ))
	dz_note "alarm set for $(printf '%02d:%02d' "$h" "$m") (epoch $T, uptime $tgt_up s), waiting $wait s"
	doha_sh 'input keyevent KEYCODE_SLEEP' > /dev/null
	if [ -n "${DZ_CABLE_IN:-}" ]; then
		hold=$(( wait + 20 ))
		doha_cable_in_start "$hold" || { doha_fail "doze wake: the cable-in helper did not start; nothing was disconnected" | tee -a "$DZ_LOG"; return 2; }
		DZ_CI=1
		dz_note "cable-in: USB off on the phone for about $hold s (helper c620.sh hold $hold, no unplug); waiting without talking to it"
		dz_sleep $(( hold + 25 )); wait=0
		doha_cable_in_end "$L" "${DZ_CI_WAIT:-180}" || { doha_fail "doze wake: adb did not come back after the cable-in hold (the helper restores USB at its end, or the bring-up timer reboots the phone)" | tee -a "$DZ_LOG"; return 1; }
		DZ_CI=''
	elif [ -n "${DZ_TCP:-}" ]; then
		DOHA_S=$DZ_TCP  # before the wait: cleanup must reach the phone over Wi-Fi
		dz_note ">>> OWNER: unplug the USB cable now (adb disconnects in ${DZ_UNPLUG:-20} s; the phone can only sleep without the cable)."
		dz_sleep "${DZ_UNPLUG:-20}"; wait=$(( wait - ${DZ_UNPLUG:-20} ))
		adb disconnect "$DZ_TCP" > /dev/null 2>&1
	fi
	[ "$wait" -gt 0 ] && dz_sleep "$wait"
	if [ -n "${DZ_TCP:-}" ]; then
		for i in 1 2 3 4 5 6; do adb connect "$DZ_TCP" > /dev/null 2>&1; doha_adb_up && break; dz_sleep 5; done
	fi
	if ! doha_adb_up; then
		doha_fail "doze wake: adb gone after the alarm time (phone off, rebooted by the bring-up timer, or Wi-Fi lost)" | tee -a "$DZ_LOG"
		return 1
	fi
	irq1=$(dz_irq_total)
	txt=$(doha_sh 'logcat -d -b all -v epoch' | tail -n 4000)
	printf '%s\n' "$txt" | doha_redact > "$L/logcat-tail.txt"
	doha_sh 'dmesg | grep -E "PM: suspend|rtc|wakeup"' | doha_redact > "$L/dmesg-pm.txt"
	doha_sh 'dumpsys alarm' > "$L/alarm-after.txt"
	dz_note "RTC IRQ count after: $irq1"
	res=$(dz_verdict "$irq0" "$irq1" "$T" "$txt")
	line="doze wake: ${res#* }"
	case $res in
	PASS*) doha_pass "$line"; echo "PASS $line" >> "$DZ_LOG" ;;
	*) doha_fail "$line"; echo "FAIL $line" >> "$DZ_LOG" ;;
	esac
	[ "$DOHA_FAIL" = 0 ]
}

# ---- selftest ---------------------------------------------------------------
# Fake adb. Clock: uptime 1000, epoch 1700000040 (so T = 1700000100 with
# DZ_LEAD=60, 60 s ahead). State files: irq0/irq1 (count before/after), irqnone
# (no such line), logcat (text), cmdline, gone (adb answers nothing), noalarm
# (DeskClock registers nothing), noidle (force-idle fails).
dz_fake() {
	local d=$1; mkdir -p "$d/bin"
	echo TESTUNIT01 > "$d/serial"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in
devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) [ -e "$d/gone" ] && exit 1; echo device; exit 0 ;;
root|wait-for-device|connect|disconnect) exit 0 ;; shell) shift ;; *) exit 0 ;; esac
[ -e "$d/gone" ] && exit 1
case "$*" in
true) exit 0 ;;
"id -u") echo 0 ;;
"getprop ro.serialno") cat "$d/serial" ;;
"dumpsys power") echo "  mWakefulness=$(cat "$d/wakeful" 2> /dev/null || echo Awake)" ;;
"cat /proc/interrupts")
	[ -e "$d/irqnone" ] && { echo "  1:  0  0  GICv3  27 Level  arch_timer"; exit 0; }
	n=$(cat "$d/irqcalls" 2> /dev/null || echo 0); echo $((n + 1)) > "$d/irqcalls"
	v=$(cat "$d/irq$n" 2> /dev/null || cat "$d/irq1")
	echo " 90:  $((v / 2)) $((v - v / 2)) 0 0 0 0 0 0  spmi-pmic-arb  8 Edge  pm8xxx_rtc_alarm" ;;
*"read up"*) echo "1000 $(cat "$d/epoch")" ;;
*"/proc/cmdline"*) sed -n 's/.*androidboot.doha.timeout=\([0-9]*\).*/\1/p' "$d/cmdline" 2> /dev/null ;;
"dumpsys deviceidle force-idle") if [ -e "$d/noidle" ]; then echo "Unable to go deep idle; not enabled"; else echo "Now forced in to deep idle mode"; fi ;;
"dumpsys deviceidle get deep") if [ -e "$d/noidle" ]; then echo ACTIVE; else echo IDLE; fi ;;
"dumpsys deviceidle unforce") echo "Light state: ACTIVE, deep state: ACTIVE" ;;
"dumpsys alarm") echo "  RTC_WAKEUP #0: Alarm{a type 0 com.android.settings}"
	[ -e "$d/amdone" ] && echo "  RTC_WAKEUP #1: Alarm{b type 0 com.android.deskclock}" ;;
"date -d @"*"%H") echo 23 ;;
"date -d @"*"%M") echo 08 ;;
"content query --uri content://com.android.deskclock/instances"*)
	[ -e "$d/amdone" ] || exit 0
	case $(cat "$d/ring" 2> /dev/null || echo silent) in
	silent) echo "Row: 0 label=doze-check, ringtone=, vibrate=0" ;;
	loud) echo "Row: 0 label=doze-check, ringtone=content://media/internal/audio/media/5, vibrate=0" ;;
	vib) echo "Row: 0 label=doze-check, ringtone=, vibrate=1" ;;
	mixed) echo "Row: 0 label=doze-check, ringtone=content://media/internal/audio/media/5, vibrate=0"
		echo "Row: 1 label=doze-check, ringtone=, vibrate=0" ;;
	esac ;; # "none": no output (unreadable)
*"c620/log.txt"*) cat "$d/c620log" 2> /dev/null || echo "100 c620: start N=0 wake=60 up=100" ;;
"am start -a android.intent.action.DISMISS_ALARM"*) [ -e "$d/nodismiss" ] || rm -f "$d/amdone" ;;
"am start -a android.intent.action.SET_ALARM"*) [ -e "$d/noalarm" ] || touch "$d/amdone"; echo "Starting: Intent" ;;
*logcat*) cat "$d/logcat" ;;
*dmesg*) echo "[ 1.0] PM: suspend exit" ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
	# sleep stand-in: a long wait (the alarm wait) makes adb "disappear"
	# (dropadb), sends INT to the run (intme, plus adb off with intgone), or
	# really sleeps 30 s (slow: the signal cases below)
	cat > "$d/fakesleep" <<SLP
#!/bin/bash
[ "\$1" -ge 30 ] && [ -e "$d/dropadb" ] && touch "$d/gone"
[ "\$1" -ge 30 ] && [ -e "$d/slow" ] && exec sleep 30
[ "\$1" -ge 30 ] && [ -e "$d/intgone" ] && touch "$d/gone"
[ "\$1" -ge 30 ] && [ -e "$d/intme" ] && kill -INT \$PPID
exit 0
SLP
	chmod +x "$d/fakesleep"
}
# dz_sigcase DIR SIG RC: start `doze-check.sh run` for real with INT and HUP
# ignored at entry (as under `&` or nohup) against the 30 s fake sleep, wait
# for the "waiting" note, send SIG, expect exit RC within 10 s and cleanup done.
dz_sigcase() {
	local d=$1 sg=$2 want=$3 pid i t0 rc
	cat "$d/log" >> "$d/all" 2> /dev/null; : > "$d/log"; rm -f "$d/irqcalls" "$d/amdone" "$d/gone" "$d/intme"
	echo 1700000040 > "$d/epoch"; echo 100 > "$d/irq0"; echo 101 > "$d/irq1"; echo silent > "$d/ring"; touch "$d/slow"
	rm -rf "$d/logs/sig$sg"
	bash -c 'trap "" INT HUP; exec bash "$0" run "$1"' "$0" "sig$sg" > "$d/sig.out" 2>&1 &
	pid=$!
	for i in $(seq 1 100); do grep -q 'waiting [0-9]* s' "$d/sig.out" && break; sleep 0.1; done
	t0=$(date +%s); kill -"$sg" "$pid"; wait "$pid"; rc=$?
	rm -f "$d/slow"
	doha_expect "sig_${sg}_rc" "$rc" "$want"
	doha_expect "sig_${sg}_prompt" "$([ $(( $(date +%s) - t0 )) -le 10 ] && echo fast || echo slow)" fast
	doha_expect "sig_${sg}_cleanup" "$(grep -c -E 'deviceidle unforce$|DISMISS_ALARM' "$d/log")" 2
	doha_expect "sig_${sg}_no_verdict" "$(grep -c -E '^(PASS|FAIL) doze wake' "$d/sig.out")" 0
	pkill -f "sleep 30" -P "$pid" 2> /dev/null; true
}
dz_selftest() {
	local t oldpath=$PATH out T=1700000100
	t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0; dz_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_LOGS=$t/logs DZ_SLEEP=$t/fakesleep DOHA_ROOT_SLEEP=0 DOHA_POLL=0; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL DZ_TCP
	has() { echo "$out" | grep -qE "$1" && echo ok || echo no; }
	go() { # name: one run with the state files already set; the call log is per case
		cat "$t/log" >> "$t/all" 2> /dev/null; : > "$t/log"; rm -f "$t/irqcalls" "$t/amdone"
		out=$( ( DOHA_PASS=0 DOHA_FAIL=0; dz_run "$1" ) 2>&1; echo "rc=$?" ); }
	base() { echo 1700000040 > "$t/epoch"; echo 100 > "$t/irq0"; echo 101 > "$t/irq1"
		printf '%s.500 1 1 I am_foreground_service_start: [0,com.android.deskclock/.alarms.AlarmService,0,SYSTEM_ALLOW_LISTED]\n' "$((T + 1))" > "$t/logcat"
		echo silent > "$t/ring"; rm -f "$t/nodismiss" "$t/intme" "$t/intgone" "$t/slow" "$t/rawalarm" "$t/gone" "$t/dropadb" "$t/noalarm" "$t/noidle" "$t/irqnone" "$t/cmdline" "$t/c620log"; unset DZ_CABLE_IN; }
	# PASS: wake on time
	base; go ok1
	doha_expect pass_rc "$(has 'rc=0')" ok
	doha_expect pass_line "$(has 'PASS doze wake: RTC IRQ 100 -> 101, wake event 1.5 s after')" ok
	doha_expect alarm_time "$(has 'alarm set for 23:08 .epoch 1700000100, uptime 1060')" ok
	doha_expect restores "$(grep -c -E 'deviceidle unforce$|DISMISS_ALARM|input keyevent KEYCODE_WAKEUP$' "$t/log")" 3
	doha_expect no_volume_touch "$(grep -c -E 'media_session|--stream|cmd audio' "$t/log")" 0
	doha_expect silent_readback_logged "$(has 'DeskClock alarm instance: silent')" ok
	doha_expect silent_extras "$(grep -c 'SET_ALARM.*alarm.RINGTONE silent.*alarm.VIBRATE false' "$t/log")" 1
	doha_expect force_idle_before_alarm "$(grep -n -E 'force-idle$|SET_ALARM' "$t/log" | sed 's/.*\(force-idle\|SET_ALARM\).*/\1/' | tr '\n' ' ')" "force-idle SET_ALARM "
	# FAIL: no RTC IRQ
	base; echo 100 > "$t/irq1"; go f1
	doha_expect noirq_rc "$(has 'rc=1')" ok
	doha_expect noirq_line "$(has 'FAIL doze wake: RTC IRQ count did not grow .100 -> 100.*USB')" ok
	base; touch "$t/irqnone"; go f2
	doha_expect noline "$(has 'FAIL .*no pm8xxx_rtc_alarm line')" ok
	# FAIL: late wake
	base; printf '%s.000 1 1 I am_foreground_service_start: [0,com.android.deskclock/.alarms.AlarmService,0]\n' "$((T + 9))" > "$t/logcat"; go f3
	doha_expect late_rc "$(has 'rc=1')" ok
	doha_expect late_line "$(has 'FAIL doze wake: late wake: event 9.0 s')" ok
	# exactly at the limit passes; events before the window are ignored
	base; printf '%s.000 1 1 I X: Starting alarm\n' "$((T + 5))" > "$t/logcat"; go e1
	doha_expect limit_pass "$(has 'PASS doze wake: .*5.0 s')" ok
	base; printf '%s.000 1 1 I X: Starting alarm\n%s.000 1 1 I X: Starting alarm\n' "$((T - 100))" "$((T + 2))" > "$t/logcat"; go e2
	doha_expect old_event_ignored "$(has 'PASS .*2.0 s after')" ok
	base; : > "$t/logcat"; go e3
	doha_expect no_wake_event "$(has 'FAIL .*no wake event matching')" ok
	# wake 3 s BEFORE T (inside the old [T-5, T+5] window) must not pass
	base; printf '%s.000 1 1 I X: Starting alarm\n' "$((T - 3))" > "$t/logcat"; go e4
	doha_expect early_wake_fails "$(has 'FAIL .*no wake event matching')" ok
	# a generic wake (screen on, touch) in the window is not the test's alarm
	base; printf '%s.000 1 1 I PowerManagerService: Waking up from Asleep (uid 1000)\n%s.000 1 1 I WindowManager: screen_toggled\n' "$((T + 1))" "$((T + 2))" > "$t/logcat"; go e5
	doha_expect generic_wake_fails "$(has 'FAIL .*no wake event matching')" ok
	# a generic wake first, the DeskClock alarm later but in time: PASS on the alarm
	base; printf '%s.000 1 1 I PowerManagerService: Waking up from Asleep\n%s.000 1 1 I am_foreground_service_start: [0,com.android.deskclock/.alarms.AlarmService,0]\n' "$((T + 1))" "$((T + 3))" > "$t/logcat"; go e6
	doha_expect alarm_event_pass "$(has 'PASS .*3.0 s after')" ok
	# adb gone after the alarm time
	base; touch "$t/dropadb"; go g1
	doha_expect adbgone_line "$(has 'FAIL doze wake: adb gone after the alarm time')" ok
	doha_expect adbgone_rc "$(has 'rc=1')" ok
	# setup failures still restore
	base; touch "$t/noalarm"; go s1
	doha_expect noalarm "$(has 'FAIL doze wake: DeskClock registered no alarm')" ok
	doha_expect noalarm_restores "$(grep -c 'deviceidle unforce$' "$t/log")" 1
	base; touch "$t/noidle"; go s2
	doha_expect noidle "$(has 'FAIL doze wake: could not enter deep Doze')" ok
	doha_expect noidle_restores "$(grep -c 'deviceidle unforce$' "$t/log")" 1
	# readback not silent (loud ringtone, vibration, unreadable): dismissed, refused, no wait
	for k in loud vib none; do
		base; echo $k > "$t/ring"; go "v1$k"
		doha_expect "notsilent_${k}_refused" "$(has 'refusing: the DeskClock alarm is not shown as silent')" ok
		doha_expect "notsilent_${k}_rc" "$(has 'rc=2')" ok
		doha_expect "notsilent_${k}_dismissed" "$(grep -c -E 'DISMISS_ALARM' "$t/log")" 1
		doha_expect "notsilent_${k}_unforce" "$(grep -c 'deviceidle unforce$' "$t/log")" 1
		doha_expect "notsilent_${k}_no_wait" "$(echo "$out" | grep -c -E 'waiting [0-9]+ s')" 0
	done
	# a stale loud row with the same label next to the new silent one: refuse (all rows must be silent)
	base; echo mixed > "$t/ring"; go v2
	doha_expect notsilent_mixed_refused "$(has 'refusing: the DeskClock alarm is not shown as silent')" ok
	doha_expect notsilent_mixed_rc "$(has 'rc=2')" ok
	# alarm still there after the dismiss: WARN
	base; touch "$t/nodismiss"; go w1
	doha_expect warn_alarm_left "$(has 'WARN: the doze-check DeskClock alarm is still registered')" ok
	base; go w2
	doha_expect no_warn_when_gone "$(echo "$out" | grep -c 'WARN')" 0
	# INT during the alarm wait: cleanup, then exit (not on into the verdict)
	base; touch "$t/intme"; go i1
	doha_expect int_exits "$(has 'rc=130')" ok
	doha_expect int_no_verdict "$(echo "$out" | grep -c -E 'PASS|FAIL')" 0
	doha_expect int_cleanup "$(grep -c -E 'deviceidle unforce$|DISMISS_ALARM' "$t/log")" 2
	# adb lost at cleanup: the alarm check must say so, not stay silent as with 0 matches
	base; touch "$t/intgone" "$t/intme"; go w3
	doha_expect cleanup_adb_lost_warns "$(has 'WARN: cannot verify the doze-check DeskClock alarm is gone')" ok
	doha_expect cleanup_adb_lost_not_still_registered "$(echo "$out" | grep -c 'still registered')" 0
	# DZ_TCP: INT during the unplug wait; cleanup must address host:port, not the unplugged USB serial
	base; touch "$t/intme"; DZ_TCP=1.2.3.4:5555 DZ_UNPLUG=40 go t1
	doha_expect tcp_int_rc "$(has 'rc=130')" ok
	doha_expect tcp_unplug_prompt_seen "$(has 'OWNER: unplug')" ok
	doha_expect tcp_cleanup_unforce_on_tcp "$(grep -c -e '-s 1.2.3.4:5555 shell dumpsys deviceidle unforce$' "$t/log")" 1
	doha_expect tcp_cleanup_dismiss_on_tcp "$(grep -c -e '-s 1.2.3.4:5555 shell am start -a android.intent.action.DISMISS_ALARM' "$t/log")" 1
	# signals against a real (30 s) sleep: the trap runs at once, for TERM, HUP and INT, and INT also
	# when the script was started with INT and HUP ignored (`&`, nohup: `run` must reset them)
	for sg in TERM:143 HUP:129 INT:130; do
		dz_sigcase "$t" "${sg%:*}" "${sg#*:}"
	done
	# a failed cable-in end with adb back: force-idle, alarm and the c620 wake lock are still undone
	base; echo 'x androidboot.doha.timeout=86400 y' > "$t/cmdline"
	orig_end=$(declare -f doha_cable_in_end); doha_cable_in_end() { return 1; }
	DZ_CABLE_IN=1 go ci7; eval "$orig_end"
	doha_expect cablein_end_failed_rc "$(has 'rc=1')" ok
	doha_expect cablein_end_failed_unforce "$(grep -c 'deviceidle unforce$' "$t/log")" 1
	doha_expect cablein_end_failed_dismiss "$(grep -c 'DISMISS_ALARM' "$t/log")" 1
	doha_expect cablein_end_failed_wakelock "$(grep -c 'echo c620 > /sys/power/wake_unlock' "$t/log")" 1
	# bring-up timer: refuse if its deadline is too close (nothing forced), accept if later
	base; echo 'x androidboot.doha.timeout=1100 y' > "$t/cmdline"; go b1
	doha_expect timer_close_refused "$(has 'refusing: the bring-up timer reboots')" ok
	doha_expect timer_close_rc "$(has 'rc=2')" ok
	doha_expect timer_close_no_doze "$(grep -c 'force-idle' "$t/log")" 0
	base; echo 'x androidboot.doha.timeout=86400 y' > "$t/cmdline"; go b2
	doha_expect timer_far_ok "$(has 'bring-up timer: deadline in about .* later than the alarm')" ok
	doha_expect timer_far_rc "$(has 'rc=0')" ok
	# --cable-in (backlog 633): the phone helper does the USB off, no unplug message
	export DZ_CI_WAIT=2
	base; echo 'x androidboot.doha.timeout=86400 y' > "$t/cmdline"; DZ_CABLE_IN=1 go ci1
	doha_expect cablein_rc "$(has 'rc=0')" ok
	doha_expect cablein_pass "$(has 'PASS doze wake: RTC IRQ 100 -> 101')" ok
	doha_expect cablein_no_unplug_prompt "$(echo "$out" | grep -c 'OWNER: unplug')" 0
	doha_expect cablein_pushed "$(grep -c 'push .*tools/c620-cable-suspend.sh /data/local/tmp/c620.sh' "$t/log")" 1
	doha_expect cablein_started_with_hold "$(grep -c 'setsid sh /data/local/tmp/c620.sh hold 100 ' "$t/log")" 1
	doha_expect cablein_order "$(grep -n -E 'force-idle$|SET_ALARM|c620.sh hold|wake_unlock' "$t/log" | sed 's/.*\(force-idle\|SET_ALARM\|c620.sh hold\|wake_unlock\).*/\1/' | tr '\n' ' ')" "force-idle SET_ALARM c620.sh hold wake_unlock "
	doha_expect cablein_pulls_log "$(grep -c 'pull /data/local/tmp/c620 ' "$t/log")" 1
	doha_expect cablein_restores "$(grep -c -E 'deviceidle unforce$|DISMISS_ALARM' "$t/log")" 2
	# no timer: refused before Doze is forced or anything is pushed
	base; DZ_CABLE_IN=1 go ci2
	doha_expect cablein_no_timer_rc "$(has 'rc=2')" ok
	doha_expect cablein_no_timer_msg "$(has 'refusing --cable-in: no androidboot.doha.timeout')" ok
	doha_expect cablein_no_timer_untouched "$(grep -c -E 'force-idle|push|c620.sh' "$t/log")" 0
	# the helper refuses (timer too close for the hold): nothing was disconnected, rc 2, state restored
	base; echo 'x androidboot.doha.timeout=86400 y' > "$t/cmdline"; echo "100 c620: hold 100 s: timer deadline only 90 s away (needs hold + 60), refusing" > "$t/c620log"; DZ_CABLE_IN=1 go ci3
	doha_expect cablein_helper_refused_rc "$(has 'rc=2')" ok
	doha_expect cablein_helper_refused_msg "$(has 'cable-in helper did not start; nothing was disconnected')" ok
	doha_expect cablein_helper_refused_restores "$(grep -c 'deviceidle unforce$' "$t/log")" 1
	# adb never comes back after the hold
	base; echo 'x androidboot.doha.timeout=86400 y' > "$t/cmdline"; touch "$t/dropadb"; DZ_CABLE_IN=1 go ci4
	doha_expect cablein_adbgone_rc "$(has 'rc=1')" ok
	doha_expect cablein_adbgone_msg "$(has 'FAIL doze wake: adb did not come back after the cable-in hold')" ok
	# INT while the phone's USB is off: no phone commands, a note on how to finish by hand
	base; echo 'x androidboot.doha.timeout=86400 y' > "$t/cmdline"; touch "$t/intme" "$t/intgone"; DZ_CABLE_IN=1 go ci5
	doha_expect cablein_int_rc "$(has 'rc=130')" ok
	doha_expect cablein_int_note "$(has 'NOTE: interrupted during the cable-in hold')" ok
	doha_expect cablein_int_no_unforce "$(grep -c 'deviceidle unforce$' "$t/log")" 0
	# not with the Wi-Fi unplug path
	base; echo 'x androidboot.doha.timeout=86400 y' > "$t/cmdline"; DZ_CABLE_IN=1 DZ_TCP=1.2.3.4:5555 go ci6
	doha_expect cablein_tcp_refused "$(has 'does not combine with DZ_TCP')" ok
	doha_expect cablein_tcp_rc "$(has 'rc=2')" ok
	# the flag parses; default off: the plain run pushes nothing
	base; go plain; doha_expect default_off_no_push "$(grep -c -E 'push|c620' "$t/log")" 0
	unset DZ_CI_WAIT
	# #256: bad numbers refuse before anything is set (no force-idle, no alarm)
	for v in DZ_LEAD=08 DZ_LEAD=3000000000 DZ_GRACE=0x10 DZ_UNPLUG=-1 DZ_CI_WAIT=007 DZ_LEAD=0 DZ_GRACE=0 DZ_UNPLUG=0 DZ_CI_WAIT=0; do
		base; : > "$t/all"; : > "$t/log"; export "$v"; go "num_${v%%=*}"; DZ_LEAD=60 DZ_GRACE=20; unset DZ_UNPLUG DZ_CI_WAIT; n=${v//=/_}
		doha_expect "num_${n}_rc" "$(has 'rc=2')" ok
		doha_expect "num_${n}_msg" "$(has "refusing: ${v%%=*} is not a whole number")" ok
		doha_expect "num_${n}_nothing_set" "$(grep -c -E 'deviceidle|SET_ALARM|KEYCODE_SLEEP' "$t/log")" 0
	done
	# #256: timeouts outside init's rule (leading zero, 9+ digits, below 60) refuse before force-idle
	for v in 0090 3000000000 30; do
		base; echo "x androidboot.doha.timeout=$v y" > "$t/cmdline"; go tmo_$v
		doha_expect "tmo_${v}_rc" "$(has 'rc=2')" ok
		doha_expect "tmo_${v}_msg" "$(has "odd androidboot.doha.timeout '$v'")" ok
		doha_expect "tmo_${v}_nothing_set" "$(grep -c -E 'deviceidle force|SET_ALARM|KEYCODE_SLEEP' "$t/log")" 0
	done
	# never touches the RTC alarm, settings or wake locks
	cat "$t/log" >> "$t/all"
	grep -E 'wakealarm|/dev/rtc|settings put|svc |setprop|wake_lock' "$t/all" > "$t/bad" || true
	doha_expect never_touches_rtc "$([ -s "$t/bad" ] && head -3 "$t/bad" || echo clean)" clean
	PATH=$oldpath
	doha_refusal_case doze-check.sh "$0" run selftestrun
	rm -rf "$t"; doha_summary "doze-check.sh selftest"
}

case ${1:-} in
selftest) doha_int_default "$@"; dz_selftest; exit $? ;;
run) doha_int_default "$@"; shift
	if [ "${1:-}" = --cable-in ]; then DZ_CABLE_IN=1; shift; fi
	[ -n "${1:-}" ] || { echo "usage: $0 run [--cable-in] <runname>" >&2; exit 2; }
	dz_run "$1"; exit $? ;;
*) echo "usage: $0 run [--cable-in] <runname> | selftest" >&2; exit 2 ;;
esac
