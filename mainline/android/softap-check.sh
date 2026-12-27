#!/bin/bash
# Phone-side SoftAP check beyond the open 2.4 GHz case of wifi-connect-check.sh
# (doha_android#255, backlog 738). Drives only the test unit (doha_guard) and
# needs `adb root`. Written at the desk, NOT yet run on the phone.
#
# Usage: softap-check.sh run <runname>     (log: ~/doha/mainline/logs/<runname>/softap.txt)
# The selftest is the softap case in wifi-selftest.sh (fake adb, no phone).
#
# Steps, each PASS / FAIL / SKIP:
#  1. refuses (exit 3, nothing started) unless no mobile data is up
#     (doha_data_check: no MOBILE CONNECTED/CONNECTING, no rmnet address); it
#     never turns data on, and the AP has no mobile uplink to tether.
#  2. `cmd wifi get-softap-supported-features` is logged (does ath10k's
#     firmware report 5 GHz AP and WPA3-SAE?). Only logged: SAE is not started.
#  3. per band (2.4 GHz `-b 2`, 5 GHz `-b 5`; 5 GHz is SKIP when the features
#     do not list it): start-softap with WPA2 and a passphrase made fresh for
#     this run (random, never written down or committed) and a test SSID;
#     `iw dev` shows an interface of `type AP`; `ip addr` on it has the
#     tethering address; `dumpsys wifi` shows the softap state ENABLED; then
#     stop-softap and Wi-Fi is enabled again (and reconnected, if it was).
# SSID and passphrase are masked in everything printed and logged, as are MAC
# addresses. Wi-Fi (enabled/disabled, connected) is read first and put back at
# the end and on any exit or signal; a stop-softap or restore that fails is
# reported ("NOT restored" on stderr). An EXIT/INT/TERM/HUP trap runs
# stop-softap and the restore once the first start is armed.
# Exit: 0 all passed, 1 a step failed (also: data up afterwards, restore or
# stop failed), 2 usage/guard, 3 REFUSED (data up, adb over TCP) or
# INCONCLUSIVE (Wi-Fi state or the feature list unreadable). USB only: a TCP
# serial is refused. SOFTAP_WAIT (polls, default 15) and DOHA_POLL (seconds,
# default 2) must be whole numbers. The host client part stays manual: a second device joins the AP and
# `ip neigh` on the phone (or the device's own list) shows it.
set -u
. "$(dirname "$0")/lib/doha-test.sh"
doha_int_default "$@"   # re-exec with INT/HUP at default when started under nohup or &
DOHA_SKIP=0
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }

SSID= PASS= ARMED=0 WIFI0= CONN0=0 WAITS=${SOFTAP_WAIT:-15} POLL=${DOHA_POLL:-2}
# mk: masks the run's SSID and passphrase (both plain alphanumerics), MACs, coordinates.
mk() { sed -e "s/$PASS/<pass>/g" -e "s/$SSID/<ssid>/g" | doha_redact; }
# sp_stop: stop-softap; 0 only when the phone says "stopped successfully".
sp_stop() {
	local o; o=$(doha_sh cmd wifi stop-softap 2>&1 | mk)
	printf '%s\n' "$o" | tail -1
	printf '%s\n' "$o" | grep -q 'stopped successfully'
}
# sp_wifi_state: enabled | disabled | (empty: unreadable)
sp_wifi_state() {
	doha_sh cmd wifi status | awk '/^Wifi is (enabled|disabled)/ { print $3; exit }'
}
# sp_want: the Wi-Fi state to wait for: conn (enabled and connected), enabled, disabled
sp_want() { if [ "$WIFI0" = enabled ] && [ "$CONN0" = 1 ]; then echo conn; else echo "$WIFI0"; fi; }
# sp_wifi_up WANT: waits until Wi-Fi is in the state WANT.
sp_wifi_up() {
	local i st
	for ((i = 0; i < WAITS; i++)); do
		st=$(doha_sh cmd wifi status)
		case $1 in
		disabled) printf '%s\n' "$st" | grep -q '^Wifi is disabled' && return 0 ;;
		*) if printf '%s\n' "$st" | grep -q '^Wifi is enabled'; then
			[ "$1" != conn ] && return 0
			printf '%s\n' "$st" | grep -q '^Wifi is connected' && return 0
		fi ;;
		esac
		sleep "$POLL"
	done
	return 1
}
# sp_restore: stop-softap, then Wi-Fi back to what it was at the start. 1 (and
# "NOT restored" on stderr) when either did not work.
sp_restore() {
	local rc=0
	sp_stop > /dev/null || { echo "NOT restored: stop-softap did not report 'stopped successfully': the AP may still be up on the phone" >&2; rc=1; }
	if ! sp_wifi_up "$(sp_want)"; then
		doha_sh cmd wifi set-wifi-enabled "$WIFI0" > /dev/null 2>&1
		sp_wifi_up "$WIFI0" || { echo "NOT restored: Wi-Fi was $WIFI0 at the start and is not now" >&2; rc=1; }
	fi
	return $rc
}
sp_trap() {
	trap '' INT TERM HUP
	[ "$ARMED" = 1 ] || return 0
	ARMED=0
	sp_restore
	return 0
}
# sp_band N label
sp_band() {
	local b=$1 lb=$2 out i ifc= ip= state= w
	out=$(doha_sh cmd wifi start-softap "$SSID" wpa2 "$PASS" -b "$b" | mk)
	if ! printf '%s\n' "$out" | grep -q 'enabled successfully'; then
		doha_fail "$lb: start-softap did not report 'enabled successfully' ($(printf '%s' "$out" | tail -1 | cut -c1-100))"
		sp_stop > /dev/null || doha_fail "$lb: stop-softap did not report 'stopped successfully' after the failed start"
		return
	fi
	for ((i = 0; i < WAITS; i++)); do
		ifc=$(doha_sh iw dev | awk '$1 == "Interface" { n = $2 } $1 == "type" && $2 == "AP" { print n; exit }')
		[ -n "$ifc" ] && break; sleep "$POLL"
	done
	if [ -n "$ifc" ]; then doha_pass "$lb: iw dev shows $ifc as type AP"; else doha_fail "$lb: no interface of type AP in iw dev after ${WAITS} polls"; fi
	case $ifc in ''|*[!A-Za-z0-9_.-]*) ;; *)
		ip=$(doha_sh ip addr show "$ifc" | awk '$1 == "inet" { print $2; exit }')
		if [ -n "$ip" ]; then doha_pass "$lb: $ifc has the tethering address $ip"; else doha_fail "$lb: $ifc has no IPv4 address"; fi ;;
	esac
	state=$(doha_sh dumpsys wifi | grep -i softap | grep -ow 'ENABLED\|DISABLED\|ENABLING\|DISABLING\|FAILED' | head -1)
	if [ "$state" = ENABLED ]; then doha_pass "$lb: dumpsys wifi softap state ENABLED"; else doha_fail "$lb: dumpsys wifi softap state '${state:-none}', want ENABLED"; fi
	sp_stop > /dev/null || doha_fail "$lb: stop-softap did not report 'stopped successfully': the AP may still be up"
	w=$(sp_want)
	if sp_wifi_up "$w"; then doha_pass "$lb: after stop-softap Wi-Fi is back as at the start ($w)"; else doha_fail "$lb: Wi-Fi not back ($w) after stop-softap"; fi
}
sp_run() {
	local run=$1 L feat c rc
	case $WAITS in ''|*[!0-9]*|0) echo "SOFTAP_WAIT must be a whole number of polls, at least 1: '$WAITS'" >&2; return 2 ;; esac
	case $POLL in ''|*[!0-9]*) echo "DOHA_POLL must be a whole number of seconds: '$POLL'" >&2; return 2 ;; esac
	doha_guard || return 2
	case ${DOHA_S:-} in *:*) echo "REFUSED: adb serial $DOHA_S is a TCP address: Wi-Fi off would strand the phone (USB only)" >&2; return 3 ;; esac
	L=$(doha_logdir "$run") || return 2
	exec > >(tee "$L/softap.txt") 2>&1
	doha_root || { echo "FAIL: no adb root on the test build" >&2; return 2; }
	c=$(doha_data_check); rc=$?
	echo "mobile data: $c"
	if [ $rc != 0 ]; then echo "REFUSED: mobile data is up or its state is unknown; nothing started (this script never turns data on or off)" >&2; return 3; fi
	WIFI0=$(sp_wifi_state)
	[ -n "$WIFI0" ] || { echo "INCONCLUSIVE: Wi-Fi state unreadable (cmd wifi status), can't restore it afterwards: not starting"; return 3; }
	doha_sh cmd wifi status | grep -q '^Wifi is connected' && CONN0=1
	echo "Wi-Fi at the start: $WIFI0$([ $CONN0 = 1 ] && echo ', connected')"
	SSID=doha255$(LC_ALL=C tr -dc 'a-z0-9' < /dev/urandom | head -c 6)
	PASS=$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 20)
	[ ${#PASS} = 20 ] && [ ${#SSID} = 13 ] || { echo "INCONCLUSIVE: could not make a random SSID/passphrase: not starting"; return 3; }
	feat=$(doha_sh cmd wifi get-softap-supported-features | mk)
	echo "== supported features"; echo "$feat"
	printf '%s\n' "$feat" | grep -qi 'supported' || { echo "INCONCLUSIVE: cmd wifi get-softap-supported-features gave nothing usable (adb lost?): not starting an AP"; return 3; }
	trap sp_trap EXIT; trap 'sp_trap; exit 143' TERM; trap 'sp_trap; exit 130' INT; trap 'sp_trap; exit 129' HUP
	ARMED=1
	printf '%s\n' "$feat" | grep -qi 'sae.*true' && echo "INFO wpa3-sae: reported" || echo "INFO wpa3-sae: not reported"
	echo "== 2.4 GHz WPA2"; sp_band 2 "2.4GHz"
	echo "== 5 GHz WPA2"
	if printf '%s\n' "$feat" | grep -qi '5_\?ghz.*true'; then sp_band 5 "5GHz"
	else doha_skip "5GHz: the firmware does not report 5 GHz AP support"; fi
	# ARMED stays 1 through the final restore: a signal during it runs the trap's restore too
	# (the trap ignores further signals), so the restore is finished, not abandoned
	if sp_restore; then doha_pass "SoftAP stopped and Wi-Fi as at the start ($WIFI0)"; else doha_fail "restore: SoftAP/Wi-Fi not as at the start (see NOT restored above)"; fi
	ARMED=0
	echo "== mobile data afterwards"
	if c=$(doha_data_check); then doha_pass "no mobile data after the run ($c)"; else doha_fail "mobile data is up or unknown after the run ($c)"; fi
	echo "softap-check: $DOHA_PASS passed, $DOHA_FAIL failed, $DOHA_SKIP skipped"
	[ "$DOHA_FAIL" = 0 ]
}
case ${1:-} in
run) [ -n "${2:-}" ] && [ $# = 2 ] || { echo "usage: $0 run <runname>" >&2; exit 2; }
	sp_run "$2"; exit $? ;;
*) echo "usage: $0 run <runname>" >&2; exit 2 ;;
esac
