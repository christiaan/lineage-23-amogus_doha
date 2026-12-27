#!/bin/bash
# Host selftest of tap_label in lib/camera-ui.sh (doha_android#347/#238,
# backlog 718): the tap lands on the node centre, a missing label taps nothing
# (no blind taps), the first of several matches wins. A is a fake adb wrapper:
# it serves a fixture as the uiautomator dump and records every `input tap`
# instead of sending it. Also checks the empty and garbled dump cases (rc 2 =
# unknown) and lib/camera-thresholds.sh is KEY=VALUE only, with integer values.
# Run: bash mainline/android/tests/camera-ui-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
lib=$here/../lib fx=$here/fixtures/camera-ui
. "$lib/camera-dump.sh"; . "$lib/camera-ui.sh"
LOG=$(mktemp -d) || exit 1; trap 'rm -rf "${LOG:?}"' EXIT
XML=$fx/ui-two-nodes.xml TAPS=$LOG/taps
A() {
	case "$*" in
	'shell uiautomator dump'*) ;;
	'shell cat /sdcard/u.xml') cat "$XML" ;;
	'shell input tap '*) echo "${@:4}" >> "$TAPS" ;;
	*) echo "unexpected A $*" >> "$LOG/bad" ;;
	esac
}
n=0 bad=0
ck() { n=$((n+1)); if [ "$2" = "$3" ]; then echo "ok $n $1"; else echo "FAIL $n $1: got '$2' want '$3'"; bad=$((bad+1)); fi; }
taps() { cat "$TAPS" 2>/dev/null | tr '\n' ';'; }

tap_label 'VIDEO' a; rc=$?
ck "centre of [100,200][300,400] rc" $rc 0; ck "centre tap" "$(taps)" '200 300;'
rm -f "$TAPS"; tap_label 'video' b; rc=$?
ck "first of two matches (text VIDEO, desc Video) rc" $rc 0; ck "first match wins" "$(taps)" '200 300;'
rm -f "$TAPS"; tap_label 'Switch camera' c
ck "odd-size bounds [11,21][51,61] rounds down" "$(taps)" '31 41;'
rm -f "$TAPS"; tap_label 'AUTO FPS|[0-9]+ FPS' d
ck "alternation regex" "$(taps)" '50 1050;'
rm -f "$TAPS"; tap_label 'NOSUCH' e; rc=$?
ck "missing label returns 1" $rc 1; ck "missing label taps nothing" "$(taps)" ''
rm -f "$TAPS"; tap_label 'VID' f; rc=$?
ck "partial label does not match (anchored) rc" $rc 1; ck "partial label taps nothing" "$(taps)" ''
rm -f "$TAPS"; XML=/nonexistent tap_label 'VIDEO' g 2>/dev/null; rc=$?
ck "empty dump returns 2 (unknown, not absent)" $rc 2; ck "empty dump taps nothing" "$(taps)" ''
ck "dump xml logged" "$([ -s "$LOG/ui-a.xml" ] && echo y)" y
ck "labels logged" "$(grep -c . "$LOG/labels-a.txt" | tr -d ' ')" 4
ck "only fake A used" "$([ -e "$LOG/bad" ] && echo bad)" ''
# empty / garbled input is UNKNOWN (rc 2), never "label absent" (rc 1) (#347, backlog 835a)
G=$LOG/garbled; mkdir -p "$G"; : > "$G/empty.xml"
printf 'not xml at all\n' > "$G/junk.xml"
printf '<hierarchy><node text="Shutter" bounds="[100,200]"/></hierarchy>' > "$G/short.xml"
printf '<hierarchy><node text="Shutter" bounds="[100,200][300]"/></hierarchy>' > "$G/three.xml"
printf '<hierarchy><node text="Shutter" bounds="[a,b][c,d]"/></hierarchy>' > "$G/alpha.xml"
printf '<hierarchy><node text="Shutter" bounds="[1,2][3,4][5,6]"/></hierarchy>' > "$G/six.xml"
printf '<hierarchy><node text="Shutter"/></hierarchy>' > "$G/nobounds.xml"
printf '<hierarchy><node text="Shutter" bounds="[100,200][300,4' > "$G/cut.xml"
for f in empty junk short three alpha six nobounds cut; do
	ui_bounds "$G/$f.xml" Shutter > "$G/out"; ck "ui_bounds $f: rc 2, prints nothing" "$?:$(cat "$G/out")" "2:"
	ui_has "$G/$f.xml" Shutter; ck "ui_has $f: rc 2" $? 2
done
ui_bounds /nonexistent Shutter 2>/dev/null; ck "ui_bounds missing file rc 2" $? 2
ui_has /nonexistent Shutter 2>/dev/null; ck "ui_has missing file rc 2" $? 2
ui_has "$fx/ui-two-nodes.xml" NOSUCH; ck "ui_has absent label on a good dump rc 1" $? 1
ui_has "$fx/ui-two-nodes.xml" VIDEO; ck "ui_has present label rc 0" $? 0
ck "ui_bounds good dump: exactly 4 integers" "$(ui_bounds "$fx/ui-two-nodes.xml" VIDEO | wc -w | tr -d ' ')" 4
# tap_label on a garbled dump: rc 2, nothing tapped, no arithmetic error
for f in empty short three alpha nobounds; do
	rm -f "$TAPS"; XML=$G/$f.xml tap_label Shutter "g$f" 2> "$G/err"; rc=$?
	ck "tap_label $f: rc 2" $rc 2; ck "tap_label $f: no tap" "$(taps)" ''; ck "tap_label $f: no shell error" "$(grep -c 'syntax\|arithmetic' "$G/err")" 0
done
# camera-dump.sh parsers
printf '' > "$G/none"; printf 'x\n' > "$G/x"
ck "dump_fps_ranges empty: unknown rc 2" "$(dump_fps_ranges "$G/empty.xml"):$(dump_fps_ranges "$G/empty.xml" >/dev/null; echo $?)" "unknown:2"
ck "dump_fps_ranges missing file: unknown rc 2" "$(dump_fps_ranges /nonexistent 2>/dev/null):$(dump_fps_ranges /nonexistent >/dev/null 2>&1; echo $?)" "unknown:2"
ck "dump_target_fps empty: unknown rc 2" "$(dump_target_fps "$G/empty.xml"):$(dump_target_fps "$G/empty.xml" >/dev/null; echo $?)" "unknown:2"
ck "dump_target_fps junk: unknown rc 3" "$(dump_target_fps "$G/junk.xml"):$(dump_target_fps "$G/junk.xml" >/dev/null; echo $?)" "unknown:3"
printf '== Camera HAL device libcamera/0 static information:\n  android.control.aeAvailableTargetFpsRanges (10014): int32[6]\n    [15 30 30 ' > "$G/cutfps.txt"
ck "dump_fps_ranges cut-off list: device unknown" "$(dump_fps_ranges "$G/cutfps.txt")" "libcamera/0: unknown"
printf '== Camera HAL device libcamera/0 static information:\n  android.control.aeAvailableTargetFpsRanges (10014): int32[3]\n    [15 30 30 ]\n' > "$G/oddfps.txt"
ck "dump_fps_ranges odd value count: device unknown" "$(dump_fps_ranges "$G/oddfps.txt")" "libcamera/0: unknown"
printf 'android.control.aeTargetFpsRange (1): int32[2]\n  [15 3' > "$G/cuttarget.txt"
ck "dump_target_fps cut-off value: unknown" "$(dump_target_fps "$G/cuttarget.txt")" unknown
# thresholds: every key but the text ones is an integer
nonint=$(grep -E '^[A-Z][A-Z0-9_]*=' "$lib/camera-thresholds.sh" | sed 's/[[:space:]]*#.*//' | grep -vE '^VIDEO_SIZE=[0-9]+x[0-9]+$' | grep -vE '^[A-Z][A-Z0-9_]*=[0-9]+$')
ck "camera-thresholds.sh values are integers (VIDEO_SIZE is WxH)" "$nonint" ''
# the checker itself: a decimal must be flagged
ck "integer check catches 120.5" "$(echo VIDEO_GAP_MAX_MS=120.5 | grep -vE '^[A-Z][A-Z0-9_]*=[0-9]+$' | wc -l | tr -d ' ')" 1
ck "integer check catches an empty value" "$(echo VIDEO_GAP_MAX_MS= | grep -vE '^[A-Z][A-Z0-9_]*=[0-9]+$' | wc -l | tr -d ' ')" 1
bl=$(grep -vE '^[[:space:]]*(#.*)?$|^[A-Z][A-Z0-9_]*=[^[:space:]$`;&|()<>]*[[:space:]]*(#.*)?$' "$lib/camera-thresholds.sh")
ck "camera-thresholds.sh is KEY=VALUE lines only" "$bl" ''
echo "$((n-bad)) of $n passed"; [ $bad = 0 ]
