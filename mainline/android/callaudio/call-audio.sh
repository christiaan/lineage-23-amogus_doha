#!/system/bin/sh
# Call audio by hand on the mainline product (doha_android#268), for the
# first calls and for when the audio HAL's own call audio fails
# (patches/hardware/interfaces/0002-...patch). Runs on the phone as root.
# Nothing here dials or answers: start it around a call.
#
#   mainline/android/callaudio/build.sh           (on the PC: builds voice-hold)
#   adb push call-audio.sh voice-hold /data/local/tmp/
#   adb shell sh /data/local/tmp/call-audio.sh start [SECONDS]
#   adb shell sh /data/local/tmp/call-audio.sh stop
#
# start   sets the speaker gain, microphone and voice routes, then holds
#         both directions of PCM VoiceMMode1 in the background until stop or
#         SECONDS (default 600, at most 3600). Survives the adb shell.
# stop    ends it and puts the mixer back; also cleans up leftovers.
# mute, unmute, vol N    during the call. N: SPK Digital PCM Volume, 8 steps
#         per dB. Quiet on purpose (owner rule: no loud sounds): default 577
#         (-30 dB, about 3 % amplitude), never above 625 (-24 dB). Both are
#         constants of this script, not settings: asking for more is refused
#         (exit 2), nothing written. Raise it by editing the script, in a
#         reviewed change, not at the prompt.
# earpiece [N], speaker    during the call: where it is heard. A call starts
#         on the speaker. N: RCV Digital PCM Volume, default 625 (-24 dB,
#         soft but audible), never above 673 (-18 dB); more is refused.
#         Raise it in steps of 24 (3 dB) with the phone away from the ear.
#         Needs kernel patches 0117 and 0118.
# status  PCM state, routes and the kernel's voice errors.
#
# Every tinymix call runs under `timeout` (5 s), so a hung ADSP can't block
# the script or its stop. At start the script saves the values of the gain
# controls it will change (SPK/RCV Analog and Digital, TX_DEC0 Volume) in
# call-audio.state; stop puts exactly those back, checks each write and
# exits 1 with a list of what failed. Without a saved state (killed start)
# stop leaves the gains alone and says so: it never writes a guessed level.
# If any of them can't be read at start, start refuses and changes nothing; a
# control with no saved value at stop is listed as NOT RESTORED (exit 1).
#
# Speaker protection (#366): start and speaker read (read-only getprop)
# vendor.doha.audio.spkprot_final and spkprot_gen first. Only
# spkprot_final = `<spkprot_gen>:ready` passes; anything else (another state,
# a final of an older generation, unset or unreadable) prints
# `WARN spkprot=<state> final=<final> gen=<gen>: speaker playback unprotected`
# and refuses (exit 2, nothing written): both put sound on the speaker. The
# plain spkprot is not trusted: a stale apply can still write it after a
# setup bump. earpiece stays allowed.
#
# The HAL and this script can't hold the PCM at the same time: start
# refuses when it is taken.
DIR=$(cd "$(dirname "$0")" && pwd)
SELF=$DIR/$(basename "$0")
HOLD=${HOLD:-$DIR/voice-hold}
TINYMIX=${TINYMIX:-/system/bin/tinymix}
ASOUND=${ASOUND:-/proc/asound}
WAKE=${WAKE:-/sys/power}
PIDFILE=$DIR/call-audio.pid
LOG=$DIR/call-audio.log
LOCK=doha-call-audio
# quiet levels, constants (not read from the environment)
VOL=577
CAP=625
EARVOL=625
EARCAP=673
EARIDLE=577
readonly VOL CAP EARVOL EARCAP EARIDLE
TMO=${TMO:-5}
# phone sh is 32-bit mksh: the cleanup wait below is (60 * (TMO + 1) + 10) * 10
# decimiseconds, which wraps for a wide TMO (and a leading zero is octal)
case $TMO in ''|*[!0-9]*|???????*|0?*) TMO=5 ;; esac
STATE=$DIR/call-audio.state
RX='PRI_MI2S_RX Voice Mixer VoiceMMode1'
TX='VoiceMMode1 Capture Mixer TX_CODEC_DMA_TX_3'

card=$(readlink "$ASOUND/Motoroladoha") || { echo "no sound card Motorola-doha (ADSP down?)" >&2; exit 1; }
card=${card#card}

# -k: cleanup runs with TERM ignored and tinymix inherits that, so timeout's
# TERM alone would not stop a hung call there
tm() { timeout -k 1 "$TMO" "$TINYMIX" -D "$card" "$@"; }
mix() { # control value
	tm "$1" "$2" > /dev/null || { echo "failed: $1 = $2"; return 1; }
}
verify() { # control value
	local v
	v=$(echo $(tm -v "$1" 2>/dev/null))
	[ "$v" = "$2" ] || { echo "readback: $1 is '$v', not $2"; return 1; }
}
# Earpiece or speaker (#224), as the HAL's DohaCallAudio: the old one off and
# read back before the new one goes on, never both. A kernel without the
# earpiece has no such switches; then nothing is written.
has_earpiece() {
	[ -n "$(tm -v 'Earpiece Switch' 2>/dev/null)" ] &&
		[ -n "$(tm -v 'Speaker Switch' 2>/dev/null)" ]
}
to_speaker() {
	local off=1
	has_earpiece || return 0
	mix 'Earpiece Switch' 0 && verify 'Earpiece Switch' Off || off=
	# also if it is stuck on: then at least quiet
	mix 'RCV Analog PCM Volume' 1
	mix 'RCV Digital PCM Volume' "$EARIDLE"
	[ -n "$off" ] && mix 'Speaker Switch' 1 && verify 'Speaker Switch' On
}
to_earpiece() { # digital gain
	mix 'Speaker Switch' 0 && verify 'Speaker Switch' Off &&
	mix 'RCV Analog PCM Volume' 1 && verify 'RCV Analog PCM Volume' 1 &&
	mix 'RCV Digital PCM Volume' "$1" && verify 'RCV Digital PCM Volume' "$1" &&
	mix 'Earpiece Switch' 1 && verify 'Earpiece Switch' On && return 0
	echo "earpiece failed, back to the speaker"
	to_speaker
	return 1
}
# The speaker amps' protection state (doha_spk_prot.sh): only `ready` lets sound onto the speaker.
spk_gate() {
	local p g f
	# Only spkprot_final = "<current spkprot_gen>:ready" counts: the plain
	# spkprot can still be written by a stale apply after a setup bump (#366).
	g=$(getprop vendor.doha.audio.spkprot_gen 2>/dev/null)
	f=$(getprop vendor.doha.audio.spkprot_final 2>/dev/null)
	[ -n "$g" ] && [ "$f" = "$g:ready" ] && return 0
	p=$(getprop vendor.doha.audio.spkprot 2>/dev/null)
	echo "WARN spkprot=${p:-unset} final=${f:-unset} gen=${g:-unset}: speaker playback unprotected"
	echo "REFUSED: no speaker output unless vendor.doha.audio.spkprot_final=<spkprot_gen>:ready; nothing written (earpiece is not gated)" >&2
	return 1
}
pcm_state() { head -n 1 "$ASOUND/card$card/pcm3$1/sub0/status"; }

GAINS='SPK Analog PCM Volume|SPK Digital PCM Volume|TX_DEC0 Volume'
EARGAINS='RCV Analog PCM Volume|RCV Digital PCM Volume'
# The values before the first write, kept across a killed run. All or nothing:
# a control that can't be read (tinymix timeout, no number) fails this, and
# then start changes nothing, because stop could not put it back. The RCV
# controls count only on a kernel with the earpiece (no such controls without).
save_state() {
	local c v old=$IFS list=$GAINS tmp=$STATE.new
	[ -f "$STATE" ] && return 0
	has_earpiece && list="$list|$EARGAINS"
	: > "$tmp"
	IFS='|'
	for c in $list; do
		IFS=$old
		v=$(echo $(tm -v "$c" 2>/dev/null))
		case $v in
		''|*[!0-9]*) echo "cannot read $c (got '$v'): nothing changed"; rm -f "$tmp"; return 1 ;;
		esac
		printf '%s=%s\n' "$c" "$v" >> "$tmp"
		IFS='|'
	done
	IFS=$old
	mv "$tmp" "$STATE"
}
routes_on() {
	save_state || return 1
	# gain first: these routes don't pass doha-audio-init's gate
	mix 'SPK Analog PCM Volume' 10 && verify 'SPK Analog PCM Volume' 10 &&
	mix 'SPK Digital PCM Volume' "$VOL" && verify 'SPK Digital PCM Volume' "$VOL" &&
	to_speaker &&
	# main microphone, as mic-test.sh (#224)
	mix 'TX_DEC0 Volume' 84 &&
	mix 'TX DEC0 MUX' SWR_MIC &&
	mix 'TX SMIC MUX0' SWR_MIC0 &&
	mix 'TX_AIF1_CAP Mixer DEC0' 1 &&
	mix 'ADC1 Switch' 1 &&
	mix 'ADC1_MIXER Switch' 1 &&
	mix 'ADC1 Volume' 8 &&
	mix "$RX" 1 &&
	mix "$TX" 1
}
# Start values back, each write checked. After the PCMs are closed. The
# microphone path stays: app recordings use it too (doha-audio-init, #224).
# Returns 1 and lists the failures if anything could not be put back.
routes_off() {
	local bad= c v
	mix "$RX" 0 || bad="$bad|$RX"
	mix "$TX" 0 || bad="$bad|$TX"
	if [ -f "$STATE" ]; then
		to_speaker || bad="$bad|speaker route"
		# analog last-written first: a lower digital gain never sits on a higher analog one
		for c in 'RCV Digital PCM Volume' 'SPK Digital PCM Volume' 'RCV Analog PCM Volume' 'SPK Analog PCM Volume' 'TX_DEC0 Volume'; do
			v=$(sed -n "s/^$c=//p" "$STATE")
			if [ -z "$v" ]; then
				# RCV is absent from the state of a kernel without the earpiece
				case $c in RCV*) has_earpiece || grep -q '^RCV' "$STATE" || continue ;; esac
				bad="$bad|$c (no saved value)"
				continue
			fi
			mix "$c" "$v" && verify "$c" "$v" || bad="$bad|$c"
		done
		[ -n "$bad" ] || rm -f "$STATE"
	else
		echo "no saved state: gains left alone"
	fi
	echo "$LOCK" > "$WAKE/wake_unlock" 2>/dev/null
	[ -z "$bad" ] && return 0
	echo "NOT RESTORED:${bad#|} (state kept in $STATE; check the mixer, stop again)"
	return 1
}

# The background part: holder is its child and dies with it.
run() { # seconds
	holder=
	echo $$ > "$PIDFILE"
	cleanup() {
		trap '' TERM INT HUP
		trap - EXIT
		[ -z "$holder" ] || { kill "$holder" 2>/dev/null; wait "$holder"; }
		routes_off
		rm -f "$PIDFILE"
		echo "call audio off"
	}
	trap cleanup EXIT
	trap 'exit 0' TERM INT HUP
	# expires by itself if this shell gets killed
	echo "$LOCK $(($1 + 5))000000000" > "$WAKE/wake_lock" || echo "no wake lock"
	routes_on || exit 1
	"$HOLD" "$card" 3 "$1" &
	holder=$!
	wait "$holder"
	echo "voice-hold ended: $?"
	holder=
}

running() {
	local pid
	pid=$(cat "$PIDFILE" 2>/dev/null) && [ -n "$pid" ] &&
		grep -q call-audio "/proc/$pid/cmdline" 2>/dev/null && echo "$pid"
}
need_running() { running > /dev/null || { echo "not running" >&2; exit 1; }; }

case $1 in
start)
	secs=${2:-600}
	# phone shell is 32-bit (mksh): 10+ digits wrap (4294967896 -> 600) and pass the
	# cap below while HOLD gets the raw value; a leading zero is octal (#256, #328)
	case $secs in ''|*[!0-9]*|?????????*|0?*|0) echo "bad time: $secs (1 to 3600, at most 8 digits, no leading zero)" >&2; exit 2 ;; esac
	[ "$secs" -ge 1 ] && [ "$secs" -le 3600 ] || { echo "time: 1 to 3600 s" >&2; exit 2; }
	[ -f "$HOLD" ] || { echo "no $HOLD: push it too" >&2; exit 1; }
	chmod 755 "$HOLD"
	spk_gate || exit 2
	if running > /dev/null; then echo "already running" >&2; exit 1; fi
	for d in p c; do
		s=$(pcm_state $d)
		[ "$s" = closed ] || { echo "VoiceMMode1 ($d) is in use: $s; the audio HAL's call audio is on?" >&2; exit 1; }
	done
	: > "$LOG"
	setsid sh "$SELF" _run "$secs" < /dev/null > "$LOG" 2>&1 &
	i=0
	while [ $i -lt 100 ]; do
		grep -qx ready "$LOG" && break
		grep -q 'call audio off' "$LOG" && break
		sleep 0.1
		i=$((i + 1))
	done
	if ! grep -qx ready "$LOG" || ! running > /dev/null; then
		cat "$LOG"
		sh "$SELF" stop
		echo "FAILED; kernel: dmesg | grep -iE 'q6|afe|apr|ASoC'" >&2
		exit 1
	fi
	echo "call audio on for at most $secs s (playback $(pcm_state p), capture $(pcm_state c))"
	;;
_run)
	run "$2" ;;
stop)
	pid=$(running)
	if [ -n "$pid" ]; then
		kill "$pid"
		i=0
		# Its cleanup can take TMO+1 s per hung tinymix call (about 30 calls:
		# routes, speaker route, 5 controls with write and readback); kill -9
		# in the middle of the restore would leave the gains changed. Waiting
		# ends as soon as it is gone, so the long limit costs nothing normally.
		max=$(((60 * (TMO + 1) + 10) * 10))
		while [ -d "/proc/$pid" ] && [ $i -lt $max ]; do sleep 0.1; i=$((i + 1)); done
		[ ! -d "/proc/$pid" ] || kill -9 "$pid"
	elif [ "$(pcm_state p)" != closed ]; then
		echo "VoiceMMode1 is held by something else (the audio HAL?); left alone" >&2
		exit 1
	fi
	# again here, in case the background shell was killed
	routes_off || bad=1
	rm -f "$PIDFILE"
	echo "stopped (playback $(pcm_state p), capture $(pcm_state c))"
	[ -z "$bad" ] || exit 1 ;;
mute) need_running; mix 'TX_DEC0 Volume' 0 && verify 'TX_DEC0 Volume' 0 && echo muted ;;
unmute) need_running; mix 'TX_DEC0 Volume' 84 && echo unmuted ;;
vol)
	need_running
	# 32-bit sh (#256): a 10-digit N wraps negative, so `-le $CAP` would pass and the cap would be bypassed
	case $2 in ''|*[!0-9]*|?????????*|0?*) echo "vol N, 0 to $CAP" >&2; exit 2 ;; esac
	[ "$2" -le "$CAP" ] || { echo "above the cap $CAP" >&2; exit 2; }
	mix 'SPK Digital PCM Volume' "$2" && echo "volume $2" ;;
speaker)
	spk_gate || exit 2
	need_running
	has_earpiece || { echo "on the speaker; this kernel has no earpiece"; exit 0; }
	to_speaker && echo "on the speaker" ;;
earpiece)
	need_running
	n=${2:-$EARVOL}
	case $n in ''|*[!0-9]*|?????????*|0?*) echo "earpiece N, 0 to $EARCAP" >&2; exit 2 ;; esac
	[ "$n" -le "$EARCAP" ] || { echo "above the limit $EARCAP" >&2; exit 2; }
	has_earpiece || { echo "this kernel has no earpiece; still on the speaker" >&2; exit 1; }
	to_earpiece "$n" && echo "on the earpiece, volume $n" ;;
status)
	if running > /dev/null; then echo "running"; else echo "not running"; fi
	for d in p c; do echo "pcm3$d: $(cat "$ASOUND/card$card/pcm3$d/sub0/status" | tr '\n' ' ')"; done
	for c in "$RX" "$TX" 'SPK Analog PCM Volume' 'SPK Digital PCM Volume' 'TX_DEC0 Volume' \
		'Speaker Switch' 'Earpiece Switch' 'RCV Analog PCM Volume' 'RCV Digital PCM Volume'; do
		echo "$c = $(tm -v "$c" 2>&1)"
	done
	dmesg | grep -iE 'q6(voice|mvm|cvp|cvs|afe)' | tail -n 20 ;;
*) sed -n '2,/^DIR=/{/^#/p;}' "$SELF"; exit 2 ;;
esac
