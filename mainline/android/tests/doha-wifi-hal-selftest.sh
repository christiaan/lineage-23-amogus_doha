#!/bin/bash
# Host selftest of rootdir/wifi/doha-wifi-hal.sh (doha_android#87, backlog 502):
# init's wait for wlan0 and the wlan1 AP netdev (#255). The script runs under
# `sh` with DOHA_WIFI_NET (a fake /sys/class/net in a temp dir) and
# DOHA_WIFI_IW (a fake iw) set, and a fake `sleep` first on PATH that does not
# sleep, counts its calls and runs an optional hook (to make wlan0 appear
# "while waiting"). The fake iw answers `dev wlan0 info` from a file and logs
# `phy X interface add` calls, whose exit status is also a file.
# Not covered: the real iw/ath10k (does the second vdev come up).
# Touches no phone. Run: bash mainline/android/tests/doha-wifi-hal-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../device/motorola/amogus_doha_mainline/rootdir/wifi/doha-wifi-hal.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
n=$(cat "$T/sleeps" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$T/sleeps"
echo "$1" >> "$T/sleepargs"
[ -n "$HOOK" ] && [ "$n" = "${HOOK_AT:-1}" ] && eval "$HOOK"
[ "$n" -ge 400 ] && { echo runaway >> "$T/out"; kill -9 $PPID; }
exit 0
D
cat > "$t/iw" <<'D'
#!/bin/sh
if [ "$1 $2 $3" = "dev wlan0 info" ]; then cat "$T/iwinfo" 2>/dev/null; [ -e "$T/iwinfo.fail" ] && exit 1; exit 0; fi
echo "$*" >> "$T/iwcalls"
[ "$1" = phy ] && [ "$3" = interface ] && [ "$4" = add ] && { [ -e "$T/iwadd.fail" ] && exit 234; exit 0; }
exit 1
D
chmod +x "$t/bin/sleep" "$t/iw"
N=$t/net
# new [MAC]: fresh tree with wlan0 absent; MAC is written when wlan0 is made
new() {
	rm -rf "$N" "$t/sleeps" "$t/sleepargs" "$t/iwcalls" "$t/iwinfo" "$t/iwinfo.fail" "$t/iwadd.fail" "$t/out" "$t/rc"
	mkdir -p "$N"; MAC=${1-3c:28:6d:11:22:33}
	printf 'wiphy 1\n' > "$t/iwinfo"
}
mk0() { mkdir -p "$N/wlan0"; [ -n "$MAC" ] && printf '%s\n' "$MAC" > "$N/wlan0/address"; }
run() { ( T=$t PATH=$t/bin:$PATH DOHA_WIFI_NET=$N DOHA_WIFI_IW=$t/iw HOOK=$HOOK HOOK_AT=$HOOK_AT \
	timeout 20 sh "$script" > "$t/out" 2>&1; echo $? > "$t/rc" ) 2>/dev/null; }
rc() { cat "$t/rc"; }
sl() { cat "$t/sleeps" 2>/dev/null || echo 0; }
has() { grep -c -- "$1" "$t/out"; true; }
add() { grep -- 'interface add' "$t/iwcalls" 2>/dev/null; }
unset HOOK HOOK_AT

# wlan0 there at once: no sleep, message "waited 0 s", exit 0
new; mk0; run
doha_expect present_no_sleep "$(sl)" 0
doha_expect present_msg "$(has 'wlan0 present (waited 0 s)')" 1
doha_expect present_rc "$(rc)" 0
# appears after N polls: N sleeps of 0.5 s, "waited N/2 s"
new; HOOK='mkdir -p "$T_NET/wlan0"; echo "$T_MAC" > "$T_NET/wlan0/address"' HOOK_AT=7 T_NET=$N T_MAC=$MAC run
doha_expect appears_sleeps "$(sl)" 7
doha_expect appears_sleep_arg "$(sort -u "$t/sleepargs")" 0.5
doha_expect appears_msg "$(has 'wlan0 present (waited 3 s)')" 1
doha_expect appears_wlan1_made "$(add | wc -l)" 1
# appears on the very last poll (180th sleep): still taken
new; HOOK='mkdir -p "$T_NET/wlan0"; echo "$T_MAC" > "$T_NET/wlan0/address"' HOOK_AT=180 T_NET=$N T_MAC=$MAC run
doha_expect appears_last_poll "$(sl) $(has 'wlan0 present (waited 90 s)')" "180 1"
# never appears: 180 sleeps (90 s), "starts anyway", exit 0, no iw call
new; run
doha_expect never_sleeps "$(sl)" 180
doha_expect never_msg "$(has 'no wlan0 after 90 s, the Wi-Fi HAL starts anyway')" 1
doha_expect never_rc "$(rc)" 0
doha_expect never_no_iw "$(cat "$t/iwcalls" 2>/dev/null | wc -l)" 0
doha_expect never_no_runaway "$(has runaway)" 0

# derived MAC: (o0 ^ 0x04) | 0x02, rest unchanged
for c in "00:11:22:33:44:55 06:11:22:33:44:55" "02:aa:bb:cc:dd:ee 06:aa:bb:cc:dd:ee" "40:01:02:03:04:05 46:01:02:03:04:05" \
	"3c:28:6d:11:22:33 3a:28:6d:11:22:33" "3C:28:6D:11:22:33 3a:28:6D:11:22:33" "ff:00:00:00:00:01 fb:00:00:00:00:01" "06:00:00:00:00:01 02:00:00:00:00:01"; do
	set -- $c; new "$1"; mk0; run
	doha_expect "mac[$1]" "$(add)" "phy phy1 interface add wlan1 type __ap addr $2"
done
doha_expect mac_log_created "$(has 'created wlan1 (AP) on phy1')" 1
doha_expect mac_rc "$(rc)" 0
# address garbage / empty / missing: no wlan1, message, still exit 0
for g in "garbage" "zz:11:22:33:44:55" "00:11:22" ""; do
	new "$g"; mk0; run
	doha_expect "garbage[$g]" "$(add | wc -l) $(has 'address unreadable') $(rc)" "0 1 0"
done
new; mkdir -p "$N/wlan0"; run   # no address file at all
doha_expect no_address_file "$(add | wc -l) $(has "address unreadable ('')") $(rc)" "0 1 0"

# phy selection from `iw dev wlan0 info`
new; mk0; printf 'Interface wlan0\n\tifindex 4\n\twiphy 3\n\ttype managed\n' > "$t/iwinfo"; run
doha_expect phy_from_info "$(add | cut -d' ' -f1-2)" "phy phy3"
new; mk0; printf 'wiphy 2\nwiphy 5\n' > "$t/iwinfo"; run
doha_expect phy_last_wins "$(add | cut -d' ' -f2)" phy5
new; mk0; : > "$t/iwinfo"; run
doha_expect phy_default_empty_info "$(add | cut -d' ' -f2) $(has 'created wlan1 (AP) on phy0')" "phy0 1"
new; mk0; touch "$t/iwinfo.fail"; rm "$t/iwinfo"; run
doha_expect phy_default_iw_fails "$(add | cut -d' ' -f2) $(rc)" "phy0 0"

# wlan1 already exists: skipped, no iw call, no message
new; mk0; mkdir -p "$N/wlan1"; run
doha_expect wlan1_exists "$(cat "$t/iwcalls" 2>/dev/null | wc -l) $(has wlan1) $(rc)" "0 0 0"
# interface add fails: message, exit 0
new; mk0; touch "$t/iwadd.fail"; run
doha_expect add_fails "$(add | wc -l) $(has 'could not create wlan1') $(has 'created wlan1') $(rc)" "1 1 0 0"
# the HAL start message comes before any wlan1 work, in every wlan0-present case
new; mk0; run; doha_expect first_line "$(head -1 "$t/out" | cut -c1-41)" "doha-wifi-hal: wlan0 present (waited 0 s)"
doha_summary "doha-wifi-hal.sh selftest"
