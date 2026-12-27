#!/bin/bash
# Host side of the unattended discharge below 90 % with the cable in (doha_android#302,
# backlog 622). Written at the desk, NOT yet run on the phone.
#
# Usage: discharge-run.sh run <runname> [max_minutes]   (default 40)
#        discharge-run.sh run <runname> [max_minutes] --to <pct>   chained legs down to <pct> (30..89)
#        discharge-run.sh pull <runname>                 pull the phone-side log again
#        discharge-run.sh selftest                       fake adb + fake sysfs, no phone
#
# Why: at 97 % on the cable the PMI632 stays hands-off (input ~357 mA, battery current_now
# 0), so load does not discharge it. `charge_control off` stops charging but also
# suspends the USB input (PMI632-CHARGER.md), so adb drops. The phone script
# (discharge-phone.sh, pushed to /data/local/tmp/doha-discharge) therefore runs detached
# on the phone, writes its log to /data there, and always writes `on` at 4.25 V, at
# capacity <= 80 %, after max_minutes, or on any error. This script only starts it and
# keeps polling: adb gone is normal while the input is suspended; every poll that works
# pulls the log dir to <logs>/<run>/, so only the last poll interval is ever at risk.
#
# Needs a keyed mainline image with qcom_pmi632_charger.allow_control=1 in its cmdline
# (repack-cmdline.sh, backlog 623) and the bring-up timer with at least max_minutes + 5
# minutes left: the timer's return goes through recovery, which wipes /data and formats
# /metadata (pstore is replaced too), so the log must be pulled before it. The phone
# script checks that and refuses otherwise.
#
# Stop logic (backlog 640): capacity <= STOP_PCT (90); no rest-voltage stop (#302 c17402:
# the battery rests at 4.22 V at 95 %), only a hard floor of 3.45 V stops at once (was 3.9 V,
# which a loaded cell reaches near 60 %: see FLOOR_UV in discharge-phone.sh). Timer: 97 -> 90 % takes 20-40 min, so bring-up timer ~5400 s
# (details in discharge-phone.sh).
# Exit: 0 run ended on a stop condition (voltage, capacity or time) and the log is
# pulled; 1 it ended on an error (the reason is in the log); 2 guard/usage; 3 phone
# refused (nothing written); 5 adb did not come back before the deadline and no final
# log was pulled (stop; do not unplug-test without the owner); 6 the phone-side log is
# gone (reboot or wipe), only what earlier polls pulled exists; 7 charging is not confirmed
# on at the end (the phone's restore failed, state `done restore-failed: ...`, or
# charge_control read back over adb is not on* even after one more `on`); 8 the phone
# script is gone while its state still says running (uptime went down = reboot, or no new
# discharge.tsv row for DISCHARGE_STALE_S (60) s with adb up): `on` is written over adb.
# --to <pct> (backlog 746, #302: the low-charge SIGN test needs 40-70 %): chain of legs
# <run>-leg1, -leg2, ... each the phone-side run above with START_PCT = the capacity now
# and STOP_PCT = max(pct, capacity - DISCHARGE_LEG_PCT (10)), max_minutes per leg, so every
# leg keeps the phone script's own preflight (timer must hold MAX_S + MARGIN_S: a leg the
# timer cannot cover is refused by the phone and the chain stops with that reason) and its
# thermal / floor-voltage / time guards. Between legs charge_control is `on` and the phone
# rests DISCHARGE_REST_S (120) so the cell cools. The chain ends with charge_control read
# back `on`. On SIGINT/SIGTERM the host tries `on` too, but adb is gone while a leg runs
# (input suspended), so the phone-side leg's own trap/timeout is what restores it. Hard floor: pct below 30 is refused and
# pct >= 90 is a plain run. The chain stops with non-zero on a leg that ends on thermal,
# voltage floor or error, on a leg that made no progress, or after 12 legs. Only a plan until
# the owner runs it on the phone. Exit: as a leg's, 0 = target reached, 1 stopped by a guard.
# Env: DISCHARGE_MAX_S (overrides minutes), DISCHARGE_POLL (s, 15),
#      DISCHARGE_SLACK_S (s after max before giving up, 900), PHONE_DIR,
#      DISCHARGE_LEG_PCT (10), DISCHARGE_REST_S (120), DISCHARGE_STALE_S (60).
d=$(cd "$(dirname "$0")" && pwd)
. "$d/lib/doha-test.sh"
PD=${PHONE_DIR:-/data/local/tmp/doha-discharge}
# PD goes unquoted into `adb shell` strings: allow only a plain absolute path
[[ $PD =~ ^/[A-Za-z0-9._/-]+$ ]] || { echo "PHONE_DIR '$PD' must be an absolute path of [A-Za-z0-9._/-]" >&2; exit 2; }
# LEG_START/LEG_STOP are chain()'s internal hand-over to run(): never take them from the
# environment (a stray exported LEG_STOP=10 would bypass the 30 % floor).
unset LEG_START LEG_STOP

ok32() { [[ $1 =~ ^(0|[1-9][0-9]{0,7})$ ]]; } # fits the phone's 32-bit shell: <= 8 digits, no leading zero
pull() { # <logdir> <run>: copy the phone's log dir; quiet failure
	timeout -k 2 60 adb -s "$DOHA_S" pull "$PD/discharge-$2" "$1/" > /dev/null 2>&1 < /dev/null
}
cc_read() { # charge_control of the USB node over adb, empty if adb or the node is gone
	AT=15 doha_sh 'p=${CHG_PS:-/sys/class/power_supply}; for n in $p/*; do [ "$(cat $n/type 2>/dev/null)" = USB ] && [ -f $n/charge_control ] && { cat $n/charge_control; break; }; done' 2>/dev/null | tr -d '\r'
}

run() {
	local run=$1 min=${2:-40} max dl state last="" seen_gone=0 rc out penv up0 up rows lrows=-1 tlast cc hb lhb="" thb rs0=0 rbound stale=${DISCHARGE_STALE_S:-60}
	[[ $stale =~ ^[0-9]+$ ]] && [ "$stale" -ge 1 ] || { echo "DISCHARGE_STALE_S must be a number >= 1: $stale" >&2; return 2; }
	[[ $min =~ ^[0-9]+$ ]] && [ "$min" -ge 1 ] || { echo "max_minutes must be a number >= 1: $min" >&2; return 2; }
	# what goes to the phone as MAX_S/START_PCT/STOP_PCT runs in mksh (32-bit signed, leading
	# zero = octal, #256): a wide value would wrap there and could make its timer check pass
	ok32 "$min" || { echo "REFUSED max_minutes '$min': at most 8 digits, no leading zero (phone shell is 32-bit)" >&2; return 2; }
	max=${DISCHARGE_MAX_S:-$((min * 60))}
	ok32 "$max" || { echo "REFUSED run length '$max' s: digits only, at most 8, no leading zero (phone shell is 32-bit)" >&2; return 2; }
	if [ -n "${LEG_STOP:-}" ]; then # floor wherever a stop level reaches the phone, not only in chain
		ok32 "$LEG_STOP" && ok32 "${LEG_START:-}" && [ "$LEG_STOP" -ge 30 ] || { echo "REFUSED stop level '$LEG_STOP' (start '${LEG_START:-}'): hard floor is 30 %" >&2; return 2; }
	fi
	penv="MAX_S=$max${LEG_STOP:+ START_PCT=$LEG_START STOP_PCT=$LEG_STOP}"
	LEG_STATE=""
	doha_guard || return 2
	local ld; ld=$(doha_logdir "$run") || return 2
	doha_root || { echo "no root adb: charge_control needs root" >&2; return 2; }
	doha_sh "mkdir -p $PD" > /dev/null
	timeout -k 2 60 adb -s "$DOHA_S" push "$d/discharge-phone.sh" "$PD/discharge-phone.sh" > /dev/null < /dev/null || { echo "push failed" >&2; return 2; }
	out=$(MAX_S=$max AT=30 doha_sh "$penv sh $PD/discharge-phone.sh check"); rc=$?
	echo "phone check: $out"
	[ $rc = 0 ] && [[ $out == OK* ]] || { echo "REFUSED by the phone check; nothing was written" ; return 3; }
	up0=$(AT=10 doha_sh 'cut -d. -f1 ${UPTIME:-/proc/uptime}' | tr -d '\r\n'); [[ $up0 =~ ^[0-9]+$ ]] || up0=""
	echo "start $(date +%T): charge_control off, load on; max $max s; log $ld/discharge-$run (phone: $PD/discharge-$run)"
	timeout -k 2 30 adb -s "$DOHA_S" shell "$penv nohup setsid sh $PD/discharge-phone.sh start $PD/discharge-$run > /dev/null 2>&1 < /dev/null &" < /dev/null
	dl=$(( $(date +%s) + max + ${DISCHARGE_SLACK_S:-900} )); tlast=$(date +%s)
	sleep "${DISCHARGE_POLL:-15}"
	while [ "$(date +%s)" -lt "$dl" ]; do
		# one call: state, uptime, tsv rows (the last two tell a dead phone script from a live one)
		out=$(AT=10 doha_sh "cat $PD/discharge-$run/state 2>/dev/null || echo MISSING; cut -d. -f1 \${UPTIME:-/proc/uptime}; cat $PD/discharge-$run/discharge.tsv 2>/dev/null | wc -l; cat $PD/discharge-$run/hb 2>/dev/null || echo -") && state=$(tr -d '\r' <<<"$out" | sed -n 1p) || state=""
		up=$(tr -d '\r' <<<"$out" | sed -n 2p); rows=$(tr -d '\r ' <<<"$out" | sed -n 3p); hb=$(tr -d '\r ' <<<"$out" | sed -n 4p)
		if [ -z "$state" ]; then
			[ "$seen_gone" = 0 ] && echo "$(date +%T) adb gone (expected while the USB input is suspended), polling"
			seen_gone=1
		else
			[ "$seen_gone" = 1 ] && echo "$(date +%T) adb back"
			seen_gone=0
			pull "$ld" "$run"
			[ "$state" != "$last" ] && echo "$(date +%T) state: $state"
			last=$state
			if [ "$state" = running ] || [ "$state" = restoring ]; then # adb is up although the leg should hold the input suspended
				local why=""
				if [ "$state" = running ]; then
					[ "$rows" != "$lrows" ] && { lrows=$rows; tlast=$(date +%s); }
				else # restore watch (up to RESTORE_WATCH_S, no tsv rows): alive while the heartbeat advances, bounded
					[ "$rs0" = 0 ] && { rs0=$(date +%s); thb=$rs0; }
					[ "$hb" != "$lhb" ] && { lhb=$hb; thb=$(date +%s); }
					tlast=$thb
					rbound=$(( ${RESTORE_WATCH_S:-120} + ${WATCH_STEP:-2} + ${DISCHARGE_RESTORE_MARGIN_S:-30} ))
					[ $(( $(date +%s) - rs0 )) -ge "$rbound" ] && why="restoring for over $rbound s (watch $((${RESTORE_WATCH_S:-120})) s + step + margin)"
				fi
				[ -n "$up0" ] && [[ $up =~ ^[0-9]+$ ]] && [ "$up" -lt "$up0" ] && why="phone uptime $up s < $up0 s at the start: it rebooted"
				[ -z "$why" ] && [ $(( $(date +%s) - tlast )) -ge "$stale" ] && why="no new discharge.tsv row or restore heartbeat for $stale s with adb up"
				if [ -n "$why" ]; then
					LEG_STATE="script gone"
					echo "phone script gone while state says running ($why); writing charge_control on over adb"
					cc_on && echo "charge_control on verified" || echo "WARNING could not confirm charge_control on: reads '$(cc_read)'" >&2
					return 8
				fi
			fi
			case $state in
			MISSING) echo "phone-side log is gone (reboot, timer return or the script never started); kept: $(ls "$ld/discharge-$run" 2>/dev/null | tr '\n' ' ')"; return 6 ;;
			refused) cat "$ld/discharge-$run/preflight.txt" 2>/dev/null; return 3 ;;
			done*)
				LEG_STATE=$state
				tail -2 "$ld/discharge-$run/discharge.tsv" 2>/dev/null | sed 's/^/last sample: /'
				tail -3 "$ld/discharge-$run/discharge.log" | sed 's/^/phone log: /'
				# never trust the stop reason alone (#302 c18226 point 2): read charging back
				cc=$(cc_read)
				if [[ $state == "done restore-failed"* ]] || [[ $cc != on* ]]; then
					echo "WARNING $state; charge_control reads '$cc': charging NOT confirmed on, writing on once more" >&2
					if cc_on; then echo "charge_control on now (verified)"; else echo "WARNING charge_control still not on ('$(cc_read)'): it stays off until VBAT <= 4.3 V and on is written, or the reboot" >&2; fi
					echo "pulled to $ld/discharge-$run"
					return 7
				fi
				echo "$state; charge_control '$cc'; pulled to $ld/discharge-$run; next: charge-check.sh run <run> 180 while charge_control is on and below 4.25 V"
				case $state in "done voltage"*|"done capacity"*|"done time"*) return 0 ;; *) return 1 ;; esac ;;
			esac
		fi
		sleep "${DISCHARGE_POLL:-15}"
	done
	echo "no final log before the deadline ($((max + ${DISCHARGE_SLACK_S:-900})) s): adb never came back. The phone script writes 'on' by itself; do not unplug-test without the owner. Partial log: $(ls "$ld/discharge-$run" 2>/dev/null | tr '\n' ' ')"
	return 5
}

# ---- chained legs to a target capacity (backlog 746) ---------------------------
bat_cap() { # capacity of the Battery node on the phone, empty if unreadable
	local o; o=$(AT=15 doha_sh 'p=${CHG_PS:-/sys/class/power_supply}; for n in $p/*; do [ "$(cat $n/type 2>/dev/null)" = Battery ] && { cat $n/capacity; break; }; done') || return 1
	o=$(tr -d '\r\n ' <<<"$o"); [[ $o =~ ^[0-9]+$ ]] && echo "$o"
}
cc_on() { # write `on` (the safe state) and read it back; true if it reads on
	local p='p=${CHG_PS:-/sys/class/power_supply}; for n in $p/*; do [ "$(cat $n/type 2>/dev/null)" = USB ] && [ -f $n/charge_control ] && { echo on > $n/charge_control; cat $n/charge_control; break; }; done'
	AT=15 doha_sh "$p" 2>/dev/null | tr -d '\r' | grep -q '^on'
}
chain_end() { # trap: leave charge_control on, then exit 130
	trap - INT TERM HUP
	echo "$(date +%T) signal: writing charge_control on (the phone-side leg restores by itself too)"
	cc_on || echo "WARNING could not confirm charge_control on over adb; the phone script restores it, or the reboot" >&2
	exit 130
}
chain() { # <run> <min> <to>
	local run=$1 min=$2 to=$3 leg=0 cap prev="" step=${DISCHARGE_LEG_PCT:-10} rc
	[[ $to =~ ^[0-9]+$ ]] || { echo "--to needs a number: $to" >&2; return 2; }
	[ "$to" -ge 30 ] || { echo "REFUSED --to $to: hard floor is 30 % (never let the phone run flat)" >&2; return 2; }
	[ "$to" -le 89 ] || { echo "--to $to: the plain run (no --to) already stops at 90 %" >&2; return 2; }
	[[ $step =~ ^[0-9]+$ ]] && [ "$step" -ge 1 ] || { echo "DISCHARGE_LEG_PCT must be >= 1" >&2; return 2; }
	# a non-numeric rest makes `sleep` fail at once: the cell would get no rest between legs
	[[ ${DISCHARGE_REST_S:-120} =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "DISCHARGE_REST_S must be a number of seconds: ${DISCHARGE_REST_S}" >&2; return 2; }
	doha_guard || return 2
	doha_root || { echo "no root adb: charge_control needs root" >&2; return 2; }
	trap chain_end INT TERM HUP
	while :; do
		cap=$(bat_cap) || cap=""
		[ -n "$cap" ] || { echo "chain stopped: capacity unreadable before leg $((leg + 1))" >&2; cc_on; return 1; }
		if [ "$cap" -le "$to" ]; then
			echo "target reached: capacity $cap % <= $to % after $leg leg(s)"
			cc_on && echo "charge_control on verified" || { echo "WARNING charge_control not confirmed on" >&2; return 1; }
			return 0
		fi
		[ -z "$prev" ] || [ "$cap" -lt "$prev" ] || { echo "chain stopped: no progress ($prev % -> $cap %) in leg $leg" >&2; cc_on; return 1; }
		[ "$leg" -lt 12 ] || { echo "chain stopped: 12 legs and still $cap % (target $to %)" >&2; cc_on; return 1; }
		leg=$((leg + 1)); prev=$cap
		LEG_START=$cap LEG_STOP=$((cap - step)); [ "$LEG_STOP" -ge "$to" ] || LEG_STOP=$to
		echo "$(date +%T) leg $leg: $cap % -> $LEG_STOP % (target $to %)"
		run "$run-leg$leg" "$min"; rc=$?
		if [ $rc != 0 ]; then
			[ $rc = 3 ] && [ "$leg" -gt 1 ] && echo "chain stopped: leg $leg refused by the phone (usually the bring-up timer cannot hold another $((${DISCHARGE_MAX_S:-$((min * 60))} + ${MARGIN_S:-300})) s leg: see the REFUSED line above)" >&2
			echo "chain stopped: leg $leg rc $rc (state: ${LEG_STATE:-none})" >&2; cc_on; return $rc
		fi
		case $LEG_STATE in
		"done capacity"*|"done time"*) ;;
		*) echo "chain stopped: leg $leg ended on '$LEG_STATE'" >&2; cc_on; return 1 ;;
		esac
		echo "$(date +%T) resting ${DISCHARGE_REST_S:-120} s with charge_control on"
		sleep "${DISCHARGE_REST_S:-120}"
		cc_on || { echo "chain stopped: charge_control not confirmed on after leg $leg" >&2; return 1; }
	done
}

# ---- selftest ---------------------------------------------------------------
# World dir $w: ps/{usb,bat} fake power_supply, cmdline, uptime, pdir (the "phone" /data
# dir), bin/adb. The fake adb runs `shell` commands locally, pushes/pulls with cp, and
# goes dead (exit 1) while charge_control reads off, like the suspended USB input.
# sim.sh lowers voltage_now by SIMSTEP uV per tick while charge_control is off.
mk_world() {
	w=$1; mkdir -p "$w/ps/usb" "$w/ps/bat" "$w/bin" "$w/pdir" "$w/logs"
	echo USB > "$w/ps/usb/type"; echo on > "$w/ps/usb/charge_control"
	echo Battery > "$w/ps/bat/type"; echo 97 > "$w/ps/bat/capacity"; echo 4330000 > "$w/ps/bat/voltage_now"
	echo 0 > "$w/ps/bat/current_now"; echo Discharging > "$w/ps/bat/status"; echo 300 > "$w/ps/bat/temp"
	echo "console=ttyMSM0 qcom_pmi632_charger.allow_control=1 androidboot.doha.timeout=5000" > "$w/cmdline"
	echo "100.00 90.00" > "$w/uptime"
	echo TESTUNIT01 > "$w/serial"
	cat > "$w/bin/adb" <<'FAKE'
#!/bin/bash
w=$(dirname "$(dirname "$0")"); echo "$*" >> "$w/adblog"
[ "$1" = -s ] && { [ "$2" = "$(cat "$w/serial")" ] || { echo "error: device '$2' not found" >&2; exit 1; }; shift 2; }
[ "$1" = devices ] && { printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$w/serial")"; exit 0; }
dead=0
[ "$(cat "$w/ps/usb/charge_control" 2>/dev/null)" = off ] && dead=1
[ -e "$w/dead_after_start" ] && ls "$w"/pdir/discharge-*/state > /dev/null 2>&1 && dead=1
[ $dead = 1 ] && { echo "error: no devices/emulators found" >&2; exit 1; }
# a driver fault latched after the phone script ended (its watch over): charge_control off fault
[ -e "$w/fault_after_done" ] && grep -qs '^done' "$w"/pdir/discharge-*/state && echo "off fault: test" > "$w/ps/usb/charge_control"
case $1 in
get-state) echo device ;;
root|wait-for-device) ;;
push) cp "$2" "$3" ;;
pull) cp -r "$2" "$3" ;;
shell) shift; [ "$*" = "id -u" ] && { echo 0; exit 0; }; [ -e "$w/nostart" ] && case "$*" in *"nohup setsid"*) exit 0 ;; esac; sh -c "$*" ;;
esac
exit 0
FAKE
	chmod +x "$w/bin/adb"
	cat > "$w/sim.sh" <<'SIM'
#!/bin/bash
w=$1
while :; do
	if [ "$(cat "$w/ps/usb/charge_control")" = off ]; then
		v=$(cat "$w/ps/bat/voltage_now" 2>/dev/null) && [[ $v =~ ^[0-9]+$ ]] && {
			v=$((v - ${SIMSTEP:-5000})); echo $v > "$w/tmp.sim" && mv -f "$w/tmp.sim" "$w/ps/bat/voltage_now"; echo $((97 - (4330000 - v) / 10000)) > "$w/ps/bat/capacity"; }
	fi
	sleep 0.1
done
SIM
}
selftest() {
	local t; t=$(mktemp -d "${TMPDIR:-/tmp}/dis-self.XXXXXX") || return 1
	local P=$d/discharge-phone.sh w out rc n SIM=""
	local oldpath=$PATH
	DOHA_PASS=0 DOHA_FAIL=0
	unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	export MIN_STOP_PCT=0 # the phone script's 30 % floor is off for the sims below; floor cases set it back
	export RESTORE_WATCH_S=0 INTERVAL=0.2 MARGIN_S=300 DISCHARGE_POLL=0.3 DISCHARGE_SLACK_S=3 DOHA_ROOT_SLEEP=0 DOHA_POLL=0.1
	cc() { cat "$w/ps/usb/charge_control"; }
	world() { w=$t/$1; mk_world "$w"; mkdir -p "$w/th/thermal_zone0"; echo 30000 > "$w/th/thermal_zone0/temp"; export THERM_DIR=$w/th; export CHG_PS=$w/ps CMDLINE=$w/cmdline UPTIME=$w/uptime PHONE_DIR=$w/pdir DOHA_LOGS=$w/logs LOAD=0; }
	sim() { SIMSTEP=${1:-5000} bash "$w/sim.sh" "$w" & SIM=$!; }
	simstop() { [ -n "$SIM" ] && { kill "$SIM" 2> /dev/null; wait "$SIM" 2> /dev/null; SIM=""; }; }
	phone() { sh "$P" "$@"; }

	# --- phone refusals: nothing written ---
	world r1; echo "console=x androidboot.doha.timeout=5000" > "$w/cmdline"
	out=$(phone check); rc=$?; doha_expect refuse_no_allow_control "$rc:${out%% *}" "3:REFUSED"
	grep -q allow_control <<<"$out" && doha_pass refuse_no_allow_control_says_why || doha_fail refuse_no_allow_control_says_why
	phone start "$w/pdir/x" > /dev/null; rc=$?; doha_expect refuse_start_rc "$rc" 3
	doha_expect refuse_start_cc "$(cc)" on; doha_expect refuse_start_state "$(cat "$w/pdir/x/state")" refused
	world r2; echo 85 > "$w/ps/bat/capacity"; out=$(phone check); doha_expect refuse_below_90 "$?:${out%% *}" "3:REFUSED"
	world r3; echo "qcom_pmi632_charger.allow_control=1" > "$w/cmdline"; out=$(phone check); doha_expect refuse_no_timer "$?:$(grep -c androidboot.doha.timeout <<<"$out")" "3:1"
	world r4; echo "qcom_pmi632_charger.allow_control=1 androidboot.doha.timeout=2600" > "$w/cmdline"; out=$(MAX_S=2400 phone check)
	doha_expect refuse_timer_short "$?:${out%% *}" "3:REFUSED"
	world r5; echo "qcom_pmi632_charger.allow_control=10 androidboot.doha.timeout=5000" > "$w/cmdline"; out=$(phone check); doha_expect refuse_allow_control_10 "$?" 3
	world r6; echo "qcom_pmi632_charger.allow_control=1 androidboot.doha.timeout=5000" > "$w/cmdline"; out=$(MAX_S=2400 phone check); doha_expect ok_when_timer_fits "$?:${out%% *}" "0:OK"

	# --- phone runs ---
	world p1; sim 20000; STOP_PCT=0 MAX_S=60 phone start "$w/pdir/x"; rc=$?; simstop
	doha_expect run_voltage_rc "$rc" 0; doha_expect run_voltage_state "$(cut -d" " -f1-2 "$w/pdir/x/state")" "done voltage"
	doha_expect run_voltage_on_after "$(cc)" on
	n=$(wc -l < "$w/pdir/x/discharge.tsv"); [ "$n" -ge 4 ] && doha_pass run_voltage_logs_samples || doha_fail "run_voltage_logs_samples ($n)"
	grep -q 'charge_control off' "$w/pdir/x/discharge.log" && grep -q 'charge_control on' "$w/pdir/x/discharge.log" && doha_pass run_log_has_off_and_on || doha_fail run_log_has_off_and_on
	world p2; sim 1000; MAX_S=1 phone start "$w/pdir/x"; rc=$?; simstop
	doha_expect run_time_rc "$rc" 0; grep -q '^done time' "$w/pdir/x/state" && doha_pass run_time_state || doha_fail run_time_state; doha_expect run_time_on_after "$(cc)" on
	# sag at once (3 s into the run VBAT is 4.1 V under load, 4.33 V at rest): keep running
	world s1; cat > "$w/sag.sh" <<'SAG'
#!/bin/bash
# atomic writes: a truncating `echo >` lets the phone read '' and stop with "voltage unreadable" (#302)
w=$1; while :; do if [ "$(cat "$w/ps/usb/charge_control")" = off ]; then v=${SAGUV:-4100000}; else v=4330000; fi; echo $v > "$w/tmp.sag" && mv -f "$w/tmp.sag" "$w/ps/bat/voltage_now"; sleep 0.05; done
SAG
	bash "$w/sag.sh" "$w" & SIM=$!; MAX_S=3 phone start "$w/pdir/x"; rc=$?; simstop
	doha_expect sag_keeps_running "$rc:$(cc)" "0:on"; grep -q '^done time' "$w/pdir/x/state" && doha_pass sag_ends_on_time_only || doha_fail "sag_ends_on_time_only: $(cat "$w/pdir/x/state")"
	! grep -q 'rest check' "$w/pdir/x/discharge.log" && doha_pass sag_no_rest_check || doha_fail sag_no_rest_check
	# #302 c18226 point 6: a loaded cell at ~40 % reads ~3.6 V; the default floor (3.45 V) must not stop it
	world s4; cp "$t/s1/sag.sh" "$w/sag.sh"; SAGUV=3600000 bash "$w/sag.sh" "$w" & SIM=$!; MAX_S=2 phone start "$w/pdir/x"; rc=$?; simstop
	doha_expect floor_default_lets_3v6_run "$rc:$(cut -d' ' -f1-2 "$w/pdir/x/state"):$(cc)" "0:done time:on"
	# hard floor: instantaneous sag to 3.40 V stops at once, `on`
	world s2; cp "$t/s1/sag.sh" "$w/sag.sh"; SAGUV=3400000 bash "$w/sag.sh" "$w" & SIM=$!; MAX_S=60 phone start "$w/pdir/x"; rc=$?; simstop
	doha_expect floor_rc_on "$rc:$(cc)" "0:on"; grep -q '^done voltage floor' "$w/pdir/x/state" && doha_pass floor_state || doha_fail "floor_state: $(cat "$w/pdir/x/state")"
	# #302 c17402: 95 %, VBAT 4.22 V (this battery's rest voltage) is no reason to stop: keep
	# running until capacity 90, then stop with `on`
	world s3; echo 4220000 > "$w/ps/bat/voltage_now"; echo 95 > "$w/ps/bat/capacity"
	( sleep 2; echo 92 > "$w/ps/bat/capacity"; sleep 2; echo 90 > "$w/ps/bat/capacity" ) & SIM=$!
	MAX_S=60 phone start "$w/pdir/x"; rc=$?; simstop
	doha_expect rest_4v22_runs_to_90_rc_on "$rc:$(cc)" "0:on"; grep -q '^done capacity 90 <= 90' "$w/pdir/x/state" && doha_pass rest_4v22_state || doha_fail "rest_4v22_state: $(cat "$w/pdir/x/state")"
	grep -q '^done voltage' "$w/pdir/x/state" && doha_fail rest_4v22_no_voltage_stop || doha_pass rest_4v22_no_voltage_stop
	# restore vs the driver's fault (PMI632-CHARGER.md, "charge_control state machine"): the
	# rest `on` is taken at 4.20 V, VBAT relaxes to 4.32 V ~1.5 s later and the driver latches
	# `off fault:`. The script must see it (not trust the read-back), log it, and write `on`
	# again; the driver takes that only at <= 4.3 V (f1: the second `on` finds 4.20 V again;
	# f2: it faults every time).
	cat > "$t/drv.sh" <<'DRV'
#!/bin/bash
w=$1; t0=0
# Atomic writes (tmp + mv): `echo > file` truncates first, and a phone read landing in that
# window sees '' and ends the run with "voltage unreadable" (rc 7) under load (#302). The
# real sysfs never shows an empty value (sim.sh and sag.sh write the same way).
put() { echo "$2" > "$w/tmp.$$" && mv -f "$w/tmp.$$" "$1"; }
while :; do
	c=$(cat "$w/ps/usb/charge_control")
	case $c in
	on) if [ $t0 = 0 ]; then
		# the driver refuses `on` above 4.3 V (-EBUSY, stays off)
		[ "$(cat "$w/ps/bat/voltage_now")" -gt 4300000 ] && { put "$w/ps/usb/charge_control" off; continue; }
		t0=$(date +%s%N)
	    fi
	    if [ $(( ($(date +%s%N) - t0) / 1000000 )) -gt 1500 ] && { [ ! -e "$w/spiked" ] || [ "${ALWAYS:-0}" = 1 ]; }; then
		touch "$w/spiked"; put "$w/ps/bat/voltage_now" 4320000; put "$w/ps/usb/charge_control" "off fault: battery voltage above the float voltage (4320000)"; t0=0
	    else put "$w/ps/bat/voltage_now" 4200000; fi ;;
	"") ;;
	*) t0=0; [ "${ALWAYS:-0}" = 1 ] && [ "$(cat "$w/ps/bat/voltage_now")" -gt 4300000 ] || put "$w/ps/bat/voltage_now" 4100000 ;;
	esac
	sleep 0.05
done
DRV
	for f in 1 2; do
		world f$f; echo 4100000 > "$w/ps/bat/voltage_now"; echo 95 > "$w/ps/bat/capacity"
		ALWAYS=$([ $f = 2 ] && echo 1 || echo 0) bash "$t/drv.sh" "$w" & SIM=$!
		RESTORE_WATCH_S=6 WATCH_STEP=0.3 MAX_S=2 STOP_PCT=0 phone start "$w/pdir/x"; rc=$?; simstop
		# f2: `on` still refused when the watch ends: rc 11 and its own state, not "done time" rc 0
		doha_expect fault_after_restore_rc$f "$rc" $([ $f = 2 ] && echo 11 || echo 0)
		grep -q 'fault after restore: charge_control reads .off fault' "$w/pdir/x/discharge.log" && doha_pass fault_after_restore_logged$f || doha_fail "fault_after_restore_logged$f: $(tail -4 "$w/pdir/x/discharge.log")"
	done
	grep -q 'charge_control on again' "$t/f1/pdir/x/discharge.log" && doha_pass fault_after_restore_retry_ok || doha_fail fault_after_restore_retry_ok
	# f2: the driver refuses every `on` (VBAT stays 4.32 V): the script keeps logging each fault, never claims success
	n=$(grep -c 'fault after restore' "$t/f2/pdir/x/discharge.log"); [ "$n" -ge 2 ] && doha_pass fault_after_restore_keeps_logging || doha_fail "fault_after_restore_keeps_logging ($n)"
	grep -q '^done restore-failed: time' "$t/f2/pdir/x/state" && doha_pass fault_after_restore_state_says_failed || doha_fail "fault_after_restore_state_says_failed: $(cat "$t/f2/pdir/x/state")"
	grep -q '^done time' "$t/f1/pdir/x/state" && doha_pass fault_after_restore_retry_ok_state || doha_fail "fault_after_restore_retry_ok_state: $(cat "$t/f1/pdir/x/state")"
	# point 1: the watch runs at the default settings at a sagged 4.05 V (p1223q-1's restore)
	world w1; echo 4050000 > "$w/ps/bat/voltage_now"; echo 95 > "$w/ps/bat/capacity"
	RESTORE_WATCH_S=1 WATCH_STEP=0.2 MAX_S=1 phone start "$w/pdir/x"; rc=$?
	grep -q 'watching charge_control' "$w/pdir/x/discharge.log" && grep -q "watch over: charge_control 'on'" "$w/pdir/x/discharge.log" && doha_pass watch_runs_at_4v05 || doha_fail "watch_runs_at_4v05: $(tail -3 "$w/pdir/x/discharge.log")"
	doha_expect watch_at_4v05_rc "$rc" 0
	# point 4: a SIGTERM during the restore watch must not cut it short or replace the reason
	world w2; echo 4050000 > "$w/ps/bat/voltage_now"; echo 95 > "$w/ps/bat/capacity"
	RESTORE_WATCH_S=3 WATCH_STEP=0.2 MAX_S=1 sh "$P" start "$w/pdir/x" > /dev/null 2>&1 & pp=$!
	for n in $(seq 100); do grep -q watching "$w/pdir/x/discharge.log" 2> /dev/null && break; sleep 0.05; done
	kill -TERM $pp; wait $pp; rc=$?
	doha_expect signal_in_watch_keeps_reason "$rc:$(cut -d' ' -f1-2 "$w/pdir/x/state")" "0:done time"
	grep -q 'watch over' "$w/pdir/x/discharge.log" && doha_pass signal_in_watch_watch_completes || doha_fail signal_in_watch_watch_completes
	# point 5: a wall clock that never moves (NTP/NITZ step) must not stop the time limit
	world k1; mkdir -p "$w/fakebin"; printf '#!/bin/sh\necho 1000\n' > "$w/fakebin/date"; chmod +x "$w/fakebin/date"
	PATH=$w/fakebin:$oldpath MAX_S=1 timeout 20 sh "$P" start "$w/pdir/x" > /dev/null 2>&1; rc=$?
	doha_expect time_limit_ignores_wall_clock "$rc:$(cut -d' ' -f1-2 "$w/pdir/x/state" 2>/dev/null):$(cc)" "0:done time:on"
	# point 3: the flag is set before `off` is written, so a trap in between still writes `on`
	a=$(grep -n 'OFF_WRITTEN=1; echo off' "$P" | cut -d: -f1); [ -n "$a" ] && doha_pass off_flag_before_off_write || doha_fail off_flag_before_off_write
	world p3; sim 5000; STOP_PCT=95 MAX_S=60 phone start "$w/pdir/x"; simstop
	grep -q '^done capacity' "$w/pdir/x/state" && doha_pass run_capacity_stop || doha_fail "run_capacity_stop: $(cat "$w/pdir/x/state")"; doha_expect run_capacity_on_after "$(cc)" on
	world p4; rm "$w/ps/bat/voltage_now"; MAX_S=60 phone start "$w/pdir/x"; rc=$?
	doha_expect run_voltage_unreadable "$rc:$(cat "$w/pdir/x/state"):$(cc)" "7:done voltage unreadable:on"
	world p5; echo 700 > "$w/ps/bat/temp"; MAX_S=60 phone start "$w/pdir/x"; rc=$?
	doha_expect run_hot_stops "$rc:$(cc)" "8:on"
	world t1; mkdir -p "$w/th/thermal_zone1"; echo 56000 > "$w/th/thermal_zone1/temp"
	MAX_S=60 phone start "$w/pdir/x"; rc=$?
	doha_expect run_zone_hot_stops "$rc:$(cc)" "10:on"; grep -q '^done thermal thermal_zone1 56000' "$w/pdir/x/state" && doha_pass run_zone_hot_state || doha_fail "run_zone_hot_state: $(cat "$w/pdir/x/state")"
	world t2; echo 54999 > "$w/th/thermal_zone0/temp"; sim 1000; MAX_S=1 phone start "$w/pdir/x"; rc=$?; simstop
	doha_expect run_zone_below_limit_runs "$rc" 0
	world t3; rm -r "$w/th/thermal_zone0"; MAX_S=60 phone start "$w/pdir/x"; rc=$?
	doha_expect run_no_zone_stops "$rc:$(cc)" "9:on"
	world p6; sim 1000; MAX_S=60 sh "$P" start "$w/pdir/x" > /dev/null 2>&1 & pp=$!
	for n in $(seq 50); do grep -q running "$w/pdir/x/state" 2> /dev/null && break; sleep 0.1; done
	doha_expect sigterm_cc_off_while_running "$(cc)" off
	kill -TERM $pp; wait $pp; rc=$?; simstop
	doha_expect sigterm_rc "$rc" 4; doha_expect sigterm_on_after "$(cc)" on; doha_expect sigterm_state "$(cat "$w/pdir/x/state")" "done signal"
	if [ "$(id -u)" != 0 ]; then
		world p7; chmod 444 "$w/ps/usb/charge_control"; MAX_S=60 RETRY_SLEEP=0 phone start "$w/pdir/x" > /dev/null 2>&1; rc=$?
		doha_expect off_not_accepted_rc "$rc" 6; grep -q 'did not read back off' "$w/pdir/x/discharge.log" && doha_pass off_not_accepted_logged || doha_fail off_not_accepted_logged
		doha_expect off_not_accepted_no_stale_off "$(cc)" on
		# point 2: all 5 `on` retries fail (node turns read-only while off): rc 11, restore-failed
		world p9; ( for n in $(seq 100); do grep -qs running "$w/pdir/x/state" && break; sleep 0.05; done; chmod 444 "$w/ps/usb/charge_control" ) & TRIG=$!
		MAX_S=1 RETRY_SLEEP=0 phone start "$w/pdir/x" > /dev/null 2>&1; rc=$?; wait $TRIG
		doha_expect on_retries_fail_rc "$rc:$(cut -d' ' -f1-2 "$w/pdir/x/state")" "11:done restore-failed:"
		grep -q 'WARNING charge_control on FAILED' "$w/pdir/x/discharge.log" && doha_pass on_retries_fail_logged || doha_fail on_retries_fail_logged
		chmod 644 "$w/ps/usb/charge_control"
	fi

	# --- host: fake adb that goes dead while charge_control is off ---
	world h1; PATH=$w/bin:$oldpath; sim 5000
	MAX_S= out=$(STOP_PCT=0 bash "$0" run h1 1 2>&1 < /dev/null); rc=$?; simstop
	doha_expect host_run_rc "$rc" 0
	grep -q 'adb gone' <<<"$out" && grep -q 'adb back' <<<"$out" && doha_pass host_sees_adb_drop_and_return || { doha_fail host_sees_adb_drop_and_return; echo "$out" | tail -8; }
	[ -s "$w/logs/h1/discharge-h1/discharge.tsv" ] && grep -q '^done voltage' "$w/logs/h1/discharge-h1/state" && doha_pass host_pulled_log_and_state || doha_fail host_pulled_log_and_state
	doha_expect host_on_after "$(cc)" on
	grep -q "charge_control 'on'; pulled" <<<"$out" && doha_pass host_reads_cc_back || doha_fail host_reads_cc_back
	[ -s "$w/pdir/discharge-h1/state" ] && doha_pass host_log_stays_on_phone_dir || doha_fail host_log_stays_on_phone_dir
	PATH=$oldpath

	world h2; echo "console=x androidboot.doha.timeout=5000" > "$w/cmdline"; PATH=$w/bin:$oldpath
	out=$(bash "$0" run h2 1 2>&1 < /dev/null); rc=$?; PATH=$oldpath
	doha_expect host_refused_rc "$rc" 3; doha_expect host_refused_cc_untouched "$(cc)" on
	[ ! -e "$w/pdir/discharge-h2" ] && doha_pass host_refused_starts_nothing || doha_fail host_refused_starts_nothing

	world h3; touch "$w/dead_after_start"; PATH=$w/bin:$oldpath; sim 1000
	out=$(DISCHARGE_MAX_S=1 bash "$0" run h3 1 2>&1 < /dev/null); rc=$?; simstop; PATH=$oldpath
	doha_expect host_adb_never_back_rc "$rc" 5
	grep -q 'do not unplug-test' <<<"$out" && doha_pass host_adb_never_back_says_stop || doha_fail host_adb_never_back_says_stop

	world h4; touch "$w/nostart"; PATH=$w/bin:$oldpath
	out=$(bash "$0" run h4 1 2>&1 < /dev/null); rc=$?; PATH=$oldpath
	doha_expect host_log_missing_rc "$rc" 6
	# point 2: plain run, phone says done but charge_control reads off fault afterwards: rc 7, not 0
	world h8; touch "$w/fault_after_done"; PATH=$w/bin:$oldpath; sim 1000
	out=$(DISCHARGE_MAX_S=1 bash "$0" run h8 1 2>&1 < /dev/null); rc=$?; simstop; PATH=$oldpath
	doha_expect host_cc_off_after_done_rc "$rc" 7
	grep -q 'NOT confirmed on' <<<"$out" && ! grep -q 'next: charge-check' <<<"$out" && doha_pass host_cc_off_after_done_says_so || { doha_fail host_cc_off_after_done_says_so; echo "$out" | tail -5; }
	# point 7: phone script killed, phone rebooted (uptime lower), adb back, state still running
	for k in reboot stale; do
		world h6$k; PATH=$w/bin:$oldpath; sim 1000
		( for n in $(seq 200); do grep -qs running "$w/pdir/discharge-h6$k/state" && break; sleep 0.05; done; sleep 0.5
		  pkill -9 -f "discharge-phone.sh start $w/pdir/discharge-h6$k"; [ $k = reboot ] && echo "5.00 1" > "$w/uptime"
		  echo hands-off > "$w/ps/usb/charge_control" ) & TRIG=$!
		out=$(DISCHARGE_STALE_S=1 DISCHARGE_MAX_S=30 bash "$0" run h6$k 1 2>&1 < /dev/null); rc=$?; wait $TRIG; simstop; PATH=$oldpath
		doha_expect host_script_gone_${k}_rc_on "$rc:$(cc)" "8:on"
		w2=$([ $k = reboot ] && echo 'it rebooted' || echo 'no new discharge.tsv row')
		grep -q "phone script gone.*$w2" <<<"$out" && ! grep -q 'adb never came back' <<<"$out" && doha_pass host_script_gone_${k}_says_why || { doha_fail host_script_gone_${k}_says_why; echo "$out" | tail -5; }
	done
	# review blocker (PR 767): a normal leg ends with the restore watch (no tsv rows, state not yet
	# `done`); with RESTORE_WATCH_S > DISCHARGE_STALE_S it must NOT be called a dead script
	world hw1; PATH=$w/bin:$oldpath; sim 20000
	out=$(RESTORE_WATCH_S=5 WATCH_STEP=1 DISCHARGE_STALE_S=2 STOP_PCT=0 DISCHARGE_MAX_S=30 bash "$0" run hw1 1 2>&1 < /dev/null); rc=$?; simstop; PATH=$oldpath
	doha_expect host_watch_longer_than_stale_rc "$rc:$(cc)" "0:on"
	grep -q 'state: restoring' <<<"$out" && ! grep -q 'script gone' <<<"$out" && doha_pass host_watch_seen_not_stale || { doha_fail host_watch_seen_not_stale; echo "$out" | tail -6; }
	# the same in a chain: leg 1 must not stop it
	world hw2; PATH=$w/bin:$oldpath; sim 5000
	out=$(RESTORE_WATCH_S=4 WATCH_STEP=1 DISCHARGE_STALE_S=2 DISCHARGE_REST_S=0.5 DISCHARGE_LEG_PCT=15 bash "$0" run hw2 1 --to 60 2>&1 < /dev/null); rc=$?; simstop; PATH=$oldpath
	doha_expect chain_with_watch_rc_on "$rc:$(cc)" "0:on"
	[ "$(ls -d "$w"/logs/hw2-leg* | wc -l)" -ge 2 ] && ! grep -q 'script gone' <<<"$out" && doha_pass chain_with_watch_runs_legs || { doha_fail chain_with_watch_runs_legs; echo "$out" | tail -6; }
	# phone script dies mid-watch: heartbeat stops, rc 8 and `on` written over adb
	world hw3; PATH=$w/bin:$oldpath; sim 20000
	( for n in $(seq 400); do grep -qs restoring "$w/pdir/discharge-hw3/state" && break; sleep 0.05; done; sleep 0.7
	  pkill -9 -f "discharge-phone.sh start $w/pdir/discharge-hw3"; echo hands-off > "$w/ps/usb/charge_control" ) & TRIG=$!
	out=$(RESTORE_WATCH_S=40 WATCH_STEP=1 DISCHARGE_STALE_S=2 STOP_PCT=0 DISCHARGE_MAX_S=30 bash "$0" run hw3 1 2>&1 < /dev/null); rc=$?; wait $TRIG; simstop; PATH=$oldpath
	doha_expect host_script_dies_in_watch_rc_on "$rc:$(cc)" "8:on"
	grep -q 'phone script gone.*restore heartbeat' <<<"$out" && doha_pass host_script_dies_in_watch_says_why || { doha_fail host_script_dies_in_watch_says_why; echo "$out" | tail -5; }
	world h9; PATH=$w/bin:$oldpath; out=$(PHONE_DIR='/data/x;reboot' bash "$0" run h9 1 2>&1 < /dev/null); rc=$?; PATH=$oldpath
	doha_expect host_bad_phone_dir "$rc:$(grep -c 'PHONE_DIR' <<<"$out")" "2:1"
	world h5; PATH=$w/bin:$oldpath; out=$(bash "$0" run h5 0 2>&1 < /dev/null); rc=$?; PATH=$oldpath; doha_expect host_bad_minutes "$rc" 2
	doha_refusal_case host_other_serial "$0" run x 1 || true

	# --- chained legs --to (backlog 746) ---
	# trig <cap> <file> <text>: background; once capacity <= cap, write text to file
	trig() { ( while [ "$(cat "$w/ps/bat/capacity")" -gt "$1" ]; do sleep 0.05; done; echo "$3" > "$2" ) & TRIG=$!; }
	export DISCHARGE_REST_S=0.5 DISCHARGE_LEG_PCT=15
	world c1; PATH=$w/bin:$oldpath; sim 5000
	out=$(bash "$0" run c1 1 --to 60 2>&1 < /dev/null); rc=$?; simstop; PATH=$oldpath
	doha_expect chain_to60_rc_on "$rc:$(cc)" "0:on"
	doha_expect chain_to60_three_legs "$(ls -d "$w"/logs/c1-leg* | wc -l)" 3
	grep -q 'charge_control on verified' <<<"$out" && doha_pass chain_verifies_on || { doha_fail chain_verifies_on; echo "$out" | tail -8; }
	grep -q '^done capacity' "$w/logs/c1-leg3/discharge-c1-leg3/state" && [ "$(cat "$w/ps/bat/capacity")" -le 60 ] && doha_pass chain_leg3_reaches_target || doha_fail chain_leg3_reaches_target
	# leg 2 starts wherever the sim's capacity is by then (timing varies): stop = start - step
	l2=$(grep -o 'leg 2: [0-9]* % -> [0-9]* %' <<<"$out"); [ -n "$l2" ] && [ $(sed 's/leg 2: \([0-9]*\) % -> \([0-9]*\) %/\1 - \2/' <<<"$l2" | bc) = 15 ] && doha_pass chain_leg2_stop_is_cap_minus_step || { doha_fail chain_leg2_stop_is_cap_minus_step; echo "leg2: $l2"; }
	grep -q 'leg 3: [0-9]* % -> 60 %' <<<"$out" && doha_pass chain_last_leg_stops_at_target || doha_fail chain_last_leg_stops_at_target
	# floor and range
	world c2; PATH=$w/bin:$oldpath
	out=$(bash "$0" run c2 1 --to 29 2>&1 < /dev/null); rc=$?; doha_expect chain_floor_refused "$rc" 2; grep -q 'hard floor' <<<"$out" && doha_pass chain_floor_says_why || doha_fail chain_floor_says_why
	[ ! -e "$w/pdir" ] || [ -z "$(ls "$w/pdir")" ] && doha_pass chain_floor_starts_nothing || doha_fail chain_floor_starts_nothing
	bash "$0" run c2 1 --to 90 > /dev/null 2>&1 < /dev/null; doha_expect chain_to90_refused "$?" 2
	bash "$0" run c2 --to > /dev/null 2>&1 < /dev/null; doha_expect chain_to_missing_value "$?" 2
	PATH=$oldpath
	# leg 2 stops on the thermal guard: chain stops, non-zero, charge_control on
	world c3; PATH=$w/bin:$oldpath; sim 5000; trig 80 "$w/th/thermal_zone0/temp" 56000
	out=$(bash "$0" run c3 1 --to 60 2>&1 < /dev/null); rc=$?; simstop; kill $TRIG 2> /dev/null; PATH=$oldpath
	doha_expect chain_thermal_rc_on "$rc:$(cc)" "1:on"
	doha_expect chain_thermal_legs "$(ls -d "$w"/logs/c3-leg* | wc -l)" 2
	grep -q 'chain stopped: leg 2 rc 1 (state: done thermal' <<<"$out" && doha_pass chain_thermal_says_stop || { doha_fail chain_thermal_says_stop; echo "$out" | tail -6; }
	# timer holds leg 1 but not leg 2 (uptime jumps once leg 1 is over): refused, chain stops, on
	world c4; PATH=$w/bin:$oldpath; sim 5000; trig 82 "$w/uptime" "4900.00 0"
	out=$(bash "$0" run c4 1 --to 60 2>&1 < /dev/null); rc=$?; simstop; kill $TRIG 2> /dev/null; PATH=$oldpath
	doha_expect chain_timer_short_rc_on "$rc:$(cc)" "3:on"
	doha_expect chain_timer_short_legs "$(ls -d "$w"/logs/c4-leg* | wc -l)" 2
	grep -q 'chain stopped: leg 2 refused by the phone' <<<"$out" && grep -q 'timer has' <<<"$out" && doha_pass chain_timer_short_says_why || { doha_fail chain_timer_short_says_why; echo "$out" | tail -6; }
	# a leg that cannot move the capacity (sim off, time stop): stops after leg 2 on no progress
	world c5; PATH=$w/bin:$oldpath; echo 4330000 > "$w/ps/bat/voltage_now"
	out=$(DISCHARGE_MAX_S=1 bash "$0" run c5 1 --to 60 2>&1 < /dev/null); rc=$?; PATH=$oldpath
	doha_expect chain_no_progress_rc_on "$rc:$(cc)" "1:on"; grep -q 'no progress' <<<"$out" && doha_pass chain_no_progress_says_so || doha_fail chain_no_progress_says_so
	# SIGTERM to the host while a leg runs: charge_control is on afterwards, rc 130
	world c6; PATH=$w/bin:$oldpath; sim 200
	DISCHARGE_MAX_S=3 bash "$0" run c6 1 --to 60 > "$t/c6.out" 2>&1 < /dev/null & hp=$!
	for n in $(seq 100); do [ "$(cc)" = off ] && break; sleep 0.1; done
	kill -TERM $hp; wait $hp; rc=$?; simstop; PATH=$oldpath
	# adb is gone while off, so the host cannot write `on` itself: it says so, the phone leg restores
	doha_expect chain_sigterm_rc "$rc" 130; grep -q 'phone script restores' "$t/c6.out" && doha_pass chain_sigterm_says_phone_restores || doha_fail chain_sigterm_says_phone_restores
	for n in $(seq 100); do [ "$(cc)" = on ] && break; sleep 0.1; done
	doha_expect chain_sigterm_on_after_phone_leg "$(cc)" on
	# point 6: --to 40 reaches its target with the default voltage floor (sim: 3.76 V at 40 %)
	world c7; PATH=$w/bin:$oldpath; sim 5000
	out=$(bash "$0" run c7 1 --to 40 2>&1 < /dev/null); rc=$?; simstop; PATH=$oldpath
	doha_expect chain_to40_rc_on "$rc:$(cc)" "0:on"; grep -q 'target reached' <<<"$out" && ! grep -rqs 'voltage floor' "$w"/logs/c7-leg*/*/state && doha_pass chain_to40_no_floor_stop || { doha_fail chain_to40_no_floor_stop; echo "$out" | tail -5; }
	# point 8: a non-numeric DISCHARGE_REST_S is refused before anything starts
	world c8; PATH=$w/bin:$oldpath; out=$(DISCHARGE_REST_S=abc bash "$0" run c8 1 --to 60 2>&1 < /dev/null); rc=$?; PATH=$oldpath
	doha_expect chain_bad_rest_refused "$rc:$(cc)" "2:on"; [ -z "$(ls "$w/pdir")" ] && doha_pass chain_bad_rest_starts_nothing || doha_fail chain_bad_rest_starts_nothing
	# #256: a run length the phone's 32-bit shell would wrap is refused on the host, nothing started
	for wv in "min:99999999999" "min:036" "min:40000000" "max:2147483648" "max:0900"; do
		world w32; PATH=$w/bin:$oldpath
		if [ "${wv%%:*}" = min ]; then out=$(bash "$0" run w32 "${wv#*:}" 2>&1 < /dev/null); rc=$?; else out=$(DISCHARGE_MAX_S=${wv#*:} bash "$0" run w32 40 2>&1 < /dev/null); rc=$?; fi; PATH=$oldpath
		doha_expect "wide_${wv/:/_}_refused" "$rc:$(cc):$(grep -c 'phone shell is 32-bit' <<<"$out")" "2:on:1"; [ -z "$(ls "$w/pdir")" ] && doha_pass "wide_${wv/:/_}_starts_nothing" || doha_fail "wide_${wv/:/_}_starts_nothing"
	done
	unset DISCHARGE_REST_S DISCHARGE_LEG_PCT
	# a stray exported LEG_STOP/LEG_START must not reach the phone: plain run stays at STOP_PCT 90
	world f1; PATH=$w/bin:$oldpath; sim 5000
	out=$(MIN_STOP_PCT=30 LEG_STOP=10 LEG_START=95 bash "$0" run f1 1 2>&1 < /dev/null); rc=$?; simstop; PATH=$oldpath
	doha_expect env_leg_stop_ignored_rc "$rc:$(cc)" "0:on"
	grep -q '^done capacity [0-9]* <= 90$' "$w/logs/f1/discharge-f1/state" && doha_pass env_leg_stop_plain_run_stops_at_90 || { doha_fail env_leg_stop_plain_run_stops_at_90; cat "$w/logs/f1/discharge-f1/state" 2>/dev/null; echo "$out" | tail -4; }
	# the phone script itself refuses a stop level under 30 %
	world f2; out=$(MIN_STOP_PCT=30 STOP_PCT=10 START_PCT=95 MAX_S=60 phone check); rc=$?
	doha_expect phone_stop_below_floor_rc "$rc" 3; grep -q 'REFUSED.*30' <<<"$out" && doha_pass phone_stop_below_floor_says_why || { doha_fail phone_stop_below_floor_says_why; echo "$out"; }

	rm -rf "$t"
	doha_summary discharge-run
}

case "${1:-}" in
selftest) selftest ;;
run) [ $# -ge 2 ] || { echo "usage: $0 run <runname> [max_minutes] [--to <pct>]" >&2; exit 2; }
	if [ "${3:-}" = --to ] || [ "${4:-}" = --to ]; then
		if [ "${3:-}" = --to ]; then min=40; to=${4:-}; [ $# = 4 ] || to=; else min=$3; to=${5:-}; [ $# = 5 ] || to=; fi
		[ -n "$to" ] || { echo "usage: $0 run <runname> [max_minutes] --to <pct>" >&2; exit 2; }
		[[ $min =~ ^[0-9]+$ ]] && [ "$min" -ge 1 ] || { echo "max_minutes must be a number >= 1: $min" >&2; exit 2; }
		chain "$2" "$min" "$to"
	else [ $# -le 3 ] || { echo "usage: $0 run <runname> [max_minutes] [--to <pct>]" >&2; exit 2; }; run "$2" "${3:-40}"; fi ;;
pull) [ $# = 2 ] || { echo "usage: $0 pull <runname>" >&2; exit 2; }
	doha_guard || exit 2; ld=$(doha_rundir "$2") || exit 2; pull "$ld" "$2" && echo "pulled to $ld/discharge-$2" || { echo "pull failed (adb gone or log wiped)" >&2; exit 5; } ;;
*) echo "usage: $0 run <runname> [max_minutes] [--to <pct>] | pull <runname> | selftest" >&2; exit 2 ;;
esac
