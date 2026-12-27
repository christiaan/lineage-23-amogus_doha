#!/system/bin/sh
# doha on a mainline kernel (doha_android#222): run once by init before
# tqftpserv starts (doha-modem.rc).
#
# Motorola's modem asks tqftpserv for /readwrite/<file> (shob.bin and
# others) at boot and goes offline when they are missing. On stock and
# LineageOS /readwrite is the persist partition's rfs/msm/mpss/, so this
# copies that directory into tqftpserv's readwrite directory
# (/data/vendor/tmp/tqftpserv, see translate.c). Each phone copies its
# own persist, so the image holds none of it and it works on any doha
# variant. Like postmarketOS' moto-modem-rfs-setup and tqftpserv's
# tqftpserv-populate-readwrite.
#
# persist holds per-device calibration and IDs and must never be
# written: doha-modem.rc sets the kernel read-only flag first
# (doha-partition-ro), then init mounts it ro,noload (plain ro can still
# replay the ext4 journal, which writes) on /mnt/vendor/persist-ro for the
# time this runs. SELinux lets only init mount, and no vendor service
# ignore file modes, so this runs as the files' owner (uid 2903, the modem
# on stock). Nothing is logged but counts.
#
# Only when the destination has no .complete marker (first boot after a
# wipe): later boots keep the files the modem changed in /data.
# DOHA_PERSIST_RO, DOHA_RFS_DST: host selftest overrides only
# (tests/doha-init-helpers-selftest.sh); unset they are the device paths.
mnt=${DOHA_PERSIST_RO:-/mnt/vendor/persist-ro}
dst=${DOHA_RFS_DST:-/data/vendor/tmp/tqftpserv}
tag=doha-modem-rfs

umask 077
tmp=$dst.new
if [ -f "$dst/.complete" ]; then
	log -p i -t $tag "$dst complete, keeping the modem's files"
	exit 0
fi
rm -rf "$tmp"
mkdir -p "$tmp" && chmod 0700 "$tmp"
if [ -d "$mnt/rfs/msm/mpss" ] && cp -a "$mnt/rfs/msm/mpss/." "$tmp/"; then
	n=$(ls -A "$tmp" | wc -l)
	touch "$tmp/.complete"
	# $dst exists (empty or partial, made by init): replace it atomically-ish
	rm -rf "$dst" && mv "$tmp" "$dst" &&
		log -p i -t $tag "copied $n entries from persist rfs/msm/mpss"
else
	log -p e -t $tag "copy from persist rfs/msm/mpss failed, /readwrite stays empty"
	rm -rf "$tmp"
fi
mkdir -p "$dst" && chmod 0700 "$dst"
exit 0
