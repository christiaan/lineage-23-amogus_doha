#!/system/bin/sh
# doha on a mainline kernel (doha_android#231): set the kernel's read-only
# flag on the named partitions, before anything mounts or serves them.
#
#	doha-partition-ro persist modemst1 ...
#
# persist and the modem's EFS hold this phone's calibration and IDs and
# must never be written. The block layer then refuses a write (EPERM) until
# the next reboot; LineageOS is not affected. Run by init on every boot
# (doha-modem.rc, doha-sensors.rc), at post-fs. vendor.doha.ro.<name>=1
# tells the rc files that the flag is set: they mount persist and fsg only
# then, because even a ro,noload mount of ext4 writes (orphan cleanup) when
# the block device is writable. A script of its own, because the ioctl
# needs CAP_SYS_ADMIN and nothing else those services do does.
# DOHA_BYNAME: host selftest override only (tests/modem-helpers-selftest.sh);
# unset it is /dev/block/by-name.
byname=${DOHA_BYNAME:-/dev/block/by-name}
rc=0
for p in "$@"; do
	dev=$byname/$p
	if ! blockdev --setro "$dev" || [ "$(blockdev --getro "$dev")" != 1 ]; then
		log -p e -t doha-partition-ro "$dev: could not make it read-only"
		rc=1
	else
		setprop "vendor.doha.ro.$p" 1
	fi
done
exit $rc
