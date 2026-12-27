#!/bin/bash
# Persistent install of mainline on slot B of the test unit (#252, #87 line 3:
# "boot_b and super written once, no bring-up timer, its own userdata,
# survives 5 reboots; how to get back to LineageOS is written down and
# tested once"). Owner's decision 2026-12-24: mainline on slot B without the
# timer, LineageOS stays on slot A; going back = set_active a + userdata wipe.
# Doc: docs/mainline/SLOT-SWITCH-252.md section 10.
#
# Usage: install-slotb.sh [--go [--yes] --battery-pct N --fw-hashes FILE] <image-dir>
#        install-slotb.sh update [--go [--yes] --battery-pct N --fw-hashes FILE] <image-dir>
#        install-slotb.sh return [--go [--yes]]
#        install-slotb.sh selftest
#
# install (default: dry run, prints the plan and makes no fastboot call):
#   checks <image-dir>/boot.img (androidboot.slot_suffix=_b and no other
#   suffix; NO androidboot.doha.timeout: a timer would wipe /data and return
#   every boot) and super_system.img/super_vendor.img; refuses in every mode.
#   --go, phone in fastboot with slot A active: erase userdata, flash
#   system_b/vendor_b (the same commands as `test-boot.sh run ... super`),
#   flash boot_b, check the slot is still a, set_active b, check slot b,
#   reboot. Same preconditions as slot-fallback.sh --go (whose functions it
#   sources): battery 80 %+ and 3900 mV+, firmware hashes A = B, boot.img fits
#   boot_b, a terminal and a typed word before the writes and before set_active.
# return: phone in fastboot (from mainline `adb reboot bootloader`, or
#   vol-down + power): erase userdata, set_active a, check slot a, reboot;
#   then waits for LineageOS's adb and does CLAUDE.md's mobile-data steps
#   (device_provisioning_mobile_data 0, svc data disable) and prints the SIM
#   and rmnet state. Dry run unless --go.
#
# Slot B marked successful (section 10.6, owner 2026-12-25): images built
# after PR slotb-successful-252 link /dev/block/bootdevice during each boot
# without the timer, so vold's markBootSuccessful at boot completion has the
# qti boot HAL set B's "successful" bit (both GPT copies, B's entries only).
# set_active b below gives B 7 tries and clears that bit; the first completed
# boot marks it, and from then on abl counts no starts. A marked B never falls
# back to A by itself, not even in a crash loop: the way back is fastboot
# (Power + Vol-down) and `install-slotb.sh return --go`.
# Older images (up to p1237) mark nothing (the HAL is a silent no-op without
# the link): abl takes one of B's 7 tries per normal start and falls back to
# slot A on the 8th power-on, where LineageOS hangs on mainline's /data
# (#215: `return` fixes it). A test image with
# /metadata/doha/slot_switch_enabled ends such an install at start 8 through
# doha_slot_count (section 8.9); on a marking image that counter stays off.
#
# update: a newer image over a mainline install that already runs from slot
#   B, battery 50 % or more (the install's 80 % is for its GPT writes;
#   update has none). Flashes system_b, vendor_b and boot_b and reboots; keeps /data and the
#   active slot. Refuses unless slot B is active (from slot A, /data belongs
#   to LineageOS: use the install). If the new image doesn't boot, flash the
#   previous image dir the same way, or go back with 'return'.
#
# --yes (owner, 2026-12-26) answers the typed confirmations, so Claude can run
# an install the owner asked for without a terminal. Only with --go; every
# check (serial, slot, image, firmware hashes, battery, the bricking warning)
# stays. Without it a real run still needs a person at a terminal.
#
# Only for <test-unit> (wiping its /data needs no confirmation, CLAUDE.md);
# <himax-unit> and any other serial are refused. Never erases misc, never
# writes vbmeta, dtbo or firmware; the only GPT writes from here are abl's
# own set_active b / set_active a (the image itself then marks B, see above).
# If abl ever prints "risk of bricking HW": stop.
set -u

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=slot-fallback.sh
. "$HERE/slot-fallback.sh"
die() { echo "install-slotb: $*" >&2; exit 1; }
SERIAL=$TEST_SERIAL
ADB_WAIT=${ADB_WAIT:-300}
YES=0

# confirm_write <step> <word>: the typed confirmation, or --yes. YES is set
# only by the option, never taken from the environment.
confirm_write() {
	if [ "$YES" = 1 ]; then echo; echo ">>> WRITE STEP $1 (confirmed by --yes)"; else confirm "$@"; fi
}

# img_words <boot.img>: the androidboot.* words of its command line (first
# 2048 bytes of a v0-v4 header), as test-boot.sh's img_check reads them.
img_words() { head -c 2048 "$1" | tr -c '[:graph:]' '\n' | grep -a '^androidboot\.'; }

# Refuses (exit 1) before any fastboot call, in every mode.
check_install_dir() {
	local d=$1 w f
	[ -d "$d" ] || die "$d is not a directory"
	[ -f "$d/boot.img" ] && [ -r "$d/boot.img" ] || die "no readable $d/boot.img"
	for f in super_system.img super_vendor.img; do
		[ -f "$d/$f" ] && [ -r "$d/$f" ] || die "no readable $d/$f (slot B's super must match boot_b)"
	done
	w=$(img_words "$d/boot.img")
	grep -qx 'androidboot\.slot_suffix=_b' <<< "$w" ||
		die "$d/boot.img has no androidboot.slot_suffix=_b in its command line"
	if grep '^androidboot\.slot_suffix=' <<< "$w" | grep -qvx 'androidboot\.slot_suffix=_b'; then
		die "$d/boot.img has another androidboot.slot_suffix besides _b"
	fi
	if grep -q '^androidboot\.doha\.timeout=' <<< "$w"; then
		die "$d/boot.img still has androidboot.doha.timeout (bring-up timer): it would wipe /data and leave B on every boot. Build without it (CMDLINE_EXTRA without the token, SELINUX_NO_RETURN=1)"
	fi
}

attached() { fastboot devices 2>&1 | grep -aq "^$SERIAL[[:space:]]" || not_attached; }

slot_state() {
	local s
	for s in a b; do
		fb_read getvar slot-retry-count:$s; fb_read getvar slot-successful:$s; fb_read getvar slot-unbootable:$s
	done | grep -a 'slot-' | tr -d '\r'
}

set_active_checked() { # a|b
	fastboot -s "$SERIAL" set_active "$1" 2>&1 | tee /dev/stderr | grep -aqi 'risk of bricking' &&
		die "abl warned about bricking: STOP, do not repeat (docs/mainline/SLOT-SWITCH-252.md section 1)"
	[ "$(cur_slot)" = "$1" ] || die "slot is not $1 after set_active $1: check by hand (getvar current-slot)"
}

plan_install() {
	local d=$1
	echo "== Plan: persistent install on slot B, serial $SERIAL"
	show fastboot devices "# $SERIAL in fastboot"
	show fastboot -s "$SERIAL" getvar current-slot "# must be a"
	show fastboot -s "$SERIAL" getvar partition-size:boot_b "# boot.img must fit"
	echo "-- WRITE userdata (LineageOS and mainline can't share /data)"
	show fastboot -s "$SERIAL" erase userdata
	echo "-- WRITE slot B's super, as test-boot.sh run ... super"
	show fastboot -s "$SERIAL" flash system_b "$d/super_system.img" "# sha256=$(sha "$d/super_system.img")"
	show fastboot -s "$SERIAL" flash vendor_b "$d/super_vendor.img" "# sha256=$(sha "$d/super_vendor.img")"
	echo "-- WRITE boot_b (before set_active b, always)"
	show fastboot -s "$SERIAL" flash boot_b "$d/boot.img" "# sha256=$(sha "$d/boot.img")"
	show fastboot -s "$SERIAL" getvar current-slot "# must still be a"
	echo "-- WRITE GPT slot bits (abl's own set_active; stop on 'risk of bricking HW')"
	show fastboot -s "$SERIAL" set_active b
	show fastboot -s "$SERIAL" getvar current-slot "# expect b: retry 7, not successful"
	show fastboot -s "$SERIAL" reboot "# start 1 of B's 7"
	echo "Images after PR slotb-successful-252 mark B successful when a boot completes"
	echo "(vendor.doha.slotb_mark=done): no fallback to A after that, not even in a crash loop."
	echo "Older images mark nothing: abl falls back to A on the 8th power-on (LineageOS then"
	echo "hangs on mainline's /data). Way back in both cases: fastboot (Power + Vol-down), '$0 return'."
}

plan_return() {
	echo "== Plan: back to LineageOS on slot A, serial $SERIAL"
	show fastboot devices "# $SERIAL in fastboot (adb reboot bootloader, or vol-down + power)"
	echo "-- WRITE userdata (LineageOS hangs on mainline's /data, #215)"
	show fastboot -s "$SERIAL" erase userdata
	echo "-- WRITE GPT slot bits (abl's own set_active)"
	show fastboot -s "$SERIAL" set_active a
	show fastboot -s "$SERIAL" getvar current-slot "# expect a"
	show fastboot -s "$SERIAL" reboot
	echo "-- then, on LineageOS (CLAUDE.md, after every wipe):"
	show adb -s "$SERIAL" shell settings put global device_provisioning_mobile_data 0
	show adb -s "$SERIAL" shell svc data disable
	show adb -s "$SERIAL" shell getprop gsm.sim.operator.alpha
	show adb -s "$SERIAL" shell ip addr "# no rmnet_data* with an address"
}

do_install() {
	local d=$1 go=$2 size sum
	check_install_dir "$d"
	plan_install "$d"
	[ "$go" = 1 ] || { echo; echo "Dry run: nothing was written. --go for the real run."; return 0; }
	attached
	[ "$(cur_slot)" = a ] || die "refusing: current slot is '$(cur_slot)', must be a (a reinstall: 'fastboot -s $SERIAL set_active a' first)"
	size=$(part_size)
	[ -n "$size" ] || die "refusing: couldn't read partition-size:boot_b"
	[ "$(fsize "$d/boot.img")" -le "$size" ] || die "refusing: boot.img larger than boot_b ($size B)"
	problems=$(check_fw_hashes "$FWHASH") || die "refusing: $problems"
	problems=$(check_battery) || die "refusing: $problems"
	echo "slot state before:"; slot_state
	sum=$(sha "$d/boot.img")
	confirm_write "erase userdata, flash system_b, vendor_b, boot_b (boot.img sha256 $sum)" install
	fastboot -s "$SERIAL" erase userdata || die "erase userdata failed; slot A untouched, LineageOS boots on an empty /data"
	fastboot -s "$SERIAL" flash system_b "$d/super_system.img" ||
		die "flash system_b failed; slot A still active, boot_b untouched"
	fastboot -s "$SERIAL" flash vendor_b "$d/super_vendor.img" ||
		die "flash vendor_b failed; system_b already new, slot A still active: rerun the install"
	fastboot -s "$SERIAL" flash boot_b "$d/boot.img" ||
		die "flash boot_b failed; slot A still active: rerun the install, never set_active b now"
	[ "$(cur_slot)" = a ] || die "slot is no longer a after the flashes: stop"
	confirm_write "set_active b (GPT slot bits, both copies)" "set_active b"
	set_active_checked b
	echo "slot state after:"; slot_state
	fastboot -s "$SERIAL" reboot
	echo "Rebooted into mainline (start 1 of 7). Line 3: 5 x 'adb reboot', data kept each time."
}

plan_update() {
	local d=$1
	echo "== Plan: update the mainline install on slot B, /data kept, serial $SERIAL"
	show fastboot devices "# $SERIAL in fastboot (adb reboot bootloader)"
	show fastboot -s "$SERIAL" getvar current-slot "# must be b"
	show fastboot -s "$SERIAL" flash system_b "$d/super_system.img" "# sha256=$(sha "$d/super_system.img")"
	show fastboot -s "$SERIAL" flash vendor_b "$d/super_vendor.img" "# sha256=$(sha "$d/super_vendor.img")"
	show fastboot -s "$SERIAL" flash boot_b "$d/boot.img" "# sha256=$(sha "$d/boot.img")"
	show fastboot -s "$SERIAL" reboot
	echo "No erase, no set_active. Doesn't boot: the previous image dir the same way, or '$0 return'."
}

do_update() {
	local d=$1 go=$2 size sum
	check_install_dir "$d"
	plan_update "$d"
	[ "$go" = 1 ] || { echo; echo "Dry run: nothing was written. --go for the real run."; return 0; }
	attached
	MINPCT=50
	[ "$(cur_slot)" = b ] || die "refusing: current slot is '$(cur_slot)', must be b (from slot A use the install, it wipes /data)"
	size=$(part_size)
	[ -n "$size" ] || die "refusing: couldn't read partition-size:boot_b"
	[ "$(fsize "$d/boot.img")" -le "$size" ] || die "refusing: boot.img larger than boot_b ($size B)"
	problems=$(check_fw_hashes "$FWHASH") || die "refusing: $problems"
	problems=$(check_battery) || die "refusing: $problems"
	echo "slot state before:"; slot_state
	sum=$(sha "$d/boot.img")
	confirm_write "flash system_b, vendor_b, boot_b, keep /data (boot.img sha256 $sum)" update
	fastboot -s "$SERIAL" flash system_b "$d/super_system.img" ||
		die "flash system_b failed: slot B is incomplete, rerun the update before any reboot"
	fastboot -s "$SERIAL" flash vendor_b "$d/super_vendor.img" ||
		die "flash vendor_b failed: slot B is incomplete, rerun the update before any reboot"
	fastboot -s "$SERIAL" flash boot_b "$d/boot.img" ||
		die "flash boot_b failed: slot B is incomplete, rerun the update before any reboot"
	[ "$(cur_slot)" = b ] || die "slot is no longer b after the flashes: stop"
	echo "slot state after:"; slot_state
	fastboot -s "$SERIAL" reboot
	echo "Rebooted into the updated mainline on slot B, /data kept."
}

do_return() {
	local go=$1 t=0
	plan_return
	[ "$go" = 1 ] || { echo; echo "Dry run: nothing was written. --go for the real run."; return 0; }
	attached
	confirm_write "erase userdata, set_active a, reboot" return
	fastboot -s "$SERIAL" erase userdata || die "erase userdata failed: slot unchanged; retry"
	set_active_checked a
	fastboot -s "$SERIAL" reboot
	while ! adb devices 2>/dev/null | tr -d '\r' | grep -q "^$SERIAL[[:space:]]device"; do
		[ "$t" -ge "$ADB_WAIT" ] && { echo "no adb after $ADB_WAIT s: do the mobile-data steps above by hand"; return 1; }
		sleep 5; t=$((t + 5))
	done
	# adb is up long before the settings and phone services are
	until [ "$(adb -s "$SERIAL" shell getprop sys.boot_completed 2>/dev/null </dev/null | tr -d '\r')" = 1 ]; do
		[ "$t" -ge "$ADB_WAIT" ] && { echo "boot not completed after $ADB_WAIT s: do the mobile-data steps above by hand"; return 1; }
		sleep 5; t=$((t + 5))
	done
	adb -s "$SERIAL" shell 'settings put global device_provisioning_mobile_data 0; svc data disable'
	echo "SIM: $(adb -s "$SERIAL" shell getprop gsm.sim.operator.alpha | tr -d '\r')"
	echo "rmnet with an address (must be empty):"
	adb -s "$SERIAL" shell ip addr | tr -d '\r' | awk '/^[0-9]+: /{i=$2} /inet/ && i ~ /^rmnet_data/{print i, $2}'
	echo "LineageOS on slot A, /data wiped. It marks A successful at boot completion."
}

inst_selftest() {
	local rc rc2 fail=0 self
	t=$(mktemp -d) || exit 1
	trap 'rm -rf "$t"' EXIT
	mkdir "$t/bin" "$t/img" "$t/timer" "$t/nosuper"
	cat > "$t/bin/fastboot" <<SHIM
#!/bin/bash
echo "\$*" >> "$t/calls"
case "\$*" in
 devices) [ -e "$t/nodev" ] || echo "TESTUNIT01	fastboot" ;;
 *current-slot) echo "current-slot: \$(cat "$t/slot" 2>/dev/null || echo "\${FAKE_SLOT:-a}")" >&2 ;;
 *set_active*) [ -n "\${FAKE_BRICK:-}" ] && echo "There is risk of bricking HW" >&2; echo "\${@: -1}" > "$t/slot"; echo OKAY >&2 ;;
 *battery-voltage) echo "battery-voltage: \${FAKE_MV:-4100}" >&2 ;;
 *partition-size:boot_b) echo "partition-size:boot_b: 0x4000000" >&2 ;;
 *getvar*) echo "(bootloader) fake" >&2 ;;
 *) echo "OKAY" >&2 ;;
esac
SHIM
	cat > "$t/bin/adb" <<SHIM
#!/bin/bash
echo "adb \$*" >> "$t/calls"
case "\$*" in devices) printf 'List\nTESTUNIT01\tdevice\n' ;; *operator.alpha*) echo DataSIM ;; *boot_completed*) echo 1 ;; *ip\ addr*) echo "5: rmnet_data0: <UP>" ;; esac
SHIM
	chmod +x "$t/bin/fastboot" "$t/bin/adb"
	mkimg() { { printf 'ANDROID!'; head -c 40 /dev/zero; printf '%s' "$2"; head -c 4000 /dev/zero; } > "$1/boot.img"
		echo sys > "$1/super_system.img"; echo ven > "$1/super_vendor.img"; }
	mkimg "$t/img" 'console=ttyMSM0 androidboot.slot_suffix=_b androidboot.selinux=enforcing'
	mkimg "$t/timer" 'console=ttyMSM0 androidboot.slot_suffix=_b androidboot.doha.timeout=600'
	mkimg "$t/nosuper" 'androidboot.slot_suffix=_b'; rm "$t/nosuper/super_vendor.img"
	mkdir "$t/slota"; mkimg "$t/slota" 'androidboot.slot_suffix=_a'
	for p in modem aop xbl tz hyp devcfg; do for sl in a b; do echo "$(printf '%s' "$p" | sha256sum | cut -d' ' -f1)  ${p}_$sl"; done; done > "$t/fw.ok"
	self=$(readlink -f "${BASH_SOURCE[0]}")
	ok() { echo "ok   $1"; }
	bad() { echo "FAIL $1"; fail=1; }
	writes() { grep -Ecq '(^| )(flash|set_active|reboot|erase|format|oem)( |$)' "$t/calls" 2>/dev/null; }
	export PATH="$t/bin:$PATH"
	G=(--battery-pct 90 --fw-hashes "$t/fw.ok")
	go() { ( TESTMODE=1; main_install --go "$@" ); }

	: > "$t/calls"; "$self" "$t/img" > "$t/o1" 2>&1; rc=$?
	if [ $rc = 0 ] && [ ! -s "$t/calls" ] && grep -q 'set_active b' "$t/o1"; then ok "dry run: plan printed, no fastboot call"; else bad "dry run (rc=$rc)"; fi
	for c in timer:doha.timeout nosuper:super_vendor slota:slot_suffix=_b; do
		: > "$t/calls"; "$self" "$t/${c%%:*}" > "$t/o2" 2>&1; rc=$?
		if [ $rc != 0 ] && [ ! -s "$t/calls" ] && grep -q "${c#*:}" "$t/o2"; then ok "image '${c%%:*}' refused before any call"; else bad "image ${c%%:*} (rc=$rc)"; fi
	done
	for s in HIMAXUNIT1 OTHER123; do
		: > "$t/calls"; "$self" --serial $s "$t/img" > "$t/o3" 2>&1; rc=$?
		if [ $rc != 0 ] && [ ! -s "$t/calls" ]; then ok "serial $s refused, no call"; else bad "serial $s"; fi
	done
	touch "$t/nodev"; : > "$t/calls"; go "${G[@]}" "$t/img" <<< install > "$t/o4" 2>&1; rc=$?
	if [ $rc != 0 ] && ! grep -q getvar "$t/calls" && ! writes; then ok "--go, unit not in fastboot: refused"; else bad "--go no device"; fi
	: > "$t/calls"; ( TESTMODE=1; main_install return --go ) <<< return > "$t/o4b" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "return --go, unit not in fastboot: refused"; else bad "return no device"; fi
	rm "$t/nodev"
	: > "$t/calls"; "$self" --go "${G[@]}" "$t/img" <<< install > "$t/o5" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes && grep -q 'interactive terminal' "$t/o5"; then ok "--go without terminal: no write"; else bad "--go no tty (rc=$rc)"; fi
	: > "$t/calls"; FAKE_SLOT=b go "${G[@]}" "$t/img" <<< install > "$t/o6" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "--go with slot b active refused"; else bad "--go slot b"; fi
	: > "$t/calls"; go --battery-pct 70 --fw-hashes "$t/fw.ok" "$t/img" <<< install > "$t/o7" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes && grep -q 'below 80' "$t/o7"; then ok "--go at 70% refused"; else bad "battery"; fi
	: > "$t/calls"; go --battery-pct 90 "$t/img" <<< install > "$t/o8" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes && grep -q 'fw-hashes' "$t/o8"; then ok "--go without firmware hashes refused"; else bad "fw hashes"; fi
	: > "$t/calls"; go "${G[@]}" "$t/img" <<< nope > "$t/o9" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "--go, wrong confirmation: no write"; else bad "confirm"; fi
	rm -f "$t/slot"; : > "$t/calls"; go "${G[@]}" "$t/img" <<< $'install\nnope' > "$t/o10" 2>&1; rc=$?
	if [ $rc != 0 ] && ! grep -q set_active "$t/calls" && grep -q 'flash boot_b' "$t/calls"; then ok "--go, set_active not confirmed: flashed, slot left at a"; else bad "set_active confirm"; fi
	rm -f "$t/slot"; : > "$t/calls"; FAKE_BRICK=1 go "${G[@]}" "$t/img" <<< $'install\nset_active b' > "$t/o11" 2>&1; rc=$?
	if [ $rc != 0 ] && ! grep -q 'reboot' "$t/calls" && grep -q 'STOP' "$t/o11"; then ok "brick warning: stopped before reboot"; else bad "brick warning"; fi
	rm -f "$t/slot"; : > "$t/calls"; go "${G[@]}" "$t/img" <<< $'install\nset_active b' > "$t/o12" 2>&1; rc=$?
	order=$(grep -oE '(erase userdata|flash system_b|flash vendor_b|flash boot_b|set_active b|reboot)( |$)' "$t/calls" | sed 's/ $//' | tr '\n' ,)
	if [ $rc = 0 ] && [ "$order" = "erase userdata,flash system_b,flash vendor_b,flash boot_b,set_active b,reboot," ] &&
		! grep -Eq 'set_active a|erase misc|vbmeta|dtbo' "$t/calls"; then ok "--go: wipe, super, boot_b, set_active b, reboot in that order"; else bad "--go order ($order, rc=$rc)"; fi
	: > "$t/calls"; "$self" return > "$t/o13" 2>&1; rc=$?
	if [ $rc = 0 ] && [ ! -s "$t/calls" ] && grep -q 'set_active a' "$t/o13"; then ok "return dry run: no call"; else bad "return dry run"; fi
	echo b > "$t/slot"; : > "$t/calls"; ( TESTMODE=1; ADB_WAIT=5; main_install return --go ) <<< return > "$t/o14" 2>&1; rc=$?
	order=$(grep -oE '(erase userdata|set_active a|reboot|svc data disable)$' "$t/calls" | tr '\n' ,)
	if [ $rc = 0 ] && [ "$order" = "erase userdata,set_active a,reboot,svc data disable," ] &&
		! grep -Eq 'flash|erase misc|set_active b' "$t/calls" && grep -q 'SIM: DataSIM' "$t/o14"; then ok "return --go: wipe, set_active a, reboot, mobile data off"; else bad "return --go ($order, rc=$rc)"; fi
	rm -f "$t/slot"; : > "$t/calls"; "$self" --go --yes "${G[@]}" "$t/img" < /dev/null > "$t/o15" 2>&1; rc=$?
	order=$(grep -oE '(erase userdata|flash system_b|flash vendor_b|flash boot_b|set_active b|reboot)( |$)' "$t/calls" | sed 's/ $//' | tr '\n' ,)
	if [ $rc = 0 ] && [ "$order" = "erase userdata,flash system_b,flash vendor_b,flash boot_b,set_active b,reboot," ]; then ok "--go --yes without terminal: full install"; else bad "--go --yes ($order, rc=$rc)"; fi
	rm -f "$t/slot"; : > "$t/calls"; "$self" --go --yes --battery-pct 70 --fw-hashes "$t/fw.ok" "$t/img" < /dev/null > "$t/o16" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "--yes keeps the battery check"; else bad "--yes battery"; fi
	: > "$t/calls"; "$self" --yes "$t/img" < /dev/null > "$t/o17" 2>&1; rc=$?
	if [ $rc != 0 ] && [ ! -s "$t/calls" ]; then ok "--yes without --go refused"; else bad "--yes without --go"; fi
	: > "$t/calls"; YES=1 "$self" --go "${G[@]}" "$t/img" < /dev/null > "$t/o18" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "YES=1 in the environment changes nothing"; else bad "YES from environment"; fi
	echo b > "$t/slot"; : > "$t/calls"; ADB_WAIT=5 "$self" return --go --yes < /dev/null > "$t/o19" 2>&1; rc=$?
	if [ $rc = 0 ] && grep -q 'set_active a' "$t/calls" && grep -q 'svc data disable' "$t/calls"; then ok "return --go --yes without terminal"; else bad "return --go --yes (rc=$rc)"; fi
	echo b > "$t/slot"; : > "$t/calls"; "$self" update --go --yes "${G[@]}" "$t/img" < /dev/null > "$t/o20" 2>&1; rc=$?
	order=$(grep -oE '(flash system_b|flash vendor_b|flash boot_b|reboot)( |$)' "$t/calls" | sed 's/ $//' | tr '\n' ,)
	if [ $rc = 0 ] && [ "$order" = "flash system_b,flash vendor_b,flash boot_b,reboot," ] && ! grep -Eq 'erase|set_active|format' "$t/calls"; then ok "update --go: super, boot_b, reboot; no erase, no set_active"; else bad "update ($order, rc=$rc)"; fi
	echo a > "$t/slot"; : > "$t/calls"; "$self" update --go --yes "${G[@]}" "$t/img" < /dev/null > "$t/o21" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "update with slot a active refused"; else bad "update slot a"; fi
	echo b > "$t/slot"; : > "$t/calls"; "$self" update --go "${G[@]}" "$t/img" < /dev/null > "$t/o22" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "update --go without terminal or --yes: no write"; else bad "update no tty"; fi
	: > "$t/calls"; "$self" update "$t/timer" > "$t/o23" 2>&1; rc=$?; "$self" update "$t/img" > "$t/o24" 2>&1; rc2=$?
	if [ $rc != 0 ] && [ $rc2 = 0 ] && [ ! -s "$t/calls" ]; then ok "update: timer image refused, dry run makes no call"; else bad "update dry run"; fi
	: > "$t/calls"; "$self" update --go --yes --battery-pct 49 --fw-hashes "$t/fw.ok" "$t/img" < /dev/null > "$t/o25" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes && grep -q 'below 50' "$t/o25"; then ok "update at 49% refused"; else bad "update 49%"; fi
	: > "$t/calls"; "$self" update --go --yes --battery-pct 50 --fw-hashes "$t/fw.ok" "$t/img" < /dev/null > "$t/o26" 2>&1; rc=$?
	if [ $rc = 0 ] && grep -q 'flash boot_b' "$t/calls"; then ok "update at 50% runs"; else bad "update 50%"; fi
	[ $fail = 0 ] && echo "selftest passed" || { echo "selftest FAILED"; exit 1; }
}

main_install() {
	local go=0 dir= ret=0 upd=0
	while [ $# -gt 0 ]; do
		case $1 in
		return) ret=1 ;;
		update) upd=1 ;;
		--go) go=1 ;;
		--yes) YES=1 ;;
		--serial) shift; SERIAL=${1:-} ;;
		--battery-pct) shift; BATPCT=${1:-} ;;
		--fw-hashes) shift; FWHASH=${1:-} ;;
		-h|--help) sed -n '2,61p' "$HERE/install-slotb.sh"; exit 0 ;;
		-*) die "unknown option $1" ;;
		*) dir=$1 ;;
		esac
		shift
	done
	if [ "$SERIAL" = HIMAXUNIT1 ]; then echo "refusing serial $SERIAL: the daily-use phone, never touched" >&2; exit 2; fi
	[ "$SERIAL" = "$TEST_SERIAL" ] || { echo "refusing serial '$SERIAL': only $TEST_SERIAL (the test unit) is allowed" >&2; exit 2; }
	[ "$YES" = 0 ] || [ "$go" = 1 ] || die "--yes only goes with --go"
	[ "$ret$upd" != 11 ] || die "return and update don't go together"
	if [ "$ret" = 1 ]; then do_return "$go"; return; fi
	[ -n "$dir" ] || die "usage: $0 [--go --battery-pct N --fw-hashes FILE] <image-dir> | update [same options] <image-dir> | return [--go] | selftest"
	if [ "$upd" = 1 ]; then do_update "$dir" "$go"; return; fi
	do_install "$dir" "$go"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
	[ "${1:-}" = selftest ] && { inst_selftest; exit; }
	main_install "$@"
fi
