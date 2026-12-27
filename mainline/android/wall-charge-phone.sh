#!/system/bin/sh
# Runs ON the phone as root (pushed and started by wall-charge.sh; doha_android#302).
# POSIX sh, toybox tools only. Attended: the owner is at the phone.
#   wall-charge-phone.sh check            read-only: OK or REFUSED <why>, exit 0 / 3
#   wall-charge-phone.sh start <logdir>   the run below
#
# A wall charger has no adb, so the script runs detached and logs to /data:
#  1. on the PC port: wall_charge=1 for PC_S seconds. The input limit must stay at
#     500 mA (phase "pc").
#  2. waits up to SWAP_S for the owner to pull the cable and plug in the wall
#     charger (phase "swap").
#  3. samples every INTERVAL s for MAX_S seconds after that plug-in (phase "wall").
#  4. wall_charge=0. Normal end: charging goes on at 500 mA, as before the run.
#     Abort: also charge_control off, which suspends the USB input: the phone then
#     runs from the battery until `on` is written or it reboots.
#
# Abort limits (all stricter than the driver's own, which stay in force):
#   battery    above BT_MAX 42.0 C or below BT_MIN 10.0 C, or BT_RISE 12.0 C warmer
#              than at the start (driver: 500 mA from 45 C, stop at 60 C)
#   charger    above CT_MAX 65.0 C (driver: 500 mA from 60 C, stop at 80 C)
#   battery    above BV_MAX 4.25 V (driver: float 4.2 V, pause at 4.3 V)
#   USB input  below UV_MIN 4.2 V or above UV_MAX 5.7 V, twice in a row
#   USB input  above UI_MAX 1.7 A, twice in a row
#   battery    above BI_MAX 1.7 A into it, twice in a row
#   registers  float above 4.2 V, fast charge or input limit above 1.5 A, or the input
#              limit above 500 mA on the PC port, with the BC1.2 result SDP or CDP, or
#              with float or OCP without 1.5 or 3 A on CC (that one twice in a row)
#   a value that can't be read, twice in a row; a pause by the driver, three times in a
#   row; charge_control off (a fault); a signal; the script ending in any other way
# A SIGKILL of this script leaves wall_charge=1: then only the driver's limits hold.
#
# Exit: 0 finished, 3 refused (nothing written), 4 aborted, 5 no wall charger came.
PS=${PS_DIR:-/sys/class/power_supply}
C=$PS/pmi632-charger; B=$PS/pmi632-battery
P=${PARAM:-/sys/module/qcom_pmi632_charger/parameters/wall_charge}
CLOCK=${CLOCK:-/proc/uptime}; WL=${WAKE_DIR:-/sys/power}
MAX_S=${MAX_S:-1200}; INTERVAL=${INTERVAL:-5}; PC_S=${PC_S:-40}; SWAP_S=${SWAP_S:-300}
BT_MAX=420; BT_MIN=100; BT_RISE=120; CT_MAX=650
BV_MAX=4250000; BV_START=4100000; UV_MIN=4200000; UV_MAX=5700000
UI_MAX=1700000; BI_MAX=1700000; FV_LIM=4200000; FCC_LIM=1500000; ICL_LIM=1500000; ICL_USB=500000

L=""; STARTED=0; ENDED=0; PHASE=pre; BAD=0; HI=0; bt0=""
now() { read -r u _ < "$CLOCK"; echo "${u%%.*}"; }
rd() { v=$(cat "$1" 2>/dev/null) && [ -n "$v" ] && echo "$v" || echo ERR; }
log() { echo "$(date +%H:%M:%S) $*" >> "$L/run.log"; echo "$*" > "$L/last"; }
num() { case ${1#-} in ''|*[!0-9]*|??????????*) return 1 ;; esac; }	# 32-bit shell
reg() { r=" $regs "; r=${r#* $1=}; r=${r%% *}; case $r in [0-9a-f][0-9a-f]) echo "$r" ;; *) echo ERR ;; esac; }

sample() { # one tsv row; sets the variables limits() looks at
	bt=$(rd $B/temp); bv=$(rd $B/voltage_now); bi=$(rd $B/current_now); ba=$(rd $B/current_avg)
	lvl=$(rd $B/capacity); st=$(rd $B/status); ct=$(rd $C/temp); on=$(rd $C/online)
	uv=$(rd $C/voltage_now); ui=$(rd $C/current_now); icl=$(rd $C/input_current_limit)
	fcc=$(rd $C/constant_charge_current); fv=$(rd $C/constant_charge_voltage)
	cc=$(rd $C/charge_control); regs=$(rd $C/regs)
	apsd=$(reg apsd); snk=$(reg snk); aicl=$(reg aicl_icl)
	printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(now)" "$PHASE" \
		"$bt" "$ct" "$bv" "$bi" "$ba" "$lvl" "$st" "$on" "$uv" "$ui" "$icl" "$aicl" "$fcc" "$fv" "$apsd" "$snk" "$cc" >> "$L/wall.tsv"
	echo "$(now) $regs" >> "$L/regs.txt"
}
limits() { # prints why to stop, or nothing. $1 = 1: a source is plugged in
	# state first: these hold whether or not the numbers read
	case $cc in
	on) ;;
	# right after an unplug the charger temperature reads nonsense and the driver
	# pauses for it until VBUS is back (charging is off in any pause)
	"on paused"*) [ "$1" = 0 ] || { echo "PAUSED charge_control reads '$cc'"; return; } ;;
	*) echo "charge_control reads '$cc'"; return ;;
	esac
	for v in "$bt" "$bv" "$fv" "$fcc" "$icl"; do num "$v" || { echo "UNREAD bt=$bt bv=$bv fv=$fv fcc=$fcc icl=$icl"; return; }; done
	[ "$bt" -le $BT_MAX ] || { echo "battery at $bt (0.1 C), limit $BT_MAX"; return; }
	[ "$bt" -ge $BT_MIN ] || { echo "battery at $bt (0.1 C), limit $BT_MIN"; return; }
	[ -z "$bt0" ] || [ $((bt - bt0)) -le $BT_RISE ] || { echo "battery warmed from $bt0 to $bt (0.1 C)"; return; }
	[ "$bv" -le $BV_MAX ] || { echo "battery at $bv uV, limit $BV_MAX"; return; }
	[ "$fv" -le $FV_LIM ] || { echo "float voltage register $fv uV"; return; }
	[ "$fcc" -le $FCC_LIM ] || { echo "fast charge register $fcc uA"; return; }
	[ "$icl" -le $ICL_LIM ] || { echo "input limit $icl uA"; return; }
	[ "$1" = 1 ] || return
	for v in "$ct" "$uv" "$ui" "$bi"; do num "$v" || { echo "UNREAD ct=$ct uv=$uv ui=$ui bi=$bi"; return; }; done
	[ "$apsd" != ERR ] || { echo "UNREAD regs"; return; }
	[ "$ct" -le $CT_MAX ] || { echo "charger at $ct (0.1 C), limit $CT_MAX"; return; }
	if [ "$icl" -gt $ICL_USB ]; then
		[ "$PHASE" != pc ] || { echo "input limit $icl uA on the PC port"; return; }
		case $apsd in 01|04) echo "input limit $icl uA with BC1.2 result $apsd (a PC)"; return ;; esac
		# no data lines (10) or resistors on them (02): only with 1.5 or 3 A on CC.
		# Twice, because CC may just have changed and the driver checks every 5 s
		case $apsd.$snk in 10.02|10.04|02.02|02.04) ;;
		10.*|02.*) echo "TWICE input limit $icl uA with BC1.2 result $apsd and CC $snk"; return ;; esac
	fi
	[ "$uv" -ge $UV_MIN ] && [ "$uv" -le $UV_MAX ] || { echo "TWICE USB input at $uv uV"; return; }
	[ "$ui" -le $UI_MAX ] || { echo "TWICE USB input at $ui uA"; return; }
	[ "$bi" -le $BI_MAX ] || { echo "TWICE battery current $bi uA"; return; }
}
judge() { # $1 as limits: aborts at once, or UNREAD and TWICE at the 2nd, PAUSED at the 3rd in a row
	why=$(limits "$1")
	case $why in
	'') BAD=0 ;;
	UNREAD*|TWICE*) BAD=$((BAD + 1)); log "warning $BAD: $why"; [ $BAD -lt 2 ] || end abort "$why" 4 ;;
	PAUSED*) BAD=$((BAD + 1)); log "warning $BAD: $why"; [ $BAD -lt 3 ] || end abort "$why" 4 ;;
	*) end abort "$why" 4 ;;
	esac
}
# in the background and with a timeout: a hung system_server must not hold up the limits
say() {
	( timeout 5 cmd notification post -t "doha charge test" doha302 "$1"
	  timeout 5 input keyevent KEYCODE_WAKEUP ) > /dev/null 2>&1 < /dev/null &
}
end() { # done|abort|nocharger <why> <rc>
	[ $ENDED = 0 ] || return; ENDED=1
	trap '' INT TERM HUP; trap - EXIT
	msg="$1: $2. Plug the phone into the PC again."
	if [ $STARTED = 1 ]; then
		echo 0 > "$P" 2>/dev/null
		[ "$1" != abort ] || echo off > $C/charge_control 2>/dev/null
		sleep "${END_S:-6}"; PHASE=end; sample
		log "$1: $2; wall_charge $(rd "$P"), charge_control '$cc', input limit $icl uA, $regs"
		if [ "$1" = abort ]; then
			case $regs in *chg_en=00*usb_il=01*) ;; *) log "THE REGISTERS DO NOT CONFIRM IT: UNPLUG THE CHARGER"; msg="UNPLUG THE CHARGER NOW: $2" ;; esac
		fi
	fi
	echo "$1 $2" > "$L/state"
	say "$msg"	# one message: a second one would replace it
	echo doha302 > "$WL/wake_unlock" 2>/dev/null; sync
	exit "$3"
}
preflight() {
	for f in $C/charge_control $C/regs $C/input_current_limit $B/temp $B/current_now; do
		[ -r "$f" ] || { echo "REFUSED no $f"; return 3; }
	done
	[ -w "$P" ] || { echo "REFUSED no $P: this kernel lacks patch 0275"; return 3; }
	for v in "$MAX_S" "$INTERVAL" "$PC_S" "$SWAP_S"; do num "$v" && [ "$v" -gt 0 ] || { echo "REFUSED bad time '$v'"; return 3; }; done
	cc=$(rd $C/charge_control); bt=$(rd $B/temp); bv=$(rd $B/voltage_now); regs=$(rd $C/regs)
	[ "$cc" = on ] || { echo "REFUSED charge_control is '$cc', need 'on'"; return 3; }
	num "$bt" && num "$bv" || { echo "REFUSED battery unreadable ($bt, $bv)"; return 3; }
	[ "$bt" -ge 170 ] && [ "$bt" -le 320 ] || { echo "REFUSED battery at $bt (0.1 C), start between 17 and 32 C"; return 3; }
	[ "$bv" -le $BV_START ] || { echo "REFUSED battery at $bv uV, start at or below $BV_START (about 70 %)"; return 3; }
	[ "$(reg aicl)" != ERR ] || { echo "REFUSED regs has no aicl field"; return 3; }
	[ "$(rd $C/online)" = 1 ] || { echo "REFUSED no cable: start on the PC port"; return 3; }
	echo "OK battery $bt (0.1 C) $bv uV, BC1.2 result $(reg apsd), CC $(reg snk), AICL $(reg aicl)"
}

case "${1:-}" in
check) preflight; exit $? ;;
start) ;;
*) echo "usage: $0 check | start <logdir>"; exit 2 ;;
esac
L=${2:?logdir}; mkdir -p "$L" || exit 2
echo running > "$L/state"
r=$(preflight); rc=$?; log "$r"
[ $rc = 0 ] || { echo "refused $r" > "$L/state"; exit 3; }
printf 'up\tphase\tbat_dC\tchg_dC\tbat_uV\tbat_uA\tbat_avg_uA\tlevel\tstatus\tonline\tusb_uV\tusb_uA\ticl_uA\taicl_reg\tfcc_uA\tfv_uV\tapsd\tcc_snk\tcontrol\n' > "$L/wall.tsv"
echo doha302 > "$WL/wake_lock" 2>/dev/null
trap 'end abort "signal" 4' INT TERM HUP
trap 'end abort "the script ended early" 4' EXIT
STARTED=1; bt0=$(rd $B/temp)
num "$bt0" || end abort "battery temperature unreadable" 4

PHASE=pc; echo 1 > "$P"
[ "$(rd "$P")" = Y ] || end abort "wall_charge does not read back" 4
t=$(now)
while [ $(($(now) - t)) -lt "$PC_S" ]; do sample; judge 1; sleep "$INTERVAL"; done
log "PC port: input limit stayed at or below 500 mA for $PC_S s"

PHASE=swap; echo swap > "$L/state"; say "Now unplug the PC cable and plug in the wall charger."
t=$(now); gone=0
while :; do
	sample
	if [ "$on" = 0 ]; then gone=1; judge 0; else judge 1; [ $gone = 0 ] || break; fi
	[ $(($(now) - t)) -lt "$SWAP_S" ] || end nocharger "no wall charger within $SWAP_S s" 5
	sleep 1
done

PHASE=wall; echo wall > "$L/state"; log "a source is plugged in"; BAD=0; t=$(now); t30=0
while :; do
	el=$(($(now) - t))
	[ $el -lt "$MAX_S" ] || break
	sample
	if [ "$on" = 0 ]; then
		gone=$((gone + 1)); judge 0
		[ $gone -lt 4 ] || end done "unplugged after $el s, highest input limit $HI uA" 0
	else
		gone=0; judge 1
		[ "$icl" -le $HI ] || { HI=$icl; log "input limit $icl uA after $el s, BC1.2 result $apsd, CC $snk"; }
		if [ $t30 = 0 ] && [ $el -ge 30 ]; then
			t30=1
			[ "$HI" -gt $ICL_USB ] || { log "still 500 mA after 30 s: source not taken for a wall charger (BC1.2 result $apsd, CC $snk)"; say "Still 500 mA. See the log."; }
		fi
		[ "$st" != Full ] || end done "full after $el s, highest input limit $HI uA" 0
	fi
	sleep "$INTERVAL"
done
end done "time is up ($MAX_S s), highest input limit $HI uA" 0
