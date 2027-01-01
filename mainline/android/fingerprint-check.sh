#!/bin/bash
# Fingerprint, the system side (doha_android#130): Gatekeeper HAL, TrustZone's
# listeners, drivers, labels, gating by sensor, and that the PIN survived the
# update. First run on the phone 2026-12-31 (p1256b). Drives only the test
# unit (doha_guard). Needs a keyed build (root).
#
#   PIN=<pin> fingerprint-check.sh before   on the build before the update
#   PIN=<pin> fingerprint-check.sh run <runname> [-f]     after it, and later
# `before` checks the PIN and keeps a checksum of the files with its handle in
# $DOHA_LOGS/fingerprint-check/. `run` wants the same PIN to be accepted with
# the same files: a PIN that was set again proves nothing. Without PIN= the PIN
# isn't tried, and the check says so. Only ever give the right PIN: wrong ones
# count.
# Env: RPMB_MAX, the most RPMB writes since the last run that are normal
#      (default 200).
#
# Verdicts: PASS, FAIL, SKIP, INCONCLUSIVE (the phone couldn't be asked).
# Exit codes: 0 no FAIL, 1 a FAIL, 2 refused, 3 INCONCLUSIVE and no FAIL.
#
# It changes nothing on the phone, sends nothing to TrustZone and enrols
# nothing: `locksettings verify` is a check without a challenge, which never
# gets to TrustZone. By hand, after this: adding a finger (docs in #130).
set -u
. "$(dirname "$0")/lib/doha-test.sh"
SKIPS=0 INCONC=0
skip() { SKIPS=$((SKIPS + 1)); echo "SKIP $*"; }
inconc() { INCONC=$((INCONC + 1)); echo "INCONCLUSIVE $*"; }
usage() { sed -n '7,18p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
prop() { doha_sh_out getprop "$1"; }

STATE=$DOHA_LOGS/fingerprint-check
GK=android.hardware.gatekeeper-service.doha
FP=android.hardware.biometrics.fingerprint-service.doha

# is NAME WANT COMMAND...: the command's whole output on the phone
is() {
	local name=$1 want=$2 got; shift 2
	got=$(doha_sh_out "$*") || { inconc "$name: adb failed"; return; }
	doha_expect "$name" "$got" "$want"
}
# proc NAME DOMAIN COUNT: processes of a binary (15 characters are enough for
# ps -o CMD's argv[0]), all in this domain, all user system
proc() {
	local n bad l
	l=$(grep -F "$1" "$L/ps.txt")
	n=$(grep -c . <<< "$l")
	bad=$(grep . <<< "$l" | grep -v "^u:r:$2:s0 *system ")
	if [ "$n" = "$3" ] && [ -z "$bad" ]; then doha_pass "$1: $n running as system in $2"
	else doha_fail "$1: $n running, want $3 as system in $2: ${bad:-none in another domain}"; fi
}
label() { is "label $1" "$2" "ls -dZ $1 2>/dev/null | cut -d' ' -f1"; }

# pin_files: checksum over the lock screen's files, which have Gatekeeper's handle
pin_files() { doha_sh_out 'cat /data/system_de/0/spblob/*.pwd 2>/dev/null | sha256sum | cut -d" " -f1'; }
pin_ok() { doha_sh_out "locksettings verify --old '$PIN'" | grep -q 'verified successfully'; }
pin_arg() { case ${PIN:-} in ''|*[!0-9]*) return 1 ;; esac; }

before() {
	pin_arg || { echo "give the PIN that is set now: PIN=<digits>" >&2; exit 2; }
	pin_ok || { echo "FAIL the phone doesn't accept this PIN: nothing recorded"; exit 1; }
	mkdir -p "$STATE" && pin_files > "$STATE/pin-files" && [ -s "$STATE/pin-files" ] || { echo "FAIL can't record"; exit 1; }
	echo "PASS the PIN is accepted, recorded in $STATE/pin-files. Update without a wipe, then: run <runname>"
}

check_pin() {
	local now was
	pin_arg || { skip "PIN: no PIN= given, not tried"; return; }
	if pin_ok; then doha_pass "PIN: accepted"; else doha_fail "PIN: NOT accepted (or adb failed; look before trying again)"; return; fi
	was=$(cat "$STATE/pin-files" 2>/dev/null)
	now=$(pin_files) || { inconc "PIN from before the update: adb failed"; return; }
	if [ -z "$was" ]; then skip "PIN from before the update: \`before\` wasn't run"
	elif [ "$was" = "$now" ]; then doha_pass "PIN from before the update: the same handle still verifies"
	else inconc "PIN from before the update: its files have changed (set again, or re-enrolled by Android)"; fi
	is "user 0 is unlocked" RUNNING_UNLOCKED am get-started-user-state 0
}

check_rpmb() {
	local now was
	now=$(grep -o '[0-9]* writes so far' "$L/logcat.txt" | tail -1 | cut -d' ' -f1)
	[ -n "$now" ] || { inconc "RPMB counter: not in the log (too long after the boot?)"; return; }
	was=$(cat "$STATE/rpmb" 2>/dev/null)
	mkdir -p "$STATE"; echo "$now" > "$STATE/rpmb"
	if [ -z "$was" ]; then skip "RPMB counter: $now at this boot, the first value"
	elif [ "$now" -lt "$was" ]; then doha_fail "RPMB counter: went back from $was to $now"
	elif [ $((now - was)) -gt "${RPMB_MAX:-200}" ]; then doha_fail "RPMB counter: $was -> $now, more than ${RPMB_MAX:-200}: something writes in a loop?"
	else doha_pass "RPMB counter: $was -> $now since the last run"; fi
}

check_denials() {
	local d
	d=$(cat "$L/dmesg.txt" "$L/logcat.txt" | grep 'avc: *denied' |
		grep -E 'hal_gatekeeper_doha|hal_fingerprint_doha|tz_listenerd|doha_fingerprint|qseecom_app_device|mmc_rpmb_device|tz_gk_token|sysfs_fpc1020|[^_]firmware_file|vendor_doha_(fp|tz)_prop|gatekeeper_vendor_data|fingerprint_vendor_data')
	printf '%s\n' "$d" | grep . > "$L/denials.txt"
	if grep -q 'avc:\|logd\|init' "$L/logcat.txt" "$L/dmesg.txt"; then
		if [ -z "$d" ]; then doha_pass "SELinux: no denial of the new domains and types"
		else doha_fail "SELinux: $(wc -l < "$L/denials.txt") denials ($L/denials.txt): $(sed 's/.*avc/avc/' "$L/denials.txt" | cut -c1-160 | head -2)"; fi
	else inconc "SELinux: no usable log"; fi
}

# declared N: what servicemanager told system_server, from the manifest it read
# (a SKU that came too late would show here)
declared() {
	local n
	n=$(grep -o 'Before:getDeclaredInstances: IFingerprint instance found, a.length=[0-9]*' "$L/logcat.txt" | tail -1 | grep -o '[0-9]*$')
	if [ -n "$n" ]; then doha_expect "fingerprint HALs declared to Android" "$n" "$1"
	else inconc "fingerprint HALs declared to Android: not in the log (too long after the boot?)"; fi
}

check_fpc() {
	is "hardware SKU" fpc getprop ro.boot.product.hardware.sku
	declared 1
	is "drivers reported" 1 getprop vendor.doha.fp.modules
	is "driver fpc1020_tee" yes "[ -d /sys/module/fpc1020_tee ] && echo yes"
	is "driver qcom_qseecom_app" yes "[ -d /sys/module/qcom_qseecom_app ] && echo yes"
	is "trustlets readable, read only" "ro yes" \
		"grep ' /vendor/firmware_mnt ext4 ' /proc/mounts | sed 's/.* ext4 \(r[ow]\),.*/\1/' | tr '\n' ' '; [ -f /vendor/firmware_mnt/image/fpctzapp.mdt ] && [ -f /vendor/firmware_mnt/image/cmnlib.mdt ] && echo yes"
	is "RPMB listener registered" 1 getprop vendor.doha.tz.rpmb
	is "time listener registered" 1 getprop vendor.doha.tz.time
	proc tz-listenerd tz_listenerd 2
	proc $FP hal_fingerprint_doha 1
	is "HAL registered" 1 "service check android.hardware.biometrics.fingerprint.IFingerprint/default | grep -c ': found'"
	is "feature" 1 "pm list features | grep -cx 'feature:android.hardware.fingerprint'"
	is "Android has the sensor" yes "dumpsys fingerprint | grep -qiE 'sensorId|provider' && echo yes"
	label /dev/qseecom_app u:object_r:qseecom_app_device:s0
	is "mode of /dev/qseecom_app" "660 system system" "stat -c '%a %U %G' /dev/qseecom_app"
	label /sys/class/fingerprint/fpc1020/irq u:object_r:sysfs_fpc1020:s0
	is "irq is the HAL's" "400 system" "stat -c '%a %U' /sys/class/fingerprint/fpc1020/irq"
	is "hw_reset is the HAL's" "200 system" "stat -c '%a %U' /sys/class/fingerprint/fpc1020/hw_reset"
	is "fpdata" "700 system u:object_r:fingerprint_vendor_data_file:s0" "stat -c '%a %U %C' /data/vendor_de/0/fpdata"
	check_rpmb
}

# Egis, or no readable record: as if none of it was there
check_not_fpc() {
	is "hardware SKU not set" "" getprop ro.boot.product.hardware.sku
	declared 0
	proc tz-listenerd tz_listenerd 0
	proc $FP hal_fingerprint_doha 0
	is "no fingerprint driver" "" "ls -d /sys/module/fpc1020_tee /sys/module/qcom_qseecom_app 2>/dev/null"
	is "no feature" 0 "pm list features | grep -cx 'feature:android.hardware.fingerprint'"
}

run() {
	local fps
	L=$(doha_logdir "$1" ${2:-}) || exit 2
	doha_root || { inconc "no adb root: nothing was checked"; return; }
	doha_sh_out ps -A -o LABEL,USER,PID,PPID,ARGS > "$L/ps.txt" && [ -s "$L/ps.txt" ] ||
		{ inconc "can't list processes: nothing was checked"; return; }
	doha_sh_out dmesg | doha_redact > "$L/dmesg.txt"
	doha_sh_out logcat -d -b all | doha_redact > "$L/logcat.txt"
	doha_sh_out "getprop | grep -E 'fps|doha\.(fp|tz)|gatekeeper|sku'" > "$L/props.txt"

	is "SELinux" Enforcing getenforce
	# Every doha: the HAL, the child, and the one that starts the child again.
	# argv[0] is the same for all. After the fourth crash only the HAL is left.
	proc $GK hal_gatekeeper_doha 3
	# The child's memory has the PIN's secret for minutes. A process that can't
	# be dumped has a /proc entry of root's.
	is "the child can't be read" "gatekeeper-tz:root gatekeeper-tz-w:root" \
		"for p in $(awk -v n="$GK" 'index($0, n) { print $3 }' "$L/ps.txt" | tr '\n' ' '); do echo \$(cat /proc/\$p/comm):\$(stat -c %U /proc/\$p/environ); done | grep ^gatekeeper-tz | sort | tr '\n' ' ' | sed 's/ \$//'"
	is "one Gatekeeper HAL" "" "ls /vendor/apex | grep gatekeeper; ls -d /apex/com.android.hardware.gatekeeper 2>/dev/null"
	is "Gatekeeper registered" 1 "service check android.hardware.gatekeeper.IGatekeeper/default | grep -c ': found'"
	label /dev/socket/tz_gk_token u:object_r:tz_gk_token_socket:s0
	label /dev/mmcblk0rpmb u:object_r:mmc_rpmb_device:s0
	is "handle directory" "700 system u:object_r:gatekeeper_vendor_data_file:s0" "stat -c '%a %U %C' /data/vendor/gatekeeper"
	check_pin

	fps=$(prop ro.vendor.hw.fps_id) || { inconc "sensor: adb failed"; return; }
	echo "sensor: '${fps:-not known}'"
	if [ "$fps" = fpc ]; then check_fpc; else check_not_fpc; fi
	check_denials
	grep -E 'gatekeeper-tz|tz-listenerd|doha-fingerprint' "$L/logcat.txt" "$L/dmesg.txt" -h | tail -15 | sed 's/^/     | /'
}

case ${1:-} in
before) [ $# = 1 ] || usage; doha_guard || exit 2; doha_root || { echo "INCONCLUSIVE no adb root"; exit 3; }; before; exit ;;
run) [ $# -ge 2 ] || usage; doha_guard || exit 2; run "$2" "${3:-}" ;;
*) usage ;;
esac
echo "total: $DOHA_PASS PASS, $DOHA_FAIL FAIL, $SKIPS SKIP, $INCONC INCONCLUSIVE; logs in $L"
[ "$DOHA_FAIL" = 0 ] || exit 1
[ "$INCONC" = 0 ] || exit 3
