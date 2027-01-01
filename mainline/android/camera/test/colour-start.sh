#!/bin/bash
# How long the colours take to settle when the rear camera starts (#347), on
# the PC: builds colour-start.cpp with libcamera from the camera tree that
# `build.sh sync` made, and compares the tuning with the colour matrix, the same
# without its fast white balance start, and the one without the matrix.
#
# Usage: colour-start.sh [camera source] [-- colour-start arguments]
#   -v prints the frames; -i a recording of the rear camera instead of the
#   chart (its directory is mounted); -L, -R, -B change the light; -p and -d
#   make the ISP slower than the sensor, as on the phone.
# Without arguments it also checks that the exposure settles then, and what the
# exposure, the brightness and the colours do in the dark, and that dark grey
# has no colour in a photo and in the preview.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
TREE=${TREE:-$HOME/android/doha-24.0-mainline}
SRC=$TREE/device/motorola/amogus_doha_mainline-camera
if [ $# -gt 0 ] && [ "$1" != -- ]; then SRC=$1; shift; fi
[ "${1:-}" != -- ] || shift
SRC=$(realpath "$SRC")
IMAGE=doha-libcamera-test:1

docker image inspect $IMAGE >/dev/null 2>&1 || docker build -q -t $IMAGE - <<'DOCKER' >/dev/null
FROM debian:13
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
 meson ninja-build pkg-config g++ python3-yaml python3-jinja2 python3-ply \
 libyaml-dev libevent-dev openssl libssl-dev >/dev/null && rm -rf /var/lib/apt/lists/*
DOCKER

OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
cp -r "$SRC" "$OUT/src"
cp "$HERE/colour-start.cpp" "$OUT/src/src/"
cat >> "$OUT/src/src/meson.build" <<'MESON'
executable('colour-start', 'colour-start.cpp',
           dependencies : [libcamera_private, dependency('dl')])
MESON

DATA=$OUT/src/src/ipa/softisp/data
grep -q startupFrames "$DATA/s5kgm1.yaml" || { echo "no patch 0044 in $SRC"; exit 1; }
sed '/startupFrames/d; /colourGains:/,/gains: /d' "$DATA/s5kgm1.yaml" > "$OUT/slow.yaml"
cp "$DATA/s5kgm1.yaml" "$OUT/fast.yaml"
cp "$DATA/s5kgm1-nocolour.yaml" "$OUT/nomatrix.yaml"

run() { docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$OUT":/w "${MOUNT[@]}" $IMAGE "$@"; }
MOUNT=()
for a in "$@"; do
	case $a in /*) MOUNT=(-v "$(dirname "$a")":"$(dirname "$a")":ro) ;; esac
done

run bash -euc '
meson setup /w/b /w/src --buildtype=release --wrap-mode=nodownload \
	-Dpipelines=simple -Dipas=softisp -Dsoftisp-gpu=disabled -Dandroid=disabled \
	-Dcam=disabled -Dqcam=disabled -Dapps-output-dng=disabled -Dgstreamer=disabled \
	-Dv4l2=disabled -Dpycamera=disabled -Ddocumentation=disabled -Dtest=false \
	-Dlc-compliance=disabled -Dtracing=disabled -Dudev=disabled -Dlibdw=disabled
ninja -C /w/b src/colour-start src/ipa/softisp/ipa_softisp.so' > "$OUT/log" 2>&1 ||
	{ grep -n 'error\|ERROR' "$OUT/log" | head -20; tail -3 "$OUT/log"; exit 1; }

declare -A settled worst
for t in nomatrix slow fast; do
	r=$(run env LIBCAMERA_LOG_LEVELS='*:ERROR,DmaBufAllocator:FATAL' /w/b/src/colour-start \
		-I /w/b/src/ipa/softisp/ipa_softisp.so -T /w/$t.yaml "$@")
	printf '== %s\n%s\n' "$t" "$r"
	read -r _ worst[$t] _ settled[$t] _ <<< "$(tail -1 <<< "$r")"
done

# Without arguments: the chart must show the problem and the fix
[ $# -eq 0 ] || exit 0
[ "${settled[slow]}" -ge 25 ] || { echo "FAIL: no slow start without the fix"; exit 1; }
[ "${settled[fast]}" -le 12 ] || { echo "FAIL: the colours still settle slowly"; exit 1; }
awk "BEGIN { exit !(${worst[fast]} < ${worst[nomatrix]}) }" ||
	{ echo "FAIL: a stronger cast than without the matrix"; exit 1; }

# The exposure with an ISP slower than the sensor (patch 0045), in better light
bright() { run env LIBCAMERA_LOG_LEVELS='*:ERROR,DmaBufAllocator:FATAL' /w/b/src/colour-start \
	-I /w/b/src/ipa/softisp/ipa_softisp.so -T /w/fast.yaml -L 10 -p 2.2 -d 8 "$@"; }
old=$(bright -q) new=$(bright)
printf '== slow ISP, exposure by request number\n%s\n== by sensor frame\n%s\n' "$old" "$new"
[ "${old##* }" -ge 40 ] || { echo "FAIL: the old way doesn't show the problem"; exit 1; }
[ "${new##* }" -le 20 ] || { echo "FAIL: the exposure keeps jumping"; exit 1; }

# In the dark (patches 0076 and 0077): "lines gain red green blue" of the last
# picture. 3189 lines is the longest exposure at 30 frames per second.
last() { run env LIBCAMERA_LOG_LEVELS='*:ERROR,DmaBufAllocator:FATAL' /w/b/src/colour-start \
	-I /w/b/src/ipa/softisp/ipa_softisp.so -T /w/fast.yaml "$@" |
	sed -n 's/^last: \([0-9]*\) lines, gain \([0-9]*\)[.0-9]*, mean/\1 \2/p'; }
last -L 10 -f 125000 > "$OUT/day" & last -L 0.05 -f 33333 > "$OUT/video" &
last -L 0.05 -f 125000 > "$OUT/photo" & last -L 0.007 -f 125000 > "$OUT/night" &
wait
day=$(< "$OUT/day") video=$(< "$OUT/video") photo=$(< "$OUT/photo") night=$(< "$OUT/night")
printf '== lines, gain, red, green, blue\nin light  %s\ndark, 30 fps  %s\ndark, 8 fps  %s\ndarker, 8 fps  %s\n' \
	"$day" "$video" "$photo" "$night"
read -r lines gain _ <<< "$day"
[ "$lines" -le 3189 ] && [ "$gain" -le 4 ] || { echo "FAIL: slow frames in good light"; exit 1; }
read -r lines _ _ green _ <<< "$video"
[ "$lines" -le 3189 ] || { echo "FAIL: longer than a frame of 30 fps"; exit 1; }
[ "$green" -ge 70 ] || { echo "FAIL: no digital gain"; exit 1; }
read -r lines _ _ green _ <<< "$photo"
[ "$lines" -ge 11000 ] && [ "$green" -ge 100 ] || { echo "FAIL: a dark photo stays dark"; exit 1; }
read -r _ _ red green blue <<< "$night"
[ $((green - red)) -le 10 ] && [ $((green - blue)) -le 10 ] || { echo "FAIL: green in the dark"; exit 1; }

# Grey steps down to black in the dark, as the HAL gets them: in a photo (-y) and
# in the preview (-H), in warm and in cool light (patch 0081). Without the
# correction it must show the problem.
sed '/blackNoise/d' "$OUT/fast.yaml" > "$OUT/noisy.yaml"
shadows() { run env LIBCAMERA_LOG_LEVELS='*:ERROR,DmaBufAllocator:FATAL' /w/b/src/colour-start \
	-I /w/b/src/ipa/softisp/ipa_softisp.so -T "/w/$1.yaml" -g -L 0.002 -f 125000 "${@:2}" |
	sed -n 's/^shadows: //p'; }
cool=(-R 0.7 -B 1.7)
shadows noisy -y > "$OUT/s1" & shadows noisy -H > "$OUT/s2" &
shadows fast -y > "$OUT/s3" & shadows fast -H > "$OUT/s4" &
shadows fast -y "${cool[@]}" > "$OUT/s5" & shadows fast -H "${cool[@]}" > "$OUT/s6" &
wait
read -r -d '' photo preview newPhoto newPreview coolPhoto coolPreview <<< "$(cat "$OUT"/s[1-6])" || true
printf '== cast of dark grey, photo and preview\nbefore  %s %s\nnow  %s %s\nnow, cool light  %s %s\n' \
	"$photo" "$preview" "$newPhoto" "$newPreview" "$coolPhoto" "$coolPreview"
awk "BEGIN { exit !($photo > 4 && $preview > 8) }" || { echo "FAIL: no blue shadows without the fix"; exit 1; }
for cast in "$newPhoto" "$newPreview" "$coolPhoto" "$coolPreview"; do
	awk "BEGIN { exit !($cast < 3) }" || { echo "FAIL: dark grey has a colour"; exit 1; }
done

# The lens covered for 100 frames, and light again (patch 0076)
uncovered=$(run env LIBCAMERA_LOG_LEVELS='*:ERROR,DmaBufAllocator:FATAL' /w/b/src/colour-start \
	-I /w/b/src/ipa/softisp/ipa_softisp.so -T /w/fast.yaml -L 10 -f 125000 -n 400 -D 100 |
	sed -n 's/^uncovered: //p')
printf '== lens uncovered\n%s\n' "$uncovered"
awk '{ exit !($3 > 0 && $3 <= 5) }' <<< "$uncovered" || { echo "FAIL: white for too long"; exit 1; }

# One bright picture, as from a flickering lamp, must not darken the next ones.
# 4 frames is one sample of the statistics.
flash=$(run env LIBCAMERA_LOG_LEVELS='*:ERROR,DmaBufAllocator:FATAL' /w/b/src/colour-start \
	-I /w/b/src/ipa/softisp/ipa_softisp.so -T /w/fast.yaml -L 2 -n 160 -F 4 |
	sed -n 's/^flash: //p')
printf '== a flash\n%s\n' "$flash"
awk '{ exit !($3 >= 60) }' <<< "$flash" || { echo "FAIL: a flash darkens the picture"; exit 1; }
echo "OK"
