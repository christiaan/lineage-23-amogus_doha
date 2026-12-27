# Shared interface guard for run-ap.sh and run-p2p.sh (doha_android#255,
# backlog 834a): both run as root in a --net=host container and flush
# addresses on $IFACE, so a wrong IFACE would cut the build host's own
# network. Source this file (bash); it needs, from the caller:
#   IFACE   the interface to be used
#   SYSNET  /sys/class/net (or a fake directory in tests)
#   refuse  a function that prints "REFUSED: ..." and exits non-zero
#   GUARD_OWN4  (optional) extra grep alternation of IPv4 route prefixes the
#           caller's own run leaves behind, e.g. '192\.168\.190\.'
# guard_iface refuses: a name that is not a plain interface name, a missing or
# non-wireless interface, one in a bridge/bond or under a VLAN, one with a default route (IPv4/IPv6), and one with
# any LAN route (link-local, multicast and GUARD_OWN4 excepted).
guard_iface() {
	local r4 r6
	case $IFACE in ''|*[!A-Za-z0-9_.-]*|.|..) refuse "IFACE '$IFACE' is not a plain interface name" ;; esac
	[ ${#IFACE} -le 15 ] || refuse "IFACE '$IFACE' is longer than 15 characters"
	[ -d "$SYSNET/$IFACE" ] || refuse "IFACE $IFACE does not exist"
	[ -d "$SYSNET/$IFACE/wireless" ] || [ -e "$SYSNET/$IFACE/phy80211" ] || refuse "IFACE $IFACE is not a wireless interface"
	# a card enslaved to a bridge or bond (master) or carrying a VLAN/macvlan/bridge on top (upper_*)
	# has its LAN routes on that other device, so the route checks below see nothing: refuse
	if [ -e "$SYSNET/$IFACE/master" ] || [ -L "$SYSNET/$IFACE/master" ] || compgen -G "$SYSNET/$IFACE/upper_*" > /dev/null; then
		refuse "IFACE $IFACE is part of a bridge/bond or carries a VLAN (master/upper device): the routes are on that device; set IFACE to a spare Wi-Fi card"
	fi
	r4=$(ip -4 route show default dev "$IFACE" 2>&1) || refuse "cannot read the IPv4 routes of $IFACE ($r4)"
	r6=$(ip -6 route show default dev "$IFACE" 2>&1) || refuse "cannot read the IPv6 routes of $IFACE ($r6)"
	[ -z "$r4" ] && [ -z "$r6" ] || refuse "IFACE $IFACE carries the host's default route (it is the host's uplink); set IFACE to a spare Wi-Fi card"
	# any other route via the card means it carries a LAN too: only link-local, multicast and the
	# caller's own subnet (left by a run that was killed) are fine
	r4=$(ip -4 route show dev "$IFACE" 2>&1) || refuse "cannot read the IPv4 routes of $IFACE ($r4)"
	r6=$(ip -6 route show dev "$IFACE" 2>&1) || refuse "cannot read the IPv6 routes of $IFACE ($r6)"
	r4=$(printf '%s\n' "$r4" | grep -v "^\\(169\\.254\\.\\|${GUARD_OWN4:+$GUARD_OWN4\\|}\$\\)" || true)
	r6=$(printf '%s\n' "$r6" | grep -v '^\(fe80:\|ff00:\|$\)' || true)
	[ -z "$r4" ] && [ -z "$r6" ] || refuse "IFACE $IFACE carries a LAN route ($(printf '%s' "$r4$r6" | head -1)): it has an address in use by the host; set IFACE to a spare Wi-Fi card"
}
