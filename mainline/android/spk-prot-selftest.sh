#!/bin/bash
# Host test of doha_spk_prot.sh (doha_android#366): fake firmware dir, fake
# calibration files, a fake tinymix that keeps its controls in a file.
# Touches no phone and plays no sound. Usage: mainline/android/spk-prot-selftest.sh
# (needs sh = dash or bash; runs the script with `sh`).
set -u
here=$(cd "$(dirname "$0")" && pwd)
S=$here/device/motorola/amogus_doha_mainline/rootdir/doha_spk_prot.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir "$T/bin"
cat > "$T/bin/log" <<'X'
#!/bin/sh
shift 4 2>/dev/null; echo "$*" >> "$T_DIR/log"
X
cat > "$T/bin/setprop" <<'X'
#!/bin/sh
echo "$2" > "$T_DIR/prop.$1"; echo "$2" >> "$T_DIR/hist.$1"
X
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
# T_GEN_BUMP=1: the generation reads as 99 from its second read on (a new
# setup started while this apply runs)
# T_GEN_BUMP_AFTER_DSP=1: it reads 99 once SPK PCM Source holds DSP (a new
# setup started during the apply's tinymix calls, after its first gen check)
if [ "$1" = vendor.doha.audio.spkprot_gen ] && [ -n "$T_GEN_BUMP_AFTER_DSP" ] &&
	[ "$(cat "$T_DIR/ctl/SPK PCM Source" 2>/dev/null)" = DSP ]; then
	echo 99; exit 0
fi
if [ "$1" = vendor.doha.audio.spkprot_gen ] && [ -n "$T_GEN_BUMP" ]; then
	echo x >> "$T_DIR/genreads"
	[ "$(wc -l < "$T_DIR/genreads")" -ge 2 ] && { echo 99; exit 0; }
fi
cat "$T_DIR/prop.$1" 2>/dev/null; true
X
# fake tinymix: `-D n name value...` stores, `-D n -v name` prints; the
# control names it knows come from $T_DIR/ctl.list (a write to another name fails);
# T_FAIL_CAL=1 makes CAL_* writes fail (not exposed), T_FAIL_ALL=1 makes
# every write fail (-v still works for existing controls), T_CAL_STUCK=1
# makes CAL_* writes "succeed" without changing the value.
# CAL_* behave like the real tinymix (external/tinyalsa) on a 4-byte BYTES
# control: one argument per byte, each 0..255 (else exit 1), exit 2 even
# on success, -v prints " %02x" per byte from a signed char (>= 0x80 shows
# as ffffffXX). $T_DIR/writes gets the big-endian word in decimal.
cat > "$T/bin/tinymix" <<'X'
#!/bin/bash
shift 2
if [ "$1" = -v ]; then
	# T_CAL_DELAY=n: CAL_R does not exist for the first n reads (async fw load)
	case "$2" in *CAL_R)
		n=$(cat "$T_DIR/delay" 2>/dev/null || echo 0)
		if [ "$n" -lt "${T_CAL_DELAY:-0}" ]; then echo $((n + 1)) > "$T_DIR/delay"; exit 1; fi ;;
	esac
	# T_PRE_FAIL=1: Preload reads fail (timeout/wedged ADSP); T_PRE_EMPTY=1: empty
	case "$2" in *Preload*)
		[ "${T_PRE_FAIL:-0}" = 1 ] && exit 1
		[ "${T_PRE_EMPTY:-0}" = 1 ] && exit 0
		# a boot: the control exists and reads Off
		[ -e "$T_DIR/ctl/$2" ] || { echo Off; exit 0; } ;;
	esac
	cat "$T_DIR/ctl/$2" 2>/dev/null || exit 1; exit 0
fi
[ "${T_FAIL_ALL:-0}" = 1 ] && exit 3
# T_FAIL_ONLY=glob: writes to controls matching it fail (exit 3)
if [ -n "${T_FAIL_ONLY:-}" ]; then case "$1" in $T_FAIL_ONLY) exit 3 ;; esac; fi
c=$1; shift
case "$c" in *CAL_*)
	[ "${T_FAIL_CAL:-0}" = 1 ] && exit 1
	[ -e "$T_DIR/ctl/$c" ] || exit 2
	echo "$c bytes $*" >> "$T_DIR/rawwrites"
	[ $# = 4 ] || { echo "fake: $c needs 4 byte args" >&2; exit 1; }
	v=0; out=
	for b in "$@"; do
		[ "$b" -ge 0 ] 2>/dev/null && [ "$b" -le 255 ] || { echo "$b should be between [0, 0xff]" >&2; exit 1; }
		v=$(((v << 8) | b))
		if [ "$b" -ge 128 ]; then out="$out $(printf ' ffffff%02x' "$b")"; else out="$out $(printf ' %02x' "$b")"; fi
	done
	echo "$c = $v" >> "$T_DIR/writes"
	[ "${T_CAL_STUCK:-0}" = 1 ] || echo "${out# }" > "$T_DIR/ctl/$c"
	exit 2 ;;
esac
echo "$c = $1" >> "$T_DIR/writes"
# T_DSP_STUCK=1: the write to DSP is "accepted" but the control keeps ASP
[ "${T_DSP_STUCK:-0}" = 1 ] && [ "$c" = "SPK PCM Source" ] && [ "$1" = DSP ] && exit 0
echo "$1" > "$T_DIR/ctl/$c"
# Preload on = the firmware loads and cs_dsp creates the amp's CAL_* controls
# with the firmware's defaults (p1223b RCV: CAL_AMBIENT 00 00 00 17)
case "$c" in *Preload*) [ "$1" = 1 ] && for k in R AMBIENT STATUS CHECKSUM; do
	d=' 00  00  00  00'; [ $k = AMBIENT ] && d=' 00  00  00  17'
	echo "$d" > "$T_DIR/ctl/${c% DSP1 Preload Switch} DSP1 Protection cd CAL_$k"; done ;;
esac
exit 0
X
printf '#!/bin/sh\n:\n' > "$T/bin/sleep"
chmod +x "$T"/bin/*
export T_DIR=$T PATH="$T/bin:$PATH" TINYMIX="$T/bin/tinymix"
export DOHA_SPK_MNT=/mnt/x DOHA_SPK_MOUNTS=$T/mounts DOHA_SPK_KMSG=$T/kmsg
export DOHA_SPK_CARD=0 DOHA_SPK_FW_DIR=$T/fw DOHA_SPK_CAL_DIR=$T/cal DOHA_SPK_MIXER_STATE=ok
pass=0 fail=0
ok() { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
expect() { # description command...
	local d=$1; shift
	if "$@"; then ok "$d"; else bad "$d"; fi
}
reset() {
	rm -f "$T/delay"; rm -rf "$T/fw" "$T/cal" "$T/ctl" "$T"/prop.* "$T"/hist.* "$T/log" "$T/writes" "$T/rawwrites" "$T/kmsg"
	touch "$T/kmsg"
	mkdir -p "$T/fw" "$T/cal" "$T/ctl"
	local p=$T/fw/cs35l41-dsp1-spk-prot-doha a
	for a in spk rcv; do echo x > "$p-$a.wmfw"; echo x > "$p-$a.bin"; done
	printf 5432 > "$T/cal/spk_cal_r"; printf 23 > "$T/cal/spk_ambient"
	printf 6001 > "$T/cal/rcv_cal_r"; printf 24 > "$T/cal/rcv_ambient"
	rm -f "$T/genreads"; unset T_GEN_BUMP
	unset T_PRE_FAIL T_PRE_EMPTY T_FAIL_CAL T_FAIL_ALL T_CAL_DELAY T_CAL_STUCK T_DSP_STUCK
	echo "/dev/x /mnt/x ext4 ro 0 0" > "$T/mounts"
}
prop() { cat "$T/prop.vendor.doha.audio.spkprot" 2> /dev/null; }
wrote() { grep -qx "$1" "$T/writes" 2> /dev/null; }
nowrite() { ! grep -q "$1" "$T/writes" 2> /dev/null; }
# Gain-cap invariant (owner rule: nothing loud): this script must never touch
# a gain control. Every write in $T/writes must be on the allow-list (DSP
# preload switch, PCM Source = ASP, CAL_* words, and for the SPK amp only
# its DSP RX sources = ASPRX1 and PCM Source = DSP). Checked after every
# run(); capviol counts the runs that broke it.
# DSP invariant (#366, backlog 1036): "SPK PCM Source = DSP" only after
# CAL_CHECKSUM of BOTH amps and both SPK DSP RX sources were written since
# the previous DSP write (each switch needs its own fresh calibration), never
# "RCV PCM Source = DSP" (not on the allow-list), and a run that does not end
# in ready never leaves DSP as the last SPK PCM Source write.
capviol=0 nrun=0
capinv() {
	nrun=$((nrun + 1))
	[ -e "$T/writes" ] || return 0
	if grep -vE '^(PRI_MI2S_RX Audio Mixer MultiMedia2 = 0|(SPK|RCV) (DSP1 Preload Switch = [01]|PCM Source = ASP|DSP1 Protection cd CAL_(AMBIENT|R|STATUS|CHECKSUM) = [0-9]+)|SPK DSP RX[12] Source = ASPRX1|SPK PCM Source = DSP)$' "$T/writes" > "$T/viol"; then
		capviol=$((capviol + 1)); echo "FAIL: cap invariant broken by run $nrun: $(head -n 3 "$T/viol" | tr '\n' '|')"
	fi
	if ! awk '/^SPK DSP1 Protection cd CAL_CHECKSUM/ { s = 1 } /^RCV DSP1 Protection cd CAL_CHECKSUM/ { r = 1 }
		/^SPK DSP RX1 Source/ { if (s && r) x1 = 1 } /^SPK DSP RX2 Source/ { if (s && r) x2 = 1 }
		/^SPK PCM Source = DSP$/ { if (!(s && r && x1 && x2)) bad = 1; s = r = x1 = x2 = 0 }
		END { exit bad }' "$T/writes"; then
		capviol=$((capviol + 1)); echo "FAIL: DSP invariant broken by run $nrun: PCM Source DSP without fresh CAL_* on both amps and the RX sources"
	fi
	if [ "$(prop)" != ready ] && [ "$(grep '^SPK PCM Source' "$T/writes" | tail -n 1)" = "SPK PCM Source = DSP" ]; then
		capviol=$((capviol + 1)); echo "FAIL: DSP invariant broken by run $nrun: state $(prop), SPK PCM Source left DSP"
	fi
}
run() { local rc; DOHA_SPK_MIXER_STATE=${MIX:-ok} sh "$S" "$@" > /dev/null 2>&1; rc=$?; capinv; return $rc; }

reset
expect "check: complete firmware passes" run check
expect "check: no state set" test -z "$(prop)"

reset; rm "$T/fw/cs35l41-dsp1-spk-prot-doha-rcv.bin"
run check; expect "check: missing rcv bin -> nofw" test "$(prop)" = nofw
expect "check: logged as error" grep -q 'ERROR.*rcv' "$T/log"

reset; rm "$T/fw/cs35l41-dsp1-spk-prot-doha-spk.wmfw"
run check; expect "check: missing spk wmfw -> nofw" test "$(prop)" = nofw

reset; : > "$T/fw/cs35l41-dsp1-spk-prot-doha-spk.bin"
run check; expect "check: empty bin -> nofw" test "$(prop)" = nofw

reset; touch "$T/fw/cs35l41-dsp1-spk-prot.wmfw"
run check; expect "check: stock-named file lying around -> nofw" test "$(prop)" = nofw

reset
run apply; expect "apply valid: state ready" test "$(prop)" = ready
expect "apply valid: state running first, then ready (route gate waits)" test "$(tr '\n' ' ' < "$T/hist.vendor.doha.audio.spkprot")" = "running ready "
expect "apply valid: all four CAL_* per amp" wrote "SPK DSP1 Protection cd CAL_R = 5432"
expect "apply valid: checksum is CAL_R+1" wrote "RCV DSP1 Protection cd CAL_CHECKSUM = 6002"
expect "apply valid: order ambient,R,status,checksum" test "$(grep -n 'SPK DSP1 Protection cd' "$T/writes" | sed 's/.*cd \(CAL_[A-Z]*\).*/\1/' | tr '\n' ' ')" = "CAL_AMBIENT CAL_R CAL_STATUS CAL_CHECKSUM "
expect "apply valid: preload before CAL" test "$(grep -n 'SPK DSP1 Preload' "$T/writes" | head -1 | cut -d: -f1)" = 1
expect "apply valid: SPK PCM Source set to DSP" wrote "SPK PCM Source = DSP"
expect "apply valid: SPK PCM Source DSP is the last write, after every CAL_*" test "$(tail -n 1 "$T/writes")" = "SPK PCM Source = DSP" -a "$(grep -n CAL_ "$T/writes" | tail -n 1 | cut -d: -f1)" -lt "$(grep -n 'PCM Source = DSP' "$T/writes" | cut -d: -f1)"
expect "apply valid: DSP RX1 and RX2 take the amp's own slot (ASPRX1)" test "$(grep -c '^SPK DSP RX[12] Source = ASPRX1$' "$T/writes")" = 2
expect "apply valid: RCV (earpiece) stays off the DSP" nowrite 'RCV PCM Source\|RCV DSP RX'
expect "apply valid: control reads DSP afterwards" test "$(cat "$T/ctl/SPK PCM Source")" = DSP
expect "apply valid: success line names the DSP route" grep -q 'calibration written and verified for both amps; SPK PCM Source DSP' "$T/log"
expect "apply valid: no cap control touched" nowrite 'Volume'

reset; printf 5432 > "$T/cal/spk_cal_checksum"
run apply; expect "apply bad checksum: refused (badcal)" test "$(prop)" = badcal
expect "apply bad checksum: no CAL_ written" nowrite CAL_
expect "apply bad checksum: DSP forced off" wrote "SPK PCM Source = ASP"
# #366 nocal/badcal policy (AUDIO.md): no calibration = DSP bypassed, route left as
# doha-audio-init has it (open, under its verified gain cap); never opened or raised here
expect "apply bad checksum: route and gain controls untouched" nowrite 'MultiMedia2\|Volume'

# generation stamp (#366): the gate accepts only "<current gen>:ready"
fin() { cat "$T/prop.vendor.doha.audio.spkprot_final" 2> /dev/null; }
reset; echo 7 > "$T/prop.vendor.doha.audio.spkprot_gen"
run apply; expect "apply valid: final state carries the generation" test "$(fin)" = 7:ready
expect "apply valid: running is not a final state" test "$(grep -c running "$T/hist.vendor.doha.audio.spkprot_final")" = 0
reset; echo 7 > "$T/prop.vendor.doha.audio.spkprot_gen"; rm "$T/cal/rcv_ambient"
run apply; expect "apply refused: final state carries the generation" test "$(fin)" = 7:nocal
reset; echo 7 > "$T/prop.vendor.doha.audio.spkprot_gen"; echo pending > "$T/prop.vendor.doha.audio.spkprot"; export T_GEN_BUMP=1
run apply; expect "apply of an older generation: final stamped with its own gen (stale)" test "$(fin)" = 7:stale
expect "apply of an older generation: plain spkprot left alone (no stale ready)" test "$(prop)" = pending
expect "apply of an older generation: DSP not selected, amps left to the newer apply" nowrite 'PCM Source'
unset T_GEN_BUMP
# a newer setup bumps the generation after the first check, while the DSP write is under way
reset; echo 7 > "$T/prop.vendor.doha.audio.spkprot_gen"; echo pending > "$T/prop.vendor.doha.audio.spkprot"; export T_GEN_BUMP_AFTER_DSP=1
run apply; expect "gen bumped during the DSP write: final stale, not ready" test "$(fin)" = 7:stale
expect "gen bumped during the DSP write: no stale ready in plain spkprot" test "$(prop)" != ready
expect "gen bumped during the DSP write: SPK PCM Source put back on ASP" test "$(cat "$T/ctl/SPK PCM Source")" = ASP
expect "gen bumped during the DSP write: last PCM Source write is ASP" test "$(grep 'PCM Source' "$T/writes" | tail -n 1)" = "SPK PCM Source = ASP"
unset T_GEN_BUMP_AFTER_DSP
reset; printf 5433 > "$T/cal/spk_cal_checksum"
run apply; expect "apply matching checksum file: ready" test "$(prop)" = ready

reset; rm "$T/cal/rcv_ambient"
run apply; expect "apply missing file: refused (nocal)" test "$(prop)" = nocal
expect "apply missing file: running, then the final state" test "$(tr '\n' ' ' < "$T/hist.vendor.doha.audio.spkprot")" = "running nocal "
expect "apply missing file: nothing written for the good amp" nowrite CAL_
expect "apply missing file: route and gain controls untouched" nowrite 'MultiMedia2\|Volume'
expect "apply missing file: preload never on" nowrite 'Preload Switch = 1'

reset; rm -r "$T/cal"
run apply; expect "apply no calibration dir: nocal" test "$(prop)" = nocal

reset; printf 999 > "$T/cal/spk_cal_r"
run apply; expect "apply CAL_R too small: badcal" test "$(prop)" = badcal
reset; printf 70000 > "$T/cal/spk_cal_r"
run apply; expect "apply CAL_R over u16: badcal" test "$(prop)" = badcal
reset; printf 99 > "$T/cal/rcv_ambient"
run apply; expect "apply ambient 99: badcal" test "$(prop)" = badcal
reset; printf '54a2' > "$T/cal/spk_cal_r"
run apply; expect "apply non-numeric: badcal" test "$(prop)" = badcal
reset; printf '' > "$T/cal/spk_cal_r"
run apply; expect "apply empty file: badcal" test "$(prop)" = badcal

reset; rm "$T/fw/cs35l41-dsp1-spk-prot-doha-spk.bin"
run apply; expect "apply with missing bin: nofw, nothing written" test "$(prop)" = nofw -a ! -e "$T/writes" -o "$(grep -c CAL_ "$T/writes" 2>/dev/null)" = 0

reset; MIX=capfail run apply
expect "apply with cap not verified: nocap" test "$(prop)" = nocap
expect "apply with cap not verified: no CAL_" nowrite CAL_

reset; T_FAIL_CAL=1 run apply
expect "apply with unwritable CAL_*: calfail" test "$(prop)" = calfail
expect "apply calfail: preload switched off again" wrote "RCV DSP1 Preload Switch = 0"

reset; : > "$T/mounts"
run apply; expect "apply persist not mounted: nomount" test "$(prop)" = nomount
expect "apply not mounted: logged distinctly from nocal" grep -q 'persist is not mounted' "$T/log"
expect "apply not mounted: no CAL_" nowrite CAL_

reset; T_FAIL_ALL=1 run apply
expect "apply with every write failing: dspon (was calfail: Source ASP refused too)" test "$(prop)" = dspon
expect "failed tinymix logged with control and exit code" grep -q "tinymix 'SPK DSP1 Preload Switch' = 0 failed (exit 3)\|control 'SPK DSP1 Preload Switch' does not exist.*exit 3" "$T/log"

reset; MIX=capfail T_FAIL_ALL=1 run apply
expect "dsp_off: missing control logged loudly" grep -q "ERROR: control 'SPK PCM Source' does not exist" "$T/log"

reset; T_FAIL_CAL=1 run apply
expect "calfail: failed CAL write logged" grep -q "CAL_\* not written" "$T/log"

reset; T_CAL_DELAY=7 run apply
expect "apply: CAL_* appearing late (async fw load): ready" test "$(prop)" = ready
expect "apply: both amps preloaded before the first CAL write" test "$(grep -n 'Preload Switch = 1' "$T/writes" | tail -1 | cut -d: -f1)" -lt "$(grep -n 'CAL_AMBIENT' "$T/writes" | head -1 | cut -d: -f1)"
reset; T_CAL_DELAY=1000 run apply
expect "apply: CAL_R never appears: calfail" test "$(prop)" = calfail
expect "apply: never-appearing control logged with its name" grep -q "CAL_R' did not appear" "$T/log"
expect "apply: nothing written to CAL_*" nowrite CAL_
expect "apply: preload off again" wrote "RCV DSP1 Preload Switch = 0"

# p1223b: tinymix byte semantics (#366)
reset
run apply; expect "bytes: CAL_R 5432 written as 4 big-endian bytes" grep -qx "SPK DSP1 Protection cd CAL_R bytes 0 0 21 56" "$T/rawwrites"
expect "bytes: ambient 23 written as 0 0 0 23 (not byte 0)" grep -qx "SPK DSP1 Protection cd CAL_AMBIENT bytes 0 0 0 23" "$T/rawwrites"
expect "bytes: CAL_STATUS 1 as 0 0 0 1" grep -qx "RCV DSP1 Protection cd CAL_STATUS bytes 0 0 0 1" "$T/rawwrites"
expect "bytes: exit 2 after a good byte write is not a failure (ready)" test "$(prop)" = ready
expect "bytes: read back shows the big-endian word" test "$(cat "$T/ctl/SPK DSP1 Protection cd CAL_AMBIENT")" = " 00  00  00  17"
reset; printf 65535 > "$T/cal/spk_cal_r"
run apply; expect "bytes: bytes >= 0x80 (ffffffXX in tinymix -v) read back right: ready" test "$(prop)" = ready
expect "bytes: checksum 65536 = 0 1 0 0" grep -qx "SPK DSP1 Protection cd CAL_CHECKSUM bytes 0 1 0 0" "$T/rawwrites"
reset; T_CAL_STUCK=1 run apply
expect "bytes: value not taken (read back differs): calfail" test "$(prop)" = calfail
expect "bytes: mismatch logged with both values" grep -q "CAL_[A-Z]*' reads 0x[0-9a-f]\{8\} after writing [0-9]* (0x[0-9a-f]\{8\})" "$T/log"
expect "bytes: DSP off again after a mismatch" wrote "SPK DSP1 Preload Switch = 0"
reset; printf 0 > "$T/cal/spk_ambient"; printf 0 > "$T/cal/rcv_ambient"
run apply; expect "bytes: ambient 0 (all-zero word) accepted" test "$(prop)" = ready
reset; run apply
expect "kmsg: lines reach the kernel log device" grep -q '^doha-spk-prot: SPK: CAL_AMBIENT 23, CAL_R 5432' "$T/kmsg"
expect "kmsg: success line names both amps" grep -q 'calibration written and verified for both amps' "$T/kmsg"
reset; rm -f "$T/kmsg"; run apply
expect "kmsg: a missing log device is never created" test ! -e "$T/kmsg"
expect "kmsg: and apply still succeeds" test "$(prop)" = ready
grep -q 'kmsg_debug /dev/kmsg' "$S"; expect "kmsg: /dev/kmsg_debug tried before /dev/kmsg" test $? = 0

reset; : > "$T/mounts"; sh "$S" postcheck > /dev/null 2>&1; expect "postcheck: unmounted exit 0" test $? = 0
: > "$T/mounts"; echo "/dev/x /mnt/x ext4 ro 0 0" > "$T/mounts"
sh "$S" postcheck > /dev/null 2>&1; expect "postcheck: still mounted exit 1" test $? = 1
expect "postcheck: not last, no error" test ! -e "$T/log" -o -z "$(grep ERROR "$T/log" 2>/dev/null)"
sh "$S" postcheck last > /dev/null 2>&1
expect "postcheck last: umount failure logged" grep -q 'still mounted.*busy' "$T/log"

reset
expect "script never writes under the calibration dir" test -z "$(grep -nE '>>?[[:space:]]*"?\$CAL' "$S")"

# --- #366/#87 backlog 510: the gain cap and fail-closed, pinned ---
# (1) Cap invariant: every run above went through run(), so no gain control,
# no PCM Source DSP, nothing but preload/ASP/CAL_* was ever written.
expect "cap and DSP invariants held in all $nrun runs (only Preload, PCM Source, SPK DSP RX, CAL_* written; DSP only after fresh CAL)" test "$capviol" = 0
# Preload is the one thing that switches the amp's DSP on; it needs mixer=ok.
# Every mixer value except exactly ok refuses before any write.
for m in capfail error ok2 OK; do
	reset; MIX=$m DOHA_SPK_MIXER_STATE=$m run apply; rc=$?
	expect "mixer='$m': refused, exit 1, state nocap" test "$rc" = 1 -a "$(prop)" = nocap
	expect "mixer='$m': Preload never switched on" nowrite 'Preload Switch = 1'
	expect "mixer='$m': no CAL_ write" nowrite CAL_
done
# mixer state not overridden: taken from the property doha-audio-init sets
reset; env -u DOHA_SPK_MIXER_STATE sh "$S" apply > /dev/null 2>&1; capinv
expect "mixer property absent: refused (nocap), nothing preloaded" test "$(prop)" = nocap -a "$(grep -c 'Preload Switch = 1' "$T/writes" 2>/dev/null)" = 0
reset; echo capfail > "$T/prop.vendor.doha.audio.mixer"; env -u DOHA_SPK_MIXER_STATE sh "$S" apply > /dev/null 2>&1; capinv
expect "mixer property capfail: refused (nocap)" test "$(prop)" = nocap
reset; echo ok > "$T/prop.vendor.doha.audio.mixer"; env -u DOHA_SPK_MIXER_STATE sh "$S" apply > /dev/null 2>&1; capinv
expect "mixer property ok (the phone's path, no override): ready" test "$(prop)" = ready

# (2) Firmware gaps in apply: each refuses before a single preload.
for f in spk-wmfw spk-bin rcv-wmfw rcv-bin; do
	reset; a=${f%-*}; e=${f#*-}; rm "$T/fw/cs35l41-dsp1-spk-prot-doha-$a.$e"
	run apply; rc=$?
	expect "apply, $f missing: nofw, exit 1, no preload on, no CAL_" test "$rc" = 1 -a "$(prop)" = nofw -a "$(grep -c 'Preload Switch = 1' "$T/writes" 2>/dev/null)" = 0 -a "$(grep -c CAL_ "$T/writes" 2>/dev/null)" = 0
	expect "apply, $f missing: DSP forced off (Preload 0)" wrote "RCV DSP1 Preload Switch = 0"
done
reset; touch "$T/fw/cs35l41-dsp1-spk-prot.bin"
run apply; expect "apply, stock-named firmware present: nofw, no preload on" test "$(prop)" = nofw -a "$(grep -c 'Preload Switch = 1' "$T/writes" 2>/dev/null)" = 0
# unsuffixed wmfw + unsuffixed bin is accepted by the loader's rules
reset; p=$T/fw/cs35l41-dsp1-spk-prot-doha; rm "$p"-*; echo x > "$p.wmfw"; echo x > "$p.bin"
run apply; expect "apply, unsuffixed wmfw+bin for both amps: ready" test "$(prop)" = ready
reset; rm "$p"-*; echo x > "$p.wmfw"
run check; expect "check, unsuffixed wmfw without any bin: nofw" test "$(prop)" = nofw
reset; rm "$T/fw/cs35l41-dsp1-spk-prot-doha-rcv.bin"; run check; echo x > "$T/fw/cs35l41-dsp1-spk-prot-doha-rcv.bin"; run apply
expect "check said nofw, firmware complete later: apply goes ready (it re-checks itself)" test "$(prop)" = ready

# (3) No sound card: nothing written at all.
reset; DOHA_SPK_CARD= run apply; rc=$?
expect "no sound card: exit 1, state nocard, no tinymix write" test "$rc" = 1 -a "$(prop)" = nocard -a ! -e "$T/writes"

# (4) One amp failing / read-back wrong: both amps end with the DSP off.
reset; T_FAIL_ONLY='RCV DSP1 Preload*' run apply; rc=$?
expect "RCV preload refused: calfail, exit 1" test "$rc" = 1 -a "$(prop)" = calfail
expect "RCV preload refused: no CAL_ written (SPK was preloaded, never calibrated)" nowrite CAL_
expect "RCV preload refused: SPK DSP switched off again" wrote "SPK DSP1 Preload Switch = 0"
reset; T_FAIL_ONLY='RCV DSP1 Protection cd CAL_STATUS' run apply; rc=$?
expect "RCV CAL_STATUS refused after SPK fully written: calfail, exit 1" test "$rc" = 1 -a "$(prop)" = calfail
expect "RCV CAL_STATUS refused: both Preload 0 afterwards" test "$(grep -c 'DSP1 Preload Switch = 0' "$T/writes")" = 2
expect "RCV CAL_STATUS refused: both PCM Source ASP afterwards" test "$(grep -c 'PCM Source = ASP' "$T/writes")" = 2
reset; T_CAL_STUCK=1 run apply; rc=$?
expect "CAL read-back wrong: exit 1, calfail" test "$rc" = 1 -a "$(prop)" = calfail
expect "CAL read-back wrong: last Preload write per amp is 0" test "$(grep 'SPK DSP1 Preload' "$T/writes" | tail -1)" = "SPK DSP1 Preload Switch = 0" -a "$(grep 'RCV DSP1 Preload' "$T/writes" | tail -1)" = "RCV DSP1 Preload Switch = 0"
expect "CAL read-back wrong: PCM Source last written ASP" test "$(grep 'SPK PCM Source' "$T/writes" | tail -1)" = "SPK PCM Source = ASP"

# (5) ADSP restart: doha_spk_prot.rc runs apply again each time doha-audio-init reports mixer=ok.
reset; run apply
expect "restart 1: ready" test "$(prop)" = ready
rm -rf "$T/ctl"; mkdir "$T/ctl"; rm -f "$T/writes" "$T/rawwrites"   # ADSP restarted: controls back to defaults
run apply
expect "restart 2: calibration applied again, ready" test "$(prop)" = ready -a "$(grep -c 'CAL_CHECKSUM' "$T/writes")" = 2
rm -f "$T/writes"; rm "$T/cal/spk_cal_r"; run apply
expect "restart, calibration gone: state nocal (was ready), DSP closed (Source ASP), firmware kept (no Preload write)" test "$(prop)" = nocal -a "$(grep -c 'PCM Source = ASP' "$T/writes")" = 2 -a "$(grep -c 'Preload' "$T/writes")" = 0
reset; run apply; rm -f "$T/writes"; : > "$T/mounts"; run apply
expect "restart, persist unmounted: nomount (was ready), DSP closed (Source ASP), no Preload write" test "$(prop)" = nomount -a "$(grep -c 'PCM Source = ASP' "$T/writes")" = 2 -a "$(grep -c 'Preload' "$T/writes")" = 0
reset; run apply; rm -f "$T/writes"; MIX=capfail run apply
expect "restart, cap not verified: nocap (was ready), DSP closed (Source ASP), no Preload write" test "$(prop)" = nocap -a "$(grep -c 'PCM Source = ASP' "$T/writes")" = 2 -a "$(grep -c 'Preload' "$T/writes")" = 0

# (5b) ADSP restart with the amp firmware kept (#366): Preload still reads On.
# With kernel draft 0250 the CAL_* controls are back: no Preload write, ready.
reset; run apply; rm -f "$T/writes" "$T/rawwrites"; run apply
expect "restart, Preload On, CAL_R present: ready" test "$(prop)" = ready -a "$(fin)" = "$(cat "$T/prop.vendor.doha.audio.spkprot_gen" 2> /dev/null):ready"
expect "restart, Preload On: no Preload write at all" test "$(grep -c 'Preload' "$T/writes")" = 0
expect "restart, Preload On: calibration written again" test "$(grep -c 'CAL_CHECKSUM' "$T/writes")" = 2
# Without 0250 CAL_R stays missing: calfail, and never Preload 0.
reset; run apply; rm -f "$T/writes" "$T/rawwrites"; rm -f "$T"/ctl/*CAL_*; run apply; rc=$?
expect "restart, Preload On, CAL_R absent: calfail, exit 1" test "$rc" = 1 -a "$(prop)" = calfail
expect "restart, CAL_R absent: no Preload write (no Preload 0)" test "$(grep -c 'Preload' "$T/writes")" = 0
expect "restart, CAL_R absent: DSP still bypassed (Source ASP)" test "$(grep -c 'PCM Source = ASP' "$T/writes")" = 2
expect "restart, CAL_R absent: nothing written to CAL_*" nowrite 'CAL_'

# (5c) Preload state not known or mixed: treated as a restart, never Preload 0.
# One amp On, the other Off: the firmware of the On amp must survive.
reset; mkdir -p "$T/ctl"; echo 1 > "$T/ctl/SPK DSP1 Preload Switch"; echo 0 > "$T/ctl/RCV DSP1 Preload Switch"
rm -f "$T"/ctl/*CAL_*; run apply; rc=$?
expect "restart, one amp On: no Preload 0 to either amp" nowrite 'Preload Switch = 0'
expect "restart, one amp On: SPK Preload not written again" nowrite 'SPK DSP1 Preload'
expect "restart, one amp On, CAL absent: calfail, exit 1" test "$rc" = 1 -a "$(prop)" = calfail
reset; echo 1 > "$T/ctl/RCV DSP1 Preload Switch"; run apply
expect "restart, RCV On, SPK Off: no Preload 0 written" nowrite 'Preload Switch = 0'
# a failed or empty Preload read is not "Off": a real restart must not lose the firmware
for m in T_PRE_FAIL T_PRE_EMPTY; do
	reset; run apply; rm -f "$T/writes"; export $m=1; run apply; unset $m
	expect "restart, $m: no Preload 0 written" nowrite 'Preload Switch = 0'
	expect "restart, $m: no Preload write at all" nowrite 'Preload'
	reset; rm "$T/cal/spk_cal_r"; export $m=1; run apply; rc=$?; unset $m
	expect "$m, failing apply: exit 1, no Preload 0, Source ASP" test "$rc" = 1 -a "$(grep -c 'PCM Source = ASP' "$T/writes")" = 2 -a "$(grep -c 'Preload' "$T/writes")" = 0
done

# (6) Fail-closed: a failed apply's DSP-off writes are refused too.
# (a) PCM Source ASP refused (retried once): state dspon, exit 1, speaker
# route written off, gain cap untouched (capinv), PCM Source never DSP.
# (b) only Preload 0 refused: Source is ASP, so calfail + warning, no route
# write. Was a pinned fail-open case (state calfail, Preload left 1).
reset
cat > "$T/bin/tinymix-offfail" <<'Y'
#!/bin/bash
# like the fake tinymix, but writes matching the regex $T_OFFFAIL fail (exit 3)
if [ "$3" != -v ]; then echo "$3 $4" | grep -Eq "$T_OFFFAIL" && exit 3; fi
exec "$T_DIR/bin/tinymix" "$@"
Y
chmod +x "$T/bin/tinymix-offfail"
TINYMIX=$T/bin/tinymix-offfail T_OFFFAIL='PCM Source ASP$|Preload Switch 0$' T_FAIL_CAL=1 run apply; rc=$?
expect "fail-closed: DSP-off refused: exit 1, state dspon" test "$rc" = 1 -a "$(prop)" = dspon
expect "fail-closed: speaker route written off" wrote "PRI_MI2S_RX Audio Mixer MultiMedia2 = 0"
expect "fail-closed: DSP not off is logged as ERROR" grep -q "ERROR: DSP not off" "$T/log"
expect "fail-closed: PCM Source never DSP, no gain control written" nowrite 'PCM Source = DSP'
reset
TINYMIX=$T/bin/tinymix-offfail T_OFFFAIL='Preload Switch 0$' T_FAIL_CAL=1 run apply; rc=$?
expect "Preload-off refused only: exit 1, calfail" test "$rc" = 1 -a "$(prop)" = calfail
expect "Preload-off refused only: warning logged" grep -q "WARNING: .* Preload Switch still on" "$T/log"
expect "Preload-off refused only: no route write, no DSP source" nowrite 'MultiMedia2\|PCM Source = DSP'

unset TINYMIX; export TINYMIX="$T/bin/tinymix"

# (7) tinymix timeouts and odd read-backs (#366 review 829a). A -v that prints
# 3 or 5 bytes for the CAL_* word is refused (not 4 bytes); a tinymix that
# hangs (hung control ioctl) must not hang the script: every call is under
# `timeout`, a timeout is a failure, and the DSP is still switched off.
reset
cat > "$T/bin/tinymix-odd" <<'Y'
#!/bin/bash
# -v of a CAL_ word other than CAL_R's existence probe prints $T_VOUT instead
# of the stored value; a write matching $T_HANG (regex on "name value") or any
# call when T_HANG=all hangs (real sleep, the stub dir's is a no-op).
if [ "${T_HANG:-}" = all ] || { [ -n "${T_HANG:-}" ] && [ "$3" != -v ] && echo "$3 $4" | grep -Eq "$T_HANG"; }; then exec /bin/sleep 30; fi
if [ "$3" = -v ] && [ -n "${T_VOUT:-}" ]; then case "$4" in *CAL_AMBIENT) echo "$T_VOUT"; exit 0 ;; esac; fi
exec "$T_DIR/bin/tinymix" "$@"
Y
chmod +x "$T/bin/tinymix-odd"
TINYMIX=$T/bin/tinymix-odd T_VOUT=' 00 00 17' run apply; rc=$?
expect "short -v readback (3 bytes): refused, exit 1, calfail" test "$rc" = 1 -a "$(prop)" = calfail
expect "short -v readback: DSP switched off again" test "$(grep 'SPK DSP1 Preload' "$T/writes" | tail -1)" = "SPK DSP1 Preload Switch = 0"
reset
TINYMIX=$T/bin/tinymix-odd T_VOUT=' 00 00 00 00 17' run apply; rc=$?
expect "long -v readback (5 bytes): refused, exit 1, calfail" test "$rc" = 1 -a "$(prop)" = calfail
expect "long -v readback: no CAL_STATUS written" nowrite 'CAL_STATUS'
reset
t0=$(date +%s)
TINYMIX=$T/bin/tinymix-odd T_HANG=all DOHA_SPK_TMX_SECS=1 run apply; rc=$?
t1=$(date +%s)
expect "all tinymix calls hang: script finishes within the bound (<25 s: wait_cal stops at the first timeout)" test "$((t1 - t0))" -lt 25
expect "all tinymix calls hang: exit 1, state dspon (DSP-off could not be confirmed, route off attempted)" test "$rc" = 1 -a "$(prop)" = dspon
expect "all tinymix calls hang: timeout logged" grep -q "timed out" "$T/log"
reset
t0=$(date +%s)
TINYMIX=$T/bin/tinymix-odd T_HANG='Preload Switch 1$' DOHA_SPK_TMX_SECS=1 run apply; rc=$?
t1=$(date +%s)
expect "Preload hangs: finishes fast, exit 1, calfail" test "$((t1 - t0))" -lt 20 -a "$rc" = 1 -a "$(prop)" = calfail
expect "Preload hangs: DSP still switched off (Source ASP, Preload 0)" test "$(grep -c 'PCM Source = ASP' "$T/writes")" -ge 2 -a "$(grep 'SPK DSP1 Preload' "$T/writes" | tail -1)" = "SPK DSP1 Preload Switch = 0"
expect "Preload hangs: no CAL_* written" nowrite 'CAL_'
reset
TINYMIX=$T/bin/tinymix-odd T_HANG='CAL_R [0-9 ]*$' DOHA_SPK_TMX_SECS=1 run apply; rc=$?
expect "CAL_R write hangs: calfail, no CAL_STATUS, DSP off" test "$rc" = 1 -a "$(prop)" = calfail -a "$(grep -c CAL_STATUS "$T/writes")" = 0 -a "$(grep 'SPK DSP1 Preload' "$T/writes" | tail -1)" = "SPK DSP1 Preload Switch = 0"
unset TINYMIX; export TINYMIX="$T/bin/tinymix"

# (8) The DSP route (#366, backlog 1036): refused or not taken -> routefail,
# DSP off, never ready; after an ADSP restart the route is set again.
reset; T_FAIL_ONLY='SPK DSP RX2 Source' run apply; rc=$?
expect "DSP RX2 Source refused: exit 1, routefail" test "$rc" = 1 -a "$(prop)" = routefail -a "$(fin)" = ":routefail"
expect "DSP RX2 Source refused: PCM Source never DSP" nowrite 'PCM Source = DSP'
expect "DSP RX2 Source refused: DSP off (Source ASP, Preload 0)" test "$(grep -c 'PCM Source = ASP' "$T/writes")" = 2 -a "$(grep 'SPK DSP1 Preload' "$T/writes" | tail -1)" = "SPK DSP1 Preload Switch = 0"
reset; TINYMIX=$T/bin/tinymix-offfail T_OFFFAIL='PCM Source DSP$' run apply; rc=$?
expect "PCM Source DSP refused: exit 1, routefail, logged" test "$rc" = 1 -a "$(prop)" = routefail && grep -q "not put in the playback path" "$T/log"
reset; echo ASP > "$T/ctl/SPK PCM Source"; T_DSP_STUCK=1 run apply; rc=$?   # doha-audio-init set ASP
expect "PCM Source DSP not taken (reads ASP): exit 1, routefail" test "$rc" = 1 -a "$(prop)" = routefail
expect "PCM Source DSP not taken: read-back logged" grep -q "'SPK PCM Source' reads 'ASP' after writing DSP" "$T/log"
expect "PCM Source DSP not taken: last SPK PCM Source write ASP" test "$(grep 'SPK PCM Source' "$T/writes" | tail -1)" = "SPK PCM Source = ASP"
reset; run apply; echo ASP > "$T/ctl/SPK PCM Source"; rm -f "$T/writes" "$T/rawwrites"; run apply   # ADSP restart: doha-audio-init's setup wrote ASP
expect "restart after ready: DSP selected again, ready" test "$(prop)" = ready -a "$(cat "$T/ctl/SPK PCM Source")" = DSP
expect "restart after ready: calibration written before the DSP switch" test "$(grep -n CAL_CHECKSUM "$T/writes" | tail -1 | cut -d: -f1)" -lt "$(grep -n 'PCM Source = DSP' "$T/writes" | cut -d: -f1)"
reset; rm "$T/cal/spk_cal_r"; echo DSP > "$T/ctl/SPK PCM Source"; echo 1 > "$T/ctl/SPK DSP1 Preload Switch"; run apply
expect "restart, DSP left selected, calibration gone: nocal and SPK back to ASP" test "$(prop)" = nocal -a "$(cat "$T/ctl/SPK PCM Source")" = ASP

# #366/#256: Android's sh does 32-bit signed arithmetic, so CAL_* words are
# compared as 8-hex-digit strings, never as numbers. The host shell is
# 64-bit, so: (1) the real be32/word/setword are run on values with the top
# bit set, (2) no shifted-in word and no literal above 2147483647 remain.
reset
sed -n '/^hex8()/,/^write_cal()/p' "$S" | sed '$d' > "$T/words.sh"
expect "words: functions extracted" test -s "$T/words.sh"
expect "words: no 32-bit shift-accumulate left in the script" test "$(grep -c '<< 8' "$S")" = 0
expect "words: no literal above 2147483647 in the script" test "$(grep -oE '\b[0-9]{10,}\b' "$S" | awk '$1 > 2147483647' | wc -l)" = 0
cat > "$T/wordtest.sh" <<'X'
loge() { echo "E: $*" >> "$T_DIR/wlog"; }
tmx() { "$TINYMIX" "$@"; }
card=0
. "$T_DIR/words.sh"
c="SPK DSP1 Protection cd CAL_AMBIENT"
rt() { # value expected-hex: write, read back, compare
	: > "$T_DIR/rawwrites"
	setword "$c" "$1" || { echo "setword refused $1"; return 1; }
	[ "$(word "$c")" = "$2" ] || { echo "read $(word "$c") want $2"; return 1; }
}
rt 0x80000000 80000000 && rt 0xffffffff ffffffff && rt 0xFFFFFFFF ffffffff &&
	rt 0x7fffffff 7fffffff && rt 0x00000000 00000000 && rt 65536 00010000 &&
	rt 999999999 3b9ac9ff && rt 5432 00001538 || exit 1
rt 0x80000000 80000000
grep -qx "$c bytes 128 0 0 0" "$T_DIR/rawwrites" || { echo "bytes for 0x80000000"; exit 1; }
rt 0xffffffff ffffffff
grep -qx "$c bytes 255 255 255 255" "$T_DIR/rawwrites" || { echo "bytes for 0xffffffff"; exit 1; }
# bad values are refused without any write
: > "$T_DIR/rawwrites"
for v in 0x1 0x123456789 0xg0000000 4294967295 -1 12345678901 '' 1e3; do
	setword "$c" "$v" && { echo "accepted $v"; exit 1; }
done
[ ! -s "$T_DIR/rawwrites" ] || { echo "wrote for a bad value"; exit 1; }
# a mismatch (stuck control) with the top bit set is caught
T_CAL_STUCK=1; export T_CAL_STUCK
echo " ff  ff  ff  ff" > "$T_DIR/ctl/$c"
setword "$c" 0x80000000 && { echo "stuck word accepted"; exit 1; }
echo " 80  00  00  00" > "$T_DIR/ctl/$c"
setword "$c" 0x80000000 || { echo "equal top-bit word refused"; exit 1; }
exit 0
X
mkdir -p "$T/ctl"; echo " 00  00  00  17" > "$T/ctl/SPK DSP1 Protection cd CAL_AMBIENT"
: > "$T/wlog"
out=$(TINYMIX="$T/bin/tinymix" sh "$T/wordtest.sh" 2>&1); rc=$?
expect "words: top-bit values round-trip and compare as hex (sh, 64-bit host)${out:+: $out}" test "$rc" = 0
if command -v mksh > /dev/null 2>&1; then
	out=$(TINYMIX="$T/bin/tinymix" mksh "$T/wordtest.sh" 2>&1); rc=$?
	expect "words: same under mksh (32-bit)${out:+: $out}" test "$rc" = 0
fi

echo; echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
