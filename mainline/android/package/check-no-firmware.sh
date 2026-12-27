#!/bin/bash
# Refuse a distributable package that contains firmware or images (#257, #259).
# Owner rule 2026-12-15: never share firmware or images with outsiders; the
# mainline images carry Qualcomm/Motorola firmware (docs/mainline/FIRMWARE.md).
# Usage: check-no-firmware.sh <dir|archive.tar[.gz|.xz|.zst|.bz2]|archive.zip>
# Exit 0 = clean, 1 = something found (listed), 2 = usage or setup error
# (also: an empty input, a missing tool or allowlist). Never exit 0 on doubt.
#
# FAIL CLOSED (review #259 c18969: every case below passed before): anything
# the check cannot read is a hit, not a skip:
#  - an unreadable file, an unreadable or untraversable directory (find's
#    errors and exit status are captured), a special file (fifo, device);
#  - a top-level archive that cannot be listed or unpacked (exit 2), and a
#    member that unpacks unreadable (mode 000) is a hit like any other file;
#  - an input with no files at all (exit 2: a wrong path or failed unpack
#    must not look clean).
# Checks, on every file:
#  (1) images refused outright, by name (*.img, *.simg) and by magic whatever
#      the name: Android sparse (3aff26ed), boot (ANDROID!), vendor_boot
#      (VNDRBOOT), ext4 (0xEF53 at 1080), erofs (0xE0F5E1E2 at 1024),
#      LP/super metadata ("gDla"/"alDg" at 0 or 4096), squashfs (hsqs);
#  (2) containers refused by magic: zip gzip xz zstd bzip2 7z cpio tar,
#      lz4 frame (04 22 4d 18) and lz4 legacy (02 21 4c 18, the Android
#      kernel/ramdisk format). Nested containers are not unpacked here: they
#      are refused unless listed in KNOWN_SAFE_ARCHIVES (empty). Unpack them
#      yourself and run this check on the result. (Host tools for images,
#      lpunpack/simg2img/7z, are not installed, so refusing is the only
#      fail-closed choice.) ELF (7f 45 4c 46) refused in any file;
#  (3) firmware names/extensions; a directory component named firmware* or
#      image (the modem partition's dir), and paths with vendor/firmware or
#      lib/firmware;
#  (4) sha256 compared against the hashes of the files under
#      ~/doha/mainline/firmware* and the vendor tree's firmware dirs, computed
#      now (nothing stored in git, no blob copied); a failed hash is a hit;
#  (5) ALLOW-LIST for content: a file must be text (no NUL byte, valid UTF-8)
#      or a recognised non-firmware type (PNG, JPEG, GIF, PDF). Any other
#      binary (pictures and PDFs too) is refused unless its sha256 is in ALLOWED-BLOBS.sha256 next to
#      this script (format: "<sha256>  <name>  # reason", one per line; empty
#      today). The allowlist exempts a blob from rule (5) only, never from
#      (1)-(4). Add an entry only for a file we wrote ourselves.
# Documentation/script files (md txt sh rs py c h) skip the generic name
# patterns (modem*, adsp*, ...) but not the content or hash rules.
# FW_HASH_DIRS (colon separated) overrides the reference dirs and
# BLOB_ALLOWLIST the allowlist file (both for the selftest).
# Hardening (review of PR 708): also refused: extensions fw bin hex tlv jsn
# (and the *.bNN segments); name prefixes qca wcnss venus bdwlan qwlan mba
# a6NN keymaster km4 cmnlib widevine tz hyp abl xbl; symlinks (dangling, or
# pointing outside the set, are refused; inside ones are checked through their
# target). The cs35l41 tuning (wmfw/bin) is Cirrus/Motorola vendor firmware,
# not ours: refused, never allowlisted. ALLOW_FILES (relative paths) skips
# every rule for a file; it is empty and should stay so.
# Run it on the output dir BEFORE writing/publishing a package; make-set.sh's
# own set is private by design (PRIVATE-CONTAINS-FIRMWARE) and fails this check.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ $# -eq 1 ] || { echo "usage: $0 <dir|archive>" >&2; exit 2; }
in=$1
die2() { echo "check-no-firmware: $*" >&2; exit 2; }
[ -e "$in" ] || die2 "$in missing"
for tool in od sha256sum find iconv tr; do
	command -v "$tool" >/dev/null || die2 "needed tool $tool missing"
done
allow=${BLOB_ALLOWLIST:-$here/ALLOWED-BLOBS.sha256}
[ -f "$allow" ] && [ -r "$allow" ] || die2 "blob allowlist $allow missing or unreadable"
t=$(mktemp -d); trap 'chmod -R u+rwx "$t" 2>/dev/null; rm -rf "$t"' EXIT
grep -oE '^[0-9a-f]{64}' "$allow" | sort -u > "$t/allow"
root=$in
if [ -f "$in" ]; then
	mkdir "$t/x"; root=$t/x
	case $in in
	*.zip)
		command -v unzip >/dev/null || die2 "unzip missing; cannot unpack $in"
		unzip -qq -l "$in" > /dev/null 2>&1 || die2 "cannot list $in"
		unzip -q "$in" -d "$root" ;;
	*.tar|*.tar.gz|*.tgz|*.tar.xz|*.tar.zst|*.tar.bz2)
		tar -tf "$in" > /dev/null 2>&1 || die2 "cannot list $in (tool missing or damaged archive)"
		tar -xf "$in" -C "$root" --no-same-owner ;;
	*) die2 "unknown archive type $in" ;;
	esac || die2 "cannot unpack $in"
fi
if [ -n "${FW_HASH_DIRS:-}" ]; then
	IFS=: read -r -a refdirs <<< "$FW_HASH_DIRS"
else
	refdirs=()
	for d in "$HOME"/doha/mainline/firmware*; do [ -d "$d" ] && refdirs+=("$d"); done
	v=$HOME/android/doha-24.0-mainline/vendor/motorola
	if [ -d "$v" ]; then
		while IFS= read -r -d '' d; do refdirs+=("$d"); done < <(find "$v" -type d -name firmware -print0)
	fi
fi
[ ${#refdirs[@]} -gt 0 ] || die2 "no reference firmware dirs found; cannot compare hashes"
for d in "${refdirs[@]}"; do [ -d "$d" ] || die2 "reference dir $d missing"; done
find "${refdirs[@]}" -type f -size +0 -print0 | xargs -0 -r sha256sum | cut -d' ' -f1 | sort -u > "$t/ref"
[ -s "$t/ref" ] || die2 "reference hash list empty"
KNOWN_SAFE_ARCHIVES=()
ALLOW_FILES=()
inlist() { local x=$1; shift; local e; for e in "$@"; do [ "$e" = "$x" ] && return 0; done; return 1; }
rroot=$(readlink -f "$root")
found=0
hit() { echo "FIRMWARE/IMAGE: $1 ($2)"; found=1; }
# Walk the tree once; find's errors (unreadable dirs) are a hit, not lost.
find "$root" -print0 > "$t/list" 2> "$t/finderr"; frc=$?
if [ $frc != 0 ] || [ -s "$t/finderr" ]; then
	while IFS= read -r l; do hit "${l#*: }" "find could not read it: $l"; done < "$t/finderr"
	[ -s "$t/finderr" ] || hit "$in" "find failed (rc $frc)"
fi
nfiles=0
# bytes at offset o, length n, as hex, from the hex dump $hx
at() { echo "${hx:$(( $1 * 2 )):$(( $2 * 2 ))}"; }
while IFS= read -r -d '' f; do
	[ "$f" = "$root" ] && continue
	rel=${f#"$root"/}; b=${rel##*/}; lb=${b,,}; lr=${rel,,}
	inlist "$rel" "${ALLOW_FILES[@]+"${ALLOW_FILES[@]}"}" && continue
	# path rules: a directory component named firmware* or image, and known
	# firmware paths (applies to files and dirs alike)
	dirpart=/${lr%/*}/; [ "$lr" = "${lr%/*}" ] && dirpart=/
	[ -d "$f" ] && [ ! -L "$f" ] && dirpart=/$lr/
	case $dirpart in */firmware*/*|*/image/*|*/vendor/firmware/*|*/lib/firmware/*) hit "$rel" "under a firmware path" ;; esac
	if [ -d "$f" ] && [ ! -L "$f" ]; then
		{ [ -r "$f" ] && [ -x "$f" ]; } || hit "$rel" "unreadable directory"
		continue
	fi
	if [ -L "$f" ]; then
		tgt=$(readlink -f "$f" 2>/dev/null)
		if [ -z "$tgt" ] || [ ! -e "$tgt" ]; then hit "$rel" "dangling symlink"; continue; fi
		case $tgt in "$rroot"/*) ;; *) hit "$rel" "symlink pointing outside the set"; continue ;; esac
		[ -d "$tgt" ] && continue
	fi
	[ -f "$f" ] || { hit "$rel" "special file (not a regular file, dir or symlink)"; continue; }
	nfiles=$((nfiles + 1))
	[ -r "$f" ] || { hit "$rel" "unreadable file (cannot check it)"; continue; }
	case $lb in *.img|*.img.*|*.simg) hit "$rel" "image" ;; esac
	hx=$(od -An -v -tx1 -N 4100 "$f" 2>/dev/null | tr -d ' \n') || { hit "$rel" "cannot read its header"; continue; }
	m8=$(at 0 8)
	case $m8 in 7f454c46*) hit "$rel" "ELF magic" ;; esac
	img=
	case $m8 in
	3aff26ed*) img="Android sparse image" ;;
	414e44524f494421) img="Android boot image (ANDROID!)" ;;
	564e4452424f4f54) img="vendor_boot image (VNDRBOOT)" ;;
	67446c61*|616c4467*) img="LP/super metadata" ;;
	68737173*) img="squashfs" ;;
	esac
	[ "$(at 1080 2)" = 53ef ] && img="ext4 superblock (0xEF53 at 1080)"
	[ "$(at 1024 4)" = e2e1f5e0 ] && img="erofs superblock (at 1024)"
	case $(at 4096 4) in 67446c61|616c4467) img="LP/super metadata (at 4096)" ;; esac
	[ -n "$img" ] && hit "$rel" "$img magic"
	arc=0
	case $m8 in 504b0304*|504b0506*|504b0708*|1f8b*|fd377a585a00*|04224d18*|02214c18*|28b52ffd*|425a68*|377abcaf271c*|303730373031*|303730373032*|303730373037*|c771*|71c7*) arc=1 ;; esac
	[ "$(at 257 5)" = 7573746172 ] && arc=1
	if [ $arc = 1 ] && ! inlist "$rel" "${KNOWN_SAFE_ARCHIVES[@]+"${KNOWN_SAFE_ARCHIVES[@]}"}"; then hit "$rel" "archive/compressed (not in KNOWN_SAFE_ARCHIVES; unpack and check its contents)"; fi
	case $lb in
	*.mbn|*.mdt|*.wmfw|*.jsn|*.elf|*.fw|*.bin|*.hex|*.tlv) hit "$rel" "firmware extension" ;;
	*.b[0-9][0-9]) hit "$rel" "firmware segment *.bNN" ;;
	cs35l41*.bin|a6*_zap*|a6*_gmu*|a6*_sqe*|aw8695*) hit "$rel" "firmware name" ;;
	esac
	case $lb in
	*.md|*.txt|*.sh|*.rs|*.py|*.c|*.h) ;;
	modem*|adsp*|cdsp*|wlanmdsp*|fw_*|qca*|wcnss*|venus*|bdwlan*|qwlan*|mba*|a6[0-9][0-9]*|keymaster*|km4*|cmnlib*|widevine*|tz*|hyp*|abl*|xbl*) hit "$rel" "firmware-like name" ;;
	esac
	h=$(sha256sum < "$f" | cut -d' ' -f1); [ ${#h} = 64 ] || { hit "$rel" "sha256 failed"; continue; }
	[ -s "$f" ] && grep -qx "$h" "$t/ref" && hit "$rel" "sha256 matches a known firmware file"
	# content allow-list: text or listed. No exemption by header: firmware behind
	# a 4-8 byte PNG/JPEG/GIF/PDF header would pass, so pictures need an entry too
	if [ -s "$f" ]; then
		nul=$(tr -cd '\000' < "$f" | head -c 1 | wc -c)
		if [ "$nul" = 0 ] && iconv -f UTF-8 -t UTF-8 "$f" > /dev/null 2>&1; then continue; fi
		grep -qx "$h" "$t/allow" || hit "$rel" "unknown binary (not text, sha256 not in ALLOWED-BLOBS.sha256)"
	fi
done < "$t/list"
[ $nfiles -gt 0 ] || { [ $found = 1 ] && echo "check-no-firmware: REFUSED, $in" >&2; die2 "$in holds no readable files (empty input, wrong path or failed unpack?)"; }
if [ $found = 1 ]; then echo "check-no-firmware: REFUSED, $in contains firmware, images or files it cannot check" >&2; exit 1; fi
echo "check-no-firmware: $in is clean ($nfiles files)"
