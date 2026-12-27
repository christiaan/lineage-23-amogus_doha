#!/bin/sh
# Throttle check of a thermal zone (doha_android#232, backlog 635; this is
# th630.sh, the run behind #232 c16921, moved into the repo). Runs ON THE
# PHONE as root (adb shell, toybox sh). It lowers one passive trip of a zone
# so a single busy loop reaches it, samples zone temperature, hottest zone,
# the zone's cooling device and the cpufreq limit once a second, then lets
# the phone cool down and puts the trip back.
#
#   sh thermal-throttle-check.sh [-z ZONE] [-i TRIP_IDX] [-v TRIP_mC]
#                                [-l LIMIT_mC] [-d LOAD_S] [-p POLICY]
#                                [-m CPUMASK] [-o OUTDIR] [-t ZONE_TYPE]
# defaults (c16921): the zone whose type is cpu4-thermal (zone numbers change
# between boots, THERMAL.md: found by scanning $TH/thermal_zone*/type; exactly
# one match, none or several = refuse, exit 2, with the list; -t TYPE names
# another type; -z thermal_zoneN forces a zone, whose type is still checked), trip 0 (must be passive) lowered to 48000,
# abort when ANY zone reaches 60000, load 120 s, cpufreq policy4, mask 10 (cpu4).
#
# Safety rules (PR 667, THERMAL.md "Trips and throttling"):
#   - refuses to start when the zone is above 55 C (exit 2), touching nothing
#   - the old trip value is written back on EXIT, INT, TERM, HUP and PIPE (the
#     load is killed first; signals are ignored while restoring), also when
#     the run aborts. The restore is retried and read back.
#   - the busy loop is bounded phone-side (timeout -k 2 DUR+5), so it ends
#     even when this shell dies without running its trap (SIGKILL); the loop
#     also exits by itself when its parent (timeout) is gone, and stopload
#     sends TERM, waits up to 3 s and only then KILLs, so no loop is orphaned
#   - any unreadable, non-numeric or 10+ digit zone temperature aborts (exit 3),
#     never 0, never skipped: the load is stopped and the trip restored (#256)
#   - zone name, zone type and trip type (passive) are checked before a write
# Output: OUTDIR/th.tsv (samples), OUTDIR/th.tsv.info (trip, abort, restored).
# Paths can be redirected for the host selftest (mainline/tests/
# thermal-throttle-check-selftest.sh): TT_THERMAL, TT_CPUFREQ, TT_TASKSET.
# Exit: 0 ran to the end, 1 aborted at the limit, 2 refused/usage error,
# 3 unreadable (empty, text, 10+ digits) temperature or failed first write (trip restored), 4 trip NOT
# RESTORED (read back differs). Precedence 4 > 1 > 3 > 0.
ZONE= ZTYPE=cpu4-thermal IDX=0 TRIP=48000 LIMIT=60000 DUR=120 POL=policy4 MASK=10
OUT=/data/local/tmp
TH=${TT_THERMAL:-/sys/class/thermal} CF=${TT_CPUFREQ:-/sys/devices/system/cpu/cpufreq}
TASKSET=${TT_TASKSET:-taskset} TIMEOUT=${TT_TIMEOUT:-timeout} REFUSE=55000 REC_MAX=${TT_REC_MAX:-150}
while getopts z:i:v:l:d:p:m:o:t: o; do case $o in
z) ZONE=$OPTARG;; i) IDX=$OPTARG;; v) TRIP=$OPTARG;; l) LIMIT=$OPTARG;;
d) DUR=$OPTARG;; p) POL=$OPTARG;; m) MASK=$OPTARG;; o) OUT=$OPTARG;; t) ZTYPE=$OPTARG;; *) exit 2;;
esac; done
# digits only and at most 9 of them: the phone's sh does 32-bit arithmetic and
# `test -gt/-ge` (#256), so 3000000000 as LIMIT or DUR would wrap or compare false
for n in IDX TRIP LIMIT DUR REC_MAX; do eval "v=\$$n"
	case $v in ''|*[!0-9]*) echo "bad number $n=$v" >&2; exit 2;; esac
	[ ${#v} -le 9 ] || { echo "bad number $n=$v (more than 9 digits)" >&2; exit 2; }; done
# names that become paths: prefix plus digits only (no '/', no '..')
for n in ZONE:thermal_zone POL:policy; do eval "v=\${${n%%:*}}"; [ "${n%%:*}" = ZONE ] && [ -z "$v" ] && continue; v=${v#${n#*:}}
	case $v in ''|*[!0-9]*) echo "bad name ${n%%:*}" >&2; exit 2;; esac; done
case $ZONE in ''|thermal_zone*) ;; *) echo "bad name ZONE" >&2; exit 2;; esac
case $POL in policy*) ;; *) echo "bad name POL" >&2; exit 2;; esac
if [ -z "$ZONE" ]; then n=0 L=
	for f in "$TH"/thermal_zone*/type; do [ -r "$f" ] || continue
		[ "$(cat "$f" 2>/dev/null)" = "$ZTYPE" ] || continue
		z=${f%/type}; z=${z##*/}; ZONE=$z; n=$((n+1)); L="$L $z"; done
	[ $n -eq 1 ] || { ZONE=; echo "need exactly one zone of type $ZTYPE, found $n:$L (use -z)" >&2; exit 2; }
fi
Z=$TH/$ZONE P=$CF/$POL TP=$Z/trip_point_${IDX}_temp
[ -e "$Z/temp" ] || { echo "missing $Z/temp" >&2; exit 2; }
for f in "$Z/type" "$TP" "$Z/trip_point_${IDX}_type" "$Z/cdev0/cur_state" "$P/scaling_max_freq" "$P/scaling_cur_freq"; do
	[ -r "$f" ] || { echo "missing $f" >&2; exit 2; }; done
[ "$(cat "$Z/type" 2>/dev/null)" = "$ZTYPE" ] || { echo "zone $ZONE type is not $ZTYPE" >&2; exit 2; }
[ "$(cat "$Z/trip_point_${IDX}_type" 2>/dev/null)" = passive ] || { echo "trip $IDX of $ZONE is not passive" >&2; exit 2; }
# rd FILE: strictly numeric value of at most 9 digits into RV, else RV empty and
# rc 1. A longer value (>= 1e9, e.g. 3000000000) would wrap or compare false in
# the phone's 32-bit sh and skip the abort check below; it counts as unreadable.
rd() { RV=$(cat "$1" 2>/dev/null) || RV=; case $RV in ''|*[!0-9]*) RV=; return 1;; esac
	[ ${#RV} -le 9 ] || { RV=; return 1; }; }
rd "$Z/temp" || { echo "unreadable $Z/temp" >&2; exit 3; }; t0=$RV
[ "$t0" -le $REFUSE ] || { echo "refused: $ZONE is $t0 mC, above $REFUSE" >&2; exit 2; }
rd "$TP" || { echo "bad trip value in $TP" >&2; exit 2; }; OLD=$RV
mkdir -p "$OUT" || exit 2
F=$OUT/th.tsv LP= WROTE= FIN= DONE= NR= BAD=0
# TERM, then up to 3 s of grace (a watcher sends KILL only if LP is still there
# after that; wait returns as soon as LP is reaped, a zombie would fool kill -0)
stopload() { [ -z "$LP" ] && return; ( sleep 3; kill -9 $LP ) >/dev/null 2>&1 & sw=$!
	kill -TERM $LP 2>/dev/null; wait $LP 2>/dev/null; kill $sw 2>/dev/null; wait $sw 2>/dev/null; LP=; }
fin() { trap '' INT TERM HUP PIPE; [ -z "$FIN" ] || return; FIN=1; stopload
	[ -n "$WROTE" ] || return; k=0
	while [ $k -lt 3 ]; do echo "$OLD" > "$TP" 2>/dev/null; rd "$TP" && [ "$RV" = "$OLD" ] && break; k=$((k+1)); sleep 1; done
	if [ "$RV" = "$OLD" ]; then echo "restored $RV" >> $F.info
	else NR=1; echo "NOT RESTORED: $TP is '$(cat "$TP" 2>/dev/null)', want $OLD" >&2; echo "NOT RESTORED $TP want $OLD" >> $F.info; fi
	[ -z "$DONE" ] || echo done >> $F.info; }
trap 'rc=$?; fin; [ -z "$NR" ] || exit 4; exit $rc' EXIT
trap 'trap "" INT TERM HUP PIPE; exit 143' TERM; trap 'trap "" INT TERM HUP PIPE; exit 130' INT
trap 'trap "" INT TERM HUP PIPE; exit 129' HUP; trap 'trap "" INT TERM HUP PIPE; exit 141' PIPE
WROTE=1; echo "$TRIP" > "$TP" 2>/dev/null; rd "$TP"
[ "$RV" = "$TRIP" ] || { echo "first write to $TP failed (reads '$RV')" >&2; exit 3; }
echo "trip$IDX was $OLD now $RV" > $F.info
echo "t phase zone maxzone cdev_state max_freq cur_freq" > $F
# the loop checks its parent (timeout) every ~20000 steps and ends when it is gone
$TIMEOUT -k 2 $((DUR+5)) $TASKSET $MASK sh -c 'p=$PPID; while :; do kill -0 $p 2>/dev/null || exit 0; i=0; while [ $i -lt 20000 ]; do i=$((i+1)); done; done' & LP=$!
# sample T PHASE: sets mz (hottest zone), zt, cs; BAD=1 when any read fails
sample() { mz=0 zt=NA cs=NA mf=NA cf=NA
	for t in "$TH"/thermal_zone*/temp; do
		if rd "$t"; then [ $RV -gt $mz ] && mz=$RV; else BAD=1; echo "unreadable $t" >&2; fi; done
	rd "$Z/temp" && zt=$RV || BAD=1; rd "$Z/cdev0/cur_state" && cs=$RV || BAD=1
	rd "$P/scaling_max_freq" && mf=$RV || BAD=1; rd "$P/scaling_cur_freq" && cf=$RV || BAD=1
	echo "$1 $2 $zt $mz $cs $mf $cf" >> $F; }
i=0 ab=0
while [ $i -lt $DUR ]; do sample $i load; [ $mz -ge $LIMIT ] && { ab=1; break; }; [ $BAD = 1 ] && break; i=$((i+1)); sleep 1; done
stopload; echo "abort=$ab bad=$BAD" >> $F.info
i=0; while [ $i -lt $REC_MAX ] && [ $BAD = 0 ]; do sample $((DUR+i)) rec; i=$((i+1))
	[ $BAD = 0 ] && [ "$zt" -lt 46000 ] && [ "$cs" -eq 0 ] && break; sleep 1; done
DONE=1
[ $ab = 1 ] && exit 1; [ $BAD = 1 ] && exit 3; exit 0
