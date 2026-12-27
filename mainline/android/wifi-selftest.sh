#!/bin/bash
# Host selftest of the three on-phone Wi-Fi checks (doha_android#87):
# wifi-check.sh, wifi-connect-check.sh, wifi-key-check.sh. No phone, no adb:
# they run ON the phone, so the commands they call (cmd, dumpsys, iw, ip,
# ping, getprop, dmesg, logcat, sleep, ...) are fakes on PATH, driven by
# state files. Fixtures: tests/fixtures/wifi/ (dmesg and iw excerpts are
# real output of earlier runs; the scan list follows the row format named in
# wifi-check.sh, with placeholder BSSIDs and SSIDs).
# Usage: mainline/android/wifi-selftest.sh
. "$(dirname "$0")/lib/doha-test.sh"
HERE=$(cd "$(dirname "$0")" && pwd); FX=$HERE/tests/fixtures/wifi
# synthetic fixture (documentation IP ranges 192.0.2/198.51.100, no real capture) in the real dumpsys shape (ni{WIFI CONNECTED ...}), shared with p1223e-check selftest (PR 756). Not-validated variant: derived by sed in the fake (VALIDATED -> NOT_VAL); mobile-only: the fake prints only the MOBILE line.
FXC=$HERE/fixtures/dumpsys-connectivity-wifi-mobile.txt

wfake() { # dir: fake on-phone commands in dir/bin, state in dir/st
	local d=$1 n; mkdir -p "$d/bin" "$d/st" "$d/sys/phy"
	cat > "$d/bin/fk" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); s=$d/st; n=$(basename "$0"); FXC=$(cat "$d/fxc")
echo "$n $*" >> "$d/log"
# sig PATTERN SIGNAL: signal the script under test, but only a process of THIS selftest (its env
# carries DOHA_FK=$d): a bare pgrep -f also hit the checks of another selftest running at the
# same time (other agent, nohup run), which was the "4 FAIL once" flake
sig() { local p; for p in $(pgrep -f "$1"); do tr '\0' '\n' < /proc/$p/environ 2>/dev/null | grep -qx "DOHA_FK=$d" && kill -$2 $p; done; true; }
case $n in
sleep|input) exit 0 ;;
svc) ;;
settings) [ -e "$s/hang.settings" ] && exec /usr/bin/sleep 30; [ -e "$s/noadbwifi" ] && [ "$3" = adb_wifi_enabled ] && exit 0
	[ "$1" = get ] && { [ "$3" = adb_wifi_enabled ] && cat "$s/adbwifi" 2>/dev/null || cat "$s/stay"; }; exit 0 ;;
pidof) echo 1234 ;;
id) echo 0 ;;
pm) echo feature:android.hardware.wifi ;;
dmesg) [ -e "$s/nodmesg" ] && exit 1; cat "$s/dmesg" "$d/kmsg" "$s/dmesg_after" 2>/dev/null ;;
logcat) case "$*" in *crash*) ;; *) cat "$s/logcat" ;; esac ;;
getprop) case $1 in
	"") printf '[init.svc.vendor.wifi_hal_legacy]: [running]\n[init.svc.wpa_supplicant]: [running]\n[init.svc.wificond]: [running]\n' ;;
	service.adb.tcp.port|persist.adb.tcp.port) cat "$s/tcpport" 2>/dev/null ;;
	service.adb.tls.port|persist.adb.tls_port) cat "$s/tlsport" 2>/dev/null ;;
	sys.boot_completed) echo 1 ;; ro.boot.wifimacaddr) cat "$s/bootmac" ;; esac ;;
dumpsys) case $1 in
	wifi) [ -e "$s/hang.dumpsys" ] && exec /usr/bin/sleep 30
		echo "Wi-Fi is $(cat "$s/wstate")"; echo "Verbose logging is off"; echo "mClientInterfaceName: wlan0"
		echo "wifi_sta_factory_mac_address=$(cat "$s/facmac")"
		[ -e "$s/softap" ] && echo "SoftApManager{id=2 iface=wlan1} mCurrentState: $([ -e "$s/apdisabled" ] && echo DISABLED || echo ENABLED)" ;;
	connectivity) echo "Active default network: none"; [ -e "$s/conn" ] && { if [ -e "$s/novalid" ]; then grep 'ni{WIFI' "$FXC" | sed 's/VALIDATED/NOT_VAL/g'; else grep 'ni{WIFI' "$FXC"; fi; }
		[ -e "$s/mobile" ] && grep 'ni{MOBILE' "$FXC"; true ;; esac ;;
iw) case "$*" in
	"dev wlan0 link") if [ -e "$s/conn" ]; then echo "Connected to 02:00:00:00:00:99 (on wlan0)"; cat "$s/iwlink"; else echo "Not connected."; fi ;;
	"dev wlan0 scan dump") tail -n +2 "$s/scan" | awk '{ print "BSS " $1 "(on wlan0)" }' ;;
	"reg get") printf 'global\ncountry US: DFS-FCC\nphy#0\ncountry US: DFS-FCC\n' ;;
	dev) [ -e "$s/softap" ] && printf 'phy#0\n\tInterface wlan1\n\ttype AP\n' || printf 'phy#0\n\tInterface wlan0\n\ttype managed\n' ;; esac ;;
ip) case "$*" in
	"-4 addr show wlan0") [ -e "$s/conn" ] && echo "    inet 192.168.190.23/24 brd 192.168.190.255 scope global wlan0" ;;
	"addr show wlan1") [ -e "$s/softap" ] && printf '7: wlan1: <UP> state UP\n    inet 192.168.43.1/24 brd 192.168.43.255 scope global wlan1\n    inet6 fe80::1/64 scope link\n' ;;
	addr) printf '1: lo: <LOOPBACK,UP> mtu 65536\n    inet 127.0.0.1/8 scope host lo\n5: wlan0: <UP> state UP\n'
		[ -e "$s/mobile" ] && printf '9: rmnet_data0: <UP> state UP\n    inet 10.1.2.3/30 scope global rmnet_data0\n' ;;
	"link show wlan0") [ -e "$s/conn" ] && echo "5: wlan0: <UP> state UP" || echo "5: wlan0: <> state DOWN" ;; esac ;;
ping) if [ -e "$s/conn" ]; then printf -- '--- 192.168.190.1 ping statistics ---\n3 packets transmitted, 3 received, 0%% packet loss, time 2003ms\nrtt min/avg/max/mdev = 1/2/3/1 ms\n'
	else printf -- '--- 192.168.190.1 ping statistics ---\n3 packets transmitted, 0 received, 100%% packet loss, time 2003ms\n\n'; exit 1; fi ;;
cmd) [ "$1" = wifi ] || exit 0; shift; c=$1; shift
	[ -e "$s/nocmd" ] && { echo "cmd: Can't find service: wifi" >&2; exit 20; }
	[ -e "$s/hang.$c" ] && exec /usr/bin/sleep 30
	case $c in
	set-wifi-enabled) [ -e "$s/stuck" ] && exit 0; echo "$1" > "$s/wstate"
		if [ "$1" = disabled ]; then rm -f "$s/conn"; else [ -e "$s/autojoin" ] && touch "$s/conn"; fi ;;
	status) [ -e "$s/nostatus" ] && exit 1
		if [ "$(cat "$s/wstate")" = enabled ]; then echo "Wifi is enabled"; echo "Wifi scanning is only available when wifi is enabled"
		echo "==== ClientModeManager instance: ConcreteClientModeManager{id=1 iface=wlan0 role=ROLE_CLIENT_PRIMARY} ===="
		[ -e "$s/conn" ] && echo 'Wifi is connected to "<ssid>"' || echo "Wifi is not connected"
		else echo "Wifi is disabled"; fi ;;
	start-scan) ;;
	list-scan-results) [ -e "$s/stickafterscan" ] && touch "$s/stuck"; [ "$(cat "$s/wstate")" = enabled ] && cat "$s/scan" ;;
	get-country-code) echo "Wifi Country Code = NL" ;;
	list-networks) [ -e "$s/saved" ] && printf 'Network Id      SSID                         Security type\n0               doha190test                  open\n1               doha206test                  wpa2\n' ;;
	connect-network) touch "$s/saved"; [ -e "$s/noassoc" ] || touch "$s/conn" ;;
	forget-network) rm -f "$s/saved"
		# termwhen2: a second signal while the restore runs (the first one consumed termwhen)
		[ -e "$s/termwhen2" ] && [ ! -e "$s/termwhen" ] && { rm -f "$s/termwhen2"; sig '(^|/)bash [^ ]*wifi-[a-z-]*check\.sh' INT; } ;;
	start-softap) echo "$*" >> "$s/softap_args"; [ -e "$s/datalate" ] && touch "$s/mobile"; [ -e "$s/apfail" ] && { echo "SoftApManager: failed to start"; exit 0; }
		echo "SoftApManager: enabled successfully"; touch "$s/softap"
		[ -e "$s/termme" ] && { rm -f "$s/termme"; sig "softap-check.sh run termrun" TERM; } ;;
	stop-softap) echo stop >> "$s/softap_args"; [ -e "$s/termstop" ] && [ "$(grep -c '^stop$' "$s/softap_args")" = "$(cat "$s/termstop")" ] && sig "softap-check.sh run termfinal" TERM; [ -e "$s/stopfail" ] && { echo "SoftApManager: stop failed"; exit 0; }; rm -f "$s/softap"; [ -e "$s/stopkills" ] && echo disabled > "$s/wstate"; echo "Soft AP stopped successfully" ;;
	get-softap-supported-features) [ -e "$s/nofeat" ] && exit 0; printf 'wifi_softap_acs_supported: true\nwifi_softap_wpa3_sae_supported: %s\nwifi_softap_band_24_ghz_supported: true\nwifi_softap_band_5_ghz_supported: %s\n' "$([ -e "$s/nosae" ] && echo false || echo true)" "$([ -e "$s/no5g" ] && echo false || echo true)" ;;
	esac
	# termwhen: after this cmd wifi sub-command, signal the script (our parent) with termsig (default TERM)
	if [ "$(cat "$s/termwhen" 2>/dev/null)" = "$c" ]; then rm -f "$s/termwhen"; sig '(^|/)bash [^ ]*wifi-[a-z-]*check\.sh' "$(cat "$s/termsig" 2>/dev/null || echo TERM)"; fi ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/fk"
	for n in sleep svc settings input pidof id pm dmesg logcat getprop dumpsys iw ip ping cmd; do ln -sf fk "$d/bin/$n"; done
	ln -sfn phy "$d/sys/phy80211"; echo 00:00:5e:00:53:10 > "$d/sys/phy/macaddress"
	echo 00:00:5e:00:53:10 > "$d/sys/address"; echo down > "$d/sys/operstate"; echo 0x1003 > "$d/sys/flags"; echo 0 > "$d/sys/addr_assign_type"
	ln -sfn ../../../c800000.wifi "$d/sys/device"; echo 'Unable to get interface index for x' > "$d/lib"; mkdir -p "$d/tombs"
	echo 00:00:5E:00:53:10,00:00:5E:00:53:11 > "$d/st/bootmac"; echo 00:00:5e:00:53:10 > "$d/st/facmac"
	echo enabled > "$d/st/wstate"; echo 0 > "$d/st/stay"; mkdir -p "$d/data/local/tmp/ap"; cp "$FX/wpa2-fake.conf" "$d/data/local/tmp/ap/wpa2.conf"; cp "$HERE/wifi-guard.sh" "$d/"; cp "$FX/scan-4bss.txt" "$d/st/scan"; cp "$FX/dmesg-ok.txt" "$d/st/dmesg"
	echo "$FXC" > "$d/fxc"; cp "$FX/logcat-ok.txt" "$d/st/logcat"; cp "$FX/iw-link-ok.txt" "$d/st/iwlink"
}
# run script args...: output in $out; the fake's state files are in $s
run() {
	local sc=$1; shift
	out=$(env DOHA_FK=$W PATH="$W/bin:$PATH" DOHA_WIFI_T=$W/tmp DOHA_WIFI_NET=$W/sys DOHA_WIFI_HALLIB=$W/lib \
		DOHA_WIFI_TOMBS=$W/tombs DOHA_KMSG=$W/kmsg DOHA_AP_CONF=$W/data/local/tmp/ap/wpa2.conf DOHA_PROC_NET=$W/net timeout 60 bash "$HERE/$sc" "$@" 2>&1; echo "rc=$?")
}
has() { echo "$out" | grep -qE -- "$1" && echo yes || echo no; }
cnt() { echo "$out" | grep -cE -- "$1"; }

wifi_selftest() {
	DOHA_PASS=0 DOHA_FAIL=0; W=$(mktemp -d) || return 1; s=$W/st
	fresh() { rm -rf "$W"; wfake "$W"; mkdir -p "$W/net"; }

	# ---- wifi-check.sh ----
	fresh; run wifi-check.sh 1
	doha_expect check_pass_rc "$(has 'rc=0')" yes
	doha_expect check_pass_enable "$(has 'set-wifi-enabled enabled: reached after')" yes
	doha_expect check_pass_scan "$(has 'scan results: 4 BSS\(es\): 3 at 2.4 GHz, 1 at 5 GHz, 0 at 6 GHz; 4 fresh .*strongest -75 dBm')" yes
	doha_expect check_pass_channels "$(has 'channels .*2462:2')" yes
	doha_expect check_pass_kernel_bss "$(has "kernel's own BSS list \(iw scan dump\): 4")" yes
	doha_expect check_pass_macs "$(has "wiphy \(permanent\) MAC present: yes; == bootloader's wifimacaddr: yes; locally administered \(random\): no")" yes
	doha_expect check_pass_factory_mac "$(has "framework's stored factory MAC present: yes; == wiphy MAC: yes")" yes
	doha_expect check_pass_cycle "$(has '== off/on cycle 1')" yes
	doha_expect check_pass_privacy "$(has 'logcat 0, dmesg 0, this report 0')" yes
	doha_expect check_pass_no_crash "$(has 'tombstones: 0')" yes
	doha_expect check_no_ssid_printed "$(has 'NEIGHBOUR|02:00:00:00:00:0[1-4]')" no
	doha_expect check_cleans_tmp "$([ -e "$W/tmp" ] && echo left || echo gone)" gone
	# 32-bit sh (#256): a cycle count over 999 is refused, not skipped by a wrapped `-le`
	fresh; run wifi-check.sh 3000000000
	doha_expect check_cycles_huge_refused "$(has 'cycles must be at most 999')$(has 'rc=2')" yesyes
	doha_expect check_cycles_huge_no_wifi_touch "$(cat "$W/log" 2>/dev/null | grep -c set-wifi-enabled)" 0
	# FAIL: scan finds nothing
	fresh; cp "$FX/scan-empty.txt" "$s/scan"; run wifi-check.sh 1
	doha_expect check_scan_empty "$(has 'scan results: 0 BSS\(es\): 0 at 2.4 GHz, 0 at 5 GHz, 0 at 6 GHz; 0 fresh .*strongest - dBm')" yes
	doha_expect check_scan_empty_notice "$(has 'nothing scanned to look for')" yes
	# FAIL: the framework never reaches "enabled"
	fresh; echo disabled > "$s/wstate"; touch "$s/stuck"; run wifi-check.sh 1
	doha_expect check_stuck_reported "$(has 'set-wifi-enabled enabled: NOT reached after 60 s \(state: disabled\)')" yes
	# FAIL: a neighbour's SSID in logcat is counted by the privacy check
	fresh; cp "$FX/logcat-leak.txt" "$s/logcat"; run wifi-check.sh 1
	doha_expect check_leak_counted "$(has 'logcat 1, dmesg 0, this report 0')" yes
	doha_expect check_leak_tag "$(has 'WifiService')" yes
	# FAIL: wiphy MAC differs from the bootloader's, and Android randomized wlan0's
	fresh; echo 00:00:5e:00:53:99 > "$W/sys/phy/macaddress"; echo 02:00:5e:00:53:10 > "$W/sys/address"; echo 1 > "$W/sys/addr_assign_type"
	run wifi-check.sh 1
	doha_expect check_mac_mismatch "$(has "== bootloader's wifimacaddr: no")" yes
	doha_expect check_mac_random "$(has "wlan0's current MAC == wiphy MAC: no .*locally administered: yes")" yes
	# crash evidence in dmesg
	fresh; echo "[ 90.1] ath10k_snoc c800000.wifi: firmware crashed!" >> "$s/dmesg_after"; run wifi-check.sh 1
	doha_expect check_fw_crash "$(has 'WLAN firmware or modem crashes in the kernel log: 1')" yes
	# the same line from before this run (older boot history) is not counted (marker baseline)
	fresh; echo "[ 90.1] ath10k_snoc c800000.wifi: firmware crashed!" >> "$s/dmesg"; run wifi-check.sh 1
	doha_expect check_fw_crash_stale "$(has 'WLAN firmware or modem crashes in the kernel log: 0')" yes
	doha_expect check_marker_written "$(grep -c '^doha186 run ' "$W/kmsg")" 1
	doha_expect check_stale_rc "$(has 'rc=0')" yes

	# ---- wifi-connect-check.sh ----
	fresh; touch "$s/conn" "$s/autojoin"; run wifi-connect-check.sh
	doha_expect connect_pass_own "$(has '== own network after boot')" yes
	doha_expect connect_pass_connected "$(cnt '^connected after')" 6
	doha_expect connect_pass_link "$(has 'freq: 2437.0')" yes
	doha_expect connect_pass_ping "$(has '3 packets transmitted, 3 received, 0% packet loss')" yes
	doha_expect connect_pass_validated "$(has '^VALIDATED')" yes
	doha_expect connect_pass_softap "$(has '^1$')" yes
	doha_expect connect_pass_no_timeout "$(has 'not connected after 120 s')" no
	doha_expect connect_pass_forgot "$(has 'forget' )" no
	# the line comes from the real-format fixture: ni{WIFI ...}, not the old "type: WIFI"
	doha_expect connect_fixture_real_format "$(grep -c 'type: WIFI' "$FXC")$(grep -c 'ni{WIFI CONNECTED' "$FXC")" 01
	# FAIL: Wi-Fi connected but the network is not VALIDATED: must say so
	fresh; touch "$s/conn" "$s/autojoin" "$s/novalid"; run wifi-connect-check.sh
	doha_expect connect_unvalidated_says "$(has '^NOT VALIDATED')" yes
	doha_expect connect_unvalidated_no_pass "$(has '^VALIDATED')" no
	# FAIL: only the MOBILE line (Wi-Fi never up): no Wi-Fi network named
	fresh; touch "$s/mobile" "$s/noassoc"; run wifi-connect-check.sh
	doha_expect connect_mobile_only_says "$(has '^NO Wi-Fi network in dumpsys connectivity')" yes
	doha_expect connect_mobile_only_no_pass "$(has '^VALIDATED')" no
	# FAIL: the own network never comes back after Wi-Fi off/on (no auto-join)
	fresh; touch "$s/conn"; run wifi-connect-check.sh
	doha_expect connect_nojoin_reported "$(has 'not connected after 120 s')" yes
	# FAIL: association fails for everything: connect-network to the test AP leaves no IP
	fresh; touch "$s/noassoc"; run wifi-connect-check.sh
	doha_expect connect_noassoc_reported "$(has 'not connected after 120 s')" yes
	doha_expect connect_noassoc_no_ping_ok "$(has '3 packets transmitted, 3 received')" no
	doha_expect connect_noassoc_no_link "$(has 'freq:')" no

	# ---- wifi-key-check.sh ----
	# 32-bit sh (#256): a cycle count over 999, 0 or with a leading zero is refused before any Wi-Fi toggle
	for cyc in 3000000000 1234 0 007 abc; do
		fresh; run wifi-key-check.sh $cyc
		doha_expect "key_cycles_${cyc}_refused" "$(has 'cycles must be')$(has 'rc=2')" yesyes
		doha_expect "key_cycles_${cyc}_no_wifi_touch" "$(cat "$W/log" 2>/dev/null | grep -c set-wifi-enabled)" 0
	done
	fresh; touch "$s/autojoin"; run wifi-key-check.sh 2
	doha_expect key_pass_cycles "$(cnt '^== cycle ')" 2
	doha_expect key_pass_link_gone "$(cnt '^link gone after [0-9]+ ms, wlan0 down after [0-9]+ ms')" 2
	doha_expect key_pass_rejoin "$(cnt '^connected [0-9]+ ms after enable')" 2
	doha_expect key_pass_no_manual "$(has 'no auto-join')" no
	doha_expect key_pass_ping "$(cnt '3 packets transmitted, 3 received')" 3
	doha_expect key_pass_no_key_timeouts "$(has '== key timeouts in dmesg: 0')" yes
	doha_expect key_pass_no_remove_fail "$(has '== failed to remove key: 0')" yes
	doha_expect key_pass_kmsg_mark "$(tail -1 "$W/kmsg")" "doha206 cycle 2 on"
	# no auto-join: falls back to connect-network
	fresh; run wifi-key-check.sh 1
	doha_expect key_nojoin_fallback "$(has 'no auto-join in 20 s, connect-network')" yes
	doha_expect key_nojoin_connected "$(has '^connected [0-9]+ ms after enable')" yes
	# rerun: network already saved, framework doesn't rejoin: forgotten, then connected fresh
	fresh; touch "$s/saved"; run wifi-key-check.sh 1
	doha_expect key_saved_forget_reconnect "$(has 'saved network not rejoined in 20 s, forget')" yes
	doha_expect key_saved_connected "$(has '^connected [0-9]+ ms after enable')" yes
	# rerun with the saved network rejoining by itself: left alone
	fresh; touch "$s/saved" "$s/autojoin" "$s/conn"; run wifi-key-check.sh 1
	doha_expect key_saved_autojoin_untouched "$(has 'saved network not rejoined')" no
	# FAIL: reports key install timeouts
	fresh; touch "$s/autojoin"; cp "$FX/dmesg-key-timeout.txt" "$s/dmesg_after"; run wifi-key-check.sh 1
	doha_expect key_mismatch_counted "$(has '== key timeouts in dmesg: 4')" yes
	doha_expect key_mismatch_rc "$(has 'rc=1')" yes
	# the same lines from before this run (older boot history) are not counted
	fresh; touch "$s/autojoin"; cp "$FX/dmesg-key-timeout.txt" "$s/dmesg"; run wifi-key-check.sh 1
	doha_expect key_stale_not_counted "$(has '== key timeouts in dmesg: 0')" yes
	# FAIL: association fails (wrong passphrase): never connects, no ping
	fresh; touch "$s/noassoc"; run wifi-key-check.sh 1
	doha_expect key_noassoc_reported "$(has 'not connected after 120 s')" yes
	doha_expect key_noassoc_no_ping "$(has 'received, 0% packet loss')" no
	doha_expect key_noassoc_no_rejoin_line "$(has '^connected [0-9]+ ms after enable')" no
	# ---- review 809a: traps, TCP refusal, loop bounds, waitconn, dmesg ----
	logc() { [ -f "$W/log" ] && { grep -c -- "$1" "$W/log" || true; } || echo 0; }
	wst() { cat "$s/wstate"; }
	nowifioff() { grep -c 'set-wifi-enabled disabled' "$W/log"; }
	for sc in wifi-check.sh wifi-connect-check.sh wifi-key-check.sh; do
		t=${sc%%-check.sh}; t=${t#wifi-}; [ "$t" = wifi ] && t=check
		# adb over TCP (property): refused before any Wi-Fi-off step
		fresh; touch "$s/conn" "$s/autojoin"; echo 5555 > "$s/tcpport"; run $sc
		doha_expect "tcp_prop_refused_$t" "$(has 'REFUSED: adb runs over TCP')" yes
		doha_expect "tcp_prop_rc_$t" "$(has 'rc=3')" yes
		doha_expect "tcp_prop_wifi_untouched_$t" "$(logc 'set-wifi-enabled')" 0
		# adb serial is host:port
		fresh; touch "$s/conn" "$s/autojoin"; DOHA_ADB_SERIAL=192.0.2.7:5555 run $sc
		doha_expect "tcp_serial_refused_$t" "$(has 'REFUSED: the adb serial is a TCP address')" yes
		doha_expect "tcp_serial_wifi_untouched_$t" "$(logc 'set-wifi-enabled')" 0
		# unreadable Wi-Fi state: nothing to restore to, not started
		fresh; rm -f "$W/bin/dumpsys"; : > "$W/bin/dumpsys"; chmod +x "$W/bin/dumpsys"; run $sc
		doha_expect "nostate_inconclusive_$t" "$(has 'INCONCLUSIVE: Wi-Fi state unreadable')" yes
		doha_expect "nostate_untouched_$t" "$(logc 'set-wifi-enabled')" 0
		# the guard library missing: not started
		fresh; rm -f "$W/wifi-guard.sh"; out=$(env PATH="$W/bin:$PATH" bash -c "cp \"$HERE/$sc\" $W/solo.sh; bash $W/solo.sh" 2>&1; echo "rc=$?")
		doha_expect "noguard_inconclusive_$t" "$(has 'INCONCLUSIVE: wifi-guard.sh not found')" yes
		# the phone's shell is sh (mksh); dash ends the shell on a failing `.` before any `||`: same message and rc 3
		if command -v dash > /dev/null; then
			fresh; rm -f "$W/wifi-guard.sh"; out=$(env PATH="$W/bin:$PATH" bash -c "cp \"$HERE/$sc\" $W/solo.sh; dash $W/solo.sh" 2>&1; echo "rc=$?")
			doha_expect "noguard_dash_$t" "$(has 'INCONCLUSIVE: wifi-guard.sh not found')$(has 'rc=3')" yesyes
		fi
	done
	# SIGTERM / SIGINT / SIGHUP mid-run: Wi-Fi back as it was (enabled), rc 128+n, state restored
	fresh; echo wifi-off-test > /dev/null; echo disabled > "$s/wstate"; echo set-wifi-enabled > "$s/termwhen"
	run wifi-check.sh 1
	doha_expect trap_check_term_rc "$(has 'rc=143')" yes
	doha_expect trap_check_term_state "$(wst)" disabled
	doha_expect trap_check_term_tmp_gone "$([ -e "$W/tmp" ] && echo left || echo gone)" gone
	fresh; echo set-wifi-enabled > "$s/termwhen"; echo HUP > "$s/termsig"; run wifi-check.sh 1
	doha_expect trap_check_hup "$(has 'rc=129')$(wst)" yesenabled
	fresh; touch "$s/conn" "$s/autojoin"; echo connect-network > "$s/termwhen"; run wifi-connect-check.sh
	doha_expect trap_connect_rc "$(has 'rc=143')" yes
	doha_expect trap_connect_forgot_test_net "$([ -e "$s/saved" ] && echo saved || echo gone)" gone
	doha_expect trap_connect_wifi_back "$(wst)" enabled
	doha_expect trap_connect_stayon_reset "$(logc 'svc power stayon false')" 1
	fresh; touch "$s/conn" "$s/autojoin"; echo start-softap > "$s/termwhen"; echo INT > "$s/termsig"; run wifi-connect-check.sh
	doha_expect trap_connect_softap_int "$(has 'rc=130')$([ -e "$s/softap" ] && echo up || echo down)$(wst)" yesdownenabled
	fresh; touch "$s/conn" "$s/autojoin"; echo set-wifi-enabled > "$s/termwhen"; run wifi-key-check.sh 2
	doha_expect trap_key_rc "$(has 'rc=143')" yes
	doha_expect trap_key_wifi_back "$(wst)" enabled
	doha_expect trap_key_forgot "$([ -e "$s/saved" ] && echo saved || echo gone)" gone
	doha_expect trap_key_stayon "$(logc 'svc power stayon false')" 1
	doha_expect trap_key_tmp_gone "$([ -e "$W/tmp" ] && echo left || echo gone)" gone
	# the network saved before the run stays saved afterwards; stay-on 3 is put back
	fresh; touch "$s/conn" "$s/autojoin" "$s/saved"; echo 3 > "$s/stay"; echo set-wifi-enabled > "$s/termwhen"; run wifi-key-check.sh 1
	doha_expect trap_key_presaved_kept "$([ -e "$s/saved" ] && echo saved || echo gone)" saved
	doha_expect trap_key_stay_restored "$(logc 'settings put global stay_on_while_plugged_in 3')" 1
	# a normal run ends with the networks and stay-on as at the start too
	fresh; touch "$s/conn" "$s/autojoin"; run wifi-key-check.sh 1
	doha_expect key_normal_forgets_net "$([ -e "$s/saved" ] && echo saved || echo gone)" gone
	doha_expect key_normal_rc "$(has 'rc=0')" yes
	# a second signal during the restore doesn't interrupt it (INT arrives at the first forget-network of the restore)
	fresh; touch "$s/conn" "$s/autojoin"; echo connect-network > "$s/termwhen"; touch "$s/termwhen2"; run wifi-connect-check.sh
	doha_expect trap_second_signal_rc "$(has 'rc=143')" yes
	doha_expect trap_second_signal_restore_done "$(logc 'svc power stayon false')$(wst)" 1enabled
	# a signal that nohup/& left ignored (INT, HUP) still reaches the trap (doha_int_default)
	fresh; touch "$s/conn" "$s/autojoin"; echo set-wifi-enabled > "$s/termwhen"; echo INT > "$s/termsig"
	out=$(env DOHA_FK=$W PATH="$W/bin:$PATH" DOHA_WIFI_T=$W/tmp DOHA_KMSG=$W/kmsg DOHA_AP_CONF=$W/data/local/tmp/ap/wpa2.conf bash -c 'trap "" INT HUP; exec timeout 60 bash "'$HERE'/wifi-key-check.sh" 1' 2>&1; echo "rc=$?")
	doha_expect int_ignored_still_trapped "$(has 'rc=130')$(wst)" yesenabled
	# ---- loop bounds: a Wi-Fi that never changes state ends, it doesn't spin ----
	fresh; touch "$s/conn" "$s/autojoin" "$s/stuck"; run wifi-key-check.sh 1
	doha_expect loop_link_bounded "$(has 'FAIL cycle 1: link still up 10 s after Wi-Fi off')" yes
	doha_expect loop_not_timeout "$(has 'rc=124')" no
	fresh; echo disabled > "$s/wstate"; touch "$s/stuck"; run wifi-key-check.sh 1
	doha_expect loop_enable_bounded "$(has 'INCONCLUSIVE: Wi-Fi not enabled after 60 s')" yes
	doha_expect loop_enable_rc "$(has 'rc=3')" yes
	# ---- waitconn failure: a verdict, no timing claim after it ----
	fresh; touch "$s/noassoc"; run wifi-key-check.sh 2
	doha_expect waitconn_key_inconclusive "$(has 'INCONCLUSIVE: not connected to the test AP')" yes
	doha_expect waitconn_key_no_timing "$(has 'link gone after')" no
	doha_expect waitconn_key_rc "$(has 'rc=3')" yes
	fresh; touch "$s/conn" "$s/autojoin"; touch "$s/noassoc"; rm -f "$s/autojoin"; run wifi-connect-check.sh
	doha_expect waitconn_connect_fail "$(has 'FAIL: cycle 1: no connection')" yes
	doha_expect waitconn_connect_rc "$(has 'rc=1')" yes
	fresh; touch "$s/noassoc"; run wifi-connect-check.sh
	doha_expect waitconn_connect_softap_skipped "$(has 'INCONCLUSIVE: softAP part skipped')" yes
	doha_expect waitconn_connect_no_softap_started "$([ -e "$s/softap_args" ] && echo started || echo none)" none
	# ---- dmesg: unreadable is INCONCLUSIVE, never a 0 that looks like a pass ----
	fresh; touch "$s/autojoin" "$s/nodmesg"; run wifi-key-check.sh 1
	doha_expect dmesg_key_inconclusive "$(has 'INCONCLUSIVE: dmesg unreadable')" yes
	doha_expect dmesg_key_no_zero "$(has 'key timeouts in dmesg: 0')" no
	doha_expect dmesg_key_rc "$(has 'rc=3')" yes
	fresh; touch "$s/conn" "$s/autojoin" "$s/nodmesg"; run wifi-connect-check.sh
	doha_expect dmesg_connect_inconclusive "$(has 'INCONCLUSIVE: dmesg unreadable')" yes
	fresh; touch "$s/nodmesg"; run wifi-check.sh 1
	doha_expect dmesg_check_inconclusive "$(has 'INCONCLUSIVE: dmesg unreadable or empty')" yes
	doha_expect dmesg_check_rc "$(has 'rc=3')" yes
	# connect-check counts WARNING lines after its own marker only
	fresh; touch "$s/conn" "$s/autojoin"; echo "WARNING: CPU: 0 old" > "$s/dmesg"; run wifi-connect-check.sh
	doha_expect dmesg_connect_stale_warning "$(has '^WARNING: lines: 0')" yes
	# the passphrase and SSID come from the config file and are never printed
	fresh; touch "$s/autojoin"; run wifi-key-check.sh 1
	doha_expect psk_not_in_output "$(echo "$out" | grep -c 'SELFTEST-DUMMY-PASS-0000')" 0
	doha_expect psk_used_from_conf "$(logc 'connect-network doha206test wpa2 SELFTEST-DUMMY-PASS-0000')" 1
	doha_expect psk_not_hardcoded "$(grep -c 'doha206testpass' "$HERE/wifi-key-check.sh")" 0
	fresh; touch "$s/autojoin"; run wifi-key-check.sh 1
	doha_expect conf_removed_after_run "$([ -e "$W/data/local/tmp/ap/wpa2.conf" ] && echo left || echo gone)" gone
	fresh; touch "$s/autojoin" "$s/conn"; echo set-wifi-enabled > "$s/termwhen"; run wifi-key-check.sh 1
	doha_expect conf_removed_after_term "$([ -e "$W/data/local/tmp/ap/wpa2.conf" ] && echo left || echo gone)" gone
	fresh; echo 5555 > "$s/tcpport"; run wifi-key-check.sh 1
	doha_expect conf_removed_after_refuse "$([ -e "$W/data/local/tmp/ap/wpa2.conf" ] && echo left || echo gone)" gone
	fresh; touch "$s/autojoin"; DOHA_AP_CONF_KEEP=1 run wifi-key-check.sh 1
	doha_expect conf_kept_on_request "$([ -e "$W/data/local/tmp/ap/wpa2.conf" ] && echo left || echo gone)" left
	# DOHA_AP_CONF is deleted at exit: anything but the default path or /data/local/tmp/[<dir>/]wpa2.conf
	# is refused at the start (rc 2) and never removed
	mkdir -p "$W/data/local/tmp/ap"; bad_conf() { # name value
		fresh; mkdir -p "$W/data/local/tmp/ap" "$W/victim dir"; echo keep > "$W/victim.txt"; echo keep > "$W/victim dir/wpa2.conf"; cp "$W/data/local/tmp/ap/wpa2.conf" "$W/data/local/tmp/wpa2.conf"
		out=$(env DOHA_FK=$W PATH="$W/bin:$PATH" DOHA_WIFI_T=$W/tmp DOHA_KMSG=$W/kmsg DOHA_AP_CONF="$2" timeout 60 bash "$HERE/wifi-key-check.sh" 1 2>&1; echo "rc=$?")
		doha_expect "conf_refused_$1" "$(has 'REFUSED: DOHA_AP_CONF')$(has 'rc=2')$(cat "$W/victim.txt")$(cat "$W/victim dir/wpa2.conf")$([ -e "$W/data/local/tmp/wpa2.conf" ] && echo kept)" yesyeskeepkeepkept; }
	fresh; bad_conf outside "$W/victim.txt"
	bad_conf dotdot "$W/data/local/tmp/ap/../../../victim.txt"
	bad_conf dotdot_end "$W/data/local/tmp/ap/.."
	bad_conf space "$W/victim dir/wpa2.conf"
	bad_conf space_in_tmp "$W/data/local/tmp/victim dir/wpa2.conf"
	bad_conf wrongname "$W/data/local/tmp/ap/victim.txt"
	bad_conf rel "victim.txt"
	bad_conf root "/etc/passwd"
	bad_conf empty_dir_name "/data/local/tmp//../../etc/wpa2.conf"
	fresh; rm -f "$W/data/local/tmp/ap/wpa2.conf"; run wifi-key-check.sh 1
	doha_expect conf_missing_inconclusive "$(has 'INCONCLUSIVE: test-AP config .* not readable')" yes
	doha_expect conf_missing_untouched "$(logc 'set-wifi-enabled')" 0
	# ---- softap-check.sh (#255): host script, fake adb runs the fake phone commands ----
	spfake() { # fake adb: devices/get-state/root answer, shell runs the fake phone commands in $W/bin
		cat > "$W/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/adblog"; [ "$1" = -s ] && shift 2
case $1 in
devices) printf 'List of devices attached\r\nTESTUNIT01\tdevice\r\n\r\n' ;;
get-state) echo device ;;
shell) shift; exec bash -c "$*" ;;
esac
exit 0
FAKE
		chmod +x "$W/bin/adb"; }
	sp() { # name: runs softap-check.sh run <name> with the fake adb; output in $out, args the fake saw in $W/st/softap_args
		spfake; out=$(env DOHA_FK=$W PATH="$W/bin:$PATH" DOHA_LOGS=$W/logs DOHA_ROOT_SLEEP=0 SOFTAP_WAIT=2 DOHA_POLL=0 timeout 60 bash "$HERE/softap-check.sh" run "$1" 2>&1; echo "rc=$?"); }
	fresh; touch "$s/conn"; sp good
	doha_expect softap_pass_rc "$(has 'rc=0')" yes
	doha_expect softap_pass_both_bands "$(grep -c -- '-b [25]$' "$s/softap_args")" 2
	doha_expect softap_pass_wpa2 "$(grep -c -- ' wpa2 [A-Za-z0-9]\{20\} -b' "$s/softap_args")" 2
	doha_expect softap_pass_ap_lines "$(cnt '^PASS [25.4]*GHz: iw dev shows wlan1 as type AP')" 2
	doha_expect softap_pass_addr "$(cnt '^PASS .*GHz: wlan1 has the tethering address 192.168.43.1/24')" 2
	doha_expect softap_pass_state "$(cnt '^PASS .*GHz: dumpsys wifi softap state ENABLED')" 2
	doha_expect softap_pass_wifi_back "$(cnt '^PASS .*GHz: after stop-softap Wi-Fi is back as at the start \(conn\)')" 2
	doha_expect softap_pass_sae_info "$(has 'INFO wpa3-sae: reported')" yes
	doha_expect softap_pass_summary "$(has 'softap-check: 10 passed, 0 failed, 0 skipped')" yes
	pw=$(awk 'NR == 1 { print $3 }' "$s/softap_args"); ss=$(awk 'NR == 1 { print $1 }' "$s/softap_args")
	doha_expect softap_pass_ssid_masked "$(echo "$out" | grep -c "$ss\|$pw")$(cat "$W"/logs/good/softap.txt | grep -c "$ss\|$pw")" 00
	doha_expect softap_pass_pass_random "$([ ${#pw} = 20 ] && echo y)" y
	doha_expect softap_pass_trap_stops "$(tail -1 "$s/softap_args")" stop
	doha_expect softap_pass_no_data_cmds "$(grep -c 'svc data' "$W/log")" 0
	doha_expect softap_pass_restore_data "$(cnt '^PASS (SoftAP stopped and Wi-Fi as at the start|no mobile data after the run)')" 2
	# Wi-Fi was off at the start: it must be off again at the end (and the check no longer wants "enabled")
	fresh; echo disabled > "$s/wstate"; sp wasoff
	doha_expect softap_wasoff_rc "$(has 'rc=0')" yes
	doha_expect softap_wasoff_end "$(cat "$s/wstate")" disabled
	doha_expect softap_wasoff_msg "$(has 'Wi-Fi is back as at the start \(disabled\)')" yes
	# Wi-Fi enabled but not connected at the start: restore wants enabled only
	fresh; sp notconn
	doha_expect softap_notconn "$(has 'rc=0')$(has '\(enabled\)')" yesyes
	# Wi-Fi state unreadable: INCONCLUSIVE rc 3, nothing started
	fresh; touch "$s/conn" "$s/nostatus"; sp nostatus
	doha_expect softap_nostatus "$(has 'INCONCLUSIVE: Wi-Fi state unreadable')$(has 'rc=3')" yesyes
	doha_expect softap_nostatus_nothing "$([ -e "$s/softap_args" ] && echo started || echo none)" none
	# feature list unreadable: INCONCLUSIVE rc 3, no AP started
	fresh; touch "$s/conn" "$s/nofeat"; sp nofeat
	doha_expect softap_nofeat "$(has 'INCONCLUSIVE: cmd wifi get-softap-supported-features')$(has 'rc=3')" yesyes
	doha_expect softap_nofeat_nothing "$([ -e "$s/softap_args" ] && echo started || echo none)" none
	# a failed stop-softap is a FAIL and "NOT restored" is said
	fresh; touch "$s/conn" "$s/stopfail"; sp stopfail
	doha_expect softap_stopfail "$(has "FAIL 2.4GHz: stop-softap did not report 'stopped successfully'")$(has 'NOT restored: stop-softap')$(has 'rc=1')" yesyesyes
	# mobile data up after the run counts as a FAIL
	fresh; touch "$s/conn" "$s/datalate"; sp datalate
	doha_expect softap_datalate "$(has 'FAIL mobile data is up or unknown after the run')$(has 'rc=1')" yesyes
	# SOFTAP_WAIT / DOHA_POLL validated
	fresh; touch "$s/conn"; spfake
	out=$(env DOHA_FK=$W PATH="$W/bin:$PATH" DOHA_LOGS=$W/logs SOFTAP_WAIT=abc timeout 60 bash "$HERE/softap-check.sh" run badwait 2>&1; echo "rc=$?")
	doha_expect softap_badwait "$(has 'SOFTAP_WAIT must be')$(has 'rc=2')" yesyes
	out=$(env DOHA_FK=$W PATH="$W/bin:$PATH" DOHA_LOGS=$W/logs DOHA_POLL=1.5 timeout 60 bash "$HERE/softap-check.sh" run badpoll 2>&1; echo "rc=$?")
	doha_expect softap_badpoll "$(has 'DOHA_POLL must be')$(has 'rc=2')" yesyes
	doha_expect softap_bad_env_nothing_started "$([ -e "$s/softap_args" ] && echo started || echo none)" none
	# a TCP serial is refused with a message
	fresh; touch "$s/conn"; spfake; sed -i 's/TESTUNIT01\tdevice/192.0.2.7:5555\tdevice/' "$W/bin/adb"
	out=$(env DOHA_FK=$W PATH="$W/bin:$PATH" DOHA_LOGS=$W/logs SOFTAP_WAIT=2 DOHA_POLL=0 DOHA_SERIAL=192.0.2.7:5555 timeout 60 bash "$HERE/softap-check.sh" run tcp 2>&1; echo "rc=$?")
	doha_expect softap_tcp_nothing "$([ -e "$s/softap_args" ] && echo started || echo none)" none
	# SKIP: firmware reports no 5 GHz AP: the 5 GHz band is not started
	fresh; touch "$s/conn" "$s/no5g"; sp no5g
	doha_expect softap_no5g_skip "$(has '^SKIP 5GHz')" yes
	doha_expect softap_no5g_not_started "$(grep -c -- '-b 5' "$s/softap_args")" 0
	doha_expect softap_no5g_rc "$(has 'rc=0')" yes
	# REFUSED: mobile data is up: exit 3, no AP started, no stop either
	fresh; touch "$s/conn" "$s/mobile"; sp data
	doha_expect softap_data_refused "$(has 'REFUSED: mobile data is up')" yes
	doha_expect softap_data_rc "$(has 'rc=3')" yes
	doha_expect softap_data_nothing_started "$([ -e "$s/softap_args" ] && echo started || echo none)" none
	# FAIL: the AP does not start
	fresh; touch "$s/conn" "$s/apfail"; sp apfail
	doha_expect softap_apfail_reported "$(cnt '^FAIL .*GHz: start-softap did not report')" 2
	doha_expect softap_apfail_rc "$(has 'rc=1')" yes
	# FAIL: softap state not ENABLED
	fresh; touch "$s/conn" "$s/apdisabled"; sp apdis
	doha_expect softap_state_fail "$(has "FAIL 2.4GHz: dumpsys wifi softap state 'DISABLED'")" yes
	# FAIL: Wi-Fi does not come back after stop-softap
	fresh; touch "$s/conn" "$s/stopkills"; sp nowifi
	doha_expect softap_wifi_gone "$(has 'FAIL 2.4GHz: Wi-Fi not back')" yes
	# TERM in the middle of a run: the trap still stops the AP
	fresh; touch "$s/conn" "$s/termme"; sp termrun
	doha_expect softap_term_rc "$(has 'rc=143')" yes
	doha_expect softap_term_stopped "$(tail -1 "$s/softap_args")" stop
	doha_expect softap_term_ap_down "$([ -e "$s/softap" ] && echo up || echo down)" down
	# TERM during the final restore (3rd stop-softap, and the stop turns Wi-Fi off): the trap still
	# finishes the restore, so Wi-Fi is on again and the AP down
	fresh; touch "$s/conn" "$s/stopkills"; echo 3 > "$s/termstop"; sp termfinal
	doha_expect softap_term_final_rc "$(has 'rc=143')" yes
	doha_expect softap_term_final_restored "$(cat "$s/wstate")$([ -e "$s/softap" ] && echo up || echo down)" enableddown
	doha_expect softap_term_final_restop "$([ "$(grep -c '^stop$' "$s/softap_args")" -ge 4 ] && echo yes)" yes
	# usage
	out=$(bash "$HERE/softap-check.sh" 2>&1; echo "rc=$?"); doha_expect softap_usage "$(has 'rc=2')" yes
	# ---- wifi-ap/run-ap.sh (#255): host script; fake docker and ip, no container, no card ----
	apfake() { # $W/bin: docker + ip fakes, $W/sysnet: wlan9 (spare card), wlan0 (uplink), eth0 (wired)
		rm -f "$W/bin/id"; mkdir -p "$W/bin" "$W/sysnet/wlan9/wireless" "$W/sysnet/wlan0/wireless" "$W/sysnet/eth0" "$W/apt"
		cat > "$W/bin/docker" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/dockerlog"
case $1 in
image) [ -e "$d/noimg" ] && exit 1 ;;
run) [ -e "$d/runfail" ] && [ "$2" = --rm ] && exit 1 ;;
logs) [ -e "$d/apsig" ] && { rm -f "$d/apsig"; for p in $(pgrep -f 'bash .*run-ap.sh start'); do tr '\0' '\n' < /proc/$p/environ 2>/dev/null | grep -qx "DOHA_FK=$d" && kill -TERM $p; done; sleep 2; }
	[ -e "$d/noap" ] || echo "wlan9: AP-ENABLED" ;;
build|pull) : ;;
esac
exit 0
FAKE
		cat > "$W/bin/ip" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); dev=${@: -1}
case "$*" in "-4 route show default dev "*) cat "$d/route4.$dev" 2>/dev/null ;; "-6 route show default dev "*) cat "$d/route6.$dev" 2>/dev/null ;; "-4 route show dev "*) cat "$d/route4l.$dev" 2>/dev/null ;; "-6 route show dev "*) cat "$d/route6l.$dev" 2>/dev/null ;; esac
[ -e "$d/iperr" ] && exit 1
exit 0
FAKE
		chmod +x "$W/bin/docker" "$W/bin/ip"; }
	ap() { # args: run-ap.sh args; env IFACE etc. from the caller; output in $out
		out=$(env DOHA_FK=$W PATH="$W/bin:$PATH" TMPDIR=$W/apt DOHA_SYS_NET=$W/sysnet DOHA_AP_WAIT=2 timeout 60 bash "$HERE/wifi-ap/run-ap.sh" "$@" 2>&1; echo "rc=$?"); }
	nodocker() { [ -e "$W/dockerlog" ] && echo ran || echo none; }
	fresh; apfake; IFACE=wlan9 ap start wpa2.conf
	doha_expect runap_ok "$(has 'AP up on wlan9 \(wpa2.conf\)')$(has 'rc=0')" yesyes
	doha_expect runap_ok_cfg_kept "$(ls "$W/apt"/doha-ap-*/ | tr '\n' ' ')" "start.sh wpa2.conf "
	doha_expect runap_ok_cfg_perm "$(stat -c %a "$W/apt"/doha-ap-*)" 700
	doha_expect runap_ok_container_kept "$(grep -c '^rm -f doha-ap' "$W/dockerlog")" 1
	IFACE=wlan9 ap stop
	doha_expect runap_stop_cleans "$(has 'wlan9 back to managed')$(ls "$W/apt" | wc -l)" yes0
	doha_expect runap_pass_quiet "$(grep -c 'wpa_passphrase\|SELFTEST-DUMMY' <<< "$out")" 0
	# refused: the host's uplink (IPv4 or IPv6 default route), not wireless, bad names, bad config
	fresh; apfake; echo "default via 192.0.2.1 dev wlan0 proto dhcp" > "$W/route4.wlan0"; IFACE=wlan0 ap start
	doha_expect runap_refuse_v4 "$(has 'REFUSED: IFACE wlan0 carries the host.s default route')$(has 'rc=1')$(nodocker)" yesyesnone
	fresh; apfake; echo "default via fe80::1 dev wlan0 metric 600" > "$W/route6.wlan0"; IFACE=wlan0 ap start
	doha_expect runap_refuse_v6 "$(has 'carries the host.s default route')$(nodocker)" yesnone
	fresh; apfake; echo "default via fe80::1 dev wlan0" > "$W/route6.wlan0"; IFACE=wlan0 ap stop
	doha_expect runap_refuse_stop "$(has 'carries the host.s default route')$(nodocker)" yesnone
	# a LAN route via the card (not default) is refused too; link-local and our own subnet are fine
	fresh; apfake; echo "192.168.77.0/24 proto kernel scope link src 192.168.77.5" > "$W/route4l.wlan9"; IFACE=wlan9 ap start
	doha_expect runap_refuse_lan4 "$(has 'carries a LAN route')$(has 'rc=1')$(nodocker)" yesyesnone
	fresh; apfake; echo "2001:db8::/64 proto ra metric 600" > "$W/route6l.wlan9"; IFACE=wlan9 ap stop
	doha_expect runap_refuse_lan6 "$(has 'carries a LAN route')$(nodocker)" yesnone
	fresh; apfake; printf '169.254.0.0/16 scope link\n192.168.190.0/24 proto kernel scope link src 192.168.190.1\n' > "$W/route4l.wlan9"; printf 'fe80::/64 proto kernel\n' > "$W/route6l.wlan9"; IFACE=wlan9 ap stop
	doha_expect runap_leftover_ok "$(has 'wlan9 back to managed')$(has 'rc=0')" yesyes
	# stop: a failed restore keeps the state dir and says so (rc 1); a good one removes it
	fresh; apfake; IFACE=wlan9 ap start wpa2.conf
	touch "$W/runfail"; IFACE=wlan9 ap stop
	doha_expect runap_stop_failed_keeps_state "$(has 'NOT restored')$(has 'rc=1')$(ls "$W/apt" | wc -l)" yesyes1
	rm -f "$W/runfail"; IFACE=wlan9 ap stop
	doha_expect runap_stop_retry_cleans "$(has 'wlan9 back to managed')$(ls "$W/apt" | wc -l)" yes0
	fresh; apfake; IFACE=eth0 ap start
	doha_expect runap_refuse_wired "$(has 'is not a wireless interface')$(nodocker)" yesnone
	fresh; apfake; IFACE=nosuch ap start
	doha_expect runap_refuse_missing "$(has 'does not exist')$(nodocker)" yesnone
	fresh; apfake; IFACE='wl&an9' ap start
	doha_expect runap_refuse_name "$(has 'not a plain interface name')$(nodocker)" yesnone
	fresh; apfake; touch "$W/iperr"; IFACE=wlan9 ap start
	doha_expect runap_refuse_ip_error "$(has 'cannot read the IPv4 routes')$(nodocker)" yesnone
	fresh; apfake; IFACE=wlan9 ap start ../ht20.conf
	doha_expect runap_refuse_cfg_path "$(has "must be a file name")$(nodocker)" yesnone
	fresh; apfake; IFACE=wlan9 ap start nosuch.conf
	doha_expect runap_refuse_cfg_missing "$(has 'not found')$(nodocker)" yesnone
	# AP does not come up: container removed, card restored, temp dir deleted, rc 1
	fresh; apfake; touch "$W/noap"; IFACE=wlan9 ap start
	doha_expect runap_noap "$(has 'did not come up')$(has 'rc=1')$(has 'wlan9 back to managed')$(ls "$W/apt" | wc -l)" yesyesyes0
	doha_expect runap_noap_container_removed "$(grep -c '^rm -f doha-ap' "$W/dockerlog")" 2
	# TERM during the wait: the same cleanup, rc 143
	fresh; apfake; touch "$W/apsig" "$W/noap"; IFACE=wlan9 ap start
	doha_expect runap_term "$(has 'rc=143')$(has 'aborted: removing the container')$(has 'wlan9 back to managed')$(ls "$W/apt" | wc -l)" yesyesyes0
	# stop without the image: nothing is pulled, built or run
	fresh; apfake; touch "$W/noimg"; IFACE=wlan9 ap stop
	doha_expect runap_stop_noimg "$(has 'rc=0')$(has 'no image doha-wifi-ap:1 here')$(grep -c '^\(pull\|build\|run\)' "$W/dockerlog")" yesyes0
	# ---- review 832 (#255): bounded calls, read-back restore, Wireless debugging, $T, missing cmd ----
	# a hung call is INCONCLUSIVE (rc 3), never a pass, and the script ends in a few seconds (DOHA_WG_TMO=1)
	export DOHA_WG_TMO=1
	fresh; touch "$s/hang.dumpsys"; run wifi-check.sh 1
	doha_expect hang_dumpsys_inconclusive "$(has 'INCONCLUSIVE')$(has 'rc=3')$(has 'rc=0')" yesyesno
	doha_expect hang_dumpsys_no_toggle "$(logc 'set-wifi-enabled')" 0
	doha_expect hang_dumpsys_tmp_gone "$([ -e "$W/tmp" ] && echo left || echo gone)" gone
	fresh; touch "$s/hang.status"; run wifi-check.sh 1
	doha_expect hang_status_inconclusive "$(has 'INCONCLUSIVE: cmd wifi status hung')$(has 'rc=3')" yesyes
	fresh; touch "$s/hang.get-country-code"; run wifi-check.sh 1
	doha_expect hang_country_inconclusive "$(has 'INCONCLUSIVE: cmd wifi get-country-code hung')$(has 'rc=3')$(has 'rc=0')" yesyesno
	fresh; touch "$s/hang.start-scan"; run wifi-check.sh 1
	doha_expect hang_scan_inconclusive "$(has 'INCONCLUSIVE: scan 1: start-scan hung')$(has 'rc=3')" yesyes
	fresh; touch "$s/hang.list-scan-results"; run wifi-check.sh 1
	doha_expect hang_list_inconclusive "$(has 'INCONCLUSIVE: scan 1: list-scan-results hung')$(has 'rc=3')" yesyes
	fresh; echo disabled > "$s/wstate"; touch "$s/hang.set-wifi-enabled"; run wifi-check.sh 1
	doha_expect hang_set_inconclusive "$(has 'INCONCLUSIVE: set-wifi-enabled enabled hung')$(has 'rc=')" yesyes
	doha_expect hang_set_not_pass "$(has 'rc=0')" no
	doha_expect hang_set_rc3 "$(has 'rc=3')" yes
	# a failed restore read back: stuck after the first scan, so the run ends FAIL (1) and the restore can't put Wi-Fi back: rc 4 beats 1
	fresh; echo disabled > "$s/wstate"; touch "$s/stickafterscan"; run wifi-check.sh 0
	doha_expect notrestored_msg "$(has 'set-wifi-enabled disabled: NOT reached')$(has 'NOT RESTORED: Wi-Fi is .enabled., should be disabled')" yesyes
	doha_expect notrestored_rc4 "$(has 'rc=4')" yes
	doha_expect notrestored_tmp_gone "$([ -e "$W/tmp" ] && echo left || echo gone)" gone
	# a good restore says nothing and keeps the old status (not 4)
	fresh; run wifi-check.sh 1
	doha_expect restore_ok_quiet "$(has 'NOT RESTORED')$(has 'rc=0')" noyes
	# the restore forgets saved test networks with bounded calls
	fresh; touch "$s/conn" "$s/autojoin" "$s/hang.list-networks"; run wifi-connect-check.sh
	doha_expect connect_hang_list_inconclusive "$(has 'INCONCLUSIVE: cmd wifi list-networks hung')$(has 'rc=3')" yesyes
	doha_expect connect_hang_tmp_gone "$([ -e "$W/tmp" ] && echo left || echo gone)" gone
	# the connect and key checks' own cmd wifi calls: a hang is INCONCLUSIVE rc 3, never PASS (and no endless wait)
	fresh; touch "$s/conn" "$s/autojoin"; run wifi-connect-check.sh; doha_expect connect_ok_baseline "$(has 'INCONCLUSIVE: cmd wifi')" no
	fresh; touch "$s/conn" "$s/autojoin" "$s/hang.connect-network"; run wifi-connect-check.sh
	doha_expect connect_hang_cmd_inconclusive "$(has 'INCONCLUSIVE: cmd wifi connect-network hung')$(has 'rc=3')$(has 'rc=0')" yesyesno
	fresh; touch "$s/conn" "$s/autojoin" "$s/hang.set-wifi-enabled"; run wifi-connect-check.sh
	doha_expect connect_hang_enable_inconclusive "$(has 'INCONCLUSIVE: cmd wifi set-wifi-enabled hung')$(has 'rc=3')" yesyes
	doha_expect connect_hang_tmp_gone2 "$([ -e "$W/tmp" ] && echo left || echo gone)" gone
	fresh; touch "$s/conn" "$s/autojoin" "$s/hang.start-softap"; run wifi-connect-check.sh
	doha_expect connect_hang_softap_inconclusive "$(has 'INCONCLUSIVE: cmd wifi start-softap hung')$(has 'rc=3')" yesyes
	fresh; touch "$s/hang.status"; run wifi-key-check.sh 1
	doha_expect key_hang_status_not_pass "$(has 'rc=0')" no
	fresh; touch "$s/conn" "$s/autojoin" "$s/hang.connect-network"; run wifi-key-check.sh 1
	doha_expect key_hang_connect_inconclusive "$(has "INCONCLUSIVE: cmd wifi connect-network hung")$(has "rc=3")" yesyes
	doha_expect key_hang_connect_not_pass "$(has 'rc=0')" no
	# a hang never lowers an earlier FAIL (rc 1) to 3: the hang paths go through bad(), no bare RC=3
	doha_expect hang_keeps_fail "$(grep -hv '^ *#' "$HERE/wifi-connect-check.sh" "$HERE/wifi-key-check.sh" | grep -c 'RC=3')" 0
	# missing cmd wifi: INCONCLUSIVE rc 3 up front (dumpsys alone works), no toggling
	for sc in wifi-check.sh wifi-connect-check.sh wifi-key-check.sh; do
		fresh; touch "$s/nocmd"; run $sc 1
		doha_expect "nocmd_inconclusive_${sc%%-check.sh}" "$(has 'INCONCLUSIVE: cmd wifi is not available')$(has 'rc=3')" yesyes
		doha_expect "nocmd_untouched_${sc%%-check.sh}" "$(logc 'set-wifi-enabled')" 0
	done
	# Wireless debugging: TLS port property, adb_wifi_enabled, adbd listening, serial without a colon: all refused, rc 3, Wi-Fi untouched
	for sc in wifi-check.sh wifi-connect-check.sh wifi-key-check.sh; do
		t=${sc%%-check.sh}
		fresh; echo 37123 > "$s/tlsport"; run $sc
		doha_expect "tls_prop_refused_$t" "$(has 'REFUSED: adb runs over TCP \(service.adb.tls.port=37123')$(has 'rc=3')$(logc 'set-wifi-enabled')" yesyes0
		fresh; echo 1 > "$s/adbwifi"; run $sc
		doha_expect "adbwifi_refused_$t" "$(has 'REFUSED: Wireless debugging is on')$(has 'rc=3')$(logc 'set-wifi-enabled')" yesyes0
		fresh; printf '  sl  local_address rem_address   st\n   0: 00000000:15B3 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 1\n' > "$W/net/tcp"; run $sc
		doha_expect "listen5555_refused_$t" "$(has 'REFUSED: adbd listens on 5555')$(has 'rc=3')$(logc 'set-wifi-enabled')" yesyes0
		fresh; printf '  sl  local_address rem_address   st\n   0: 00000000000000000000000000000000:90E3 00000000000000000000000000000000:0000 0A 0\n' > "$W/net/tcp6"; echo 37091 > "$W/st/tlsport.x"
		run $sc; doha_expect "listen_other_port_ok_$t" "$(has 'REFUSED')" no
		fresh; printf '  sl  local_address rem_address   st\n   0: 00000000:90E3 00000000:0000 0A 0\n' > "$W/net/tcp"; echo 37091 > "$s/tlsport"; run $sc
		doha_expect "listen_tls_port_refused_$t" "$(has 'REFUSED')$(has 'rc=3')" yesyes
		fresh; printf '  sl  local_address rem_address   st\n   0: 0100007F:15B3 00000000:0000 0A 0\n' > "$W/net/tcp"; run $sc
		doha_expect "listen_loopback_ok_$t" "$(has 'REFUSED')" no
		fresh; DOHA_ADB_SERIAL=adb-ZY0000-AbCd._adb-tls-connect._tcp run $sc
		doha_expect "tls_serial_refused_$t" "$(has 'REFUSED: the adb serial is a TCP address or a Wireless debugging name')$(has 'rc=3')$(logc 'set-wifi-enabled')" yesyes0
		doha_expect "refused_tmp_gone_$t" "$([ -e "$W/tmp" ] && echo left || echo gone)" gone
	done
	# adb_wifi_enabled unreadable (hung, or prints nothing) is unknown: INCONCLUSIVE rc 3, Wi-Fi untouched; a readable 0 passes the check
	for sc in wifi-check.sh wifi-connect-check.sh wifi-key-check.sh; do
		t=${sc%%-check.sh}
		fresh; touch "$s/hang.settings"; run $sc
		doha_expect "adbwifi_hang_inconclusive_$t" "$(has "INCONCLUSIVE: can't read adb_wifi_enabled")$(has 'rc=3')$(logc 'set-wifi-enabled')" yesyes0
		fresh; touch "$s/noadbwifi"; run $sc
		doha_expect "adbwifi_empty_inconclusive_$t" "$(has "INCONCLUSIVE: can't read adb_wifi_enabled")$(has 'rc=3')$(logc 'set-wifi-enabled')" yesyes0
		fresh; echo 0 > "$s/adbwifi"; run $sc
		doha_expect "adbwifi_zero_not_refused_$t" "$(has "can't read adb_wifi_enabled")" no
	done
	# $T is removed on a refusal and on a failed arm, and a signal before the arm too
	fresh; echo 5555 > "$s/tcpport"; run wifi-check.sh
	doha_expect tmp_gone_refused "$([ -e "$W/tmp" ] && echo left || echo gone)" gone
	fresh; rm -f "$W/bin/dumpsys"; : > "$W/bin/dumpsys"; chmod +x "$W/bin/dumpsys"; run wifi-check.sh
	doha_expect tmp_gone_arm_failed "$([ -e "$W/tmp" ] && echo left || echo gone)$(has 'rc=3')" goneyes
	# mksh arithmetic: no 16-digit hex in $(( )) (doha_int_default reads one nibble)
	doha_expect guard_no_wide_hex "$(grep -v '^ *#' "$HERE/wifi-guard.sh" | grep -cE '0x\$\(awk')" 0
	# every cmd wifi / dumpsys wifi call in the guard and the check goes through doha_to
	doha_expect all_calls_bounded "$(grep -hv '^ *#' "$HERE/wifi-check.sh" "$HERE/wifi-guard.sh" | grep -E '(^|[^_a-z])(cmd wifi|dumpsys wifi)' | grep -vcE 'doha_to |echo |wcmd|inconclusive|command -v|doha_hung|^ *#|^[[:space:]]*# ')" 0
	unset DOHA_WG_TMO
	# the phone-side scripts only ever call the phone's own tools (no adb) and no real device
	doha_expect no_adb_in_scripts "$(grep -hv '^ *#' "$HERE"/wifi-check.sh "$HERE"/wifi-connect-check.sh "$HERE"/wifi-key-check.sh "$HERE"/wifi-guard.sh | grep -cE '(^|[;&|(] *)adb( |$)')" 0
	rm -rf "$W"; doha_summary "wifi-selftest.sh"
}
wifi_selftest; exit $?
