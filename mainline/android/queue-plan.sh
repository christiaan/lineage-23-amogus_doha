#!/bin/bash
# Phone-slot runbook for the item 794 image (doha_android#302/#232, backlog 750, refreshed 2026-12-24
# by backlog 823 against the open [phone] items 795-797, 819b, 821b, 621/651 and 655). READ-ONLY
# PLANNING: prints a table, runs nothing on the phone, never calls adb or fastboot.
#
# Usage: queue-plan.sh list              the runs in order: command, minutes, cable, owner, root, image feature
#        queue-plan.sh list [--cap <pct>] [--target <pct>]
#        queue-plan.sh budget <timer_s> [--cap <pct>] [--target <pct>]  adds the minutes against one bring-up timer
#                                        (androidboot.doha.timeout, seconds); says where it runs out
#        queue-plan.sh selftest
# --boot <s> (or env QP_BOOT, default 120) = timer already used at plan start (boot).
# --cap = battery % when the plan starts, --target = discharge-run's --to (default 60).
# With --cap the discharge-run row costs discharge_min (6 min per point, MEASURED below)
# instead of the flat 60; at or below the target it costs 0 and the row says skip.
# A row that needs more than a whole fresh timer is REFUSED (budget returns 3): no
# reflash helps, the run needs a longer timer (8400 s is the repack ceiling) or a
# lower --cap.
#
# Order and why (the table below IS the order):
#  1. cable-in short runs first: adb stays up, nobody has to touch the phone, and
#     a failure costs little timer. sd-check, softap-check, bt-s2idle-check, then
#     the #302 SIGN pair (discharge to 60 %, charge-check inside the 30-80 % window
#     of PR 748: the SIGN case needs the battery at 40-70 %, which only
#     discharge-run.sh gets it to).
#     doze-check (item 651, owner present) and ssr-check go (#328, only after the
#     owner's go in the chat) sit after the SIGN pair.
#  2. usb-mode-check.sh then usb-unbind-check.sh (item 795) last of the cable-in
#     ones (#254): usb-unbind-check switches the USB
#     gadget, the host port may wedge (needs `doha83-usb-port reset` or a replug),
#     so nothing that needs the cable may come after it.
#  3. cable-out runs after that, short before long: pwrkey-wake-check (owner
#     presses the key, PW_TCP over Wi-Fi), then the 120-minute R1 (#232) LAST: it
#     ends with the owner unplugging and plugging, so any run after it would
#     wait for the owner again.
# Each run has a "min left" rule (seconds of bring-up timer that must remain when
# it starts; the script itself refuses below that). `budget` checks every run
# against what is left of the timer when its turn comes, plus a 60 s overhead per run
# (boot of the run's own adb session, pulls). One timer rarely holds the whole
# list: it is meant to show where a fresh image (or a re-flash, which resets the
# timer) is needed. The total of the rows is the cost of one image.
#
# Image feature column: what the image must carry for the run to be worth
# starting (794 = the combined image of backlog 794: master + PR 777 doha_usb_wd + PR 729
# unbind, allow_control=1 with kernel patches 0241+0242, timer 5400 s; 729rc = PR 729's
# init.doha.rc unbind stanza, in 794; 8400 = a repack with timeout 8400
# or more, like p1223e-deepsleep-9000).
#
# Row fields (|-separated): name | minutes | cable in/out | owner needed | root |
# image feature | min timer left at start (s) | command
set -u
A=$(cd "$(dirname "$0")" && pwd)
# MEASURED (backlog 760; logs under ~/doha/mainline/logs, newest run of each script).
# `min` below stays the PLANNING value; this block says what a log shows.
#  row               measured                       source (dir, date)
#  sd-check          1.5 min, hotplug step only     p1222e-sd, 2026-12-22 (10:14:14-10:15:46);
#                    the 15 min planning value (with --suspend) is an ESTIMATE, no log
#  softap-check      no run yet                     -
#  bt-s2idle-check   no run yet                     -
#  discharge-run     27.4 min for 95 -> 90 %        p1223q-1-dis, 2026-12-23 (16:57:23-17:24:46,
#                    (5 points, ~5.5 min/point)     discharge.log: cap=95 -> done capacity 90);
#                    the old flat 60 min was off by a factor of three. Rule of thumb
#                    min = 6 * (start% - 60): 95 % -> 210, 65 % -> 30. The rate depends on
#                    load (screen, CPU load script), so treat it as +-30 %. Without --cap the
#                    row min stays 60; with --cap it is discharge_min (rate 6 min/point).
#  charge-check      2.5 min (150 s of samples)     p1223q-2-chg, 2026-12-23 (charge.tsv, uptime 1-150)
#  doze-check        no run yet (header: NOT yet run on the phone); 15 min is an ESTIMATE (item 651)
#  ssr-check go      no run yet; needs the owner's go in the chat (item 655); 5 min ESTIMATE
#  usb-mode-check    no run yet; read-only, 3 min ESTIMATE (item 795)
#  eas-ab-365        no run yet; 2 x 20 min windows + overhead, 45 min ESTIMATE (836a)
#  usb-unbind-check  no run yet                     -
#  pwrkey-wake-check no run yet                     -
#  p1223e-check      ESTIMATE (120 min window)      no finished log yet (R1 p1223e2-r1 still running)
ROWS='sd-check|15|in|card|root|794|900|sd-check.sh run <tag>-sd --suspend
softap-check|10|in|no|root|794|600|softap-check.sh run <tag>-softap
bt-s2idle-check|35|in|no|root|794|2700|bt-s2idle-check.sh run <tag>-bts
discharge-run|60|in|no|root|794+allow_control|3900|discharge-run.sh run <tag>-dis --to 60
charge-check|10|in|no|root|794+allow_control|900|charge-check.sh run <tag>-sign
doze-check|15|in|yes|root|794|900|doze-check.sh run --cable-in <tag>-doze
ssr-check|5|in|go|root|794|600|ssr-check.sh go
usb-mode-check|3|in|no|root|794|300|usb-mode-check.sh run <tag>-mode
usb-unbind-check|5|in|no|root|729rc|900|usb-unbind-check.sh run <tag>-unbind
pwrkey-wake-check|5|out|yes|root|794|600|PW_TCP=<ip>:5555 pwrkey-wake-check.sh run <tag>-pwr
eas-ab-365|45|out|no|root|794|2700|eas-ab-365.sh <tag>-eas 20
p1223e-check|120|out|yes|root|8400|8400|p1223e-check.sh run <tag>-r1 120'
OVERHEAD=60
# Phone checks that are no script of ours (one-liners on the next image, run by hand, printed
# by `list` so they are not forgotten): backlog 819b and 821b.
NOTES='819b #87/#231: grep avc for doha_battery boot_id reads (avc-triage.py on the logcat/dmesg), add the sepolicy rule if denied
821b #254: with adbwifi opted in, iptables/ip6tables exist and `iptables -S doha_adb` shows the chain
796 #232: the R1 row needs a timer of 8400 s or more (p1223e2-deepsleep-9000 if 794 slips); release the p1223e-ready wake lock first (item 788)'

# discharge_min <start%>: rule of thumb from the measured ~5.5 min per point (MEASURED above)
# discharge_min <start%> [target%=60]: 0 when start is at or below the target
discharge_min() { local d=$(($1 - ${2:-60})); [ "$d" -gt 0 ] || d=0; echo $((6 * d)); }
# BOOT: seconds of the bring-up timer already used when the plan starts (kernel boot to
# boot_completed ~70 s; the p1223q-1-dis log started with 627 s of 5400 used, i.e. after
# preflight). Default 120, override with --boot <s> or env QP_BOOT. A plan never exceeds
# timer minus BOOT.
CAP=; TARGET=60
# num <x> [max]: prints x as a decimal number (leading zeros are not octal); rc 1 when not digits or above max
num() { [[ ${1:-} =~ ^[0-9]{1,9}$ ]] || return 1; local v=$((10#$1)); [ "$v" -le "${2:-999999999}" ] || return 1; echo "$v"; }
BOOT=120
if [ -n "${QP_BOOT:-}" ]; then BOOT=$(num "$QP_BOOT" 86400) || { echo "queue-plan: QP_BOOT='$QP_BOOT' is not a number of seconds" >&2; exit 2; }; fi
# parse_opts args...: sets CAP/TARGET/BOOT; returns 2 on a bad option
parse_opts() {
	while [ $# -gt 0 ]; do
		case $1 in
		--cap) CAP=$(num "${2:-}" 100) || return 2; shift 2 ;;
		--target) TARGET=$(num "${2:-}" 89) && [ "$TARGET" -ge 30 ] || return 2; shift 2 ;;   # discharge-run.sh --to takes 30..89
		--boot) BOOT=$(num "${2:-}") || return 2; shift 2 ;;
		*) return 2 ;;
		esac
	done
}
# rows_eff: ROWS with the discharge row's minutes (and --to) set from CAP/TARGET; unchanged without CAP
rows_eff() {
	local name min rest
	while IFS='|' read -r name min rest; do
		if [ "$name" = discharge-run ] && [ -n "$CAP" ]; then
			min=$(discharge_min "$CAP" "$TARGET"); rest=${rest%--to *}"--to $TARGET"
			# timer left needed follows the run: its seconds plus the 300 s the script keeps back (3900 for 60 min)
			local pre=${rest%|*|*}; rest=$pre"|$((min * 60 + 300))|${rest#"$pre"|*|}"
		fi
		echo "$name|$min|$rest"
	done <<<"$ROWS"
}
# row_note <name>: what the list prints for the minutes of a row without a log
row_note() {
	case $1 in
	softap-check|bt-s2idle-check|usb-unbind-check|pwrkey-wake-check|doze-check|ssr-check|usb-mode-check|eas-ab-365) echo 'no run yet' ;;
	discharge-run) [ -n "$CAP" ] && { [ "$(discharge_min "$CAP" "$TARGET")" = 0 ] && echo "skip: cap $CAP% is at or below target $TARGET%" || echo "from $CAP% to $TARGET%, 6 min/point"; return; }
		echo "rule: min = 6 * (start% - 60); 95%: $(discharge_min 95), 65%: $(discharge_min 65)" ;;
	p1223e-check) echo 'estimate; owner-unplug at the end (owner unplugs and plugs the cable)' ;;
	sd-check) echo estimate ;;
	*) echo measured ;;
	esac
}

# script name = first word of the command after env assignments, minus args
row_script() { local c=${1##*|} w; for w in $c; do case $w in *=*) ;; *) echo "$w"; return ;; esac; done; }

list() {
	local n=0 name min cab own root img left cmd
	parse_opts "$@" || { echo "usage: $0 list [--cap <pct>] [--target <pct>]" >&2; return 2; }
	printf '%-3s %-19s %4s %-4s %-6s %-5s %-22s %s\n' '#' name min cable owner root image 'command (timer left needed, s)'
	while IFS='|' read -r name min cab own root img left cmd; do
		n=$((n + 1))
		printf '%-3s %-19s %4s %-4s %-6s %-5s %-22s %s (%s)\n' "$n" "$name" "$min" "$cab" "$own" "$root" "$img" "$cmd" "$left"
		printf '    minutes: %s\n' "$(row_note "$name")"
	done <<<"$(rows_eff)"
	echo 'by hand, no table row:'; sed 's/^/  /' <<<"$NOTES"
}

# budget <timer_s>: prints the cumulative use; returns 0 all fit, 1 something does not.
budget() {
	local t=$1 n=0 bad=0 name min cab own root img left cmd rem
	local u="usage: $0 budget <timer_s> [--cap <pct>] [--target <pct>]"
	t=$(num "$t") || { echo "$u" >&2; return 2; }
	shift; parse_opts "$@" || { echo "$u" >&2; return 2; }
	local el=$BOOT   # the timer already ran BOOT seconds when the plan starts
	[ "$t" -gt "$BOOT" ] || { echo "timer $t s is not above the boot margin $BOOT s" >&2; return 2; }
	while IFS='|' read -r name min cab own root img left cmd; do
		n=$((n + 1)); rem=$((t - el))
		if [ "$min" = 0 ]; then echo "skip $n $name: $(row_note "$name")"; continue; fi
		if [ $((t - BOOT)) -lt "$left" ] || [ $((t - BOOT)) -lt $((min * 60 + OVERHEAD)) ]; then
			echo "REFUSE $n $name: needs $left s left and $((min * 60 + OVERHEAD)) s to run, a whole fresh timer is only $t s minus $BOOT s boot: use a longer timer or a lower --cap"
			echo "TOTAL refused for a timer of $t s"; return 3
		fi
		if [ "$rem" -lt "$left" ] || [ "$rem" -lt $((min * 60 + OVERHEAD)) ]; then
			# fresh timer from here on, so later rows are still judged; the row prints WARN only (no ok)
			el=$((BOOT + min * 60 + OVERHEAD)); bad=1
			echo "WARN $n $name: needs $left s left and $((min * 60 + OVERHEAD)) s to run, timer has $rem s: reflash or repack a fresh timer first (on a fresh timer it ends at $el s of $t s)"
			continue
		fi
		el=$((el + min * 60 + OVERHEAD))
		echo "ok   $n $name: ends at $el s of $t s (cumulative)"
	done <<<"$(rows_eff)"
	[ $bad = 0 ] && echo "TOTAL fits one timer of $t s" || echo "TOTAL does not fit one timer of $t s: see WARN lines"
	return $bad
}

selftest() {
	local fails=0 out rc name min s
	ck() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got '$2' want '$3'"; fails=$((fails + 1)); fi; }
	ck rows "$(grep -c . <<<"$ROWS")" 12
	ck list_rows "$(list | grep -c '^[0-9]')" 12
	# sums: total minutes of the table
	local sum=0; while IFS='|' read -r name min _; do sum=$((sum + min)); done <<<"$ROWS"
	ck minutes_sum "$sum" 328
	# order: unbind last of the cable-in rows, R1 last overall, no cable-in row after a cable-out row
	ck order_unbind_last_in "$(awk -F'|' '$3=="in"{l=$1} END{print l}' <<<"$ROWS")" usb-unbind-check
	ck order_r1_last "$(tail -1 <<<"$ROWS" | cut -d'|' -f1)" p1223e-check
	ck order_in_before_out "$(awk -F'|' '$3=="out"{o=1} o&&$3=="in"{bad=1} END{print bad+0}' <<<"$ROWS")" 0
	# budget: 8400 s cannot hold 328 min (over-budget case), 24000 s holds it (328 min + 60 s per row)
	out=$(budget 9000); rc=$?
	ck over_rc "$rc" 1
	ck over_warn "$(grep -c '^WARN' <<<"$out" | grep -qv '^0$' && echo yes)" yes
	# 771a: a WARN row must not also print ok, and the count restarts on the fresh timer
	ck warn_no_ok_dup "$(budget 9000 --cap 75 | awk '$1=="WARN"{w[$2]=1} $1=="ok"&&($2 in w){d++} END{print d+0}')" 0
	ck warn_restart_cum "$(budget 9000 --cap 75 | grep -c '^WARN 11 .*on a fresh timer it ends at [0-9]* s of 9000 s')" 1
	out=$(budget 24000); rc=$?
	ck fit_rc "$rc" 0
	ck fit_total "$(grep -c '^TOTAL fits' <<<"$out")" 1
	# discharge estimate: 95 % -> 210 min, 65 % -> 30 min (measured 27 min for 5 points)
	ck discharge_95 "$(discharge_min 95)" 210
	ck discharge_65 "$(discharge_min 65)" 30
	ck no_run_note "$(list | grep -c 'minutes: no run yet')" 8
	budget abc >/dev/null 2>&1; ck bad_arg "$?" 2
	budget 20000 --cap >/dev/null 2>&1; ck bad_cap_arg "$?" 2
	budget 20000 --cap 101 >/dev/null 2>&1; ck bad_cap_range "$?" 2
	# --cap: discharge row from the rule. 95 % -> 210 min, 65 % -> 30, 60 and 50 % -> skip (0)
	out=$(budget 20000 --cap 95); rc=$?
	ck cap95_rc "$rc" 1   # 210 min = 12660 s fits 20000 (no refuse), later rows need a fresh timer
	CAP=; TARGET=60
	ck cap95_min "$(CAP=95 rows_eff | awk -F'|' '$1=="discharge-run"{print $2}')" 210
	ck cap65_min "$(CAP=65 rows_eff | awk -F'|' '$1=="discharge-run"{print $2}')" 30
	ck cap60_min "$(CAP=60 rows_eff | awk -F'|' '$1=="discharge-run"{print $2}')" 0
	ck cap50_min "$(CAP=50 rows_eff | awk -F'|' '$1=="discharge-run"{print $2}')" 0
	ck cap_target_to "$(CAP=95 TARGET=70 rows_eff | grep -c 'dis --to 70$')" 1
	out=$(budget 20000 --cap 50); rc=$?
	ck cap50_rc "$rc" 0
	ck cap50_skip "$(grep -c '^skip .*discharge-run.*skip' <<<"$out")" 1
	ck cap50_list "$(list --cap 50 | grep -c 'minutes: skip')" 1
	ck cap65_list "$(list --cap 65 | grep -c 'minutes: from 65% to 60%')" 1
	out=$(budget 8400 --cap 95); rc=$?
	ck cap95_refuse_rc "$rc" 3
	ck cap95_refuse_msg "$(grep -c '^REFUSE .*discharge-run' <<<"$out")" 1
	out=$(budget 9000 --cap 65); rc=$?
	ck cap65_9000_rc "$rc" 1   # 30 min discharge fits, the timer still runs out overall
	# 787a: min left follows --cap; 3000 s with cap 65 accepts the 30 min run (needs 1860 s)
	out=$(budget 3000 --cap 65); ck cap65_3000_no_refuse "$(grep -c '^REFUSE .*discharge-run' <<<"$out")" 0
	ck cap65_3000_left "$(CAP=65 rows_eff | awk -F'|' '$1=="discharge-run"{print $7}')" 2100
	ck nocap_left "$(rows_eff | awk -F'|' '$1=="discharge-run"{print $7}')" 3900
	# boot margin: el starts at BOOT (default 120), so sd-check (960 s) ends at 1080
	ck boot_default "$(budget 20000 | grep -c 'sd-check: ends at 1080 s')" 1
	ck boot_flag "$(budget 20000 --boot 600 | grep -c 'sd-check: ends at 1560 s')" 1
	ck boot_env "$(QP_BOOT=300 bash "$0" budget 20000 | grep -c 'sd-check: ends at 1260 s')" 1
	ck boot_env_bad "$(QP_BOOT=x bash "$0" budget 20000 >/dev/null 2>&1; echo $?)" 2
	ck boot_refuse "$(budget 8400 | grep -c '^REFUSE .*p1223e-check')" 1
	BOOT=120; CAP=; TARGET=60
	# leading zeros are decimal, non-numbers refused
	budget 024000 >/dev/null 2>&1; ck zero_budget "$?" 0
	ck zero_cap "$(budget 20000 --cap 065 | grep -c 'discharge-run: ends')" 1
	ck zero_cap08 "$(budget 20000 --cap 08 2>&1 | grep -c 'too great')" 0
	CAP=; TARGET=60
	budget 20000 --cap 6x >/dev/null 2>&1; ck nonnum_cap "$?" 2
	budget 20000 --boot -5 >/dev/null 2>&1; ck nonnum_boot "$?" 2
	budget 2x0 >/dev/null 2>&1; ck nonnum_budget "$?" 2
	CAP=; TARGET=60; BOOT=120
	ck r1_note "$(list | grep -c 'owner-unplug')" 1
	ck nocap_default "$(budget 20000 | grep -c 'discharge-run: ends')" 1
	# every named script exists and is executable, so a rename breaks the selftest
	while IFS='|' read -r name _ _ _ _ _ _ cmd; do
		s=$(row_script "|$cmd"); test -x "$A/$s"; ck "script_$s" "$?" 0
	done <<<"$ROWS"
	[ $fails = 0 ] && echo "queue-plan selftest: all passed" || echo "queue-plan selftest: $fails FAILED"
	return $((fails != 0))
}

case ${1:-} in
list) shift; list "$@" ;;
budget) shift; budget "${1:-}" "${@:2}" ;;
selftest) selftest ;;
*) echo "usage: $0 list [--cap <pct>] | budget <timer_s> [--cap <pct>] [--target <pct>] [--boot <s>] | selftest" >&2; exit 2 ;;
esac
