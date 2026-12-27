#!/bin/bash
# Host selftest of audio-check.sh and audio-init-check.sh (doha_android#87).
# Started by `audio-check.sh selftest` / `audio-init-check.sh selftest`, or
# directly: tests/audio-selftest.sh audio|audioinit|all.
# The two scripts run as root on the phone; here they run under `sh` with
# fake getprop/setprop/tinymix/dmesg/logcat/... first on PATH, a fake /proc,
# /sys and /dev tree (DOHA_ROOT) and fixtures from real runs
# (tests/fixtures/audio/, from ~/doha/mainline/logs m8a-189/194 runs). No
# phone, no adb, no PCM opened: the fake doha_audiotest and tinycap only
# log their arguments. Fixture caveat: the real runs saved the mixer only
# for the framework-test controls, so mixer-init.txt takes the microphone
# route values from what doha-audio-init is expected to set.
HERE=$(cd "$(dirname "$0")" && pwd)
ANDROID=$(dirname "$HERE")
FX=$HERE/fixtures/audio
. "$ANDROID/lib/doha-test.sh"
doha_int_default "$@"   # re-exec with INT/HUP at default under nohup / &
DOHA_PASS=0 DOHA_FAIL=0
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT

# State dir layout ($1): root/ (fake /proc /sys /dev), st/ (props, mixer.txt,
# flags, log), bin/ (fake commands), out/ (the script's WAV dir).
fake_env() {
	local d=$1 b=$1/bin s=$1/st r=$1/root
	mkdir -p "$b" "$s" "$r/proc/asound" "$r/dev/snd" "$r/sys/class/remoteproc/remoteproc1" "$d/out"
	: > "$r/dev/kmsg"; : > "$s/log"
	ln -s card0 "$r/proc/asound/Motoroladoha"
	cp "$FX/asound-cards.txt" "$r/proc/asound/cards"; cp "$FX/asound-pcm.txt" "$r/proc/asound/pcm"
	echo "quiet snd_usb_audio.index=-2 foo=bar" > "$r/proc/cmdline"
	echo adsp > "$r/sys/class/remoteproc/remoteproc1/name"; echo running > "$r/sys/class/remoteproc/remoteproc1/state"
	cp "$FX/policy-excerpt.txt" "$s/policy.txt"
	cp "$ANDROID/device/motorola/amogus_doha_mainline/rootdir/audio/doha-audio-init.sh" "$d/init-script"
	echo running > "$s/prop.init.svc.doha-audio-init"
	echo 1 > "$s/prop.vendor.doha.audio.setups"
	echo 0 > "$s/prop.vendor.doha.audio.test_cap_fail"
	echo ready > "$s/prop.vendor.doha.audio.spkprot"
	echo 3 > "$s/prop.vendor.doha.audio.spkprot_gen"; echo 3:ready > "$s/prop.vendor.doha.audio.spkprot_final"
	echo 15 > "$s/vol"
	cat > "$b/getprop" <<'X'
#!/bin/sh
[ -n "$1" ] && { cat "$ST/prop.$1" 2>/dev/null; exit 0; }
for f in "$ST"/prop.ro.*; do [ -e "$f" ] && echo "[${f##*/prop.}]: [$(cat "$f")]"; done; exit 0
X
	cat > "$b/setprop" <<'X'
#!/bin/sh
echo "$2" > "$ST/prop.$1"
X
	cat > "$b/tinymix" <<'X'
#!/bin/sh
# tinymix -D N [-v] "name" [value]; state in $ST/mixer.txt as "name: value"
shift 2; [ "$1" = -v ] && shift
[ -e "$ST/tmunread" ] && { echo "Failed to open mixer" >&2; exit 1; }
[ -e "$ST/noread" ] && [ "$1" = "$(cat "$ST/noread")" ] && { echo "Invalid mixer control: $1" >&2; exit 1; }
if [ $# -ge 2 ]; then
	[ -e "$ST/tinymix_fail" ] && exit 1
	# failw: "name=value" whose write fails (a failed restore)
	[ -e "$ST/failw" ] && [ "$1=$2" = "$(cat "$ST/failw")" ] && exit 1
	{ grep -v "^$1: " "$ST/mixer.txt"; echo "$1: $2"; } > "$ST/mixer.new"; mv "$ST/mixer.new" "$ST/mixer.txt"; exit 0
fi
v=$(grep "^$1: " "$ST/mixer.txt" | head -1); [ -n "$v" ] || { echo "Invalid mixer control: $1" >&2; exit 1; }
echo "${v#*: }" | sed 's/ *$//'
X
	cat > "$b/id" <<'X'
#!/bin/sh
[ -e "$ST/nonroot" ] && echo 2000 || echo 0
X
	# hangstop: the next stop takes a second, marker file for the test to
	# send its signal in that time (the shell runs its trap after the child)
	cat > "$b/stop" <<'X'
#!/bin/sh
[ -e "$ST/hangstop" ] && { rm -f "$ST/hangstop"; : > "$ST/stopmarker"; /bin/sleep 1; }
exit 0
X
	cat > "$b/start" <<'X'
#!/bin/sh
[ -e "$ST/startfail" ] && exit 1
exec sh "$STBIN/svc-run" setup
X
	# The fake doha-audio-init: replays the real service messages from the
	# fixtures, sets props and the mixer. Flags (files in $ST): routeoff (the
	# speaker route is never switched on), routefirst (route on before the
	# cap is verified), ignoreforce (test_cap_fail is ignored), spkasp
	# (ready and route on, but SPK PCM Source left on ASP: protection DSP
	# not in the path, #366 backlog 1036).
	cat > "$b/svc-run" <<'X'
#!/bin/sh
kl() { while read -r m; do echo "[  100.000000] doha-audio-init: $m" >> "$DOHA_ROOT/dev/kmsg"; done; }
setmix() { { grep -v "^$1: " "$ST/mixer.txt"; echo "$1: $2"; } > "$ST/mixer.new"; mv "$ST/mixer.new" "$ST/mixer.txt"; }
n=$(( $(cat "$ST/prop.vendor.doha.audio.setups") ))
[ -e "$ST/started" ] && n=$((n + 1)); : > "$ST/started"
echo 0 > "$ST/prop.vendor.doha.audio.card"; echo "$n" > "$ST/prop.vendor.doha.audio.setups"
if [ "$(cat "$ST/prop.vendor.doha.audio.test_cap_fail")" = 1 ] && [ ! -e "$ST/ignoreforce" ]; then
	kl < "$FX/service-capfail.txt"; setmix "PRI_MI2S_RX Audio Mixer MultiMedia2" Off
	echo capfail > "$ST/prop.vendor.doha.audio.mixer"; exit 0
fi
if [ -e "$ST/routefirst" ]; then
	{ sed -n 1,2p "$FX/service-ok.txt"; sed -n 4p "$FX/service-ok.txt"; sed -n 3p "$FX/service-ok.txt"; sed -n 5p "$FX/service-ok.txt"; } | sed "s/setup 1\$/setup $n/" | kl
else
	sed "s/setup 1\$/setup $n/" "$FX/service-ok.txt" | kl
fi
# the gate: spkprot is pending while the setup runs; spkcalfail ends in calfail
# with the route off, spkstuck never leaves pending (apply never reports)
echo pending > "$ST/prop.vendor.doha.audio.spkprot"
if [ -e "$ST/spkcalfail" ]; then echo calfail > "$ST/prop.vendor.doha.audio.spkprot"; setmix "PRI_MI2S_RX Audio Mixer MultiMedia2" Off
elif [ -e "$ST/routeoff" ]; then echo ready > "$ST/prop.vendor.doha.audio.spkprot"; setmix "PRI_MI2S_RX Audio Mixer MultiMedia2" Off
elif [ -e "$ST/spkdelay" ]; then setmix "PRI_MI2S_RX Audio Mixer MultiMedia2" Off
	( /bin/sleep 1; echo ready > "$ST/prop.vendor.doha.audio.spkprot"; setmix "PRI_MI2S_RX Audio Mixer MultiMedia2" On ) > /dev/null 2>&1 &
elif [ -e "$ST/spkstuck" ]; then setmix "PRI_MI2S_RX Audio Mixer MultiMedia2" Off
else echo ready > "$ST/prop.vendor.doha.audio.spkprot"; setmix "PRI_MI2S_RX Audio Mixer MultiMedia2" On; fi
[ -e "$ST/spkasp" ] && setmix "SPK PCM Source" ASP
[ -e "$ST/loud" ] && setmix "SPK Digital PCM Volume" 817
[ -e "$ST/huge" ] && setmix "SPK Digital PCM Volume" 3000000000
echo ok > "$ST/prop.vendor.doha.audio.mixer"
X
	# sleep is the fake ADSP: the script writes stop/start to the remoteproc
	# state file and then polls with sleep, so the reaction happens here.
	cat > "$b/sleep" <<'X'
#!/bin/sh
rp=$DOHA_ROOT/sys/class/remoteproc/remoteproc1/state
case $(cat "$rp") in
stop) [ -e "$ST/hangadsp" ] && { rm -f "$ST/hangadsp"; : > "$ST/adspmarker"; /bin/sleep 1; }
	echo offline > "$rp"; rm -f "$DOHA_ROOT/proc/asound/Motoroladoha"
	echo "--- no soundcards ---" > "$DOHA_ROOT/proc/asound/cards"
	echo gone > "$ST/prop.vendor.doha.audio.mixer"; echo "$(cat "$FX/service-gone.txt")" | sed 's/^/[  148.0] doha-audio-init: /' >> "$DOHA_ROOT/dev/kmsg" ;;
start) echo running > "$rp"; ln -s card0 "$DOHA_ROOT/proc/asound/Motoroladoha"
	cp "$FX/asound-cards.txt" "$DOHA_ROOT/proc/asound/cards"
	sed 's/^/[  150.0] doha-audio-init: /' "$FX/service-back.txt" >> "$DOHA_ROOT/dev/kmsg"
	sh "$STBIN/svc-run" setup ;;
esac
exit 0
X
	cat > "$b/dmesg" <<'X'
#!/bin/sh
[ -e "$ST/nodmesg" ] && { echo "dmesg: read kernel buffer failed: Operation not permitted" >&2; exit 1; }
cat "$DOHA_ROOT/dev/kmsg"
X
	cat > "$b/logcat" <<'X'
#!/bin/sh
[ -e "$ST/nologcat" ] && { echo "logcat: Unable to open log device" >&2; exit 1; }
case "$*" in
*"-b kernel"*) sed -n 's#^\[[^]]*\] doha-audio-init:#W/doha-audio-init:#p' "$DOHA_ROOT/dev/kmsg" ;;
esac
exit 0
X
	# audio-check.sh's extras: nothing here plays or records
	cat > "$b/doha_audiotest" <<'X'
#!/bin/sh
echo "doha_audiotest $*" >> "$ST/log"; echo "fake: $1"
[ "$1" = record ] && [ ! -e "$ST/nowav" ] && head -c 100 /dev/zero > "$3"
[ -e "$ST/hangterm" ] && { trap '' TERM; while :; do /bin/sleep 1; done; }
[ -e "$ST/hang" ] && { echo $$ > "$ST/hangpid"; exec /bin/sleep 3000; }
exit 0
X
	cat > "$b/tinycap" <<'X'
#!/bin/sh
echo "tinycap $*" >> "$ST/log"; [ -e "$ST/nowav" ] && : > "$1" || head -c 100 /dev/zero > "$1"; exit 0
X
	cat > "$b/mount" <<'X'
#!/bin/sh
echo "debugfs on /sys/kernel/debug type debugfs (rw)"
X
	cat > "$b/pidof" <<'X'
#!/bin/sh
case $1 in audioserver) echo 611 ;; *) echo 601 ;; esac
X
	cat > "$b/dumpsys" <<'X'
#!/bin/sh
case $1 in media.audio_policy) cat "$ST/policy.txt" ;; *) echo "fake dumpsys $1" ;; esac
X
	cat > "$b/cmd" <<'X'
#!/bin/sh
echo "$*" >> "$ST/cmdlog"
case $2 in
get-max-volume) echo "AudioManager.getStreamMaxVolume(3) -> 15" ;;
get-stream-volume) [ -e "$ST/novol" ] && exit 1; echo "AudioManager.getStreamVolume(3) -> $(cat "$ST/vol")" ;;
set-volume) if [ -e "$ST/volhuge" ]; then echo 3000000000 > "$ST/vol"; elif [ ! -e "$ST/volstuck" ]; then echo "$4" > "$ST/vol"; fi ;;
*) echo "calling $*" ;;
esac
X
	cat > "$b/i2ctransfer" <<'X'
#!/bin/sh
echo "0x00 0x00 0x00 0x00"
X
	chmod +x "$b"/*
	echo "$b" > "$d/path"
}

# run_script dir script [args]: runs it under sh, output in dir/out.txt, rc in dir/rc
run_script() {
	local d=$1 s=$2; shift 2
	DOHA_AUDIO_SELFTEST=1 DOHA_AUDIO_GATE_WAIT=${GATE_T:-2} DOHA_AUDIO_PTMO=${PTMO_T:-10} ST=$d/st STBIN=$d/bin FX=$FX DOHA_ROOT=$d/root DOHA_AUDIO_INIT_SCRIPT=$d/init-script DOHA_AUDIO_DIR=$d/out DOHA_AUDIOTEST=$d/bin/doha_audiotest \
		PATH=$d/bin:$PATH ST=$d/st sh "$ANDROID/$s" "$@" > "$d/out.txt" 2>&1 </dev/null
	echo $? > "$d/rc"
}
export ST STBIN FX DOHA_ROOT 2>/dev/null
has() { grep -qE -- "$2" "$1/out.txt" && echo ok || echo no; }
newcase() { local d=$T/$1; rm -rf "$d"; fake_env "$d"; echo "$d"; }

# ---- audio-init-check.sh ----------------------------------------------------
initcase() { # name [flag...]: boot state as at the real boot, then the script
	local d; d=$(newcase "$1"); shift
	cp "$FX/mixer-init.txt" "$d/st/mixer.txt"
	echo ok > "$d/st/prop.vendor.doha.audio.mixer"; echo 0 > "$d/st/prop.vendor.doha.audio.card"
	echo pending > "$d/st/prop.vendor.doha.audio.spkprot"
	local f; for f in "$@"; do : > "$d/st/$f"; done
	export ST=$d/st STBIN=$d/bin FX DOHA_ROOT=$d/root
	PATH=$d/bin:$PATH sh "$d/bin/svc-run"   # the boot's service run (setup 1)
	: > "$d/st/started"
	[ -n "${NORUN:-}" ] || run_script "$d" audio-init-check.sh
	echo "$d"
}
t_audioinit() {
	local d
	d=$(initcase init_pass)
	doha_expect init_pass_result "$(tail -1 "$d/out.txt")" "RESULT: 19 pass, 0 fail, 0 inconclusive: PASS"
	doha_expect init_pass_rc "$(cat "$d/rc")" 0
	doha_expect init_pass_no_fail "$(has "$d" '^FAIL')" no
	doha_expect init_pass_forced_capfail "$(has "$d" 'PASS: forced: state capfail')" ok
	doha_expect init_pass_adsp "$(has "$d" 'PASS: after restart: setups went up')" ok
	doha_expect init_pass_flag_cleared "$(cat "$d/st/prop.vendor.doha.audio.test_cap_fail")" 0
	# FAIL: speaker route never switched on (mixer values wrong at boot, restart and ADSP restart)
	d=$(initcase init_routeoff routeoff)
	doha_expect init_routeoff_mixer "$(has "$d" 'FAIL: mixer values')" ok
	doha_expect init_routeoff_names "$(has "$d" 'PRI_MI2S_RX Audio Mixer MultiMedia2: Off, expected On')" ok
	doha_expect init_routeoff_count "$(tail -1 "$d/out.txt")" "RESULT: 16 pass, 3 fail, 0 inconclusive: FAIL"
	doha_expect init_routeoff_rc "$(cat "$d/rc")" 1
	# FAIL: route on and ready, but the protection DSP is not in the path
	d=$(initcase init_spkasp spkasp)
	doha_expect init_spkasp_names "$(has "$d" 'SPK PCM Source: ASP, expected DSP')" ok
	doha_expect init_spkasp_count "$(tail -1 "$d/out.txt")" "RESULT: 16 pass, 3 fail, 0 inconclusive: FAIL"
	# the gate opens a second after the service reports ok (p1228: the checks
	# sampled before it): the script waits for it instead of failing
	d=$(GATE_T=10 initcase init_gate_late spkdelay)
	doha_expect init_gate_late "$(tail -1 "$d/out.txt") $(has "$d" '^PASS: boot: speaker protection state ready')" "RESULT: 19 pass, 0 fail, 0 inconclusive: PASS ok"
	# FAIL: calfail (route stays off, as the gate now does): reported, not skipped
	d=$(initcase init_spkfail spkcalfail)
	doha_expect init_spkfail "$(has "$d" "FAIL: boot: speaker protection state ready \\(got 'calfail'\\)") $(cat "$d/rc")" "ok 1"
	# FAIL: the gate never reports (bounded wait, no hang)
	d=$(initcase init_spkstuck spkstuck)
	doha_expect init_spkstuck "$(has "$d" "FAIL: boot: speaker protection state ready \\(got 'pending'\\)") $(cat "$d/rc")" "ok 1"
	# FAIL: the route comes on before the gain cap is verified
	d=$(initcase init_order routefirst)
	doha_expect init_order_boot "$(has "$d" '^INFO: boot: the log does not show the cap before the route')" ok
	doha_expect init_order_rc "$(cat "$d/rc")" 1
	doha_expect init_order_restart "$(has "$d" 'FAIL: normal restart: cap verified before the route')" ok
	# FAIL: a forced cap-write failure is ignored (route stays on)
	d=$(initcase init_ignore ignoreforce)
	doha_expect init_ignore_state "$(has "$d" 'FAIL: forced: state capfail')" ok
	doha_expect init_ignore_route "$(has "$d" 'FAIL: forced: speaker route off')" ok
	doha_expect init_ignore_log "$(has "$d" "FAIL: forced: no 'speaker route on' in the log")" ok
	# FAIL: USB audio not kept off card 0; a mixer value unset
	d=$T/init_misc; rm -rf "$d"; fake_env "$d"; cp "$FX/mixer-init.txt" "$d/st/mixer.txt"
	echo ok > "$d/st/prop.vendor.doha.audio.mixer"; echo "quiet foo=bar" > "$d/root/proc/cmdline"
	grep -v '^SPK Digital PCM Volume: ' "$d/st/mixer.txt" > "$d/st/m"; mv "$d/st/m" "$d/st/mixer.txt"
	ST=$d/st STBIN=$d/bin FX=$FX DOHA_ROOT=$d/root PATH=$d/bin:$PATH sh "$d/bin/svc-run"; : > "$d/st/started"
	run_script "$d" audio-init-check.sh
	doha_expect init_misc_usb "$(has "$d" 'FAIL: USB audio kept off card 0')" ok
	# the vendor.doha.audio.mixer state stays ok in this case, so the first failure is the missing control
	doha_expect init_misc_mixer "$(has "$d" 'FAIL: mixer values')" ok
	# FAIL: no ADSP remoteproc
	d=$(initcase init_noadsp); echo modem > "$d/root/sys/class/remoteproc/remoteproc1/name"
	d=$T/init_noadsp; run_script "$d" audio-init-check.sh
	doha_expect init_noadsp_line "$(has "$d" 'FAIL: no adsp remoteproc')" ok
	doha_expect init_noadsp_rc "$(cat "$d/rc")" 1
	# unreadable /sys name: INCONCLUSIVE (rc 3), not FAIL
	d=$(initcase init_sysunread); rm "$d/root/sys/class/remoteproc/remoteproc1/name"
	d=$T/init_sysunread; run_script "$d" audio-init-check.sh
	doha_expect init_sysunread_line "$(has "$d" 'INCONCLUSIVE: .*remoteproc1/name unreadable')" ok
	doha_expect init_sysunread_nofail "$(has "$d" '^FAIL')" no
	doha_expect init_sysunread_rc "$(cat "$d/rc")" 3
	# FAIL: init property unset (mixer state empty): service not running either
	d=$T/init_unset; rm -rf "$d"; fake_env "$d"; cp "$FX/mixer-init.txt" "$d/st/mixer.txt"; rm "$d/st/prop.init.svc.doha-audio-init"
	run_script "$d" audio-init-check.sh
	doha_expect init_unset_service "$(has "$d" 'FAIL: service running')" ok
	doha_expect init_unset_state "$(has "$d" 'FAIL: mixer state ok')" ok
	# no sound card at all: card() fails, every card check fails
	d=$T/init_nocard; rm -rf "$d"; fake_env "$d"; rm "$d/root/proc/asound/Motoroladoha"; cp "$FX/mixer-init.txt" "$d/st/mixer.txt"
	run_script "$d" audio-init-check.sh
	doha_expect init_nocard_line "$(has "$d" 'FAIL: card Motorola-doha is card 0')" ok
	doha_expect init_nocard_rc "$(cat "$d/rc")" 1
	# refused: not root, rc 2
	d=$(initcase init_nonroot nonroot)
	doha_expect init_nonroot "$(cat "$d/rc") $(has "$d" '^REFUSED: not root')" "2 ok"
	# mixer unreadable (tinymix cannot open it): INCONCLUSIVE rc 3, no FAIL, ordering not passed
	d=$(initcase init_tmunread tmunread)
	doha_expect init_tmunread_rc "$(cat "$d/rc")" 3
	doha_expect init_tmunread_nofail "$(has "$d" '^FAIL')" no
	doha_expect init_tmunread_values "$(has "$d" 'INCONCLUSIVE: mixer values')" ok
	doha_expect init_tmunread_order "$(has "$d" 'INCONCLUSIVE: normal restart: cap verified before the route: log order ok, but no mixer sample')" ok
	# logcat / dmesg unreadable: INCONCLUSIVE
	d=$(initcase init_nologcat nologcat)
	doha_expect init_nologcat "$(cat "$d/rc") $(has "$d" 'INCONCLUSIVE: boot: kernel log')" "3 ok"
	d=$(initcase init_nodmesg nodmesg)
	doha_expect init_nodmesg "$(cat "$d/rc") $(has "$d" 'INCONCLUSIVE: normal restart: cap verified before the route: no kernel log')" "3 ok"
	doha_expect init_nodmesg_nofail "$(has "$d" '^FAIL')" no
	# the cap comes from doha-audio-init's script: readback above it FAILs, at or below passes
	d=$(initcase init_cap_low); sed -i 's/^DIGITAL_CAP=.*/DIGITAL_CAP=700/' "$d/init-script"; run_script "$d" audio-init-check.sh
	doha_expect init_cap_low "$(cat "$d/rc") $(has "$d" 'SPK Digital PCM Volume: 769, above the init cap 700')" "1 ok"
	d=$(initcase init_cap_high); sed -i 's/^DIGITAL_CAP=.*/DIGITAL_CAP=800/' "$d/init-script"; run_script "$d" audio-init-check.sh
	doha_expect init_cap_high_rc "$(cat "$d/rc")" 0
	d=$(initcase init_cap_gone); rm "$d/init-script"; run_script "$d" audio-init-check.sh
	doha_expect init_cap_gone "$(cat "$d/rc") $(has "$d" 'the cap is not readable')" "3 ok"
	# independent ordering signal: route on with the gain at the codec default (817) is seen by sampling
	d=$(initcase init_loud loud)
	doha_expect init_loud "$(cat "$d/rc") $(has "$d" 'FAIL: normal restart: cap verified before the route: mixer sampled while waiting: +route on with digital gain 817 above the cap 769') $(has "$d" 'above the init cap 769')" "1 ok ok"
	# a 10-digit gain wraps negative in the phone's 32-bit test: never "below the cap" (#256, #366)
	d=$(initcase init_huge huge)
	doha_expect init_huge "$(cat "$d/rc") $(has "$d" 'not a number I can compare') $(has "$d" '^PASS: mixer values')" "1 ok no"
	d=$(initcase init_cap_huge); sed -i 's/^DIGITAL_CAP=.*/DIGITAL_CAP=3000000000/' "$d/init-script"; run_script "$d" audio-init-check.sh
	doha_expect init_cap_huge "$(has "$d" 'the cap is not readable') $(has "$d" '^PASS: mixer values')" "ok no"
	d=$(initcase init_cap_octal); sed -i 's/^DIGITAL_CAP=.*/DIGITAL_CAP=0769/' "$d/init-script"; run_script "$d" audio-init-check.sh
	doha_expect init_cap_octal "$(has "$d" 'the cap is not readable') $(has "$d" '^PASS: mixer values')" "ok no"
	# the service cannot be started again: forced restart inconclusive, restore fails loudly (rc 1)
	d=$(initcase init_startfail startfail)
	doha_expect init_startfail "$(cat "$d/rc") $(has "$d" '^NOT RESTORED: service doha-audio-init stopped') $(has "$d" '^INCONCLUSIVE: forced restart')" "4 ok ok"
	doha_expect init_startfail_verdict "$(tail -1 "$d/out.txt" | sed "s/.*: //")" "NOT RESTORED"
	# NOT RESTORED (4) beats FAIL (1): the route never comes on AND the restore fails
	d=$(initcase init_rb_fail startfail routeoff)
	doha_expect init_rb_beats_fail "$(cat "$d/rc") $(has "$d" '^FAIL') $(has "$d" '^NOT RESTORED')" "4 ok ok"
	d=$(initcase init_startfail2 startfail)
	doha_expect init_startfail_prop "$(cat "$d/st/prop.vendor.doha.audio.test_cap_fail")" 0
	# silent: nothing played or recorded; the script has no tool for it
	doha_expect init_silent "$(grep -c '^doha_audiotest\|^tinycap\|^tinyplay' "$d/st/log")" 0
	doha_expect init_silent_static "$(grep -v '^#' "$ANDROID/audio-init-check.sh" | grep -cE 'tinyplay|keyevent|set-volume|pkill|tinymix.* -D [^ ]* [^-]|adb ')" 0
	# interrupted during the forced phase: INT, then a second signal at once; state restored
	for sig in "INT_TERM:130" "HUP:129"; do
		d=$(NORUN=1 initcase "init_sig_${sig%%:*}" hangstop)
		sigrun "$d" "$(echo "${sig%:*}" | tr _ " ")" stopmarker
		doha_expect "init_sig_${sig%%:*}_rc" "$(cat "$d/rc")" "${sig#*:}"
		doha_expect "init_sig_${sig%%:*}_restored" "$(cat "$d/st/prop.vendor.doha.audio.test_cap_fail") $(cat "$d/st/prop.vendor.doha.audio.mixer") $(has "$d" '^restore: test_cap_fail service-restart')" "0 ok ok"
	done
	# interrupted with the ADSP stopped: it is started again
	d=$(NORUN=1 initcase init_sig_adsp hangadsp)
	sigrun "$d" HUP adspmarker
	doha_expect init_sig_adsp "$(cat "$d/rc") $(cat "$d/root/sys/class/remoteproc/remoteproc1/state") $(has "$d" '^restore: adsp') $(cat "$d/st/prop.vendor.doha.audio.mixer")" "129 running ok ok"
}
# PIPE: the reader goes away (what `timeout` killing adb does to the phone script's
# stdout) while the forced phase hangs; the next write hits SIGPIPE, the script
# restores, logs to DOHA_AUDIO_INIT_LOG and exits 141
t_audioinit_pipe() {
	local d
	d=$(NORUN=1 initcase init_pipe hangstop)
	rm -f "$d/st/stopmarker"
	( DOHA_AUDIO_SELFTEST=1 DOHA_AUDIO_GATE_WAIT=2 DOHA_AUDIO_PTMO=10 ST=$d/st STBIN=$d/bin FX=$FX DOHA_ROOT=$d/root DOHA_AUDIO_INIT_SCRIPT=$d/init-script DOHA_AUDIO_INIT_LOG=$d/log.txt \
		PATH=$d/bin:$PATH sh "$ANDROID/audio-init-check.sh" 2>&1 </dev/null; echo $? > "$d/rc" ) | ( while read -r l; do [ -e "$d/st/stopmarker" ] && break; done ) &
	# the reader leaves once the forced phase's stop has begun; the script's next write fails
	wait $!
	doha_expect init_pipe_rc "$(cat "$d/rc")" 141
	doha_expect init_pipe_restored "$(cat "$d/st/prop.vendor.doha.audio.test_cap_fail") $(cat "$d/st/prop.vendor.doha.audio.mixer") $(grep -c '^restore: test_cap_fail service-restart' "$d/log.txt")" "0 ok 1"
}
# sigrun dir "SIG..." marker: runs the script in the background with INT/HUP at default
# (a background shell ignores them and could not trap), sends the signals once the
# fake command has created the marker, waits.
sigrun() {
	local d=$1 sigs=$2 m=$3 pid i s
	rm -f "$d/st/$m"
	DOHA_AUDIO_SELFTEST=1 DOHA_AUDIO_GATE_WAIT=2 DOHA_AUDIO_PTMO=10 ST=$d/st STBIN=$d/bin FX=$FX DOHA_ROOT=$d/root DOHA_AUDIO_INIT_SCRIPT=$d/init-script \
		PATH=$d/bin:$PATH env --default-signal=INT,HUP,TERM sh "$ANDROID/audio-init-check.sh" > "$d/out.txt" 2>&1 </dev/null &
	pid=$!
	for i in $(seq 100); do [ -e "$d/st/$m" ] && break; /bin/sleep 0.1; done
	for s in $sigs; do kill -$s $pid; done
	wait $pid; echo $? > "$d/rc"
}

# ---- audio-check.sh ---------------------------------------------------------
t_audio() {
	local d
	d=$(newcase audio_pass); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"
	echo ok > "$d/st/prop.vendor.doha.audio.mixer"; echo 0 > "$d/st/prop.vendor.doha.audio.card"
	echo 4 > "$d/st/prop.ro.hardware.audio.tinyalsa.period_count"
	run_script "$d" audio-check.sh
	doha_expect audio_pass_rc "$(cat "$d/rc")" 0
	doha_expect audio_pass_no_fail "$(has "$d" '^FAIL|tinymix failed')" no
	doha_expect audio_pass_init_line "$(has "$d" '^doha-audio-init: running, mixer ok, card 0, setups 1')" ok
	doha_expect audio_pass_route "$(has "$d" '^PRI_MI2S_RX Audio Mixer MultiMedia2: On')" ok
	doha_expect audio_pass_gain "$(has "$d" '^SPK Digital PCM Volume: 769')" ok
	doha_expect audio_pass_policy "$(has "$d" 'Speaker.*AUDIO_DEVICE_OUT_SPEAKER')" ok
	doha_expect audio_pass_pids "$(has "$d" '^audioserver 611 -> 611, HAL 601 -> 601')" ok
	doha_expect audio_pass_volume "$(has "$d" 'music volume: was 15, test step 1, now 1 \(cap 2\)')" ok
	doha_expect audio_pass_verdict "$(has "$d" '^RESULT: PASS')" ok
	# quiet: -40 dBFS, 2 x 600 ms, music volume only 1 during the run, then back to 15
	doha_expect audio_pass_tone_args "$(grep '^doha_audiotest play' "$d/st/log" | sort -u)" "doha_audiotest play -a -40 -n 2 -t 600 -p 300"
	doha_expect audio_pass_volume_calls "$(grep set-volume "$d/st/cmdlog" | tr '\n' ' ')" "audio set-volume 3 1 audio set-volume 3 15 "
	doha_expect audio_pass_volume_restored "$(cat "$d/st/vol")" 15
	# amp gain 769 is above the quiet cap: lowered for the run, put back
	doha_expect audio_pass_gain_restored "$(grep '^SPK Digital PCM Volume: ' "$d/st/mixer.txt")" "SPK Digital PCM Volume: 769"
	doha_expect audio_pass_routes_restored "$(grep -E '^(SPK ASP TX[12] Source|ASP1TX[12] Input 1|MultiMedia1 Mixer (PRI_MI2S_TX|TX_CODEC_DMA_TX_3)): ' "$d/st/mixer.txt" | sort | tr '\n' ' ' | sed 's/: On/: 1/g; s/: Off/: 0/g')" "ASP1TX1 Input 1: None ASP1TX2 Input 1: None MultiMedia1 Mixer PRI_MI2S_TX: 1 MultiMedia1 Mixer TX_CODEC_DMA_TX_3: 1 SPK ASP TX1 Source: VMON SPK ASP TX2 Source: IMON "
	doha_expect audio_pass_no_warning "$(has "$d" '^WARNING')" no
	# the fake test tool and tinycap only logged: three tones, two recordings, one capture
	doha_expect audio_pass_tools "$(grep -c '^doha_audiotest play' "$d/st/log") $(grep -c '^doha_audiotest record' "$d/st/log") $(grep -c '^tinycap' "$d/st/log")" "3 2 1"
	doha_expect audio_pass_no_tmp_orphans "$(has "$d" 'NOT RESTORED')" no
	# FAIL: speaker route missing: the dump shows it (the verdict is the host's)
	d=$(newcase audio_noroute); sed 's/^\(PRI_MI2S_RX Audio Mixer MultiMedia2\): On/\1: Off/' "$FX/mixer-audio-check.txt" > "$d/st/mixer.txt"
	run_script "$d" audio-check.sh
	doha_expect audio_noroute_dump "$(has "$d" '^PRI_MI2S_RX Audio Mixer MultiMedia2: Off')" ok
	# FAIL: a mixer write fails
	d=$(newcase audio_mixfail); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; echo "SPK ASP TX1 Source=IMON" > "$d/st/failw"
	run_script "$d" audio-check.sh
	doha_expect audio_mixfail_line "$(has "$d" 'tinymix failed: SPK ASP TX1 Source = IMON')" ok
	doha_expect audio_mixfail_rc "$(cat "$d/rc")" 3
	doha_expect audio_mixfail_verdict "$(has "$d" '^RESULT: INCONCLUSIVE')" ok
	# FAIL: no sound card: stops before any tone
	d=$(newcase audio_nocard); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; rm "$d/root/proc/asound/Motoroladoha"
	run_script "$d" audio-check.sh
	doha_expect audio_nocard_rc "$(cat "$d/rc")" 1
	doha_expect audio_nocard_line "$(has "$d" '^FAIL: no Motorola-doha sound card')" ok
	doha_expect audio_nocard_silent "$(grep -c . "$d/st/log")" 0
	# a refused run writes nothing: unreadable music volume, unreadable control
	d=$(newcase audio_novol); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; : > "$d/st/novol"; cp "$d/st/mixer.txt" "$d/mixer.before"
	run_script "$d" audio-check.sh
	doha_expect audio_novol_rc "$(cat "$d/rc")" 2
	doha_expect audio_novol_line "$(has "$d" '^REFUSED: music volume unreadable')" ok
	doha_expect audio_novol_no_write "$(cmp -s "$d/mixer.before" "$d/st/mixer.txt" && echo same || echo changed) $(grep -c . "$d/st/log") $(grep -c set-volume "$d/st/cmdlog")" "same 0 0"
	doha_expect audio_novol_no_none "$(has "$d" 'None$')" no
	# speaker protection not ready (nofw, empty): WARN, refused, nothing written, no tone (#366)
	for st in nofw '' stale; do
		d=$(newcase audio_spk_${st:-empty}); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; cp "$d/st/mixer.txt" "$d/mixer.before"
		case $st in
		nofw) echo nofw > "$d/st/prop.vendor.doha.audio.spkprot"; echo 3:nofw > "$d/st/prop.vendor.doha.audio.spkprot_final"; w='nofw final=3:nofw gen=3' ;;
		'') : > "$d/st/prop.vendor.doha.audio.spkprot"; rm -f "$d/st/prop.vendor.doha.audio.spkprot_final"; w='unset final=unset gen=3' ;;
		stale) echo 2:ready > "$d/st/prop.vendor.doha.audio.spkprot_final"; w='ready final=2:ready gen=3' ;; # plain ready from a stale apply
		esac
		run_script "$d" audio-check.sh
		doha_expect audio_spk_${st:-empty}_rc "$(cat "$d/rc") $(has "$d" "^WARN spkprot=$w: speaker playback unprotected") $(has "$d" '^REFUSED: vendor.doha.audio.spkprot_final is not <spkprot_gen>:ready')" "2 ok ok"
		doha_expect audio_spk_${st:-empty}_no_write "$(cmp -s "$d/mixer.before" "$d/st/mixer.txt" && echo same || echo changed) $(grep -c . "$d/st/log") $(cat "$d/st/cmdlog" 2>/dev/null | grep -c set-volume)" "same 0 0"
	done
	d=$(newcase audio_noread); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; echo "SPK ASP TX1 Source" > "$d/st/noread"; cp "$d/st/mixer.txt" "$d/mixer.before"
	run_script "$d" audio-check.sh
	doha_expect audio_noread_rc "$(cat "$d/rc")" 2
	doha_expect audio_noread_no_write "$(cmp -s "$d/mixer.before" "$d/st/mixer.txt" && echo same || echo changed) $(grep -c . "$d/st/log") $(grep -c set-volume "$d/st/cmdlog")" "same 0 0"
	d=$(newcase audio_nobias); grep -v '^ASP1TX1 Input 1' "$FX/mixer-audio-check.txt" > "$d/st/mixer.txt"
	run_script "$d" audio-check.sh
	doha_expect audio_noasp_rc "$(cat "$d/rc")" 2
	# a restore that does not stick is reported and changes the exit code
	d=$(newcase audio_stuck); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; echo "SPK ASP TX1 Source=VMON" > "$d/st/failw"
	run_script "$d" audio-check.sh
	doha_expect audio_stuck_rc "$(cat "$d/rc")" 1
	doha_expect audio_stuck_line "$(has "$d" '^NOT RESTORED:SPK ASP TX1 Source \(was VMON\)')" ok
	d=$(newcase audio_volstuck); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; : > "$d/st/volstuck"
	run_script "$d" audio-check.sh
	# the volume never reaches the quiet step (stays 15): no tone at all, and nothing to restore
	doha_expect audio_volstuck_no_tone "$(grep -c '^doha_audiotest play' "$d/st/log") $(cat "$d/rc") $(has "$d" 'above cap 2: no tone')" "0 3 ok"
	# a start gain that the phone's 32-bit -gt would read as negative or octal: refused, nothing written, no tone (#256, #366)
	for bad in 3000000000 0900 4294967296 12345678; do
		d=$(newcase audio_gain_$bad); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"
		sed -i "s/^SPK Digital PCM Volume: .*/SPK Digital PCM Volume: $bad/" "$d/st/mixer.txt"; cp "$d/st/mixer.txt" "$d/mixer.before"
		run_script "$d" audio-check.sh
		doha_expect audio_gain_$bad "$(cat "$d/rc") $(has "$d" '^REFUSED: SPK Digital PCM Volume unreadable') $(cmp -s "$d/mixer.before" "$d/st/mixer.txt" && echo same || echo changed) $(grep -c . "$d/st/log")" "2 ok same 0"
	done
	d=$(newcase audio_volhuge); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; : > "$d/st/volhuge"
	run_script "$d" audio-check.sh
	doha_expect audio_volhuge "$(grep -c '^doha_audiotest play' "$d/st/log") $(cat "$d/rc") $(has "$d" 'music volume unreadable after the write: no tone')" "0 1 ok" # rc 1: the fake keeps the huge value, so the restore does not stick
	# no WAV data: inconclusive
	d=$(newcase audio_nowav); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; : > "$d/st/nowav"
	run_script "$d" audio-check.sh
	doha_expect audio_nowav_rc "$(cat "$d/rc") $(has "$d" 'no WAV data in .*imon.wav')" "3 ok"
	# an audio process that restarted is a FAIL
	d=$(newcase audio_restart); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"
	printf '#!/bin/sh\nn=$(cat "$ST/n" 2>/dev/null || echo 0); echo $((n+1)) > "$ST/n"\necho $((600+n))\n' > "$d/bin/pidof"
	run_script "$d" audio-check.sh
	doha_expect audio_restart_rc "$(cat "$d/rc") $(has "$d" 'FAIL: audioserver or the HAL restarted')" "1 ok"
	# a hung player that ignores TERM ends by the phone-side bound (timeout -k), restored, inconclusive
	d=$(newcase audio_hangterm); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; : > "$d/st/hangterm"
	local t0=$SECONDS
	PTMO_T=1 run_script "$d" audio-check.sh
	doha_expect audio_hangterm "$(cat "$d/rc") vol$(cat "$d/st/vol") $([ $((SECONDS - t0)) -lt 40 ] && echo bounded)" "3 vol15 bounded"
	# signals while a tone plays: restored, signal status, no orphans; a second signal does not interrupt it
	local sig sn rcexp
	for sig in INT TERM HUP; do
		d=$(newcase audio_sig_$sig); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; : > "$d/st/hang"
		DOHA_AUDIO_SELFTEST=1 DOHA_AUDIO_PTMO=30 ST=$d/st STBIN=$d/bin FX=$FX DOHA_ROOT=$d/root DOHA_AUDIO_INIT_SCRIPT=$d/init-script DOHA_AUDIO_DIR=$d/out DOHA_AUDIOTEST=$d/bin/doha_audiotest \
			PATH=$d/bin:$PATH env --default-signal=INT,HUP,TERM sh "$ANDROID/audio-check.sh" > "$d/out.txt" 2>&1 </dev/null &
		sn=$!
		for i in $(seq 100); do grep -q '^doha_audiotest play' "$d/st/log" 2>/dev/null && break; /bin/sleep 0.1; done
		kill -$sig $sn; kill -$sig $sn 2>/dev/null
		wait $sn; echo $? > "$d/rc"
		case $sig in INT) rcexp=130 ;; TERM) rcexp=143 ;; HUP) rcexp=129 ;; esac
		doha_expect audio_sig_${sig}_rc "$(cat "$d/rc")" $rcexp
		doha_expect audio_sig_${sig}_restored "vol$(cat "$d/st/vol") $(echo $(grep '^SPK Digital PCM Volume: ' "$d/st/mixer.txt")) $(echo $(grep '^SPK ASP TX1 Source: ' "$d/st/mixer.txt"))" "vol15 SPK Digital PCM Volume: 769 SPK ASP TX1 Source: VMON"
		doha_expect audio_sig_${sig}_no_orphan "$(kill -0 "$(cat "$d/st/hangpid")" 2>/dev/null && echo alive || echo gone)" gone
	done
	# WARNING: the card is not card 0
	d=$(newcase audio_card1); cp "$FX/mixer-audio-check.txt" "$d/st/mixer.txt"; rm "$d/root/proc/asound/Motoroladoha"; ln -s card1 "$d/root/proc/asound/Motoroladoha"
	run_script "$d" audio-check.sh
	doha_expect audio_card1_warning "$(has "$d" '^WARNING: Motorola-doha is card 1')" ok
}

case ${1:-all} in
audio) t_audio ;;
audioinit) t_audioinit; t_audioinit_pipe ;;
all) t_audio; t_audioinit; t_audioinit_pipe ;;
*) echo "usage: $0 audio|audioinit|all" >&2; exit 2 ;;
esac
doha_summary "audio selftest (${1:-all})"
