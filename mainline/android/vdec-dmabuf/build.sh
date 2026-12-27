#!/bin/bash
# Builds vdec-dmabuf (static aarch64) in the cross compiler container
# (same one as ../callaudio/build.sh). Usage: build.sh [OUTDIR],
# default ~/doha/mainline/codec2-238. Also copies run.sh there.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$HOME/doha/mainline/codec2-238}
mkdir -p "$out"
ndk_cc=${NDK_CC:-$HOME/android/ndk/android-ndk-r29/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android30-clang}
if docker image inspect doha-aarch64-cross:12 >/dev/null 2>&1; then
	docker run --rm -u "$(id -u):$(id -g)" -v "$here:/src:ro" -v "$out:/out" doha-aarch64-cross:12 \
		aarch64-linux-gnu-gcc -O2 -Wall -Wextra -Werror -static -o /out/vdec-dmabuf /src/vdec-dmabuf.c
elif [ -x "$ndk_cc" ]; then
	# The cross image is gone from this host (2026-12-24); the NDK builds the
	# same static binary.
	"$ndk_cc" -O2 -Wall -Wextra -Werror -static -o "$out/vdec-dmabuf" "$here/vdec-dmabuf.c"
else
	echo "build.sh: neither the doha-aarch64-cross:12 image nor the NDK ($ndk_cc)" >&2; exit 1
fi
cp "$here/run.sh" "$out/"
file "$out/vdec-dmabuf"
