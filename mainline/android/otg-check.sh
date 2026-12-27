#!/bin/bash
# USB Type-C role report for the mainline Android image (doha_android#254,
# backlog 1026): the "OTG (source/host) not tried" cell of SM6125-STATUS.md.
# READ-ONLY on the phone and needs no adapter: it never writes a role file
# (typec data_role/power_role, usb_role role), never touches VBUS and calls
# no `svc usb`. There is deliberately NO writing mode (no --try-host): a role
# swap can drop the adb link; the owner-run OTG test comes later (see
# docs/mainline/USB.md, "OTG / host role"). Written at the desk, NOT yet run
# on the phone. Drives only the test unit (doha_guard). No root needed.
#
# Usage: otg-check.sh run <runname>   (logs: ~/doha/mainline/logs/<runname>/)
#        otg-check.sh selftest        (fake adb + fake sysfs trees, no phone)
# rc: 0 pass, 1 fail, 2 usage or refused, 3 inconclusive (neither a typec
# class nor a usb_role switch could be read).
#
# What it reads (one allowlisted phone-side snippet, plain POSIX sh so it runs
# in mksh; plus one dmesg grep, informational):
#  /sys/class/typec/port*/{data_role,power_role,port_type,power_operation_mode,
#      vconn_source,preferred_role} and whether port*-partner exists
#  /sys/class/usb_role/*/role         (the dwc3 role switch)
#  /sys/class/regulator/*/{name,state,microvolts,num_users} for names with
#      vbus/otg (the PMI632 VBUS regulator, pmi632_vbus)
#  /sys/bus/usb/devices/*             (usbN = root hub of a host controller,
#      anything else = a device the host controller enumerated)
# Items (PASS / FAIL / SKIP), then a VERDICT line:
#  typec    no typec class (old kernel): SKIP. No partner: PASS "no partner"
#           (the normal state with nothing attached). Partner and data_role
#           device: PASS (we are the device: the adb cable to a PC, no OTG
#           exercised). Partner and data_role host: PASS only if a USB device
#           (not a root hub) is enumerated, else FAIL.
#  usb_role the dwc3 role must agree with typec data_role (typec host needs
#           role host, typec device needs role device or none); no switch: SKIP
#  vbus     regulator state is reported; power_role source while the VBUS
#           regulator is disabled is a FAIL; no such regulator: SKIP
#  hostctl  root hubs seen (a dwc3 otg host controller only exists while in
#           host mode, so none is not a failure)
# Every phone read goes through doha_sh_out: adb's error text is never data.
set -u
. "$(dirname "$0")/lib/doha-test.sh"
DOHA_SKIP=0
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }

# The snippet run on the phone, as an exact string (ro_sh allows it by
# equality). OC_ROOT is empty on the phone; the selftest points it at a fake
# tree. Output lines: typec_class|0/1  typec|port|attr|value  partner|port|1
# usb_role|name|value  reg|name|state|uV|users  usb|name|vid:pid|product|speed
OC_SNAP='R=${OC_ROOT:-}; g() { [ -r "$3" ] && echo "$1|$2|$(cat "$3" 2>/dev/null)"; }; echo "typec_class|$([ -d "$R/sys/class/typec" ] && echo 1 || echo 0)"; for p in "$R"/sys/class/typec/port*; do [ -d "$p" ] || continue; n=${p##*/}; case $n in *-partner|*-cable) continue ;; esac; for a in data_role power_role port_type power_operation_mode vconn_source preferred_role; do g typec $n/$a "$p/$a"; done; [ -e "$p-partner" ] && echo "partner|$n|1"; done; for r in "$R"/sys/class/usb_role/*; do [ -e "$r/role" ] || continue; g usb_role ${r##*/} "$r/role"; done; for r in "$R"/sys/class/regulator/regulator.*; do [ -r "$r/name" ] || continue; n=$(cat "$r/name"); case $n in *vbus*|*VBUS*|*otg*) echo "reg|$n|$(cat "$r/state" 2>/dev/null)|$(cat "$r/microvolts" 2>/dev/null)|$(cat "$r/num_users" 2>/dev/null)" ;; esac; done; for d in "$R"/sys/bus/usb/devices/*; do n=${d##*/}; case $n in *:*) continue ;; esac; [ -r "$d/idVendor" ] || continue; echo "usb|$n|$(cat "$d/idVendor"):$(cat "$d/idProduct")|$(cat "$d/product" 2>/dev/null)|$(cat "$d/speed" 2>/dev/null)"; done'
OC_DMESG="dmesg 2>/dev/null | grep -iE 'typec|usb_role|dwc3.*(role|host|otg)|vbus' | tail -n 10"
# ro_sh cmd: adb shell, default-deny: only the exact reads above (string
# equality, no pattern); anything else is refused with rc 2.
ro_sh() {
	case "$*" in
	"$OC_SNAP"|"$OC_DMESG") ;;
	*) echo "refusing to run on the phone (otg-check is read-only, allowlist): $*" >&2; return 2 ;;
	esac
	doha_sh_out "$@"
}
oc_stop() { doha_summary "otg-check"; echo "skipped: $DOHA_SKIP"; return 1; }
# oc_cur "host [device]": the bracketed (current) word, or the value itself
oc_cur() { local v=$1; case $v in *\[*\]*) v=${v#*\[}; v=${v%%\]*} ;; esac; printf '%s' "$v"; }
# oc_get port attr: value of a typec attribute from $SNAP
oc_get() { awk -F'|' -v k="$1/$2" '$1 == "typec" && $2 == k { print substr($0, length($1 $2) + 3); exit }' <<< "$SNAP"; }

oc_run() {
	local run=$1 L dm ports p dr pr pt cur_dr cur_pr partner roles r rn rv rvv
	local usbdevs hubs line n vp prod inc="" notes="" regs state first
	doha_guard || return 2
	L=$(doha_logdir "$run") || return 2
	SNAP=$(ro_sh "$OC_SNAP") || { doha_fail "adb: read of the Type-C state failed (adb offline, closed or timed out; not data)"; oc_stop; return 1; }
	printf '%s\n' "$SNAP" > "$L/snapshot.txt"
	dm=$(ro_sh "$OC_DMESG") || { doha_fail "adb: dmesg read failed (not data)"; oc_stop; return 1; }
	printf '%s\n' "$dm" > "$L/dmesg.txt"
	[ -n "$dm" ] && echo "dmesg (informational):" && sed 's/^/  /' <<< "$dm"
	ports=$(awk -F'|' '$1 == "typec" { split($2, a, "/"); print a[1] }' <<< "$SNAP" | sort -u)
	roles=$(awk -F'|' '$1 == "usb_role"' <<< "$SNAP")
	usbdevs=$(awk -F'|' '$1 == "usb" && $2 !~ /^usb[0-9]/' <<< "$SNAP")
	hubs=$(awk -F'|' '$1 == "usb" && $2 ~ /^usb[0-9]/ { printf "%s(%s) ", $2, $4 }' <<< "$SNAP")
	partner=0
	# typec
	if [ -z "$ports" ]; then
		if grep -q '^typec_class|1' <<< "$SNAP"; then doha_skip "typec: /sys/class/typec exists but has no port*"; inc="$inc; typec class has no ports"
		else doha_skip "typec: no /sys/class/typec (kernel without the typec class)"; fi
	fi
	for p in $ports; do
		dr=$(oc_get "$p" data_role); pr=$(oc_get "$p" power_role); pt=$(oc_get "$p" port_type)
		cur_dr=$(oc_cur "$dr"); cur_pr=$(oc_cur "$pr")
		echo "$p: data_role='$dr' power_role='$pr' port_type='$pt' mode='$(oc_get "$p" power_operation_mode)'"
		if ! grep -q "^partner|$p|1" <<< "$SNAP"; then
			doha_pass "typec: $p: no partner (nothing attached; data_role=${cur_dr:-?} power_role=${cur_pr:-?})"
			notes="$notes; $p no partner"
			continue
		fi
		partner=1
		case $cur_dr in
		host)
			if [ -n "$usbdevs" ]; then doha_pass "typec: $p: host role with a partner, USB device enumerated: $(awk -F'|' '{ printf "%s %s '"'"'%s'"'"'; ", $2, $3, $4 }' <<< "$usbdevs")"
			else doha_fail "typec: $p: data_role host with a partner but no USB device in /sys/bus/usb/devices (only root hubs: ${hubs:-none})"; fi ;;
		device) doha_pass "typec: $p: partner attached and we are the device (cable to a host, e.g. the adb cable): OTG host not exercised"
			notes="$notes; $p partner, we are device" ;;
		*) doha_skip "typec: $p: partner attached but data_role '${dr:-unreadable}' not host/device"; inc="$inc; $p data_role unreadable" ;;
		esac
		# VBUS regulator vs power role
		if [ "$cur_pr" = source ]; then
			state=$(awk -F'|' '$1 == "reg" { print $3; exit }' <<< "$SNAP")
			[ "$state" = disabled ] && doha_fail "vbus: $p power_role source but the VBUS regulator is disabled"
		fi
	done
	# usb_role vs typec
	if [ -z "$roles" ]; then doha_skip "usb_role: no /sys/class/usb_role/*/role"
	else
		while IFS='|' read -r r rn rv; do
			rvv=$(oc_cur "$rv"); echo "usb_role $rn: $rvv"
			first=$(awk -F'|' '$1 == "typec" && $2 ~ /\/data_role$/ { print $3; exit }' <<< "$SNAP"); first=$(oc_cur "$first")
			if [ -z "$first" ]; then doha_pass "usb_role: $rn = ${rvv:-?} (no typec class to compare with)"
			elif [ "$first" = host ] && [ "$rvv" != host ]; then doha_fail "usb_role: $rn = '$rvv' but typec data_role is host"
			elif [ "$first" = device ] && [ "$rvv" = host ]; then doha_fail "usb_role: $rn = host but typec data_role is device"
			else doha_pass "usb_role: $rn = $rvv agrees with typec data_role ${first}"; fi
		done <<< "$roles"
	fi
	# vbus regulator
	regs=$(awk -F'|' '$1 == "reg" { printf "%s state=%s uV=%s users=%s; ", $2, $3, $4, $5 }' <<< "$SNAP")
	if [ -n "$regs" ]; then doha_pass "vbus: regulator ${regs%; }"; else doha_skip "vbus: no regulator named *vbus*/*otg* in /sys/class/regulator"; fi
	# host controller
	if [ -n "$hubs" ]; then doha_pass "hostctl: root hub(s) ${hubs% }"; else echo "NOTE hostctl: no root hub (the dwc3 otg host controller only exists in host mode)"; fi
	[ -n "$usbdevs" ] && echo "usb devices: $(awk -F'|' '{ printf "%s %s; ", $2, $3 }' <<< "$usbdevs")"
	# inconclusive only when no role could be read at all
	if [ -z "$ports" ] && [ -z "$roles" ]; then inc="$inc; neither a typec class nor a usb_role switch could be read"; fi
	if [ -n "$inc" ]; then
		echo "VERDICT: INCONCLUSIVE (${inc#; })" | tee "$L/verdict.txt"
		doha_summary "otg-check" > /dev/null; echo "skipped: $DOHA_SKIP"; return 3
	fi
	if [ "$partner" = 0 ]; then echo "VERDICT: no partner (nothing attached); Type-C roles read, OTG not exercised" | tee "$L/verdict.txt"
	else echo "VERDICT: partner attached; ${notes#; }" | tee "$L/verdict.txt"; fi
	doha_summary "otg-check"; local rc=$?
	echo "skipped: $DOHA_SKIP"; return $rc
}

# ---- selftest ---------------------------------------------------------------
# Fake adb: runs the allowlisted snippet with OC_ROOT=<dir>/root, answers the
# dmesg grep from <dir>/dmesg. Files: drop (adb offline).
oc_fake() {
	local d=$1; mkdir -p "$d/bin"; echo TESTUNIT01 > "$d/serial"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; shell) shift ;; *) exit 0 ;; esac
if [ -e "$d/drop" ]; then echo "error: device offline"; echo "error: device offline" >&2; exit 1; fi
c="$*"; case $c in *"; echo DOHA_EOT") c=${c%"; echo DOHA_EOT"}; trap 'echo DOHA_EOT' EXIT ;; esac
case "$c" in
dmesg*) [ -e "$d/dmesg" ] && cat "$d/dmesg" ;;
R=*) OC_ROOT=$d/root sh -c "$c" ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
oc_w() { mkdir -p "$(dirname "$1")"; printf '%s\n' "$2" > "$1"; }
# oc_scene dir name: builds the fake sysfs tree for a scenario
oc_scene() {
	local d=$1 s=$1/root; rm -rf "$s" "$d/drop" "$d/dmesg"; mkdir -p "$s/sys/class/typec" "$s/sys/class/usb_role" "$s/sys/class/regulator" "$s/sys/bus/usb/devices"
	oc_w "$s/sys/class/regulator/regulator.3/name" pmi632_vbus; oc_w "$s/sys/class/regulator/regulator.3/state" disabled
	oc_w "$s/sys/class/regulator/regulator.3/microvolts" 5000000; oc_w "$s/sys/class/regulator/regulator.3/num_users" 0
	oc_w "$s/sys/class/regulator/regulator.4/name" pm6125_l1; oc_w "$s/sys/class/regulator/regulator.4/state" enabled
	oc_w "$s/sys/class/usb_role/4e00000.usb-role-switch/role" none
	local p=$s/sys/class/typec/port0
	oc_w "$p/data_role" '[host] device'; oc_w "$p/power_role" '[source] sink'; oc_w "$p/port_type" '[dual] source sink'
	oc_w "$p/power_operation_mode" usb_power_delivery
	case $2 in
	nopartner)
		oc_w "$p/data_role" 'host [device]'; oc_w "$p/power_role" 'source [sink]' ;;
	hostcable)  # adb cable to a PC: partner is a host, we are the device
		oc_w "$p/data_role" 'host [device]'; oc_w "$p/power_role" 'source [sink]'; mkdir -p "$p-partner"
		oc_w "$s/sys/class/usb_role/4e00000.usb-role-switch/role" device ;;
	partnerdev)  # OTG adapter + a stick: we are host and source, the stick enumerates
		mkdir -p "$p-partner"; oc_w "$s/sys/class/usb_role/4e00000.usb-role-switch/role" host
		oc_w "$s/sys/class/regulator/regulator.3/state" enabled; oc_w "$s/sys/class/regulator/regulator.3/num_users" 1
		oc_w "$s/sys/bus/usb/devices/usb1/idVendor" 1d6b; oc_w "$s/sys/bus/usb/devices/usb1/idProduct" 0002; oc_w "$s/sys/bus/usb/devices/usb1/product" 'xHCI Host Controller'
		oc_w "$s/sys/bus/usb/devices/1-1/idVendor" 0781; oc_w "$s/sys/bus/usb/devices/1-1/idProduct" 5567; oc_w "$s/sys/bus/usb/devices/1-1/product" 'Cruzer Blade'
		mkdir -p "$s/sys/bus/usb/devices/1-1:1.0" ;;
	nodevice)  # host role, partner present, nothing enumerated
		mkdir -p "$p-partner"; oc_w "$s/sys/class/usb_role/4e00000.usb-role-switch/role" host
		oc_w "$s/sys/class/regulator/regulator.3/state" enabled
		oc_w "$s/sys/bus/usb/devices/usb1/idVendor" 1d6b; oc_w "$s/sys/bus/usb/devices/usb1/idProduct" 0002; oc_w "$s/sys/bus/usb/devices/usb1/product" 'xHCI Host Controller' ;;
	notypec)  # old kernel: no typec class at all
		rm -rf "$s/sys/class/typec"; oc_w "$s/sys/class/usb_role/4e00000.usb-role-switch/role" device ;;
	nothing) rm -rf "$s/sys/class/typec" "$s/sys/class/usb_role" ;;
	esac
}
oc_selftest() {
	local r rc c oldpath=$PATH out; OC_T=$(mktemp -d) || return 1; local t=$OC_T
	trap 'rm -rf "${OC_T:-}"' EXIT; trap 'exit 130' INT TERM HUP
	DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0; oc_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_LOGS=$t/logs; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	go() { : > "$t/log"; out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0; oc_run "$1"; echo "rc=$?" ); }
	has() { echo "$out" | grep -qE -- "$1"; }
	oc_scene "$t" nopartner; go s-nopartner
	has 'PASS typec: port0: no partner \(nothing attached; data_role=device power_role=sink\)' && has '^VERDICT: no partner' && has 'rc=0' && ! has '^FAIL' && r=ok || r=no; doha_expect no_partner_passes "$r" ok
	has 'PASS usb_role: 4e00000.usb-role-switch = none agrees' && has 'PASS vbus: regulator pmi632_vbus state=disabled' && has 'NOTE hostctl: no root hub' && r=ok || r=no; doha_expect no_partner_details "$r" ok
	oc_scene "$t" hostcable; go s-hostcable
	has 'PASS typec: port0: partner attached and we are the device' && has 'rc=0' && has '^VERDICT: partner attached' && r=ok || r=no; doha_expect partner_is_host_cable "$r" ok
	oc_scene "$t" partnerdev; go s-partnerdev
	has "PASS typec: port0: host role with a partner, USB device enumerated: 1-1 0781:5567 'Cruzer Blade'" && has 'PASS hostctl: root hub\(s\) usb1\(xHCI Host Controller\)' && has 'PASS vbus: regulator pmi632_vbus state=enabled' && has 'rc=0' && ! has '^FAIL' && r=ok || r=no; doha_expect partner_device_enumerates "$r" ok
	oc_scene "$t" nodevice; go s-nodevice
	has 'FAIL typec: port0: data_role host with a partner but no USB device' && has 'rc=1' && r=ok || r=no; doha_expect host_without_enumeration_fails "$r" ok
	oc_scene "$t" partnerdev; oc_w "$t/root/sys/class/regulator/regulator.3/state" disabled; go s-vbusoff
	has 'FAIL vbus: port0 power_role source but the VBUS regulator is disabled' && has 'rc=1' && r=ok || r=no; doha_expect source_with_vbus_off_fails "$r" ok
	oc_scene "$t" partnerdev; oc_w "$t/root/sys/class/usb_role/4e00000.usb-role-switch/role" device; go s-mismatch
	has "FAIL usb_role: 4e00000.usb-role-switch = 'device' but typec data_role is host" && has 'rc=1' && r=ok || r=no; doha_expect role_mismatch_fails "$r" ok
	oc_scene "$t" notypec; go s-notypec
	has 'SKIP typec: no /sys/class/typec' && has 'PASS usb_role: 4e00000.usb-role-switch = device \(no typec class' && has '^VERDICT: no partner' && has 'rc=0' && r=ok || r=no; doha_expect missing_typec_class "$r" ok
	oc_scene "$t" nothing; go s-nothing
	has '^VERDICT: INCONCLUSIVE \(neither a typec class nor a usb_role' && has 'rc=3' && ! has '^VERDICT: no partner' && r=ok || r=no; doha_expect nothing_readable_inconclusive "$r" ok
	oc_scene "$t" partnerdev; printf '[    5.1] dwc3 4e00000.usb: role host\n' > "$t/dmesg"; go s-dmesg
	has 'dwc3 4e00000.usb: role host' && r=ok || r=no; doha_expect dmesg_shown "$r" ok
	oc_scene "$t" nopartner; touch "$t/drop"; go s-drop
	has 'FAIL adb: read of the Type-C state failed' && ! has '^PASS' && ! has 'error: device offline' && has 'rc=1' && r=ok || r=no; doha_expect adb_error_not_data "$r" ok
	# read-only: the fake tree is unchanged and the log holds only the two reads
	oc_scene "$t" partnerdev; find "$t/root" -type f -exec cat {} + > "$t/before"; : > "$t/log"; ( oc_run ro ) > /dev/null 2>&1
	find "$t/root" -type f -exec cat {} + > "$t/after"; cmp -s "$t/before" "$t/after" && r=ok || r=changed; doha_expect tree_unchanged "$r" ok
	grep -cE '(^| )shell ' "$t/log" | grep -qx 2 && ! grep -qE 'setFunctions|svc usb|> */sys|tee |setprop' "$t/log" && r=ok || r=no; doha_expect only_two_shell_reads "$r" ok
	# the guard: default-deny
	for c in "echo host > /sys/class/typec/port0/data_role" "echo host > /sys/class/usb_role/x/role" "svc usb setFunctions ncm" "cat /sys/class/typec/port0/data_role" "reboot" "id -u" "$OC_SNAP; reboot" "$OC_DMESG; reboot"; do
		: > "$t/log"; ro_sh "$c" > /dev/null 2>&1; rc=$?
		[ "$rc" = 2 ] && ! grep -q shell "$t/log" && r=ok || r=no; doha_expect "refuses: ${c:0:40}" "$r" ok
	done
	doha_guard > /dev/null
	for c in "$OC_SNAP" "$OC_DMESG"; do
		: > "$t/log"; ro_sh "$c" > /dev/null 2>&1; rc=$?
		[ "$rc" = 0 ] && grep -q shell "$t/log" && r=ok || r=no; doha_expect "allows: ${c:0:30}" "$r" ok
	done
	# the snippet writes nothing: no redirection into /sys, no role write
	case $OC_SNAP in *'> '*|*'>>'*|*tee*|*setprop*) r=writes ;; *) r=readonly ;; esac; doha_expect snippet_has_no_write "$r" readonly
	PATH=$oldpath
	doha_refusal_case otg-check.sh "$0" run selftestrun
	doha_summary "otg-check.sh selftest"
}

doha_int_default "$@"
case ${1:-} in
selftest) oc_selftest; exit $? ;;
run) [ -n "${2:-}" ] || { echo "usage: $0 run <runname>" >&2; exit 2; }; oc_run "$2"; exit $? ;;
*) echo "usage: $0 run <runname> | selftest (read-only; no writing mode, see header)" >&2; exit 2 ;;
esac
