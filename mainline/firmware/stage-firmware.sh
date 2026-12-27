#!/bin/bash
# Stage the firmware blobs the doha mainline kernel asks for, at build
# time, for the boot 5 initramfs (Forgejo #87, docs/mainline/BOOT5.md).
#
# Usage: stage-firmware.sh DEST
#
# Writes DEST/lib/firmware/... with the paths and names the kernel and
# the doha DT expect, plus:
#   DEST/cpio.list   gen_init_cpio lines (dirs + files) for mainline/build.sh
#   DEST/MANIFEST    size, sha256, mainline path and source of every file
#
# The partition and vendor-tree files are read by extract.sh, not here
# (#259, docs/mainline/FIRMWARE.md): this script copies the image's subset
# from its staging dir (FW_STAGE=DIR to reuse one, else it runs extract.sh
# into a scratch dir). Only the EFS copies and the sensor registry, which
# are per phone, are still read from the partition images below.
#
# Sources, all read only:
#   VENDOR     LineageOS vendor tree (touch firmware, GPU SQE microcode),
#              default ~/android/doha-24.0/vendor/motorola
#   MODEM_IMG  the phone's modem partition (ext4, /image/*): GPU zap
#              shader, ADSP, CDSP. Default: the test unit's backup
#              ~/doha/backup-20261110-<test-unit>/partitions/modem_a.img.zst,
#              else the stock ~/doha/stock-reteu-417/fw/NON-HLOS.bin.
#              .zst images are decompressed to a temporary file; the ext4
#              image is only read, with debugfs (no mount, no -w).
#   FW_DSP=0   leave ADSP and CDSP out (they auto-boot once their firmware
#              is found; 0 keeps boot 4's "probe only" behaviour)
#   BT_IMG     the phone's bluetooth partition (ext2, /image/*): the
#              WCN3950 Bluetooth patch and NVM files (qca/cmbtfw*.tlv,
#              qca/cmnv*.bin, #152, docs/mainline/BLUETOOTH.md). Default:
#              ~/doha/backup-20261110-<test-unit>/partitions/bluetooth_a.img.zst,
#              else the stock ~/doha/stock-reteu-417/fw/BTFM.bin. Read
#              like MODEM_IMG. FW_BT=0 leaves Bluetooth out.
#   FW_MODEM=1 the modem (#150, docs/mainline/MODEM.md): modem.mdt and
#              .b00-.b29 (~61 MB), the files tqftpserv serves to it
#              (mcfg_hw/sw.mbn, mbn_*.txt/.dig, modemr/modemuw.jsn,
#              wlanmdsp.mbn for the WLAN PD) from MODEM_IMG, and copies
#              of the EFS partitions into DEST/efs/ for rmtfs -r:
#              modemst1, modemst2, fsc, fsg_$EFS_SLOT from EFS_DIR
#              (default: the test unit's backup
#              ~/doha/backup-20261110-<test-unit>/partitions, *.img.zst;
#              EFS_SLOT=a), and their phone's serial into
#              DEST/efs/serial (EFS_SERIAL, default from the backup
#              folder's name): the init starts the modem only when the
#              bootloader reports that serial. FW_MODEM=0 leaves all of
#              it out.
#   (IPA)      with FW_MODEM=1 also ipa_fws.mdt and .b00-.b04 (~26 KB,
#              #197, docs/mainline/MODEM.md): the IPA's GSI/microcontroller
#              firmware, loaded by the AP through PAS (firmware-name in
#              the IPA node), from MODEM_IMG's /image like the modem's.
#   (Venus)    with FW_MODEM=1 also venus.mdt and .b00-.b04 (#223,
#              docs/mainline/VIDEO.md): the video codec firmware
#              (VIDEO.VE.5.4-00032), loaded by the AP through PAS (the
#              Venus node's firmware-name), from MODEM_IMG's /image like
#              the modem's and the IPA's.
#   FW_EFS=0   with FW_MODEM=1: the modem firmware without the EFS copies
#              and the serial (default 1 with FW_MODEM=1). For the
#              Android product (#184), whose rmtfs reads each phone's own
#              EFS partitions.
#   FW_WIFI=1  Wi-Fi (#151, docs/mainline/WIFI.md), default on with
#              FW_MODEM=1 (the WLAN firmware runs on the modem):
#              ath10k/WCN3990/hw1.0/firmware-5.bin from linux-firmware
#              (from LINUX_FIRMWARE, default the host's /lib/firmware,
#              .zst/.xz ok; only feature flags, no code) and board-2.bin, built by
#              ath10k-board2.py from MODEM_IMG's /image/$WLAN_BDF
#              (default bdwlan_doha_ipa.bin, the file Motorola's
#              cnss-daemon picks for doha) under the board name
#              WLAN_BOARD_NAME (default
#              bus=snoc,qmi-board-id=ff,qmi-chip-id=120,variant=Motorola_doha:
#              the WCN3950's chip id, no board id in its OTP, and the
#              DT's qcom,calibration-variant).
#   REGDB_DIR  with FW_WIFI=1: a directory with cfg80211's
#              regulatory.db and regulatory.db.p7s (fetch-regdb.sh,
#              upstream wireless-regdb, #186), staged as
#              lib/firmware/regulatory.db(.p7s). Unset: left out
#              (cfg80211 then keeps the world regulatory domain).
#   FW_SENSORS=1  the ADSP sensors PD's file tree for hexagonrpcd (#156,
#              docs/mainline/SENSORS.md), default on with FW_DSP=1:
#              mainline/sensors/make-hexagonrpcd-tree.sh into
#              DEST/usr/share/qcom/sm6125/Motorola/doha (sns_reg.conf
#              from VENDOR, the soc0 shim, and the sensor registry from
#              PERSIST_IMG, default the test unit's persist backup
#              ~/doha/backup-20261110-<test-unit>/partitions/persist.img.zst,
#              read with debugfs). The registry holds that unit's factory
#              calibration; its serial goes to .../doha/serial so the init
#              can say whether it runs on that phone.
#   FW_TATEST=1  the FPC fingerprint trusted app and the 32-bit QSEE
#              common library (fpctzapp.mdt/.b00-.b07, cmnlib.mdt/.b00-
#              .b05, ~2.6 MB) from MODEM_IMG, for the kernel's TA load
#              test (doha.tatest=1, #130, docs/clean-room/
#              fingerprint-mainline.md). Default 0.
#   FW_ALLOW_MISSING=1  stage what exists instead of failing
#
# Never commit or publish the output: it is Qualcomm/Motorola firmware,
# the EFS copies hold the phone's own IMEI and calibration, and the
# sensor registry its sensor calibration.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
DEST=${1:?usage: $0 DEST}
VENDOR=${VENDOR:-$HOME/android/doha-24.0/vendor/motorola}
FW_DSP=${FW_DSP:-1}
FW_BT=${FW_BT:-1}
FW_MODEM=${FW_MODEM:-1}
FW_SENSORS=${FW_SENSORS:-$FW_DSP}
if [ "$FW_SENSORS" = 1 ] && [ "$FW_DSP" != 1 ]; then
	echo "stage-firmware: FW_SENSORS=1 needs FW_DSP=1 (the sensors run on the ADSP); leaving the sensors out" >&2
	FW_SENSORS=0
fi
PERSIST_IMG=${PERSIST_IMG:-$HOME/doha/backup-20261110-<test-unit>/partitions/persist.img.zst}
REGISTRY_TAR=${REGISTRY_TAR:-}	# instead of PERSIST_IMG (make-hexagonrpcd-tree.sh)
FW_WIFI=${FW_WIFI:-$FW_MODEM}
if [ "$FW_WIFI" = 1 ] && [ "$FW_MODEM" != 1 ]; then
	echo "stage-firmware: FW_WIFI=1 needs FW_MODEM=1 (the WLAN firmware runs on the modem); leaving Wi-Fi out" >&2
	FW_WIFI=0
fi
LINUX_FIRMWARE=${LINUX_FIRMWARE:-/lib/firmware}
REGDB_DIR=${REGDB_DIR:-}
FW_EFS=${FW_EFS:-$FW_MODEM}
EFS_DIR=${EFS_DIR:-$HOME/doha/backup-20261110-<test-unit>/partitions}
# The phone the EFS belongs to; the init starts the modem only when the
# bootloader reports this serial. Default: from backup-<date>-<serial>.
EFS_SERIAL=${EFS_SERIAL:-$(basename "$(dirname "$EFS_DIR")" |
	sed -n 's/^backup-[0-9]*-\([A-Za-z0-9]*\)$/\1/p')}
EFS_SLOT=${EFS_SLOT:-a}
FW_TATEST=${FW_TATEST:-0}
FW_ALLOW_MISSING=${FW_ALLOW_MISSING:-0}
if [ -z "${MODEM_IMG:-}" ]; then
	for c in "$HOME/doha/backup-20261110-<test-unit>/partitions/modem_a.img.zst" \
		"$HOME/doha/stock-reteu-417/fw/NON-HLOS.bin"; do
		[ -f "$c" ] && { MODEM_IMG=$c; break; }
	done
fi

if [ -z "${BT_IMG:-}" ]; then
	for c in "$HOME/doha/backup-20261110-<test-unit>/partitions/bluetooth_a.img.zst" \
		"$HOME/doha/stock-reteu-417/fw/BTFM.bin"; do
		[ -f "$c" ] && { BT_IMG=$c; break; }
	done
fi

case $(basename "$DEST") in
*firmware*) ;;
*) echo "stage-firmware: DEST must be a directory named *firmware* (it is wiped)"; exit 2 ;;
esac
# DEST is wiped below: it must not be, hold or sit inside any source (a
# FW_STAGE, EFS_DIR, REGDB_DIR, VENDOR or image directory equal to DEST
# would be deleted before it is read).
dest_abs=$(realpath -m -- "$DEST")
for src in "${FW_STAGE:-}" "$REGDB_DIR" "$EFS_DIR" "$VENDOR" "$LINUX_FIRMWARE" \
	"${MODEM_IMG:-}" "${BT_IMG:-}" "$PERSIST_IMG" "$REGISTRY_TAR"; do
	[ -n "$src" ] || continue
	src_abs=$(realpath -m -- "$src")
	if [[ $src_abs/ == "$dest_abs"/* || $dest_abs/ == "$src_abs"/* ]]; then
		echo "stage-firmware: DEST $DEST and source $src overlap (DEST is wiped); use another DEST" >&2
		exit 2
	fi
done
DOHA=lib/firmware/qcom/sm6125/motorola/doha
missing=0
rm -rf "$DEST"
mkdir -p "$DEST/$DOHA"
: > "$DEST/MANIFEST"

miss() { echo "stage-firmware: missing: $*" >&2; missing=$((missing + 1)); }

add() { # src, path under DEST, source label
	install -m 0644 "$1" "$DEST/$2"
	printf '%9s  %s  /%s  <- %s\n' "$(stat -c %s "$DEST/$2")" \
		"$(sha256sum < "$DEST/$2" | cut -c1-16)" "$2" "$3" >> "$DEST/MANIFEST"
}

# Everything from the phone's partitions (and linux-firmware) comes from
# extract.sh's staging dir (#259): the vendor tree, the modem and
# bluetooth partitions are read there and nowhere else. Use FW_STAGE=DIR
# for a dir that extract.sh already made (it needs its COMPLETE marker;
# MODEM_IMG, BT_IMG and VENDOR are then ignored); without it, extract.sh
# runs into a scratch dir under ${TMPDIR:-/tmp} that is removed on exit.
# extract.sh refuses to run as root; neither build.sh runs this as root
# (the Android container runs with --user), so no ALLOW_ROOT is passed. This block copies the subset the images use, with the same
# paths and bytes as before, and writes DEST/MANIFEST in its old format.
# Not copied although extract.sh stages them, because no image consumer
# reads them (device.mk takes aw8695 from the vendor tree; the cs35l41/
# cs48l32 DSP firmware is off): cs35l41-*, cs48l32-*, aw8695_haptic_*.
# regulatory.db(.p7s) are left to REGDB_DIR below (upstream wireless-
# regdb, not linux-firmware's copy).
STAGE=${FW_STAGE:-}
SCRATCH_STAGE=
if [ -z "$STAGE" ]; then
	SCRATCH_STAGE=$(mktemp -d "${TMPDIR:-/tmp}/doha-fw-extract.XXXXXX")
	trap 'rm -rf "${SCRATCH_STAGE:?}"' EXIT
	STAGE=$SCRATCH_STAGE/stage
	xargs_=(--out "$STAGE" --allow-missing --linux-firmware "$LINUX_FIRMWARE")
	vsrc=0
	for v in amogus_doha amogus; do
		[ -d "$VENDOR/$v" ] && { xargs_+=(--vendor "$VENDOR/$v"); vsrc=1; }
	done
	[ "$vsrc" = 1 ] || xargs_+=(--skip-vendor)
	if [ -n "${MODEM_IMG:-}" ] && [ -f "$MODEM_IMG" ]; then xargs_+=(--modem "$MODEM_IMG"); else xargs_+=(--skip-modem); fi
	if [ "$FW_BT" = 1 ] && [ -n "${BT_IMG:-}" ] && [ -f "$BT_IMG" ]; then xargs_+=(--bt "$BT_IMG"); else xargs_+=(--skip-bt); fi
	[ "$FW_TATEST" = 1 ] && xargs_+=(--tatest)
	# --allow-missing: what this script needs is checked below, per
	# FW_* switch (extract.sh also reports files no image uses)
	"$HERE/extract.sh" "${xargs_[@]}" 2> "$SCRATCH_STAGE/extract.log" || {
		rc=$?
		cat "$SCRATCH_STAGE/extract.log" >&2
		echo "stage-firmware: extract.sh failed ($rc)" >&2
		exit "$rc"
	}
	grep -E '^extract: (missing|/)' "$SCRATCH_STAGE/extract.log" >&2 || true
fi
if [ -z "$SCRATCH_STAGE" ]; then
	[ -f "$STAGE/COMPLETE" ] || { echo "stage-firmware: FW_STAGE=$STAGE has no COMPLETE marker (extract.sh did not finish there)" >&2; exit 2; }
	echo "stage-firmware: reusing FW_STAGE=$STAGE (MODEM_IMG, BT_IMG and VENDOR are ignored); sources:" >&2
	sed 's/^/stage-firmware:   /' "$STAGE/COMPLETE" >&2
fi
[ -f "$STAGE/MANIFEST.tsv" ] || { echo "stage-firmware: $STAGE has no MANIFEST.tsv (extract.sh output)" >&2; exit 2; }

want='a610_zap'
[ "$FW_DSP" = 1 ] && want="$want|adsp|cdsp"
[ "$FW_MODEM" = 1 ] && want="$want|modem|ipa_fws|venus"
[ "$FW_TATEST" = 1 ] && want="$want|cmnlib|fpctzapp"
extra=
[ "$FW_MODEM" = 1 ] && extra="mcfg_hw.mbn mcfg_sw.mbn mbn_hw.txt mbn_sw.txt mbn_hw.dig mbn_sw.dig modemr.jsn modemuw.jsn wlanmdsp.mbn"
ATH=ath10k/WCN3990/hw1.0

# keep PATH (relative to the staging dir): is it part of the image set?
keep() {
	local b=${1##*/} p
	case $1 in
	$DOHA_REL/focaltech-ft8719-a0-0000-doha.bin|$DOHA_REL/ds_Himax_firmware.bin|qcom/a630_sqe.fw) return 0 ;;
	$DOHA_REL/*)
		for p in ${want//|/ }; do
			[[ $b =~ ^$p\.(mdt|b[0-9][0-9])$ ]] && return 0
		done
		for p in $extra; do [ "$b" = "$p" ] && return 0; done
		return 1 ;;
	ath10k/WCN3990/hw1.0/board-2.bin|ath10k/WCN3990/hw1.0/firmware-5.bin) [ "$FW_WIFI" = 1 ] ;;
	qca/cm*) [ "$FW_BT" = 1 ] ;;
	*) return 1 ;;
	esac
}
DOHA_REL=qcom/sm6125/motorola/doha
while IFS=$'\t' read -r _ _ rel src _; do
	keep "$rel" || continue
	# the path comes from extract.sh's table: no "..", no absolute path
	case $rel in
	/*|..|../*|*/..|*/../*|*[[:cntrl:]]*) miss "unsafe path in $STAGE/MANIFEST.tsv: $rel"; continue ;;
	esac
	[ -f "$STAGE/$rel" ] || { miss "$rel (listed in $STAGE/MANIFEST.tsv, no file)"; continue; }
	mkdir -p "$DEST/lib/firmware/$(dirname "$rel")"
	install -m 0644 "$STAGE/$rel" "$DEST/lib/firmware/$rel"
	printf '%9s  %s  /%s  <- %s\n' "$(stat -c %s "$DEST/lib/firmware/$rel")" \
		"$(sha256sum < "$DEST/lib/firmware/$rel" | cut -c1-16)" "lib/firmware/$rel" "$src" >> "$DEST/MANIFEST"
done < <(tail -n +2 "$STAGE/MANIFEST.tsv")

# what the image set needs, whatever extract.sh found
need_file() { [ -s "$DEST/lib/firmware/$1" ] || miss "$1 (extract.sh staging dir)"; }
for f in focaltech-ft8719-a0-0000-doha.bin ds_Himax_firmware.bin; do need_file "$DOHA_REL/$f"; done
need_file qcom/a630_sqe.fw
for p in ${want//|/ }; do
	need_file "$DOHA_REL/$p.mdt"
	[ -f "$DEST/lib/firmware/$DOHA_REL/$p.mdt" ] || continue
	[ "$(head -c4 "$DEST/lib/firmware/$DOHA_REL/$p.mdt" | od -An -tx1 | tr -d ' ')" = 7f454c46 ] ||
		miss "$p.mdt is not an ELF file"
done
for n in $extra; do need_file "$DOHA_REL/$n"; done
if [ "$FW_WIFI" = 1 ]; then need_file $ATH/board-2.bin; need_file $ATH/firmware-5.bin; fi
if [ "$FW_BT" = 1 ]; then need_file qca/cmbtfw12.tlv; need_file qca/cmnv12.bin; fi

# cfg80211's regulatory database (open data from wireless-regdb, not the
# phone's): the kernel checks regulatory.db.p7s against its built-in keys.
if [ "$FW_WIFI" = 1 ] && [ -n "$REGDB_DIR" ]; then
	for f in regulatory.db regulatory.db.p7s; do
		if [ -s "$REGDB_DIR/$f" ]; then
			install -m 0644 "$REGDB_DIR/$f" "$DEST/lib/firmware/$f"
			printf '%9s  %s  /%s  <- %s\n' "$(stat -c %s "$DEST/lib/firmware/$f")" \
				"$(sha256sum < "$DEST/lib/firmware/$f" | cut -c1-16)" "lib/firmware/$f" \
				"$REGDB_DIR/$f (wireless-regdb $(cut -d' ' -f1 "$REGDB_DIR/VERSION" 2>/dev/null || echo '?'))" >> "$DEST/MANIFEST"
		else
			miss "$REGDB_DIR/$f"
		fi
	done
fi

# EFS copies for rmtfs, which runs read-only (-r -o /efs) on these files
# in the initramfs and never opens a block device. File names are rmtfs'
# own (storage.c: modem_fs1, modem_fs2, modem_fsc, modem_fsg).
if [ "$FW_MODEM" = 1 ] && [ "$FW_EFS" = 1 ]; then
	mkdir -p "$DEST/efs"
	for p in modemst1:modem_fs1 modemst2:modem_fs2 fsc:modem_fsc "fsg_$EFS_SLOT:modem_fsg"; do
		s=$EFS_DIR/${p%%:*}.img.zst
		if [ -f "$s" ]; then
			zstd -q -dc "$s" > "$DEST/efs/${p#*:}"
			chmod 0600 "$DEST/efs/${p#*:}"
			printf '%9s  %s  /%s  <- %s\n' "$(stat -c %s "$DEST/efs/${p#*:}")" \
				"(EFS, not hashed)" "efs/${p#*:}" "$(basename "$s")" >> "$DEST/MANIFEST"
		else
			miss "$s"
		fi
	done
	if [ -n "$EFS_SERIAL" ]; then
		echo "$EFS_SERIAL" > "$DEST/efs/serial"
		echo "      serial  $EFS_SERIAL  /efs/serial (the init starts the modem only on this phone)" >> "$DEST/MANIFEST"
	else
		miss "EFS_SERIAL (not in EFS_DIR's backup-<date>-<serial> name; set it)"
	fi
fi

# hexagonrpcd's tree for the sensors PD (read only to the DSP)
SNS_TREE=usr/share/qcom/sm6125/Motorola/doha
if [ "$FW_SENSORS" = 1 ]; then
	sns_src=${REGISTRY_TAR:-$PERSIST_IMG}
	if [ -f "$sns_src" ]; then
		mkdir -p "$DEST/$(dirname "$SNS_TREE")"
		if PERSIST_IMG=$PERSIST_IMG REGISTRY_TAR=$REGISTRY_TAR VENDOR_TREE=$VENDOR QUIET=1 \
			"$HERE/../sensors/make-hexagonrpcd-tree.sh" "$DEST/$SNS_TREE" >> "$DEST/MANIFEST"; then
			# the serial is known only for a backup-<date>-<serial>/partitions image
			sns_serial=
			[ -z "$REGISTRY_TAR" ] &&
				sns_serial=$(basename "$(dirname "$(dirname "$PERSIST_IMG")")" |
					sed -n 's/^backup-[0-9]*-//p')
			echo "${sns_serial:-unknown}" > "$DEST/$SNS_TREE/serial"
			echo "      /$SNS_TREE <- $(basename "$sns_src") (registry of ${sns_serial:-unknown}), $VENDOR" >> "$DEST/MANIFEST"
		else
			rm -rf "$DEST/usr"
			miss "hexagonrpcd tree (make-hexagonrpcd-tree.sh failed)"
		fi
	else
		miss "$sns_src"
	fi
fi

# gen_init_cpio list: every directory, then every file. efs/ only exists
# with FW_MODEM=1, usr/ with FW_SENSORS=1, and find on a missing path
# fails the pipeline (set -e).
tops=lib
ftops=lib
[ -d "$DEST/usr" ] && tops="$tops usr" && ftops="$ftops usr"
[ -d "$DEST/efs" ] && tops="$tops efs"
{
	(cd "$DEST" && find $tops -type d | sort) | while read -r d; do
		echo "dir /$d 0755 0 0"
	done
	(cd "$DEST" && find $ftops -type f | sort) | while read -r f; do
		echo "file /$f $DEST/$f 0644 0 0"
	done
	if [ -d "$DEST/efs" ]; then
		(cd "$DEST" && find efs -type f | sort) | while read -r f; do
			echo "file /$f $DEST/$f 0600 0 0"
		done
	fi
} > "$DEST/cpio.list"

files=$(cd "$DEST" && find $tops -type f | wc -l)
bytes=$(cd "$DEST" && find $tops -type f -printf '%s\n' | awk '{s += $1} END {print s + 0}')
echo "stage-firmware: $files files, $bytes bytes in $DEST (manifest: $DEST/MANIFEST)"
if [ "$files" -eq 0 ]; then
	echo "stage-firmware: nothing staged (0 files); not a success even with FW_ALLOW_MISSING=1" >&2
	exit 1
fi
if [ "$missing" -gt 0 ] && [ "$FW_ALLOW_MISSING" != 1 ]; then
	echo "stage-firmware: $missing item(s) missing; set FW_ALLOW_MISSING=1 to build without them" >&2
	exit 1
fi
