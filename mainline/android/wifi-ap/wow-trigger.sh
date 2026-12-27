#!/bin/bash
# Fire the Wi-Fi wake-on-WLAN patterns of the sleeping phone from the host's
# test AP (doha_android#87, backlog 1046): the ARP and EAPOL patterns armed by
# rootdir/test/doha-adbwifi.sh have never fired on hardware (WIFI.md "Limits").
#
# Usage: mainline/android/wifi-ap/wow-trigger.sh arp|eapol|tcp PHONE_IP
#        mainline/android/wifi-ap/wow-trigger.sh selftest
#   arp    one ARP who-has for PHONE_IP broadcast on the AP's card (busybox
#          `arping` in the AP container: the host has no arping). Matches the
#          pattern 12+08:06 ... 00:01 ... <phone ip> (ARP request for the phone).
#   eapol  force a group key handshake: `hostapd_cli rekey_gtk` in the AP
#          container (EAPOL-Key, ethertype 888e: pattern 12+88:8e). Needs the
#          WPA2 config (run-ap.sh start wpa2.conf) and a hostapd built with
#          testing options; if rekey_gtk is not accepted the script says so and
#          exits 3. Fallback, no rebuild: set wpa_group_rekey=60 in a copy of
#          wpa2.conf (the AP then rekeys by itself, time the wake by dmesg).
#   tcp    control: a TCP SYN to port 5555 (pattern 36+15:b3, the adb port),
#          which has fired on hardware (p1228). If this wakes and the others
#          do not, the pattern strings are wrong, not the host side.
# The AP must already run (run-ap.sh start wpa2.conf) and the phone be
# connected and suspended (WIFI.md "Wake patterns on the test AP"); this script
# starts nothing and never touches the phone. One frame per call, so one wake.
# Expected phone dmesg per wake (patches 0076, 0213; decode with
# wow-packet-decode.py):
#   wow wakeup host reason PATTERN_MATCH_FOUND (9) vdev 0 data_len N
#   wow wake packet (N bytes, first M): <hex>   ethertype 0806 (arp) / 888e (eapol) / 0800 + tcp dport 15b3
# Env: IFACE (default wlp11s0, the AP's card), DOHA_AP_NAME (default doha-ap,
# the container name of run-ap.sh), DOHA_AP_CTRL (default /run/hostapd).
set -euo pipefail
IFACE=${IFACE:-wlp11s0}
NAME=${DOHA_AP_NAME:-doha-ap}
CTRL=${DOHA_AP_CTRL:-/run/hostapd}

die() { echo "wow-trigger: $*" >&2; exit "${2:-1}"; }
check_ip() {
	case $1 in *[!0-9.]*|'') die "'$1' is not an IPv4 address" ;; esac
	local IFS=. a; set -- $1
	[ $# = 4 ] || die "not an IPv4 address"
	for a in "$@"; do [ -n "$a" ] && [ "${#a}" -le 3 ] && [ "$a" -le 255 ] || die "not an IPv4 address"; done
}
check_iface() { case $IFACE in ''|*[!A-Za-z0-9_.-]*) die "IFACE '$IFACE' is not a plain interface name" ;; esac; }
in_ap() { timeout -k 2 20 docker exec "$NAME" "$@"; }
need_ap() {
	timeout -k 2 20 docker inspect -f '{{.State.Running}}' "$NAME" 2> /dev/null | grep -q true ||
		die "AP container $NAME is not running: start it first (run-ap.sh start wpa2.conf)" 2
}

do_arp() {
	echo "ARP who-has $1 on $IFACE"
	in_ap arping -c 1 -w 2 -I "$IFACE" "$1" || true   # no answer is expected: the phone is asleep
}
do_eapol() {
	echo "group rekey on $IFACE"
	if in_ap hostapd_cli -p "$CTRL" -i "$IFACE" rekey_gtk 2> /dev/null | grep -q '^OK'; then return 0; fi
	if in_ap hostapd_cli -p "$CTRL" -i "$IFACE" raw REKEY_GTK 2> /dev/null | grep -q '^OK'; then return 0; fi
	die "hostapd refused rekey_gtk (not built with testing options, or not the WPA2 config): use wpa_group_rekey in a copy of wpa2.conf" 3
}
do_tcp() {
	echo "TCP SYN to $1:5555"
	timeout -k 1 3 bash -c "exec 3<>/dev/tcp/$1/5555" 2> /dev/null || true   # SYN is the trigger, refusal or timeout is fine
}

selftest() {
	local out rc fails=0; t=
	t=$(mktemp -d "${TMPDIR:-/tmp}/wow-trigger.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
	mkdir "$t/bin"
	# fake docker: log the call; `inspect` answers per $FAKE_RUNNING; hostapd_cli "refuses" when $FAKE_REFUSE=1
	cat > "$t/bin/docker" <<'F'
#!/bin/bash
echo "docker $*" >> "$FAKE_LOG"
case $1 in
inspect) echo "${FAKE_RUNNING:-true}" ;;
exec) case $3 in hostapd_cli) [ "${FAKE_REFUSE:-0}" = 1 ] && echo "UNKNOWN COMMAND" || echo OK ;; esac ;;
esac
exit 0
F
	chmod +x "$t/bin/docker"
	run() { # name expect-rc expect-grep args...
		local n=$1 want=$2 pat=$3; shift 3
		: > "$t/log"
		out=$(PATH=$t/bin:$PATH FAKE_LOG=$t/log IFACE=${IFACE_T:-wlan9} "$0" "$@" 2>&1) && rc=0 || rc=$?
		if [ "$rc" = "$want" ] && { [ -z "$pat" ] || cat "$t/log" <(echo "$out") | grep -q -- "$pat"; }; then echo "PASS $n"
		else echo "FAIL $n (rc $rc want $want, pattern '$pat')"; echo "$out" | sed 's/^/    /'; fails=$((fails+1)); fi
	}
	run arp 0 'exec doha-ap arping -c 1 -w 2 -I wlan9 10.1.2.3' arp 10.1.2.3
	run eapol 0 'hostapd_cli -p /run/hostapd -i wlan9 rekey_gtk' eapol 10.1.2.3
	FAKE_REFUSE=1 run eapol-refused 3 'rekey_gtk' eapol 10.1.2.3
	FAKE_RUNNING=false run ap-down 2 'not running' arp 10.1.2.3
	run bad-ip 1 'not an IPv4' arp 10.1.2.300
	run bad-ip2 1 'not an IPv4' arp 'x;y'
	IFACE_T='a b' run bad-iface 1 'plain interface' arp 10.1.2.3
	run bad-mode 1 'Usage' frob 10.1.2.3
	# tcp: fake a listener-less address through bash's /dev/tcp is not possible offline; only check it never calls docker
	run tcp-no-docker 0 'TCP SYN to 127.0.0.1:5555' tcp 127.0.0.1
	grep -q docker "$t/log" && { echo "FAIL tcp touched docker"; fails=$((fails+1)); }
	[ $fails = 0 ] && echo "selftest: all passed" || { echo "selftest: $fails FAILED"; return 1; }
}

case ${1:-} in
selftest) selftest ;;
arp|eapol|tcp)
	[ $# = 2 ] || die "Usage: $0 arp|eapol|tcp PHONE_IP"
	check_ip "$2"; check_iface
	[ "$1" = tcp ] || need_ap
	"do_$1" "$2" ;;
*) echo "Usage: $0 arp|eapol|tcp PHONE_IP | selftest" >&2; exit 1 ;;
esac
