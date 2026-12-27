#!/bin/bash
# Long solo rear video recording in Aperture (#238, "not yet tested": moving
# scenes, recordings over a minute). Host side, one adb device, mainline
# image booted, camera provider running (`test-boot.sh restart <imagedir>`
# first). Test plan and verdicts: docs/mainline/CAMERA.md, 6.1.5.
#
# Default is `--no-player` (backlog 229): the first version played a clip in
# split-screen during the recording. That stops and resumes Aperture, and
# Aperture (CameraX) crashes on the resume ("Trying to rebind camera while
# camera is not in IDLE state": the camera rebind is not IDLE when the
# split-screen starts, p1222e, CAMERA.md 6.1.5), so the camera was never
# measured. So by default nothing else touches the screen. `--player` brings
# the decode-during-recording mode back (for a recorder that survives it, or
# to retest Aperture): at t+25 s a tagged clip starts in windowing mode
# WINMODE (1 fullscreen, 4 split-screen secondary = default, 5 freeform;
# only with --player), media volume 0 (put back at the end), screencaps every
# 10 s checked for pure red; the liveness checks below then show whether
# Aperture survived.
#
# Usage: video-long-238.sh [--player|--no-player] <runname> [record-seconds]   (default 180)
#        video-long-238.sh --app [--apk <file>] <runname> [record-seconds]   (DohaVideoRecorder instead of Aperture)
#        video-long-238.sh clip <file.mp4> [min-seconds]   (frame-timing summary of any clip, ffprobe on the host, no phone)
#        video-long-238.sh selftest                      (host only, fake adb and ffprobe)
#   CLIP=<mp4>            tagged clip for --player (default ~/doha/mainline/logs/color-238/v1080-709.mp4)
#   WINMODE=1|4|5         only with --player (default 4)
#   APK=<apk>             recorder app for --app (default ~/doha/mainline/android/video-recorder-app.apk)
#   (only the test unit <test-unit> is driven; any other serial is refused)
#
# Steps: finish the setup wizard (a wizard on top hides Aperture; a wipe
# resets it), start Aperture, find VIDEO tab and shutter by label in
# `uiautomator dump` (no blind taps: a missing label saves a screencap and
# ends the run), record. Every 3 s a liveness check: the Aperture pid is the
# one seen at the start and `dumpsys media.camera` still lists Aperture as a
# camera client; the first miss is a FAIL with the time (t+N s) and the run
# stops there. At the end stop with the shutter (only while the pause button
# shows a recording runs), pull the mp4 and check it with
# video-long-238-check.py (duration, size, gaps, jitter) and with an ffprobe
# frame-timing summary (`clip` mode: median/max gap, jitter vs the limit).
# --app (backlog 238): drives mainline/android/video-recorder-app (camera2 +
# MediaRecorder, no CameraX) instead of Aperture, so the 175 s recording does
# not depend on Aperture's lifecycle. Install check (`pm path`, else `adb
# install` of --apk/APK), `pm grant CAMERA`, `logcat -c`, `am start -n
# org.doha.videorecorder/.RecordActivity --ei seconds D`, then every 3 s
# `logcat -d -s DohaRec`: DONE ok ends the wait (timeout D+30 s); FAIL:,
# STOP (<reason other than "time up">), DONE failed, a gone app pid or (after
# START) no camera client in `dumpsys media.camera` are a FAIL. The FILE path
# is pulled and checked like the Aperture clip. No shutter taps, no
# uiautomator; --player is refused with --app.
# Safety (#238 review): every adb call has a timeout; a run needing more than the
# bring-up timer has left (D + 90 s) is refused (no timer = allowed, noted);
# Aperture mode arms a phone-side stop (force-stop of Aperture at D+45 s, only if
# this script is gone by then); INT/TERM/HUP run the cleanup, which ignores later
# signals; media volume is 0 during the run and put back; a checker crash is a FAIL.
# SKIP (exit 0) when persist.vendor.doha.camera.rear is not 1: the rear
# camera is not loaded.
# The scene: the phone cannot film itself, so the owner points the rear
# camera at something that moves for the whole run (15 s warning first). Only
# frame timing and size are checked, not the picture.
# Output: ~/doha/mainline/logs/<runname>/video-long/ ; verdicts on stdout.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PY="python3 -I $HERE/video-long-238-check.py"
# selftest only: V238_CHECK replaces the checker (a crashing one)
[ -n "${V238_FAST:-}" ] && [ -n "${V238_CHECK:-}" ] && PY=$V238_CHECK
# Serial guard (only the test unit <test-unit> is driven): lib/doha-test.sh.
. "$HERE/lib/doha-test.sh"
. "$HERE/lib/camera-thresholds.sh"
. "$HERE/lib/camera-dump.sh"
. "$HERE/lib/camera-ui.sh"
# `x &` and `nohup x` start with INT/HUP ignored and bash cannot trap those:
# re-exec once with the defaults so the INT/TERM/HUP traps below work (#238).
doha_int_default "$@"
PLAYER=0; APP=0; APK=${APK:-$HOME/doha/mainline/android/video-recorder-app.apk}; _a=()
while [ $# -gt 0 ]; do case $1 in
	--player) PLAYER=1 ;; --no-player) PLAYER=0 ;; --app) APP=1 ;;
	--apk) [ $# -ge 2 ] || { echo "--apk needs a file" >&2; exit 2; }; APK=$2; shift ;;
	*) _a+=("$1") ;; esac; shift; done
[ $APP = 1 ] && [ $PLAYER = 1 ] && { echo "--player is not supported with --app" >&2; exit 2; }
set -- ${_a[@]+"${_a[@]}"}
WIN=${WINMODE:-4}
if [ -n "${WINMODE:-}" ] && [ "${1:-}" != selftest ]; then
	[ $PLAYER = 1 ] || { echo "WINMODE only makes sense with --player" >&2; exit 2; }
	case $WIN in 1|4|5) ;; *) echo "WINMODE must be 1, 4 or 5, not '$WIN'" >&2; exit 2 ;; esac
fi

# clip_summary <file> [min-dur]: frame timing of any clip from ffprobe's packet
# pts_time (host only): median and max gap, jitter (stdev/median) vs the
# limit, duration, PASS/FAIL. Limits from lib/camera-thresholds.sh.
clip_summary() {
	local f=$1 mind=${2:-$VIDEO_LONG_MIN_DUR_S}
	[ -f "$f" ] || { echo "FAIL clip: no such file $f"; return 1; }
	command -v ffprobe >/dev/null || { echo "FAIL clip: ffprobe not on this host"; return 1; }
	ffprobe -v error -select_streams v:0 -show_entries packet=pts_time -of csv=p=0 "$f" 2>/dev/null | awk -v mind="$mind" -v gmax="$VIDEO_GAP_MAX_MS" -v jmax="$VIDEO_JITTER_MAX_PCT" '
	/^[0-9.]+/ { t[n++] = $1 + 0 }
	END {
		if (n < 3) { print "FAIL clip: fewer than 3 frames from ffprobe"; exit 1 }
		# pts is in display order but the packets can be in decode order: sort
		for (i = 1; i < n; i++) { v = t[i]; j = i - 1; while (j >= 0 && t[j] > v) { t[j+1] = t[j]; j-- } t[j+1] = v }
		for (i = 1; i < n; i++) g[i-1] = (t[i] - t[i-1]) * 1000
		m = n - 1
		for (i = 0; i < m; i++) s[i] = g[i]
		for (i = 1; i < m; i++) { v = s[i]; j = i - 1; while (j >= 0 && s[j] > v) { s[j+1] = s[j]; j-- } s[j+1] = v }
		med = (m % 2) ? s[(m-1)/2] : (s[m/2-1] + s[m/2]) / 2
		max = s[m-1]; for (i = 0; i < m; i++) { sum += g[i] } mean = sum / m
		for (i = 0; i < m; i++) { d = g[i] - mean; sq += d * d } sd = sqrt(sq / m)
		jit = med > 0 ? 100 * sd / med : 999
		dur = t[n-1] - t[0] + med / 1000
		printf "INFO clip: %d frames, duration %.1f s, median gap %.1f ms, max gap %.1f ms, jitter %.1f %% (limit %g %%)\n", n, dur, med, max, jit, jmax
		f = 0
		if (dur >= mind) printf "PASS clip: duration %.1f s (need >= %g)\n", dur, mind; else { printf "FAIL clip: duration %.1f s (need >= %g)\n", dur, mind; f = 1 }
		if (max <= gmax) printf "PASS clip: max gap %.1f ms (limit %g)\n", max, gmax; else { printf "FAIL clip: max gap %.1f ms (limit %g)\n", max, gmax; f = 1 }
		if (jit < jmax) printf "PASS clip: jitter %.1f %% (limit %g)\n", jit, jmax; else { printf "FAIL clip: jitter %.1f %% (limit %g)\n", jit, jmax; f = 1 }
		print f ? "FAIL clip: frame timing" : "PASS clip: frame timing"
		exit f
	}'
}
if [ "${1:-}" = clip ]; then clip_summary "${2:?clip file}" ${3:+"$3"}; exit $?; fi
APERTURE=org.lineageos.aperture
REC_MARK='Pause/resume video recording'   # exists only while recording
STEP=3                                     # seconds between liveness checks
FX=$HERE/tests/fixtures/camera-video

# ---------------------------------------------------------------- selftest
# Runs the real script against a fake adb in a temp dir. State files in it:
#   pid (Aperture pid, absent = dead), cam (Aperture is a camera client),
#   mode (photo|video), rec (recording), clip (mp4 the phone "holds"),
#   die_at (the Nth pidof call removes pid and cam), rear (1 = camera loaded)
selftest_fake() {
	local d=$1; mkdir -p "$d/bin"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); FX=$(cat "$d/fx")
echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
[ -e "$d/dead" ] && [ "$1" != devices ] && exec sleep 20   # adb gone after the abort point
case $1 in
devices) printf 'List of devices attached\nTESTUNIT01\tdevice\n\n'; exit 0 ;;
install) touch "$d/appinstalled"; exit 0 ;;
pull) case $2 in *.mp4) [ -e "$d/pullfail" ] && exit 1; cp "$d/clip.mp4" "$3" ;; *) if [ -e "$d/screen.png" ]; then cp "$d/screen.png" "$3"; else : > "$3"; fi ;; esac; exit 0 ;;
shell) shift ;;
logcat) [ "$*" = "logcat -d -s DohaRec" ] || exit 0 ;;
*) exit 0 ;;
esac
case "$*" in
"getprop persist.vendor.doha.camera.rear") cat "$d/rear" ;;
"getprop ro.product.device") [ -e "$d/lineage" ] && echo amogus_doha || echo amogus_doha_mainline ;;
"cat /proc/cmdline") [ -e "$d/cmdfail" ] && exit 1; [ -e "$d/cmdempty" ] && exit 0; [ -e "$d/cmdhang" ] && exec sleep 20; cat "$d/cmdline" 2>/dev/null || echo "quiet androidboot.slot_suffix=_b" ;;
"cat /proc/uptime") echo "$(cat "$d/uptime" 2>/dev/null || echo 100).50 90.00" ;;
"pm disable-user "*) touch "$d/wizard-disabled" ;;
"settings put "*) [ -e "$d/nowizard" ] || echo "$5" > "$d/set-$4" ;;
"settings get secure user_setup_complete") cat "$d/set-user_setup_complete" 2>/dev/null || echo 0 ;;
"settings get global device_provisioned") cat "$d/set-device_provisioned" 2>/dev/null || echo 0 ;;
"am force-stop $APERTURE_NAME"|"am force-stop org.lineageos.aperture") echo 4242 > "$d/pid"; echo photo > "$d/mode"; rm -f "$d/rec" ;;
"cmd media_session volume --stream 3 --get") echo "volume is $(cat "$d/vol" 2>/dev/null || echo 7)" ;;
"cmd media_session volume --stream 3 --set "*) echo "${7}" > "$d/vol" ;;
"am start -n org.doha.videorecorder/"*) echo 5151 > "$d/apppid"; touch "$d/appcam"; echo 0 > "$d/appn" ;;
"pm path org.doha.videorecorder") [ -e "$d/appinstalled" ] && { echo package:/data/app/x/base.apk; exit 0; }; exit 1 ;;
"pidof org.doha.videorecorder") [ -e "$d/apppid" ] && cat "$d/apppid" || exit 1 ;;
"logcat -d -s DohaRec")
	n=$(( $(cat "$d/appn" 2>/dev/null || echo 0) + 1 )); echo $n > "$d/appn"
	echo "I/DohaRec( 5151): request: seconds=10 size=1920x1080 fps=30 camera=0"
	F=/sdcard/Android/data/org.doha.videorecorder/files/rec-20261222-120000-1920x1080-30fps.mp4
	[ "$n" -ge 2 ] && echo "I/DohaRec( 5151): START $F for 10 s"
	case $(cat "$d/appscen") in
	pidgone) [ "$n" -ge 3 ] && rm -f "$d/apppid" ;;
	fail) [ "$n" -ge 3 ] && echo "E/DohaRec( 5151): FAIL: camera error 4" ;;
	paused) [ "$n" -ge 3 ] && echo "I/DohaRec( 5151): stopped: activity paused" && echo "I/DohaRec( 5151): STOP (activity paused) after 4000 ms, frames 120" ;;
	failedfile) [ "$n" -ge 4 ] && echo "I/DohaRec( 5151): STOP (time up) after 10000 ms, frames 300" && echo "I/DohaRec( 5151): FILE $F bytes 0 (not finalized)" && echo "I/DohaRec( 5151): DONE failed" ;;
	ok) [ "$n" -ge 4 ] && echo "I/DohaRec( 5151): STOP (time up) after 10000 ms, frames 300" && echo "I/DohaRec( 5151): FILE $F bytes 123456" && echo "I/DohaRec( 5151): DONE ok" ;;
	esac ;;
"touch /data/local/tmp/v238-stop-"*) [ -e "$d/wdhang" ] && exec sleep 20 ;;
"am start "*) echo 4242 > "$d/pid"; touch "$d/cam" ;;
"dumpsys window"*) echo "  mCurrentFocus=Window{1 u0 org.lineageos.aperture/org.lineageos.aperture.ui.activities.CameraActivity}" ;;
"uiautomator dump"*) : ;;
"cat /sdcard/u.xml")
	if [ -e "$d/emptyafter" ] && [ -e "$d/started" ] && [ ! -e "$d/rec" ]; then :   # dump timed out after the stop tap
	elif [ -e "$d/rec" ] && { [ ! -e "$d/norecmark" ] || [ "$(cat "$d/pidof.n" 2>/dev/null || echo 0)" -lt 3 ]; }; then cat "$FX/ui-aperture-recording.xml"
	elif [ -e "$d/rec" ]; then cat "$FX/ui-aperture-video-60.xml"
	elif [ "$(cat "$d/mode")" = video ]; then cat "$FX/ui-aperture-video-60.xml"
	else cat "$FX/ui-aperture-photo.xml"; fi ;;
"input tap "*)
	if [ "$4" -ge 2200 ]; then echo video > "$d/mode"
	elif [ "$(cat "$d/mode")" = video ]; then
		if [ -e "$d/rec" ]; then rm -f "$d/rec"; else touch "$d/rec" "$d/started"; fi
	fi ;;
"pidof org.lineageos.aperture")
	[ -e "$d/hang" ] && exec sleep 20   # a hung adb call: the host timeout must cut it
	n=$(( $(cat "$d/pidof.n" 2>/dev/null || echo 0) + 1 )); echo $n > "$d/pidof.n"
	if [ -e "$d/die_at" ] && [ "$n" -ge "$(cat "$d/die_at")" ]; then rm -f "$d/pid" "$d/cam"; fi
	[ -e "$d/pid" ] && cat "$d/pid" || exit 1 ;;
"dumpsys media.camera")
	echo "== Camera service state =="
	[ -e "$d/appcam" ] && echo "Client: package org.doha.videorecorder, camera libcamera/0"
	[ -e "$d/cam" ] && echo "Client: package org.lineageos.aperture, camera libcamera/0" ;;
"logcat -d"*) [ -e "$d/die_at" ] && [ ! -e "$d/pid" ] && echo "am_crash: [4242,0,org.lineageos.aperture,IllegalArgumentException]" ;;
"ls -t "*) [ -e "$d/started" ] && echo /sdcard/DCIM/Camera/VID_1.mp4 ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"; echo "$FX" > "$d/fx"; echo 1 > "$d/rear"
	# fake ffprobe: prints the pts_time list kept in $d/pts
	cat > "$d/bin/ffprobe" <<'FAKEP'
#!/bin/bash
cat "$(dirname "$(dirname "$0")")/pts"
FAKEP
	chmod +x "$d/bin/ffprobe"
}
# selftest_pts <file> <count> <step-ms> [stutter]: pts_time list; stutter = every 2nd gap is 4x
selftest_pts() { awk -v n="$2" -v st="$3" -v x="${4:-0}" 'BEGIN { t = 0; for (i = 0; i < n; i++) { printf "%.6f\n", t; t += st / 1000 * ((x && i % 2) ? 4 : 1) } }' > "$1"; }
# selftest_case name clipkind want_rc want_pattern [die_at=N|nocam|norear|lineage|nowizard|pullfail|abort_at=N|abort_nomark|abort_int|abort_hup|abort_twice|hang|badcheck|timer=TMO,UP|player[=WINMODE]|badwin]
selftest_case() {
	local name=$1 kind=$2 rc=$3 pat=$4 opt=${5:-} t xa=() xe=() tstart=$SECONDS; t=$(mktemp -d) || return 1
	selftest_fake "$t"; $PY synth "$t/clip.mp4" "$kind"
	selftest_pts "$t/pts" 6000 33.3   # 200 s, even gaps
	V238_ABORT_AT=; local sig=TERM twice= adbtmo= chk=
	case $opt in
	abort_int) V238_ABORT_AT=5; sig=INT ;;
	abort_hup) V238_ABORT_AT=5; sig=HUP ;;
	abort_twice) V238_ABORT_AT=5; twice=1 ;;
	cmdfail|cmdempty) touch "$t/$opt" ;;
	cmdhang) touch "$t/cmdhang"; adbtmo=1 ;;
	wdhang) touch "$t/wdhang"; adbtmo=1 ;;
	deadexit) V238_ABORT_AT=5; xe=(V238_EXIT_TMO=1 V238_DEAD_FILE="$t/dead") ;;
	hang) touch "$t/hang"; adbtmo=1 ;;
	badcheck) printf '#!/bin/bash\necho "Traceback (most recent call last): boom" >&2; exit 1\n' > "$t/chk"; chmod +x "$t/chk"; chk="$t/chk" ;;
	timer=*) echo "x androidboot.doha.timeout=${opt#timer=}" | sed 's/,.*//' > "$t/cmdline"; echo "${opt#*,}" > "$t/uptime" ;;
	die_at=*) echo "${opt#die_at=}" > "$t/die_at" ;;
	nocam) touch "$t/nocam" ;;
	norear) echo 0 > "$t/rear" ;;
	lineage) touch "$t/lineage" ;;
	nowizard) touch "$t/nowizard" ;;
	emptydump) touch "$t/emptyafter" ;;
	pullfail) touch "$t/pullfail" ;;
	abort_at=*) V238_ABORT_AT=${opt#abort_at=} ;;
	abort_nomark) V238_ABORT_AT=5; touch "$t/norecmark" ;;
	player*)
		xa=(--player); [ "$opt" = player ] || xe=(WINMODE="${opt#player=}")
		cp "$t/clip.mp4" "$t/tagged.mp4"; xe+=(CLIP="$t/tagged.mp4")
		python3 -I -c "import sys; sys.path.insert(0, sys.argv[1]); import importlib.util as u; s=u.spec_from_file_location('c', sys.argv[1]+'/video-long-238-check.py'); m=u.module_from_spec(s); s.loader.exec_module(m); m.synth_png(sys.argv[2], 64, 64, (254,0,0))" "$HERE" "$t/screen.png" ;;
	badwin) xe=(WINMODE=4) ;;
	esac
	# nocam: the camera never becomes a client (am start must not create cam)
	[ "$opt" = nocam ] && sed -i 's|touch "\$d/cam" ;;|[ -e "$d/nocam" ] \|\| touch "$d/cam" ;;|' "$t/bin/adb"
	env -u S -u SERIAL -u DOHA_SERIAL -u ANDROID_SERIAL V238_FAST=1 V238_ABORT_AT="${V238_ABORT_AT:-}" V238_ABORT_SIG=$sig V238_ABORT_TWICE=$twice V238_ADB_TMO=$adbtmo V238_CHECK=$chk DOHA_LOGS="$t/logs" PATH="$t/bin:$PATH" ${xe[@]+"${xe[@]}"} \
		bash "$0" ${xa[@]+"${xa[@]}"} run1 > "$t/out" 2>&1; local got=$?
	doha_expect "$name: exit code" "$got" "$rc"
	if grep -qE "$pat" "$t/out"; then doha_pass "$name: output matches /$pat/"
	else doha_fail "$name: no line matching /$pat/"; tail -5 "$t/out"; fi
	# the wizard settings and cleanup, once (pass case)
	if [ "$name" = pass ]; then
		doha_expect "$name: user_setup_complete put" "$(cat "$t/set-user_setup_complete" 2>/dev/null)" 1
		doha_expect "$name: device_provisioned put" "$(cat "$t/set-device_provisioned" 2>/dev/null)" 1
		doha_expect "$name: 60 liveness checks" "$(grep -c 'dumpsys media.camera' "$t/log")" 60
		doha_expect "$name: no player by default (no windowing mode, no VIEW intent)" "$(grep -cE 'windowingMode|android.intent.action.VIEW' "$t/log")" 0
		doha_expect "$name: device_provisioning_mobile_data 0" "$(cat "$t/set-device_provisioning_mobile_data" 2>/dev/null)" 0
		doha_expect "$name: svc data disable after the provisioned flag" "$(grep -n -E 'svc data disable|settings put global device_provisioned' "$t/log" | sed 's/^[0-9]*://' | head -2 | tr '\n' '|')" "-s TESTUNIT01 shell settings put global device_provisioned 1|-s TESTUNIT01 shell svc data disable|"
		doha_expect "$name: svc data enable never called" "$(grep -c 'svc data enable' "$t/log")" 0
		doha_expect "$name: ffprobe timing summary" "$(grep -c '^PASS clip: frame timing' "$t/out")" 1
		doha_expect "$name: rm of phone files has no wildcard" "$(grep 'rm -f' "$t/log" | grep -c '\*')" 0
		doha_expect "$name: phone copy removed after the pull" "$(grep -c 'rm -f /sdcard/DCIM/Camera/VID_1.mp4' "$t/log")" 1
		doha_expect "$name: no timer note" "$(grep -c 'NOTE no bring-up timer' "$t/out")" 1
		doha_expect "$name: phone-side stop armed once, before the start tap" "$(grep -n -E 'setsid nohup sh -c|input tap' "$t/log" | sed -n 2p | grep -c setsid)" 1
		doha_expect "$name: phone-side stop is D+45 s and force-stops only Aperture" "$(grep 'setsid nohup' "$t/log" | grep -c -- '-lt 225 .*am force-stop org.lineageos.aperture; rm -f')" 1
		doha_expect "$name: phone-side stop flag removed on exit" "$(grep -c 'shell rm -f /data/local/tmp/v238-stop-' "$t/log")" 1
		doha_expect "$name: media volume 0 for Aperture, put back to 7" "$(cat "$t/vol")" 7
		doha_expect "$name: setup wizard disabled on mainline" "$([ -e "$t/wizard-disabled" ] && echo yes || echo no)" yes
	fi
	if [ "$name" = player ] || [ "$name" = player-win5 ]; then
		local WANTWIN=4; [ "$name" = player-win5 ] && WANTWIN=5
		doha_expect "$name: VIEW intent with windowing mode" "$(grep -c "android.intent.action.VIEW .*--windowingMode ${WANTWIN}" "$t/log")" 1
	fi
	if [ "$name" = player ]; then
		doha_expect "$name: default windowing mode 4" "$(grep -c -- '--windowingMode 4' "$t/log")" 1
		doha_expect "$name: player closed with BACK" "$(grep -c 'KEYCODE_BACK' "$t/log")" 1
		doha_expect "$name: volume put back to 7" "$(cat "$t/vol")" 7
		doha_expect "$name: volume set to 0 before the player" "$(grep -n -E 'volume --stream 3 --set 0|windowingMode' "$t/log" | head -1 | grep -c 'set 0')" 1
	fi
	if [ "$name" = lineage ]; then
		doha_expect "$name: setup wizard not disabled" "$([ -e "$t/wizard-disabled" ] && echo yes || echo no)" no
	fi
	if [ "$name" = pullfail ]; then
		doha_expect "$name: phone copy kept" "$(grep -c 'rm -f /sdcard/DCIM' "$t/log")" 0
	fi
	if [ "$name" = abort-recording ]; then
		doha_expect "$name: recording stopped by the exit trap" "$([ -e "$t/rec" ] && echo running || echo stopped)" stopped
		doha_expect "$name: 3 taps (video tab, start, stop)" "$(grep -c 'input tap' "$t/log")" 3
	fi
	if [ "$name" = abort-nomark ]; then
		doha_expect "$name: nothing tapped by the exit trap" "$(grep -c 'input tap' "$t/log")" 2
	fi
	case $name in
	abort-int|abort-hup|abort-twice) doha_expect "$name: recording stopped by the exit trap" "$([ -e "$t/rec" ] && echo running || echo stopped)" stopped
		doha_expect "$name: phone files removed after the abort" "$(grep -c 'rm -f /sdcard/u.xml' "$t/log")" 1
		doha_expect "$name: phone-side stop flag removed" "$(grep -c 'shell rm -f /data/local/tmp/v238-stop-' "$t/log")" 1 ;;
	cmd-fail|cmd-empty|cmd-hang) doha_expect "$name: nothing sent to the phone past the cmdline read" "$(grep -c -E 'settings put|am start|svc data|setsid' "$t/log")" 0
		doha_expect "$name: not reported as no timer" "$(grep -c 'NOTE no bring-up timer' "$t/out")" 0 ;;
	wd-hang) doha_expect "$name: flag removal still tried after the arming call timed out" "$(grep -c 'shell rm -f /data/local/tmp/v238-stop-' "$t/log")" 1 ;;
	dead-exit) doha_expect "$name: cleanup with dead adb took under 30 s" "$(( SECONDS - tstart < 30 ? 1 : 0 ))" 1
		doha_expect "$name: all cleanup calls still tried (volume, phone files)" "$(grep -c -E 'volume --stream 3 --set 7|rm -f /sdcard/s2.png' "$t/log")" 2 ;;
	timer-short) doha_expect "$name: nothing sent to the phone past the timer read" "$(grep -c -E 'settings put|am start|svc data' "$t/log")" 0 ;;
	timer-ok) doha_expect "$name: timer note" "$(grep -c 'NOTE bring-up timer: about 3500 s left' "$t/out")" 1 ;;
	adb-hang) doha_expect "$name: ran in seconds, not 20 s per call" "$(( SECONDS - ${tstart:-0} < 60 ? 1 : 0 ))" 1 ;;
	checker-crash) doha_expect "$name: checker crash counted as FAIL" "$(grep -c '^FAIL checker: video-long-238-check.py mp4 exited 1' "$t/out")" 1 ;;
	esac
	[ "$name" = norear ] && doha_expect "$name: no adb call past the property" "$(grep -c 'am start' "$t/log")" 0
	rm -rf "$t"
}
# selftest_app_case name clipkind want_rc want_pattern scenario: --app run, 10 s recording
selftest_app_case() {
	local name=$1 kind=$2 rc=$3 pat=$4 scen=$5 t; t=$(mktemp -d) || return 1
	selftest_fake "$t"; $PY synth "$t/clip.mp4" "$kind"; selftest_pts "$t/pts" 6000 33.3
	echo "$scen" > "$t/appscen"; : > "$t/app.apk"
	env -u S -u SERIAL -u DOHA_SERIAL -u ANDROID_SERIAL V238_FAST=1 DOHA_LOGS="$t/logs" PATH="$t/bin:$PATH" \
		bash "$0" --app --apk "$t/app.apk" run1 10 > "$t/out" 2>&1; local got=$?
	doha_expect "$name: exit code" "$got" "$rc"
	if grep -qE "$pat" "$t/out"; then doha_pass "$name: output matches /$pat/"
	else doha_fail "$name: no line matching /$pat/"; tail -5 "$t/out"; fi
	doha_expect "$name: app installed once (pm path missing)" "$(grep -c ' install ' "$t/log")" 1
	doha_expect "$name: CAMERA granted" "$(grep -c 'pm grant org.doha.videorecorder android.permission.CAMERA' "$t/log")" 1
	doha_expect "$name: logcat -c before am start" "$(grep -n -E 'logcat -c|am start -n org.doha.videorecorder' "$t/log" | sed 's/^[0-9]*://' | cut -c1-31 | tr '\n' '|')" "-s TESTUNIT01 logcat -c|-s TESTUNIT01 shell am start -n|"
	doha_expect "$name: am start with the seconds extra" "$(grep -c 'am start -n org.doha.videorecorder/.RecordActivity --ei seconds 10' "$t/log")" 1
	doha_expect "$name: Aperture never touched" "$(grep -ci 'aperture' "$t/log")" 0
	case $name in app-fail-line|app-paused|app-pid-gone|app-timeout|app-done-failed)
		doha_expect "$name: unfinalized mp4 removed from the phone" "$(grep -c 'rm -f /sdcard/Android/data/org.doha.videorecorder/files/rec-' "$t/log")" 1 ;; esac
	doha_expect "$name: no phone-side stop script (the app stops itself)" "$(grep -c 'setsid' "$t/log")" 0
	doha_expect "$name: no input tap" "$(grep -c 'input tap' "$t/log")" 0
	if [ "$name" = app-pass ]; then
		doha_expect "$name: clip pulled" "$(grep -c 'pull /sdcard/Android/data/org.doha.videorecorder/files/rec-.*mp4' "$t/log")" 1
		doha_expect "$name: ffprobe timing summary" "$(grep -c '^PASS clip: frame timing' "$t/out")" 1
		doha_expect "$name: phone copy removed after the pull" "$(grep -c 'rm -f /sdcard/Android/data/org.doha.videorecorder/files/rec-' "$t/log")" 1
	fi
	rm -rf "$t"
}
if [ "${1:-}" = selftest ]; then
	bash -n "$0" && doha_pass "bash syntax" || doha_fail "bash syntax"
	$PY selftest >/dev/null && doha_pass "python checker selftest" || doha_fail "python checker selftest"
	doha_refusal_case video-long-238 "$0" run1
	selftest_case pass good 0 'PASS liveness: .* checks'
	selftest_case aperture-dies good 1 'FAIL liveness: Aperture process gone at t\+[0-9]+ s' die_at=20
	selftest_case no-client good 1 'FAIL liveness: .*no camera client at t\+3 s' nocam
	selftest_case short-clip short 1 'FAIL duration'
	selftest_case norear good 0 '^SKIP' norear
	selftest_case lineage good 0 'NOTE setup wizard step skipped' lineage
	selftest_case wizard-unfinished good 1 'FAIL could not set user_setup_complete.*finish the setup wizard' nowizard
	selftest_case pullfail good 1 'FAIL .*pull' pullfail
	selftest_case emptydump-after-stop good 3 '^INCONCLUSIVE done: .*cannot tell' emptydump
	selftest_case abort-recording good 143 'NOTE abort: recording stopped' abort_at=5
	selftest_case abort-nomark good 143 'NOTE abort: .*nothing tapped' abort_nomark
	selftest_case abort-int good 130 'NOTE abort: recording stopped' abort_int
	selftest_case abort-hup good 129 'NOTE abort: recording stopped' abort_hup
	selftest_case abort-twice good 143 'NOTE abort: recording stopped' abort_twice
	selftest_case timer-short good 2 'FAIL refused: the bring-up timer reboots the phone in about 150 s' timer=200,50
	selftest_case cmd-fail good 2 'FAIL refused: could not read /proc/cmdline' cmdfail
	selftest_case cmd-empty good 2 'FAIL refused: could not read /proc/cmdline' cmdempty
	selftest_case cmd-hang good 2 'FAIL refused: could not read /proc/cmdline' cmdhang
	selftest_case wd-hang good 0 'PASS liveness' wdhang
	selftest_case dead-exit good 143 'NOTE abort' deadexit
	selftest_case timer-ok good 0 'PASS liveness' timer=3600,100
	selftest_case adb-hang good 1 'FAIL Aperture has no pid' hang
	selftest_case checker-crash good 1 'FAIL checker: ' badcheck
	selftest_case player good 0 'PASS tagged clip: pure red' player
	selftest_case player-win5 good 0 'PASS tagged clip: pure red' player=5
	selftest_case winmode-without-player good 2 'WINMODE only makes sense with --player' badwin
	selftest_case badwin-value good 2 'WINMODE must be 1, 4 or 5' player=3
	selftest_app_case app-pass good 0 'PASS liveness: .*recorder app' ok
	selftest_app_case app-done-failed good 1 'FAIL app: DONE failed' failedfile
	selftest_app_case app-timeout good 1 'FAIL app: no DONE after 40 s' timeout
	selftest_app_case app-fail-line good 1 'FAIL app: .*FAIL: camera error 4' fail
	selftest_app_case app-paused good 1 'FAIL app: .*STOP \(activity paused\)' paused
	selftest_app_case app-pid-gone good 1 'FAIL liveness: recorder app process gone' pidgone
	tp=$(mktemp -d); bash "$0" --app --player run1 > "$tp/o" 2>&1; doha_expect "--app --player refused: exit" "$?" 2
	grep -q -- '--player is not supported with --app' "$tp/o" && doha_pass "--app --player: message" || doha_fail "--app --player: message"; rm -rf "$tp"
	# frame timing summary (clip mode, fake ffprobe on PATH, no adb)
	tc=$(mktemp -d); mkdir -p "$tc/bin"; : > "$tc/f.mp4"
	printf '#!/bin/bash\ncat "%s/pts"\n' "$tc" > "$tc/bin/ffprobe"; chmod +x "$tc/bin/ffprobe"
	selftest_pts "$tc/pts" 6000 33.3
	PATH="$tc/bin:$PATH" bash "$0" clip "$tc/f.mp4" > "$tc/o" 2>&1; doha_expect "clip good: exit" "$?" 0
	doha_expect "clip good: summary line" "$(grep -cE '^INFO clip: 6000 frames, duration 199\.8 s, median gap 33\.3 ms, max gap 33\.3 ms, jitter 0\.0 % \(limit 35 %\)' "$tc/o")" 1
	selftest_pts "$tc/pts" 6000 33.3 1
	PATH="$tc/bin:$PATH" bash "$0" clip "$tc/f.mp4" > "$tc/o" 2>&1; doha_expect "clip stutter: exit" "$?" 1
	doha_expect "clip stutter: jitter and max gap FAIL" "$(grep -cE '^FAIL clip: (jitter|max gap)' "$tc/o")" 2
	selftest_pts "$tc/pts" 300 33.3
	PATH="$tc/bin:$PATH" bash "$0" clip "$tc/f.mp4" > "$tc/o" 2>&1; doha_expect "clip short: exit" "$?" 1
	doha_expect "clip short: duration FAIL" "$(grep -c '^FAIL clip: duration' "$tc/o")" 1
	PATH="$tc/bin:$PATH" bash "$0" clip "$tc/f.mp4" 5 > "$tc/o" 2>&1; doha_expect "clip short, min 5 s: exit" "$?" 0
	bash "$0" clip "$tc/none.mp4" > "$tc/o" 2>&1; doha_expect "clip missing file: exit" "$?" 1
	rm -rf "$tc"
	doha_summary "video-long-238.sh selftest"; exit $?
fi

# --------------------------------------------------------------------- run
RUN=${1:?runname (or selftest)}; D=${2:-180}
case $D in ''|*[!0-9]*) echo "bad record-seconds '$D'" >&2; exit 2 ;; esac
[ "$D" -ge 10 ] || D=10
doha_guard || exit 2   # before anything is created or any adb call
LOG=$(doha_logdir "$RUN" -f) || exit 2; LOG=$LOG/video-long; mkdir -p "$LOG"
# every adb call has a timeout (ATMO=<s> for a long one: install, pull); a hung
# adb then reads as an empty answer (a FAIL), never a hung run. V238_ADB_TMO: selftest.
# -k: on_exit ignores TERM and adb inherits that, so timeout's TERM alone would not kill it.
A() { timeout -k 2 "${ATMO:-${V238_ADB_TMO:-30}}" adb -s "$DOHA_S" "$@" </dev/null; }
say() { echo "$*" | tee -a "$LOG/verdict.txt"; }
# doha_pass/doha_fail count; the line is also kept in verdict.txt
ok() { doha_pass "$@" >> "$LOG/verdict.txt"; tail -n1 "$LOG/verdict.txt"; }
bad() { doha_fail "$@" >> "$LOG/verdict.txt"; tail -n1 "$LOG/verdict.txt"; }
# V238_FAST (selftest): no real sleeping, a counter stands in for the clock
FT=0; S0=$SECONDS
now() { if [ -n "${V238_FAST:-}" ]; then echo "$FT"; else echo $((SECONDS - S0)); fi; }
# run_check <checker args>: the python checker's output goes to verdict.txt; a
# non-zero exit status without a FAIL line of its own (a traceback) is a FAIL.
run_check() {
	local o=$LOG/check-$1.txt rc
	$PY "$@" > "$o" 2> "$o.err"; rc=$?
	tee -a "$LOG/verdict.txt" < "$o"
	if [ $rc != 0 ] && ! grep -q '^FAIL' "$o"; then bad "checker: video-long-238-check.py $1 exited $rc without a verdict ($(head -c 150 "$o.err" | tr '\n' ' '))"; fi
	return 0
}
nap() { if [ -n "${V238_FAST:-}" ]; then FT=$((FT + $1)); else sleep "$1"; fi; }

# the rear camera is off unless persist.vendor.doha.camera.rear=1
v=$(A shell getprop persist.vendor.doha.camera.rear | tr -d '\r')
if [ "$v" != 1 ]; then
	say "SKIP rear camera not loaded (persist.vendor.doha.camera.rear='${v:-unset}'): set it to 1 and run test-boot.sh restart <imagedir>"
	exit 0
fi

# the bring-up timer (androidboot.doha.timeout) reboots the phone at a fixed
# uptime: a run that cannot finish before that is refused (15 s warning, setup,
# D s recording, stop, pull: D + MARGIN). No timer on the command line = allowed.
MARGIN=90
# A failed, timed-out or empty read of the command line is not "no timer": refuse.
cmdl=$(A shell cat /proc/cmdline); crc=$?; cmdl=$(printf %s "$cmdl" | tr -d '\r'); upl=$(A shell cat /proc/uptime | tr -d '\r')
if [ "$crc" != 0 ] || [ -z "${cmdl//[[:space:]]/}" ]; then
	say "FAIL refused: could not read /proc/cmdline (adb rc $crc, '$cmdl'): cannot tell whether a bring-up timer applies" >&2; exit 2
fi
tmo=$(echo "$cmdl" | tr ' ' '\n' | sed -n 's/^androidboot\.doha\.timeout=//p' | head -1); up=${upl%%.*}; up=${up%% *}
if [ -z "$tmo" ]; then
	say "NOTE no bring-up timer (androidboot.doha.timeout) on the command line: no time limit applies to this run"
else
	case $tmo in *[!0-9]*) say "FAIL refused: odd androidboot.doha.timeout '$tmo'" >&2; exit 2 ;; esac
	case $up in ''|*[!0-9]*) say "FAIL refused: bring-up timer $tmo s set but the phone's uptime is unreadable ('$upl')" >&2; exit 2 ;; esac
	left=$((tmo - up))
	if [ "$left" -lt $((D + MARGIN)) ]; then
		say "FAIL refused: the bring-up timer reboots the phone in about $left s (timeout $tmo, uptime $up); need D $D + $MARGIN = $((D + MARGIN)) s" >&2; exit 2
	fi
	say "NOTE bring-up timer: about $left s left, run needs $((D + MARGIN)) s"
fi

REC_FILE=
REC_ON=0
# Aperture mode: a phone-side stop, in case the host dies before it stops the
# recording (SIGKILL, cable pulled). A detached phone shell loop that, D+45 s
# after the start and only while its flag file (per run) still exists, runs
# `am force-stop` on the Aperture package and nothing else; the exit trap deletes the flag, so
# it ends within a second of a normal end and never outlives D+45 s.
WDF=/data/local/tmp/v238-stop-$$.flag; WD_ON=0; WD_KEEP=0
wd_start() {
	local N=$((D + 45)) sc
	sc="i=0; while [ \$i -lt $N ] && [ -e $WDF ]; do sleep 1; i=\$((i+1)); done; [ -e $WDF ] && am force-stop $APERTURE; rm -f $WDF"
	# WD_ON first: a timeout can cut this call after the phone-side loop started, and
	# on_exit must then still try to remove the flag (else Aperture is killed at D+45)
	WD_ON=1
	A shell "touch $WDF; setsid nohup sh -c '$sc' >/dev/null 2>&1 &" >/dev/null 2>&1
	say "NOTE phone-side stop armed: Aperture is force-stopped after $N s if this script is gone by then"
}
wd_clear() { [ "$WD_ON" = 1 ] && [ "$WD_KEEP" = 0 ] && { A shell rm -f "$WDF" >/dev/null 2>&1; WD_ON=0; }; return 0; }   # 1 from the start tap until the recording is known to have ended
TMP_PHONE='/sdcard/u.xml /sdcard/sx.png /sdcard/s1.png /sdcard/s2.png'
phone_cleanup() { local f; for f in $TMP_PHONE ${REC_FILE:+"$REC_FILE"}; do A shell rm -f "$f" >/dev/null 2>&1; done; return 0; }
# On any exit with a recording started (INT/TERM/abort) stop it, but only
# from a fresh dump that still shows the REC mark: tap the shutter at its
# located bounds, never a blind tap.
rec_abort_stop() {
	[ "$REC_ON" = 1 ] || return 0
	REC_ON=0
	ui_dump abort
	local b
	if ui_has "$LOG/ui-abort.xml" "$REC_MARK" && b=$(ui_bounds "$LOG/ui-abort.xml" 'Shutter'); then
		set -- $b
		A shell input tap $((($1+$3)/2)) $((($2+$4)/2))
		say "NOTE abort: recording stopped with the shutter (tap from located bounds); the mp4 stays on the phone"
	else
		say "NOTE abort: no REC mark or shutter located, nothing tapped; the recording may still run on the phone: the phone-side stop force-stops Aperture at its deadline, or stop it by hand"; WD_KEEP=1
	fi
	return 0
}
OLDVOL=
restore_volume() { [ -n "$OLDVOL" ] && A shell cmd media_session volume --stream 3 --set "$OLDVOL" >/dev/null 2>&1; return 0; }
# --app: on any exit (failure, timeout, INT/TERM) stop the app so it can't keep the camera
app_stop() { [ "${APP_STARTED:-0}" = 1 ] && A shell am force-stop org.doha.videorecorder >/dev/null 2>&1; return 0; }
# a second signal during the cleanup must not cut it short: ignored from its start
on_exit() {
	trap '' INT TERM HUP
	ATMO=${V238_EXIT_TMO:-8}   # dead adb: each cleanup call gives up in seconds
	[ -n "${V238_ABORT_TWICE:-}" ] && kill -INT $$   # selftest: the second signal
	app_stop; rec_abort_stop; wd_clear; restore_volume; phone_cleanup
}
trap on_exit EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP

A root >/dev/null 2>&1; nap 2

# no label for a control that must be tapped: keep a picture, stop (no blind taps)
no_label() {
	A shell screencap -p /sdcard/sx.png; A pull /sdcard/sx.png "$LOG/screen-no-$1.png" >/dev/null
	say "FAIL ui: no $1 label matched. Look at $LOG/screen-no-$1.png and labels-$1.txt, fix the regex, run again."
	[ "$1" = rec-stop ] && say "NOTE the recording may still be running on the phone: stop it by hand"
	say "done: aborted"; exit 1
}

# 0. the scene
say "NOTE scene: point the REAR camera at something that moves for the next $((D+40)) s (the phone cannot film itself). Only frame timing and size are checked. Starting in 15 s."
[ -n "${V238_FAST:-}" ] || sleep 15

# 1. setup wizard: a wizard on top hides Aperture (p1222e run 1). The
# pm disable-user persists, so only on the mainline image (a throwaway test
# build); on LineageOS it is left alone.
A shell settings put secure user_setup_complete 1
A shell settings put global device_provisioned 1
# device_provisioned=1 is not enough on its own: with 0 Android keeps mobile
# data on for provisioning whatever the user setting says (CLAUDE.md, SIM
# rule), so switch it off right after, on every run.
A shell settings put global device_provisioning_mobile_data 0
A shell svc data disable
if [ "$(A shell getprop ro.product.device | tr -d '\r')" = amogus_doha_mainline ]; then
	A shell pm disable-user --user 0 org.lineageos.setupwizard >/dev/null 2>&1
else
	say "NOTE setup wizard step skipped: not the mainline image (pm disable-user would persist); finish the wizard by hand if it covers Aperture"
fi
[ "$(A shell settings get secure user_setup_complete | tr -d '\r')" = 1 ] && [ "$(A shell settings get global device_provisioned | tr -d '\r')" = 1 ] \
	&& ok "setup wizard finished (user_setup_complete=1, device_provisioned=1)" || { bad "could not set user_setup_complete/device_provisioned: finish the setup wizard by hand (needed after every wipe) and rerun"; exit 1; }

# --app: the whole recording with DohaVideoRecorder (see the header)
if [ $APP = 1 ]; then
	APPPKG=org.doha.videorecorder
	APP_STARTED=1
	if ! A shell pm path $APPPKG | grep -q '^package:'; then
		[ -f "$APK" ] || { bad "app: $APPPKG not installed and no APK at $APK (--apk or APK=)"; exit 1; }
		ATMO=180 A install -r "$APK" >/dev/null && ok "app: installed $APK" || { bad "app: adb install of $APK failed"; exit 1; }
	else ok "app: $APPPKG already installed"; fi
	A shell pm grant $APPPKG android.permission.CAMERA >/dev/null 2>&1
	A shell input keyevent KEYCODE_WAKEUP; A shell wm dismiss-keyguard
	A logcat -c
	A shell am start -n $APPPKG/.RecordActivity --ei seconds "$D" >/dev/null
	T0=$(now); n=0; STARTED=0; DONE=
	while :; do
		nap $STEP
		el=$(( $(now) - T0 ))
		A logcat -d -s DohaRec > "$LOG/dohaRec.txt"
		grep -q 'START ' "$LOG/dohaRec.txt" && STARTED=1
		if x=$(grep -m1 'FAIL: ' "$LOG/dohaRec.txt"); then bad "app: $(echo "$x" | head -c 200) at t+${el} s"; DONE=bad; break; fi
		x=$(grep -oE 'STOP \([^)]*\)' "$LOG/dohaRec.txt" | grep -v 'STOP (time up)' | head -1)
		if [ -n "$x" ]; then bad "app: unplanned $x at t+${el} s (the recording ended early, dohaRec.txt)"; DONE=bad; break; fi
		if grep -q 'DONE ' "$LOG/dohaRec.txt"; then
			grep -q 'DONE ok' "$LOG/dohaRec.txt" && DONE=ok || { bad "app: DONE failed (clip not finalized, dohaRec.txt)"; DONE=bad; }
			break
		fi
		if [ "$el" -gt $((D + 30)) ]; then bad "app: no DONE after $((D + 30)) s (dohaRec.txt)"; DONE=bad; break; fi
		pid=$(A shell pidof $APPPKG | tr -d '\r' | awk '{print $1}')
		if [ -z "$pid" ]; then bad "liveness: recorder app process gone at t+${el} s (no DONE yet): see dohaRec.txt"; DONE=bad; break; fi
		A shell dumpsys media.camera > "$LOG/dumpsys-live.txt"
		if [ $STARTED = 1 ] && ! grep -q "$APPPKG" "$LOG/dumpsys-live.txt"; then bad "liveness: no camera client at t+${el} s (dumpsys media.camera does not list $APPPKG)"; DONE=bad; break; fi
		n=$((n + 1))
	done
	[ "$DONE" = ok ] && ok "liveness: recorder app, $n checks, pid alive and camera client present until DONE ok"
	A logcat -d > "$LOG/logcat.txt"; A shell dmesg > "$LOG/dmesg.txt" 2>/dev/null
	if [ "$DONE" != ok ]; then
		# a failed run leaves an unfinalized mp4 (about 40 MB per 180 s): the exit trap removes it
		f=$(grep -oE '(START|FILE) [^ ]+' "$LOG/dohaRec.txt" | awk '{print $2}' | tail -1)
		case $f in /sdcard/Android/data/$APPPKG/files/rec-*.mp4) case $f in *[!A-Za-z0-9._/-]*) ;; *) REC_FILE=$f ;; esac ;; esac
	fi
	if [ "$DONE" = ok ]; then
		f=$(grep -oE 'FILE [^ ]+ bytes' "$LOG/dohaRec.txt" | tail -1 | awk '{print $2}')
		if [ -z "$f" ]; then bad "app: DONE ok but no FILE line"
		elif ATMO=180 A pull "$f" "$LOG/rec.mp4" >/dev/null && [ -s "$LOG/rec.mp4" ]; then
			REC_FILE=$f
			run_check mp4 "$LOG/rec.mp4"
			clip_summary "$LOG/rec.mp4" | tee -a "$LOG/verdict.txt"
		else bad "pull of $f failed: the file stays on the phone"; fi
	fi
	DOHA_FAIL=$(grep -c '^FAIL' "$LOG/verdict.txt")
	if [ "$DOHA_FAIL" = 0 ]; then say "PASS done: 0 FAIL"; exit 0; fi
	say "FAIL done: $DOHA_FAIL FAIL"; exit 1
fi

# 2. Aperture on the video tab
A shell pm grant $APERTURE android.permission.CAMERA >/dev/null 2>&1
A shell pm grant $APERTURE android.permission.RECORD_AUDIO >/dev/null 2>&1
A shell input keyevent KEYCODE_WAKEUP; A shell wm dismiss-keyguard
A logcat -c
A shell am force-stop $APERTURE
A shell am start -n $APERTURE/.CameraLauncher >/dev/null; nap 7
A shell dumpsys window | grep mCurrentFocus > "$LOG/focus.txt"
grep -q "$APERTURE" "$LOG/focus.txt" && ok "Aperture is the focused window" || { bad "Aperture is not in front: $(head -c 150 "$LOG/focus.txt")"; exit 1; }
tap_label 'Video|Video mode|Camcorder' video-tab || no_label video-tab
nap 3
A shell screencap -p /sdcard/s1.png; A pull /sdcard/s1.png "$LOG/screen-video.png" >/dev/null
A shell 'ls -t /sdcard/DCIM/Camera /sdcard/Movies 2>/dev/null' > "$LOG/files-before.txt"
PID0=$(A shell pidof $APERTURE | tr -d '\r' | awk '{print $1}')
[ -n "$PID0" ] && ok "Aperture pid $PID0" || { bad "Aperture has no pid"; exit 1; }

# 2a. media volume 0 in every Aperture run (its start/stop tone must not be
# loud: no-loud-sound rule; put back on exit). Not fatal unless --player.
OLDVOL=$(A shell cmd media_session volume --stream 3 --get 2>/dev/null | grep -oE 'volume is [0-9]+' | grep -oE '[0-9]+' | head -1)
A shell cmd media_session volume --stream 3 --set 0 >/dev/null 2>&1
if A shell cmd media_session volume --stream 3 --get 2>&1 | grep -qE 'volume is 0'; then ok "media volume 0 (was ${OLDVOL:-?}), restored on exit"
elif [ $PLAYER = 1 ]; then bad "media volume not 0, not playing anything"; exit 1
else say "NOTE media volume could not be set to 0: Aperture's start/stop tone plays at the current volume"; fi
# 2b. --player only: the tagged clip, before anything plays. Colours: the clip is tagged BT.709 limited;
# the untagged one shifted red to (255,58,0), #238 comment 11479.
if [ $PLAYER = 1 ]; then
	CLIPF=$LOG/tagged.mp4
	if [ -n "${CLIP:-}" ]; then cp "$CLIP" "$CLIPF"
	elif command -v ffmpeg >/dev/null; then
		ffmpeg -loglevel error -y -f lavfi -i "testsrc2=s=1920x1080:r=30:d=60,drawbox=x=0:y=0:w=480:h=270:c=0xFF0000:t=fill,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p" \
			-c:v libx264 -preset veryfast -an -colorspace bt709 -color_primaries bt709 -color_trc bt709 -color_range tv "$CLIPF" || { bad "clip: ffmpeg failed"; exit 1; }
	elif [ -f "$HOME/doha/mainline/logs/color-238/v1080-709.mp4" ]; then cp "$HOME/doha/mainline/logs/color-238/v1080-709.mp4" "$CLIPF"
	else bad "clip: no ffmpeg and no CLIP=; nothing to play"; exit 1; fi
	A push "$CLIPF" /sdcard/Movies/tagged238.mp4 >/dev/null && ok "clip: pushed $(du -h "$CLIPF" | cut -f1)" || { bad "clip: push failed"; exit 1; }
	TMP_PHONE="$TMP_PHONE /sdcard/Movies/tagged238.mp4 /sdcard/p.png"
fi

# 3. start the recording; the pause button proves it runs
wd_start
tap_label 'Shutter' rec-start || no_label rec-start
REC_ON=1
rec=0
for _ in 1 2 3 4 5; do nap 1; ui_dump rec-state; ui_has "$LOG/ui-rec-state.xml" "$REC_MARK" && { rec=1; break; }; done
[ $rec = 1 ] && ok "ui: recording started (pause button present)" || no_label rec-state
T0=$(now)

# 4. liveness every $STEP s until D seconds are over
DIED=0; n=0; PSTART=-1; PSHOTS=0; PNEXT=0
while :; do
	[ $(( $(now) - T0 )) -ge "$D" ] && break
	nap $STEP
	el=$(( $(now) - T0 ))
	pid=$(A shell pidof $APERTURE | tr -d '\r' | awk '{print $1}')
	if [ -z "$pid" ]; then bad "liveness: Aperture process gone at t+${el} s (pid $PID0 before): recording ended with it, see logcat.txt"; DIED=1; break; fi
	if [ "$pid" != "$PID0" ]; then bad "liveness: Aperture pid changed $PID0 -> $pid at t+${el} s (restarted)"; DIED=1; break; fi
	A shell dumpsys media.camera > "$LOG/dumpsys-live.txt"
	if ! grep -q "$APERTURE" "$LOG/dumpsys-live.txt"; then bad "liveness: no camera client at t+${el} s (dumpsys media.camera does not list Aperture; dumpsys-live.txt)"; DIED=1; break; fi
	n=$((n + 1))
	if [ $PLAYER = 1 ]; then
		# 25 s in: the clip in windowing mode $WIN; then a screencap every 10 s, six in all
		if [ $PSTART -lt 0 ] && [ "$el" -ge 25 ]; then
			PSTART=$el; PNEXT=$((el + 10))
			A shell am start -a android.intent.action.VIEW -d file:///sdcard/Movies/tagged238.mp4 -t video/mp4 --windowingMode "$WIN" >/dev/null 2>&1
			say "NOTE player started at t+${el} s, windowingMode $WIN"
		elif [ $PSTART -ge 0 ] && [ $PSHOTS -lt 6 ] && [ "$el" -ge $PNEXT ]; then
			PSHOTS=$((PSHOTS + 1)); PNEXT=$((PNEXT + 10))
			A shell screencap -p /sdcard/p.png; A pull /sdcard/p.png "$LOG/play-$PSHOTS.png" >/dev/null
			if [ $PSHOTS = 6 ]; then
				A shell dumpsys media.codec > "$LOG/media-codec.txt" 2>&1
				A shell input keyevent KEYCODE_BACK >/dev/null   # close the player
				say "NOTE player closed at t+${el} s"
			fi
		fi
	fi
	# selftest only: abort (TERM, or V238_ABORT_SIG) mid-recording after N checks
	[ -n "${V238_FAST:-}" ] && [ -n "${V238_ABORT_AT:-}" ] && [ "$n" -ge "$V238_ABORT_AT" ] && { [ -n "${V238_DEAD_FILE:-}" ] && touch "$V238_DEAD_FILE"; kill -"${V238_ABORT_SIG:-TERM}" $$; }
done
[ $DIED = 1 ] && REC_ON=0   # the process is gone, nothing left to stop
[ $PLAYER = 1 ] && [ $DIED = 1 ] && [ $PSTART -ge 0 ] && say "NOTE Aperture died after the player started at t+${PSTART} s (windowingMode $WIN): see logcat.txt"
[ $DIED = 0 ] && ok "liveness: $n checks over $(( $(now) - T0 )) s, Aperture pid $PID0 unchanged, camera client present"

# 5. stop (only while the pause button shows that a recording runs)
if [ $DIED = 0 ]; then
	A shell screencap -p /sdcard/s2.png; A pull /sdcard/s2.png "$LOG/screen-recording.png" >/dev/null
	ui_dump rec-stop
	ui_has "$LOG/ui-rec-stop.xml" "$REC_MARK" || no_label rec-stop
	tap_label 'Shutter' rec-stop || no_label rec-stop
	REC_ON=0; wd_clear
	nap 6
	ui_dump rec-after
	# rc 1 = label absent = stopped; rc 2 = no readable dump = unknown (INCONCLUSIVE, never "stopped")
	ui_has "$LOG/ui-rec-after.xml" "$REC_MARK"
	case $? in
	0) bad "ui: recording still running 6 s after the stop tap" ;;
	1) ok "ui: recording stopped" ;;
	*) INCONCL=1; say "NOTE INCONCLUSIVE ui: no readable UI dump 6 s after the stop tap, cannot tell whether the recording stopped (ui-rec-after.xml): check the phone" ;;
	esac
fi
A logcat -d > "$LOG/logcat.txt"; A shell dmesg > "$LOG/dmesg.txt" 2>/dev/null
if grep -qE 'am_crash.*aperture|FATAL EXCEPTION' "$LOG/logcat.txt"; then bad "logcat: crash ($(grep -m1 -E 'am_crash|FATAL EXCEPTION' "$LOG/logcat.txt" | head -c 200))"
else ok "no crash in logcat"; fi

# 6. the file: newest mp4 that was not there before
f=$(A shell 'ls -t /sdcard/DCIM/Camera/*.mp4 /sdcard/Movies/*.mp4 2>/dev/null | head -1' | tr -d '\r')
if [ -n "$f" ] && ! grep -q "$(basename "$f")" "$LOG/files-before.txt"; then
	# REC_FILE (removed from the phone by the exit trap) only after a good pull
	if ATMO=180 A pull "$f" "$LOG/rec.mp4" >/dev/null && [ -s "$LOG/rec.mp4" ]; then
		REC_FILE=$f
		run_check mp4 "$LOG/rec.mp4"
		clip_summary "$LOG/rec.mp4" | tee -a "$LOG/verdict.txt"
	else bad "pull of $f failed: the file stays on the phone"; fi
else bad "no new mp4 found (screen-recording.png, labels-rec-*.txt)"; fi
if [ $PLAYER = 1 ]; then
	if ls "$LOG"/play-*.png >/dev/null 2>&1; then run_check color "$LOG"/play-*.png
	else say "FAIL tagged clip: no playback screencaps (the player never started or Aperture died first)"; fi
	grep -qE 'c2.v4l2.avc.decoder' "$LOG/logcat.txt" "$LOG/media-codec.txt" 2>/dev/null && ok "player used c2.v4l2.avc.decoder" || say "NOTE no c2.v4l2.avc.decoder mention (software decode? see media-codec.txt)"
fi
# Count once: bad() already counted its lines; the checker's FAIL lines are
# only in verdict.txt, so the count is the FAIL lines of verdict.txt.
DOHA_FAIL=$(grep -c '^FAIL' "$LOG/verdict.txt")
if [ "$DOHA_FAIL" = 0 ] && [ "${INCONCL:-0}" = 1 ]; then say "INCONCLUSIVE done: 0 FAIL, but the stop could not be confirmed (UI dump unreadable: cannot tell whether the recording stopped)"; exit 3; fi
if [ "$DOHA_FAIL" = 0 ]; then say "PASS done: 0 FAIL"; exit 0; fi
say "FAIL done: $DOHA_FAIL FAIL"; exit 1
