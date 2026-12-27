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
# Without arguments it also checks that the exposure settles then.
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
echo "OK"
