#!/system/bin/sh
# Audio check on the mainline Android product (doha_android#189, M8a),
# run as root on the phone by `test-boot.sh audio`. Proves without ears
# that the framework path reaches the speaker amp, and that capture
# through the framework returns data:
#  1. state: card, PCMs, remoteprocs, doha-audio-init's result, the
#     HAL's period properties, mixer values;
#  2. a tone through the framework (doha_audiotest: AAudio ->
#     AudioFlinger -> example HAL -> MultiMedia2): AudioFlinger's
#     threads and tracks, the PCM's hw_params and state, DAPM, the
#     speaker amp's registers, all while it plays;
#  3. the same tone again with the amp's current and voltage monitors
#     (IMON/VMON) routed back over MI2S TX to MultiMedia1 and recorded
#     with tinycap (as #155 did, there on MultiMedia2): proof that it
#     reaches the speaker;
#  4. a framework recording (AAudio input -> HAL -> MultiMedia1 capture)
#     of the built-in mic route, then one with the IMON/VMON loopback on
#     the capture route while the tone plays: proof that the framework's
#     capture path carries real data;
#  5. crash check: audioserver and HAL pids before/after, crash buffer.
# Quiet on purpose (owner rule: no loud sounds): the tone is -40 dBFS
# (TONE_DB), 2 x 600 ms, played at music volume step 1 (MUSIC_STEP, never
# above MUSIC_CAP 2); the speaker amp's digital gain is lowered to 577 if it
# is above 625. All are readonly constants, not settings: raise them by
# editing the script in a reviewed change. Every control the script changes
# (music volume, amp gain, IMON/VMON and MultiMedia routes) is read first and
# put back as read, on every exit (EXIT/INT/TERM/HUP, second signal ignored
# while restoring), each write read back. An unreadable start value refuses
# the run before anything is written. Every tool runs under `timeout -k 2`,
# so a hung PCM can't hang the script.
# Speaker protection (#366): the tone goes through the speaker, so the script
# first reads vendor.doha.audio.spkprot (read-only getprop). Anything but
# `ready` (nofw, nocal, dspon, running, unset or unreadable) prints
# `WARN spkprot=<state>: speaker playback unprotected` and refuses the run
# (exit 2) before anything is written: it has no earpiece or headphone mode.
# Exit: 0 PASS (every step ran, WAVs present, no crash, all restored; the
# levels are judged by test-boot.sh/audio-level.py), 1 FAIL (no card, an
# audio process died, or NOT RESTORED), 2 refused (start value unreadable)
# or usage, 3 INCONCLUSIVE (a mixer write, playback or capture failed or
# produced no WAV).
# WAV files go to /data/local/tmp/doha-audio for test-boot.sh to pull and
# analyse. `audio-check.sh selftest` runs the host selftest (fake commands,
# no phone, no sound; tests/audio-selftest.sh). DOHA_ROOT, DOHA_AUDIO_DIR,
# DOHA_AUDIOTEST and DOHA_AUDIO_PTMO are honoured only with
# DOHA_AUDIO_SELFTEST=1 (set by the selftest); on the phone they are ignored.
[ "${1:-}" = selftest ] && exec bash "$(dirname "$0")/tests/audio-selftest.sh" audio
if [ "${DOHA_AUDIO_SELFTEST:-}" = 1 ]; then
	R=${DOHA_ROOT:-}
	D=${DOHA_AUDIO_DIR:-/data/local/tmp/doha-audio}
	T=${DOHA_AUDIOTEST:-/system_ext/bin/doha_audiotest}
	PTMO=${DOHA_AUDIO_PTMO:-10}
else
	R=
	D=/data/local/tmp/doha-audio
	T=/system_ext/bin/doha_audiotest
	PTMO=10
fi
# quiet levels and bounds, constants (not read from the environment)
TONE_DB=-40
TONE_N=2
TONE_ON=600
TONE_OFF=300
MUSIC_STEP=1
MUSIC_CAP=2
SPKCAP=625
SPKQUIET=577
TMO=5
readonly TONE_DB TONE_N TONE_ON TONE_OFF MUSIC_STEP MUSIC_CAP SPKCAP SPKQUIET TMO
[ "$MUSIC_STEP" -le "$MUSIC_CAP" ] || { echo "REFUSED: MUSIC_STEP above MUSIC_CAP"; exit 2; }
INC=; FAILS=; RB=; DONE=0
PLAYP=; RECP=; CAPP=
W_V=; W_G=; W_S=; W_A=; W_M=
v0=; g0=; s1=; s2=; a1=; a2=; mc=; mp=
note_inc() { INC="$INC|$*"; echo "INCONCLUSIVE: $*"; }
note_fail() { FAILS="$FAILS|$*"; echo "FAIL: $*"; }
to() { local n=$1; shift; timeout -k 2 "$n" "$@"; }
# A plain decimal of at most 6 digits, no leading zero: mksh's test -gt/-le
# and $(( )) are 32-bit (a 10-digit value wraps negative, so `-gt` is false and
# `-le` true) and read a leading 0 as octal (#256, #366). Every number that
# reaches a cap comparison goes through this first.
isnum() { case $1 in ''|*[!0-9]*|0?*) return 1 ;; esac; [ "${#1}" -le 6 ]; }
norm() { case $1 in On) echo 1 ;; Off) echo 0 ;; *) echo "$1" ;; esac; }
vol_get() { to $TMO cmd audio get-stream-volume 3 2>/dev/null | sed -n 's/.*-> *\([0-9][0-9]*\).*/\1/p' | head -1; }
tx() { to $TMO tinymix -D $C "$@"; }
rd() { # control: first line of its value, failing if unreadable or empty
	local v
	v=$(tx -v "$1" 2>/dev/null) || return 1
	v=$(printf '%s\n' "$v" | head -1 | sed 's/ *$//')
	[ -n "$v" ] || return 1
	printf '%s\n' "$v"
}
mix() { tx "$1" "$(norm "$2")" > /dev/null || { echo "tinymix failed: $1 = $2"; note_inc "mixer write $1"; return 1; }; }
rmix() { # control value: restore, written and read back
	local now
	tx "$1" "$(norm "$2")" > /dev/null && now=$(rd "$1") && [ "$(norm "$now")" = "$(norm "$2")" ] ||
		RB="$RB|$1 (was $2)"
}
refuse() { echo "REFUSED: $*"; exit 2; }
restore() {
	trap '' INT TERM HUP
	[ "$DONE" = 1 ] && return 0
	DONE=1
	[ -n "$PLAYP$RECP$CAPP" ] && { kill $PLAYP $RECP $CAPP 2>/dev/null; wait; }
	if [ -n "$W_M" ]; then rmix "MultiMedia1 Mixer PRI_MI2S_TX" "$mp"; rmix "MultiMedia1 Mixer TX_CODEC_DMA_TX_3" "$mc"; fi
	if [ -n "$W_A" ]; then rmix "ASP1TX1 Input 1" "$a1"; rmix "ASP1TX2 Input 1" "$a2"; fi
	if [ -n "$W_S" ]; then rmix "SPK ASP TX1 Source" "$s1"; rmix "SPK ASP TX2 Source" "$s2"; fi
	if [ -n "$W_G" ]; then rmix "SPK Digital PCM Volume" "$g0"; fi
	if [ -n "$W_V" ]; then
		to $TMO cmd audio set-volume 3 "$v0" > /dev/null 2>&1
		[ "$(vol_get)" = "$v0" ] || RB="$RB|music volume (was $v0)"
	fi
	if [ -n "$RB" ]; then echo "NOT RESTORED:${RB#|} (set these by hand)"; fi
	return 0
}
finish() { # EXIT: keeps the exit status, a failed restore makes it 1
	local rc=$?
	restore
	[ -z "$RB" ] || rc=1
	exit $rc
}
trap finish EXIT
trap 'trap "" INT TERM HUP; exit 130' INT
trap 'trap "" INT TERM HUP; exit 143' TERM
trap 'trap "" INT TERM HUP; exit 129' HUP
case $D in ''|/) echo "REFUSED: bad output dir"; exit 2 ;; esac
rm -rf "$D"; mkdir -p "$D"
sec() { echo; echo "== $*"; }
amp() { # name reg: read a speaker amp register (0x41) over I2C
	echo "amp $1: $(to $TMO i2ctransfer -f -y 0 w4@0x41 0x00 $2 r4 2>&1 | tr '\n' ' ')"
}
amp_regs() {
	amp PWR_CTRL1 "0x00 0x20 0x14"
	amp PWR_CTRL2 "0x00 0x20 0x18"
	amp SP_ENABLES "0x00 0x48 0x00"
	amp IRQ1_STATUS1 "0x01 0x00 0x10"
	amp IRQ1_STATUS3 "0x01 0x00 0x18"
}
pcm_state() { # pcm dir (1p, 0c)
	for f in hw_params status; do
		echo "pcm$1 $f: $(tr '\n' ' ' < $R/proc/asound/card$C/pcm$1/sub0/$f)"
	done
}
dapm_on() {
	grep -l ': On' /sys/kernel/debug/asoc/Motorola-doha/*/dapm/* 2>/dev/null |
		sed 's|.*/dapm/||' | tr '\n' ',' ; echo
}
hal_pid() { pidof android.hardware.audio.service-aidl.example; }
# the background jobs run timeout directly (not a function): $! must be the timeout process, so a kill reaches the tool
tone() { # outfile: the quiet tone in the background, bounded on the phone
	PLAYP=
	[ "$PLAYOK" = 1 ] || { echo "tone skipped (music volume not at the quiet step)" > "$1"; return 0; }
	timeout -k 2 $PTMO $T play -a $TONE_DB -n $TONE_N -t $TONE_ON -p $TONE_OFF > "$1" 2>&1 &
	PLAYP=$!
}
tone_wait() { # name
	local rc=0
	[ -n "$PLAYP" ] || return 0
	wait $PLAYP; rc=$?; PLAYP=
	echo "doha_audiotest exit $rc"
	[ $rc = 0 ] || note_inc "doha_audiotest $1 exit $rc"
}
rec_start() { # file
	timeout -k 2 $PTMO $T record 4 "$1" > "$1.txt" 2>&1 &
	RECP=$!
}
rec_wait() { # name file
	local rc=0
	wait $RECP; rc=$?; RECP=
	echo "record exit $rc"
	[ $rc = 0 ] || note_inc "record $1 exit $rc"
	wav_ok "$2" "record $1"
}
wav_ok() { # file name: more than the 44-byte header
	[ -f "$1" ] && [ "$(wc -c < "$1")" -gt 44 ] || note_inc "$2: no WAV data in $1"
}

sec state
cat $R/proc/asound/cards $R/proc/asound/pcm
ls -l $R/dev/snd
for r in $R/sys/class/remoteproc/remoteproc*; do echo "$(cat $r/name): $(cat $r/state)"; done
echo "doha-audio-init: $(getprop init.svc.doha-audio-init), mixer $(getprop vendor.doha.audio.mixer), card $(getprop vendor.doha.audio.card), setups $(getprop vendor.doha.audio.setups)"
getprop | grep -E 'tinyalsa'
dmesg | grep -E 'doha-audio-init|adsp|q6|apr|ASoC|asoc|cs35l41|cs48l32|snd' | grep -v 'avc:' | tail -40
mount | grep -q ' /sys/kernel/debug ' || mount -t debugfs debugfs /sys/kernel/debug
# The card by its ALSA id (the name without the '-'), as doha-audio-init
# finds it (#194)
C=$(readlink $R/proc/asound/Motoroladoha); C=${C#card}
[ -n "$C" ] || { echo "FAIL: no Motorola-doha sound card"; exit 1; }
[ "$C" = 0 ] || echo "WARNING: Motorola-doha is card $C; the policy and the HAL use card 0"

sec mixer
for c in "PRI_MI2S_RX Audio Mixer MultiMedia1" "PRI_MI2S_RX Audio Mixer MultiMedia2" "ASP2TX1 Input 1" "ASP2TX2 Input 1" \
	"SPK PCM Source" "SPK Analog PCM Volume" "SPK Digital PCM Volume" \
	"MultiMedia1 Mixer PRI_MI2S_TX" "MultiMedia2 Mixer PRI_MI2S_TX" \
	"ASP1TX1 Input 1" "ASP1TX2 Input 1" "SPK ASP TX1 Source" "SPK ASP TX2 Source"; do
	echo "$c: $(tx -v "$c" 2>&1 | tr '\n' ' ')"
done

sec HAL and policy
as0=$(pidof audioserver) hal0=$(hal_pid)
echo "audioserver $as0, HAL $hal0"
to 10 dumpsys media.audio_policy | grep -iE 'stub|module|primary|Speaker|Built-In Mic|48000' | head -30

sec start values
# Only the final state of the CURRENT generation counts (#366): the plain
# spkprot can still be written by a stale apply after a setup bump.
spkp=$(getprop vendor.doha.audio.spkprot 2>/dev/null)
spkg=$(getprop vendor.doha.audio.spkprot_gen 2>/dev/null)
spkf=$(getprop vendor.doha.audio.spkprot_final 2>/dev/null)
echo "vendor.doha.audio.spkprot=${spkp:-unset} spkprot_gen=${spkg:-unset} spkprot_final=${spkf:-unset}"
if [ -z "$spkg" ] || [ "$spkf" != "$spkg:ready" ]; then
	echo "WARN spkprot=${spkp:-unset} final=${spkf:-unset} gen=${spkg:-unset}: speaker playback unprotected"
	refuse "vendor.doha.audio.spkprot_final is not <spkprot_gen>:ready: no speaker output"
fi
# Everything the script changes is read here, before the first write. One
# that can't be read refuses the run: nothing is written, nothing guessed.
v0=$(vol_get)
isnum "$v0" || refuse "music volume unreadable ('$v0')"
g0=$(rd "SPK Digital PCM Volume"); isnum "$g0" || refuse "SPK Digital PCM Volume unreadable ('$g0')"
s1=$(rd "SPK ASP TX1 Source") || refuse "SPK ASP TX1 Source unreadable"
s2=$(rd "SPK ASP TX2 Source") || refuse "SPK ASP TX2 Source unreadable"
a1=$(rd "ASP1TX1 Input 1") || refuse "ASP1TX1 Input 1 unreadable"
a2=$(rd "ASP1TX2 Input 1") || refuse "ASP1TX2 Input 1 unreadable"
mc=$(rd "MultiMedia1 Mixer TX_CODEC_DMA_TX_3") || refuse "MultiMedia1 Mixer TX_CODEC_DMA_TX_3 unreadable"
mp=$(rd "MultiMedia1 Mixer PRI_MI2S_TX") || refuse "MultiMedia1 Mixer PRI_MI2S_TX unreadable"
echo "music volume $v0, SPK Digital PCM Volume $g0, SPK ASP $s1/$s2, ASP1TX $a1/$a2, MM1 codec $mc, MM1 loopback $mp"

sec volume
PLAYOK=1
# amp gain: only lowered, and only if above the quiet cap
if [ "$g0" -gt "$SPKCAP" ]; then W_G=1; mix "SPK Digital PCM Volume" "$SPKQUIET" || PLAYOK=0; fi
W_V=1
to $TMO cmd audio set-volume 3 "$MUSIC_STEP" > /dev/null 2>&1 || { echo "set-volume failed"; note_inc "music volume write"; }
vnow=$(vol_get)
echo "music volume: was $v0, test step $MUSIC_STEP, now $vnow (cap $MUSIC_CAP)"
if ! isnum "$vnow"; then PLAYOK=0; note_inc "music volume unreadable after the write: no tone"
elif ! [ "$vnow" -le "$MUSIC_CAP" ]; then PLAYOK=0; note_inc "music volume $vnow above cap $MUSIC_CAP: no tone"; fi

sec framework playback
tone $D/play1.txt
sleep 1.2
pcm_state 1p
echo "DAPM on: $(dapm_on)"
amp_regs
to 10 dumpsys media.audio_flinger > $D/af-playing.txt 2>&1
grep -E 'Output thread|Hal stream|Sample rate|HAL frame count|HAL format|Standby|Output devices|Frames written|Last write|Normal mixer|Tracks of|^ *[0-9]+ +(no|yes)' $D/af-playing.txt | head -40
tone_wait play1; cat $D/play1.txt
sleep 1
pcm_state 1p
amp_regs

sec IMON/VMON loopback of a framework tone
W_S=1
mix "SPK ASP TX1 Source" IMON
mix "SPK ASP TX2 Source" VMON
W_A=1
mix "ASP1TX1 Input 1" ASP2RX1
mix "ASP1TX2 Input 1" ASP2RX2
# doha-audio-init has the microphone on MultiMedia1
W_M=1
mix "MultiMedia1 Mixer TX_CODEC_DMA_TX_3" 0
mix "MultiMedia1 Mixer PRI_MI2S_TX" 1
tone $D/play2.txt
timeout -k 2 $PTMO tinycap $D/imon.wav -D $C -d 0 -c 2 -r 48000 -b 16 -p 960 -n 4 -T 4 > $D/tinycap.txt 2>&1 &
CAPP=$!
wait $CAPP; crc=$?; CAPP=
tone_wait play2; cat $D/play2.txt; cat $D/tinycap.txt
[ $crc = 0 ] || note_inc "tinycap exit $crc"
wav_ok $D/imon.wav "IMON/VMON loopback"

sec framework capture, IMON/VMON on the capture route, tone playing
tone $D/play3.txt
sleep 0.1
rec_start $D/rec-loop.wav
sleep 1.5
pcm_state 0c
to 10 dumpsys media.audio_flinger > $D/af-recording.txt 2>&1
grep -E 'Input thread|Input device|Sample rate|HAL frame count|Standby' $D/af-recording.txt | head -12
rec_wait loop $D/rec-loop.wav
tone_wait play3
# the routes go back as read (the music volume stays at the quiet step until the end)
rmix "MultiMedia1 Mixer PRI_MI2S_TX" "$mp"; rmix "MultiMedia1 Mixer TX_CODEC_DMA_TX_3" "$mc"; W_M=
rmix "ASP1TX1 Input 1" "$a1"; rmix "ASP1TX2 Input 1" "$a2"; W_A=
rmix "SPK ASP TX1 Source" "$s1"; rmix "SPK ASP TX2 Source" "$s2"; W_S=

sec framework capture, built-in mic route, quiet room
rec_start $D/rec-mic.wav
rec_wait mic $D/rec-mic.wav

sec crash check
as1=$(pidof audioserver) hal1=$(hal_pid)
echo "audioserver $as0 -> $as1, HAL $hal0 -> $hal1"
logcat -d -b crash | grep -iE 'audio|AHAL' | head -10
logcat -d | grep -E 'AHAL_|alsa|proxy_' | grep -iE 'error|fail|invalid' | tail -20
if [ -z "$as0" ] || [ -z "$hal0" ]; then note_inc "audioserver or the HAL was not running at the start"
elif [ "$as0" != "$as1" ] || [ "$hal0" != "$hal1" ]; then note_fail "audioserver or the HAL restarted during the test"; fi

sec restore
restore
sec result
code=0
[ -z "$INC" ] || code=3
[ -z "$FAILS" ] || code=1
[ -z "$RB" ] || code=1
case $code in
0) echo "RESULT: PASS (every step ran, WAVs present, nothing restarted, all restored; levels: audio-level.py)" ;;
1) echo "RESULT: FAIL${FAILS}${RB:+|not restored}" ;;
3) echo "RESULT: INCONCLUSIVE${INC}" ;;
esac
exit $code
