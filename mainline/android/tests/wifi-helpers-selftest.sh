#!/bin/bash
# Host selftest of usb-tether/udhcpc-addr-only.sh, wifi-ap/udhcpc-addr-only.sh
# and wifi-ap/p2p-action.sh (doha_android#87/#254/#255, backlog 512).
# wifi-ap/udhcpc-addr-only.sh is a symlink to usb-tether's (one source of
# truth, #255); both paths run the same cases, and a case fails if they ever
# stop being the same file. SAFETY: ip, dnsmasq and udhcpc stubs log to a temp dir
# and come first on PATH; pid, tmp and cfg dirs are fakes (DOHA_RUN, DOHA_TMP,
# DOHA_CFG); the only real signal goes to a sleep started here.
# Run: bash mainline/android/tests/wifi-helpers-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
addr1=$here/../usb-tether/udhcpc-addr-only.sh addr2=$here/../wifi-ap/udhcpc-addr-only.sh
p2p=$here/../wifi-ap/p2p-action.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"; kill $pids 2>/dev/null' EXIT
mkdir "$t/bin" "$t/run" "$t/tmp" "$t/cfg"
for c in ip dnsmasq udhcpc; do
	printf '#!/bin/sh\n[ "%s" = ip ] && [ "$1 $2" = "-4 route" ] && exit 0\necho "%s $*" >> "$T/cmd.log"\n[ "%s" = ip ] && [ "$1 $2" = "addr show" ] && echo "    inet 192.168.49.7/24 scope global"\n[ "%s" = udhcpc ] && env | grep -q "^LEASE_FILE=" && echo "LEASE_FILE=$LEASE_FILE" >> "$T/cmd.log"\nexit 0\n' $c $c $c $c > "$t/bin/$c"
done
chmod +x "$t/bin"/*
pids=
echo "== udhcpc-addr-only.sh (both copies)"
doha_expect addr_copies_identical "$(cmp -s "$addr1" "$addr2" && echo same || echo differ)" same
for a in "$addr1" "$addr2"; do
	n=$(basename "$(dirname "$a")")
	run() { rm -f "$t/cmd.log" "$t/lease"; ( T=$t PATH=$t/bin:$PATH LEASE_FILE=$t/lease "$@"; exit $? ) > /dev/null 2>&1; }
	run env interface=usb0 sh "$a" deconfig; rc=$?
	doha_expect "$n/deconfig" "$rc $(tr '\n' ';' < "$t/cmd.log")" "0 ip addr flush dev usb0;ip link set usb0 up;"
	doha_expect "$n/deconfig_no_lease" "$([ -e "$t/lease" ] && echo wrote || echo none)" none
	run env interface=wlan1 ip=10.1.2.3 mask=28 router=10.1.2.1 dns="10.1.2.1 9.9.9.9" sh "$a" bound; rc=$?
	doha_expect "$n/bound" "$rc $(tr '\n' ';' < "$t/cmd.log")" "0 ip addr flush dev wlan1;ip addr add 10.1.2.3/28 dev wlan1;"
	doha_expect "$n/bound_lease" "$(tr '\n' ';' < "$t/lease")" "ip=10.1.2.3;mask=28;router=10.1.2.1;dns=10.1.2.1 9.9.9.9;"
	run env interface=usb0 ip=10.0.0.9 router=10.0.0.1 sh "$a" renew
	doha_expect "$n/renew_default_mask" "$(grep 'addr add' "$t/cmd.log")|$(grep mask "$t/lease")" "ip addr add 10.0.0.9/24 dev usb0|mask=24"
	doha_expect "$n/no_route_no_dns_files" "$(grep -c 'route\|resolv' "$t/cmd.log")" 0
	run env interface=usb0 sh "$a" leasefail; rc=$?
	doha_expect "$n/other_event_noop" "$rc $([ -e "$t/cmd.log" ] && echo ran || echo none)" "0 none"
	run env interface=usb0 sh "$a"; doha_expect "$n/no_event_noop" "$?$([ -e "$t/cmd.log" ] && echo ran)" 0
	# default lease path is /out/lease: unwritable on the host, but only the lease write may fail
	doha_expect "$n/default_lease_path" "$(grep -c 'LEASE_FILE:-/out/lease' "$a")" 1
done

echo "== p2p-action.sh"
cl() { rm -f "$t/cmd.log" "$t/out"; ( T=$t PATH=$t/bin:$PATH DOHA_RUN=$t/run DOHA_TMP=$t/tmp DOHA_CFG=$t/cfg "$@"; exit $? ) > "$t/out" 2>&1; }
cl sh "$p2p" wlan0 P2P-GROUP-STARTED p2p-wlan0-0 GO; rc=$?
doha_expect go_rc_out "$rc $(head -1 "$t/out")" "0 group p2p-wlan0-0 role GO"
doha_expect go_ip "$(grep '^ip addr' "$t/cmd.log" | tr '\n' ';')" "ip addr flush dev p2p-wlan0-0;ip addr add 192.168.49.1/24 dev p2p-wlan0-0;"
doha_expect go_dnsmasq "$(grep '^dnsmasq' "$t/cmd.log")" "dnsmasq --interface=p2p-wlan0-0 --bind-interfaces --dhcp-range=192.168.49.10,192.168.49.50,1h --no-resolv --no-hosts --log-dhcp --log-facility=$t/tmp/dnsmasq.log --pid-file=$t/run/dnsmasq-p2p.pid"
doha_expect go_no_udhcpc "$(grep -c udhcpc "$t/cmd.log")" 0
doha_expect go_ignores_client_mode "$(cl env MODE=client sh "$p2p" wlan0 P2P-GROUP-STARTED p2p-wlan0-0 GO; grep -c udhcpc "$t/cmd.log")" 0
# client role without MODE=client: nothing runs
cl sh "$p2p" wlan0 P2P-GROUP-STARTED p2p-wlan0-0 client
doha_expect client_default_nothing "$(cat "$t/out")|$([ -e "$t/cmd.log" ] && echo ran || echo none)" "group p2p-wlan0-0 role client|none"
cl env MODE=client sh "$p2p" wlan0 P2P-GROUP-STARTED p2p-wlan0-0 client
doha_expect client_udhcpc "$(grep '^udhcpc' "$t/cmd.log" | head -1)" "udhcpc -i p2p-wlan0-0 -p $t/run/udhcpc-p2p.pid -t 10 -n -q -s $t/cfg/udhcpc-addr-only.sh"
doha_expect client_lease_file_devnull "$(grep -c '^LEASE_FILE=/dev/null' "$t/cmd.log")" 1
doha_expect client_shows_addr "$(tail -1 "$t/out")" "    inet 192.168.49.7/24 scope global"
doha_expect client_no_dnsmasq "$(grep -c '^dnsmasq' "$t/cmd.log")" 0
# udhcpc failing does not fail the action (|| true)
printf '#!/bin/sh\nexit 1\n' > "$t/bin/udhcpc"
cl env MODE=client sh "$p2p" wlan0 P2P-GROUP-STARTED p2p-wlan0-0 client; doha_expect client_udhcpc_fails_ok "$?" 0
# removal: kills the pids in the files, removes the dnsmasq pid file, tolerates absent ones
sleep 100 & d=$!; sleep 100 & u=$!; pids="$d $u"
echo $d > "$t/run/dnsmasq-p2p.pid"; echo $u > "$t/run/udhcpc-p2p.pid"
cl sh "$p2p" wlan0 P2P-GROUP-REMOVED; rc=$?; wait $d $u 2>/dev/null
doha_expect removed_rc_out "$rc $(cat "$t/out")" "0 group removed"
doha_expect removed_kills "$(kill -0 $d 2>/dev/null && echo alive || echo dead)$(kill -0 $u 2>/dev/null && echo alive || echo dead)" deaddead
doha_expect removed_dnsmasq_pidfile "$([ -e "$t/run/dnsmasq-p2p.pid" ] && echo kept || echo gone)" gone
doha_expect removed_udhcpc_pidfile_removed "$([ -e "$t/run/udhcpc-p2p.pid" ] && echo kept || echo gone)" gone
rm -f "$t/run"/*; cl sh "$p2p" wlan0 P2P-GROUP-REMOVED; doha_expect removed_no_pidfiles "$? $(cat "$t/out")" "0 group removed"
# a stale pid file for a dead pid: kill fails quietly
echo 999999 > "$t/run/dnsmasq-p2p.pid"; cl sh "$p2p" wlan0 P2P-GROUP-REMOVED; doha_expect removed_stale_pid "$?" 0
cl sh "$p2p" wlan0 AP-STA-CONNECTED aa; doha_expect other_event_noop "$?$(cat "$t/out")$([ -e "$t/cmd.log" ] && echo ran)" 0
doha_expect p2p_defaults "$(grep -c 'DOHA_RUN:-/run\|DOHA_TMP:-/tmp\|DOHA_CFG:-/cfg' "$p2p")" 6
# only $1 or p2p-$1-* may be flushed (the name comes from the event)
for g in enp3s0 wlan1 p2p-wlan1-0 "p2p-wlan0"; do
	cl sh "$p2p" wlan0 P2P-GROUP-STARTED "$g" GO; doha_expect "refuse_$g" "$([ -e "$t/cmd.log" ] && echo ran || echo none)|$(grep -c '^refusing' "$t/out")" "none|1"
done
cl sh "$p2p" wlan0 P2P-GROUP-STARTED wlan0 GO; doha_expect accept_same_iface "$(grep -c '^ip addr flush dev wlan0$' "$t/cmd.log")" 1
# udhcpc pid file is removed after the one-shot run and after group removal
echo 1 > "$t/run/udhcpc-p2p.pid"; cl env MODE=client sh "$p2p" wlan0 P2P-GROUP-STARTED p2p-wlan0-0 client
doha_expect udhcpc_pidfile_removed "$([ -e "$t/run/udhcpc-p2p.pid" ] && echo left || echo gone)" gone
echo 999999 > "$t/run/udhcpc-p2p.pid"; cl sh "$p2p" wlan0 P2P-GROUP-REMOVED
doha_expect udhcpc_pidfile_removed_on_group_removed "$([ -e "$t/run/udhcpc-p2p.pid" ] && echo left || echo gone)" gone
doha_summary "wifi helpers selftest"
