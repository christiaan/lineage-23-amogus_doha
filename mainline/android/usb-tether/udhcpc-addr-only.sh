#!/bin/sh
# udhcpc script for run-tether.sh (doha_android#254): sets the interface
# address and nothing else. No default route, no resolv.conf, no DNS: the
# container shares the host's network namespace, and the host must keep its
# own connection. It also refuses an offered subnet that overlaps a host
# route (a connected route on the phone's interface would capture that
# traffic). The router the phone offers goes to /out/lease.
# toint a.b.c.d: the address as an integer
toint() {
	local IFS=.
	set -- $1
	echo $(( ($1 << 24) + ($2 << 16) + ($3 << 8) + $4 ))
}
# overlaps: print the host IPv4 routes (not on our interface, not default)
# whose subnet overlaps the offered ip/mask. Refuse if routes can't be read.
overlaps() {
	local routes dest rest net len m a w
	routes=$(ip -4 route show) || { echo "cannot read the host routes" >&2; echo unreadable; return 0; }
	w=$(toint "$ip")
	printf '%s\n' "$routes" | while read -r dest rest; do
		case $dest in default|""|*[!0-9./]*) continue ;; esac
		case " $rest " in *" dev $interface "*) continue ;; esac
		case $dest in */*) net=${dest%/*}; len=${dest#*/} ;; *) net=$dest; len=32 ;; esac
		[ "$len" -gt 0 ] || continue
		m=${mask:-24}; [ "$len" -ge "$m" ] || m=$len
		a=$(toint "$net")
		[ $((a >> (32 - m))) -ne $((w >> (32 - m))) ] || echo "$dest"
	done
}
case "$1" in
deconfig)
	ip addr flush dev "$interface"
	ip link set "$interface" up ;;
bound|renew)
	bad=$(overlaps)
	if [ -n "$bad" ]; then
		echo "refusing $ip/${mask:-24} offered on $interface: overlaps host route(s): $bad" >&2
		exit 1
	fi
	ip addr flush dev "$interface"
	ip addr add "$ip/${mask:-24}" dev "$interface"
	{ echo "ip=$ip"; echo "mask=${mask:-24}"; echo "router=$router"; echo "dns=$dns"; } > "${LEASE_FILE:-/out/lease}" ;;
esac
exit 0
