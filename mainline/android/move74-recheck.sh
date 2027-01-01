#!/bin/bash
# Phone re-check after the move to kernel v7.4 (doha_android#363; the list is
# docs/mainline/KERNEL-74-MOVE.md "Phone re-check list"). Written at the desk,
# NOT yet run on the phone. READ-ONLY: only ls / cat / dmesg / btmgmt info /
# dumpsys, no phone setting toggled (the one exception: `adb root`, see the
# last header line), and /dev/watchdog* is never opened (opening it
# arms the watchdog; only `ls` and /proc/interrupts are used).
#
# Usage: move74-recheck.sh run | selftest
#
# Per area PASS / FAIL / SKIP, exit 1 on any FAIL:
#  fastrpc  (0135): /dev/fastrpc-adsp (FAIL if missing) and -cdsp (SKIP if
#           missing: cdsp may not be loaded), rpmsg devices named fastrpc*
#           in /sys/bus/rpmsg/devices, no fastrpc error in dmesg.
#  wifi     (ath10k core.c): wlan0 in /sys/class/net, the ath10k firmware boot
#           lines ("qmi fw_version" and "firmware ver  api") in dmesg, no
#           ath10k error/failed/crash/timeout line.
#  watchdog (0124): /dev/watchdog0 exists and a *bark* IRQ in /proc/interrupts.
#  bluetooth(0189): hci0 in /sys/class/bluetooth and a controller seen by
#           `btmgmt info` or `dumpsys bluetooth_manager` (SKIP if neither answers).
#  kernel   (#363, 2026-12-22): `uname -r` picks the base: "7.4.0-rc5..." is
#           the old rc5 series, "7.4.0-..." (no -rcN) is v7.4 final; anything
#           else FAILs. Same device checks on both. Differences: on rc5
#           fastrpc 0129-0134 are our patches, on v7.4 they are upstream (the
#           series dropped them; /dev nodes and dmesg look the same, so this
#           only changes the label). /proc/config.gz (read with zcat) must
#           have the doha symbols (ATH10K_SNOC, QCOM_FASTRPC, QCOM_WDT,
#           CHARGER_QCOM_PMI632 =y, BT_QCOMSMD, QCOM_Q6V5_MSS =m; QCOM_IPA
#           =m since #1091, =y in older images);
#           ACPI_WMI=m is new in v7.4 (info, never a FAIL). Module count:
#           only the loaded count from /proc/modules is shown (info); the
#           1029 of the v7.4 build is built modules, not loaded ones. The
#           PMI632 qg line of 0224/0225 ("coulomb counter: saved level") is a
#           marker only when a saved level exists: PASS if seen, else SKIP.
#  global:  no Oops / WARNING: / BUG: in dmesg.
# dmesg needs root: read as is; `adb root` only if that is refused. That
# restarts adbd in root mode and the script does NOT undo it (the output says
# so with a NOTE line; `adb unroot` by hand if the phone wasn't root before).
set -u
. "$(dirname "$0")/lib/doha-test.sh"
DOHA_SKIP=0
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }

m74_run() {
	local dm dev ints rpm net bt n e kr base cfg sym
	doha_guard || return 2
	kr=$(doha_sh uname -r | head -1)
	case $kr in
	7.4.0-rc[0-9]*) base=rc5 ;;
	7.4.0|7.4.0[-+]*) base=v74 ;;
	*) base=unknown ;;
	esac
	if [ "$base" = unknown ]; then doha_fail "kernel: '$kr' is neither 7.4.0-rcN nor 7.4.0"
	else doha_pass "kernel: $kr (base $base)"; fi
	cfg=$(doha_sh zcat /proc/config.gz)
	dm=$(doha_sh dmesg)
	# refused = no timestamped kernel line and a refusal text: a readable log
	# holds init lines like "chmod ...: Operation not permitted" (#87)
	if ! grep -qE '^\[ *[0-9]+\.[0-9]+\]' <<< "$dm" && grep -qiE 'permission denied|not permitted|klogctl' <<< "$dm"; then
		doha_root || { echo "FAIL: dmesg refused and no adb root" >&2; return 2; }
		echo "NOTE: dmesg was refused, so 'adb root' was run: adbd restarted and stays in root mode (run 'adb unroot' if the phone was not root before)"
		dm=$(doha_sh dmesg)
	fi
	dm=$(printf '%s\n' "$dm" | doha_redact)
	dev=$(doha_sh ls /dev); rpm=$(doha_sh ls /sys/bus/rpmsg/devices)
	ints=$(doha_sh cat /proc/interrupts); net=$(doha_sh ls /sys/class/net)
	# config symbols
	if ! echo "$cfg" | grep -q '^CONFIG_MODULES='; then doha_skip "config: /proc/config.gz unreadable"
	else
		for sym in ATH10K_SNOC=y QCOM_FASTRPC=y QCOM_WDT=y QCOM_IPA=m CHARGER_QCOM_PMI632=y BT_QCOMSMD=m QCOM_Q6V5_MSS=m; do
			if echo "$cfg" | grep -qx "CONFIG_$sym"; then doha_pass "config: CONFIG_$sym"
			else doha_fail "config: CONFIG_$sym missing"; fi
		done
		if echo "$cfg" | grep -qx 'CONFIG_ACPI_WMI=m'; then
			if [ "$base" = v74 ]; then doha_pass "config: ACPI_WMI=m (new in v7.4, expected)"
			else doha_skip "config: ACPI_WMI=m on a $base kernel (v7.4-only symbol, harmless)"; fi
		elif [ "$base" = v74 ]; then doha_skip "config: ACPI_WMI=m not set (the v7.4 build has it)"; fi
	fi
	if ! n=$(doha_sh_out cat /proc/modules); then
		doha_skip "modules: INCONCLUSIVE (adb failed reading /proc/modules)"
	elif n=$(printf '%s' "$n" | grep -c .); [ "$n" -ge 1 ]; then doha_pass "modules: $n loaded (info; the v7.4 build has 1029 built)"
	else doha_skip "modules: none loaded (or /proc/modules unreadable)"; fi
	# fastrpc
	case $base in
	rc5) doha_pass "fastrpc: 0129-0134 are our patches on this base (rc5)" ;;
	v74) doha_pass "fastrpc: 0129-0134 come from upstream on v7.4 (dropped from our series), only 0135 is ours" ;;
	esac
	if echo "$dev" | grep -qx 'fastrpc-adsp'; then doha_pass "fastrpc: /dev/fastrpc-adsp present"
	else doha_fail "fastrpc: /dev/fastrpc-adsp missing"; fi
	if echo "$dev" | grep -qx 'fastrpc-cdsp'; then doha_pass "fastrpc: /dev/fastrpc-cdsp present"
	else doha_skip "fastrpc: /dev/fastrpc-cdsp missing (cdsp may not be loaded)"; fi
	n=$(echo "$rpm" | grep -ci fastrpc)
	if [ "$n" -ge 1 ]; then doha_pass "fastrpc: $n rpmsg fastrpc channel(s) up"
	else doha_fail "fastrpc: no fastrpc device in /sys/bus/rpmsg/devices"; fi
	e=$(echo "$dm" | grep -iE 'fastrpc.*(fail|error|timed out|timeout)' | head -3)
	if [ -z "$e" ]; then doha_pass "fastrpc: no errors in dmesg"; else doha_fail "fastrpc: dmesg errors: $e"; fi
	# wifi
	if echo "$net" | grep -qx wlan0; then doha_pass "wifi: wlan0 exists"; else doha_fail "wifi: wlan0 missing"; fi
	if echo "$dm" | grep -qE 'ath10k_snoc .*qmi fw_version' && echo "$dm" | grep -qE 'ath10k_snoc .*firmware ver +api'; then
		doha_pass "wifi: ath10k firmware boot lines present"
	else doha_fail "wifi: no ath10k firmware boot line (qmi fw_version / firmware ver api) in dmesg"; fi
	e=$(echo "$dm" | grep -iE 'ath10k.*(fail|error|crash|timed out|timeout)' | head -3)
	if [ -z "$e" ]; then doha_pass "wifi: no ath10k errors in dmesg"; else doha_fail "wifi: ath10k errors: $e"; fi
	# watchdog
	if echo "$dev" | grep -qx watchdog0; then doha_pass "watchdog: /dev/watchdog0 present (not opened)"
	else doha_fail "watchdog: /dev/watchdog0 missing"; fi
	if echo "$ints" | grep -qi 'bark'; then doha_pass "watchdog: bark IRQ in /proc/interrupts"
	else doha_fail "watchdog: no bark IRQ in /proc/interrupts"; fi
	# bluetooth
	if doha_sh ls /sys/class/bluetooth | grep -qx hci0; then
		doha_pass "bluetooth: hci0 present"
		bt=$(doha_sh btmgmt info)
		if echo "$bt" | grep -q 'hci0\|primary controller\|addr '; then doha_pass "bluetooth: controller visible (btmgmt info)"
		elif doha_sh dumpsys bluetooth_manager | grep -qiE 'state: *(ON|BLE_ON|OFF)'; then doha_pass "bluetooth: controller state seen (dumpsys bluetooth_manager)"
		else doha_skip "bluetooth: neither btmgmt nor dumpsys answered"; fi
	else doha_fail "bluetooth: hci0 missing from /sys/class/bluetooth"; doha_skip "bluetooth: no controller to look at"; fi
	# PMI632 qg marker (0224/0225)
	if echo "$dm" | grep -q 'coulomb counter: saved level'; then doha_pass "pmi632: qg saved-level line (0224/0225) seen"
	else doha_skip "pmi632: no qg saved-level line (only logged when a saved level exists)"; fi
	# global
	e=$(echo "$dm" | grep -E 'Oops|WARNING:|BUG:' | head -3)
	if [ -z "$e" ]; then doha_pass "global: no Oops/WARNING:/BUG: in dmesg"; else doha_fail "global: $e"; fi
	echo "move74-recheck: $DOHA_PASS passed, $DOHA_FAIL failed, $DOHA_SKIP skipped"
	[ "$DOHA_FAIL" = 0 ]
}

# ---- selftest ---------------------------------------------------------------
# State files in the fake's dir: bad (dmesg-bad.txt, no wlan0), nobt.
m74_fake() {
	local d=$1 f=$(dirname "$0")/tests/fixtures/move74; mkdir -p "$d/bin"
	echo TESTUNIT01 > "$d/serial"; cp -r "$f" "$d/fx"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; root) touch "$d/rooted"; exit 0 ;; shell) shift ;; *) exit 0 ;; esac
fx=$d/fx
case "$*" in
dmesg) if [ -e "$d/dmdeny" ] && [ ! -e "$d/rooted" ]; then echo "dmesg: klogctl: Permission denied"
	elif [ -e "$d/dminit" ]; then echo "[    1.0] init: chmod /x failed: Operation not permitted"; cat "$fx/dmesg-good.txt"
	elif [ -e "$d/bad" ]; then cat "$fx/dmesg-bad.txt"; else cat "$fx/dmesg-good.txt"; fi ;;
"uname -r") if [ -e "$d/rc5" ]; then echo 7.4.0-rc5-doha; elif [ -e "$d/oldk" ]; then echo 4.14.357; else echo '7.4.0-doha+'; fi ;;
"zcat /proc/config.gz") if [ -e "$d/badcfg" ]; then grep -v ATH10K "$fx/config-good.txt"; else cat "$fx/config-good.txt"; fi; [ -e "$d/rc5" ] || echo CONFIG_ACPI_WMI=m ;;
"cat /proc/modules; echo DOHA_EOT")
	if [ -e "$d/modfail" ]; then echo "error: closed" >&2; exit 1; fi
	printf 'q6v5_mss 1 0 - Live 0x0\nbtqcomsmd 1 0 - Live 0x0\nDOHA_EOT\n' ;;
"cat /proc/modules") printf 'q6v5_mss 1 0 - Live 0x0\nbtqcomsmd 1 0 - Live 0x0\n' ;;
"ls /dev") printf 'null\nfastrpc-adsp\nfastrpc-cdsp\nwatchdog0\n'; [ -e "$d/bad" ] && true ;;
"ls /sys/bus/rpmsg/devices") cat "$fx/rpmsg-good.txt" ;;
"cat /proc/interrupts") cat "$fx/interrupts-good.txt" ;;
"ls /sys/class/net") echo lo; [ -e "$d/bad" ] || echo wlan0 ;;
"ls /sys/class/bluetooth") [ -e "$d/nobt" ] || echo hci0 ;;
"id -u") echo 0 ;;
"btmgmt info") printf 'Index list with 1 item\nprimary controller info:\n\taddr 00:11:22:33:44:55 version 9\n' ;;
*) exit 0 ;;
esac
FAKE
	chmod +x "$d/bin/adb"
}
m74_selftest() {
	local t out oldpath=$PATH bad; t=$(mktemp -d) || return 1
	m74_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_ROOT_SLEEP=0 DOHA_POLL=0; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	has() { echo "$out" | grep -qE "$1" && echo ok || echo no; }
	go() { : > "$t/log"; out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0; m74_run; echo "rc=$?" ); }
	nowrite() { # every adb call is on the read-only allowlist
		bad=$(grep -vE '^(-s [A-Z0-9]+ )?(devices|shell (dmesg|uname -r|zcat /proc/config.gz|cat /proc/modules; echo DOHA_EOT|ls /dev|ls /sys/bus/rpmsg/devices|cat /proc/interrupts|ls /sys/class/(net|bluetooth)|btmgmt info|dumpsys bluetooth_manager))$' "$t/log")
		doha_expect "$1: only read commands issued" "${bad:-none}" none
		doha_expect "$1: /dev/watchdog never opened" "$(grep -c 'watchdog' "$t/log" | tr -d ' ')" 0
	}
	go
	doha_expect good_rc "$(has 'rc=0')" ok
	doha_expect good_counts "$(has '0 failed, 1 skipped')" ok
	doha_expect good_wifi "$(has 'PASS wifi: ath10k firmware boot lines')" ok
	doha_expect good_wdt "$(has 'PASS watchdog: bark IRQ')" ok
	doha_expect good_bt "$(has 'PASS bluetooth: controller visible')" ok
	doha_expect good_v74 "$(has 'PASS kernel: 7.4.0-doha\+ \(base v74\)')" ok
	doha_expect good_cfg "$(has 'PASS config: CONFIG_QCOM_FASTRPC=y')" ok
	doha_expect good_wmi "$(has 'PASS config: ACPI_WMI=m')" ok
	doha_expect good_mods "$(has 'PASS modules: 2 loaded')" ok
	doha_expect good_fastrpc_up "$(has 'PASS fastrpc: 0129-0134 come from upstream')" ok
	doha_expect good_noroot_note "$(has 'adb root')" no
	doha_expect good_qg_skip "$(has 'SKIP pmi632')" ok
	nowrite good
	touch "$t/modfail"; go
	doha_expect modfail_inconclusive "$(has 'SKIP modules: INCONCLUSIVE')" ok
	doha_expect modfail_not_loaded "$(has 'PASS modules')" no
	rm -f "$t/modfail"
	touch "$t/dmdeny"; go
	doha_expect dmdeny_root_note "$(has "NOTE: .*'adb root' was run")" ok
	doha_expect dmdeny_rc "$(has 'rc=0')" ok
	rm -f "$t/dmdeny" "$t/rooted"
	touch "$t/dminit"; go
	doha_expect dminit_no_root "$(has "'adb root' was run")" no
	doha_expect dminit_rc "$(has 'rc=0')" ok
	rm -f "$t/dminit"
	touch "$t/rc5"; go
	doha_expect rc5_rc "$(has 'rc=0')" ok
	doha_expect rc5_base "$(has 'PASS kernel: 7.4.0-rc5-doha \(base rc5\)')" ok
	doha_expect rc5_fastrpc "$(has 'PASS fastrpc: 0129-0134 are our patches')" ok
	doha_expect rc5_nowmi "$(has 'ACPI_WMI')" no
	nowrite rc5
	rm -f "$t/rc5"; touch "$t/oldk"; go
	doha_expect oldk_rc "$(has 'rc=1')" ok
	doha_expect oldk_msg "$(has "FAIL kernel: '4.14.357'")" ok
	rm -f "$t/oldk"; touch "$t/badcfg"; go
	doha_expect badcfg_msg "$(has 'FAIL config: CONFIG_ATH10K_SNOC=y missing')" ok
	rm -f "$t/badcfg"
	touch "$t/bad"; go
	doha_expect bad_rc "$(has 'rc=1')" ok
	doha_expect bad_wlan0 "$(has 'FAIL wifi: wlan0 missing')" ok
	doha_expect bad_fwline "$(has 'FAIL wifi: no ath10k firmware boot line')" ok
	doha_expect bad_warning "$(has 'FAIL global: .*WARNING:')" ok
	nowrite bad
	rm -f "$t/bad"; touch "$t/nobt"; go
	doha_expect nobt_rc "$(has 'rc=1')" ok
	doha_expect nobt_msg "$(has 'FAIL bluetooth: hci0 missing')" ok
	PATH=$oldpath
	doha_refusal_case move74-recheck.sh "$0" run
	rm -rf "$t"; doha_summary "move74-recheck.sh selftest"
}

case ${1:-} in
selftest) doha_int_default "$@"; m74_selftest; exit $? ;;
run) m74_run; exit $? ;;
*) echo "usage: $0 run | selftest" >&2; exit 2 ;;
esac
