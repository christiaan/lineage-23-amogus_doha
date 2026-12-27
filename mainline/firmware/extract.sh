#!/bin/bash
# Extract the vendor firmware the doha mainline images load from a phone's
# own partitions (or a LineageOS vendor tree), into a staging directory
# with a manifest. Forgejo #259 (part of #87); the table of files, uses
# and licences is docs/mainline/FIRMWARE.md.
#
# Nothing is downloaded and nothing is written to the phone: every source
# is a directory (a mounted or pulled /vendor, /firmware, a LineageOS
# proprietary tree) or a raw ext4 image (.zst ok, read with debugfs,
# never mounted, never written). The output is Qualcomm/Motorola
# firmware: never commit or publish it. Sparse images (vendor.img from a
# flashfile) must be converted first: simg2img vendor.img vendor.raw.
# A .zst image is decompressed to ${TMPDIR:-/tmp} (the modem partition
# needs ~190 MB there, deleted on exit). Paths must not contain a newline
# or a double quote.
#
# Usage: extract.sh --out DIR [--vendor SRC]... [--modem SRC] [--bt SRC]
#                   [--linux-firmware DIR] [--tatest] [--allow-missing]
#   --out DIR       staging dir (must not exist or be empty). Layout = the
#                   image's /vendor/firmware: DIR/aw8695_haptic_doha.bin,
#                   DIR/qcom/sm6125/motorola/doha/..., DIR/qca/..., and
#                   DIR/MANIFEST.tsv
#   --vendor SRC    /vendor/firmware source; repeatable, first hit wins
#                   (touch, haptics, cs35l41, cs48l32, a630_sqe.fw).
#                   Dir: looks in SRC/firmware, SRC/vendor/firmware,
#                   SRC/proprietary/vendor/firmware, then SRC itself.
#                   Image: /firmware
#   --modem SRC     the modem partition, "firmware" on the phone (mounted
#                   at /vendor/firmware_mnt, or /firmware): SRC/image or
#                   SRC (dir), /image (image). Zap shader, ADSP, CDSP,
#                   modem, IPA, Venus, tqftpserv files, WLAN board data
#   --bt SRC        the bluetooth partition (/vendor/bt_firmware): same
#                   layout; WCN3950 patch and NVM files
#   --linux-firmware DIR  where ath10k firmware-5.bin and regulatory.db
#                   come from (default /lib/firmware, .zst/.xz ok). Open
#                   or redistributable files, not the phone's
#   --tatest        also the FPC fingerprint trusted app and cmnlib (#130)
#   --skip-vendor, --skip-modem, --skip-bt
#                   leave that section out on purpose. Without its flag
#                   (or a source) every file of the section counts as
#                   missing, so a forgotten argument can't pass as success
#                   (--skip-modem also skips the linux-firmware files that
#                   belong to it)
#   --allow-missing stage what exists and exit 0 (default: exit 1)
# Not extracted here, per phone and personal: the EFS copies (IMEI) and
# the sensor registry (calibration). stage-firmware.sh builds those
# from the phone's partition images.
# Refuses to run as root (nothing here needs it for dirs you can read);
# set ALLOW_ROOT=1 if a root-only mount really requires it.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
OUT= VENDORS=() MODEM= BT= LF=/lib/firmware TATEST=0 ALLOW_MISSING=0
SKIP_V=0 SKIP_M=0 SKIP_B=0
# ${2:?} would exit 1 with a bash message; a usage error is exit 2
arg() { [ -n "${2:-}" ] || { echo "extract: $1 needs a non-empty value (see --help)" >&2; exit 2; }; }
while [ $# -gt 0 ]; do
	case $1 in
	--out|--vendor|--modem|--bt|--linux-firmware) arg "$1" "${2:-}" ;;
	esac
	case $1 in
	--out) OUT=$2; shift 2 ;;
	--vendor) VENDORS+=("$2"); shift 2 ;;
	--modem) MODEM=$2; shift 2 ;;
	--bt) BT=$2; shift 2 ;;
	--linux-firmware) LF=$2; shift 2 ;;
	--tatest) TATEST=1; shift ;;
	--skip-vendor) SKIP_V=1; shift ;;
	--skip-modem) SKIP_M=1; shift ;;
	--skip-bt) SKIP_B=1; shift ;;
	--allow-missing) ALLOW_MISSING=1; shift ;;
	-h|--help) sed -n '2,/^set -e/p' "$0" | sed '$d;s/^# \{0,1\}//'; exit 0 ;;
	*) echo "extract: unknown argument $1" >&2; exit 2 ;;
	esac
done
[ -n "$OUT" ] || { echo "extract: --out DIR is required (see --help)" >&2; exit 2; }
if [ "$(id -u)" = 0 ] && [ "${ALLOW_ROOT:-0}" != 1 ]; then
	echo "extract: refusing to run as root (ALLOW_ROOT=1 to override)" >&2; exit 2
fi
if [ -e "$OUT" ] && [ -n "$(ls -A "$OUT" 2>/dev/null)" ]; then
	echo "extract: $OUT is not empty" >&2; exit 2
fi
NL=$'\n'
for a in "$OUT" "$LF" "$MODEM" "$BT" "${VENDORS[@]:-}" "${TMPDIR:-/tmp}"; do
	case $a in *"$NL"*|*'"'*) echo "extract: paths must not contain a newline or a double quote: $a" >&2; exit 2 ;; esac
done
need() { command -v "$1" >/dev/null || { echo "extract: $1 missing${2:+ ($2)}" >&2; exit 2; }; }
need sha256sum
[ -z "$MODEM" ] || need python3 "ath10k-board2.py"
for a in "$MODEM" "$BT" "${VENDORS[@]:-}"; do
	[ -n "$a" ] || continue
	[ -f "$a" ] || continue
	need debugfs "e2fsprogs"
	case $a in *.zst) need zstd ;; esac
done
if [ -n "$MODEM" ]; then	# linux-firmware files may be compressed
	for f in regulatory.db regulatory.db.p7s ath10k/WCN3990/hw1.0/firmware-5.bin; do
		[ -f "$LF/$f.zst" ] && need zstd
		[ -f "$LF/$f.xz" ] && need xz
	done
fi

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/extract.XXXXXX")
cleanup() { rm -rf "${SCRATCH:?}"; }
trap cleanup EXIT
trap 'exit 130' INT TERM

# A source is "dir<NL>base" or "img<NL>file<NL>base inside" (newline cannot
# occur in a path, see above). resolve SPEC SUBDIR... prints the source for
# the first existing candidate subdir; it returns 2 on a bad path (callers
# check that: an exit inside $(...) would only leave the subshell).
resolve() {
	local spec=$1; shift
	if [ -d "$spec" ]; then
		local s
		for s in "$@" ""; do
			[ -d "$spec/$s" ] && { printf 'dir\n%s\n' "$spec/$s"; return 0; }
		done
	elif [ -f "$spec" ]; then
		local img=$spec
		case $spec in *.zst)
			img=$SCRATCH/$(basename "$spec").raw
			if [ ! -f "$img" ]; then
				zstd -q -dc "$spec" > "$img.part" || { echo "extract: cannot decompress $spec" >&2; return 2; }
				mv "$img.part" "$img"
			fi ;;
		esac
		if [ "$(head -c4 "$img" | od -An -tx1 | tr -d ' ')" = 3aff26ed ]; then
			echo "extract: $spec is a sparse image: convert it first (simg2img $spec raw.img)" >&2; return 2
		fi
		printf 'img\n%s\n/%s\n' "$img" "${1:-}"; return 0
	fi
	echo "extract: cannot use source $spec" >&2; return 2
}
VENDOR_SRCS=()
for v in "${VENDORS[@]:-}"; do
	[ -n "$v" ] || continue
	s=$(resolve "$v" firmware vendor/firmware proprietary/vendor/firmware) || exit 2
	VENDOR_SRCS+=("$s")
done
MODEM_SRC= BT_SRC=
if [ -n "$MODEM" ]; then MODEM_SRC=$(resolve "$MODEM" image .) || exit 2; fi
if [ -n "$BT" ]; then BT_SRC=$(resolve "$BT" image .) || exit 2; fi

# all arguments and tools are fine: now create the output
DOHA=qcom/sm6125/motorola/doha
mkdir -p "$OUT/$DOHA"
MAN=$OUT/MANIFEST.tsv
printf 'sha256\tbytes\tpath\tsource\tclass\tuse\tlicence\n' > "$MAN"
missing=0
miss() { echo "extract: missing: $*" >&2; missing=$((missing + 1)); }

# src_list SRC: file names in it; src_get SRC NAME OUT
src_list() {
	local kind a b
	{ read -r kind; read -r a; read -r b; } <<< "$1"
	case $kind in
	dir) ls -1 "$a" ;;
	img) debugfs -R "ls -p $b" "$a" 2>/dev/null | awk -F/ 'NF > 6 {print $6}' ;;
	esac
}
src_get() {
	local kind a b
	{ read -r kind; read -r a; read -r b; } <<< "$1"
	case $kind in
	dir) [ -f "$a/$2" ] && cp -- "$a/$2" "$3" ;;
	img) rm -f "$SCRATCH/dump.tmp"
		# the destination is fixed, so no user path reaches debugfs's
		# command line (it splits on spaces); a double quote in $SCRATCH
		# is refused above
		debugfs -R "dump $b/$2 \"$SCRATCH/dump.tmp\"" "$a" >/dev/null 2>&1
		[ -s "$SCRATCH/dump.tmp" ] && mv "$SCRATCH/dump.tmp" "$3" ;;
	esac
}
src_label() {
	local kind a b
	{ read -r kind; read -r a; read -r b; } <<< "$1"
	case $kind in dir) echo "$a" ;; img) echo "$(basename "$a" .raw):$b" ;; esac
}
drop() { rm -f "${OUT:?}/$1"; }

# put DEST_PATH SOURCE_LABEL CLASS USE LICENCE: the file is already at
# $OUT/DEST_PATH. Class: P = proprietary, extract only; LF = proprietary
# on the phone but linux-firmware ships a same-purpose file; O = open.
put() {
	chmod 0644 "$OUT/$1"
	printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(sha256sum < "$OUT/$1" | cut -d' ' -f1)" \
		"$(stat -c %s "$OUT/$1")" "$1" "$2" "$3" "$4" "$5" >> "$MAN"
}
LIC_QM='Qualcomm/Motorola proprietary, signed for this phone: not redistributable'
LIC_MOTO='Motorola proprietary: not redistributable'

# fetch_vendor NAME DEST_PATH CLASS USE LICENCE
fetch_vendor() {
	local v
	for v in "${VENDOR_SRCS[@]:-}"; do
		[ -n "$v" ] || continue
		if src_get "$v" "$1" "$OUT/$2" 2>/dev/null; then
			put "$2" "$(src_label "$v")/$1" "$3" "$4" "$5"; return
		fi
		drop "$2"
	done
	miss "$1 in --vendor"
}

if [ ${#VENDOR_SRCS[@]} -eq 0 ]; then
	# no source: every file of the section is missing, unless skipped on purpose
	[ "$SKIP_V" = 1 ] || miss "--vendor (touch, haptics, amp and GPU firmware); use --skip-vendor to leave them out"
else
	# Touch: zero flash, both panel variants (Tianma FT8719 FocalTech,
	# Himax HX83112A) because the image is for every G8 Plus (#13).
	fetch_vendor focaltech-ft8719-a0-0000-doha.bin $DOHA/focaltech-ft8719-a0-0000-doha.bin P 'touch, FocalTech panel variant' "$LIC_MOTO"
	fetch_vendor ds_Himax_firmware.bin $DOHA/ds_Himax_firmware.bin P 'touch, Himax panel variant' "$LIC_MOTO"
	fetch_vendor aw8695_haptic_doha.bin aw8695_haptic_doha.bin P 'AW8695 haptics (#234)' 'Awinic/Motorola proprietary: not redistributable'
	for f in cs35l41-dsp1-prot.wmfw cs35l41-dsp1-diag.wmfw cs35l41-dsp1-spk-prot.bin \
		cs35l41-dsp1-rcv-prot.bin cs35l41-dsp1-spk-cali.bin cs35l41-dsp1-rcv-cali.bin; do
		fetch_vendor $f $f P 'cs35l41 amp protection DSP (#155)' "Cirrus Logic tuning for this phone: not redistributable (linux-firmware has other products' files only)"
	done
	fetch_vendor cs48l32-dsp1-aox.wmfw cs48l32-dsp1-aox.wmfw P 'cs48l32 always-on DSP (#155)' 'Cirrus Logic proprietary: not redistributable'
	mkdir -p "$OUT/qcom"
	fetch_vendor a630_sqe.fw qcom/a630_sqe.fw LF 'A610 GPU SQE microcode (#180)' 'Qualcomm; linux-firmware may ship qcom/a630_sqe.fw (LICENSE.qcom = Qualcomm agreement in linux-firmware 20260319 copyright, Redistributable-qcom: binary only, Qualcomm chipsets only, agreement .txt kept; no WHENCE on this host), a different build: a candidate only, untested on doha'
fi

# Modem partition: split ELF images and tqftpserv files
if [ -z "$MODEM_SRC" ]; then
	[ "$SKIP_M" = 1 ] || miss "--modem (GPU zap, ADSP, CDSP, modem, IPA, Venus, tqftpserv and Wi-Fi files); use --skip-modem to leave them out"
else
	names=$(src_list "$MODEM_SRC")
	want='a610_zap|adsp|cdsp|modem|ipa_fws|venus'
	[ "$TATEST" = 1 ] && want="$want|cmnlib|fpctzapp"
	declare -A use=([a610_zap]='GPU zap shader (#180)' [adsp]='ADSP, audio and sensors (#155, #156)'
		[cdsp]='CDSP (#87)' [modem]='modem MPSS (#150)' [ipa_fws]='IPA GSI firmware (#197)'
		[venus]='Venus video codec (#223)' [cmnlib]='QSEE common library (#130)' [fpctzapp]='FPC fingerprint TA (#130)')
	declare -A lic=([a610_zap]="$LIC_QM; linux-firmware has no SM6125 zap" [venus]="$LIC_QM; linux-firmware's venus-5.4 is signed for other SoCs"
		[ipa_fws]="$LIC_QM; linux-firmware has none for SM6125")
	for p in ${want//|/ }; do
		grep -qx "$p.mdt" <<< "$names" || { miss "$p.mdt in modem source"; continue; }
		for n in $(grep -E "^$p\.(mdt|b[0-9][0-9])$" <<< "$names"); do
			src_get "$MODEM_SRC" "$n" "$OUT/$DOHA/$n" || { drop "$DOHA/$n"; miss "$n"; continue; }
			put "$DOHA/$n" "$(src_label "$MODEM_SRC")/$n" P "${use[$p]}" "${lic[$p]:-$LIC_QM}"
		done
		[ "$(head -c4 "$OUT/$DOHA/$p.mdt" 2>/dev/null | od -An -tx1 | tr -d ' ')" = 7f454c46 ] || miss "$p.mdt is not ELF"
	done
	# served to the modem by tqftpserv
	for n in mcfg_hw.mbn mcfg_sw.mbn mbn_hw.txt mbn_sw.txt mbn_hw.dig mbn_sw.dig modemr.jsn modemuw.jsn wlanmdsp.mbn; do
		if src_get "$MODEM_SRC" "$n" "$OUT/$DOHA/$n"; then
			put "$DOHA/$n" "$(src_label "$MODEM_SRC")/$n" P 'modem carrier config / WLAN PD image (#150, #151)' "$LIC_QM"
		else drop "$DOHA/$n"; miss "$n in modem source"; fi
	done
	# Wi-Fi board data: doha's bdf, wrapped as ath10k board-2.bin
	WLAN_BDF=${WLAN_BDF:-bdwlan_doha_ipa.bin}
	WLAN_BOARD_NAME=${WLAN_BOARD_NAME:-bus=snoc,qmi-board-id=ff,qmi-chip-id=120,variant=Motorola_doha}
	ath=ath10k/WCN3990/hw1.0; mkdir -p "$OUT/$ath"
	if src_get "$MODEM_SRC" "$WLAN_BDF" "$SCRATCH/bdf" && python3 -I "$HERE/ath10k-board2.py" "$OUT/$ath/board-2.bin" "$WLAN_BOARD_NAME" "$SCRATCH/bdf"; then
		put "$ath/board-2.bin" "$(src_label "$MODEM_SRC")/$WLAN_BDF ($(sha256sum < "$SCRATCH/bdf" | cut -c1-16)) as $WLAN_BOARD_NAME" P 'Wi-Fi calibration board data (#151)' "Qualcomm/Motorola factory calibration: not redistributable (linux-firmware's board-2.bin has other boards only)"
	else drop "$ath/board-2.bin"; miss "$WLAN_BDF (board-2.bin)"; fi
fi

# Bluetooth: every WCN3950 (cm*) file, so another ROM revision finds its own
if [ -z "$BT_SRC" ]; then
	[ "$SKIP_B" = 1 ] || miss "--bt (WCN3950 Bluetooth files); use --skip-bt to leave them out"
else
	mkdir -p "$OUT/qca"
	names=$(src_list "$BT_SRC" | grep -E '^cm(btfw[0-9]+\.tlv|nv[0-9]+[a-z]?\.bin)$' || true)
	for need in cmbtfw12.tlv cmnv12.bin; do grep -qx $need <<< "$names" || miss "$need in bluetooth source"; done
	for n in $names; do
		src_get "$BT_SRC" "$n" "$OUT/qca/$n" || { drop "qca/$n"; miss "$n"; continue; }
		put "qca/$n" "$(src_label "$BT_SRC")/$n" LF 'WCN3950 Bluetooth patch/NVM (#152)' 'Qualcomm; linux-firmware may ship qca/cmbtfw12.tlv, cmnv12.bin (LICENSE.qcom = Qualcomm agreement in linux-firmware 20260319 copyright, Redistributable-qcom: binary only, Qualcomm chipsets only, agreement .txt kept; no WHENCE on this host); the phone copy differs from it (checked 2026-12-14); a candidate only, untested on doha'
	done
fi

# linux-firmware files (open or redistributable, not read from the phone)
# lf_get NAME DEST CHECK: decompress to a scratch file, check it, and move
# it into place only then; prints the source path. Fails (= missing) on a
# missing, empty or implausible file. CHECK: ath10k | rgdb | p7s
lf_get() {
	local c tmp=$SCRATCH/lf.tmp magic
	for c in "$LF/$1" "$LF/$1.zst" "$LF/$1.xz"; do
		[ -f "$c" ] || continue
		case $c in
		*.zst) need zstd; zstd -q -dc "$c" > "$tmp" ;;
		*.xz) need xz; xz -dc "$c" > "$tmp" ;;
		*) cat "$c" > "$tmp" ;;
		esac || { rm -f "$tmp"; echo "extract: cannot read $c" >&2; return 1; }
		[ -s "$tmp" ] || { rm -f "$tmp"; echo "extract: $c is empty" >&2; return 1; }
		case $3 in
		ath10k) magic=$(head -c10 "$tmp") ; [ "$magic" = QCA-ATH10K ] ;;
		rgdb) [ "$(head -c4 "$tmp")" = RGDB ] ;;
		p7s) [ "$(head -c1 "$tmp" | od -An -tx1 | tr -d ' ')" = 30 ] ;;	# DER SEQUENCE
		esac || { rm -f "$tmp"; echo "extract: $c does not look like $3 data" >&2; return 1; }
		mkdir -p "$(dirname "$OUT/$2")"
		mv "$tmp" "$OUT/$2" || return 1
		echo "$c"; return 0
	done
	return 1
}
if [ -n "$MODEM_SRC" ]; then
	ath=ath10k/WCN3990/hw1.0
	if s=$(lf_get $ath/firmware-5.bin $ath/firmware-5.bin ath10k); then
		put $ath/firmware-5.bin "$s" O 'ath10k feature flags for WCN3990 family (#151)' 'linux-firmware, LICENSE.QualcommAtheros_ath10k = Redistributable-QualcommAtheros_ath10k in linux-firmware 20260319 copyright: binary, unmodified, Qualcomm Atheros chipsets only; no WHENCE on this host'
	else miss "$LF/$ath/firmware-5.bin"; fi
	for f in regulatory.db regulatory.db.p7s; do
		case $f in *.p7s) chk=p7s ;; *) chk=rgdb ;; esac
		if s=$(lf_get $f $f $chk); then put $f "$s" O 'cfg80211 regulatory database (#186)' 'wireless-regdb, ISC licence = wireless-regdb copyright file: copies must keep the copyright and permission notice; no WHENCE on this host'
		else miss "$LF/$f"; fi
	done
fi

echo "extract: $(($(wc -l < "$MAN") - 1)) files, $(du -sb "$OUT" | cut -f1) bytes in $OUT (manifest: $MAN)"
if [ "$missing" -gt 0 ] && [ "$ALLOW_MISSING" != 1 ]; then
	echo "extract: $missing item(s) missing; --allow-missing stages what exists" >&2; exit 1
fi

# COMPLETE marks a run that finished: stage-firmware.sh refuses a reused
# FW_STAGE dir without it (an aborted run leaves a partial tree), and
# prints these source labels so the reuse is visible.
{
	for v in "${VENDOR_SRCS[@]:-}"; do [ -n "$v" ] && echo "vendor: $(src_label "$v")"; done
	[ -z "$MODEM_SRC" ] || echo "modem: $(src_label "$MODEM_SRC")"
	[ -z "$BT_SRC" ] || echo "bt: $(src_label "$BT_SRC")"
	echo "linux-firmware: $LF"
	echo "missing: $missing"
} > "$OUT/COMPLETE"
