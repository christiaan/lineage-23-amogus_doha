#!/bin/bash
# Wi-Fi Direct peer on the build host's spare Wi-Fi card (doha_android#255,
# docs/mainline/WIFI.md "Wi-Fi Direct"): wpa_supplicant with P2P in a
# --net=host container with NET_ADMIN (no sudo). When the host becomes group
# owner it gets 192.168.49.1/24 on the group interface and dnsmasq (DHCP
# .10-.50), so a phone joining the group gets a lease.
#
# Usage: run-p2p.sh start | group [freq-MHz] | connect <mac> | cli <wpa_cli args> | status | stop | selftest
#   start    run wpa_supplicant + the action script (MODE=client: the host
#            runs udhcpc when it is a group client instead of a GO)
#   group    autonomous group: host is GO at once (default 2412 MHz; the
#            card may not allow 5 GHz GO, then try 5180)
#   connect  p2p_connect <mac> pbc (GO negotiation; add "join" via cli if
#            the phone is already a GO)
#   cli      any wpa_cli command, e.g. cli p2p_find, cli p2p_peers
#   status   container, wpa_cli status, group interface, leases
#   stop     remove the group, the container; card back to managed
#   selftest check host tools, image/Dockerfile, argument parsing and the
#            refusal checks on fake data and a fake iface; touches no real
#            interface, needs no phone or card. Exit 0 all ok, 1 otherwise.
# IFACE (default wlp11s0) must be a card nothing else uses: start and stop
# refuse (iface-guard.sh, shared with run-ap.sh) an IFACE that is not a plain
# interface name, not a wireless interface, or carries the host's default
# route or any other LAN route, and one NetworkManager manages
# (nmcli dev set <iface> managed no). COUNTRY (default NL) is the regulatory
# domain given to wpa_supplicant.
# Restore on every exit path (cleanup, one idempotent trap on EXIT/INT/TERM/
# HUP; signals are ignored while it runs, so a second Ctrl-C can't interrupt
# it): start that fails or is interrupted removes the container and puts the
# card back to managed; stop does the same. The host's default route and the
# uplink interface are never touched (IFACE equal to the uplink is refused,
# also inside the restore), NetworkManager's state of IFACE is put back if it
# changed, and no DNS file is touched (dnsmasq binds the group interface
# only, --no-resolv; the container has its own resolv.conf).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
IFACE=${IFACE:-wlp11s0}
COUNTRY=${COUNTRY:-NL}
IMG=doha-wifi-p2p:2
NAME=doha-p2p
SYSNET=${DOHA_SYS_NET:-/sys/class/net}
refuse() { echo "REFUSED: $*" >&2; exit 1; }
GUARD_OWN4='192\.168\.49\.'
. "$HERE/iface-guard.sh"
# guard_check <iface> <default-route lines> <NetworkManager state of iface>:
# prints the refusal and returns 1, or returns 0. Pure (no host access), so
# selftest can feed it fake data.
guard_check() {
	if printf '%s\n' "$2" | grep -w -- "dev $1" >/dev/null; then
		echo "refusing: $1 carries the host's default route" >&2; return 1
	fi
	case $3 in
	""|unmanaged|unavailable) ;;
	*) echo "refusing: NetworkManager manages $1 ($3); run: nmcli dev set $1 managed no" >&2; return 1 ;;
	esac
}
nm_state() {
	command -v nmcli > /dev/null 2>&1 || return 0
	nmcli -t -f DEVICE,STATE dev 2>/dev/null | awk -F: -v d="$1" '$1==d{print $2}'
}
NM0=
ROUTE0=
guard() {
	NM0=$(nm_state "$IFACE"); ROUTE0=$(ip route show default 2>/dev/null | sort || true)
	guard_iface
	guard_check "$IFACE" "$(ip route show default 2>/dev/null || true)" "$(nm_state "$IFACE")" || exit 1
}
# logs_have <regex>: container log match without a grep -q | pipefail race
# (grep -q exits early, docker logs gets SIGPIPE, the pipeline "fails")
logs_have() { local l; l=$(docker logs $NAME 2>&1 || true); printf '%s\n' "$l" | grep -Eq -- "$1"; }
# interrupted_cases: runs "start" against shim docker/ip/nmcli/sleep (fake
# default route via uplink0, fake card selftest-fake0) and kills it half way
# (TERM, HUP; INT is the same handler but is ignored in a background job), a
# second time while the cleanup runs, plus a failing start and an IFACE equal
# to the uplink. Asserts the restore ran exactly once and nothing touched uplink0.
interrupted_cases() {
	local sh log sig pid i n f=selftest-fake0
	sh=$(mktemp -d); log=$sh/log
	mkdir -p "$sh/net/$f/wireless" "$sh/net/uplink0/wireless" "$sh/net/lan0/wireless"	# fake sysfs: DOHA_SYS_NET
	cat > "$sh/docker" <<'E'
#!/bin/sh
echo "docker $*" >> "$SHIM_LOG"
case $1 in
image) exit 0 ;;
run) /bin/sleep 0.6 ;;
esac
exit 0
E
	cat > "$sh/ip" <<'E'
#!/bin/sh
echo "ip $*" >> "$SHIM_LOG"
[ "$*" != "route show default" ] || echo "default via 192.0.2.1 dev uplink0 proto dhcp"
[ "$*" != "-4 route show dev lan0" ] || echo "10.9.0.0/24 proto kernel scope link src 10.9.0.5"
exit 0
E
	cat > "$sh/nmcli" <<'E'
#!/bin/sh
echo "nmcli $*" >> "$SHIM_LOG"
case $* in *DEVICE,STATE*) echo "uplink0:connected"; echo "selftest-fake0:unmanaged" ;; esac
exit 0
E
	cat > "$sh/sleep" <<'E'
#!/bin/sh
: > "$SHIM_LOG.sleeping"; exec /bin/sleep 0.2
E
	chmod +x "$sh"/docker "$sh"/ip "$sh"/nmcli "$sh"/sleep
	for sig in TERM HUP; do
		: > "$log"; rm -f "$log.sleeping"
		PATH="$sh:$PATH" DOHA_SYS_NET="$sh/net" SHIM_LOG="$log" IFACE=$f "$0" start > /dev/null 2>&1 &
		pid=$!
		for i in $(seq 1 100); do [ -e "$log.sleeping" ] && break; /bin/sleep 0.05; done
		kill -$sig $pid
		for i in $(seq 1 100); do grep -q '^docker run --rm' "$log" && break; /bin/sleep 0.02; done
		kill -$sig $pid 2>/dev/null || true	# second signal during the cleanup
		wait $pid 2>/dev/null && n=0 || n=$?
		[ "$n" != 0 ] && ok "$sig mid-start: exit $n" || bad "$sig mid-start: exit 0"
		[ "$(grep -c '^docker run --rm' "$log")" = 1 ] && ok "$sig: restore (card back to managed) ran exactly once, also after a second signal" || bad "$sig: restore did not run exactly once"
		grep -q 'set type managed' "$log" && grep -q "^docker rm -f doha-p2p" "$log" && ok "$sig: container removed, card set managed" || bad "$sig: no container removal / managed restore"
		if grep -v '^ip route show default$' "$log" | grep uplink0 >/dev/null; then bad "$sig: uplink0 was touched"; else ok "$sig: uplink0 never touched"; fi
		if grep -q '^nmcli dev set\|^nmcli con' "$log"; then bad "$sig: NetworkManager state changed"; else ok "$sig: NetworkManager untouched (iface was unmanaged and stayed so)"; fi
	done
	# mid-run failure (set -e path): create fails
	: > "$log"
	sed -i 's/^image) exit 0 ;;/image) exit 0 ;;\ncreate) exit 1 ;;/' "$sh/docker"
	PATH="$sh:$PATH" DOHA_SYS_NET="$sh/net" SHIM_LOG="$log" IFACE=$f "$0" start > /dev/null 2>&1 && bad "failing start returned 0" || ok "failing start: non-zero exit"
	[ "$(grep -c '^docker run --rm' "$log")" = 0 ] && grep -q '^docker rm -f doha-p2p' "$log" && ok "failing start before the card was configured: container removed, card not flushed" || bad "failing start: card flushed although never configured"
	: > "$log"
	sed -i 's/^create) exit 1 ;;/create) exit 0 ;;\nstart) exit 1 ;;/' "$sh/docker"
	PATH="$sh:$PATH" DOHA_SYS_NET="$sh/net" SHIM_LOG="$log" IFACE=$f "$0" start > /dev/null 2>&1 && bad "failing docker start returned 0" || ok "failing docker start: non-zero exit"
	[ "$(grep -c '^docker run --rm' "$log")" = 0 ] && ok "docker start failed: card not flushed" || bad "docker start failed: card flushed"
	# IFACE refused by the shared guard (not wireless, odd name, LAN route, missing): nothing driven
	mkdir -p "$sh/net/eth0"
	for f2 in eth0 lan0 nosuch0 'a b' '../x'; do
		: > "$log"
		PATH="$sh:$PATH" DOHA_SYS_NET="$sh/net" SHIM_LOG="$log" IFACE=$f2 "$0" start > /dev/null 2>&1 && bad "IFACE '$f2' accepted" || ok "IFACE '$f2' refused"
		if grep -q '^docker \(run\|create\|rm\)' "$log"; then bad "IFACE '$f2': docker was driven"; else ok "IFACE '$f2': nothing driven, no flush"; fi
	done
	: > "$log"
	PATH="$sh:$PATH" DOHA_SYS_NET="$sh/net" SHIM_LOG="$log" IFACE=$f "$0" stop > /dev/null 2>&1 && ok "stop on a guarded fake card runs" || bad "stop failed"
	: > "$log"
	PATH="$sh:$PATH" DOHA_SYS_NET="$sh/net" SHIM_LOG="$log" IFACE=eth0 "$0" stop > /dev/null 2>&1 && bad "stop accepted a non-wireless IFACE" || ok "stop refuses a non-wireless IFACE, nothing flushed"
	# the uplink as IFACE: refused, nothing touched
	: > "$log"
	PATH="$sh:$PATH" DOHA_SYS_NET="$sh/net" SHIM_LOG="$log" IFACE=uplink0 "$0" start > /dev/null 2>&1 && bad "uplink accepted as IFACE" || ok "IFACE = uplink refused"
	if grep -q '^docker \(run\|create\|rm\)' "$log"; then bad "uplink as IFACE: docker was driven"; else ok "IFACE = uplink: no container, no restore"; fi
	rm -rf "$sh"
}
selftest() {
	local fail=0 t
	ok() { echo "ok:   $1"; }
	bad() { echo "FAIL: $1"; fail=1; }
	for t in docker iw ip; do
		if command -v $t > /dev/null 2>&1; then ok "tool $t"; else bad "tool $t missing"; fi
	done
	if command -v docker > /dev/null 2>&1; then
		if docker image inspect $IMG > /dev/null 2>&1; then ok "image $IMG exists"
		elif [ -f "$HERE/Dockerfile.p2p" ] && [ -f "$HERE/Dockerfile" ]; then ok "image $IMG not built, Dockerfile.p2p + Dockerfile present (start builds it)"
		else bad "image $IMG missing and no Dockerfile.p2p/Dockerfile in $HERE"; fi
	fi
	for t in p2p-start.sh p2p-action.sh udhcpc-addr-only.sh; do
		if [ -f "$HERE/$t" ] && sh -n "$HERE/$t" 2>/dev/null; then ok "helper $t parses"; else bad "helper $t missing or syntax error"; fi
	done
	local f=selftest-fake0
	(guard_check $f "default via 192.0.2.1 dev $f proto dhcp" "" 2>/dev/null) && bad "default-route iface not refused" || ok "refuses an iface carrying the default route"
	(guard_check $f "default via 192.0.2.1 dev other0" "" 2>/dev/null) && ok "other default-route iface allowed" || bad "wrongly refused an unrelated default route"
	(guard_check $f "default via 192.0.2.1 dev ${f}1" "" 2>/dev/null) && ok "iface-name prefix is not a match" || bad "prefix of iface name matched"
	(guard_check $f "" connected 2>/dev/null) && bad "NetworkManager-managed iface not refused" || ok "refuses a NetworkManager-managed iface"
	(guard_check $f "" unmanaged 2>/dev/null) && ok "unmanaged iface allowed" || bad "wrongly refused unmanaged iface"
	if command -v nmcli > /dev/null 2>&1; then
		if [ -z "$(nm_state $f)" ]; then ok "nmcli knows nothing of $f"; else bad "nmcli reports a state for $f"; fi
	else ok "no nmcli (NetworkManager check skipped)"; fi
	local sn; sn=$(mktemp -d); mkdir -p "$sn/$f/wireless" "$sn/eth0" "$sn/wlan9/wireless"
	# guard_iface asks `ip` for the routes of the fake card, and the real ip says "Cannot find
	# device" for it (the guard then refuses): shim ip, as interrupted_cases does
	mkdir -p "$sn/bin"; printf '#!/bin/sh\nexit 0\n' > "$sn/bin/ip"; chmod +x "$sn/bin/ip"
	(IFACE=$f SYSNET=$sn PATH="$sn/bin:$PATH"; guard) 2>/dev/null && ok "guard passes for the fake iface" || bad "guard refuses the fake iface"
	"$0" > /dev/null 2>&1 && bad "no argument accepted" || ok "no argument: usage, exit 1"
	"$0" bogus > /dev/null 2>&1 && bad "unknown subcommand accepted" || ok "unknown subcommand: exit 1"
	"$0" connect > /dev/null 2>&1 && bad "connect without mac accepted" || ok "connect without a mac: exit 1"
	interrupted_cases
	if [ "$fail" = 0 ]; then echo "selftest: all checks passed"; else echo "selftest: FAILED"; fi
	return $fail
}
cfgdir=
armed=0	# a container may exist: remove it on exit
ifarmed=0	# this run configured IFACE (container started, or "stop"): only then flush/down it
# restore_iface: container gone, card back to managed and addressless (only if
# ifarmed), NM state of IFACE as at start. Idempotent; never touches the uplink.
restore_iface() {
	if ip route show default 2>/dev/null | grep -w -- "dev $IFACE" >/dev/null; then
		echo "not touching $IFACE: it carries the host's default route" >&2; return 0
	fi
	docker rm -f $NAME > /dev/null 2>&1 || true
	[ "$ifarmed" = 1 ] || return 0	# nothing of ours was done to IFACE: leave it alone
	docker run --rm --net=host --cap-add=NET_ADMIN doha-wifi-ap:1 sh -c \
		'ip addr flush dev "$1"; ip link set "$1" down; iw dev "$1" set type managed; ip link set "$1" up' sh "$IFACE" || true
	if [ "$NM0" = unmanaged ]; then
		case $(nm_state "$IFACE") in ""|unmanaged|unavailable) ;; *) nmcli dev set "$IFACE" managed no || true ;; esac
	fi
	if [ -n "$ROUTE0" ] && [ "$ROUTE0" != "$(ip route show default 2>/dev/null | sort || true)" ]; then
		echo "WARNING: the host's default route changed during the run; check NetworkManager" >&2
	fi
}
# the single trap: runs once, ignores further signals, keeps the exit code
cleaned=0
cleanup() {
	local rc=$?
	trap '' INT TERM HUP
	[ "$cleaned" = 1 ] && exit $rc
	cleaned=1
	[ -z "$cfgdir" ] || rm -rf "$cfgdir"
	if [ "$armed" = 1 ]; then armed=0; restore_iface; fi
	exit $rc
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
wcli() { docker exec $NAME wpa_cli -i "$IFACE" "$@"; }
case ${1:-} in
start)
	guard
	armed=1	# from here a failure or signal removes the container (disarmed on success)
	docker image inspect $IMG > /dev/null 2>&1 || {
		docker image inspect doha-wifi-ap:1 > /dev/null 2>&1 ||
			docker build -q -t doha-wifi-ap:1 "$HERE"
		docker build -q -t $IMG -f "$HERE/Dockerfile.p2p" "$HERE"; }
	docker rm -f $NAME > /dev/null 2>&1 || true
	cfgdir=$(mktemp -d)
	cp "$HERE/p2p-start.sh" "$HERE/p2p-action.sh" "$HERE/udhcpc-addr-only.sh" "$cfgdir/"; chmod +x "$cfgdir"/*.sh
	# docker cp instead of a bind mount: cfgdir is removed when this script exits
	docker create --name $NAME --net=host --cap-add=NET_ADMIN --cap-add=NET_RAW \
		-e IFACE="$IFACE" -e MODE="${MODE:-go}" -e COUNTRY="$COUNTRY" $IMG /cfg/p2p-start.sh > /dev/null
	docker cp "$cfgdir/." $NAME:/cfg
	docker start $NAME > /dev/null
	ifarmed=1	# wpa_supplicant may now have taken IFACE: a failure or signal puts the card back
	for _ in $(seq 1 20); do
		logs_have "wpa_supplicant ready" && { armed=0; ifarmed=0; echo "P2P up on $IFACE"; exit 0; }
		sleep 1
	done
	echo "P2P didn't come up; docker logs $NAME" >&2; exit 1 ;;
group)
	wcli p2p_group_add freq="${2:-2412}"
	for _ in $(seq 1 10); do
		logs_have "dnsmasq on" && { docker logs $NAME 2>&1 | grep -E "^group |dnsmasq on" | tail -2; exit 0; }
		sleep 1
	done
	echo "no group/dnsmasq; docker logs $NAME" >&2; exit 1 ;;
connect)
	[ -n "${2:-}" ] || { echo "usage: $0 connect <peer mac>" >&2; exit 1; }
	wcli p2p_connect "$2" pbc ;;
cli) shift; wcli "$@" ;;
status)
	docker ps --filter name=$NAME --format 'container {{.Names}} {{.Status}}'
	wcli status 2>&1 | head -8 || true
	iw dev | grep -E "Interface|type" || true
	docker exec $NAME sh -c 'ip -br addr | grep p2p; cat /var/lib/misc/dnsmasq.leases 2>/dev/null' || true ;;
stop)
	guard
	armed=1; ifarmed=1	# an explicit stop: the card is put back (guard passed)
	if docker ps -q --filter name=$NAME | grep . >/dev/null; then
		wcli p2p_group_remove '*' > /dev/null 2>&1 || true
		sleep 1
	fi
	restore_iface; armed=0; ifarmed=0
	echo "$IFACE back to managed, no address" ;;
selftest) selftest ;;
*)
	sed -n '/^# Usage/,/^# IFACE/p' "$0" >&2; exit 1 ;;
esac
