#!/bin/bash
# Stage the firmware files of the Android image that are open data and not on
# the phone (doha_android#1091, docs/mainline/FIRMWARE.md):
#   ath10k/WCN3990/hw1.0/firmware-5.bin  feature flags, from linux-firmware
#   regulatory.db, regulatory.db.p7s     from upstream wireless-regdb
# Everything else is read from the phone's own partitions, or comes straight
# from the vendor tree (device.mk). Needs no partition image.
#
# Usage: stage-open-firmware.sh DEST REGDB_DIR
#   DEST       is emptied first; gets lib/firmware/...
#   REGDB_DIR  where fetch-regdb.sh put the database
#   LINUX_FIRMWARE=DIR  default: the host's /lib/firmware (.zst and .xz are ok)
set -euo pipefail

DEST=${1:?usage: $0 DEST REGDB_DIR} REGDB=${2:?usage: $0 DEST REGDB_DIR}
LF=${LINUX_FIRMWARE:-/lib/firmware}
ath=ath10k/WCN3990/hw1.0
die() { echo "stage-open-firmware: $*" >&2; exit 1; }

# Never empty a directory that is something else
case $DEST in */*-firmware|*/*-firmware/) ;; *) die "DEST must end in -firmware: $DEST" ;; esac
for f in regulatory.db regulatory.db.p7s; do [ -s "$REGDB/$f" ] || die "no $REGDB/$f"; done

tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
if [ -f "$LF/$ath/firmware-5.bin" ]; then cat "$LF/$ath/firmware-5.bin"
elif [ -f "$LF/$ath/firmware-5.bin.zst" ]; then zstd -q -dc "$LF/$ath/firmware-5.bin.zst"
elif [ -f "$LF/$ath/firmware-5.bin.xz" ]; then xz -dc "$LF/$ath/firmware-5.bin.xz"
else die "no $LF/$ath/firmware-5.bin (Debian: firmware-atheros, Ubuntu: linux-firmware; or LINUX_FIRMWARE=DIR)"
fi > "$tmp"
[ "$(head -c10 "$tmp")" = QCA-ATH10K ] || die "$LF/$ath/firmware-5.bin* is not an ath10k file"

rm -rf "$DEST"
mkdir -p "$DEST/lib/firmware/$ath"
install -m 0644 "$tmp" "$DEST/lib/firmware/$ath/firmware-5.bin"
install -m 0644 "$REGDB/regulatory.db" "$REGDB/regulatory.db.p7s" "$DEST/lib/firmware/"
