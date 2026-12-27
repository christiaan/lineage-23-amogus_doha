#!/bin/bash
# Speaker-protection playback check for #366. Host script, talks to the
# phone with adb. Desk-written; never run against the phone without the
# owner present.
#
#   spkprot-play-check.sh [check]  read-only preflight (default)
#   spkprot-play-check.sh go       preflight, then ONE 1 s tone at a few % volume
#   spkprot-play-check.sh selftest fake-adb host test, touches no phone, no sound
#
# Owner rule: no loud sounds from the phone, speaker tests only at a few %
# volume, short. `go` refuses unless the OWNER has put today's date
# (YYYY-MM-DD, first line) into
#   $HOME/doha/mainline/spkprot-go-token
# (fixed path, no env override; only `selftest` sets its own token inside its
# subshells). Never create that file yourself; `go` deletes it when it
# starts (one token, one tone).
#
# Preflight: serial is the test unit <test-unit> (<himax-unit>, the borrowed
# daily-use phone, is refused); adb root; vendor.doha.audio.spkprot=ready;
# the protection is read LIVE with tinymix, in the preflight and again right
# before the tone (a property or dmesg line can be stale after an ADSP
# restart): vendor.doha.audio.mixer=ok, per amp Digital PCM Volume <= 769
# (SPK) / 817 (RCV, #982), Analog PCM Volume <= 10 (SPK) / 4 (RCV), PCM Source = ASP, DSP1 Preload
# Switch = 1, CSPL_ERRORNO = 0; a missing or wrong control refuses;
# dmesg has doha-spk-prot "calibration written and verified for both amps"
# and SPK and RCV "written and read back" lines with CAL_STATUS 1 and
# CAL_CHECKSUM = CAL_R + 1 (as in #366 comment 14591); music stream (3)
# volume readable.
# Sound (go): the music stream is set to 1 (the minimum non-zero step),
# `doha_audiotest play -n 1 -t 1000 -a $SPKPROT_DBFS` plays ONE beep of
# 1 kHz, 1000 ms (default -40 dBFS, doha_audiotest's default is -20; values
# above -30 are refused), no loop. The previous volume is restored by a
# trap on EXIT/INT/TERM/HUP (signals are ignored while it runs, so it always completes; every adb call has timeout -k 2). Afterwards dmesg and logcat since the start are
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
fails=0
say() { printf '%s\n' "$*"; }
ok() { say "PASS  $*"; }
bad() { say "FAIL  $*"; fails=$((fails+1)); }
adbt() { timeout -k 2 "$TMO" "$ADB" "$@"; }
A() { adbt shell "$@" 2>/dev/null | tr -d '\r'; }
getvol() { A 'cmd audio get-stream-volume 3' | sed -n 's/.*-> *\([0-9][0-9]*\).*/\1/p' | head -1; }

# Live state of the protection, read now (not the boot-time property/dmesg).
# Every control must exist and read right, else bad().
live_protection() {
	local p k v w cap good n
	v=$(A getprop vendor.doha.audio.mixer)
	if [ "$v" = ok ]; then ok "vendor.doha.audio.mixer=ok"; else bad "vendor.doha.audio.mixer='${v:-unset}' (want ok)"; fi
	for p in SPK RCV; do
		for k in "Digital $([ $p = SPK ] && echo 769 || echo 817)" "Analog $([ $p = SPK ] && echo 10 || echo 4)"; do
			cap=${k#* }; n="$p ${k% *} PCM Volume"
			v=$(A "tinymix -D 0 -v '$n'"); good=0
			for w in $v; do
				case $w in ''|*[!0-9]*) good=0; break ;; esac
				if [ "$w" -le "$cap" ]; then good=1; else good=0; break; fi
			done
			if [ "$good" = 1 ]; then ok "live: $n = $(printf '%s' "$v" | tr '\n' ' ')(cap $cap)"; else bad "live: '$n' reads '${v:-nothing}' (want a number <= $cap)"; fi
		done
		v=$(A "tinymix -D 0 get '$p PCM Source'" | head -1 | tr -d ' ')
		if [ "$v" = ASP ]; then ok "live: $p PCM Source = ASP"; else bad "live: '$p PCM Source' reads '${v:-nothing}' (want ASP)"; fi
		v=$(A "tinymix -D 0 -v '$p DSP1 Preload Switch'"); good=0
		for w in $v; do if [ "$w" = 1 ]; then good=1; else good=0; break; fi; done
		if [ "$good" = 1 ]; then ok "live: $p DSP1 Preload Switch = 1"; else bad "live: '$p DSP1 Preload Switch' reads '${v:-nothing}' (want 1)"; fi
		v=$(A "tinymix -D 0 -v '$p DSP1 Protection cd CSPL_ERRORNO'" | head -1); good=0
		for w in $v; do case $w in 0|00|0x0|0x00) good=1 ;; *) good=0; break ;; esac; done
		if [ "$good" = 1 ]; then ok "live: $p CSPL_ERRORNO = 0"; else bad "live: '$p CSPL_ERRORNO' reads '${v:-nothing}' (want 0)"; fi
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
	v=$(A getprop vendor.doha.audio.spkprot)
	if [ "$v" = ready ]; then ok "vendor.doha.audio.spkprot=ready"; else bad "vendor.doha.audio.spkprot='${v:-unset}' (want ready)"; fi
	d=$(A dmesg | grep 'doha-spk-prot')
	if printf '%s\n' "$d" | grep -q 'calibration written and verified for both amps'; then ok "dmesg: calibration written and verified for both amps"
	else bad "dmesg: no 'calibration written and verified for both amps' line"; fi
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
	[ -f "$TOKEN" ] || { say "REFUSED  no token file $TOKEN (the owner creates it, containing today's date, to allow one quiet tone)"; return 1; }
	[ "$(head -1 "$TOKEN" | tr -d ' \r')" = "$(date +%F)" ] || { say "REFUSED  token file $TOKEN does not contain today's date $(date +%F)"; return 1; }
}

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
	A "pkill -x doha_audiotest" >/dev/null 2>&1 || true
	A "cmd audio set-volume 3 $PREV" >/dev/null
	say "INFO  music stream volume restored to $PREV"
	settraps
}

go() {
	local t0 out lg w f0
	token_ok || return 2
	# one token, one tone: use it up so a second run needs a new GO
	rm -f -- "$TOKEN"
	[ ! -e "$TOKEN" ] || { say "REFUSED  could not delete the token $TOKEN (one token, one tone)"; return 2; }
	preflight
	[ "$fails" -eq 0 ] || { say "REFUSED  preflight failed ($fails)"; return 2; }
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
	say "INFO  playing ONE 1000 ms beep at $DBFS dBFS, music volume 1 (was $PREV)"
	timeout -k 2 30 "$ADB" shell "$TONE play -n 1 -t 1000 -a $DBFS" > "$WORK/play.out" 2>&1 &
	w=$!
	# CSPL_TEMPERATURE only reads while the DSP runs (cs_dsp -EPERM otherwise), so read it during the tone
	sleep 0.3; local temp="" p v
	for p in SPK RCV; do
		if v=$(adbt shell "tinymix -D 0 get '$p DSP1 Protection cd CSPL_TEMPERATURE'" 2>&1 | tr -d '\r') && [ -n "$v" ] && ! printf '%s' "$v" | grep -qiE 'error|not permitted|invalid|fail'; then
			temp="$temp$p $(printf '%s' "$v" | tr '\n' ' ') "
		else temp="$temp$p temperature not readable: DSP not running (cs_dsp -EPERM) "; fi
	done
	wait $w; local rc=$?
	say "INFO  doha_audiotest exit $rc: $(tr '\n' ' ' < "$WORK/play.out" | cut -c1-200)"
	restore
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
	[ "$fails" -eq 0 ]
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
get-state) [ -e "$FX/hangstate" ] && exec sleep 30; echo device; exit 0 ;;
shell) shift; c="$*"; echo "$c" >> "$FX/cmds"
	case $c in
	"id -u") [ -e "$FX/rooted" ] && cat "$FX/uid" ;;
	"getprop vendor.doha.audio.spkprot") cat "$FX/prop" ;;
	"getprop vendor.doha.audio.mixer") cat "$FX/mixer" ;;
	dmesg) cat "$FX/dmesg"; grep -h 'spkprot-play-check-start' "$FX/kmsg" 2>/dev/null; [ -e "$FX/played" ] && cat "$FX/dmesg.after" ;;
	"logcat -d -v time") grep -h 'spkprot-play-check-start' "$FX/kmsg" 2>/dev/null | sed 's/^/I spkprot-play-check: /'; [ -e "$FX/played" ] && cat "$FX/logcat.after" ;;
	"tinymix -D 0 get "*CSPL_TEMPERATURE*) if [ -e "$FX/tinymix_err" ]; then echo "Error: invalid control: Operation not permitted"; exit 1; fi; if [ -e "$FX/tinymix_bytes" ]; then echo "1c 00 00 00"; else echo "0x00001a2b"; fi ;;
	"tinymix -D 0 -v "*|"tinymix -D 0 get "*) n=${c#*\'}; n=${n%\'}
		# flip: the amp loses its DSP after the volume was set (ADSP restart between preflight and tone)
		if [ -e "$FX/flip" ] && [ -e "$FX/volhist" ]; then case $n in *Preload*) echo 0; exit 0 ;; esac; fi
		cat "$FX/ctl/$n" 2>/dev/null || exit 1 ;;
	"cmd audio get-stream-volume 3") echo "AudioManager.getStreamVolume(3) -> $(cat "$FX/vol")" ;;
	"cmd audio set-volume 3 "*) echo "${c##* }" > "$FX/vol"; echo "${c##* }" >> "$FX/volhist" ;;
	"pkill -x doha_audiotest") [ -e "$FX/slowkill" ] && sleep 1; touch "$FX/pkilled" ;;
	"ls /system_ext/bin/doha_audiotest"*) echo /system_ext/bin/doha_audiotest ;;
	*"> /dev/kmsg"*) echo "$c" | sed 's/^echo \([^ ]*\) .*/\1/' >> "$FX/kmsg" ;;
	*"doha_audiotest play"*) echo "$c" >> "$FX/plays"; touch "$FX/playing"; [ -e "$FX/slow" ] && sleep 10; touch "$FX/played"; echo "play: 1 x 1000 ms"; exit "$(cat "$FX/toneexit" 2>/dev/null || echo 0)" ;;
	esac ;;
esac
exit 0
X
	chmod +x "$T/adb"
	mkfix() {
		local d=$1 p; mkdir -p "$d/ctl"
		echo TESTUNIT01 > "$d/serial"; echo 0 > "$d/uid"; echo ready > "$d/prop"; echo 9 > "$d/vol"; echo ok > "$d/mixer"
		cp "$fx/dmesg-ok.txt" "$d/dmesg"
		echo "[   40.000000] q6asm: nothing to report" > "$d/dmesg.after"
		echo "I audioserver: ok" > "$d/logcat.after"
		date +%F > "$d/token"
		for p in SPK RCV; do
			echo 769 > "$d/ctl/$p Digital PCM Volume"; echo ASP > "$d/ctl/$p PCM Source"; echo 1 > "$d/ctl/$p DSP1 Preload Switch"
			echo "00 00 00 00" > "$d/ctl/$p DSP1 Protection cd CSPL_ERRORNO"
		done
		echo 10 > "$d/ctl/SPK Analog PCM Volume"; echo 4 > "$d/ctl/RCV Analog PCM Volume"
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
	MODE=check_main run check_not_ready 1 'FAIL  vendor.doha.audio.spkprot=.nofw' 'echo nofw > prop'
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
	MODE=check_main run live_source_dsp 1 "FAIL  live: 'SPK PCM Source' reads 'DSP'" 'echo DSP > "ctl/SPK PCM Source"'
	MODE=check_main run live_preload_off 1 "FAIL  live: 'RCV DSP1 Preload Switch' reads '0'" 'echo 0 > "ctl/RCV DSP1 Preload Switch"'
	MODE=check_main run live_errorno_nonzero 1 "FAIL  live: 'SPK CSPL_ERRORNO'" 'echo "00 00 00 07" > "ctl/SPK DSP1 Protection cd CSPL_ERRORNO"'
	MODE=check_main run live_control_missing 1 "FAIL  live: 'SPK DSP1 Preload Switch' reads 'nothing'" 'rm "ctl/SPK DSP1 Preload Switch"'
	MODE=check_main run live_errorno_missing 1 "FAIL  live: 'RCV CSPL_ERRORNO' reads 'nothing'" 'rm "ctl/RCV DSP1 Protection cd CSPL_ERRORNO"'
	MODE=check_main run live_pass_lines 0 'PASS  live: SPK PCM Source = ASP' ':'
	run go_no_token 2 'REFUSED  no token file' 'rm token'
	run go_wrong_date 2 'does not contain today' 'echo 2020-01-01 > token'
	run go_pass 0 'PASS  no new avc denial' ':'
	chk go_one_tone_min_volume "[ \$(wc -l < $T/fx.go_pass/plays) = 1 ] && grep -q 'play -n 1 -t 1000 -a -40' $T/fx.go_pass/plays && [ \"\$(head -1 $T/fx.go_pass/volhist)\" = 1 ]"
	chk go_volume_restored "[ \"\$(cat $T/fx.go_pass/vol)\" = 9 ]"
	chk go_token_used_up "[ ! -e $T/fx.go_pass/token ]"
	chk go_cmds_read_live_before_tone "[ \$(grep -c \"tinymix -D 0 -v 'SPK DSP1 Preload Switch'\" $T/fx.go_pass/cmds) = 2 ]"
	run go_temp_read 0 'while the tone played\): SPK 0x00001a2b' ':'
	run go_temp_decode 0 'decode .*: SPK LE=28 BE=469762048  RCV LE=28 BE=469762048' 'touch tinymix_bytes'
	run go_temp_unreadable 0 'SPK temperature not readable: DSP not running \(cs_dsp -EPERM\)' 'touch tinymix_err'
	run go_spkprot_error 1 'FAIL  doha-spk-prot / q6 / amp error' 'echo "[   41.0] doha-spk-prot: SPK: write failed" > dmesg.after'
	chk go_error_volume_restored "[ \"\$(cat $T/fx.go_spkprot_error/vol)\" = 9 ]"
	run go_avc 1 'FAIL  new avc denials' 'echo "[   41.0] avc: denied { write } for comm=\"x\"" > dmesg.after'
	DBFS_T=-10 run go_too_loud 2 'louder than -30' ':'
	chk loud_no_tone "[ ! -e $T/fx.go_too_loud/plays ]"
	run go_himax 2 'REFUSED  preflight' 'echo HIMAXUNIT1 > serial'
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
