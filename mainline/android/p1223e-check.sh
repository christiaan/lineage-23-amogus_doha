#!/bin/bash
# #232 deep sleep, image p1223e (docs/mainline/SLEEP.md, "p1223e: deep-sleep
# patches test plan"): the host-side R1 baseline, row R1 of the plan.
#
#   p1223e-check.sh preflight <tag>        snap + refuse unless 0178-0183 are in
#                                          the image and every parameter is 0
#   p1223e-check.sh snap <tag>             read-only snapshot, no checks
#   p1223e-check.sh run <tag> [minutes]    preflight, timer check (refuses unless the
#                                          bring-up timer >= minutes*60 + 1200 s), snap, sleep-check.sh --wifi
#                                          <tag>-sleep <minutes> (default 105),
#                                          finish, snap, verdict. Cable out: the owner
#                                          unplugs when sleep-check.sh asks. After the
#                                          unplug (SLEEP_AFTER_UNPLUG -> `unplugged`) it
#                                          releases p1223e-ready (and a stale sleep256)
#                                          over TCP and refuses to start the window (exit
#                                          3) while /sys/power/wake_lock still has one;
#                                          logs the phone clock offset (clock.txt).
#   p1223e-check.sh run <tag> [minutes] --cable-in
#                                          R1 with the cable IN, no unplug, no Wi-Fi adb
#                                          (docs/mainline/SLEEP.md "R1 cable-in run brief").
#                                          Same preflight and timer rule, then sleep-check.sh
#                                          --cable-in <tag>-sleep <minutes>: adb off, `echo
#                                          disconnect > /sys/class/udc/4e00000.usb/soft_connect`
#                                          (releases dwc3-link, proven p1223o-5), connect +
#                                          adb_enabled 1 at the end, from the detached phone
#                                          script, never from adbd. USB serial only: refused
#                                          with DOHA_ADB set, and when `p1223e-ready` is held
#                                          (it would keep the phone awake). Verdict: asleep
#                                          share > 90 %, suspend count, vlow/vmin, MPM/cpuidle/
#                                          PMIC watchdog snapshots, parameters still 0; drain
#                                          "not measured (charger attached)". Mode is recorded
#                                          in p1223e/mode, so `verdict <tag>` repeats it.
#   p1223e-check.sh finish <tag>           (run does it) end by the phone, not the host
#                                          clock: unless the pull has the phone log's done
#                                          line, poll until it does (bounded by the
#                                          bring-up timer), pull again; release sleep256
#                                          and check it is gone
#   p1223e-check.sh verdict <tag>          the PASS/FAIL arithmetic on pulled logs
#   p1223e-check.sh ready <tag> [minutes] [--no-tcpip] [--accept-unverified]
#                                          go/no-go before the cable-out run (default 105
#                                          minutes; use the same number as `run`), cable
#                                          still in. One PASS/FAIL line per hardware rule,
#                                          then the exact `run` line. Writes on the phone
#                                          only `adb tcpip 5555` (restarts adbd and kills
#                                          anything an adb shell started: refused with
#                                          NO-GO when a test logger/script runs; also
#                                          refused unless the Wi-Fi IP (dumpsys connectivity)
#                                          is in the test AP subnet 192.168.190.0/24 (env
#                                          READY_AP_PREFIX) and the host pings it; skipped
#                                          when --no-tcpip or DOHA_ADB is host:port) and the
#                                          wake lock p1223e-ready, taken and read back over
#                                          the TCP session, which stays connected (the
#                                          release command is printed). The lock stays held
#                                          only on GO; NO-GO, INT/TERM/HUP and a `run` that
#                                          ends before the unplug hook release it (#302,
#                                          backlog 941). No wakealarm, no
#                                          /sys/power/state, mount, setprop, reboot. Exit 0
#                                          GO (all verified), 1 NO-GO, 3 GO-WITH-CAVEATS
#                                          (only with --accept-unverified; final line lists
#                                          what the script cannot verify, e.g. logger
#                                          survives USB disconnect). Else unverified = NO-GO.
#   p1223e-check.sh selftest               fake adb and fake sleep-check, no phone
#
# The suspend part is sleep-check.sh (silent DeskClock alarm, wake lock re-take),
# not reimplemented. This script never writes rtc0/wakealarm or opens /dev/rtc0
# (the bring-up timer shares that alarm), never reboots, never writes a module
# parameter (the only write is mounting debugfs). Never leave with plain `adb
# reboot`; as root `doha_return.sh` (collect logs first: it wipes /data).
# Logs: $DOHA_LOGS/<tag>/p1223e/{pre,post}-snap.txt, verdict.txt; the run's own
# logs: $DOHA_LOGS/<tag>-sleep/sleep256/.
#
# What only 0178-0183 create (markers, all read from the phone):
#   0178 /sys/module/pm8916_wdt/parameters/keep_in_suspend
#   0179 the MPM: a bound *mpm* platform driver (device remoteproc:interrupt-controller,
#        no dot in the name) and an irq descriptor whose chip is "mpm" in
#        /sys/kernel/irq/*/chip_name: the SPMI periph_irq, MPM pin 86 (hwirq=86).
#        /proc/interrupts never shows an ` mpm` chip: that irq is chained (hidden
#        there), and a TLMM GPIO irq is listed under its outermost chip, TLMM's,
#        with the MPM only as its wakeup parent. `qcom_mpm` there is the MPM's own
#        GIC interrupt (SPI 197), requested at probe.
#   0180 /sys/module/irq_qcom_mpm/parameters/wake_limit_s
#   0181 /sys/module/cpuidle_psci_domain/parameters/system_sleep
#   0182 devicetree node `power-domain-system` (system_pd)
#   0183 devicetree node `domain-sleep` (system sleep idle state)
# R1 means all three parameters are 0 (nothing set): else refused, a reboot
# (test-boot.sh restart) puts them back. keep_in_suspend must stay 0 on a
# sleep-check run: a suspend longer than N s is reset by the PMIC.
# Thresholds (plan, R1): asleep >= MIN_ASLEEP (90 %) else FAIL; the earlier
# gates-off run p1222c-sleep had 99 % asleep and 25 suspends in 105 min, a
# result below REF_ASLEEP (98.5 %, the 99 % rounded) or far from the expected suspend count is a WARN; capacity
# drop over 2 points (software counter, +-1 step each end) FAIL; any change of
# a qcom_stats vlow/vmin counter FAIL; 0 suspends FAIL.
# Cable in (mode file, #232): the health HAL wakes the phone every 60 s, so
# suspends must be 0.8x-1.2x of window/60 (else FAIL) and asleep >= 90 % (no 98.5 % bar).
# Cable out (#232, SLEEP.md "R1 cable-out: where the 25 suspends come from"): expected suspends =
# window/HAL_PERIOD (health HAL slow chores, 600 s) + ANDROID_ALARMS per 6374 s (15: AlarmManager
# wake alarms incl. the script's own end alarm); WARN below 0.8x the HAL part or above 1.5x the sum.
set -u
SELF=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")   # absolute: selftest re-invokes itself after cd, a bare name would not be found
. "$(dirname "$SELF")/lib/doha-test.sh"
SLEEP_CHECK=${SLEEP_CHECK:-$(dirname "$SELF")/sleep-check.sh}
MIN_ASLEEP=${MIN_ASLEEP:-90} REF_ASLEEP=${REF_ASLEEP:-98.5} HAL_PERIOD=${HAL_PERIOD:-600} ANDROID_ALARMS=${ANDROID_ALARMS:-15}
P=/sys/module

# Phone side: one read-only shell, sections "== name".
phone_snap() {
	cat <<'PHONE'
mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null
echo "== time"; read u _ < /proc/uptime; echo "boottime ${u%.*}"
echo "== cmdline"; tr ' ' '\n' < /proc/cmdline | sed -n 's/^androidboot.doha.timeout=/timeout /p'
echo "== params"
for f in pm8916_wdt/parameters/keep_in_suspend irq_qcom_mpm/parameters/wake_limit_s cpuidle_psci_domain/parameters/system_sleep; do
	if [ -r /sys/module/$f ]; then echo "$f=$(cat /sys/module/$f)"; else echo "$f=MISSING"; fi
done
echo "== watchdogs"
for w in /sys/class/watchdog/watchdog*; do [ -d "$w" ] && echo "$(basename $w) identity=$(cat $w/identity 2>&1) state=$(cat $w/state 2>&1) timeout=$(cat $w/timeout 2>&1)"; done
echo "== mpm"
n=0; for i in /sys/kernel/irq/*; do [ "$(cat $i/chip_name 2>/dev/null)" = mpm ] && { n=$((n + 1)); echo "desc irq=${i##*/} hwirq=$(cat $i/hwirq) actions=$(cat $i/actions)"; }; done
echo "mpm_descs $n"
grep qcom_mpm /proc/interrupts | sed 's/^ */proc /'
for d in /sys/bus/platform/drivers/*mpm*/*; do [ -L "$d" ] && [ "${d##*/}" != module ] && echo "bound $d"; done
dmesg | grep -iE 'mpm' | tail -5 | sed 's/^/dmesg /'
echo "== dt"
find /sys/firmware/devicetree/base \( -name power-domain-system -o -name domain-sleep -o -name interrupt-controller -a -path '*mpm*' \) 2>/dev/null | sed 's|.*/||' | sort | uniq -c | sed 's/^ *//; s/^/node /'
echo "== genpd"; head -60 /sys/kernel/debug/pm_genpd/pm_genpd_summary 2>&1
echo "== cpuidle"
for c in /sys/devices/system/cpu/cpu*/cpuidle/state*; do [ -d "$c" ] && echo "$(echo $c | sed 's|.*/\(cpu[0-9]*\)/cpuidle/\(state[0-9]*\)|\1 \2|') name=$(cat $c/name) usage=$(cat $c/usage) rejected=$(cat $c/rejected 2>/dev/null) time=$(cat $c/time)"; done
echo "== usb"; echo "udc $(cat /sys/class/udc/*/state 2>&1 | head -1)"; echo "wake_lock $(cat /sys/power/wake_lock 2>&1)"
echo "== suspend_stats"; for f in success fail; do echo "$f $(cat /sys/power/suspend_stats/$f)"; done
echo "== wakeup"
for w in /sys/class/wakeup/wakeup*; do echo "$(cat $w/name) active=$(cat $w/active_count) total_ms=$(cat $w/total_time_ms)"; done
echo "== battery"
for p in /sys/class/power_supply/*; do [ "$(cat $p/type 2>/dev/null)" = Battery ] && echo "capacity=$(cat $p/capacity) charge_counter=$(cat $p/charge_counter 2>&1) voltage_now=$(cat $p/voltage_now)"; done
echo "== dmesg"; dmesg | grep -E 'mpm: sleep|firmware crashed|pm8916_wdt|CPU PM domain' | tail -20
PHONE
}

# adb target: the serial, or DOHA_ADB (host:port) after the cable is out.
snap() { # tag name
	local d=$DOHA_LOGS/$1/p1223e t=${DOHA_ADB:-$DOHA_S}
	mkdir -p "$d"
	adb -s "$t" root > /dev/null 2>&1; adb -s "$t" wait-for-device
	phone_snap | adb -s "$t" shell > "$d/$2-snap.txt" 2>&1 || true
	grep -q '^== params' "$d/$2-snap.txt" || { echo "snap $2 failed: $d/$2-snap.txt has no data (adb root?)" >&2; return 1; }
	echo "snap -> $d/$2-snap.txt"
}
sect() { awk -v s="== $2" '$0 == s { g = 1; next } /^== / { g = 0 } g' "$1"; }
param() { sect "$1" params | sed -n "s|^.*/$2=||p"; }

# preflight <snapfile>: prints report, returns 0 ok, 2 refuse.
preflight() {
	local f=$1 bad=0 m k w s v
	local keep wake sys
	keep=$(param "$f" keep_in_suspend); wake=$(param "$f" wake_limit_s); sys=$(param "$f" system_sleep)
	echo "-- patches 0178-0183 (markers)"
	mk() { if eval "$3"; then echo "ok      $1 $2"; else echo "MISSING $1 $2"; bad=1; fi; }
	mk 0178 "pm8916_wdt keep_in_suspend" '[ -n "$keep" ] && [ "$keep" != MISSING ]'
	mk 0179 "MPM bound and SPMI irq on the mpm chip (hwirq 86)" 'sect "$f" mpm | grep -q "^bound " && sect "$f" mpm | grep -q "^desc .* hwirq=86 "'
	mk 0180 "irq_qcom_mpm wake_limit_s" '[ -n "$wake" ] && [ "$wake" != MISSING ]'
	mk 0181 "cpuidle_psci_domain system_sleep" '[ -n "$sys" ] && [ "$sys" != MISSING ]'
	mk 0182 "devicetree power-domain-system" 'sect "$f" dt | grep -q "power-domain-system"'
	mk 0183 "devicetree domain-sleep" 'sect "$f" dt | grep -q "domain-sleep"'
	if [ $bad = 1 ]; then echo "REFUSED: this image lacks patches 0178-0183 (not p1223e, or the MPM did not probe)"; return 2; fi
	echo "-- parameters: keep_in_suspend=$keep wake_limit_s=$wake system_sleep=$sys"
	if [ "$keep" != 0 ]; then echo "REFUSED: keep_in_suspend=$keep, R1 needs 0 (a suspend longer than $keep s is reset by the PMIC)"; return 2; fi
	if [ "$wake" != 0 ]; then echo "REFUSED: wake_limit_s=$wake, R1 needs 0 (all gates off)"; return 2; fi
	if [ "$sys" != 0 ]; then echo "REFUSED: system_sleep=$sys, R1 needs 0 (all gates off)"; return 2; fi
	echo "-- PMIC watchdog (0178: armed only with keep_in_suspend>0, so idle here)"
	sect "$f" watchdogs | sed 's/^/   /'
	echo "-- MPM"; sect "$f" mpm | sed 's/^/   /'
	echo "-- cpuidle (cpu0)"; sect "$f" cpuidle | grep '^cpu0 ' | sed 's/^/   /'
	echo "-- genpd summary (debugfs)"; sect "$f" genpd | head -12 | sed 's/^/   /'
	# any held wake lock but sleep256 (the window's own, taken at its end) keeps the phone awake
	w=$(sect "$f" usb | sed -n 's/^wake_lock //p' | head -1); k=
	for m in $w; do [ "$m" = sleep256 ] || k="$k $m"; done
	[ -n "$k" ] && echo "WARN: wake lock(s) held:$k (the phone cannot suspend while one is held; release by hand: echo NAME > /sys/power/wake_unlock)"
	echo "preflight OK: p1223e markers present, all gates 0"
}

# timer_check <snapfile> <minutes>: the bring-up timer (androidboot.doha.timeout, counted from
# kernel start) must outlast boot (~70 s to boot_completed), pre-run checks, the unplug,
# the run, the reconnect, the log pull and doha_return: SLEEP.md's rule minutes + 20, i.e.
# minutes * 60 + 1200 s (105 min: 7500 s, 120 min: 8400 s). Returns 0 ok, 2 refuse.
timer_check() {
	local tmo need=$(( $2 * 60 + 1200 ))
	tmo=$(sect "$1" cmdline | awk '$1 == "timeout" { print $2 }')
	case $tmo in ''|*[!0-9]*) echo "REFUSED: no androidboot.doha.timeout in /proc/cmdline (no bring-up timer: nothing returns the phone to LineageOS)"; return 2 ;; esac
	if [ "$tmo" -lt "$need" ]; then
		echo "REFUSED: bring-up timer $tmo s < $need s (a $2-minute run + 20 min for boot, unplug, reconnect and log pull); repack-timeout.sh <src> <dst> $need or more"
		return 2
	fi
	echo "-- bring-up timer $tmo s >= $need s ($2 min + 20): margin $(( (tmo - need) / 60 )) min over the rule"
}

# delta <startfile> <endfile>: name -> value delta for "name key=N ... total_ms=N" lines
verdict() {
	local tag=$1 d=$DOHA_LOGS/$1-sleep/sleep256 pd=$DOHA_LOGS/$1/p1223e fail=0 warn=0
	local x
	for x in start-stats end-stats; do
		[ -r "$d/$x.txt" ] || { echo "VERDICT: NO DATA (missing $d/$x.txt)"; return 2; }
	done
	# sleep-check's phone script writes startgauge.txt/endgauge.txt (R1, #232); older fakes and logs: start-gauge.txt
	local sg=$d/startgauge.txt eg=$d/endgauge.txt
	[ -r "$sg" ] || sg=$d/start-gauge.txt; [ -r "$eg" ] || eg=$d/end-gauge.txt
	[ -r "$sg" ] && [ -r "$eg" ] || { echo "VERDICT: NO DATA (missing $d/startgauge.txt or endgauge.txt)"; return 2; }
	local ci=0
	[ "$(cat "$pd/mode" 2> /dev/null)" = cable-in ] && ci=1
	echo "== p1223e R1 $tag$([ $ci = 1 ] && echo ' (cable in, soft_connect disconnect)')"
	awk -v min="$MIN_ASLEEP" -v ref="$REF_ASLEEP" -v hp="$HAL_PERIOD" -v aa="$ANDROID_ALARMS" -v ci=$ci '
		FNR == 1 { f++; b[f] = $2; m[f] = $4 }
		$1 == "success" { s[f] = $2 }
		END { if (b[1] !~ /^[0-9]+$/ || b[2] !~ /^[0-9]+$/ || m[1] !~ /^[0-9]+$/ || m[2] !~ /^[0-9]+$/) {
				print "INCONCLUSIVE: boottime/monotonic empty or not a number in the stats files (an empty monotonic would read as 100 % asleep)"; exit 3 }
			len = b[2] - b[1]; asl = len - (m[2] - m[1]); n = s[2] - s[1]
			pc = len > 0 ? 100 * asl / len : 0
			printf "window %d s, asleep %d s (%.1f %%), %d suspends\n", len, asl, pc, n
			if (len <= 0) { print "FAIL window length " len; exit 1 }
			rc = 0
			if (ci) ref = min   # cable in the health HAL wakes every 60 s: 95 % at most, so the bar is the plan minimum (#232)
			if (pc < min) { printf "FAIL asleep %.1f %% < %d %% (fix wakeups first, stop)\n", pc, min; rc = 1 }
			else if (pc < ref) printf "WARN asleep %.1f %% < %g %% of p1222c-sleep (still over the plan minimum %d %%)\n", pc, ref, min
			else printf "PASS asleep %.1f %% >= %s %%\n", pc, ref
			if (n <= 0) { print "FAIL no suspend happened"; rc = 1 }
			else if (ci) {   # cable in: one wake per 60 s (health HAL, CLOCK_BOOTTIME_ALARM; SLEEP.md "R1 cable-in: 60 s wakes"); 0.8x-1.2x
				ex = len / 60
				if (n < ex * 0.8 || n > ex * 1.2) { printf "FAIL %d suspends, cable in expects window/60 = %.0f (0.8x-1.2x; far below: the 60 s alarm is not firing)\n", n, ex; rc = 1 }
				else printf "PASS %d suspends (cable in: window/60 = %.0f, 0.8x-1.2x)\n", n, ex
			} else {
				# cable out: health HAL chore every hp s (CLOCK_BOOTTIME_ALARM, slow interval) + AlarmManager wake alarms
				# (p1222c-sleep: 10 + 15 incl. the end alarm = 25 in 6374 s, p334b-bt-on 10 + 16 = 26; SLEEP.md)
				eh = len / hp; ea = aa * len / 6374; ex = eh + ea
				if (n < eh * 0.8 || n > ex * 1.5) printf "WARN %d suspends, expected %.0f = %.0f health HAL (every %d s) + %.0f Android alarms (0.8x the HAL part to 1.5x the sum)\n", n, ex, eh, hp, ea
				else printf "PASS %d suspends (expected %.0f = %.0f health HAL every %d s + %.0f Android alarms)\n", n, ex, eh, hp, ea
			}
			exit rc }' "$d/start-stats.txt" "$d/end-stats.txt" || { [ $? != 3 ] || { echo "VERDICT: INCONCLUSIVE (no usable clocks, see above)"; return 3; }; fail=1; }
	# battery
	local sc ec sp ep sv ev
	sc=$(sed -n 's/.*charge_counter=\([0-9]*\).*/\1/p' "$sg"); ec=$(sed -n 's/.*charge_counter=\([0-9]*\).*/\1/p' "$eg")
	sp=$(sed -n 's/.*capacity=\([0-9]*\).*/\1/p' "$sg"); ep=$(sed -n 's/.*capacity=\([0-9]*\).*/\1/p' "$eg")
	sv=$(sed -n 's/.*voltage_now=\([0-9]*\).*/\1/p' "$sg"); ev=$(sed -n 's/.*voltage_now=\([0-9]*\).*/\1/p' "$eg")
	echo "battery: capacity ${sp:-?} -> ${ep:-?} %, charge_counter ${sc:-?} -> ${ec:-?} uAh, voltage ${sv:-?} -> ${ev:-?} uV (delta $(( (${ev:-0} - ${sv:-0}) / 1000 )) mV)"
	if [ $ci = 1 ]; then echo "drain: not measured (charger attached; the software counter does not integrate suspend and VBUS carries the load)"
	elif [ -z "$sp" ] || [ -z "$ep" ]; then echo "FAIL no capacity readings"; fail=1
	elif [ $((sp - ep)) -gt 2 ]; then echo "FAIL capacity fell $((sp - ep)) points (over the 2-step error bar): suspend drain"; fail=1
	elif [ $((sp - ep)) -lt -2 ]; then echo "WARN capacity rose $((ep - sp)) points: charger in?"; 
	else echo "PASS capacity delta $((sp - ep)) points (within the +-2 step error bar; counter is software, suspend not integrated)"; fi
	# vlow/vmin
	local vs ve
	for x in start end; do
		eval "v$x=\$(grep -hiE 'vlow|vmin' \"\$d/$x-qcom_stats.txt\" 2>/dev/null | sed 's/ *$//' | sort)"
	done
	vs=$vstart ve=$vend
	if [ -z "$ve" ]; then echo "NOTE no vlow/vmin counters in qcom_stats (not readable or absent)"
	elif [ "$vs" = "$ve" ]; then echo "PASS vlow/vmin unchanged: $(echo "$ve" | tr '\n' ' ')"
	else echo "FAIL vlow/vmin changed in a gates-off run:"; diff <(echo "$vs") <(echo "$ve") | sed 's/^/   /'; fail=1; fi
	if [ $ci = 1 ] && [ -r "$d/start-wakeup.txt" ] && [ -r "$d/end-wakeup.txt" ]; then
		echo "dwc3-link (the cable-in holder; frozen total_ms = released):"
		{ grep -h '^dwc3-link ' "$d/start-wakeup.txt" | sed 's/^/   start /'; grep -h '^dwc3-link ' "$d/end-wakeup.txt" | sed 's/^/   end   /'; } 2> /dev/null
	fi
	# top wakeup sources by total_ms delta
	if [ -r "$d/start-wakeup.txt" ] && [ -r "$d/end-wakeup.txt" ]; then
		echo "top wakeup sources (total_ms delta, active_count delta):"
		awk 'function kv(l, k,   a, i, n) { n = split(l, a, " "); for (i = 1; i <= n; i++) if (index(a[i], k "=") == 1) return substr(a[i], length(k) + 2) + 0; return 0 }
			function nm(l) { sub(/ active=.*/, "", l); return l }
			FNR == 1 { f++ }
			{ n = nm($0); if (f == 1) { t0[n] = kv($0, "total_ms"); a0[n] = kv($0, "active") } else { dt = kv($0, "total_ms") - t0[n]; da = kv($0, "active") - a0[n]; printf "%d\t%d\t%s\n", dt, da, n } }' \
			"$d/start-wakeup.txt" "$d/end-wakeup.txt" | sort -rn | head -5 | awk -F'\t' '{ printf "   %8d ms  %5d  %s\n", $1, $2, $3 }'
	fi
	# p1223e snapshots: cpuidle and genpd movement, dmesg
	if [ -r "$pd/pre-snap.txt" ] && [ -r "$pd/post-snap.txt" ]; then
		echo "cpuidle usage delta (pre -> post snap), rejected, per cpu/state:"
		awk 'function kv(k,   i) { for (i = 3; i <= NF; i++) if (index($i, k "=") == 1) return substr($i, length(k) + 2) + 0; return 0 }
			FNR == 1 { f++ }
			/^== / { sec = $2; next }
			sec != "cpuidle" { next }
			{ key = $1 " " $2; if (f == 1) { u0[key] = kv("usage"); r0[key] = kv("rejected") } else printf "   %s %s: usage +%d rejected +%d\n", key, $3, kv("usage") - u0[key], kv("rejected") - r0[key] }' \
			"$pd/pre-snap.txt" "$pd/post-snap.txt" | sed -n '1,12p'
		if sect "$pd/post-snap.txt" dmesg | grep -q 'firmware crashed'; then echo "FAIL firmware crashed in dmesg"; fail=1; fi
		echo "mpm: sleep lines in post dmesg: $(sect "$pd/post-snap.txt" dmesg | grep -c 'mpm: sleep')"
		if [ $ci = 1 ]; then
			local pk
			for x in keep_in_suspend wake_limit_s system_sleep; do
				pk=$(param "$pd/post-snap.txt" $x)
				if [ "$pk" = 0 ]; then echo "PASS $x still 0 after the run"; else echo "FAIL $x=${pk:-unreadable} after the run (R1 needs 0)"; fail=1; fi
			done
			echo "PMIC watchdog (post):"; sect "$pd/post-snap.txt" watchdogs | sed 's/^/   /'
			echo "MPM (post):"; sect "$pd/post-snap.txt" mpm | sed 's/^/   /'
			echo "usb (post): $(sect "$pd/post-snap.txt" usb | tr '\n' ' ')"
		fi
	else
		echo "NOTE no pre/post p1223e snapshots (cpuidle/genpd movement not compared)"
	fi
	if [ $fail = 0 ]; then echo "VERDICT: PASS (R1 baseline holds: 0179/0182 broke nothing)"; else echo "VERDICT: FAIL"; fi
	return $fail
}

# ---- ready: read-only go/no-go before the cable-out run -----------------------------
# The one phone-side read: phone_snap's sections (minus its debugfs mount) plus the
# "== ready" section. Only reads (sysfs, dumpsys, dmesg, logcat -d).
phone_ready() {
	phone_snap | grep -v '^mount -t debugfs'
	cat <<'PHONE'
echo "== ready"
echo "uid $(id -u)"
if cmd wifi status 2>/dev/null | grep -q '^Wifi is connected'; then echo "wifi connected"; else echo "wifi down"; fi
dumpsys connectivity 2>/dev/null | grep -E 'ni\{WIFI|type: WIFI' | sed -n 's/.*LinkAddresses: \[ *\([^]]*\)\].*/\1/p' | tr ',' '\n' | sed -n 's/^ *\([0-9][0-9.]*\)\/.*/ip \1/p' | head -1
echo "setsid $(command -v setsid)"
echo "wake_lock $(cat /sys/power/wake_lock 2>&1)"
for p in /sys/class/power_supply/*; do
	[ "$(cat $p/type 2>/dev/null)" = Battery ] && echo "capacity $(cat $p/capacity)"
	[ -r $p/charge_control ] && echo "charge_control ${p##*/} $(cat $p/charge_control)"
done
dc=$(dumpsys connectivity 2>/dev/null); ia=$(ip addr 2>/dev/null)
if [ -n "$dc" ] && [ -n "$ia" ]; then
	mc=$(echo "$dc" | grep -cE 'ni\{.*MOBILE.*[^A-Za-z](CONNECTED|CONNECTING)')
	rm=$(echo "$ia" | awk '/^[0-9]+: / { n = $2; sub(/[:@].*/, "", n) } n ~ /^rmnet_data/ && ($1 == "inet" || ($1 == "inet6" && $2 !~ /^fe80:/)) { c++ } END { print c + 0 }')
	echo "data $mc $rm"
else echo "data unknown"; fi
echo "oops $(( $(dmesg | grep -c 'Unable to handle kernel paging request') + $(logcat -b kernel -d 2>/dev/null | grep -c 'Unable to handle kernel paging request') ))"
echo "pinctrl $(ls -d /sys/bus/platform/devices/500000.pinctrl/driver 2>/dev/null | wc -l)"
echo "mmc1 $(ls -d /sys/bus/platform/devices/4784000.mmc/driver 2>/dev/null | wc -l)"
echo "version $(cut -c1-100 /proc/version)"
echo "== ps"
ps -A -o PID,PPID,ARGS 2>&1
PHONE
}

# ready <tag> <minutes> <tcpip 1|0>: prints one line per rule, returns 0 GO, 1 NO-GO.
# ready_unlock: release the wake lock `ready` took over TCP (#302, backlog 941). `ready` leaves the
# lock held only on GO (the unplug hook releases it); on NO-GO, an early failure, INT/TERM/HUP or
# adb loss it is released here, so a failed check never leaves the phone unable to suspend.
RDY_LOCK=
ready_unlock() {
	[ -n "$RDY_LOCK" ] || return 0
	local tg=$RDY_LOCK; RDY_LOCK=
	if timeout -k 5 20 adb -s "$tg" shell 'echo p1223e-ready > /sys/power/wake_unlock' < /dev/null > /dev/null 2>&1; then
		echo "wake lock p1223e-ready released over $tg (not GO, or interrupted)"
	else echo "WARN: could not release p1223e-ready over $tg: by hand adb -s $tg shell 'echo p1223e-ready > /sys/power/wake_unlock'"; fi
}

ready() {
	local tag=$1 min=$2 tcpip=$3 accept=${4:-0} d=$DOHA_LOGS/$1/p1223e f bad=0 unv=0 out rc unvl= tserial lk pfx busy
	local uid wifi ip cap cc dm oops pin mmc ver wl bt left need ep
	mkdir -p "$d"; f=$d/ready-snap.txt
	adb -s "$DOHA_S" shell < <(phone_ready) > "$f" 2>&1 || true
	grep -q '^== ready' "$f" || { echo "NO-GO: no data from the phone ($f)"; return 1; }
	rl() { # PASS|FAIL|UNVERIFIED name detail
		printf '%-10s %s: %s\n' "$1" "$2" "$3"
		case $1 in FAIL) bad=$((bad + 1)) ;; UNVERIFIED) unv=$((unv + 1)); unvl="${unvl:+$unvl; }$2" ;; esac
	}
	rd() { sect "$f" ready | sed -n "s/^$1 //p" | head -1; }
	uid=$(rd uid); wifi=$(rd wifi); ip=$(rd ip)
	if [ "$uid" = 0 ]; then rl PASS "root" "adbd is uid 0"; else rl FAIL "root" "adbd is uid '$uid', not 0 (run adb root; the sysfs checks need it)"; fi
	# image: markers 0178-0183 and zero parameters (the refusal `run` makes), no pinctrl oops, SD controller bound
	out=$(preflight "$f" 2>&1); rc=$?
	oops=$(rd oops); pin=$(rd pinctrl); mmc=$(rd mmc1); ver=$(rd version)
	if [ $rc != 0 ]; then rl FAIL "image p1223e" "$(echo "$out" | grep -m1 -E 'REFUSED|MISSING')"
	elif [ "${oops:-x}" != 0 ]; then rl FAIL "image pinctrl fix" "kernel log has ${oops:-?} 'Unable to handle kernel paging request' (p1223e without 0239 oopses in the sdc2 pinconf)"
	elif [ "${pin:-0}" != 1 ] || [ "${mmc:-0}" != 1 ]; then rl FAIL "image pinctrl fix" "500000.pinctrl bound=${pin:-?}, 4784000.mmc (mmc1) bound=${mmc:-?}"
	else rl PASS "image p1223e2" "0178-0183 present, all gates 0, no pinctrl oops, mmc1 bound (the fix has no marker of its own: inferred; $ver)"; fi
	# Wi-Fi
	if [ "$wifi" = connected ] && [ -n "$ip" ]; then rl PASS "Wi-Fi" "connected, wlan0 $ip"; else rl FAIL "Wi-Fi" "${wifi:-unknown}, wlan0 address '${ip:-none}'"; fi
	# adb over TCP at that IP. `adb tcpip` restarts adbd and kills every process an adb shell
	# started (sleep-check's logger, doze-check...): gate it on no such process, the IP being
	# in the test AP subnet (from dumpsys connectivity) and the host reaching it.
	pfx=${READY_AP_PREFIX:-192.168.190.}
	case ${DOHA_ADB:-} in *:*) if [ "$tcpip" = 1 ]; then tcpip=0; echo "note: DOHA_ADB=$DOHA_ADB is already host:port, tcpip skipped"; fi ;; esac
	tserial=$ip:5555
	if [ -z "$ip" ]; then rl FAIL "adb over Wi-Fi" "no Wi-Fi IP in dumpsys connectivity (WIFI network LinkAddresses)"
	elif [ "${ip#"$pfx"}" = "$ip" ]; then rl FAIL "adb over Wi-Fi" "$ip is not in the test AP subnet ${pfx}0/24 (wrong network, or set READY_AP_PREFIX); tcpip not issued"
	elif ! timeout 10 ping -c1 -W3 "$ip" > /dev/null 2>&1; then rl FAIL "adb over Wi-Fi" "host cannot ping $ip (AP not up on the host? AP isolation?); tcpip not issued"
	else
		busy=
		if [ "$tcpip" = 1 ]; then
			busy=$(sect "$f" ps | awk '
				NR == 1 && $1 == "PID" { next }
				{ pid = $1; par[pid] = $2; a = $0; sub(/^ *[0-9]+ +[0-9]+ +/, "", a); args[pid] = a; if (a ~ /(^|\/)adbd( |$)/) adbd[pid] = 1 }
				END {
					for (p in args) if (args[p] ~ /^ps -A/) { q = par[p]; while (q in par) { skip[q] = 1; q = par[q] } ; skip[p] = 1 }
					for (p in args) { q = p; d = 0; for (i = 0; i < 20 && q in par; i++) { q = par[q]; if (q in adbd) { d = 1; break } }
						if (d && !(p in skip)) print p ": " args[p] }
				}' | head -5)
			if [ -n "$busy" ]; then
				rl FAIL "adb over Wi-Fi" "REFUSED tcpip: processes started via adb shell are running and adb tcpip would kill them: $(echo "$busy" | tr '\n' '|'); stop them first (or use --no-tcpip when tcpip is already on)"
				tcpip=x
			fi
		fi
		if [ "$tcpip" = 1 ]; then
			timeout -k 2 30 adb -s "$DOHA_S" tcpip 5555 > /dev/null 2>&1; sleep "${READY_WAIT:-3}"
			timeout -k 2 60 adb -s "$DOHA_S" wait-for-device > /dev/null 2>&1
		fi
		if [ "$tcpip" != x ]; then
			timeout -k 5 20 adb connect "$tserial" > /dev/null 2>&1
			if doha_guard_tcp "$tserial" 2> /dev/null && timeout -k 5 20 adb -s "$tserial" shell true < /dev/null > /dev/null 2>&1; then
				rl PASS "adb over Wi-Fi" "$tserial answers as the test unit$([ "$tcpip" = 1 ] || echo ' (tcpip not re-issued)')"
				# really use the TCP session: take the wake lock and read it back over it. The session stays up.
				RDY_LOCK=$tserial; trap ready_unlock EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
				timeout -k 5 20 adb -s "$tserial" shell 'echo p1223e-ready > /sys/power/wake_lock' < /dev/null > /dev/null 2>&1
				lk=$(timeout -k 5 20 adb -s "$tserial" shell 'cat /sys/power/wake_lock' < /dev/null 2>/dev/null | tr -d '\r')
				case " $lk " in *" p1223e-ready "*) rl PASS "wake lock over TCP" "p1223e-ready taken and read back over $tserial (held: $lk)" ;;
				*) rl FAIL "wake lock over TCP" "wrote p1223e-ready via $tserial, read back '${lk:-nothing}'" ;; esac
			else rl FAIL "adb over Wi-Fi" "$tserial did not answer (tcpip $([ "$tcpip" = 1 ] && echo issued || echo skipped)): router, AP isolation, WoWLAN?"; fi
		fi
	fi
	# wake lock held before we took ours (sleep-check.sh takes sleep256 itself at run start)
	wl=$(rd wake_lock)
	[ -z "$wl" ] || rl PASS "wake lock" "held at snapshot time: $wl"
	# the on-phone logger (sleep256.sh is started with setsid by sleep-check.sh)
	if [ -n "$(rd setsid)" ]; then rl UNVERIFIED "logger survives USB disconnect" "not testable without unplugging; proxy: setsid exists on the phone ($(rd setsid)), which sleep-check.sh uses to detach the logger"
	else rl FAIL "logger survives USB disconnect" "no setsid on the phone: sleep-check.sh's detached logger would die with the adb shell"; fi
	# bring-up timer: the rule of `run` (timer_check) and what is left of it now
	out=$(timer_check "$f" "$min" 2>&1); rc=$?
	if [ $rc != 0 ]; then rl FAIL "bring-up timer" "$out"; else rl PASS "bring-up timer" "${out#-- }"; fi
	bt=$(sect "$f" cmdline | awk '$1 == "timeout" { print $2 }'); ep=$(sect "$f" time | awk '$1 == "boottime" { print $2 }')
	need=$(( min * 60 + 120 ))
	case "$bt$ep" in ''|*[!0-9]*) rl FAIL "bring-up timer left" "timeout '${bt:-}' or uptime '${ep:-}' unreadable" ;;
	*) left=$(( bt - ep ))
		if [ $left -ge $need ]; then rl PASS "bring-up timer left" "$left s left of $bt s (uptime $ep s) >= $need s ($min min run + 2 min); the unplug wait and reconnect come out of it too"
		else rl FAIL "bring-up timer left" "$left s left of $bt s (uptime $ep s) < $need s ($min min run + 2 min): restart the image (test-boot.sh restart)"; fi ;;
	esac
	# battery
	cap=$(rd capacity); cc=$(rd charge_control)
	case $cap in ''|*[!0-9]*) rl FAIL "battery" "capacity unreadable" ;;
	*) if [ "$cap" -ge "${READY_MIN_CAP:-60}" ]; then rl PASS "battery" "$cap % >= ${READY_MIN_CAP:-60} %"; else rl FAIL "battery" "$cap % < ${READY_MIN_CAP:-60} % (a $min-minute cable-out run needs charge in hand)"; fi ;; esac
	if [ -n "$cc" ]; then rl PASS "charge_control" "readable: $cc"; else rl FAIL "charge_control" "no readable charge_control under /sys/class/power_supply"; fi
	# mobile data
	dm=$(rd data)
	case $dm in unknown|'') rl FAIL "mobile data" "state unknown (dumpsys/ip failed or empty)" ;;
	"0 0") rl PASS "mobile data" "off (0 MOBILE entries, 0 rmnet addresses)" ;;
	*) rl FAIL "mobile data" "ON: ${dm% *} MOBILE entries, ${dm#* } rmnet addresses (svc data disable; check the SIM first)" ;; esac
	echo
	if [ $bad = 0 ]; then
		echo "TCP session $tserial stays connected, wake lock p1223e-ready held; \`run\` releases it after the unplug and refuses"
		echo "to start the window while it is still held (by hand: adb -s $tserial shell 'echo p1223e-ready > /sys/power/wake_unlock')"
		echo "the run line:"
		echo "DOHA_ADB=${ip}:5555 $(basename "$SELF") run $tag $min"
		if [ $unv = 0 ]; then RDY_LOCK=; echo "GO"; return 0; fi
		if [ "$accept" = 1 ]; then RDY_LOCK=; echo "GO-WITH-CAVEATS: $unvl"; return 3; fi
		ready_unlock
		echo "NO-GO: unverified, not allowed without --accept-unverified: $unvl"
		return 1
	fi
	ready_unlock
	[ -n "$ip" ] && echo "(run line once fixed: DOHA_ADB=${ip}:5555 $(basename "$SELF") run $tag $min)"
	echo "NO-GO: $bad FAIL. Do not unplug."
	return 1
}

# ---- wake locks and phone clock around the cable-out window (#232, p1223e2-r1) ----
# p1223e2-r1 never suspended: `ready` takes p1223e-ready to prove the TCP session works,
# and nothing released it, so /sys/power/wake_lock held it for all 100 minutes (suspend_stats
# success 0). adbwifi is NOT the problem: doha-adbwifi holds it only while an adb TCP session
# is open and dropped it 61 s after sleep-check disconnected (dmesg 2428 s); it comes back when
# the host reconnects at the end. The pull also came early: the host timed the end by its own
# clock and sleep-check's done-line check matched every line (adb shell quoting, fixed there).
OUR_LOCKS="p1223e-ready sleep256"
phone_now='read u _ < /proc/uptime; echo "boottime ${u%.*}"; echo "date $(date +%s)"'
kv() { echo "$1" | sed -n "s/^$2 //p" | head -1; }

# unplugged <tag> <host:port>: run by sleep-check.sh (SLEEP_AFTER_UNPLUG) once the cable is gone,
# before the phone script starts. Releases our locks, verifies none is left (exit 3 otherwise: the
# window would be awake), logs the phone clock offset. adbwifi is allowed (this TCP session's own).
unplugged() {
	local tag=$1 tg=$2 d=$DOHA_LOGS/$1/p1223e out wl x ours= other= bt pd hd
	mkdir -p "$d"; echo "$tg" > "$d/tcp-target"
	doha_serial || return 2
	doha_guard_tcp "$tg" || return 2
	timeout -k 5 20 adb -s "$tg" shell 'echo p1223e-ready > /sys/power/wake_unlock; echo sleep256 > /sys/power/wake_unlock' < /dev/null > /dev/null 2>&1
	out=$(timeout -k 5 20 adb -s "$tg" shell "echo \"wake_lock \$(cat /sys/power/wake_lock)\"; $phone_now" < /dev/null 2> /dev/null | tr -d '\r'); hd=$(date +%s)
	bt=$(kv "$out" boottime); pd=$(kv "$out" date)
	case "$bt$pd" in ''|*[!0-9]*) echo "ABORT: $tg did not answer after the wake lock release: cannot verify /sys/power/wake_lock, run not started"; return 3 ;; esac
	wl=$(echo "$out" | sed -n 's/^wake_lock *//p' | head -1); wl=$(echo $wl)
	for x in $wl; do case " $OUR_LOCKS " in *" $x "*) ours="$ours $x" ;; *) [ "$x" = adbwifi ] || other="$other $x" ;; esac; done
	if [ -n "$ours" ]; then
		echo "ABORT: wake lock(s) of ours still held after the release:$ours (/sys/power/wake_lock '$wl'): the phone could not suspend, run NOT started"
		echo "  release by hand: adb -s $tg shell 'echo p1223e-ready > /sys/power/wake_unlock'"
		return 3
	fi
	echo "wake locks: released p1223e-ready (taken by ready), /sys/power/wake_lock now '${wl}'; adbwifi is this TCP session's (doha-adbwifi drops it 60 s after the host disconnects)"
	[ -z "$other" ] || echo "WARN: other wake locks held:$other (not ours; they can keep the phone awake)"
	echo "phone clock at unplug: boottime $bt, date $pd ($(date -u -d "@$pd" '+%F %T') UTC); host $hd ($(date -u -d "@$hd" '+%F %T') UTC); phone - host = $((pd - hd)) s" | tee -a "$d/clock.txt"
}

# tcp_connect <host:port>: connect with retry and short timeouts (the session may have dropped);
# returns 0 once the phone answers a shell command, 1 after 5 tries.
tcp_connect() {
	local x
	for x in 1 2 3 4 5; do
		timeout -k 2 10 adb connect "$1" < /dev/null > /dev/null 2>&1
		[ -n "$(timeout -k 2 10 adb -s "$1" shell 'getprop ro.serialno' < /dev/null 2> /dev/null | tr -d '\r')" ] && return 0
		[ "$x" = 5 ] || sleep "${FINISH_CONNECT_WAIT:-5}"
	done
	echo "WARN: $1 did not answer after 5 connects"; return 1
}

# finish <tag>: after sleep-check.sh. The window ends on the phone (DeskClock alarm, then the
# log's "done" line), not at the host's planned time. If the pull lacks the done line or
# end-stats, poll the phone until its log says done, bounded by the bring-up timer (phone
# boottime < timeout - FINISH_MARGIN), then pull again. Always release sleep256 and verify.
# Return 0 complete, 4 no done line by the deadline / phone unreachable.
finish() {
	local tag=$1 d=$DOHA_LOGS/$1-sleep pd=$DOHA_LOGS/$1/p1223e tg tmo dl out bt pdt hd n=0 hend= rc=0 wl x sb
	tg=$(cat "$pd/tcp-target" 2> /dev/null); tg=${tg:-${DOHA_ADB:-$DOHA_S}}
	case $tg in *:*)   # TCP target: the session may have dropped (a standalone finish): connect first
		tcp_connect "$tg"
		# never poll, pull or write wake_unlock on a phone that is not the test unit (strict: unreadable = refuse)
		doha_guard_tcp "$tg" || { echo "ABORT: $tg is not (verifiably) the test unit: finish does nothing"; return 2; } ;;
	esac
	tmo=$(sect "$pd/pre-snap.txt" cmdline 2> /dev/null | awk '$1 == "timeout" { print $2 }')
	dl=$(( ${tmo:-0} - ${FINISH_MARGIN:-60} ))
	if grep -q '^[0-9:]* done' "$d/sleep256/log.txt" 2> /dev/null && [ -s "$d/sleep256/end-stats.txt" ]; then
		echo "pull complete: phone log has its done line ($(grep -m1 '^[0-9:]* done' "$d/sleep256/log.txt" | cut -d' ' -f1) phone clock)"
	else
		echo "pull incomplete (no done line or end-stats in $d/sleep256): polling $tg until the phone log says done, up to phone boottime $dl (bring-up timer ${tmo:-?} s - ${FINISH_MARGIN:-60} s)"
		rc=4
		while :; do
			n=$((n + 1))
			out=$(timeout -k 5 20 adb -s "$tg" shell "$phone_now; grep '^[0-9:]* done' /data/local/tmp/sleep256/log.txt" < /dev/null 2> /dev/null | tr -d '\r'); hd=$(date +%s)
			bt=$(kv "$out" boottime); pdt=$(kv "$out" date)
			if echo "$out" | grep -q '^[0-9:]* done'; then
				echo "poll $n: done line at phone boottime ${bt:-?}: $(echo "$out" | grep -m1 '^[0-9:]* done')"
				timeout -k 2 120 adb -s "$tg" pull /data/local/tmp/sleep256 "$d" > /dev/null 2>&1 || echo "re-pull from $tg failed"
				[ -s "$d/sleep256/end-stats.txt" ] && rc=0 || echo "re-pull has no end-stats.txt"
				break
			fi
			case $bt in
			''|*[!0-9]*) [ -n "$hend" ] || hend=$(( hd + ${FINISH_MAX:-1200} )) ;;   # unreachable: host-side bound
			*) hend=$(( hd + dl - bt ))
			   echo "poll $n: phone boottime $bt, date ${pdt:-?} (phone - host = $(( ${pdt:-$hd} - hd )) s), no done line yet" ;;
			esac
			if [ "${bt:-0}" -ge "$dl" ] 2> /dev/null || [ "$hd" -ge "$hend" ]; then
				echo "gave up: no done line by the deadline (phone boottime ${bt:-unreachable}, limit $dl); the bring-up timer returns the phone, the phone script's lines are in pstore (sleep256:)"
				break
			fi
			sleep "${FINISH_POLL:-30}"
		done
	fi
	out=$(timeout -k 5 20 adb -s "$tg" shell "echo sleep256 > /sys/power/wake_unlock; echo \"wake_lock \$(cat /sys/power/wake_lock)\"; $phone_now" < /dev/null 2> /dev/null | tr -d '\r'); hd=$(date +%s)
	wl=$(echo "$out" | sed -n 's/^wake_lock *//p' | head -1); pdt=$(kv "$out" date)
	case " $wl " in *" sleep256 "*) echo "WARN: sleep256 still held after the release ('$wl')" ;;
	*) if echo "$out" | grep -q '^wake_lock'; then echo "sleep256 released (wake_lock now '$wl')"; else echo "WARN: could not release sleep256 ($tg unreachable)"; fi ;; esac
	[ -z "$pdt" ] || echo "phone clock at end: date $pdt, host $hd, phone - host = $((pdt - hd)) s" | tee -a "$pd/clock.txt"
	# adbwifi: did doha-adbwifi let go during the window (it must, or the window is awake)?
	sb=$(awk 'NR == 1 { print $2 }' "$d/sleep256/start-stats.txt" 2> /dev/null)
	x=$(awk -v s="${sb:-0}" '/doha-adbwifi: no session for/ { t = $0; sub(/^\[ */, "", t); t += 0; if (t >= s) { printf "%d", t; exit } }' "$d/sleep256/dmesg.txt" 2> /dev/null)
	if [ -f "$d/sleep256/dmesg.txt" ]; then
		if [ -n "$x" ]; then echo "adbwifi released at boottime $x s, $(( x - ${sb:-0} )) s into the window (dmesg)"
		else echo "WARN: no 'doha-adbwifi: no session' line after the window start (boottime ${sb:-?}) in the pulled dmesg: adbwifi may have been held through the window"; fi
	fi
	return $rc
}

selftest() {
	local t; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0
	mkdir -p "$t/bin" "$t/logs"
	cat > "$t/bin/adb" <<'FAKE'
#!/bin/bash
# fake adb: lists the test unit; `shell` returns the next fixture ($FAKE_DIR/snap.N, last one repeats)
echo "adb $*" >> "$FAKE_DIR/calls"
[ "$1" = devices ] && { printf 'List of devices attached\nTESTUNIT01\tdevice\n'; exit 0; }
[ "$1" = -s ] && shift 2
case $1 in
shell) case "$*" in *wake_unlock*) echo "wake_lock adbwifi"; echo "boottime 8500"; echo "date 1798049900"; exit 0 ;; esac   # finish's release: no fixture used
	n=$(cat "$FAKE_DIR/n" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$FAKE_DIR/n"
	f=$FAKE_DIR/snap.$n; [ -r "$f" ] || f=$FAKE_DIR/snap.last; cat "$f"; cat > /dev/null ;;
*) : ;;
esac
FAKE
	chmod +x "$t/bin/adb"
	cat > "$t/sleep-check" <<'FAKE'
#!/bin/bash
echo "sleep-check $*" >> "$FAKE_DIR/calls"
echo "hook ${SLEEP_AFTER_UNPLUG:-none}" >> "$FAKE_DIR/calls"
[ -z "${FAKE_SC_HOOKRAN:-}" ] || { mkdir -p "$DOHA_LOGS/${2%-sleep}/p1223e"; echo 192.168.190.7:5555 > "$DOHA_LOGS/${2%-sleep}/p1223e/tcp-target"; }   # as the unplug hook does
[ -z "${FAKE_SC_HANG:-}" ] || { : > "$FAKE_DIR/hanging"; sleep 30; }
# $1 = --wifi, $2 = run, $3 = minutes: write the pulled logs from the FAKE_* values
d=$DOHA_LOGS/$2/sleep256; mkdir -p "$d"
for t in start end; do
	if [ $t = start ]; then b=1000 m=1000 s=10 c=3800000 p=95 v=4100000 w=100 vm=0
	else b=$((1000 + 6374)) m=$((1000 + 94)) s=$((10 + FAKE_SUSP)) c=3795000 p=$FAKE_CAP v=4090000 w=1400 vm=$FAKE_VMIN; [ -n "$FAKE_MONO" ] && m=$((1000 + FAKE_MONO)); [ -n "${FAKE_EMPTY_MONO:-}" ] && m=; fi
	printf 'boottime %s monotonic %s date 0\nsuccess %s\nfail 0\n' $b "$m" $s > $d/$t-stats.txt
	g=$d/${t}gauge.txt; [ -z "${FAKE_OLDGAUGE:-}" ] || g=$d/$t-gauge.txt   # the phone script writes startgauge.txt (R1, #232); FAKE_OLDGAUGE: the old name
	echo "charge_counter=$c capacity=$p voltage_now=$v boottime=$b monotonic=$m" > $g
	printf 'a active=1 event=1 wakeup=1 total_ms=%s\nsmb5 active=2 event=1 wakeup=1 total_ms=%s\n' $w $((w / 2)) > $d/$t-wakeup.txt
	printf '/sys/kernel/debug/qcom_stats/vlow:%s\n/sys/kernel/debug/qcom_stats/aosd:%s\n' $vm $((FAKE_VMIN + 3)) > $d/$t-qcom_stats.txt
done
printf '17:35:31 start (wifi)\n19:16:20 done, holding wake lock sleep256 until the host releases it\n' > $d/log.txt
exit ${FAKE_SC_RC:-0}
FAKE
	chmod +x "$t/sleep-check"
	# fixture snapshot: mksnap file keep wake sys [omit]; omit = "patches" drops 0180 and 0183
	mksnap() {
		{ echo "== time"; echo "boottime 500"
		  echo "== cmdline"; [ "${7:-}" = none ] || echo "timeout ${7:-14400}"
		  echo "== params"
		  echo "pm8916_wdt/parameters/keep_in_suspend=$2"
		  if [ "${5:-}" = patches ]; then echo "irq_qcom_mpm/parameters/wake_limit_s=MISSING"; else echo "irq_qcom_mpm/parameters/wake_limit_s=$3"; fi
		  echo "cpuidle_psci_domain/parameters/system_sleep=$4"
		  echo "== watchdogs"; echo "watchdog0 identity=Qualcomm APSS state=active timeout=30"; echo "watchdog1 identity=pm8916_wdt state=inactive timeout=60"
		  echo "== mpm"; [ "${FAKE_MPM:-}" = unrouted ] || echo "desc irq=12 hwirq=86 actions="
		  echo "mpm_descs $([ "${FAKE_MPM:-}" = unrouted ] && echo 0 || echo 1)"; echo "proc 10:  5  0  GICv3 229 Edge      qcom_mpm"
		  echo "bound /sys/bus/platform/drivers/qcom_mpm/remoteproc:interrupt-controller"
		  echo "== dt"; echo "node 1 power-domain-system"; [ "${5:-}" = patches ] || echo "node 1 domain-sleep"
		  echo "== genpd"; echo "domain status"; echo "power-domain-system on"
		  echo "== cpuidle"; echo "cpu0 state0 name=WFI usage=${6:-100} rejected=0 time=10"; echo "cpu0 state1 name=cpu-sleep usage=${6:-100} rejected=0 time=20"
		  echo "== usb"; echo "udc ${FAKE_UDC:-configured}"; echo "wake_lock ${FAKE_WL:-}"
		  echo "== dmesg"; echo "[ 5.0] pm8916_wdt: registered"
		} > "$1"
	}
	runit() { # tag, expects calls log reset; args after: extra env
		: > "$t/calls"; rm -f "$t/n"
		( export FAKE_DIR=$t PATH="$t/bin:$PATH" DOHA_LOGS="$t/logs" SLEEP_CHECK="$t/sleep-check" DOHA_ADB=; shift_args=1
		  "$SELF" "$@" ) 2>&1
	}
	chk() { grep -c "$1" "$t/out"; }
	local rc
	# pass
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0 x 160
	export FAKE_SUSP=25 FAKE_CAP=95 FAKE_VMIN=0
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" "$SELF" run c1 105 > "$t/out" 2>&1; rc=$?
	doha_expect pass_rc "$rc" 0
	doha_expect pass_preflight_ok "$(chk 'preflight OK')" 1
	doha_expect pass_sleepcheck_called "$(grep -c 'sleep-check --wifi c1-sleep 105' "$t/calls")" 1
	doha_expect pass_verdict "$(chk 'VERDICT: PASS')" 1
	doha_expect pass_gauge_read "$(chk 'battery: capacity 95 -> 95 %')" 1   # startgauge.txt (R1, #232)
	doha_expect pass_asleep_99 "$(chk 'PASS asleep 98')" 1
	doha_expect pass_cpuidle_delta "$(chk 'cpu0 state1 name=cpu-sleep: usage +60')" 1
	doha_expect pass_wakeup_top "$(chk '^ .* smb5\|^ .* a$')" 2
	doha_expect no_rtc_write "$(grep -c 'wakealarm\|rtc0\|reboot' "$t/calls")" 0
	doha_expect pass_hook_set "$(grep -c '^hook .*p1223e-check.sh unplugged c1$' "$t/calls")" 1
	doha_expect pass_finish_complete "$(chk 'pull complete: phone log has its done line (19:16:20')" 1
	doha_expect pass_finish_released "$(chk "sleep256 released (wake_lock now 'adbwifi')")" 1
	# 781a: sleep-check exit 2 (another phone answered) skips finish: no poll, pull or wake_unlock
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0 x 160; : > "$t/calls"; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_SC_RC=2 "$SELF" run c6 105 > "$t/out" 2>&1; rc=$?
	doha_expect run_sc2_skips_finish "$(chk 'finish skipped')" 1
	doha_expect run_sc2_no_finish_output "$(chk 'pull complete\|polling\|sleep256 released')" 0
	doha_expect run_sc2_no_unlock "$(grep -c 'wake_unlock' "$t/calls")" 0
	# 783a: sleep-check exit 4 (timer deadline too close, run not started): NOT RUN, no finish
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0 x 160; : > "$t/calls"; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_SC_RC=4 "$SELF" run c7 105 > "$t/out" 2>&1; rc=$?
	doha_expect run_sc4_rc "$rc" 4
	doha_expect run_sc4_not_run "$(chk 'VERDICT: NOT RUN')" 1
	doha_expect run_sc4_no_finish "$(chk 'pull complete\|polling\|sleep256 released')" 0
	# 783a: an empty monotonic in the stats is INCONCLUSIVE, never 100 % asleep
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0 x 160; : > "$t/calls"; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_EMPTY_MONO=1 "$SELF" run c8 105 > "$t/out" 2>&1; rc=$?
	doha_expect empty_mono_rc "$rc" 3
	doha_expect empty_mono_inconclusive "$(chk 'VERDICT: INCONCLUSIVE')" 1
	doha_expect empty_mono_no_pass "$(chk 'PASS asleep\|VERDICT: PASS')" 0
	# R1 (#232): the phone writes startgauge.txt, not start-gauge.txt: the verdict must read it (it said NO DATA); old names still read
	doha_expect gauge_new_name_files "$(ls "$t/logs/c8-sleep/sleep256" 2> /dev/null | grep -c '^startgauge.txt$\|^endgauge.txt$')" 2
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0 x 160; : > "$t/calls"; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_OLDGAUGE=1 "$SELF" run c9 105 > "$t/out" 2>&1; rc=$?
	doha_expect gauge_old_name_rc "$rc" 0
	doha_expect gauge_old_name_read "$(chk 'battery: capacity 95 -> 95 %')" 1
	doha_expect gauge_old_name_no_nodata "$(chk 'NO DATA')" 0
	rm -f "$t/logs/c9-sleep/sleep256/startgauge.txt" "$t/logs/c9-sleep/sleep256/start-gauge.txt"
	( export DOHA_LOGS="$t/logs"; "$SELF" verdict c9 ) > "$t/out" 2>&1; rc=$?
	doha_expect gauge_missing_nodata "$rc:$(chk 'VERDICT: NO DATA')" "2:1"
	# #302/941: phone state on every exit of a cable-out run (TCP target set: the `ready` lock is ours)
	run941() { # name rc-env... ; env passed through
		mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0 x 160; : > "$t/calls"; rm -f "$t/n" "$t/hanging"; rm -rf "$t/logs/$1"
		DOHA_ADB=192.168.190.7:5555 DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" "$SELF" run "$@" > "$t/out" 2>&1; rc=$?
	}
	FAKE_SC_RC=4 run941 u1 105
	doha_expect run_early_unlock_rc "$rc" 4
	doha_expect run_early_unlock "$(grep -c 'p1223e-ready > /sys/power/wake_unlock' "$t/calls")" 1
	doha_expect run_early_unlock_said "$(chk 'released over 192.168.190.7:5555 (run ended before the unplug)')" 1
	FAKE_SC_RC=0 FAKE_SC_HOOKRAN=1 run941 u2 105
	doha_expect run_after_hook_no_unlock "$(grep -c 'p1223e-ready > /sys/power/wake_unlock' "$t/calls")" 0
	# killed while sleep-check waits for the unplug (before the hook ran): the lock is released
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0 x 160; : > "$t/calls"; rm -f "$t/n" "$t/hanging"; rm -rf "$t/logs/u3"
	( export DOHA_ADB=192.168.190.7:5555 DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_SC_HANG=1
	  exec setsid "$SELF" run u3 105 > "$t/out" 2>&1 ) &
	local kp=$! kw=0; while [ ! -e "$t/hanging" ] && [ $kw -lt 100 ]; do sleep 0.1; kw=$((kw + 1)); done
	pkill -TERM -s "$kp" 2> /dev/null || kill -TERM "$kp" 2> /dev/null; wait "$kp" 2> /dev/null; rc=$?
	doha_expect run_term_rc "$rc" 143
	doha_expect run_term_unlock "$(grep -c 'p1223e-ready > /sys/power/wake_unlock' "$t/calls")" 1
	# kill only the script pid (not the session): the foreground-child delay must not return
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0 x 160; : > "$t/calls"; rm -f "$t/n" "$t/hanging"; rm -rf "$t/logs/u4"
	( export DOHA_ADB=192.168.190.7:5555 DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_SC_HANG=1
	  exec "$SELF" run u4 105 > "$t/out" 2>&1 ) &
	kp=$!; kw=0; while [ ! -e "$t/hanging" ] && [ $kw -lt 100 ]; do sleep 0.1; kw=$((kw + 1)); done
	ks=$SECONDS; kill -TERM "$kp"; wait "$kp" 2> /dev/null; rc=$?
	doha_expect run_pidterm_rc "$rc" 143
	doha_expect run_pidterm_prompt "$([ $((SECONDS - ks)) -le 5 ] && echo 1 || echo 0)" 1
	doha_expect run_pidterm_unlock "$(grep -c 'p1223e-ready > /sys/power/wake_unlock' "$t/calls")" 1
	pkill -f "$t/sleep-check" 2> /dev/null; pkill -P 1 -f "sleep 30" 2> /dev/null
	# missing patches
	mksnap "$t/snap.1" 0 0 0 patches; rm -f "$t/snap.2"; cp "$t/snap.1" "$t/snap.last"
	: > "$t/calls"; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" "$SELF" run c2 > "$t/out" 2>&1; rc=$?
	doha_expect missing_rc "$rc" 2
	doha_expect missing_0180 "$(chk 'MISSING 0180')" 1
	doha_expect missing_0183 "$(chk 'MISSING 0183')" 1
	doha_expect missing_ok_0178 "$(chk 'ok      0178')" 1
	doha_expect missing_no_sleepcheck "$(grep -c sleep-check "$t/calls")" 0
	# MPM bound but nothing on its chip (p1223e2-1 had the old marker refuse a good image)
	FAKE_MPM=unrouted mksnap "$t/snap.last" 0 0 0; rm -f "$t/snap.1" "$t/snap.2" "$t/n"; : > "$t/calls"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" "$SELF" preflight c2b > "$t/out" 2>&1; rc=$?
	doha_expect mpm_unrouted_rc "$rc" 2
	doha_expect mpm_unrouted_0179 "$(chk 'MISSING 0179')" 1
	# wake locks: warn on any but sleep256, never refuse
	for wl in "" sleep256 "sleep256 PowerManagerService.WakeLocks" "p1223e-ready" "doha_bringup sleep256"; do
		FAKE_WL=$wl mksnap "$t/snap.last" 0 0 0; : > "$t/calls"; rm -f "$t/snap.1" "$t/snap.2" "$t/n"
		DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" "$SELF" preflight wl > "$t/out" 2>&1; rc=$?
		doha_expect "wl_rc_$wl" "$rc" 0
		doha_expect "wl_warn_$wl" "$(chk 'WARN: wake lock')" "$([ -z "${wl%sleep256}" ] && echo 0 || echo 1)"
	done
	doha_expect wl_warn_names "$(chk 'held: doha_bringup (')" 1   # sleep256 itself is not named
	# keep_in_suspend != 0
	mksnap "$t/snap.last" 60 0 0; rm -f "$t/snap.1" "$t/snap.2"; : > "$t/calls"; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" "$SELF" run c3 > "$t/out" 2>&1; rc=$?
	doha_expect keep_rc "$rc" 2
	doha_expect keep_refused "$(chk 'REFUSED: keep_in_suspend=60')" 1
	doha_expect keep_no_sleepcheck "$(grep -c sleep-check "$t/calls")" 0
	mksnap "$t/snap.last" 0 60 0; : > "$t/calls"; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" "$SELF" preflight c3b > "$t/out" 2>&1; rc=$?
	doha_expect wake_limit_rc "$rc" 2
	doha_expect wake_limit_refused "$(chk 'REFUSED: wake_limit_s=60')" 1
	# bring-up timer vs the planned run: 7800 s is short for 120 minutes, 8400 s is enough
	mksnap "$t/snap.1" 0 0 0 x 100 7800; rm -f "$t/snap.2" "$t/snap.last" "$t/n"; : > "$t/calls"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" "$SELF" run t1 120 > "$t/out" 2>&1; rc=$?
	doha_expect timer7800_120_rc "$rc" 2
	doha_expect timer7800_120_refused "$(chk 'REFUSED: bring-up timer 7800 s < 8400 s')" 1
	doha_expect timer7800_120_no_sleepcheck "$(grep -c sleep-check "$t/calls")" 0
	: > "$t/calls"; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" "$SELF" run t2 105 > "$t/out" 2>&1; rc=$?
	doha_expect timer7800_105_rc "$rc" 0
	mksnap "$t/snap.1" 0 0 0 x 100 8400; mksnap "$t/snap.2" 0 0 0 x 160 8400; : > "$t/calls"; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" "$SELF" run t3 120 > "$t/out" 2>&1; rc=$?
	doha_expect timer8400_120_rc "$rc" 0
	doha_expect timer8400_120_ok "$(chk 'bring-up timer 8400 s >= 8400 s')" 1
	doha_expect timer8400_120_sleepcheck "$(grep -c 'sleep-check --wifi t3-sleep 120' "$t/calls")" 1
	mksnap "$t/snap.1" 0 0 0 x 100 none; rm -f "$t/snap.2" "$t/n"; : > "$t/calls"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" "$SELF" run t4 105 > "$t/out" 2>&1; rc=$?
	doha_expect notimer_rc "$rc" 2
	doha_expect notimer_refused "$(chk 'REFUSED: no androidboot.doha.timeout')" 1
	# fail: asleep 60 % (monotonic advanced by 2550 s), vlow moved
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0; rm -f "$t/snap.last" "$t/n"; : > "$t/calls"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_MONO=2550 FAKE_CAP=90 FAKE_VMIN=2 "$SELF" run c4 > "$t/out" 2>&1; rc=$?
	doha_expect fail_rc "$rc" 1
	doha_expect fail_asleep "$(chk 'FAIL asleep 60')" 1
	doha_expect fail_capacity "$(chk 'FAIL capacity fell 5')" 1
	doha_expect fail_vlow "$(chk 'FAIL vlow/vmin changed')" 1
	doha_expect fail_verdict "$(chk 'VERDICT: FAIL')" 1
	# no suspend at all
	rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_SUSP=0 FAKE_CAP=95 FAKE_VMIN=0 "$SELF" run c5 > "$t/out" 2>&1; rc=$?
	doha_expect nosuspend_rc "$rc" 1
	doha_expect nosuspend_msg "$(chk 'FAIL no suspend happened')" 1
	# cable-aware sleep verdict (#232 R1 p1227-r1: 120 suspends in 6313 s, 94.7 % asleep, cable in)
	r1v() { # tag mode suspends window asleep_s
		local d=$t/logs/$1-sleep/sleep256; mkdir -p "$d" "$t/logs/$1/p1223e"; echo "$2" > "$t/logs/$1/p1223e/mode"
		printf 'boottime 1000 monotonic 1000 date 0\nsuccess 10\nfail 0\n' > "$d/start-stats.txt"
		printf 'boottime %s monotonic %s date 0\nsuccess %s\nfail 0\n' $((1000 + $4)) $((1000 + $4 - $5)) $((10 + $3)) > "$d/end-stats.txt"
		echo "charge_counter=3800000 capacity=100 voltage_now=4100000" > "$d/startgauge.txt"; cp "$d/startgauge.txt" "$d/endgauge.txt"
		: > "$d/start-qcom_stats.txt"; : > "$d/end-qcom_stats.txt"
		( export DOHA_LOGS="$t/logs"; "$SELF" verdict "$1" ) > "$t/out" 2>&1
	}
	r1v rv1 cable-in 120 6313 5978
	doha_expect r1_cablein_suspends "$(chk 'PASS 120 suspends (cable in')" 1
	doha_expect r1_cablein_asleep "$(chk 'PASS asleep 94.7')" 1
	doha_expect r1_cablein_nofail "$(chk 'FAIL asleep\|FAIL .* suspends')" 0
	r1v rv2 cable-out 120 6313 5978
	doha_expect r1_cableout_no_suspend_pass "$(chk 'PASS 120 suspends')" 0
	doha_expect r1_cableout_warn "$(chk 'WARN 120 suspends')" 1
	doha_expect r1_cableout_no_asleep_pass "$(chk 'PASS asleep')" 0
	r1v rv3 cable-in 5 6000 5900
	doha_expect r1_cablein_5_fail "$(chk 'FAIL 5 suspends, cable in expects window/60 = 100')" 1
	doha_expect r1_cablein_5_verdict "$(chk 'VERDICT: FAIL')" 1
	r1v rv4 cable-in 100 6000 5300
	doha_expect r1_cablein_88_fail "$(chk 'FAIL asleep 88')" 1
	# cable out, the real numbers: p1222c-sleep 25 in 6374 s (99 %), p334b-bt-on 26 in 6370 s (#232 backlog 996)
	r1v rv5 cable-out 25 6374 6280
	doha_expect r1_p1222c_pass "$(chk 'PASS 25 suspends (expected 26 = 11 health HAL every 600 s + 15 Android alarms)')" 1
	doha_expect r1_p1222c_asleep "$(chk 'PASS asleep 98.5')" 1
	doha_expect r1_p1222c_nowarn "$(chk 'WARN\|FAIL')" 0
	r1v rv6 cable-out 26 6370 6275
	doha_expect r1_p334b_pass "$(chk 'PASS 26 suspends')" 1
	# the old bar (25 scaled, WARN only above 2x = 50) let 40 through; the sum 26 x 1.5 = 38 does not
	r1v rv7 cable-out 40 6374 6200
	doha_expect r1_cableout_40_warn "$(chk 'WARN 40 suspends, expected 26 = 11 health HAL')" 1
	# the HAL part scales with the window: 3 h has 18 chores, so about 18 + 25 = 43 are fine and 6 (no chores, no alarms) is not
	r1v rv8 cable-out 44 10800 10700
	doha_expect r1_cableout_3h_pass "$(chk 'PASS 44 suspends (expected 43 = 18 health HAL')" 1
	r1v rv9 cable-out 12 6374 6300
	doha_expect r1_cableout_12_pass "$(chk 'PASS 12 suspends')" 1
	r1v rv10 cable-out 8 6374 6300
	doha_expect r1_cableout_8_warn "$(chk 'WARN 8 suspends, expected 26')" 1
	# ---- --cable-in (R1, #232): cable in, soft_connect disconnect through sleep-check --cable-in ----
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0 x 160; : > "$t/calls"; rm -f "$t/n" "$t/snap.last"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_SUSP=106 FAKE_CAP=100 FAKE_VMIN=0 "$SELF" run ci1 105 --cable-in > "$t/out" 2>&1; rc=$?
	doha_expect ci_pass_rc "$rc" 0
	doha_expect ci_calls_cable_in "$(grep -c '^sleep-check --cable-in ci1-sleep 105$' "$t/calls")" 1
	doha_expect ci_no_wifi_no_hook "$(grep -c -e '--wifi\|^hook .*unplugged' "$t/calls")" 0
	doha_expect ci_hook_none "$(grep -c '^hook none$' "$t/calls")" 1
	doha_expect ci_no_rtc_write "$(grep -c 'wakealarm\|rtc0\|reboot' "$t/calls")" 0
	doha_expect ci_mode_file "$(cat "$t/logs/ci1/p1223e/mode")" cable-in
	doha_expect ci_verdict_pass "$(chk 'VERDICT: PASS')" 1
	doha_expect ci_header "$(chk 'p1223e R1 ci1 (cable in')" 1
	doha_expect ci_asleep "$(chk 'PASS asleep 98')" 1
	doha_expect ci_drain_not_measured "$(chk 'drain: not measured (charger attached')" 1
	doha_expect ci_no_capacity_check "$(chk 'PASS capacity delta\|FAIL capacity fell\|WARN capacity rose')" 0
	doha_expect ci_params_zero "$(chk 'PASS .* still 0 after the run')" 3
	doha_expect ci_snapshots "$(chk '^PMIC watchdog (post)\|^MPM (post)\|^usb (post): udc configured')" 3
	doha_expect ci_verdict_file "$(grep -c 'drain: not measured' "$t/logs/ci1/p1223e/verdict.txt")" 1
	# verdict <tag> alone repeats the cable-in mode from the logs
	DOHA_LOGS="$t/logs" "$SELF" verdict ci1 > "$t/out" 2>&1; rc=$?
	doha_expect ci_verdict_again "$(chk 'drain: not measured')" 1
	# cable-in fails like the cable-out run: asleep 60 %, vlow moved, a suspend count of 0
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_MONO=2550 FAKE_CAP=100 FAKE_VMIN=2 "$SELF" run ci2 105 --cable-in > "$t/out" 2>&1; rc=$?
	doha_expect ci_fail_rc "$rc" 1
	doha_expect ci_fail_asleep "$(chk 'FAIL asleep 60')" 1
	doha_expect ci_fail_vlow "$(chk 'FAIL vlow/vmin changed')" 1
	rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_SUSP=0 FAKE_CAP=100 FAKE_VMIN=0 "$SELF" run ci3 105 --cable-in > "$t/out" 2>&1; rc=$?
	doha_expect ci_nosuspend_rc "$rc" 1
	doha_expect ci_nosuspend_msg "$(chk 'FAIL no suspend happened')" 1
	# a parameter set during the run is a FAIL
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 60 0 0; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" FAKE_SUSP=106 FAKE_CAP=100 FAKE_VMIN=0 "$SELF" run ci4 105 --cable-in > "$t/out" 2>&1; rc=$?
	doha_expect ci_param_rc "$rc" 1
	doha_expect ci_param_fail "$(chk 'FAIL keep_in_suspend=60 after the run')" 1
	# refusals: DOHA_ADB set, a stale p1223e-ready lock, timer too short, sleep-check never called
	mksnap "$t/snap.1" 0 0 0; mksnap "$t/snap.2" 0 0 0; rm -f "$t/n"; : > "$t/calls"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" DOHA_ADB=10.0.0.1:5555 "$SELF" run ci5 105 --cable-in > "$t/out" 2>&1; rc=$?
	doha_expect ci_adb_rc "$rc" 2
	doha_expect ci_adb_refused "$(chk 'REFUSED: --cable-in drives the phone over USB')" 1
	FAKE_WL=p1223e-ready mksnap "$t/snap.1" 0 0 0; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" "$SELF" run ci6 105 --cable-in > "$t/out" 2>&1; rc=$?
	doha_expect ci_lock_rc "$rc" 2
	doha_expect ci_lock_refused "$(chk 'REFUSED: wake lock p1223e-ready is held')" 1
	mksnap "$t/snap.1" 0 0 0 x 100 7800; rm -f "$t/n"
	DOHA_LOGS="$t/logs" FAKE_DIR=$t PATH="$t/bin:$PATH" SLEEP_CHECK="$t/sleep-check" "$SELF" run ci7 120 --cable-in > "$t/out" 2>&1; rc=$?
	doha_expect ci_timer_rc "$rc" 2
	doha_expect ci_timer_refused "$(chk 'REFUSED: bring-up timer 7800 s < 8400 s')" 1
	doha_expect ci_none_started "$(grep -c '^sleep-check' "$t/calls")" 0
	# --cable-in only with run
	DOHA_LOGS="$t/logs" "$SELF" ready ci8 --cable-in > "$t/out" 2>&1; rc=$?
	doha_expect ci_only_run_rc "$rc" 2
	# the cable-out run is unchanged and records its mode
	doha_expect wifi_mode_file "$(cat "$t/logs/c1/p1223e/mode")" cable-out
	# ---- unplugged / finish (#232 p1223e2-r1): wake locks after the unplug, end by the phone ----
	mkdir -p "$t/ubin"
	cat > "$t/ubin/adb" <<'FAKE'
#!/bin/bash
# fake adb over TCP: FAKE_STUCK=1 keeps p1223e-ready held; poll N answers the done line from FAKE_DONE_AT on
echo "adb $*" >> "$FAKE_DIR/calls"
[ "$1" = -s ] && shift 2
case $1 in
pull) d=$3/sleep256; mkdir -p "$d"; printf '17:35:31 start\n19:16:20 done, holding\n' > $d/log.txt
	echo "boottime 8419 monotonic 8419 date 1798049774" > $d/end-stats.txt; echo "boottime 2367 monotonic 2367 date 1" > $d/start-stats.txt
	printf '[ 2428.4] doha-adbwifi: no session for 60 s, released\n' > $d/dmesg.txt; exit 0 ;;
shell) [ "${FAKE_DOWN:-0}" = 1 ] && exit 1 ;;
*) exit 0 ;;
esac
case "$*" in
*"getprop ro.serialno"*) echo "${FAKE_SER:-TESTUNIT01}" ;;
*"echo sleep256 > /sys/power/wake_unlock; echo"*) echo "wake_lock adbwifi"; echo "boottime 8500"; echo "date $(( $(date +%s) + FAKE_OFF ))" ;;
*wake_unlock*) echo "$*" >> "$FAKE_DIR/unlocks" ;;
*"cat /sys/power/wake_lock"*) if [ "${FAKE_STUCK:-0}" = 1 ]; then echo "wake_lock adbwifi p1223e-ready"; else echo "wake_lock adbwifi ${FAKE_OTHER:-}"; fi
	echo "boottime 2360"; echo "date $(( $(date +%s) + FAKE_OFF ))" ;;
*sleep256/log.txt*) n=$(cat "$FAKE_DIR/pn" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$FAKE_DIR/pn"
	echo "boottime $(( 8000 + n * ${FAKE_STEP:-100} ))"; echo "date $(( $(date +%s) + FAKE_OFF ))"
	[ $n -ge "${FAKE_DONE_AT:-1}" ] && echo "19:16:20 done, holding wake lock sleep256" ;;
esac
FAKE
	chmod +x "$t/ubin/adb"
	upl() { : > "$t/calls"; rm -f "$t/unlocks" "$t/pn"; DOHA_LOGS="$t/logs" FAKE_DIR=$t FAKE_OFF=${FAKE_OFF:-0} PATH="$t/ubin:$PATH" "$SELF" "$@" > "$t/out" 2>&1; rc=$?; }
	FAKE_OFF=-9724 upl unplugged u1 192.168.190.7:5555
	doha_expect unplug_rc "$rc" 0
	doha_expect unplug_released "$(grep -c 'p1223e-ready > /sys/power/wake_unlock' "$t/unlocks")" 1
	doha_expect unplug_verified "$(chk "released p1223e-ready (taken by ready), /sys/power/wake_lock now 'adbwifi'")" 1
	doha_expect unplug_guarded "$(grep -c 'getprop ro.serialno' "$t/calls")" 1
	doha_expect unplug_target_saved "$(cat "$t/logs/u1/p1223e/tcp-target")" 192.168.190.7:5555
	doha_expect unplug_clock_offset "$(grep -cE 'phone - host = -972[45] s' "$t/logs/u1/p1223e/clock.txt")" 1
	FAKE_STUCK=1 upl unplugged u2 192.168.190.7:5555
	doha_expect unplug_stuck_rc "$rc" 3
	doha_expect unplug_stuck_abort "$(chk '^ABORT: wake lock(s) of ours still held after the release: p1223e-ready .*run NOT started')" 1
	FAKE_OTHER=foo upl unplugged u3 192.168.190.7:5555
	doha_expect unplug_other_warn "$(chk '^WARN: other wake locks held: foo')" 1
	doha_expect unplug_other_rc "$rc" 0
	upl unplugged u4 TESTUNIT01
	doha_expect unplug_needs_tcp "$rc" 2
	# finish: the pull had no done line (p1223e2-r1); done appears on poll 3, the timer is far off
	mkdir -p "$t/logs/f1/p1223e" "$t/logs/f1-sleep/sleep256"; mksnap "$t/logs/f1/p1223e/pre-snap.txt" 0 0 0 x 100 9000
	echo 192.168.190.7:5555 > "$t/logs/f1/p1223e/tcp-target"; echo "17:35:31 start" > "$t/logs/f1-sleep/sleep256/log.txt"
	FAKE_DONE_AT=3 FAKE_STEP=10 FINISH_POLL=0 upl finish f1
	doha_expect finish_rc "$rc" 0
	doha_expect finish_polls "$(cat "$t/pn")" 3
	doha_expect finish_done_seen "$(chk '^poll 3: done line at phone boottime 8030')" 1
	doha_expect finish_repulled "$(grep -c 'pull /data/local/tmp/sleep256' "$t/calls")" 1
	doha_expect finish_released "$(chk "sleep256 released (wake_lock now 'adbwifi')")" 1
	doha_expect finish_adbwifi "$(chk 'adbwifi released at boottime 2428 s, 61 s into the window')" 1
	doha_expect finish_target "$(grep -c '^adb -s 192.168.190.7:5555 shell' "$t/calls")" 8
	# never done: gives up once phone boottime passes the bring-up timer (9000 - 60 s), no re-pull
	rm -rf "$t/logs/f1-sleep/sleep256"; mkdir -p "$t/logs/f1-sleep/sleep256"; echo "17:35:31 start" > "$t/logs/f1-sleep/sleep256/log.txt"
	FAKE_DONE_AT=99 FAKE_STEP=300 FINISH_POLL=0 upl finish f1
	doha_expect finish_deadline_rc "$rc" 4
	doha_expect finish_deadline_polls "$(cat "$t/pn")" 4
	doha_expect finish_deadline_msg "$(chk '^gave up: no done line by the deadline (phone boottime 9200, limit 8940)')" 1
	doha_expect finish_deadline_no_pull "$(grep -c ' pull ' "$t/calls")" 0
	doha_expect finish_deadline_released "$(chk 'sleep256 released')" 1
	# 781a: finish connects first (standalone finish after the TCP session dropped), retried
	rm -rf "$t/logs/f1-sleep/sleep256"; mkdir -p "$t/logs/f1-sleep/sleep256"; echo "17:35:31 start" > "$t/logs/f1-sleep/sleep256/log.txt"
	FAKE_DONE_AT=1 FINISH_POLL=0 upl finish f1
	doha_expect finish_connects_first "$(grep -m1 -E '^adb (-s [^ ]+ shell|connect)' "$t/calls" | grep -c '^adb connect 192.168.190.7:5555')" 1
	# another phone at the IP: finish refuses before any poll, pull or wake_unlock
	rm -rf "$t/logs/f1-sleep/sleep256"; mkdir -p "$t/logs/f1-sleep/sleep256"; echo "17:35:31 start" > "$t/logs/f1-sleep/sleep256/log.txt"
	FAKE_SER=ZY999OTHER FAKE_DONE_AT=1 FINISH_POLL=0 upl finish f1
	doha_expect finish_wrong_phone_rc "$rc" 2
	doha_expect finish_wrong_phone_nowrite "$(grep -cE 'wake_unlock| pull |sleep256/log.txt' "$t/calls")" 0
	# phone never answers: bounded connect retries, then refuses (no FINISH_MAX wait)
	FAKE_DOWN=1 FINISH_CONNECT_WAIT=0 FINISH_POLL=0 upl finish f1
	doha_expect finish_unreachable_rc "$rc" 2
	doha_expect finish_unreachable_connects "$(grep -c '^adb connect' "$t/calls")" 5
	doha_expect finish_unreachable_nowrite "$(grep -cE 'wake_unlock| pull ' "$t/calls")" 0
	# ---- ready: read-only go/no-go before the cable-out run ----
	mkdir -p "$t/rbin"
	cat > "$t/rbin/adb" <<'FAKE'
#!/bin/bash
# fake adb for `ready`: USB `shell` = $FAKE_DIR/ready.txt; TCP target answers unless FAKE_TCP=down
echo "adb $*" >> "$FAKE_DIR/calls"
[ "$1" = devices ] && { printf 'List of devices attached\nTESTUNIT01\tdevice\n'; exit 0; }
tgt=
[ "$1" = -s ] && { tgt=$2; shift 2; }
case $1 in
shell) case "$*" in
	*"> /sys/power/wake_lock"*) [ "$FAKE_TCP" = down ] || { echo "$*" >> "$FAKE_DIR/tcp-wl"; [ -z "${FAKE_RDY_HANG:-}" ] || { : > "$FAKE_DIR/hanging"; sleep 30; }; } ;;
	*"> /sys/power/wake_unlock"*) echo "$*" >> "$FAKE_DIR/tcp-unl"; rm -f "$FAKE_DIR/tcp-wl" ;;
	*"cat /sys/power/wake_lock"*) [ "$tgt" = "$FAKE_TCPSER" ] && [ -f "$FAKE_DIR/tcp-wl" ] && echo p1223e-ready ;;
	*"getprop ro.serialno"*) [ "$FAKE_TCP" = down ] && exit 1; echo TESTUNIT01 ;;
	"shell true") if [ "$FAKE_TCP" = down ]; then exit 1; fi ;;
	*) cat "$FAKE_DIR/ready.txt"; cat > /dev/null ;;
	esac ;;
*) : ;;
esac
FAKE
	chmod +x "$t/rbin/adb"
	printf '#!/bin/bash\nexit ${FAKE_PING:-0}\n' > "$t/rbin/ping"; chmod +x "$t/rbin/ping"
	mkready() { # file [capacity] [wifi] [wake_lock] [data] [timeout] [oops] [extra ps line]
		mksnap "$1" 0 0 0 x 100 "${6:-9000}"
		{ echo "== ready"; echo "uid 0"; echo "wifi ${3:-connected}"; [ "${3:-connected}" = connected ] && echo "ip 192.168.190.7"
		  echo "setsid /system/bin/setsid"; echo "wake_lock ${4:-}"; echo "capacity ${2:-80}"; echo "charge_control pmi632 on"
		  echo "data ${5:-0 0}"; echo "oops ${7:-0}"; echo "pinctrl 1"; echo "mmc1 1"; echo "version Linux version 6.x test"
		  echo "== ps"; echo "  PID  PPID ARGS"; echo "    1     0 /system/bin/init"; echo "  300     1 /apex/com.android.adbd/bin/adbd --root_seclabel=u:r:su:s0"
		  echo " 5000   300 /system/bin/sh"; echo " 5001  5000 ps -A -o PID,PPID,ARGS"; echo "  400     1 /vendor/bin/init.qcom.sh"
		  [ -z "${8:-}" ] || echo " 6000   300 $8"; } >> "$1"
	}
	rdy() { # args to ready; env FAKE_TCP
		: > "$t/calls"; rm -f "$t/tcp-wl" "$t/tcp-unl"
		DOHA_LOGS="$t/logs" FAKE_DIR=$t FAKE_TCP=${FAKE_TCP:-up} FAKE_TCPSER=192.168.190.7:5555 READY_WAIT=0 PATH="$t/rbin:$PATH" "$SELF" ready "$@" > "$t/out" 2>&1; rc=$?
	}
	mkready "$t/ready.txt"; FAKE_TCP=up
	rdy r1 120
	doha_expect ready_unverified_rc "$rc" 1
	doha_expect ready_unverified_nogo "$(tail -1 "$t/out" | grep -c '^NO-GO: unverified.*logger survives USB disconnect')" 1
	doha_expect ready_unverified_no_go_line "$(chk '^GO')" 0
	doha_expect ready_wl_tcp_taken "$(grep -c 'p1223e-ready > /sys/power/wake_lock' "$t/calls")" 1
	doha_expect ready_wl_tcp_pass "$(chk 'PASS .*wake lock over TCP: p1223e-ready taken and read back over 192.168.190.7:5555')" 1
	doha_expect ready_tcp_not_disconnected "$(grep -c 'adb disconnect' "$t/calls")" 0
	doha_expect ready_release_printed "$(chk 'wake_unlock')" 1
	doha_expect ready_run_releases "$(chk 'releases it after the unplug and refuses')" 1
	doha_expect ready_nogo_unlocks "$(grep -c 'p1223e-ready > /sys/power/wake_unlock' "$t/tcp-unl")" 1
	doha_expect ready_nogo_unlocked_said "$(chk 'wake lock p1223e-ready released over 192.168.190.7:5555')" 1
	doha_expect ready_ps_ignores_own_shell "$(chk 'REFUSED tcpip')" 0
	rdy r1a 120 --accept-unverified
	doha_expect ready_caveat_rc "$rc" 3
	doha_expect ready_caveat_last "$(tail -1 "$t/out" | grep -c '^GO-WITH-CAVEATS: logger survives USB disconnect$')" 1
	doha_expect ready_go_keeps_lock "$(test -e "$t/tcp-unl" && echo released || echo held)" held
	mkready "$t/ready.txt" 80 connected "" "0 0" 9000 0 "/system/bin/sh /data/local/tmp/sleep256.sh"
	rdy r1b 120
	doha_expect ready_logger_rc "$rc" 1
	doha_expect ready_logger_refused "$(chk 'FAIL .*adb over Wi-Fi: REFUSED tcpip: .*sleep256.sh')" 1
	doha_expect ready_logger_no_tcpip "$(grep -c 'tcpip' "$t/calls")" 0
	doha_expect ready_logger_no_wl "$(test -e "$t/tcp-wl" && echo y || echo n)" n
	doha_expect ready_logger_last "$(tail -1 "$t/out" | grep -c '^NO-GO')" 1
	mkready "$t/ready.txt"
	sed -i 's/^ip 192.168.190.7$/ip 10.1.2.3/' "$t/ready.txt"
	rdy r1c 120
	doha_expect ready_subnet_rc "$rc" 1
	doha_expect ready_subnet_fail "$(chk 'FAIL .*adb over Wi-Fi: 10.1.2.3 is not in the test AP subnet')" 1
	doha_expect ready_subnet_no_tcpip "$(grep -c 'tcpip\|connect' "$t/calls")" 0
	mkready "$t/ready.txt"
	FAKE_PING=1 rdy r1d 120
	doha_expect ready_ping_fail "$(chk 'FAIL .*host cannot ping 192.168.190.7')" 1
	doha_expect ready_ping_no_tcpip "$(grep -c 'tcpip' "$t/calls")" 0
	DOHA_ADB=192.168.190.7:5555 rdy r1e 120
	doha_expect ready_dohaadb_note "$(chk 'tcpip skipped')" 1
	doha_expect ready_dohaadb_no_tcpip "$(grep -c 'tcpip' "$t/calls")" 0
	rdy r1 120
	doha_expect ready_run_line "$(chk '^DOHA_ADB=192.168.190.7:5555 p1223e-check.sh run r1 120$')" 1
	doha_expect ready_no_fail_lines "$(chk '^FAIL')" 0
	doha_expect ready_tcp_pass "$(chk 'PASS .*adb over Wi-Fi: 192.168.190.7:5555 answers')" 1
	doha_expect ready_timer_left "$(chk 'PASS .*bring-up timer left: 8500 s left of 9000 s')" 1
	doha_expect ready_logger_unverified "$(chk 'UNVERIFIED .*logger survives USB disconnect')" 1
	doha_expect ready_tcpip_called "$(grep -c 'tcpip 5555' "$t/calls")" 1
	doha_expect ready_only_reads "$(grep -v 'p1223e-ready' "$t/calls" | grep -c 'wakealarm\|/sys/power/state\|reboot\|setprop\|rtc0')" 0
	doha_expect ready_phone_script_no_writes "$(bash -c 'sed -n "/^phone_ready()/,/^}/p" "$1"; sed -n "/^phone_snap()/,/^}/p" "$1"' _ "$SELF" | grep -v '^mount -t debugfs' | grep -cE '> */sys|>/sys|wakealarm|svc |setprop|settings put|reboot')" 0
	# Wi-Fi IP parsing of the phone script against dumpsys connectivity text: the real image prints
	# `ni{WIFI CONNECTED`, older ones `type: WIFI` (the fake adb above serves a finished ready.txt, so
	# it never runs this pipeline). The fixture is the real shape with documentation addresses.
	local fx; fx=$(cd "$(dirname "$0")" && pwd)/fixtures/dumpsys-connectivity-wifi-mobile.txt
	mkdir -p "$t/dbin"
	printf '#!/bin/bash\n[ "$1" = connectivity ] && cat "$FAKE_DUMPSYS"\n' > "$t/dbin/dumpsys"; chmod +x "$t/dbin/dumpsys"
	sed -n '/^phone_ready()/,/^}/p' "$SELF" | grep 'dumpsys connectivity.*LinkAddresses' > "$t/ipline.sh"
	wip() { FAKE_DUMPSYS=$1 PATH="$t/dbin:$PATH" bash "$t/ipline.sh"; }
	doha_expect wifi_ip_real_format "$(wip "$fx")" "ip 192.0.2.7"
	grep -v 'ni{WIFI' "$fx" > "$t/mobile-only.txt"
	doha_expect wifi_ip_mobile_only "$(wip "$t/mobile-only.txt")" ""
	: > "$t/none.txt"
	doha_expect wifi_ip_absent "$(wip "$t/none.txt")" ""
	sed 's/ni{WIFI CONNECTED/ni{[type: WIFI[]] CONNECTED/; s/ni{\[type: WIFI\[\]\] /type: WIFI ni{/' "$fx" | grep -v 'MOBILE' > "$t/old.txt"
	doha_expect wifi_ip_old_format "$(wip "$t/old.txt")" "ip 192.0.2.7"
	mkready "$t/ready.txt" 80 connected; sed -i '/^ip /d' "$t/ready.txt"; rdy r1w 120
	doha_expect ready_wifi_no_ip_fail "$(chk "FAIL .*Wi-Fi: connected, wlan0 address 'none'")" 1
	rdy r1f 120 --no-tcpip
	doha_expect ready_notcpip_rc "$rc" 1
	doha_expect ready_notcpip_nocall "$(grep -c 'tcpip' "$t/calls")" 0
	doha_expect ready_log_written "$(test -s "$t/logs/r1f/p1223e/ready.txt" && echo y)" y
	# Wi-Fi down
	mkready "$t/ready.txt" 80 down
	rdy r2 120
	doha_expect ready_wifi_rc "$rc" 1
	doha_expect ready_wifi_fail "$(chk 'FAIL .*Wi-Fi: down')" 1
	doha_expect ready_wifi_nogo "$(chk '^NO-GO')" 1
	doha_expect ready_wifi_no_go_text "$(chk '^GO')" 0
	# timer short: 7800 s is short for 120 min
	mkready "$t/ready.txt" 80 connected "" "0 0" 7800
	rdy r3 120
	doha_expect ready_timer_rc "$rc" 1
	doha_expect ready_timer_fail "$(chk 'FAIL .*bring-up timer: REFUSED: bring-up timer 7800 s < 8400 s')" 1
	# plenty of timer by the rule but mostly used up (uptime 8000 of 9000 s)
	mkready "$t/ready.txt" 80 connected "" "0 0" 9000
	sed -i 's/^boottime 500$/boottime 8000/' "$t/ready.txt"
	rdy r3b 120
	doha_expect ready_timer_left_rc "$rc" 1
	doha_expect ready_timer_left_fail "$(chk 'FAIL .*bring-up timer left: 1000 s left')" 1
	# low battery, mobile data on, TCP unreachable, pinctrl oops, wake lock held
	mkready "$t/ready.txt" 45
	rdy r4 120
	doha_expect ready_battery_fail "$(chk 'FAIL .*battery: 45 % < 60 %')" 1
	mkready "$t/ready.txt" 80 connected "" "1 1"
	rdy r5 120
	doha_expect ready_data_fail "$(chk 'FAIL .*mobile data: ON')" 1
	# killed while the lock is being taken over TCP: released (the fake hangs in the wake_lock write)
	mkready "$t/ready.txt"; : > "$t/calls"; rm -f "$t/tcp-wl" "$t/tcp-unl" "$t/hanging"
	( export DOHA_LOGS="$t/logs" FAKE_DIR=$t FAKE_TCP=up FAKE_TCPSER=192.168.190.7:5555 READY_WAIT=0 PATH="$t/rbin:$PATH" FAKE_RDY_HANG=1
	  exec setsid "$SELF" ready r1sig 120 > "$t/out" 2>&1 ) &
	local kp2=$! kw2=0; while [ ! -e "$t/hanging" ] && [ $kw2 -lt 100 ]; do sleep 0.1; kw2=$((kw2 + 1)); done
	pkill -TERM -s "$kp2" 2> /dev/null || kill -TERM "$kp2" 2> /dev/null; wait "$kp2" 2> /dev/null
	sleep 1
	doha_expect ready_term_unlocks "$(grep -c 'p1223e-ready > /sys/power/wake_unlock' "$t/tcp-unl")" 1
	# early failure: tcp never answers, no lock taken, nothing to release
	mkready "$t/ready.txt"
	FAKE_TCP=down rdy r6 120
	doha_expect ready_tcp_down_no_unlock "$(test -e "$t/tcp-unl" && echo y || echo n)" n
	doha_expect ready_tcp_fail "$(chk 'FAIL .*adb over Wi-Fi: 192.168.190.7:5555 did not answer')" 1
	doha_expect ready_tcp_rc "$rc" 1
	FAKE_TCP=up
	mkready "$t/ready.txt" 80 connected "" "0 0" 9000 2
	rdy r7 120
	doha_expect ready_oops_fail "$(chk "FAIL .*image pinctrl fix: kernel log has 2")" 1
	mkready "$t/ready.txt" 80 connected "sleep256" "0 0"
	rdy r8 120
	doha_expect ready_wakelock_pass "$(chk 'PASS .*wake lock: held at snapshot time: sleep256')" 1
	doha_expect ready_wakelock_go "$(tail -1 "$t/out" | grep -c '^NO-GO: unverified')" 1
	# every mode refuses a wrong serial / other phone before any adb command
	for m in preflight snap run ready finish; do doha_refusal_case "p1223e-check $m" "$SELF" $m selftestrun || doha_note_fail; done
	rm -rf "$t"
	doha_summary selftest
}

if [ "${1:-}" = selftest ]; then selftest; exit $?; fi
if [ "${1:-}" = unplugged ]; then   # internal: sleep-check.sh's SLEEP_AFTER_UNPLUG; cable is out, the TCP guard is the check
	[ $# -eq 3 ] || { sed -n 2,58p "$SELF"; exit 2; }
	case $2 in ''|*/*|.*) echo "bad tag '$2'" >&2; exit 2 ;; esac
	case $3 in *:*) ;; *) echo "unplugged wants host:port, got '$3'" >&2; exit 2 ;; esac
	unplugged "$2" "$3"; exit $?
fi
# --cable-in belongs to `run` only: strip it from the arguments first
CABLE_IN=0 args=()
for a in "$@"; do if [ "$a" = --cable-in ]; then CABLE_IN=1; else args+=("$a"); fi; done
set -- ${args[@]+"${args[@]}"}
if [ $CABLE_IN = 1 ] && [ "${1:-}" != run ]; then echo "--cable-in is only for \`run\`" >&2; exit 2; fi
if [ "${1:-}" = finish ]; then
	[ $# -eq 2 ] || { sed -n 2,58p "$SELF"; exit 2; }
	case $2 in ''|*/*|.*) echo "bad tag '$2'" >&2; exit 2 ;; esac
	doha_serial || exit 2
	tg=$(cat "$DOHA_LOGS/$2/p1223e/tcp-target" 2> /dev/null); tg=${tg:-${DOHA_ADB:-}}
	case $tg in *:*) tcp_connect "$tg"; doha_guard_tcp "$tg" || exit 2 ;; *) doha_guard || exit 2 ;; esac
	finish "$2"; exit $?
fi
case "${1:-}" in
ready) ;;
verdict) [ $# -eq 2 ] || { sed -n 2,58p "$SELF"; exit 2; }; verdict "$2"; exit $? ;;
snap|preflight|run) [ $# -ge 2 ] || { sed -n 2,58p "$SELF"; exit 2; } ;;
*) sed -n 2,58p "$SELF"; exit 2 ;;
esac
if [ "${1:-}" = ready ]; then
	shift; rtcp=1 racc=0 rargs=()
	for a in "$@"; do case $a in --no-tcpip) rtcp=0 ;; --accept-unverified) racc=1 ;; *) rargs+=("$a") ;; esac; done
	[ ${#rargs[@]} -ge 1 ] && [ ${#rargs[@]} -le 2 ] || { sed -n 2,58p "$SELF"; exit 2; }
	case ${rargs[0]} in ''|*/*|.*) echo "bad tag '${rargs[0]}'" >&2; exit 2 ;; esac
	case ${rargs[1]:-105} in ''|*[!0-9]*) echo "bad minutes '${rargs[1]}'" >&2; exit 2 ;; esac
	doha_guard || exit 2
	mkdir -p "$DOHA_LOGS/${rargs[0]}/p1223e"
	ready "${rargs[0]}" "${rargs[1]:-105}" $rtcp $racc | tee "$DOHA_LOGS/${rargs[0]}/p1223e/ready.txt"
	exit "${PIPESTATUS[0]}"
fi
doha_guard || exit 2
cmd=$1 tag=$2 min=${3:-105}
case $tag in ''|*/*|.*) echo "bad tag '$tag'" >&2; exit 2 ;; esac
case $min in ''|*[!0-9]*) echo "bad minutes '$min'" >&2; exit 2 ;; esac
snap "$tag" pre || exit 1
if [ "$cmd" = snap ]; then exit 0; fi
preflight "$DOHA_LOGS/$tag/p1223e/pre-snap.txt" | tee "$DOHA_LOGS/$tag/p1223e/preflight.txt"
[ "${PIPESTATUS[0]}" = 0 ] || exit 2
[ "$cmd" = preflight ] && exit 0
timer_check "$DOHA_LOGS/$tag/p1223e/pre-snap.txt" "$min" | tee -a "$DOHA_LOGS/$tag/p1223e/preflight.txt"
[ "${PIPESTATUS[0]}" = 0 ] || exit 2
rm -f "$DOHA_LOGS/$tag/p1223e/tcp-target"
if [ $CABLE_IN = 1 ]; then
	# cable in: USB serial only (the Wi-Fi/TCP route is the cable-out one); our `ready` lock would hold the phone awake
	if [ -n "${DOHA_ADB:-}" ]; then echo "REFUSED: --cable-in drives the phone over USB, unset DOHA_ADB ($DOHA_ADB)"; exit 2; fi
	if sect "$DOHA_LOGS/$tag/p1223e/pre-snap.txt" usb | grep -q '^wake_lock .*p1223e-ready'; then
		echo "REFUSED: wake lock p1223e-ready is held (a stale \`ready\`): the phone could not suspend. adb -s $DOHA_S shell 'echo p1223e-ready > /sys/power/wake_unlock'"; exit 2
	fi
	echo cable-in > "$DOHA_LOGS/$tag/p1223e/mode"
	echo "starting $SLEEP_CHECK --cable-in $tag-sleep $min (cable stays in, no unplug; USB adb is off for the whole window; timer image needs >= $((min * 60 + 1200)) s)"
	"$SLEEP_CHECK" --cable-in "$tag-sleep" "$min"
	src=$?
else
	echo cable-out > "$DOHA_LOGS/$tag/p1223e/mode"
	# killed or failed before the unplug hook ran (no tcp-target yet): the `ready` lock is still held, so
	# release it over the TCP session on every exit path (#302, backlog 941). The hook writes tcp-target
	# and releases it itself, so after the unplug this does nothing.
	run_unlock() {
		[ ! -e "$DOHA_LOGS/$tag/p1223e/tcp-target" ] || return 0
		case ${DOHA_ADB:-} in *:*) ;; *) return 0 ;; esac
		timeout -k 5 20 adb -s "$DOHA_ADB" shell 'echo p1223e-ready > /sys/power/wake_unlock' < /dev/null > /dev/null 2>&1 \
			&& echo "wake lock p1223e-ready released over $DOHA_ADB (run ended before the unplug)" \
			|| echo "WARN: could not release p1223e-ready over $DOHA_ADB: by hand adb -s $DOHA_ADB shell 'echo p1223e-ready > /sys/power/wake_unlock'"
	}
	trap run_unlock EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
	echo "starting $SLEEP_CHECK --wifi $tag-sleep $min (owner unplugs when asked; timer image needs >= $((min + 20)) min)"
	# background + wait: bash runs a trapped signal only after a foreground child exits, so a plain
	# `kill <script pid>` during the hours-long sleep-check would delay run_unlock until it ended. `wait`
	# returns at once on a trapped signal. The loop keeps waiting if wait is interrupted otherwise, and
	# the final `wait` gives sleep-check's exit code. On a signal the script exits (run_unlock) and
	# sleep-check is left to finish its own window.
	SLEEP_AFTER_UNPLUG="$SELF unplugged $tag" "$SLEEP_CHECK" --wifi "$tag-sleep" "$min" &
	scpid=$!
	while kill -0 "$scpid" 2> /dev/null; do wait "$scpid" 2> /dev/null && break; done
	wait "$scpid"; src=$?
fi
[ $src = 0 ] || echo "sleep-check.sh exit $src (logs may be incomplete)"
if [ $src = 3 ] && [ $CABLE_IN = 0 ]; then echo "VERDICT: NOT RUN (the after-unplug wake lock check refused, see above)"; exit 3; fi
if [ $src = 4 ]; then echo "VERDICT: NOT RUN (the bring-up timer deadline leaves no room for the window, or the phone's uptime was unreadable; see above. Locks released by the unplug hook; reboot the image with test-boot.sh restart)"; exit 4; fi
if [ $src = 2 ]; then echo "sleep-check.sh exit 2: another phone answered or a refusal; finish skipped (it must not touch a phone that is not ours)"
else finish "$tag" || echo "finish: incomplete logs (see above)"; fi
snap "$tag" post || echo "no post snapshot (phone not reachable on ${DOHA_ADB:-$DOHA_S}; set DOHA_ADB=<ip>:5555)"
verdict "$tag" | tee "$DOHA_LOGS/$tag/p1223e/verdict.txt"
exit "${PIPESTATUS[0]}"
