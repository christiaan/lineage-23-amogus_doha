#!/system/bin/sh
# Runs ON the phone as root (pushed and started by discharge-run.sh; doha_android#302,
# backlog 622). POSIX sh: no bashisms, only toybox tools.
#   discharge-phone.sh check            read-only: prints OK or REFUSED <why>, exit 0 / 3
#   discharge-phone.sh start <logdir>   check, then charge_control off + load, until a stop
#                                       condition, then charge_control on (always)
# Why: with the cable in the phone sits at 97 % hands-off (input ~357 mA, battery
# current_now 0), so load alone does not discharge it. `echo off > charge_control` stops
# charging and also suspends the USB input (PMI632-CHARGER.md), which drops adb: the
# log goes to a file on /data, not over adb, and the host pulls it when adb is back.
# Refuses unless: qcom_pmi632_charger.allow_control=1 is in /proc/cmdline (patch 0144,
# 0444 module parameter), battery >= START_PCT, an androidboot.doha.timeout bring-up
# timer is on the command line with at least MAX_S + 300 s left (its return wipes /data,
# so the run must end and the host must pull before that).
# Stops (each writes `on` and a reason): capacity <= STOP_PCT (90, the main stop);
# hard floor voltage_now <= FLOOR_UV (3.45 V, see below), instantaneous; MAX_S elapsed, unreadable
# voltage, temperature out of 2..58 C, ANY thermal zone >= 55 C (sampled every INTERVAL s = 2;
# #232 c16793: this kernel does no CPU throttling, 8 busy loops took cpu5 from 41 to 73 C in
# 2 s), no thermal zone readable, `off` not read back, SIGTERM/SIGINT/HUP, any error (EXIT trap).
# There is NO "rest voltage" stop (#302 c17402, backlog 671): the first version stopped when
# VBAT after a 5 s `on` rest was <= 4.25 V, but this battery rests at 4.22 V at 95 %, so the
# run ended at 95 % after 15 s and could never reach 90 %. Capacity decides, VBAT only guards.
# Timer arithmetic (backlog 640): 97 -> 90 % is 7 % of ~5000 mAh = ~350 mAh; the phone
# drains ~500-1000 mA under the 2 busy loops + full screen (net of the ~0 mA the charger
# gives with `off`), so 20-40 min. MAX_S = 2400 s (40 min) covers the slow end; the timer
# must have MAX_S + MARGIN_S = 2700 s left at the start, plus the time the host spends on
# boot, root and push before it (~10-30 min): set androidboot.doha.timeout to ~5400 s
# (90 min) and start the run within ~45 min of the boot.
# FLOOR_UV (#302 c18226 point 6): was 3.9 V, which a loaded cell already reaches near 60 %
# (PMI632-CHARGER.md p302q: PON OCV 3.96 V = ~60 %, VBAT 3.91 -> 3.70 V under ~550 mA), so a
# `--to 40..70` chain would end on the floor before its target. OCV table (patch 0055):
# 40 % = 3.826 V, 30 % = 3.802 V, 0 % = 3.40 V; loaded sag seen 170-260 mV (p1223q-1: 4.05 V
# under -511 mA at 90 %, 4.22 V rest 2 s later). So at the 30 % capacity floor the loaded VBAT
# is ~3.54-3.63 V; 3.45 V stays below that and 250 mV above the stock cut-off
# (vbatt-cutoff-mv 3200, the driver's 0 % rule). The capacity floor (30 %) is the real stop;
# FLOOR_UV only catches a capacity that lies.
# Timing (MAX_S, restore watch) uses CLOCK (/proc/uptime), not `date`: NITZ/NTP can step it.
# Exit codes: 0 stop condition, 3 refused, 4 signal, 5 shell exit, 6 off refused, 7 voltage
# unreadable, 8 temperature, 9 no thermal zone, 10 thermal, 11 restore not confirmed (`on`
# refused or faulted at the end of the watch; state `done restore-failed: <reason> ...`).
# Load: at most 2 busy loops, pinned to the little cores cpu0-1 (taskset), screen on at full brightness, no sound, no vibration.
# Env (defaults): CHG_PS=/sys/class/power_supply CMDLINE=/proc/cmdline UPTIME=/proc/uptime
#   START_PCT=91 STOP_PCT=90 FLOOR_UV=3450000 MAX_S=2400 INTERVAL=2 LOAD=1 THERM_DIR=/sys/class/thermal TMAX_MC=55000
#   MARGIN_S=300 (needed between the end of the run and the timer) CLOCK=/proc/uptime
#   RESTORE_WATCH_S=120 WATCH_STEP=2 RETRY_SLEEP=1
CHG_PS=${CHG_PS:-/sys/class/power_supply}
CMDLINE=${CMDLINE:-/proc/cmdline}
UPTIME=${UPTIME:-/proc/uptime}
START_PCT=${START_PCT:-91}; STOP_PCT=${STOP_PCT:-90}
FLOOR_UV=${FLOOR_UV:-3450000}; CLOCK=${CLOCK:-/proc/uptime}
MAX_S=${MAX_S:-2400}; INTERVAL=${INTERVAL:-2}; LOAD=${LOAD:-1}; MARGIN_S=${MARGIN_S:-300}
THERM_DIR=${THERM_DIR:-/sys/class/thermal}; TMAX_MC=${TMAX_MC:-55000}

CHG=""; BAT=""; LOGDIR=""; OFF_WRITTEN=0; RESTORED=0; RESTORE_OK=1; RESTORE_CC=""; BUSY_PIDS=""; BRIGHT=""; HB=0

node_of() { # <type>: first power_supply node whose `type` file matches
	for n in "$CHG_PS"/*; do
		[ -f "$n/type" ] && [ "$(cat "$n/type" 2>/dev/null)" = "$1" ] && { echo "$n"; return; }
	done
}
rd() { cat "$1" 2>/dev/null || echo -; }
now() { # monotonic seconds (boot time): a wall-clock step must not move the time limits
	read -r u _ 2>/dev/null < "$CLOCK"; u=${u%%.*}; case $u in ''|*[!0-9]*) u=0 ;; esac; echo "$u"
}
log() { [ -n "$LOGDIR" ] && echo "$(date +%s) $*" >> "$LOGDIR/discharge.log"; }

preflight() { # sets CHG BAT; prints REFUSED <why> and returns 3, or OK
	CHG=$(node_of USB); BAT=$(node_of Battery)
	[ -n "$CHG" ] && [ -f "$CHG/charge_control" ] || { echo "REFUSED no USB charger node with charge_control"; return 3; }
	[ -n "$BAT" ] || { echo "REFUSED no Battery node"; return 3; }
	case " $(cat "$CMDLINE" 2>/dev/null) " in
	*" qcom_pmi632_charger.allow_control=1 "*) ;;
	*) echo "REFUSED qcom_pmi632_charger.allow_control=1 is not in $CMDLINE (charge_control would not take writes)"; return 3 ;;
	esac
	cap=$(cat "$BAT/capacity" 2>/dev/null); case $cap in ''|*[!0-9]*) echo "REFUSED capacity unreadable"; return 3 ;; esac
	# mksh arithmetic and `test` are 32-bit signed (#256): a wide or octal-looking number would wrap
	# and could make the timer check below pass, so refuse before anything is written
	for v in START_PCT STOP_PCT MAX_S MARGIN_S; do
		eval "w=\$$v"
		case $w in ''|*[!0-9]*|?????????*|0?*) echo "REFUSED $v '$w': digits only, at most 8, no leading zero (32-bit shell)"; return 3 ;; esac
	done
	case $STOP_PCT in ''|*[!0-9]*) echo "REFUSED STOP_PCT '$STOP_PCT' is not a number"; return 3 ;; esac
	[ "$STOP_PCT" -ge "${MIN_STOP_PCT:-30}" ] || { echo "REFUSED STOP_PCT $STOP_PCT % is below the hard floor ${MIN_STOP_PCT:-30} %"; return 3; }
	[ "$cap" -ge "$START_PCT" ] || { echo "REFUSED capacity $cap % below $START_PCT %: nothing to discharge, and 'on' stays safe only near full"; return 3; }
	tmo=$(tr ' ' '\n' < "$CMDLINE" 2>/dev/null | sed -n 's/^androidboot\.doha\.timeout=//p')
	case $tmo in ''|*[!0-9]*) echo "REFUSED no androidboot.doha.timeout=<s> in $CMDLINE (no bring-up timer: nothing ends the run or returns the phone)"; return 3 ;; esac
	# Same rule as the phone's init (#256: mksh arithmetic and `test` are 32 bit, so a 10-digit
	# value would wrap and could look like plenty of time): 60..99999999, no leading zero,
	# else the init falls back to 1800 s. Judge by that, not by what the command line says.
	case $tmo in 0*|?????????*) tmo=1800 ;; esac
	[ "$tmo" -ge 60 ] || tmo=1800
	up=$(cut -d. -f1 "$UPTIME" 2>/dev/null); case $up in ''|*[!0-9]*|??????????*) echo "REFUSED uptime unreadable"; return 3 ;; esac
	left=$((tmo - up)); need=$((MAX_S + MARGIN_S))
	[ "$left" -ge "$need" ] || { echo "REFUSED timer has $left s left, need $need s (run $MAX_S s + $MARGIN_S s margin to pull the log before the return wipes /data); repack-timeout.sh or reboot"; return 3; }
	echo "OK cap=$cap timer_left=${left}s"
}

# The driver checks VBAT only at an `on` and every 5 s afterwards, and a battery that sagged
# under load relaxes upwards for a minute or more after the load stops (#302 c16911: `on` at
# 4.06 V was taken, then "charging switched off: battery voltage above the float voltage
# (4317429 uV)" ~90 s later and charge_control read `off fault:`). A read-back of `on` right
# after the write therefore proves nothing. Watch for RESTORE_WATCH_S after every restore
# (#302 c18226: the old gate "only if VBAT >= 4.15 V" skipped exactly the c16911 case, `on`
# at a sagged 4.06 V, and the p1223q-1 restore at 4.05 V); on `off...` log the driver's
# fault text and write `on` again (taken only once VBAT is back at or below 4.3 V). The
# restore counts as confirmed only if charge_control reads on* when the watch ends.
hbeat() { # restoring-state heartbeat: a counter the host sees advance (a dead script stops it)
	[ -n "$LOGDIR" ] || return 0; HB=$((HB + 1)); echo "$HB" > "$LOGDIR/hb" 2>/dev/null
}
restore_watch() {
	[ "${RESTORE_WATCH_S:-120}" -gt 0 ] 2>/dev/null || return 0
	wend=$(( $(now) + RESTORE_WATCH_S ))
	log "watching charge_control for ${RESTORE_WATCH_S:-120} s after the restore (VBAT $(rd "$BAT/voltage_now"))"
	while [ "$(now)" -lt "$wend" ]; do
		sleep "${WATCH_STEP:-2}"; hbeat
		v=$(cat "$CHG/charge_control" 2>/dev/null)
		case $v in
		on*) ;;
		*) log "fault after restore: charge_control reads '$v', VBAT $(rd "$BAT/voltage_now"); writing on again"
		   echo on > "$CHG/charge_control" 2>/dev/null
		   v=$(cat "$CHG/charge_control" 2>/dev/null)
		   case $v in on*) log "charge_control on again ($v)" ;; *) log "WARNING charge_control on refused after the fault (reads '$v', VBAT $(rd "$BAT/voltage_now")): stays off until the battery is at or below 4.3 V and on is written, or the reboot" ;; esac ;;
		esac
	done
	# one more step before the verdict: an `on` rewritten in the last step proves nothing yet
	sleep "${WATCH_STEP:-2}"; v=$(cat "$CHG/charge_control" 2>/dev/null)
	case $v in on*) log "watch over: charge_control '$v'" ;; *) RESTORE_OK=0; RESTORE_CC=$v; log "watch over: charge_control NOT on ('$v'), VBAT $(rd "$BAT/voltage_now")" ;; esac
}
restore() { # idempotent: always try `on`, stop the load, put the screen back
	[ "$RESTORED" = 1 ] && return; RESTORED=1
	busy_stop
	if [ "$OFF_WRITTEN" = 1 ] && [ -n "$CHG" ]; then
		# state `restoring` + heartbeat: the 120 s watch writes no tsv rows, so the host's
		# stale check must tell it from a dead script (state stays `running` otherwise)
		[ -n "$LOGDIR" ] && { echo restoring > "$LOGDIR/state"; hbeat; }
		i=0
		while [ $i -lt 5 ]; do
			hbeat; echo on > "$CHG/charge_control" 2>/dev/null; v=$(cat "$CHG/charge_control" 2>/dev/null)
			case $v in on*) log "charge_control on ($v)"; break ;; esac
			i=$((i + 1)); sleep "${RETRY_SLEEP:-1}"
		done
		if [ $i -lt 5 ]; then restore_watch
		else RESTORE_OK=0; RESTORE_CC=$v; log "WARNING charge_control on FAILED (reads '$v', voltage $(rd "$BAT/voltage_now")): charging stays off until the reboot"; fi
	fi
	[ -n "$BRIGHT" ] && settings put system screen_brightness "$BRIGHT" > /dev/null 2>&1
	[ "$LOAD" = 1 ] && svc power stayon false > /dev/null 2>&1
	[ -n "$LOGDIR" ] && sync
}
finish() { # <reason> <exit code>
	# A second signal must not cut this restore short (#302 c18226 point 4: RESTORED=1 is set
	# first, so a nested finish skipped the retries and the watch and overwrote the reason).
	trap '' INT TERM HUP
	reason=$1; rc=$2
	restore
	# A restore that is not confirmed gets its own state and exit code (point 2): the
	# stop reason's rc 0 would tell the host "done, charging on".
	[ "$RESTORE_OK" = 1 ] || { reason="restore-failed: $reason; charge_control '$RESTORE_CC'"; rc=11; }
	[ -n "$LOGDIR" ] && echo "done $reason" > "$LOGDIR/state" && log "done $reason, capacity $(rd "$BAT/capacity") voltage $(rd "$BAT/voltage_now")" && sync
	trap - EXIT INT TERM HUP
	exit "$rc"
}

load_start() {
	[ "$LOAD" = 1 ] || return 0
	BRIGHT=$(settings get system screen_brightness 2>/dev/null); case $BRIGHT in ''|*[!0-9]*) BRIGHT="" ;; esac
	svc power stayon true > /dev/null 2>&1
	input keyevent KEYCODE_WAKEUP > /dev/null 2>&1
	settings put system screen_brightness 255 > /dev/null 2>&1
	# 2 loops at most, on cpu0 and cpu1 (little cores): more heat is not needed to drain
	# the battery and there is no throttling to catch it
	busy_start
}
busy_start() {
	for m in 1 2; do
		taskset "$m" sh -c 'while :; do :; done' > /dev/null 2>&1 & BUSY_PIDS="$BUSY_PIDS $!"
	done
}
busy_stop() { for p in $BUSY_PIDS; do kill "$p" 2>/dev/null; done; BUSY_PIDS=""; }
therm_hot() { # prints "<zone> <mC>" of the first zone >= TMAX_MC, or NOREAD if none readable
	any=0
	for z in "$THERM_DIR"/thermal_zone*; do
		t=$(cat "$z/temp" 2>/dev/null); case $t in ''|*[!0-9-]*) continue ;; esac
		any=1; case $t in ??????????*) echo "${z##*/} $t"; return 0 ;; esac	# too wide for 32-bit test: fail closed
		[ "$t" -ge "$TMAX_MC" ] && { echo "${z##*/} $t"; return 0; }
	done
	[ $any = 1 ] || echo NOREAD
	return 0
}

case "${1:-}" in
check) preflight; exit $? ;;
start)
	LOGDIR=${2:?usage: start <logdir>}
	mkdir -p "$LOGDIR" && : > "$LOGDIR/discharge.log" || { echo "cannot write $LOGDIR"; exit 1; }
	echo starting > "$LOGDIR/state"
	preflight > "$LOGDIR/preflight.txt"; rc=$?
	cat "$LOGDIR/preflight.txt" >> "$LOGDIR/discharge.log"
	if [ $rc != 0 ]; then echo "refused" > "$LOGDIR/state"; sync; exit 3; fi
	trap 'finish "signal" 4' INT TERM HUP
	trap 'finish "error (shell exit)" 5' EXIT
	printf 'elapsed_s\tcapacity\tvoltage_uv\tcurrent_ua\tstatus\tcharge_control\ttemp_dC\n' > "$LOGDIR/discharge.tsv"
	# OFF_WRITTEN first: a trap between the write and the flag must still write `on`
	# (point 3); `on` with nothing turned off does no harm.
	OFF_WRITTEN=1; echo off > "$CHG/charge_control" 2>/dev/null
	v=$(cat "$CHG/charge_control" 2>/dev/null)
	case $v in off*) ;; *) log "charge_control did not read back off ('$v')"; finish "off refused" 6 ;; esac
	log "charge_control off"
	echo running > "$LOGDIR/state"
	load_start
	t0=$(now)
	while :; do
		el=$(( $(now) - t0 ))
		cap=$(rd "$BAT/capacity"); uv=$(rd "$BAT/voltage_now"); ua=$(rd "$BAT/current_now")
		st=$(rd "$BAT/status"); cc=$(rd "$CHG/charge_control"); tp=$(rd "$BAT/temp")
		printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$el" "$cap" "$uv" "$ua" "$st" "$cc" "$tp" >> "$LOGDIR/discharge.tsv"
		sync
		case $uv in ''|-|*[!0-9]*|??????????*) finish "voltage unreadable" 7 ;; esac
		[ "$uv" -le "$FLOOR_UV" ] && finish "voltage floor $uv <= $FLOOR_UV" 0
		case $cap in ''|-|*[!0-9]*) ;; *) [ "$cap" -le "$STOP_PCT" ] && finish "capacity $cap <= $STOP_PCT" 0 ;; esac
		case $tp in ''|-|*[!0-9-]*) ;; ??????*) finish "temperature $tp out of 2..58 C" 8 ;; *) if [ "$tp" -lt 20 ] || [ "$tp" -gt 580 ]; then finish "temperature $tp out of 2..58 C" 8; fi ;; esac
		th=$(therm_hot)
		case $th in '') ;; NOREAD) finish "no thermal zone readable" 9 ;; *) finish "thermal $th mC >= $TMAX_MC" 10 ;; esac
		[ "$el" -ge "$MAX_S" ] && finish "time $el s >= $MAX_S" 0
		sleep "$INTERVAL"
	done ;;
*) echo "usage: $0 check | start <logdir>" >&2; exit 2 ;;
esac
