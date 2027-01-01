#!/bin/bash
# Persistent install of mainline on slot B of the test unit (#252, #87 line 3:
# "boot_b and super written once, no bring-up timer, its own userdata,
# survives 5 reboots; how to get back to LineageOS is written down and
# tested once"). Owner's decision 2026-12-24: mainline on slot B without the
# timer, LineageOS stays on slot A; going back = set_active a + userdata wipe.
# Doc: docs/mainline/SLOT-SWITCH-252.md section 10.
#
# Usage: install-slotb.sh [--go [--yes] --battery-pct N --fw-hashes FILE] <image-dir>
#        install-slotb.sh update [--go [--yes] --battery-pct N --fw-hashes FILE] [--clear-bcb | --no-bcb-check] [--erase-data] <image-dir>
#        install-slotb.sh return [--go [--yes]]
#        install-slotb.sh check-backup --backup DIR --fw-reference FILE [--serial S]
#        install-slotb.sh selftest
#   On the daily-use Himax phone (below) every mode also needs
#   --serial S --i-have-the-owners-ok --backup DIR --fw-reference FILE,
#   and --fw-hashes is refused.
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
#   Start it with mainline RUNNING and root over adb, not in fastboot (#1080):
#   it first reads the bootloader message (BCB, first 2 KiB of misc), which
#   fastboot can't. Images up to p1258 had no recovery, so an old "Erase all
#   data" could leave a wipe request there; the first start of an image with
#   recovery would carry it out without asking. A request, or a BCB that can't
#   be read, refuses. --clear-bcb zeroes those 2 KiB, checks them and goes on.
#   It also refuses an image that can't use this /data: images after p1261
#   don't encrypt it, older ones do (#1093), and neither starts on the other's.
#   --erase-data erases userdata just before the flash instead (not on the
#   daily-use phone).
#   --no-bcb-check is for an Android that no longer starts (phone in fastboot):
#   it needs the typed word UNCHECKED at a terminal, --yes or not, because
#   /data may be wiped.
#
# --yes (owner, 2026-12-26) answers the typed confirmations, so Claude can run
# an install the owner asked for without a terminal. Only with --go; every
# check (serial, slot, image, firmware hashes, battery, the bricking warning)
# stays. Without it a real run still needs a person at a terminal.
#
# The daily-use Himax phone (#87 line 12), a borrowed one:
# refused unless --i-have-the-owners-ok is given with its --serial. Its
# present system, its own ROM, runs from slot B, and slot A an older ROM with
# older firmware. So there:
#   - install wants slot b active and never calls set_active: the flash of
#     boot_b already gives B 7 tries, as in every `update` on the test unit;
#   - "firmware A = B" becomes "every firmware partition of slot B equals
#     --fw-reference", the test unit's backup SHA256SUMS;
#   - --backup is a folder of dump-partitions.sh, checked in full (also in
#     the dry run) before anything is written;
#   - the erase needs the typed word ERASE at a terminal, --yes or not;
#   - update needs the note the install leaves in --backup: before the
#     install slot b is active too, but /data is its own ROM's;
#   - return is refused: nothing prepares a way back (owner, 2026-12-30).
# check-backup: only the desk checks of --backup and --fw-reference, no phone.
#
# Otherwise only for TESTUNIT01 (wiping its /data needs no confirmation,
# CLAUDE.md); any other serial is refused. Never erases misc, never
# writes vbmeta, dtbo or firmware; the only GPT writes from here are abl's
# own set_active b / set_active a (the image itself then marks B, see above).
# If abl ever prints "risk of bricking HW": stop.
set -u

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=slot-fallback.sh
. "$HERE/slot-fallback.sh"
# shellcheck source=lib/doha-backup.sh
. "$HERE/lib/doha-backup.sh"
die() { echo "install-slotb: $*" >&2; exit 1; }
SERIAL=$TEST_SERIAL
HIMAX_SERIAL=HIMAXUNIT1
# Set only by main_install, never taken from the environment.
HIMAX=0 OWNERS_OK=0 BACKUP='' FWREF=''
# dtbo and vbmeta of that phone's own ROM, which stay in slot B of the Himax phone:
# the desk check that mainline's boot and super can start with them holds for
# these files only.
ROM_DTBO=0000000000000000000000000000000000000000000000000000000000000000 # placeholder in this public copy: put your ROM's here
ROM_VBMETA=0000000000000000000000000000000000000000000000000000000000000000 # the same
INSTALLED_NOTE=mainline-installed.txt
ADB_WAIT=${ADB_WAIT:-300}
YES=0 CLEAR_BCB=0 NO_BCB=0 ERASE_DATA=0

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

attached() {
	fastboot devices 2>&1 | grep -aq "^$SERIAL[[:space:]]" && return 0
	[ "$HIMAX" = 1 ] && { echo "refusing: $SERIAL is not attached in fastboot; no other phone is driven" >&2; exit 2; }
	not_attached
}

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

# getvar_b <name>: value of a slot-<name>:b variable
getvar_b() { fb_read getvar "slot-$1:b" | tr -d '\r' | sed -n "s/^.*slot-$1:b: *\([a-z0-9]*\).*/\1/p" | head -1; }

# himax_backup_checks: all desk checks of the backup; prints every problem.
himax_backup_checks() {
	local bad=0
	[ -n "$BACKUP" ] || { echo "no --backup DIR given (dump-partitions.sh makes it)"; bad=1; }
	[ -n "$FWREF" ] || { echo "no --fw-reference FILE given (the test unit's backup SHA256SUMS)"; bad=1; }
	[ $bad = 0 ] || return 1
	bk_verify "$BACKUP" "$SERIAL" "$FWREF" || return 1
	bk_fw "$BACKUP" "$FWREF" || bad=1
	if [ "$SERIAL" = "$HIMAX_SERIAL" ]; then
		bk_other_phone "$BACKUP" "$FWREF" || bad=1
		bk_rom_slot_b "$BACKUP" "$ROM_DTBO" "$ROM_VBMETA" || bad=1
	fi
	return $bad
}

do_check_backup() {
	local problems
	problems=$(himax_backup_checks) || die "refusing the backup: $problems"
	echo "Backup complete: $(grep -c . "$BACKUP/SHA256SUMS") files read back, every sum right; $(grep -h dumped "$BACKUP/info.txt" 2> /dev/null)"
	echo "Firmware of slot B equals the reference: $(wc -w <<< "$BK_FW") partitions."
}

plan_install_himax() {
	local d=$1
	echo "== Plan: install over the phone's own ROM in slot B, serial $SERIAL"
	echo "-- backup $BACKUP read back in full, its slot B firmware compared with $FWREF"
	show fastboot devices "# $SERIAL in fastboot"
	show fastboot -s "$SERIAL" getvar current-slot "# must be b"
	show fastboot -s "$SERIAL" getvar slot-unbootable:b "# must be no"
	show fastboot -s "$SERIAL" getvar partition-size:boot_b "# boot.img must fit"
	echo "-- WRITE userdata, after the typed word ERASE: everything of the user is gone"
	show fastboot -s "$SERIAL" erase userdata
	echo "-- WRITE slot B's super and boot"
	show fastboot -s "$SERIAL" flash system_b "$d/super_system.img" "# sha256=$(sha "$d/super_system.img")"
	show fastboot -s "$SERIAL" flash vendor_b "$d/super_vendor.img" "# sha256=$(sha "$d/super_vendor.img")"
	show fastboot -s "$SERIAL" flash boot_b "$d/boot.img" "# sha256=$(sha "$d/boot.img")"
	show fastboot -s "$SERIAL" getvar current-slot "# still b, bootable, tries left"
	show fastboot -s "$SERIAL" reboot
	echo "No set_active (b is the active slot), dtbo_b and vbmeta_b stay its own ROM's. No way back is prepared."
}

do_install_himax() {
	local d=$1 go=$2 size sum problems tries
	local again="slot B is incomplete and is the slot that starts: DON'T reboot, run the same command again"
	check_install_dir "$d"
	plan_install_himax "$d"
	echo; echo "Checking the backup (reads all of it)..."
	do_check_backup
	[ "$go" = 1 ] || { echo; echo "Dry run: nothing was written. --go for the real run."; return 0; }
	[ -w "$BACKUP" ] || die "refusing: can't write the install note into $BACKUP"
	attached
	[ "$(cur_slot)" = b ] || die "refusing: current slot is '$(cur_slot)', expected b (the running ROM)"
	[ "$(getvar_b unbootable)" = no ] || die "refusing: slot-unbootable:b is '$(getvar_b unbootable)', must be no"
	size=$(part_size)
	[ -n "$size" ] || die "refusing: couldn't read partition-size:boot_b"
	[ "$(fsize "$d/boot.img")" -le "$size" ] || die "refusing: boot.img larger than boot_b ($size B)"
	problems=$(check_battery) || die "refusing: $problems"
	echo "slot state before:"; slot_state
	sum=$(sha "$d/boot.img")
	cat <<'EOT'

############################################################################
 This ERASES the user's data on this phone, for good. The partition backup
 does NOT contain it, and there is no way back to the old system.
 Only go on if all of this is on the PC and was opened there today:
   - messenger apps: a local backup of today
   - photos and other files
   - contacts (.vcf), and SMS if wanted
   - 2FA: a login tried from another device
   - the list of apps, backup passwords, the SIM's PIN and PUK
############################################################################
EOT
	# confirm, not confirm_write: --yes never answers this one
	confirm "erase userdata, flash system_b, vendor_b, boot_b (boot.img sha256 $sum)" ERASE
	fastboot -s "$SERIAL" erase userdata || die "erase userdata failed: nothing was flashed. Don't start the phone, run the same command again"
	fastboot -s "$SERIAL" flash system_b "$d/super_system.img" || die "flash system_b failed: $again"
	fastboot -s "$SERIAL" flash vendor_b "$d/super_vendor.img" || die "flash vendor_b failed: $again"
	fastboot -s "$SERIAL" flash boot_b "$d/boot.img" || die "flash boot_b failed: $again"
	echo "slot state after:"; slot_state
	[ "$(cur_slot)" = b ] || die "slot is no longer b after the flashes: stop, don't reboot"
	tries=$(getvar_b retry-count)
	case $tries in [1-7]) ;; *) [ "$(getvar_b successful)" = yes ] || die "slot b has '$tries' tries left and isn't successful: stop, don't reboot" ;; esac
	[ "$(getvar_b unbootable)" = no ] || die "slot b is marked unbootable: stop, don't reboot"
	{ echo "serial $SERIAL"; date -u '+installed %FT%TZ'; echo "boot $sum"; } > "$BACKUP/$INSTALLED_NOTE" ||
		echo "WARNING: no note in $BACKUP: 'update' will refuse this phone until it is there" >&2
	fastboot -s "$SERIAL" reboot
	echo "Rebooted into mainline. No SIM until setup is done and mobile data is off."
}

# himax_update_checks: slot b active doesn't prove that mainline runs there
himax_update_checks() {
	[ -n "$BACKUP" ] && [ -n "$FWREF" ] || { echo "no --backup DIR and --fw-reference FILE given"; return 1; }
	bk_serial "$BACKUP" "$SERIAL" || return 1
	grep -qx "serial $SERIAL" "$BACKUP/$INSTALLED_NOTE" 2> /dev/null ||
		{ echo "no $INSTALLED_NOTE for this phone in $BACKUP: slot B may still hold its own ROM and the user's data"; return 1; }
	bk_other_phone "$BACKUP" "$FWREF" && bk_fw "$BACKUP" "$FWREF"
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

# read_bcb <file>: the first 2 KiB of misc from the running Android. Prints the
# problem and returns 1 when it can't.
read_bcb() {
	local st
	st=$(timeout 10 adb -s "$SERIAL" get-state 2> /dev/null < /dev/null | tr -d '\r')
	[ "$st" = device ] || { echo "no running Android on adb (state '${st:-none}')"; return 1; }
	if [ "$(adb_root_id)" != 0 ]; then
		timeout 10 adb -s "$SERIAL" root > /dev/null 2>&1 < /dev/null
		sleep "${ADB_ROOT_WAIT:-3}"
		timeout 30 adb -s "$SERIAL" wait-for-device < /dev/null
	fi
	[ "$(adb_root_id)" = 0 ] || { echo "no root over adb (Developer options, Rooted debugging)"; return 1; }
	timeout 30 adb -s "$SERIAL" exec-out 'dd if=/dev/block/by-name/misc bs=2048 count=1 2>/dev/null' > "$1" < /dev/null
	[ "$(fsize "$1")" = 2048 ] || { echo "read $(fsize "$1") bytes of misc instead of 2048"; return 1; }
}
adb_root_id() { timeout 10 adb -s "$SERIAL" shell id -u 2> /dev/null < /dev/null | tr -d '\r'; }

# bcb_idle <file>: true when nothing is asked for. "bootonce-bootloader" is what
# `adb reboot bootloader` itself writes. Byte 32 on: status, arguments, stage,
# reserved (recovery's start counter).
bcb_idle() {
	case $(head -c 32 "$1" | tr -d '\0') in ''|bootonce-bootloader) ;; *) return 1 ;; esac
	[ "$(tail -c +33 "$1" | tr -d '\0' | wc -c)" = 0 ]
}

# data_gate: refuses an image that can't use the phone's /data. From the
# running Android; nothing was written yet.
data_gate() {
	local state kind
	[ "$NO_BCB$ERASE_DATA" = 00 ] || return 0
	state=$(timeout 10 adb -s "$SERIAL" shell getprop ro.crypto.state 2> /dev/null < /dev/null | tr -d '\r')
	case $state in
	encrypted) kind=encrypted ;;
	unsupported|unencrypted) kind=plain ;;
	*) die "refusing: can't tell whether /data is encrypted (ro.crypto.state '$state'). Start mainline and run this again from there" ;;
	esac
	[ "$kind" = "$IMGDATA" ] ||
		die "refusing: this image needs a /data that is $IMGDATA, the phone's is $kind: it would not start. --erase-data erases userdata first: everything on the phone is lost"
}

# bcb_gate: leaves the phone in fastboot with an idle BCB, or refuses.
bcb_gate() {
	local f why t=0
	if [ "$NO_BCB" = 1 ]; then
		[ "$ERASE_DATA" = 1 ] || echo "/data is NOT checked: an image that is $IMGDATA doesn't start if the phone's /data isn't."
		echo "The BCB is NOT checked: if misc holds a wipe request, an image with recovery wipes /data at its first start."
		# confirm, not confirm_write: --yes never answers this one
		confirm "go on without knowing" UNCHECKED
		return
	fi
	f=$(mktemp) || die "no temp file"
	why=$(read_bcb "$f") || { rm -f "$f"; die "refusing: can't read the bootloader message in misc: $why. Start mainline and run this again from there; if it no longer starts: --no-bcb-check"; }
	if ! bcb_idle "$f"; then
		echo "misc's bootloader message (first 2 KiB) holds a request:"
		tr '\0' '\n' < "$f" | LC_ALL=C tr -c '[:print:]\n' '?' | grep . | sed 's/^/    /'
		[ "$CLEAR_BCB" = 1 ] || { rm -f "$f"; die "refusing: recovery in the new image would carry this out at its first start (--wipe_data: wipe /data without asking). --clear-bcb clears only these 2 KiB"; }
		confirm_write "clear the first 2 KiB of misc" clear
		timeout 30 adb -s "$SERIAL" shell 'dd if=/dev/zero of=/dev/block/by-name/misc bs=2048 count=1 conv=notrunc,fsync' > /dev/null 2>&1 < /dev/null
		why=$(read_bcb "$f") || { rm -f "$f"; die "can't read misc back after clearing it: $why. Nothing was flashed"; }
		[ "$(tr -d '\0' < "$f" | wc -c)" = 0 ] || { rm -f "$f"; die "misc's first 2 KiB are not zero after clearing them. Nothing was flashed"; }
		echo "Cleared and read back: 2 KiB of zeroes."
	else
		echo "misc's bootloader message: nothing asked for."
	fi
	rm -f "$f"
	timeout 30 adb -s "$SERIAL" reboot bootloader < /dev/null || die "adb reboot bootloader failed. Nothing was flashed"
	until fastboot devices 2> /dev/null | grep -aq "^$SERIAL[[:space:]]"; do
		[ "$t" -ge "${FB_WAIT:-90}" ] && die "not in fastboot after $t s. Nothing was flashed"
		sleep 1; t=$((t + 1))
	done
}

plan_update() {
	local d=$1
	echo "== Plan: update the mainline install on slot B, /data $KEPT, serial $SERIAL"
	echo "-- this image needs a /data that is $IMGDATA (ro.crypto.state of the running mainline is compared)"
	if [ "$NO_BCB" = 1 ]; then
		echo "-- phone already in fastboot; misc is NOT checked for a wipe request (typed word)"
	else
		show adb -s "$SERIAL" exec-out "dd if=/dev/block/by-name/misc bs=2048 count=1" "# from running mainline, as root: no request for recovery"
		[ "$CLEAR_BCB" = 1 ] && echo "-- WRITE only if there is one: zeroes over these 2 KiB, read back"
		show adb -s "$SERIAL" reboot bootloader
	fi
	show fastboot devices "# $SERIAL in fastboot"
	show fastboot -s "$SERIAL" getvar current-slot "# must be b"
	[ "$ERASE_DATA" = 0 ] || show fastboot -s "$SERIAL" erase userdata "# everything on the phone is lost"
	show fastboot -s "$SERIAL" flash system_b "$d/super_system.img" "# sha256=$(sha "$d/super_system.img")"
	show fastboot -s "$SERIAL" flash vendor_b "$d/super_vendor.img" "# sha256=$(sha "$d/super_vendor.img")"
	show fastboot -s "$SERIAL" flash boot_b "$d/boot.img" "# sha256=$(sha "$d/boot.img")"
	show fastboot -s "$SERIAL" reboot
	echo "$([ "$ERASE_DATA" = 1 ] || echo "No erase, no set_active. ")Doesn't boot: the previous image dir the same way$([ "$HIMAX" = 1 ] || echo ", or '$0 return'")."
}

do_update() {
	local d=$1 go=$2 size sum IMGDATA KEPT=kept
	check_install_dir "$d"
	[ "$ERASE_DATA" = 0 ] || KEPT=ERASED
	IMGDATA=$(python3 -I "$HERE/lib/image-data.py" "$d/boot.img") || die "refusing: can't read how $d/boot.img uses /data"
	# Google apps over a /data that started without them (or the other way
	# round) get no permissions, and setup never runs. fastboot can't tell
	# what is installed, so the caller has to say it.
	if [ -e "$d/DO-NOT-PUBLISH.txt" ] && [ "${GAPPS_INSTALLED:-0}$ERASE_DATA" = 00 ]; then
		die "refusing: $d has Google apps; an update keeps /data. Install it with a wipe, or set GAPPS_INSTALLED=1 if slot B already runs a -gapps image"
	fi
	plan_update "$d"
	if [ "$HIMAX" = 1 ]; then problems=$(himax_update_checks) || die "refusing: $problems"; fi
	[ "$go" = 1 ] || { echo; echo "Dry run: nothing was written. --go for the real run."; return 0; }
	# what needs no phone first, so that a refusal leaves it in Android
	if [ "$HIMAX" = 0 ]; then problems=$(check_fw_hashes "$FWHASH") || die "refusing: $problems"; fi
	[ "$YES" = 1 ] || [ "$TESTMODE" = 1 ] || [ -t 0 ] || die "--go needs an interactive terminal"
	data_gate
	bcb_gate
	attached
	MINPCT=50
	[ "$(cur_slot)" = b ] || die "refusing: current slot is '$(cur_slot)', must be b (from slot A use the install, it wipes /data)"
	size=$(part_size)
	[ -n "$size" ] || die "refusing: couldn't read partition-size:boot_b"
	[ "$(fsize "$d/boot.img")" -le "$size" ] || die "refusing: boot.img larger than boot_b ($size B)"
	problems=$(check_battery) || die "refusing: $problems"
	echo "slot state before:"; slot_state
	sum=$(sha "$d/boot.img")
	confirm_write "flash system_b, vendor_b, boot_b, /data $KEPT (boot.img sha256 $sum)" update
	[ "$ERASE_DATA" = 0 ] || fastboot -s "$SERIAL" erase userdata || die "erase userdata failed: nothing was flashed"
	fastboot -s "$SERIAL" flash system_b "$d/super_system.img" ||
		die "flash system_b failed: slot B is incomplete, rerun the update with --no-bcb-check before any reboot (misc was checked at the start of this run)"
	fastboot -s "$SERIAL" flash vendor_b "$d/super_vendor.img" ||
		die "flash vendor_b failed: slot B is incomplete, rerun the update with --no-bcb-check before any reboot (misc was checked at the start of this run)"
	fastboot -s "$SERIAL" flash boot_b "$d/boot.img" ||
		die "flash boot_b failed: slot B is incomplete, rerun the update with --no-bcb-check before any reboot (misc was checked at the start of this run)"
	[ "$(cur_slot)" = b ] || die "slot is no longer b after the flashes: stop"
	echo "slot state after:"; slot_state
	fastboot -s "$SERIAL" reboot
	echo "Rebooted into the updated mainline on slot B, /data $KEPT."
	[ "$ERASE_DATA" = 0 ] || echo "Before a SIM goes in: settings put global device_provisioning_mobile_data 0; settings put global mobile_data 0"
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
case "\$*" in
 *get-state) cat "$t/adbstate"; exit ;;
 *"shell id -u") cat "$t/uid"; exit ;;
 *"getprop ro.crypto.state") cat "$t/crypto"; exit ;;
 *" root") [ -e "$t/noroot" ] || echo 0 > "$t/uid"; exit ;;
 *exec-out*misc*) head -c "\$(cat "$t/miscread")" "$t/misc"; exit ;;
 *of=/dev/block/by-name/misc*) [ -e "$t/miscro" ] || dd if=/dev/zero of="$t/misc" bs=2048 count=1 conv=notrunc 2> /dev/null; exit ;;
esac
case "\$*" in devices) printf 'List\nTESTUNIT01\tdevice\n' ;; *operator.alpha*) echo DataSIM ;; *boot_completed*) echo 1 ;; *ip\ addr*) echo "5: rmnet_data0: <UP>" ;; esac
SHIM
	chmod +x "$t/bin/fastboot" "$t/bin/adb"
	# mkbcb [COMMAND [ARGS]]: 1 MiB misc, a BCB as Android writes it, 0xff after it
	mkbcb() { rm -f "$t/noroot" "$t/miscro"; echo device > "$t/adbstate"; echo 0 > "$t/uid"; echo 2048 > "$t/miscread"
		{ head -c 2048 /dev/zero; head -c 1046528 /dev/zero | tr '\0' '\377'; } > "$t/misc"
		printf %s "${1:-}" | dd of="$t/misc" conv=notrunc 2> /dev/null
		printf "${2:-}" | dd of="$t/misc" bs=1 seek=64 conv=notrunc 2> /dev/null; }
	miscrest() { tail -c +2049 "$t/misc" | tr -d '\377' | wc -c; }
	mkbcb; export ADB_ROOT_WAIT=0 FB_WAIT=1; echo unsupported > "$t/crypto"
	mkimg() { python3 -I "$HERE/tests/fake-bootimg.py" "$1/boot.img" "$2" "${3:-}"
		echo sys > "$1/super_system.img"; echo ven > "$1/super_vendor.img"; }
	mkimg "$t/img" 'console=ttyMSM0 androidboot.slot_suffix=_b androidboot.selinux=enforcing'
	mkimg "$t/timer" 'console=ttyMSM0 androidboot.slot_suffix=_b androidboot.doha.timeout=600'
	mkimg "$t/nosuper" 'androidboot.slot_suffix=_b'; rm "$t/nosuper/super_vendor.img"
	mkdir "$t/encrypts"; mkimg "$t/encrypts" 'androidboot.slot_suffix=_b' 'fileencryption=aes-256-xts:aes-256-cts:v2,'
	mkdir "$t/slota"; mkimg "$t/slota" 'androidboot.slot_suffix=_a'
	for p in modem aop xbl tz hyp devcfg; do for sl in a b; do echo "$(printf '%s' "$p" | sha256sum | cut -d' ' -f1)  ${p}_$sl"; done; done > "$t/fw.ok"
	self=$(readlink -f "${BASH_SOURCE[0]}")
	ok() { echo "ok   $1"; }
	bad() { echo "FAIL $1"; fail=1; }
	writes() { grep -v '^adb' "$t/calls" 2>/dev/null | grep -Ecq '(^| )(flash|set_active|reboot|erase|format|oem)( |$)'; }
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
	order=$(grep -v '^adb' "$t/calls" | grep -oE '(flash system_b|flash vendor_b|flash boot_b|reboot)( |$)' | sed 's/ $//' | tr '\n' ,)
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
	# The bootloader message, before anything is flashed (#1080)
	up() { : > "$t/calls"; echo b > "$t/slot"; "$self" update --go --yes "${G[@]}" "$@" "$t/img" < /dev/null > "$t/o30" 2>&1; rc=$?; }
	flashed() { grep -q ' flash ' "$t/calls"; }
	left() { grep -q 'reboot bootloader' "$t/calls"; }
	W='recovery\n--wipe_data\n--reason=MasterClearConfirm\n'
	mkbcb bootonce-bootloader; up
	if [ $rc = 0 ] && flashed && ! grep -q 'of=/dev/block' "$t/calls"; then ok "update: idle BCB (bootonce-bootloader) read, nothing written to misc"; else bad "update idle BCB (rc=$rc)"; fi
	mkbcb boot-recovery "$W"; up
	if [ $rc != 0 ] && ! flashed && ! left && grep -q -- '--wipe_data' "$t/o30" && grep -q 'boot-recovery' "$t/o30" && ! grep -q 'of=/dev/block' "$t/calls"; then ok "update: old wipe request shown and refused, phone stays in Android"; else bad "update wipe request (rc=$rc)"; fi
	up --clear-bcb
	if [ $rc = 0 ] && flashed && [ "$(head -c 2048 "$t/misc" | tr -d '\0' | wc -c)" = 0 ] && [ "$(miscrest)" = 0 ] && [ "$(stat -c %s "$t/misc")" = 1048576 ]; then ok "update --clear-bcb: 2 KiB cleared, the rest of misc untouched"; else bad "--clear-bcb (rc=$rc)"; fi
	mkbcb '' "$W"; up
	if [ $rc != 0 ] && ! flashed; then ok "update: arguments without a command refused"; else bad "update args only"; fi
	mkbcb boot-fastboot; up
	if [ $rc != 0 ] && ! flashed; then ok "update: boot-fastboot refused"; else bad "update boot-fastboot"; fi
	mkbcb boot-recovery "$W"; touch "$t/miscro"; up --clear-bcb
	if [ $rc != 0 ] && ! flashed && ! left && grep -q 'not zero after' "$t/o30"; then ok "update --clear-bcb: a clear that didn't stick stops"; else bad "clear didn't stick (rc=$rc)"; fi
	mkbcb; echo 512 > "$t/miscread"; up --clear-bcb
	if [ $rc != 0 ] && ! flashed && ! grep -q 'of=/dev/block' "$t/calls"; then ok "update: short read refused, also with --clear-bcb"; else bad "short read"; fi
	mkbcb; echo 2000 > "$t/uid"; up
	if [ $rc = 0 ] && flashed; then ok "update: asks adb for root itself"; else bad "adb root (rc=$rc)"; fi
	mkbcb; echo 2000 > "$t/uid"; touch "$t/noroot"; up
	if [ $rc != 0 ] && ! flashed && grep -q 'no root over adb' "$t/o30"; then ok "update without root: refused"; else bad "no root"; fi
	mkbcb; echo recovery > "$t/adbstate"; up
	if [ $rc != 0 ] && ! flashed && grep -q "can't read" "$t/o30"; then ok "update with no Android on adb (fastboot, recovery): refused"; else bad "no Android"; fi
	up --no-bcb-check
	if [ $rc != 0 ] && ! flashed && grep -q 'interactive terminal' "$t/o30"; then ok "--no-bcb-check: --yes doesn't answer it"; else bad "--no-bcb-check --yes"; fi
	: > "$t/calls"; echo b > "$t/slot"; ( TESTMODE=1; main_install update --go --yes --no-bcb-check "${G[@]}" "$t/img" ) <<< UNCHECKED > "$t/o31" 2>&1; rc=$?
	if [ $rc = 0 ] && flashed && ! grep -q '^adb' "$t/calls"; then ok "--no-bcb-check with the typed word: update from fastboot"; else bad "--no-bcb-check typed (rc=$rc)"; fi
	# /data of the other kind (#1093)
	mkbcb; echo encrypted > "$t/crypto"; up
	if [ $rc != 0 ] && ! flashed && ! left && grep -q "needs a /data that is plain, the phone's is encrypted" "$t/o30" && grep -q -- '--erase-data' "$t/o30"; then ok "update: encrypted /data refused, phone stays in Android"; else bad "update encrypted /data (rc=$rc)"; fi
	up --erase-data
	order=$(grep -v '^adb' "$t/calls" | grep -oE '(erase userdata|flash system_b|flash vendor_b|flash boot_b|reboot)( |$)' | sed 's/ $//' | tr '\n' ,)
	if [ $rc = 0 ] && [ "$order" = "erase userdata,flash system_b,flash vendor_b,flash boot_b,reboot," ]; then ok "update --erase-data: erase first, then the flashes"; else bad "update --erase-data ($order, rc=$rc)"; fi
	: > "$t/calls"; echo b > "$t/slot"; "$self" update --go --yes "${G[@]}" "$t/encrypts" < /dev/null > "$t/o35" 2>&1; rc=$?
	if [ $rc = 0 ] && flashed && ! grep -q 'erase' "$t/calls"; then ok "update: an image that encrypts, over encrypted /data"; else bad "old image, encrypted (rc=$rc)"; fi
	echo unsupported > "$t/crypto"; : > "$t/calls"; "$self" update --go --yes "${G[@]}" "$t/encrypts" < /dev/null > "$t/o36" 2>&1; rc=$?
	if [ $rc != 0 ] && ! flashed && grep -q 'is encrypted, the phone.s is plain' "$t/o36"; then ok "update: an image that encrypts, over plain /data: refused"; else bad "old image, plain (rc=$rc)"; fi
	: > "$t/crypto"; up
	if [ $rc != 0 ] && ! flashed && ! left && grep -q "can't tell whether" "$t/o30"; then ok "update: unknown /data refused"; else bad "update unknown /data (rc=$rc)"; fi
	echo unsupported > "$t/crypto"
	: > "$t/calls"; "$self" --erase-data "$t/img" > "$t/o37" 2>&1; rc=$?
	if [ $rc != 0 ] && [ ! -s "$t/calls" ]; then ok "--erase-data: only with update"; else bad "--erase-data without update"; fi
	: > "$t/calls"; "$self" --clear-bcb "$t/img" > "$t/o32" 2>&1; rc=$?; "$self" update --clear-bcb --no-bcb-check "$t/img" > "$t/o33" 2>&1; rc2=$?
	if [ $rc != 0 ] && [ $rc2 != 0 ] && [ ! -s "$t/calls" ]; then ok "the BCB options: only with update, never both"; else bad "BCB options"; fi
	mkbcb; : > "$t/calls"; CLEAR_BCB=1 NO_BCB=1 "$self" update "$t/img" > "$t/o34" 2>&1
	if ! grep -q 'NOT checked' "$t/o34"; then ok "the BCB options aren't taken from the environment"; else bad "BCB options from environment"; fi
	[ $fail = 0 ] && echo "selftest passed" || { echo "selftest FAILED"; exit 1; }
}

main_install() {
	local go=0 dir= ret=0 upd=0 chk=0
	while [ $# -gt 0 ]; do
		case $1 in
		return) ret=1 ;;
		update) upd=1 ;;
		check-backup) chk=1 ;;
		--go) go=1 ;;
		--yes) YES=1 ;;
		--clear-bcb) CLEAR_BCB=1 ;;
		--no-bcb-check) NO_BCB=1 ;;
		--erase-data) ERASE_DATA=1 ;;
		--serial) shift; SERIAL=${1:-} ;;
		--battery-pct) shift; BATPCT=${1:-} ;;
		--fw-hashes) shift; FWHASH=${1:-} ;;
		--i-have-the-owners-ok) OWNERS_OK=1 ;;
		--backup) shift; BACKUP=${1:-} ;;
		--fw-reference) shift; FWREF=${1:-} ;;
		-h|--help) sed -n '2,/^set -u/{/^set -u/!p}' "$HERE/install-slotb.sh"; exit 0 ;;
		-*) die "unknown option $1" ;;
		*) dir=$1 ;;
		esac
		shift
	done
	if [ "$SERIAL" = "$HIMAX_SERIAL" ]; then
		[ "$OWNERS_OK" = 1 ] || { echo "refusing serial $SERIAL: the daily-use phone, never touched" >&2; exit 2; }
		HIMAX=1
		[ "$ret" = 0 ] || die "refusing: no 'return' on this phone, slot A has only an old ROM"
		[ -z "$FWHASH" ] || die "refusing: --fw-hashes (A = B) doesn't fit this phone, use --backup and --fw-reference"
	else
		[ "$SERIAL" = "$TEST_SERIAL" ] || { echo "refusing serial '$SERIAL': only $TEST_SERIAL (the test unit) is allowed" >&2; exit 2; }
		[ "$OWNERS_OK" = 0 ] || die "refusing: --i-have-the-owners-ok is only for the daily-use phone, with its --serial"
		[ "$chk" = 1 ] || [ -z "$BACKUP$FWREF" ] || die "refusing: --backup and --fw-reference are only for the daily-use phone and check-backup"
	fi
	[ "$YES" = 0 ] || [ "$go" = 1 ] || die "--yes only goes with --go"
	[ $((ret + upd + chk)) -le 1 ] || die "return, update and check-backup don't go together"
	[ $((CLEAR_BCB + NO_BCB)) = 0 ] || [ "$upd" = 1 ] || die "--clear-bcb and --no-bcb-check only go with update"
	[ "$ERASE_DATA" = 0 ] || { [ "$upd" = 1 ] && [ "$HIMAX" = 0 ]; } || die "--erase-data only goes with update, and not on the daily-use phone"
	[ $((CLEAR_BCB + NO_BCB)) -le 1 ] || die "--clear-bcb and --no-bcb-check don't go together"
	if [ "$chk" = 1 ]; then
		[ "$go" = 0 ] && [ -z "$dir" ] || die "check-backup takes only --serial, --backup and --fw-reference"
		do_check_backup; return
	fi
	if [ "$ret" = 1 ]; then do_return "$go"; return; fi
	[ -n "$dir" ] || die "usage: $0 [--go --battery-pct N --fw-hashes FILE] <image-dir> | update [same options] <image-dir> | return [--go] | selftest"
	if [ "$upd" = 1 ]; then do_update "$dir" "$go"; return; fi
	if [ "$HIMAX" = 1 ]; then do_install_himax "$dir" "$go"; return; fi
	do_install "$dir" "$go"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
	[ "${1:-}" = selftest ] && { inst_selftest; exit; }
	main_install "$@"
fi
