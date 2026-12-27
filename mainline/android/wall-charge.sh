#!/bin/bash
# First charges at more than 500 mA (doha_android#302, kernel patches 0275 and 0276).
# ATTENDED ONLY: the owner is at the phone for the whole run. Not run on the phone yet.
#
# Usage: wall-charge.sh check                    read-only: may a run start?
#        wall-charge.sh run <runname> [minutes]  start it (default 20, at most 240)
#        wall-charge.sh pull <runname>           fetch the log and print the summary
#        wall-charge.sh summary <rundir>         the summary again, offline
#        wall-charge.sh selftest                 fake sysfs, no phone
#
# `run` starts wall-charge-phone.sh detached on the phone, over the PC's USB port, waits
# through the PC phase (the limit must stay at 500 mA) and then asks for the cable swap.
# From there the phone is on its own: it logs, and it stops charging at the limits listed
# in wall-charge-phone.sh. Plug the phone into the PC again afterwards and `pull`.
# Plan and what to watch: docs/mainline/PMI632-CHARGER.md, "Faster charging".
#
# Exit: 0 ok, 1 aborted, refused or the summary found a problem, 2 usage or guard.
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib/doha-test.sh"
PD=/data/local/tmp/doha-wall

summary() { # <rundir>
	local t=$1/wall.tsv
	[ -s "$t" ] || { echo "no wall.tsv in $1"; return 1; }
	echo "state: $(cat "$1/state" 2>/dev/null)"
	awk -F'\t' '
	NR == 1 || $2 == "end" { next }
	$2 == "pc" && $13 + 0 > pc { pc = $13 + 0 }
	$2 == "wall" && $10 == 1 {
		n++; if (!t0) { t0 = $1; v0 = $5; l0 = $8; b0 = $3 }
		t1 = $1; v1 = $5; l1 = $8
		if ($3 > bmax) bmax = $3; if ($4 > cmax) cmax = $4; if ($5 > vmax) vmax = $5
		if ($13 + 0 > icl) icl = $13 + 0
		if ($13 + 0 > 500000) { m++; ib += $6; iu += $12; uv += $11 }
		apsd[$17]++; cc[$18]++
	}
	END {
		printf "PC port: highest input limit %d mA (%s)\n", pc / 1000, pc && pc <= 500000 ? "PASS" : "FAIL"
		if (!n) { print "wall charger: no samples"; exit 1 }
		s = ""; for (k in apsd) s = s " " k; c = ""; for (k in cc) c = c " " k
		printf "wall charger: %d s, BC1.2 result%s, CC status%s, highest input limit %d mA\n", t1 - t0, s, c, icl / 1000
		if (m) printf "above 500 mA in %d of %d samples: USB %.2f V %.2f A, battery %+.2f A on average\n", m, n, uv / m / 1e6, iu / m / 1e6, ib / m / 1e6
		else print "never above 500 mA: the source was not taken for a wall charger (INCONCLUSIVE)"
		printf "battery %.1f to at most %.1f C, charger at most %.1f C, battery %.3f to %.3f V (at most %.3f), level %s to %s\n", b0 / 10, bmax / 10, cmax / 10, v0 / 1e6, v1 / 1e6, vmax / 1e6, l0, l1
		if (m && ib / m <= 0) { print "FAIL the battery got no current above 500 mA"; exit 1 }
		exit !(pc && pc <= 500000)
	}' "$t" || return 1
	case $(cat "$1/state" 2>/dev/null) in abort*|refused*) return 1 ;; esac
}

# selftest: every case is a fake phone in its own dir, all of them at the same time
selftest() {
	doha_int_default "$@"; doha_watchdog 120
	local w n=0 pid p=$here/wall-charge-phone.sh
	W=$(mktemp -d)	# global: the EXIT trap needs it
	trap 'touch "$W/stop"; rm -rf "$W"' EXIT
	DOHA_PASS=0 DOHA_FAIL=0
	mk() { # a fake phone on the PC port, charging
		mkdir -p "$w/ps/pmi632-charger" "$w/ps/pmi632-battery"
		( cd "$w/ps/pmi632-battery"; echo 250 > temp; echo 3850000 > voltage_now; echo 360000 > current_now
		  echo 360000 > current_avg; echo 45 > capacity; echo Charging > status )
		( cd "$w/ps/pmi632-charger"; echo 300 > temp; echo 1 > online; echo 4900000 > voltage_now; echo 480000 > current_now
		  echo 500000 > input_current_limit; echo 500000 > constant_charge_current; echo 4200000 > constant_charge_voltage
		  echo on > charge_control ); regs 01
		echo N > "$w/param"
		# time between writing the parameter and reading it back, for the fake kernel
		sed 's/echo 1 > "\$P"/echo 1 > "$P"; sleep 0.5/' "$p" > "$w/p.sh"
		# the parameter reads back Y after a 1: a small loop plays the kernel
		( while [ -d "$w/ps" ] && [ ! -e "$W/stop" ]; do
			case $(cat "$w/param" 2>/dev/null) in 1) echo Y > "$w/param" ;; 0) echo N > "$w/param" ;; esac; sleep 0.05; done ) > /dev/null 2>&1 &
	}
	regs() { echo "chg_en=01 usb_il=00 apsd=$1 snk=${2:-08} aicl=54 aicl_icl=1e" > "$w/ps/pmi632-charger/regs"; }
	set_() { echo "$2" > "$w/ps/$1"; }
	start() { # [env assignments]: in the background, exit code in $w/rc
		( env PS_DIR="$w/ps" PARAM="$w/param" WAKE_DIR="$w" INTERVAL=1 PC_S=2 SWAP_S=12 MAX_S=8 END_S=0 "$@" sh "$w/p.sh" start "$w/log"; echo $? > "$w/rc" ) > /dev/null 2>&1 &
		pid=$!
	}
	until_() { local i=0; while [ $i -lt 200 ]; do grep -q "^$1" "$w/log/state" 2>/dev/null && return; sleep 0.1; i=$((i + 1)); done; }
	wall() { # the swap; the driver pauses for a bogus charger temperature while unplugged
		set_ pmi632-charger/online 0; set_ pmi632-charger/charge_control "on paused: charger temperature (last read 377.0 C)"
		sleep 2.5; regs "${1:-08}" "${2:-08}"; set_ pmi632-charger/online 1; sleep 0.5; set_ pmi632-charger/charge_control on
	}
	up() { set_ pmi632-charger/input_current_limit 1500000; set_ pmi632-charger/constant_charge_current 1500000; set_ pmi632-battery/current_now 1300000; }
	has() { if grep -q "$2" "$3"; then doha_pass "$1"; else doha_fail "$1: $(head -c 400 "$3")"; fi; }
	good() {
		mk; start; until_ swap; wall; up; wait $pid; sleep 0.3
		doha_expect "good run: exit" "$(cat "$w/rc")" 0
		has "good run: state" '^done' "$w/log/state"
		doha_expect "good run: charging stays on" "$(cat "$w/ps/pmi632-charger/charge_control")" on
		doha_expect "good run: parameter off" "$(cat "$w/param")" N
		summary "$w/log" > "$w/sum"; doha_expect "good run: summary" $? 0
		has "summary shows 1500 mA" 'highest input limit 1500 mA' "$w/sum"
	}
	pd() { # the owner's 65 W PD charger: OCP with 3 A on CC
		mk; start; until_ swap; wall 02 02; up; wait $pid
		doha_expect "PD charger: exit" "$(cat "$w/rc")" 0; has "PD charger: reaches 1.5 A" '^done.* 1500000 uA' "$w/log/state"
	}
	bad() { # <label> <reason pattern> <command...>: the fault comes in the wall phase
		local l=$1 why=$2; shift 2; mk; start; until_ swap; wall; up; sleep 1; "$@"; wait $pid; sleep 0.3
		doha_expect "$l: exit" "$(cat "$w/rc")" 4
		doha_expect "$l: charging off" "$(cat "$w/ps/pmi632-charger/charge_control")" off
		doha_expect "$l: parameter off" "$(cat "$w/param")" N
		has "$l: reason" "^abort .*$why" "$w/log/state"
	}
	pcup() { mk; start PC_S=6; sleep 2; set_ pmi632-charger/input_current_limit 1500000; wait $pid
		doha_expect "PC port goes up: exit" "$(cat "$w/rc")" 4; has "PC port goes up: reason" 'on the PC port' "$w/log/state"; }
	none() { mk; start SWAP_S=1; wait $pid; doha_expect "no charger: exit" "$(cat "$w/rc")" 5
		doha_expect "no charger: charging stays on" "$(cat "$w/ps/pmi632-charger/charge_control")" on; }
	unknown() { mk; start; until_ swap; wall 10; wait $pid; doha_expect "source unknown: exit" "$(cat "$w/rc")" 0
		summary "$w/log" > "$w/sum"; has "source unknown: inconclusive" INCONCLUSIVE "$w/sum"; }
	ref() { local l=$1; shift; mk; "$@"; start; wait $pid
		doha_expect "$l: refused" "$(cat "$w/rc")" 3; doha_expect "$l: parameter untouched" "$(cat "$w/param" 2>/dev/null || echo N)" N; }
	hung() { # system_server hangs: `cmd` and `input` never return, not even on SIGTERM
		mk; mkdir "$w/bin"
		printf '#!/bin/sh\ntrap "" TERM\nwhile [ ! -e %s/stop ]; do sleep 1; done\n' "$W" | tee "$w/bin/cmd" > "$w/bin/input"
		chmod +x "$w/bin/cmd" "$w/bin/input"
		start PATH="$w/bin:$PATH"; until_ swap; local t=$SECONDS; set_ pmi632-battery/temp 421; wait $pid
		doha_expect "hung system_server: exit" "$(cat "$w/rc")" 4
		[ $((SECONDS - t)) -le 4 ] && doha_pass "hung system_server: stops in time" || doha_fail "hung system_server: took $((SECONDS - t)) s"
	}
	run() { n=$((n + 1)); w=$W/$n; mkdir "$w"; ( trap - EXIT; "$@" ) > "$w/out" 2>&1 & }
	kill_() { pkill -TERM -f "^sh $w/p.sh start"; }
	rm_() { rm "$w/$1"; }

	run good; run pd; run hung; run pcup; run none; run unknown
	run bad "battery 42.1 C" "battery at 421" set_ pmi632-battery/temp 421
	run bad "battery 13 C warmer" "warmed from 250" set_ pmi632-battery/temp 380
	run bad "battery 9.9 C" "battery at 99" set_ pmi632-battery/temp 99
	run bad "charger 65.1 C" "charger at 651" set_ pmi632-charger/temp 651
	run bad "battery 4.26 V" "4260000 uV" set_ pmi632-battery/voltage_now 4260000
	run bad "USB 9 V" "USB input at 9000000" set_ pmi632-charger/voltage_now 9000000
	run bad "USB 4.1 V" "USB input at 4100000" set_ pmi632-charger/voltage_now 4100000
	run bad "USB 1.8 A" "1800000 uA" set_ pmi632-charger/current_now 1800000
	run bad "battery 1.8 A" "battery current 1800000" set_ pmi632-battery/current_now 1800000
	run bad "float 4.3 V" "float voltage" set_ pmi632-charger/constant_charge_voltage 4300000
	run bad "fast charge 2 A" "fast charge" set_ pmi632-charger/constant_charge_current 2000000
	run bad "SDP while up" "a PC" regs 01
	run bad "OCP while up, default CC" "result 02 and CC 08" regs 02
	run bad "fault" "charge_control reads" set_ pmi632-charger/charge_control "off fault: x"
	run bad "paused" "PAUSED charge_control reads" set_ pmi632-charger/charge_control "on paused: x"
	run bad "temperature gone" UNREAD rm_ ps/pmi632-battery/temp
	run bad "not a number" UNREAD set_ pmi632-battery/temp 99999999999
	run bad "killed" signal kill_
	run ref "warm start" set_ pmi632-battery/temp 330
	run ref "full start" set_ pmi632-battery/voltage_now 4150000
	run ref "charging off" set_ pmi632-charger/charge_control off
	run ref "no cable" set_ pmi632-charger/online 0
	run ref "old kernel" rm_ param
	local i=0
	while [ $i -lt 90 ] && [ "$(ls "$W"/*/rc 2>/dev/null | wc -l)" -lt $n ]; do sleep 1; i=$((i + 1)); done
	sleep 2; touch "$W/stop"
	cat "$W"/*/out
	DOHA_PASS=$(cat "$W"/*/out | grep -c '^PASS') DOHA_FAIL=$(cat "$W"/*/out | grep -vc '^PASS')
	doha_expect "all cases finished" "$(ls "$W"/*/rc | wc -l)" $n
	doha_refusal_case "wrong phone" "$0" check
	doha_summary selftest
}

case "${1:-}" in
selftest) selftest "$@"; exit $? ;;
summary) [ $# = 2 ] || { echo "usage: $0 summary <rundir>"; exit 2; }; summary "$2"; exit $? ;;
check|run|pull) ;;
*) sed -n '2,/^set -u/{/^set/d;s/^# \{0,1\}//;p}' "$0"; exit 2 ;;
esac
doha_guard || exit 2
doha_root || { echo "no root: a keyed test build is needed"; exit 2; }
push() { doha_sh mkdir -p $PD > /dev/null && doha_adb push "$here/wall-charge-phone.sh" $PD/ > /dev/null; }
case $1 in
check) push || exit 2; o=$(doha_sh sh $PD/wall-charge-phone.sh check); echo "$o"; case $o in OK*) exit 0 ;; *) exit 1 ;; esac ;;
run)
	name=${2:-}; min=${3:-20}
	[[ $name =~ ^[A-Za-z0-9._-]+$ ]] && [[ $min =~ ^[1-9][0-9]{0,2}$ ]] && [ "$min" -le 240 ] || { echo "usage: $0 run <runname> [minutes, at most 240]"; exit 2; }
	push || exit 2
	o=$(doha_sh sh $PD/wall-charge-phone.sh check); echo "$o"; case $o in OK*) ;; *) exit 1 ;; esac
	doha_logdir "$name" > /dev/null || exit 2
	doha_sh "rm -rf $PD/$name; MAX_S=$((min * 60)) setsid sh $PD/wall-charge-phone.sh start $PD/$name > /dev/null 2>&1 < /dev/null &"
	echo "PC phase, about 45 s: leave the cable in"
	for _ in $(seq 40); do
		sleep 3; s=$(doha_sh cat $PD/$name/state)
		case $s in
		swap*) echo "NOW: unplug the phone and plug it into the wall charger (within 5 minutes)."
			echo "Stay with the phone. Pull the charger if the back gets hot. It stops by itself after $min min"
			echo "or at a limit, and shows a notification. Don't reboot it while it is on the"
			echo "wall charger. Afterwards unplug it, wait 10 seconds and plug it into the PC: $0 pull $name"; exit 0 ;;
		abort*|refused*|nocharger*) echo "$s"; exit 1 ;;
		esac
	done
	echo "the phone did not get past the PC phase (state '$s'); see $PD/$name"; exit 1 ;;
pull)
	[[ ${2:-} =~ ^[A-Za-z0-9._-]+$ ]] || { echo "usage: $0 pull <runname>"; exit 2; }
	out=$(doha_rundir "$2") || exit 2
	doha_adb pull "$PD/$2/." "$out/" > /dev/null || { echo "pull failed"; exit 1; }
	doha_sh "dmesg | grep -i pmi632" > "$out/dmesg-charger.txt"
	echo "log: $out"; tail -5 "$out/run.log"; summary "$out" ;;
esac
