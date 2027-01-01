#!/vendor/bin/sh
# doha on a mainline kernel (doha_android#1091): checks the phone's own firmware
# partitions, which /vendor/etc/fstab.doha has mounted, and loads the three
# drivers that ask for a file of them when they start (doha-firmware.rc).
# Something that is missing gives one line with FAILED in the kernel log and
# costs only what needs it; it never stops the boot.
# Usage: doha-firmware first|late
#   first  everything but the two below: the checks, and IPA. The modem waits for it
#   late   the video codec and Bluetooth, in a service of their own: if one of
#          these drivers hangs, there is still a modem to call with
# The DOHA_FW_* overrides are for the host selftest
# (tests/doha-firmware-selftest.sh).
M=${DOHA_FW_M:-/vendor/lib/modules/doha-firmware}
SYS=${DOHA_FW_SYS:-/sys}
V=${DOHA_FW_VENDOR:-/vendor}
MODEM=$V/firmware_mnt/image
BT=$V/bt_firmware/image
# What the image was tested with: Motorola's QPIS30.28-Q3-28-26-4-1-7
TESTED="Nicobar.LA.2.0-00056-STD.PROD-1"

part=${1:-first}
bad=
say() { echo "doha-firmware: $*"; }
fail() { bad=1; say "FAILED: $*"; }
slot=$(getprop ro.boot.slot_suffix)

# have WHAT DIR FILE...: one line with every file that isn't there
have() {
	what=$1 dir=$2 none=; shift 2
	for f in "$@"; do [ -f "$dir/$f" ] || none="$none $f"; done
	[ -n "$none" ] || return 0
	fail "no $what:$none not in $dir"
	return 1
}

ipa= venus= bt=
if [ $part = late ]; then
	# no modem partition: "first" says so
	if [ -d $MODEM ]; then
		# As for IPA below: not without the files
		have "video codec" $MODEM venus.mdt venus.b00 venus.b01 venus.b02 venus.b03 venus.b04 && venus=1
	fi
	# The Bluetooth files are named after the chip's ROM version (12 on the
	# phones we know); the driver says which one it misses
	if [ ! -d $BT ]; then
		fail "bluetooth$slot is not mounted on $V/bt_firmware: no Bluetooth"
	else
		set -- $BT/cmbtfw*.tlv
		if [ -f "$1" ]; then bt=1; else fail "no Bluetooth: no cmbtfw*.tlv in $BT"; fi
	fi
elif [ ! -d $MODEM ]; then
	fail "modem$slot is not mounted on $V/firmware_mnt: no modem, Wi-Fi, sound, sensors, GPU, video codec and fingerprint"
else
	v=$(sed -n 's/.*"Meta_Build_ID": "\([^"]*\)".*/\1/p' $MODEM/Ver_Info.txt 2>/dev/null)
	[ "$v" = "$TESTED" ] || say "WARNING: modem$slot has firmware '$v', this image was tested with '$TESTED'"
	have "modem" $MODEM modem.mdt modem.b00
	have "Wi-Fi" $MODEM wlanmdsp.mbn bdwlan_doha_ipa.bin
	have "sound and sensors" $MODEM adsp.mdt adsp.b00
	have "GPU" $MODEM a610_zap.mdt a610_zap.b00 a610_zap.b01 a610_zap.b02
	# It must not try without its files: a failed probe leaves the
	# clocks on, and the phone then never sleeps deeply
	have "mobile data (IPA)" $MODEM ipa_fws.mdt ipa_fws.b00 ipa_fws.b01 ipa_fws.b02 ipa_fws.b03 ipa_fws.b04 && ipa=1
fi
# Nothing reads this one yet; it is mounted as in the regular build
[ $part = late ] || [ -d $V/dsp/adsp ] || fail "dsp$slot is not mounted on $V/dsp (nothing uses it yet)"

# Built with one kernel, tested with that one
id=$(cat $M/kernel-build-id)
case ${id:+$(xxd -p $SYS/kernel/notes | tr -d '\n')} in
*"${id:-none}"*) ;;
*) fail "$part: the modules in $M are for another kernel: no mobile data, video codec and Bluetooth"; exit 1 ;;
esac

# load FILE...: in this order, up to the first that fails
load() {
	for m in "$@"; do
		[ ! -d $SYS/module/$(echo $m | tr - _) ] || { say "$m is loaded already"; continue; }
		say "insmod $m.ko"
		insmod $M/$m.ko || { fail "insmod $m.ko"; return 1; }
	done
}
[ -z "$ipa" ] || load ipa
# The encoder first, so that it stays /dev/video0 and the decoder /dev/video1
[ -z "$venus" ] || load venus-core venus-enc venus-dec
[ -z "$bt" ] || load btqca hci_uart

[ -z "$bad" ] || { say "$part done, with failures (above)"; exit 1; }
say "$part done"
