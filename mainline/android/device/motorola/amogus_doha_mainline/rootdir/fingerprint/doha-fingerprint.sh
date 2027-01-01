#!/vendor/bin/sh
# doha on a mainline kernel (doha_android#130): loads the two drivers that
# fingerprint needs, on phones with the FPC sensor (doha-fingerprint.rc starts
# it only there), and reports in vendor.doha.fp.modules: 1 or failed. Init
# starts TrustZone's listeners and the HAL only after a 1, so a failure here
# means a phone without fingerprint. The PIN doesn't depend on any of it.
# Output goes to the kernel log, so that pstore has the last step of a hang.
# The DOHA_FP_* overrides are for the host selftest
# (tests/doha-fingerprint-selftest.sh).
M=${DOHA_FP_M:-/vendor/lib/modules/doha-fingerprint}
SYS=${DOHA_FP_SYS:-/sys}
NODE=${DOHA_FP_NODE:-/dev/qseecom_app}
TA=${DOHA_FP_TA:-/vendor/firmware_mnt/image}
WAIT=${DOHA_FP_WAIT:-25}	# x 0.2 s

say() { echo "doha-fingerprint: $*"; }
die() { say "FAILED: $*"; setprop vendor.doha.fp.modules failed; exit 1; }

# The way out if the drivers hang the phone: they load at each boot
[ "$(getprop ro.boot.doha.fingerprint)" != 0 ] || { say "turned off on the kernel command line"; exit 0; }

# Set by init on this kind of phone, unless the boot loader had set it already.
# Android then doesn't know of the HAL, and nobody would ever use the sensor.
sku=$(getprop ro.boot.product.hardware.sku)
[ "$sku" = fpc ] || die "the hardware SKU is '$sku', so the HAL isn't declared"

# The trustlets, in the phone's own modem partition (fstab.doha)
for f in fpctzapp cmnlib; do
	[ -f $TA/$f.mdt ] || die "no $f in $TA (modem$(getprop ro.boot.slot_suffix) not mounted?)"
done

# Built with one kernel, tested with that one
id=$(cat $M/kernel-build-id)
[ -n "$id" ] || die "no build ID"
case $(xxd -p $SYS/kernel/notes | tr -d '\n') in
*"$id"*) ;;
*) die "the modules are for another kernel" ;;
esac

# load FILE NAME: the sensor's power, reset and interrupt line first, then the
# way to TrustZone
load() {
	[ ! -d $SYS/module/$2 ] || { say "$2 is loaded already"; return; }
	say "insmod $1"
	insmod $M/$1 || die "insmod $1"
}
load fpc1020-tee.ko fpc1020_tee
load qcom_qseecom_app.ko qcom_qseecom_app

n=$WAIT
while [ ! -c $NODE ]; do
	[ $n -gt 0 ] || die "no $NODE"
	n=$((n - 1)); sleep 0.2
done
[ -e $SYS/class/fingerprint/fpc1020/irq ] || die "the sensor's driver did not probe"
say "done"
setprop vendor.doha.fp.modules 1
