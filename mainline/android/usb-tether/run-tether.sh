#!/bin/bash
# Host side of the mainline phone's USB tethering test (doha_android#254,
# docs/mainline/ANDROID-USERSPACE.md section 23 "Host-side tethering test").
#
# Usage: mainline/android/usb-tether/run-tether.sh wait|up|test|down|selftest
#   wait   wait (WAIT_S, default 60) for the phone's USB network interface
#          (rndis_host/cdc_ncm) to show up. Printed name is the interface.
#   up     bring it up in a --net=host NET_ADMIN container (no sudo) and get
#          an address by DHCP (udhcpc with udhcpc-addr-only.sh: address only,
#          no default route, no resolv.conf; the host keeps its connection).
#          STATIC=<ip>/<len> sets a fixed address instead (no DHCP server).
#   test   ping the phone's gateway (GW, default from the lease, else
#          192.168.42.129) and capture ICMP/DHCP with tcpdump into OUT.
#          IPERF_SERVER=<ip> adds an iperf3 run against that server.
#          UPSTREAM=1 also pings 1.1.1.1 through the phone (DataSIM only,
#          enforced over adb before and after; never with othersim).
#   down   release the lease, flush the address, remove the container.
#   selftest  check host tools, image/Dockerfile, argument parsing and the
#          NetworkManager refusal on fake data and a fake iface; touches no
#          real interface, needs no phone. Exit 0 all ok, 1 otherwise.
# The interface is matched by USB ancestry in sysfs: vendor USB_VID (default
# 18d1, the gadget's idVendor), a product id of our gadget (init.doha.rc uses
# 18d1:4ee1..4eeb; USB_PID overrides) and, if USB_SERIAL is set, its serial.
# Any other interface (the host's own, other USB NICs, other Google devices)
# is never touched. USB_SERIAL defaults to the test unit's serial <test-unit>
# (read from sysfs, so a second Google gadget cannot be mistaken for it), and
# find_if refuses (exit 2) if more than one interface has the gadget's
# VID/PID, or the one found has another serial.
# `test` with UPSTREAM=1 or IPERF_SERVER first asks the phone over adb (ADB,
# default adb, pinned to USB_SERIAL) whether mobile data can carry the
# traffic, and refuses unless gsm.sim.operator.alpha is empty or exactly
# DataSIM, `dumpsys connectivity` has no connected MOBILE network and no
# rmnet_data* interface has a global address (IPv4, or IPv6 other than
# fe80); it rechecks and reports afterwards. It never enables data (othersim
# data costs money). Default-route checks cover IPv4 and IPv6. `up` refuses if NetworkManager manages the interface
# (it would run its own DHCP and add a default route; set it unmanaged with
# `nmcli dev set <if> managed no`) and fails if the host's default route
# changed. OUT (default $XDG_RUNTIME_DIR or ~/.cache, /doha-tether) is a
# private 0700 directory; the lease is parsed, never sourced.
# Restore on every exit path (cleanup, one idempotent trap on EXIT/INT/TERM/
# HUP, signals ignored while it runs): an `up` that fails, finds the default
# route changed or is interrupted does what `down` does (lease released,
# address flushed, link down, container removed, NetworkManager state of the
# interface put back if it changed). `up` refuses an interface that carries
# the host's default route (the uplink), and `down` never touches one. DNS is
# never touched: udhcpc-addr-only.sh writes no resolv.conf, and there is no
# dnsmasq/dhclient on the host.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
IMG=doha-usb-tether:1
NAME=doha-tether
OUT=${OUT:-${XDG_RUNTIME_DIR:-$HOME/.cache}/doha-tether}
STATE=$OUT/iface
SYSNET=${SYSNET:-/sys/class/net}
USB_VID=${USB_VID:-18d1}
USB_SERIAL=${USB_SERIAL:-TESTUNIT01}
ADB=${ADB:-adb}
USB_PID=${USB_PID:-4ee[0-9a-b]}
WAIT_S=${WAIT_S:-60}

# find_if: prints the interface name. Exit 0 found, 1 none yet, 2 refused
# (more than one interface with the gadget's VID/PID, or its serial is not
# USB_SERIAL).
find_if() {
	local n d found="" cnt=0
	for n in "$SYSNET"/*; do
		[ -e "$n/device" ] || continue
		d=$(readlink -f "$n/device")
		while [ "$d" != / ] && [ ! -e "$d/idVendor" ]; do d=$(dirname "$d"); done
		[ -e "$d/idVendor" ] || continue
		[ "$(cat "$d/idVendor")" = "$USB_VID" ] || continue
		# shellcheck disable=SC2254
		case $(cat "$d/idProduct" 2>/dev/null) in $USB_PID) ;; *) continue ;; esac
		cnt=$((cnt + 1))
		found="$(basename "$n") $(cat "$d/serial" 2>/dev/null || true)"
	done
	[ "$cnt" != 0 ] || return 1
	if [ "$cnt" -gt 1 ]; then
		echo "refusing: $cnt interfaces match USB $USB_VID:$USB_PID, not touching any of them" >&2; return 2
	fi
	if [ "${found#* }" != "$USB_SERIAL" ]; then
		echo "refusing: ${found%% *} matches USB $USB_VID:$USB_PID but its serial is not $USB_SERIAL" >&2; return 2
	fi
	echo "${found%% *}"
}
mkout() {
	[ ! -L "$OUT" ] || { echo "refusing: $OUT is a symlink" >&2; exit 1; }
	mkdir -p -m 700 "$OUT"
	[ -O "$OUT" ] || { echo "refusing: $OUT is not owned by you" >&2; exit 1; }
	chmod 700 "$OUT"
}
defroute() { { ip route show default 2>/dev/null; ip -6 route show default 2>/dev/null; } | sort; }
# mobile data guard (pure checks take the text, so selftest feeds fake data)
sim_check() {
	case $1 in
	""|DataSIM) ;;
	*) echo "refusing: SIM operator is '$1', only DataSIM (or none) may carry traffic" >&2; return 1 ;;
	esac
}
mobile_check() {
	if printf '%s\n' "$1" | grep -E 'ni\{.*MOBILE.*[^A-Za-z]CONNECTED' > /dev/null; then
		echo "refusing: dumpsys connectivity lists a connected MOBILE network" >&2; return 1
	fi
}
rmnet_check() {
	printf '%s\n' "$1" | awk '
		/^[0-9]+: /{n=$2; sub(/:$/,"",n); sub(/@.*/,"",n); cur=n; next}
		cur ~ /^rmnet_data/ && $1=="inet" {print "refusing: " cur " has address " $2 > "/dev/stderr"; bad=1}
		cur ~ /^rmnet_data/ && $1=="inet6" && $2 !~ /^[fF][eE]80:/ {print "refusing: " cur " has address " $2 > "/dev/stderr"; bad=1}
		END{exit bad}'
}
ADB_T=20	# seconds per adb call (the signal cleanup lowers it)
adb_sh() { timeout -k 2 "$ADB_T" "$ADB" -s "$USB_SERIAL" shell "$@" | tr -d '\r'; }
# data_guard <label>: ask the phone over adb; any doubt (adb fails) refuses.
data_guard() {
	local alpha dump addr
	alpha=$(adb_sh getprop gsm.sim.operator.alpha) || { echo "refusing: adb getprop failed ($1)" >&2; return 1; }
	dump=$(adb_sh dumpsys connectivity) || { echo "refusing: adb dumpsys connectivity failed ($1)" >&2; return 1; }
	addr=$(adb_sh ip addr) || { echo "refusing: adb ip addr failed ($1)" >&2; return 1; }
	sim_check "$alpha" && mobile_check "$dump" && rmnet_check "$addr" || { echo "mobile data check ($1): REFUSED" >&2; return 1; }
	echo "mobile data check ($1): ok (sim='${alpha:-none}', no mobile network connected, no rmnet global address)"
}
# static_check <ip/len>: IPv4 a.b.c.d/0-32 only (the overlap check is IPv4)
static_check() {
	if printf '%s\n' "$1" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$' &&
		[ "${1#*/}" -le 32 ] && ! printf '%s\n' "${1%/*}" | tr . '\n' | awk '$1>255{b=1} END{exit !b}'; then return 0; fi
	echo "refusing: STATIC='$1' is not an IPv4 address/length (a.b.c.d/0-32)" >&2; return 1
}
# nm_check <iface> <NetworkManager state of iface>: refusal or 0. Pure, so
# selftest can feed it fake data.
nm_check() {
	case $2 in
	""|unmanaged|unavailable) ;;
	*) echo "refusing: NetworkManager manages $1 ($2) and would run DHCP and add a default route; run: nmcli dev set $1 managed no" >&2; return 1 ;;
	esac
}
nm_state() {
	command -v nmcli > /dev/null 2>&1 || return 0
	nmcli -t -f DEVICE,STATE dev 2>/dev/null | awk -F: -v d="$1" '$1==d{print $2}'
}
nm_guard() { nm_check "$1" "$(nm_state "$1")" || exit 1; }
# uplink_check <iface> <default-route lines>: refuse the host's uplink. Pure.
uplink_check() {
	if printf '%s\n' "$2" | grep -w -- "dev $1" >/dev/null; then
		echo "refusing: $1 carries the host's default route (the uplink)" >&2; return 1
	fi
}
uplink_guard() { uplink_check "$1" "$(defroute)" || exit 1; }
# interrupted_cases: runs "up" against a fake sysfs (SYSNET: one USB NIC with
# the gadget's ids) and shim docker/ip/nmcli/sleep (default route via uplink0),
# kills it while udhcpc "runs" (TERM, HUP; INT is the same handler but is
# ignored in a background job), a second time during the cleanup, plus a
# failing udhcpc and a NIC that is the uplink. Asserts the down steps ran
# exactly once and nothing touched uplink0 or NetworkManager.
# fake_env <dir>: fake sysfs (usb0 = our gadget, serial <test-unit>) and shim
# docker/ip/nmcli/sleep/adb in <dir>/bin; shims log to $SHIM_LOG.
fake_env() {
	local t=$1
	mkdir -p "$t/bin" "$t/usb/dev1/if0" "$t/net/usb0" "$t/out"
	echo 18d1 > "$t/usb/dev1/idVendor"; echo 4ee1 > "$t/usb/dev1/idProduct"; echo TESTUNIT01 > "$t/usb/dev1/serial"
	ln -s ../../usb/dev1/if0 "$t/net/usb0/device"
	cat > "$t/bin/docker" <<'E'
#!/bin/sh
echo "docker $*" >> "$SHIM_LOG"
case $1 in
inspect) [ -z "$NO_CONTAINER" ] || exit 1 ;;
exec) case $* in
	*"sh /udhcpc.sh bound"*)	# run the real helper on the fake ip
		shift 2; n=$#
		while [ "$n" -gt 0 ]; do a=$1; shift; [ "$a" != /udhcpc.sh ] || a=$UDHCPC_HELPER; set -- "$@" "$a"; n=$((n - 1)); done
		exec env LEASE_FILE="$OUT/lease" "$@" ;;
	*"ping -c5"*) : > "$SHIM_LOG.pinging"; [ -z "$SLOW_PING" ] || /bin/sleep 1.5 ;;
	*"ip link set"*) /bin/sleep 0.6 ;;
	*"-s /udhcpc.sh -t 8"*) : > "$SHIM_LOG.sleeping"; [ -z "$ADD6" ] || { : > "$SHIM_LOG.add6"; echo ip=192.168.42.10 > "$OUT/lease"; }; /bin/sleep 0.4; [ -z "$UDHCPC_FAIL" ] || exit 1 ;;
	esac ;;
esac
exit 0
E
	cat > "$t/bin/ip" <<'E'
#!/bin/sh
echo "ip $*" >> "$SHIM_LOG"
case "$*" in
"route show default") echo "default via 192.0.2.1 dev ${UPLINK:-uplink0} proto dhcp" ;;
"-4 route show") printf '%s\n' "$FAKE_ROUTES" ;;
"-6 route show default")
	[ -z "$UPLINK6" ] || echo "default via fe80::1 dev $UPLINK6 proto ra"
	[ ! -e "$SHIM_LOG.add6" ] || echo "default via fe80::1 dev usb0 proto ra" ;;
esac
exit 0
E
	cat > "$t/bin/nmcli" <<'E'
#!/bin/sh
echo "nmcli $*" >> "$SHIM_LOG"
case $* in *DEVICE,STATE*) echo "uplink0:connected"; echo "usb0:unmanaged" ;; esac
exit 0
E
	cat > "$t/bin/sleep" <<'E'
#!/bin/sh
exec /bin/sleep 0.05
E
	cat > "$t/bin/adb" <<'E'
#!/bin/sh
echo "adb $*" >> "$SHIM_LOG"
[ -z "$ADB_FAIL" ] || exit 1
case "$*" in
*getprop*)
	n=$(cat "$SHIM_LOG.n" 2>/dev/null || echo 0); echo $((n + 1)) > "$SHIM_LOG.n"
	if [ "$n" -ge 1 ] && [ -n "${FLIP_ALPHA+x}" ]; then echo "$FLIP_ALPHA"; else echo "${FAKE_ALPHA-}"; fi ;;
*"dumpsys connectivity"*) cat "${FAKE_DUMPSYS:-/dev/null}" ;;
*"shell ip addr"*) cat "${FAKE_IPADDR:-/dev/null}" ;;
esac
exit 0
E
	chmod +x "$t"/bin/*
}
# interrupted_cases: runs "up" against a fake sysfs (SYSNET: one USB NIC with
# the gadget's ids) and shim docker/ip/nmcli/sleep (default route via uplink0),
# kills it while udhcpc "runs" (TERM, HUP; INT is the same handler but is
# ignored in a background job), a second time during the cleanup, plus a
# failing udhcpc and a NIC that is the uplink. Asserts the down steps ran
# exactly once and nothing touched uplink0 or NetworkManager.
interrupted_cases() {
	local t log sig pid i n
	t=$(mktemp -d); log=$t/log
	fake_env "$t"
	local run="env PATH=$t/bin:$PATH SHIM_LOG=$log SYSNET=$t/net OUT=$t/out WAIT_S=1"
	for sig in TERM HUP; do
		: > "$log"; rm -f "$log.sleeping"
		$run "$0" up > /dev/null 2>&1 &
		pid=$!
		for i in $(seq 1 100); do [ -e "$log.sleeping" ] && break; /bin/sleep 0.05; done
		kill -$sig $pid
		for i in $(seq 1 100); do grep -q 'ip link set usb0 down' "$log" && break; /bin/sleep 0.02; done
		kill -$sig $pid 2>/dev/null || true	# second signal during the cleanup
		wait $pid 2>/dev/null && n=0 || n=$?
		[ "$n" != 0 ] && ok "$sig mid-up: exit $n" || bad "$sig mid-up: exit 0"
		[ "$(grep -c 'ip link set usb0 down' "$log")" = 1 ] && ok "$sig: link down ran exactly once, also after a second signal" || bad "$sig: link down did not run exactly once"
		grep -q 'ip addr flush dev usb0' "$log" && grep -q '^docker rm -f doha-tether' "$log" && ok "$sig: address flushed, container removed" || bad "$sig: no flush / container removal"
		[ ! -e "$t/out/iface" ] && ok "$sig: state file removed" || bad "$sig: state file left"
		if grep -v '^ip route show default$' "$log" | grep uplink0 >/dev/null; then bad "$sig: uplink0 was touched"; else ok "$sig: uplink0 never touched"; fi
		if grep -q '^nmcli dev set\|^nmcli con' "$log"; then bad "$sig: NetworkManager state changed"; else ok "$sig: NetworkManager untouched (iface was unmanaged and stayed so)"; fi
	done
	# mid-run failure (set -e path): udhcpc fails
	: > "$log"
	$run UDHCPC_FAIL=1 "$0" up > /dev/null 2>&1 && bad "failing up returned 0" || ok "failing up: non-zero exit"
	[ "$(grep -c 'ip link set usb0 down' "$log")" = 1 ] && ok "failing up: undone once" || bad "failing up: not undone"
	# the NIC is the uplink: refused, nothing driven
	: > "$log"
	$run UPLINK=usb0 "$0" up > /dev/null 2>&1 && bad "uplink accepted as the USB NIC" || ok "NIC that is the uplink refused"
	if grep -q '^docker' "$log"; then bad "uplink NIC: docker was driven"; else ok "uplink NIC: no container, nothing touched"; fi
	# IPv6 default route on the NIC: refused; one appearing during up: undone
	: > "$log"
	$run UPLINK6=usb0 "$0" up > /dev/null 2>&1 && bad "IPv6 uplink accepted as the USB NIC" || ok "NIC with the IPv6 default route refused"
	if grep -q '^docker' "$log"; then bad "IPv6 uplink NIC: docker was driven"; else ok "IPv6 uplink NIC: nothing driven"; fi
	: > "$log"; rm -f "$log.add6"
	$run ADD6=1 "$0" up > /dev/null 2>&1 && n=0 || n=$?
	[ "$n" = 2 ] && ok "IPv6 default route appearing after up: exit 2" || bad "IPv6 default route change not caught (exit $n)"
	# the interface now carries a default route, so cleanup must not take it down, but removes the container
	[ "$(grep -c 'ip link set usb0 down' "$log")" = 0 ] && grep -q '^docker rm -f doha-tether' "$log" && ok "IPv6 route change: container removed, interface with a default route left alone" || bad "IPv6 route change: wrong cleanup"
	rm -rf "$t"
}
# static_cases: STATIC= gets the same host-subnet overlap check as DHCP
static_cases() {
	local t log n
	t=$(mktemp -d); log=$t/log; fake_env "$t"
	local run="env PATH=$t/bin:$PATH SHIM_LOG=$log SYSNET=$t/net OUT=$t/out WAIT_S=1 UDHCPC_HELPER=$HERE/udhcpc-addr-only.sh"
	: > "$log"
	$run STATIC=192.168.42.10/24 GW=192.168.42.129 FAKE_ROUTES='192.168.77.0/24 dev eth0 scope link' "$0" up > "$t/o" 2>&1 && n=0 || n=$?
	[ "$n" = 0 ] && grep -q 'ip addr add 192.168.42.10/24 dev usb0' "$log" && ok "STATIC without overlap: address set" || bad "STATIC without overlap failed (exit $n)"
	grep -q '^router=192.168.42.129' "$t/out/lease" && ok "  lease records GW" || bad "  lease lacks GW"
	: > "$log"; rm -f "$t/out/lease"
	$run STATIC=192.168.77.77/24 FAKE_ROUTES='192.168.77.0/24 dev eth0 scope link' "$0" up > "$t/o" 2>&1 && n=0 || n=$?
	[ "$n" != 0 ] && ok "STATIC overlapping a host subnet: refused (exit $n)" || bad "STATIC overlap accepted"
	grep -q 'ip addr add' "$log" && bad "  address added despite overlap" || ok "  no address added"
	grep -q 'overlaps host route' "$t/o" && ok "  overlap named" || bad "  refusal not explained"
	[ "$(grep -c 'ip link set usb0 down' "$log")" = 1 ] && ok "  up undone (link down once)" || bad "  up not undone"
	: > "$log"
	$run STATIC='192.168.42.10;reboot/24' "$0" up > /dev/null 2>&1 && bad "malformed STATIC accepted" || ok "malformed STATIC refused"
	$run STATIC=192.168.42.10/33 "$0" up > /dev/null 2>&1 && bad "STATIC /33 accepted" || ok "STATIC /33 refused"
	$run STATIC=300.1.1.1/24 "$0" up > /dev/null 2>&1 && bad "STATIC 300.x accepted" || ok "STATIC with an octet over 255 refused"
	rm -rf "$t"
}
# term_test_cases: a signal during `test` still runs (once) the end data check
term_test_cases() {
	local t log sig pid i n
	t=$(mktemp -d); log=$t/log; fake_env "$t"
	echo usb0 > "$t/out/iface"; printf 'ip=192.168.42.10\nmask=24\nrouter=192.168.42.129\n' > "$t/out/lease"
	local run="env PATH=$t/bin:$PATH SHIM_LOG=$log SYSNET=$t/net OUT=$t/out SLOW_PING=1 UPSTREAM=1 FAKE_ALPHA=DataSIM"
	local sigs="TERM HUP"
	# under nohup SIGHUP is ignored from the start and cannot be trapped
	if [ $(( 0x$(sed -n 's/^SigIgn:[[:space:]]*//p' /proc/$$/status) & 1 )) != 0 ]; then
		sigs=TERM; ok "HUP case skipped: SIGHUP is ignored in this run (nohup)"
	fi
	for sig in $sigs; do
		for flip in "" othersim; do
			: > "$log"; rm -f "$log.n" "$log.pinging"
			if [ -n "$flip" ]; then $run FLIP_ALPHA=$flip "$0" test > "$t/o" 2>&1 & else $run "$0" test > "$t/o" 2>&1 & fi
			pid=$!
			for i in $(seq 1 100); do [ -e "$log.pinging" ] && break; /bin/sleep 0.05; done
			kill -$sig $pid
			kill -$sig $pid 2>/dev/null || true	# second signal
			wait $pid 2>/dev/null && n=0 || n=$?
			[ "$n" != 0 ] && ok "$sig mid-test${flip:+ (data flips)}: exit $n" || bad "$sig mid-test: exit 0"
			[ "$(grep -c getprop "$log")" = 2 ] && ok "  end data check ran exactly once (after the first)" || bad "  end data check count $(grep -c getprop "$log")"
			if [ -n "$flip" ]; then
				grep -q 'mobile data check (after): REFUSED' "$t/o" && grep -q 'NOT SAFE' "$t/o" && ok "  bad end state reported" || bad "  bad end state not reported"
			else
				grep -q 'mobile data check (after): ok' "$t/o" && ok "  end state reported ok" || bad "  end state not reported"
			fi
		done
	done
	: > "$log"; rm -f "$log.n" "$log.pinging"
	$run SLOW_PING= "$0" test > "$t/o" 2>&1 || true
	[ "$(grep -c getprop "$log")" = 2 ] && ok "normal end: check not repeated by the trap" || bad "normal end: check ran $(grep -c getprop "$log") times"
	rm -rf "$t"
}
# find_cases: ambiguity and serial pinning on fake sysfs (no tools run)
find_cases() {
	local t out rc
	t=$(mktemp -d); fake_env "$t"
	out=$(SYSNET=$t/net find_if 2>&1) && [ "$out" = usb0 ] && ok "find_if: single match with the right serial" || bad "find_if: single match ($out)"
	out=$(SYSNET=$t/net USB_SERIAL=OTHER find_if 2>&1) && bad "find_if: wrong serial accepted" || { rc=$?; [ "$rc" = 2 ] && ok "find_if: wrong serial refused with exit 2" || bad "find_if: wrong serial exit $rc"; }
	mkdir -p "$t/usb/dev2/if0" "$t/net/usb1"
	echo 18d1 > "$t/usb/dev2/idVendor"; echo 4ee2 > "$t/usb/dev2/idProduct"; echo PIXEL123 > "$t/usb/dev2/serial"
	ln -s ../../usb/dev2/if0 "$t/net/usb1/device"
	out=$(SYSNET=$t/net find_if 2>&1) && bad "find_if: two matches accepted ($out)" || { rc=$?; [ "$rc" = 2 ] && ok "find_if: two VID/PID matches refused with exit 2" || bad "find_if: two matches exit $rc"; }
	case $out in *"2 interfaces"*) ok "find_if: message names the count" ;; *) bad "find_if: unclear message ($out)" ;; esac
	: > "$t/log"
	env PATH="$t/bin:$PATH" SHIM_LOG="$t/log" SYSNET="$t/net" OUT="$t/out" WAIT_S=1 "$0" up > /dev/null 2>&1 && rc=0 || rc=$?
	[ "$rc" = 2 ] && ! grep -q '^docker' "$t/log" && ok "up with two matches: exit 2, nothing driven" || bad "up with two matches: exit $rc or docker driven"
	echo 18d1 > "$t/usb/dev2/idVendor"; echo 0001 > "$t/usb/dev2/idProduct"
	out=$(SYSNET=$t/net find_if 2>&1) && [ "$out" = usb0 ] && ok "find_if: a Google device with another PID is not counted" || bad "find_if: other PID counted ($out)"
	rm -rf "$t"
}
# data_cases: `test` with UPSTREAM/IPERF_SERVER against a fake adb
data_cases() {
	local t log rc
	t=$(mktemp -d); log=$t/log; fake_env "$t"
	echo usb0 > "$t/out/iface"; printf 'ip=192.168.42.10\nmask=24\nrouter=192.168.42.129\n' > "$t/out/lease"
	printf '%s\n' 'NetworkAgentInfo{ ni{[type: MOBILE[LTE], state: DISCONNECTED/DISCONNECTED, reason: (unspecified), extra: (none), failover: false, available: true, roaming: false]} }' > "$t/dump.idle"
	printf '%s\n' 'NetworkAgentInfo{ ni{[type: MOBILE[LTE], state: CONNECTED/CONNECTED, reason: connected, extra: x, failover: false, available: true, roaming: false]} }' > "$t/dump.up"
	printf '%s\n' '1: lo: <LOOPBACK,UP> mtu 65536' '    inet 127.0.0.1/8 scope host lo' '2: rmnet_data0: <UP> mtu 1500' '    inet6 fe80::1/64 scope link' '3: wlan0: <UP> mtu 1500' '    inet 192.168.77.50/24 scope global wlan0' > "$t/addr.ok"
	printf '%s\n' '2: rmnet_data1@rmnet_ipa0: <UP> mtu 1500' '    inet6 fe80::1/64 scope link' '    inet6 2a02:1:2::3/64 scope global' > "$t/addr.v6"
	printf '%s\n' '2: rmnet_data2: <UP> mtu 1500' '    inet 10.1.2.3/30 scope global rmnet_data2' > "$t/addr.v4"
	local run="env PATH=$t/bin:$PATH SHIM_LOG=$log SYSNET=$t/net OUT=$t/out"
	tcase() { # name expect(0|1) env...
		local name=$1 want=$2; shift 2
		: > "$log"; rm -f "$log.n"
		$run FAKE_DUMPSYS=$t/dump.idle FAKE_IPADDR=$t/addr.ok "$@" "$0" test > "$t/o" 2>&1 && rc=0 || rc=$?
		if [ "$want" = 0 ]; then [ "$rc" = 0 ] && ok "$name" || bad "$name (exit $rc)"
		else
			[ "$rc" != 0 ] && ok "$name: exit $rc" || bad "$name: not refused"
		fi
	}
	tcase "UPSTREAM with DataSIM and data idle" 0 UPSTREAM=1 FAKE_ALPHA=DataSIM
	grep -q 'ping -c5 -I usb0 1.1.1.1' "$log" && ok "  upstream ping ran" || bad "  upstream ping did not run"
	[ "$(grep -c getprop "$log")" = 2 ] && ok "  checked before and after" || bad "  not checked twice"
	grep -q 'adb -s TESTUNIT01 ' "$log" && ok "  adb pinned to the serial" || bad "  adb not pinned"
	grep -q 'mobile data check (after): ok' "$t/o" && ok "  end state reported" || bad "  no end report"
	tcase "UPSTREAM with no SIM" 0 UPSTREAM=1 FAKE_ALPHA=
	tcase "UPSTREAM with othersim refused" 1 UPSTREAM=1 FAKE_ALPHA=othersim
	grep -q '1.1.1.1\|tcpdump' "$log" && bad "  traffic started despite refusal" || ok "  no traffic, no capture"
	tcase "IPERF_SERVER with othersim refused" 1 IPERF_SERVER=192.0.2.9 FAKE_ALPHA=othersim
	grep -q 'iperf3' "$log" && bad "  iperf ran" || ok "  no iperf"
	tcase "UPSTREAM with a connected MOBILE network refused" 1 UPSTREAM=1 FAKE_ALPHA=DataSIM FAKE_DUMPSYS=$t/dump.up
	tcase "UPSTREAM with an IPv6 rmnet address refused" 1 UPSTREAM=1 FAKE_ALPHA=DataSIM FAKE_IPADDR=$t/addr.v6
	tcase "UPSTREAM with an IPv4 rmnet address refused" 1 UPSTREAM=1 FAKE_ALPHA=DataSIM FAKE_IPADDR=$t/addr.v4
	tcase "UPSTREAM with adb failing refused" 1 UPSTREAM=1 FAKE_ALPHA=DataSIM ADB_FAIL=1
	grep -q '1.1.1.1' "$log" && bad "  traffic despite adb failure" || ok "  no traffic"
	tcase "data coming on during the test fails it" 1 UPSTREAM=1 FAKE_ALPHA=DataSIM FLIP_ALPHA=othersim
	grep -q 'mobile data check (after): REFUSED' "$t/o" && ok "  end state reported as bad" || bad "  end change not reported"
	tcase "gateway-only test needs no adb" 0 FAKE_ALPHA=othersim
	grep -q '^adb' "$log" && bad "  adb called without upstream traffic" || ok "  adb not called"
	rm -rf "$t"
}
# down_cases: the container is gone, `down` still flushes our interface only
down_cases() {
	local t log
	t=$(mktemp -d); log=$t/log; fake_env "$t"
	echo usb0 > "$t/out/iface"
	env PATH="$t/bin:$PATH" SHIM_LOG="$log" SYSNET="$t/net" OUT="$t/out" NO_CONTAINER=1 "$0" down > /dev/null 2>&1 && ok "down without container: exit 0" || bad "down without container failed"
	grep -q '^docker run .*ip addr flush dev usb0' "$log" && grep -q 'ip link set usb0 down' "$log" && ok "down without container: usb0 flushed and set down" || bad "down without container: no flush/down"
	if grep -v '^ip .*route show default$' "$log" | grep uplink0 > /dev/null; then bad "down: uplink0 touched"; else ok "down: uplink0 untouched"; fi
	[ ! -e "$t/out/iface" ] && ok "down: state file removed" || bad "down: state left"
	: > "$log"; echo usb0 > "$t/out/iface"
	env PATH="$t/bin:$PATH" SHIM_LOG="$log" SYSNET="$t/net" OUT="$t/out" NO_CONTAINER=1 UPLINK6=usb0 "$0" down > /dev/null 2>&1
	grep -q 'ip link set' "$log" && bad "down touched an IPv6-default-route interface" || ok "down skips an interface with the IPv6 default route"
	rm -rf "$t"
}
# overlap_cases: udhcpc-addr-only.sh with a fake `ip`
overlap_cases() {
	local t log rc
	t=$(mktemp -d); log=$t/log; mkdir -p "$t/bin"
	cat > "$t/bin/ip" <<'E'
#!/bin/sh
echo "ip $*" >> "$SHIM_LOG"
[ "$*" != "-4 route show" ] || printf '%s\n' "$FAKE_ROUTES"
exit 0
E
	chmod +x "$t/bin/ip"
	ocase() { # name expect(ok|refuse) routes
		: > "$log"; rm -f "$t/lease"
		env PATH="$t/bin:$PATH" SHIM_LOG="$log" LEASE_FILE="$t/lease" FAKE_ROUTES="$3" interface=usb0 ip=${OFFER:-192.168.42.10} mask=${MASK:-24} router=192.168.42.129 sh "$HERE/udhcpc-addr-only.sh" bound > /dev/null 2>&1 && rc=0 || rc=$?
		if [ "$2" = ok ]; then
			grep -q 'ip addr add' "$log" && [ -s "$t/lease" ] && ok "$1" || bad "$1: not applied"
		else
			! grep -q 'ip addr add' "$log" && [ ! -e "$t/lease" ] && ok "$1" || bad "$1: applied despite overlap"
		fi
	}
	local lan='default via 192.168.77.1 dev eth0
192.168.77.0/24 dev eth0 proto kernel scope link src 192.168.77.5
172.17.0.0/16 dev docker0 proto kernel scope link src 172.17.0.1'
	ocase "no overlap with LAN and docker: address set" ok "$lan"
	ocase "same /24 as the host LAN refused" refuse "$lan
192.168.42.0/24 dev eth1 proto kernel scope link"
	ocase "wider host route (/16) containing the offer refused" refuse "$lan
192.168.0.0/16 dev br0 scope link"
	ocase "host /32 inside the offered subnet refused" refuse "$lan
192.168.42.77 dev tun0 scope link"
	ocase "route on the phone's own interface ignored" ok "$lan
192.168.42.0/24 dev usb0 proto kernel scope link"
	MASK=16 ocase "offered /16 covering a host /24 refused" refuse "192.168.77.0/24 dev eth0 scope link"
	OFFER=10.1.2.3 MASK=30 ocase "adjacent non-overlapping subnet ok" ok "10.1.2.4/30 dev eth0 scope link"
	rm -rf "$t"
}
selftest() {
	local fail=0 t f=selftest-fake0
	ok() { echo "ok:   $1"; }
	bad() { echo "FAIL: $1"; fail=1; }
	for t in docker ip; do
		if command -v $t > /dev/null 2>&1; then ok "tool $t"; else bad "tool $t missing"; fi
	done
	if command -v docker > /dev/null 2>&1; then
		if docker image inspect $IMG > /dev/null 2>&1; then ok "image $IMG exists"
		elif [ -f "$HERE/Dockerfile" ]; then ok "image $IMG not built, Dockerfile present (up builds it)"
		else bad "image $IMG missing and no Dockerfile in $HERE"; fi
	fi
	if [ -f "$HERE/udhcpc-addr-only.sh" ] && sh -n "$HERE/udhcpc-addr-only.sh" 2>/dev/null; then ok "helper udhcpc-addr-only.sh parses"; else bad "helper udhcpc-addr-only.sh missing or syntax error"; fi
	(nm_check $f connected 2>/dev/null) && bad "NetworkManager-managed iface not refused" || ok "refuses a NetworkManager-managed iface"
	(nm_check $f unmanaged 2>/dev/null) && ok "unmanaged iface allowed" || bad "wrongly refused unmanaged iface"
	(nm_check $f "" 2>/dev/null) && ok "unknown iface allowed" || bad "wrongly refused unknown iface"
	(nm_guard $f) 2>/dev/null && ok "nm_guard passes for the fake iface" || bad "nm_guard refuses the fake iface"
	# a fake sysfs-less lookup: no vendor 'ffff' device exists, so wait must fail at once
	(USB_VID=ffff WAIT_S=0 "$0" wait) > /dev/null 2>&1 && bad "wait found a device with vendor ffff" || ok "wait with WAIT_S=0 and an absent vendor: exit 1"
	"$0" > /dev/null 2>&1 && bad "no argument accepted" || ok "no argument: usage, exit 1"
	"$0" bogus > /dev/null 2>&1 && bad "unknown subcommand accepted" || ok "unknown subcommand: exit 1"
	interrupted_cases
	static_cases
	term_test_cases
	find_cases
	data_cases
	down_cases
	overlap_cases
	if [ "$fail" = 0 ]; then echo "selftest: all checks passed"; else echo "selftest: FAILED"; fi
	return $fail
}
# value of key $1 in the key=value lease file (no shell evaluation)
lease_get() { sed -n "s/^$1=//p" "$OUT/lease" 2>/dev/null | head -1 | tr -cd '0-9a-zA-Z.:/ ,-'; }
need_if() { [ -s "$STATE" ] || { echo "no interface recorded: run '$0 up' first" >&2; exit 1; }; cat "$STATE"; }
dx() { docker exec "$NAME" "$@"; }
ensure_image() { docker image inspect $IMG > /dev/null 2>&1 || docker build -q -t $IMG "$HERE" > /dev/null; }
start_container() {
	ensure_image
	docker rm -f $NAME > /dev/null 2>&1 || true
	docker run -d --name $NAME --net=host --cap-add=NET_ADMIN --cap-add=NET_RAW \
		-v "$HERE/udhcpc-addr-only.sh":/udhcpc.sh:ro -v "$OUT":/out $IMG sleep infinity > /dev/null
}

# do_down: release the lease, flush, link down (only on the interface we
# brought up, and never on the uplink), remove the container, restore the NM
# state. Idempotent: a second run finds nothing to do.
do_down() {
	local IF nm0 rc=0
	if [ -s "$STATE" ]; then
		IF=$(cat "$STATE")
		if defroute | grep -w -- "dev $IF" >/dev/null; then
			echo "not touching $IF: it carries the host's default route" >&2
		elif [ -e "$SYSNET/$IF" ] && { [ "$(find_if || true)" = "$IF" ]; }; then
			if docker inspect $NAME > /dev/null 2>&1; then
				dx udhcpc -i "$IF" -R -n -q -f -s /udhcpc.sh 2>/dev/null || true
				dx ip addr flush dev "$IF" || true
				dx ip link set "$IF" down || true
			else
				# the container is gone: no sudo, so a throwaway one does the same
				echo "container $NAME is gone; flushing $IF with a throwaway container" >&2
				ensure_image
				docker run --rm --net=host --cap-add=NET_ADMIN $IMG sh -c "ip addr flush dev $IF; ip link set $IF down" || rc=1
			fi
		fi
		nm0=$(cat "$OUT/nm.before" 2>/dev/null || true)
		if [ "$nm0" = unmanaged ]; then
			case $(nm_state "$IF") in ""|unmanaged|unavailable) ;; *) nmcli dev set "$IF" managed no || true ;; esac
		fi
	fi
	docker rm -f $NAME > /dev/null 2>&1 || true
	rm -f "$STATE" "$OUT/route.before" "$OUT/nm.before"
	[ "$rc" = 0 ] || echo "WARNING: could not flush/down $IF; check it by hand" >&2
	return 0
}
armed=0
cleaned=0
guard_pending=0	# `test` with traffic passed its first data check: the end check is owed
# the single trap (also runs the end mobile data check if `test` was cut short): runs once, ignores further signals, keeps the exit code
cleanup() {
	local rc=$?
	trap '' INT TERM HUP
	[ "$cleaned" = 1 ] && exit $rc
	cleaned=1
	if [ "$guard_pending" = 1 ]; then
		# interrupted (or failed) between the checks: still look at the
		# phone, bounded (3 adb calls of at most 10s) and reported
		guard_pending=0; ADB_T=10
		data_guard after || { echo "MOBILE DATA STATE IS NOT SAFE AFTER THE TEST: check the phone" >&2; [ "$rc" != 0 ] || rc=1; }
	fi
	if [ "$armed" = 1 ]; then armed=0; do_down; fi
	exit $rc
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

case ${1:-} in
wait)
	for _ in $(seq 1 "$WAIT_S"); do
		rc=0; find_if || rc=$?
		[ "$rc" != 0 ] || exit 0
		[ "$rc" != 2 ] || exit 2
		sleep 1
	done
	echo "no USB network interface from ${USB_VID}${USB_SERIAL:+/$USB_SERIAL} after ${WAIT_S}s" >&2
	exit 1 ;;
up)
	IF=$(WAIT_S=${WAIT_S} "$0" wait)
	uplink_guard "$IF"
	nm_guard "$IF"
	mkout; echo "$IF" > "$STATE"; nm_state "$IF" > "$OUT/nm.before"
	armed=1	# from here a failure or signal does what down does (disarmed on success)
	rm -f "$OUT/lease"; defroute > "$OUT/route.before"
	start_container
	dx ip link set "$IF" up
	if [ -n "${STATIC:-}" ]; then
		# no DHCP server on the phone (raw gadget test, or NCM, which the
		# tethering stack doesn't serve): STATIC=192.168.42.10/24, the
		# phone's side set by hand, GW=<its address>
		# Same script as DHCP, so the same host-subnet overlap check
		# applies (it refuses, exits 1 and the cleanup undoes `up`).
		static_check "$STATIC" || exit 1
		dx env interface="$IF" ip="${STATIC%/*}" mask="${STATIC#*/}" router="${GW:-}" dns= sh /udhcpc.sh bound
	else
		# -n: fail rather than background; -q: leave after the lease
		dx udhcpc -i "$IF" -n -q -f -s /udhcpc.sh -t 8 -T 2
	fi
	[ -s "$OUT/lease" ] || { echo "no lease recorded (the offered subnet overlapped a host subnet, or DHCP gave nothing); undoing" >&2; exit 1; }
	dx ip -br addr show dev "$IF"
	cat "$OUT/lease"
	if [ "$(defroute)" != "$(cat "$OUT/route.before")" ]; then
		echo "WARNING: the host's default route changed after 'up'; run '$0 down' and check NetworkManager" >&2
		exit 2	# still armed: the cleanup undoes what up did
	fi
	armed=0 ;;
test)
	IF=$(need_if)
	traffic=0; [ -z "${UPSTREAM:-}${IPERF_SERVER:-}" ] || traffic=1
	[ "$traffic" = 0 ] || data_guard before || exit 1
	[ "$traffic" = 0 ] || guard_pending=1
	ip=$(lease_get ip); router=$(lease_get router)
	GW=${GW:-${router:-192.168.42.129}}
	dx sh -c "tcpdump -ni $IF -w /out/tether.pcap icmp or port 67 or port 68 > /out/tcpdump.log 2>&1 & echo \$! > /out/tcpdump.pid"
	sleep 1
	rc=0
	dx ping -c5 -I "$IF" "$GW" || rc=1
	[ -z "${UPSTREAM:-}" ] || dx ping -c5 -I "$IF" 1.1.1.1 || rc=1
	[ -z "${IPERF_SERVER:-}" ] || dx iperf3 -c "$IPERF_SERVER" -B "$ip" -t 10 || rc=1
	dx sh -c 'kill $(cat /out/tcpdump.pid)' || true
	if [ "$traffic" = 1 ]; then
		data_guard after || { echo "MOBILE DATA STATE IS NOT SAFE AFTER THE TEST: check the phone" >&2; rc=1; }
		guard_pending=0
	fi
	echo "capture: $OUT/tether.pcap"
	exit $rc ;;
down)
	do_down
	echo "down" ;;
selftest) selftest ;;
*)
	echo "usage: $0 wait|up|test|down|selftest" >&2; exit 1 ;;
esac
