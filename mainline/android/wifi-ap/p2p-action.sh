#!/bin/sh
# wpa_cli action: $1 = interface, $2 = event name,
# $3.. = its words (P2P-GROUP-STARTED <group-if> <GO|client> ...). Host as GO: fixed
# 192.168.49.1/24 (as Android's GO) plus dnsmasq. Host as client (MODE=client):
# udhcpc (address only, no
# default route) on the group interface.
case "$2" in
P2P-GROUP-STARTED)
	gif=$3; role=$4
	echo "group $gif role $role"
	# the interface comes from the event: only ours ($1 or its p2p-$1-* group
	# interface) may be flushed, the container shares the host's network
	case $gif in
	"$1"|p2p-"$1"-*) ;;
	*) echo "refusing group interface $gif (not $1 or p2p-$1-*)"; exit 0 ;;
	esac
	if [ "$role" = GO ]; then
		ip addr flush dev "$gif"; ip addr add 192.168.49.1/24 dev "$gif"
		dnsmasq --interface="$gif" --bind-interfaces --dhcp-range=192.168.49.10,192.168.49.50,1h \
			--no-resolv --no-hosts --log-dhcp --log-facility=${DOHA_TMP:-/tmp}/dnsmasq.log \
			--pid-file=${DOHA_RUN:-/run}/dnsmasq-p2p.pid
		echo "dnsmasq on $gif 192.168.49.1/24"
	elif [ "${MODE:-}" = client ]; then
		# address only: the container shares the host netns, so busybox's default
		# script would add a default route and DNS to the host
		LEASE_FILE=/dev/null udhcpc -i "$gif" -p ${DOHA_RUN:-/run}/udhcpc-p2p.pid -t 10 -n -q -s ${DOHA_CFG:-/cfg}/udhcpc-addr-only.sh || true
		rm -f ${DOHA_RUN:-/run}/udhcpc-p2p.pid	# -n -q exits after the lease: a stale pid could be reused
		ip addr show dev "$gif" | grep inet
	fi ;;
P2P-GROUP-REMOVED)
	[ -f ${DOHA_RUN:-/run}/dnsmasq-p2p.pid ] && kill "$(cat ${DOHA_RUN:-/run}/dnsmasq-p2p.pid)" 2>/dev/null; rm -f ${DOHA_RUN:-/run}/dnsmasq-p2p.pid
	[ -f ${DOHA_RUN:-/run}/udhcpc-p2p.pid ] && kill "$(cat ${DOHA_RUN:-/run}/udhcpc-p2p.pid)" 2>/dev/null; rm -f ${DOHA_RUN:-/run}/udhcpc-p2p.pid
	echo "group removed" ;;
esac
