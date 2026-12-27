#!/bin/bash
# Selftest for install-set.sh (#257): a fake fastboot logs every call.
# shellcheck disable=SC2015  # "A && ok || bad": ok never fails
set -u
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
pass=0 fail=0
ok() { echo "ok   $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=1; }
cat > "$t/fastboot" <<'SHIM'
#!/bin/bash
echo "$*" >> "$FB_LOG"
case " $* " in
*" devices "*) printf '%b' "${FB_DEVS:-TESTUNIT01\tfastboot\n}" ;;
*" getvar "*) v=${*: -1}; case $v in
	product) [ -n "${FB_PRODUCT-doha}" ] && echo "product: ${FB_PRODUCT-doha}" >&2 || echo "product: " >&2 ;;
	unlocked) echo "unlocked: yes" >&2 ;; slot-count) echo "slot-count: 2" >&2 ;;
	current-slot) echo "current-slot: a" >&2 ;; is-userspace) echo "is-userspace: no" >&2 ;; esac ;;
esac
exit 0
SHIM
chmod +x "$t/fastboot"
export FASTBOOT=$t/fastboot FB_LOG=$t/calls INSTALL_SET_TEST_STDIN=1
mkdir "$t/set"
{ printf 'ANDROID!'; printf ' %.0s' $(seq 100); printf 'androidboot.slot_suffix=_b'; } > "$t/set/boot.img"
S=TESTUNIT01; I=$here/install-set.sh
writes='(^| )(flash|erase|set_active|oem|flashing|format|update|reboot|boot|create-logical-partition|delete-logical-partition|resize-logical-partition|snapshot-update)( |$)'
run() { : > "$t/calls"; "$@" < "${IN:-/dev/null}" > "$t/out" 2>&1; rc=$?; }
nowrite() { ! grep -qE "$writes" "$t/calls"; }
novb() { ! grep -qi vbmeta "$t/calls"; }

echo $S > "$t/flash"
run "$I" --serial $S "$t/set"
[ $rc = 0 ] && nowrite && grep -q 'flash boot_b' "$t/out" && ok "default is dry-run: rc 0, no write verb, prints flash boot_b" || bad "default dry-run"
run "$I" --dry-run --serial $S "$t/set"
[ $rc = 0 ] && nowrite && ! grep -q getvar.unlocked "$t/calls" && ok "--dry-run: read-only calls only" || bad "--dry-run"
! grep -qE 'set_active|vbmeta|erase' <(grep '^  fastboot' "$t/out") && ok "dry-run lists no set_active/vbmeta/erase command" || bad "dry-run listing"
run "$I" --execute --serial HIMAXUNIT1 "$t/set"
[ $rc != 0 ] && [ ! -s "$t/calls" ] && ok "Himax serial refused, no fastboot call" || bad "Himax"
run "$I" --execute --serial "" "$t/set"
[ $rc != 0 ] && [ ! -s "$t/calls" ] && ok "empty --serial refused" || bad "empty serial"
FB_DEVS='ABC999\tfastboot\n' IN=$t/flash run "$I" --execute --serial ZZZ "$t/set"
[ $rc != 0 ] && nowrite && ok "serial not among devices refused" || bad "absent serial"
S2=ABC999; echo $S2 > "$t/flash2"
FB_DEVS='ABC999\tfastboot\n' IN=$t/flash2 run "$I" --execute "$t/set"
[ $rc = 0 ] && grep -q "^-s ABC999 flash boot_b " "$t/calls" && ok "any doha: single device auto-detected, typed serial, boot_b written" || bad "any doha"
FB_DEVS='ABC999\tfastboot\n' IN=$t/flash run "$I" --execute "$t/set"
[ $rc != 0 ] && nowrite && ok "wrong typed serial writes nothing" || bad "wrong typed"
FB_DEVS='ABC999\tfastboot\n' run "$I" --execute --yes-wipe ABC999 "$t/set"
[ $rc = 0 ] && [ "$(grep -c ' flash ' "$t/calls")" = 1 ] && ok "--yes-wipe matching serial, no stdin: writes boot_b" || bad "yes-wipe"
FB_DEVS='ABC999\tfastboot\n' run "$I" --execute --yes-wipe TESTUNIT01 "$t/set"
[ $rc != 0 ] && nowrite && ok "--yes-wipe with other serial refused" || bad "yes-wipe mismatch"
INSTALL_SET_TEST_STDIN= FB_DEVS='ABC999\tfastboot\n' run "$I" --execute "$t/set"
[ $rc != 0 ] && nowrite && grep -q 'not a terminal' "$t/out" && ok "non-tty stdin without --yes-wipe refused" || bad "non-tty"
grep -q Himax <(run "$I" --serial HIMAXUNIT1 "$t/set"; cat "$t/out") && ok "Himax unit refused explicitly" || bad "Himax message"
mkdir "$t/empty"
run "$I" --execute --serial $S "$t/empty"
[ $rc != 0 ] && [ ! -s "$t/calls" ] && ok "missing boot.img refused" || bad "missing boot.img"
run "$I" --execute --serial $S "$t/nonexistent"
[ $rc != 0 ] && [ ! -s "$t/calls" ] && ok "missing set dir refused" || bad "missing dir"
mkdir "$t/bad"; echo junk > "$t/bad/boot.img"
run "$I" --execute --serial $S "$t/bad"
[ $rc != 0 ] && [ ! -s "$t/calls" ] && ok "boot.img without slot_suffix=_b refused" || bad "bad boot.img"
for o in --set-active --allow-set-active --activate --vbmeta --disable-verity --erase --system; do
	run "$I" --execute --serial $S $o "$t/set"
	[ $rc != 0 ] && [ ! -s "$t/calls" ] && ok "option $o refused" || bad "option $o"
done
echo $S > "$t/flash"; IN=$t/flash run "$I" --execute --serial $S "$t/set"
[ $rc = 0 ] && ok "execute with typed FLASH succeeds" || { bad "execute rc $rc"; cat "$t/out"; }
[ "$(grep -c '^-s TESTUNIT01 flash ' "$t/calls")" = 1 ] && grep -q "^-s $S flash boot_b $t/set/boot.img\$" "$t/calls" && ok "exactly one write: flash boot_b" || bad "write calls"
[ "$(grep -cE "$writes" "$t/calls")" = 1 ] && ok "no other write verb (no set_active/erase/oem/flashing/reboot)" || bad "other write verbs"
novb && ok "vbmeta never touched in execute mode" || bad "vbmeta in execute"
# MANIFEST cases
run "$I" --serial $S "$t/set"; [ $rc = 0 ] && grep -q 'no MANIFEST' "$t/out" && ! grep -q 'matches MANIFEST' "$t/out" && ok "set without MANIFEST accepted, unchecked warning printed" || bad "no manifest"
sum=$(sha256sum "$t/set/boot.img" | cut -d' ' -f1); sz=$(stat -c %s "$t/set/boot.img")
cp -r "$t/set" "$t/mset"; echo "flash boot_b $sum $sz boot.img" > "$t/mset/MANIFEST"
run "$I" --serial $S "$t/mset"; [ $rc = 0 ] && grep -q 'matches MANIFEST' "$t/out" && ok "MANIFEST match accepted" || bad "manifest match"
echo "flash boot_b ${sum//[0-9a-f]/0} $sz boot.img" > "$t/mset/MANIFEST"
run "$I" --serial $S "$t/mset"; [ $rc != 0 ] && [ ! -s "$t/calls" ] && ok "tampered MANIFEST sha refused" || bad "manifest tamper"
: > "$t/mset/MANIFEST"
run "$I" --serial $S "$t/mset"; [ $rc != 0 ] && [ ! -s "$t/calls" ] && ok "MANIFEST without boot_b line refused" || bad "manifest no line"
printf 'flash boot_b %s %s a\nflash boot_b %s %s b\n' $sum $sz $sum $sz > "$t/mset/MANIFEST"
run "$I" --serial $S "$t/mset"; [ $rc != 0 ] && [ ! -s "$t/calls" ] && ok "duplicate boot_b lines refused" || bad "manifest dup"
echo no > "$t/no"; IN=$t/no run "$I" --execute --serial $S "$t/set"
[ $rc != 0 ] && nowrite && ok "execute without typed FLASH writes nothing" || bad "confirm"
run "$I" --execute --serial $S "$t/set"
[ $rc != 0 ] && nowrite && ok "execute with empty stdin writes nothing" || bad "empty stdin"
IN=$t/flash run "$I" --execute --yes --serial $S "$t/set"
[ $rc != 0 ] && [ ! -s "$t/calls" ] && ok "--yes refused (no confirmation bypass)" || bad "--yes"
for m in --dry-run --execute; do
	for pv in "" wrongphone; do
		FB_PRODUCT=$pv IN=$t/flash run "$I" $m --serial $S "$t/set"
		[ $rc != 0 ] && nowrite && grep -q 'not doha' "$t/out" && ok "$m product '${pv:-empty}' refused, 0 writes" || bad "$m product '$pv'"
	done
	FB_PRODUCT=doha IN=$t/flash run "$I" $m --serial $S "$t/set"
	[ $rc = 0 ] && grep -q 'ok product doha' "$t/out" && ok "$m product doha accepted" || bad "$m product doha"
done
FB_DEVS='TESTUNIT01\tfastboot\nOTHER123\tfastboot\n' IN=$t/flash run "$I" --execute --serial $S "$t/set"
[ $rc = 0 ] && [ "$(grep -c '^-s TESTUNIT01 flash ' "$t/calls")" = 1 ] && ! grep -qE '^flash|^getvar' "$t/calls" && ok "two devices: every call pinned with -s serial" || bad "two devices pinned"
FB_DEVS='OTHER123\tfastboot\nOTHER456\tfastboot\n' IN=$t/flash run "$I" --execute --serial $S "$t/set"
[ $rc != 0 ] && nowrite && ok "pinned serial absent among other devices: refused" || bad "serial absent"
FB_DEVS='OTHER123\tfastboot\nOTHER456\tfastboot\n' IN=$t/flash run "$I" --execute "$t/set"
[ $rc != 0 ] && nowrite && ! grep -q getvar "$t/calls" && grep -q 'pass --serial' "$t/out" && ok "two devices without --serial: refused, only 'devices' called" || bad "no serial"
novb && ok "vbmeta never touched (dry and refusals)" || bad vbmeta
echo "passed $pass, failed $fail"
exit $fail
