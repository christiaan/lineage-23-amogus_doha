# Phone side of the headphone jack test (doha_android#224): kernel jack
# detection, framework, headphones, headset microphone, buttons, a call.
# Push to /data/local/tmp and run as root on the mainline product.
# Usage: sh jack-check.sh status | plug [SECS] | tone | mic | buttons [SECS] |
#                         call | unplug [SECS] | bus [SECS]
#        bash jack-check.sh selftest   (on the host: fakes, no phone)
# status   no headset, no sound, no owner: is everything there, is the gain
#          at its cap, does the kernel refuse more, does the wake interrupt
#          keep quiet. Run this first; nothing goes into an ear before it passes.
# plug     waits for a plug (default 60 s), says what the kernel and the
#          framework make of it
# tone     HEADSET OFF THE EARS THE FIRST TIME: a beep left, right, then both, and
#          the owner says which side he heard. -40 dBFS at music volume step 10
#          of 15 and the -20 dB cap: about 50 dB SPL on a sensitive in-ear, 65 at
#          the top step (docs/mainline/AUDIO.md). Sets the music volume back
# mic      records 4 s through the framework while the owner talks; the levels
#          are printed, the recording is deleted
# buttons  lists the headset keys pressed (default 20 s)
# call     during a call on the headset, answered by hand: is it on the right port
# unplug   plays the same soft beeps for up to SECS (default 30) while the owner
#          pulls the plug: does the stream go back to the speaker
# bus      no headset, no sound, no owner, for SECS (default 40): first puts the
#          SoundWire buses to sleep and wakes them, half of the times at once and
#          half after 0.3 s, then recordings of 1 s with a sleep after each. Counts
#          the starts of the link that failed and the empty recordings. Sets the
#          runtime PM delays back
# Each check prints PASS or FAIL, the last line is the VERDICT.
# Exit: 0 PASS, 1 FAIL, 2 usage or not runnable, 3 the owner did nothing in time.
# Every tinymix, dumpsys and tool runs under `timeout -k 2`.
[ "$1" = selftest ] && exec bash "$(dirname "$0")/tests/jack-check-selftest.sh"
# R moves /proc for the selftest only; on the phone it is ignored
R=; TICK=1; if [ "${DOHA_JACK_SELFTEST:-}" = 1 ]; then R=$JACK_ROOT; TICK=${JACK_TICK:-1}; fi
readonly R TICK
MICMIN=512	# noise and hum stay far below it, speech at a headset doesn't
CAP=64		# doha-audio-init's HPH_DIGITAL: 84 is 0 dB
HPH_PCM=$R/proc/asound/card0/pcm4p/sub0/status
SPK_PCM=$R/proc/asound/card0/pcm1p/sub0/status
STEP=10
MODE=$1; SECS=$2; fails=0; V0=; DEV=; REST=; PMSAVE=; CTL=; CTLV=; ran=
ok() { echo "PASS $*"; }
bad() { echo "FAIL $*"; fails=$((fails + 1)); }
usage() { echo "usage: sh jack-check.sh status|plug [SECS]|tone|mic|buttons [SECS]|call|unplug [SECS]|bus [SECS]" >&2; exit 2; }
nap() { local j=0; while [ $j -lt "$1" ]; do sleep $TICK; j=$((j + 1)); done; }
to() { timeout -k 2 "$@"; }
rd() { to 5 tinymix -v "$1" 2>/dev/null | head -1 | sed 's/ *$//'; }
is() { # control value [label]: PASS if it reads so
	local v; v=$(rd "$1")
	case "$v:$2" in On:1 | Off:0) v=$2 ;; esac
	case " $v " in *" > $2 "*) v=$2 ;; esac	# an enum may list its values
	if [ "$v" = "$2" ]; then ok "$1 = $2"; else bad "$1 is '$v', want $2"; fi
}
on() { case $(rd "$1") in On | 1) return 0 ;; esac; return 1; }
playing() { grep -q RUNNING "$1" 2>/dev/null; }
verdict() {
	[ "$ran" = 1 ] || [ "$fails" != 0 ] || bad "the script stopped halfway"
	if [ "$fails" = 0 ]; then echo "VERDICT: PASS ($MODE)"; exit 0; fi
	echo "VERDICT: FAIL ($MODE, $fails)"; exit 1
}
vol() { to 5 cmd audio get-stream-volume 3 2>/dev/null | sed -n 's/.*-> *\([0-9][0-9]*\).*/\1/p' | head -1; }
# Everything that a mode changed goes back, also after Ctrl-C.
restore() {
	trap - EXIT INT TERM HUP
	[ -z "$PMSAVE" ] || echo "$PMSAVE" | while read -r v f; do echo "$v" > "$f"; done
	[ -z "$CTL" ] || echo "${CTLV:-auto}" > "$CTL"
	[ -z "$REST" ] || { to 5 tinymix "RX INT0_1 MIX1 INP0" RX0; to 5 tinymix "RX INT1_1 MIX1 INP0" RX1; } > /dev/null 2>&1
	# by device: after the unplug the current volume is the speaker's
	[ -z "$V0" ] || to 5 cmd audio set-device-volume 3 "$V0" $DEV > /dev/null 2>&1
}
quiet() { # the headset's music volume to STEP, remembering the old one
	case $(kernel_plug) in headset) DEV=4 ;; *) DEV=8 ;; esac # AUDIO_DEVICE_OUT_WIRED_*
	V0=$(vol)
	[ -n "$V0" ] || { echo "music volume unreadable, no sound played"; exit 2; }
	trap restore EXIT; trap 'exit 130' INT TERM HUP
	to 5 cmd audio set-device-volume 3 $STEP $DEV > /dev/null 2>&1; sleep $TICK
	[ "$(vol)" = $STEP ] || { echo "music volume is not at step $STEP, no sound played"; exit 2; }
}
capped() { # the gain that a sound would get right now
	local c v
	for c in "RX_RX0 Digital Volume" "RX_RX1 Digital Volume"; do
		v=$(rd "$c")
		case $v in '' | *[!0-9]*) echo "'$c' unreadable, no sound played"; exit 2 ;; esac
		[ "$v" -le "$CAP" ] || { echo "'$c' is $v, above $CAP: no sound played"; exit 2; }
	done
}
event_node() { # /dev/input/eventN of the jack
	awk '/^N: / { j = /Motorola-doha Headset Jack/ } j && /^H: / { for (i = 1; i <= NF; i++) if ($i ~ /event[0-9]+$/) { sub(/.*=/, "", $i); print $i; exit } }' "$R/proc/bus/input/devices"
}
policy() { # Available output|input devices of the audio policy
	to 15 dumpsys media.audio_policy 2>/dev/null | awk -v w="$1" 'tolower($0) ~ "available " w " devices" { p = 1; next } p && /^ (Available|Hardware)/ { exit } p'
}
kernel_plug() { # headset, headphones or none
	if on "Headphone Jack"; then
		if on "Mic Jack"; then echo headset; else echo headphones; fi
	else echo none; fi
}
wakes() { awk '/swr_wake_irq/ { n = 0; for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) n += $i; print n; exit }' "$R/proc/interrupts"; }

case $MODE in status | plug | tone | mic | buttons | call | unplug | bus) ;; *) usage ;; esac
case $SECS in '') ;; *[!0-9]* | 0* | ????*) usage ;; esac
[ "${DOHA_JACK_SELFTEST:-}" = 1 ] || [ "$(id -u)" = 0 ] || { echo "run as root (adb root)"; exit 2; }
to 5 tinymix -v "RX_RX0 Digital Volume" > /dev/null 2>&1 ||
	{ echo "FAIL no headphone controls in the sound card (old kernel, or no card)"; echo "VERDICT: FAIL ($MODE, 1)"; exit 1; }

case $MODE in
status)
	n=$(event_node)
	if [ -n "$n" ]; then ok "input device of the jack: $n"; else bad "no input device 'Motorola-doha Headset Jack'"; fi
	if [ -e "$HPH_PCM" ]; then ok "PCM device 4 (headphones)"; else bad "no PCM device 4"; fi
	p=$(getprop vendor.doha.audio.hph)
	if [ "$p" = ok ]; then ok "doha-audio-init: headphones ok"; else bad "vendor.doha.audio.hph is '$p', want ok"; fi
	for c in "RX_RX0 Digital Volume" "RX_RX1 Digital Volume"; do
		is "$c" $CAP
		# nothing plays now, and it goes back at once
		to 5 tinymix "$c" 85 > /dev/null 2>&1; v=$(rd "$c")
		if [ "$v" = "$CAP" ]; then ok "$c: the kernel refuses 85 (+1 dB)"
		else bad "$c: took a value above 0 dB ('$v')"; to 5 tinymix "$c" $CAP > /dev/null 2>&1; fi
	done
	is "HPHL Volume" 20; is "HPHR Volume" 20
	is "RX_CODEC_DMA_RX_0 Audio Mixer MultiMedia4" 1
	is "RX_CODEC_DMA_RX_0 Voice Mixer VoiceMMode1" 0
	d=$(dmesg | grep -iE 'headphone jack detection|failed to set jack|missing qcom,mbhc|No control .* to limit|link failed to connect|link did not start|clock stop|soundwire wake irq|failed to resume after' | tail -5)
	if [ -z "$d" ]; then ok "no jack or SoundWire error in dmesg"; else bad "dmesg:"; echo "$d"; fi
	c=$(to 10 cmd overlay lookup android android:bool/config_useDevInputEventForAudioJack 2>/dev/null)
	if [ "$c" = true ]; then ok "the framework listens to input switches"; else bad "config_useDevInputEventForAudioJack is '$c'"; fi
	if to 15 dumpsys media.audio_policy 2>/dev/null | grep -q AUDIO_DEVICE_OUT_WIRED_HEADSET; then ok "audio policy knows a wired headset"; else bad "no wired headset in the audio policy"; fi
	w1=$(wakes)
	if [ -z "$w1" ]; then bad "no swr_wake_irq in /proc/interrupts: a plug is missed while the bus sleeps"
	else
		nap 10; w2=$(wakes)
		if [ $((w2 - w1)) -le 2 ]; then ok "wake interrupt is quiet: $w1, 10 s later $w2"; else bad "wake interrupt fires by itself: $w1, 10 s later $w2"; fi
	fi
	s=$(cat "$R/sys/bus/platform/devices/a470000.soundwire/power/runtime_status" 2>/dev/null)
	if [ "$s" = suspended ]; then ok "TX SoundWire bus sleeps when idle"; else bad "TX SoundWire bus is '$s' when idle"; fi
	k=$(kernel_plug)
	[ "$k" = none ] || echo "NOTE the kernel sees $k in the jack now"
	ran=1 ;;
plug)
	k=$(kernel_plug)
	[ "$k" = none ] || echo "NOTE already plugged in, no wake from an idle bus tested"
	echo "wake interrupts so far: $(wakes)"; echo "plug in now (${SECS:-60} s)"
	i=0
	while [ "$k" = none ] && [ $i -lt "${SECS:-60}" ]; do sleep $TICK; i=$((i + 1)); k=$(kernel_plug); done
	[ "$k" != none ] || { bad "no plug seen in ${SECS:-60} s"; echo "wake interrupts: $(wakes)"; echo "VERDICT: FAIL (plug, 1; or nothing was plugged in)"; exit 3; }
	# the type can still change in the 3 s after the plug
	nap 4; k=$(kernel_plug)
	ok "kernel: $k (say so if it is something else)"; echo "wake interrupts: $(wakes)"
	case $k in
	headset) w=AUDIO_DEVICE_OUT_WIRED_HEADSET ;;
	headphones) w=AUDIO_DEVICE_OUT_WIRED_HEADPHONE ;;
	*) bad "the plug went away again"; verdict ;;
	esac
	if policy output | grep -q "$w"; then ok "framework: $w connected"; else bad "framework: no $w among the available outputs"; fi
	if [ $k = headset ]; then
		if policy input | grep -q AUDIO_DEVICE_IN_WIRED_HEADSET; then ok "framework: headset microphone connected"; else bad "framework: no headset microphone"; fi
	fi
	ran=1 ;;
tone)
	[ "$(kernel_plug)" != none ] || { echo "nothing in the jack"; exit 2; }
	capped; quiet; REST=1
	for side in left right both; do
		case $side in
		left) l=RX0 r=ZERO ;; right) l=ZERO r=RX1 ;; both) l=RX0 r=RX1 ;;
		esac
		to 5 tinymix "RX INT0_1 MIX1 INP0" $l > /dev/null 2>&1; to 5 tinymix "RX INT1_1 MIX1 INP0" $r > /dev/null 2>&1
		echo "beep: $side"
		to 15 doha_audiotest play -n 2 -t 700 -p 300 -a -40 > /dev/null 2>&1 & pid=$!
		sleep $TICK
		if playing "$HPH_PCM"; then ok "$side: plays on the headphones"; else bad "$side: PCM device 4 is not running"; fi
		if playing "$SPK_PCM"; then bad "$side: the speaker's device runs too"; fi
		wait $pid || bad "$side: doha_audiotest failed"
		sleep $TICK
	done
	echo "OWNER: which side did each of the three come from? Anything else than left, right, both is a FAIL"
	ran=1 ;;
mic)
	[ "$(kernel_plug)" = headset ] || { echo "no headset with a microphone in the jack"; exit 2; }
	o=/data/local/tmp/jack-mic.wav; rm -f $o $o.tmp
	echo "talk into the headset's microphone now (4 s)"
	to 15 doha_audiotest record 4 $o > $R/data/local/tmp/jack-mic.txt 2>&1 & pid=$!
	nap 2
	is "TX SMIC MUX0" SWR_MIC2; is "ADC2 MUX" INP2; is "ADC2_MIXER Switch" 1; is "ADC1_MIXER Switch" 0
	wait $pid || bad "recording failed"
	tail -4 $R/data/local/tmp/jack-mic.txt
	pk=$(sed -n 's/^record: channel [01] peak \([0-9]*\),.*/\1/p' $R/data/local/tmp/jack-mic.txt | sort -n | tail -1)
	if [ "${pk:-0}" -ge $MICMIN ]; then ok "speech level: peak $pk of 32768"; else bad "peak ${pk:-unknown} of 32768, want $MICMIN (-36 dBFS) or more"; fi
	rm -f $o $o.tmp $R/data/local/tmp/jack-mic.txt
	ran=1 ;;
buttons)
	n=$(event_node); [ -n "$n" ] || { bad "no input device"; verdict; }
	echo "press each headset button for half a second (${SECS:-20} s)"
	# one event per getevent: it doesn't flush, so killing one that runs on
	# would lose what it saw
	end=$(($(cut -d. -f1 "$R/proc/uptime") + ${SECS:-20})); k=
	while left=$((end - $(cut -d. -f1 "$R/proc/uptime"))); [ $left -gt 0 ]; do
		k="$k
$(to $left getevent -lq -c 1 "/dev/input/$n" 2>/dev/null)"
	done
	k=$(echo "$k" | awk '$2 ~ /^(KEY|BTN)_/ && $3 == "DOWN" { print $2 }' | sort | uniq -c)
	[ -n "$k" ] || { bad "no key seen"; echo "VERDICT: FAIL (buttons, 1; or nothing was pressed)"; exit 3; }
	echo "$k"
	if echo "$k" | grep -q KEY_MEDIA; then ok "the middle button (KEY_MEDIA)"; else bad "no KEY_MEDIA: wrong threshold?"; fi
	ran=1 ;;
call)
	k=$(kernel_plug); [ "$k" != none ] || { echo "nothing in the jack"; exit 2; }
	is "RX_CODEC_DMA_RX_0 Voice Mixer VoiceMMode1" 1
	is "PRI_MI2S_RX Voice Mixer VoiceMMode1" 0
	is "VoiceMMode1 Capture Mixer TX_CODEC_DMA_TX_3" 1
	if [ "$k" = headset ]; then is "ADC2_MIXER Switch" 1; is "ADC1_MIXER Switch" 0; else is "ADC1_MIXER Switch" 1; fi
	v=$(rd "HPHL Volume"); echo "call volume: HPHL Volume $v of 20 (1.5 dB steps)"
	echo "OWNER: do both sides hear each other, and is it only on the headset?"
	ran=1 ;;
unplug)
	[ "$(kernel_plug)" != none ] || { echo "nothing in the jack"; exit 2; }
	capped; quiet
	n=$((${SECS:-30})); to $((n + 10)) doha_audiotest play -n $n -t 600 -p 400 -a -40 > /dev/null 2>&1 & pid=$!
	nap 2
	if playing "$HPH_PCM"; then ok "plays on the headphones"; else bad "PCM device 4 is not running"; fi
	echo "pull the plug now"
	i=0; while [ "$(kernel_plug)" != none ] && [ $i -lt "$n" ]; do sleep $TICK; i=$((i + 1)); done
	[ "$(kernel_plug)" = none ] || { kill $pid 2>/dev/null; bad "no unplug seen"; echo "VERDICT: FAIL (unplug, 1; or it was not pulled)"; exit 3; }
	ok "kernel: unplugged"; nap 2
	if policy output | grep -q AUDIO_DEVICE_OUT_WIRED; then bad "framework still has the headphones"; else ok "framework: headphones gone"; fi
	if kill -0 $pid 2>/dev/null; then
		if playing "$SPK_PCM"; then ok "the stream went on on the speaker"; else bad "the speaker's device is not running"; fi
	else echo "NOTE the beeps had ended before, no switch tested: pull earlier"; fi
	if playing "$HPH_PCM"; then bad "PCM device 4 still runs"; else ok "PCM device 4 is closed"; fi
	kill $pid 2>/dev/null; wait $pid 2>/dev/null
	ran=1 ;;
bus)
	if grep -qE 'RUNNING|PREPARED' "$R"/proc/asound/card0/pcm*/sub*/status 2>/dev/null; then echo "something plays or records: try again when it is quiet"; exit 2; fi
	P=$R/sys/bus/platform/devices; ST=$P/a470000.soundwire/power/runtime_status
	[ -e "$P/audio-codec/power/control" ] || { bad "no audio-codec device"; verdict; }
	trap restore EXIT; trap 'exit 130' INT TERM HUP
	CTL=$P/audio-codec/power/control; CTLV=$(cat "$CTL")
	# the codec, the two buses, and their masters and devices: each waits for the
	# one below it, so one that is left out keeps the bus awake for its 3 s
	for f in "$P/audio-codec" "$P/a450000.soundwire" "$P/a470000.soundwire" "$R"/sys/bus/soundwire/devices/sdw*; do
		f=$f/power/autosuspend_delay_ms; v=$(cat "$f" 2>/dev/null) || continue
		PMSAVE="$PMSAVE${PMSAVE:+
}$v $f"; echo 100 > "$f"
	done
	# "did not start" is since 0280: the driver then resets the controller
	failed() { dmesg | grep -E 'link failed to connect|link did not start' | tail -1; }
	# a new error, not the last one gone from the log
	newerr() { now=$(failed); [ -n "$now" ] && [ "$now" != "$last" ] || return 1; last=$now; }
	asleep() {
		local i=0
		while [ $i -lt 100 ]; do read -r s < "$ST"; [ "$s" != suspended ] || return 0; sleep 0.02; i=$((i + 1)); done
		stuck=$((stuck + 1)); return 1
	}
	up() { cut -d. -f1 "$R/proc/uptime"; }
	# n0 e0 w0: woken at once; n1 e1 w1: after 0.3 s; nr er wr em: recordings
	n0=0; n1=0; e0=0; e1=0; w0=0; w1=0; nr=0; er=0; em=0; stuck=0; g=0; s=
	half=$((${SECS:-40} / 2)); end=$(($(up) + half)); last=$(failed)
	while [ "$(up)" -lt $end ]; do
		asleep || [ $stuck -lt 3 ] || break
		a=$(wakes); [ $g = 0 ] || sleep 0.3
		# on resumes the codec and both buses before it returns
		echo on > "$CTL"; b=$(wakes); echo auto > "$CTL"
		w=$((${b:-0} - ${a:-0})); e=0; if newerr; then e=1; echo "error, wake interrupts in this round: $w: $now"; fi
		if [ $g = 0 ]; then n0=$((n0 + 1)); e0=$((e0 + e)); w0=$((w0 + w)); g=1
		else n1=$((n1 + 1)); e1=$((e1 + e)); w1=$((w1 + w)); g=0; fi
	done
	echo "woken at once:     $n0 times, $e0 errors, $w0 wake interrupts"
	echo "woken after 0.3 s: $n1 times, $e1 errors, $w1 wake interrupts"
	# A stream's end is what broke the bus on p1244, wake-ups alone never did
	o=/data/local/tmp/jack-bus.wav; t=$R/data/local/tmp/jack-bus.txt; a=$(wakes); end=$(($(up) + half))
	while [ $stuck -lt 3 ]; do
		to 15 doha_audiotest record 1 $o > "$t" 2>&1 || bad "recording failed"
		pk=$(sed -n 's/^record: channel [01] peak \([0-9]*\),.*/\1/p' "$t" | sort -n | tail -1)
		nr=$((nr + 1)); [ "${pk:-0}" -gt 0 ] || em=$((em + 1))
		asleep; if newerr; then er=$((er + 1)); echo "error after recording $nr: $now"; fi
		[ "$(up)" -lt $end ] || break
	done
	b=$(wakes); rm -f $o $o.tmp "$t"
	echo "recordings:        $nr, $er with an error, $em empty, $((${b:-0} - ${a:-0})) wake interrupts"
	if [ $stuck = 0 ]; then ok "the bus went to sleep each time"; else bad "the bus stayed '$s' $stuck times"; fi
	if [ $((e0 + e1 + er)) = 0 ]; then ok "the link came up each time"; else bad "the link did not start: $e0 at once, $e1 after 0.3 s, $er at a recording"; fi
	if [ $nr != 0 ]; then if [ $em = 0 ]; then ok "the microphone works in each recording"; else bad "$em of $nr: the recording is empty"; fi; fi
	for f in "$P/audio-codec" "$P/a450000.soundwire" "$P/a470000.soundwire" "$R"/sys/bus/soundwire/devices/sdw:*; do
		if [ "$(cat "$f/power/runtime_status" 2>/dev/null)" = error ]; then bad "${f##*/} has a runtime PM error: no microphone until a reboot"; fi
	done
	ran=1 ;;
esac
verdict
