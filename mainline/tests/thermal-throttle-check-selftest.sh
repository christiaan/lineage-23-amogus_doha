#!/bin/bash
# Host selftest of mainline/android/tools/thermal-throttle-check.sh (backlog
# 635, doha_android#232) on a fake sysfs tree, phone-free. Cases: a normal run
# (trip lowered while it runs, restored after), refusal above 55 C (trip never
# written), abort at the 60 C limit (trip restored), TERM, INT, HUP, PIPE and a signal burst mid-run
# (trip restored, load process gone), bad arguments. Usage: bash <this file>
# Background shells start with SIGINT (nohup: SIGHUP) ignored and bash cannot trap that: re-exec
# once with the default so the INT cases test the script's trap.
if [ -z "${DOHA_INT_RESET:-}" ] && [ $(( 0x$(awk '/^SigIgn/{print $2}' /proc/$$/status) & 3 )) -ne 0 ]; then
	DOHA_INT_RESET=1 exec env --default-signal=INT,HUP bash "$0" "$@"
fi
d=$(cd "$(dirname "$0")" && pwd)
SCRIPT=${TT_SCRIPT:-$d/../android/tools/thermal-throttle-check.sh}
T0=$(mktemp -d) || exit 1
trap 'for p in $(pgrep -f "$T0"); do kill -9 $p 2>/dev/null; done; rm -rf "$T0"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }
expect() { [ "$2" = "$3" ] && ok || bad "$1: got '$2', want '$3'"; }

# world: fresh fake phone in $W (zone8 at 40 C, trip0 90000, an idle zone0)
world() {
	W=$T0/w$1; rm -rf "$W"
	mkdir -p "$W/th/thermal_zone8/cdev0" "$W/th/thermal_zone0" "$W/cf/policy4" "$W/bin" "$W/out"
	echo 40000 > "$W/th/thermal_zone8/temp"; echo 30000 > "$W/th/thermal_zone0/temp"
	echo 90000 > "$W/th/thermal_zone8/trip_point_0_temp"; echo cpu4-thermal > "$W/th/thermal_zone8/type"
	echo passive > "$W/th/thermal_zone8/trip_point_0_type"; echo 0 > "$W/th/thermal_zone8/cdev0/cur_state"
	echo 2000000 > "$W/cf/policy4/scaling_max_freq"; echo 1500000 > "$W/cf/policy4/scaling_cur_freq"
	# fake taskset: drop the mask, run the rest (the busy loop gets $W as its $0, to find it)
	# fake timeout (TT_TIMEOUT): runs the command, ignores TERM for FAKE_TO_IGN s (slow stop)
	printf '#!/bin/sh\nshift 3\n"$@" &\nc=$!\ntrap '"'"'sleep %s; kill $c; exit 143'"'"' TERM\nwhile kill -0 $c 2>/dev/null; do wait $c; done\n' "${FAKE_TO_IGN:-0}" > "$W/bin/timeout"; chmod +x "$W/bin/timeout"
	printf '#!/bin/sh\nshift\nexec "$1" "$2" "$3" "%s"\n' "$W" > "$W/bin/taskset"; chmod +x "$W/bin/taskset"
}
# run NAME [args]: start the script in the background, PID in $pid
run() {
	# set -m: a background job then keeps SIGINT, as the script gets it from adb/a terminal
	set -m
	TT_THERMAL=$W/th TT_CPUFREQ=$W/cf TT_TASKSET=$W/bin/taskset TT_TIMEOUT=$W/bin/timeout TT_REC_MAX=${REC:-20} \
		sh "$SCRIPT" -o "$W/out" "$@" > "$W/log" 2>&1 & pid=$!
	set +m
}
trip() { cat "$W/th/thermal_zone8/trip_point_0_temp"; }
waitexit() { local n=0; while kill -0 $pid 2>/dev/null && [ $n -lt ${1:-30} ]; do sleep 1; n=$((n+1)); done
	kill -0 $pid 2>/dev/null && { bad "$2: still running"; kill -9 $pid; }; wait $pid; rc=$?; }
loops() { pgrep -af 'while :; do' | grep -c "$W"; }

# 1 normal run: trip is 48000 mid-run, 90000 after, rc 0, tsv has samples
world 1; run -d 3; sleep 1.5
expect "1 trip lowered mid-run" "$(trip)" 48000
waitexit 20 "1"; expect "1 rc" $rc 0
expect "1 trip restored" "$(trip)" 90000
grep -q '^abort=0' "$W/out/th.tsv.info" && ok || bad "1 abort flag"
grep -q '^restored 90000' "$W/out/th.tsv.info" && ok || bad "1 restored line"
[ "$(grep -c ' load ' "$W/out/th.tsv")" -ge 3 ] && ok || bad "1 load samples"

# 2 refuses above 55 C: rc 2, trip never written, no files
world 2; echo 56000 > "$W/th/thermal_zone8/temp"; run -d 3; waitexit 10 "2"
expect "2 rc" $rc 2; expect "2 trip untouched" "$(trip)" 90000
[ ! -e "$W/out/th.tsv" ] && ok || bad "2 started anyway"
grep -q refused "$W/log" && ok || bad "2 no refusal message"
# exactly 55 C is allowed
world 2b; echo 55000 > "$W/th/thermal_zone8/temp"; REC=2 run -d 1; waitexit 20 "2b"; expect "2b rc at 55 C" $rc 0

# 3 abort at the 60 C limit (a different zone counts): rc 1, trip restored
world 3; run -d 30; sleep 1.5
echo 61000 > "$W/th/thermal_zone0/temp"; sleep 2; echo 30000 > "$W/th/thermal_zone0/temp"
waitexit 20 "3"; expect "3 rc" $rc 1; expect "3 trip restored after abort" "$(trip)" 90000
grep -q '^abort=1' "$W/out/th.tsv.info" && ok || bad "3 abort flag"
[ "$(grep -c ' load ' "$W/out/th.tsv")" -lt 20 ] && ok || bad "3 did not stop early"

# 4/5 killed mid-run (TERM, INT, HUP, PIPE): trip back, load process gone
for sig in TERM INT HUP PIPE; do
	world $sig; run -d 60; sleep 2
	expect "$sig trip lowered before kill" "$(trip)" 48000
	[ "$(loops)" -ge 1 ] && ok || bad "$sig: no load process seen"
	kill -$sig $pid; waitexit 10 "$sig"
	case $sig in TERM) want=143;; INT) want=130;; HUP) want=129;; PIPE) want=141;; esac
	expect "$sig rc" $rc $want
	expect "$sig trip restored after kill" "$(trip)" 90000
	sleep 0.5; expect "$sig load process gone" "$(loops)" 0
done

# 6 custom trip index/value/zone name, and bad arguments
world 6; mv "$W/th/thermal_zone8" "$W/th/thermal_zone5"
echo 77000 > "$W/th/thermal_zone5/trip_point_1_temp"; echo passive > "$W/th/thermal_zone5/trip_point_1_type"
run -z thermal_zone5 -i 1 -v 41000 -d 3; sleep 1.5
expect "6 custom trip lowered" "$(cat "$W/th/thermal_zone5/trip_point_1_temp")" 41000
waitexit 20 "6"; expect "6 custom trip restored" "$(cat "$W/th/thermal_zone5/trip_point_1_temp")" 77000
world 7; run -d abc; waitexit 5 "7"; expect "7 bad number rc" $rc 2
world 8; run -z nosuchzone; waitexit 5 "8"; expect "8 missing zone rc" $rc 2

# 9 second signal during the restore does not cut it short: TERM twice in a row
world 9; run -d 60; sleep 2; kill -TERM $pid; kill -TERM $pid; kill -INT $pid 2>/dev/null; waitexit 10 "9"
expect "9 trip restored after 3 signals" "$(trip)" 90000; sleep 0.5; expect "9 load gone" "$(loops)" 0

# 10 an unreadable zone aborts (rc 3, never read as 0): target at start, other zone mid-run
world 10; rm "$W/th/thermal_zone8/temp"; mkdir "$W/th/thermal_zone8/temp"; run -d 3; waitexit 10 "10"
expect "10 unreadable target rc" $rc 3; expect "10 trip untouched" "$(trip)" 90000
world 11; run -d 30; sleep 2; rm "$W/th/thermal_zone0/temp"; mkdir "$W/th/thermal_zone0/temp"; waitexit 20 "11"
expect "11 unreadable zone mid-run rc" $rc 3; expect "11 trip restored" "$(trip)" 90000
sleep 0.5; expect "11 load gone" "$(loops)" 0
world 12; echo > "$W/th/thermal_zone0/temp"; run -d 3; waitexit 10 "12"
expect "12 empty zone temp rc" $rc 3; expect "12 trip restored" "$(trip)" 90000

# 13 restore mismatch: trip made read-only mid-run (needs a non-root user) = NOT RESTORED, rc 4
if [ "$(id -u)" != 0 ]; then
	world 13; run -d 60; sleep 2; tp=$W/th/thermal_zone8/trip_point_0_temp
	rm "$tp"; echo 48000 > "$tp"; chmod 444 "$tp"; kill -TERM $pid; waitexit 20 "13"
	expect "13 rc" $rc 4; grep -q 'NOT RESTORED' "$W/log" && ok || bad "13 no NOT RESTORED message"
	grep -q 'NOT RESTORED' "$W/out/th.tsv.info" && ok || bad "13 info lacks NOT RESTORED"
fi

# 14 wrong zone type: rc 2, nothing written; -t overrides the expected type
world 14; echo gpu-thermal > "$W/th/thermal_zone8/type"; run -d 3; waitexit 10 "14"
expect "14 wrong type rc" $rc 2; expect "14 trip untouched" "$(trip)" 90000
world 15; echo gpu-thermal > "$W/th/thermal_zone8/type"; REC=2 run -d 1 -t gpu-thermal; waitexit 20 "15"
expect "15 -t type rc" $rc 0; expect "15 trip restored" "$(trip)" 90000

# 16 non-passive trip: rc 2, nothing written
world 16; echo hot > "$W/th/thermal_zone8/trip_point_0_type"; run -d 3; waitexit 10 "16"
expect "16 non-passive rc" $rc 2; expect "16 trip untouched" "$(trip)" 90000

# 17 OLD must be strictly numeric: '-' forms refused, trip untouched
for v in -5000 1-2 --; do world 17; echo "$v" > "$W/th/thermal_zone8/trip_point_0_temp"; run -d 3; waitexit 10 "17$v"
	expect "17 OLD '$v' rc" $rc 2; expect "17 OLD '$v' untouched" "$(trip)" "$v"; done

# 18 zone/policy names that are not thermal_zoneN / policyN, and a non-numeric index
world 18; run -z thermal_zone8/../thermal_zone8; waitexit 5 "18a"; expect "18a path zone rc" $rc 2
world 18; run -z thermal_zone8x; waitexit 5 "18b"; expect "18b zone rc" $rc 2
world 18; run -p ../cf/policy4; waitexit 5 "18c"; expect "18c policy rc" $rc 2
world 18; run -i 0x; waitexit 5 "18d"; expect "18d index rc" $rc 2

# 19 zone found by type at another number; none / two matches refused
world 19; mv "$W/th/thermal_zone8" "$W/th/thermal_zone13"; run -d 3; sleep 1.5
expect "19 trip lowered in zone13" "$(cat "$W/th/thermal_zone13/trip_point_0_temp")" 48000
waitexit 20 "19"; expect "19 rc" $rc 0; expect "19 restored" "$(cat "$W/th/thermal_zone13/trip_point_0_temp")" 90000
world 20; echo gpu-thermal > "$W/th/thermal_zone8/type"; run -d 3; waitexit 10 "20"
expect "20 no match rc" $rc 2; grep -q 'found 0' "$W/log" && ok || bad "20 message"
world 21; cp -r "$W/th/thermal_zone8" "$W/th/thermal_zone9"; run -d 3; waitexit 10 "21"
expect "21 two matches rc" $rc 2; grep -q 'thermal_zone8 thermal_zone9' "$W/log" && ok || bad "21 list"
expect "21 untouched" "$(trip)" 90000
world 22; cp -r "$W/th/thermal_zone8" "$W/th/thermal_zone9"; REC=2 run -z thermal_zone9 -d 1; waitexit 20 "22"
expect "22 -z with two matches rc" $rc 0

# 23 stopload leaves no loop, also when the (fake) timeout ignores TERM for 5 s and gets KILLed
world 23; FAKE_TO_IGN=5 REC=2 run -d 1; waitexit 30 "23"; expect "23 rc" $rc 0
sleep 1; expect "23 no loop left" "$(loops)" 0; expect "23 trip restored" "$(trip)" 90000
# slow but within grace (2 s): TERM works, no KILL needed
world 24; FAKE_TO_IGN=2 REC=2 run -d 1; waitexit 30 "24"; expect "24 rc" $rc 0
sleep 1; expect "24 no loop left" "$(loops)" 0
# loop alone: parent killed with KILL, the loop must end by itself
world 25; FAKE_TO_IGN=0 run -d 60; sleep 2; tpid=$(pgrep -f "$W/bin/timeout" | head -1); kill -9 $pid $tpid 2>/dev/null
sleep 2; expect "25 orphaned loop ends" "$(loops)" 0

# 26 (#256) the phone's sh is 32-bit: a 10+ digit or text zone temperature must stop the
# load and fail closed (rc 3, trip restored), never skip the abort check as `[ "" -ge L ]` does.
# Mid-run on another zone, at the start on the target zone, and as a huge number option.
for v in 3000000000 4294967296 99999999999999999999 hot -5 0x10; do
	world 26; run -d 30; sleep 2; echo "$v" > "$W/th/thermal_zone0/temp"; waitexit 20 "26$v"
	expect "26 mid-run '$v' rc" $rc 3; expect "26 '$v' trip restored" "$(trip)" 90000
	grep -q '^abort=0 bad=1' "$W/out/th.tsv.info" && ok || bad "26 '$v' info lacks bad=1"
	[ "$(grep -c ' load ' "$W/out/th.tsv")" -lt 20 ] && ok || bad "26 '$v' load ran on"
	sleep 0.5; expect "26 '$v' load gone" "$(loops)" 0
	world 27; echo "$v" > "$W/th/thermal_zone8/temp"; run -d 3; waitexit 10 "27$v"
	expect "27 start '$v' rc" $rc 3; expect "27 '$v' trip untouched" "$(trip)" 90000
done
for o in "-l 3000000000" "-d 3000000000" "-v 3000000000" "-i 4294967296"; do
	world 28; run $o; waitexit 5 "28$o"; expect "28 '$o' rc" $rc 2; expect "28 '$o' untouched" "$(trip)" 90000; done
world 29; REC=2 run -l 999999999 -d 1; waitexit 20 "29"; expect "29 9-digit limit ok rc" $rc 0

echo "thermal-throttle-check selftest: $pass passed, $fail failed"
[ $fail = 0 ]
