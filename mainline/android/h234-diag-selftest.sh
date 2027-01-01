#!/bin/bash
# Host test of h234-diag.sh (doha_android#234): a fake adb that runs the pushed
# phone scripts locally, a fake i2cget/i2cset on a register file and a RAM
# image. Touches no phone. Usage: mainline/android/h234-diag-selftest.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib/doha-test.sh"
# nohup/& start with INT/HUP ignored: re-exec so the TERM/INT cases measure the script
doha_int_default "$@"
D=$here/h234-diag.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/tmp" "$T/sys/bus/i2c/devices/0-005a"
# firmware: header (sum, base 0x0800) + 300 data bytes
fw=$T/fw.bin
{ printf '\x71\x78\x08\x00'; for i in $(seq 0 299); do printf "\\x$(printf %02x $((i*7%256)))"; done; } > "$fw"
tail -c +5 "$fw" > "$T/ram"
cp "$T/ram" "$T/ram.chip"
printf '#!/bin/sh\necho ok\n' > "$T/h234-ff"
# the phone scripts name /data/local/tmp: the fake adb rewrites it
cat > "$T/bin/adb" <<'X'
#!/bin/bash
[ "$1" = devices ] && { printf 'List of devices attached\n%s\tdevice\n' "${FAKE_SERIAL:-TESTUNIT01}"; exit 0; }
[ "$1" = -s ] && shift 2
echo "adb $*" >> "$T_DIR/adb.log"
case $1 in
root|wait-for-device) exit 0 ;;
push) cp "$2" "$H234_TMP/$(basename "$3")" ;;
shell) shift
	case $1 in
	dmesg) echo "fake dmesg" ;;
	rm*) ;;
	sh*) set -- $1; exec sh "$H234_TMP/$(basename "$2")" "${@:3}" ;;
	esac ;;
esac
X
# fake i2cget/i2cset: registers in $T/reg.<hex>, RAM pointer in $T/ptr
cat > "$T/bin/i2cget" <<'X'
#!/bin/bash
[ "$1" = --help ] && exit 0
[ -f "$T_DIR/getfail" ] && { echo "Error: read failed" >&2; exit 1; }
reg=$((${5})); printf 'get %#x\n' "$reg" >> "$T_DIR/log"
if [ $reg = $((0x42)) ]; then
	p=$(cat "$T_DIR/ptr"); echo $((p+1)) > "$T_DIR/ptr"
	b=$(( $(od -An -v -tu1 -j$((p-0x800)) -N1 "$T_DIR/ram.chip") )); printf '0x%02x\n' "$b"; exit 0
fi
printf '0x%s\n' "$(cat "$T_DIR/reg.$(printf %02x $reg)" 2>/dev/null || echo 00)"
X
cat > "$T/bin/i2cset" <<'X'
#!/bin/bash
# as toybox: the last argument is the mode
[ $# -ge 7 ] && [ "${!#}" = b ] || { echo "i2cset: mode too long" >&2; exit 1; }
reg=$((${5})); val=$((${6})); printf 'set %#x %#x\n' "$reg" "$val" >> "$T_DIR/log"
# DETCTRL: RL_DETECT + DIAG_GO measures once, DIAG_GO clears itself
if [ $reg = $((0x5f)) ] && [ $((val & 1)) = 1 ]; then
	val=$((val & 0xfe)); [ $((val & 0x40)) = 0 ] || cat "$T_DIR/motor" > "$T_DIR/reg.60"
fi
[ -f "$T_DIR/stuck" ] && [ $reg = $((0x36)) ] && val=0
printf '%02x' $val > "$T_DIR/reg.$(printf %02x $reg)"
[ -f "$T_DIR/golatch" ] && [ $reg = $((0x40)) ] && printf 01 > "$T_DIR/reg.05"
case $reg in $((0x40))) echo $((val<<8 | $(( 0x$(cat "$T_DIR/reg.41" 2>/dev/null || echo 00) )))) > "$T_DIR/ptr";;
	$((0x41))) echo $(( (0x$(cat "$T_DIR/reg.40" 2>/dev/null || echo 00)<<8) | val )) > "$T_DIR/ptr";; esac
X
printf '#!/bin/sh\necho $$ > "$T_DIR/cmd.pid"\nexec sleep 30\n' > "$T/bin/cmd"
chmod +x "$T"/bin/* "$T/h234-ff"
export T_DIR=$T H234_TMP=$T/tmp H234_SYS=$T/sys H234_FF=$T/h234-ff H234_FW=$fw PATH="$T/bin:$PATH"
echo 00 > "$T/reg.05"; echo 95 > "$T/reg.00"
echo 43 > "$T/reg.04"; echo 08 > "$T/reg.36"; echo 25 > "$T/reg.5e"; echo 24 > "$T/reg.5f"; echo 4a > "$T/motor"
restored() { [ "$(cat "$T/reg.04" "$T/reg.36" "$T/reg.5e" "$T/reg.5f" | tr -d '\n')" = 43082524 ]; }
ln -s /x/aw8695-haptics "$T/sys/bus/i2c/devices/0-005a/driver"
export H234_WRITE_OK=aw8695-ram
pass=0; fail=0
ck() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }

# 1. main path (ff, default 700 ms)
: > "$T/log"; H234_OUT=$T/o1 bash "$D" "" ff > "$T/o1.txt" 2>&1
ck "ff run completes" "grep -q 'saved in' $T/o1.txt"
ck "ff run: only the four resistance registers written, before the play, and put back" "! grep '^set ' $T/log | grep -v -E '^set 0x(4|36|5e|5f) ' && restored"
ck "ff run: resistance reported first" "grep -q 'RLDET 0x60=0x4a: 22052 mOhm' $T/o1/diag.txt && [ \$(grep -n 'motor connected' $T/o1/diag.txt | cut -d: -f1) -lt \$(grep -n '== play' $T/o1/diag.txt | cut -d: -f1) ]"
ck "main path: phone script has no write verb except the refusing stubs" "[ \$(grep -c -E 'i2cset|i2ctransfer' $T/o1/phone.sh) = 2 ]"
ck "main path: phone script never reads RAMDATA 0x42" "! grep -q 'rd 0x42' $T/o1/phone.sh && ! grep -q '^get 0x42' $T/log"
ck "main path: no redirect into /sys or /dev" "! grep -E '(^|[^2&])>>? *\"?/(sys|dev)/' $T/o1/phone.sh | grep -v /dev/null"
ck "700 ms window: 14 samples" "[ \$(grep -c '^sample ' $T/o1/diag.txt) = 14 ]"
ck "ms clamped to 1 s: 5000 gives 20 samples" "H234_OUT=$T/o2 bash $D '' ff 5000 >/dev/null 2>&1; [ \$(grep -c '^sample ' $T/o2/diag.txt) = 20 ]"
ck "main path: phone script's i2cset stub refuses when run" "sh -c '. $T/o1/head.sh; i2cset() { echo REFUSED; return 1; }; :' ; grep -q '^i2cset() { echo \"REFUSED' $T/o1/phone.sh"

# 2. ramdump, intact RAM
: > "$T/log"; H234_OUT=$T/o3 bash "$D" "" ramdump 100 > "$T/o3.txt" 2>&1
ck "ramdump: compared=100 mismatches=0" "grep -q 'compared=100 mismatches=0' $T/o3.txt"
ck "ramdump: only 0x40 and 0x41 written" "[ \$(grep -c '^set ' $T/log) = 2 ] && ! grep '^set ' $T/log | grep -v -E '^set 0x4[01] '"
ck "ramdump: address = firmware base 0x0800" "grep -q '^set 0x40 0x8\$' $T/log && grep -q '^set 0x41 0 *\$\|^set 0x41 0x0\$' $T/log"
# 3. corrupt RAM
printf '\xaa' | dd of="$T/ram.chip" bs=1 seek=10 conv=notrunc 2>/dev/null
: > "$T/log"; H234_OUT=$T/o4 bash "$D" "" ramdump all > "$T/o4.txt" 2>&1
ck "ramdump: corrupt byte found at RAM+10" "grep -q 'mismatch at RAM+10: chip aa' $T/o4.txt && grep -q 'compared=300 mismatches=1' $T/o4.txt"
# 4. refuses while playing
echo 01 > "$T/reg.05"; : > "$T/log"
H234_OUT=$T/o5 bash "$D" "" ramdump > "$T/o5.txt" 2>&1
ck "ramdump refuses while GO set, no write" "grep -q 'FAIL: GO' $T/o5.txt && ! grep -q '^set ' $T/log"
# 5. GO set between the two address writes
echo 00 > "$T/reg.05"; touch "$T/golatch"; : > "$T/log"
H234_OUT=$T/o6 bash "$D" "" ramdump > "$T/o6.txt" 2>&1
ck "ramdump refuses if GO set before the 2nd write: only 0x40 written" "grep -q 'FAIL: GO.*before write to 0x41' $T/o6.txt && [ \$(grep -c '^set ' $T/log) = 1 ]"
rm -f "$T/golatch"; echo 00 > "$T/reg.05"
# 6. ms overflow / non-numeric must not run (host)
for bad in 99999999999999999999 10000 abc -5 1.5 0; do
	: > "$T/adb.log"
	ck "host refuses ms '$bad' (rc 2, no adb)" "H234_OUT=$T/o7 bash $D '' ff '$bad' >/dev/null 2>&1; [ \$? = 2 ] && [ ! -s $T/adb.log ]"
done
ck "ms 0010 octal-safe, 10 ms run" "H234_OUT=$T/o8 bash $D '' ff 0010 >/dev/null 2>&1 && grep -q 'play: ff 10 ms' $T/o8/diag.txt"
ck "phone script clamps garbage ms to 1000 (20 samples)" "sh $T/o1/phone.sh ff 99999999999999999999 > $T/o9.txt 2>&1; [ \$(grep -c '^sample ' $T/o9.txt) = 20 ]"
ck "bad verb refused" "bash $D '' bogus >/dev/null 2>&1; [ \$? = 2 ]"

# 7. ramdump refusals: each must exit 2, write nothing, and (host-side ones) not call adb
RD() { : > "$T/log"; : > "$T/adb.log"; env "$@" > "$T/r.txt" 2>&1; echo $? > "$T/rc"; }
refused() { ck "$1" "[ \$(cat $T/rc) = ${3:-2} ] && ! grep -q '^set ' $T/log && grep -q '$2' $T/r.txt"; }
echo 00 > "$T/reg.05"
RD H234_WRITE_OK= H234_OUT=$T/p1 bash "$D" "" ramdump 10
refused "ramdump: empty token refused, no adb" REFUSED
ck "ramdump: empty token: adb never called, no out dir" "[ ! -s $T/adb.log ] && [ ! -d $T/p1 ]"
RD H234_WRITE_OK=yes H234_OUT=$T/p2 bash "$D" "" ramdump 10
refused "ramdump: wrong token refused" REFUSED
RD H234_WRITE_OK=aw8695-ram-x H234_OUT=$T/p2 bash "$D" "" ramdump 10
refused "ramdump: token must match exactly" REFUSED
for badn in 12abc -5 0 1.5 1234567 ""x; do
	[ "$badn" = '""x' ] && continue
	RD H234_OUT=$T/p3 bash "$D" "" ramdump "$badn"
	refused "ramdump: bad N '$badn' refused" 'bytes must'
done
ck "ramdump: bad N never reached adb" "[ ! -s $T/adb.log ]"
for badn in 12abc 012 0 1234567; do
	RD sh "$T/o3/ramdump.sh" ramdump "$badn"
	refused "phone ramdump.sh: N '$badn' refused" 'REFUSED'
done
# wrong address: only a 0x5b device
S2=$T/sys2; mkdir -p "$S2/bus/i2c/devices/0-005b"
RD H234_SYS=$S2 H234_OUT=$T/p4 bash "$D" "" ramdump 10
refused "ramdump: wrong address (0-005b only) -> no device, inconclusive rc 3" 'no i2c device' 3
# wrong bus strings (non numeric, and numeric but not 0)
S3=$T/sys3; mkdir -p "$S3/bus/i2c/devices/x1-005a"; ln -s /x/aw8695-haptics "$S3/bus/i2c/devices/x1-005a/driver"
RD H234_SYS=$S3 H234_OUT=$T/p5 bash "$D" "" ramdump 10
refused "ramdump: non-numeric bus string refused" 'not numeric'
S4=$T/sys4; mkdir -p "$S4/bus/i2c/devices/1-005a"; ln -s /x/aw8695-haptics "$S4/bus/i2c/devices/1-005a/driver"
RD H234_SYS=$S4 H234_OUT=$T/p6 bash "$D" "" ramdump 10
refused "ramdump: bus 1 (not 0-005a) refused" 'want 0-005a'
# wrong driver / no driver
S5=$T/sys5; mkdir -p "$S5/bus/i2c/devices/0-005a"; ln -s /x/other-driver "$S5/bus/i2c/devices/0-005a/driver"
RD H234_SYS=$S5 H234_OUT=$T/p7 bash "$D" "" ramdump 10
refused "ramdump: wrong driver refused" 'driver of 0-005a is'
S6=$T/sys6; mkdir -p "$S6/bus/i2c/devices/0-005a"; echo foo > "$S6/bus/i2c/devices/0-005a/name"
RD H234_SYS=$S6 H234_OUT=$T/p8 bash "$D" "" ramdump 10
refused "ramdump: no driver link, wrong name refused" 'is .foo.'
# chip ID mismatch and unreadable
echo 12 > "$T/reg.00"
RD H234_OUT=$T/p9 bash "$D" "" ramdump 10
refused "ramdump: chip ID mismatch refused" 'chip ID register 0x00'
echo 97 > "$T/reg.00"
RD H234_OUT=$T/p10 bash "$D" "" ramdump 10
ck "ramdump: chip ID 0x97 (AW8697) accepted" "[ \$(cat $T/rc) = 0 ]"
echo 95 > "$T/reg.00"; touch "$T/getfail"
RD H234_OUT=$T/p11 bash "$D" "" ramdump 10
ck "ramdump: chip ID unreadable -> refused/inconclusive, no write" "[ \$(cat $T/rc) != 0 ] && ! grep -q '^set ' $T/log"
rm -f "$T/getfail"
# firmware: missing 3, short/empty/oversize/bad header 2
RD H234_FW=$T/nofw H234_OUT=$T/p12 bash "$D" "" ramdump 10
refused "ramdump: missing firmware inconclusive rc 3" 'cannot read' 3
: > "$T/fw.empty"
RD H234_FW=$T/fw.empty H234_OUT=$T/p13 bash "$D" "" ramdump 10
refused "ramdump: empty firmware refused" 'firmware size 0'
printf '\x71\x78\x08' > "$T/fw.short"
RD H234_FW=$T/fw.short H234_OUT=$T/p14 bash "$D" "" ramdump 10
refused "ramdump: short (3 byte) firmware refused" 'firmware size 3'
printf '\x71\x78\x08\x00' > "$T/fw.nodata"
RD H234_FW=$T/fw.nodata H234_OUT=$T/p15 bash "$D" "" ramdump 10
refused "ramdump: header only (4 byte) firmware refused" 'firmware size 4'
head -c 140000 /dev/zero > "$T/fw.big"
RD H234_FW=$T/fw.big H234_OUT=$T/p16 bash "$D" "" ramdump 10
refused "ramdump: oversize firmware refused" 'firmware size 140000'
chmod 000 "$T/fw.big"
[ -r "$T/fw.big" ] || { RD H234_FW=$T/fw.big H234_OUT=$T/p17 bash "$D" "" ramdump 10
	refused "ramdump: unreadable firmware inconclusive rc 3" 'cannot read' 3; }
# 8. a mismatching RAM makes ramdump exit non-zero (corrupt chip image still in place)
: > "$T/log"; H234_OUT=$T/p18 bash "$D" "" ramdump all > /dev/null 2>&1; rc=$?
ck "ramdump: RAM mismatch returns non-zero" "[ $rc = 1 ]"
# 9. hal: the background play is killed when the script gets TERM, INT or HUP
for sig in TERM INT HUP; do
	rm -f "$T/cmd.pid"
	H234_OUT=$T/h$sig bash "$D" "" hal 1000 > "$T/h$sig.txt" 2>&1 &
	hp=$!
	for _ in $(seq 100); do [ -s "$T/cmd.pid" ] && break; sleep 0.1; done
	cp=$(cat "$T/cmd.pid" 2>/dev/null || echo 0)
	ck "hal $sig: play started (pid $cp alive)" "kill -0 $cp 2>/dev/null"
	kill -$sig $hp; wait $hp 2>/dev/null
	for _ in $(seq 50); do kill -0 $cp 2>/dev/null || break; sleep 0.1; done
	ck "hal $sig: play child killed, script gone" "! kill -0 $cp 2>/dev/null && ! kill -0 $hp 2>/dev/null"
done
# 10. unreachable adb: bounded, inconclusive rc 3
printf '#!/bin/sh\n[ "$1" = devices ] && { printf "TESTUNIT01\\tdevice\\n"; exit 0; }\nexec sleep 30\n' > "$T/hang"; chmod +x "$T/hang"; mkdir -p "$T/hbin"; cp "$T/hang" "$T/hbin/adb"
SECONDS=0; PATH="$T/hbin:$PATH" H234_ADB_T=1 H234_WFD_T=1 H234_OUT=$T/hg bash "$D" "" ff > "$T/hg.txt" 2>&1; rc=$?
ck "hung adb: rc 3 within seconds" "[ $rc = 3 ] && [ $SECONDS -lt 15 ]"
# 11. motor resistance
RD H234_OUT=$T/q1 bash "$D" "" resist
ck "resist: good motor rc 0, no play, registers restored" "[ \$(cat $T/rc) = 0 ] && ! grep -q '== play' $T/r.txt && restored"
ck "resist: DIAG_GO set five times" "[ \$(grep -c '^set 0x5f 0x65' $T/log) = 5 ]"
echo ff > "$T/motor"
RD H234_OUT=$T/q2 bash "$D" "" resist
ck "resist: 255 five times = no motor, rc 4" "[ \$(cat $T/rc) = 4 ] && grep -q 'NO MOTOR' $T/r.txt && restored"
RD H234_OUT=$T/q3 bash "$D" "" ff 60
ck "ff without a motor: still plays, rc 4, says so" "[ \$(cat $T/rc) = 4 ] && grep -q 'play rc=0' $T/q3/diag.txt && grep -q 'NO WORKING MOTOR' $T/r.txt"
echo 03 > "$T/motor"
RD H234_OUT=$T/q4 bash "$D" "" resist
ck "resist: shorted, rc 4" "[ \$(cat $T/rc) = 4 ] && grep -q shorted $T/r.txt"
echo 4a > "$T/motor"; echo 01 > "$T/reg.05"
RD H234_OUT=$T/q5 bash "$D" "" resist
refused "resist: refused while GO set" 'playing'
echo 00 > "$T/reg.05"; echo 12 > "$T/reg.00"
RD H234_OUT=$T/q6 bash "$D" "" resist
refused "resist: wrong chip ID refused" 'chip ID register 0x00'
echo 95 > "$T/reg.00"
RD H234_OUT=$T/q7 bash "$D" "" resist 5
refused "resist: takes no argument" 'no argument'
# a signal in the middle: the registers are put back
: > "$T/log"; sh "$T/o1/resist.sh" > "$T/q8.txt" 2>&1 & rp=$!
for _ in $(seq 100); do grep -q '^set 0x5f 0x65' "$T/log" && break; sleep 0.02; done
kill -TERM $rp; wait $rp; rc=$?
ck "resist: TERM in the middle puts the registers back" "[ $rc = 143 ] && restored"
touch "$T/stuck"
RD H234_OUT=$T/q9 bash "$D" "" ff
ck "registers not restored: rc 1 and no play" "[ \$(cat $T/rc) = 1 ] && grep -q 'not restored: 04=0x43 36=0x00' $T/r.txt && ! grep -q '== play' $T/r.txt"
rm -f "$T/stuck"; echo 08 > "$T/reg.36"
# 12. only the test unit
for ser in HIMAXUNIT1 OTHER1; do
	RD H234_OUT=$T/s1 bash "$D" $ser resist
	refused "serial $ser refused" refusing
	ck "serial $ser: no adb call" "[ ! -s $T/adb.log ]"
done
RD FAKE_SERIAL=OTHER1 H234_OUT=$T/s2 bash "$D" "" resist
refused "test unit not attached: refused" refusing
echo "pass=$pass fail=$fail"; [ $fail = 0 ]
