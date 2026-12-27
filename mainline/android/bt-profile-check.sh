#!/system/bin/sh
# Runs ON the phone, as root (doha_android#199): are the Bluetooth profile
# services of the mainline Android product running, is the Bluetooth audio
# provider registered and the audio policy's bluetooth module loaded, and
# does it all survive Bluetooth off/on without a crash. Unattended and
# silent: it pairs nothing, connects nothing and plays nothing. Prints
# counts, names and verdicts; MAC addresses are masked.
# Usage: sh bt-profile-check.sh [cycles]   (off/on cycles, default 2)
# Exit status: 0 PASS, 1 FAIL, 2 refused (not root, bad argument; nothing
# touched), 3 INCONCLUSIVE (a service, dump or state could not be read, or a
# wait hung), 4 NOT RESTORED (Bluetooth could not be put back as it was, or
# its state could not be read afterwards). Precedence: NOT RESTORED > FAIL >
# INCONCLUSIVE > PASS. Bluetooth is put back as it was on every exit, signals
# included, and the restore is verified (bluetooth_on polled up to 20 s).
# cycles: decimal 1..50, no leading zero (BT_CYCLES_MIN=0 is a selftest hook).
# If INT or HUP was ignored at start (nohup, &) the shell cannot trap them: it
# says so and relies on TERM and EXIT. Run it from the host bounded, e.g.
# `timeout -k 2 300 adb -s <serial> shell sh /data/local/tmp/bt-profile-check.sh 2`.
#        bash bt-profile-check.sh selftest   (on the host: fake phone commands, no phone)
[ "$1" = selftest ] && exec bash "$(dirname "$0")/tests/bt-profile-check-selftest.sh"
CYCLES=${1:-2}
CYMIN=${BT_CYCLES_MIN:-1}
RESTT=${BT_RESTORE_TRIES:-20}	# restore verify: one try per second
# phone sh is 32-bit mksh: 10 digits wrap and a leading zero is octal in [ -ge ]
case $RESTT in ''|*[!0-9]*|?????????*|0?*) RESTT=20 ;; esac
PROC=${BT_PROC:-/proc}
WAITT=${BT_WAIT_TIMEOUT:-6}	# phone-side bound of each wait-for-state (a hardware wait gives up after 4 s itself)
fail=0 inc=0 BT0='' RESTORED=0 WPID='' NOTREST=0
bad() { echo "FAIL: $*"; fail=1; }
unk() { echo "INCONCLUSIVE: $*"; inc=1; }
mask() { sed -E 's/([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}/<mac>/g'; }
tmo() { timeout -k 2 "$@"; }

# restore_state: Bluetooth as it was at the start (idempotent), then verified:
# bluetooth_on is polled (RESTT tries, 1 s apart); a mismatch or an unreadable
# state is NOT RESTORED (exit 4, see cleanup).
restore_state() {
	local i=0 now=''
	[ $RESTORED = 1 ] && return 0
	RESTORED=1
	[ -n "$WPID" ] && kill "$WPID" 2>/dev/null
	case $BT0 in
	1) tmo 10 cmd bluetooth_manager enable > /dev/null 2>&1; echo "restore: Bluetooth on (was on)" ;;
	0) tmo 10 cmd bluetooth_manager disable > /dev/null 2>&1; echo "restore: Bluetooth off (was off)" ;;
	*) return 0 ;;
	esac
	while :; do
		now=$(tmo 5 settings get global bluetooth_on 2>/dev/null | tr -d '\r\n ')
		[ "$now" = "$BT0" ] && return 0
		i=$((i + 1)); [ $i -ge "$RESTT" ] && break
		sleep 1
	done
	echo "NOT RESTORED: bluetooth was $BT0, is ${now:-unreadable}"
	NOTREST=1
}
# sig_exit CODE: ignore every further signal at once, then exit (the EXIT trap
# restores).
sig_exit() { trap '' TERM HUP INT; exit "$1"; }
# cleanup (EXIT trap): signals are ignored from here so the verify can finish;
# NOT RESTORED takes over the exit status.
cleanup() {
	trap '' TERM HUP INT; restore_state
	[ $NOTREST = 1 ] && exit 4
	return 0
}
# finish: the verdict is the exit status.
finish() {
	local rc v
	if [ $fail = 1 ]; then rc=1 v=FAIL; elif [ $inc = 1 ]; then rc=3 v=INCONCLUSIVE; else rc=0 v=PASS; fi
	echo "verdict: $v"
	exit $rc
}

case $CYCLES in
''|*[!0-9]*|0?*) echo "refused: cycles '$CYCLES' is not a decimal number without leading zero"; exit 2 ;;
???*) echo "refused: cycles '$CYCLES' is out of range ($CYMIN..50)"; exit 2 ;;
esac
{ [ "$CYCLES" -ge "$CYMIN" ] && [ "$CYCLES" -le 50 ]; } || { echo "refused: cycles '$CYCLES' is out of range ($CYMIN..50)"; exit 2; }
[ "$(id -u)" = 0 ] || { echo "refused: not root"; exit 2; }
# the state first, before anything is touched; unreadable = INCONCLUSIVE
BT0=$(tmo 10 settings get global bluetooth_on 2>/dev/null | tr -d '\r\n ')
case $BT0 in
0|1) ;;
*) echo "INCONCLUSIVE: bluetooth_on unreadable ('$BT0')"; echo "verdict: INCONCLUSIVE"; exit 3 ;;
esac
# INT/HUP ignored at start (nohup, &): a shell cannot trap what it inherited
# as ignored, so say so; TERM and EXIT still restore.
ig=$(sed -n 's/^SigIgn:[[:space:]]*//p' /proc/$$/status 2>/dev/null)
if [ -n "$ig" ]; then
	ig=$(( 0x${ig#"${ig%?}"} ))
	[ $(( ig & 3 )) = 0 ] || echo "note: INT/HUP ignored at start (nohup or &): only TERM and normal exit restore Bluetooth"
fi
trap cleanup EXIT
trap 'sig_exit 143' TERM
trap 'sig_exit 129' HUP
trap 'sig_exit 130' INT
echo "Bluetooth at start: $([ "$BT0" = 1 ] && echo on || echo off) (restored at the end)"

# Profile services device.mk turns on (#199): the class names that
# ProfileService.dump() prints as "Profile: <name>", and the names of
# "Enabled Profile Services" (BluetoothProfile.getProfileName).
SERVICES="A2dpService AvrcpTargetService HeadsetService HidHostService BluetoothOppService PanService BatteryService"
ENABLED="A2DP AVRCP HEADSET HID_HOST OPP PAN BATTERY GATT"
FACTORY=android.hardware.bluetooth.audio.IBluetoothAudioProviderFactory/default
HAL=android.hardware.audio.service-aidl.example

# bt_wait STATE: one bounded wait-for-state, in the background so a signal is
# handled at once. 0 reached, 1 not reached, 2 hung (killed by the bound).
bt_wait() {
	local rc
	tmo "$WAITT" cmd bluetooth_manager "wait-for-state:$1" > /dev/null 2>&1 &
	WPID=$!
	wait $WPID; rc=$?
	WPID=''
	case $rc in 0) return 0 ;; 124|137) return 2 ;; *) return 1 ;; esac
}
# wait-for-state gives up after 4 s on hardware (STATE_TIMEOUT): retry,
# an enable that starts all the profile services may take longer.
state_is() { # STATE tries
	local i r=1
	for i in $(seq 1 "$2"); do
		bt_wait "$1"; r=$?
		[ $r = 1 ] || return $r
	done
	return $r
}
# want_state STATE tries what: bad when not reached, inconclusive when hung
want_state() {
	state_is "$1" "$2"
	case $? in
	0) return 0 ;;
	2) unk "$3: wait-for-state:$1 hung (killed after ${WAITT} s)" ;;
	*) bad "$3: $1 not reached" ;;
	esac
	return 1
}
dump_bt() { tmo 20 dumpsys bluetooth_manager 2>/dev/null; }
# The running services register one by one after STATE_ON: give them 20 s.
check_profiles() { # label
	local d i=0 missing
	while :; do
		d=$(dump_bt)
		missing=
		for s in $SERVICES; do
			echo "$d" | grep -qE "^ *Profile: $s$" || missing="$missing $s"
		done
		[ -z "$missing" ] && break
		i=$((i + 1)); [ $i -ge 20 ] && break
		sleep 1
	done
	if [ -z "$d" ]; then unk "$1: dumpsys bluetooth_manager is empty"; return; fi
	echo "$1: running profile services: $(echo "$d" | sed -n 's/^ *Profile: //p' | sort | tr '\n' ' ')"
	[ -z "$missing" ] || bad "$1: not running:$missing"
}
pids() { echo "com.android.bluetooth $(pidof com.android.bluetooth), audioserver $(pidof audioserver), audio HAL $(pidof $HAL)"; }
CRASHRE='Process: com.android.bluetooth|>>> .*(bluetooth|audioserver|audio.service)'
# crash_count: entries of the crash buffer now (empty when unreadable)
crash_count() {
	local o
	o=$(tmo 10 logcat -d -b crash 2>/dev/null) || return 1
	echo "$o" | grep -cE "$CRASHRE"
	return 0
}

command -v pidof > /dev/null 2>&1 || { unk "no pidof"; finish; }
# baselines before anything is changed: only crashes after this count
C0=$(crash_count) || { unk "crash buffer unreadable"; C0=''; }
P0_AS=$(pidof audioserver); P0_HAL=$(pidof $HAL)

echo "== properties"
props=$(getprop 2>/dev/null)
if [ -z "$props" ]; then unk "getprop printed nothing"; else
	echo "$props" | grep -E '^\[(bluetooth\.(profile|hfp|device)\.|ro\.bluetooth\.|persist\.bluetooth\.a2dp)'
fi
[ "$(getprop ro.bluetooth.a2dp_offload.supported)" = true ] && bad "ro.bluetooth.a2dp_offload.supported is true (no offload path on doha)"
# SCO over HCI with a software datapath (#233): the two go together
# (software_datapath alone offers super-wideband with no data path)
[ "$(getprop bluetooth.sco.managed_by_audio)" = true ] || bad "bluetooth.sco.managed_by_audio is not true"
[ "$(getprop bluetooth.hfp.software_datapath.enabled)" = true ] || bad "bluetooth.hfp.software_datapath.enabled is not true"
echo "== audio policy: BT SCO ports (#233)"
d=$(tmo 20 dumpsys media.audio_policy 2>/dev/null)
if [ -z "$d" ]; then unk "dumpsys media.audio_policy is empty"; else
	for n in "BT SCO Headset" "BT SCO Car Kit" "BT SCO Headset Mic" "sco output" "sco input"; do
		echo "$d" | grep -q "$n" || bad "audio policy has no '$n' port"
	done
fi

echo "== device nodes (HID host uses /dev/uhid; /dev/uinput needs CONFIG_INPUT_UINPUT)"
for n in /dev/uhid /dev/uinput; do
	if [ -c $n ]; then echo "$n: $(stat -c '%a %U %G' $n)"; else echo "$n: missing"; fi
done
[ "$(stat -c '%a %U %G' /dev/uhid 2>/dev/null)" = "660 uhid uhid" ] || bad "/dev/uhid is not 0660 uhid uhid"

echo "== adapter"
if [ "$BT0" = 0 ]; then
	echo "Bluetooth was off: turning it on for the check"
	tmo 10 cmd bluetooth_manager enable > /dev/null 2>&1
fi
want_state STATE_ON 4 "adapter" ||
	finish
echo "pids at start: $(pids)"
[ -n "$P0_AS" ] || bad "audioserver is not running"
[ -n "$P0_HAL" ] || bad "the audio HAL ($HAL) is not running"
# BLUETOOTH_STACK gives the stack the uhid group (platform.xml, AID_UHID 3011)
bp=$(pidof com.android.bluetooth)
if [ -z "$bp" ] || [ ! -r "$PROC/$bp/status" ]; then unk "com.android.bluetooth pid/status unreadable (pid '$bp')"
elif grep -qE '^Groups:.*[[:space:]]3011([[:space:]]|$)' "$PROC/$bp/status"; then echo "com.android.bluetooth is in group uhid"
else bad "com.android.bluetooth is not in group uhid (3011)"; fi
d=$(dump_bt | sed -n '/^ *Enabled Profile Services:/,/^ *$/p')
if [ -z "$d" ]; then unk "no 'Enabled Profile Services' in dumpsys bluetooth_manager"; else
	echo "$d"
	for p in $ENABLED; do echo "$d" | grep -qE "^ *$p$" || bad "$p not in Enabled Profile Services"; done
	check_profiles "at start"
fi

echo "== Bluetooth audio provider (in the audio HAL process)"
sl=$(tmo 20 service list 2>/dev/null)
if [ -z "$sl" ]; then unk "service list is empty"
elif echo "$sl" | grep -q "$FACTORY"; then echo "$FACTORY: registered"; else bad "$FACTORY not in service list"; fi
tmo 20 lshal 2>/dev/null | grep -i 'bluetooth.audio' | head -3

echo "== audio policy: bluetooth module"
ap=$(tmo 20 dumpsys media.audio_policy 2>/dev/null)
if [ -z "$ap" ]; then unk "dumpsys media.audio_policy is empty"; else
	# Android 17 numbers the modules: '  3. Handle: 26; "bluetooth"'
	echo "$ap" | grep -E '^ *([0-9]+\. )?Handle: [0-9]+; "' | sed 's/^ *//'
	h=$(echo "$ap" | sed -nE 's/^ *([0-9]+\. )?Handle: ([0-9]+); "bluetooth".*/\2/p' | head -1)
	[ -n "$h" ] && [ "$h" != 0 ] || bad "audio policy: bluetooth module missing or not loaded (handle '${h}')"
	echo "$ap" | grep -q 'a2dp output' || bad "audio policy: no 'a2dp output' mix port"
fi

for c in $(seq 1 "$CYCLES"); do
	echo "== off/on cycle $c"
	tmo 10 cmd bluetooth_manager disable > /dev/null 2>&1
	want_state STATE_OFF 2 "cycle $c" || break
	tmo 10 cmd bluetooth_manager enable > /dev/null 2>&1
	want_state STATE_ON 4 "cycle $c" || break
	check_profiles "cycle $c"
done

echo "== stack log"
echo "Bluetooth audio errors (E/F lines about the audio HAL interface):"
tmo 10 logcat -d -b main,system '*:E' 2>/dev/null |
	grep -iE 'BTAudio|bt_audio|audio_hal_interface|client_interface|ProviderFactory|ModuleBluetooth|BluetoothAudio|a2dp' | mask | tail -15
echo "== stability"
echo "pids at end: $(pids)"
[ "$(pidof audioserver)" = "$P0_AS" ] || bad "audioserver restarted"
[ "$(pidof $HAL)" = "$P0_HAL" ] || bad "the audio HAL restarted"
# com.android.bluetooth gets a new pid at every disable (Android 17 by
# design), so a stack restart shows only through the crash buffer.
C1=$(crash_count) || { unk "crash buffer unreadable at the end"; C1=''; }
if [ -n "$C0" ] && [ -n "$C1" ]; then
	n=$((C1 - C0)); [ $n -lt 0 ] && n=$C1	# the buffer wrapped: count what is left
	echo "new crashes of the Bluetooth stack, audioserver or the audio HAL since the start (crash buffer: $C0 before): $n"
	[ "$n" = 0 ] || bad "$n new crash(es) in the crash buffer"
fi

finish
