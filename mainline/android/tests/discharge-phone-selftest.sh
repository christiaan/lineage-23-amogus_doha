#!/bin/bash
# Host selftest of mainline/android/discharge-phone.sh (doha_android#302, backlog 708):
# the script that runs ON the phone, switches charge_control off and loads the CPU until
# capacity <= 90 %. It runs unchanged under `sh` against a temp fake sysfs tree (its own
# CHG_PS/CMDLINE/UPTIME/THERM_DIR/CLOCK overrides) and a fake PATH: CLOCK (the script's
# monotonic time, /proc/uptime on the phone) and `date +%s` read a fake clock, `sleep N` advances it and applies the next row of a script ("steps", or a hook)
# to the fake sysfs, so a run is deterministic and takes no real time. Fake settings,
# svc, input and taskset record their calls. Touches no phone, no real sysfs.
# Covered: preflight refusals (check and start), the sample file, the stops (capacity,
# voltage floor, time, temperature, thermal zone, no zone, unreadable voltage, `off`
# not read back, SIGTERM), the restore after each, the fault-after-restore watch
# (PR 681/694) and the `on` that stays refused, load start and stop.
# Run: bash mainline/android/tests/discharge-phone-selftest.sh  (SH=dash etc. to pick the shell; busybox ash
# uses its built-in sleep and date over the fakes, so it is not supported)
SH=${SH:-sh}
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../discharge-phone.sh
. "$here/../lib/doha-test.sh"
T=$(mktemp -d) || exit 1; trap 'chmod -R u+w "${T:?}" 2> /dev/null; rm -rf "${T:?}"' EXIT
mkdir "$T/bin"
cat > "$T/bin/date" <<'D'
#!/bin/sh
[ "$1" = +%s ] || exit 1
cat "$TD/clock"
D
# sleep N: clock += N, then apply the next row of $TD/steps to the fake sysfs:
# "cap uv temp cc zone0" (- = unchanged; cc is the whole charge_control text, _ for
# spaces), then run $TD/hook (sh, sees $n = number of this sleep) if there is one.
cat > "$T/bin/sleep" <<'D'
#!/bin/sh
echo $(( $(cat "$TD/clock") + ${1:-0} )) > "$TD/clock"
n=$(cat "$TD/n" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$TD/n"
[ "$n" -gt 500 ] && kill -9 $PPID    # runaway guard
[ -f "$TD/hook" ] && . "$TD/hook"
row=$(sed -n "${n}p" "$TD/steps" 2> /dev/null); [ -n "$row" ] || exit 0
set -- $row
[ "$1" = - ] || echo "$1" > "$TD/ps/bat/capacity"
[ "$2" = - ] || echo "$2" > "$TD/ps/bat/voltage_now"
[ "$3" = - ] || echo "$3" > "$TD/ps/bat/temp"
[ "$4" = - ] || echo "$4" | tr _ ' ' > "$TD/ps/usb/charge_control"
[ "$5" = - ] || echo "$5" > "$TD/th/thermal_zone0/temp"
exit 0
D
for c in settings svc input taskset; do
	printf '#!/bin/sh\necho "%s $*" >> "$TD/calls"\n[ "%s $1 $2" = "settings get system" ] && echo 120\nexit 0\n' $c $c > "$T/bin/$c"
done
chmod +x "$T/bin"/*
export TD=$T PATH=$T/bin:$PATH

# mk: fresh fake phone (97 %, 4.2 V, allow_control, 2 h timer, up 100 s, one 35 C zone)
mk() {
	rm -rf "${T:?}/ps" "${T:?}/th" "${T:?}/log" "${T:?}/n" "${T:?}/calls" "${T:?}/steps" "${T:?}/hook"
	mkdir -p "$T/ps/usb" "$T/ps/bat" "$T/th/thermal_zone0"
	echo USB > "$T/ps/usb/type"; echo on > "$T/ps/usb/charge_control"
	echo Battery > "$T/ps/bat/type"
	echo 97 > "$T/ps/bat/capacity"; echo 4200000 > "$T/ps/bat/voltage_now"; echo -300000 > "$T/ps/bat/current_now"
	echo Discharging > "$T/ps/bat/status"; echo 300 > "$T/ps/bat/temp"; echo 35000 > "$T/th/thermal_zone0/temp"
	echo "console=ttyMSM0 qcom_pmi632_charger.allow_control=1 androidboot.doha.timeout=7200 x=y" > "$T/cmdline"
	echo "100.50 90.00" > "$T/uptime"; echo 1000 > "$T/clock"
}
run() { # script args; env from the caller; sets rc, out
	out=$(CHG_PS=$T/ps CMDLINE=$T/cmdline UPTIME=$T/uptime CLOCK=$T/clock THERM_DIR=$T/th LOAD=${LOAD:-0} INTERVAL=2 \
		RETRY_SLEEP=0 RESTORE_WATCH_S=${RESTORE_WATCH_S:-0} WATCH_STEP=2 $SH "$script" "$@" 2>&1); rc=$?
}
state() { cat "$T/log/state" 2> /dev/null; }
cc() { cat "$T/ps/usb/charge_control"; }
has() { grep -qE "$2" <<< "$1" && echo ok || echo no; }
glog() { has "$(cat "$T/log/discharge.log" 2> /dev/null)" "$1"; }
steps() { printf '%s\n' "$@" > "$T/steps"; }
asroot() { [ "$(id -u)" = 0 ]; }
rows() { tail -n +2 "$T/log/discharge.tsv" | wc -l; }

# ---- check: preflight ----
mk; run check
doha_expect check_ok "$rc $(has "$out" '^OK cap=97 timer_left=7100s')" "0 ok"
mk; rm "$T/ps/usb/charge_control"; run check
doha_expect refuse_no_charge_control "$rc $(has "$out" '^REFUSED no USB charger node with charge_control')" "3 ok"
mk; echo Mains > "$T/ps/bat/type"; run check
doha_expect refuse_no_battery_node "$rc $(has "$out" '^REFUSED no Battery node')" "3 ok"
mk; echo "androidboot.doha.timeout=7200" > "$T/cmdline"; run check
doha_expect refuse_no_allow_control "$rc $(has "$out" '^REFUSED qcom_pmi632_charger.allow_control=1 is not in')" "3 ok"
mk; echo "qcom_pmi632_charger.allow_control=0 androidboot.doha.timeout=7200" > "$T/cmdline"; run check
doha_expect refuse_allow_control_0 "$rc $(has "$out" '^REFUSED qcom_pmi632_charger.allow_control=1 is not in')" "3 ok"
mk; echo 90 > "$T/ps/bat/capacity"; run check
doha_expect refuse_capacity_below_start "$rc $(has "$out" '^REFUSED capacity 90 % below 91 %')" "3 ok"
mk; echo 91 > "$T/ps/bat/capacity"; run check
doha_expect ok_capacity_at_start "$rc $(has "$out" '^OK cap=91')" "0 ok"
mk; echo x > "$T/ps/bat/capacity"; run check
doha_expect refuse_capacity_unreadable "$rc $(has "$out" '^REFUSED capacity unreadable')" "3 ok"
mk; echo "qcom_pmi632_charger.allow_control=1" > "$T/cmdline"; run check
doha_expect refuse_no_timer "$rc $(has "$out" '^REFUSED no androidboot.doha.timeout')" "3 ok"
mk; echo "qcom_pmi632_charger.allow_control=1 androidboot.doha.timeout=2000" > "$T/cmdline"; run check
doha_expect refuse_timer_short "$rc $(has "$out" '^REFUSED timer has 1900 s left, need 2700 s')" "3 ok"
mk; echo "qcom_pmi632_charger.allow_control=1 androidboot.doha.timeout=2800" > "$T/cmdline"; run check
doha_expect ok_timer_just_enough "$rc $(has "$out" '^OK cap=97 timer_left=2700s')" "0 ok"
mk; echo "qcom_pmi632_charger.allow_control=1 androidboot.doha.timeout=2799" > "$T/cmdline"; run check
doha_expect refuse_timer_one_short "$rc $(has "$out" '^REFUSED timer has 2699 s left')" "3 ok"
# #256: the phone's mksh wraps at 2^31, and its init takes only 60..99999999 without a leading
# zero (else 1800 s): the check must judge by the same rule, never by a wrapped value
for v in 4300000000 3000000000 100000000 07200 59 0; do
	mk; echo "qcom_pmi632_charger.allow_control=1 androidboot.doha.timeout=$v" > "$T/cmdline"; run check
	doha_expect "timer_$v""_is_1800" "$rc $(has "$out" '^REFUSED timer has 1700 s left, need 2700 s')" "3 ok"
done
mk; echo "qcom_pmi632_charger.allow_control=1 androidboot.doha.timeout=99999999" > "$T/cmdline"; run check
doha_expect timer_8_digits_ok "$rc $(has "$out" '^OK cap=97 timer_left=99999899s')" "0 ok"
# #256: MAX_S, MARGIN_S, START_PCT and STOP_PCT come from the host; a wide or octal-looking one must
# be refused before the timer sum (it would wrap negative on the phone and pass the check)
for kv in MAX_S=2147483648 MAX_S=99999999999 MAX_S=0900 MARGIN_S=4294967296 START_PCT=0091 STOP_PCT=9999999999 STOP_PCT=010; do
	mk; env "$kv" CHG_PS=$T/ps CMDLINE=$T/cmdline UPTIME=$T/uptime CLOCK=$T/clock THERM_DIR=$T/th $SH "$script" check > "$T/o" 2>&1; rc=$?; out=$(cat "$T/o")
	doha_expect "wide_${kv}_refused" "$rc $(has "$out" "^REFUSED ${kv%%=*} ")" "3 ok"
done
mk; rm "$T/uptime"; run check
doha_expect refuse_uptime_unreadable "$rc $(has "$out" '^REFUSED uptime unreadable')" "3 ok"
mk; run bogus
doha_expect usage "$rc $(has "$out" '^usage:')" "2 ok"
mk; run start
doha_expect start_needs_logdir "$([ "$rc" != 0 ] && echo nonzero)" nonzero
mk; run check; doha_expect check_writes_nothing "$(cc)" "on"

# ---- start: a refusal leaves charge_control alone ----
mk; echo 80 > "$T/ps/bat/capacity"; run start "$T/log"
doha_expect start_refused "$rc $(state) $(cc) $(glog 'REFUSED capacity 80')" "3 refused on ok"
doha_expect start_refused_no_samples "$([ -e "$T/log/discharge.tsv" ] && echo yes || echo no)" no

# ---- start: capacity stop (the main stop) ----
mk; steps "95 4150000 300 - -" "92 4100000 300 - -" "90 4050000 300 - -"
run start "$T/log"
doha_expect capacity_stop_rc "$rc" 0
doha_expect capacity_stop_state "$(state)" "done capacity 90 <= 90"
doha_expect capacity_stop_restores_on "$(cc)" on
doha_expect capacity_stop_log "$(glog 'charge_control off')$(glog 'charge_control on \(on\)')$(glog 'done capacity 90 <= 90, capacity 90 voltage 4050000')" okokok
doha_expect tsv_header "$(head -1 "$T/log/discharge.tsv")" "$(printf 'elapsed_s\tcapacity\tvoltage_uv\tcurrent_ua\tstatus\tcharge_control\ttemp_dC')"
doha_expect tsv_rows "$(rows)" 4
doha_expect tsv_first_row "$(sed -n 2p "$T/log/discharge.tsv")" "$(printf '0\t97\t4200000\t-300000\tDischarging\toff\t300')"
doha_expect tsv_last_row "$(tail -1 "$T/log/discharge.tsv" | cut -f1,2,3)" "$(printf '6\t90\t4050000')"
doha_expect tsv_off_read_back "$(tail -n +2 "$T/log/discharge.tsv" | cut -f6 | sort -u)" off
doha_expect preflight_saved "$(cat "$T/log/preflight.txt")" "OK cap=97 timer_left=7100s"
# no rest-voltage stop (backlog 671): 4.22 V at 95 % keeps running to 90 %
mk; steps "95 4220000 300 - -" "95 4220000 300 - -" "95 4220000 300 - -" "90 4000000 300 - -"
run start "$T/log"; doha_expect no_rest_voltage_stop "$rc $(state) $(rows)" "0 done capacity 90 <= 90 5"
# unreadable capacity is no stop by itself; the time stop still ends the run
mk; steps "x - - - -"; MAX_S=4 run start "$T/log"
doha_expect capacity_unreadable_runs_to_time "$rc $(state)" "0 done time 4 s >= 4"

# ---- other stops, each restores `on` ----
mk; steps "95 3500000 300 - -" "94 3450000 300 - -"
run start "$T/log"; doha_expect floor_stop "$rc $(state) $(cc)" "0 done voltage floor 3450000 <= 3450000 on"
# #302 c18226 point 6: 3.9 V (a loaded cell near 60 %) is no stop any more
mk; steps "95 3900000 300 - -" "92 3600000 300 - -" "90 3550000 300 - -"
run start "$T/log"; doha_expect floor_3v9_keeps_running "$rc $(state)" "0 done capacity 90 <= 90"
mk; MAX_S=6 run start "$T/log"
doha_expect time_stop "$rc $(state) $(cc)" "0 done time 6 s >= 6 on"
mk; steps "- - 590 - -"; run start "$T/log"
doha_expect temp_high_stop "$rc $(state) $(cc)" "8 done temperature 590 out of 2..58 C on"
mk; steps "- - 15 - -"; run start "$T/log"
doha_expect temp_low_stop "$rc $(state) $(cc)" "8 done temperature 15 out of 2..58 C on"
mk; steps "- - 580 - -" "90 - - - -"; run start "$T/log"
doha_expect temp_58C_ok "$rc $(state)" "0 done capacity 90 <= 90"
mk; steps "- - - - 55000"; run start "$T/log"
doha_expect thermal_stop "$rc $(state) $(cc)" "10 done thermal thermal_zone0 55000 mC >= 55000 on"
mk; echo 55000 > "$T/th/thermal_zone0/temp"; run start "$T/log"
doha_expect thermal_hot_at_start "$rc $(rows)" "10 1"
mk; mkdir "$T/th/thermal_zone1"; echo 41000 > "$T/th/thermal_zone1/temp"; echo bad > "$T/th/thermal_zone0/temp"
steps "90 - - - -"; run start "$T/log"
doha_expect thermal_one_unreadable_zone_ok "$rc $(state)" "0 done capacity 90 <= 90"
mk; mkdir "$T/th/thermal_zone1"; echo 56000 > "$T/th/thermal_zone1/temp"
run start "$T/log"; doha_expect thermal_any_zone "$rc $(state)" "10 done thermal thermal_zone1 56000 mC >= 55000"
mk; rm "$T/th/thermal_zone0/temp"; run start "$T/log"
doha_expect thermal_none_readable "$rc $(state) $(cc)" "9 done no thermal zone readable on"
mk; echo - > "$T/ps/bat/voltage_now"; run start "$T/log"
doha_expect voltage_unreadable_stop "$rc $(state) $(cc)" "7 done voltage unreadable on"
mk; rm "$T/ps/bat/voltage_now"; run start "$T/log"
doha_expect voltage_missing_stop "$rc $(state)" "7 done voltage unreadable"
if asroot; then echo "SKIP off_not_read_back, watch_on_refused, restore_on_failed (root ignores file modes)"
else
	mk; chmod a-w "$T/ps/usb/charge_control"; run start "$T/log"
	doha_expect off_not_read_back "$rc $(state) $(glog "did not read back off \('on'\)")" "6 done off refused ok"
fi

# ---- fault after the restore (PR 681/694) ----
# 4.2 V at the stop: the watch runs; the driver faults once, the script writes `on` again
mk; steps "90 4200000 300 - -" "- - - off_fault:float_voltage -"
RESTORE_WATCH_S=6 run start "$T/log"
doha_expect watch_rc_state "$rc $(state)" "0 done capacity 90 <= 90"
doha_expect watch_fault_logged "$(glog 'watching charge_control for 6 s after the restore \(VBAT 4200000\)')$(glog "fault after restore: charge_control reads 'off fault:float voltage'")$(glog 'charge_control on again \(on\)')" okokok
doha_expect watch_fault_cleared "$(cc)" on
doha_expect watch_no_warning "$(glog WARNING)" no
# #302 c18226 point 1: the watch runs whatever VBAT is at the stop (c16911: `on` at a
# sagged 4.06 V faulted ~90 s later); the old 4.15 V gate skipped it
mk; steps "90 4000000 300 - -" "- - - off_fault:x -"
RESTORE_WATCH_S=6 run start "$T/log"
doha_expect watch_runs_at_4v0 "$rc $(glog 'watching charge_control')$(glog "fault after restore: charge_control reads 'off fault:x'")$(glog "watch over: charge_control 'on'")" "0 okokok"
mk; steps "90 4200000 300 - -"; RESTORE_WATCH_S=0 run start "$T/log"
doha_expect watch_disabled "$(glog watching)" no
mk; steps "90 4200000 300 - -"; RESTORE_WATCH_S=6 run start "$T/log"
doha_expect watch_quiet "$(glog 'fault after restore')" no
if ! asroot; then
	# fault and the file turns read-only: `on` cannot be written again, WARNING, run still ends
	mk; steps "90 4200000 300 - -"
	echo '[ "$n" = 2 ] && { f=$TD/ps/usb/charge_control; echo "off fault: float voltage" > $f; chmod a-w $f; }' > "$T/hook"
	RESTORE_WATCH_S=4 run start "$T/log"
	# #302 c18226 point 2: not "done capacity" rc 0 but restore-failed rc 11
	doha_expect watch_on_refused "$rc $(glog 'WARNING charge_control on refused after the fault')" "11 ok"
	doha_expect watch_on_refused_state "$(state)" "done restore-failed: capacity 90 <= 90; charge_control 'off fault: float voltage'"
	# `on` never reads back at the restore: 5 tries, then WARNING
	mk; steps "90 4000000 300 - -"
	echo '[ "$n" = 1 ] && { f=$TD/ps/usb/charge_control; echo "off fault: x" > $f; chmod a-w $f; }' > "$T/hook"
	run start "$T/log"
	doha_expect restore_on_failed_warning "$rc $(state) $(glog 'WARNING charge_control on FAILED')" "11 done restore-failed: capacity 90 <= 90; charge_control 'off fault: x' ok"
fi

# #256: values too wide for the phone's 32-bit `test` fail closed in the loop
mk; steps "95 3000000000 300 - 35000"; run start "$T/log"
doha_expect wide_voltage_stops "$rc $(state)" "7 done voltage unreadable"
mk; steps "95 4000000 3000000000 - 35000"; run start "$T/log"
doha_expect wide_temp_stops "$rc $(state)" "8 done temperature 3000000000 out of 2..58 C"
mk; steps "95 4000000 300 - 4294967300"; run start "$T/log"
doha_expect wide_thermal_stops "$rc $(state)" "10 done thermal thermal_zone0 4294967300 mC >= 55000"

# ---- load ----
mk; steps "90 4000000 300 - -"; LOAD=1 run start "$T/log"
doha_expect load_start "$(grep -c '^svc power stayon true' "$T/calls")$(grep -c '^taskset' "$T/calls")$(grep -c 'screen_brightness 255' "$T/calls")" 121
doha_expect load_busy_loops_on_cpu0_1 "$(grep '^taskset' "$T/calls" | cut -d" " -f2 | sort | tr '\n' ,)" "1,2,"
doha_expect load_restore "$(grep -c '^svc power stayon false' "$T/calls") $(grep -c 'screen_brightness 120' "$T/calls")" "1 1"
mk; steps "90 4000000 300 - -"; run start "$T/log"
doha_expect no_load_no_calls "$([ -e "$T/calls" ] && echo calls || echo none)" none

# ---- SIGTERM mid-run restores `on` and exits 4 ----
mk; echo '[ "$n" = 3 ] && kill -TERM "$PPID"' > "$T/hook"
echo "qcom_pmi632_charger.allow_control=1 androidboot.doha.timeout=900000" > "$T/cmdline"
MAX_S=100000 run start "$T/log"
doha_expect sigterm_restores "$rc $(state) $(cc)" "4 done signal on"
# #302 c18226 point 4: a second SIGTERM during the restore watch neither cuts the watch short
# nor replaces the stop reason
mk; steps "90 4200000 300 - -"; echo '[ "$n" = 2 ] && kill -TERM "$PPID"' > "$T/hook"
RESTORE_WATCH_S=6 run start "$T/log"
doha_expect sigterm_in_watch_ignored "$rc $(state) $(glog 'watch over')" "0 done capacity 90 <= 90 ok"
# point 5: the time limit follows CLOCK, not `date` (a wall-clock step: date jumps back to 0)
mk; echo 'echo 0 > "$TD/datefake"' > "$T/hook"
printf '#!/bin/sh\n[ -f "$TD/datefake" ] && { cat "$TD/datefake"; exit 0; }\ncat "$TD/clock"\n' > "$T/bin/date"
MAX_S=6 run start "$T/log"; doha_expect time_stop_ignores_date "$rc $(state)" "0 done time 6 s >= 6"

doha_summary "discharge-phone.sh selftest"
