#!/bin/bash
# Build Mesa freedreno for the mainline Android product: EGL + GLES
# (gallium freedreno, a6xx incl. the A610) and turnip (Vulkan), M5 of
# docs/mainline/ANDROID-USERSPACE.md (doha_android#180).
#
# Usage: mainline/android/mesa/build-mesa.sh [adopt]
#
# One-time step for an existing output dir (built before the markers
# existed, e.g. ~/android/doha-mesa-out): `build-mesa.sh adopt` only
# validates MESA_OUT, checks lib64/SHA256SUMS (every listed file present
# and matching, every .so listed), then writes .doha-mesa-out and
# lib64/.complete with adopted=1. No docker, no rebuild, nothing deleted.
# build.sh then accepts that lib64 and notes it was not built from the pin.
#
# Soong has no freedreno recipes: the generated Android.bp files in
# external/mesa3d only cover gfxstream and lavapipe. So this is Mesa's
# own Android flow (docs/android.rst): meson + the Android NDK, with
# -Dandroid-stub=true (link against stub liblog/libcutils/libsync/
# libhardware/libnativewindow, the real ones are on the device). The
# source is the tree's external/mesa3d (Mesa 26.1-devel, AOSP's pin),
# copied to $MOUT/src because meson's libdrm fallback writes
# into subprojects/. libdrm is linked in statically (meson wrap, pinned
# by its hash in subprojects/libdrm.wrap). 64-bit only: the product has
# no 32-bit ABI (ANDROID-USERSPACE.md section 12).
#
# Output: $MOUT/lib64/ with libEGL_mesa.so, libGLESv1_CM_mesa.so,
# libGLESv2_mesa.so, libgallium_dri.so, vulkan.freedreno.so
# (renamed and re-sonamed libvulkan_freedreno.so) and MESA_VERSION;
# mainline/android/build.sh sync copies them into the source tree as
# prebuilts. Log: $LOGDIR/mesa-build.log.
#
# Safety (#87, backlog 833a): MESA_OUT must be under ~/android or
# ~/doha/mainline (DOHA_MESA_OUT_ROOTS, colon separated) and holds a
# .doha-mesa-out marker this script creates (an existing non-empty dir
# without it is refused; `adopt` marks a checksummed old lib64, or
# DOHA_MESA_ADOPT=1 rebuilds into it). The build goes to
# lib64.partial and is renamed to lib64 with a lib64/.complete marker only
# when finished; build.sh sync requires it. Pins: mesa/pins.env. Refuses
# while another build runs or the disk is nearly full (build-guards.sh).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
[ $# = 0 ] || [ "$1" = adopt ] && [ $# -le 1 ] || { echo "usage: build-mesa.sh [adopt]" >&2; exit 64; }
GUARD_NAME=build-mesa.sh
TREE=${TREE:-$HOME/android/doha-24.0-mainline}
SRC=${MESA_SRC:-$TREE/external/mesa3d}
NDK=${NDK:-$HOME/android/ndk/android-ndk-r29}
MOUT=${MESA_OUT:-$HOME/android/doha-mesa-out}
LOGDIR=${LOGDIR:-$HOME/doha/mainline/logs}
# The NDK's newest API level (r29: 35). Android 17 is 37; nothing in
# Mesa's Android code is gated above 35 except the libui-based gralloc,
# which needs the platform build anyway.
API=${MESA_API:-35}
IMAGE=doha-mesa-build:2
CONTAINER=doha-mesa-build	# ends in -build: check_idle sees it
MESA_REV= NDK_REVISION= BASE_IMAGE=debian:stable-slim
. "$HERE/pins.env"

die() { echo "build-mesa: $*" >&2; exit 1; }
. "$HERE/../build-guards.sh"

# --- MESA_OUT: only a dir this script owns may be rm -rf'ed ---
MOUT=$(realpath -m -- "$MOUT")
home=$(realpath -m -- "$HOME")
[ "$MOUT" != / ] && [ "$MOUT" != "$home" ] || refuse "MESA_OUT=$MOUT"
inroot=
IFS=: read -ra roots <<< "${DOHA_MESA_OUT_ROOTS:-$HOME/android:$HOME/doha/mainline}"
for r in "${roots[@]}"; do
	r=$(realpath -m -- "$r")
	[ "$r" != / ] || continue
	case $MOUT in "$r"/?*) inroot=1 ;; esac
done
[ -n "$inroot" ] || refuse "MESA_OUT=$MOUT is not under ${DOHA_MESA_OUT_ROOTS:-~/android or ~/doha/mainline} (DOHA_MESA_OUT_ROOTS)"
if [ -e "$MOUT" ] || [ -L "$MOUT" ]; then
	[ -d "$MOUT" ] || refuse "MESA_OUT=$MOUT is not a directory"
	if [ ! -f "$MOUT/.doha-mesa-out" ] && [ "${1:-}" != adopt ]; then
		if [ -n "$(ls -A "$MOUT")" ] && [ "${DOHA_MESA_ADOPT:-}" != 1 ]; then
			refuse "$MOUT is not empty and has no .doha-mesa-out marker, so it isn't known to be ours. If it is an old Mesa output dir: DOHA_MESA_ADOPT=1"
		fi
	fi
fi

# --- adopt: mark an existing, checksummed lib64 as usable; touches no more
# than the two marker files ---
if [ "${1:-}" = adopt ]; then
	[ $# = 1 ] || die "usage: build-mesa.sh [adopt]"
	[ -d "$MOUT/lib64" ] || die "adopt: no $MOUT/lib64"
	d=$MOUT/lib64
	[ -f "$d/SHA256SUMS" ] && [ -f "$d/MESA_VERSION" ] && [ -f "$d/libEGL_mesa.so" ] ||
		die "adopt: $d needs SHA256SUMS, MESA_VERSION and libEGL_mesa.so"
	(cd "$d" && sha256sum -c --quiet SHA256SUMS > /dev/null 2>&1) ||
		die "adopt: $d does not match its SHA256SUMS (a listed file is missing or changed)"
	for f in "$d"/*.so; do
		[ -e "$f" ] || die "adopt: no .so in $d"
		grep -qE "^[0-9a-f]+ [ *](\./)?$(basename "$f")\$" "$d/SHA256SUMS" ||
			die "adopt: $(basename "$f") is not listed in SHA256SUMS"
	done
	ver=$(cat "$d/MESA_VERSION")
	[ -f "$MOUT/.doha-mesa-out" ] || : > "$MOUT/.doha-mesa-out"
	printf 'adopted=1\nmesa %s\ndate %s\nnot built from pins.env\n' "$ver" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$d/.complete"
	echo "ok: adopted $d (Mesa $ver), not built from pins.env"
	exit 0
fi

[ -f "$SRC/meson.build" ] || die "no Mesa source at $SRC"
[ -x "$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android$API-clang" ] ||
	die "no NDK with API $API at $NDK (android-ndk-r29-linux.zip from dl.google.com/android/repository)"

# --- pins ---
ndkrev=$(sed -n 's/^Pkg.Revision *= *//p' "$NDK/source.properties" 2>/dev/null | head -1)
[ -n "$ndkrev" ] || die "no Pkg.Revision in $NDK/source.properties"
[ -z "$NDK_REVISION" ] || [ "$ndkrev" = "$NDK_REVISION" ] ||
	die "NDK revision $ndkrev, pinned $NDK_REVISION (pins.env)"
rev=$(git -C "$SRC" rev-parse HEAD 2>/dev/null) || rev=
if [ -z "$rev" ]; then
	[ "${DOHA_MESA_ALLOW_UNPINNED:-}" = 1 ] || die "$SRC is not a git checkout, so its Mesa commit can't be recorded or pinned (DOHA_MESA_ALLOW_UNPINNED=1 to build anyway)"
	rev=unknown
else
	if [ -n "$(git -C "$SRC" status --porcelain 2>/dev/null)" ]; then
		[ "${DOHA_MESA_ALLOW_UNPINNED:-}" = 1 ] || die "$SRC has uncommitted changes, so the build isn't reproducible from a commit (DOHA_MESA_ALLOW_UNPINNED=1 to build anyway)"
		rev="$rev-dirty"
	fi
	[ -z "$MESA_REV" ] || [ "${rev%-dirty}" = "$MESA_REV" ] || [ "${DOHA_MESA_ALLOW_UNPINNED:-}" = 1 ] ||
		die "$SRC is at ${rev%-dirty}, pinned $MESA_REV (pins.env; DOHA_MESA_ALLOW_UNPINNED=1 to build anyway)"
fi

# --- guards: nothing else may be building, and there must be room ---
check_idle
DOHA_MIN_FREE_GB=${MESA_MIN_FREE_GB:-5} check_disk "$MOUT"

# From here on only $MOUT's own files are touched, and only $PARTIAL is
# removed on exit (a finished lib64 and the marker stay).
# A leftover or foreign container of that name: docker run would fail, and
# the EXIT trap must never stop a container this run didn't start.
other=$(docker ps -a --filter "name=^$CONTAINER\$" --format '{{.Names}}' 2>&1) ||
	refuse "docker ps -a failed, so a container named $CONTAINER can't be ruled out: $other"
[ -z "$other" ] || refuse "a container named $CONTAINER exists (another run's, or a leftover): docker rm it first if it is yours"
mkdir -p "$MOUT" "$LOGDIR"
: > "$MOUT/.doha-mesa-out"
PARTIAL=$MOUT/lib64.partial
started=
cleanup() {
	local rc=$?
	trap - EXIT
	[ -z "$started" ] || docker stop "$CONTAINER" > /dev/null 2>&1 || true
	[ -z "${PARTIAL:-}" ] || rm -rf "$PARTIAL"
	exit $rc
}
trap cleanup EXIT
trap 'echo "build-mesa: interrupted" >&2; exit 130' INT TERM HUP

if ! docker image inspect "$IMAGE" > /dev/null 2>&1; then
	docker build -q -t "$IMAGE" - <<-EOF > /dev/null
	FROM $BASE_IMAGE
	RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
	    --no-install-recommends meson ninja-build pkg-config bison flex \
	    python3-mako python3-yaml python3-packaging patchelf glslang-tools \
	    ca-certificates \
	    > /dev/null && rm -rf /var/lib/apt/lists/*
	EOF
fi

rm -rf "${MOUT:?}/build" "${PARTIAL:?}"
# A plain copy (~0.5 GB): meson writes the libdrm wrap into subprojects/
# Keep meson's downloaded wraps (the libdrm tarball, pinned by hash in
# subprojects/libdrm.wrap) so a rebuild works offline.
rsync -a --delete --exclude=.git --exclude=/subprojects/packagecache \
	--exclude='/subprojects/libdrm-*' "$SRC/" "$MOUT/src/"
ver="$(cat "$SRC/VERSION") (${rev:0:12})"
# Our fixes on top of the tree's Mesa (mesa/patches/*.patch, -p1)
for p in "${MESA_PATCHES:-$HERE/patches}"/*.patch; do
	[ -e "$p" ] || continue
	patch -s -p1 -d "$MOUT/src" < "$p" || die "$(basename "$p") doesn't apply"
	ver="$ver +$(basename "$p" .patch | cut -d- -f1)"
done
cat > "$MOUT/cross.ini" <<-EOF
[constants]
ndk = '/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/'

[binaries]
ar = ndk / 'llvm-ar'
nm = ndk / 'llvm-nm'
c = [ndk / 'aarch64-linux-android$API-clang']
cpp = [ndk / 'aarch64-linux-android$API-clang++', '-fno-exceptions', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables', '--start-no-unused-arguments', '-static-libstdc++', '--end-no-unused-arguments']
c_ld = 'lld'
cpp_ld = 'lld'
strip = ndk / 'llvm-strip'

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'armv8'
endian = 'little'
EOF

log=$LOGDIR/mesa-build.log
echo "building Mesa $ver for API $API, log $log"
started=1
if ! docker run --rm --name "$CONTAINER" --user "$(id -u):$(id -g)" -e HOME=/tmp \
	-v "$NDK":/ndk:ro -v "$MOUT":/out "$IMAGE" bash -euc '
	cd /out/src
	meson setup /out/build --cross-file /out/cross.ini \
		-Dbuildtype=release -Db_ndebug=true -Dstrip=true \
		-Dplatforms=android -Dplatform-sdk-version='"$API"' \
		-Dandroid-stub=true -Dandroid-libbacktrace=disabled \
		-Dgallium-drivers=freedreno -Dvulkan-drivers=freedreno \
		-Dfreedreno-kmds=msm \
		-Degl=enabled -Dgles1=enabled -Dgles2=enabled -Dopengl=false \
		-Degl-lib-suffix=_mesa -Dgles-lib-suffix=_mesa \
		-Dglx=disabled -Dgbm=disabled -Dllvm=disabled \
		-Dvalgrind=disabled -Dlibunwind=disabled -Dzstd=disabled \
		-Dxmlconfig=disabled -Dexpat=disabled \
		-Dallow-fallback-for=libdrm -Dlibdrm:default_library=static
	meson compile -C /out/build
	' > "$log" 2>&1; then
	grep -E 'ERROR|error:|FAILED' "$log" | head -20
	tail -5 "$log"
	die "build failed (log $log)"
fi
started=

b=$MOUT/build
mkdir -p "$PARTIAL"
# Mesa 26 puts the GLES dispatch libraries under src/mesa/glapi and the
# gallium megadriver (all of GL + freedreno) in libgallium_dri.so; the
# EGL and GLES libraries link it by that soname.
for f in src/egl/libEGL_mesa.so src/mesa/glapi/es1api/libGLESv1_CM_mesa.so \
	src/mesa/glapi/es2api/libGLESv2_mesa.so src/gallium/targets/dri/libgallium_dri.so; do
	[ -f "$b/$f" ] || die "missing $f"
	cp -L "$b/$f" "$PARTIAL/"
done
# Android's Vulkan loader opens hw/vulkan.<ro.hardware.vulkan>.so and
# wants the SONAME to match the file name (docs/android.rst).
cp -L "$b/src/freedreno/vulkan/libvulkan_freedreno.so" "$PARTIAL/vulkan.freedreno.so"
started=1
docker run --rm --name "$CONTAINER" --user "$(id -u):$(id -g)" -v "$MOUT":/out "$IMAGE" \
	patchelf --set-soname vulkan.freedreno.so /out/lib64.partial/vulkan.freedreno.so
started=
echo "$ver" > "$PARTIAL/MESA_VERSION"
(cd "$PARTIAL" && ls -l ./*.so && sha256sum ./*.so > SHA256SUMS) || die "can't list or hash the built libraries"
for f in libEGL_mesa.so libGLESv1_CM_mesa.so libGLESv2_mesa.so libgallium_dri.so vulkan.freedreno.so MESA_VERSION SHA256SUMS; do
	[ -s "$PARTIAL/$f" ] || die "lib64.partial lacks $f"
done
printf 'mesa %s\nndk %s\ndate %s\n' "$rev" "$ndkrev" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$PARTIAL/.complete"
# The old lib64 stays until the new set is whole
rm -rf "${MOUT:?}/lib64.old"
[ ! -e "$MOUT/lib64" ] || mv "$MOUT/lib64" "$MOUT/lib64.old"
mv "$PARTIAL" "$MOUT/lib64"
rm -rf "${MOUT:?}/lib64.old"
echo "ok: Mesa $ver in $MOUT/lib64"
