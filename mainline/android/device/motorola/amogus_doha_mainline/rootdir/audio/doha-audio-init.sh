#!/vendor/bin/sh
# doha on a mainline kernel (doha_android#189, M8a; #194): start the ADSP
# and set the sound card's mixer for AOSP's example audio HAL, which
# plays on card 0 device 1 (MultiMedia2) and records on device 0
# (MultiMedia1; primary_audio_policy_configuration.xml says why two)
# but never touches the mixer itself. Values from #155
# (docs/mainline/AUDIO.md, section 0).
#
# 1. The ADSP runs the audio services (APR: q6afe, q6asm, q6adm); the
#    card "Motorola-doha" only appears once they are up. Its remoteproc
#    tries to boot at probe, ~1 s after power-on, when its firmware
#    (/vendor/firmware, firmware_class.path) isn't mounted yet, and
#    stays offline; start it here, once.
# 2. Speaker gain cap first: the amp's protection firmware isn't loaded
#    (untried), so the gain is capped: analog 10.5 dB (as in #155) and
#    digital -6 dB (769; 0.125 dB steps, 817 = 0 dB). A full-scale
#    signal then gives about 1.5 V peak at the speaker (#155 estimate:
#    0.3 V at -20 dBFS and 0 dB digital), some 0.14 W into 8 ohm. Both
#    values are written and read back before anything reaches the amp;
#    if either write fails or reads back wrong, the speaker route stays
#    off (#194: the first version turned the route on first and carried
#    on after a failed write).
# 3. Speaker route, only after the cap holds: codec ASP1 RX -> ASP2 TX
#    (codec-to-codec link) -> CS35L41 speaker amp, and last the switch
#    that connects MultiMedia2 to primary MI2S RX. That switch is the
#    gate: without it no stream reaches the amp, so it is turned off
#    before the caps are (re)written. It is turned on only once
#    doha_spk_prot.sh has reported its final state in
#    vendor.doha.audio.spkprot_final (#366, route_gate below): setup bumps
#    vendor.doha.audio.spkprot_gen, sets spkprot to "pending" and the mixer
#    state ok, which starts `apply` (doha_spk_prot.rc); apply reports
#    "<gen>:<state>" in spkprot_final. This loop opens the route ONLY on
#    "<current gen>:ready" (the calibration written and read back on both
#    amps, then the SPK amp's PCM Source switched from the ASP written here
#    to its protection DSP, #366 backlog 1036). Every other final state
#    (nofw, nomount, nocal, badcal, calfail, routefail, stale, nocap,
#    nocard, dspon, anything unknown) keeps it off until the next
#    setup, and so does every timeout: the first version opened it on those
#    too ("amps bypassed under the gain cap"), and p1228 (#254 c20507)
#    showed calfail after an ADSP restart with the route on anyway. A phone
#    with protection not verified plays no speaker audio; the gain cap alone
#    is not the protection. If apply never runs (persist not read-only) the
#    state stays pending: GATE_TICKS loop ticks (2 s each) later the gate
#    logs an error once. The route stays off, but the gate goes on
#    waiting: at the first start after an install init formats /data
#    for about 100 s before it can start apply (p1262, #1091).
#    Apply sets the state to "running" when it starts; while running the
#    gate keeps waiting, with its own cap (GATE_RUN_TICKS, 90 ticks =
#    180 s, then it gives up with an error, route off), so a slow apply is
#    not overtaken by the 60 s "never started" cap. Setup sets mixer "busy"
#    first and "ok" last, so the rc trigger on mixer=ok fires for every
#    setup, also after a re-registration that skipped "gone" (the value
#    would stay ok and init would not fire again).
# 4. Capture: main microphone (WCD9370 ADC1, SoundWire, TX macro
#    decimator 0) -> TX_CODEC_DMA_TX_3 -> MultiMedia1 (the HAL's input).
#    Until #224 this was primary MI2S TX, which carries no microphone, so
#    apps recorded zeros. DAPM powers the path only while something
#    captures. Same values as a call sets (DohaCallAudio), so neither
#    changes the other's path; ADC1 volume 8 is also stock's. A call's
#    mute owns "TX_DEC0 Volume" (driver default 84 = 0 dB): not touched.
#    The HAL switches to the headset's microphone and back itself.
# 5. Headphones (#224): MultiMedia4 -> RX_CODEC_DMA_RX_0 -> RX macro ->
#    WCD9370, set up once; DAPM powers it only while a stream plays there.
#    Gain first, as for the speaker: the macro's digital gain is the cap,
#    64 = -20 dB (84 = 0 dB is stock's level and the kernel's limit), which
#    makes a full-scale sine about 0.1 V rms at the jack instead of 1 V.
#    vendor.doha.audio.hph_volume sets another value, up to 84, read at each
#    setup. The codec's amplifier behind it goes to 0 dB (20); the HAL lowers
#    it during a call. Only if both read back right is MultiMedia4 connected.
#    Without that the kernel's own start values stay: -40 and -30 dB.
#    A failure here doesn't touch the speaker or the mixer state below; it is
#    in vendor.doha.audio.hph = ok, off (gain not verified, no route), error
#    (a path control failed, no route), none (a kernel without the jack),
#    busy while it is being set up. vendor.doha.audio.hph_card says for which
#    card (its control node's inode): the audio HAL keeps a call off the
#    headphones unless both fit. So busy is written before hph_card, and the
#    result last.
#
# The card is found by its ALSA id (/proc/asound/Motoroladoha, a link
# to cardN; ALSA drops the '-' of the name Motorola-doha), not assumed
# to be card 0. The audio policy (CARD_0_DEV_1) and the HAL's capture
# default still need card 0, so another number is logged as an error
# (BoardConfig.mk keeps USB audio cards off slot 0).
#
# Then it stays running and sets the mixer again whenever the card is
# registered anew: an ADSP restart (crash recovery, or stop/start on its
# remoteproc) takes the card down and brings it back with default
# (silent) routing. Checked every 2 s: the card's presence and the inode
# of its control node, which ueventd creates anew with each card.
#
# State for tests: vendor.doha.audio.mixer = ok, busy (setting up), capfail (cap not set or
# not verified, speaker route off), error (another control failed),
# wrongcard (set up, but not card 0), gone (card went away), nocard
# (none yet); vendor.doha.audio.card = card number;
# vendor.doha.audio.setups = how many times the mixer was set.
# Adb-key test builds only (ro.vendor.doha.adbkey_build=1, set by
# mainline/android/build.sh with ADB_KEY; they are userdebug
# builds, but ro.debuggable is 0 on them): vendor.doha.audio.test_cap_fail=1 makes the
# digital cap write fail (it goes to a control that doesn't exist, so
# nothing is written), to test that the route stays off. It is read at
# every setup (also after an ADSP restart); restart the service to
# apply it now.
# The vendor copy: SELinux lets a vendor service run only vendor tools (#231).
TINYMIX=${DOHA_AUDIO_TINYMIX:-/vendor/bin/tinymix}
ASOUND=${DOHA_AUDIO_ASOUND:-/proc/asound}      # host selftest overrides
REMOTEPROC=${DOHA_AUDIO_REMOTEPROC:-/sys/class/remoteproc}
DEVSND=${DOHA_AUDIO_DEVSND:-/dev/snd}
CARD_ID=Motoroladoha
ANALOG_CAP=10
DIGITAL_CAP=769
HPH_DIGITAL=64
HPH_DIGITAL_MAX=84
HPH_ANALOG=20
GATE_TICKS=${DOHA_AUDIO_GATE_TICKS:-30}
GATE_RUN_TICKS=${DOHA_AUDIO_GATE_RUN_TICKS:-90}
log() { echo "doha-audio-init: $*"; }

for r in "$REMOTEPROC"/remoteproc*; do
	[ "$(cat "$r/name" 2>/dev/null)" = adsp ] || continue
	st=$(cat "$r/state")
	if [ "$st" = offline ]; then
		echo start > "$r/state" || log "starting the ADSP failed"
	fi
	log "ADSP was $st, now $(cat "$r/state")"
done

# The card's number, from /proc/asound/<id> -> cardN; empty if none.
card_number() {
	local l
	l=$(readlink "$ASOUND/$CARD_ID" 2>/dev/null) || return 1
	case $l in card[0-9]*) echo "${l#card}" ;; *) return 1 ;; esac
}

card= want_route=0 gate_wait=0 run_wait=0 gen=0
# Generation of the speaker protection state (#366). Every setup starts a
# new one (vendor.doha.audio.spkprot_gen, a small wrapping counter kept in
# the property so a restart of this script does not reuse a number);
# doha_spk_prot.sh apply reads it at its start and reports its final state
# as "<gen>:<state>" in vendor.doha.audio.spkprot_final, one atomic write.
# The route opens only on "<current gen>:ready": a ready left from before an
# ADSP restart, or written late by an apply of an older generation, never
# counts.
next_gen() {
	local g
	g=$(getprop vendor.doha.audio.spkprot_gen)
	case $g in '' | *[!0-9]*) g=0 ;; esac
	[ ${#g} -le 5 ] || g=0
	gen=$((g + 1))
}
mix() { # control value
	"$TINYMIX" -D "$card" "$1" "$2" > /dev/null || { log "failed: $1 = $2"; return 1; }
}
# Every value of the control (one per channel) must read back as $2.
verify() { # control value
	local v w
	v=$("$TINYMIX" -D "$card" -v "$1" 2>/dev/null)
	[ -n "$v" ] || { log "readback failed: $1"; return 1; }
	for w in $v; do
		[ "$w" = "$2" ] || { log "readback: $1 is $v, not $2"; return 1; }
	done
}

# Headphones, see 5 above.
setup_hph() {
	local c gain bad=0 route="RX_CODEC_DMA_RX_0 Audio Mixer MultiMedia4"
	setprop vendor.doha.audio.hph busy
	setprop vendor.doha.audio.hph_card "$ino"
	# A kernel without the jack has no headphone back end in its card.
	if ! "$TINYMIX" -D "$card" -v "RX_RX0 Digital Volume" > /dev/null 2>&1; then
		log "no headphone jack in this kernel"
		setprop vendor.doha.audio.hph none
		return
	fi
	gain=$(getprop vendor.doha.audio.hph_volume)
	case $gain in
	'') gain=$HPH_DIGITAL ;;
	*[!0-9]* | ????*) log "ignoring vendor.doha.audio.hph_volume=$gain"; gain=$HPH_DIGITAL ;;
	esac
	[ "$gain" -le "$HPH_DIGITAL_MAX" ] || {
		log "ignoring vendor.doha.audio.hph_volume=$gain, above $HPH_DIGITAL_MAX"
		gain=$HPH_DIGITAL
	}
	mix "$route" 0 || bad=1
	for c in "RX_RX0 Digital Volume" "RX_RX1 Digital Volume"; do
		mix "$c" "$gain" || bad=1
		verify "$c" "$gain" || bad=1
	done
	# Only behind a digital gain that is known.
	if [ "$bad" = 0 ]; then
		for c in "HPHL Volume" "HPHR Volume"; do
			mix "$c" "$HPH_ANALOG" || bad=1
			verify "$c" "$HPH_ANALOG" || bad=1
		done
	fi
	if [ "$bad" = 1 ]; then
		log "ERROR: headphone gain not set; headphone route left off"
		setprop vendor.doha.audio.hph off
		return
	fi
	# Stock's headphone path. HPHL/HPHR Switch are mainline's: the codec's
	# SoundWire channels.
	mix "RX HPH Mode" CLS_AB || bad=1
	# ZERO first: the driver counts every write of AIF1_PB as one more channel,
	# also when it is already set (this script restarted, or a new card: the
	# count outlives the old one).
	for c in "RX_MACRO RX0 MUX" "RX_MACRO RX1 MUX"; do
		mix "$c" ZERO || bad=1
		mix "$c" AIF1_PB || bad=1
	done
	mix "RX INT0_1 MIX1 INP0" RX0 || bad=1
	mix "RX INT1_1 MIX1 INP0" RX1 || bad=1
	mix "RX INT0 DEM MUX" CLSH_DSM_OUT || bad=1
	mix "RX INT1 DEM MUX" CLSH_DSM_OUT || bad=1
	mix "HPHL Switch" 1 || bad=1
	mix "HPHR Switch" 1 || bad=1
	mix "HPHL_RDAC Switch" 1 || bad=1
	mix "HPHR_RDAC Switch" 1 || bad=1
	[ "$bad" = 1 ] || mix "$route" 1 || bad=1
	if [ "$bad" = 1 ]; then
		log "ERROR: headphone path not set up; headphone route left off"
		setprop vendor.doha.audio.hph error
		return
	fi
	log "headphones ready, digital gain $gain"
	setprop vendor.doha.audio.hph ok
}

setup() {
	local fail=0 capfail=0 aspfail=0 digital_ctl="SPK Digital PCM Volume" state
	if [ "$(getprop ro.vendor.doha.adbkey_build)" = 1 ] &&
		[ "$(getprop vendor.doha.audio.test_cap_fail)" = 1 ]; then
		log "test: forcing the digital cap write to fail"
		digital_ctl="SPK Digital PCM Volume (forced failure)"
	fi
	# Transient value, so the later "ok" is a change and fires the apply
	# trigger even if the last state was ok (card re-registered without
	# a "gone" in between).
	setprop vendor.doha.audio.mixer busy
	# New generation before anything else: an apply of the previous one
	# that is still running or hangs can no longer open this route.
	next_gen
	setprop vendor.doha.audio.spkprot_gen "$gen"
	# Gate off first: on a fresh card it already is, on a rerun of this
	# script it may not be.
	mix "PRI_MI2S_RX Audio Mixer MultiMedia2" 0 || fail=1
	# Gain cap, then read it back
	mix "SPK Analog PCM Volume" "$ANALOG_CAP" || capfail=1
	mix "$digital_ctl" "$DIGITAL_CAP" || capfail=1
	verify "SPK Analog PCM Volume" "$ANALOG_CAP" || capfail=1
	verify "SPK Digital PCM Volume" "$DIGITAL_CAP" || capfail=1
	want_route=0 gate_wait=0 run_wait=0
	if [ "$capfail" = 0 ]; then
		log "gain cap set and verified: analog $ANALOG_CAP, digital $DIGITAL_CAP"
		mix "ASP2TX1 Input 1" ASP1RX1 || fail=1
		mix "ASP2TX2 Input 1" ASP1RX2 || fail=1
		aspfail=0
		# ASP at every setup (also after an ADSP restart, when the amp
		# may still read DSP from before): the protection DSP goes back
		# into the path only through doha_spk_prot.sh, after it has
		# written this generation's calibration (#366, backlog 1036).
		mix "SPK PCM Source" ASP || { fail=1; aspfail=1; }
		if [ "$aspfail" = 1 ]; then
			# The amp's source is not set: don't open the route (#366).
			log "ERROR: SPK PCM Source not set; speaker route left off"
		else
			# Opened by route_gate once doha_spk_prot has reported.
			want_route=1
			setprop vendor.doha.audio.spkprot pending
			log "speaker route waits for the speaker protection state"
		fi
	else
		log "ERROR: gain cap not set; speaker route left off"
		verify "PRI_MI2S_RX Audio Mixer MultiMedia2" Off ||
			log "ERROR: the speaker route is not off"
	fi
	# Capture. q6routing keeps one port per front end: the old one off first.
	mix "MultiMedia1 Mixer PRI_MI2S_TX" 0 || fail=1
	mix "TX DEC0 MUX" SWR_MIC || fail=1
	mix "TX SMIC MUX0" SWR_MIC0 || fail=1
	mix "TX_AIF1_CAP Mixer DEC0" 1 || fail=1
	mix "ADC1 Switch" 1 || fail=1
	mix "ADC1_MIXER Switch" 1 || fail=1
	mix "ADC1 Volume" 8 || fail=1
	mix "MultiMedia1 Mixer TX_CODEC_DMA_TX_3" 1 || fail=1
	setup_hph

	if [ "$capfail" = 1 ]; then
		state=capfail
	elif [ "$fail" = 1 ]; then
		state=error
	elif [ "$card" != 0 ]; then
		log "ERROR: $CARD_ID is card $card, but the audio policy (CARD_0_DEV_1) and the HAL's capture use card 0: the framework won't reach it"
		state=wrongcard
	else
		state=ok
	fi
	setups=$((setups + 1))
	setprop vendor.doha.audio.card "$card"
	setprop vendor.doha.audio.setups "$setups"
	setprop vendor.doha.audio.mixer "$state"
	log "mixer on card $card set ($state), setup $setups"
}

# Open the speaker route when the protection state of THIS generation is
# ready (see next_gen). Every other outcome keeps it off until the next
# setup: a refusal state, a timeout, an apply that never reports.
route_gate() {
	[ "$want_route" = 1 ] || return 0
	local f s
	f=$(getprop vendor.doha.audio.spkprot_final)
	case $f in
	"$gen:ready") log "speaker protection state ready (generation $gen)" ;;
	"$gen":*)
		# nofw nomount nocal badcal calfail routefail stale nocap nocard
		# dspon, or unknown:
		# protection not verified
		s=${f#*:}
		log "ERROR: speaker protection state $s, not ready: speaker route stays off"
		want_route=0
		return 0 ;;
	*)
		# No final state for this generation yet (the legacy spkprot only
		# says whether apply is running).
		s=$(getprop vendor.doha.audio.spkprot)
		if [ "$s" = running ]; then
			run_wait=$((run_wait + 1))
			[ "$run_wait" -ge "$GATE_RUN_TICKS" ] || return 0
			log "ERROR: speaker protection apply still running after $GATE_RUN_TICKS ticks; speaker route stays off"
		else
			gate_wait=$((gate_wait + 1))
			[ "$gate_wait" = "$GATE_TICKS" ] &&
				log "ERROR: no speaker protection state for generation $gen after $GATE_TICKS ticks; speaker route stays off until there is one"
			return 0
		fi
		want_route=0
		return 0 ;;
	esac
	want_route=0
	if mix "PRI_MI2S_RX Audio Mixer MultiMedia2" 1; then
		log "speaker route on"
	else
		setprop vendor.doha.audio.mixer error
	fi
}

# The card appears a few seconds after the ADSP (#155: ~3 s); its
# control node a moment after /proc/asound.
setprop vendor.doha.audio.mixer nocard
setups=0 node= waited=0
while :; do
	n=$(card_number)
	if [ -n "$n" ] && [ -e "$DEVSND/controlC$n" ]; then
		ino=$(stat -c %i "$DEVSND/controlC$n" 2>/dev/null)
		if [ "$n:$ino" != "$node" ]; then
			log "sound card $CARD_ID is card $n$([ "$setups" = 0 ] || echo ' (registered again)')"
			card=$n
			setup
			node=$n:$ino
		fi
		route_gate
		sleep 2
		continue
	fi
	if [ -n "$node" ]; then
		log "sound card gone (ADSP stopped or restarting); mixer is set again when it is back"
		setprop vendor.doha.audio.mixer gone
		node=
	fi
	waited=$((waited + 1))
	[ "$setups" = 0 ] && [ "$waited" = 60 ] && log "no sound card after 30 s; still waiting"
	[ "$setups" = 0 ] && sleep 0.5 || sleep 2
done
