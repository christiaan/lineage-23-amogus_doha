# Phone side of the #224 built-in mic test (run as root on the mainline product,
# push to /data/local/tmp with the static h234-ff haptics tool for VIBMS).
# Usage: sh mic-test.sh setup 1|2 VOL | cap NAME SECS [VIBMS] | off | regs
#        bash mic-test.sh selftest   (on the host: fake tinycap/tinymix, no phone)
# setup 1: main mic  = WCD ADC1 (AMIC1, Cirrus MICBIAS1A) -> SWR port 2 ch1 = SWR_MIC0
# setup 2: second mic = WCD ADC2 MUX INP3 (AMIC3, MICBIAS1B) -> SWR port 3 ch1 = SWR_MIC2
#          (stock amic3 path: TX SMIC MUX0 = ADC2, the same register value)
# cap: tinycap device 2 (MultiMedia3) to /data/local/tmp/NAME.wav; VIBMS > 0
#      plays an AW8695 effect of VIBMS ms (<= 1000) starting 1 s into the capture.
# Arguments: VOL a whole number 0-100 (input gain, not output); NAME only
# [A-Za-z0-9_-], 1-40 characters; SECS a whole number 1-60; VIBMS a whole
# number (more than 1000 is cut to 1000). Numbers are decimal without a
# leading zero (08 is octal in the phone's sh). Anything else is refused
# (exit 2), nothing written.
# setup reads every control it will write first and keeps the values it
# found in mic-test.state (the first values win if setup runs twice); off
# writes exactly those back, reads each back, and exits 1 listing what did
# not come back ("NOT RESTORED"), keeping the state. Without a saved state off
# writes nothing (exit 3). A control that can't be read refuses setup (exit
# 2) before the first write. INT/TERM/HUP during setup or cap kill the
# children and restore from the state. Every tinymix, tinycap and the
# vibration tool run under `timeout -k 2`; the output is mic only, no sound.
# Exit: 0 done (cap: a WAV with data; the levels are judged elsewhere),
# 1 NOT RESTORED, 2 refused or usage, 3 INCONCLUSIVE (a write that did not
# read back, tinycap failed or left no data, off without state).
[ "$1" = selftest ] && exec bash "$(dirname "$0")/tests/mic-test-selftest.sh"
# MIC_OUT only moves the scratch dir for the selftest; on the phone it is ignored
if [ "${DOHA_MIC_SELFTEST:-}" = 1 ]; then O=${MIC_OUT:-/data/local/tmp}; else O=/data/local/tmp; fi
STATE=$O/mic-test.state
TMO=5
VOLMAX=100
readonly TMO VOLMAX
INC=; RB=; SIG=; MODE=$1; CAPP=; VIBP=; DONE=
tm() { timeout -k 2 $TMO tinymix "$@"; }
norm() { case $1 in On) echo 1 ;; Off) echo 0 ;; *) echo "$1" ;; esac; }
rd() { # control: first line of its value; fails if unreadable or empty
	local v
	v=$(tm -v "$1" 2>/dev/null) || return 1
	v=$(printf '%s\n' "$v" | head -1 | sed 's/ *$//')
	[ -n "$v" ] || return 1
	printf '%s\n' "$v"
}
c() { # control value: write, then read back
	local now
	tm "$1" "$(norm "$2")" >/dev/null 2>&1 || { echo "tinymix '$1' $2 failed"; INC="$INC|write $1"; return 1; }
	now=$(rd "$1") && [ "$(norm "$now")" = "$(norm "$2")" ] || { echo "tinymix '$1': wrote $2, reads '$now'"; INC="$INC|readback $1"; return 1; }
}
usage() { echo "usage: sh mic-test.sh setup 1|2 VOL | cap NAME SECS [VIBMS] | off | regs" >&2; exit 2; }
num() { case $1 in 0) return 0 ;; ''|0*|*[!0-9]*|?????????*) return 1 ;; esac; } # decimal, no leading zero (08 is octal in some sh), at most 8 digits (32-bit sh: a wide VIBMS wrapped past the 1000 ms clamp, #256)
saved() { sed -n "s/^$1=//p" "$STATE" 2>/dev/null | head -1; } # control names have no regex characters
save_all() { # controls...: read the ones not in the state yet, before any write
	local n v new=$O/mic-test.state.new
	: > "$new"
	for n in "$@"; do
		grep -q "^$n=" "$STATE" 2>/dev/null && continue
		v=$(rd "$n") || { rm -f "$new"; echo "REFUSED: '$n' unreadable, nothing written"; exit 2; }
		echo "$n=$v" >> "$new"
	done
	cat "$new" >> "$STATE"; rm -f "$new"
}
restore_all() {
	local n v
	trap '' INT TERM HUP
	[ -z "$DONE" ] || return 0
	DONE=1
	[ -f "$STATE" ] || return 2
	RB=
	# last saved first
	sed '1!G;h;$!d' "$STATE" | while IFS= read -r l; do
		n=${l%%=*}; v=${l#*=}
		tm "$n" "$(norm "$v")" >/dev/null 2>&1 && [ "$(norm "$(rd "$n")")" = "$(norm "$v")" ] || echo "$n (was $v)"
	done > "$O/mic-test.rb"
	RB=$(tr '\n' '|' < "$O/mic-test.rb" | sed 's/|$//'); rm -f "$O/mic-test.rb"
	if [ -n "$RB" ]; then echo "NOT RESTORED: $RB (state kept in $STATE)"; return 1; fi
	rm -f "$STATE"; echo "restored from the saved values"; return 0
}
finish() {
	local rc=$?
	trap '' INT TERM HUP
	[ -z "$CAPP$VIBP" ] || { kill $CAPP $VIBP 2>/dev/null; wait; }
	if [ -n "$SIG" ] || [ "$MODE" = off ]; then
		restore_all; r=$?
		[ $r = 1 ] && rc=1
		[ "$MODE" = off ] && [ $r = 2 ] && { echo "no saved state ($STATE): nothing restored"; rc=3; }
	fi
	exit $rc
}
case $1 in setup|cap|off) trap finish EXIT
	trap 'SIG=1; trap "" INT TERM HUP; exit 130' INT
	trap 'SIG=1; trap "" INT TERM HUP; exit 143' TERM
	trap 'SIG=1; trap "" INT TERM HUP; exit 129' HUP ;; esac
case $1 in
setup)
	[ $# = 3 ] && { [ "$2" = 1 ] || [ "$2" = 2 ]; } && num "$3" && [ "$3" -le $VOLMAX ] || usage
	if [ "$2" = 1 ]; then
		save_all 'MultiMedia3 Mixer TX_CODEC_DMA_TX_3' 'TX DEC0 MUX' 'TX_AIF1_CAP Mixer DEC0' 'ADC2_MIXER Switch' 'ADC2 Switch' 'TX SMIC MUX0' 'ADC1 Switch' 'ADC1_MIXER Switch' 'ADC1 Volume'
	else
		save_all 'MultiMedia3 Mixer TX_CODEC_DMA_TX_3' 'TX DEC0 MUX' 'TX_AIF1_CAP Mixer DEC0' 'ADC1_MIXER Switch' 'ADC1 Switch' 'TX SMIC MUX0' 'ADC2 MUX' 'ADC2 Switch' 'ADC2_MIXER Switch' 'ADC2 Volume'
	fi
	c 'MultiMedia3 Mixer TX_CODEC_DMA_TX_3' 1
	c 'TX DEC0 MUX' SWR_MIC
	c 'TX_AIF1_CAP Mixer DEC0' 1
	if [ "$2" = 1 ]; then
		c 'ADC2_MIXER Switch' 0; c 'ADC2 Switch' 0
		c 'TX SMIC MUX0' SWR_MIC0
		c 'ADC1 Switch' 1; c 'ADC1_MIXER Switch' 1; c 'ADC1 Volume' "$3"
	else
		c 'ADC1_MIXER Switch' 0; c 'ADC1 Switch' 0
		c 'TX SMIC MUX0' SWR_MIC2
		c 'ADC2 MUX' INP3
		c 'ADC2 Switch' 1; c 'ADC2_MIXER Switch' 1; c 'ADC2 Volume' "$3"
	fi
	for n in 'TX SMIC MUX0' 'ADC1 Switch' 'ADC1_MIXER Switch' 'ADC1 Volume' 'ADC2 MUX' 'ADC2 Switch' 'ADC2_MIXER Switch' 'ADC2 Volume' 'TX_DEC0 Volume' 'DEC0 MODE'; do
		echo "  $n = $(tm "$n" 2>&1 | tr '\n' ' ')"
	done
	[ -z "$INC" ] || { echo "RESULT: INCONCLUSIVE${INC}"; exit 3; }
	echo "RESULT: setup $2 done; 'off' puts the saved values back" ;;
cap)
	[ $# -ge 3 ] && [ $# -le 4 ] || usage
	case $2 in ''|*[!A-Za-z0-9_-]*) echo "REFUSED: NAME must be [A-Za-z0-9_-]" >&2; exit 2 ;; esac
	[ ${#2} -le 40 ] || { echo "REFUSED: NAME longer than 40" >&2; exit 2; }
	num "$3" && [ "$3" -ge 1 ] && [ "$3" -le 60 ] || { echo "REFUSED: SECS must be a whole number 1-60" >&2; exit 2; }
	if [ $# = 4 ]; then num "$4" || { echo "REFUSED: VIBMS must be a whole number" >&2; exit 2; }; fi
	rm -f "$O/$2.wav"
	if [ "${4:-0}" -gt 0 ]; then
		ms=$4; [ "$ms" -gt 1000 ] && ms=1000
		node=
		for e in /sys/class/input/event*; do
			grep -qi aw8695 $e/device/name 2>/dev/null && node=/dev/input/${e##*/}
		done
		# the subshell's TERM trap kills whichever child (sleep, then h234-ff under
		# timeout, which passes the TERM on) it is waiting for, so finish() leaves none
		(
			c=; trap 'kill $c 2>/dev/null; exit 143' TERM
			sleep 1 & c=$!; wait $c
			timeout -k 2 5 $O/h234-ff $node $ms 65535 >/dev/null 2>&1 & c=$!; wait $c
		) &
		VIBP=$!
		echo "  vib $ms ms on $node at t=1s"
	fi
	# timeout runs as the background job itself, so a kill reaches it
	timeout -k 2 $(($3 + 10)) tinycap $O/$2.wav -D 0 -d 2 -c 1 -r 48000 -b 16 -p 960 -n 4 -T "$3" > $O/$2.cap.txt 2>&1 &
	CAPP=$!
	wait $CAPP; rc=$?; CAPP=
	echo "  tinycap rc=$rc: $(tr '\n' ' ' < $O/$2.cap.txt)"
	[ -z "$VIBP" ] || { wait $VIBP; VIBP=; }
	[ $rc = 0 ] || { echo "RESULT: INCONCLUSIVE (tinycap rc $rc)"; exit 3; }
	[ -f "$O/$2.wav" ] && [ "$(wc -c < "$O/$2.wav")" -gt 44 ] || { echo "RESULT: INCONCLUSIVE (no WAV data in $O/$2.wav)"; exit 3; }
	echo "RESULT: captured $O/$2.wav" ;;
off) ;;   # the work is finish()'s restore_all
regs)
	mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null
	for d in /sys/kernel/debug/regmap/*; do
		case $d in *cs48l32*|*spi*) grep -E '^0*(2000|2408|2410|2418):' $d/registers 2>/dev/null | sed "s|^|$(basename $d) |" ;; esac
	done ;;
*) usage ;;
esac
