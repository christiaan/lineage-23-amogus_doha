#!/bin/bash
# Assemble a flashable image set from a built image dir (#257, PACKAGING.md
# step 3). Usage: make-set.sh <imagedir> <outdir>
# Copies boot.img, super_system.img, super_vendor.img, writes MANIFEST
# (sha256 + size + the partitions each file goes to). Verifies the image dir's
# SHA256SUMS first. Only reads and copies files; never touches fastboot or a
# device. The installer (PR 461) is not part of this script.
# Options before the dirs (both are labels in MANIFEST, they change no file):
#   --build-type <t>  default userdebug   (PENDING OWNER DECISION 4: user vs userdebug)
#   --variants <v>    default focaltech-fpc-xt2019-1 (PENDING OWNER DECISION 7)
# The images carry Qualcomm/Motorola firmware (FIRMWARE.md): the set gets a
# PRIVATE-CONTAINS-FIRMWARE marker and must not be published or shared with
# the outside helper until the firmware split (#259) exists.
# Guards (review #259 c18969): SHA256SUMS must list every file copied (the
# three images and system-build.prop when present), not only boot.img; the
# outdir may not be inside any git work tree, under ~/doha_android, or below a
# dir with a .git entry (a GitHub remote is then one push away); the marker is
# written right after mkdir, before any image, and stays if a copy fails.
set -euo pipefail
unset GIT_DIR GIT_WORK_TREE
die() { echo "make-set: $*" >&2; exit 1; }
bt=userdebug var=focaltech-fpc-xt2019-1
while [ $# -gt 0 ]; do
	case $1 in
	--build-type) bt=${2:?}; shift 2 ;;
	--variants) var=${2:?}; shift 2 ;;
	*) break ;;
	esac
done
[ $# -eq 2 ] || die "usage: $0 <imagedir> <outdir>"
src=$1 out=$2
for f in boot.img super_system.img super_vendor.img SHA256SUMS; do
	[ -f "$src/$f" ] || die "$src/$f missing"
done
# Google apps (GAPPS=1, #1041): private use only, never a set
[ ! -e "$src/DO-NOT-PUBLISH.txt" ] || die "$src may not be packaged: $(head -n 1 "$src/DO-NOT-PUBLISH.txt")"
files=(boot.img super_system.img super_vendor.img)
[ -f "$src/system-build.prop" ] && files+=(system-build.prop)
for f in "${files[@]}"; do
	awk -v f="$f" '{n=$2; sub(/^\*/, "", n)} n==f {c++} END {exit c==1 ? 0 : 1}' "$src/SHA256SUMS" ||
		die "SHA256SUMS of $src does not list $f exactly once; every copied file must be covered"
done
(cd "$src" && sha256sum -c --quiet SHA256SUMS) || die "SHA256SUMS of $src does not verify"
head -c 2048 "$src/boot.img" | grep -aq 'androidboot.slot_suffix=_b' ||
	die "boot.img has no androidboot.slot_suffix=_b in its command line"
[ ! -e "$out" ] || [ -z "$(ls -A "$out")" ] || die "$out exists and is not empty"
command -v git >/dev/null || die "git missing; cannot check that $out is outside a git work tree"
aout=$(realpath -m "$out")
case $aout/ in "$(realpath -m "$HOME/doha_android")"/*) die "$out is under ~/doha_android (shared repo)" ;; esac
d=$aout
while :; do
	if [ -d "$d" ]; then
		[ "$(git -C "$d" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] && die "$out is inside a git work tree ($d)"
		git -C "$d" rev-parse --git-dir > /dev/null 2>&1 && die "$out is inside a git repository ($d)"
	fi
	[ -e "$d/.git" ] && die "$out is below $d, which has a .git entry"
	[ "$d" = / ] && break
	d=$(dirname "$d")
done
mkdir -p "$out"
echo "Contains Qualcomm/Motorola firmware (ramdisk and /vendor). Test phones only; do not publish. See docs/mainline/FIRMWARE.md and PACKAGING.md." > "$out/PRIVATE-CONTAINS-FIRMWARE"
for f in "${files[@]}"; do
	cp --reflink=auto "$src/$f" "$out/$f"
done
{
	echo "# image set; format: partition sha256 size file"
	echo "product amogus_doha_mainline"
	echo "source $(basename "$src")"
	echo "build_type $bt"
	echo "variants $var"
	for pair in boot_b:boot.img system_b:super_system.img vendor_b:super_vendor.img; do
		p=${pair%%:*} f=${pair#*:}
		echo "flash $p $(sha256sum "$out/$f" | cut -d' ' -f1) $(stat -c %s "$out/$f") $f"
	done
	[ -f "$out/system-build.prop" ] && echo "file - $(sha256sum "$out/system-build.prop" | cut -d' ' -f1) $(stat -c %s "$out/system-build.prop") system-build.prop"
} > "$out/MANIFEST"
echo "image set written to $out"
