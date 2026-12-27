#!/bin/bash
# Host selftest of callaudio/call-audio.sh (doha_android#87/#268, backlog 521):
# the by-hand call audio, which writes the speaker and earpiece gain and
# routes on the phone. Owner rule: no loud sounds. Every mixer write of every
# run is checked against the caps of docs/mainline/AUDIO.md: SPK Digital PCM
# Volume <= 625, SPK Analog PCM Volume <= 10, RCV Digital PCM Volume <= 673,
# RCV Analog PCM Volume <= 4 (the script's own values are pinned too).
# The script is copied into a temp dir (it keeps its pid file and log next to
# itself) and runs under `sh` with its TINYMIX, ASOUND, WAKE and HOLD
# overrides pointing there: a fake tinymix keeps control values in files and
# logs every write, a fake voice-hold prints `ready` and sleeps. Touches no
# phone and plays nothing.
# Run: bash mainline/android/tests/call-audio-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
src=$here/../callaudio/call-audio.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1
cleanup() { [ -f "$t/hold.pid" ] && kill "$(cat "$t/hold.pid")" 2>/dev/null; for p in "$t"/d/call-audio.pid; do [ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null; done; sleep 0.3; rm -rf "$t"; }
trap cleanup EXIT
mkdir -p "$t/bin" "$t/d"
cat > "$t/bin/tinymix" <<'D'
#!/bin/sh
# tinymix -D CARD [-v] CONTROL [VALUE]; state in $TD/ctl/<name>
shift 2
if [ "$1" = -v ]; then
	cat "$TD/ctl/$2" 2>/dev/null
	exit 0
fi
echo "W $1 = $2" >> "$TD/mix"
[ -n "$W_HANG" -o -f "$TD/hangnow" ] && exec sleep 30
[ -f "$TD/failnow" ] && W_FAIL=$(cat "$TD/failnow")
[ -n "$W_FAIL" ] && case "$1" in "$W_FAIL"*) exit 1 ;; esac
case $1 in
*Switch) [ "$2" = 1 ] && v=On || v=Off; echo $v > "$TD/ctl/$1" ;;
*) echo "$2" > "$TD/ctl/$1" ;;
esac
D
cat > "$t/bin/getprop" <<'D'
#!/bin/sh
case $1 in
vendor.doha.audio.spkprot) cat "$TD/spkprot" 2>/dev/null ;;
vendor.doha.audio.spkprot_gen) cat "$TD/spkgen" 2>/dev/null ;;
vendor.doha.audio.spkprot_final) cat "$TD/spkfinal" 2>/dev/null ;;
esac
exit 0
D
cat > "$t/bin/dmesg" <<'D'
#!/bin/sh
echo "q6voice: fake"
D
cat > "$t/hold" <<'D'
#!/bin/sh
echo "hold $*" >> "$TD/hold.log"
echo ready
echo $$ > "$TD/hold.pid"
exec sleep "$3"
D
chmod +x "$t/bin"/* "$t/hold"
cp "$src" "$t/d/call-audio.sh"
export W_FAIL= W_HANG= TMO=1 TD=$t PATH="$t/bin:$PATH" TINYMIX="$t/bin/tinymix" ASOUND="$t/asound" WAKE="$t/wake" HOLD="$t/d/voice-hold"
S="sh $t/d/call-audio.sh"
fresh() { # [noear]
	stopall
	rm -rf "$t/ctl" "$t/asound" "$t/wake" "$t/mix" "$t/hold.log" "$t/d/call-audio.log" "$t/d/call-audio.pid" "$t/d/call-audio.state" "$t/d/voice-hold"
	mkdir -p "$t/ctl" "$t/wake" "$t/asound/card0/pcm3p/sub0" "$t/asound/card0/pcm3c/sub0"
	ln -s card0 "$t/asound/Motoroladoha"
	echo closed > "$t/asound/card0/pcm3p/sub0/status"; echo closed > "$t/asound/card0/pcm3c/sub0/status"
	: > "$t/wake/wake_lock"; : > "$t/wake/wake_unlock"
	cp "$t/hold" "$t/d/voice-hold"; chmod 644 "$t/d/voice-hold"
	echo 817 > "$t/ctl/SPK Digital PCM Volume"; echo 7 > "$t/ctl/SPK Analog PCM Volume"
	echo 60 > "$t/ctl/TX_DEC0 Volume"
	[ "$1" = noear ] || { echo 817 > "$t/ctl/RCV Digital PCM Volume"; echo 3 > "$t/ctl/RCV Analog PCM Volume"; }
	if [ "$1" != noear ]; then echo On > "$t/ctl/Speaker Switch"; echo Off > "$t/ctl/Earpiece Switch"; fi
	W_FAIL=; W_HANG=; rm -f "$t/failnow" "$t/hangnow"
	echo ready > "$t/spkprot"; echo 7 > "$t/spkgen"; echo 7:ready > "$t/spkfinal"
}
stopall() { [ -f "$t/hold.pid" ] && kill "$(cat "$t/hold.pid")" 2>/dev/null; rm -f "$t/hold.pid"; [ -f "$t/d/call-audio.pid" ] && { kill "$(cat "$t/d/call-audio.pid")" 2>/dev/null; sleep 0.3; }; rm -f "$t/d/call-audio.pid"; }
# every write of a run, against the caps (a restore of the fixture's start
# value 817 is exempt: it puts back what was there); $1 labels the check
caps() {
	local bad
	bad=$(awk '$NF==817 {next} /^W SPK Digital PCM Volume/ && $NF>625 || /^W SPK Analog PCM Volume/ && $NF>10 ||
		/^W RCV Digital PCM Volume/ && $NF>673 || /^W RCV Analog PCM Volume/ && $NF>4' "$t/mix" 2>/dev/null)
	doha_expect "caps_$1" "$bad" ""
}
w() { [ -f "$t/mix" ] || { echo 0; return; }; grep -c "^W $1 = $2\$" "$t/mix"; true; }
nw() { [ -f "$t/mix" ] || { echo 0; return; }; grep -c "^W $1" "$t/mix"; true; }
alive() { kill -0 "$1" 2>/dev/null && echo alive || echo dead; }
mixl() { cat "$t/mix" 2>/dev/null; }
rc() { "$@" > "$t/out" 2>&1; echo $?; }

# 1. start with the default time
fresh
doha_expect start_rc "$(rc $S start)" 0
pid=$(cat "$t/d/call-audio.pid")
doha_expect start_default_secs "$(cat "$t/hold.log")" "hold 0 3 600"
doha_expect start_holder_chmod "$(stat -c %a "$t/d/voice-hold")" 755
doha_expect start_wake_lock "$(cat "$t/wake/wake_lock")" "doha-call-audio 605000000000"
doha_expect start_running "$(alive "$pid")" alive
# gain before any route: the first two writes are the SPK Analog / Digital pair, then
# the first write of a route (mic or voice mixer) comes after
doha_expect start_first_analog "$(mixl | sed -n 1p)" "W SPK Analog PCM Volume = 10"
doha_expect start_second_digital "$(mixl | sed -n 2p)" "W SPK Digital PCM Volume = 577"
first_route=$(mixl | grep -n -m1 -E '^W (TX|ADC1|PRI_MI2S|VoiceMMode1)' | cut -d: -f1)
last_gain=$(mixl | grep -n 'SPK D.*Volume = 577' | tail -1 | cut -d: -f1)
doha_expect start_gain_before_routes "$([ "$last_gain" -lt "$first_route" ] && echo ok)" ok
doha_expect start_rx_on "$(w 'PRI_MI2S_RX Voice Mixer VoiceMMode1' 1)" 1
doha_expect start_tx_on "$(w 'VoiceMMode1 Capture Mixer TX_CODEC_DMA_TX_3' 1)" 1
doha_expect start_rx_last "$(mixl | tail -2 | tr '\n' '|')" "W PRI_MI2S_RX Voice Mixer VoiceMMode1 = 1|W VoiceMMode1 Capture Mixer TX_CODEC_DMA_TX_3 = 1|"
doha_expect start_spk_vol_default "$(cat "$t/ctl/SPK Digital PCM Volume")" 577
doha_expect start_earpiece_off "$(cat "$t/ctl/Earpiece Switch")" Off
caps start

# 2. a second start while one runs refuses, the first goes on, nothing written
n=$(mixl | wc -l)
doha_expect second_start_rc "$(rc $S start)" 1
doha_expect second_start_msg "$(grep -c 'already running' "$t/out")" 1
doha_expect second_start_no_writes "$(mixl | wc -l)" "$n"
doha_expect second_start_first_alive "$(alive "$pid")" alive
doha_expect second_start_one_holder "$(wc -l < "$t/hold.log")" 1

# 3. during the call: vol, mute, earpiece, speaker
doha_expect vol_ok "$(rc $S vol 625)" 0
doha_expect vol_625 "$(cat "$t/ctl/SPK Digital PCM Volume")" 625
n=$(mixl | wc -l)
doha_expect vol_626_refused "$(rc $S vol 626)" 2
doha_expect vol_old_cap_refused "$(rc $S vol 769)" 2
doha_expect vol_old_default_refused "$(rc $S vol 673)" 2
doha_expect vol_cap_env_ignored "$(CAP=900 VOL=900 rc $S vol 700)" 2
doha_expect vol_huge_refused "$(rc $S vol 99999)" 2
doha_expect vol_text_refused "$(rc $S vol loud)" 2
# #256: the phone sh is 32-bit, so a wide N wrapped negative and passed `-le $CAP`
doha_expect vol_wrap_refused "$(rc $S vol 4294967295)" 2
doha_expect vol_wrap2_refused "$(rc $S vol 2147483648)" 2
doha_expect vol_octal_refused "$(rc $S vol 0600)" 2
doha_expect vol_empty_refused "$(rc $S vol)" 2
doha_expect vol_refused_no_writes "$(mixl | wc -l)" "$n"
doha_expect mute_rc "$(rc $S mute)" 0
doha_expect mute_val "$(cat "$t/ctl/TX_DEC0 Volume")" 0
doha_expect unmute_rc "$(rc $S unmute)" 0
doha_expect unmute_val "$(cat "$t/ctl/TX_DEC0 Volume")" 84
doha_expect ear_674_refused "$(rc $S earpiece 674)" 2
doha_expect ear_769_refused "$(rc $S earpiece 769)" 2
doha_expect ear_env_ignored "$(EARCAP=900 rc $S earpiece 769)" 2
doha_expect ear_text_refused "$(rc $S earpiece x)" 2
doha_expect ear_wrap_refused "$(rc $S earpiece 4294967295)" 2
doha_expect ear_octal_refused "$(rc $S earpiece 0600)" 2
: > "$t/mix"
doha_expect ear_default_rc "$(rc $S earpiece)" 0
doha_expect ear_default_vol "$(cat "$t/ctl/RCV Digital PCM Volume")" 625
doha_expect ear_analog "$(cat "$t/ctl/RCV Analog PCM Volume")" 1
doha_expect ear_sequence "$(mixl | tr '\n' '|')" "W Speaker Switch = 0|W RCV Analog PCM Volume = 1|W RCV Digital PCM Volume = 625|W Earpiece Switch = 1|"
caps earpiece
doha_expect ear_max_rc "$(rc $S earpiece 673)" 0
doha_expect ear_max_vol "$(cat "$t/ctl/RCV Digital PCM Volume")" 673
: > "$t/mix"
doha_expect speaker_rc "$(rc $S speaker)" 0
doha_expect speaker_sequence "$(mixl | tr '\n' '|')" "W Earpiece Switch = 0|W RCV Analog PCM Volume = 1|W RCV Digital PCM Volume = 577|W Speaker Switch = 1|"
caps speaker
doha_expect status_rc "$(rc $S status)" 0
doha_expect status_running "$(head -1 "$t/out")" running

# 4. stop: restores the boot values, kills the holder, removes the pid file
: > "$t/mix"
hp=$(cat "$t/hold.pid" 2>/dev/null) # our own holder, never matched by pattern
doha_expect stop_rc "$(rc $S stop)" 0
sleep 0.2
doha_expect stop_script_dead "$(alive "$pid")" dead
doha_expect stop_holder_dead "$([ -n "$hp" ] && alive "$hp" || echo no-holder-pid)" dead
doha_expect stop_pidfile_gone "$([ -e "$t/d/call-audio.pid" ] && echo there || echo gone)" gone
doha_expect stop_rx_off "$(cat "$t/ctl/PRI_MI2S_RX Voice Mixer VoiceMMode1")" 0
doha_expect stop_tx_off "$(cat "$t/ctl/VoiceMMode1 Capture Mixer TX_CODEC_DMA_TX_3")" 0
doha_expect stop_spk_digital_restored "$(cat "$t/ctl/SPK Digital PCM Volume")" 817
doha_expect stop_spk_analog_restored "$(cat "$t/ctl/SPK Analog PCM Volume")" 7
doha_expect stop_rcv_digital_restored "$(cat "$t/ctl/RCV Digital PCM Volume")" 817
doha_expect stop_rcv_analog_restored "$(cat "$t/ctl/RCV Analog PCM Volume")" 3
doha_expect stop_txdec_restored "$(cat "$t/ctl/TX_DEC0 Volume")" 60
doha_expect stop_state_gone "$([ -e "$t/d/call-audio.state" ] && echo there || echo gone)" gone
doha_expect stop_speaker_on "$(cat "$t/ctl/Speaker Switch")" On
doha_expect stop_earpiece_off "$(cat "$t/ctl/Earpiece Switch")" Off
doha_expect stop_wake_unlock "$(cat "$t/wake/wake_unlock")" doha-call-audio
doha_expect stop_msg "$(grep -c '^stopped' "$t/out")" 1
caps stop
doha_expect stop_again_rc "$(rc $S stop)" 0

# 5. stop with no state and a stale pid file
fresh
echo 99999 > "$t/d/call-audio.pid"
doha_expect stop_stale_rc "$(rc $S stop)" 0
doha_expect stop_stale_pidfile_gone "$([ -e "$t/d/call-audio.pid" ] && echo there || echo gone)" gone
doha_expect stop_stale_gains_untouched "$(nw 'SPK')" 0
doha_expect stop_stale_wake_unlock "$(cat "$t/wake/wake_unlock")" doha-call-audio
caps stop_stale
# a stale state file from a killed run is used by stop, and kept by the next start
fresh
printf 'SPK Analog PCM Volume=4\nSPK Digital PCM Volume=700\nTX_DEC0 Volume=50\nRCV Analog PCM Volume=2\nRCV Digital PCM Volume=600\n' > "$t/d/call-audio.state"
doha_expect stop_state_rc "$(rc $S stop)" 0
doha_expect stop_state_analog "$(cat "$t/ctl/SPK Analog PCM Volume")" 4
doha_expect stop_state_digital "$(cat "$t/ctl/SPK Digital PCM Volume")" 700
fresh
printf 'SPK Analog PCM Volume=4\n' > "$t/d/call-audio.state"
doha_expect stale_start_rc "$(rc $S start)" 0
$S stop > /dev/null 2>&1
doha_expect stale_start_keeps_first_state "$(cat "$t/ctl/SPK Analog PCM Volume")" 4
fresh
doha_expect stop_nostate_rc "$(rc $S stop)" 0
# a PCM held by something else (the HAL) and no runner of ours: left alone
fresh; echo RUNNING > "$t/asound/card0/pcm3p/sub0/status"
doha_expect stop_hal_rc "$(rc $S stop)" 1
doha_expect stop_hal_no_writes "$(nw '')" 0

# 6. start refusals write nothing
for v in 0 3601 abc -5 4294967896 099999999 00 0600 123456789 600x; do
	fresh; doha_expect "start_bad_time_$v" "$(rc $S start "$v")" 2
	doha_expect "start_bad_time_${v}_no_writes" "$(nw '')" 0
done
fresh; doha_expect start_3600_rc "$(rc $S start 3600)" 0
doha_expect start_3600_hold "$(cat "$t/hold.log")" "hold 0 3 3600"
doha_expect start_3600_wake "$(cat "$t/wake/wake_lock")" "doha-call-audio 3605000000000"
$S stop > /dev/null 2>&1
fresh; doha_expect start_1_rc "$(rc $S start 1)" 0
$S stop > /dev/null 2>&1
fresh; rm "$t/d/voice-hold"
doha_expect start_nohold_rc "$(rc $S start)" 1
doha_expect start_nohold_no_writes "$(nw '')" 0
fresh; echo RUNNING > "$t/asound/card0/pcm3c/sub0/status"
doha_expect start_busy_rc "$(rc $S start)" 1
doha_expect start_busy_no_writes "$(nw '')" 0
doha_expect start_busy_no_holder "$([ -e "$t/hold.log" ] && echo ran || echo none)" none
fresh; rm "$t/asound/Motoroladoha"
doha_expect start_nocard_rc "$(rc $S start)" 1
doha_expect start_nocard_no_writes "$(nw '')" 0
caps refusals

# 7. a failing cap write: the routes stay untouched, no holder, boot values back
for f in 'SPK Analog' 'SPK Digital'; do
	fresh; W_FAIL=$f
	doha_expect "capfail_${f#SPK }_rc" "$(rc $S start)" 1
	doha_expect "capfail_${f#SPK }_no_route_on" "$(grep -cE '^W (PRI_MI2S_RX Voice|VoiceMMode1 Capture|TX DEC0|TX SMIC|TX_AIF1|ADC1).* = [^0]' "$t/mix")" 0
	doha_expect "capfail_${f#SPK }_no_holder" "$([ -e "$t/hold.log" ] && echo ran || echo none)" none
	doha_expect "capfail_${f#SPK }_no_earpiece_on" "$(w 'Earpiece Switch' 1)" 0
	doha_expect "capfail_${f#SPK }_not_running" "$([ -e "$t/d/call-audio.pid" ] && echo running || echo no)" no
	caps "capfail_$f"
done
W_FAIL=

# 7b. restore failures are reported, not swallowed
fresh; doha_expect rf_start_rc "$(rc $S start)" 0
echo 'SPK Analog' > "$t/failnow"
doha_expect rf_stop_rc "$(rc $S stop)" 1
doha_expect rf_stop_msg "$(grep -c 'NOT RESTORED:.*SPK Analog PCM Volume' "$t/out")" 1
doha_expect rf_state_kept "$([ -e "$t/d/call-audio.state" ] && echo there || echo gone)" there
doha_expect rf_stopped_msg "$(grep -c '^stopped' "$t/out")" 1
rm -f "$t/failnow"
doha_expect rf_retry_rc "$(rc $S stop)" 0
doha_expect rf_retry_analog "$(cat "$t/ctl/SPK Analog PCM Volume")" 7
doha_expect rf_retry_state_gone "$([ -e "$t/d/call-audio.state" ] && echo there || echo gone)" gone
# tinymix hanging: every call is cut off by timeout, the script does not hang
fresh; W_HANG=1
s0=$SECONDS
doha_expect hang_start_rc "$(rc $S start)" 1
doha_expect hang_start_bounded "$([ $((SECONDS - s0)) -lt 90 ] && echo ok)" ok
doha_expect hang_start_msg "$([ "$(grep -c 'failed: SPK Analog PCM Volume' "$t/out")" -ge 1 ] && echo ok)" ok
W_HANG=
fresh

# 7c. a control unreadable at start: start refuses and changes nothing (#268 800b)
nogain() { grep -cE '^W (SPK|RCV|TX_DEC0)' "$t/mix" 2>/dev/null; true; }
fresh; rm "$t/ctl/SPK Analog PCM Volume"
doha_expect unread_missing_rc "$(rc $S start)" 1
doha_expect unread_missing_msg "$(grep -c 'cannot read SPK Analog PCM Volume' "$t/out")" 1
doha_expect unread_missing_no_gain_writes "$(nogain)" 0
doha_expect unread_missing_no_state "$([ -e "$t/d/call-audio.state" ] && echo there || echo none)" none
doha_expect unread_missing_no_holder "$([ -e "$t/hold.log" ] && echo ran || echo none)" none
fresh; echo loud > "$t/ctl/TX_DEC0 Volume"
doha_expect unread_text_rc "$(rc $S start)" 1
doha_expect unread_text_no_gain_writes "$(nogain)" 0
doha_expect unread_text_spk_kept "$(cat "$t/ctl/SPK Analog PCM Volume")" 7
fresh; rm "$t/ctl/RCV Analog PCM Volume"
doha_expect unread_rcv_rc "$(rc $S start)" 1
doha_expect unread_rcv_no_gain_writes "$(nogain)" 0
fresh; rm "$t/ctl/"*Volume
doha_expect unread_all_rc "$(rc $S start)" 1
doha_expect unread_all_no_gain_writes "$(nogain)" 0
# a state without a value for a control: stop lists it, exit 1, state kept
fresh; doha_expect nosaved_start_rc "$(rc $S start)" 0
grep -v '^SPK Analog' "$t/d/call-audio.state" > "$t/st"; cp "$t/st" "$t/d/call-audio.state"
doha_expect nosaved_stop_rc "$(rc $S stop)" 1
doha_expect nosaved_stop_msg "$(grep -c 'NOT RESTORED:.*SPK Analog PCM Volume (no saved value)' "$t/out")" 1
doha_expect nosaved_state_kept "$([ -e "$t/d/call-audio.state" ] && echo there || echo gone)" there
# stop with no state at all says so
fresh; doha_expect nostate_stop_rc "$(rc $S stop)" 0
doha_expect nostate_stop_msg "$(grep -c 'no saved state' "$t/out")" 1
# under nohup, as the owner starts it
fresh; nohup sh "$t/d/call-audio.sh" start 30 > "$t/out" 2>&1 < /dev/null &
wait $!
doha_expect nohup_start "$(grep -c '^call audio on' "$t/out")" 1
doha_expect nohup_stop_rc "$(rc $S stop)" 0
doha_expect nohup_restored "$(cat "$t/ctl/SPK Analog PCM Volume")" 7
# stop must not kill -9 a restore that is still running: with every write
# hanging for TMO s the cleanup takes well over 5 s and still finishes
fresh; doha_expect slow_start_rc "$(rc $S start)" 0
touch "$t/hangnow"; s0=$SECONDS
doha_expect slow_stop_rc "$(rc $S stop)" 1
doha_expect slow_stop_cleanup_finished "$(grep -c 'call audio off' "$t/d/call-audio.log")" 1
doha_expect slow_stop_took_over_5s "$([ $((SECONDS - s0)) -gt 5 ] && echo ok)" ok
rm -f "$t/hangnow"
fresh

# TMO feeds (60 * (TMO + 1) + 10) * 10 in 32-bit mksh: a wide or zero-led value falls back to 5
tmoline=$(grep '^case \$TMO in' "$src")
doha_expect tmo_guard_present "$([ -n "$tmoline" ] && echo ok)" ok
for v in 5 30 999999 9999999 3000000000 010 x; do
	got=$(TMO=$v sh -c "$tmoline"'; echo $TMO')
	case $v in 9999999|3000000000|010|x) want=5 ;; *) want=$v ;; esac
	doha_expect "tmo_guard_${v:-empty}" "$got" "$want"
done

# 8. no earpiece in the kernel: nothing written for it
fresh noear
doha_expect noear_start_rc "$(rc $S start)" 0
doha_expect noear_no_earpiece_writes "$(nw 'Earpiece')$(nw 'Speaker Switch')$(nw 'RCV')" 000
doha_expect noear_earpiece_refused "$(rc $S earpiece)" 1
doha_expect noear_speaker_rc "$(rc $S speaker)" 0
$S stop > /dev/null 2>&1
doha_expect noear_stop_no_earpiece_writes "$(nw 'Earpiece')$(nw 'Speaker Switch')$(nw 'RCV')" 000
caps noear

# 9. commands that need a running call; unknown command prints usage
fresh
for c in mute unmute "vol 100" speaker earpiece; do
	doha_expect "need_running_${c% *}" "$(rc $S $c)" 1
done
doha_expect need_running_no_writes "$(nw '')" 0
doha_expect usage_rc "$(rc $S bogus)" 2

# 8. speaker protection (#366): not ready (nofw, empty, unset) refuses start and speaker, nothing written;
# the earpiece command is not gated
fresh
for st in nofw dspon running ''; do
	echo "$st" > "$t/spkprot"; echo "7:$st" > "$t/spkfinal"; [ -n "$st" ] || rm -f "$t/spkfinal"
	doha_expect "spk_start_${st:-empty}" "$(rc $S start 5):$(grep -c "^WARN spkprot=${st:-unset} final=.* gen=7: speaker playback unprotected" "$t/out"):$(nw '')" 2:1:0
done
rm -f "$t/spkprot" "$t/spkfinal"
doha_expect spk_start_unset "$(rc $S start 5):$(grep -c '^WARN spkprot=unset final=unset' "$t/out"):$(nw '')" 2:1:0
doha_expect spk_start_no_holder "$([ -f "$t/hold.log" ] && echo yes || echo no)" no
# a stale apply of an older generation wrote plain ready after a setup bump: refused
echo ready > "$t/spkprot"; echo 6:ready > "$t/spkfinal"
doha_expect spk_start_stale_gen "$(rc $S start 5):$(grep -c '^WARN spkprot=ready final=6:ready gen=7' "$t/out"):$(nw '')" 2:1:0
echo ready > "$t/spkprot"; echo 7:ready > "$t/spkfinal"; rm -f "$t/spkgen"
doha_expect spk_start_no_gen "$(rc $S start 5):$(nw '')" 2:0
echo 7 > "$t/spkgen"
echo nofw > "$t/spkprot"; echo 7:nofw > "$t/spkfinal"
doha_expect spk_speaker_nofw "$(rc $S speaker):$(grep -c '^WARN spkprot=nofw' "$t/out")" 2:1
echo ready > "$t/spkprot"; echo 7:ready > "$t/spkfinal"
doha_expect spk_ready_starts "$(rc $S start 5)" 0
$S stop > /dev/null 2>&1
caps spkprot

doha_summary "call-audio.sh selftest"
