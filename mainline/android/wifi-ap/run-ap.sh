#!/bin/bash
# A Wi-Fi access point on the build host's own Wi-Fi card, for connect
# tests of the mainline product without anyone's credentials
# (doha_android#190, docs/mainline/WIFI.md "Connecting").
#
# Usage: mainline/android/wifi-ap/run-ap.sh start [config] | stop
#   start  build the image if needed, then run hostapd (default config
#          ht20.conf: open network "doha190test", 2437 MHz, HT20) and
#          dnsmasq (DHCP 192.168.190.10-50, host 192.168.190.1) in a
#          --net=host container with NET_ADMIN, so no sudo is needed.
#          wpa2.conf: WPA2-PSK network "doha206test" for key tests
#          (#206, passphrase in the file, a throwaway test value).
#          If the AP doesn't come up, or on Ctrl-C/TERM/HUP, the container is
#          removed, the card put back in managed mode and the temp dir
#          deleted (as `stop` does).
#   stop   remove the container, delete the temp dir and put the card back in
#          managed mode without an address (needs the image: without it
#          nothing was ever started here, and nothing is pulled).
# IFACE (default wlp11s0) must be a wireless card that nothing else uses: the
# script refuses (start and stop) an IFACE that is not a plain interface name,
# is not a wireless interface, or carries the host's default route or any other
# LAN route (IPv4 or IPv6; link-local and our own 192.168.190.0/24 excepted): flushing it would drop the host's own connection. [config] is a file
# name in this directory.
# Env for tests: DOHA_SYS_NET (default /sys/class/net), DOHA_AP_WAIT (default 10 s).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
IFACE=${IFACE:-wlp11s0}
IMG=doha-wifi-ap:1
NAME=doha-ap
STATE=${TMPDIR:-/tmp}/doha-ap-$(id -u)
SYSNET=${DOHA_SYS_NET:-/sys/class/net}
WAIT=${DOHA_AP_WAIT:-10}
ARMED=0 OK=0

refuse() { echo "REFUSED: $*" >&2; exit 1; }
# guard_iface: shared with run-p2p.sh
GUARD_OWN4='192\.168\.190\.'
. "$HERE/iface-guard.sh"
# restore: container gone, card back in managed mode (only when the image is here)
restore() {
	timeout -k 2 60 docker rm -f $NAME > /dev/null 2>&1 || true
	if timeout -k 2 30 docker image inspect $IMG > /dev/null 2>&1; then
		timeout -k 2 60 docker run --rm --net=host --cap-add=NET_ADMIN $IMG sh -c \
			"ip addr flush dev $IFACE; ip link set $IFACE down; iw dev $IFACE set type managed; ip link set $IFACE up" || return 1
		echo "$IFACE back to managed, no address"
	else
		echo "no image $IMG here: nothing was started by this script, nothing to restore (no image is pulled)"
	fi
	rm -rf "${STATE:?}"   # only reached when the restore worked: a failed one keeps it for a retry
}
cleanup() {
	local rc=$?
	trap '' INT TERM HUP
	if [ $OK = 0 ] && [ $ARMED = 1 ]; then
		echo "aborted: removing the container, restoring $IFACE, deleting $STATE" >&2
		restore >&2 || echo "NOT restored: $IFACE may still be in AP mode (state $STATE kept; run '$0 stop' to retry)" >&2
	fi
	exit $rc
}
case ${1:-} in
start)
	cfg=${2:-ht20.conf}
	case $cfg in ''|*/*|.*) refuse "config '$cfg' must be a file name in $HERE" ;; esac
	[ -f "$HERE/$cfg" ] || refuse "config $HERE/$cfg not found"
	guard_iface
	trap cleanup EXIT
	trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
	timeout -k 2 30 docker image inspect $IMG > /dev/null 2>&1 || timeout -k 2 900 docker build -q -t $IMG "$HERE"
	ARMED=1
	timeout -k 2 60 docker rm -f $NAME > /dev/null 2>&1 || true
	rm -rf "$STATE"; mkdir -p -m 700 "$STATE"
	sed "s/^interface=.*/interface=$IFACE/" "$HERE/$cfg" > "$STATE/$cfg"
	sed "s/wlp11s0/$IFACE/g" "$HERE/start.sh" > "$STATE/start.sh"
	chmod +x "$STATE/start.sh"
	timeout -k 2 60 docker run -d --name $NAME --net=host --cap-add=NET_ADMIN --cap-add=NET_RAW \
		-v "$STATE":/cfg:ro $IMG /cfg/start.sh "$cfg" > /dev/null
	for _ in $(seq 1 "$WAIT"); do
		timeout -k 2 30 docker logs $NAME 2>&1 | grep AP-ENABLED >/dev/null && { OK=1; echo "AP up on $IFACE ($cfg)"; exit 0; }
		sleep 1
	done
	echo "AP did not come up within ${WAIT} s (container removed; the hostapd log can hold the passphrase, so it is not printed)" >&2; exit 1 ;;
stop)
	guard_iface
	# set -e would end the script silently on a failed restore: say so, and keep $STATE so the
	# stop can be repeated
	restore || { echo "NOT restored: $IFACE may still be in AP mode; state $STATE kept, run '$0 stop' again" >&2; exit 1; } ;;
*)
	echo "usage: $0 start [config] | stop" >&2; exit 1 ;;
esac
