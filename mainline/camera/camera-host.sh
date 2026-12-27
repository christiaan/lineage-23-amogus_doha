#!/bin/bash
# Host side of the front camera bring-up (#239): copies the modules, tools
# and camera-phone.sh to a phone that runs a matching test build, or runs
# one of its steps there.
#
# Usage: camera-host.sh push
#        camera-host.sh load|cci|camss|setup|capture [N]|tpg CSID [VFE]|state|ctrl [C=V]
#        camera-host.sh pull OUTDIR [raw10.py options]   frames.raw plus histogram and PNGs
#
# The modules must come from the same kernel build as the image: KOUT is
# that build's output folder. SERIAL picks the phone (default: the only
# one attached). TOOLS has the static arm64 media-ctl and v4l2-ctl.
# push refuses modules for another kernel than the running one; FORCE=1
# pushes them anyway. CAM=rear runs the steps for the rear main camera
# (#347), SIZE=WxH another of its modes (1920x1080); pull then needs
# raw10.py's --width/--height/--stride options.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
KOUT=${KOUT:-$HOME/android/doha-mainline-kernel-out-p1215}
TOOLS=${TOOLS:-$HOME/doha/mainline/camera-tools/bin}
DIR=/data/local/tmp/camera
ADB=(adb ${SERIAL:+-s "$SERIAL"})

case ${1:-} in
push)
	"${ADB[@]}" root >/dev/null; "${ADB[@]}" wait-for-device
	# Every build has the same release string, so the kernel's own check
	# accepts any module. The build ID differs: build.sh stores the one
	# of the kernel that the modules were built against.
	want=$(cat "$KOUT/doha-camera-modules/kernel-build-id") || want=unknown
	# The ID follows an ELF note header: sizes 4 and 20, type 3, "GNU"
	have=$("${ADB[@]}" exec-out cat /sys/kernel/notes | od -An -v -tx1 | tr -d ' \n' |
		sed -n 's/.*040000001400000003000000474e5500\([0-9a-f]\{40\}\).*/\1/p')
	if [ "$want" != "$have" ]; then
		echo "the phone's kernel has build ID ${have:-unknown}, the modules are for $want"
		[ "${FORCE:-0}" = 1 ] || { echo "REFUSED: rebuild them, or set FORCE=1"; exit 1; }
	fi
	"${ADB[@]}" shell mkdir -p "$DIR"
	"${ADB[@]}" push "$KOUT"/doha-camera-modules/*.ko "$TOOLS/media-ctl" \
		"$TOOLS/v4l2-ctl" "$HERE/camera-phone.sh" "$DIR/"
	"${ADB[@]}" shell chmod 755 "$DIR/media-ctl" "$DIR/v4l2-ctl" "$DIR/camera-phone.sh"
	;;
pull)
	out=${2:?usage: $0 pull OUTDIR}
	mkdir -p "$out"
	"${ADB[@]}" pull "$DIR/frames.raw" "$out/frames.raw"
	shift 2
	python3 "$HERE/raw10.py" "$out/frames.raw" "$out/frame" "$@"
	;;
load|cci|camss|setup|capture|tpg|state|ctrl)
	"${ADB[@]}" shell "CAM=${CAM:-front} SIZE=${SIZE:-} $DIR/camera-phone.sh" "$@" ;;
*)
	sed -n '2,17s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
