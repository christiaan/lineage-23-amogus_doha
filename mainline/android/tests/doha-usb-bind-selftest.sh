#!/bin/bash
# Host selftest of rootdir/doha_usb_bind.sh (doha_android#87, backlog 486). The
# script binds the USB UDC for the FunctionFS MTP/PTP modes (#254, section 33).
# It runs here under `sh` with its overrides (DOHA_USB_GADGET, DOHA_USB_FFS,
# DOHA_USB_KMSG) pointing into a temp dir, and fake getprop/setprop/log/sleep
# first on PATH: props are files, `log` appends to a file, `sleep` does not
# sleep (and runs an optional hook, to change a property "while waiting").
# A UDC that refuses writes (EBUSY, no such UDC) is a directory here: the
# write fails, the read-back is empty, like the kernel's refusal.
# Not covered: the real configfs (an already-bound UDC that refuses a second
# write); the script has no retry, so there is no "busy once, then OK" case.
# Touches no phone. Run: bash mainline/android/tests/doha-usb-bind-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../device/motorola/amogus_doha_mainline/rootdir/doha_usb_bind.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
cat > "$t/bin/getprop" <<'D'
#!/bin/sh
cat "$T/prop/$1" 2>/dev/null; true
D
cat > "$t/bin/setprop" <<'D'
#!/bin/sh
echo "$1=$2" >> "$T/setprops"; mkdir -p "$T/prop"; printf '%s\n' "$2" > "$T/prop/$1"
D
cat > "$t/bin/log" <<'D'
#!/bin/sh
echo "$*" >> "$T/log"
D
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
n=$(cat "$T/sleeps" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$T/sleeps"
[ -n "$HOOK" ] && [ "$n" = "${HOOK_AT:-1}" ] && eval "$HOOK"
[ "$n" -ge 400 ] && { echo "runaway" >> "$T/log"; kill -9 $PPID; }
exit 0
D
chmod +x "$t/bin"/*
G=$t/g1 FFS=$t/ffs K=$t/kmsg
# new CFG [CTRL]: fresh tree; config, controller prop; UDC file empty
new() {
	rm -rf "$t/prop" "$t/setprops" "$t/log" "$t/sleeps" "$G" "$FFS" "$K"
	mkdir -p "$t/prop" "$G/configs/b.1" "$FFS/mtp" "$FFS/ptp"
	: > "$G/UDC"; : > "$K"
	printf '%s\n' "$1" > "$t/prop/sys.usb.config"
	printf '%s\n' "${2-a600000.dwc3}" > "$t/prop/sys.usb.controller"
}
ep() { : > "$FFS/$1/ep3"; }                       # endpoint appeared
link() { ln -sf "/config/usb_gadget/g1/functions/ffs.$1" "$G/configs/b.1/f1"; }
run() { # run ARGS: HOOK/HOOK_AT optional, from env
	rm -f "$t/rc"
	( T=$t PATH=$t/bin:$PATH DOHA_USB_GADGET=$G DOHA_USB_FFS=$FFS DOHA_USB_KMSG=$K \
	  HOOK=$HOOK HOOK_AT=$HOOK_AT timeout 20 sh "$script" "$@" > /dev/null 2>&1; echo $? > "$t/rc" ) 2>/dev/null
}
udc() { tr -d '\n' < "$G/UDC" 2>/dev/null; }
bound() { grep '^vendor.doha.usb.bound=' "$t/setprops" 2>/dev/null | tail -1 | cut -d= -f2-; }
logc() { grep -c -- "$1" "$t/log" 2>/dev/null; true; }
rc() { cat "$t/rc"; }
unset HOOK HOOK_AT

# bind: endpoint and link present -> UDC written, state reported, exit 0
new ffsmtp; ep mtp; link mtp; run
doha_expect mtp_bound_udc "$(udc)" a600000.dwc3
doha_expect mtp_bound_state "$(bound)" ffsmtp
doha_expect mtp_bound_cleared_first "$(grep -c '^vendor.doha.usb.bound=$' "$t/setprops")" 1
doha_expect mtp_bound_log "$(logc 'bound ffsmtp')" 1
doha_expect mtp_bound_rc "$(rc)" 0
# controller name discovery: whatever sys.usb.controller says is written
new ffsmtp fe123.udc; ep mtp; link mtp; run; doha_expect controller_name "$(udc)" fe123.udc
# ptp: its own endpoint dir, and ",adb" needs f2
new ffsptp; ep ptp; link ptp; run
doha_expect ptp_bound "$(udc) $(bound)" "a600000.dwc3 ffsptp"
new ffsmtp,adb; ep mtp; link mtp; ln -s x "$G/configs/b.1/f2"; run
doha_expect mtp_adb_bound "$(udc) $(bound)" "a600000.dwc3 ffsmtp,adb"
# ",adb" without f2: waits the 2 s (20 sleeps), then binds anyway
new ffsmtp,adb; ep mtp; link mtp; run
doha_expect adb_no_f2_waits_then_binds "$(udc) $(cat "$t/sleeps")" "a600000.dwc3 20"
# link missing entirely: same wait, then bind
new ffsmtp; ep mtp; run; doha_expect no_link_waits_then_binds "$(udc) $(cat "$t/sleeps")" "a600000.dwc3 20"
# link to the wrong function (ptp link, mtp config): waits, binds
new ffsmtp; ep mtp; link ptp; run; doha_expect wrong_link_waits "$(cat "$t/sleeps")" 20
# the endpoint polling: ep3 appears during the wait
new ffsmtp; link mtp; HOOK='touch "$FFS_EP"' HOOK_AT=3 FFS_EP=$FFS/mtp/ep3 run
doha_expect ep_appears_late "$(udc) $(bound)" "a600000.dwc3 ffsmtp"

# no ep3 for 5 s: fall back to adb alone, UDC untouched
new ffsmtp; link mtp; run
doha_expect no_ep_fallback "$(grep '^vendor.usb.config=' "$t/setprops")" "vendor.usb.config=adb"
doha_expect no_ep_udc_untouched "$(udc)" ""
doha_expect no_ep_sleeps "$(cat "$t/sleeps")" 50
doha_expect no_ep_log "$(logc 'fell back to adb')" 1
doha_expect no_ep_no_state "$(bound)" ""
# a config that is not an ffs one: exit at once, nothing touched
for c in adb ncm "" mtp,adb; do
	new "$c"; ep mtp; run; doha_expect "non_ffs_noop[$c]" "$(udc)$(cat "$t/setprops" 2>/dev/null)$(cat "$t/sleeps" 2>/dev/null)$(rc)" 0
done

# UDC refuses the write (a directory: no such UDC / busy): FAILED logged and
# sent to kmsg, no state, no fallback, exit 0
new ffsmtp; ep mtp; link mtp; rm "$G/UDC"; mkdir "$G/UDC"; run
doha_expect udc_refused_state "$(bound)" ""
doha_expect udc_refused_log "$(logc 'UDC bind FAILED for ffsmtp')" 1
doha_expect udc_refused_kmsg "$(grep -c 'UDC bind FAILED' "$K")" 1
doha_expect udc_refused_rc "$(rc)" 0
# already bound to the same controller (re-run): the write is the same name, read-back matches -> reported bound
new ffsmtp; ep mtp; link mtp; echo a600000.dwc3 > "$G/UDC"; run
doha_expect already_bound_same "$(udc) $(bound)" "a600000.dwc3 ffsmtp"
# already bound to another name and the write is refused (modelled by a
# read-only file; skipped as root, which ignores the mode)
new ffsmtp; ep mtp; link mtp; echo other.udc > "$G/UDC"; chmod 444 "$G/UDC"; run
if [ "$(id -u)" != 0 ]; then
	doha_expect busy_other_udc "$(udc) $(bound) $(logc 'UDC bind FAILED')" "other.udc  1"
fi
# empty controller property: the read-back of the empty UDC equals it, so "bound"
# (as the script is written); documented, not endorsed
new ffsmtp ""; ep mtp; link mtp; run; doha_expect empty_controller_reports_bound "$(bound)" ffsmtp

# config changes while waiting for the endpoint: follow the new config
new ffsmtp; ep ptp; link ptp; HOOK='echo ffsptp > "$T/prop/sys.usb.config"' HOOK_AT=1 run
doha_expect switch_while_waiting "$(udc) $(bound) $(logc 'config changed from ffsmtp to ffsptp')" "a600000.dwc3 ffsptp 1"
# ... to a non-ffs config: leave without binding
new ffsmtp; HOOK='echo adb > "$T/prop/sys.usb.config"' HOOK_AT=1 run
doha_expect switch_to_adb_leaves "$(udc)$(bound)$(rc)" 0
# a switch during the wait for the config's links: loop again, bind the new one
new ffsmtp; ep mtp; ep ptp; HOOK='echo ffsptp > "$T/prop/sys.usb.config"' HOOK_AT=5 run
doha_expect switch_during_link_wait "$(bound)" ffsptp
# config flips once per link wait, forever: gives up after 10 changes
new ffsmtp; ep mtp; ep ptp
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
n=$(cat "$T/sleeps" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$T/sleeps"
[ "$n" -ge 400 ] && { echo runaway >> "$T/log"; kill -9 $PPID; }
if [ $((n % 20)) = 10 ]; then c=$(cat "$T/prop/sys.usb.config"); [ "$c" = ffsmtp ] && c=ffsptp || c=ffsmtp; echo $c > "$T/prop/sys.usb.config"; fi
exit 0
D
run
doha_expect flip_gives_up "$(logc 'gave up after 10 config changes') $(logc runaway) $(rc)" "1 0 0"

# verify mode (init's ncm actions): UDC matches -> state set; mismatch -> error only
new ncm; echo a600000.dwc3 > "$G/UDC"; run verify
doha_expect verify_ok "$(bound) $(rc)" "ncm 0"
new ncm; echo other > "$G/UDC"; run verify
doha_expect verify_mismatch "$(bound) $(logc 'UDC bind FAILED for ncm') $(grep -c FAILED "$K") $(rc)" " 1 1 0"
new ncm; run verify; doha_expect verify_unbound "$(bound) $(logc 'UDC bind FAILED')" " 1"
# unbind mode (#254, backlog 710): an empty write (a bare newline), never "none"
new ffsmtp; echo a600000.dwc3 > "$G/UDC"; echo ffsmtp > "$t/prop/vendor.doha.usb.bound"; run unbind
doha_expect unbind_ok "$(udc)|$(bound)|$(logc 'unbound')|$(rc)" "||1|0"
doha_expect unbind_newline_only "$(od -An -c "$G/UDC" | tr -d ' ')" '\n'
new ffsmtp; run unbind; doha_expect unbind_already_unbound "$(udc)|$(logc unbound)|$(rc)" "|1|0"
# the refused write (a directory): FAILED logged and sent to kmsg, exit 1
new ffsmtp; rm "$G/UDC"; mkdir "$G/UDC"; run unbind
doha_expect unbind_refused "$(logc 'UDC unbind FAILED') $(grep -c 'UDC unbind FAILED' "$K") $(logc 'unbound') $(rc)" "1 1 0 1"
# a UDC that stays bound after the write (read-only file; skipped as root)
new ffsmtp; echo a600000.dwc3 > "$G/UDC"; chmod 444 "$G/UDC"; run unbind
if [ "$(id -u)" != 0 ]; then
	doha_expect unbind_stays_bound "$(udc) $(logc 'UDC unbind FAILED') $(rc)" "a600000.dwc3 1 1"
fi
# unbind touches nothing else: no sleeps, no fallback property
doha_expect unbind_no_side_effects "$(cat "$t/sleeps" 2>/dev/null)$(grep vendor.usb.config "$t/setprops" 2>/dev/null)" ""
doha_summary "doha_usb_bind.sh selftest"
