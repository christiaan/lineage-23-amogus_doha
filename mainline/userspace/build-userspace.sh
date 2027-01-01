#!/bin/bash
# Build the static arm64 userspace helpers that the modem and the sensors
# need in doha's mainline initramfs (Forgejo #150, docs/mainline/MODEM.md;
# #156, docs/mainline/SENSORS.md):
#   rmtfs        serves the modem's EFS (modemst1/2, fsg, fsc) over QMI
#   tqftpserv    serves the modem's read-only config files (mcfg, ...)
#   qrtr-lookup  lists the QRTR services, for the init's report
#   hexagonrpcd  FastRPC listener for the ADSP sensors PD: serves it the
#                sensor registry and config (built with
#                HEXAGONRPC_VERBOSE, so it prints every file the DSP opens)
#   ssc-list     ours (mainline/sensors/ssc-list.c): asks the SSC (QMI
#                service 400) for its sensors and their attributes
#   ssc-stream   ours (mainline/sensors/ssc-stream.c, #225): enables SSC
#                sensors, prints their samples, disables them again;
#                shares ssc-common.h with ssc-list
#   tinymix, tinyplay, tinycap, tinypcminfo
#                tinyalsa's tools, for the speaker test (#155,
#                docs/mainline/AUDIO.md); built without plugins
# The QRTR name server and the PD mapper are in the kernel
# (CONFIG_QRTR, CONFIG_QCOM_PD_MAPPER), so qrtr-ns and pd-mapper are
# not built.
#
# Usage: build-userspace.sh OUTDIR
#
# Sources are cloned at pinned commits into $SRC (default
# $HOME/android/doha-userspace-src) and built in a Debian 12 container
# with Debian's aarch64 cross gcc and static glibc (the host has no
# arm64 emulation, so no arm64 container). Not privileged; it needs the
# network for git and apt the first time. Writes OUTDIR/{rmtfs,
# tqftpserv,qrtr-lookup,hexagonrpcd,ssc-list,ssc-stream}, stripped, plus
# OUTDIR/VERSIONS.
#
# rmtfs is built with -DANDROID: that only switches sharedmem.c to the
# sysfs path (/dev/qcom_rmtfs_mem1, /sys/class/rmtfs/...) instead of
# libudev, which doesn't link statically (shim/sys/endian.h stands in for
# Bionic's header). linebuf.c makes stdout line
# buffered, so the init sees each log line as it is printed.
set -euo pipefail

case "${1:-}" in
	""|-*) echo "usage: $0 OUTDIR" >&2; exit 2;;
esac
OUT=$1
SRC=${SRC:-$HOME/android/doha-userspace-src}
IMAGE=doha-aarch64-cross:12

# name url commit, one per line. Shared with mainline/android/build.sh,
# which builds qrtr, rmtfs and tqftpserv for the Android product (#184).
# mindthegapps is only for its GAPPS=1 (#1041), and very large.
PINS=$(grep -vE '^[[:space:]]*(#|$)|^mindthegapps ' "$(dirname "$0")/pins.txt") ||
	{ echo "build-userspace: no pins in $(dirname "$0")/pins.txt" >&2; exit 1; }

# Refuse before any clone: a line "name url " with an empty hash would
# otherwise check out HEAD (or a branch name), not a pinned commit.
while read -r name url commit extra; do
	if [[ ! $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ || -z $url || -n $extra ||
		! $commit =~ ^[0-9a-f]{40}$ ]]; then
		echo "build-userspace: bad pin line in pins.txt: '$name $url $commit $extra'" >&2
		echo "build-userspace: want: name url 40-hex-commit" >&2
		exit 1
	fi
done <<< "$PINS"

mkdir -p "${SRC:?}" "${OUT:?}"
while read -r name url commit; do
	if [ ! -d "$SRC/$name/.git" ]; then
		git clone -q "$url" "$SRC/$name"
	fi
	git -C "$SRC/$name" cat-file -e "$commit^{commit}" 2>/dev/null ||
		git -C "$SRC/$name" fetch -q origin
	git -C "$SRC/$name" checkout -q --detach "$commit"
	git -C "$SRC/$name" clean -qfdx
	[ "$(git -C "$SRC/$name" rev-parse HEAD)" = "$commit" ] ||
		{ echo "build-userspace: $name is not at $commit" >&2; exit 1; }
done <<< "$PINS"

if ! docker image inspect "$IMAGE" > /dev/null 2>&1; then
	docker build -q -t "$IMAGE" - <<-'EOF' > /dev/null
	FROM debian:12
	RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
	    --no-install-recommends gcc-aarch64-linux-gnu libc6-dev-arm64-cross \
	    linux-libc-dev-arm64-cross binutils-aarch64-linux-gnu > /dev/null && \
	    rm -rf /var/lib/apt/lists/*
	EOF
fi

cp "$(dirname "$0")/../sensors/ssc-list.c" "$(dirname "$0")/../sensors/ssc-stream.c" \
	"$(dirname "$0")/../sensors/ssc-common.h" "$SRC/"

cat > "$SRC/linebuf.c" <<'EOF'
#include <stdio.h>
/* stdout is a pipe to the init: flush every line */
__attribute__((constructor)) static void linebuf(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
}
EOF

# -DANDROID includes Bionic's <sys/endian.h>; glibc calls it <endian.h>
mkdir -p "$SRC/shim/sys"
echo '#include <endian.h>' > "$SRC/shim/sys/endian.h"

docker run --rm -u "$(id -u):$(id -g)" -v "$SRC:/src" -v "$(realpath "$OUT"):/out" \
	-w /src "$IMAGE" sh -euc '
CC="aarch64-linux-gnu-gcc -O2 -Wall -static"
B=/tmp/b; mkdir -p $B
# libqrtr
for f in logging qmi qrtr; do
	$CC -Iqrtr/include -c qrtr/lib/$f.c -o $B/q-$f.o
done
aarch64-linux-gnu-ar rcs $B/libqrtr.a $B/q-*.o
$CC -Iqrtr/include -o /out/qrtr-lookup qrtr/src/lookup.c linebuf.c $B/libqrtr.a
# rmtfs (qmi_rmtfs.c is generated already, no qmic needed)
(cd rmtfs && $CC -DANDROID -I../shim -I../qrtr/include -o /out/rmtfs \
	qmi_rmtfs.c rmtfs.c rproc.c sharedmem.c storage.c util.c ../linebuf.c \
	$B/libqrtr.a -lpthread)
# tqftpserv without xz/zstd support (the firmware is staged uncompressed)
(cd tqftpserv && $CC -I../qrtr/include -o /out/tqftpserv \
	translate.c tqftpserv.c ../linebuf.c $B/libqrtr.a)
# hexagonrpcd with libhexagonrpc linked in (meson.build lists the files)
H=hexagonrpc
$CC -D_GNU_SOURCE -DHEXAGONRPC_VERBOSE -I$H/include -o /out/hexagonrpcd \
	$H/libhexagonrpc/error.c $H/libhexagonrpc/handle.c \
	$H/libhexagonrpc/hexagonrpc.c $H/libhexagonrpc/interface/remotectl.c \
	$H/libhexagonrpc/session.c \
	$H/hexagonrpcd/apps_mem.c $H/hexagonrpcd/apps_std.c \
	$H/hexagonrpcd/interface/adsp_default_listener.c \
	$H/hexagonrpcd/interface/adsp_listener.c $H/hexagonrpcd/interface/apps_mem.c \
	$H/hexagonrpcd/interface/apps_std.c $H/hexagonrpcd/hexagonfs.c \
	$H/hexagonrpcd/hexagonfs_mapped.c $H/hexagonrpcd/hexagonfs_plat_subtype_name.c \
	$H/hexagonrpcd/hexagonfs_virt_dir.c $H/hexagonrpcd/iobuffer.c \
	$H/hexagonrpcd/listener.c $H/hexagonrpcd/localctl.c $H/hexagonrpcd/rpcd.c \
	$H/hexagonrpcd/rpcd_builder.c linebuf.c
$CC -o /out/ssc-list ssc-list.c
$CC -o /out/ssc-stream ssc-stream.c -lm
T=tinyalsa
for f in limits mixer mixer_hw pcm pcm_hw snd_card_plugin; do
	$CC -I$T/include -c $T/src/$f.c -o $B/t-$f.o
done
aarch64-linux-gnu-ar rcs $B/libtinyalsa.a $B/t-*.o
for u in tinymix tinyplay tinycap tinypcminfo; do
	$CC -I$T/include -o /out/$u $T/utils/$u.c linebuf.c $B/libtinyalsa.a -ldl
done
aarch64-linux-gnu-strip /out/qrtr-lookup /out/rmtfs /out/tqftpserv /out/hexagonrpcd /out/ssc-list /out/ssc-stream \
	/out/tinymix /out/tinyplay /out/tinycap /out/tinypcminfo
'
{
	while read -r name url commit; do
		echo "$name $url $(git -C "$SRC/$name" rev-parse HEAD)"
	done <<< "$PINS"
} > "$OUT/VERSIONS"
for f in rmtfs tqftpserv qrtr-lookup hexagonrpcd ssc-list ssc-stream tinymix tinyplay tinycap tinypcminfo; do
	echo "build-userspace: $f $(stat -c %s "$OUT/$f") bytes, $(file -b "$OUT/$f" | cut -d, -f1-2)"
done
