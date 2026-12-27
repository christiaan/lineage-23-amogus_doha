#!/bin/bash
# Host selftest of rootdir/doha_rtc.sh (doha_android#87, backlog 485). The
# script keeps the wall clock across reboots (offset file, #201). It has no
# RTC wake alarm and never touches wakealarm; what it does is tested here:
# the script runs under `sh` with its own overrides (DOHA_RTC_FILE,
# DOHA_RTC_SYSFS, DOHA_RTC_MIN) pointing into a temp dir and a fake `date`
# (fixed "now", logs `-u -s` instead of setting the host clock) and `sleep`
# first on PATH. Touches no phone and not the host clock.
# Run: bash mainline/android/tests/doha-rtc-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../device/motorola/amogus_doha_mainline/rootdir/doha_rtc.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
mkdir "$t/bin" "$t/sys" "$t/data"
cat > "$t/bin/date" <<'D'
#!/bin/sh
if [ "$1" = +%s ]; then
	[ -z "$DATE_FAIL" ] || exit 1
	[ -z "$DATE_EMPTY" ] || exit 0
	if [ -f "$T/nowseq" ]; then # NOWSEQ: the nth call prints the nth word (last repeats)
		n=$(cat "$T/dcalls" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$T/dcalls"
		set -- $(cat "$T/nowseq"); [ "$n" -le $# ] || n=$#; eval "echo \${$n}"; exit 0
	fi
	echo "$NOW"; exit 0
fi
if [ "$1" = -u ] && [ "$2" = -s ]; then [ -z "$DATESET_FAIL" ] || exit 1; echo "$3" >> "$T/dateset"; exit 0; fi
echo "fake date: unexpected $*" >> "$T/dateset"; exit 1
D
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
n=$(cat "$T/sleeps" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$T/sleeps"
[ "$n" -ge 3 ] && kill -9 $PPID
exit 0
D
cat > "$t/bin/sync" <<'D'
#!/bin/sh
[ -z "$SYNC_FAIL" ]
D
cat > "$t/bin/mv" <<'D'
#!/bin/sh
[ -z "$MV_FAIL" ] || exit 1
exec /bin/mv "$@"
D
chmod +x "$t/bin"/*
F=$t/data/sub/rtc_offset RTCN=$t/sys/since_epoch
run() { # run ARG: NOW and RTC from env (RTC unset = no node)
	rm -f "$t/dateset"; rm -f "$RTCN"
	[ -z "${RTC+x}" ] || echo "$RTC" > "$RTCN"
	( T=$t NOW=${NOW:-0} PATH=$t/bin:$PATH DOHA_RTC_FILE=$F DOHA_RTC_SYSFS=$RTCN DOHA_RTC_MIN=${MIN:-1000} sh "$script" "$@" > /dev/null 2>&1 ) 2>/dev/null
}
setf() { mkdir -p "${F%/*}"; printf '%s' "$1" > "$F"; }
clr() { rm -rf "$t/data" "$t/nowseq" "$t/dcalls"; unset RTC NOW MIN DATE_FAIL DATE_EMPTY DATESET_FAIL SYNC_FAIL MV_FAIL; }
got() { cat "$t/dateset" 2>/dev/null | tr '\n' ' '; }
filec() { cat "$F" 2>/dev/null; }

# save: normal write, creates the directory, offset = wall - rtc
clr; RTC=500 NOW=5000 run save
doha_expect save_normal "$(filec)" "4500 500 5000"
doha_expect save_no_tmp_left "$(ls "${F%/*}" | tr '\n' ' ')" "rtc_offset "
# save again within 2 s of drift: the shutdown save refreshes the file anyway
RTC=510 NOW=5012 run save; doha_expect save_drift_shutdown_refresh "$(filec)" "4502 510 5012"
clr; RTC=500 NOW=5000 run save; echo "5012 5012 5012" > "$t/nowseq"; RTC=510 run loop
doha_expect loop_drift_ignored "$(filec)" "4500 500 5000"; rm -f "$t/nowseq"
RTC=500 NOW=5000 run save
RTC=510 NOW=5013 run save; doha_expect save_drift_rewritten "$(filec)" "4503 510 5013"
# save refuses: rtc node missing, empty, garbage, negative; wall before build date
clr; NOW=5000 run save; doha_expect save_rtc_absent "$(filec)" ""
clr; RTC= NOW=5000 run save; doha_expect save_rtc_empty "$(filec)" ""
for g in abc 12x -5 "1 2"; do clr; RTC=$g NOW=5000 run save; doha_expect "save_rtc_garbage_$g" "$(filec)" ""; done
clr; RTC=500 NOW=999 run save; doha_expect save_before_build_date "$(filec)" ""
clr; RTC=500 NOW=1000 run save; doha_expect save_at_build_date "$(filec)" "500 500 1000"
# a garbled old file counts as no file: save replaces it
clr; setf "junk"; RTC=500 NOW=5000 run save; doha_expect save_replaces_garbled "$(filec)" "4500 500 5000"
# restore: clock = rtc + offset
clr; setf "4500 500 5000"; RTC=700 NOW=0 run restore; rc=$?
doha_expect restore_normal "$(got)" "@5200 "
# (no exit status check: log() writes /dev/kmsg, which a host usually refuses, and sh then returns 2)
# negative stored offset is valid
clr; setf "-100 5000 4900"; RTC=6000 run restore; doha_expect restore_negative_offset "$(got)" "@5900 "
# rtc went backwards (PMIC lost power): saved wall time, not a sum
clr; setf "4500 500 5000"; RTC=20 run restore; doha_expect restore_rtc_restarted "$(got)" "@5000 "
# result before the build date: not set, exit 0
clr; setf "10 500 600"; RTC=600 run restore; rc=$?; doha_expect restore_before_build_date "$(got)" ""
doha_expect restore_before_build_date_rc "$rc" 0
# no / empty / garbled offset file: nothing set, exit 0, directory made
clr; RTC=700 run restore; rc=$?
doha_expect restore_no_file "$(got)$rc" "0"
doha_expect restore_makes_dir "$([ -d "${F%/*}" ] && echo y)" y
for f in "" "1 2" "a 2 3" "4500 -5 5000" "4500 500 x"; do
	clr; setf "$f"; RTC=700 run restore; rc=$?; doha_expect "restore_bad_file[$f]" "$(got)$rc" "0"
done
# rtc missing or garbage with a good file: exit 1, nothing set
clr; setf "4500 500 5000"; run restore; rc=$?; doha_expect restore_rtc_absent "$(got)$rc" "1"
clr; setf "4500 500 5000"; RTC=zz run restore; rc=$?; doha_expect restore_rtc_garbage "$(got)$rc" "1"
# MIN: unset property (no getprop on the host) means no lower bound
clr; MIN=0; RTC=5 NOW=7 run save; doha_expect save_min_zero "$(filec)" "2 5 7"
# loop: saves, sleeps 30 s, saves again (fake sleep kills the loop on the 3rd)
clr; rm -f "$t/sleeps"; RTC=500 NOW=5000 run loop
doha_expect loop_saved_and_slept "$(filec) $(cat "$t/sleeps")" "4500 500 5000 3"
# date +%s fails or prints nothing: save writes nothing and fails, restore is unaffected
clr; DATE_FAIL=1 RTC=500 NOW=5000 run save; rc=$?; doha_expect save_date_fails "$(filec)$rc" "1"
clr; DATE_EMPTY=1 RTC=500 run save; rc=$?; doha_expect save_date_empty "$(filec)$rc" "1"
# date -s fails: restore exits 1 (its own status, not log's)
clr; setf "4500 500 5000"; DATESET_FAIL=1 RTC=700 run restore; rc=$?; doha_expect restore_date_s_fails "$(got)$rc" "1"
clr; setf "4500 500 5000"; RTC=700 run restore; rc=$?; doha_expect restore_ok_rc "$rc" 0
# mv or sync fails: the old file stays, no temp file is left, status 1
for f in MV_FAIL SYNC_FAIL; do
	eval "$f=1 RTC=900 NOW=6000 run save"; rc=$?
	doha_expect "save_${f}_keeps_old" "$(filec)$rc" "4500 500 50001"
	doha_expect "save_${f}_no_tmp" "$(ls "${F%/*}" | tr '\n' ' ')" "rtc_offset "
done
# a stale temp file from a crashed save is removed
clr; setf "4500 500 5000"; : > "$F.tmp.99"; RTC=510 NOW=5013 run save
doha_expect save_stale_tmp_removed "$(ls "${F%/*}" | tr '\n' ' ')" "rtc_offset "
# huge numbers, leading zeros, over-long fields: treated as no saved value.
# Y = 60 years, the offset bound. The product shell on the phone is mksh with
# 32-bit $(( )); these host shells are 64-bit, so the script must REFUSE
# anything above 2147483647 before arithmetic, never rely on a wrap.
Y=1893456000 M=2147483647
for f in "99999999999999999999 500 5000" "4500 500 99999999999" "4500 99999999999 5000" "$((Y+1)) 500 5000" \
	"4500 500 $((M+1))" "4500 $((M+1)) 5000" "4500 3155760000 5000" "4500 500 3155760000" "3155760000 500 5000" \
	"04500 500 5000" "4500 500 05000" "4500 500 5000 7" "123456789012 5 5000" "4500 500 10000000000" \
	"-$((Y+1)) 500 5000" "-3155760000 500 5000" "-99999999999 500 5000" "4500 -1 5000" "4500 500 -5000"; do
	clr; setf "$f"; RTC=700 run restore; rc=$?; doha_expect "restore_range[$f]" "$(got)$rc" "0"
	clr; setf "$f"; RTC=500 NOW=5000 run save; doha_expect "save_range_replaces[$f]" "$(filec)" "4500 500 5000"
done
# bounds that are still valid: offset exactly +-60 years, sw/rtc exactly 2147483647
clr; setf "-$Y 5000 4900"; RTC=$((Y+6000)) MIN=0 run restore; doha_expect restore_offset_minus_bound "$(got)" "@6000 "
clr; setf "$Y 500 5000"; RTC=700 run restore; doha_expect restore_offset_plus_bound "$(got)" "@$((700+Y)) "
clr; setf "-$((Y+1)) 5000 4900"; RTC=6000 run restore; doha_expect restore_offset_minus_over "$(got)" ""
clr; setf "4500 500 $M"; RTC=400 run restore; doha_expect restore_sw_at_maxint "$(got)" "@$M "
clr; setf "4500 500 $((M-1))"; RTC=400 run restore; doha_expect restore_sw_below_maxint "$(got)" "@$((M-1)) "
clr; setf "4500 500 $((M+1))"; RTC=400 run restore; doha_expect restore_sw_above_maxint "$(got)" ""
clr; setf "-$M 500 5000"; RTC=400 run restore; doha_expect restore_offset_minus_maxint "$(got)" ""
# sums that would exceed 2147483647: refused (exit 1), not wrapped to a negative or small time
clr; setf "$Y 500 5000"; RTC=$((M-Y+1)) run restore; rc=$?; doha_expect restore_sum_over_maxint "$(got)$rc" "1"
clr; setf "$Y 500 5000"; RTC=$((M-Y)) run restore; rc=$?; doha_expect restore_sum_at_maxint "$(got)$rc" "@$M 0"
clr; setf "$Y 500 5000"; RTC=$M run restore; rc=$?; doha_expect restore_rtc_maxint_big_offset "$(got)$rc" "1"
clr; setf "-$Y 500 5000"; RTC=$M MIN=0 run restore; doha_expect restore_rtc_maxint_neg_offset "$(got)" "@$((M-Y)) "
# save: rtc / wall at, just above, and far above 2147483647; offset beyond +-60 years
clr; RTC=$((M-Y)) NOW=$M MIN=0 run save; doha_expect save_wall_at_maxint "$(filec)" "$Y $((M-Y)) $M"
clr; RTC=500 NOW=$((M+1)) MIN=0 run save; doha_expect save_wall_above_maxint "$(filec)" ""
clr; RTC=500 NOW=3155760000 MIN=0 run save; doha_expect save_wall_3155760000 "$(filec)" ""
clr; RTC=500 NOW=99999999999 MIN=0 run save; doha_expect save_wall_11_digits "$(filec)" ""
clr; RTC=$M NOW=$M MIN=0 run save; doha_expect save_rtc_at_maxint "$(filec)" "0 $M $M"
clr; RTC=$((M+1)) NOW=5000 MIN=0 run save; doha_expect save_rtc_above_maxint "$(filec)" ""
clr; RTC=3155760000 NOW=5000 MIN=0 run save; doha_expect save_rtc_3155760000 "$(filec)" ""
clr; RTC=$((Y+5001)) NOW=5000 MIN=0 run save; doha_expect save_offset_below_minus_bound "$(filec)" ""
clr; RTC=$((Y+5000)) NOW=5000 MIN=0 run save; doha_expect save_offset_at_minus_bound "$(filec)" "-$Y $((Y+5000)) 5000"
clr; RTC=0 NOW=$((Y+1)) MIN=0 run save; doha_expect save_offset_above_plus_bound "$(filec)" ""
clr; RTC=0 NOW=$Y MIN=0 run save; doha_expect save_offset_at_plus_bound "$(filec)" "$Y 0 $Y"
# an over-range build date property is ignored (no lower bound), not fed to arithmetic
clr; MIN=3155760000; RTC=5 NOW=7 run save; doha_expect save_min_over_range "$(filec)" "2 5 7"
# a huge RTC reading is not used
clr; RTC=999999999999 NOW=5000 run save; doha_expect save_rtc_too_long "$(filec)" ""
# static check: no numeric literal in the script above 2147483647 (mksh wraps it)
lit() { grep -v "^[[:space:]]*#" "$1" | grep -Eo '[0-9]{10,}' | awk '$1+0 > 2147483647 || length($1) > 10' | tr '\n' ' '; }
doha_expect no_literal_over_int32 "$(lit "$script")" ""
# and the check itself works: it flags a planted literal
echo 'x=3155760000' > "$t/planted"; doha_expect static_check_detects "$(lit "$t/planted")" "3155760000 "
# unchanged offset: shutdown save always refreshes the stale "last on" time
clr; setf "4500 500 5000"; RTC=600 NOW=5100 run save; doha_expect save_shutdown_refreshes_sw "$(filec)" "4500 600 5100"
# the loop leaves an unchanged file alone for an hour, then refreshes it
clr; setf "4500 500 5000"; echo "5030 5030 5031" > "$t/nowseq"; rm -f "$t/sleeps"; RTC=530 run loop
doha_expect loop_no_write_within_hour "$(filec)" "4500 500 5000"
clr; setf "4500 500 5000"; echo "8599 8600" > "$t/nowseq"; rm -f "$t/sleeps"; RTC=4099 run loop
doha_expect loop_refreshes_after_hour "$(filec)" "4501 4099 8600"
# usage without an argument does nothing
clr; RTC=500 NOW=5000 run; doha_expect no_arg_noop "$(filec)$(got)" ""
doha_summary "doha_rtc.sh selftest"
