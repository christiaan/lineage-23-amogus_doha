#!/bin/bash
# Test for #238 blocker (a): can Venus' CAPTURE (and OUTPUT) queue import
# dma-bufs from /dev/dma_heap/system? Decodes short H.264 clips with
# vdec-dmabuf and compares the sha256 of the visible NV12 output with a
# software decode (ffmpeg) of the same clip.
#
#   run.sh gen [DIR]            host: make clips + reference sha256 (docker
#                               debian:12 with ffmpeg; clips stay out of git)
#   run.sh phone SERIAL [DIR]   adb: push, run both sizes, compare (SERIAL must be
#                               the test unit, DOHA_TEST_SERIAL in lib/doha-test.sh;
#                               anything else is refused)
#   run.sh gen-hevc [DIR]       host: Annex-B HEVC clips + reference sha256 from
#                               the Codec2 test clips in $FIXTURES (backlog 1031)
#   run.sh phone-hevc SERIAL [DIR]  adb: HEVC with the parameter sets in the first
#                               frame's buffer and in a buffer of their own (-s),
#                               as Codec2 sends them; H.264 -s as the control
#   run.sh selftest             host only, fake adb: checks the refusal
#
# DIR defaults to ~/doha/mainline/codec2-238 (also holds vdec-dmabuf from
# build.sh). Clips: video only (no audio track), 30 frames, x264 main
# profile, no B-frames, 640x480 and 1280x720 (testsrc2).
# On the phone adb needs root (adb root works on the test builds), and
# /dev/video1 is root 0660 media (ueventd rule) so root is fine.
set -euo pipefail
dir_default=$HOME/doha/mainline/codec2-238
sizes="640x480 1280x720"
hevc_sizes="640x480 1280x720 1920x1080"
FIXTURES=${FIXTURES:-$HOME/doha/mainline/video-fixtures}
# Serial guard (only the test unit, $DOHA_TEST_SERIAL, is driven): lib/doha-test.sh.
. "$(dirname "$0")/../lib/doha-test.sh"

case "${1:-}" in
selftest) doha_refusal_case vdec-dmabuf/run.sh "$0" phone TESTOTHER1 || true; doha_refusal_case vdec-dmabuf/run.sh "$0" phone "$DOHA_TEST_SERIAL" || true
	doha_refusal_case vdec-dmabuf/run.sh "$0" phone-hevc TESTOTHER1 || true; doha_summary "run.sh selftest"; exit $? ;;
gen-hevc)
	# The same bitstreams Codec2 got on p1230 (hevc-720.mp4, hevc-1080.mp4:
	# x265 Main, hvcC with VPS/SPS/PPS and a 2.3 KB x265 SEI, IDR_N_LP
	# first), unpacked to Annex B; clip.hevc is the 640x480 clip that
	# decoded bit-exact in v4l2-ctl on p1228.
	dir=${2:-$dir_default}; mkdir -p "$dir/clips"
	for f in hevc-720.mp4 hevc-1080.mp4 clip.hevc; do
		[ -f "$FIXTURES/$f" ] || { echo "missing $FIXTURES/$f (FIXTURES=)"; exit 1; }
	done
	docker run --rm -v "$FIXTURES:/in:ro" -v "$dir/clips:/out" debian:12 sh -c '
		set -e
		apt-get update -qq && apt-get install -y -qq ffmpeg >/dev/null
		cd /out
		cp /in/clip.hevc hevc-640x480.hevc
		ffmpeg -v error -y -i /in/hevc-720.mp4 -an -c:v copy -bsf:v hevc_mp4toannexb -f hevc hevc-1280x720.hevc
		ffmpeg -v error -y -i /in/hevc-1080.mp4 -an -c:v copy -bsf:v hevc_mp4toannexb -f hevc hevc-1920x1080.hevc
		for s in '"$hevc_sizes"'; do
			ffmpeg -v error -i hevc-$s.hevc -pix_fmt nv12 -f rawvideo - | sha256sum | cut -d" " -f1 > ref-hevc-$s.sha256
		done'
	ls -l "$dir"/clips/hevc-*; cat "$dir"/clips/ref-hevc-*.sha256
	;;
phone-hevc)
	ser=${2:?serial}; dir=${3:-$dir_default}
	doha_guard "$ser" || exit 2   # before any adb call
	[ -x "$dir/vdec-dmabuf" ] || { echo "missing $dir/vdec-dmabuf: run build.sh first"; exit 1; }
	for s in $hevc_sizes; do
		for f in "hevc-$s.hevc" "ref-hevc-$s.sha256"; do
			[ -f "$dir/clips/$f" ] || { echo "missing $dir/clips/$f: run gen-hevc first"; exit 1; }
		done
	done
	# The H.264 control clip comes from plain gen.
	for f in clip-1280x720.h264 ref-1280x720.sha256; do
		[ -f "$dir/clips/$f" ] || { echo "missing $dir/clips/$f (H.264 control): run gen first"; exit 1; }
	done
	adb -s "$ser" push "$dir/vdec-dmabuf" "$dir"/clips/hevc-*.hevc "$dir/clips/clip-1280x720.h264" /data/local/tmp/ >/dev/null
	adb -s "$ser" shell chmod +x /data/local/tmp/vdec-dmabuf
	declare -A res
	# Merged runs first: if a separate-buffer run wedges the firmware, the
	# merged results are already in.
	for mode in "" "-s"; do
		for s in $hevc_sizes; do
			w=${s%x*}; h=${s#*x}
			out=$(adb -s "$ser" shell "cd /data/local/tmp && timeout 30 ./vdec-dmabuf -c hevc $mode hevc-$s.hevc $w $h" 2>&1) || true
			echo "== hevc $s mode='${mode:-parameter sets with the first slice}'"; echo "$out" | tail -6
			got=$(echo "$out" | sed -n 's/^RESULT .*sha256=//p'); want=$(cat "$dir/clips/ref-hevc-$s.sha256")
			if [ "$got" = "$want" ]; then r=PASS; elif echo "$out" | grep -q 'timeout: 0 frames'; then r=STALL; else r=FAIL; fi
			res["$s$mode"]=$r; echo "$r hevc $s $mode"
		done
		[ -n "$mode" ] || {
			out=$(adb -s "$ser" shell "cd /data/local/tmp && timeout 30 ./vdec-dmabuf -c h264 -s clip-1280x720.h264 1280 720" 2>&1) || true
			echo "== h264 1280x720 mode='-s' (control: Codec2 H.264 works with a separate CSD)"; echo "$out" | tail -4
			got=$(echo "$out" | sed -n 's/^RESULT .*sha256=//p'); want=$(cat "$dir/clips/ref-1280x720.sha256")
			[ "$got" = "$want" ] && echo "PASS h264 1280x720 -s" || echo "FAIL h264 1280x720 -s"
		}
	done
	adb -s "$ser" shell dmesg 2>/dev/null | grep -i -E "venus|smmu|iommu|fault" | tail -10 || true
	# What the matrix says about backlog 1031 (VIDEO.md "HEVC through Codec2")
	merged=${res[1280x720]:-} sep=${res[1280x720-s]:-}
	if [ "$merged" = PASS ] && [ "$sep" = STALL ]; then
		echo "VERDICT: separate parameter-set buffer stalls Venus; v4l2_codec2 patch 0005 is the fix"
	elif [ "$merged" != PASS ]; then
		echo "VERDICT: 1280x720 HEVC fails even with the parameter sets in the frame: not the CSD buffer (resolution/firmware; see VIDEO.md)"
	elif [ "$sep" = PASS ]; then
		echo "VERDICT: both modes decode here; the Codec2 stall is elsewhere (see VIDEO.md)"
	else
		echo "VERDICT: a separate parameter-set buffer decodes, but wrongly ($sep, not a stall): 0005 (merged layout) still avoids it; look at the -s output above"
	fi
	[ "${res[1280x720]}" = PASS ]
	;;
gen)
	dir=${2:-$dir_default}; mkdir -p "$dir/clips"
	docker run --rm -v "$dir/clips:/out" debian:12 sh -c '
		set -e
		apt-get update -qq && apt-get install -y -qq ffmpeg >/dev/null
		cd /out
		for s in '"$sizes"'; do
			ffmpeg -v error -y -f lavfi -i testsrc2=size=$s:rate=30 -frames:v 30 -an \
				-c:v libx264 -profile:v main -bf 0 -g 15 -pix_fmt yuv420p \
				-bsf:v h264_mp4toannexb -f h264 clip-$s.h264
			ffmpeg -v error -y -i clip-$s.h264 -pix_fmt nv12 -f rawvideo ref-$s.nv12
			sha256sum ref-$s.nv12 | cut -d" " -f1 > ref-$s.sha256
			rm ref-$s.nv12
		done'
	ls -l "$dir/clips"; cat "$dir"/clips/ref-*.sha256
	;;
phone)
	ser=${2:?serial}; dir=${3:-$dir_default}
	doha_guard "$ser" || exit 2   # before any adb call
	adb -s "$ser" push "$dir/vdec-dmabuf" "$dir"/clips/clip-*.h264 /data/local/tmp/ >/dev/null
	adb -s "$ser" shell chmod +x /data/local/tmp/vdec-dmabuf
	adb -s "$ser" shell 'ls -l /dev/dma_heap/ /dev/video*' || true
	rc=0
	for s in $sizes; do
		for mode in "" "-i"; do
			w=${s%x*}; h=${s#*x}
			out=$(adb -s "$ser" shell "cd /data/local/tmp && ./vdec-dmabuf $mode clip-$s.h264 $w $h" 2>&1) || true
			echo "== $s mode='${mode:-dmabuf in+out}'"; echo "$out" | tail -8
			got=$(echo "$out" | sed -n 's/^RESULT .*sha256=//p')
			want=$(cat "$dir/clips/ref-$s.sha256")
			if [ "$got" = "$want" ]; then echo "PASS $s $mode"; else echo "FAIL $s $mode (got '$got', want $want)"; rc=1; fi
		done
	done
	adb -s "$ser" shell dmesg 2>/dev/null | grep -i -E "venus|smmu|iommu|fault" | tail -10 || true
	exit $rc
	;;
*) sed -n 2,23p "$0"; exit 1;;
esac
