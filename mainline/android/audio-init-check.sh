#!/system/bin/sh
# Silent checks of doha-audio-init on the mainline Android product
# (doha_android#194), run as root on the phone by `test-boot.sh
# audioinit`. Plays nothing and opens no PCM: no tinyplay, no mixer raise
# (the script writes no mixer control at all), no volume keys. It only
# restarts the init service (with its forced-failure property) and the
# ADSP's remoteproc; the service then writes the mixer itself.
#  1. boot: the kernel log shows the speaker gain cap set and verified
#     before the speaker route went on (printed as INFO only: a log line
#     the service wrote itself is not evidence); mixer state ok; mixer
#     values, the gain controls at or below the caps doha-audio-init is
#     configured with (DIGITAL_CAP, ANALOG_CAP read from its script,
#     not copied here); USB audio kept off card 0 on the command line;
#  2. forced cap-write failure (vendor.doha.audio.test_cap_fail=1, then
#     a service restart): state capfail, speaker route off; then a
#     normal restart: route on again;
#  3. ADSP restart (stop/start on its remoteproc): the card goes away
#     and comes back, the running service sets the mixer again, values
#     as at boot.
# Every phase that ends with the route on first waits for the speaker
# protection gate (wait_gate, bounded) and checks the state is ready.
# Ordering (cap before route) in phases 2 and 3 passes only if the log
# order is right AND mixer readbacks taken while waiting for the service
# never show the route on with the digital gain above the cap. Sampling
# can miss a short window, so no sample at all (mixer unreadable) is
# INCONCLUSIVE, not PASS.
# Exit status: 0 PASS, 1 FAIL, 2 refused (not root, tools missing),
# 3 INCONCLUSIVE (no FAIL, but a mixer, logcat, dmesg or /sys read or a
# service/ADSP command did not work), 4 NOT RESTORED (something it changed
# could not be put back; beats FAIL, which beats INCONCLUSIVE, which beats
# PASS, like bt-profile-check.sh). 128+n if interrupted. On every exit (also
# INT/TERM/HUP/PIPE, a second signal is ignored while restoring) it puts back
# what it changed: test_cap_fail, the service (stopped or left in capfail) and
# the ADSP; if that did not work the output says NOT RESTORED and what to
# restart. When the host's `timeout` kills `adb shell` the phone script gets
# no signal (no tty): it only notices at its next write, which fails with
# SIGPIPE. So PIPE is trapped: output goes to $LOG (default
# /data/local/tmp/audio-init-check.log) from then on, the restore runs and
# its text lands there, exit 141.
# Each check prints PASS, FAIL or INCONCLUSIVE; the last line counts them.
# `audio-init-check.sh selftest` runs the host selftest (fake commands, no
# phone, no sound; tests/audio-selftest.sh, which starts with
# doha_int_default). DOHA_ROOT only moves the /proc, /sys and /dev paths for
# it; on the phone it is empty.
[ "${1:-}" = selftest ] && exec bash "$(dirname "$0")/tests/audio-selftest.sh" audioinit
R=${DOHA_ROOT:-}
INIT=${DOHA_AUDIO_INIT_SCRIPT:-/vendor/bin/doha-audio-init}
pass=0 fail=0 inc=0
ok() { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
unk() { echo "INCONCLUSIVE: $*"; inc=$((inc + 1)); }
check() { # description command...: rc 0 PASS, 2 INCONCLUSIVE, else FAIL
	local d=$1 rc; shift
	"$@"; rc=$?
	case $rc in 0) ok "$d" ;; 2) unk "$d" ;; *) bad "$d" ;; esac
}
sec() { echo; echo "== $*"; }
to() { local n=$1; shift; timeout -k 2 "$n" "$@"; }
refuse() { echo "REFUSED: $*"; exit 2; }
[ "$(id -u)" = 0 ] || refuse "not root"
for c in getprop setprop tinymix timeout stop start; do
	command -v $c > /dev/null 2>&1 || refuse "no $c"
done
SVC_STOPPED=0 FORCED=0 ADSP_STOPPED= DONE=0 RB= NS=0 SV= DCAP= ACAP=
ORIG_CF=$(getprop vendor.doha.audio.test_cap_fail)
prop() { getprop "vendor.doha.audio.$1"; }
state() { echo "service $(getprop init.svc.doha-audio-init), mixer $(prop mixer), card $(prop card), setups $(prop setups)"; }
wait_mixer() { # seconds state...: until vendor.doha.audio.mixer is one of them;
	# samples the mixer on every turn (see sample)
	local t=$1 i=0 s; shift
	while [ "$i" -lt "$((t * 5))" ]; do
		sample
		for s in "$@"; do [ "$(prop mixer)" = "$s" ] && return 0; done
		sleep 0.2; i=$((i + 1))
	done
	return 1
}
# The speaker route opens only after doha_spk_prot.sh has applied the
# calibration (vendor.doha.audio.spkprot ready, #366: ~25 s after boot, ~10 s
# after a restart), so a sample right after mixer=ok sees the route Off and
# no "speaker route on" log line yet (p1228: 4 FAILs of exactly that).
# wait_gate waits, bounded (GATE_WAIT s, default 120), until the state is final
# and, on ready, the route is On. rc 1: still pending or running at the end.
# A final state other than ready returns at once (the route stays off, the
# check below reports it).
GATE_WAIT=${DOHA_AUDIO_GATE_WAIT:-120}
wait_gate() {
	local i=0 s
	while [ "$i" -lt "$((GATE_WAIT * 5))" ]; do
		sample
		s=$(prop spkprot)
		case $s in
		pending|running|'') ;;
		ready) [ "$(val "PRI_MI2S_RX Audio Mixer MultiMedia2")" = On ] && return 0 ;;
		*) return 0 ;;
		esac
		sleep 0.2; i=$((i + 1))
	done
	return 1
}
gate_ready() { # description: wait for the gate, then the state must be ready
	wait_gate
	check "$1: speaker protection state ready (got '$(prop spkprot)')" [ "$(prop spkprot)" = ready ]
}
# Put back what this run changed. Idempotent; signals are ignored while it
# runs, so a second one cannot cut it short.
restore() {
	trap '' INT TERM HUP PIPE # a failed write (closed pipe) must not stop the restore
	[ "$DONE" = 1 ] && return 0
	DONE=1
	local did=
	if [ "$FORCED" = 1 ]; then
		setprop vendor.doha.audio.test_cap_fail "${ORIG_CF:-0}"
		[ "$(getprop vendor.doha.audio.test_cap_fail)" = "${ORIG_CF:-0}" ] ||
			RB="$RB|test_cap_fail (set vendor.doha.audio.test_cap_fail to ${ORIG_CF:-0})"
		did="$did test_cap_fail"
	fi
	if [ -n "$ADSP_STOPPED" ]; then
		echo start > "$ADSP_STOPPED/state" || RB="$RB|ADSP (echo start > $ADSP_STOPPED/state)"
		did="$did adsp"
		# the running service sets the mixer when the card is back
		wait_mixer 40 ok capfail error wrongcard || RB="$RB|ADSP/service did not settle after the restart (reboot)"
	fi
	if [ "$SVC_STOPPED" = 1 ] || { [ "$FORCED" = 1 ] && [ "$(prop mixer)" != ok ]; }; then
		to 10 stop doha-audio-init
		setprop vendor.doha.audio.mixer restarting
		to 10 start doha-audio-init || RB="$RB|service doha-audio-init stopped (start doha-audio-init)"
		wait_mixer 40 ok capfail error wrongcard
		did="$did service-restart"
	fi
	if [ -n "$did" ]; then
		[ "$(prop mixer)" = ok ] || RB="$RB|service state is $(prop mixer) after the restore (needs 'stop doha-audio-init; start doha-audio-init' or a reboot)"
		echo "restore:$did; $(state)"
	fi
	if [ -n "$RB" ]; then echo "NOT RESTORED: ${RB#|}"; fi
	return 0
}
finish() { # EXIT: keeps the exit status, a failed restore makes it 4
	local rc=$?
	restore
	[ -z "$RB" ] || rc=4
	exit $rc
}
trap finish EXIT
trap 'trap "" INT TERM HUP; exit 130' INT
trap 'trap "" INT TERM HUP; exit 143' TERM
trap 'trap "" INT TERM HUP; exit 129' HUP
LOG=${DOHA_AUDIO_INIT_LOG:-/data/local/tmp/audio-init-check.log}
# the reader is gone: later output goes to the log, then restore and exit
trap 'trap "" INT TERM HUP PIPE; { : >> "$LOG"; } 2> /dev/null && exec >> "$LOG" 2>&1 || exec > /dev/null 2>&1; exit 141' PIPE
# The caps doha-audio-init is configured with (its script's DIGITAL_CAP and
# ANALOG_CAP), not a number kept here
capof() { sed -n "s/^$1=\([0-9][0-9]*\)\([^0-9].*\)\{0,1\}\$/\1/p" "$INIT" 2> /dev/null | head -1; }
DCAP=$(capof DIGITAL_CAP); ACAP=$(capof ANALOG_CAP)
# test -le is 32-bit on the phone and reads a leading 0 as octal (#256, #366):
# a number goes into a cap comparison only if it is plain and short (the cap
# unreadable is INCONCLUSIVE; a gain that is not such a number is never "below the cap")
isnum() { case $1 in ''|*[!0-9]*|0?*) return 1 ;; esac; [ "${#1}" -le 6 ]; }
isnum "$DCAP" || DCAP=; isnum "$ACAP" || ACAP=
# The boot's lines: from logd's kernel buffer, which keeps them longer
# than dmesg's ring buffer (AVC denials wrapped that before the checks
# ran, #194 run 1). rc 2: logcat did not work or showed no such line.
klog() {
	local o
	o=$(to 20 logcat -b kernel -d -v tag 2> /dev/null) || return 2
	o=$(echo "$o" | grep 'doha-audio-init:') || return 2
	echo "$o"
}
# A marker in the kernel log before each step; since STEP prints the
# doha-audio-init lines after it (immune to the ring buffer wrapping)
mark() { echo "audio-init-check $$: $1" > "$R/dev/kmsg" || { unk "no kernel log marker $1 (/dev/kmsg not writable)"; return 1; }; }
since() {
	local o
	o=$(to 20 dmesg 2> /dev/null) || return 2
	o=$(echo "$o" | sed -n "/audio-init-check $$: $1\$/,\$p" | grep 'doha-audio-init:') || return 2
	echo "$o"
}
# by its ALSA id: the name Motorola-doha without the '-'. rc 1: the card is
# not there, 2: /proc/asound unreadable
card() {
	local l
	if l=$(readlink "$R/proc/asound/Motoroladoha"); then echo "${l#card}"; return 0; fi
	[ -r "$R/proc/asound/cards" ] || return 2
	return 1
}
# value of a control; rc 1: no such control (a finding), 2: could not read
val() {
	local c o rc
	c=$(card) || return 2
	o=$(to 5 tinymix -D "$c" -v "$1" 2>&1); rc=$?
	case $o in *"Invalid mixer control"*) echo missing; return 1 ;; esac
	[ "$rc" = 0 ] || { echo "$o" | head -1; return 2; }
	echo "$o" | head -1
}
# An independent signal for the ordering: a mixer readback taken while
# waiting for the service. A violation is the speaker route on with the
# digital gain above the cap. NS counts the readings that worked.
sample() {
	local r d w
	[ -n "$DCAP" ] || return 0
	r=$(val "PRI_MI2S_RX Audio Mixer MultiMedia2") || return 0
	d=$(val "SPK Digital PCM Volume") || return 0
	NS=$((NS + 1))
	[ "$r" = On ] || return 0
	for w in $d; do
		isnum "$w" || { SV="$SV route on with digital gain $d not a number I can compare to the cap $DCAP;"; continue; }
		[ "$w" -le "$DCAP" ] || SV="$SV route on with digital gain $d above the cap $DCAP;"
	done
}
# In a block of doha-audio-init lines (stdin): the first "verified"
# line comes before the first "route on" line. rc 2: no lines at all.
cap_before_route() {
	local b v r
	b=$(cat)
	[ -n "$b" ] || return 2
	v=$(echo "$b" | grep -n 'gain cap set and verified' | head -1 | cut -d: -f1)
	r=$(echo "$b" | grep -n 'speaker route on' | head -1 | cut -d: -f1)
	[ -n "$v" ] && [ -n "$r" ] && [ "$v" -lt "$r" ]
}
# order_check description logrc ns0 sv0: log order (logrc: the rc of
# cap_before_route) AND no violation seen in the samples since ns0/sv0
order_check() {
	local d=$1 lrc=$2 n=$3 v=$4
	case $n in ''|*[!0-9]*) n=$NS ;; esac # not a count: no sample counts as new
	[ "$lrc" = 0 ] || { [ "$lrc" = 2 ] && unk "$d: no kernel log lines to read the order from" || bad "$d: log order wrong"; return; }
	[ "$SV" = "$v" ] || { bad "$d: mixer sampled while waiting: $SV"; return; }
	[ "$((NS - n))" -gt 0 ] || { unk "$d: log order ok, but no mixer sample to confirm it independently"; return; }
	ok "$d (log order, and $((NS - n)) mixer samples without the route on above the cap; sampling can miss a short window)"
}
# The mixer as doha-audio-init sets it, with the route open, i.e. after
# doha_spk_prot.sh reported ready: that run also put the SPK amp's
# protection DSP in the path (#366, backlog 1036: SPK PCM Source DSP, DSP
# RX1/RX2 Source ASPRX1). ASP with the route on means the speaker plays
# without its protection firmware running. rc 1 a wrong or missing value,
# 2 only unreadable ones.
capok() { # control cap
	local v w rc=0
	v=$(val "$1"); case $? in 1) echo "  $1: no such control"; return 1 ;; 2) echo "  $1: unreadable ($v)"; return 2 ;; esac
	[ -n "$2" ] || { echo "  $1: the cap is not readable from $INIT"; return 2; }
	for w in $v; do
		isnum "$w" || { echo "  $1: not a number I can compare: $v"; return 2; }
		[ "$w" -le "$2" ] || { echo "  $1: $v, above the init cap $2"; rc=1; }
	done
	return $rc
}
mixer_ok() {
	local c e v r=0 u=0 x
	for c in "PRI_MI2S_RX Audio Mixer MultiMedia2=On" "ASP2TX1 Input 1=ASP1RX1" \
		"ASP2TX2 Input 1=ASP1RX2" "SPK PCM Source=DSP" \
		"SPK DSP RX1 Source=ASPRX1" "SPK DSP RX2 Source=ASPRX1" \
		"MultiMedia1 Mixer PRI_MI2S_TX=Off" \
		"MultiMedia1 Mixer TX_CODEC_DMA_TX_3=On" "TX DEC0 MUX=SWR_MIC" "TX SMIC MUX0=SWR_MIC0" \
		"TX_AIF1_CAP Mixer DEC0=On" "ADC1 Switch=On" "ADC1_MIXER Switch=On" "ADC1 Volume=8"; do
		e=${c#*=}; c=${c%=*}
		v=$(val "$c"); x=$?
		[ "$x" = 2 ] && { echo "  $c: unreadable ($v)"; u=1; continue; }
		# volume controls may have one value per channel
		case " $v " in *" $e "*) ;; *) echo "  $c: $v, expected $e"; r=1 ;; esac
	done
	for c in "SPK Analog PCM Volume=$ACAP" "SPK Digital PCM Volume=$DCAP"; do
		capok "${c%=*}" "${c#*=}"; x=$?
		[ "$x" = 1 ] && r=1; [ "$x" = 2 ] && u=1
	done
	[ "$r" = 1 ] && return 1
	[ "$u" = 1 ] && return 2
	return 0
}
route_off() { local v; v=$(val "PRI_MI2S_RX Audio Mixer MultiMedia2"); case $? in 2) return 2 ;; esac; [ "$v" = Off ]; }
card_is0() { local c; c=$(card); case $? in 2) return 2 ;; 1) return 1 ;; esac; [ "$c" = 0 ]; }
# rc 0 settled, 1 timeout, 2 stop or start refused (nothing to test)
restart_service() {
	SVC_STOPPED=1
	to 10 stop doha-audio-init || return 2
	setprop vendor.doha.audio.mixer restarting
	to 10 start doha-audio-init || return 2
	SVC_STOPPED=0
	wait_mixer 40 ok capfail error wrongcard
}
# restart_service with the verdict for a failure
restart_or() { # description
	restart_service; case $? in
		0) return 0 ;;
		1) bad "$1: the service did not settle in 40 s"; return 0 ;;
		*) unk "$1: stop/start of doha-audio-init failed"; return 1 ;;
	esac
}

sec boot
gate_ready boot
state
cat "$R/proc/asound/cards" || unk "/proc/asound/cards unreadable"
kl=$(klog) && echo "$kl" || unk "boot: kernel log (logcat -b kernel) unreadable or without doha-audio-init lines"
check "service running" [ "$(getprop init.svc.doha-audio-init)" = running ]
check "card Motorola-doha is card 0" card_is0
check "mixer state ok" [ "$(prop mixer)" = ok ]
b=$(echo "$kl" | sed '/mixer on card/q')
echo "$b" | grep -q 'mixer on card .*, setup 1$' && echo "$b" | cap_before_route
case $? in
0) echo "INFO: boot: the log shows the gain cap set and verified before the speaker route (the service's own line only, no verdict)" ;;
*) echo "INFO: boot: the log does not show the cap before the route, or not at all (service's own lines, no verdict; phases below decide)" ;;
esac
check "mixer values (caps from $INIT: digital ${DCAP:-?}, analog ${ACAP:-?})" mixer_ok
check "USB audio kept off card 0 (cmdline)" grep -q 'snd_usb_audio.index=-2' "$R/proc/cmdline"

forced_phase() {
	sec forced cap-write failure
	mark forced || return
	FORCED=1
	setprop vendor.doha.audio.test_cap_fail 1
	restart_or "forced restart" || return
	state
	since forced
	check "forced: state capfail" [ "$(prop mixer)" = capfail ]
	check "forced: speaker route off" route_off
	local o; o=$(since forced); case $? in
		2) unk "forced: no kernel log lines after the marker" ;;
		*) echo "$o" | grep -q 'speaker route on' &&
			bad "forced: no 'speaker route on' in the log" || ok "forced: no 'speaker route on' in the log" ;;
	esac
	[ -z "$SV" ] || bad "forced: mixer sampled: $SV"
	echo "SPK Digital PCM Volume: $(val "SPK Digital PCM Volume"), route: $(val "PRI_MI2S_RX Audio Mixer MultiMedia2")"
	mark normal || return
	setprop vendor.doha.audio.test_cap_fail "${ORIG_CF:-0}"
	local n0=$NS v0=$SV lrc
	restart_or "normal restart" || return
	FORCED=0
	gate_ready "normal restart"
	state
	since normal | cap_before_route; lrc=$?
	order_check "normal restart: cap verified before the route" "$lrc" $n0 "$v0"
	check "normal restart: state ok" [ "$(prop mixer)" = ok ]
	check "normal restart: mixer values" mixer_ok
}
forced_phase

adsp_phase() {
	sec ADSP restart
	local r= x n=0 u=0 s0 n0 v0 lrc
	for x in "$R"/sys/class/remoteproc/remoteproc*; do
		[ -e "$x" ] || continue
		n=$((n + 1))
		if [ -r "$x/name" ]; then [ "$(cat "$x/name")" = adsp ] && r=$x; else unk "$x/name unreadable"; u=1; fi
	done
	if [ "$n" = 0 ]; then unk "no remoteproc in /sys/class/remoteproc"; return; fi
	[ -n "$r" ] || { [ "$u" = 1 ] || bad "no adsp remoteproc"; return; }
	[ -r "$r/state" ] || { unk "$r/state unreadable"; return; }
	s0=$(prop setups)
	mark adsp || return
	echo "adsp ($r): $(cat "$r/state"), setups $s0"
	ADSP_STOPPED=$r
	echo stop > "$r/state" || { unk "adsp: echo stop > $r/state failed"; ADSP_STOPPED=; return; }
	check "card gone after stop" wait_mixer 20 gone
	echo "adsp: $(cat "$r/state"); cards: $(cat "$R/proc/asound/cards" | tr '\n' ' ')"
	n0=$NS v0=$SV
	echo start > "$r/state" || { unk "adsp: echo start > $r/state failed"; return; }
	wait_mixer 40 ok capfail error wrongcard || bad "after restart: the service did not settle in 40 s"
	ADSP_STOPPED=
	gate_ready "after restart"
	state
	since adsp
	check "after restart: setups went up" [ "$(prop setups)" -gt "$s0" ]
	check "after restart: state ok" [ "$(prop mixer)" = ok ]
	since adsp | cap_before_route; lrc=$?
	order_check "after restart: cap verified before the route" "$lrc" $n0 "$v0"
	check "after restart: mixer values" mixer_ok
	to 20 dmesg | grep -E 'remoteproc|q6|apr|ASoC|Unable to handle|Oops|BUG' | tail -20
}
adsp_phase

restore
rc=0; verdict=PASS
if [ -n "$RB" ]; then rc=4; verdict="NOT RESTORED"
elif [ "$fail" -gt 0 ]; then rc=1; verdict=FAIL
elif [ "$inc" -gt 0 ]; then rc=3; verdict=INCONCLUSIVE; fi
echo
echo "RESULT: $pass pass, $fail fail, $inc inconclusive: $verdict"
exit $rc
