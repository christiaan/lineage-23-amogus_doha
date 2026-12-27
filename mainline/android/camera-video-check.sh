#!/bin/bash
# Rear camera video check for the mode B HAL patches (#347, libcamera
# patches 0040/0041; test plan in docs/mainline/CAMERA.md, "C4 mode B from
# the Android HAL"). Host side, one adb device, image already booted and
# the camera provider running (`test-boot.sh restart <imagedir>` first).
#
# Usage: camera-video-check.sh <runname> [seconds]     (default 20 s)
#   (only the test unit <test-unit> is driven; any other serial is refused)
#   camera-video-check.sh selftest   host only, fake adb
#   FPS_LABEL=60          text of the frame-rate option to pick (default
#                         VIDEO_FPS_TARGET, lib/camera-thresholds.sh)
#
# Needs persist.vendor.doha.camera.rear=1 (the rear camera is off by default,
# doha-camera.rc/device.mk). The script refuses without it: set it, restart
# the provider (test-boot.sh restart <imagedir>, the property is persistent),
# run again.
# Steps 1-2 need no taps (HAL log line, dumpsys ranges). Step 3 starts
# Aperture and finds the VIDEO tab, the frame-rate button and the shutter by
# label in `uiautomator dump` (case-insensitive: the tab shows "VIDEO"), taps
# their centres, and checks the screen after each tap (video mode = the fps
# button exists; recording = "Pause/resume video recording" exists). The
# frame-rate button (in the bar "Pro settings" opens) cycles AUTO/30/60: it is tapped until it reads
# "$VIDEO_FPS_TARGET FPS". There is no coordinate fallback (no blind taps):
# a control without a matching label saves a screencap, the label list and
# the uiautomator dump, says what to look at and exits non-zero. The shutter
# stops a recording too, but is only tapped for that while the pause button
# shows that a recording runs. Camera and microphone permission are granted
# with `pm grant`, so no dialog covers the UI after a data wipe.
# Output: ~/doha/mainline/logs/<runname>/video/ ; verdict lines on stdout.
# Verdict and exit code (#232): the last line is PASS, FAIL or INCONCLUSIVE.
#   0 PASS          no FAIL line, and the clip (from this run: new name on the
#                   phone, pulled with rc 0) lasts >= CVC_MIN_DUR_PCT % of the
#                   requested seconds and averages >= CVC_MIN_FPS_PCT % of
#                   VIDEO_FPS_TARGET (default 90 % of 60 = 54 fps) and the
#                   frame-rate button read the target.
#   1 FAIL          any FAIL line, a clip that is too short or too slow
#                   (below 90 % of VIDEO_FPS_MODE_A = 27 fps is always FAIL),
#                   a failed pull or `ls`, no new mp4.
#   3 INCONCLUSIVE  no FAIL, but the frame rate could not be shown (or a dumpsys
#                   or UI dump was empty/unreadable: unknown, never a pass): empty
#                   probe result, or the fps label was not found / 27-54 fps
#                   while Aperture ran at its default (target never asked).
#   2 refused       wrong serial, rear camera not loaded, bring-up timer
#                   (androidboot.doha.timeout) too close or unreadable.
# Every adb call has a timeout (CVC_ADB_TMO, 30 s; ATMO=<s> for a pull). On
# exit (also INT/TERM/HUP, a second signal is ignored): the recording is
# stopped (Aperture force-stopped), this run's mp4 is deleted from the phone
# (the pulled copy stays in $LOG/rec-<pid>.mp4), media volume is put back,
# the background top loop is killed. A phone-side stop (detached sh, flag file
# per run, force-stops Aperture only) ends the recording D+60 s after the
# start if the host is gone (SIGKILL, cable). The media volume is 0 while
# Aperture runs (no loud start/stop tone).
set -u
# Serial guard (only the test unit <test-unit> is driven): lib/doha-test.sh.
. "$(dirname "$0")/lib/doha-test.sh"
# `x &` and `nohup x` start with INT/HUP ignored and bash cannot trap those:
# re-exec once with the defaults so the traps below work (as video-long-238.sh).
doha_int_default "$@"
. "$(dirname "$0")/lib/camera-thresholds.sh"
. "$(dirname "$0")/lib/camera-dump.sh"
. "$(dirname "$0")/lib/camera-ui.sh"
FPS_BTN='AUTO FPS|[0-9]+ FPS'   # Aperture's frame-rate button, video mode only
REC_MARK='Pause/resume video recording'   # exists only while recording
# the rear camera is off unless persist.vendor.doha.camera.rear=1 and the
# provider was restarted afterwards: refuse instead of failing 4 checks
rear_gate() {
	local v; v=$(A shell getprop persist.vendor.doha.camera.rear | tr -d '\r')
	[ "$v" = 1 ] && return 0
	echo "REFUSED: persist.vendor.doha.camera.rear is '${v:-unset}', not 1: the rear camera is not loaded." >&2
	echo "  adb -s $DOHA_S shell setprop persist.vendor.doha.camera.rear 1" >&2
	echo "  mainline/android/test-boot.sh restart <imagedir>    (then run this again)" >&2
	return 2
}
# every adb call has a timeout: a hung adb reads as an empty answer, never a hung run
# -k 2: the exit cleanup runs with TERM ignored, children inherit that, and a plain
# timeout would never kill a hung adb there
A() { timeout -k 2 "${ATMO:-${CVC_ADB_TMO:-30}}" adb -s "$DOHA_S" "$@" </dev/null; }
# CVC_FAST (selftest): no real sleeping
nap() { [ -n "${CVC_FAST:-}" ] || sleep "$1"; }
# clip_fps <mp4>: average fps of a recorded clip from the checker's INFO line
# (video-long-238-check.py mp4; its duration/size verdicts and exit code are
# ignored here, only the probe). Empty output and status 1 = probe failed.
# Selftest replaces fps_probe.
fps_probe() { python3 -I "$HERE/video-long-238-check.py" mp4 "$1" 2>&1; }
clip_fps() {
	local f; f=$(fps_probe "$1" | sed -n 's/^INFO .*avg fps \([0-9.][0-9.]*\).*/\1/p' | head -1)
	[ -n "$f" ] && echo "$f"
}
# clip_dur <mp4>: duration in seconds from the same INFO line (empty = failed)
clip_dur() {
	local f; f=$(fps_probe "$1" | sed -n 's/^INFO .*duration \([0-9.][0-9.]*\) s.*/\1/p' | head -1)
	[ -n "$f" ] && echo "$f"
}
# num_ge <a> <b>: a >= b for decimals (awk; a non-number is false)
num_ge() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a != "" && a + 0 >= b + 0 && a ~ /^[0-9.]+$/) }'; }
CVC_MIN_FPS_PCT=${CVC_MIN_FPS_PCT:-90}; CVC_MIN_DUR_PCT=${CVC_MIN_DUR_PCT:-80}
# verdict_for <fps> <dur> <D> <reached 1|0> <nfail>: prints PASS|FAIL|INCONCLUSIVE and why
# (fps empty = INCONCLUSIVE, unless something already FAILed)
verdict_for() {
	local fps=$1 dur=$2 d=$3 reached=$4 nf=$5 hi lo mind
	hi=$(awk -v t="$VIDEO_FPS_TARGET" -v p="$CVC_MIN_FPS_PCT" 'BEGIN { print t * p / 100 }')
	lo=$(awk -v t="$VIDEO_FPS_MODE_A" -v p="$CVC_MIN_FPS_PCT" 'BEGIN { print t * p / 100 }')
	mind=$(awk -v d="$d" -v p="$CVC_MIN_DUR_PCT" 'BEGIN { print d * p / 100 }')
	[ "$nf" -gt 0 ] && { echo "FAIL $nf FAIL line(s) above"; return; }
	[ -n "$dur" ] && { num_ge "$dur" "$mind" || { echo "FAIL clip lasts $dur s, need >= $mind s ($CVC_MIN_DUR_PCT % of $d s)"; return; }; }
	[ -z "$fps" ] && { echo "INCONCLUSIVE the clip's frame rate could not be read (empty probe result)"; return; }
	num_ge "$fps" "$lo" || { echo "FAIL $fps fps is below $lo (the $VIDEO_FPS_MODE_A fps mode A rate less $((100 - CVC_MIN_FPS_PCT)) %)"; return; }
	num_ge "$fps" "$hi" && { echo "PASS $fps fps >= $hi, $dur s"; return; }
	[ "$reached" = 1 ] && { echo "FAIL $fps fps < $hi with the $VIDEO_FPS_TARGET fps button selected (mode A or softISP too slow)"; return; }
	echo "INCONCLUSIVE $fps fps with Aperture's default (the $VIDEO_FPS_TARGET fps label was never selected; goal $hi)"
}
# phone-side files this script creates; REC_FILE is set once the mp4 is known
# (before its pull: it is deleted on every path, the pulled copy is the evidence)
TMP_PHONE='/sdcard/u.xml /sdcard/sx.png /sdcard/s0.png /sdcard/s1.png /sdcard/s2.png'
REC_FILE=
REC_ON=0         # 1 from the start tap until the mp4 is known: a recording may run
BEFORE_OK=0      # files-before.txt is a complete listing (this run's mp4 can be told from old ones)
TOP_PID=
APERTURE=org.lineageos.aperture
OLDVOL=
WDF=/data/local/tmp/cvc-stop-$$.flag; WD_ON=0; WD_KEEP=0
# remove exactly those files (no wildcard) through the guarded adb wrapper A
phone_cleanup() {
	local f
	for f in $TMP_PHONE ${REC_FILE:+"$REC_FILE"}; do A shell rm -f "$f" >/dev/null 2>&1; done
	return 0
}
# kill the background top loop (and the adb call it is in) so nothing calls adb after the exit
# parent stopped first: a loop would start its next adb call as soon as a child dies
kill_tree() { local c; kill -STOP "$1" 2>/dev/null; for c in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$c"; done; kill -KILL "$1" 2>/dev/null; return 0; }
top_kill() {
	[ -n "$TOP_PID" ] || return 0
	kill_tree "$TOP_PID"
	wait "$TOP_PID" 2>/dev/null; TOP_PID=; return 0
}
# phone-side stop, in case the host dies before it stops the recording
# (SIGKILL, cable pulled): a detached POSIX sh on the phone force-stops Aperture
# (nothing else) D+60 s after the start, only while its per-run flag file
# exists; wd_clear deletes the flag, so it ends within a second of a normal end.
wd_start() {
	local N=$((D + 60)) sc
	sc="i=0; while [ \$i -lt $N ] && [ -e $WDF ]; do sleep 1; i=\$((i+1)); done; [ -e $WDF ] && am force-stop $APERTURE; rm -f $WDF"
	A shell "touch $WDF; setsid nohup sh -c '$sc' >/dev/null 2>&1 &" >/dev/null 2>&1 && WD_ON=1
	say "NOTE phone-side stop armed: Aperture is force-stopped after $N s if this script is gone by then"
}
wd_clear() { [ "$WD_ON" = 1 ] && [ "$WD_KEEP" = 0 ] && { A shell rm -f "$WDF" >/dev/null 2>&1; WD_ON=0; }; return 0; }
# a recording may run (REC_ON): force-stop Aperture (stops it for sure, no tap
# needed) and delete every mp4 that was not there before this run
rec_abort_stop() {
	[ "$REC_ON" = 1 ] || return 0
	REC_ON=0
	A shell am force-stop $APERTURE >/dev/null 2>&1
	say "NOTE abort: Aperture force-stopped (the recording, if any, ends there)"
	local l p
	if [ "$BEFORE_OK" = 1 ]; then
		l=$(A shell 'ls -t /sdcard/DCIM/Camera/*.mp4 /sdcard/Movies/*.mp4 2>/dev/null' | tr -d '\r')
		for p in $l; do
			case $p in /sdcard/DCIM/Camera/*.mp4|/sdcard/Movies/*.mp4) ;; *) continue ;; esac
			grep -Fxq "$(basename "$p")" "$LOG/files-before.txt" 2>/dev/null || { A shell rm -f "$p" >/dev/null 2>&1; say "NOTE abort: deleted this run's $p"; }
		done
	else
		say "NOTE abort: no complete file list from before the start, cannot tell which mp4 is this run's: look for it on the phone"
	fi
	return 0
}
restore_volume() { [ -n "$OLDVOL" ] && A shell cmd media_session volume --stream 3 --set "$OLDVOL" >/dev/null 2>&1; return 0; }
# a second signal during the cleanup must not cut it short: ignored from its start
on_exit() {
	trap '' INT TERM HUP
	[ -n "${CVC_ABORT_TWICE:-}" ] && kill -INT $$   # selftest: the second signal
	top_kill; rec_abort_stop; wd_clear; restore_volume; phone_cleanup
}
# a duration below 6 would make sleep $(( (D-3)/3 )) negative
clamp_secs() { case $1 in ''|*[!0-9]*) echo 20 ;; *) [ "$1" -lt 6 ] && echo 6 || echo "$1" ;; esac; }
# selftest: host only, fake adb; checks that a non-test serial is refused.
if [ "${1:-}" = selftest ]; then
	bash -n "$0" && doha_pass "bash syntax" || doha_fail "bash syntax"
	doha_refusal_case camera-video-check "$0" selftestrun
	FX=$(dirname "$0")/tests/fixtures/camera-video
	doha_expect fps_ranges_rear "$(dump_fps_ranges "$FX/dumpsys-media-camera-p1222d.txt" | head -1)" "libcamera/0: 15-30 30-30 60-60"
	doha_expect fps_ranges_front "$(dump_fps_ranges "$FX/dumpsys-media-camera-p1222d.txt" | tail -1)" "libcamera/1: 15-30 30-30"
	doha_expect fps_one_60_camera "$(dump_fps_ranges "$FX/dumpsys-media-camera-p1222d.txt" | grep -c ' 60-60')" 1
	doha_expect target_fps_30 "$(dump_target_fps "$FX/dumpsys-rec-p1222d.txt")" "15-30"
	doha_expect target_fps_60 "$(sed 's/\[15 30 \]/[60 60 ]/' "$FX/dumpsys-rec-p1222d.txt" | dump_target_fps /dev/stdin)" "60-60"
	e=$(mktemp -d); : > "$e/empty"; printf 'garbage\n' > "$e/junk"
	doha_expect empty_fps_ranges "$(dump_fps_ranges "$e/empty")" unknown
	doha_expect empty_target_fps "$(dump_target_fps "$e/empty")" unknown
	doha_expect junk_target_fps "$(dump_target_fps "$e/junk")" unknown
	ui_has "$e/empty" Video; doha_expect empty_ui_has_unknown "$?" 2
	rm -rf "$e"
	doha_expect ui_video_tab_case "$(ui_bounds "$FX/ui-aperture-photo.xml" 'Video|Video mode')" "450 2200 650 2260 "
	ui_has "$FX/ui-aperture-photo.xml" "$FPS_BTN" && r=yes || r=no; doha_expect ui_photo_has_no_fps_button "$r" no
	ui_has "$FX/ui-aperture-bar-closed-p1222e.xml" "$FPS_BTN" && r=yes || r=no; doha_expect ui_real_bar_closed_has_no_fps_button "$r" no
	ui_has "$FX/ui-aperture-bar-closed-p1222e.xml" 'Pro settings' && r=yes || r=no; doha_expect ui_real_has_pro_button "$r" yes
	ui_has "$FX/ui-aperture-video-auto.xml" "$FPS_BTN" && r=yes || r=no; doha_expect ui_video_has_fps_button "$r" yes
	ui_has "$FX/ui-aperture-video-60.xml" "$VIDEO_FPS_TARGET FPS" && r=yes || r=no; doha_expect ui_fps_target_reached "$r" yes
	ui_has "$FX/ui-aperture-video-auto.xml" "$VIDEO_FPS_TARGET FPS" && r=yes || r=no; doha_expect ui_fps_target_not_yet "$r" no
	ui_has "$FX/ui-aperture-video-60.xml" "$REC_MARK" && r=yes || r=no; doha_expect ui_not_recording "$r" no
	ui_has "$FX/ui-aperture-recording.xml" "$REC_MARK" && r=yes || r=no; doha_expect ui_recording "$r" yes
	doha_expect ui_shutter "$(ui_bounds "$FX/ui-aperture-recording.xml" Shutter)" "440 1980 640 2140 "
	# rear property gate against the fake adb
	t=$(mktemp -d); doha_fake_adb "$t"
	doha_expect rear_unset_refused "$(PATH=$t/bin:$PATH; DOHA_S=TESTUNIT01; rear_gate >/dev/null 2>&1; echo $?)" 2
	# cleanup trap body: only the exact paths, mp4 included, never a wildcard
	: > "$t/log"; ( PATH=$t/bin:$PATH; DOHA_S=TESTUNIT01; REC_FILE=/sdcard/DCIM/Camera/VID_1.mp4; phone_cleanup )
	doha_expect cleanup_rm_count "$(grep -c 'shell rm -f ' "$t/log")" 6
	doha_expect cleanup_has_mp4 "$(grep -c 'rm -f /sdcard/DCIM/Camera/VID_1.mp4$' "$t/log")" 1
	doha_expect cleanup_no_wildcard "$(grep -c '\*' "$t/log")" 0
	: > "$t/log"; ( PATH=$t/bin:$PATH; DOHA_S=TESTUNIT01; REC_FILE=; phone_cleanup )
	doha_expect cleanup_no_mp4_known "$(grep -c 'shell rm -f ' "$t/log")" 5
	# clip_fps / the no-label path: fps from the probe output (fixture)
	HERE=$(cd "$(dirname "$0")" && pwd)
	fps_probe() { echo 'INFO frames 600 duration 20.00 s avg fps 29.97 size 1920x1080'; echo 'FAIL duration 20.0 s (need >= 180)'; }
	doha_expect clip_fps_from_probe "$(clip_fps x.mp4)" 29.97
	fps_probe() { echo 'FAIL mp4: no video track with frames'; return 1; }
	doha_expect clip_fps_probe_fails "$(clip_fps x.mp4; echo "rc=$?")" "rc=1"
	fps_probe() { echo 'Traceback: boom'; return 1; }
	doha_expect clip_fps_probe_crash "$(clip_fps x.mp4 || echo none)" none
	unset -f fps_probe
	doha_expect clamp_low "$(clamp_secs 2)" 6
	doha_expect clamp_zero "$(clamp_secs 0)" 6
	doha_expect clamp_ok "$(clamp_secs 20)" 20
	doha_expect clamp_junk "$(clamp_secs abc)" 20
	# verdict_for: thresholds (target 60, mode A 30, 90 % -> 54 / 27 fps; 80 % of D)
	doha_expect verdict_pass "$(verdict_for 59.9 20.4 20 1 0 | cut -c1-4)" PASS
	doha_expect verdict_slow_with_button "$(verdict_for 40 20 20 1 0 | cut -c1-4)" FAIL
	doha_expect verdict_slow_default "$(verdict_for 40 20 20 0 0 | cut -c1-12)" INCONCLUSIVE
	doha_expect verdict_15fps "$(verdict_for 15 20 20 0 0 | cut -c1-4)" FAIL
	doha_expect verdict_short "$(verdict_for 60 10 20 1 0 | cut -c1-4)" FAIL
	doha_expect verdict_empty_fps "$(verdict_for '' '' 20 1 0 | cut -c1-12)" INCONCLUSIVE
	doha_expect verdict_fail_line_wins "$(verdict_for '' '' 20 1 2 | cut -c1-4)" FAIL
	doha_expect verdict_60_default_ui "$(verdict_for 60 20 20 0 0 | cut -c1-4)" PASS
	# ---- the script itself against a fake adb, bare and in the background ----
	doha_watchdog 900
	HERE=$(cd "$(dirname "$0")" && pwd)
	cvc_fake() {
		local d=$1; mkdir -p "$d/bin"
		cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); FX=$(cat "$d/fx")
echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in
devices) printf 'List of devices attached\nTESTUNIT01\tdevice\n\n'; exit 0 ;;
pull) case $2 in *.mp4) [ -e "$d/pullfail" ] && exit 1; cp "$d/clip.mp4" "$3" ;; *) : > "$3" ;; esac; exit 0 ;;
shell) shift ;;
logcat) ;;
*) exit 0 ;;
esac
case "$*" in
"getprop persist.vendor.doha.camera.rear") cat "$d/rear" ;;
"cat /proc/cmdline") if [ -e "$d/cmdline" ]; then cat "$d/cmdline"; else echo "quiet androidboot.slot_suffix=_b"; fi ;;
"cat /proc/uptime") echo "$(cat "$d/uptime" 2>/dev/null || echo 100).50 90.00" ;;
"cmd media_session volume --stream 3 --get") [ -e "$d/novol" ] || echo "volume is $(cat "$d/vol" 2>/dev/null || echo 7)" ;;
"cmd media_session volume --stream 3 --set "*) echo "${7}" > "$d/vol" ;;
"am force-stop org.lineageos.aperture") rm -f "$d/rec"; echo photo > "$d/mode" ;;
"am start "*) echo photo > "$d/mode" ;;
"cat /sdcard/u.xml")
	if [ -e "$d/rec" ]; then cat "$FX/ui-aperture-recording.xml"
	elif [ "$(cat "$d/mode")" = video ] && [ ! -e "$d/nofps" ]; then cat "$FX/ui-aperture-video-60.xml"
	else cat "$FX/ui-aperture-photo.xml"; fi ;;
"input tap "*)
	if [ "$4" -ge 2200 ]; then echo video > "$d/mode"
	elif [ "$4" -ge 1900 ] && [ "$(cat "$d/mode")" = video ]; then
		if [ -e "$d/rec" ]; then rm -f "$d/rec"; else touch "$d/rec" "$d/started"; fi
	fi ;;
"logcat -d -s libcamera:I") [ -e "$d/hang" ] && exec sleep 20; echo "I libcamera: Streams up to 1920x1080 from 1920x1080 of a faster sensor mode, 16666666 ns" ;;
"logcat -d") echo "Stream #0 from 1912x1080" ;;
"dumpsys media.camera") [ -e "$d/nodump" ] && exit 0; cat "$FX/dumpsys-media-camera-p1222d.txt"; [ -e "$d/rec" ] && [ ! -e "$d/notarget" ] && cat "$FX/dumpsys-rec-p1222d.txt"; exit 0 ;;
"top "*) [ -e "$d/slowtop" ] && sleep 3; echo "top line" ;;
"ls -t /sdcard/DCIM/Camera /sdcard/Movies "*) [ -e "$d/lsfail" ] && exit 1; echo "/sdcard/DCIM/Camera:"; echo old.mp4; echo DOHA_LS_END ;;
"ls -t /sdcard/DCIM/Camera/*.mp4 /sdcard/Movies/*.mp4 2>/dev/null; echo DOHA_LS_END")
	[ -e "$d/started" ] && [ ! -e "$d/oldonly" ] && echo /sdcard/DCIM/Camera/VID_1.mp4; echo /sdcard/DCIM/Camera/old.mp4; echo DOHA_LS_END ;;
"ls -t /sdcard/DCIM/Camera/*.mp4 /sdcard/Movies/*.mp4 2>/dev/null")
	[ -e "$d/started" ] && echo /sdcard/DCIM/Camera/VID_1.mp4; echo /sdcard/DCIM/Camera/old.mp4 ;;
esac
exit 0
FAKE
		chmod +x "$d/bin/adb"; echo "$FX" > "$d/fx"; echo 1 > "$d/rear"
	}
	# cvc_clip <file> <delta-ms> <frames>: a synthetic mp4 (the checker's own writer)
	cvc_clip() { python3 -I -c "import sys,importlib.util as u; s=u.spec_from_file_location('c', sys.argv[1]+'/video-long-238-check.py'); m=u.module_from_spec(s); s.loader.exec_module(m); m.synth_mp4(sys.argv[2], [int(sys.argv[3])]*int(sys.argv[4]))" "$HERE" "$1" "$2" "$3"; }
	# cvc_case <name> <want-rc> <pattern> <clip: 60|30|short|junk> [option] [bg]
	cvc_case() {
		local name=$1 rc=$2 pat=$3 kind=$4 opt=${5:-} bg=${6:-} t sig=TERM twice= tmo= abort= t0=$SECONDS; t=$(mktemp -d) || return 1
		cvc_fake "$t"
		case $kind in 60) cvc_clip "$t/clip.mp4" 17 1200 ;; 30) cvc_clip "$t/clip.mp4" 33 600 ;; short) cvc_clip "$t/clip.mp4" 17 300 ;; junk) echo junk > "$t/clip.mp4" ;; esac
		case $opt in
		abort_*) abort=1; touch "$t/slowtop"; case $opt in abort_int) sig=INT ;; abort_hup) sig=HUP ;; abort_twice) twice=1 ;; esac ;;
		hang) touch "$t/hang"; tmo=1 ;;
		timer=*) echo "x androidboot.doha.timeout=${opt#timer=}" | sed 's/,.*//' > "$t/cmdline"; echo "${opt#*,}" > "$t/uptime" ;;
		emptycmd) : > "$t/cmdline" ;;
		norear) echo 0 > "$t/rear" ;;
		nofps|pullfail|oldonly|lsfail|novol|nodump|notarget) touch "$t/$opt" ;;
		oldrec) mkdir -p "$t/logs/run1/video"; echo OLDCLIP > "$t/logs/run1/video/rec.mp4" ;;
		esac
		local envs=(env -u S -u SERIAL -u DOHA_SERIAL -u ANDROID_SERIAL CVC_FAST=1 CVC_ADB_TMO=${tmo:-30} CVC_ABORT_SIG=$sig CVC_ABORT_TWICE=$twice CVC_ABORT_AT=${abort:+1} DOHA_LOGS="$t/logs" PATH="$t/bin:$PATH")
		# bg: `nohup x &` starts with INT/HUP ignored, as an agent or cron would
		if [ -n "$bg" ]; then ( nohup "${envs[@]}" bash "$0" run1 20 > "$t/out" 2>&1 & wait $! ); got=$?
		else "${envs[@]}" bash "$0" run1 20 > "$t/out" 2>&1; got=$?; fi
		doha_expect "$name: exit code" "$got" "$rc"
		if grep -qE "$pat" "$t/out"; then doha_pass "$name: output matches /$pat/"
		else doha_fail "$name: no line matching /$pat/"; tail -5 "$t/out"; fi
		case $name in
		pass-60) doha_expect "$name: media volume 0 set before am start" "$([ "$(grep -n 'stream 3 --set 0' "$t/log" | head -1 | cut -d: -f1)" -lt "$(grep -n 'am start' "$t/log" | head -1 | cut -d: -f1)" ] && echo before || echo after)" before
			doha_expect "$name: volume 0 before the start and put back to 7" "$(grep -c 'stream 3 --set' "$t/log"):$(cat "$t/vol")" "2:7"
			doha_expect "$name: phone-side stop armed after the file list, before the start tap, D+60" "$(awk '/ls -t \/sdcard\/DCIM\/Camera \/sdcard\/Movies/ { ls = NR } /setsid nohup/ { ws = NR; if (/-lt 80 .*am force-stop org.lineageos.aperture; rm -f/) f = 1 } /input tap/ && ls && !tp { tp = NR } END { print (ls < ws && ws < tp && f) ? "ok" : "bad " ls " " ws " " tp }' "$t/log")" ok
			doha_expect "$name: stop flag removed once" "$(grep -c 'shell rm -f /data/local/tmp/cvc-stop-' "$t/log")" 1
			doha_expect "$name: this run's mp4 removed from the phone, no wildcard" "$(grep -c 'rm -f /sdcard/DCIM/Camera/VID_1.mp4$' "$t/log"):$(grep 'rm -f' "$t/log" | grep -c '\*')" "1:0"
			doha_expect "$name: pulled copy has a unique name" "$(ls "$t"/logs/run1/video/rec-*.mp4 2>/dev/null | wc -l)" 1
			doha_expect "$name: 3 top samples" "$(grep -c ' shell top ' "$t/log")" 3
			doha_expect "$name: timer note (none set)" "$(grep -c 'NOTE no bring-up timer' "$t/out")" 1
			doha_expect "$name: adb root then wait-for-device" "$(grep -c -E ' (root|wait-for-device)$' "$t/log")" 2 ;;
		abort-*) doha_expect "$name: recording stopped (Aperture force-stopped)" "$([ -e "$t/rec" ] && echo running || echo stopped)" stopped
			doha_expect "$name: this run's mp4 deleted, the old one not" "$(grep -c 'rm -f /sdcard/DCIM/Camera/VID_1.mp4$' "$t/log"):$(grep -c 'rm -f /sdcard/DCIM/Camera/old.mp4' "$t/log")" "1:0"
			doha_expect "$name: volume put back to 7" "$(cat "$t/vol")" 7
			doha_expect "$name: phone-side stop flag removed" "$(grep -c 'shell rm -f /data/local/tmp/cvc-stop-' "$t/log")" 1
			doha_expect "$name: phone temp files removed" "$(grep -c 'rm -f /sdcard/u.xml' "$t/log")" 1
			sleep 1; doha_expect "$name: no adb call still running (top loop killed)" "$(pgrep -f "$t/bin/adb" | wc -l)" 0
			n1=$(wc -l < "$t/log"); sleep 1; doha_expect "$name: no adb call after the exit" "$(( $(wc -l < "$t/log") - n1 ))" 0 ;;
		timer-short|emptycmd|norear|novol) doha_expect "$name: nothing started" "$(grep -c -E 'am start|input tap|setsid' "$t/log")" 0 ;;
		lsfail) doha_expect "$name: no recording started" "$(grep -c setsid "$t/log"):$([ -e "$t/started" ] && echo rec || echo none)" "0:none" ;;
		adb-hang) doha_expect "$name: ran in seconds, not 20 s per call" "$(( SECONDS - t0 < 90 ? 1 : 0 ))" 1 ;;
		old-rec) doha_expect "$name: old rec.mp4 untouched" "$(cat "$t/logs/run1/video/rec.mp4")" OLDCLIP ;;
		pullfail) doha_expect "$name: phone copy removed anyway" "$(grep -c 'rm -f /sdcard/DCIM/Camera/VID_1.mp4$' "$t/log")" 1 ;;
		esac
		rm -rf "$t"
	}
	cvc_case pass-60 0 '^PASS done: .*fps >= 54' 60
	cvc_case pass-60-bg 0 '^PASS done' 60 "" bg
	cvc_case slow-30 1 '^FAIL done: .*below|^FAIL done: .*< 54' 30
	cvc_case nofps-30 3 '^INCONCLUSIVE done: .*never selected' 30 nofps
	cvc_case nofps-60 0 '^PASS done' 60 nofps
	cvc_case empty-dumpsys 3 '^INCONCLUSIVE done: .*dumpsys check was unknown' 60 nodump
	cvc_case no-target-in-dump 3 '^INCONCLUSIVE done: .*dumpsys check was unknown' 60 notarget
	cvc_case short-clip 1 '^FAIL done: clip lasts' short
	cvc_case junk-clip 3 '^INCONCLUSIVE done: .*empty probe' junk
	cvc_case no-new-mp4 1 '^FAIL no new mp4 found' 60 oldonly
	cvc_case old-rec 0 '^PASS done' 60 oldrec
	cvc_case pullfail 1 '^FAIL pull of .* failed' 60 pullfail
	cvc_case lsfail 1 '^FAIL ls of the phone' 60 lsfail
	cvc_case novol 2 'media volume could not be read' 60 novol
	cvc_case norear 2 'REFUSED' 60 norear
	cvc_case timer-short 2 'bring-up timer reboots the phone in about 70 s' 60 timer=120,50
	cvc_case timer-ok 0 'NOTE bring-up timer: about 3500 s left' 60 timer=3600,100
	cvc_case emptycmd 2 'cmdline could not be read' 60 emptycmd
	cvc_case adb-hang 1 '^FAIL done' 60 hang
	cvc_case abort-term 143 'NOTE abort: Aperture force-stopped' 60 abort_term
	cvc_case abort-int 130 'NOTE abort: Aperture force-stopped' 60 abort_int bg
	cvc_case abort-hup 129 'NOTE abort: Aperture force-stopped' 60 abort_hup bg
	cvc_case abort-twice 143 'NOTE abort: Aperture force-stopped' 60 abort_twice
	rm -rf "$t"
	doha_summary "camera-video-check.sh selftest"; exit $?
fi
RUN=${1:?runname (or selftest)}; D=$(clamp_secs "${2:-20}")
doha_guard || exit 2   # before anything is created or any adb call
rear_gate || exit 2
# the bring-up timer (androidboot.doha.timeout) reboots the phone at a fixed
# uptime: refuse a run that cannot finish before that (setup, D s recording,
# stop, pull: D + MARGIN). Unreadable cmdline/uptime = refuse; no timer = allowed.
MARGIN=90
cmdl=$(A shell cat /proc/cmdline | tr -d '\r'); upl=$(A shell cat /proc/uptime | tr -d '\r')
if [ -z "$cmdl" ]; then echo "FAIL refused: /proc/cmdline could not be read, so the bring-up timer is unknown" >&2; exit 2; fi
tmo=$(echo "$cmdl" | tr ' ' '\n' | sed -n 's/^androidboot\.doha\.timeout=//p' | head -1); up=${upl%%.*}; up=${up%% *}
TIMER_NOTE="NOTE no bring-up timer (androidboot.doha.timeout) on the command line: no time limit applies to this run"
if [ -n "$tmo" ]; then
	case $tmo in *[!0-9]*) echo "FAIL refused: odd androidboot.doha.timeout '$tmo'" >&2; exit 2 ;; esac
	case $up in ''|*[!0-9]*) echo "FAIL refused: bring-up timer $tmo s set but the phone's uptime is unreadable ('$upl')" >&2; exit 2 ;; esac
	left=$((tmo - up))
	[ "$left" -lt $((D + MARGIN)) ] && { echo "FAIL refused: the bring-up timer reboots the phone in about $left s (timeout $tmo, uptime $up); need D $D + $MARGIN = $((D + MARGIN)) s" >&2; exit 2; }
	TIMER_NOTE="NOTE bring-up timer: about $left s left, run needs $((D + MARGIN)) s"
fi
LOG=$(doha_logdir "$RUN" -f) || exit 2; LOG=$LOG/video; mkdir -p "$LOG"
# -f reuses the dir: nothing of an earlier run may be read as this run's
: > "$LOG/verdict.txt"; : > "$LOG/top.txt"; rm -f "$LOG/files-before.txt"
CLIP=$LOG/rec-$$.mp4   # unique per run: an old rec.mp4 is never analysed
# phone temp files, the recording, the volume and the top loop go on every exit
# (Ctrl-C, TERM, HUP too; a second signal is ignored while it runs)
trap on_exit EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
say() { echo "$*" | tee -a "$LOG/verdict.txt"; }
# doha_pass/doha_fail count; the line is also kept in verdict.txt
ok() { doha_pass "$@" >> "$LOG/verdict.txt"; tail -n1 "$LOG/verdict.txt"; }
bad() { doha_fail "$@" >> "$LOG/verdict.txt"; tail -n1 "$LOG/verdict.txt"; }
HERE=$(cd "$(dirname "$0")" && pwd)

say "$TIMER_NOTE"
A root >/dev/null 2>&1; nap 2; A wait-for-device >/dev/null 2>&1
# media volume 0 before Aperture starts (its start/stop tone must not be loud:
# no-loud-sound rule), put back on every exit. Not settable = nothing started.
OLDVOL=$(A shell cmd media_session volume --stream 3 --get 2>/dev/null | grep -oE 'volume is [0-9]+' | grep -oE '[0-9]+' | head -1)
if [ -z "$OLDVOL" ]; then echo "FAIL refused: media volume could not be read, so it could not be put back; nothing started" >&2; exit 2; fi
A shell cmd media_session volume --stream 3 --set 0 >/dev/null 2>&1
if A shell cmd media_session volume --stream 3 --get 2>&1 | grep -qE 'volume is 0'; then say "NOTE media volume 0 (was $OLDVOL), restored on exit"
else echo "FAIL refused: media volume could not be set to 0 (Aperture's tone would be loud); nothing started" >&2; exit 2; fi

# no label found for a control that must be tapped: keep a picture, stop
# (never tap a guessed position)
no_label() {
	A shell screencap -p /sdcard/sx.png; A pull /sdcard/sx.png "$LOG/screen-no-$1.png" >/dev/null
	say "FAIL ui: no $1 label matched. Look at $LOG/screen-no-$1.png, $LOG/labels-$1.txt and ui-$1.xml, fix the regex in this script, run again."
	if [ "$1" = rec-stop ]; then
		# same stop step as below, but only while the pause button proves a recording runs
		ui_dump rec-stop-retry
		if ui_has "$LOG/ui-rec-stop-retry.xml" "$REC_MARK" && tap_label 'Shutter' rec-stop-retry; then
			nap 6; say "NOTE tried to stop the recording (shutter tapped): check the phone"
		else say "NOTE the recording may still be running on the phone: stop it by hand"; fi
	fi
	say "done: aborted"; exit 1
}

# 1. HAL start: the fast-source line for the rear camera only
A logcat -d -s libcamera:I > "$LOG/hal-start.txt"
if grep -q 'Streams up to 1920x1080 from .* of a faster sensor mode, 16666666 ns' "$LOG/hal-start.txt"; then
	ok "hal: fast sensor mode found ($(grep -o 'from [0-9x]*' "$LOG/hal-start.txt" | head -1))"
else bad "hal: no 'Streams up to 1920x1080 ... faster sensor mode' line (logcat buffer rolled over? restart the provider)"; fi

# 2. static metadata: the [60 60] range on the rear camera only
A shell dumpsys media.camera > "$LOG/dumpsys-start.txt"
dump_fps_ranges "$LOG/dumpsys-start.txt" > "$LOG/fps-ranges.txt"
n60=$(grep -c " $VIDEO_FPS_TARGET-$VIDEO_FPS_TARGET\( \|$\)" "$LOG/fps-ranges.txt")
if [ "$n60" = 1 ]; then ok "dumpsys: exactly one camera lists a $VIDEO_FPS_TARGET-$VIDEO_FPS_TARGET range ($(grep " $VIDEO_FPS_TARGET-$VIDEO_FPS_TARGET\( \|$\)" "$LOG/fps-ranges.txt" | cut -d: -f1))"
# an empty dump or a cut-off list is unknown, not "0 cameras": INCONCLUSIVE (no FAIL)
elif grep -q unknown "$LOG/fps-ranges.txt"; then INCONCL=1; say "NOTE INCONCLUSIVE dumpsys: no readable aeAvailableTargetFpsRanges ($(tr '\n' ';' < "$LOG/fps-ranges.txt" | head -c 200)): cannot tell which camera lists $VIDEO_FPS_TARGET-$VIDEO_FPS_TARGET"
else bad "dumpsys: $VIDEO_FPS_TARGET-$VIDEO_FPS_TARGET on $n60 cameras ($(tr '\n' ';' < "$LOG/fps-ranges.txt" | head -c 200))"; fi

# 3. Aperture video recording
A shell pm grant org.lineageos.aperture android.permission.CAMERA >/dev/null 2>&1
A shell pm grant org.lineageos.aperture android.permission.RECORD_AUDIO >/dev/null 2>&1
A shell input keyevent KEYCODE_WAKEUP; A shell wm dismiss-keyguard
A logcat -c
A shell am force-stop org.lineageos.aperture
A shell am start -n org.lineageos.aperture/.CameraLauncher >/dev/null; nap 7
A shell screencap -p /sdcard/s0.png; A pull /sdcard/s0.png "$LOG/screen-start.png" >/dev/null
# rear camera: Aperture opens on it; the front one has a flip button we leave alone
tap_label 'Video|Video mode|Camcorder' video-tab || no_label video-tab
nap 3
# Aperture keeps the frame-rate button in the secondary top bar, which is
# collapsed after every mode switch: open it with the "Pro settings" button
# first (#347, p1222e: the bar was closed, so no fps label was in the dump).
# The button is visible in video mode only and disabled unless the quality
# offers more than one fixed rate (rear: 30 and 60 from the HAL's 30-30 and
# 60-60; 15-30 is not a fixed rate and is ignored; the front camera has only
# 30, so its button stays disabled).
tap_label 'Pro settings' pro || no_label pro
nap 2
ui_dump fps
# still no fps label (disabled or hidden button): record at Aperture's
# default and take the frame rate from the clip (step 4), instead of stopping
nolabel=0
if ui_has "$LOG/ui-fps.xml" "$FPS_BTN"; then ok "ui: video mode (frame-rate button present)"
else nolabel=1; say "NOTE ui: no fps label matched (labels-fps.txt, ui-fps.xml, screen-video.png): recording at Aperture's default, fps taken from the clip"; fi
reached=0
for i in 1 2 3 4 5 6; do
	[ $nolabel = 1 ] && break
	if ui_has "$LOG/ui-fps.xml" "${FPS_LABEL:-$VIDEO_FPS_TARGET} FPS"; then reached=1; break; fi
	tap_label "$FPS_BTN" fps || { nolabel=1; say "NOTE ui: fps button not tappable: recording at Aperture's default, fps taken from the clip"; break; }
	nap 2; ui_dump fps
done
[ $nolabel = 1 ] || [ $reached = 1 ] && { [ $nolabel = 1 ] || ok "ui: frame-rate button reads ${FPS_LABEL:-$VIDEO_FPS_TARGET} FPS"; } || bad "ui: frame-rate button never read ${FPS_LABEL:-$VIDEO_FPS_TARGET} FPS in 6 taps (labels-fps.txt: $(grep -oE '[0-9A-Z]+ FPS' "$LOG/labels-fps.txt" | head -1)): the HAL did not offer it?"
A shell screencap -p /sdcard/s1.png; A pull /sdcard/s1.png "$LOG/screen-video.png" >/dev/null
# the files already there: a failed ls (adb error, device gone) leaves no end
# marker and nothing is started, so an old mp4 can never pass as this run's
A shell 'ls -t /sdcard/DCIM/Camera /sdcard/Movies 2>/dev/null; echo DOHA_LS_END' | tr -d '\r' > "$LOG/files-before.txt"
if grep -qx DOHA_LS_END "$LOG/files-before.txt"; then BEFORE_OK=1
else bad "ls of the phone's video folders failed (no end marker in files-before.txt): cannot tell a new mp4 from an old one, not recording"; say "FAIL done: aborted"; exit 1; fi

# in video mode the shutter starts the recording; check that it did
wd_start
REC_ON=1
tap_label 'Shutter' rec-start || no_label rec-start
rec=0
for i in 1 2 3 4 5; do nap 1; ui_dump rec-state; ui_has "$LOG/ui-rec-state.xml" "$REC_MARK" && { rec=1; break; }; done
[ $rec = 1 ] && ok "ui: recording started (pause button present)" || no_label rec-state
nap 3
( for i in 1 2 3; do A shell top -b -n 1 -m 6 | head -14 >> "$LOG/top.txt"; nap $(( (D-3)/3 )); done ) &
TOP_PID=$!
# selftest only: abort (TERM, or CVC_ABORT_SIG) while recording, top loop running
[ -n "${CVC_FAST:-}" ] && [ -n "${CVC_ABORT_AT:-}" ] && kill -"${CVC_ABORT_SIG:-TERM}" $$
A shell dumpsys media.camera > "$LOG/dumpsys-rec-full.txt"
dump_target_fps "$LOG/dumpsys-rec-full.txt" | sort | uniq -c > "$LOG/target-fps.txt"
wait "$TOP_PID" 2>/dev/null; TOP_PID=
A shell screencap -p /sdcard/s2.png; A pull /sdcard/s2.png "$LOG/screen-recording.png" >/dev/null
# stop: the shutter again, only while the pause button proves a recording runs
ui_dump rec-stop
ui_has "$LOG/ui-rec-stop.xml" "$REC_MARK" || no_label rec-stop
tap_label 'Shutter' rec-stop || no_label rec-stop
wd_clear
nap 6
A logcat -d > "$LOG/logcat-rec.txt"
A shell dmesg > "$LOG/dmesg.txt" 2>/dev/null

grep -E 'Stream #|streams from|Input [0-9]+x[0-9]+' "$LOG/logcat-rec.txt" | tail -12 > "$LOG/hal-streams.txt"
grep -qE 'from 1912x1080|from 1916x1080' "$LOG/hal-streams.txt" && ok "hal: recording configured from the 1080p mode ($(grep -o 'Input [0-9x]*-[A-Z0-9-]* stride [0-9]*' "$LOG/hal-streams.txt" | tail -1))" || bad "hal: recording did not use the fast source (hal-streams.txt; a 1600x1200 preview keeps 3992x3000)"
if grep -q ' unknown$' "$LOG/target-fps.txt"; then
	# no dump / no aeTargetFpsRange in it: unknown, not "the app never asked"
	INCONCL=1; say "NOTE INCONCLUSIVE what the app asked for is unknown ($([ -s "$LOG/dumpsys-rec-full.txt" ] && echo "no aeTargetFpsRange in dumpsys-rec-full.txt" || echo "dumpsys-rec-full.txt is empty")): the clip's frame rate decides"
elif grep -q "^ *[0-9]* $VIDEO_FPS_TARGET-$VIDEO_FPS_TARGET\$" "$LOG/target-fps.txt"; then ok "app asked for a $VIDEO_FPS_TARGET-$VIDEO_FPS_TARGET range (dumpsys aeTargetFpsRange)"
else say "NOTE app never asked $VIDEO_FPS_TARGET-$VIDEO_FPS_TARGET (target-fps.txt: $(tr '\n' ' ' < "$LOG/target-fps.txt")): look at screen-video.png"; fi
grep -ciE 'Camera configuration adjusted|configure.*(fail|error)|FD_SET|Fatal signal' "$LOG/logcat-rec.txt" | grep -qx 0 && ok "no configure errors, no crash in logcat" || bad "configure error or crash in logcat-rec.txt"

# 4. the file: the newest mp4 whose name was not in files-before.txt. REC_FILE is
# set before the pull, so every path deletes it from the phone; the pulled copy
# $CLIP (name unique to this run) is what is analysed, never an old rec.mp4.
l=$(A shell 'ls -t /sdcard/DCIM/Camera/*.mp4 /sdcard/Movies/*.mp4 2>/dev/null; echo DOHA_LS_END' | tr -d '\r')
fps=; dur=
if ! echo "$l" | grep -qx DOHA_LS_END; then bad "ls of the new mp4 failed (no end marker): cannot tell which file is this run's"
else
	f=$(echo "$l" | grep -v '^DOHA_LS_END$' | head -1)
	if [ -z "$f" ] || grep -Fxq "$(basename "$f")" "$LOG/files-before.txt"; then
		bad "no new mp4 found (newest: '${f:-none}'; labels-rec-*.txt, screen-recording.png show what was tapped)"
	else
		REC_FILE=$f; REC_ON=0   # the recording is over and the file known: removed from the phone by the exit trap
		if ATMO=180 A pull "$f" "$CLIP" >/dev/null && [ -s "$CLIP" ]; then
			timeout -k 2 60 python3 -I "$HERE/../camera/mp4stts.py" "$CLIP" 2>&1 | tee "$LOG/mp4-timing.txt"
			fps=$(clip_fps "$CLIP"); dur=$(clip_dur "$CLIP")
			[ $nolabel = 1 ] && say "NOTE the frame rate was not selected in the UI (no fps label matched): the clip is Aperture's default; goal ~$VIDEO_FPS_TARGET"
			say "RESULT recorded video ${fps:-?} fps average, ${dur:-?} s long (requested $D s; goal ~$VIDEO_FPS_TARGET fps; $VIDEO_FPS_MODE_A = mode A or no $VIDEO_FPS_TARGET fps range; <$VIDEO_FPS_MODE_A = softISP too slow). Provider CPU: top.txt"
		else bad "pull of $f failed or gave an empty file: nothing to analyse (the phone copy is removed on exit)"; fi
	fi
fi
# 5. verdict: PASS 0, FAIL 1, INCONCLUSIVE 3 (thresholds in the header)
[ $nolabel = 1 ] && reached=0
v=$(verdict_for "$fps" "$dur" "$D" "$reached" "$DOHA_FAIL"); w=${v%% *}
# an unknown (empty dump) never lets a run pass: PASS becomes INCONCLUSIVE
[ "$w" = PASS ] && [ "${INCONCL:-0}" = 1 ] && { w=INCONCLUSIVE; v="INCONCLUSIVE ${v#* }, but a dumpsys check was unknown (see the NOTE INCONCLUSIVE lines above)"; }
say "$w done: ${v#* } ($DOHA_FAIL FAIL)"
case $w in PASS) exit 0 ;; FAIL) exit 1 ;; *) exit 3 ;; esac
