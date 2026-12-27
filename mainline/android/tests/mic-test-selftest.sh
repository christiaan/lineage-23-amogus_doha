#!/bin/bash
# Selftest of mic-test.sh (doha_android#87, #240): the phone-side script runs on the
# host with fake tinycap/tinymix on PATH and MIC_OUT pointing at a scratch dir
# (honoured only with DOHA_MIC_SELFTEST=1), tinycap output from fixtures/mic/
# (real captures). Touches no phone. The fake tinymix keeps a mixer state in
# $MIC_OUT/mixer ("name: value"), starting at non-zero values, so setup's
# read-before-write and off's restore of the values it read are measured.
# The script only reports tinycap's exit status, output and the WAV size; it
# has no level analysis, so "silence" and "signal present" are judged
# elsewhere (the wav analysis of docs/mainline), not tested here.
# Run: bash mainline/android/mic-test.sh selftest
here=$(cd "$(dirname "$0")" && pwd); fx=$here/fixtures/mic; script=$here/../mic-test.sh
. "$here/../lib/doha-test.sh"
doha_int_default "$@"   # re-exec with INT/HUP at default under nohup / &
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT; mkdir "$t/bin" "$t/out"
cat > "$t/bin/tinycap" <<'X'
#!/bin/bash
echo "tinycap $*" >> "$MIC_OUT/calls"; cat "$CAP_TXT"
[ -e "$MIC_OUT/hangterm" ] && { trap '' TERM; while :; do /bin/sleep 1; done; }
[ -e "$MIC_OUT/hang" ] && { echo $$ > "$MIC_OUT/hangpid"; exec /bin/sleep 3000; }
[ "${CAP_RC:-0}" = 0 ] && { [ -e "$MIC_OUT/nowav" ] && : > "$1" || head -c 100 /dev/zero > "$1"; }
exit ${CAP_RC:-0}
X
cat > "$t/bin/tinymix" <<'X'
#!/bin/bash
echo "tinymix $*" >> "$MIC_OUT/calls"
[ "$1" = -v ] && { v=1; shift; }
[ -e "$MIC_OUT/noread" ] && [ "$1" = "$(cat "$MIC_OUT/noread")" ] && { echo "Invalid mixer control: $1" >&2; exit 1; }
if [ $# -ge 2 ]; then
	[ "$TINYMIX_FAIL" = 1 ] && exit 1
	[ -e "$MIC_OUT/failw" ] && [ "$1=$2" = "$(cat "$MIC_OUT/failw")" ] && exit 1
	{ grep -v "^$1: " "$MIC_OUT/mixer"; echo "$1: $2"; } > "$MIC_OUT/mixer.new"; mv "$MIC_OUT/mixer.new" "$MIC_OUT/mixer"; exit 0
fi
l=$(grep "^$1: " "$MIC_OUT/mixer" | head -1) || exit 1
[ -n "$l" ] || { echo "Invalid mixer control: $1" >&2; exit 1; }
if [ "$v" = 1 ]; then echo "${l#*: }"; else echo "$l"; fi
X
cat > "$t/bin/sleep" <<'X'
#!/bin/bash
[ "$1" = 1 ] && echo $$ > "$MIC_OUT/sleeppid"; exec /bin/sleep "$@"
X
cat > "$t/out/h234-ff" <<'X'
#!/bin/bash
echo $$ > "$MIC_OUT/ffpid"; exec /bin/sleep 3000
X
chmod +x "$t/bin"/* "$t/out/h234-ff"
init_mixer() { cat > "$t/out/mixer" <<'X'
MultiMedia3 Mixer TX_CODEC_DMA_TX_3: Off
TX DEC0 MUX: ZERO
TX_AIF1_CAP Mixer DEC0: Off
TX SMIC MUX0: ZERO
ADC1 Switch: On
ADC1_MIXER Switch: On
ADC1 Volume: 12
ADC2 MUX: INP2
ADC2 Switch: On
ADC2_MIXER Switch: Off
ADC2 Volume: 9
X
	cp "$t/out/mixer" "$t/mixer.init"; rm -f "$t/out/mic-test.state" "$t/out/noread" "$t/out/failw" "$t/out/hang" "$t/out/hangterm" "$t/out/nowav"; : > "$t/out/calls"; }
# the mixer as lines, On/Off as 1/0, sorted
mixnorm() { sed 's/: On$/: 1/; s/: Off$/: 0/' "$1" | sort; }
run() { DOHA_MIC_SELFTEST=1 PATH=$t/bin:$PATH MIC_OUT=$t/out bash "$script" "$@" 2>&1; }
has() { echo "$1" | grep -qE "$2" && echo yes || echo no; }
writes() { grep -c '^tinymix [^-]' "$t/out/calls"; }   # tinymix calls that are not reads (-v)
init_mixer
out=$(CAP_TXT=$fx/tinycap-ok.txt CAP_RC=0 run cap ok1 3); rc=$?
doha_expect ok_rc0 "$(has "$out" 'tinycap rc=0: Capturing sample: 1 ch, 48000 hz, 16 bit Captured 241920 frames')" yes
doha_expect ok_exit "$rc $(has "$out" 'RESULT: captured')" "0 yes"
doha_expect ok_args "$(has "$(cat "$t/out/calls")" 'tinycap .*ok1.wav -D 0 -d 2 -c 1 -r 48000 -b 16 -p 960 -n 4 -T 3')" yes
doha_expect ok_cap_txt "$(grep -c 'Captured 241920 frames' "$t/out/ok1.cap.txt")" 1
doha_expect ok_no_vib "$(has "$out" 'vib ')" no
out=$(CAP_TXT=$fx/tinycap-open-fail.txt CAP_RC=1 run cap bad1 3); rc=$?
doha_expect fail_rc1 "$(has "$out" 'tinycap rc=1: Unable to open PCM device \(cannot set hw params: Invalid argument\) Captured 0 frames')" yes
doha_expect fail_no_rc0 "$(has "$out" 'rc=0')" no
doha_expect fail_exit3 "$rc $(has "$out" 'RESULT: INCONCLUSIVE')" "3 yes"
# rc 0 but no WAV data: inconclusive
touch "$t/out/nowav"; out=$(CAP_TXT=$fx/tinycap-ok.txt CAP_RC=0 run cap nowav1 1); rc=$?
doha_expect nowav_exit3 "$rc $(has "$out" 'no WAV data')" "3 yes"; rm -f "$t/out/nowav"
# an old wav of the same name is removed before the capture
echo old > "$t/out/stale.wav"; CAP_RC=1 CAP_TXT=$fx/tinycap-open-fail.txt run cap stale 1 >/dev/null
doha_expect stale_wav_removed "$([ -e "$t/out/stale.wav" ] && echo kept || echo gone)" gone
# vibration: VIBMS is capped at 1000 and needs an aw8695 input node (none here)
out=$(CAP_TXT=$fx/tinycap-ok.txt CAP_RC=0 run cap v1 2 5000)
doha_expect vib_capped "$(has "$out" 'vib 1000 ms on  at t=1s')" yes
# bad arguments are refused (exit 2) before anything runs or is written
: > "$t/out/calls"; ls "$t" > "$t/ls.before"
for a in "cap ../x 3" "cap '' 3" "cap 'a b' 3" "cap $(printf 'a%.0s' $(seq 41)) 3" "cap n1 0" "cap n1 x" "cap n1 ''" "cap n1 61" "cap n1 1e3" "cap n1 -1" "cap n1 3 abc" "cap n1 08" "cap n1 03" "cap n1 3 08" "cap n1 3 4294967295" "cap n1 3 2147483648" "cap n1 3 99999999999" "cap n1 3 00" "setup 1 08" "setup 1 050" "cap n1" "cap" \
	"setup" "setup 3 50" "setup 1" "setup 1 x" "setup 1 101" "setup 1 ''" "setup 1 5 6" "sepup 1 5" "" "off 1x" ; do
	case $a in "off 1x") continue ;; esac
	out=$(eval "CAP_TXT=$fx/tinycap-ok.txt run $a"); rc=$?
	doha_expect "refuse_${a//[^A-Za-z0-9]/_}" "$rc" 2
done
doha_expect refuse_nothing_ran "$(wc -c < "$t/out/calls")" 0
doha_expect refuse_nothing_outside "$(ls "$t" | diff - "$t/ls.before" >/dev/null && echo same)" same
# setup 1 routes the main mic (ADC1), setup 2 the second mic (ADC2 MUX INP3)
init_mixer; out=$(run setup 1 80); rc=$?; c=$(cat "$t/out/calls")
doha_expect setup1_main "$(has "$c" "tinymix TX SMIC MUX0 SWR_MIC0")$(has "$c" 'tinymix ADC1 Volume 80')" yesyes
doha_expect setup1_adc2_off "$(has "$c" 'tinymix ADC2 Switch 0')" yes
doha_expect setup1_exit "$rc $(has "$out" 'RESULT: setup 1 done')" "0 yes"
# every control is read before the first write
doha_expect setup1_reads_first "$(grep -n '^tinymix [^-]' "$t/out/calls" | head -1 | cut -d: -f1) $(grep -c '^tinymix -v' "$t/out/calls" | awk '{print ($1 >= 9)}')" "10 1"
doha_expect setup1_state "$(wc -l < "$t/out/mic-test.state") $(grep -c '^ADC1 Volume=12$' "$t/out/mic-test.state")" "9 1"
# off writes back what setup found (not fixed 0s), reads each back, removes the state
out=$(run off); rc=$?
doha_expect off1_restored "$(diff <(mixnorm "$t/mixer.init") <(mixnorm "$t/out/mixer") > /dev/null && echo same)" same
doha_expect off1_exit "$rc $(has "$out" 'restored from the saved values') $([ -e "$t/out/mic-test.state" ] && echo state || echo nostate)" "0 yes nostate"
init_mixer; run setup 2 70 > /dev/null; c=$(cat "$t/out/calls")
doha_expect setup2_second "$(has "$c" 'tinymix TX SMIC MUX0 SWR_MIC2')$(has "$c" 'tinymix ADC2 MUX INP3')$(has "$c" 'tinymix ADC2 Volume 70')" yesyesyes
run off > /dev/null
doha_expect off2_restored "$(diff <(mixnorm "$t/mixer.init") <(mixnorm "$t/out/mixer") > /dev/null && echo same)" same
# setup 1, then setup 2 without off: the first values win
init_mixer; run setup 1 80 > /dev/null; run setup 2 70 > /dev/null; run off > /dev/null
doha_expect off_twice_setup_first_values "$(diff <(mixnorm "$t/mixer.init") <(mixnorm "$t/out/mixer") > /dev/null && echo same)" same
# off without a saved state writes nothing
init_mixer; out=$(run off); rc=$?
doha_expect off_nostate "$rc $(writes) $(has "$out" 'nothing restored')" "3 0 yes"
# an unreadable control refuses setup before the first write
init_mixer; echo 'ADC1 Volume' > "$t/out/noread"; out=$(run setup 1 80); rc=$?
doha_expect setup_unreadable "$rc $(writes) $(has "$out" 'REFUSED')" "2 0 yes"
doha_expect setup_unreadable_no_state "$([ -s "$t/out/mic-test.state" ] && echo state || echo none)" none
# a failing write: reported, exit 3
init_mixer; out=$(TINYMIX_FAIL=1 run setup 1 80); rc=$?
doha_expect tinymix_failure_reported "$(has "$out" "tinymix 'ADC1 Volume' 80 failed")" yes
doha_expect tinymix_failure_exit "$rc $(has "$out" 'RESULT: INCONCLUSIVE')" "3 yes"
# a restore that fails is reported, exits 1 and keeps the state; a second off finishes it
init_mixer; run setup 1 80 > /dev/null; echo "ADC1 Volume=12" > "$t/out/failw"; out=$(run off); rc=$?
doha_expect off_failed_restore "$rc $(has "$out" 'NOT RESTORED: ADC1 Volume \(was 12\)') $([ -e "$t/out/mic-test.state" ] && echo state)" "1 yes state"
rm "$t/out/failw"; out=$(run off); rc=$?
doha_expect off_retry "$rc $(diff <(mixnorm "$t/mixer.init") <(mixnorm "$t/out/mixer") > /dev/null && echo same)" "0 same"
# signals during a capture: children killed, route restored from the saved values, signal status
sigcase() { # signal expected_rc
	init_mixer; run setup 1 80 > /dev/null; : > "$t/out/hang"; : > "$t/out/calls"
	DOHA_MIC_SELFTEST=1 PATH=$t/bin:$PATH MIC_OUT=$t/out CAP_TXT=$fx/tinycap-ok.txt CAP_RC=0 env --default-signal=INT,HUP,TERM bash "$script" cap sig1 30 > "$t/sig.out" 2>&1 < /dev/null &
	local p=$! i
	for i in $(seq 100); do grep -q '^tinycap' "$t/out/calls" && break; /bin/sleep 0.1; done
	kill -$1 $p; kill -$1 $p 2>/dev/null
	wait $p; local rc=$?
	doha_expect "sig_$1_rc" "$rc" "$2"
	doha_expect "sig_$1_restored" "$(diff <(mixnorm "$t/mixer.init") <(mixnorm "$t/out/mixer") > /dev/null && echo same) $([ -e "$t/out/mic-test.state" ] && echo state || echo nostate)" "same nostate"
	doha_expect "sig_$1_no_orphan" "$(kill -0 "$(cat "$t/out/hangpid")" 2>/dev/null && echo alive || echo gone)" gone
}
sigcase INT 130; sigcase TERM 143; sigcase HUP 129
# a signal during the vibration: its sleep (before t=1s) and h234-ff (after) are killed too
vibsig() { # when: early|late
	init_mixer; run setup 1 80 > /dev/null; : > "$t/out/hang"; : > "$t/out/calls"; rm -f "$t/out/sleeppid" "$t/out/ffpid"
	DOHA_MIC_SELFTEST=1 PATH=$t/bin:$PATH MIC_OUT=$t/out CAP_TXT=$fx/tinycap-ok.txt CAP_RC=0 env --default-signal=INT,HUP,TERM bash "$script" cap vsig 30 3000 > "$t/sig.out" 2>&1 < /dev/null &
	local p=$! i f=sleeppid
	[ $1 = late ] && f=ffpid
	for i in $(seq 100); do [ -s "$t/out/$f" ] && break; /bin/sleep 0.1; done
	local pid; pid=$(cat "$t/out/$f"); kill -TERM $p; wait $p; local rc=$?
	/bin/sleep 0.3
	doha_expect "vibsig_${1}_rc" "$rc" 143
	doha_expect "vibsig_${1}_child_gone" "$(kill -0 "$pid" 2>/dev/null && echo alive || echo gone)" gone
	doha_expect "vibsig_${1}_restored" "$(diff <(mixnorm "$t/mixer.init") <(mixnorm "$t/out/mixer") > /dev/null && echo same)" same
}
vibsig early; vibsig late
# a tinycap that ignores TERM is ended by the phone-side bound (timeout -k)
init_mixer; : > "$t/out/hangterm"; s0=$SECONDS
out=$(CAP_TXT=$fx/tinycap-ok.txt CAP_RC=0 run cap hang1 1); rc=$?
doha_expect hang_bounded "$rc $([ $((SECONDS - s0)) -lt 30 ] && echo bounded)" "3 bounded"
rm -f "$t/out/hangterm"
doha_summary "mic-test.sh selftest"
