#!/vendor/bin/sh
# doha on a mainline kernel (doha_android#239): loads the front camera's
# drivers and switches the hardware on, the steps of mainline/camera/
# camera-phone.sh. Output goes to the kernel log, so that pstore shows the
# last step after a hang. Nothing is undone on a failure: these drivers must
# not be unloaded (docs/mainline/CAMERA.md 3.8), and without the "ready" state
# the camera HAL doesn't start.
#
# The marker (doha_android#347) holds "N BUILD": N attempts since the last good
# run, the last one in the build made at BUILD. It is on the disk before the
# first module loads, and removed when the HAL has run for a while. A hang, a
# restart, a failed step or a HAL that stops all leave it, and the next boot
# tries again. After MAX_FAILS attempts the camera stays off, so that a hang
# can't repeat at every boot. It gets one more attempt after an update, or after
# BLOCKED_BOOTS boots that left it off (N counts those too), so nobody needs
# root. It is a file, not a persist property: setprop succeeds even if init
# can't store it.
# The DOHA_CAMERA_* overrides are for the host selftest (tests/doha-camera-selftest.sh);
# unset, every path and number is the device's.
M=${DOHA_CAMERA_M:-/vendor/lib/modules/doha-camera}
MARKER=${DOHA_CAMERA_MARKER:-/data/vendor/doha_camera/loading}
SYS=${DOHA_CAMERA_SYS:-/sys}
DEV=${DOHA_CAMERA_DEV:-/dev}
MAX_FAILS=3
BLOCKED_BOOTS=10
HAL=vendor.camera.provider-libcamera
# How long the HAL has to run. It looks for the cameras in its first seconds.
WATCH=${DOHA_CAMERA_WATCH:-60}

say() { echo "doha-camera: $*"; }
die() {
	say "FAILED: $*"
	[ -z "$armed" ] || say "attempt $((tries + 1)) of $MAX_FAILS without a good run"
	setprop vendor.doha.camera.state failed
	exit 1
}
# wait_for SECONDS COMMAND...
wait_for() {
	n=$(($1 * 5)); shift
	while ! "$@"; do
		[ $n -gt 0 ] || return 1
		n=$((n - 1)); sleep 0.2
	done
}
# The rear main camera (#347) only with persist.vendor.doha.camera.rear 1: CAMSS
# waits for all its sensors, so a rear sensor that fails would take the working
# front camera with it. Loading s5kgm1 and passing rear=1 is all it needs; CAMSS
# also needs s5k2x5 then, which is loaded anyway.
REAR=0
[ "$(getprop persist.vendor.doha.camera.rear)" != 1 ] || REAR=1
# Its focus motor (#347, on by default), only with persist.vendor.doha.camera.lens 1 on top of
# that: the sensor waits for its lens, so a motor that doesn't probe would take
# both cameras away. Without lens=1 the kernel leaves it out.
LENS=0
[ $REAR = 0 ] || [ "$(getprop persist.vendor.doha.camera.lens)" != 1 ] || LENS=1
sensor_bound() {
	# set -- expands the glob; "[ -e glob ]" errors when it matches twice
	set -- $SYS/bus/i2c/drivers/s5k2x5/*-0010
	[ -e "$1" ] || return 1
	[ $REAR = 0 ] && return 0
	set -- $SYS/bus/i2c/drivers/s5kgm1/*-0010
	[ -e "$1" ]
}
# CAMSS makes the nodes of all its parts when the sensors have joined
graph_complete() {
	[ -c $DEV/media0 ] && grep -qs s5k2x5 $SYS/class/video4linux/v4l-subdev*/name &&
		{ [ $REAR = 0 ] || grep -qs s5kgm1 $SYS/class/video4linux/v4l-subdev*/name; }
}

# set_marker N: is it really on the disk? /data may be full. A new file and a
# rename: if the power goes in the middle, the old count is still there.
set_marker() {
	echo "$1 $build" > $MARKER.new && fsync $MARKER.new &&
		[ "$(cat $MARKER.new)" = "$1 $build" ] && mv -f $MARKER.new $MARKER && sync &&
		return 0
	rm -f $MARKER.new
	return 1
}
clear_marker() { rm -f $MARKER && sync; }
# Takes this attempt off the count again: it was no failure
drop_attempt() {
	if [ $tries = 0 ]; then clear_marker; else set_marker $tries; fi
}
hal_running() {
	[ "$(getprop init.svc.$HAL)" = running ] &&
		[ -z "$(getprop vendor.doha.camera.hal_restarted)" ]
}

[ "$(getprop ro.boot.doha.camera)" != 0 ] || { say "turned off on the kernel command line"; exit 0; }
[ "$(getprop persist.vendor.doha.camera)" = 1 ] || { say "turned off"; exit 0; }
[ ! -d $SYS/module/motorola_doha_camera ] || { say "already loaded"; exit 0; }

# Once per boot: the count is one per boot, and a second run would find
# modules half loaded
[ -z "$(getprop vendor.doha.camera.state)" ] || { say "already tried in this boot"; exit 0; }

build=$(getprop ro.vendor.build.date.utc)
armed=
tries=0
if [ -e $MARKER ]; then
	tries= last=
	read -r tries last rest < $MARKER
	# 1-3 digits without a leading zero: dash and mksh read 08 as an illegal
	# octal number. A garbled file counts as one attempt.
	case $tries in [1-9]|[1-9][0-9]|[1-9][0-9][0-9]) ;; *) tries=1 ;; esac
	if [ $tries -ge $MAX_FAILS ]; then
		if [ "$last" != "$build" ]; then
			say "trying once more: this is another build"
			tries=$((MAX_FAILS - 1))
		elif [ $tries -ge $((MAX_FAILS + BLOCKED_BOOTS)) ]; then
			say "trying once more after $BLOCKED_BOOTS boots without the camera"
			tries=$((MAX_FAILS - 1))
		else
			say "not loading: $MAX_FAILS attempts without a good run. Trying again after an update or $((MAX_FAILS + BLOCKED_BOOTS - tries)) more boots, or remove $MARKER"
			set_marker $((tries + 1)) || say "can't write $MARKER"
			setprop vendor.doha.camera.state blocked
			exit 0
		fi
	fi
fi

# These modules know the camera hardware of one kernel build only
id=$(cat $M/kernel-build-id)
[ -n "$id" ] || die "no build ID"
case $(xxd -p $SYS/kernel/notes | tr -d '\n') in
*"$id"*) ;;
*) die "the modules are for another kernel" ;;
esac
# The nodes from /dev/video2 on are labelled as the camera's: Venus must have
# the first two.
[ -c $DEV/video0 ] && [ -c $DEV/video1 ] && [ ! -e $DEV/video2 ] || die "unexpected video nodes"

set_marker $((tries + 1)) || { drop_attempt; die "can't write $MARKER, so a hang would repeat at every boot"; }
armed=1
mods="v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5"
[ $REAR = 0 ] || mods="$mods s5kgm1"
[ $LENS = 0 ] || mods="$mods dw9768"
for m in $mods; do
	say "insmod $m"
	insmod $M/$m.ko || die "insmod $m"
done
say "enabling the CCI (first register access)"
if [ $LENS = 1 ]; then
	say "with the rear camera and its focus motor"
	insmod $M/motorola-doha-camera.ko rear=1 lens=1 || die "insmod motorola-doha-camera rear=1 lens=1"
elif [ $REAR = 1 ]; then
	say "with the rear camera"
	insmod $M/motorola-doha-camera.ko rear=1 || die "insmod motorola-doha-camera rear=1"
else
	insmod $M/motorola-doha-camera.ko || die "insmod motorola-doha-camera"
fi
wait_for 5 sensor_bound || die "the sensor does not answer"
say "enabling CAMSS"
echo 1 > $SYS/module/motorola_doha_camera/parameters/camss || die "enable CAMSS"
wait_for 5 graph_complete || die "CAMSS has no complete media graph"
# ueventd may still be busy with the last nodes
sleep 1
say "ready, starting the HAL"
# From here the whole stack is loaded and the graph is complete, so a TERM (the
# shutdown) is no hang: don't count this attempt. Before this point the trap is not set on
# purpose: a TERM during the insmods or the waits above leaves a half-loaded
# stack, and then the attempt must count. The trap comes before the setprop so
# that no window is left between "ready" and the trap.
trap 'say "stopped while the HAL was starting or running"; drop_attempt; exit 0' TERM INT HUP
setprop vendor.doha.camera.state ready

# A failure here makes init stop the HAL (doha-camera.rc)
wait_for 10 hal_running || die "the HAL does not start"
n=$WATCH
while [ $n -gt 0 ]; do
	sleep 1
	hal_running || die "the HAL stopped"
	n=$((n - 1))
done
clear_marker
say "the HAL has run for $WATCH s: done"
