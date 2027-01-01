#!/bin/bash
# Build the doha (Moto G8 Plus) mainline kernel and boot images.
# Forgejo #87, docs/mainline/FIRST-BOOT.md (boot 1), docs/mainline/BOOT2.md,
# docs/mainline/INTERCONNECT.md (boot 3), docs/mainline/BOOT4.md (boot 4),
# docs/mainline/BOOT5.md (boot 5).
#
# Usage: mainline/build.sh [config|kernel|camera|panels|initramfs|bootimg|all]
#
# camera rebuilds only the camera modules, for an image whose kernel came
# from this KOUT: "kernel" would link a new kernel that they no longer match.
#
# NAME picks the image: $OUTDIR/$NAME.img, with its intermediate files in
# $OUTDIR/$NAME/. The default is boot-mainline-7: boot 6 (boot 5 plus the
# fixes that get past Motorola's bootloader, docs/mainline/BOOT6.md) with
# its small errors fixed (#157, built and tested as boot6-157).
# The names of boots 1-6 (boot-mainline, boot-mainline-2 ... -6) are
# refused, so those images and their intermediate files are left alone.
#
# initramfs runs mainline/firmware/stage-firmware.sh into $FWDIR (blobs
# from the vendor tree and the phone's modem partition backup, never in
# git) and adds them to the cpio. NO_FIRMWARE=1 builds without them; the
# stage script's own variables (FW_DSP, MODEM_IMG, ...) pass through.
# With the modem (FW_MODEM=1, the default) it also builds rmtfs,
# tqftpserv and qrtr-lookup (mainline/userspace/build-userspace.sh, in
# $KOUT/doha-userspace) and adds them to /bin; the ramdisk then holds the
# test unit's EFS copies (IMEI): never publish such an image
# (docs/mainline/MODEM.md). With the sensors (FW_SENSORS=1, default with
# FW_DSP=1) it adds hexagonrpcd, ssc-list, ssc-stream and qrtr-lookup, and the
# ramdisk holds the test unit's sensor registry (docs/mainline/SENSORS.md).
# Unless NO_FIRMWARE=1 it also adds tinymix, tinyplay, tinycap,
# tinypcminfo and a quiet test tone (userspace/tone.py) for the init's
# speaker test (docs/mainline/AUDIO.md).
# bootimg also writes $NAME-fb.img: the same kernel with msm.modeset=0,
# i.e. no DRM driver and the bootloader framebuffer as console.
#
# SESSION=1 builds the ramdisk of the borrowed Himax phone's session image
# (#237, docs/mainline/HIMAX-TEST-PLAN.md, "Session image himax-6a"): /init is
# initramfs/himax-session.c, which waits for commands from
# mainline/android/himax-check.sh --session. It adds the camera sensor modules
# and a quieter tone, leaves the CDSP out, and keeps the ADSP's firmware in
# /lib/firmware-dsp, so that the DSP starts only for the sound step. It needs
# EXTRA_FRAGMENTS=himax-session, FW_DSP=1 FW_SENSORS=0 FW_MODEM=0 FW_BT=0,
# and its own KOUT. The -fb image makes no sense for it and is not made.
#
# ANDROID=1 also merges config-android.fragment (what Android's userspace
# needs, M1 #170) for the kernel that mainline/android/build.sh packs; use
# its own KOUT (~/android/doha-mainline-kernel-out-m1). Without it the
# kernel is the test-init one, as for boots 1-7.
#
# Stale-config guard (#363): an out dir keeps the choices of the first
# "config" (olddefconfig never re-applies fragments), so a branch with new
# fragment symbols built in an old KOUT silently lacks them. "config"
# therefore verifies that every fragment value is in .config (value
# mismatch: FAILED; symbol the kernel doesn't know: warning) and writes
# $KOUT/.doha-config-stamp (kernel version, git HEAD of KSRC, sha256 of
# the fragments, ANDROID). kernel, camera, panels, headers and the build
# part of "all" refuse to run when the stamp is missing or differs: rerun
# "config", or FORCE=1 to build anyway (also turns config's mismatches
# into warnings). EXTRA_FRAGMENTS="a b" (paths or bare names, as in #364) appends fragments after the
# standard ones, e.g. "scs" / "scs cfi-permissive" merge config-scs.fragment /
# config-cfi-permissive.fragment, "scs cfi" the enforcing config-cfi.fragment;
# "cfi" with "cfi-permissive" exits 2. ANDROID=1 with EXTRA_FRAGMENTS unset
# defaults to "scs cfi" (enforcing, #364); build without it with NO_CFI=1 or
# EXTRA_FRAGMENTS= (empty). An older KOUT goes stale: rerun "config".
# (Hardening test builds: docs/mainline/HARDENING.md; use a separate KOUT and
# NAME per variant.)
# W=1 build.sh kernel|camera|panels builds with extra warnings (also W=2, 3);
# the panels step always uses at least W=1. After a kernel/camera step the
# "doha warnings" are those in files that mainline/patches/ touch (not only
# paths containing "doha").
# "selftest" checks the guard on a fake out dir (no kernel).
#
# Needs: the mainline checkout with mainline/patches applied
# (KSRC), and an AOSP tree for clang, flex/bison, mkbootimg (AOSP); with
# ANDROID=1 also its rustc 1.91.1 and bindgen (RUSTC, BINDGEN).
# Logs go to $LOGDIR; only tails are printed.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
KSRC=${KSRC:-$HOME/android/doha-mainline-kernel}
KOUT=${KOUT:-$HOME/android/doha-mainline-kernel-out}
AOSP=${AOSP:-$HOME/android/doha-24.0}
OUTDIR=${OUTDIR:-$HOME/doha/mainline}
LOGDIR=${LOGDIR:-$OUTDIR/logs}
NAME=${NAME:-boot-mainline-7}
FWDIR=${FWDIR:-$KOUT/doha-firmware}
case $NAME in boot-mainline|boot-mainline-2|boot-mainline-3|boot-mainline-4|boot-mainline-5|boot-mainline-6)
	echo "refusing to overwrite an earlier boot image (NAME=$NAME)"; exit 1 ;;
esac
# Appended to cmdline-doha.txt. separate_gpu_kms=1: the display does not
# wait for (or fail with) the GPU.
CMDLINE_EXTRA=${CMDLINE_EXTRA-msm.separate_gpu_kms=1}
RAMDISK=initramfs-doha.cpio.xz
INIT_C=init.c
if [ "${SESSION:-0}" = 1 ]; then
	[ "${FW_DSP:-1}${FW_SENSORS:-1}${FW_MODEM:-1}${FW_BT:-1}${ANDROID:-0}" = 10000 ] ||
		{ echo "SESSION=1 needs FW_DSP=1 FW_SENSORS=0 FW_MODEM=0 FW_BT=0 and no ANDROID=1"; exit 1; }
	INIT_C=himax-session.c
	# The eMMC driver stays off, so the phone's storage can't be reached at
	# all; the restart after 25 minutes; room for the whole log in RAM.
	CMDLINE_EXTRA="$CMDLINE_EXTRA initcall_blacklist=sdhci_msm_driver_init doha.himax6=1500 log_buf_len=4M himax_hx83112a.dyndbg=+p focaltech_ft8719.dyndbg=+p"
fi
CLANG=${CLANG:-$AOSP/prebuilts/clang/host/linux-x86/clang-r596125}
BT=$AOSP/prebuilts/build-tools
# Binder is Rust-only in 7.4 (config-android.fragment): rustc >= 1.85 with
# rust-src and bindgen >= 0.71.1, both from the AOSP tree.
RUSTC=${RUSTC:-$AOSP/prebuilts/rust-toolchain/linux-x86/1.91.1/bin/rustc}
BINDGEN=${BINDGEN:-$AOSP/prebuilts/clang-tools/linux-x86/bin/bindgen}
FRAGMENTS=("$HERE/config-doha.fragment")
[ "${ANDROID:-0}" = 1 ] && FRAGMENTS+=("$HERE/config-android.fragment")
# Extras (#364; default for ANDROID=1 below), merged last so they win over the fragments above.
# Space-separated paths or bare names: EXTRA_FRAGMENTS="scs" adds
# config-scs.fragment, "scs cfi-permissive" both. Unset = no extras, except ANDROID=1 (see below).
# cfi (enforcing) and cfi-permissive set CONFIG_CFI_PERMISSIVE to opposite
# values; the later fragment would silently win, so refuse the pair (#364).
# Names are matched on the resolved file name, so paths count too.
check_extra_fragments() { # fragment names or paths
	local f b cfi=0 perm=0
	for f in "$@"; do
		b=${f##*/}; b=${b#config-}; b=${b%.fragment}
		[ "$b" = cfi ] && cfi=1
		[ "$b" = cfi-permissive ] && perm=1
	done
	if [ $cfi = 1 ] && [ $perm = 1 ]; then
		echo "EXTRA_FRAGMENTS: cfi and cfi-permissive conflict (enforcing vs permissive CFI): pick one"
		return 2
	fi
}
# Android test images default to "scs cfi" (enforcing kCFI + shadow call
# stack, #364: p1229-cfi ran ~1340 s clean). Opt out with NO_CFI=1 or an
# explicitly empty EXTRA_FRAGMENTS=; any other value replaces the default.
# Non-Android builds keep "no extras".
default_extra_fragments() { # prints the fragments to merge
	if [ -n "${EXTRA_FRAGMENTS+x}" ]; then echo "$EXTRA_FRAGMENTS"
	elif [ "${ANDROID:-0}" = 1 ] && [ "${NO_CFI:-0}" != 1 ]; then echo "scs cfi"
	fi
}
EXTRA_FRAGMENTS=$(default_extra_fragments)
check_extra_fragments ${EXTRA_FRAGMENTS:-} || exit 2
for f in ${EXTRA_FRAGMENTS:-}; do
	[ -f "$f" ] || f="$HERE/config-$f.fragment"
	[ -f "$f" ] || { echo "no such fragment: $f"; exit 1; }
	FRAGMENTS+=("$f")
done

export PATH=$CLANG/bin:$BT/linux-x86/bin:$PATH
export BISON_PKGDATADIR=$BT/common/bison
export M4=$BT/linux-x86/bin/m4
MAKE=(make -C "$KSRC" O="$KOUT" ARCH=arm64 LLVM=1 RUSTC="$RUSTC" BINDGEN="$BINDGEN" -j"$(nproc)")
# W=1 (or 2, 3, 1e...) as an environment variable is ignored by kbuild: it only
# reads W from the make command line (KBUILD_EXTRA_WARN from either). So
# pass it on the command line: "W=1 build.sh kernel" gives the extra warnings
# (#87: p1223d/p1223e "W=1" builds had none).
[ -n "${W:-}" ] && MAKE+=(W="$W")

if [ "${1:-}" = selftest ]; then
	ST=$(mktemp -d); trap 'rm -rf "$ST"' EXIT
	KSRC=$ST/ksrc KOUT=$ST/out OUTDIR=$ST/o LOGDIR=$ST/o/logs
fi
mkdir -p "$KOUT" "$OUTDIR" "$LOGDIR"
STAMP=$KOUT/.doha-config-stamp

run() { # name, command...
	local name=$1; shift
	if ! "$@" > "$LOGDIR/$name.log" 2>&1; then
		tail -30 "$LOGDIR/$name.log"
		echo "FAILED: $name (log $LOGDIR/$name.log)"
		exit 1
	fi
	echo "ok: $name"
}

# --- stale-config guard (#363) ---
stamp_content() {
	local mk=$KSRC/Makefile ver head
	ver=$(sed -nE 's/^(VERSION|PATCHLEVEL|SUBLEVEL|EXTRAVERSION) *= *//p' "$mk" 2>/dev/null | tr -d '\n ' || true)
	head=$(git -C "$KSRC" rev-parse HEAD 2>/dev/null || echo nogit)
	echo "kernel=$ver"
	echo "head=$head"
	echo "fragments=$(cat "${FRAGMENTS[@]}" | sha256sum | cut -d' ' -f1)"
	echo "android=${ANDROID:-0}"
}

stamp_write() { stamp_content > "$STAMP"; }

# Refuse to build from an out dir whose config doesn't match this tree
# and these fragments.
stamp_check() {
	if [ "${FORCE:-0}" = 1 ]; then echo "warning: FORCE=1, config stamp not checked"; return 0; fi
	if [ ! -f "$STAMP" ]; then
		echo "FAILED: $KOUT has no config stamp (never configured with this build.sh, or config failed)."
		echo "  Fix: rerun '${ANDROID:+ANDROID=$ANDROID }$0 config', or FORCE=1 to build anyway."
		return 1
	fi
	local cur; cur=$(stamp_content)
	if [ "$cur" != "$(cat "$STAMP")" ]; then
		echo "FAILED: $KOUT was configured for something else than this tree/fragments/ANDROID flag:"
		diff <(cat "$STAMP") <(echo "$cur") | sed -n 's/^[<>] /  /p;' | sed 's/^/  stamp-vs-now: /' || true
		echo "  Fix: rerun '$0 config' (same ANDROID/EXTRA_FRAGMENTS), or FORCE=1 to build anyway."
		return 1
	fi
}

# Every fragment line must be in .config with its value. Last fragment
# wins, as in merge_config.sh; "# CONFIG_X is not set" = n. Returns 1 on a
# value mismatch; a symbol the kernel doesn't have is only a warning.
verify_config() {
	local cfg=$KOUT/.config bad=0 l sym val
	while IFS= read -r l; do
		sym=${l%%=*}; val=${l#*=}
		if [ "$val" = n ]; then
			if grep -q "^$sym=" "$cfg"; then echo "config: $sym still set"; bad=1; fi
		elif grep -qx "$sym=$val" "$cfg"; then :
		elif ! grep -q "^$sym=\|^# $sym is not set" "$cfg"; then
			echo "config: warning: $sym is not known to this kernel (wanted $l)"
		else
			echo "config: wanted $l, got: $(grep "^$sym=\|^# $sym " "$cfg")"; bad=1
		fi
	done < <(cat "${FRAGMENTS[@]}" | sed -E 's/^# (CONFIG_[A-Za-z0-9_]+) is not set$/\1=n/' | grep -E '^CONFIG_' | tac | awk -F= '!seen[$1]++')
	if [ $bad = 1 ]; then
		if [ "${FORCE:-0}" = 1 ]; then echo "warning: FORCE=1, config mismatches ignored"; return 0; fi
		echo "FAILED: .config differs from the fragments (listed above)"
		return 1
	fi
}

# Warning lines of a build log that are in a file one of our patches touches
# (the "+++ b/<path>" lines of mainline/patches/*.patch).
doha_warnings() { # log
	local files
	files=$(mktemp)
	grep -h '^+++ b/' "$HERE"/patches/*.patch 2>/dev/null | sed 's#^+++ b/##' | sort -u > "$files"
	grep -n 'warning:' "$1" | grep -F -f "$files" || echo "no warnings in files our patches touch"
	rm -f "$files"
}

do_selftest() {
	local n=0 fail=0 rc
	t() { # name, expected rc (0/1), command...
		local name=$1 want=$2; shift 2
		rc=0; ( "$@" ) > "$ST/out.txt" 2>&1 || rc=$?
		n=$((n+1))
		if [ "$rc" != "$want" ]; then
			echo "FAIL: $name (rc $rc, want $want)"; sed 's/^/    /' "$ST/out.txt"; fail=$((fail+1))
		else echo "ok: $name"; fi
	}
	mkdir -p "$KSRC"
	printf 'VERSION = 7\nPATCHLEVEL = 4\nSUBLEVEL = 0\nEXTRAVERSION = -rc1\n' > "$KSRC/Makefile"
	git -C "$KSRC" init -q && git -C "$KSRC" add Makefile &&
		git -C "$KSRC" -c user.name=t -c user.email=t@t commit -qm init
	printf 'CONFIG_A=y\nCONFIG_B=m\n# CONFIG_C is not set\n' > "$ST/f1"
	printf 'CONFIG_D=y\n' > "$ST/f2"
	FRAGMENTS=("$ST/f1")
	printf 'CONFIG_A=y\nCONFIG_B=m\n# CONFIG_C is not set\n' > "$KOUT/.config"
	t "verify ok" 0 verify_config
	t "no stamp refused" 1 stamp_check
	stamp_write
	t "fresh stamp passes" 0 stamp_check
	( FORCE=1; rm "$STAMP"; stamp_check ) > "$ST/out.txt" 2>&1 && echo "ok: FORCE=1 skips stamp" || { echo "FAIL: FORCE=1 skips stamp"; fail=$((fail+1)); }
	stamp_write
	printf 'CONFIG_A=y\nCONFIG_B=y\n# CONFIG_C is not set\n' > "$KOUT/.config"
	t "value mismatch (B=m wanted, =y)" 1 verify_config
	printf 'CONFIG_A=y\nCONFIG_B=m\nCONFIG_C=y\n' > "$KOUT/.config"
	t "n wanted but set" 1 verify_config
	( FORCE=1; verify_config ) > "$ST/out.txt" 2>&1 && echo "ok: FORCE=1 verify" || { echo "FAIL: FORCE=1 verify"; fail=$((fail+1)); }
	printf 'CONFIG_A=y\nCONFIG_B=m\n' > "$KOUT/.config"
	printf '\nCONFIG_UNKNOWN=y\n' >> "$ST/f1"
	t "unknown symbol only warns" 0 verify_config
	grep -q 'warning.*CONFIG_UNKNOWN' "$ST/out.txt" || { echo "FAIL: no warning text"; fail=$((fail+1)); }
	t "fragment changed -> stale" 1 stamp_check
	stamp_write
	t "restamped" 0 stamp_check
	FRAGMENTS+=("$ST/f2")
	t "extra fragment -> stale" 1 stamp_check
	FRAGMENTS=("$ST/f1")
	t "back to same fragments" 0 stamp_check
	FRAGMENTS+=("$HERE/config-scs.fragment")
	t "EXTRA_FRAGMENTS=scs -> stale" 1 stamp_check
	FRAGMENTS=("$ST/f1")
	( ANDROID=1; stamp_check ) > "$ST/out.txt" 2>&1 && { echo "FAIL: ANDROID flag change"; fail=$((fail+1)); } || echo "ok: ANDROID flag change -> stale"
	printf 'x\n' > "$KSRC/x"; git -C "$KSRC" add x; git -C "$KSRC" -c user.name=t -c user.email=t@t commit -qm two
	t "kernel git HEAD changed -> stale" 1 stamp_check
	stamp_write
	sed -i 's/PATCHLEVEL = 4/PATCHLEVEL = 5/' "$KSRC/Makefile"
	t "kernel version changed -> stale" 1 stamp_check
	local pf; pf=$(grep -h '^+++ b/' "$HERE"/patches/*.patch | sed -n '1s#^+++ b/##p')
	printf '%s/%s:1:2: warning: x [-Wy]\nother/file.c:3:4: warning: z\n' "$KSRC" "$pf" > "$ST/log"
	[ "$(doha_warnings "$ST/log" | grep -c 'warning:')" = 1 ] && echo "ok: doha_warnings filter" || { echo "FAIL: doha_warnings filter"; fail=$((fail+1)); }
	t "EXTRA_FRAGMENTS cfi + cfi-permissive refused" 2 check_extra_fragments scs cfi cfi-permissive
	t "EXTRA_FRAGMENTS cfi-permissive + paths refused" 2 check_extra_fragments "$HERE/config-cfi.fragment" cfi-permissive
	t "EXTRA_FRAGMENTS scs cfi ok" 0 check_extra_fragments scs cfi
	t "EXTRA_FRAGMENTS scs cfi-permissive ok" 0 check_extra_fragments scs cfi-permissive
	dx() { ( unset EXTRA_FRAGMENTS NO_CFI ANDROID; eval "$1"; default_extra_fragments ); }
	[ "$(dx 'ANDROID=1')" = "scs cfi" ] && echo "ok: ANDROID=1 defaults to scs cfi" || { echo "FAIL: ANDROID=1 default"; fail=$((fail+1)); }
	[ -z "$(dx ':')" ] && echo "ok: non-Android has no default extras" || { echo "FAIL: non-Android default"; fail=$((fail+1)); }
	[ -z "$(dx 'ANDROID=1 NO_CFI=1')" ] && echo "ok: NO_CFI=1 opts out" || { echo "FAIL: NO_CFI=1"; fail=$((fail+1)); }
	[ -z "$(dx 'ANDROID=1 EXTRA_FRAGMENTS=')" ] && echo "ok: EXTRA_FRAGMENTS= opts out" || { echo "FAIL: empty EXTRA_FRAGMENTS"; fail=$((fail+1)); }
	[ "$(dx 'ANDROID=1 EXTRA_FRAGMENTS=scs')" = scs ] && echo "ok: EXTRA_FRAGMENTS=scs replaces default" || { echo "FAIL: EXTRA_FRAGMENTS=scs"; fail=$((fail+1)); }
	[ $fail = 0 ] && echo "selftest: all passed" || { echo "selftest: $fail FAILED"; exit 1; }
}

do_config() {
	run defconfig "${MAKE[@]}" defconfig
	run merge env -C "$KOUT" "$KSRC/scripts/kconfig/merge_config.sh" -m \
		-O "$KOUT" "$KOUT/.config" "${FRAGMENTS[@]}"
	run olddefconfig "${MAKE[@]}" olddefconfig
	rm -f "$STAMP"
	verify_config || exit 1
	# Without rustc/bindgen olddefconfig silently drops RUST and with it
	# binder; Android can't boot without it, so stop here.
	if [ "${ANDROID:-0}" = 1 ] && ! grep -qx 'CONFIG_ANDROID_BINDER_IPC_RUST=y' "$KOUT/.config"; then
		echo "FAILED: no Rust binder in .config (RUSTC=$RUSTC BINDGEN=$BINDGEN)"
		exit 1
	fi
	stamp_write
	echo "ok: config stamp $STAMP"
}

do_kernel() {
	run kernel "${MAKE[@]}" Image.gz qcom/sm6125-motorola-doha.dtb
	doha_warnings "$LOGDIR/kernel.log"
	# The PMI632 charger is a module (#153): the init loads it in
	# doha.chgtest runs, after its register dump. A single-module build
	# needs vmlinux, so after the kernel.
	if grep -qx 'CONFIG_CHARGER_QCOM_PMI632=m' "$KOUT/.config"; then
		run module "${MAKE[@]}" drivers/power/supply/qcom_pmi632_charger.ko
	fi
	# The fingerprint pair (#130), which doha-fingerprint loads on phones with
	# the FPC sensor.
	local mods=()
	! grep -qx 'CONFIG_FPC1020_TEE=m' "$KOUT/.config" || mods+=(drivers/misc/fpc1020-tee.ko)
	! grep -qx 'CONFIG_QCOM_QSEECOM_APP=m' "$KOUT/.config" || mods+=(drivers/firmware/qcom/qcom_qseecom_app.ko)
	[ ${#mods[@]} = 0 ] || image_modules fingerprint "${mods[@]}"
	# The drivers that ask for firmware when they start (#1091), which
	# doha-firmware loads once the phone's firmware partitions are mounted.
	# Modules in the Android kernel only (config-android.fragment).
	mods=()
	! grep -qx 'CONFIG_QCOM_IPA=m' "$KOUT/.config" || mods+=(drivers/net/ipa/ipa.ko)
	! grep -qx 'CONFIG_VIDEO_QCOM_VENUS=m' "$KOUT/.config" || mods+=(drivers/media/platform/qcom/venus/venus-{core,dec,enc}.ko)
	! grep -qx 'CONFIG_BT_HCIUART=m' "$KOUT/.config" || mods+=(drivers/bluetooth/{btqca,hci_uart}.ko)
	[ ${#mods[@]} = 0 ] || image_modules firmware "${mods[@]}"
	if grep -qx 'CONFIG_QCOM_MOTOROLA_DOHA_CAMERA=m' "$KOUT/.config"; then
		do_camera
	fi
}

# Builds modules for the Android image into $KOUT/doha-NAME-modules: stripped,
# with the kernel's build ID, for android/build.sh.
image_modules() { # NAME MODULE...
	local m name=$1 out=$KOUT/doha-$1-modules; shift
	run "$name-modules" "${MAKE[@]}" "$@"
	doha_warnings "$LOGDIR/$name-modules.log"
	rm -rf "$out"
	mkdir -p "$out"
	for m in "$@"; do
		"$CLANG/bin/llvm-strip" --strip-debug -o "$out/${m##*/}" "$KOUT/$m"
	done
	"$CLANG/bin/llvm-readelf" -n "$KOUT/vmlinux" | sed -n 's/.*Build ID: //p' > "$out/kernel-build-id"
	[ -s "$out/kernel-build-id" ] || { echo "FAILED: no build ID in $KOUT/vmlinux"; exit 1; }
	echo "$name modules in $out"
}

# The camera (#239) is modules only, pushed to the phone by hand and
# loaded by mainline/camera/camera-phone.sh; no image has them. The kernel's
# build ID goes with them, so that camera-host.sh can tell whether they fit:
# the release string is the same for every build.
do_camera() {
	local m mods out=$KOUT/doha-camera-modules
	mapfile -t mods < <(grep -v '^#' "$HERE/camera/modules.txt")
	run camera-modules "${MAKE[@]}" "${mods[@]}"
	doha_warnings "$LOGDIR/camera-modules.log"
	rm -rf "$out"
	mkdir -p "$out"
	for m in "${mods[@]}"; do
		"$CLANG/bin/llvm-strip" --strip-debug -o "$out/${m##*/}" "$KOUT/$m"
	done
	"$CLANG/bin/llvm-readelf" -n "$KOUT/vmlinux" | sed -n 's/.*Build ID: //p' > "$out/kernel-build-id"
	[ -s "$out/kernel-build-id" ] || { echo "FAILED: no build ID in $KOUT/vmlinux"; exit 1; }
	echo "camera modules in $out"
}

# W=1 compile test of our own C files (panels, SM6125 interconnect,
# touchscreens, variant selector, PMI632 LCDB, doha sound card, TA test,
# PMI632 charger and the ADC5 channel it needs)
do_panels() {
	run panels "${MAKE[@]}" W="${W:-1}" \
		drivers/gpu/drm/panel/panel-motorola-doha-ft8719.o \
		drivers/gpu/drm/panel/panel-motorola-doha-hx83112a.o \
		drivers/interconnect/qcom/sm6125.o \
		drivers/input/touchscreen/focaltech_ft8719.o \
		drivers/input/touchscreen/himax_hx83112a.o \
		drivers/soc/qcom/motorola-doha-variant.o \
		drivers/regulator/qcom-lcdb-regulator.o \
		sound/soc/qcom/motorola-doha.o \
		drivers/firmware/qcom/doha_ta_test.o \
		drivers/power/supply/qcom_pmi632_charger.o \
		drivers/iio/adc/qcom-spmi-adc5.o
	grep -n -i 'warning' "$LOGDIR/panels.log" || echo "no W=1 warnings"
}

# The session image's changes to the ramdisk's file list (see the top).
session_ramdisk() { # initramfs dir, userspace dir
	local m
	grep -q 'adsp\.mdt' "$1/list" || { echo "FAILED: no ADSP firmware in the list"; exit 1; }
	sed -i -e '/^file [^ ]*\/cdsp\./d' \
		-e 's|^file /lib/firmware/qcom/sm6125/motorola/doha/\(adsp\.[^ ]*\)|file /lib/firmware-dsp/\1|' "$1/list"
	# the new directory goes in before its first file
	sed -i '0,/^file \/lib\/firmware-dsp/s||dir /lib/firmware-dsp 0755 0 0\n&|' "$1/list"
	python3 "$HERE/userspace/tone.py" --quiet "$2/quiet.wav"
	{
		echo "file /usr/share/sounds/quiet.wav $2/quiet.wav 0644 0 0"
		for m in v4l2-cci i2c-qcom-cci s5k2x5 s5kgm1 motorola-doha-camera; do
			echo "file /lib/modules/$m.ko $KOUT/doha-camera-modules/$m.ko 0644 0 0"
		done
	} >> "$1/list"
}

do_initramfs() {
	local d=$KOUT/doha-initramfs
	rm -rf "$d"; mkdir -p "$d"
	clang --target=aarch64-linux-gnu -static -nostdlib -fno-stack-protector \
		-Os -Wall -include "$KSRC/tools/include/nolibc/nolibc.h" \
		-I "$KOUT/usr/include" -fuse-ld=lld -o "$d/init" "$HERE/initramfs/$INIT_C" \
		> "$LOGDIR/init.log" 2>&1 || { cat "$LOGDIR/init.log"; exit 1; }
	grep -i warning "$LOGDIR/init.log" || true
	llvm-strip "$d/init"
	sed "s|@INIT@|$d/init|" "$HERE/initramfs/initramfs.list" > "$d/list"
	# #153: the charger module for doha.chgtest (debug info stripped)
	local ko=$KOUT/drivers/power/supply/qcom_pmi632_charger.ko
	if grep -qx 'CONFIG_CHARGER_QCOM_PMI632=m' "$KOUT/.config"; then
		[ -f "$ko" ] || { echo "missing $ko (run build.sh kernel)"; exit 1; }
		llvm-strip --strip-debug -o "$d/qcom_pmi632_charger.ko" "$ko"
		printf 'dir /lib 0755 0 0\ndir /lib/modules 0755 0 0\nfile /lib/modules/qcom_pmi632_charger.ko %s 0644 0 0\n' \
			"$d/qcom_pmi632_charger.ko" >> "$d/list"
	fi
	if [ "${NO_FIRMWARE:-0}" != 1 ]; then
		run firmware "$HERE/firmware/stage-firmware.sh" "$FWDIR"
		tail -1 "$LOGDIR/firmware.log"
		cat "$FWDIR/cpio.list" >> "$d/list"
		# same defaults as stage-firmware.sh
		local modem=${FW_MODEM:-1} sensors=${FW_SENSORS:-${FW_DSP:-1}}
		[ "${FW_DSP:-1}" = 1 ] || sensors=0
		# the userspace helpers; tinyalsa and a test tone for the
		# speaker test (#155) in every image with firmware
		local u=$KOUT/doha-userspace bins="qrtr-lookup tinymix tinyplay tinycap tinypcminfo"
		[ "$modem" = 1 ] && bins="$bins rmtfs tqftpserv"
		[ "$sensors" = 1 ] && bins="$bins hexagonrpcd ssc-list ssc-stream"
		run userspace "$HERE/userspace/build-userspace.sh" "$u"
		{
			echo "dir /bin 0755 0 0"
			for f in $bins; do
				echo "file /bin/$f $u/$f 0755 0 0"
			done
			python3 "$HERE/userspace/tone.py" "$u/tone.wav"
			grep -qx "dir /usr/share 0755 0 0" "$FWDIR/cpio.list" ||
				printf 'dir /usr 0755 0 0\ndir /usr/share 0755 0 0\n'
			echo "dir /usr/share/sounds 0755 0 0"
			echo "file /usr/share/sounds/tone.wav $u/tone.wav 0644 0 0"
			if [ "$modem" = 1 ]; then
				# tqftpserv's /readwrite/ files (kept in RAM only)
				echo "dir /var 0755 0 0"
				echo "dir /var/lib 0755 0 0"
				echo "dir /var/lib/tqftpserv 0700 0 0"
			fi
		} >> "$d/list"
	fi
	if [ "${SESSION:-0}" = 1 ]; then session_ramdisk "$d" "$u"; fi
	cc -O2 -o "$d/gen_init_cpio" "$KSRC/scripts/gen_init_cpio.c"
	mkdir -p "$OUTDIR/$NAME"
	# xz (CONFIG_RD_XZ; the kernel's decoder wants crc32): the firmware
	# makes the ramdisk ~18 MB, gzip -9 would give ~9 MB, xz ~5 MB.
	"$d/gen_init_cpio" "$d/list" > "$d/initramfs.cpio"
	xz --check=crc32 --lzma2=preset=9e,dict=32MiB -T1 -c "$d/initramfs.cpio" \
		> "$OUTDIR/$NAME/$RAMDISK"
	echo "ok: initramfs $(stat -c %s "$d/initramfs.cpio") bytes, $RAMDISK $(stat -c %s "$OUTDIR/$NAME/$RAMDISK") bytes"
}

do_bootimg() {
	local img=$KOUT/arch/arm64/boot/Image.gz
	local dtb=$KOUT/arch/arm64/boot/dts/qcom/sm6125-motorola-doha.dtb
	local d=$OUTDIR/$NAME
	mkdir -p "$d"
	cat "$img" "$dtb" > "$d/Image.gz-dtb"
	cp "$dtb" "$d/"
	local cmdline
	cmdline="$(cat "$HERE/cmdline-doha.txt")${CMDLINE_EXTRA:+ $CMDLINE_EXTRA}"
	mkimg "$d" "$cmdline" "$OUTDIR/$NAME.img"
	local imgs=("$NAME.img")
	if [ "${SESSION:-0}" != 1 ]; then
		mkimg "$d" "$cmdline msm.modeset=0" "$OUTDIR/$NAME-fb.img"
		imgs+=("$NAME-fb.img")
	fi
	(cd "$OUTDIR" && sha256sum "${imgs[@]}" | tee "$NAME.sha256")
	# doha's boot_a/boot_b are 64 MiB (GPT, docs/mainline/BOOT5.md)
	for f in "${imgs[@]}"; do
		local sz; sz=$(stat -c %s "$OUTDIR/$f")
		echo "$f: $sz bytes ($((sz * 100 / (64 << 20)))% of the 64 MiB boot partition)"
		[ "$sz" -le $((64 << 20)) ] || { echo "$f does not fit the boot partition"; exit 1; }
	done
}

mkimg() { # dir, cmdline, output
	python3 "$AOSP/system/tools/mkbootimg/mkbootimg.py" \
		--header_version 2 --pagesize 4096 --base 0x00000000 \
		--kernel_offset 0x00008000 --ramdisk_offset 0x01000000 \
		--tags_offset 0x00000100 --dtb_offset 0x01f00000 \
		--os_version 17.0.0 --os_patch_level 2026-11 \
		--kernel "$1/Image.gz-dtb" \
		--ramdisk "$1/$RAMDISK" \
		--dtb "$1/sm6125-motorola-doha.dtb" \
		--cmdline "$2" \
		--output "$3"
}

case ${1:-all} in
kernel|camera|panels|headers) stamp_check || exit 1 ;;
esac

case ${1:-all} in
selftest) do_selftest ;;
config) do_config ;;
kernel) do_kernel ;;
camera) do_camera ;;
panels) do_panels ;;
headers) run headers "${MAKE[@]}" headers ;;
initramfs) do_initramfs ;;
bootimg) do_bootimg ;;
all) do_config; do_kernel; do_panels; run headers "${MAKE[@]}" headers; do_initramfs; do_bootimg ;;
*) echo "usage: $0 [config|kernel|camera|panels|headers|initramfs|bootimg|all|selftest]"; exit 2 ;;
esac
