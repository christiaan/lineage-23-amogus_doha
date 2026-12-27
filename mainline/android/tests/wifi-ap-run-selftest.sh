#!/bin/bash
# Host selftest of wifi-ap/run-ap.sh, wifi-ap/start.sh and mainline/acm-capture.sh
# (doha_android#87, backlog 523). SAFETY: docker, ip, dnsmasq, hostapd and
# sleep are stubs first on PATH that only log into a temp dir; no container
# is run, no interface is touched, no card or serial port is needed. The
# fake serial port is a plain file (acm-capture.sh's DOHA_ACM override).
# wifi-ap/p2p-action.sh is covered by wifi-helpers-selftest.sh; p2p-start.sh
# writes a fixed /tmp/p2p.conf and starts wpa_supplicant, so it is only
# syntax-checked here (sh -n).
# Run: bash mainline/android/tests/wifi-ap-run-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
ap=$here/../wifi-ap/run-ap.sh start=$here/../wifi-ap/start.sh p2ps=$here/../wifi-ap/p2p-start.sh acm=$here/../../acm-capture.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
mkdir "$t/bin" "$t/tmp"; mkdir -p "$t/sysnet/fake0/wireless" "$t/sysnet/wlp11s0/wireless"   # run-ap.sh checks the card in /sys/class/net
cat > "$t/bin/docker" <<'D'
#!/bin/sh
echo "docker $*" >> "$T/cmd.log"
case $1 in
image) [ -z "$FAKE_NO_IMAGE" ] || exit 1 ;;
logs) [ -n "$FAKE_NO_AP" ] || echo "wlan: AP-ENABLED" ;;
run) # keep what run-ap.sh put in the config dir (it is not removed)
	for a in "$@"; do case $a in *:/cfg:ro) d=${a%:/cfg:ro}; rm -rf "$T/cfg"; cp -r "$d" "$T/cfg" ;; esac; done
	[ -z "$FAKE_ACM_DATA" ] || printf 'line1\nline2\n' ;;
esac
exit 0
D
printf '#!/bin/sh\n:\n' > "$t/bin/sleep"
for c in ip dnsmasq; do printf '#!/bin/sh\necho "%s $*" >> "$T/cmd.log"\n' $c > "$t/bin/$c"; done
printf '#!/bin/sh\necho "hostapd $*" >> "$T/cmd.log"\n' > "$t/bin/hostapd"
chmod +x "$t/bin"/*
cl() { ( T=$t TMPDIR=$t/tmp DOHA_SYS_NET=$t/sysnet PATH=$t/bin:$PATH "$@" ) > "$t/out" 2>&1; }
: > "$t/cmd.log"

echo "== run-ap.sh"
cl env IFACE=fake0 bash "$ap" start; rc=$?
doha_expect start_rc_msg "$rc $(cat "$t/out")" "0 AP up on fake0 (ht20.conf)"
doha_expect start_iface_in_conf "$(grep '^interface=' "$t/cfg/ht20.conf")" "interface=fake0"
doha_expect start_conf_rest_same "$(diff <(sed '/^interface=/d' "$here/../wifi-ap/ht20.conf") <(sed '/^interface=/d' "$t/cfg/ht20.conf") && echo same)" same
doha_expect start_iface_in_script "$(grep -c wlp11s0 "$t/cfg/start.sh") $(grep -c fake0 "$t/cfg/start.sh")" "0 2"
doha_expect start_script_exec "$([ -x "$t/cfg/start.sh" ] && echo x)" x
doha_expect start_docker_run "$(grep '^docker run' "$t/cmd.log" | sed "s|$t/tmp/[^:]*:|<cfg>:|")" "docker run -d --name doha-ap --net=host --cap-add=NET_ADMIN --cap-add=NET_RAW -v <cfg>:/cfg:ro doha-wifi-ap:1 /cfg/start.sh ht20.conf"
doha_expect start_no_build_when_image "$(grep -c '^docker build' "$t/cmd.log")" 0
doha_expect start_old_container_removed "$(grep -c '^docker rm -f doha-ap' "$t/cmd.log")" 1
doha_expect start_temp_under_TMPDIR "$(ls "$t/tmp" | wc -l)" 1
: > "$t/cmd.log"; cl env IFACE=fake0 FAKE_NO_IMAGE=1 bash "$ap" start wpa2.conf; rc=$?
doha_expect start_builds_image "$rc $(grep '^docker build' "$t/cmd.log" | cut -c1-33) $(ls "$t/cfg" | tr '\n' ' ')" "0 docker build -q -t doha-wifi-ap:1 start.sh wpa2.conf "
cl env IFACE=fake0 FAKE_NO_AP=1 bash "$ap" start; doha_expect start_no_ap "$? $(grep -c 'AP did not come up' "$t/out")" "1 1"
cl env IFACE=fake0 bash "$ap" start nosuch.conf; doha_expect start_missing_config_refused "$?" 1
cl env IFACE=fake0 bash "$ap" stop; rc=$?
doha_expect stop_rc "$rc $(cat "$t/out")" "0 fake0 back to managed, no address"
doha_expect stop_cmd "$(grep '^docker run --rm' "$t/cmd.log" | tail -1)" "docker run --rm --net=host --cap-add=NET_ADMIN doha-wifi-ap:1 sh -c ip addr flush dev fake0; ip link set fake0 down; iw dev fake0 set type managed; ip link set fake0 up"
cl bash "$ap"; doha_expect usage_noarg "$? $(grep -c '^usage' "$t/out")" "1 1"
cl bash "$ap" bogus; doha_expect usage_bogus "$?" 1
: > "$t/cmd.log"; cl bash "$ap" stop; doha_expect stop_default_iface "$(grep -c 'dev wlp11s0 set\|iw dev wlp11s0' "$t/cmd.log")" 1

echo "== iface-guard.sh (guard_iface against a fake SYSNET and an ip shim)"
# gcase <name> <expect rc> <IFACE> [ENV=...]: ip prints $FAKE_V4/$FAKE_V6 (printf %b), or fails with FAKE_RC
mkdir -p "$t/gs/wlan0/wireless" "$t/gs/wl-an.5/wireless" "$t/gs/eth0" "$t/gs/br0" "$t/gs/wlb/wireless" "$t/gs/wlu/wireless" "$t/gs/wlu/upper_wlu.5"
ln -s ../br0 "$t/gs/wlb/master"
printf '#!/bin/sh\n[ -z "$FAKE_RC" ] || { echo "$FAKE_ERR"; exit "$FAKE_RC"; }\ncase "$*" in "-4 route show dev"*) printf %%b "$FAKE_V4";; "-6 route show dev"*) printf %%b "$FAKE_V6";; esac\n' > "$t/bin/gip"
chmod +x "$t/bin/gip"; mkdir "$t/gbin"; cp "$t/bin/gip" "$t/gbin/ip"
gcase() { local n=$1 want=$2 i=$3; shift 3
	env PATH="${GP:-$t/gbin:$PATH}" "$@" "$BASH" -c 'refuse() { echo "REFUSED: $*"; exit 1; }; SYSNET=$1 IFACE=$2 GUARD_OWN4=${GUARD_OWN4-}; . "$3"; guard_iface' _ "$t/gs" "$i" "$here/../wifi-ap/iface-guard.sh" > "$t/gout" 2>&1; doha_expect "guard_$n" "$?" "$want"; }
gcase ok_no_routes 0 wlan0
gcase ok_dot_dash_name 0 wl-an.5
gcase ok_linklocal_only 0 wlan0 FAKE_V4='169.254.0.0/16 dev wlan0 scope link\n' FAKE_V6='fe80::/64 proto kernel\nff00::/8\n'
gcase ok_own4 0 wlan0 GUARD_OWN4='192\.168\.190\.' FAKE_V4='192.168.190.0/24 dev wlan0\n'
gcase own4_other_subnet 1 wlan0 GUARD_OWN4='192\.168\.190\.' FAKE_V4='192.168.77.0/24 dev wlan0\n'
gcase own4_pipe_literal 1 wlan0 GUARD_OWN4='x|10\.' FAKE_V4='10.0.0.0/24 dev wlan0\n'
gcase v4_default 1 wlan0 FAKE_V4='default via 192.0.2.1 proto dhcp metric 600\n'
gcase v6_default 1 wlan0 FAKE_V6='default via fe80::1 metric 1024\n'
gcase v6_global 1 wlan0 FAKE_V6='2001:db8::/64 proto kernel\nfe80::/64 proto kernel\n'
gcase multipath 1 wlan0 FAKE_V4='10.1.0.0/16 proto static\n\tnexthop via 192.0.2.1 dev wlan0\n'
gcase ip_fails 1 wlan0 FAKE_RC=2 FAKE_ERR=boom
mkdir "$t/nobin"; for c in grep head; do ln -s "$(command -v $c)" "$t/nobin/$c"; done
GP=$t/nobin gcase ip_missing 1 wlan0
gcase name_glob 1 'wl*'
gcase name_space 1 'wlan0 x'
gcase name_empty 1 ''
gcase name_dotdot 1 ..
gcase name_too_long 1 abcdefghijklmnop
gcase not_wireless 1 eth0
gcase missing 1 nosuch0
gcase bridge_port 1 wlb
gcase vlan_on_card 1 wlu

echo "== start.sh (inside the container)"
: > "$t/cmd.log"; cl sh "$start" ht20.conf; rc=$?
doha_expect start_sh_calls "$rc $(tr '\n' ';' < "$t/cmd.log")" "0 ip addr flush dev wlp11s0;ip addr add 192.168.190.1/24 dev wlp11s0;dnsmasq --interface=wlp11s0 --bind-interfaces --dhcp-range=192.168.190.10,192.168.190.50,1h --no-resolv --no-hosts --log-dhcp --pid-file=/run/dnsmasq.pid;hostapd -d /cfg/ht20.conf;"

echo "== p2p-start.sh, udhcpc-addr-only.sh"
sh -n "$p2ps" && doha_pass p2p_start_parses || doha_fail p2p_start_parses
u=$here/../wifi-ap/udhcpc-addr-only.sh
: > "$t/cmd.log"; ( T=$t PATH=$t/bin:$PATH interface=fake0 ip=192.0.2.5 mask=24 router=192.0.2.1 dns=192.0.2.1 LEASE_FILE=$t/lease sh "$u" bound ) > /dev/null 2>&1
doha_expect udhcpc_bound "$(tr '\n' ';' < "$t/cmd.log") $(tr '\n' ' ' < "$t/lease")" "ip -4 route show;ip addr flush dev fake0;ip addr add 192.0.2.5/24 dev fake0; ip=192.0.2.5 mask=24 router=192.0.2.1 dns=192.0.2.1 "
: > "$t/cmd.log"; ( T=$t PATH=$t/bin:$PATH interface=fake0 sh "$u" deconfig ) > /dev/null 2>&1
doha_expect udhcpc_deconfig "$(tr '\n' ';' < "$t/cmd.log")" "ip addr flush dev fake0;ip link set fake0 up;"

echo "== acm-capture.sh"
: > "$t/cmd.log"; : > "$t/ttyACM"
cl env DOHA_ACM=$t/ttyACM FAKE_ACM_DATA=1 bash "$acm" "$t/cap.txt" 7; rc=$?
doha_expect acm_rc_capture "$rc $(tr '\n' ' ' < "$t/cap.txt") $(cat "$t/out")" "0 line1 line2  capture ended (2 lines)"
doha_expect acm_docker "$(sed "s|$t|T|g" "$t/cmd.log")" "docker run --rm --device T/ttyACM debian:stable-slim sh -c stty -F \"\$1\" raw -echo 2>/dev/null; cat \"\$1\" sh T/ttyACM"
cl env DOHA_ACM=$t/missing bash "$acm" "$t/cap2.txt"; rc=$?
doha_expect acm_missing_port "$rc $(sed "s|$t|T|" "$t/cap2.txt")" "1 no T/missing after 120 s"
doha_expect acm_default_port "$(grep -c 'DOHA_ACM:-/dev/ttyACM0' "$acm")" 1
doha_summary "wifi-ap run selftest"
