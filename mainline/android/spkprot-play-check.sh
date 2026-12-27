#!/bin/bash
# Speaker-protection playback check for #366. Host script, talks to the
# phone with adb. Desk-written.
#
#   spkprot-play-check.sh [check]  read-only preflight (default)
#   spkprot-play-check.sh go       preflight, then ONE 1 s tone at a few % volume
#   spkprot-play-check.sh selftest fake-adb host test, touches no phone, no sound
#
# Owner rule (2026-12-15): no loud sounds from the phone, speaker tests only
# at a few % volume, short. The script itself enforces that (stream volume 1,
# one audible 1 s tone at -40 dBFS, nothing louder than -30 dBFS, volume restored on
# exit); it does not need the owner to be present. The owner does not write
# in the mainline tickets, so the go-ahead is the orchestrator's own decision
# (skill "Stop and ask the owner"). `go` therefore refuses unless a one-shot
# GO token exists: the orchestrator, once it has decided that a tone is
# wanted (the protection state, the reason and the build under test are
# written in a #366 comment first), runs
#   date +%F > $HOME/doha/mainline/spkprot-go-token
# (first line: today's date YYYY-MM-DD; fixed path, no env override; only
# `selftest` sets its own token inside its subshells). `go` deletes it once the
# preflight has passed (one token, one tone; a refused preflight keeps it), so every tone needs a fresh decision.
#
# Preflight: serial is the test unit <test-unit> (<himax-unit>, the borrowed
# daily-use phone, is refused); adb root; vendor.doha.audio.spkprot_final=<spkprot_gen>:ready;
# the protection is read LIVE with tinymix, in the preflight and again right
# before the tone (a property or dmesg line can be stale after an ADSP
# restart): vendor.doha.audio.mixer=ok, per amp Digital PCM Volume <= 769
# (SPK) / 817 (RCV, #982), Analog PCM Volume <= 10 (SPK) / 4 (RCV), PCM Source = DSP (SPK: the
# protection DSP in the playback path, #366 backlog 1036) / ASP (RCV), DSP1 Preload
# Switch = On/1; a missing or wrong control refuses. CSPL_ERRORNO is only
# readable while a stream is open (before that tinymix prints "Failed to
# mixer_ctl_get_array"): INFO in the preflight, read again during the tone,
# where a non-zero value is a FAIL;
# dmesg has doha-spk-prot "calibration written and verified for both amps"
# and SPK and RCV "written and read back" lines with CAL_STATUS 1 and
# CAL_CHECKSUM = CAL_R + 1 (as in #366 comment 14591); music stream (3)
# volume readable.
# Microphone verdict (go): two `doha_audiotest record 4` captures through the
# framework mic path (DC bias since kernel patch 0122, removed per window): first
# a route-off control (music volume 0, same play command, silent), then the real
# one at volume 1. The verdict is a 1 kHz Goertzel test against the pre-tone
# floor, the +-200 Hz bins and the control (details above mic_verdict), not an
# rms comparison. "Not heard" is INCONCLUSIVE (exit 4), not FAIL: the allowed quiet
# beep may be below the mic's noise (p1230); so are a bad or misaligned capture
# and a tone also present in the route-off control. The dmesg/logcat checks stay separate.
# Sound (go): the music stream is set to 1 (the minimum non-zero step),
# `doha_audiotest play -n 1 -t 1000 -a $SPKPROT_DBFS` plays ONE beep of
# 1 kHz, 1000 ms (default -40 dBFS, doha_audiotest's default is -20; values
# above -30 are refused), no loop. The previous volume is restored by a
# trap on EXIT/INT/TERM/HUP (signals are ignored while it runs, so it always
# completes; every adb call has timeout -k 2). Afterwards dmesg and logcat since the start are
# checked for doha-spk-prot / q6 / amp (cs35l41) errors and new avc lines;
# the firmware's CSPL_TEMPERATURE mixer control (SPK and RCV, raw 4 bytes,
# unit unknown) is read and printed; no hwmon or register exists
# (docs/mainline/AUDIO.md, "Is the amp temperature readable?").
# Env: ADB, ANDROID_SERIAL, SPKPROT_DBFS (the -30 dBFS ceiling stays).
set -u
ADB=${ADB:-adb}
TMO=20  # seconds per adb call (selftest sets a short one in its subshells)
# fixed: no env override, so a real run always asks for the owner's token
TOKEN=$HOME/doha/mainline/spkprot-go-token
OKSERIAL=TESTUNIT01
BADSERIAL=HIMAXUNIT1
DBFS=${SPKPROT_DBFS:--40}
TONE=/system_ext/bin/doha_audiotest
CAPW=/data/local/tmp/spkprot-cap.wav
CTRLW=/data/local/tmp/spkprot-ctrl.wav
fails=0 inconc=0
say() { printf '%s\n' "$*"; }
ok() { say "PASS  $*"; }
bad() { say "FAIL  $*"; fails=$((fails+1)); }
inconclusive() { say "INCONCLUSIVE  $*"; inconc=$((inconc+1)); }
adbt() { timeout -k 2 "$TMO" "$ADB" "$@"; }
A() { adbt shell "$@" 2>/dev/null | tr -d '\r'; }
getvol() { A 'cmd audio get-stream-volume 3' | sed -n 's/.*-> *\([0-9][0-9]*\).*/\1/p' | head -1; }

# Read a control the way this phone's tinymix does: it has no `get`
# subcommand, `-v NAME` prints the bare value (switches as On/Off, enums as
# the selected name), and a control that is not readable yet prints
# "Failed to mixer_ctl_get_array". A "NAME: " prefix is stripped in case a
# tinymix prints one. Values come back one line per output line.
tmv() { A "tinymix -D 0 -v '$1'" | sed -e 's/^[^:]*: *//' -e 's/ *$//'; }
# true if a tinymix read produced no value (empty or an error message)
tm_unreadable() { [ -z "$1" ] || printf '%s' "$1" | grep -qiE 'fail|error|invalid|not permitted|no such'; }

# Run state of the protection DSPs, from cs_dsp's debugfs ("running" is the
# flag cs_dsp_coeff_read_ctrl tests; "booted" only means the firmware is
# loaded, which the DSP1 Preload Switch alone gives). Prints "path Y|N" lines,
# nothing if debugfs or the files are missing. Mounting debugfs is the only write.
dsp_run_state() {
	A 'mount | grep -q " /sys/kernel/debug " || mount -t debugfs debugfs /sys/kernel/debug; for f in $(find /sys/kernel/debug -path "*cs35l41*/DSP1/running" 2>/dev/null); do echo "$f $(cat $f)"; done'
}
# A CSPL_* control that cannot be read WHILE the tone plays. The control is
# volatile, so cs_dsp returns -EPERM unless the DSP runs (cs_dsp.c
# cs_dsp_coeff_read_ctrl). The DSP is started by the DSP1 DAPM widget of
# cs35l41.c (cs35l41_dsp_audio_ev, POST_PMU), which only powers up when it
# has an active sink: PCM Source = DSP, or an ASP TX source set to DSPTX. With
# PCM Source = ASP (our fail-safe route) it never runs, so this is expected,
# not a read through a wrong card; it also means the protection firmware is
# NOT running during playback. Running but unreadable would be a real bug.
# Each amp has its own DSP: judge it by its own line (SPK is at I2C 0x41, RCV,
# the earpiece, at 0x40). RCV stays on ASP by design, so its DSP not running
# is what we want to see (p1246: SPK Y, RCV N was called a FAIL).
dsp_unreadable() { # amp tinymix-output
	local st a=0041; [ "$1" = RCV ] && a=0040
	st=$(dsp_run_state | grep -- "-$a/" | tr '\n' ' ')
	case $1$st in
	RCV*" N"*) say "INFO  live: RCV protection DSP not running while the tone played, as intended: the earpiece amp stays on ASP ($st)"; return ;;
	esac
	case $st in
	*" Y"*) bad "live: $1 CSPL_ERRORNO unreadable while the tone played although cs_dsp reports running ($st): $2" ;;
	*" N"*) inconclusive "live: $1 CSPL_ERRORNO unreadable while the tone played: the protection DSP is not running ($st), so cs_dsp returns -EPERM. Expected with PCM Source = ASP (the DSP1 DAPM widget has no active sink); the firmware is loaded but does not run during playback, so no protection check was possible (#366)" ;;
	*) inconclusive "live: $1 CSPL_ERRORNO unreadable while the tone played ($2) and the DSP run state could not be read (no cs35l41 DSP1/running in debugfs)" ;;
	esac
}

# CSPL_ERRORNO of one amp: unreadable = INFO (cs_dsp refuses before a stream
# is open), readable 0 = PASS, readable non-zero = FAIL.
errno_check() { # amp when
	local v w good=0
	v=$(tmv "$1 DSP1 Protection cd CSPL_ERRORNO" | head -1)
	if tm_unreadable "$v"; then
		case $2 in
		"while the tone"*) dsp_unreadable "$1" "$v" ;;
		*) say "INFO  live: $1 CSPL_ERRORNO not readable $2 (${v:-no output}); re-read while the tone plays" ;;
		esac
		return 0
	fi
	for w in $v; do case $w in 0|00|0x0|0x00) good=1 ;; *) good=0; break ;; esac; done
	if [ "$good" = 1 ]; then ok "live: $1 CSPL_ERRORNO = 0 ($2)"; else bad "live: '$1 CSPL_ERRORNO' reads '$v' $2 (want 0)"; fi
}

# Live state of the protection, read now (not the boot-time property/dmesg).
# Every control must exist and read right, else bad().
live_protection() {
	local p k v w cap good n
	v=$(A getprop vendor.doha.audio.mixer)
	if [ "$v" = ok ]; then ok "vendor.doha.audio.mixer=ok"; else bad "vendor.doha.audio.mixer='${v:-unset}' (want ok)"; fi
	for p in SPK RCV; do
		for k in "Digital $([ $p = SPK ] && echo 769 || echo 817)" "Analog $([ $p = SPK ] && echo 10 || echo 4)"; do
			cap=${k#* }; n="$p ${k% *} PCM Volume"
			v=$(tmv "$n"); good=0
			for w in $v; do
				case $w in ''|*[!0-9]*) good=0; break ;; esac
				if [ "$w" -le "$cap" ]; then good=1; else good=0; break; fi
			done
			if [ "$good" = 1 ]; then ok "live: $n = $(printf '%s' "$v" | tr '\n' ' ')(cap $cap)"; else bad "live: '$n' reads '${v:-nothing}' (want a number <= $cap)"; fi
		done
		# SPK plays through its protection DSP (doha_spk_prot.sh sets DSP once
		# calibrated, #366 backlog 1036); the earpiece amp stays on ASP.
		want=ASP; [ "$p" = SPK ] && want=DSP
		v=$(tmv "$p PCM Source" | head -1 | tr -d ' ')
		if [ "$v" = "$want" ]; then ok "live: $p PCM Source = $want"; else bad "live: '$p PCM Source' reads '${v:-nothing}' (want $want)$([ "$p$v" = SPKASP ] && echo ': PCM Source=ASP, protection bypassed (the speaker would play without the protection DSP; doha_spk_prot.sh apply sets DSP, #366)')"; fi
		v=$(tmv "$p DSP1 Preload Switch"); good=0
		for w in $v; do case $w in 1|On|on|ON) good=1 ;; *) good=0; break ;; esac; done
		if [ "$good" = 1 ]; then ok "live: $p DSP1 Preload Switch = $(printf '%s' "$v" | tr '\n' ' ')(on)"; else bad "live: '$p DSP1 Preload Switch' reads '${v:-nothing}' (want On or 1)"; fi
		# CSPL_ERRORNO only reads while a stream is open (firmware running):
		# before that it is INFO, a readable non-zero value is a FAIL
		errno_check "$p" "before a stream"
	done
}

preflight() {
	local sn v d s n r st ck
	sn=$(adbt get-serialno 2>/dev/null | tr -d '\r')
	if [ "$sn" = "$BADSERIAL" ]; then bad "serial $sn is the borrowed daily-use phone: refused"; return; fi
	if [ "$sn" = "$OKSERIAL" ]; then ok "serial $sn (test unit)"; else bad "serial '${sn:-none}' is not the test unit $OKSERIAL"; return; fi
	adbt root >/dev/null 2>&1; adbt wait-for-device 2>/dev/null
	if [ "$(A id -u)" = 0 ]; then ok "adb root"; else bad "adb root: shell is not uid 0"; fi
	live_protection
	# only spkprot_final = <spkprot_gen>:ready counts: a stale apply can still
	# write the plain spkprot after a setup bump (#366)
	v=$(A getprop vendor.doha.audio.spkprot_final); g=$(A getprop vendor.doha.audio.spkprot_gen)
	if [ -n "$g" ] && [ "$v" = "$g:ready" ]; then ok "vendor.doha.audio.spkprot_final=$v (current generation ready)"; else bad "vendor.doha.audio.spkprot_final='${v:-unset}' gen '${g:-unset}' (want <gen>:ready)"; fi
	d=$(A dmesg | grep 'doha-spk-prot')
	if printf '%s\n' "$d" | grep -q 'calibration written and verified for both amps'; then ok "dmesg: calibration written and verified for both amps"
	else bad "dmesg: no 'calibration written and verified for both amps' line"; fi
	# stale: lines from before the last ADSP restart say nothing about the DSP now
	local up cal
	up=$(A dmesg | grep -i 'adsp is now up' | tail -1 | sed -n 's/^\[ *\([0-9]*\)\.\([0-9]*\)\].*/\1\2/p')
	cal=$(printf '%s\n' "$d" | grep 'calibration written and verified for both amps' | tail -1 | sed -n 's/^\[ *\([0-9]*\)\.\([0-9]*\)\].*/\1\2/p')
	if [ -z "$up" ]; then ok "dmesg: no ADSP restart line (calibration lines not older than a restart)"
	elif [ -n "$cal" ] && [ "$cal" -gt "$up" ]; then ok "dmesg: calibration lines come after the last ADSP restart"
	else bad "dmesg: calibration lines are older than the last 'adsp is now up' (stale; wait for the re-apply)"; fi
	for s in SPK RCV; do
		n=$(printf '%s\n' "$d" | grep "doha-spk-prot: $s: " | grep 'written and read back' | tail -1)
		r=$(printf '%s' "$n" | sed -n 's/.*CAL_R \([0-9]*\),.*/\1/p'); ck=$(printf '%s' "$n" | sed -n 's/.*CAL_CHECKSUM \([0-9]*\) .*/\1/p')
		st=$(printf '%s' "$n" | sed -n 's/.*CAL_STATUS \([0-9]*\),.*/\1/p')
		if [ -n "$r" ] && [ -n "$ck" ] && [ "$st" = 1 ] && [ "$ck" -eq $((r+1)) ]; then ok "$s calibration: CAL_R $r, CAL_STATUS 1, CAL_CHECKSUM $ck = R+1, read back"
		else bad "$s calibration line missing or wrong (CAL_R '$r', STATUS '$st', CHECKSUM '$ck')"; fi
	done
	v=$(getvol)
	if [ -n "$v" ]; then ok "music stream volume readable: $v"; else bad "music stream volume unreadable (cmd audio get-stream-volume 3)"; fi
	if [ -n "$(A "ls $TONE 2>/dev/null")" ]; then ok "$TONE present"; else bad "$TONE missing"; fi
}

token_ok() {
	[ -f "$TOKEN" ] || { say "REFUSED  no token file $TOKEN (the orchestrator creates it with today's date after deciding to play one quiet tone: date +%F > file)"; return 1; }
	[ "$(head -1 "$TOKEN" | tr -d ' \r')" = "$(date +%F)" ] || { say "REFUSED  token file $TOKEN does not contain today's date $(date +%F)"; return 1; }
}

# Microphone verdict from the pulled WAVs (48 kHz, 16 bit, 1-2 ch from
# doha_audiotest record), a FREQUENCY test, not a loudness test (an rms bump from
# a touch, a route click or electrical pickup is not the tone; that trap misled
# #268 before kernel patch 0122). Per 100 ms window (4800 samples, DC bias of
# patch 0122 removed) Goertzel at 1000 Hz and at 800/1200 Hz (+-200 Hz: 20
# bin widths away, so the tone leaks nothing into them). PASS needs, in the
# windows 10-30 (1.0-3.1 s; the tone starts about 1.2 s + adb latency in): a
# window "passes" when its 1000 Hz bin is >= 2 counts, >= 10 dB over the median
# of the pre-tone floor (windows 0-4) AND >= 10 dB over the larger of its
# 800/1200 Hz bins. PASS needs >= 5 passing windows of the 21 (the tone lasts
# 10, edges and latency eat some) AND the loudest 1000 Hz window of the whole
# capture inside 10-30 (a clear 1 kHz peak outside it, >= 5 windows, is
# INCONCLUSIVE: misaligned). Why these numbers: one noise-only bin reading
# is Rayleigh-spread, so the single loudest window of ~20 can beat its neighbours
# by 10+ dB by chance (seen with synthetic broadband bumps), but 5 windows doing
# it is not chance; a broadband bump lifts the neighbour bins as much as the
# tone bin, and a real tone is 20 dB or more over both.
# Not heard is INCONCLUSIVE, never FAIL (p1230: the -40 dBFS beep at volume 1 came
# out at 0.2 counts, below the test's 2 count floor); a tone also present in the
# control is INCONCLUSIVE too (pickup).
# Route-off control: the same capture with the music volume at 0 (same stream,
# route and command, silent) right before; the tone bin must show no rise
# there (same test) and the real one must be >= 10 dB above it. Exit codes: 0 PASS, 1 FAIL
# (never from the mic bin test now), 3 INCONCLUSIVE (not heard, also heard in the control, unusable WAV: not
# 16 bit / 1-2 ch, too short; a 1 kHz peak outside windows 10-30 = misaligned).
mic_verdict() { # real.wav control.wav
	python3 -I -c "$MICPY" "$@"
}
IFS= read -r -d '' MICPY <<'PY'
import sys, wave, array, math
LO, HI, TH, FREQ, DF, NMIN = 10, 30, 10.0, 1000, 200, 5
def inc(msg):
    print(msg); sys.exit(3)
def goertzel(x, f, fs):
    n = len(x); k = round(f * n / fs); c = 2 * math.cos(2 * math.pi * k / n)
    s1 = s2 = 0.0
    for v in x:
        s0 = v + c * s1 - s2; s2 = s1; s1 = s0
    return 2 * math.sqrt(max(s1 * s1 + s2 * s2 - c * s1 * s2, 0.0)) / n
def load(path):
    # per channel, per 100 ms window: (amp at FREQ, amp at FREQ-DF, amp at FREQ+DF) in counts
    try:
        w = wave.open(path, 'rb')
    except (wave.Error, EOFError, OSError) as e:
        inc("%s: unreadable WAV (%s)" % (path, e))
    ch = w.getnchannels(); sw = w.getsampwidth(); fs = w.getframerate(); n = w.getnframes()
    if sw != 2 or ch not in (1, 2):
        inc("unsupported WAV: %d channel(s), sample width %d byte(s) (want 16 bit, 1 or 2 ch)" % (ch, sw))
    a = array.array('h'); a.frombytes(w.readframes(n))
    if sys.byteorder == 'big': a.byteswap()
    step = fs // 10; nwin = n // step
    if nwin <= HI: inc("capture too short: %d windows (want > %d)" % (nwin, HI))
    out = []
    for c in range(ch):
        B = []
        for b in range(nwin):
            x = a[(b * step) * ch + c:((b + 1) * step) * ch:ch]
            m = sum(x) / len(x); x = [v - m for v in x]
            B.append(tuple(goertzel(x, f, fs) for f in (FREQ, FREQ - DF, FREQ + DF)))
        out.append(B)
    return out
def db(a, b): return 20 * math.log10(max(a, 0.05) / max(b, 0.05))
def med(v): return sorted(v)[len(v) // 2]
def rise(B, i, floor):
    t, lo, hi = B[i]
    return t, db(t, floor), db(t, max(lo, hi))
def seen(B, i, floor):
    t, rf, rn = rise(B, i, floor)
    return t >= 2 and rf >= TH and rn >= TH
def argmax_in(B, lo, hi): return max(range(lo, min(hi, len(B) - 1) + 1), key=lambda i: B[i][0])
def seen_in(B, idx, floor): return [i for i in idx if seen(B, i, floor)]
real = load(sys.argv[1])
if len(sys.argv) < 3: inc("no route-off control capture")
ctrl = load(sys.argv[2])
if len(ctrl) != len(real) or len(ctrl[0]) <= HI: inc("control capture does not match (channels/length)")
res = []  # (exit code, weight, text); exit 0 PASS, 3 INCONCLUSIVE, 1 FAIL
inr = list(range(LO, HI + 1))
for c in range(len(real)):
    B, C = real[c], ctrl[c]
    ia = argmax_in(B, 0, len(B) - 1)
    outside = [i for i in range(len(B)) if not LO <= i <= HI]
    allmed = med([b[0] for b in B])
    if not LO <= ia <= HI and len(seen_in(B, outside, allmed)) >= NMIN:
        res.append((3, 0, "ch%d: loudest window %d, expected %d-%d, %d windows with a clear 1 kHz bin outside that range: capture misaligned"
                    % (c, ia, LO, HI, len(seen_in(B, outside, allmed))))); continue
    floor = med([b[0] for b in B[:5]])
    good = seen_in(B, inr, floor)
    i = argmax_in(B, LO, HI)
    t, rf, rn = rise(B, i, floor)
    cf = med([b[0] for b in C[:5]]); cgood = seen_in(C, inr, cf)
    cmax = max(b[0] for b in C[LO:HI + 1])
    gm = med([B[j][0] for j in good]) if good else 0
    vs = db(gm, cmax)
    desc = ("ch%d: loudest window %d (expected %d-%d); %d Hz bin %.1f counts there, %+.1f dB over pre-tone floor, %+.1f dB over %d/%d Hz bins; "
            "%d of %d windows pass the bin test (need %d); route-off control: %d windows pass, max bin %.1f counts, tone median %+.1f dB over it"
            % (c, i, LO, HI, FREQ, t, rf, rn, FREQ - DF, FREQ + DF, len(good), len(inr), NMIN, len(cgood), cmax, vs))
    tdb = 20 * math.log10(max(t, 1e-3) / 32768.0)
    if len(good) < NMIN:
        # never a FAIL: the beep is -40 dBFS at music volume 1, far below what the
        # mic path showed for louder tones (-34 dBFS main mic, AUDIO.md section 11),
        # and p1230 measured the tone bin at 0.2 counts (-104 dBFS), under the 2 count
        # (-84 dBFS) floor of this test and under the silent control's own noise bin.
        # No known-good acoustic reference at this level exists, so "not heard" proves nothing
        res.append((3, t, "not heard, inconclusive (tone bin %.1f dBFS, this test needs >= %.0f dBFS; a quiet tone may be below the mic's noise, not a broken speaker or mic): %s" % (tdb, 20 * math.log10(2 / 32768.0), desc)))
    elif len(cgood) >= 2 or vs < TH: res.append((3, t, "tone bin also present with the route off (electrical or acoustic pickup, not the speaker): " + desc))
    else: res.append((0, t, desc))
for k in (0, 3, 1):
    r = [x for x in res if x[0] == k]
    if r:
        r = max(r, key=lambda x: x[1]); print(r[2]); sys.exit(k)
PY

PREV=; RESTORED=1; WORK=
settraps() { trap 'restore; rm -rf "$WORK"' EXIT; trap 'restore; exit 130' INT; trap 'restore; exit 143' TERM; trap 'restore; exit 129' HUP; }
restore() {
	# a second signal must not cut the restore short: ignore all three first
	trap '' INT TERM HUP
	[ "$RESTORED" -eq 0 ] || { settraps; return 0; }
	RESTORED=1
	adbt get-state >/dev/null 2>&1 || { say "WARN  adb unreachable: music volume NOT restored (was ${PREV:-?}); set it by hand"; settraps; return 0; }
	# killing the host adb does not stop the tone on the phone: stop it
	# first, so the rest of an interrupted beep never plays at $PREV
	# (not when the tone command has already finished: the mic capture runs on)
	[ "${1:-}" = nokill ] || A "pkill -x doha_audiotest" >/dev/null 2>&1 || true
	A "cmd audio set-volume 3 $PREV" >/dev/null
	say "INFO  music stream volume restored to $PREV"
	settraps
}

go() {
	local t0 out lg w f0
	token_ok || return 2
	preflight
	[ "$fails" -eq 0 ] || { say "REFUSED  preflight failed ($fails); the token is kept (no tone was played)"; return 2; }
	# one token, one tone: use it up once the preflight passed, so a second run
	# needs a new GO (a refused preflight plays nothing, so it keeps the token)
	rm -f -- "$TOKEN"
	[ ! -e "$TOKEN" ] || { say "REFUSED  could not delete the token $TOKEN (one token, one tone)"; return 2; }
	case $DBFS in -[3-9][0-9]|-[1-9][0-9][0-9]) ;; *) say "REFUSED  SPKPROT_DBFS=$DBFS is louder than -30 dBFS (or not an integer)"; return 2 ;; esac
	PREV=$(getvol); RESTORED=0
	WORK=$(mktemp -d) || { say "REFUSED  no private temp dir"; return 2; }
	settraps
	A 'cmd audio set-volume 3 1' >/dev/null
	if [ "$(getvol)" != 1 ]; then bad "could not set the music volume to 1 (reads '$(getvol)'): no tone played"; return 1; fi
	# the live state again, right before the sound (an ADSP restart since the preflight)
	f0=$fails; live_protection
	[ "$fails" -eq "$f0" ] || { say "REFUSED  protection not loaded/capped when read right before the tone: no tone played"; return 1; }
	t0="spkprot-play-check-start-$$"
	A "echo $t0 > /dev/kmsg; log -t spkprot-play-check $t0" >/dev/null
	# Route-off control first: the same record + play commands with the music
	# volume at 0 (same stream and route, silent). The mic must not show the
	# tone bin there. It is silent, so it is no second tone.
	A 'cmd audio set-volume 3 0' >/dev/null
	if [ "$(getvol)" != 0 ]; then bad "could not set the music volume to 0 for the route-off control (reads '$(getvol)'): no tone played"; return 1; fi
	say "INFO  route-off control: same capture and tone command at music volume 0 (silent)"
	timeout -k 2 30 "$ADB" shell "$TONE record 4 $CTRLW" > "$WORK/crec.out" 2>&1 &
	local crw=$!
	sleep 1.2
	timeout -k 2 30 "$ADB" shell "$TONE play -n 1 -t 1000 -a $DBFS" > "$WORK/cplay.out" 2>&1 &
	local cw=$!
	wait $cw; local crc=$?
	wait $crw; local crrc=$?
	if [ "$crc" -ne 0 ] || [ "$crrc" -ne 0 ]; then bad "route-off control failed (play exit $crc, record exit $crrc): no tone played"; return 1; fi
	A 'cmd audio set-volume 3 1' >/dev/null
	if [ "$(getvol)" != 1 ]; then bad "could not set the music volume back to 1 (reads '$(getvol)'): no tone played"; return 1; fi
	say "INFO  playing ONE 1000 ms beep at $DBFS dBFS, music volume 1 (was $PREV)"
	# the mic capture starts first: its first 0.5 s are the noise floor
	timeout -k 2 30 "$ADB" shell "$TONE record 4 $CAPW" > "$WORK/rec.out" 2>&1 &
	local rw=$!
	sleep 1.2
	timeout -k 2 30 "$ADB" shell "$TONE play -n 1 -t 1000 -a $DBFS" > "$WORK/play.out" 2>&1 &
	w=$!
	# CSPL_TEMPERATURE only reads while the DSP runs (cs_dsp -EPERM otherwise), so read it during the tone
	sleep 0.3; local temp="" p v
	for p in SPK RCV; do
		errno_check "$p" "while the tone played"
		if v=$(adbt shell "tinymix -D 0 -v '$p DSP1 Protection cd CSPL_TEMPERATURE'" 2>&1 | tr -d '\r') && [ -n "$v" ] && ! printf '%s' "$v" | grep -qiE 'error|not permitted|invalid|fail'; then
			temp="$temp$p $(printf '%s' "$v" | tr '\n' ' ') "
		else temp="$temp$p temperature not readable: DSP not running (cs_dsp -EPERM) "; fi
	done
	wait $w; local rc=$?
	# the volume goes back right after the tone, before the record wait and the pulls
	restore nokill
	wait $rw; local rrc=$?
	say "INFO  doha_audiotest record exit $rrc: $(tr '\n' ' ' < "$WORK/rec.out" | cut -c1-120)"
	if [ "$rrc" -eq 0 ] && adbt pull "$CAPW" "$WORK/cap.wav" >/dev/null 2>&1 && adbt pull "$CTRLW" "$WORK/ctrl.wav" >/dev/null 2>&1; then
		local mv; mv=$(mic_verdict "$WORK/cap.wav" "$WORK/ctrl.wav" 2>&1); local mrc=$?
		case $mrc in
		0) ok "microphone heard the 1 kHz tone (frequency test, route-off control clean): $mv" ;;
		3) inconclusive "microphone verdict: $mv" ;;
		*) bad "microphone did not hear the tone: $mv" ;;
		esac
	else bad "microphone capture failed (record exit $rrc, or pull failed)"; fi
	A "rm -f $CAPW $CTRLW" >/dev/null
	say "INFO  doha_audiotest exit $rc: $(tr '\n' ' ' < "$WORK/play.out" | cut -c1-200)"
	if [ "$rc" -eq 0 ]; then ok "tone command finished"; else bad "tone command exit $rc"; fi
	out=$(A dmesg | sed -n "/$t0/,\$p" | grep -v "$t0")
	lg=$(A 'logcat -d -v time' | sed -n "/$t0/,\$p" | grep -v "$t0")
	say "---- amp/q6/spk-prot lines since start ----"
	printf '%s\n' "$out" | grep -iE 'doha-spk-prot|q6|cs35l41|cs_dsp|wm_adsp' | tail -30
	say "---- end ----"
	if printf '%s\n' "$out" | grep -iE 'doha-spk-prot|q6|cs35l41|cs_dsp|wm_adsp' | grep -iE 'error|fail|timeout|timed out|overtemp|over-temp|thermal|shutdown|oc |overcurrent' | grep -q .; then
		bad "doha-spk-prot / q6 / amp error line in dmesg: $(printf '%s\n' "$out" | grep -iE 'doha-spk-prot|q6|cs35l41|cs_dsp|wm_adsp' | grep -iE 'error|fail|timeout|timed out|overtemp|over-temp|thermal|shutdown|oc |overcurrent' | head -2 | tr '\n' '|')"
	else ok "no spk-prot / q6 / amp error in dmesg since start"; fi
	if printf '%s\n' "$lg" | grep -iE 'doha-spk-prot|doha_spk_prot|q6|cs35l41' | grep -iE 'error| E |fail' | grep -q .; then bad "spk-prot / q6 / amp error in logcat since start"
	else ok "no spk-prot / q6 / amp error in logcat since start"; fi
	if printf '%s\n%s\n' "$out" "$lg" | grep -q 'avc: *denied'; then
		bad "new avc denials since start: $(printf '%s\n%s\n' "$out" "$lg" | grep 'avc: *denied' | head -3 | cut -c1-160 | tr '\n' '|')"
	else ok "no new avc denial since start"; fi
	say "INFO  amp temperature (raw CSPL_TEMPERATURE, unit unchecked, read while the tone played): $(printf '%s' "$temp" | tr '\n' ' ' | cut -c1-200)"
	say "INFO  decode (no public source gives the unit, #366): $(decode_temp "$temp")"
	[ "$fails" -eq 0 ] || return 1
	[ "$inconc" -eq 0 ] || { say "INCONCLUSIVE  $inconc check(s) could not decide (no FAIL): exit 4"; return 4; }
}

# One-line decode of "SPK 1c 00 00 00 RCV ...": per amp the 4 hex bytes read as
# a little-endian and as a big-endian integer. Unit and format are unverified
# (AUDIO.md, "CSPL_TEMPERATURE unit"); CAL_AMBIENT next to it is whole degrees C.
decode_temp() {
	local out="" n w le be j v; set -- $1
	while [ $# -gt 0 ]; do
		case $1 in SPK|RCV) n=$1; shift ;; *) shift; continue ;; esac
		[ $# -ge 4 ] || break
		le=0; be=0; j=0
		for w in "$1" "$2" "$3" "$4"; do
			case $w in [0-9a-fA-F][0-9a-fA-F]) ;; *) le=; break ;; esac
			v=$((16#$w)); be=$((be*256+v)); le=$((le+(v<<(8*j)))); j=$((j+1))
		done
		[ -n "$le" ] && out="$out$n LE=$le BE=$be  "
	done
	printf '%s' "${out%  }"
}

check_main() { preflight; if [ "$fails" -eq 0 ]; then say "preflight OK"; else say "preflight FAILED ($fails)"; fi; [ "$fails" -eq 0 ]; }

selftest() {
	local T pass=0 total=0 here fx SELF d pid i
	here=$(cd "$(dirname "$0")" && pwd); SELF=$here/$(basename "$0"); fx=$here/tests/fixtures/spkprot
	T=$(mktemp -d); trap 'rm -rf "$T"' RETURN
	cat > "$T/adb" <<'X'
#!/bin/bash
# fake adb: answers from files in $FX; logs every shell command in $FX/cmds
case $1 in
get-serialno) cat "$FX/serial"; exit 0 ;;
root) touch "$FX/rooted"; exit 0 ;;
wait-for-device) exit 0 ;;
pull) echo "pull $2" >> "$FX/cmds"; [ -e "$FX/nopull" ] && exit 1; case $2 in *ctrl*) cp "$FX/ctrl.wav" "$3" ;; *) cp "$FX/cap.wav" "$3" ;; esac; exit 0 ;;
get-state) [ -e "$FX/hangstate" ] && exec sleep 30; echo device; exit 0 ;;
shell) shift; c="$*"; echo "$c" >> "$FX/cmds"
	case $c in
	"id -u") [ -e "$FX/rooted" ] && cat "$FX/uid" ;;
	"getprop vendor.doha.audio.spkprot_final") cat "$FX/final" ;;
	"getprop vendor.doha.audio.spkprot_gen") cat "$FX/gen" ;;
	"getprop vendor.doha.audio.mixer") cat "$FX/mixer" ;;
	dmesg) cat "$FX/dmesg"; [ -e "$FX/adspup" ] && cat "$FX/adspup"; grep -h 'spkprot-play-check-start' "$FX/kmsg" 2>/dev/null; [ -e "$FX/played" ] && cat "$FX/dmesg.after" ;;
	"logcat -d -v time") grep -h 'spkprot-play-check-start' "$FX/kmsg" 2>/dev/null | sed 's/^/I spkprot-play-check: /'; [ -e "$FX/played" ] && cat "$FX/logcat.after" ;;
	# like this phone's tinymix (p1228): no `get` subcommand; -v prints the bare value (switch as On/Off);
	# CSPL_* read only while a stream is open (the fake's "playing" marker), else "Failed to mixer_ctl_get_array"
	"tinymix -D 0 get "*) echo "Invalid command: get"; exit 1 ;;
	"tinymix -D 0 -v "*CSPL_TEMPERATURE*) if [ -e "$FX/tinymix_err" ]; then echo "Error: invalid control: Operation not permitted"; exit 1; fi; [ -e "$FX/playing" ] || { echo "Failed to mixer_ctl_get_array"; exit 1; }; if [ -e "$FX/tinymix_bytes" ]; then echo "1c 00 00 00"; else echo "0x00001a2b"; fi ;;
	"tinymix -D 0 -v "*) n=${c#*\'}; n=${n%\'}
		case $n in "RCV "*CSPL_ERRORNO) [ ! -e "$FX/rcv_off" ] || { echo "Failed to mixer_ctl_get_array"; exit 1; } ;; esac
		case $n in *CSPL_ERRORNO) { [ -e "$FX/playing" ] && [ ! -e "$FX/dsp_off" ]; } || [ -e "$FX/errno_early" ] || { echo "Failed to mixer_ctl_get_array"; exit 1; } ;; esac
		# flip: the amp loses its DSP after the volume was set (ADSP restart between preflight and tone)
		if [ -e "$FX/flip" ] && [ -e "$FX/volhist" ]; then case $n in *Preload*) echo Off; exit 0 ;; esac; fi
		cat "$FX/ctl/$n" 2>/dev/null || exit 1 ;;
	*"DSP1/running"*) [ -e "$FX/running" ] && cat "$FX/running" ;;
	"cmd audio get-stream-volume 3") echo "AudioManager.getStreamVolume(3) -> $(cat "$FX/vol")" ;;
	"cmd audio set-volume 3 "*) echo "${c##* }" > "$FX/vol"; echo "${c##* }" >> "$FX/volhist" ;;
	"rm -f "*) ;;
	*"doha_audiotest record"*) echo "$c" >> "$FX/records"; touch "$FX/recording"; [ -e "$FX/slow" ] && sleep 10; [ -e "$FX/recfail" ] && exit 1; case $c in *spkprot-cap*) [ -e "$FX/recfailreal" ] && exit 1 ;; esac; echo "record: read 192000 of 192000 frames, xruns 0" ;;
	"pkill -x doha_audiotest") [ -e "$FX/slowkill" ] && sleep 1; touch "$FX/pkilled" ;;
	"ls /system_ext/bin/doha_audiotest"*) echo /system_ext/bin/doha_audiotest ;;
	*"> /dev/kmsg"*) echo "$c" | sed 's/^echo \([^ ]*\) .*/\1/' >> "$FX/kmsg" ;;
	*"doha_audiotest play"*) echo "$(cat "$FX/vol") $c" >> "$FX/plays"; touch "$FX/playing"; [ -e "$FX/slow" ] && sleep 10; touch "$FX/played"; echo "play: 1 x 1000 ms"; exit "$(cat "$FX/toneexit" 2>/dev/null || echo 0)" ;;
	esac ;;
esac
exit 0
X
	chmod +x "$T/adb"
	# mkwav FILE MODE [STARTWIN]: 4 s, 48 kHz, 2 ch, a 1 s burst at window STARTWIN (default 12).
	# MODE: tone (default) | silent | bias | biastone | loud (noisy floor, same tone) |
	# bump (broadband burst, no 1 kHz tone) | w8 (8 bit) | ch6 (6 channels)
	mkwav() {
		python3 -I - "$1" "$2" "${3:-12}" <<'PY'
import sys, wave, array, math
mode = sys.argv[2]; s0 = int(sys.argv[3]); r = 48000; seed = 12345
bias = 3000 if mode.startswith('bias') else 0
nz = 300 if mode == 'loud' else 5
tone = 0 if mode in ('silent', 'bias', 'bump') else 200
a = array.array('h')
for i in range(4 * r):
    row = []
    for c in range(2):
        seed = (seed * 1103515245 + 12345) & 0x7fffffff
        burst = s0 <= i // 4800 < s0 + 10
        n2 = 600 if (mode == 'bump' and burst) else nz
        v = bias + ((seed >> 8) % (2 * n2 + 1)) - n2
        if burst:
            v += int(tone * math.sin(2 * math.pi * 1000 * i / r))
        row.append(v)
    a.extend(row)
w = wave.open(sys.argv[1], 'wb'); w.setnchannels(6 if mode == 'ch6' else 2)
w.setsampwidth(1 if mode == 'w8' else 2); w.setframerate(r)
w.writeframes(a.tobytes()); w.close()
PY
	}
	mkfix() {
		local d=$1 p; mkdir -p "$d/ctl"
		mkwav "$d/cap.wav" tone; mkwav "$d/ctrl.wav" silent
		echo TESTUNIT01 > "$d/serial"; echo 0 > "$d/uid"; echo 4 > "$d/gen"; echo 4:ready > "$d/final"; echo 9 > "$d/vol"; echo ok > "$d/mixer"
		cp "$fx/dmesg-ok.txt" "$d/dmesg"
		echo "[   40.000000] q6asm: nothing to report" > "$d/dmesg.after"
		echo "I audioserver: ok" > "$d/logcat.after"
		date +%F > "$d/token"
		for p in SPK RCV; do
			echo 769 > "$d/ctl/$p Digital PCM Volume"; echo ASP > "$d/ctl/$p PCM Source"; echo On > "$d/ctl/$p DSP1 Preload Switch"
			echo "00 00 00 00" > "$d/ctl/$p DSP1 Protection cd CSPL_ERRORNO"
		done
		echo 10 > "$d/ctl/SPK Analog PCM Volume"; echo 4 > "$d/ctl/RCV Analog PCM Volume"; echo DSP > "$d/ctl/SPK PCM Source"
	}
	# in-process runs: the token, serial, adb and timeout are set by the
	# selftest inside a subshell, never read from the env (the real script has no override)
	inproc() { # fixdir func
		# no inner subshell: callers run this in $(...) or `&`, which is already one (a kill must reach the trapping shell)
		export FX=$1; ADB="$T/adb"; TOKEN="$1/token"; TMO=${STMO:-5}; DBFS=${DBFS_T:--40}; "$2"
	}
	run() { # name wantrc want-pattern setup-cmds...; MODE (default go_main)
		local name=$1 want=$2 pat=$3 d="$T/fx.$1" rc out; shift 3
		mkfix "$d"; ( cd "$d" && eval "$*" )
		out=$(inproc "$d" "${MODE:-go}" 2>&1); rc=$?
		total=$((total+1))
		if [ "$rc" -eq "$want" ] && printf '%s\n' "$out" | grep -qE "$pat"; then pass=$((pass+1)); say "ok   $name"
		else say "FAIL $name (rc $rc, want $want, pattern '$pat')"; printf '%s\n' "$out" | tail -8; fi
	}
	chk() { total=$((total+1)); if eval "$2"; then pass=$((pass+1)); say "ok   $1"; else say "FAIL $1"; fi; }
	MODE=check_main run check_pass 0 'preflight OK' ':'
	MODE=check_main run check_not_ready 1 'FAIL  vendor.doha.audio.spkprot_final=.4:nofw' 'echo 4:nofw > final'
	MODE=check_main run check_stale_gen 1 'FAIL  vendor.doha.audio.spkprot_final=.3:ready' 'echo 3:ready > final'
	MODE=check_main run check_no_gen 1 'FAIL  vendor.doha.audio.spkprot_final=' 'rm gen'
	MODE=check_main run check_himax_refused 1 'borrowed daily-use phone' 'echo HIMAXUNIT1 > serial'
	MODE=check_main run check_no_calibration 1 'FAIL  RCV calibration' 'grep -v RCV: dmesg > d2; mv d2 dmesg'
	MODE=check_main run check_bad_checksum 1 'FAIL  SPK calibration' 'sed -i "s/CAL_CHECKSUM 9001/CAL_CHECKSUM 9999/" dmesg'
	# live protection state: stale property and dmesg (both fine here) never pass alone
	MODE=check_main run live_mixer_capfail 1 "FAIL  vendor.doha.audio.mixer='capfail'" 'echo capfail > mixer'
	MODE=check_main run live_mixer_unset 1 "FAIL  vendor.doha.audio.mixer='unset'" 'rm mixer'
	MODE=check_main run live_digital_cap_exceeded 1 "FAIL  live: 'SPK Digital PCM Volume' reads '817'" 'echo 817 > "ctl/SPK Digital PCM Volume"'
	MODE=check_main run live_analog_cap_exceeded 1 "FAIL  live: 'SPK Analog PCM Volume' reads '11'" 'echo 11 > "ctl/SPK Analog PCM Volume"'
	MODE=check_main run live_rcv_digital_stock_gain 0 'PASS  live: RCV Digital PCM Volume = 817 ?\(cap 817\)' 'echo 817 > "ctl/RCV Digital PCM Volume"'
	MODE=check_main run live_rcv_digital_cap 1 "FAIL  live: 'RCV Digital PCM Volume' reads '818'" 'echo 818 > "ctl/RCV Digital PCM Volume"'
	MODE=check_main run live_rcv_analog_cap 1 "FAIL  live: 'RCV Analog PCM Volume' reads '10'" 'echo 10 > "ctl/RCV Analog PCM Volume"'
	MODE=check_main run live_source_asp 1 "FAIL  live: 'SPK PCM Source' reads 'ASP' .want DSP." 'echo ASP > "ctl/SPK PCM Source"'
	MODE=check_main run live_spk_asp_named 1 "PCM Source=ASP, protection bypassed" 'echo ASP > "ctl/SPK PCM Source"'
	MODE=check_main run live_rcv_asp_not_named 0 "PASS  live: RCV PCM Source = ASP" ':'
	MODE=check_main run live_rcv_source_dsp 1 "FAIL  live: 'RCV PCM Source' reads 'DSP' .want ASP." 'echo DSP > "ctl/RCV PCM Source"'
	MODE=check_main run live_preload_off 1 "FAIL  live: 'RCV DSP1 Preload Switch' reads '0'" 'echo 0 > "ctl/RCV DSP1 Preload Switch"'
	MODE=check_main run live_errorno_nonzero 1 "FAIL  live: 'SPK CSPL_ERRORNO'" 'touch errno_early; echo "00 00 00 07" > "ctl/SPK DSP1 Protection cd CSPL_ERRORNO"'
	MODE=check_main run live_control_missing 1 "FAIL  live: 'SPK DSP1 Preload Switch' reads 'nothing'" 'rm "ctl/SPK DSP1 Preload Switch"'
	MODE=check_main run live_errorno_missing 0 "INFO  live: RCV CSPL_ERRORNO not readable before a stream" 'rm "ctl/RCV DSP1 Protection cd CSPL_ERRORNO"'
	# the real phone's tinymix (p1228-1): Preload prints On/Off, no `get`, CSPL_ERRORNO unreadable before a stream
	MODE=check_main run live_preload_on_word 0 'PASS  live: SPK DSP1 Preload Switch = On' ':'
	MODE=check_main run live_preload_numeric_1 0 'PASS  live: RCV DSP1 Preload Switch = 1' 'echo 1 > "ctl/RCV DSP1 Preload Switch"'
	MODE=check_main run live_preload_off_word 1 "FAIL  live: 'SPK DSP1 Preload Switch' reads 'Off'" 'echo Off > "ctl/SPK DSP1 Preload Switch"'
	MODE=check_main run live_source_via_v 0 'PASS  live: RCV PCM Source = ASP' ':'
	MODE=check_main run live_errorno_info_before_stream 0 'INFO  live: SPK CSPL_ERRORNO not readable before a stream' ':'
	MODE=check_main run live_prefix_form_ok 0 'PASS  live: SPK PCM Source = DSP' 'echo "SPK PCM Source: DSP " > "ctl/SPK PCM Source"'
	MODE=check_main run live_pass_lines 0 'PASS  live: SPK PCM Source = DSP' ':'
	run go_no_token 2 'REFUSED  no token file' 'rm token'
	run go_wrong_date 2 'does not contain today' 'echo 2020-01-01 > token'
	run go_pass 0 'PASS  no new avc denial' ':'
	# two play commands: the silent route-off control at volume 0, then ONE audible tone at volume 1 and -40
	chk go_one_audible_tone_min_volume "[ \$(wc -l < $T/fx.go_pass/plays) = 2 ] && [ \$(grep -c '^1 ' $T/fx.go_pass/plays) = 1 ] && [ \$(grep -c '^0 ' $T/fx.go_pass/plays) = 1 ] && ! grep -v -- '-a -40' $T/fx.go_pass/plays | grep -q . && [ \"\$(tr '\\n' ' ' < $T/fx.go_pass/volhist)\" = '1 0 1 9 ' ]"
	# the volume goes back right after the tone, before the pulls
	chk go_volume_restored_before_pull "[ \$(grep -n 'set-volume 3 9' $T/fx.go_pass/cmds | head -1 | cut -d: -f1) -lt \$(grep -n '^pull' $T/fx.go_pass/cmds | head -1 | cut -d: -f1) ]"
	chk go_volume_restored "[ \"\$(cat $T/fx.go_pass/vol)\" = 9 ]"
	chk go_token_used_up "[ ! -e $T/fx.go_pass/token ]"
	chk go_cmds_read_live_before_tone "[ \$(grep -c \"tinymix -D 0 -v 'SPK DSP1 Preload Switch'\" $T/fx.go_pass/cmds) = 2 ]"
	chk go_mic_records_control_then_real "[ \$(wc -l < $T/fx.go_pass/records) = 2 ] && head -1 $T/fx.go_pass/records | grep -q 'record 4 /data/local/tmp/spkprot-ctrl.wav' && tail -1 $T/fx.go_pass/records | grep -q 'record 4 /data/local/tmp/spkprot-cap.wav'"
	run go_mic_pass 0 'PASS  microphone heard the 1 kHz tone .*loudest window [0-9]+ \(expected 10-30\)' ':'
	run go_mic_silent 4 'INCONCLUSIVE  microphone verdict: not heard, inconclusive \(tone bin' 'mkwav cap.wav silent'
	# DC bias (patch 0122) alone must not count as a tone; a tone on top of a bias must
	run go_mic_bias_only 4 'INCONCLUSIVE  microphone verdict: not heard, inconclusive' 'mkwav cap.wav bias'
	run go_mic_bias_and_tone 0 'PASS  microphone heard the 1 kHz tone' 'mkwav cap.wav biastone'
	# a noisy broadband floor no longer hides the tone: the bin test sees it (the old rms test could not)
	run go_mic_noisy_floor 0 'PASS  microphone heard the 1 kHz tone' 'mkwav cap.wav loud'
	# finding 1: a broadband bump without the tone frequency (touch, click, pickup) is not the tone
	run go_mic_bump_no_tone 4 'INCONCLUSIVE  microphone verdict: not heard, inconclusive' 'mkwav cap.wav bump'
	# the tone bin also rises with the route off (volume 0): not the speaker
	run go_mic_tone_in_control 4 'INCONCLUSIVE  microphone verdict: tone bin also present with the route off' 'mkwav ctrl.wav tone'
	run go_mic_tone_in_control_bump 0 'PASS  microphone heard the 1 kHz tone' 'mkwav ctrl.wav bump'
	# finding 2: a misaligned capture (tone far late / in the floor windows) is INCONCLUSIVE, never FAIL
	run go_mic_misaligned_late 4 'INCONCLUSIVE  microphone verdict: .*loudest window 3[0-9], expected 10-30, .*capture misaligned' 'mkwav cap.wav tone 33'
	run go_mic_misaligned_early 4 'INCONCLUSIVE  microphone verdict: .*loudest window [0-9], expected 10-30, .*capture misaligned' 'mkwav cap.wav tone 0'
	# finding 3: sample width / channel count checked before array('h')
	run go_mic_8bit_inconclusive 4 'INCONCLUSIVE  microphone verdict: unsupported WAV: 2 channel\(s\), sample width 1' 'mkwav cap.wav w8'
	run go_mic_6ch_inconclusive 4 'INCONCLUSIVE  microphone verdict: unsupported WAV: 6 channel\(s\)' 'mkwav cap.wav ch6'
	run go_mic_control_unsupported 4 'INCONCLUSIVE  microphone verdict: unsupported WAV' 'mkwav ctrl.wav w8'
	run go_mic_record_fails 1 'FAIL  route-off control failed' 'touch recfail'
	chk go_control_fail_no_audible_tone "! grep -q '^1 ' $T/fx.go_mic_record_fails/plays 2>/dev/null"
	run go_mic_real_record_fails 1 'FAIL  microphone capture failed' 'touch recfailreal'
	run go_mic_pull_fails 1 'FAIL  microphone capture failed' 'touch nopull'
	# the mic verdict never loosens the other limits: the tone is still ONE 1 s beep at -40
	chk go_mic_fail_still_one_tone "[ \$(grep -c '^1 ' $T/fx.go_mic_silent/plays) = 1 ] && [ \"\$(cat $T/fx.go_mic_silent/vol)\" = 9 ]"
	# stale calibration lines: an ADSP restart after them (property and live controls still look fine)
	MODE=check_main run stale_cal_after_adsp_restart 1 'FAIL  dmesg: calibration lines are older' 'echo "[   30.000000] remoteproc remoteproc0: adsp is now up" > adspup'
	MODE=check_main run cal_after_adsp_restart_ok 0 'PASS  dmesg: calibration lines come after the last ADSP restart' 'echo "[   20.000000] remoteproc remoteproc0: adsp is now up" > adspup'
	MODE=check_main run no_adsp_line_ok 0 'PASS  dmesg: no ADSP restart line' ':'
	run go_temp_read 0 'while the tone played\): SPK 0x00001a2b' ':'
	run go_temp_decode 0 'decode .*: SPK LE=28 BE=469762048  RCV LE=28 BE=469762048' 'touch tinymix_bytes'
	run go_temp_unreadable 0 'SPK temperature not readable: DSP not running \(cs_dsp -EPERM\)' 'touch tinymix_err'
	# a readable non-zero CSPL_ERRORNO while the tone plays is a FAIL (unreadable stays INFO)
	run go_errno_nonzero_during_tone 1 "FAIL  live: 'SPK CSPL_ERRORNO' reads '00 00 00 07' while the tone played" 'echo "00 00 00 07" > "ctl/SPK DSP1 Protection cd CSPL_ERRORNO"'
	# p1230: PCM Source ASP, the DSP never runs during playback: unreadable is INCONCLUSIVE with the reason, not INFO
	run go_errno_unreadable_dsp_off 4 'INCONCLUSIVE  live: SPK CSPL_ERRORNO unreadable while the tone played: the protection DSP is not running' 'touch dsp_off; echo "/sys/kernel/debug/cs_dsp/cs35l41.1-0041/DSP1/running N" > running'
	run go_errno_unreadable_state_unknown 4 'DSP run state could not be read' 'touch dsp_off'
	run go_errno_unreadable_but_running 1 'FAIL  live: SPK CSPL_ERRORNO unreadable while the tone played although cs_dsp reports running' 'touch dsp_off; echo "/sys/kernel/debug/cs_dsp/cs35l41.1-0041/DSP1/running Y" > running'
	# p1246: SPK runs and reads 0, RCV is on ASP and doesn't run: PASS, and each amp by its own line
	run go_errno_rcv_asp_not_running 0 'INFO  live: RCV protection DSP not running while the tone played, as intended' 'touch rcv_off; printf "%s\n" "/sys/kernel/debug/asoc/x/cs35l41.1-0041/DSP1/running Y" "/sys/kernel/debug/asoc/x/cs35l41.1-0040/DSP1/running N" > running'
	run go_errno_rcv_running_unreadable 1 'FAIL  live: RCV CSPL_ERRORNO unreadable while the tone played although cs_dsp reports running' 'touch rcv_off; printf "%s\n" "/sys/kernel/debug/asoc/x/cs35l41.1-0041/DSP1/running Y" "/sys/kernel/debug/asoc/x/cs35l41.1-0040/DSP1/running Y" > running'
	run go_errno_ok_during_tone 0 'PASS  live: SPK CSPL_ERRORNO = 0 \(while the tone played\)' ':'
	run go_spkprot_error 1 'FAIL  doha-spk-prot / q6 / amp error' 'echo "[   41.0] doha-spk-prot: SPK: write failed" > dmesg.after'
	chk go_error_volume_restored "[ \"\$(cat $T/fx.go_spkprot_error/vol)\" = 9 ]"
	run go_avc 1 'FAIL  new avc denials' 'echo "[   41.0] avc: denied { write } for comm=\"x\"" > dmesg.after'
	DBFS_T=-10 run go_too_loud 2 'louder than -30' ':'
	chk loud_no_tone "[ ! -e $T/fx.go_too_loud/plays ]"
	run go_himax 2 'REFUSED  preflight' 'echo HIMAXUNIT1 > serial'
	chk himax_keeps_token "[ -e $T/fx.go_himax/token ]"
	chk himax_no_tone_no_volume "[ ! -e $T/fx.go_himax/plays ] && [ ! -e $T/fx.go_himax/volhist ]"
	# stale property + stale dmesg (both look fine) but the live control is wrong: refuse, no tone, no volume change
	run go_stale_dmesg_live_wrong 2 'REFUSED  preflight failed' 'echo 0 > "ctl/SPK DSP1 Preload Switch"'
	chk stale_live_wrong_no_tone_no_volume "[ ! -e $T/fx.go_stale_dmesg_live_wrong/plays ] && [ ! -e $T/fx.go_stale_dmesg_live_wrong/volhist ]"
	# the preflight passes, then the DSP is gone (ADSP restart) before the tone: the re-read refuses
	run go_live_flips_before_tone 1 'REFUSED  protection not loaded/capped when read right before the tone' 'touch flip'
	chk flip_no_tone "[ ! -e $T/fx.go_live_flips_before_tone/plays ]"
	chk flip_volume_restored "[ \"\$(cat $T/fx.go_live_flips_before_tone/vol)\" = 9 ]"
	# no env override of the token or serial in a real run: a today-dated token named by the env is ignored
	d="$T/fx.envtok"; mkfix "$d"; mkdir -p "$T/fakehome"
	out=$(FX=$d ADB="$T/adb" HOME="$T/fakehome" SPKPROT_GO_TOKEN="$d/token" SPKPROT_SERIAL=HIMAXUNIT1 "$SELF" go 2>&1); i=$?
	total=$((total+1)); if [ "$i" = 2 ] && printf '%s\n' "$out" | grep -q "REFUSED  no token file $T/fakehome/doha/mainline/spkprot-go-token" && [ -e "$d/token" ] && [ ! -e "$d/plays" ]; then pass=$((pass+1)); say "ok   env_token_override_ignored"; else say "FAIL env_token_override_ignored (rc $i)"; printf '%s\n' "$out" | tail -3; fi
	local bare
	bare=$(grep -nE '"\$ADB"' "$SELF" | grep -vE 'adbt\(\)|bare=|timeout -k 2 30 "\$ADB"|timeout -k 2 "\$ADB"')
	chk no_env_override_in_source "! grep -qE '^(TOKEN|OKSERIAL)=.[{]' '$SELF'"
	# every adb call goes through timeout -k 2
	chk every_adb_call_has_timeout "[ -z \"\$bare\" ]"
	# adb hangs in restore (get-state): the timeout lets the script end, with the warning
	d="$T/fx.hang"; mkfix "$d"; touch "$d/hangstate"
	local t0s=$SECONDS out
	out=$( ( export FX=$d; ADB="$T/adb"; TOKEN="$d/token"; TMO=1; PREV=9; RESTORED=0; restore ) 2>&1 )
	chk adb_hang_times_out "[ \$((SECONDS - t0s)) -lt 8 ] && printf '%s' \"\$out\" | grep -q 'adb unreachable'"
	# signals during the tone: TERM, INT, HUP each restore; a second signal during the restore does not cut it short
	local sig
	for sig in TERM INT HUP; do
		d="$T/fx.sig$sig"; mkfix "$d"; touch "$d/slow"
		inproc "$d" go >/dev/null 2>&1 &
		pid=$!; i=0
		while [ ! -e "$d/playing" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done
		kill -$sig $pid; wait $pid 2>/dev/null
		chk "interrupt_${sig}_restores_volume" "[ \"\$(cat $d/vol)\" = 9 ] && [ \"\$(tail -1 $d/volhist)\" = 9 ] && [ -e $d/pkilled ]"
	done
	d="$T/fx.sig2"; mkfix "$d"; touch "$d/slow" "$d/slowkill"
	inproc "$d" go >/dev/null 2>&1 &
	pid=$!; i=0
	while [ ! -e "$d/playing" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done
	kill -TERM $pid; sleep 0.3; kill -INT $pid; sleep 0.1; kill -HUP $pid; kill -TERM $pid 2>/dev/null; wait $pid 2>/dev/null
	chk second_signal_restore_completes "[ \"\$(cat $d/vol)\" = 9 ] && [ \"\$(tail -1 $d/volhist)\" = 9 ] && [ -e $d/pkilled ]"
	say "selftest: $pass/$total passed"
	[ "$pass" -eq "$total" ]
}

case ${1:-check} in
check) check_main ;;
go) go ;;
selftest) . "$(dirname "$0")/lib/doha-test.sh"; doha_int_default "$@"; selftest ;;
*) say "usage: $0 [check|go|selftest]"; exit 64 ;;
esac
