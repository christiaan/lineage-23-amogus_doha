#!/bin/bash
# #234: AW8695 "no vibration" diagnostic. First measures the motor's
# resistance, because without a working motor no felt test means anything (the
# test unit's motor is broken or disconnected, #234 comment 23156). Then
# register dumps (i2c bus of 0-005a, addr 0x5a) before, during and after one
# play, sampling of the play window every 50 ms, plus probe/firmware checks.
# Drives the test unit only (doha_guard).
# Needs adb root and toybox i2cget (i2c-dev is built in: /dev/i2c-N). The
# driver owns the address, so every access uses -f.
#
# Not read on purpose in the main path: 0x06 RTP_DATA (FIFO) and 0x42 RAMDATA
# (each read moves the RAM address pointer). SYSINT 0x02 is read-to-clear: it
# is read before the resistance check (= everything latched since the driver
# last read it: probe or the last play), before the play, and once at the end
# (= what this play latched). Clearing it changes nothing for the driver.
#
# Usage: h234-diag.sh [serial] [ff|hal|resist|ramdump] [ms|bytes]
#   resist: only the resistance check, which ff and hal run first. The same
#       sequence as lra_resistance in the vendor driver: RAMINIT on and boost
#       off (0x04), H bridge high impedance (0x36), ADC clock 1.5 MHz (0x5e),
#       RL_DETECT + DIAG_GO (0x5f), then RLDET 0x60 * 298 mOhm, five times. It
#       doesn't play. It writes only those four registers and puts them back
#       (checked). Refuses unless device, driver and chip ID are the expected
#       ones and nothing plays. A good motor reads 73..76 (about 22 ohm, Himax
#       phone); 255 is the top of the scale: no motor connected.
#   ff  (default): play with h234-ff (FF_RUMBLE, magnitude 65535 -> gain 0x80 scaled by
#       4200 mV / vbat, so 0x77..0xb3; about 0x7e at 4.25 V),
#       default 700 ms, at most 1000 ms. Samples 01 SYSST, 04, 05, 07, 30, 39,
#       46 every 50 ms over the window (14 samples for 700 ms). Below 100 ms
#       the driver plays the click (waveform 1 once, boost on, gain 0x80)
#       since patch 0283.
#   hal: cmd vibrator_manager synced -f oneshot <ms> (through vibrator-hal-open)
#   ramdump [bytes|all]  (default 256): read back the waveform RAM and compare
#       with the firmware file (/vendor/firmware/aw8695_haptic_doha.bin, bytes
#       after the 4 byte header). Writes too: the RAM can only
#       be read through RAMDATA 0x42 after setting the RAM address, so it writes
#       RAMADDRH 0x40 and RAMADDRL 0x41 (nothing else; the phone side refuses
#       any other register, and refuses while GO 0x05 is set). It moves only the
#       RAM pointer, which the driver sets itself before any RAM access (load).
#       Needs the env token H234_WRITE_OK=aw8695-ram (exact), else it refuses
#       (rc 2) before touching adb. On the phone it also refuses (rc 2) before
#       the first i2cset unless: device is 0-005a (numeric bus, address 0x5a),
#       the bound driver is aw8695-haptics, chip ID register 0x00 reads 0x95
#       (AW8695) or 0x97 (AW8697; ids from patch 0073), the firmware file is
#       sane (5..131076 bytes, 4 hex header bytes) and N is a plain decimal.
#       It does not play and never sets SYSCTRL RAMINIT: if the chip returns
#       nothing useful without it, the report says so.
# Exit codes: 0 ok, 1 failure/mismatch, 2 refused (bad argument, token, chip),
# 3 INCONCLUSIVE (unreadable input, adb timeout or failure), 4 no working motor
# measured (ff and hal still play, for the registers; a play failure wins).
# Output: ~/doha/mainline/logs/h234-diag-<date>/ (diag.txt + dmesg.txt);
# H234_OUT overrides the directory, H234_FF the h234-ff binary (build: see
# h234-ff.c, aarch64 freestanding: clang --target=aarch64-linux-gnu
# -static -nostdlib -O2 -o h234-ff h234-ff.c).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
# `x &` and `nohup x` start with INT/HUP ignored and bash cannot trap those:
# re-exec once with the defaults so the traps below work (lib/doha-test.sh).
. "$HERE/lib/doha-test.sh"
doha_int_default "$@"
MODE=${2:-ff}; ARG=${3:-}
case $MODE in
	ff|hal) MS=${ARG:-700}
		# 1-4 digits only: longer input could overflow the test below and fail open
		case $MS in ''|*[!0-9]*|?????*) echo "ms must be a number of 1-4 digits" >&2; exit 2;; esac
		MS=$((10#$MS)); [ "$MS" -ge 1 ] || { echo "ms must be at least 1" >&2; exit 2; }
		[ "$MS" -gt 1000 ] && MS=1000 ;;	# owner rule: vibration 1 s or less
	resist) MS=0; [ -z "$ARG" ] || { echo "resist takes no argument" >&2; exit 2; } ;;
	ramdump) MS=${ARG:-256}
		# writes: explicit token first, before anything else
		[ "${H234_WRITE_OK:-}" = aw8695-ram ] || { echo "REFUSED: ramdump writes RAMADDRH/L; set H234_WRITE_OK=aw8695-ram to allow it" >&2; exit 2; }
		case $MS in
		all) ;;
		''|*[!0-9]*|??????*) echo "bytes must be a plain decimal of 1-5 digits or all" >&2; exit 2 ;;
		*) MS=$((10#$MS)); [ "$MS" -ge 1 ] || { echo "bytes must be at least 1" >&2; exit 2; } ;;
		esac ;;
	*) echo "usage: $0 [serial] [ff|hal|resist|ramdump] [ms|bytes]" >&2; exit 2 ;;
esac
FF=${H234_FF:-$HERE/h234-ff}
doha_guard "${1:-}" || exit 2
A=(adb -s "$DOHA_S")
OUT=${H234_OUT:-~/doha/mainline/logs/h234-diag-$(date +%m%d-%H%M%S)}; mkdir -p "$OUT"
RPID=""; PUSHED=0; CLEANED=0
# every adb call is bounded (a hung adb or wait-for-device must not block forever)
adbt() { timeout -k 2 "${H234_ADB_T:-30}" "${A[@]}" "$@"; }
cleanup() {
	[ "$CLEANED" = 0 ] || return 0; CLEANED=1
	[ -z "$RPID" ] || kill "$RPID" 2>/dev/null	# the adb shell; the phone script traps TERM and kills its play
	[ "$PUSHED" = 0 ] || adbt shell "rm -f /data/local/tmp/h234-ff /data/local/tmp/h234-diag-phone.sh /data/local/tmp/h234-ramdump-phone.sh /data/local/tmp/h234-resist-phone.sh /data/local/tmp/h234-play.txt" >/dev/null 2>&1
}
trap cleanup EXIT
trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP

adbt root >/dev/null 2>&1; sleep 2
timeout -k 2 "${H234_WFD_T:-60}" "${A[@]}" wait-for-device || { echo "INCONCLUSIVE: adb wait-for-device failed or timed out" >&2; exit 3; }
if [ "$MODE" = ff ]; then
	[ -f "$FF" ] && [ -r "$FF" ] || { echo "INCONCLUSIVE: no readable $FF (build it from h234-ff.c)" >&2; exit 3; }
	PUSHED=1; adbt push "$FF" /data/local/tmp/h234-ff >/dev/null || { echo "INCONCLUSIVE: push of h234-ff failed" >&2; exit 3; }
fi

# Phone script common head: find the chip, read helper. i2cset is shadowed by a
# function that refuses, so the main path cannot write even by mistake.
# Phone exit codes: 0 ok, 1 failure, 2 refused, 3 inconclusive.
cat > "$OUT/head.sh" <<'EOS'
TMPD=${H234_TMP:-/data/local/tmp}; SYS=${H234_SYS:-/sys}
refuse() { echo "REFUSED: $*"; exit 2; }
I2CGET=$(command -v i2cget || echo "toybox i2cget")
$I2CGET --help >/dev/null 2>&1 || { echo "INCONCLUSIVE: no i2cget (toybox i2c tools missing)"; exit 3; }
dev=$(ls -d $SYS/bus/i2c/devices/*-005a 2>/dev/null | head -1)
[ -n "$dev" ] || { echo "INCONCLUSIVE: no i2c device *-005a"; exit 3; }
DEVN=$(basename "$dev"); BUS=${DEVN%%-*}
case $BUS in ''|*[!0-9]*) refuse "i2c bus '$BUS' of $DEVN is not numeric" ;; esac
drv=$(basename "$(readlink "$dev/driver" 2>/dev/null)" 2>/dev/null)
[ -n "$drv" ] || drv=$(cat "$dev/name" 2>/dev/null)
echo "== device $dev (bus $BUS), driver: $drv"
rd() { $I2CGET -f -y "$BUS" 0x5a "$1" 2>&1; }
EOS

# Added for the two scripts that write (resist, ramdump), not for the play.
cat "$OUT/head.sh" - > "$OUT/whead.sh" <<'EOS'
# refuses unless this is the expected chip
chipcheck() {
	[ "$DEVN" = 0-005a ] || refuse "device is $DEVN, want 0-005a (address exactly 0x5a)"
	case $drv in aw8695-haptics|aw8695) ;; *) refuse "driver of $DEVN is '$drv', want aw8695-haptics" ;; esac
	id=$(rd 0x00)
	case $id in 0x95|0x97) ;; *) refuse "chip ID register 0x00 is '$id', want 0x95 (AW8695) or 0x97 (AW8697)" ;; esac
	I2CSET=$(command -v i2cset || echo "toybox i2cset")
}
# one byte; toybox i2cset takes its last argument as the mode, so the b is needed
wr() { $I2CSET -f -y "$BUS" 0x5a "$1" "$2" b; }
EOS

# resist: motor resistance, no play. Writes 0x04, 0x36, 0x5e, 0x5f and restores them.
cat "$OUT/whead.sh" - > "$OUT/resist.sh" <<'EOS'
chipcheck
h() { printf '0x%02x' "$(($1))"; }
go=$(rd 0x05)
case $go in 0x00) ;; 0x[0-9a-f]*) refuse "GO 0x05=$go (playing?)" ;; *) echo "INCONCLUSIVE: GO 0x05 unreadable ('$go')"; exit 3 ;; esac
O04=$(rd 0x04); O36=$(rd 0x36); O5E=$(rd 0x5e); O5F=$(rd 0x5f)
for v in "$O04" "$O36" "$O5E" "$O5F"; do
	case $v in 0x[0-9a-f][0-9a-f]) ;; *) echo "INCONCLUSIVE: register unreadable ('$v')"; exit 3 ;; esac
done
echo "== SYSINT 0x02 latched before the check: $(rd 0x02)"
echo "== motor resistance (04=$O04 36=$O36 5e=$O5E 5f=$O5F before)"
ws() { case $1 in 0x04|0x36|0x5e|0x5f) wr "$1" "$2" ;; *) echo "REFUSED: resist does not write $1"; return 1 ;; esac; }
restore() {
	trap '' INT TERM HUP
	ws 0x5f "$(h "$((O5F & 0xfe))")"; ws 0x36 "$O36"; ws 0x5e "$O5E"; ws 0x04 "$O04"
	n04=$(rd 0x04); n36=$(rd 0x36); n5e=$(rd 0x5e); n5f=$(rd 0x5f)
	[ "$n04 $n36 $n5e $n5f" = "$O04 $O36 $O5E $(h "$((O5F & 0xfe))")" ] && return 0
	echo "FAIL: registers not restored: 04=$n04 36=$n36 5e=$n5e 5f=$n5f"; return 1
}
trap 'rc=$?; restore || rc=1; exit $rc' EXIT; trap 'exit 143' INT TERM HUP
werr() { echo "INCONCLUSIVE: register write failed"; exit 3; }
ws 0x04 "$(h "$(( (O04 | 0x20) & 0xfd))")" || werr
ws 0x36 "$(h "$((O36 & 0xf7))")" || werr
ws 0x5e "$(h "$(( (O5E & 0x1f) | 0x60))")" || werr
open=0; low=0; good=0; i=0
while [ $i -lt 5 ]; do
	ws 0x5f "$(h "$(( (O5F | 0x40) & 0xfe))")" || werr
	ws 0x5f "$(h "$((O5F | 0x41))")" || werr
	sleep 0.05
	v=$(rd 0x60)
	case $v in 0x[0-9a-f][0-9a-f]) ;; *) echo "INCONCLUSIVE: RLDET 0x60 unreadable ('$v')"; exit 3 ;; esac
	n=$((v)); echo "  RLDET 0x60=$v: $((n * 298)) mOhm"
	if [ $n -eq 255 ]; then open=$((open+1)); elif [ $n -lt 10 ]; then low=$((low+1)); else good=$((good+1)); fi
	i=$((i+1))
done
trap - EXIT
restore || exit 1
[ $open = 5 ] && { echo "NO MOTOR: every reading is at the top of the scale (76 ohm or more): motor broken or not connected"; exit 4; }
[ $low = 5 ] && { echo "NO MOTOR: every reading is below 3 ohm: motor or line shorted"; exit 4; }
[ $good = 5 ] && { echo "motor connected (about 22 ohm is normal)"; exit 0; }
echo "INCONCLUSIVE: the readings disagree"; exit 3
EOS

cat "$OUT/head.sh" - > "$OUT/phone.sh" <<'EOS'
MODE=$1; MS=$2
case $MS in ''|*[!0-9]*|?????*) MS=1000 ;; esac
[ "$MS" -gt 1000 ] && MS=1000
i2cset() { echo "REFUSED: main path is read-only (i2cset $*)"; return 1; }
i2ctransfer() { echo "REFUSED: main path is read-only"; return 1; }
pid=""
# direct children of $1 (the timeout wrapper's real command)
kids() { for p in /proc/[0-9]*; do pp=$(sed -n 's/^PPid:[[:space:]]*//p' "$p/status" 2>/dev/null); [ "$pp" = "$1" ] && echo "${p#/proc/}"; done; }
killplay() { [ -n "$pid" ] || return 0; k=$(kids "$pid"); kill "$pid" 2>/dev/null; [ -z "$k" ] || kill -9 $k 2>/dev/null; pid=""; }
trap killplay EXIT; trap 'exit 143' INT TERM HUP
ls -l /dev/i2c-$BUS
# register list: all documented registers except 0x06 RTP_DATA, 0x42 RAMDATA
REGS="00 01 03 04 05 07 08 09 0a 0b 0c 0d 0e 0f 10 11 12 13 14 15 16 17 18 19 1a 1b 1c
20 21 22 23 24 25 26 27 28 29 2a 2b 2c 2d 2e 2f 30 31 32 33 34 35 36 37 38 39 3a 3b 3c 3d 3e 3f
40 41 46 47 48 49 4a 4b 4c 4d 5b 5d 5e 5f 60 61 62 63 64 65 66 67 68 69 6a 6b 6d 6f 70 71 72 73"
dump() { echo "== dump $1 ($(date +%T.%N | cut -c1-12))"; n=0; line=""
	for g in $REGS; do line="$line $g=$(rd 0x$g | sed 's/^0x//')"; n=$((n+1))
		[ $n -eq 8 ] && { echo "$line"; line=""; n=0; }; done; [ -n "$line" ] && echo "$line"; }

echo "== input node"
node=""
for d in /sys/class/input/event*; do
	[ "$(cat $d/device/name 2>/dev/null)" = aw8695-haptics ] && node=/dev/input/$(basename $d)
done
echo "node=$node"
[ -n "$node" ] && for p in /proc/[0-9]*; do ls -l $p/fd 2>/dev/null | grep -q " $node\$" &&
	echo "  open by pid $(basename $p) $(cat $p/comm)"; done
echo "== firmware file"; ls -l /vendor/firmware/aw8695* 2>&1; cat /proc/cmdline | tr ' ' '\n' | grep firmware_class
echo "== dmesg aw8695/0-005a"; dmesg | grep -i -E "aw8695|-005a|haptic" | tail -20

echo "== SYSINT 0x02 latched before the play: $(rd 0x02)  (b7 BSTERR b6 OV b5 UVLO b4 FF_AE b3 FF_AF b2 OCD b1 OT b0 DONE; 0x30/0x31 is normal)"
dump idle

echo "== play: $MODE $MS ms"
# the play is bounded twice: MS <= 1000 (here and in h234-ff), and timeout -k
if [ "$MODE" = hal ]; then
	timeout -k 1 3 cmd vibrator_manager synced -f oneshot "$MS" > $TMPD/h234-play.txt 2>&1 &
else
	chmod +x $TMPD/h234-ff
	timeout -k 1 3 $TMPD/h234-ff "$node" "$MS" 65535 > $TMPD/h234-play.txt 2>&1 &
fi
pid=$!
# one sample every 50 ms over the play window (MS/50 samples, 14 for 700 ms):
# SYSST 01, SYSCTRL 04, GO 05, DBGSTAT 30, DATDBG 39 (gain), GLB_STATE 46, WAVSEQ1 07
echo "== poll every 50 ms (n, t, 01 SYSST, 04 SYSCTRL, 05 GO, 07 SEQ1, 30 DBGSTAT, 39 GAIN, 46 GLB_STATE)"
NS=$((MS / 50)); [ $NS -ge 1 ] || NS=1; i=0
while [ $i -lt $NS ]; do
	echo "sample $i $(date +%S.%N | cut -c1-6) $(rd 0x01) $(rd 0x04) $(rd 0x05) $(rd 0x07) $(rd 0x30) $(rd 0x39) $(rd 0x46)"
	i=$((i+1)); sleep 0.05
done
dump during
wait $pid; prc=$?; pid=""; echo "play rc=$prc out: $(cat $TMPD/h234-play.txt)"
sleep 0.3
echo "== SYSINT 0x02 latched by this play: $(rd 0x02)"
dump after
echo "== dmesg tail"; dmesg | grep -i -E "aw8695|-005a|i2c|geni" | tail -10
[ "$prc" = 0 ] || exit 1
EOS

# ramdump: writes too, limited to 0x40/0x41.
cat "$OUT/whead.sh" - > "$OUT/ramdump.sh" <<'EOS'
N=$2
FW=${H234_FW:-/vendor/firmware/aw8695_haptic_doha.bin}
# everything below is checked before the first i2cset
chipcheck
case $N in all) ;; ''|0*|*[!0-9]*|??????*) refuse "N '$N' is not a plain decimal of 1-5 digits (no leading zero) or all" ;; esac
[ -f "$FW" ] && [ -r "$FW" ] || { echo "INCONCLUSIVE: cannot read $FW"; exit 3; }
fsz=$(wc -c < "$FW" 2>/dev/null | tr -d ' ')
case $fsz in ''|*[!0-9]*) echo "INCONCLUSIVE: cannot size $FW"; exit 3 ;; esac
case $fsz in ???????*) refuse "firmware size $fsz not within 5..131076" ;; esac	# 32-bit test: no wrap
[ "$fsz" -ge 5 ] && [ "$fsz" -le 131076 ] || refuse "firmware size $fsz not within 5..131076"
set -- $(od -An -v -tx1 -N4 "$FW" 2>/dev/null)
[ $# = 4 ] || refuse "firmware header unreadable or short"
for b in "$@"; do case $b in [0-9a-f][0-9a-f]) ;; *) refuse "firmware header byte '$b' is not hex" ;; esac; done
hdr="$*"; bh=$3; bl=$4
size=$((fsz - 4))
case $N in all) N=$size ;; esac
[ "$N" -gt "$size" ] && N=$size
# the only write: RAM address registers 0x40 RAMADDRH, 0x41 RAMADDRL
# GO is re-read before every write: refuse if the chip started playing meanwhile
wa() { go=$(rd 0x05); case $go in 0x00|0x0) ;; *) echo "FAIL: GO 0x05=$go before write to $1, refusing"; return 1 ;; esac
	case $1 in 0x40|0x41) wr "$1" "$2" ;;
	*) echo "REFUSED: ramdump writes only 0x40/0x41, not $1"; return 1 ;; esac; }
go=$(rd 0x05)
case $go in 0x00|0x0) ;; 0x[0-9a-f]*) echo "FAIL: GO 0x05=$go (playing?), not touching the RAM pointer"; exit 1 ;;
	*) echo "INCONCLUSIVE: GO 0x05 unreadable ('$go')"; exit 3 ;; esac
echo "== firmware $FW: header $hdr, base 0x$bh$bl"
echo "== BASE_ADDR regs 0x21/0x22 as the driver wrote them: $(rd 0x21) $(rd 0x22)  (RAMADDR 0x40/0x41 before: $(rd 0x40) $(rd 0x41))"
echo "== writing RAMADDRH/L = $bh $bl, reading $N of $size bytes from RAMDATA 0x42"
wa 0x40 0x$bh || exit 1
wa 0x41 0x$bl || exit 1
exp=$(od -An -v -tx1 -j4 -N"$N" "$FW" | tr -s ' \n' '  ')
i=0; bad=0; allff=0; allzero=0; unread=0
for e in $exp; do
	v=$(rd 0x42 | sed 's/^0x//')
	case $v in ??) ;; *) echo "FAIL: read of 0x42 gave '$v' at byte $i"; unread=1; break ;; esac
	[ "$v" = ff ] && allff=$((allff+1)); [ "$v" = 00 ] && allzero=$((allzero+1))
	if [ "$v" != "$e" ]; then bad=$((bad+1)); [ $bad -le 8 ] && echo "  mismatch at RAM+$i: chip $v, firmware $e"; fi
	i=$((i+1))
done
echo "== RAMADDR 0x40/0x41 after: $(rd 0x40) $(rd 0x41)  (advanced by $i = pointer auto-increments)"
echo "== ramdump: compared=$i mismatches=$bad chip_ff=$allff chip_00=$allzero"
[ "$unread" = 0 ] || { echo "INCONCLUSIVE: RAMDATA unreadable"; exit 3; }
[ "$bad" = 0 ] && { echo "RAM matches the firmware file"; exit 0; }
echo "RAM DIFFERS (or RAMDATA unreadable without RAMINIT)"; exit 1
EOS

# phone_run LOCAL REMOTE: pushes and runs one phone script, appends its output to
# diag.txt. Background + wait: a trapped INT/TERM/HUP then acts at once, and
# $RPID is killed. Returns the phone side's rc.
phone_run() {
	PUSHED=1
	adbt push "$OUT/$1" "/data/local/tmp/$2" >/dev/null || { echo "INCONCLUSIVE: push of $1 failed" >&2; exit 3; }
	timeout -k 2 "${H234_RUN_T:-600}" "${A[@]}" shell "sh /data/local/tmp/$2 $MODE $MS" > "$OUT/raw.txt" 2>&1 &
	RPID=$!
	local r; wait "$RPID"; r=$?; RPID=""
	tr -d '\r' < "$OUT/raw.txt" | tee -a "$OUT/diag.txt"
	return $r
}
: > "$OUT/diag.txt"
motor=0; prc=0
case $MODE in
	ramdump) phone_run ramdump.sh h234-ramdump-phone.sh; prc=$? ;;
	resist) phone_run resist.sh h234-resist-phone.sh; prc=$? ;;
	*)	phone_run resist.sh h234-resist-phone.sh; motor=$?
		# rc 1: the check couldn't put its registers back, so no play on top of that
		[ $motor != 1 ] || { echo "h234-diag: registers not restored, not playing; reboot the phone" >&2; exit 1; }
		phone_run phone.sh h234-diag-phone.sh; prc=$? ;;
esac
adbt shell dmesg > "$OUT/dmesg.txt" 2>&1
echo "saved in $OUT"
case $prc in 0|1|2|4) rc=$prc ;; *) echo "INCONCLUSIVE: phone side rc=$prc (3 = unreadable, 124/137 = timeout, 255 = adb)" >&2; rc=3 ;; esac
case $motor in
	0) ;;
	4) echo "NO WORKING MOTOR: whether this play is felt says nothing about the driver" >&2; [ "$rc" != 0 ] || rc=4 ;;
	*) echo "motor resistance not measured (rc=$motor): a play that isn't felt can still be the motor" >&2 ;;
esac
case $MODE in ramdump|resist) [ "$rc" = 0 ] || echo "h234-diag: rc=$rc" >&2; exit "$rc" ;; esac
case $rc in 0|4) ;; *) echo "h234-diag: rc=$rc" >&2; exit "$rc" ;; esac
cat <<'EOF'
Reading it (AW8695/AW8697 4.14 driver register map):
- dump idle 04 SYSCTRL is 0x43 (b6 and b1 are chip reset defaults, b0 standby; after a play the driver
  only sets standby again, so 0x41 afterwards is normal too); 5f DETCTRL bit5 set; 2e PWMDBG 0x4x (24k);
  34 BSTCFG low bits 1; 21/22 BASE_ADDR = 08 00 (else firmware never loaded: open failed).
  07 WAVSEQ1 is 0x01 (reset default) until the first play, 0x02 after. 39 DATDBG idle 0x80.
- poll: 46 GLB_STATE must leave 0 while playing (non-zero = state machine running), 05 GO = 1,
  04 SYSCTRL = 0x40 (active, boost bypassed, RAM; 0x42 only with boost=1), 39 = 0x80 * 4200 / vbat
  (0x77..0xb3; 0x7e = about 4.25 V battery; 0x80 with boost=1), 07 = 0x02. A play below 100 ms (since
  patch 0283): 04 = 0x42, 39 = 0x80, 07 = 0x01, and GO clears itself after 27 ms. GLB_STATE stuck at 0
  with GO=1 -> the chip refused to start (look at SYSST/SYSINT: OCD, UVLO, BSTERR, OT).
- 01 SYSST/02 SYSINT: b2 OCD (output short/over current), b5 UVLO, b7 BSTERR (boost fault) point to
  the output stage; b0 DONE only = played and finished.
  The latch before the play may show b5 UVLO + b4 FF_AE (0x30/0x31): normal, see HAPTICS.md. Only a UVLO,
  OCD or BSTERR latched by the play itself (second SYSINT read) is a fault.
- 2d PWMPRC b7, 3e PRLVL b7, 47 BST_AUTO b2, 1c TRG_CFG2 b2..0: downstream clears these at init,
  our driver does not (see research/haptics-234-nomotion.md). 36 ANACTRL b5 / 5b TRIM_LRA: f0 trim.
EOF
exit "$rc"
