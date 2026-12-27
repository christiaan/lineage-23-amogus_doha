#!/vendor/bin/sh
# doha on a mainline kernel (doha_android#239): loads the front camera's
# drivers and switches the hardware on, the steps of mainline/camera/
# camera-phone.sh. Output goes to the kernel log, so that pstore shows the
# last step after a hang. Nothing is undone on a failure: these drivers must
# not be unloaded (docs/mainline/CAMERA.md 3.8), and without the "ready" state
# the camera HAL doesn't start.
#
# The marker is there from before the first register access until the HAL has
# run for a while. If it is still there at the next boot, this attempt hung the
# phone or failed, and the camera stays off until someone removes it. It is a
# file, not a persist property: setprop succeeds even if init can't store it.
# A HAL that stops in its first minute is no hang: the phone still runs this
# script. Then the marker goes, and FAILS counts the boots in a row that it
# happened on; at MAX_FAILS the marker stays.
# The DOHA_CAMERA_* overrides are for the host selftest (tests/doha-camera-selftest.sh);
# unset, every path and number is the device's.
M=${DOHA_CAMERA_M:-/vendor/lib/modules/doha-camera}
MARKER=${DOHA_CAMERA_MARKER:-/data/vendor/doha_camera/loading}
FAILS=${DOHA_CAMERA_FAILS:-/data/vendor/doha_camera/hal_failures}
SYS=${DOHA_CAMERA_SYS:-/sys}
DEV=${DOHA_CAMERA_DEV:-/dev}
MAX_FAILS=3
HAL=vendor.camera.provider-libcamera
# How long the HAL has to run. It looks for the cameras in its first seconds.
WATCH=${DOHA_CAMERA_WATCH:-60}

say() { echo "doha-camera: $*"; }
die() {
	say "FAILED: $*"
	[ ! -e $MARKER ] || say "staying off at the next boots, until $MARKER is removed"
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

# set_marker: is it really on the disk? /data may be full.
set_marker() {
	echo 1 > $MARKER && fsync $MARKER && [ "$(cat $MARKER)" = 1 ]
}
clear_marker() { rm -f $MARKER && sync; }
# hal_failed REASON: the provider stopped or didn't start. Count it, and leave
# the camera off for good only if it happened at MAX_FAILS boots in a row. The
# count is on the disk before the marker goes.
hal_failed() {
	n=$(cat $FAILS 2>/dev/null)
	# Only 0 or 1-3 digits without a leading zero: dash and mksh read 08 as an
	# illegal octal number, and a failed $((...)) would end the script with the
	# marker still set. Anything else (garbled, empty, too long) counts as 0: the
	# count only limits a crash loop of the HAL, which is no hang, and this
	# failure rewrites the file with a good number. The unwritable-count case
	# below still blocks. Counting it as MAX_FAILS would switch the camera off for
	# a file only a hand edit or a torn write can garble.
	case $n in 0|[1-9]|[1-9][0-9]|[1-9][0-9][0-9]) ;; *) n=0 ;; esac
	n=$((n + 1))
	if [ $n -ge $MAX_FAILS ]; then
		# Someone who removes the marker gets MAX_FAILS new tries
		rm -f $FAILS
		die "$1, at $n boots in a row"
	fi
	{ echo $n > $FAILS && fsync $FAILS; } || die "$1, and the failure can't be counted"
	clear_marker
	say "FAILED: $1 ($n of $MAX_FAILS boots in a row); trying again at the next boot"
	setprop vendor.doha.camera.state failed
	exit 1
}
hal_running() {
	[ "$(getprop init.svc.$HAL)" = running ] &&
		[ -z "$(getprop vendor.doha.camera.hal_restarted)" ]
}

[ "$(getprop ro.boot.doha.camera)" != 0 ] || { say "turned off on the kernel command line"; exit 0; }
[ "$(getprop persist.vendor.doha.camera)" = 1 ] || { say "turned off"; exit 0; }
[ ! -d $SYS/module/motorola_doha_camera ] || { say "already loaded"; exit 0; }

if [ -e $MARKER ]; then
	say "not loading: the last attempt hung or failed. Remove $MARKER to try again"
	setprop vendor.doha.camera.state blocked
	exit 0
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

set_marker || { rm -f $MARKER; die "can't write $MARKER, so a hang would repeat at every boot"; }
mods="v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5"
[ $REAR = 0 ] || mods="$mods s5kgm1"
for m in $mods; do
	say "insmod $m"
	insmod $M/$m.ko || die "insmod $m"
done
say "enabling the CCI (first register access)"
if [ $REAR = 1 ]; then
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
# shutdown) is no hang: clear the marker, or it would block the camera at every
# later boot. Before this point the trap is not set on purpose: a TERM during
# the insmods or the waits above leaves a half-loaded stack, and then the marker
# must stay. The trap comes before the setprop so that no window is left
# between "ready" and the trap.
trap 'say "stopped while the HAL was starting or running"; clear_marker; exit 0' TERM INT HUP
setprop vendor.doha.camera.state ready

# A failure here makes init stop the HAL (doha-camera.rc)
wait_for 10 hal_running || hal_failed "the HAL does not start"
n=$WATCH
while [ $n -gt 0 ]; do
	sleep 1
	hal_running || hal_failed "the HAL stopped"
	n=$((n - 1))
done
rm -f $FAILS
clear_marker
say "the HAL has run for $WATCH s: done"
