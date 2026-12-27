#!/bin/bash
# Install the mainline boot image into slot B of a Moto G8 Plus (#257).
# Usage: install-set.sh [--dry-run | --execute [--yes-wipe <serial>]] [--serial <s>] <setdir>
# Owner decisions 2026-12-22 (PACKAGING.md section 7), enforced here:
#  - writes boot_b ONLY (one `fastboot flash boot_b <setdir>/boot.img`);
#    system_b/vendor_b are not touched, userdata is not erased;
#  - `set_active` is never called, by any option: switching slots stays manual
#    (#252 phase 1 first); --set-active and --allow-set-active are refused
#    (decision 3: the flag stays off until #252 phase 1 passes);
#  - the bootloader must report product exactly `doha` (empty or other: refused,
#    in dry-run too); the typed serial is always required (no --yes bypass);
#  - no vbmeta write, no flag change, no oem/flashing/erase verbs, in any mode;
#  - the set dir holds firmware (private): this script only reads it, never
#    copies, archives or uploads it;
#  - any doha is accepted (owner decision 2026-12-22, replaces the pin to one
#    serial): the gate is product exactly `doha`, then a typed confirmation of
#    the connected serial (or `--yes-wipe <serial>` matching it, the only
#    way to run without a terminal); the Himax daily-use phone <himax-unit> is
#    still refused by name;
#  - --serial is optional with exactly one fastboot device; with several it is
#    required (refused otherwise, nothing written).
# --dry-run (the default) makes only read-only fastboot calls (devices,
# getvar product) and prints the commands it would run.
# --execute is the opt-in real mode: checks the phone (product doha, unlocked,
# 2 slots, active slot a), prints serial, product and what is overwritten,
# asks you to type the serial, then flashes boot_b.
# FASTBOOT=<cmd> overrides the fastboot binary (selftest).
set -uo pipefail
die() { echo "install-set: $*" >&2; exit 1; }
HIMAX_UNIT=HIMAXUNIT1
mode=dry S="" dir="" YW=""
while [ $# -gt 0 ]; do
	case $1 in
	--dry-run) mode=dry ;;
	--execute) mode="exec" ;;
	--yes) die "--yes is not accepted: use --yes-wipe <serial> or type the serial" ;;
	--serial|-s) S=${2:-}; [ -n "$S" ] || die "--serial needs a value"; shift ;;
	--yes-wipe) YW=${2:-}; [ -n "$YW" ] || die "--yes-wipe needs the serial"; shift ;;
	--set-active|--set_active|--activate|--allow-set-active)
		die "set_active is never called by this script (owner decision 3, #257): after a good boot_b write switch by hand with 'fastboot -s <serial> set_active b', only once #252 phase 1 passed" ;;
	--vbmeta*|--disable-verity|--disable-verification|--system|--vendor|--erase*|--wipe)
		die "refused option $1: only boot_b is written (owner decisions 3 and 5)" ;;
	-*) die "unknown option $1" ;;
	*) [ -z "$dir" ] || die "one set dir only"; dir=$1 ;;
	esac
	shift
done
[ -z "$S" ] || [ "$S" != "$HIMAX_UNIT" ] || die "$HIMAX_UNIT is the Himax daily-use phone: refused, never flash it"
[ -n "$dir" ] || die "usage: $0 [--dry-run|--execute [--yes-wipe <serial>]] [--serial <s>] <setdir>"
[ -d "$dir" ] || die "$dir is not a directory"
img=$dir/boot.img
[ -f "$img" ] || die "$img missing"
grep -aq 'androidboot.slot_suffix=_b' < <(head -c 2048 "$img") || die "boot.img has no slot_suffix=_b"
if [ -f "$dir/MANIFEST" ]; then
	[ "$(grep -cE '^flash boot_b ' "$dir/MANIFEST")" = 1 ] || die "MANIFEST must have exactly one boot_b line"
	line=$(grep -E '^flash boot_b ' "$dir/MANIFEST")
	read -r _ _ sum size _ <<< "$line"
	[ "$(sha256sum "$img" | cut -d' ' -f1)" = "$sum" ] || die "boot.img sha256 differs from MANIFEST"
	[ "$(stat -c %s "$img")" = "$size" ] || die "boot.img size differs from MANIFEST"
	echo "ok boot.img matches MANIFEST"
else
	echo "warning: no MANIFEST in $dir: boot.img sha256 and size are not checked"
fi
FB=${FASTBOOT:-fastboot}
getv() { "$FB" -s "$S" getvar "$1" 2>&1 | awk -F': *' -v k="$1" '$1==k{print $2; exit}' | tr -d '\r '; }

command -v "$FB" > /dev/null || die "no fastboot"
mapfile -t devs < <("$FB" devices | awk 'NF{print $1}')
if [ -z "$S" ]; then
	[ "${#devs[@]}" -ge 1 ] || die "no fastboot device"
	[ "${#devs[@]}" -eq 1 ] || die "${#devs[@]} fastboot devices (${devs[*]}): pass --serial <s>, nothing written"
	S=${devs[0]}
	[ "$S" != "$HIMAX_UNIT" ] || die "$HIMAX_UNIT is the Himax daily-use phone: refused, never flash it"
fi
printf '%s\n' "${devs[@]}" | grep -qx "$S" || die "$S is not in fastboot"
prod=$(getv product)
[ "$prod" = doha ] || die "product is '${prod:-<empty>}', not doha: refused, nothing written"
echo "ok product doha (serial $S)"

if [ $mode = dry ]; then
	echo "DRY-RUN (read-only fastboot calls only). Would run:"
	for v in unlocked slot-count current-slot is-userspace; do echo "  fastboot -s $S getvar $v"; done
	echo "  fastboot -s $S flash boot_b $img"
	echo "Never run by this script: set_active, vbmeta writes, erase, oem, flashing."
	echo "Afterwards switching to slot B stays manual (#252): fastboot -s $S set_active b"
	exit 0
fi

[ "$(getv unlocked)" = yes ] || die "bootloader not unlocked"
[ "$(getv slot-count)" = 2 ] || die "slot-count is not 2"
[ "$(getv current-slot)" = a ] || die "active slot is not a"
[ "$(getv is-userspace)" != yes ] || die "in fastbootd; use the bootloader"
echo "About to overwrite on serial $S (product $prod, slot-count 2, active slot a):"
echo "  boot_b <- $img"
echo "  Not touched: boot_a, system, vendor, userdata, vbmeta; no set_active."
if [ -n "$YW" ]; then
	[ "$YW" = "$S" ] || die "--yes-wipe $YW does not match the connected serial $S: refused"
else
	{ [ -t 0 ] || [ -n "${INSTALL_SET_TEST_STDIN:-}" ]; } || die "stdin is not a terminal: type-to-confirm needs one; pass --yes-wipe $S to confirm non-interactively"
	read -r -p "Type the serial $S to confirm writing boot_b: " a
	[ "$a" = "$S" ] || die "not confirmed"
fi
"$FB" -s "$S" flash boot_b "$img" || die "flash boot_b failed"
echo "boot_b written. Slot A stays active; set_active is manual (#252)."
