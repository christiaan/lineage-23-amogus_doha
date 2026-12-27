#!/system/bin/sh
# Runs ON the phone, as root, from test-boot.sh wifi (M7c, doha_android#186):
# Wi-Fi state of the mainline Android product, unattended. Prints counts and
# yes/no verdicts only: never an SSID or a BSSID of the neighbours' networks,
# and never one of the phone's MAC addresses (compared here, on the phone).
# Configures no network and holds no credentials, so Wi-Fi can't associate.
# Usage: sh wifi-check.sh [cycles]   (off/on cycles after the first enable, default 2)
# Needs wifi-guard.sh next to it. Exit: 0 done, 1 a Wi-Fi step failed, 3
# INCONCLUSIVE or REFUSED (adb over Wi-Fi, adb over TCP or Wireless debugging:
# Wi-Fi off would strand the phone), 4 Wi-Fi NOT RESTORED (outranks the rest).
# Every cmd wifi / dumpsys wifi call is bounded (timeout -k 2, wifi-guard.sh):
# a hang is INCONCLUSIVE, never a pass.
# Wi-Fi goes back to its state at the start on any exit or signal.
# test -r first: under sh/dash a failing `.` of a missing file ends the shell
# before any `||` runs, so the message would never print
[ -r "$(dirname "$0")/wifi-guard.sh" ] || { echo "INCONCLUSIVE: wifi-guard.sh not found next to the script: not starting"; exit 3; }
. "$(dirname "$0")/wifi-guard.sh"
doha_int_default "$@"
CYCLES=${1:-2}
case $CYCLES in ''|*[!0-9]*) echo "cycles must be a number: $CYCLES"; exit 2 ;; esac
# 32-bit sh (#256): `[ $c -le 3000000000 ]` is false, so the cycles would be skipped silently
[ ${#CYCLES} -le 3 ] || { echo "cycles must be at most 999: $CYCLES"; exit 2; }
RC=0   # 1: a Wi-Fi step failed; 3: something couldn't be judged
T=${DOHA_WIFI_T:-/data/local/tmp/doha-wifi}
# $T holds the scanned BSSIDs and SSIDs for the privacy check: always gone at the
# end. The trap comes first, so a refusal or a failed arm removes it too; after
# the arm the guard's EXIT/INT/TERM/HUP trap also puts Wi-Fi back as it was
doha_early_trap
rm -rf "$T"; mkdir -p "$T"; chmod 0700 "$T"
WG_CLEANUP='rm -rf "$T"'
doha_refuse_tcp || exit 3
# DOHA_WIFI_* only let wifi-selftest.sh point the script at fakes (host, no phone)
NET=${DOHA_WIFI_NET:-/sys/class/net/wlan0}
doha_wifi_arm || exit 3

up() { cut -d' ' -f1 /proc/uptime; }
ms_since() { awk -v a="$1" -v b="$(up)" 'BEGIN { printf "%d", (b - a) * 1000 }'; }
mask() { sed -E 's/([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}/<mac>/g; s/"[^"]*"/"<ssid>"/g'; }
# The framework's real state: `cmd wifi status` only says enabled or disabled
# (disabling and enabling both read "disabled"); ActiveModeWarden's dump line
# names all four.
wifi_state() { doha_to dumpsys wifi 2>/dev/null | grep -m1 -E '^Wi-Fi is ' | sed 's/^Wi-Fi is //'; }
inconclusive() { echo "INCONCLUSIVE: $*"; [ $RC = 1 ] || RC=3; }
# wq ARGS...: bounded `cmd wifi ARGS` into $T/q (empty on a hang, with a verdict line)
wq() {
	doha_to cmd wifi "$@" > $T/q 2>&1; local rc=$?
	doha_hung $rc && { : > $T/q; inconclusive "cmd wifi $1 hung (> $WG_TMO s)"; }
	return 0
}
set_wifi() { # enabled|disabled
	local t0 i=0 rc st
	t0=$(up)
	doha_to cmd wifi set-wifi-enabled "$1" > /dev/null 2>&1; rc=$?
	doha_hung $rc && { inconclusive "set-wifi-enabled $1 hung (> $WG_TMO s)"; return 1; }
	while st=$(wifi_state); [ "$st" != "$1" ]; do
		i=$((i + 1))
		if [ $i -gt 120 ] || [ "$(ms_since "$t0")" -gt 60000 ]; then
			[ -n "$st" ] || { inconclusive "set-wifi-enabled $1: dumpsys wifi unreadable for 60 s"; return 1; }
			echo "set-wifi-enabled $1: NOT reached after 60 s (state: $st)"; RC=1; return 1
		fi
		sleep 0.5
	done
	echo "set-wifi-enabled $1: reached after $(ms_since "$t0") ms"
}
pids() {
	echo "HAL $(pidof android.hardware.wifi-service), wpa_supplicant $(pidof wpa_supplicant), wificond $(pidof wificond), hostapd $(pidof hostapd)"
}
# list-scan-results prints each row as "  %17s  %9d  %18s   %7s    %-32s  %s"
# (BSSID, frequency, RSSI, age, SSID cut to 32, flags without spaces), so
# the SSID is the 32 characters that end 2 before the flags. Cut that way it
# keeps its exact spacing (for the privacy check).
ssids() { # scan file with header
	awk 'NR > 1 { f = match($0, /\[[^ ]*$/) ? RSTART : length($0) + 1
		x = substr($0, f - 34, 32); sub(/ +$/, "", x); sub(/^ +/, "", x); if (x != "") print x }' "$1"
}
# scan: trigger one through the framework, wait, count what it lists by
# band, and how many results are fresh (Age < 15 s: from this scan, not a
# cache that survived Wi-Fi off)
scan() {
	local n=$1
	local rc
	doha_to cmd wifi start-scan > /dev/null 2>&1; rc=$?
	doha_hung $rc && inconclusive "scan $n: start-scan hung (> $WG_TMO s)"
	sleep 10
	doha_to cmd wifi list-scan-results > $T/scan.$n 2>/dev/null; rc=$?
	if doha_hung $rc; then inconclusive "scan $n: list-scan-results hung (> $WG_TMO s)"
	elif [ $rc != 0 ]; then echo "INCONCLUSIVE: scan $n: list-scan-results failed"; fi
	[ -s $T/scan.$n ] || { echo "INCONCLUSIVE: scan $n: no scan result file (empty or unreadable), the 0 below is not a finding"; [ $RC = 1 ] || RC=3; }
	tail -n +2 $T/scan.$n | awk '
		{ f = $2; r = $3; sub(/\(.*/, "", r); n++
		  if (f < 3000) b24++; else if (f < 5925) b5++; else b6++
		  if ($4 + 0 < 15) fresh++
		  if (n == 1 || r + 0 > best) best = r + 0
		  ch[f]++ }
		END {
		  printf "scan results: %d BSS(es): %d at 2.4 GHz, %d at 5 GHz, %d at 6 GHz; %d fresh (age < 15 s); strongest %s dBm\n", n, b24, b5, b6, fresh, (n ? best : "-")
		  printf "channels (MHz:BSSes)"; for (c in ch) printf " %s:%d", c, ch[c]; printf "\n" }'
	echo "hidden (no SSID): $(( $(tail -n +2 $T/scan.$n | wc -l) - $(ssids $T/scan.$n | wc -l) ))"
	echo "kernel's own BSS list (iw scan dump): $(iw dev wlan0 scan dump 2>/dev/null | grep -c '^BSS ')"
}

main() {
	echo "== uptime $(up) boot_completed=$(getprop sys.boot_completed)"
	# baseline for the crash counts below: a marker in the kernel log, counted from there on
	MARK="doha186 run $$ $(up)"; echo "$MARK" >> ${DOHA_KMSG:-/dev/kmsg}
	echo "== services"
	getprop | grep -E 'init.svc.(vendor.wifi_hal_legacy|wpa_supplicant|hostapd|wificond)\]'
	pids
	echo "HAL started after the wlan0 wait: $(dmesg | grep -m1 'doha-wifi-hal:' | sed -E 's/^\[[ 0-9.]*\] //')"
	echo "== HAL's legacy HAL: $(grep -c 'Unable to get interface index for' ${DOHA_WIFI_HALLIB:-/vendor/lib64/libwifi-hal.so}) (1: goldfish nl80211 legacy HAL linked)"
	echo "== features"
	pm list features | grep -E 'android.hardware.wifi' | sort
	echo "== regulatory database"
	dmesg | grep -iE 'cfg80211|regulatory' | grep -v 'avc:' | tail -8
	echo "iw reg get:"; iw reg get 2>&1 | grep -E '^(global|country|phy)' | head -4
	wq get-country-code; echo "country code (framework): $(head -1 $T/q)"
	echo "== wlan0"
	ls -d $NET && echo "operstate $(cat $NET/operstate), device $(readlink $NET/device), phy $(basename "$(readlink $NET/phy80211)")"
	start_state=$(wifi_state)
	echo "== state at start: $start_state"
	[ -n "$start_state" ] || inconclusive "dumpsys wifi unreadable or hung: the state at the start is unknown"
	wq status; mask < $T/q | head -6

	case $start_state in
	disabled) ;;
	*)
		echo "== not off (LineageOS's def_wifi_on turns it on at boot): off first"
		set_wifi disabled
		sleep 2 ;;
	esac
	pids
	echo "== enable"
	set_wifi enabled
	sleep 3
	pids
	wq status; mask < $T/q | head -6
	echo "wlan0 operstate $(cat $NET/operstate), flags $(cat $NET/flags)"
	echo "== dumpsys wifi (selected lines, addresses masked)"
	doha_to dumpsys wifi > $T/dumpsys 2>&1; rc=$?
	doha_hung $rc && inconclusive "dumpsys wifi hung (> $WG_TMO s)"
	grep -E 'Wi-Fi is|mWifiState|Verbose logging|mVerboseLoggingEnabled|isScanAlwaysAvailable|SupportedFeatures|mSupportedFeatureSet|StaFactoryMac|FactoryMac|factory_mac|MacRandomization|isConnectedMacRandomizationEnabled|mCountryCode|getCountryCode|Supplicant state|mClientInterfaceName' $T/dumpsys | grep -v -i 'ssid' | mask | sort | uniq -c | head -40
	echo "== MAC addresses (compared here; verdicts only)"
	local boot phy cur fac rc
	boot=$(getprop ro.boot.wifimacaddr | cut -d, -f1 | tr A-F a-f)
	# the wiphy's permanent address, of whichever phy wlan0 belongs to
	phy=$(tr A-F a-f < $NET/phy80211/macaddress 2>/dev/null)
	cur=$(tr A-F a-f < $NET/address)
	# the factory MAC the framework stored (config_wifiSaveFactoryMacToWifiConfigStore);
	# dumpsys wifi lists its settings store as wifi_sta_factory_mac_address=<mac>
	fac=$(grep -oE 'wifi_sta_factory_mac_address=([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}' $T/dumpsys | head -1 | cut -d= -f2 | tr A-F a-f)
	la() { case $(echo "$1" | cut -c2) in 2|3|6|7|a|b|e|f) echo yes ;; *) echo no ;; esac; }
	echo "bootloader's wifimacaddr present: $([ -n "$boot" ] && echo yes || echo no)"
	echo "wiphy (permanent) MAC present: $([ -n "$phy" ] && echo yes || echo no); == bootloader's wifimacaddr: $([ -n "$boot" ] && [ "$phy" = "$boot" ] && echo yes || echo no); locally administered (random): $(la "$phy")"
	echo "framework's stored factory MAC present: $([ -n "$fac" ] && echo yes || echo no); == wiphy MAC: $([ -n "$fac" ] && [ "$fac" = "$phy" ] && echo yes || echo no)"
	echo "wlan0's current MAC == wiphy MAC: $([ -n "$phy" ] && [ "$cur" = "$phy" ] && echo yes || echo no) (no: Android randomized it); locally administered: $(la "$cur")"
	echo "addr_assign_type of wlan0: $(cat $NET/addr_assign_type) (0 permanent, 1 random, 3 set)"
	rm -f $T/dumpsys

	echo "== scan 1"
	scan 1
	local c=1
	while [ $c -le "$CYCLES" ]; do
		echo "== off/on cycle $c"
		set_wifi disabled
		sleep 2
		echo "after off: $(pids); wlan0 $(cat $NET/operstate)"
		set_wifi enabled
		sleep 3
		echo "after on: $(pids); wlan0 $(cat $NET/operstate)"
		scan $((c + 1))
		c=$((c + 1))
	done

	echo "== crashes and restarts (since this run's marker in the kernel log)"
	if dmesg > $T/dm.now 2>/dev/null && grep -qF "$MARK" $T/dm.now; then
		awk -v m="$MARK" 'f { print } index($0, m) { f = 1 }' $T/dm.now > $T/dm.run
	else
		: > $T/dm.run
		echo "INCONCLUSIVE: dmesg unreadable or empty, or this run's marker is not in it: the kernel counts below are not findings"; [ $RC = 1 ] || RC=3
	fi
	echo "crash buffer, Wi-Fi processes: $(logcat -d -b crash | grep -ciE 'wifi|wpa_supplicant|hostapd|wificond')"
	echo "tombstones: $(ls ${DOHA_WIFI_TOMBS:-/data/tombstones} 2>/dev/null | grep -c tombstone)"
	echo "init: Wi-Fi services that died by a signal: $(grep -E "init: .*Service '(vendor.wifi_hal_legacy|wpa_supplicant|hostapd|wificond)'" $T/dm.run | grep -ciE 'signal|crash')"
	grep -E "init: .*Service '(vendor.wifi_hal_legacy|wpa_supplicant|hostapd|wificond)'" $T/dm.run | sed -E 's/^\[[ 0-9.]*\] //; s/pid [0-9]+/pid N/; s/took [0-9.]+ seconds/took N s/' | sort | uniq -c | tail -8
	echo "WLAN firmware or modem crashes in the kernel log: $(grep -v 'avc:' $T/dm.run | grep -ciE 'ath10k.*(crash|firmware restart)|remoteproc.*(crash|recover)|q6v5.*(fatal|watchdog)|PDM:')"
	echo "== kernel: ath10k, wlan0 (last lines, addresses masked)"
	dmesg | grep -iE 'ath10k|wlan0|cfg80211' | grep -v 'avc:' | mask | tail -15
	echo "== logcat: HAL, supplicant, wificond (no lines that name an SSID; addresses masked)"
	logcat -d -b all | grep -E 'android.hardware.wifi|WifiHAL|wifi-service|wpa_supplicant|wificond|WifiVendorHal|HalDevMgr|SupplicantStaIfaceHal|WifiNative' |
		grep -viE 'ssid' | grep -v 'avc:' | mask | tail -50

	case $start_state in
	disabled) echo "== back off, as at the start"; set_wifi disabled ;;
	esac
}

main > $T/report 2>&1

# Privacy check, last: are any of the BSSIDs or SSIDs that any scan of this
# run saw in logcat, dmesg or this report? The patterns never leave $T.
for f in $T/scan.*; do
	[ -f "$f" ] || continue
	tail -n +2 "$f" | awk '{ print tolower($1) }' | grep -E '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'
	ssids "$f"
done | sort -u > $T/pat
logcat -d -b all > $T/logcat 2>&1
dmesg > $T/dmesg 2>&1
# The report itself, minus any line that would name a neighbour's network
if [ -s $T/pat ]; then grep -viF -f $T/pat $T/report; else cat $T/report; fi
echo "== privacy check"
if [ -s $T/pat ]; then
	echo "log lines holding a BSSID or SSID from this run's scans ($(wc -l < $T/pat) patterns; SSIDs of any length, so a very short one can over-count):"
	echo "logcat $(grep -icF -f $T/pat $T/logcat), dmesg $(grep -icF -f $T/pat $T/dmesg), this report $(grep -icF -f $T/pat $T/report) (left out above)"
	echo "logcat by tag:"; grep -iF -f $T/pat $T/logcat | awk '{ print "   ", $5, $6 }' | sort | uniq -c
	echo "logcat lines other than PasspointManager's ANQP line (test-boot.sh drops that one from saved logs): $(grep -iF -f $T/pat $T/logcat | grep -vc 'PasspointManager: ANQP')"
else
	echo "nothing scanned to look for"
fi
exit $RC
