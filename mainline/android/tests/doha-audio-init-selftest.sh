#!/bin/bash
# Host selftest of rootdir/audio/doha-audio-init.sh (doha_android#87/#366,
# backlog 507): the script that sets the speaker gain cap before any route can
# play (owner rule: no loud sounds from the phone). It runs under `sh` with its
# DOHA_AUDIO_* overrides (tinymix, /proc/asound, remoteproc, /dev/snd) pointing
# into a temp dir. A fake tinymix keeps the control values in files and logs
# every call; fake getprop/setprop log; a fake `sleep` is the clock: it runs a
# scripted event at a given sleep count (card appears, card re-registered,
# card gone) and kills the script's endless loop after STOP_AT sleeps.
# Touches no phone and plays nothing.
# Run: bash mainline/android/tests/doha-audio-init-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../device/motorola/amogus_doha_mainline/rootdir/audio/doha-audio-init.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
cat > "$t/bin/tinymix" <<'D'
#!/bin/sh
# tinymix -D CARD [-v] CONTROL [VALUE]; state in $TD/ctl/<name>
shift 2
if [ "$1" = -v ]; then
	echo "R $2" >> "$TD/mix"
	[ "$2" = "$RB_EMPTY" ] && exit 0
	[ "$2" = "$RB_FAIL" ] && exit 1
	[ "$2" = "$RB_WRONG" ] && { echo "0 0"; exit 0; }
	[ "$2" = "$RB_ONECH" ] && { echo "769 0"; exit 0; }
	[ -n "$NO_HPH" ] && case $2 in RX_RX*) exit 2 ;; esac
	# the amp firmware's CAL_* controls exist only while loaded (see Preload below)
	case $2 in *CAL_*) [ -e "$TD/ctl/$2" ] || exit 1 ;; esac
	cat "$TD/ctl/$2" 2>/dev/null || echo 0
	exit 0
fi
echo "W $1 = $2" >> "$TD/mix"
[ -n "$W_FAIL" ] && case "$1" in "$W_FAIL"*) exit 1 ;; esac
# Written through for the integration run (doha_spk_prot.sh apply): CAL_* take
# four byte arguments and read back as " %02x" bytes like the real tinymix;
# Preload 1 loads the firmware, which creates the CAL_* controls.
case $1 in
*CAL_*)
	c=$1; shift
	[ -e "$TD/ctl/$c" ] || exit 2
	[ $# = 4 ] || exit 1
	v=
	for b in "$@"; do v="$v $(printf '%02x' "$b")"; done
	echo "${v# }" > "$TD/ctl/$c"; exit 2 ;;
*Preload*)
	echo "$2" > "$TD/ctl/$1"
	[ "$2" = 1 ] && for k in R AMBIENT STATUS CHECKSUM; do echo "00 00 00 00" > "$TD/ctl/${1% DSP1 Preload Switch} DSP1 Protection cd CAL_$k"; done
	exit 0 ;;
esac
case $1 in SPK*Volume) echo "$2 $2" > "$TD/ctl/$1" ;;
	PRI_MI2S_RX*) [ "$2" = 1 ] && echo On > "$TD/ctl/$1" || echo Off > "$TD/ctl/$1" ;;
	*) echo "$2" > "$TD/ctl/$1" ;; esac
D
cat > "$t/bin/getprop" <<'D'
#!/bin/sh
# properties set by the script (or the simulated apply) read back
if [ -e "$TD/p/$1" ]; then cat "$TD/p/$1"; exit 0; fi
case $1 in ro.vendor.doha.adbkey_build) echo "$P_ADBKEY" ;; vendor.doha.audio.test_cap_fail) echo "$P_CAPFAIL" ;; vendor.doha.audio.hph_volume) echo "$P_HPH" ;; esac
D
cat > "$t/bin/setprop" <<'D'
#!/bin/sh
echo "$1 $2" >> "$TD/props"
echo "$2" > "$TD/p/$1"
# The simulated doha_spk_prot apply: init starts it when mixer becomes ok.
# It reads the generation then and reports the state in $TD/auto (P_SPK at
# first, changed by auto_<state> events): pending/empty = never reports,
# running = still running, else final state "<gen>:<state>" plus the plain one.
if [ "$1" = vendor.doha.audio.mixer ] && [ "$2" = ok ]; then
	st=$(cat "$TD/auto" 2>/dev/null); g=$(cat "$TD/p/vendor.doha.audio.spkprot_gen" 2>/dev/null)
	case $st in
	pending | '') ;;
	real) ( PATH=$TD/bin2:$PATH sh "$SPK_SCRIPT" apply ) > "$TD/apply.out" 2>&1 ;;
	running) echo running > "$TD/p/vendor.doha.audio.spkprot" ;;
	*) echo "$st" > "$TD/p/vendor.doha.audio.spkprot"; echo "$g:$st" > "$TD/p/vendor.doha.audio.spkprot_final" ;;
	esac
fi
D
mkdir "$t/bin2"; printf '#!/bin/sh\nexit 0\n' > "$t/bin2/sleep"; printf '#!/bin/sh\nexit 0\n' > "$t/bin2/log"; chmod +x "$t/bin2"/*
SPK_SCRIPT=$here/../device/motorola/amogus_doha_mainline/rootdir/doha_spk_prot.sh
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
n=$(cat "$TD/nsleep" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$TD/nsleep"
for e in $EVENTS; do [ "${e%%:*}" = "$n" ] && . "$TD/ev_${e#*:}.sh"; done
[ "$n" -ge "$STOP_AT" ] && kill -9 $PPID
exit 0
D
chmod +x "$t/bin"/*
# auto_<state> events change what the simulated apply reports for the setups
# from that sleep on, e.g. ready at boot and calfail after an ADSP restart.
# stale_ready: an apply of the previous generation finishes late and writes
# ready (final state stamped with the old generation)
for st in ready calfail dspon pending; do echo "echo $st > \"\$TD/auto\"" > "$t/ev_auto_$st.sh"; done
cat > "$t/ev_stale_ready.sh" <<'D'
g=$(cat "$TD/p/vendor.doha.audio.spkprot_gen"); echo "$((g-1)):ready" > "$TD/p/vendor.doha.audio.spkprot_final"; echo ready > "$TD/p/vendor.doha.audio.spkprot"
D
# events: appear (card 0 shows up), rereg (control node recreated: new inode),
# vanish (card removed), card1 (appears as card 1)
cat > "$t/ev_appear.sh" <<'D'
mkdir -p "$TD/snd" "$TD/asound"; : > "$TD/snd/controlC0"; ln -sfn card0 "$TD/asound/Motoroladoha"
D
cat > "$t/ev_rereg.sh" <<'D'
rm -f "$TD/snd/controlC0"; : > "$TD/snd/controlC0"
D
cat > "$t/ev_vanish.sh" <<'D'
rm -f "$TD/snd/controlC0" "$TD/asound/Motoroladoha"
D
cat > "$t/ev_card1.sh" <<'D'
mkdir -p "$TD/snd" "$TD/asound"; : > "$TD/snd/controlC1"; ln -sfn card1 "$TD/asound/Motoroladoha"
D
# run: case in the variables CARD (appear|card1|none), EVENTS, STOP_AT, W_FAIL,
# RB_*, P_*, ADSP (offline|running)
run() {
	rm -rf "$t/p" "$t/auto" "$t/ctl" "$t/snd" "$t/asound" "$t/rp" "$t/mix" "$t/props" "$t/nsleep"
	mkdir -p "$t/p"; echo "$P_SPK" > "$t/auto"
	mkdir -p "$t/ctl" "$t/rp/remoteproc0" "$t/rp/remoteproc1" "$t/snd" "$t/asound"
	echo adsp > "$t/rp/remoteproc0/name"; echo "${ADSP:-offline}" > "$t/rp/remoteproc0/state"
	echo cdsp > "$t/rp/remoteproc1/name"; echo offline > "$t/rp/remoteproc1/state"
	echo Off > "$t/ctl/PRI_MI2S_RX Audio Mixer MultiMedia2"
	TD=$t
	if [ "$P_SPK" = real ]; then
		rm -rf "$t/fw" "$t/cal"; mkdir "$t/fw" "$t/cal"
		for a in spk rcv; do echo x > "$t/fw/cs35l41-dsp1-spk-prot-doha-$a.wmfw"; echo x > "$t/fw/cs35l41-dsp1-spk-prot-doha-$a.bin"; printf 5432 > "$t/cal/${a}_cal_r"; printf 23 > "$t/cal/${a}_ambient"; done
		echo "/dev/x /mnt/x ext4 ro 0 0" > "$t/mounts"; : > "$t/kmsg"
	fi
	case ${CARD:-appear} in appear) . "$t/ev_appear.sh" ;; card1) . "$t/ev_card1.sh" ;; esac
	{ ( TD=$t EVENTS=$EVENTS STOP_AT=${STOP_AT:-3} W_FAIL=$W_FAIL RB_EMPTY=$RB_EMPTY RB_FAIL=$RB_FAIL \
	  RB_WRONG=$RB_WRONG NO_HPH=$NO_HPH P_HPH=$P_HPH RB_ONECH=$RB_ONECH P_ADBKEY=$P_ADBKEY P_CAPFAIL=$P_CAPFAIL P_SPK=$P_SPK SPK_SCRIPT=$SPK_SCRIPT TINYMIX=$t/bin/tinymix DOHA_SPK_MNT=/mnt/x DOHA_SPK_MOUNTS=$t/mounts DOHA_SPK_KMSG=$t/kmsg DOHA_SPK_CARD=0 DOHA_SPK_FW_DIR=$t/fw DOHA_SPK_CAL_DIR=$t/cal DOHA_AUDIO_GATE_TICKS=${GATE_TICKS:-3} PATH=$t/bin:$PATH \
	  DOHA_AUDIO_TINYMIX=$t/bin/tinymix DOHA_AUDIO_ASOUND=$t/asound \
	  DOHA_AUDIO_REMOTEPROC=$t/rp DOHA_AUDIO_DEVSND=$t/snd sh "$script" > "$t/out" 2>&1 ); } 2>/dev/null
	touch "$t/mix" "$t/props"
}
SPK_DEFAULT=ready
clr() { P_SPK=$SPK_DEFAULT; unset CARD EVENTS STOP_AT W_FAIL RB_EMPTY RB_FAIL RB_WRONG RB_ONECH P_ADBKEY P_CAPFAIL GATE_TICKS ADSP NO_HPH P_HPH; }
mixer() { grep '^vendor.doha.audio.mixer' "$t/props" | tail -1 | cut -d' ' -f2; }
lastprop() { grep "^vendor.doha.audio.$1 " "$t/props" | tail -1; }
ROUTE="PRI_MI2S_RX Audio Mixer MultiMedia2"
RW="W $ROUTE = "
amp() { grep -c '^W ASP2TX\|^W SPK PCM' "$t/mix"; }   # writes of the amp path

# (a plain file as remoteproc "state": the "start" write stays in it)
# 1. all fine: ADSP started, cap values are the documented ones (analog 10 =
# 10.5 dB, digital 769 = -6 dB, docs/mainline/AUDIO.md), gate off first, then
# caps and their readbacks, only then the amp path and the route switch on
clr; run
doha_expect ok_adsp_start_written "$(cat "$t/rp/remoteproc0/state")" start
doha_expect ok_other_rproc_untouched "$(cat "$t/rp/remoteproc1/state")" offline
doha_expect ok_state "$(mixer)" ok
doha_expect ok_setups "$(lastprop setups)" "vendor.doha.audio.setups 1"
doha_expect ok_analog_cap "$(cat "$t/ctl/SPK Analog PCM Volume")" "10 10"
doha_expect ok_digital_cap "$(cat "$t/ctl/SPK Digital PCM Volume")" "769 769"
doha_expect ok_call_order "$(head -11 "$t/mix" | tr '\n' '|')" \
 "${RW}0|W SPK Analog PCM Volume = 10|W SPK Digital PCM Volume = 769|R SPK Analog PCM Volume|R SPK Digital PCM Volume|W ASP2TX1 Input 1 = ASP1RX1|W ASP2TX2 Input 1 = ASP1RX2|W SPK PCM Source = ASP|W MultiMedia1 Mixer PRI_MI2S_TX = 0|W TX DEC0 MUX = SWR_MIC|W TX SMIC MUX0 = SWR_MIC0|"
doha_expect ok_route_on "$(cat "$t/ctl/$ROUTE")" On
doha_expect ok_route_on_once "$(grep -c "^${RW}1" "$t/mix")" 1
# the route comes last now: after capture setup and the spkprot state (#366)
doha_expect ok_last_write "$(grep '^W ' "$t/mix" | tail -1)" "W $ROUTE = 1"
doha_expect ok_prop_card "$(lastprop card)" "vendor.doha.audio.card 0"

# 1b. headphones (#224): the digital gain and its readback before the
# amplifier's, both before the path, the route last; the speaker is not involved
HPH="RX_CODEC_DMA_RX_0 Audio Mixer MultiMedia4"
hph() { echo "$(lastprop hph | cut -d' ' -f2)|$(cat "$t/ctl/$HPH" 2>/dev/null)|$(cat "$t/ctl/RX_RX0 Digital Volume" 2>/dev/null)|$(mixer)"; }
clr; run
doha_expect hph_ok "$(hph)" "ok|1|64|ok"
doha_expect hph_order "$(grep "^W $HPH\|^. RX_RX\|^. HPH[LR] Volume\|^W HPH[LR]_RDAC" "$t/mix" | sed -n '2,$p' | tr '\n' '|')" \
 "W $HPH = 0|W RX_RX0 Digital Volume = 64|R RX_RX0 Digital Volume|W RX_RX1 Digital Volume = 64|R RX_RX1 Digital Volume|W HPHL Volume = 20|R HPHL Volume|W HPHR Volume = 20|R HPHR Volume|W HPHL_RDAC Switch = 1|W HPHR_RDAC Switch = 1|W $HPH = 1|"
doha_expect hph_mux_zero_first "$(grep '^W RX_MACRO RX[01] MUX' "$t/mix" | sed 's/.*RX\([01]\) MUX = /\1/' | tr '\n' ' ')" "0ZERO 0AIF1_PB 1ZERO 1AIF1_PB "
doha_expect hph_state_order "$(grep '^vendor.doha.audio.hph' "$t/props" | cut -d' ' -f1,2 | sed 's/ [0-9][0-9]*$/ inode/' | tr '\n' '|')" \
 "vendor.doha.audio.hph busy|vendor.doha.audio.hph_card inode|vendor.doha.audio.hph ok|"
clr; P_HPH=84 run; doha_expect hph_property_max "$(hph)" "ok|1|84|ok"
clr; P_HPH=0 run; doha_expect hph_property_zero "$(hph)" "ok|1|0|ok"
for v in 85 124 999 1000 -1 6x "8 4"; do
	clr; P_HPH=$v run; doha_expect "hph_property_refused_${v// /_}" "$(hph)" "ok|1|64|ok"
done
for c in "RX_RX0 Digital" "RX_RX1 Digital" "HPHL Volume" "HPHR Volume"; do
	clr; W_FAIL=$c run
	doha_expect "hph_gain_write_fails_${c// /_}" "$(hph | cut -d'|' -f1,2,4)|$(cat "$t/ctl/$ROUTE")" "off|0|ok|On"
	doha_expect "hph_gain_write_fails_no_path_${c// /_}" "$(grep -c '^W HPH[LR]_RDAC' "$t/mix")" 0
done
clr; RB_WRONG="RX_RX1 Digital Volume" run; doha_expect hph_gain_reads_back_wrong "$(hph)" "off|0|64|ok"
doha_expect hph_amp_untouched_then "$(grep -c '^W HPH[LR] Volume' "$t/mix")" 0
# a new card after an ADSP restart: not ok for it before it is set up
clr; EVENTS="2:rereg" STOP_AT=4 run
doha_expect hph_rereg_states "$(grep '^vendor.doha.audio.hph ' "$t/props" | cut -d' ' -f2 | tr '\n' ' ')" "busy ok busy ok "
doha_expect hph_rereg_two_cards "$(grep '^vendor.doha.audio.hph_card ' "$t/props" | sort -u | wc -l)" 2
clr; W_FAIL="RX INT0 DEM" run; doha_expect hph_path_fails "$(hph)" "error|0|64|ok"
clr; NO_HPH=1 run; doha_expect hph_old_kernel "$(hph)" "none|||ok"
doha_expect hph_old_kernel_no_writes "$(grep -c "^W RX_\|^W HPH\|^W RX " "$t/mix")" 0

# 2. gain cap write fails: route stays off, amp path not written (fail closed),
# the route switch is read back to confirm it is off
clr; W_FAIL="SPK Analog" run
doha_expect capw_analog_state "$(mixer)" capfail
doha_expect capw_analog_no_amp_path "$(amp)" 0
doha_expect capw_analog_route_off "$(cat "$t/ctl/$ROUTE")" Off
doha_expect capw_analog_route_only_written_off "$(grep "^${RW}" "$t/mix" | sort -u)" "${RW}0"
doha_expect capw_analog_error_logged "$(grep -c 'gain cap not set; speaker route left off' "$t/out")" 1
doha_expect capw_analog_route_checked_off "$(grep -c "^R $ROUTE" "$t/mix")" 1
clr; W_FAIL="SPK Digital" run
doha_expect capw_digital_state "$(mixer)" capfail
doha_expect capw_digital_no_amp_path "$(amp)" 0
doha_expect capw_digital_route_off "$(cat "$t/ctl/$ROUTE")" Off
# capture is still set up on capfail (it is not on the speaker path)
doha_expect capw_capture_still_set "$(grep -c '^W MultiMedia1 Mixer TX_CODEC_DMA_TX_3' "$t/mix")" 1
# the test hook (digital write goes to a nonexistent control) needs both props
clr; P_ADBKEY=1 P_CAPFAIL=1 run
doha_expect hook_state "$(mixer)" capfail
doha_expect hook_digital_not_written "$(grep -c '^W SPK Digital PCM Volume = ' "$t/mix")" 0
doha_expect hook_route_off "$(cat "$t/ctl/$ROUTE")" Off
clr; P_ADBKEY=0 P_CAPFAIL=1 run
doha_expect hook_release_build_ignores "$(mixer)" ok
clr; P_ADBKEY=1 run
doha_expect hook_needs_both_props "$(mixer)" ok

# 3. readback wrong, one channel wrong, empty, or failing: route stays off
for m in WRONG ONECH EMPTY FAIL; do
	for c in "SPK Analog PCM Volume" "SPK Digital PCM Volume"; do
		clr; eval "RB_$m=\$c" run
		k=rb_${m}_${c#SPK }; k=${k// /_}
		doha_expect "${k}_state" "$(mixer)" capfail
		doha_expect "${k}_route_off" "$(cat "$t/ctl/$ROUTE")" Off
		doha_expect "${k}_no_amp_path" "$(amp)" 0
	done
done

# 3b. the ASP source write is refused: caps fine, but the route is never
# written 1 (#366); the other amp-path writes still happen, state is error
clr; W_FAIL="SPK PCM Source" run
doha_expect asp_state "$(mixer)" error
doha_expect asp_route_never_on "$(grep -c "^${RW}1" "$t/mix")" 0
doha_expect asp_route_off "$(cat "$t/ctl/$ROUTE")" Off
doha_expect asp_logged "$(grep -c 'SPK PCM Source not set; speaker route left off' "$t/out")" 1
doha_expect asp_cap_still_first "$(grep '^W ' "$t/mix" | sed -n 1,3p | tr '\n' '|')" "${RW}0|W SPK Analog PCM Volume = 10|W SPK Digital PCM Volume = 769|"
doha_expect asp_capture_still_set "$(grep -c '^W MultiMedia1 Mixer TX_CODEC_DMA_TX_3' "$t/mix")" 1

# 4. a control other than the cap fails: state error, cap as normal; the apply
# only runs on mixer=ok, so no protection state comes and the route stays off
clr; W_FAIL="TX DEC0 MUX" run
doha_expect err_state "$(mixer)" error
doha_expect err_route_off "$(cat "$t/ctl/$ROUTE")" Off
# the route switch itself fails (the gate-off write too, so it was never on)
clr; W_FAIL="$ROUTE" run
doha_expect gatefail_state "$(mixer)" error
doha_expect gatefail_route_off "$(cat "$t/ctl/$ROUTE")" Off

# 5. card missing: no mixer call, state nocard, setups prop never set
clr; CARD=none STOP_AT=4 run
doha_expect nocard_no_mixer_calls "$(wc -l < "$t/mix")" 0
doha_expect nocard_state "$(mixer)" nocard
doha_expect nocard_adsp_start_written "$(cat "$t/rp/remoteproc0/state")" start
doha_expect nocard_no_setup_props "$(grep -c '^vendor.doha.audio.setups' "$t/props")" 0
# card appears after 2 sleeps: set up once, cap first
clr; CARD=none EVENTS="2:appear" STOP_AT=4 run
doha_expect late_card_state "$(mixer)" ok
doha_expect late_card_setups "$(lastprop setups)" "vendor.doha.audio.setups 1"
doha_expect late_card_cap_after_gate "$(grep '^W ' "$t/mix" | sed -n 1,2p | tr '\n' '|')" "${RW}0|W SPK Analog PCM Volume = 10|"
# ADSP already running: left alone
clr; ADSP=running run
doha_expect adsp_running_kept "$(cat "$t/rp/remoteproc0/state")" running

# 6. card re-registered (control node recreated, new inode): mixer set again,
# gate off and cap written before the route comes back on
clr; EVENTS="2:rereg" STOP_AT=4 run
doha_expect rereg_setups "$(lastprop setups)" "vendor.doha.audio.setups 2"
doha_expect rereg_state "$(mixer)" ok
doha_expect rereg_gate_off_per_setup "$(grep -c "^${RW}0" "$t/mix")" 2
doha_expect rereg_cap_written_twice "$(grep -c '^W SPK Digital PCM Volume = 769' "$t/mix")" 2
off2=$(grep -n "^${RW}0" "$t/mix" | sed -n 2p | cut -d: -f1)
on2=$(grep -n "^${RW}1" "$t/mix" | sed -n 2p | cut -d: -f1)
cap2=$(grep -n '^W SPK Digital PCM Volume = 769' "$t/mix" | sed -n 2p | cut -d: -f1)
doha_expect rereg_order "$([ "$off2" -lt "$cap2" ] && [ "$cap2" -lt "$on2" ] && echo yes)" yes
# unchanged card: one setup only
clr; STOP_AT=5 run
doha_expect stable_card_one_setup "$(grep -c '^vendor.doha.audio.setups' "$t/props")" 1
# card goes away, then comes back: state gone, then set up again
clr; EVENTS="2:vanish 4:appear" STOP_AT=6 run
doha_expect gone_prop "$(grep -c '^vendor.doha.audio.mixer gone' "$t/props")" 1
doha_expect gone_back_setups "$(lastprop setups)" "vendor.doha.audio.setups 2"
doha_expect gone_back_state "$(mixer)" ok

# 7. card is not card 0: set up with the cap, flagged wrongcard
clr; CARD=card1 run
doha_expect card1_state "$(mixer)" wrongcard
doha_expect card1_prop "$(lastprop card)" "vendor.doha.audio.card 1"
doha_expect card1_cap "$(cat "$t/ctl/SPK Digital PCM Volume")" "769 769"
doha_expect card1_error_logged "$(grep -c 'audio policy' "$t/out")" 1
clr; CARD=card1 W_FAIL="SPK Analog" run
doha_expect card1_capfail_wins "$(mixer)" capfail

# 8. the route waits for doha_spk_prot's final state (#366, backlog 913):
# setup sets spkprot=pending and mixer=ok but does not open the route; the
# route opens on ready ONLY; every refusal state (and dspon, and an unknown
# one) keeps it off (p1228: calfail after an ADSP restart opened it); it
# stays closed as long as no state comes (apply not run)
clr; P_SPK=pending STOP_AT=1 run
doha_expect gate_pending_set "$(lastprop spkprot)" "vendor.doha.audio.spkprot pending"
doha_expect gate_mixer_ok_without_route "$(mixer)|$(cat "$t/ctl/$ROUTE")" "ok|Off"
doha_expect gate_pending_before_mixer_ok "$(grep -n '^vendor.doha.audio.spkprot pending\|^vendor.doha.audio.mixer ok' "$t/props" | cut -d: -f2 | tr '\n' '|' | sed 's/ /=/g')" "vendor.doha.audio.spkprot=pending|vendor.doha.audio.mixer=ok|"
clr; STOP_AT=2 run
doha_expect gate_ready_opens "$(cat "$t/ctl/$ROUTE")" On
doha_expect gate_ready_opens_once "$(grep -c "^${RW}1" "$t/mix")" 1
doha_expect gate_ready_after_amp_path "$([ "$(grep -n "^${RW}1" "$t/mix" | cut -d: -f1)" -gt "$(grep -n '^W SPK PCM Source' "$t/mix" | cut -d: -f1)" ] && echo yes)" yes
for st in nofw nomount nocal badcal calfail routefail stale nocap nocard dspon bogus; do
	clr; P_SPK=$st STOP_AT=8 run
	doha_expect "gate_${st}_stays_off" "$(cat "$t/ctl/$ROUTE")" Off
	doha_expect "gate_${st}_never_written_on" "$(grep -c "^${RW}1" "$t/mix")" 0
	doha_expect "gate_${st}_logged" "$(grep -c "speaker protection state $st, not ready: speaker route stays off" "$t/out")" 1
done
# ADSP restart (card re-registered): ready at boot opens the route, calfail
# after the restart keeps the second setup's route off (p1228)
clr; EVENTS="2:rereg 2:auto_calfail" STOP_AT=7 run
doha_expect restart_calfail_setups "$(lastprop setups)" "vendor.doha.audio.setups 2"
doha_expect restart_calfail_route_on_once_only "$(grep -c "^${RW}1" "$t/mix")" 1
doha_expect restart_calfail_route_off "$(cat "$t/ctl/$ROUTE")" Off
doha_expect restart_calfail_logged "$(grep -c 'state calfail, not ready' "$t/out")" 1
# restart with ok again: route off at setup, on again
clr; P_SPK=calfail EVENTS="2:rereg 2:auto_ready" STOP_AT=7 run
doha_expect restart_ok_route_on "$(cat "$t/ctl/$ROUTE")" On
doha_expect restart_ok_route_on_once "$(grep -c "^${RW}1" "$t/mix")" 1
clr; EVENTS="2:rereg 2:auto_ready" STOP_AT=7 run
doha_expect restart_ready_route_on_twice "$(grep -c "^${RW}1" "$t/mix")|$(cat "$t/ctl/$ROUTE")" "2|On"
# nothing reported: closed, and still closed after GATE_TICKS (3) ticks (#366
# review: a timeout must never open the route unprotected)
clr; P_SPK=pending STOP_AT=2 run
doha_expect gate_pending_closed "$(cat "$t/ctl/$ROUTE")" Off
clr; P_SPK=pending STOP_AT=4 run
doha_expect gate_timeout_stays_off "$(cat "$t/ctl/$ROUTE")" Off
doha_expect gate_timeout_never_written_on "$(grep -c "^${RW}1" "$t/mix")" 0
doha_expect gate_timeout_errored "$(grep -c 'ERROR: no speaker protection state' "$t/out")" 1
# the state comes after the timeout: init formats /data for ~100 s at the first
# start and runs apply only then (p1262). ready opens the route, nothing else does
for st in ready calfail; do
	echo "echo \"\$(cat \"\$TD/p/vendor.doha.audio.spkprot_gen\"):$st\" > \"\$TD/p/vendor.doha.audio.spkprot_final\"" > "$t/ev_late_$st.sh"
done
clr; P_SPK=pending EVENTS="8:late_ready" STOP_AT=8 run
doha_expect gate_late_still_off "$(cat "$t/ctl/$ROUTE")" Off
clr; P_SPK=pending EVENTS="8:late_ready" STOP_AT=12 run
doha_expect gate_late_ready_opens "$(cat "$t/ctl/$ROUTE")|$(grep -c "^${RW}1" "$t/mix")" "On|1"
doha_expect gate_late_errored_once "$(grep -c 'ERROR: no speaker protection state' "$t/out")" 1
clr; P_SPK=pending EVENTS="8:late_calfail" STOP_AT=12 run
doha_expect gate_late_calfail_off "$(cat "$t/ctl/$ROUTE")|$(grep -c "^${RW}1" "$t/mix")" "Off|0"
clr; P_SPK= STOP_AT=4 run
doha_expect gate_empty_timeout_stays_off "$(cat "$t/ctl/$ROUTE")" Off
# cap failure or ASP failure: never opened by the gate, whatever the state
clr; W_FAIL="SPK Analog" STOP_AT=6 run
doha_expect gate_capfail_off "$(cat "$t/ctl/$ROUTE")|$(lastprop spkprot)" "Off|"
clr; W_FAIL="SPK PCM Source" STOP_AT=6 run
doha_expect gate_aspfail_off "$(cat "$t/ctl/$ROUTE")|$(lastprop spkprot)" "Off|"
# card re-registered: pending again, route closed again, opened again on ready
clr; EVENTS="2:rereg" STOP_AT=5 run
doha_expect gate_rereg_pending_twice "$(grep -c '^vendor.doha.audio.spkprot pending' "$t/props")" 2
doha_expect gate_rereg_route_on_twice "$(grep -c "^${RW}1" "$t/mix")" 2
doha_expect gate_rereg_route_off_twice "$(grep -c "^${RW}0" "$t/mix")" 2

# 9. mixer goes busy before spkprot=pending and ok last, in every setup, so
# `on property:vendor.doha.audio.mixer=ok` fires again after a re-registration
# that skipped "gone" (ok -> ok is no change for init)
clr; P_SPK=pending STOP_AT=1 run
doha_expect busy_order "$(grep '^vendor.doha.audio.mixer \|^vendor.doha.audio.spkprot ' "$t/props" | tr ' \n' '=|')" "vendor.doha.audio.mixer=nocard|vendor.doha.audio.mixer=busy|vendor.doha.audio.spkprot=pending|vendor.doha.audio.mixer=ok|"
clr; EVENTS="2:rereg" STOP_AT=4 run
doha_expect busy_rereg_sequence "$(grep '^vendor.doha.audio.mixer' "$t/props" | cut -d' ' -f2 | tr '\n' ' ')" "nocard busy ok busy ok "
clr; W_FAIL="SPK Analog" STOP_AT=1 run
doha_expect busy_capfail_final "$(mixer)" capfail

# 10. running: the gate keeps waiting past the 60 s cap (GATE_TICKS) while
# apply runs, with its own cap (GATE_RUN_TICKS), then gives up: the route stays
# off, it never opens without protection
clr; P_SPK=running GATE_TICKS=2 DOHA_AUDIO_GATE_RUN_TICKS=6 STOP_AT=5 run
doha_expect running_waits_past_pending_cap "$(cat "$t/ctl/$ROUTE")" Off
clr; P_SPK=running GATE_TICKS=2 DOHA_AUDIO_GATE_RUN_TICKS=4 STOP_AT=6 run
doha_expect running_cap_stays_off "$(cat "$t/ctl/$ROUTE")|$(grep -c "^${RW}1" "$t/mix")" "Off|0"
doha_expect running_cap_errored "$(grep -c 'ERROR: speaker protection apply still running' "$t/out")" 1
clr; P_SPK=pending GATE_TICKS=2 DOHA_AUDIO_GATE_RUN_TICKS=50 STOP_AT=4 run
doha_expect pending_cap_stays_off "$(cat "$t/ctl/$ROUTE")" Off

# 11. generation stamp (#366 review): ready from before an ADSP restart, or
# written late by an apply of the old generation, never opens the new route
clr; EVENTS="2:rereg 2:auto_pending" STOP_AT=8 run
doha_expect gen_two_setups "$(lastprop spkprot_gen)" "vendor.doha.audio.spkprot_gen 2"
doha_expect gen_old_ready_no_new_apply_off "$(cat "$t/ctl/$ROUTE")" Off
doha_expect gen_old_ready_opened_once_only "$(grep -c "^${RW}1" "$t/mix")" 1
doha_expect gen_old_ready_timeout_errored "$(grep -c 'ERROR: no speaker protection state for generation 2' "$t/out")" 1
clr; EVENTS="2:rereg 2:auto_pending 3:stale_ready" STOP_AT=8 run
doha_expect gen_stale_apply_ready_off "$(cat "$t/ctl/$ROUTE")|$(grep -c "^${RW}1" "$t/mix")" "Off|1"
# a ready of the current generation still opens it
clr; EVENTS="2:rereg" STOP_AT=6 run
doha_expect gen_current_ready_on "$(cat "$t/ctl/$ROUTE")|$(grep -c "^${RW}1" "$t/mix")" "On|2"
# the generation is stamped before the mixer goes ok, and continues from the property
doha_expect gen_set_before_ok "$(grep -n '^vendor.doha.audio.spkprot_gen \|^vendor.doha.audio.mixer ok' "$t/props" | cut -d: -f2 | cut -d' ' -f1 | tr '\n' ' ')" "vendor.doha.audio.spkprot_gen vendor.doha.audio.mixer vendor.doha.audio.spkprot_gen vendor.doha.audio.mixer "

# 12. integration (#366): the real doha_spk_prot.sh apply (started by the
# setprop mock when the mixer goes ok) against the real route gate, controls
# written through. Boot: Preload Off -> firmware loaded, calibration written,
# ready, route On. ADSP restart (card re-registered, Preload stays On, the
# CAL_* controls are gone): calfail, route Off at the end, no Preload 0.
echo 'rm -f "$TD"/ctl/*CAL_*' > "$t/ev_dropcal.sh"
clr; P_SPK=real STOP_AT=4 run
doha_expect int_boot_ready "$(lastprop spkprot_final)|$(cat "$t/ctl/$ROUTE")" "vendor.doha.audio.spkprot_final 1:ready|On"
doha_expect int_boot_final_source_dsp "$(cat "$t/ctl/SPK PCM Source")" DSP
doha_expect int_boot_asp_before_dsp "$([ "$(grep -n '^W SPK PCM Source = ASP' "$t/mix" | tail -n 1 | cut -d: -f1)" -lt "$(grep -n '^W SPK PCM Source = DSP' "$t/mix" | head -n 1 | cut -d: -f1)" ] && echo yes)" yes
clr; P_SPK=real EVENTS="2:dropcal 2:rereg" STOP_AT=8 run
doha_expect int_restart_calfail "$(lastprop spkprot_final)|$(cat "$t/ctl/$ROUTE")" "vendor.doha.audio.spkprot_final 2:calfail|Off"
doha_expect int_restart_preload_kept "$(cat "$t/ctl/SPK DSP1 Preload Switch")|$(grep -c 'Preload Switch = 0' "$t/mix")" "1|0"
doha_expect int_restart_route_never_reopened "$(grep -c "^${RW}1" "$t/mix")" 1
# ADSP restart with the CAL_* controls still there (firmware kept)
clr; P_SPK=real EVENTS="2:rereg" STOP_AT=8 run
doha_expect int_restart_cal_ready_again "$(lastprop spkprot_final)|$(cat "$t/ctl/$ROUTE")|$(cat "$t/ctl/SPK PCM Source")" "vendor.doha.audio.spkprot_final 2:ready|On|DSP"

doha_summary "doha-audio-init.sh selftest"
