#!/bin/bash
# #234: AW8695 "no vibration" diagnostic. READ-ONLY on the chip by default:
# register dumps (i2c bus of 0-005a, addr 0x5a) before, during and after one
# play, sampling of the play window every 50 ms, plus probe/firmware checks.
# Needs adb root and toybox i2cget (i2c-dev is built in: /dev/i2c-N). The
# driver owns the address, so every access uses -f.
#
# Not read on purpose in the main path: 0x06 RTP_DATA (FIFO) and 0x42 RAMDATA
# (each read moves the RAM address pointer). SYSINT 0x02 is read-to-clear: it
# is read once at the start (= everything latched since probe, the driver
# never reads it after init) and once at the end (= what this play latched).
# The driver does not use SYSINT, so clearing it changes nothing for it.
#
# Usage: h234-diag.sh [serial] [ff|hal|ramdump] [ms|bytes]
#   ff  (default): play with h234-ff (FF_RUMBLE, magnitude 65535 -> gain 0x80 scaled by
#       4200 mV / vbat, so 0x77..0xb3; about 0x7e at 4.25 V),
#       default 700 ms, at most 1000 ms. Samples 01 SYSST, 04, 05, 07, 30, 39,
#       46 every 50 ms over the window (14 samples for 700 ms).
#   hal: cmd vibrator_manager synced -f oneshot <ms> (through vibrator-hal-open)
#   ramdump [bytes|all]  (default 256): read back the waveform RAM and compare
#       with the firmware file (/vendor/firmware/aw8695_haptic_doha.bin, bytes
#       after the 4 byte header). THE ONLY VERB THAT WRITES: the RAM can only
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
# 3 INCONCLUSIVE (unreadable input, adb timeout or failure).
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
SER=${1:-}; MODE=${2:-ff}; ARG=${3:-}
case $MODE in
	ff|hal) MS=${ARG:-700}
		# 1-4 digits only: longer input could overflow the test below and fail open
		case $MS in ''|*[!0-9]*|?????*) echo "ms must be a number of 1-4 digits" >&2; exit 2;; esac
		MS=$((10#$MS)); [ "$MS" -ge 1 ] || { echo "ms must be at least 1" >&2; exit 2; }
		[ "$MS" -gt 1000 ] && MS=1000 ;;	# owner rule: vibration 1 s or less
	ramdump) MS=${ARG:-256}
		# the one verb that writes: explicit token first, before anything else
		[ "${H234_WRITE_OK:-}" = aw8695-ram ] || { echo "REFUSED: ramdump writes RAMADDRH/L; set H234_WRITE_OK=aw8695-ram to allow it" >&2; exit 2; }
		case $MS in
		all) ;;
		''|*[!0-9]*|??????*) echo "bytes must be a plain decimal of 1-5 digits or all" >&2; exit 2 ;;
		*) MS=$((10#$MS)); [ "$MS" -ge 1 ] || { echo "bytes must be at least 1" >&2; exit 2; } ;;
		esac ;;
	*) echo "usage: $0 [serial] [ff|hal|ramdump] [ms|bytes]" >&2; exit 2 ;;
esac
FF=${H234_FF:-$HERE/h234-ff}
A=(adb ${SER:+-s "$SER"})
OUT=${H234_OUT:-~/doha/mainline/logs/h234-diag-$(date +%m%d-%H%M%S)}; mkdir -p "$OUT"
RPID=""; PUSHED=0; CLEANED=0
# every adb call is bounded (a hung adb or wait-for-device must not block forever)
adbt() { timeout -k 2 "${H234_ADB_T:-30}" "${A[@]}" "$@"; }
cleanup() {
	[ "$CLEANED" = 0 ] || return 0; CLEANED=1
	[ -z "$RPID" ] || kill "$RPID" 2>/dev/null	# the adb shell; the phone script traps TERM and kills its play
	[ "$PUSHED" = 0 ] || adbt shell "rm -f /data/local/tmp/h234-ff /data/local/tmp/h234-diag-phone.sh /data/local/tmp/h234-ramdump-phone.sh /data/local/tmp/h234-play.txt" >/dev/null 2>&1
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

echo "== SYSINT 0x02 latched since probe: $(rd 0x02)  (b7 BSTERR b6 OV b5 UVLO b4 FF_AE b3 FF_AF b2 OCD b1 OT b0 DONE; 0x30/0x31 is normal)"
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
NS=$((MS / 50)); i=0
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

# ramdump: the only phone script with a write verb, limited to 0x40/0x41.
cat "$OUT/head.sh" - > "$OUT/ramdump.sh" <<'EOS'
N=$2
FW=${H234_FW:-/vendor/firmware/aw8695_haptic_doha.bin}
# everything below is checked before the first i2cset
[ "$DEVN" = 0-005a ] || refuse "device is $DEVN, want 0-005a (address exactly 0x5a)"
case $drv in aw8695-haptics|aw8695) ;; *) refuse "driver of $DEVN is '$drv', want aw8695-haptics" ;; esac
id=$(rd 0x00)
case $id in 0x95|0x97) ;; *) refuse "chip ID register 0x00 is '$id', want 0x95 (AW8695) or 0x97 (AW8697)" ;; esac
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
I2CSET=$(command -v i2cset || echo "toybox i2cset")
# the only write: RAM address registers 0x40 RAMADDRH, 0x41 RAMADDRL
# GO is re-read before every write: refuse if the chip started playing meanwhile
wa() { go=$(rd 0x05); case $go in 0x00|0x0) ;; *) echo "FAIL: GO 0x05=$go before write to $1, refusing"; return 1 ;; esac
	case $1 in 0x40|0x41) $I2CSET -f -y "$BUS" 0x5a "$1" "$2" ;;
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

if [ "$MODE" = ramdump ]; then SCR=h234-ramdump-phone.sh; SRC=ramdump.sh; else SCR=h234-diag-phone.sh; SRC=phone.sh; fi
PUSHED=1
adbt push "$OUT/$SRC" /data/local/tmp/$SCR >/dev/null || { echo "INCONCLUSIVE: push of $SRC failed" >&2; exit 3; }
# background + wait: a trapped INT/TERM/HUP then acts at once, and $RPID is killed
timeout -k 2 "${H234_RUN_T:-600}" "${A[@]}" shell "sh /data/local/tmp/$SCR $MODE $MS" > "$OUT/raw.txt" 2>&1 &
RPID=$!
wait "$RPID"; prc=$?; RPID=""
tr -d '\r' < "$OUT/raw.txt" | tee "$OUT/diag.txt"
adbt shell dmesg > "$OUT/dmesg.txt" 2>&1
echo "saved in $OUT"
case $prc in 0|1|2) rc=$prc ;; *) echo "INCONCLUSIVE: phone side rc=$prc (3 = unreadable, 124/137 = timeout, 255 = adb)" >&2; rc=3 ;; esac
[ "$rc" = 0 ] || { echo "h234-diag: rc=$rc" >&2; exit "$rc"; }
if [ "$MODE" = ramdump ]; then exit 0; fi
cat <<'EOF'
Reading it (AW8695/AW8697 4.14 driver register map):
- dump idle 04 SYSCTRL is 0x43 (b6 and b1 are chip reset defaults, b0 standby; after a play the driver
  only sets standby again, so 0x41 afterwards is normal too); 5f DETCTRL bit5 set; 2e PWMDBG 0x4x (24k);
  34 BSTCFG low bits 1; 21/22 BASE_ADDR = 08 00 (else firmware never loaded: open failed).
  07 WAVSEQ1 is 0x01 (reset default) until the first play, 0x02 after. 39 DATDBG idle 0x80.
- poll: 46 GLB_STATE must leave 0 while playing (non-zero = state machine running), 05 GO = 1,
  04 SYSCTRL = 0x40 (active, boost bypassed, RAM; 0x42 only with boost=1), 39 = 0x80 * 4200 / vbat
  (0x77..0xb3; 0x7e = about 4.25 V battery; 0x80 with boost=1), 07 = 0x02. GLB_STATE stuck at 0
  with GO=1 -> the chip refused to start (look at SYSST/SYSINT: OCD, UVLO, BSTERR, OT).
- 01 SYSST/02 SYSINT: b2 OCD (output short/over current), b5 UVLO, b7 BSTERR (boost fault) point to
  the output stage; b0 DONE only = played and finished.
  The latch since probe may show b5 UVLO + b4 FF_AE (0x30/0x31): normal, see HAPTICS.md. Only a UVLO,
  OCD or BSTERR latched by the play itself (second SYSINT read) is a fault.
- 2d PWMPRC b7, 3e PRLVL b7, 47 BST_AUTO b2, 1c TRG_CFG2 b2..0: downstream clears these at init,
  our driver does not (see research/haptics-234-nomotion.md). 36 ANACTRL b5 / 5b TRIM_LRA: f0 trim.
EOF
