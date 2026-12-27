#!/bin/bash
# USB gadget / tethering state check for the mainline Android image
# (doha_android#254, backlog 153). READ-ONLY on the phone: it never calls
# `svc usb setFunctions` and never writes configfs (adb rides on the same
# gadget and would drop). Every adb shell command goes through ro_sh, which
# refuses those. Written at the desk, NOT yet run on the phone: the
# `dumpsys tethering` parsing is tolerant guesswork until a real dump is seen
# (the raw dump is saved in the log dir to fix it then). Drives only the test
# unit (doha_guard).
#
# Usage: usb-mode-check.sh run <runname>   (logs: ~/doha/mainline/logs/<runname>/)
#        usb-mode-check.sh selftest        (fake adb, no phone)
# Needs root adb for configfs (run `adb root` first; this script does NOT
# call it: restarting adbd is not "read-only"). Without root, or with an
# unreadable/empty configfs or UDC, the verdict is INCONCLUSIVE (rc 3), never
# derived from `svc usb getFunctions` alone. rc: 0 pass, 1 fail, 2 usage or
# refused, 3 inconclusive.
#
# How to get a tethered interface (Android 17 source, desk-read, #254):
#  - There is NO shell command that starts USB tethering: no `cmd tethering`,
#    `cmd connectivity` or `svc` subcommand (TetheringService has no
#    ShellCommand). Shell (uid 2000) does hold TETHER_PRIVILEGED and
#    NETWORK_SETTINGS, but only an app calling TetheringManager.startTethering
#    can use them: needs the Settings toggle (`am start -a
#    android.settings.TETHER_SETTINGS`, then an owner tap). That toggle uses
#    RNDIS (config_tether_usb_functions=0; keep it), netdev usb0/rndis0.
#  - A bare `svc usb setFunctions ncm` still reaches Tethering: the
#    ACTION_USB_STATE broadcast with ncm=true calls enableUsbIpServing without
#    startTethering (Tethering.java enableUsbIpServing). With the ncm%d ifname
#    and config_tether_ncm_regexs `ncm\d` (overlay-tethering), ncm0 gets a
#    local-only NCM IpServer with a DHCP server. With ifname usb0 the iface type
#    (USB) != the requested type (NCM): "could not enable IpServer", nobody
#    answers DHCP (what p1222d saw).
#
# Items (PASS / FAIL / SKIP), then a VERDICT line:
#  udc          /sys/class/udc has a controller (and what g1/UDC is bound to)
#  functions    g1/functions/* and which are linked into configs/b.1
#  ifname       each ncm.*/rndis.* ifname. NCM: `ncm<N>` (digits only, the
#               ncm%d fix) PASS; `ncm%d` (template) and `(unnamed net_device)`
#               = not bound to a netdev: PASS while the function is not linked
#               into b.1, FAIL when it is linked (the active function has no
#               netdev: the state p1222e saw). RNDIS: `usb<N>` or `rndis<N>`.
#               Any other name (wlan0, ncm0x) FAIL. A name's netdev must exist.
#  props        sys.usb.state, sys.usb.config, persist.sys.usb.config
#  svc          svc usb getFunctions
#  net          ip -br link / addr for ncm* usb* rndis*
#  tether       tethered ifaces, upstream, DHCP leases from dumpsys tethering;
#               nothing tethered is SKIP, not FAIL
# Every phone read goes through doha_sh_out: adb's error text ("error: device
# offline") is never taken as data. The first failed read stops the run with
# a FAIL (exit 1): nothing read after an adb drop is trusted.
set -u
. "$(dirname "$0")/lib/doha-test.sh"
DOHA_SKIP=0
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }

G=/config/usb_gadget/g1
# The two loops the script runs on the phone, as exact strings: ro_sh allows
# them by equality, rd sends the same variables.
UM_LINKED="for f in $G/configs/b.1/*; do [ -L \$f ] && echo \${f##*/}; done 2>/dev/null"
UM_IFN="for f in $G/functions/ncm.* $G/functions/rndis.*; do [ -e \$f/ifname ] && echo \${f##*/} \$(cat \$f/ifname); done 2>/dev/null"
# ro_sh cmd: adb shell, default-deny. Only the exact read commands this script
# issues pass (string equality, no pattern): anything else, any redirection or
# chaining that is not part of one of these strings, is refused with rc 2.
ro_sh() {
	case "$*" in
	"id -u"|"ls /sys/class/udc 2>/dev/null"|"cat $G/UDC 2>/dev/null"|"ls $G/functions 2>/dev/null") ;;
	"$UM_LINKED"|"$UM_IFN") ;;
	"getprop sys.usb.state"|"getprop sys.usb.config"|"getprop persist.sys.usb.config") ;;
	"svc usb getFunctions"|"ip -br link"|"ip -br addr"|"dumpsys tethering") ;;
	*) echo "refusing to run on the phone (usb-mode-check is read-only, allowlist): $*" >&2; return 2 ;;
	esac
	doha_sh_out "$@"
}
# rd var cmd: var=$(ro_sh cmd) in this shell; on an adb failure a FAIL line,
# var empty, return 1 (the caller stops the run).
rd() {
	local __v
	if __v=$(ro_sh "${@:2}"); then printf -v "$1" '%s' "$__v"; return 0; fi
	printf -v "$1" '%s' ''
	doha_fail "adb: read '${*:2}' failed (adb offline, closed or timed out; not data): stopping, nothing after this is trusted"
	return 1
}
um_stop() { doha_summary "usb-mode-check"; echo "skipped: $DOHA_SKIP"; return 1; }

# um_has_link "ip -br link output" name: a line whose first field is exactly name
um_has_link() { awk -v n="$2" '$1 == n { f = 1 } END { exit !f }' <<< "$1"; }
um_run() {
	local run=$1 L uid udc bound funcs linked ifn p st act="" f val link addr a
	local tethered up leases t first want wdesc islinked tdump inc=""
	TA="" TI=""
	doha_guard || return 2
	L=$(doha_logdir "$run") || return 2
	rd uid id -u || { um_stop; return 1; }
	# 1. UDC
	rd udc 'ls /sys/class/udc 2>/dev/null' || { um_stop; return 1; }
	udc=$(head -n 1 <<< "$udc")
	if [ -n "$udc" ]; then doha_pass "udc: controller $udc"; else doha_fail "udc: /sys/class/udc is empty"; inc="$inc; no UDC controller"; fi
	# 2. configfs functions
	if [ "$uid" != 0 ]; then
		doha_skip "functions/ifname: adb is not root (uid ${uid:-?}); run 'adb root' first"
		funcs="" linked="" ifn=""
		inc="$inc; adb is not root, configfs not read"
	else
		rd bound "cat $G/UDC 2>/dev/null" || { um_stop; return 1; }
		rd funcs "ls $G/functions 2>/dev/null" || { um_stop; return 1; }
		rd linked "$UM_LINKED" || { um_stop; return 1; }
		[ -n "$funcs" ] && funcs=$(tr '\n' ' ' <<< "$funcs")
		[ -n "$linked" ] && linked=$(tr '\n' ' ' <<< "$linked")
		echo "g1/UDC: ${bound:-<empty>}" | tee "$L/udc.txt"
		echo "functions: ${funcs:-none}" | tee "$L/functions.txt"
		echo "linked into b.1: ${linked:-none}" | tee -a "$L/functions.txt"
		[ -n "$bound" ] || inc="$inc; g1/UDC empty or unreadable (gadget not bound)"
		[ -n "$funcs" ] || inc="$inc; $G/functions empty or unreadable"
		if [ -z "$funcs" ]; then doha_fail "functions: $G/functions is empty or missing"
		else doha_pass "functions: ${funcs}(linked in b.1: ${linked:-none})"; fi
		rd ifn "$UM_IFN" || { um_stop; return 1; }
		echo "$ifn" > "$L/ifname.txt"
	fi
	# 3. props, svc
	p=''
	for k in sys.usb.state sys.usb.config persist.sys.usb.config; do
		rd val getprop $k || { um_stop; return 1; }
		p="$p$k=$val"$'\n'
	done
	p=${p%$'\n'}
	echo "$p" > "$L/props.txt"; doha_pass "props: $(echo "$p" | tr '\n' ' ')"
	rd st svc usb getFunctions || { um_stop; return 1; }
	st=$(head -n 1 <<< "$st")
	echo "svc usb getFunctions: ${st:-<none>}" | tee "$L/svc.txt"
	if [ -n "$st" ]; then doha_pass "svc: getFunctions=$st"; else doha_skip "svc: getFunctions printed nothing"; fi
	# 4. network
	rd link 'ip -br link' || { um_stop; return 1; }
	rd addr 'ip -br addr' || { um_stop; return 1; }
	printf '%s\n' "$link" | doha_redact > "$L/ip-link.txt"; printf '%s\n' "$addr" > "$L/ip-addr.txt"
	echo "$addr" | grep -E '^(ncm|usb|rndis)[0-9]' | sed 's/^/net: /'
	# active function: the linked config is authoritative, svc getFunctions the fallback
	case " $linked " in *" ncm."*) act=ncm ;; esac
	case " $linked " in *" rndis."*) if [ -n "$act" ]; then act="$act+rndis"; else act=rndis; fi ;; esac
	if [ -z "$act" ]; then
		case $st in *ncm*) act=ncm ;; *rndis*) act=rndis ;; *) act=${st:-unknown} ;; esac
		[ "$uid" = 0 ] && [ -n "$funcs" ] && act="$act(none linked in b.1; from svc)"
	else
		case $st in *ncm*|*rndis*) case "$act" in *"$(echo "$st" | grep -oE 'ncm|rndis' | head -1)"*) ;; *) echo "NOTE: config says $act but svc getFunctions says '$st'" ;; esac ;; esac
	fi
	# ifname checks
	while read -r f val; do
		[ -n "$f" ] || continue
		case $f in
		ncm.*|rndis.*)
			case $f in ncm.*) want='^ncm[0-9]+$' wdesc='ncm<N> (the ncm%d fix)' ;; *) want='^(usb|rndis)[0-9]+$' wdesc='usb<N> or rndis<N>' ;; esac
			case " $linked " in *" $f "*) islinked=1 ;; *) islinked=0 ;; esac
			if [ "$val" = 'ncm%d' ] || [ "$val" = 'usb%d' ] || [ "$val" = 'rndis%d' ] || [[ $val == "(unnamed net_device)"* ]]; then
				if [ "$islinked" = 1 ]; then doha_fail "ifname: $f is linked into b.1 (active) but has no netdev ('$val'): nothing for the host to talk to"
				else doha_pass "ifname: $f = '$val', not bound to a netdev, and not linked into b.1 (inactive: OK)"; fi
			elif [[ $val =~ $want ]]; then
				if um_has_link "$link" "$val"; then doha_pass "ifname: $f = $val and the netdev exists"
				else doha_fail "ifname: $f = $val but 'ip -br link' has no $val"; fi
			else doha_fail "ifname: $f = '$val', expected $wdesc, or a template/unnamed while unlinked"; fi ;;
		esac
	done <<< "$ifn"
	# 5. tethering
	rd tdump dumpsys tethering || { um_stop; return 1; }
	printf '%s\n' "$tdump" > "$L/dumpsys-tethering.txt"
	tethered=$(sed -nE 's/^ *((ncm|usb|rndis|wlan|ap|bt-pan)[A-Za-z0-9_-]*) - (TetheredState|LocalHotspotState).*/\1/p' "$L/dumpsys-tethering.txt" | tr '\n' ' ')
	up=$(grep -iE 'upstream interface|upstream.*\[' "$L/dumpsys-tethering.txt" | head -3 | sed 's/^ *//' | tr '\n' ';')
	leases=$(grep -iE 'lease' "$L/dumpsys-tethering.txt" | head -5 | sed 's/^ *//' | doha_redact | tr '\n' ';')
	echo "tethered: ${tethered:-none}"; echo "upstream: ${up:-none}"; echo "leases: ${leases:-none}"
	first=""
	for t in $tethered; do
		case $t in ncm*|usb*|rndis*) ;; *) continue ;; esac
		first=$t
		a=$(echo "$addr" | awk -v i="$t" '$1 == i { for (k = 3; k <= NF; k++) if ($k ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\//) { print $k; exit } }')
		# every tethered USB iface goes into the verdict, not only the last one
		if [ -n "$a" ]; then doha_pass "tether: $t is tethered and has address $a"; TA="${TA:+$TA,}$a" TI="${TI:+$TI,}$t"
		else doha_fail "tether: $t is tethered but has no IPv4 address in 'ip -br addr'"; TA="${TA:+$TA,}none" TI="${TI:+$TI,}$t"; fi
	done
	[ -n "$first" ] || doha_skip "tether: no USB iface (ncm*/usb*/rndis*) is tethered"
	# no verdict from `svc usb getFunctions` alone: configfs and the UDC must have been read
	if [ -n "$inc" ]; then
		echo "VERDICT: INCONCLUSIVE (${inc#; })" | tee "$L/verdict.txt"
		doha_summary "usb-mode-check" > /dev/null; echo "skipped: $DOHA_SKIP"; return 3
	fi
	echo "VERDICT: active function: ${act:-unknown}; tethered iface: ${TI:-none}; address: ${TA:-none}" | tee "$L/verdict.txt"
	echo "udc=${udc:-none} bound=${bound:-?}" >> "$L/verdict.txt"
	doha_summary "usb-mode-check"; local rc=$?
	echo "skipped: $DOHA_SKIP"; return $rc
}

# ---- selftest ---------------------------------------------------------------
# Fake adb driven by state files in dir: uid udc bound funcs linked ifnames
# svc props(k=v lines) iplink ipaddr tether.
um_fake() {
	local d=$1; mkdir -p "$d/bin"; echo TESTUNIT01 > "$d/serial"; echo 0 > "$d/uid"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; shell) shift ;; *) exit 0 ;; esac
# drop: adb fails with its error text on stdout and stderr, rc 1 (a dropped
# link); dropafter N: the same from the Nth shell call on
n=$(( $(cat "$d/calls" 2>/dev/null || echo 0) + 1 )); echo $n > "$d/calls"
if [ -e "$d/drop" ] || { [ -e "$d/dropafter" ] && [ "$n" -ge "$(cat "$d/dropafter")" ]; }; then
	echo "error: device offline"; echo "error: device offline" >&2; exit 1
fi
c="$*"; case $c in *"; echo DOHA_EOT") c=${c%"; echo DOHA_EOT"}; trap 'echo DOHA_EOT' EXIT ;; esac
set -- $c
rd() { [ -e "$d/$1" ] && cat "$d/$1"; }
case "$c" in
"id -u") rd uid ;;
"ls /sys/class/udc"*) rd udc ;;
"cat "*"/UDC"*) rd bound ;;
"ls "*"/functions"*) rd funcs ;;
*"configs/b.1"*) rd linked ;;
*ifname*) rd ifnames ;;
"getprop "*) grep "^$2=" "$d/props" 2>/dev/null | cut -d= -f2- ;;
"svc usb getFunctions") rd svc ;;
"ip -br link") rd iplink ;;
"ip -br addr") rd ipaddr ;;
"dumpsys tethering") rd tether ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
# um_scene dir name: fills the state files for a scenario.
um_scene() {
	local d=${1:?}
	rm -f "$d/drop" "$d/dropafter" "$d/calls" "$d/udc" "$d/bound" "$d/funcs" "$d/linked" "$d/ifnames" "$d/svc" "$d/props" "$d/iplink" "$d/ipaddr" "$d/tether"
	echo 0 > "$d/uid"; echo 4e00000.usb > "$d/udc"; echo 4e00000.usb > "$d/bound"
	printf 'sys.usb.state=adb,rndis\nsys.usb.config=adb,rndis\npersist.sys.usb.config=adb\n' > "$d/props"
	case $2 in
	rndis)
		printf 'ffs.adb\nrndis.gs4\n' > "$d/funcs"; printf 'rndis.gs4\nffs.adb\n' > "$d/linked"
		echo "rndis.gs4 usb0" > "$d/ifnames"; echo rndis > "$d/svc"
		printf 'lo UNKNOWN\nwlan0 UP\nusb0 UP 02:00:00:00:00:01 <BROADCAST>\n' > "$d/iplink"
		printf 'lo UNKNOWN 127.0.0.1/8\nusb0 UP 192.168.42.129/24\n' > "$d/ipaddr"
		printf 'Tether state:\n  usb0 - TetheredState - lastError = 0\nCurrent upstream interface(s): [wlan0]\nDHCP leases: 192.168.42.10 expires 123\n' > "$d/tether" ;;
	ncm)
		printf 'ffs.adb\nncm.gs6\n' > "$d/funcs"; printf 'ncm.gs6\nffs.adb\n' > "$d/linked"
		echo "ncm.gs6 ncm0" > "$d/ifnames"; echo ncm > "$d/svc"
		printf 'lo UNKNOWN\nncm0 UP 02:00:00:00:00:01 <BROADCAST>\n' > "$d/iplink"
		printf 'lo UNKNOWN 127.0.0.1/8\nncm0 UP 192.168.42.129/24\n' > "$d/ipaddr"
		printf 'Tether state:\n  ncm0 - TetheredState - lastError = 0\nCurrent upstream interface(s): [wlan0]\nDHCP leases: 192.168.42.10 expires 123\n' > "$d/tether" ;;
	unnamed)
		printf 'ffs.adb\nncm.gs6\n' > "$d/funcs"; printf 'ncm.gs6\nffs.adb\n' > "$d/linked"
		echo "ncm.gs6 (unnamed net_device)" > "$d/ifnames"; echo ncm > "$d/svc"
		printf 'lo UNKNOWN\nwlan0 UP\n' > "$d/iplink"; printf 'lo UNKNOWN 127.0.0.1/8\n' > "$d/ipaddr"
		printf 'Tether state:\n' > "$d/tether" ;;
	nothing)
		printf 'ffs.adb\nncm.gs6\n' > "$d/funcs"; printf 'ffs.adb\n' > "$d/linked"
		echo "ncm.gs6 (unnamed net_device)" > "$d/ifnames"; echo mtp > "$d/svc"
		printf 'lo UNKNOWN\nwlan0 UP\n' > "$d/iplink"; printf 'lo UNKNOWN 127.0.0.1/8\n' > "$d/ipaddr"
		printf 'Tether state:\n' > "$d/tether" ;;
	esac
}
um_selftest() {
	local r rc c s oldpath=$PATH out; UM_T=$(mktemp -d) || return 1; local t=$UM_T
	trap 'rm -rf "${UM_T:-}"' EXIT; trap 'exit 130' INT TERM HUP
	DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0; um_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_LOGS=$t/logs; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	go() { : > "$t/log"; out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0; um_run "$1"; echo "rc=$?" ); }
	has() { echo "$out" | grep -qE -- "$1"; }
	um_scene "$t" rndis; go s-rndis
	has '^VERDICT: active function: rndis; tethered iface: usb0; address: 192\.168\.42\.129/24' && has 'rc=0' && r=ok || r=no; doha_expect rndis_active "$r" ok
	has 'PASS ifname: rndis.gs4 = usb0 and the netdev exists' && has 'upstream: .*wlan0' && has 'leases: .*192\.168\.42\.10' && r=ok || r=no; doha_expect rndis_details "$r" ok
	um_scene "$t" ncm; go s-ncm
	has '^VERDICT: active function: ncm; tethered iface: ncm0; address: 192\.168\.42\.129/24' && has 'PASS ifname: ncm.gs6 = ncm0' && has 'rc=0' && r=ok || r=no; doha_expect ncm_ncm0 "$r" ok
	# ncm linked into b.1 (active) without a netdev: FAIL, unnamed or template
	um_scene "$t" unnamed; go s-unnamed
	has "FAIL ifname: ncm.gs6 is linked into b.1 \(active\) but has no netdev" && has 'VERDICT: active function: ncm; tethered iface: none' && has 'rc=1' && r=ok || r=no; doha_expect ncm_unnamed_linked_fails "$r" ok
	um_scene "$t" unnamed; echo "ncm.gs6 ncm%d" > "$t/ifnames"; go s-template
	has "FAIL ifname: ncm.gs6 is linked into b.1 \(active\) but has no netdev \('ncm%d'\)" && has 'rc=1' && ! has '^PASS ifname' && r=ok || r=no; doha_expect ncm_template_linked_fails "$r" ok
	# not linked (inactive): template / unnamed is fine
	um_scene "$t" nothing; echo "ncm.gs6 ncm%d" > "$t/ifnames"; go s-template2
	has "PASS ifname: ncm.gs6 = 'ncm%d', not bound to a netdev, and not linked" && has 'rc=0' && r=ok || r=no; doha_expect ncm_template_unlinked_ok "$r" ok
	# exact names: ncm0x is no ncm<N>; rndis must be usb<N>/rndis<N>, never wlan0
	um_scene "$t" ncm; echo "ncm.gs6 ncm0x" > "$t/ifnames"; printf 'lo UNKNOWN\nncm0x UP\n' > "$t/iplink"; go s-ncm0x
	has "FAIL ifname: ncm.gs6 = 'ncm0x', expected ncm<N>" && has 'rc=1' && ! has '^PASS ifname' && r=ok || r=no; doha_expect ncm0x_fails "$r" ok
	um_scene "$t" rndis; echo "rndis.gs4 wlan0" > "$t/ifnames"; go s-wlan0
	has "FAIL ifname: rndis.gs4 = 'wlan0', expected usb<N> or rndis<N>" && has 'rc=1' && ! has '^PASS ifname' && r=ok || r=no; doha_expect rndis_wlan0_fails "$r" ok
	um_scene "$t" rndis; echo "rndis.gs4 rndis0" > "$t/ifnames"; printf 'lo UNKNOWN\nrndis0 UP\n' > "$t/iplink"; go s-rndis0
	has 'PASS ifname: rndis.gs4 = rndis0 and the netdev exists' && r=ok || r=no; doha_expect rndis_rndis0_ok "$r" ok
	# adb error text is never data: dropped from the start, or after a few reads
	um_scene "$t" ncm; touch "$t/drop"; go s-drop
	has "FAIL adb: read 'id -u' failed" && ! has '^PASS' && has 'rc=1' && ! has 'error: device offline' && r=ok || r=no; doha_expect adb_error_not_data "$r" ok
	um_scene "$t" ncm; echo 3 > "$t/dropafter"; go s-dropmid
	has 'PASS udc: controller 4e00000.usb' && has "FAIL adb: read 'cat /config/usb_gadget/g1/UDC" && ! has '^PASS functions' && ! has '^VERDICT' && has 'rc=1' && r=ok || r=no; doha_expect adb_drop_midrun_stops "$r" ok
	# two tethered USB ifaces: both in the verdict, not only the last one
	um_scene "$t" ncm; printf 'lo UNKNOWN 127.0.0.1/8\nncm0 UP\nusb0 UP 192.168.42.129/24\n' > "$t/ipaddr"
	printf 'Tether state:\n  ncm0 - TetheredState - lastError = 0\n  usb0 - TetheredState - lastError = 0\n' > "$t/tether"; go s-two
	has 'VERDICT: .*tethered iface: ncm0,usb0; address: none,192\.168\.42\.129/24' && has 'rc=1' && r=ok || r=no; doha_expect two_tethered_both_in_verdict "$r" ok
	um_scene "$t" nothing; go s-none
	has 'SKIP tether: no USB iface' && has 'VERDICT: active function: mtp\(none linked in b\.1; from svc\); tethered iface: none' && has 'rc=0' && r=ok || r=no; doha_expect nothing_tethered "$r" ok
	um_scene "$t" ncm; printf 'lo UNKNOWN 127.0.0.1/8\nncm0 UP\n' > "$t/ipaddr"; go s-noaddr
	has 'FAIL tether: ncm0 is tethered but has no IPv4 address' && has 'address: none' && has 'rc=1' && r=ok || r=no; doha_expect tethered_no_address_fails "$r" ok
	um_scene "$t" ncm; echo "ncm.gs6 usb0" > "$t/ifnames"; go s-oldname
	has "FAIL ifname: ncm.gs6 = 'usb0', expected ncm<N>" && has 'rc=1' && r=ok || r=no; doha_expect ncm_old_default_fails "$r" ok
	um_scene "$t" ncm; printf 'lo UNKNOWN\n' > "$t/iplink"; go s-nonetdev
	has "FAIL ifname: ncm.gs6 = ncm0 but 'ip -br link' has no ncm0" && r=ok || r=no; doha_expect ncm_missing_netdev_fails "$r" ok
	um_scene "$t" ncm; echo 2000 > "$t/uid"; go s-noroot
	has 'SKIP functions/ifname: adb is not root' && has '^VERDICT: INCONCLUSIVE \(adb is not root' && ! has '^VERDICT: active' && has 'rc=3' && r=ok || r=no; doha_expect not_root_inconclusive "$r" ok
	um_scene "$t" ncm; : > "$t/bound"; go s-nobound
	has '^VERDICT: INCONCLUSIVE \(g1/UDC empty' && ! has '^VERDICT: active' && has 'rc=3' && r=ok || r=no; doha_expect empty_bound_inconclusive "$r" ok
	um_scene "$t" ncm; rm -f "$t/funcs" "$t/linked" "$t/ifnames"; go s-nofuncs
	has '^VERDICT: INCONCLUSIVE \(.*functions empty or unreadable' && ! has '^VERDICT: active' && has 'rc=3' && r=ok || r=no; doha_expect unreadable_configfs_inconclusive "$r" ok
	um_scene "$t" ncm; rm -f "$t/udc"; go s-noudc
	has '^VERDICT: INCONCLUSIVE \(no UDC controller' && ! has '^VERDICT: active' && has 'rc=3' && r=ok || r=no; doha_expect empty_udc_inconclusive "$r" ok
	# read-only: no scenario ever called setFunctions or wrote to configfs
	: > "$t/log"; for s in rndis ncm unnamed nothing; do um_scene "$t" $s; ( um_run ro-$s ) > /dev/null 2>&1; done
	grep -qE 'setFunctions|svc usb set|> */config|tee |setprop|(^| )ln |(^| )rm ' "$t/log" && r=wrote || r=readonly; doha_expect never_writes "$r" readonly
	grep -q 'svc usb getFunctions' "$t/log" && r=ok || r=no; doha_expect reads_getfunctions "$r" ok
	# the guard itself: default-deny, every forbidden class refused with rc 2, nothing sent
	for c in "svc usb setFunctions ncm" "settings put global x 1" "cmd connectivity x" "am start -a x" "echo 1 > /sys/class/udc/x/soft_connect" "echo x >/sys/x" "echo x >> /sys/x" "dd if=/dev/zero of=/dev/x" "chmod 777 /sys/x" "kill -9 1" "reboot" "setenforce 0" "svc data disable" "svc wifi disable" "svc" "id -u; reboot" "id -u && reboot" "id -u | sh" "getprop sys.usb.state; reboot" "getprop foo" "cat /etc/passwd" "ls /data" "ip -br link > /sys/x" "dumpsys tethering; svc data disable" "echo ncm > /config/usb_gadget/g1/functions/ncm.gs6/ifname" "ln -s a /config/usb_gadget/g1/configs/b.1/a" "svc usb resetUsbGadget"; do
		: > "$t/log"; ro_sh "$c" > /dev/null 2>&1; rc=$?
		[ "$rc" = 2 ] && ! grep -q shell "$t/log" && r=ok || r=no; doha_expect "refuses: $c" "$r" ok
	done
	doha_guard > /dev/null
	for c in "id -u" "ls /sys/class/udc 2>/dev/null" "cat $G/UDC 2>/dev/null" "ls $G/functions 2>/dev/null" "$UM_LINKED" "$UM_IFN" "getprop sys.usb.state" "getprop persist.sys.usb.config" "svc usb getFunctions" "ip -br link" "ip -br addr" "dumpsys tethering"; do
		: > "$t/log"; ro_sh "$c" > /dev/null 2>&1; rc=$?
		[ "$rc" = 0 ] && grep -q shell "$t/log" && r=ok || r=no; doha_expect "allows: ${c:0:40}" "$r" ok
	done
	PATH=$oldpath
	doha_refusal_case usb-mode-check.sh "$0" run selftestrun
	doha_summary "usb-mode-check.sh selftest"
}

doha_int_default "$@"
case ${1:-} in
selftest) um_selftest; exit $? ;;
run) [ -n "${2:-}" ] || { echo "usage: $0 run <runname>" >&2; exit 2; }; um_run "$2"; exit $? ;;
*) echo "usage: $0 run <runname> | selftest (no shell command starts tethering: see header)" >&2; exit 2 ;;
esac
