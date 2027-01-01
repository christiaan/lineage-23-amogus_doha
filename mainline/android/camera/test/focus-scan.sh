#!/bin/bash
# The autofocus of the rear camera (#347) on the PC: builds focus-scan.cpp with
# libcamera from the camera tree that `build.sh sync` made, and runs its
# scenarios. Fails if one doesn't end in focus, or not in time.
#
# Usage: focus-scan.sh [camera source] [-- [-v] [part of a scenario's name]]
#   -v prints the changes of the state; FOCUS_LOG=1 the search itself.
# TREE=<Android tree>
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
TREE=${TREE:-$HOME/android/doha-24.0-mainline}
SRC=$TREE/device/motorola/amogus_doha_mainline-camera
if [ $# -gt 0 ] && [ "$1" != -- ]; then SRC=$1; shift; fi
[ "${1:-}" != -- ] || shift
SRC=$(realpath "$SRC")
# Made by colour-start.sh
IMAGE=doha-libcamera-test:1
docker image inspect $IMAGE >/dev/null 2>&1 || { echo "run colour-start.sh first, it makes $IMAGE"; exit 1; }

OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
cp -r "$SRC" "$OUT/src"
cp "$HERE/focus-scan.cpp" "$OUT/src/src/"
cat >> "$OUT/src/src/meson.build" <<'MESON'
executable('focus-scan', 'focus-scan.cpp',
           dependencies : [libcamera_private, dependency('dl')])
MESON

run() { docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$OUT":/w "$@"; }

run $IMAGE bash -euc '
meson setup /w/b /w/src --buildtype=release --wrap-mode=nodownload \
	-Dpipelines=simple -Dipas=softisp -Dsoftisp-gpu=disabled -Dandroid=disabled \
	-Dcam=disabled -Dqcam=disabled -Dapps-output-dng=disabled -Dgstreamer=disabled \
	-Dv4l2=disabled -Dpycamera=disabled -Ddocumentation=disabled -Dtest=false \
	-Dlc-compliance=disabled -Dtracing=disabled -Dudev=disabled -Dlibdw=disabled
ninja -C /w/b src/focus-scan src/ipa/softisp/ipa_softisp.so' > "$OUT/log" 2>&1 ||
	{ grep -n 'error\|ERROR' "$OUT/log" | head -20; tail -3 "$OUT/log"; exit 1; }

LOG='*:ERROR,DmaBufAllocator:FATAL'
[ -z "${FOCUS_LOG:-}" ] || LOG="$LOG,IPASoftIspAfSearch:DEBUG"
# In 4 parts each, side by side: they are simulations, so the load of the PC
# doesn't change the results
scan() {
	run -e PART=$2/4 -e LIBCAMERA_LOG_LEVELS="$LOG" $IMAGE /w/b/src/focus-scan \
		/w/b/src/ipa/softisp/ipa_softisp.so "/w/src/src/ipa/softisp/data/$1.yaml" "${@:3}"
}
pids=()
for t in s5kgm1 s5kgm1-nocolour; do
	for p in 0 1 2 3; do
		scan $t $p "$@" > "$OUT/$t.$p" 2>&1 & pids+=($!)
	done
done
rc=0
for p in "${pids[@]}"; do wait "$p" || rc=1; done
for t in s5kgm1 s5kgm1-nocolour; do echo "== $t"; cat "$OUT/$t".[0-3]; done
[ $rc = 0 ] || exit 1
echo OK
