#!/vendor/bin/sh
# doha on a mainline kernel (doha_android#225, S3): run once per boot by
# init (doha-sensors.rc) before hexagonrpcd starts.
#
# hexagonrpcd serves the ADSP's sensors PD a file tree (the "HexagonFS"
# of linux-msm/hexagonrpc, -R <dir>): sensors/sns_reg.conf, sensors/config,
# sensors/registry, socinfo. This builds it in /data/vendor/sensors/tree:
# - sensors/sns_reg.conf: Motorola's file, in the image as
#   /vendor/etc/hexagonrpcd/sensors/sns_reg.conf (device.mk);
# - sensors/config: empty, as on the 4.14 build (SENSORS.md, #132);
# - socinfo/: the six /sys/devices/soc0 values the DSP reads, as seen on
#   4.14 (mainline's socinfo has only two of them in sysfs, and
#   hexagonrpcd never reads the kernel's anyway; SENSORS.md);
# - sensors/registry: a copy of THIS phone's persist
#   sensors/registry/registry (its own factory calibration), so the image
#   holds none of it and it works on any doha. Like doha-modem-rfs.
#
# persist holds per-device calibration and IDs and must never be
# written: doha-sensors.rc sets the kernel read-only flag first
# (doha-partition-ro), then init mounts it ro,noload on
# /mnt/vendor/persist-sns while this runs. SELinux lets only init mount, and
# no vendor service ignore file modes, so this runs as the files' owner,
# system. Nothing but counts is logged. hexagonrpcd serves the tree read only, so the DSP's
# registry writes (calibration updates) are dropped (S8 later).
#
# The read-only flag stays set until reboot, on purpose: fstab.doha does
# not mount persist, so nothing else needs it writable. If persist is
# ever added to fstab (S8 or others), mount it ro there too: a rw mount
# would fail with EROFS, and fs_mgr runs before this script, so a rw
# mount made there would make this one fail instead (registry empty).
mnt=${DOHA_SENSORS_MNT:-/mnt/vendor/persist-sns}
tree=${DOHA_SENSORS_TREE:-/data/vendor/sensors/tree}
tag=doha-sensors-prep
src=${DOHA_SENSORS_SRC:-/vendor/etc/hexagonrpcd}

umask 077
# Hard bound (#232): a read from persist or /data that stalls must not hold
# up boot. init starts this as a oneshot service and does not wait for it
# (doha-sensors.rc); this outer run re-runs the script under `timeout -s
# KILL` and then ALWAYS sets vendor.doha.sensors.prep=done, which is what
# doha-sensors.rc waits for before it unmounts persist and starts
# hexagonrpcd. After a kill the registry is "failed" and hexagonrpcd still
# starts, on the previous tree if there is one (sensors degrade, boot goes
# on). A process stuck in uninterruptible I/O survives even SIGKILL: init
# does not wait for it either, and the property is set once timeout gives up.
if [ -z "$DOHA_SENSORS_PREP_INNER" ]; then
	DOHA_SENSORS_PREP_INNER=1 timeout -s KILL "${DOHA_SENSORS_PREP_TMO:-30}" "${DOHA_SH:-/vendor/bin/sh}" "$0"
	rc=$?
	if [ $rc = 137 ] || [ $rc = 124 ]; then
		log -p e -t $tag "timed out after ${DOHA_SENSORS_PREP_TMO:-30} s (exit $rc), killed"
		echo "$tag: timed out, killed" > "${DOHA_KMSG:-/dev/kmsg}" 2>/dev/null
		setprop vendor.doha.sensors.registry failed
		# Killed between the two renames: put the only good tree back.
		[ -d "$tree" ] || [ ! -d "$tree.old" ] || mv "$tree.old" "$tree"
		rm -rf "$tree.new"
	fi
	setprop vendor.doha.sensors.prep done
	exit $rc
fi
# vendor.doha.sensors.registry: none (persist has no registry: normal on a
# unit without one), persist (copied), failed (prep failed or the copy did
# not complete; doha-sensors.rc logs it). The tree is built in $tree.new and
# swapped in by two renames, the old one removed only afterwards.
setprop vendor.doha.sensors.registry none
fail() {
	setprop vendor.doha.sensors.registry failed
	echo "$tag: $1" > "${DOHA_KMSG:-/dev/kmsg}" 2>/dev/null
	rm -rf "$tree.new"
	exit 1
}
# A crash between the two renames of an earlier boot left only $tree.old.
if [ ! -d "$tree" ] && [ -d "$tree.old" ]; then
	if ! mv "$tree.old" "$tree"; then
		# $tree.old is then the only good tree: leave it for the next boot.
		log -p e -t $tag "cannot restore $tree.old, keeping it"
		fail "cannot restore $tree.old, keeping it"
	fi
fi
rm -rf "$tree.new" "$tree.old"
mkdir -p "$tree.new/sensors/config" "$tree.new/sensors/registry" "$tree.new/socinfo" ||
	fail "cannot create $tree.new"
if ! cp "$src/sensors/sns_reg.conf" "$tree.new/sensors/sns_reg.conf"; then
	log -p e -t $tag "$src/sensors/sns_reg.conf missing from the image"
	fail "sns_reg.conf missing from the image"
fi
# Values read on the 4.14 build of the test unit (make-hexagonrpcd-tree.sh).
echo IDP > "$tree.new/socinfo/hw_platform"
echo Unknown > "$tree.new/socinfo/platform_subtype"
echo 0 > "$tree.new/socinfo/platform_subtype_id"
echo 65536 > "$tree.new/socinfo/platform_version"
echo 394 > "$tree.new/socinfo/soc_id"
echo 1.0 > "$tree.new/socinfo/revision"

rc=0
if [ -d "$mnt/sensors/registry/registry" ]; then
	# Plain -R: toybox cp -a can fail the owner/xattr preserve as system
	# although the data was copied. A failing cp is judged by the counts.
	cp -R "$mnt/sensors/registry/registry/." "$tree.new/sensors/registry/"
	cprc=$?
	want=$(ls -A "$mnt/sensors/registry/registry" | wc -l)
	n=$(ls -A "$tree.new/sensors/registry" | wc -l)
	# A failing cp may have truncated a file: names alone don't show it, so
	# then compare every file's size too (one "size name" line per file).
	same=1
	if [ $cprc != 0 ] && [ "$n" -eq "$want" ]; then
		a=$(cd "$mnt/sensors/registry/registry" && find . -type f -exec wc -c {} + | sort -k2)
		b=$(cd "$tree.new/sensors/registry" && find . -type f -exec wc -c {} + | sort -k2)
		[ "$a" = "$b" ] || same=0
	fi
	if [ "$n" -eq "$want" ] && [ $same = 1 ]; then
		[ $cprc = 0 ] || log -p w -t $tag "cp exited $cprc but all $n registry files are there"
		log -p i -t $tag "registry: $n files copied from persist"
		setprop vendor.doha.sensors.registry persist
	else
		# Not "registry empty": persist has one, the copy broke.
		log -p e -t $tag "registry copy failed (cp exit $cprc, $n of $want files)"
		rm -rf "$tree.new/sensors/registry"
		mkdir "$tree.new/sensors/registry"
		setprop vendor.doha.sensors.registry failed
		echo "$tag: registry copy failed ($n of $want files)" > "${DOHA_KMSG:-/dev/kmsg}" 2>/dev/null
		rc=1
	fi
else
	log -p e -t $tag "no sensors/registry/registry in persist (or it isn't mounted), registry empty"
fi
if [ -d "$tree" ]; then
	if [ $rc != 0 ]; then
		# Keep the last good tree (and its registry) rather than a broken one.
		log -p w -t $tag "keeping the previous tree"
		rm -rf "$tree.new"
		exit 1
	fi
	mv "$tree" "$tree.old" || fail "cannot move the old tree aside"
fi
mv "$tree.new" "$tree" || { [ -d "$tree.old" ] && mv "$tree.old" "$tree"; fail "cannot move the new tree in"; }
rm -rf "$tree.old"
exit $rc
