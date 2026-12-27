#!/bin/bash
# Host selftest of mainline/android/tools/plug-log.sh (backlog 646,
# doha_android#87/#244): the read-only plug-in wake logger. The script runs on
# the phone and talks to no adb itself; here PLUG_ROOT points it at a fake
# /sys + /proc tree, PLUG_ONCE makes it log one line and stop, and a fake adb
# on PATH records any call (there must be none). Checks: one line with every
# field, the "no dwc3-link" and "ws=none" fallback, and that the fake tree is
# unchanged afterwards (read-only). Phone-free. Usage: bash plug-log-selftest.sh
d=$(cd "$(dirname "$0")" && pwd)
SCRIPT=${PLUG_SCRIPT:-$d/../android/tools/plug-log.sh}
T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }
has() { grep -q -- "$2" "$3" && ok || bad "$1: no '$2' in: $(cat "$3")"; }
mkdir "$T/bin"; printf '#!/bin/sh\necho "$*" >> "%s/adb-calls"\n' "$T" > "$T/bin/adb"; chmod +x "$T/bin/adb"
export PATH=$T/bin:$PATH

world() { # world DIR WITH_WS
	local r=$1
	rm -rf "$r"; mkdir -p "$r/sys/power/suspend_stats" "$r/sys/class/udc/x" "$r/sys/class/usb_role/r1" "$r/sys/class/wakeup/wakeup7" "$r/sys/class/wakeup/wakeup8" "$r/proc" "$r/data/local/tmp"
	echo "321.50 100.0" > "$r/proc/uptime"
	echo 12 > "$r/sys/power/suspend_stats/success"; echo 33 > "$r/sys/power/pm_wakeup_irq"
	printf ' 90: 4 x cc-state-change\n 91: 5 x vbus-change\n 92: 6 x attach-detach\n' > "$r/proc/interrupts"
	echo configured > "$r/sys/class/udc/x/state"; echo device > "$r/sys/class/usb_role/r1/role"
	echo other > "$r/sys/class/wakeup/wakeup7/name"
	echo dwc3-link > "$r/sys/class/wakeup/wakeup8/name"
	[ "$2" = 1 ] || echo other2 > "$r/sys/class/wakeup/wakeup8/name"
	local w=$r/sys/class/wakeup/wakeup8
	echo 3 > $w/active_count; echo 7 > $w/event_count; echo 0 > $w/active_time_ms; echo 1234 > $w/total_time_ms
}
run() { PLUG_ROOT=$1 PLUG_ONCE=1 sh "$SCRIPT" "${@:2}" < /dev/null > "$1/stdout" 2>&1; echo $?; }

world "$T/a" 1; (cd "$T/a" && find . -type f -exec cksum {} + | sort > "$T/a.before")
rc=$(run "$T/a"); [ "$rc" = 0 ] && ok || bad "exit $rc"
o=$T/a/data/local/tmp/plug.txt
[ "$(grep -vc "^#" "$o")" = 1 ] && ok || bad "want 1 sample line: $(cat "$o")"
has "start marker" "^# start 321.50 " "$o"
for f in '^321.50 ' 'susp=12' 'wirq=33' 'cc=4' 'vb=5' 'ad=6' 'udc=configured' 'role=device ' 'cnt=3 ev=7 active_ms=0 tot=1234$'; do has "line" "$f" "$o"; done
(cd "$T/a" && find . -type f ! -path ./data/local/tmp/plug.txt ! -name stdout -exec cksum {} + | sort > "$T/a.after")
grep -v -e plug.txt -e stdout "$T/a.before" | diff -q - "$T/a.after" > /dev/null && ok || bad "sysfs tree changed"

world "$T/b" 0; rc=$(run "$T/b"); [ "$rc" = 0 ] && ok || bad "b exit $rc"
o=$T/b/data/local/tmp/plug.txt
has "no ws" 'no dwc3-link wakeup source' "$o"; has "ws=none" 'ws=none' "$o"

# several CPU columns are summed, first matching line only
printf ' 90: 4 1 2000000000 3000000000 x cc-state-change\n 91: 5 0 x vbus-change\n 95: 9 9 x cc-state-change\n 92: 6 x attach-detach\n' > "$T/b/proc/interrupts"
rc=$(run "$T/b"); [ "$rc" = 0 ] && ok || bad "b2 exit $rc"
has "append keeps old" 'no dwc3-link' "$o"
[ "$(grep -c '^# start' "$o")" = 2 ] && ok || bad "append: want 2 start markers: $(cat "$o")"
has "cpu sum above 2^32" 'cc=5000000005 vb=5 ' "$o"
rc=$(run "$T/b" -n); [ "$rc" = 0 ] && ok || bad "-n exit $rc"
[ "$(grep -c '^# start' "$o")" = 1 ] && ok || bad "-n: want 1 start marker: $(cat "$o")"
rc=$(run "$T/b" -x); [ "$rc" = 2 ] && ok || bad "bad flag rc $rc"
# caps: sample cap stops by itself (no PLUG_ONCE), size cap too, bad caps refused
capr() { PLUG_ROOT=$T/b PLUG_SLEEP=0 timeout -k 2 20 sh "$SCRIPT" "$@" < /dev/null > "$T/b/stdout" 2>&1; echo $?; }
rc=$(PLUG_MAX=3 capr -n); [ "$rc" = 0 ] && ok || bad "sample cap rc $rc"
[ "$(grep -c '^321' "$o")" = 3 ] && ok || bad "sample cap: want 3 lines: $(cat "$o")"
has "stop note" '^# stop: sample cap 3$' "$o"
rc=$(PLUG_MAXBYTES=400 capr -n); [ "$rc" = 0 ] && ok || bad "size cap rc $rc"
has "size stop" '^# stop: size cap 400$' "$o"
[ "$(wc -c < "$o")" -lt 800 ] && ok || bad "size cap not held: $(wc -c < "$o")"
rc=$(PLUG_MAX=3000000000 capr); [ "$rc" = 2 ] && ok || bad "10-digit cap rc $rc"
rc=$(PLUG_MAX=abc capr); [ "$rc" = 2 ] && ok || bad "non-numeric cap rc $rc"

[ ! -e "$T/adb-calls" ] && ok || bad "adb was called"
echo "plug-log-selftest: $pass ok, $fail failed"; [ $fail = 0 ]
