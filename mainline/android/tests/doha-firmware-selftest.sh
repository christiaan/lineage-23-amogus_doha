#!/bin/bash
# Host selftest of rootdir/firmware/doha-firmware.sh (doha_android#1091): the
# drivers' order, and that a partition that isn't mounted or a file that is
# missing gives one line and costs only its own driver. Also where the rc files
# start it and wait for it, and ../firmware/stage-open-firmware.sh. Fake insmod,
# getprop and xxd; touches no phone and loads no module.
# Run: bash mainline/android/tests/doha-firmware-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
dev=$here/../device/motorola/amogus_doha_mainline
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "${t:?}"' EXIT
mkdir "$t/bin"
printf '#!/bin/sh\n[ "$1" != ro.boot.slot_suffix ] || echo _b\n' > "$t/bin/getprop"
printf '#!/bin/sh\ncat "$2"\n' > "$t/bin/xxd"
printf '#!/bin/sh\nf=${1##*/}; echo "$f" >> "$TD/insmod"; [ "$f" != "$FAIL" ]\n' > "$t/bin/insmod"
chmod +x "$t"/bin/*
IPA="ipa.ko / " NOIPA="/ " VENUS="venus-core.ko venus-enc.ko venus-dec.ko " BT="btqca.ko hci_uart.ko "
OK="Nicobar.LA.2.0-00056-STD.PROD-1"
# go NAME WANT_RC WANT_INSMOD WANT_LINES BREAK [ENV=...]: BREAK runs in the fake
# phone; WANT_LINES is how many FAILED and WARNING lines there are
go() {
	local n=$1 rc=$2 ins=$3 lines=$4 brk=$5 f; shift 5
	export TD=$t/d; rm -rf "$TD"
	mkdir -p "$TD"/{m,sys/kernel,sys/module} "$TD"/v/{firmware_mnt,bt_firmware}/image "$TD/v/dsp/adsp"; : > "$TD/insmod"
	echo abcd > "$TD/m/kernel-build-id"; echo 00abcd00 > "$TD/sys/kernel/notes"
	for f in modem.mdt modem.b00 wlanmdsp.mbn bdwlan_doha_ipa.bin adsp.mdt adsp.b00 \
		a610_zap.{mdt,b00,b01,b02} {ipa_fws,venus}.{mdt,b00,b01,b02,b03,b04}; do : > "$TD/v/firmware_mnt/image/$f"; done
	printf '{\n    "Metabuild_Info": {\n        "Meta_Build_ID": "%s", \n' "$OK" > "$TD/v/firmware_mnt/image/Ver_Info.txt"
	: > "$TD/v/bt_firmware/image/cmbtfw12.tlv"
	( cd "$TD" && eval "$brk" )
	env PATH="$t/bin:$PATH" DOHA_FW_M="$TD/m" DOHA_FW_SYS="$TD/sys" DOHA_FW_VENDOR="$TD/v" "$@" \
		sh -c 'sh "$0" first; a=$?; echo / >> "$TD/insmod"; sh "$0" late; b=$?; exit $((a | b))' \
		"$dev/rootdir/firmware/doha-firmware.sh" > "$TD/out" 2>&1
	doha_expect "$n" "$? $(tr '\n' ' ' < "$TD/insmod")/ $(grep -c 'FAILED\|WARNING' "$TD/out")" "$rc $ins/ $lines"
}
said() { doha_expect "  it says: $1" "$(grep -c -- "$1" "$TD/out")" 1; }
go "all there" 0 "$IPA$VENUS$BT" 0 ""
go "modem not mounted" 1 "$NOIPA$BT" 1 "rm -r v/firmware_mnt/image"; said "modem_b is not mounted"
go "bluetooth not mounted" 1 "$IPA$VENUS" 1 "rm -r v/bt_firmware/image"; said "bluetooth_b is not mounted"
go "dsp not mounted" 1 "$IPA$VENUS$BT" 1 "rm -r v/dsp/adsp"; said "dsp_b is not mounted"
go "nothing mounted" 1 "$NOIPA" 3 "rm -r v/firmware_mnt/image v/bt_firmware/image v/dsp/adsp"
go "a file of IPA is missing" 1 "$NOIPA$VENUS$BT" 1 "rm v/firmware_mnt/image/ipa_fws.b02"; said "IPA): ipa_fws.b02 not in"
go "two files of Venus are missing" 1 "$IPA$BT" 1 "rm v/firmware_mnt/image/venus.b0[34]"; said "venus.b03 venus.b04 not in"
go "no Bluetooth file" 1 "$IPA$VENUS" 1 "rm v/bt_firmware/image/*"
go "another ROM version of the chip" 0 "$IPA$VENUS$BT" 0 "mv v/bt_firmware/image/cmbtfw12.tlv v/bt_firmware/image/cmbtfw11.tlv"
go "no zap shader, board data and ADSP" 1 "$IPA$VENUS$BT" 3 "rm v/firmware_mnt/image/a610_zap.b01 v/firmware_mnt/image/bdwlan* v/firmware_mnt/image/adsp.mdt"
go "another firmware version" 0 "$IPA$VENUS$BT" 1 "sed -i s/00056/00050/ v/firmware_mnt/image/Ver_Info.txt"; said "WARNING: modem_b has firmware 'Nicobar.LA.2.0-00050"
go "no version file" 0 "$IPA$VENUS$BT" 1 "rm v/firmware_mnt/image/Ver_Info.txt"
go "modules of another kernel" 1 "$NOIPA" 2 "echo ffff > sys/kernel/notes"
go "no build ID" 1 "$NOIPA" 2 "rm m/kernel-build-id"
go "IPA doesn't load" 1 "$IPA$VENUS$BT" 1 "" FAIL=ipa.ko
go "the codec's core doesn't load" 1 "${IPA}venus-core.ko $BT" 1 "" FAIL=venus-core.ko
go "some are loaded already" 0 "${NOIPA}venus-dec.ko hci_uart.ko " 0 "mkdir sys/module/ipa sys/module/venus_core sys/module/venus_enc sys/module/btqca"

# rc files: started right after the mounts, once, without holding up the boot;
# and the modem waits for it
starts() { awk -v s="$1" '/^(on|service) / { a = $0 } $1 == "start" && $2 == s { print a ": " prev } NF && $1 !~ /^#/ { prev = $0 }' "$2"; }
doha_expect "started in on fs, after the mounts" "$(starts vendor.doha_firmware "$dev/rootdir/init.doha.rc")" "on fs:     mount_all --early"
doha_expect "the modem waits for it" "$(starts vendor.rmtfs "$here/../modem/doha-modem.rc" | grep -c 'init.svc.vendor.doha_firmware=stopped')" 1
doha_expect "and not for the codec and Bluetooth" "$(starts vendor.doha_fw_late "$dev/rootdir/firmware/doha-firmware.rc")" "on property:init.svc.vendor.doha_firmware=stopped: on property:init.svc.vendor.doha_firmware=stopped"
doha_expect "both oneshot, disabled" "$(grep -cE '^    (oneshot|disabled)$' "$dev/rootdir/firmware/doha-firmware.rc")" 4
# the regular build's mounts, but for the path of the device
reg='modem /vendor/firmware_mnt ext4 ro,nosuid,nodev,context=u:object_r:firmware_file:s0 wait,slotselect
dsp /vendor/dsp ext4 ro,nosuid,nodev,barrier=1 wait,slotselect
bluetooth /vendor/bt_firmware ext4 ro,nosuid,nodev,context=u:object_r:bt_firmware_file:s0 wait,slotselect'
doha_expect "fstab as in the regular build" "$(sed -nE 's#^/dev/block/by-name/(modem|dsp|bluetooth) #\1 #p' "$dev/rootdir/fstab.doha" | tr -s ' ')" "$reg"

# stage-open-firmware.sh
so() { LINUX_FIRMWARE=$t/lf bash "$here/../../firmware/stage-open-firmware.sh" "$@" > "$t/out" 2>&1; }
a=ath10k/WCN3990/hw1.0; mkdir -p "$t/lf/$a" "$t/rd" "$t/x-firmware/old"
printf 'QCA-ATH10K\0x' > "$t/lf/$a/firmware-5.bin"; echo d > "$t/rd/regulatory.db"; echo p > "$t/rd/regulatory.db.p7s"
so "$t/x-firmware" "$t/rd"
doha_expect "open files staged" "$? $(cd "$t/x-firmware" && find . -type f | sort | tr '\n' ' ')" "0 ./lib/firmware/$a/firmware-5.bin ./lib/firmware/regulatory.db ./lib/firmware/regulatory.db.p7s "
doha_expect "an older build's files are gone" "$(ls "$t/x-firmware")" lib
if command -v zstd > /dev/null; then
	zstd -q --rm "$t/lf/$a/firmware-5.bin"; so "$t/x-firmware" "$t/rd"
	doha_expect "compressed" "$? $(head -c10 "$t/x-firmware/lib/firmware/$a/firmware-5.bin")" "0 QCA-ATH10K"
fi
rm -f "$t/lf/$a"/*; so "$t/x-firmware" "$t/rd"; doha_expect "no firmware-5.bin" "$? $(grep -c LINUX_FIRMWARE "$t/out")" "1 1"
echo junk > "$t/lf/$a/firmware-5.bin"; so "$t/x-firmware" "$t/rd"; doha_expect "not an ath10k file" "$?" 1
mkdir "$t/keep"; so "$t/keep" "$t/rd"; doha_expect "refuses to empty another directory" "$? $([ -d "$t/keep" ] && echo there)" "1 there"
doha_summary doha-firmware-selftest
