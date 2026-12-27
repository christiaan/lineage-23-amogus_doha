#!/bin/bash
# Selftest of bt-profile-check.sh (doha_android#87): the phone-side script runs
# on the host against fake phone commands (getprop, dumpsys, cmd, pidof, ...)
# on PATH, fed from fixtures/bt/ (excerpts of real dumpsys output, MACs masked).
# Touches no phone. Run: bash mainline/android/bt-profile-check.sh selftest
here=$(cd "$(dirname "$0")" && pwd); fx=$here/fixtures/bt; script=$here/../bt-profile-check.sh
. "$here/../lib/doha-test.sh"
doha_int_default "$@"
doha_watchdog 240
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT; mkdir "$t/bin" "$t/proc" "$t/proc/4242"
printf 'Name:\tcom.android.bluetooth\nGroups:\t1002 3011 3001\n' > "$t/proc/4242/status"
fake() { printf '#!/bin/bash\n%s\n' "$2" > "$t/bin/$1"; chmod +x "$t/bin/$1"; }
fake getprop 'case $1 in "") echo "[bluetooth.profile.a2dp.source.enabled]: [true]";; ro.bluetooth.a2dp_offload.supported) echo false;; *) echo true;; esac'
fake dumpsys 'case $1 in bluetooth_manager) [ -n "$BT_EMPTY" ] || cat "$BT_DUMP";; media.audio_policy) cat "$AP_DUMP";; esac'
fake sleep 'exit 0'; fake pidof 'echo 4242'; fake id 'echo ${FAKE_UID:-0}'
fake stat 'echo "660 uhid uhid"'
fake service '[ -n "$SVC_EMPTY" ] || echo "android.hardware.bluetooth.audio.IBluetoothAudioProviderFactory/default: [x]"'
fake lshal 'exit 0'
# the Bluetooth state lives in $t/bton; every cmd call is logged; CMD_HANG=STATE_X
# makes that wait hang (touching $t/hung first); a disable adds a crash entry
# when CRASH_ON_DISABLE is set; crash.buf holds the entries the crash buffer shows.
fake settings 'echo x >> "$T/setlog"; [ -n "$SET_EMPTY" ] || [ -e "$T/unread" ] || cat "$T/bton"'
fake cmd 'echo "$*" >> "$T/cmdlog"
case $2 in
enable) [ -n "$CMD_NOENABLE" ] || echo 1 > "$T/bton" ;;
disable) echo 0 > "$T/bton"; [ -n "$UNREAD_AFTER_DISABLE" ] && : > "$T/unread"; [ -n "$CRASH_ON_DISABLE" ] && echo ">>> audioserver <<<" >> "$T/crash.buf" ;;
wait-for-state:*) [ "$2" = "wait-for-state:$CMD_HANG" ] && { : > "$T/hung"; exec /bin/sleep 30; } ;;
esac
exit 0'
fake logcat 'case "$*" in *crash*) cat "$T/crash.buf" 2>/dev/null ;; esac; exit 0'
export T=$t
reset() { echo 1 > "$t/bton"; : > "$t/cmdlog"; : > "$t/crash.buf"; rm -f "$t/hung" "$t/unread"; }
# run DUMP [cycles] [env...]: sets out and rc
run() {
	local d=$1 c=${2:-0}; shift 2
	out=$(env PATH=$t/bin:$PATH BT_DUMP=$d AP_DUMP=$fx/audio_policy.txt BT_PROC=$t/proc BT_WAIT_TIMEOUT=2 BT_CYCLES_MIN=0 BT_RESTORE_TRIES=3 "$@" \
		bash "$script" "$c" 2>&1); rc=$?
}
has() { echo "$1" | grep -qE "$2" && echo yes || echo no; }
ALL=$fx/bluetooth_manager.all-profiles.txt; NONE=$fx/bluetooth_manager.no-a2dp-hfp-hid.txt

reset; run $ALL 0; all=$out
doha_expect all_rc "$rc" 0
doha_expect all_verdict "$(has "$all" '^verdict: PASS')" yes
doha_expect all_services_running "$(has "$all" 'at start: running profile services: .*A2dpService .*HeadsetService .*HidHostService')" yes
doha_expect all_enabled_listed "$(has "$all" '^  A2DP$')" yes
doha_expect all_no_fail "$(echo "$all" | grep -c '^FAIL')" 0
doha_expect all_state_restored "$(cat $t/bton)" 1
reset; run $NONE 0; none=$out
doha_expect none_rc "$rc" 1
for p in A2dpService HeadsetService HidHostService; do
	doha_expect "none_missing_$p" "$(has "$none" "^FAIL: at start: not running:.*$p")" yes
	doha_expect "all_present_$p" "$(has "$all" "^FAIL: at start: not running:.*$p")" no
done
for p in A2DP HEADSET HID_HOST; do
	doha_expect "none_enabled_$p" "$(has "$none" "^FAIL: $p not in Enabled Profile Services")" yes
	doha_expect "all_enabled_$p" "$(has "$all" "^FAIL: $p not in Enabled Profile Services")" no
done
doha_expect none_keeps_others "$(has "$none" '^FAIL: .*(AvrcpTargetService|PanService|BatteryService|OPP|PAN|AVRCP)( |$)')" no
doha_expect none_fails "$(echo "$none" | grep -c '^FAIL')" 4   # one "not running" line plus three Enabled lines
doha_expect mac_masked "$(has "$all$none" '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}')" no

# cycles run, state restored on (was on)
reset; run $ALL 2; doha_expect cycles_rc "$rc" 0
doha_expect cycles_ran "$(grep -c 'wait-for-state:STATE_OFF' $t/cmdlog)" 2
doha_expect cycles_restored "$(cat $t/bton)" 1
# was off: turned on for the check, put back off
reset; echo 0 > $t/bton; run $ALL 1; doha_expect off_rc "$rc" 0
doha_expect off_restored "$(cat $t/bton)" 0
doha_expect off_said "$(has "$out" 'restore: Bluetooth off')" yes
# unreadable state: INCONCLUSIVE, nothing touched
reset; run $ALL 1 SET_EMPTY=1; doha_expect setempty_rc "$rc" 3
doha_expect setempty_untouched "$(wc -c < $t/cmdlog)" 0
doha_expect setempty_verdict "$(has "$out" '^verdict: INCONCLUSIVE')" yes
# empty dumps / missing service: rc 3, not FAIL
reset; run $ALL 0 BT_EMPTY=1; doha_expect btempty_rc "$rc" 3
doha_expect btempty_nofail "$(echo "$out" | grep -c '^FAIL')" 0
reset; run $ALL 0 SVC_EMPTY=1; doha_expect svcempty_rc "$rc" 3
# a FAIL outranks INCONCLUSIVE
reset; run $NONE 0 SVC_EMPTY=1; doha_expect fail_beats_inc "$rc" 1
# CYCLES validation (the default minimum, 1..50, decimal, no leading zero)
for c in 0 08 51 99999 -1 1.5; do
	reset; run $ALL $c BT_CYCLES_MIN=1; doha_expect "cycles_$c-rc" "$rc" 2
	doha_expect "cycles_$c-untouched" "$(wc -c < $t/cmdlog)" 0
done
reset; run $ALL 50 BT_CYCLES_MIN=1 CMD_HANG=STATE_ON; doha_expect cycles_50_accepted "$(has "$out" refused)" no
# the restore is verified: a stack that stays off is NOT RESTORED (rc 4, beats FAIL), so is an unreadable state
reset; run $ALL 1 CMD_NOENABLE=1; doha_expect norestore_rc "$rc" 4
doha_expect norestore_msg "$(has "$out" '^NOT RESTORED: bluetooth was 1, is 0')" yes
reset; run $NONE 1 CMD_NOENABLE=1; doha_expect norestore_beats_fail "$rc" 4
reset; run $ALL 1 UNREAD_AFTER_DISABLE=1; doha_expect unreadable_rc "$rc" 4
doha_expect unreadable_msg "$(has "$out" '^NOT RESTORED: bluetooth was 1, is unreadable')" yes
# BT_RESTORE_TRIES must be 1..9 digits without a leading zero (mksh: 32-bit, octal); else 20 tries
reset; : > $t/setlog; run $ALL 1 CMD_NOENABLE=1; base=$(wc -l < $t/setlog)
for v in 3000000000 010 x ''; do
	reset; : > $t/setlog; run $ALL 1 CMD_NOENABLE=1 BT_RESTORE_TRIES=$v
	doha_expect "tries_fallback_${v:-empty}" "$(( $(wc -l < $t/setlog) - base ))" 17
done
# refused: bad argument, not root; nothing touched
reset; run $ALL x; doha_expect badarg_rc "$rc" 2
reset; run $ALL 0 FAKE_UID=2000; doha_expect notroot_rc "$rc" 2
doha_expect refused_untouched "$(wc -c < $t/cmdlog)" 0
# crash baseline: an old entry does not count, a new one does
reset; echo ">>> audioserver <<<" > $t/crash.buf; run $ALL 1; doha_expect oldcrash_rc "$rc" 0
reset; run $ALL 1 CRASH_ON_DISABLE=1; doha_expect newcrash_rc "$rc" 1
doha_expect newcrash_msg "$(has "$out" '^FAIL: 1 new crash')" yes
# a hung wait-for-state is bounded phone-side, INCONCLUSIVE, state put back
reset; s0=$SECONDS; run $ALL 1 CMD_HANG=STATE_OFF; doha_expect hang_rc "$rc" 3
doha_expect hang_bounded "$(( SECONDS - s0 < 20 ))" 1
doha_expect hang_msg "$(has "$out" 'wait-for-state:STATE_OFF hung')" yes
doha_expect hang_restored "$(cat $t/bton)" 1
# signals in the middle of a cycle (hung wait), plus a second signal at once
sigcase() { # name signal code count
	reset
	env --default-signal=INT,HUP PATH=$t/bin:$PATH BT_DUMP=$ALL AP_DUMP=$fx/audio_policy.txt BT_PROC=$t/proc \
		BT_WAIT_TIMEOUT=30 CMD_HANG=STATE_OFF bash "$script" 1 > $t/sig.out 2>&1 &
	local pid=$! i
	for i in $(seq 1 100); do [ -e $t/hung ] && break; /bin/sleep 0.1; done
	[ -e $t/hung ] || doha_fail "$1: never reached the hung wait"
	for i in $(seq 1 $4); do kill -$2 $pid 2>/dev/null; done
	for i in $(seq 1 100); do kill -0 $pid 2>/dev/null || break; /bin/sleep 0.1; done
	kill -0 $pid 2>/dev/null && { doha_fail "$1: still running"; kill -KILL $pid; }
	wait $pid; local r=$?
	doha_expect "$1_rc" "$r" $3
	doha_expect "$1_restored" "$(cat $t/bton)" 1
	doha_expect "$1_said" "$(has "$(cat $t/sig.out)" 'restore: Bluetooth on')" yes
	doha_expect "$1_one_restore" "$(grep -c 'bluetooth_manager enable$' $t/cmdlog)" 1
}
sigcase term TERM 143 1; sigcase hup HUP 129 1; sigcase int INT 130 1
sigcase term2 TERM 143 2; sigcase mixed2 INT 130 3
# under nohup and & INT/HUP are ignored: the script says so, still runs and restores
reset; ( cd $t && env PATH=$t/bin:$PATH BT_DUMP=$ALL AP_DUMP=$fx/audio_policy.txt BT_PROC=$t/proc BT_WAIT_TIMEOUT=2 \
	nohup bash "$script" 1 > $t/nohup.out 2>&1 & wait $! ); doha_expect nohup_note "$(has "$(cat $t/nohup.out)" '^note: INT/HUP ignored')" yes
doha_expect nohup_pass "$(has "$(cat $t/nohup.out)" '^verdict: PASS')" yes
doha_expect nohup_restored "$(cat $t/bton)" 1
reset; ( env --default-signal=INT,HUP PATH=$t/bin:$PATH BT_DUMP=$ALL AP_DUMP=$fx/audio_policy.txt BT_PROC=$t/proc BT_WAIT_TIMEOUT=2 \
	bash "$script" 1 > $t/bare.out 2>&1 ); doha_expect bare_nonote "$(has "$(cat $t/bare.out)" '^note: INT/HUP')" no
doha_summary "bt-profile-check.sh selftest"
