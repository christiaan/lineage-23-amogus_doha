#!/bin/sh
# Runs inside the run-ap.sh container: address, DHCP, then hostapd with config $1.
# run-ap.sh substitutes the interface name after its guard; set -e so a failed
# flush or add does not go on to start dnsmasq and hostapd.
set -e
ip addr flush dev wlp11s0; ip addr add 192.168.190.1/24 dev wlp11s0
dnsmasq --interface=wlp11s0 --bind-interfaces --dhcp-range=192.168.190.10,192.168.190.50,1h --no-resolv --no-hosts --log-dhcp --pid-file=/run/dnsmasq.pid
exec hostapd -d /cfg/$1
