#!/bin/bash
# Build the Android 17 (LineageOS 24.0) userspace for doha on a mainline
# kernel: product lineage_amogus_doha_mainline, milestone M0 of
# docs/mainline/ANDROID-USERSPACE.md (doha_android#158).
#
# Usage: mainline/android/build.sh [tree|sync|build|all]
#   tree   make $TREE, a reflink copy of $BASE (~/android layout rule:
#          trees are cp -a --reflink=always copies, never fresh syncs).
#          $BASE's out/ comes along, so most of it is reused.
#   sync   copy device/motorola/amogus_doha_mainline from this repo into
#          $TREE, the kernel from mainline/build.sh ($KOUT: Image.gz
#          and the doha DTB) into $TREE/device/motorola/amogus_doha_mainline-kernel,
#          Mesa from mesa/build-mesa.sh ($MESA_OUT/lib64) into ...-mesa,
#          the open firmware files (ath10k's firmware-5.bin from
#          linux-firmware, cfg80211's regulatory.db from upstream
#          wireless-regdb; ../firmware/stage-open-firmware.sh) and the
#          front camera's s5k2x5.bin (made from $TREE's vendor tree by
#          camera/s5k2x5-fw.py) into ...-firmware,
#          patches/<project>/*.patch into $TREE's AOSP projects
#          (once; a removed or edited patch is undone first, see
#          apply_patches),
#          and modem/ plus the linux-msm sources (qrtr, rmtfs, tqftpserv
#          at the commits in ../userspace/pins.txt, cloned into
#          $USERSPACE_SRC if missing) into ...-modem.
#          Also qcom-open-daemons at its pin into
#          $TREE/vendor/open/qcom-daemons, after its Rust unit tests
#          passed (cargo from $TREE's prebuilts).
#          The large firmware isn't in the images (#1091): the phone's own
#          modem, bluetooth and dsp partitions have it. But they carry
#          Motorola's touch, GPU, vibrator and speaker files and Samsung's code
#          for the front camera from the vendor tree: never publish them.
#   build  build boot.img and the retrofit super images in a container,
#          copy them to $OUTDIR/$NAME/
#   all    tree (if missing), sync, build
#
# Run ANDROID=1 mainline/build.sh config kernel (same KOUT; enforcing CFI+SCS by default, NO_CFI=1 opts out, #364) first; this script takes its
# Image.gz and DTB as they are. ADB_KEY=<adbkey.pub> (for sync and
# build) adds a trusted adb key, as doha-lineage's build.sh does for test
# builds (vendor/extra): the output gets an -adbkey suffix and the build
# number starts with adbkey.; never publish such a build. Without ADB_KEY the
# image shows no kernel log on the display (image_cmdline, #1051).
#
# SELINUX (for sync and build) is enforcing by default (#231): the image
# enforces SELinux from the start (androidboot.selinux on the kernel command
# line, -enforcing in the output name). SELINUX=permissive is the opt-out for
# debugging (-permissive in the name; the avc denials are only logged). A boot
# that hangs must come back by itself, so enforcing needs the test helpers and
# their timer:
# ADB_KEY, and androidboot.slot_suffix=_b androidboot.doha.timeout=<s> in
# CMDLINE_EXTRA. SELINUX_NO_RETURN=1 skips that check, for an image whose
# user can hold the power key (a release); never for an unattended phone.
#
# GAPPS=1 (for sync and build; default 0) adds MindTheGapps, Google's apps and
# Play services, for a private image (#1041, docs/mainline/GAPPS.md). The
# output name ends in -gapps. Such an image is NEVER published: Google's files
# may not be redistributed.
#
# Nothing here flashes anything. Long output goes to $LOGDIR.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
MAINLINE=$(dirname "$HERE")
BASE=${BASE:-$HOME/android/doha-24.0}
TREE=${TREE:-$HOME/android/doha-24.0-mainline}
KOUT=${KOUT:-$HOME/android/doha-mainline-kernel-out-m1}
MESA_OUT=${MESA_OUT:-$HOME/android/doha-mesa-out}
USERSPACE_SRC=${USERSPACE_SRC:-$HOME/android/doha-userspace-src}
# cfg80211's regulatory database, fetched by ../firmware/fetch-regdb.sh
# (upstream wireless-regdb at a pinned version and sha256)
REGDB_CACHE=${REGDB_CACHE:-$HOME/android/wireless-regdb}
CCACHE=${CCACHE:-$HOME/android/ccache/doha}
OUTDIR=${OUTDIR:-$HOME/doha/mainline/android}
LOGDIR=${LOGDIR:-$OUTDIR/logs}
NAME=${NAME:-m0-$(date +%Y%m%d-%H%M)}
GAPPS=${GAPPS:-0}
GAPPS_SRC=${GAPPS_SRC:-$HOME/android/mindthegapps-src.git}
# -gapps is the last suffix: strip it here, add it again after the others
case $GAPPS in
0) case $NAME in *-gapps|*-gapps-*) echo "android/build.sh: NAME says -gapps but GAPPS isn't 1" >&2; exit 1 ;; esac ;;
1) NAME=${NAME%-gapps} ;;
*) echo "android/build.sh: GAPPS must be 0 or 1" >&2; exit 1 ;;
esac
SELINUX=${SELINUX:-enforcing}
case $SELINUX in
permissive)
	case $NAME in *-permissive) ;; *) NAME=$NAME-permissive ;; esac ;;
enforcing)
	NAME=${NAME%-adbkey}
	case $NAME in *-enforcing) ;; *) NAME=$NAME-enforcing ;; esac ;;
*) echo "android/build.sh: SELINUX must be permissive or enforcing" >&2; exit 1 ;;
esac
# Builds with a trusted adb key are marked like doha-lineage's (#64, #95)
[ -z "${ADB_KEY:-}" ] || case $NAME in *-adbkey) ;; *) NAME=$NAME-adbkey ;; esac
[ "$GAPPS" = 0 ] || NAME=$NAME-gapps
# Same default as mainline/build.sh: appended to cmdline-doha.txt.
CMDLINE_EXTRA=${CMDLINE_EXTRA-msm.separate_gpu_kms=1}
CONTAINER=doha-mainline-build
DEVICE=amogus_doha_mainline

die() { echo "android/build.sh: $*" >&2; exit 1; }

. "$HERE/build-guards.sh"

do_tree() {
	if [ -d "$TREE" ]; then
		echo "ok: tree $TREE exists"
		return
	fi
	[ -d "$BASE/.repo" ] || die "no source tree at $BASE"
	check_idle
	check_disk "$(dirname "$TREE")"
	echo "copying $BASE to $TREE (reflink)"
	cp -a --reflink=always "$BASE" "$TREE"
	echo "ok: tree $TREE"
}

# Changes to AOSP projects (M8a, #189): patches/<project path>/*.patch,
# applied to $TREE's working tree. $TREE is our own reflink copy, so the
# 4.14 tree never sees these. The series applied to each project is kept
# in $TREE/.doha-mainline-patches/<project>/ (#194): when patches/
# changes (a patch removed, edited or added), the recorded series is
# undone, newest first, and the current one applied, so the tree always
# matches this repo. A patch already in without a record (trees from
# before #194) is taken as applied.
apply_patches() {
	local st=$TREE/.doha-mainline-patches proj want had p top
	while IFS= read -r proj; do
		want=$HERE/patches/$proj had=$st/$proj
		if [ -d "$had" ] && diff -r "$want" "$had" > /dev/null 2>&1; then
			top=$(find "$had" -maxdepth 1 -name '*.patch' | sort | tail -1)
			git -C "$TREE/$proj" apply --reverse --check "$top" 2>/dev/null && continue
			echo "$proj: its recorded patches are gone (project reset?); applying again"
			rm -rf "$had"
		fi
		if [ -d "$had" ]; then
			while IFS= read -r p; do
				# one that is no longer in (project reset by hand) is skipped;
				# a tree in neither state fails when the new series applies
				if git -C "$TREE/$proj" apply --reverse --check "$p" 2>/dev/null; then
					git -C "$TREE/$proj" apply --reverse "$p"
					echo "undid $proj: $(basename "$p")"
				else
					echo "$proj: $(basename "$p") was no longer in"
				fi
			done < <(find "$had" -maxdepth 1 -name '*.patch' | sort -r)
			rm -rf "$had"
		fi
		[ -d "$want" ] || continue
		while IFS= read -r p; do
			if git -C "$TREE/$proj" apply --check "$p" 2>/dev/null; then
				git -C "$TREE/$proj" apply "$p"
				echo "applied $proj: $(basename "$p")"
			elif git -C "$TREE/$proj" apply --reverse --check "$p" 2>/dev/null; then
				echo "$proj: $(basename "$p") is already in"
			else
				die "patch $p applies neither way to $TREE/$proj; reset the project (git -C $TREE/$proj checkout -- .) and sync again"
			fi
		done < <(find "$want" -maxdepth 1 -name '*.patch' | sort)
		mkdir -p "$had"
		cp "$want"/*.patch "$had/"
	done < <({
		find "$HERE/patches" -name '*.patch' -printf '%h\n' | sed "s|^$HERE/patches/||"
		[ ! -d "$st" ] || find "$st" -name '*.patch' -printf '%h\n' | sed "s|^$st/||"
	} | sort -u)
}

# An enforcing boot that hangs returns to LineageOS only through the timer
# of the test helpers, which wipes userdata on slot _b and reboots (#231).
check_return() {
	[ "$SELINUX" = enforcing ] && [ "${SELINUX_NO_RETURN:-}" != 1 ] || return 0
	[ -n "${ADB_KEY:-}" ] ||
		die "SELINUX=enforcing without ADB_KEY: no bring-up timer, a hung boot never returns (SELINUX_NO_RETURN=1 to build it anyway)"
	[[ " $CMDLINE_EXTRA " =~ " androidboot.doha.timeout="[1-9][0-9]*" " ]] ||
		die "SELINUX=enforcing needs androidboot.doha.timeout=<seconds> in CMDLINE_EXTRA (SELINUX_NO_RETURN=1 to build without)"
	[[ " $CMDLINE_EXTRA " == *" androidboot.slot_suffix=_b "* ]] ||
		die "SELINUX=enforcing needs androidboot.slot_suffix=_b in CMDLINE_EXTRA: doha_return.sh wipes userdata only there (SELINUX_NO_RETURN=1 to build without)"
}

# Rust unit tests of qcom-open-daemons at the pinned commit (#358). Soong
# only builds the modules, so without this a pin with a failing test would
# end up in an image. The host has no cargo: it comes from $TREE's Rust
# prebuilts (the version Soong builds with), and libc, the one outside
# crate, from $TREE's vendored copy. In a directory of its own, as Soong
# scans $TREE and must not find cargo's files there.
test_qcom_daemons() {
	local commit=$1 ver rust libc=$TREE/external/rust/android-crates-io/crates/libc
	local dir=$USERSPACE_SRC/qcom-open-daemons-test log=$LOGDIR/$NAME-cargo-test.log
	ver=$(sed -n 's/^[[:space:]]*RustDefaultVersion *= *"\([^"]*\)".*/\1/p' "$TREE/build/soong/rust/config/global.go") ||
		die "no Soong Rust config in $TREE (is the tree synced?)"
	rust=$TREE/prebuilts/rust-toolchain/linux-x86/$ver/bin
	[ -n "$ver" ] && [ -x "$rust/cargo" ] || die "no cargo in $rust (is the tree synced?)"
	[ -f "$libc/Cargo.toml" ] || die "no libc crate in $libc (is the tree synced?)"
	rm -rf "$dir"; mkdir -p "$dir/src" "$LOGDIR"
	git -C "$USERSPACE_SRC/qcom-open-daemons" archive "$commit" | tar -x -C "$dir/src"
	echo "testing qcom-open-daemons (cargo $ver), log $log"
	if ! (cd "$dir/src" && PATH=$rust:$PATH CARGO_HOME=$dir/home CARGO_TARGET_DIR=$dir/target \
		cargo test --offline --config "patch.crates-io.libc.path='$libc'") > "$log" 2>&1; then
		grep -E '^test .* FAILED$|panicked at|^error' "$log" | head -40 || true
		tail -15 "$log"
		die "qcom-open-daemons tests failed at $commit (log $log)"
	fi
	awk '/^test result:/ { p += $4; f += $6; i += $8 }
		END { printf "ok: qcom-open-daemons tests: %d passed, %d failed, %d ignored\n", p, f, i }' "$log"
	rm -rf "$dir"
}

# MindTheGapps (GAPPS=1, #1041) from its source repository, at the commit of
# the pinned release (userspace/pins.txt), into $TREE/vendor/gapps. git checks
# the objects against the commit hash; git archive reads those objects, not a
# working tree. Without GAPPS=1 the directory is removed: device.mk adds
# Google's packages exactly when it is there.
stage_gapps() {
	local gd=$TREE/vendor/gapps url commit
	rm -rf "$gd" "$gd.partial"
	[ "$GAPPS" = 1 ] || return 0
	read -r _ url commit < <(grep '^mindthegapps ' "$MAINLINE/userspace/pins.txt") ||
		die "mindthegapps missing from userspace/pins.txt"
	[ -d "$GAPPS_SRC" ] || git init -q --bare "$GAPPS_SRC"
	git -C "$GAPPS_SRC" cat-file -e "$commit^{commit}" 2>/dev/null ||
		git -C "$GAPPS_SRC" fetch -q --depth 1 "$url" "$commit" ||
		die "can't fetch MindTheGapps $commit from $url"
	# Renamed when complete: do_build only looks if vendor/gapps is there.
	mkdir -p "$gd.partial"
	git -C "$GAPPS_SRC" archive "$commit" arm64 common overlay | tar -x -C "$gd.partial" ||
		{ rm -rf "$gd.partial"; die "can't unpack MindTheGapps $commit"; }
	echo "mindthegapps $url $commit" > "$gd.partial/VERSIONS"
	mv "$gd.partial" "$gd"
}

do_sync() {
	check_return
	[ -d "$TREE/.repo" ] || die "no source tree at $TREE (run: $0 tree)"
	check_idle
	local img=$KOUT/arch/arm64/boot/Image.gz
	local dtb=$KOUT/arch/arm64/boot/dts/qcom/sm6125-motorola-doha.dtb
	[ -f "$img" ] && [ -f "$dtb" ] || die "no kernel in $KOUT (run: ANDROID=1 mainline/build.sh config kernel)"
	check_mesa_out "$MESA_OUT"; mesa_adopted_note "$MESA_OUT"
	# The test-init kernel (built without ANDROID=1) has no binder or SELinux
	grep -qx 'CONFIG_ANDROID_BINDER_IPC_RUST=y' "$KOUT/.config" ||
		die "$KOUT is not an Android kernel (run: ANDROID=1 KOUT=$KOUT mainline/build.sh config kernel)"

	# Patch 0306 (#1091): this image has the touch firmware where that DT asks
	# for it, so an older DT would leave the phone without touch
	! grep -qa 'sm6125/motorola/doha/\(focaltech\|ds_Himax\)' "$dtb" ||
		die "the DT in $KOUT lacks patch 0306 (touch firmware-name); apply mainline/patches and rebuild the kernel"

	rsync -a --delete "$HERE/device/motorola/$DEVICE/" "$TREE/device/motorola/$DEVICE/"

	apply_patches

	local k=$TREE/device/motorola/$DEVICE-kernel
	rm -rf "$k"; mkdir -p "$k/dtbs"
	# Same kernel layout as mainline/build.sh's do_bootimg
	cat "$img" "$dtb" > "$k/Image.gz-dtb"
	cp "$dtb" "$k/dtbs/"
	local cmdline
	cmdline=$(image_cmdline "$(cat "$MAINLINE/cmdline-doha.txt")")
	cmdline+=${CMDLINE_EXTRA:+ $CMDLINE_EXTRA}
	cat > "$k/kernel.mk" <<-EOF
	# Written by doha_android mainline/android/build.sh, do not edit.
	# Kernel: $(cat "$KOUT/include/config/kernel.release") from $KOUT
	# Image.gz sha256 $(sha256sum < "$img" | cut -d' ' -f1)
	BOARD_KERNEL_CMDLINE := $cmdline
	DOHA_SELINUX := $SELINUX
	EOF

	# Camera modules (#239), from the same kernel build: one for another
	# kernel can hang the phone. doha-camera checks the build ID again.
	local cm=$KOUT/doha-camera-modules mod
	local readelf
	readelf=$(ls "$TREE"/prebuilts/clang/host/linux-x86/clang-r*/bin/llvm-readelf | tail -1) || die "no llvm-readelf in $TREE"
	[ "$("$readelf" -n "$KOUT/vmlinux" | sed -n 's/.*Build ID: //p')" = "$(cat "$cm/kernel-build-id")" ] ||
		die "$cm is not from the kernel in $KOUT (run: ANDROID=1 KOUT=$KOUT mainline/build.sh modules)"
	mkdir "$k/camera-modules"
	while read -r mod; do
		case $mod in ''|'#'*) continue ;; esac
		cp "$cm/${mod##*/}" "$k/camera-modules/"
	done < "$MAINLINE/camera/modules.txt"
	cp "$cm/kernel-build-id" "$k/camera-modules/"

	# Fingerprint modules (#130), the same way; doha-fingerprint checks the
	# build ID again.
	local fm=$KOUT/doha-fingerprint-modules
	[ "$(cat "$cm/kernel-build-id")" = "$(cat "$fm/kernel-build-id")" ] ||
		die "$fm is not from the kernel in $KOUT (run: ANDROID=1 KOUT=$KOUT mainline/build.sh kernel)"
	mkdir "$k/fingerprint-modules"
	cp "$fm/fpc1020-tee.ko" "$fm/qcom_qseecom_app.ko" "$fm/kernel-build-id" "$k/fingerprint-modules/"

	# The drivers that wait for the phone's firmware partitions (#1091), the
	# same way; doha-firmware checks the build ID again.
	local wm=$KOUT/doha-firmware-modules
	[ "$(cat "$cm/kernel-build-id")" = "$(cat "$wm/kernel-build-id")" ] ||
		die "$wm is not from the kernel in $KOUT (run: ANDROID=1 KOUT=$KOUT mainline/build.sh kernel)"
	mkdir "$k/firmware-modules"
	cp "$wm"/{ipa,venus-core,venus-dec,venus-enc,btqca,hci_uart}.ko "$wm/kernel-build-id" "$k/firmware-modules/"

	# Mesa freedreno (M5, #180): prebuilts built by mesa/build-mesa.sh
	local m=$TREE/device/motorola/$DEVICE-mesa
	rm -rf "$m"; mkdir -p "$m/lib64"
	cp "$HERE/mesa/Android.bp" "$m/"
	check_mesa_out "$MESA_OUT"; mesa_adopted_note "$MESA_OUT"	# again: the build may have run meanwhile
	cp "$MESA_OUT"/lib64/*.so "$MESA_OUT/lib64/MESA_VERSION" "$m/lib64/"

	# The open firmware files: ath10k's firmware-5.bin and cfg80211's
	# regulatory.db. The image has no copy of a file of the phone's modem,
	# bluetooth or dsp partition (#1091, docs/mainline/FIRMWARE.md): Android
	# mounts them, so a build needs no image of them. Motorola's small files
	# (touch, GPU microcode, vibrator, speaker) come straight from the vendor
	# tree (device.mk).
	local regdb
	regdb=$("$MAINLINE/firmware/fetch-regdb.sh" "$REGDB_CACHE") || die "fetch-regdb.sh failed"
	"$MAINLINE/firmware/stage-open-firmware.sh" "$TREE/device/motorola/$DEVICE-firmware" "$regdb" ||
		die "stage-open-firmware.sh failed"
	# The front camera's firmware file isn't in the vendor tree as such: the
	# regular build's camera library has it inside (docs/mainline/FIRMWARE.md)
	mkdir "$TREE/device/motorola/$DEVICE-firmware/camera"
	python3 -I "$HERE/camera/s5k2x5-fw.py" \
		"$TREE/vendor/motorola/amogus/proprietary/vendor/lib/libmmcamera_mot_s5k2x5sp.so" \
		"$TREE/device/motorola/$DEVICE-firmware/camera/s5k2x5.bin" || die "s5k2x5-fw.py failed"

	# Modem services (M7b, #184): rmtfs, tqftpserv, qrtr-lookup from
	# linux-msm, built by Soong with modem/Android.bp. The sources come
	# from the pinned commits (git archive, so a dirty clone doesn't
	# matter); their own Android.bp files are dropped for ours.
	local md=$TREE/device/motorola/$DEVICE-modem name url commit
	rm -rf "$md"; mkdir -p "$md"
	cp "$HERE"/modem/* "$md/"
	: > "$md/VERSIONS"
	while read -r name url commit; do
		case $name in qrtr|rmtfs|tqftpserv) ;; *) continue ;; esac
		[ -d "$USERSPACE_SRC/$name/.git" ] || git clone -q "$url" "$USERSPACE_SRC/$name"
		git -C "$USERSPACE_SRC/$name" cat-file -e "$commit^{commit}" 2>/dev/null ||
			git -C "$USERSPACE_SRC/$name" fetch -q origin
		git -C "$USERSPACE_SRC/$name" archive --prefix="$name/" "$commit" | tar -x -C "$md"
		rm -f "$md/$name/Android.bp"
		echo "$name $url $(git -C "$USERSPACE_SRC/$name" rev-parse "$commit^{commit}")" >> "$md/VERSIONS"
	done < "$MAINLINE/userspace/pins.txt"
	[ "$(wc -l < "$md/VERSIONS")" = 3 ] || die "qrtr, rmtfs or tqftpserv missing from userspace/pins.txt"
	# tqftpserv serves /readonly/vendor/fsg/ from the fsg mount (#222).
	patch -s -p1 -d "$md/tqftpserv" < "$HERE/modem/tqftpserv-fsg.patch" ||
		die "modem/tqftpserv-fsg.patch does not apply to the pinned tqftpserv"

	# Sensors (#225, S3): hexagonrpcd from linux-msm/hexagonrpc at its
	# pinned commit, with our ssc-list and ssc-stream, in
	# device/motorola/$DEVICE-sensors (sensors/Android.bp; hexagonrpc's
	# own Android.bp files are dropped, as for the modem sources).
	local sd=$TREE/device/motorola/$DEVICE-sensors hrurl hrcommit
	read -r _ hrurl hrcommit < <(grep '^hexagonrpc ' "$MAINLINE/userspace/pins.txt") ||
		die "hexagonrpc missing from userspace/pins.txt"
	[ -d "$USERSPACE_SRC/hexagonrpc/.git" ] || git clone -q "$hrurl" "$USERSPACE_SRC/hexagonrpc"
	git -C "$USERSPACE_SRC/hexagonrpc" cat-file -e "$hrcommit^{commit}" 2>/dev/null ||
		git -C "$USERSPACE_SRC/hexagonrpc" fetch -q origin
	rm -rf "$sd"; mkdir -p "$sd"
	cp "$HERE"/sensors/* "$MAINLINE/sensors/ssc-list.c" "$MAINLINE/sensors/ssc-stream.c" \
		"$MAINLINE/sensors/ssc-common.h" "$sd/"
	git -C "$USERSPACE_SRC/hexagonrpc" archive --prefix=hexagonrpc/ "$hrcommit" | tar -x -C "$sd"
	find "$sd/hexagonrpc" -name Android.bp -delete
	echo "hexagonrpc $hrurl $(git -C "$USERSPACE_SRC/hexagonrpc" rev-parse "$hrcommit^{commit}")" > "$sd/VERSIONS"

	# Clean-room radio HAL (#222): qcom-open-daemons at its pinned commit
	# (git archive of tracked files) in vendor/open/qcom-daemons, where the
	# base tree's (older, no .git) copy already is: a second copy would
	# define every module twice. Soong sees it through that path.
	local od=$TREE/vendor/open/qcom-daemons odurl odcommit
	read -r _ odurl odcommit < <(grep '^qcom-open-daemons ' "$MAINLINE/userspace/pins.txt") ||
		die "qcom-open-daemons missing from userspace/pins.txt"
	[ -d "$USERSPACE_SRC/qcom-open-daemons/.git" ] || git clone -q "$odurl" "$USERSPACE_SRC/qcom-open-daemons"
	git -C "$USERSPACE_SRC/qcom-open-daemons" cat-file -e "$odcommit^{commit}" 2>/dev/null ||
		git -C "$USERSPACE_SRC/qcom-open-daemons" fetch -q origin
	rm -rf "$od"; mkdir -p "$od"
	git -C "$USERSPACE_SRC/qcom-open-daemons" archive "$odcommit" | tar -x -C "$od"
	# With ALLOW_MISSING_DEPENDENCIES Soong would leave the Gatekeeper HAL out
	# without a word, and no PIN could be checked (#130)
	local need
	for need in gatekeeper-tz tz-listenerd fingerprint-hal; do
		[ -f "$od/daemons/$need/Android.bp" ] ||
			die "qcom-open-daemons at $odcommit has no daemons/$need: move the pin in userspace/pins.txt"
	done
	test_qcom_daemons "$odcommit"
	# netmgrd's Android.bp uses a property this Soong doesn't know; the
	# mainline product doesn't build it.
	rm -rf "$od/daemons/netmgrd"
	echo "qcom-open-daemons $odurl $(git -C "$USERSPACE_SRC/qcom-open-daemons" rev-parse "$odcommit^{commit}")" > "$od/VERSIONS"

	# Camera HAL (#239): raspberry-vanilla's libcamera at its pinned commit
	# with camera/patches, in device/motorola/$DEVICE-camera.
	local cd=$TREE/device/motorola/$DEVICE-camera lcurl lccommit p
	read -r _ lcurl lccommit < <(grep '^libcamera ' "$MAINLINE/userspace/pins.txt") ||
		die "libcamera missing from userspace/pins.txt"
	[ -d "$USERSPACE_SRC/libcamera/.git" ] || git clone -q "$lcurl" "$USERSPACE_SRC/libcamera"
	git -C "$USERSPACE_SRC/libcamera" cat-file -e "$lccommit^{commit}" 2>/dev/null ||
		git -C "$USERSPACE_SRC/libcamera" fetch -q origin
	rm -rf "$cd"; mkdir -p "$cd"
	git -C "$USERSPACE_SRC/libcamera" archive "$lccommit" | tar -x -C "$cd"
	# Their key for signing IPA modules, which we don't use
	rm "$cd/meson_generated/src/ipa-priv-key.pem"
	# git apply, as the patches rename files; a repository of its own around
	# it would make it skip them.
	for p in "$HERE"/camera/patches/*.patch; do
		(cd "$cd" && GIT_CEILING_DIRECTORIES=$TREE/device/motorola GIT_DIR=/nonexistent git apply --whitespace=nowarn "$p") ||
			die "$p does not apply to the pinned libcamera"
	done
	echo "libcamera $lcurl $(git -C "$USERSPACE_SRC/libcamera" rev-parse "$lccommit^{commit}")" > "$cd/VERSIONS"

	stage_gapps

	# Test builds only: trust an adb key (doha_android#64). The copy in
	# out/ outlives its rule, so an unkeyed build must delete it.
	rm -rf "$TREE/vendor/extra"
	rm -f "$TREE/out/target/product/$DEVICE/product/etc/security/adb_keys" \
		"$TREE/out/target/product/$DEVICE/product/etc/init/doha-adbroot.rc"
	# The same in recovery, which is in the boot image (#1080). Its /adb_keys
	# is a link to /product/etc/security/adb_keys; /product is a real directory
	# there (on 4.14 it is a link into /system).
	local rout=$TREE/out/target/product/$DEVICE/recovery/root
	rm -f "$rout/product/etc/security/adb_keys" "$rout/system/etc/init/doha-recovery-test.rc"
	# Same for the bring-up helpers that moved into test/ (#231): the old
	# rc files must go in every build (they would define the services a
	# second time), the test package's files in an unkeyed one.
	local pout=$TREE/out/target/product/$DEVICE/vendor
	rm -f "$pout/etc/init/doha-adbwifi.rc" "$pout/etc/init/doha-usb-boot.rc"
	# And for AOSP's Gatekeeper APEX, which the device's own service replaces
	# (#130): with both in the image, two services would claim the same HAL.
	rm -rf "$pout/apex/com.android.hardware.gatekeeper.nonsecure.apex" \
		"$TREE/out/target/product/$DEVICE/apex/com.android.hardware.gatekeeper.nonsecure"
	if [ -z "${ADB_KEY:-}" ]; then
		rm -f "$pout/bin/doha_timeout.sh" "$pout/bin/doha_return.sh" \
			"$pout/bin/doha-adbwifi.sh" "$pout/bin/doha-usb-dmesg.sh" \
			"$pout/bin/doha_slot.sh" "$pout/bin/doha_slot_count.sh" \
			"$pout/bin/doha_usb_unbind_test.sh" \
			"$pout/bin/doha_bootlog.sh" "$pout/bin/doha_stayon.sh" \
			"$pout/etc/init/doha-test.rc"
	fi
	if [ -n "${ADB_KEY:-}" ]; then
		case $(cat "$ADB_KEY") in QAAAA*) ;; *) die "ADB_KEY must be an adbkey.pub" ;; esac
		mkdir -p "$TREE/vendor/extra"
		cp "$ADB_KEY" "$TREE/vendor/extra/adb_keys"
		cat > "$TREE/vendor/extra/product.mk" <<-'EOF'
		# Written by doha_android mainline/android/build.sh (ADB_KEY set).
		PRODUCT_COPY_FILES += \
		    vendor/extra/adb_keys:$(TARGET_COPY_OUT_PRODUCT)/etc/security/adb_keys \
		    vendor/extra/adb_keys:$(TARGET_COPY_OUT_RECOVERY)/root/product/etc/security/adb_keys \
		    vendor/extra/doha-adbroot.rc:$(TARGET_COPY_OUT_PRODUCT)/etc/init/doha-adbroot.rc
		PRODUCT_SYSTEM_DEFAULT_PROPERTIES += persist.sys.usb.config=adb
		# The bring-up helpers (timer, return, adb over Wi-Fi, stay-on, USB
		# log copy) are test-only (#231): a release image has none.
		$(call inherit-product, device/motorola/amogus_doha_mainline/device-test.mk)
		# Test hooks such as doha-audio-init's test_cap_fail (#194): ro.debuggable
		# is 0 in every build, so it can't tell a test build.
		PRODUCT_VENDOR_PROPERTIES += ro.vendor.doha.adbkey_build=1
		EOF
		# LineageOS's adb_root service only lets `adb root` through when
		# /data/adbroot/enabled holds 1 (the developer-options switch),
		# and every test boot starts from an erased /data (M2, #172).
		cat > "$TREE/vendor/extra/doha-adbroot.rc" <<-'EOF'
		# Written by doha_android mainline/android/build.sh (ADB_KEY set):
		# test builds allow `adb root` on a fresh /data.
		on post-fs-data
		    mkdir /data/adbroot 0700 root root
		    write /data/adbroot/enabled 1
		EOF
	fi
	echo "ok: sync ($(cat "$KOUT/include/config/kernel.release"), Mesa $(cat "$m/lib64/MESA_VERSION"))"
	[ "$GAPPS" = 0 ] || echo "with Google apps (GAPPS=1): the images must never be published"
}

do_build() {
	check_return
	[ -d "$TREE/device/motorola/$DEVICE" ] || die "device tree not in $TREE (run: $0 sync)"
	check_idle
	check_disk "$OUTDIR" "$TREE"
	[ ! -e "$OUTDIR/$NAME" ] || die "$OUTDIR/$NAME exists; pick another NAME"
	[ ! -e "$OUTDIR/.$NAME.partial" ] ||
		die "$OUTDIR/.$NAME.partial is left over from an interrupted build of this NAME; check it, remove it by hand, or pick another NAME"
	# The key is set up by sync; the build must be marked the same way.
	local base=${NAME%-gapps}
	if [ -e "$TREE/vendor/gapps" ]; then
		[ "$GAPPS" = 1 ] || die "the tree has Google apps (vendor/gapps): set GAPPS=1, or run sync without it"
	else
		[ "$GAPPS" = 0 ] || die "GAPPS=1 but the tree has no vendor/gapps: run sync with GAPPS=1"
	fi
	if [ -e "$TREE/vendor/extra/adb_keys" ]; then
		case $base in *-adbkey) ;; *) die "the tree has an adb key (vendor/extra): set ADB_KEY, or run sync without it" ;; esac
	else
		case $base in *-adbkey) die "NAME ends in -adbkey but the tree has no adb key" ;; esac
	fi
	# SELINUX is set up by sync too. A tree from before #231 has no line.
	local synced
	synced=$(sed -n 's/^DOHA_SELINUX := //p' "$TREE/device/motorola/$DEVICE-kernel/kernel.mk") ||
		die "no kernel.mk in the tree: run sync first"
	[ "${synced:-permissive}" = "$SELINUX" ] ||
		die "the tree was synced with SELINUX=${synced:-permissive}, not $SELINUX: run sync again"
	local bn=
	case $base in *-adbkey) bn=adbkey.$(date +%s) ;; esac
	docker rm "$CONTAINER" >/dev/null 2>&1 || true
	# Images go to a hidden .partial dir and get their final name only after
	# a complete build, so a Ctrl-C or a full disk never leaves a half image
	# under $NAME. The trap removes only this run's own .partial dir; after a
	# kill -9 it stays, and the next run of the NAME says so.
	local partial=$OUTDIR/.$NAME.partial
	mkdir -p "$CCACHE" "$LOGDIR" "$OUTDIR"
	mkdir "$partial"
	trap '[ -z "${partial:-}" ] || rm -rf "${OUTDIR:?}/.${NAME:?}.partial"' EXIT
	trap 'exit 130' INT TERM HUP
	local log=$LOGDIR/$NAME-android.log
	echo "building in container $CONTAINER, log $log"
	if ! docker run --rm --name "$CONTAINER" --user "$(id -u):$(id -g)" \
		-e CCACHE_DIR=/ccache -e HOME=/tmp -e DEVICE="$DEVICE" -e DOHA_SELINUX="$SELINUX" \
		-e DOHA_NO_RETURN="${SELINUX_NO_RETURN:-}" -e DOHA_GAPPS="$GAPPS" \
		${bn:+-e BUILD_NUMBER="$bn"} \
		-v "$TREE":/src \
		-v "$CCACHE":/ccache \
		-v "$HERE/container-build.sh":/container-build.sh:ro \
		-v "$partial":/images \
		--entrypoint /bin/bash \
		lineageos4microg/docker-lineage-cicd:latest /container-build.sh \
		> "$log" 2>&1; then
		grep -E 'FAILED:|error:|Error' "$log" | tail -20
		tail -15 "$log"
		die "build failed (log $log)"
	fi
	tail -12 "$log"
	(cd "$partial" && sha256sum ./*.img > SHA256SUMS)
	[ "$GAPPS" = 0 ] || echo "Contains Google's apps (MindTheGapps). Private: never publish or pass on these images." \
		> "$partial/DO-NOT-PUBLISH.txt"
	mv "$partial" "$OUTDIR/$NAME"
	partial=
	echo "ok: images in $OUTDIR/$NAME"
}

case ${1:-all} in
tree) do_tree ;;
sync) do_sync ;;
build) do_build ;;
all) do_tree; do_sync; do_build ;;
*) echo "usage: $0 [tree|sync|build|all]"; exit 2 ;;
esac
