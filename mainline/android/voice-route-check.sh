#!/bin/bash
# Voice-call route check for the mainline Android image (doha_android#268,
# backlog 261). Host-driven and READ-ONLY on the phone: it never places or
# answers a call and writes nothing (no tinymix set, no setprop, no svc).
# Every adb shell command goes through ro_sh, which allows only `dumpsys
# audio`, `dumpsys telecom` and `tinymix -D <card> contents`. Written at the
# desk, NOT yet run on the phone: the dumpsys parsing was checked against the
# Android 17 source (#268, backlog 715) and the selftest fixtures are
# "synthetic from source" on the structure of a real no-call dump (bugreport
# 2026-11-15); no real dump from a call has been seen yet (the
# raw dumps are saved in the log dir to fix it then). Drives only the test unit (doha_guard).
#
# Usage: voice-route-check.sh run <runname>   (logs: ~/doha/mainline/logs/<runname>/)
#        voice-route-check.sh selftest        (fake adb, no phone)
# Start a call by hand (owner), then run it during the call. Env DOHA_CARD
# (default 0) is the ALSA card of Motorola-doha.
#
# Items (PASS / FAIL / SKIP), then a VERDICT line:
#  call     `dumpsys telecom`: calls not disconnected, and ringing-only
#           (RINGING, not answered). No call (and audio mode not IN_CALL): the
#           verdict is SKIP and nothing else is checked. A dump that failed (adb
#           lost, timeout) or is not recognisable is VERDICT: ERROR, rc 2.
#           The saved telecom dump has phone numbers/handles redacted.
#  mode     `dumpsys audio` mode must be IN_CALL (RINGTONE is OK only while
#           the call is ringing)
#  device   `dumpsys audio` communication device: earpiece or speaker (NOTE
#           when speaker: speakerphone is on). Bluetooth/wired: NOTE, the
#           mixer decides.
#  voicefe  mixer 'PRI_MI2S_RX Voice Mixer VoiceMMode1' and
#           'VoiceMMode1 Capture Mixer TX_CODEC_DMA_TX_3' both On (voice
#           front end routed, as call-audio.sh / DohaCallAudio set them)
#  route    mixer 'Earpiece Switch' (CS35L41 rcv amp) and 'Speaker Switch':
#           exactly one On, and it matches the audio device. 'RCV Digital PCM
#           Volume' is printed for the log. No tinymix output: SKIP.
set -u
. "$(dirname "$0")/lib/doha-test.sh"
DOHA_SKIP=0
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }
CARD=${DOHA_CARD:-0}
case $CARD in
''|*[!0-9]*) echo "DOHA_CARD must be a number, got: $CARD" >&2; exit 2 ;;
esac

# ro_sh cmd: adb shell, but only the three read-only dumps.
ro_sh() {
	case "$*" in
	"dumpsys audio"|"dumpsys telecom"|"tinymix -D $CARD contents") ;;
	*) echo "refusing to run on the phone (voice-route-check is read-only): $*" >&2; return 99 ;;
	esac
	doha_sh "$@"
}

# mixval file name: the value column of a `tinymix contents` line (tab
# separated: ctl, type, num, name, value). Empty if the control is absent.
mixval() { awk -F'\t' -v n="$2" '$4 == n { v = $5; for (i = 6; i <= NF; i++) if ($i != "") v = v " " $i; gsub(/^ +| +$/, "", v); print v; exit }' "$1"; }
is_on() { case $1 in On|on|1|ON) return 0 ;; *) return 1 ;; esac; }

# vr_redact (stdin to stdout): phone numbers out of a telecom dump: tel:/sip:/
# sips: handles, "+31 6 ..." style numbers, and any other run of 6+ digits.
vr_redact() {
	sed -E 's/(tel|sips?):[^], ;)>"]*/\1:<redacted>/g; s/\+[0-9][0-9 ()-]{5,}[0-9]/<number>/g; s/(^|[^0-9])\(?0[0-9]{1,4}\)?([ -]+[0-9]{2,}){1,3}/\1<number>/g; s/[0-9]{6,}/<number>/g'
}
# vr_error dir msg: ERROR verdict (the caller then returns 2)
vr_error() {
	echo "ERROR $2"
	echo "VERDICT: ERROR ($2)" | tee "$1/verdict.txt"
}
VR_T=
trap 'rm -rf "${VR_T:-}"' EXIT
trap 'exit 130' INT TERM HUP

vr_run() {
	local run=$1 L au tc mx mode calls live ringing dev route act="" rx tx ear spk rcv exp cst arc trc mrc raw
	doha_guard || return 2
	L=$(doha_logdir "$run") || return 2
	au=$L/dumpsys-audio.txt tc=$L/dumpsys-telecom.txt mx=$L/tinymix-contents.txt
	# the raw telecom dump (phone numbers) lives only in a private temp dir;
	# the log dir gets the redacted copy
	VR_T=$(mktemp -d) || return 2
	raw=$VR_T/telecom
	ro_sh dumpsys audio > "$au" 2>&1; arc=$?
	ro_sh dumpsys telecom > "$raw" 2>&1; trc=$?
	ro_sh tinymix -D "$CARD" contents > "$mx" 2>&1; mrc=$?
	vr_redact < "$raw" > "$tc"; rm -rf "$VR_T"; VR_T=
	# a dump that failed (adb lost, timeout, error text) or does not look like
	# the dump is an ERROR, never "no call" and never a PASS on zero calls
	if [ "$arc" != 0 ] || [ "$trc" != 0 ]; then
		vr_error "$L" "dumpsys read failed (audio rc=$arc, telecom rc=$trc; adb lost or timed out?), see $au $tc"; return 2
	fi
	if ! grep -qE 'Audio mode:|Actual mode = ' "$au"; then
		vr_error "$L" "dumpsys audio not recognised (no 'Audio mode:' section), see $au"; return 2
	fi
	if ! grep -qE '^[[:space:]]*mCalls:' "$tc"; then
		vr_error "$L" "dumpsys telecom not recognised (no 'mCalls:' line), see $tc"; return 2
	fi
	# audio mode: AudioService.dump() prints mModeLogger history before the
	# "- Actual mode = MODE_x" line, so anchor on that; only if it is absent
	# fall back to the first line that names a MODE_* constant next to "mode"
	mode=$(grep -E -- '^[[:space:]]*- Actual mode = ' "$au" | grep -oE 'MODE_[A-Z_]+' | head -1)
	[ -n "$mode" ] || mode=$(grep -iE 'mode' "$au" | grep -oE 'MODE_(IN_CALL|IN_COMMUNICATION|CALL_SCREENING|CALL_REDIRECT|COMM_REDIRECT|RINGTONE|NORMAL)' | head -1)
	mode=${mode#MODE_}
	# calls: only the lines nested deeper than CallsManager.dump()'s "mCalls:"
	# heading (indented; the scan ends at the first line no deeper than it,
	# i.e. "mCallAudioManager:"). CallAudioManager prints only call ids under
	# All/Ringing calls, but the full Call.toString() under "Foreground call:"
	# (Call.toString(): "[Call id=TC@1, state=ACTIVE, ..."). The same call is
	# printed again under "Foreground call:", which would count it twice. Disconnected/aborted/disconnecting calls are not live calls.
	cst=$(awk '{ ind = match($0, /[^[:space:]]/) - 1 } !on && $0 ~ /^[[:space:]]*mCalls: *$/ { on = 1; hi = ind; next } on && ind <= hi { on = 0 } on && match($0, /\[Call id=[^,]*, state=[A-Z_]+/) { s = substr($0, RSTART, RLENGTH); sub(/.*state=/, "", s); print s }' "$tc" | grep -vE '^(DISCONNECTED|ABORTED|DISCONNECTING)$')
	calls=$(printf '%s\n' "$cst" | grep -c .)
	ringing=$(printf '%s\n' "$cst" | grep -cE '^(RINGING|SIMULATED_RINGING)$')
	live=$(printf '%s\n' "$cst" | grep -cE '^(ACTIVE|ON_HOLD)$')
	echo "audio mode: ${mode:-unknown}; telecom calls: $calls (ringing: $ringing)"
	if [ "$calls" = 0 ] && [ "${mode:-}" != IN_CALL ]; then
		doha_skip "call: no call in dumpsys telecom and audio mode is ${mode:-unknown}; start a call by hand first"
		echo "VERDICT: SKIP (no call active)" | tee "$L/verdict.txt"
		doha_summary "voice-route-check"; local rc=$?
		echo "skipped: $DOHA_SKIP"; return $rc
	fi
	if [ "$calls" -gt 0 ] && [ "$ringing" = "$calls" ]; then
		doha_skip "call: only ringing (not answered), audio mode ${mode:-unknown}"
		echo "VERDICT: SKIP (call ringing, not answered)" | tee "$L/verdict.txt"
		doha_summary "voice-route-check"; local rc=$?
		echo "skipped: $DOHA_SKIP"; return $rc
	fi
	if [ "$calls" -gt 0 ] && [ "$live" = 0 ] && [ "${mode:-}" != IN_CALL ]; then
		echo "NOTE: call not yet active (dialing or connecting; only ACTIVE/ON_HOLD count as in a call)"
		doha_skip "call: not yet active ($calls call(s), none ACTIVE or ON_HOLD), audio mode ${mode:-unknown}"
		echo "VERDICT: SKIP (call not yet active)" | tee "$L/verdict.txt"
		doha_summary "voice-route-check"; local rc=$?
		echo "skipped: $DOHA_SKIP"; return $rc
	fi
	# the mixer dump is only needed from here on: it must have been read fine
	if [ "$mrc" != 0 ]; then
		vr_error "$L" "tinymix read failed (rc=$mrc), see $mx"; return 2
	fi
	if [ -s "$mx" ] && ! grep -q "$(printf '\t')" "$mx"; then
		vr_error "$L" "tinymix output not recognised (no control table), see $mx"; return 2
	fi
	if [ "$calls" = 0 ]; then
		vr_error "$L" "audio mode is IN_CALL but no call was parsed from dumpsys telecom (format changed?), see $tc"; return 2
	fi
	doha_pass "call: $calls call(s) in dumpsys telecom"
	# mode
	if [ "${mode:-}" = IN_CALL ]; then doha_pass "mode: IN_CALL"
	else doha_fail "mode: audio mode is '${mode:-unknown}' with a call active, want IN_CALL"; fi
	# communication device
	# prefer AudioDeviceBroker's "Active communication device" line; the
	# Computed/Applied/preferred lines can be stale history
	dev=$(grep -iE 'active communication device' "$au" | head -1 | tr '[:upper:]' '[:lower:]')
	[ -n "$dev" ] || dev=$(grep -iE 'communication device|commDevice|preferred device for (communication|phone)' "$au" | head -3 | tr '[:upper:]' '[:lower:]')
	case $dev in
	*earpiece*) act=earpiece ;;
	*speaker*) act=speaker ;;
	*bluetooth*|*headset*|*headphone*|*usb*|*sco*) act=other ;;
	esac
	case $act in
	earpiece) doha_pass "device: communication device is the earpiece" ;;
	speaker) doha_pass "device: communication device is the speaker"; echo "NOTE: speakerphone is on" ;;
	other) doha_pass "device: communication device is not the built-in earpiece/speaker"; echo "NOTE: headset or Bluetooth route; the mixer check below does not apply" ;;
	*) doha_skip "device: no communication device line in dumpsys audio (see $au)" ;;
	esac
	# voice front end and amp routing from the mixer
	if ! grep -q "$(printf '\t')" "$mx"; then
		doha_skip "voicefe/route: no tinymix contents (not root, or tinymix missing): see $mx"
		route=none
	else
		rx=$(mixval "$mx" 'PRI_MI2S_RX Voice Mixer VoiceMMode1'); tx=$(mixval "$mx" 'VoiceMMode1 Capture Mixer TX_CODEC_DMA_TX_3')
		if is_on "$rx" && is_on "$tx"; then doha_pass "voicefe: RX '$rx', TX '$tx'"
		else doha_fail "voicefe: PRI_MI2S_RX Voice Mixer VoiceMMode1='${rx:-absent}', VoiceMMode1 Capture Mixer TX_CODEC_DMA_TX_3='${tx:-absent}', want both On"; fi
		ear=$(mixval "$mx" 'Earpiece Switch'); spk=$(mixval "$mx" 'Speaker Switch'); rcv=$(mixval "$mx" 'RCV Digital PCM Volume')
		echo "mixer: Earpiece Switch=${ear:-absent} Speaker Switch=${spk:-absent} RCV Digital PCM Volume=${rcv:-absent}"
		if [ -z "$ear" ] || [ -z "$spk" ]; then
			doha_fail "route: Earpiece Switch or Speaker Switch missing from the mixer"; route=missing
		elif is_on "$ear" && ! is_on "$spk"; then route=earpiece
		elif is_on "$spk" && ! is_on "$ear"; then route=speaker
		elif is_on "$ear"; then route=both
		else route=none
		fi
		case $route in
		earpiece|speaker)
			exp=${act:-$route}
			if [ "$exp" = other ] || [ "$exp" = "$route" ]; then doha_pass "route: mixer sends the call to the $route"
			else doha_fail "route: audio says $act but the mixer is on the $route"; fi ;;
		both) doha_fail "route: Earpiece Switch and Speaker Switch are both On" ;;
		none) doha_fail "route: neither Earpiece Switch nor Speaker Switch is On: no sound from the phone" ;;
		esac
	fi
	echo "VERDICT: call active; mode ${mode:-unknown}; device ${act:-unknown}; mixer route $route" | tee "$L/verdict.txt"
	doha_summary "voice-route-check"; local rc=$?
	echo "skipped: $DOHA_SKIP"; return $rc
}

# ---- selftest ---------------------------------------------------------------
# Fake adb driven by state files in dir: serial, gone (no device), audio,
# telecom, mixer (tinymix contents). Every call is logged to dir/log.
vr_fake() {
	local d=$1; mkdir -p "$d/bin"; echo TESTUNIT01 > "$d/serial"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in
devices) printf 'List of devices attached\r\n'; [ -e "$d/gone" ] || printf '%s\tdevice\r\n' "$(cat "$d/serial")"; printf '\r\n'; exit 0 ;;
get-state) [ -e "$d/gone" ] && exit 1; echo device; exit 0 ;; shell) shift ;; *) exit 0 ;; esac
[ -e "$d/dead" ] && { echo "error: device offline"; exit 1; }
rd() { [ -e "$d/fail_$1" ] && { echo "error: closed"; exit 1; }; [ -e "$d/$1" ] && cat "$d/$1"; }
case "$*" in
"dumpsys audio") rd audio ;;
"dumpsys telecom") rd telecom ;;
"tinymix -D 0 contents") rd mixer ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
# vr_scene dir name
vr_scene() {
	local d=$1 mode=NORMAL dev=speaker st="" ear=Off spk=On rx=On
	rm -f "$d/audio" "$d/telecom" "$d/mixer" "$d/gone" "$d/dead" "$d"/fail_*
	case $2 in
	earpiece) mode=MODE_IN_CALL dev=earpiece st=ACTIVE ear=On spk=Off ;;
	speaker) mode=MODE_IN_CALL dev=speaker st=ACTIVE ear=Off spk=On ;;
	normal) mode=MODE_NORMAL dev=speaker st=ACTIVE ear=Off spk=On rx=Off ;;
	nocall) mode=MODE_NORMAL ;;
	ringing) mode=MODE_RINGTONE st=RINGING ;;
	stalemode) mode=MODE_IN_CALL dev=earpiece st=ACTIVE ear=On spk=Off ;;
	staledev) mode=MODE_IN_CALL dev=speaker st=ACTIVE ear=Off spk=On ;;
	dialing) mode=MODE_NORMAL st=DIALING ;;
	badroute) mode=MODE_IN_CALL dev=earpiece st=ACTIVE ear=Off spk=On ;;
	noroute) mode=MODE_IN_CALL dev=earpiece st=ACTIVE ear=Off spk=Off ;;
	nofe) mode=MODE_IN_CALL dev=earpiece st=ACTIVE ear=On spk=Off rx=Off ;;
	esac
	printf 'Audio mode:\n  mode=%s\nActive communication device: AudioDeviceAttributes: role:output type:%s addr:\n' "$mode" "$dev" > "$d/audio"
	# stale history that the parser must skip (printed before the real lines)
	[ "$2" = stalemode ] && { printf '  requested mode=MODE_NORMAL pid:1 req:x\n'; cat "$d/audio"; printf -- '- Actual mode = MODE_IN_CALL\n'; } > "$d/a2" && mv "$d/a2" "$d/audio"
	[ "$2" = staledev ] && { printf 'Computed preferred device for communication: type:earpiece\n'; cat "$d/audio"; } > "$d/a2" && mv "$d/a2" "$d/audio"
	{ echo 'mCalls: '; [ -n "$st" ] && printf '  [Call id=TC@1, state=%s, tpac=null, voip=false]\n' "$st"
	  echo '  [Call id=TC@0, state=DISCONNECTED, tpac=null, voip=false]'; } > "$d/telecom"
	printf 'Number of controls: 5\nctl\ttype\tnum\tname\tvalue\n'"\
1\tBOOL\t1\tPRI_MI2S_RX Voice Mixer VoiceMMode1\t%s\n\
2\tBOOL\t1\tVoiceMMode1 Capture Mixer TX_CODEC_DMA_TX_3\t%s\n\
3\tBOOL\t1\tEarpiece Switch\t%s\n\
4\tBOOL\t1\tSpeaker Switch\t%s\n\
5\tINT\t1\tRCV Digital PCM Volume\t769 (dsrange 0->1023)\n" "$rx" "$rx" "$ear" "$spk" > "$d/mixer"
	[ "$2" = gone ] && touch "$d/gone"
}
# vr_src dir audiofix telecomfix mixscene: dumps copied from the
# "synthetic from source" fixtures (strings from the Android 17 source), mixer
# from the named vr_scene
VR_FIX=$(dirname "$0")/tests/fixtures/voice-route
vr_src() {
	vr_scene "$1" "$4"
	cp "$VR_FIX/audio-$2.txt" "$1/audio"; cp "$VR_FIX/telecom-$3.txt" "$1/telecom"
}
vr_selftest() {
	local t r rc c oldpath=$PATH out; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0; vr_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_LOGS=$t/logs; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	go() { : > "$t/log"; out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0; vr_run "$1" 2>&1; echo "rc=$?" ); }
	has() { echo "$out" | grep -qE -- "$1"; }
	vr_scene "$t" earpiece; go s-ear
	has '^VERDICT: call active; mode IN_CALL; device earpiece; mixer route earpiece' && has 'PASS route: mixer sends the call to the earpiece' && has 'PASS voicefe' && has 'voice-route-check: 5 passed, 0 failed' && has 'rc=0' && r=ok || r=no; doha_expect call_on_earpiece_passes "$r" ok
	vr_scene "$t" speaker; go s-spk
	has '^NOTE: speakerphone is on' && has 'PASS route: mixer sends the call to the speaker' && has 'rc=0' && r=ok || r=no; doha_expect call_on_speaker_passes_with_note "$r" ok
	vr_scene "$t" stalemode; go s-stalemode
	has 'PASS mode: IN_CALL' && has 'audio mode: IN_CALL' && has 'rc=0' && r=ok || r=no; doha_expect stale_mode_history_ignored "$r" ok
	vr_scene "$t" staledev; go s-staledev
	has 'PASS device: communication device is the speaker' && has 'rc=0' && r=ok || r=no; doha_expect active_device_beats_stale_line "$r" ok
	vr_scene "$t" dialing; go s-dialing
	has '^NOTE: call not yet active' && has '^SKIP call: not yet active' && has '^VERDICT: SKIP \(call not yet active' && has 'rc=0' && ! has 'FAIL' && r=ok || r=no; doha_expect dialing_skips "$r" ok
	vr_scene "$t" normal; go s-normal
	has "FAIL mode: audio mode is 'NORMAL'" && has 'FAIL voicefe' && has 'rc=1' && r=ok || r=no; doha_expect call_with_mode_normal_fails "$r" ok
	vr_scene "$t" nocall; go s-nocall
	has '^SKIP call: no call' && has '^VERDICT: SKIP' && has 'rc=0' && ! has 'FAIL' && r=ok || r=no; doha_expect no_call_skips "$r" ok
	vr_scene "$t" ringing; go s-ring
	has '^VERDICT: SKIP \(call ringing' && has 'rc=0' && r=ok || r=no; doha_expect ringing_skips "$r" ok
	vr_scene "$t" badroute; go s-bad
	has 'FAIL route: audio says earpiece but the mixer is on the speaker' && has 'rc=1' && r=ok || r=no; doha_expect route_mismatch_fails "$r" ok
	vr_scene "$t" noroute; go s-none
	has 'FAIL route: neither Earpiece Switch nor Speaker Switch' && has 'rc=1' && r=ok || r=no; doha_expect no_amp_route_fails "$r" ok
	vr_scene "$t" nofe; go s-nofe
	has 'FAIL voicefe' && has 'rc=1' && r=ok || r=no; doha_expect voice_fe_off_fails "$r" ok
	vr_scene "$t" earpiece; : > "$t/mixer"; go s-nomix
	has 'SKIP voicefe/route: no tinymix contents' && has 'PASS mode: IN_CALL' && has 'rc=0' && r=ok || r=no; doha_expect no_tinymix_skips_mixer "$r" ok
	vr_scene "$t" earpiece; touch "$t/gone"; go s-gone
	has 'refusing: test unit TESTUNIT01 is not attached' && has 'rc=2' && r=ok || r=no; doha_expect adb_gone_refuses "$r" ok
	! grep -qE 'shell' "$t/log" && r=ok || r=no; doha_expect adb_gone_runs_no_shell "$r" ok
	# fixtures built from the Android 17 dump formats (synthetic from source)
	vr_src "$t" incall-earpiece active earpiece; go src-ear
	has '^audio mode: IN_CALL; telecom calls: 1 \(ringing: 0\)' && has 'PASS device: communication device is the earpiece' && has '^VERDICT: call active; mode IN_CALL; device earpiece; mixer route earpiece' && has 'rc=0' && r=ok || r=no; doha_expect src_incall_earpiece "$r" ok
	vr_src "$t" incall-speaker active speaker; go src-spk
	has '^audio mode: IN_CALL; telecom calls: 1 ' && has '^NOTE: speakerphone is on' && has 'PASS route: mixer sends the call to the speaker' && has 'rc=0' && r=ok || r=no; doha_expect src_incall_speaker "$r" ok
	vr_src "$t" ringtone ringing speaker; go src-ring
	has '^audio mode: RINGTONE; telecom calls: 1 \(ringing: 1\)' && has '^VERDICT: SKIP \(call ringing' && has 'rc=0' && r=ok || r=no; doha_expect src_ringtone_ringing_skips "$r" ok
	vr_src "$t" nocall none speaker; go src-none
	has '^audio mode: NORMAL; telecom calls: 0 ' && has '^VERDICT: SKIP \(no call active' && has 'rc=0' && ! has 'FAIL' && r=ok || r=no; doha_expect src_no_call_skips "$r" ok
	vr_src "$t" incall-earpiece active earpiece; go src-fg
	grep -c 'Call id=TC@1' "$t/telecom" | grep -qx 2 && has '^audio mode: IN_CALL; telecom calls: 1 \(ringing: 0\)' && r=ok || r=no; doha_expect foreground_repeat_not_double_counted "$r" ok
	vr_src "$t" nocall empty speaker; go src-empty
	has '^audio mode: NORMAL; telecom calls: 0 ' && has '^VERDICT: SKIP \(no call active' && has 'rc=0' && ! has 'FAIL' && r=ok || r=no; doha_expect empty_mcalls_skips "$r" ok
	# failed or unrecognised dumps and adb lost mid-run: ERROR, rc 2, never PASS or SKIP
	vr_scene "$t" earpiece; touch "$t/fail_telecom"; go s-failtel
	has '^VERDICT: ERROR' && has 'rc=2' && ! has 'PASS' && ! has '0 call' && ! has 'VERDICT: SKIP' && r=ok || r=no; doha_expect failed_telecom_dump_with_incall_is_error "$r" ok
	vr_scene "$t" earpiece; touch "$t/fail_audio"; go s-failaud
	has '^VERDICT: ERROR' && has 'rc=2' && ! has 'PASS' && r=ok || r=no; doha_expect failed_audio_dump_is_error "$r" ok
	vr_scene "$t" earpiece; echo 'something else' > "$t/telecom"; go s-badtel
	has '^VERDICT: ERROR \(dumpsys telecom not recognised' && has 'rc=2' && ! has 'PASS' && r=ok || r=no; doha_expect unrecognised_telecom_is_error "$r" ok
	vr_scene "$t" earpiece; echo 'something else' > "$t/audio"; go s-badaud
	has '^VERDICT: ERROR \(dumpsys audio not recognised' && has 'rc=2' && r=ok || r=no; doha_expect unrecognised_audio_is_error "$r" ok
	vr_scene "$t" earpiece; echo 'mCalls: ' > "$t/telecom"; go s-nocallparsed
	has '^VERDICT: ERROR \(audio mode is IN_CALL but no call' && has 'rc=2' && ! has 'PASS call' && r=ok || r=no; doha_expect incall_but_zero_calls_is_error "$r" ok
	vr_scene "$t" earpiece; touch "$t/fail_mixer"; go s-failmix
	has '^VERDICT: ERROR \(tinymix read failed' && has 'rc=2' && r=ok || r=no; doha_expect failed_tinymix_is_error "$r" ok
	vr_scene "$t" earpiece; echo 'tinymix: oops' > "$t/mixer"; go s-badmix
	has '^VERDICT: ERROR \(tinymix output not recognised' && has 'rc=2' && r=ok || r=no; doha_expect unrecognised_tinymix_is_error "$r" ok
	vr_scene "$t" nocall; touch "$t/dead"; go s-drop
	has '^VERDICT: ERROR' && has 'rc=2' && ! has 'SKIP' && r=ok || r=no; doha_expect adb_drop_after_guard_is_error_not_skip "$r" ok
	vr_scene "$t" nocall; go s-ok-skip
	has '^VERDICT: SKIP \(no call active' && has 'rc=0' && r=ok || r=no; doha_expect good_dumps_no_call_still_skip "$r" ok
	# phone numbers: redacted in the saved telecom dump, raw dump left nowhere
	vr_scene "$t" earpiece; printf '  Call TC@1 handle=tel:+31612345678 other=sip:bob@x.nl +31 6 1234 5678 id 0612345678 n2 06 1234 5678 n3 06-1234-5678 n4 (061) 234-5678 ok 12345\n' >> "$t/telecom"; go s-redact
	has 'rc=0' && ! grep -qE '[0-9]{6}|tel:\+|sip:bob|1234 5678|06-1234|234-5678' "$t/logs/s-redact/dumpsys-telecom.txt" && grep -q 'tel:<redacted>' "$t/logs/s-redact/dumpsys-telecom.txt" && grep -q 'ok 12345' "$t/logs/s-redact/dumpsys-telecom.txt" && r=ok || r=no; doha_expect telecom_dump_numbers_redacted "$r" ok
	vr_scene "$t" earpiece; touch "$t/fail_telecom"; go s-redact-err
	! grep -qE '[0-9]{6}' "$t/logs/s-redact-err/dumpsys-telecom.txt" && r=ok || r=no; doha_expect failed_dump_log_has_no_digits_run "$r" ok
	# read-only: only the three dumps ever reach the phone
	: > "$t/log"; for s in earpiece speaker normal nocall badroute; do vr_scene "$t" $s; ( vr_run ro-$s ) > /dev/null 2>&1; done
	grep -E 'shell' "$t/log" | grep -vE 'shell (dumpsys audio|dumpsys telecom|tinymix -D 0 contents)$' | grep -q . && r=wrote || r='read only'; doha_expect only_three_dumps "$r" 'read only'
	# the guard itself
	for c in "tinymix -D 0 'Speaker Switch' 1" "tinymix -D 0 -v 'Speaker Switch'" "setprop a b" "svc data enable" "dumpsys audio set-mode 2" "input keyevent 5"; do
		: > "$t/log"; ro_sh "$c" > /dev/null 2>&1; rc=$?
		[ "$rc" = 99 ] && ! grep -q shell "$t/log" && r=ok || r=no; doha_expect "refuses: $c" "$r" ok
	done
	PATH=$oldpath
	for c in '1;reboot' 'x' '-1'; do
		out=$(DOHA_CARD=$c bash "$0" run x 2>&1); rc=$?; [ "$rc" = 2 ] && case $out in *'DOHA_CARD must be a number'*) true ;; *) false ;; esac && r=ok || r=no; doha_expect "bad DOHA_CARD '$c' exits 2" "$r" ok
	done
	doha_refusal_case voice-route-check.sh "$0" run selftestrun
	rm -rf "$t"; doha_summary "voice-route-check.sh selftest"
}

case ${1:-} in
selftest) vr_selftest; exit $? ;;
run) [ -n "${2:-}" ] || { echo "usage: $0 run <runname>" >&2; exit 2; }; vr_run "$2"; exit $? ;;
*) echo "usage: $0 run <runname> | selftest (start the call by hand; this script never does)" >&2; exit 2 ;;
esac
