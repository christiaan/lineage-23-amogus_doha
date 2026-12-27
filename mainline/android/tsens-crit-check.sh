#!/bin/bash
# Verdict for patch 0240's tsens critical-threshold table (doha_android#232,
# backlog 657 phone step / 680 script). Patch 0240 adds a second table to
# /sys/kernel/debug/tsens/*/sensors: `id crit_mC crit_irq_mask crit_status`.
# docs/mainline/THERMAL.md "Reading the firmware value: patch 0240" says what
# the numbers mean; this turns them into PASS/FAIL per sensor.
#
# READ-ONLY on the phone: it mounts debugfs if missing and cats the files.
# Written at the desk, NOT yet run on the phone (needs an image with 0240).
#
# Usage: tsens-crit-check.sh run <runname>   phone (test unit, adb root)
#        tsens-crit-check.sh parse [FILE]    text of `cat tsens/*/sensors` from FILE or stdin
#        tsens-crit-check.sh selftest        fake adb, no phone
# parse reads one or more instances; a line "== <path>" starts an instance
# (without it, each crit_mC header starts the next instance). Only the second
# table (the one with the crit_mC header) is read.
# Per sensor one line "<inst> id <n> crit_mC <v> irq_mask <m> status <s> <VERDICT>":
#   OK    crit_mC >= 120000 (CRIT_MIN_MC): firmware set a sane backstop
#   LOW   0 < crit_mC < 120000: below the DT critical trips (110-125 C)
#   ZERO  crit_mC == 0         NEG  crit_mC < 0 (garbage)
#   ERR   the row says "read error <n>" (or is unparsable)
#   HOT   crit_status 1: above the critical threshold right now
#   WARN  OK but crit_irq_mask != 1 (expected: Linux masks it); does not fail
# Last line "driver change needed: yes|no|unknown": yes = a LOW/ZERO/NEG sensor,
# unknown = only ERR/HOT or no crit table at all (kernel without 0240).
# Exit 0 PASS (every sensor OK or WARN), 1 FAIL, 2 usage/guard errors, 3
# INCONCLUSIVE (nothing proven either way: adb failed, no crit table at all
# i.e. kernel without 0240 / debugfs unmounted / no tsens instance, or an
# instance whose file could not be read, so one unreadable instance is not
# silently dropped). A definite FAIL (LOW/ZERO/NEG/ERR/HOT) beats INCONCLUSIVE.
set -u
. "$(dirname "$0")/lib/doha-test.sh"

CRIT_MIN_MC=120000
TSC_READ='mountpoint -q /sys/kernel/debug || mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null
for f in /sys/kernel/debug/tsens/*/sensors; do echo "== $f"; cat "$f" 2>&1; done'

# tsc_parse: stdin -> verdict lines and the summary; rc 0 PASS, 1 FAIL, 3 INCONCLUSIVE.
tsc_parse() {
	awk -v min="$CRIT_MIN_MC" '
	function verdict(id, mc, irq, st) {
		if (mc < 0) return "NEG"
		if (mc == 0) return "ZERO"
		if (mc < min) return "LOW"
		if (st != 0) return "HOT"
		if (irq != 1) return "WARN"
		return "OK"
	}
	function sensor(v) { n++; c[v]++; if (v == "LOW" || v == "ZERO" || v == "NEG") drv = 1; if (v != "OK" && v != "WARN") bad = 1 }
	{ sub(/\r$/, "") }
	/^== / { inst = $2; intab = 0; nh++; hdr[nh] = inst; next }
	/crit_mC/ { if (inst == "") { ninst++; label = "inst" ninst } else { label = inst; got[inst] = 1 } if (!(label in seen)) { seen[label] = 1; tabs++ } intab = 1; cur = label; next }
	!intab { next }
	NF == 0 { intab = 0; next }
	/^[[:space:]]*-+[[:space:]]*$/ { next }  # "-----" separator under the header
	NF == 4 && $1 ~ /^-?[0-9]+$/ && $2 ~ /^-?[0-9]+$/ && $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ {
		v = verdict($1, $2, $3, $4)
		printf "%s id %d crit_mC %d irq_mask %d status %d %s\n", cur, $1, $2, $3, $4, v; sensor(v); next }
	$2 == "read" && $3 == "error" { printf "%s id %s %s\n", cur, $1, "read error " $4 " ERR"; sensor("ERR"); next }
	{ printf "%s unparsable row \"%s\" ERR\n", cur, $0; sensor("ERR") }
	END {
		if (n == 0) { print "INCONCLUSIVE: no crit table found: kernel without patch 0240, debugfs not mounted, no tsens instance or unreadable"; inc = 1 }
		for (i = 1; i <= nh; i++) if (!(hdr[i] in got)) { miss++; ml = ml " " hdr[i] }
		if (miss && n > 0) { print "INCONCLUSIVE: no crit table read from " miss " of " nh " instance(s):" ml; inc = 1 }
		printf "%d sensor(s) in %d table(s): OK %d, WARN %d, LOW %d, ZERO %d, NEG %d, ERR %d, HOT %d\n", n, tabs, c["OK"], c["WARN"], c["LOW"], c["ZERO"], c["NEG"], c["ERR"], c["HOT"]
		print "driver change needed: " (drv ? "yes" : ((bad || inc) ? "unknown" : "no"))
		exit bad ? 1 : (inc ? 3 : 0)
	}'
}

tsc_run() {
	local run=$1 L raw rc arc
	doha_guard || return 2
	L=$(doha_logdir "$run") || return 2
	echo "read-only: mounts debugfs if missing, cats tsens/*/sensors. Log $L"
	doha_root > /dev/null 2>&1 || echo "no adb root: debugfs may be unreadable"
	raw=$(doha_sh "$TSC_READ"); arc=$?
	printf '%s\n' "$raw" > "$L/sensors.txt"
	printf '%s\n' "$raw" | tsc_parse | tee "$L/verdict.txt"; rc=${PIPESTATUS[1]}
	# a failed adb (timeout, offline) never proves a PASS, whatever was read
	if [ "$arc" != 0 ] && [ "$rc" = 0 ]; then rc=3; echo "INCONCLUSIVE: adb shell failed (rc $arc), the read may be partial"; fi
	case $rc in
	0) doha_pass "tsens crit: every sensor has crit_mC >= $CRIT_MIN_MC"; return 0 ;;
	1) doha_fail "tsens crit: see the lines above (log $L)"; return 1 ;;
	*) echo "INCONCLUSIVE tsens crit: nothing proven, see the lines above (log $L)"; return 3 ;;
	esac
}

# ---- selftest ---------------------------------------------------------------
tsc_fake() {
	local d=$1; mkdir -p "$d/bin"; echo TESTUNIT01 > "$d/serial"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; root|wait-for-device) exit 0 ;; shell) shift ;; *) exit 0 ;; esac
case "$*" in
"id -u") echo 0 ;;
*tsens*) [ -e "$d/gone" ] && exit 1; sed 's/$/\r/' "$d/sensors" ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
tsc_tables() { # tsc_tables LABEL N ROWS... : one instance with a temp table and a crit table
	local l=$1; shift
	echo "== /sys/kernel/debug/tsens/$l/sensors"
	printf '      id  temp\n       0 31000\n       1 32000\n\n      id crit_mC crit_irq_mask crit_status\n'
	printf '%s\n' "$@"
}
tsc_selftest() {
	local t oldpath=$PATH out rc; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0
	has() { grep -qE "$1" <<< "$out" && echo ok || echo no; }
	pa() { out=$(tsc_parse; echo "rc=$?"); } # stdin
	# 1 all 120000, irq masked, quiet: PASS
	pa < <(tsc_tables 4410000.thermal-sensor '       0  120000             1           0' '       1  120000             1           0')
	doha_expect all_ok_rc "$(has 'rc=0')" ok
	doha_expect all_ok_lines "$(grep -c ' OK$' <<< "$out")" 2
	doha_expect all_ok_summary "$(has 'driver change needed: no$')" ok
	doha_expect all_ok_first_table_ignored "$(grep -c 'temp\|31000' <<< "$out")" 0
	# 2 one sensor 95000: LOW, driver change yes, rc 1
	pa < <(tsc_tables a '       0  120000 1 0' '       1   95000 1 0' '       2  125000 1 0')
	doha_expect low_rc "$(has 'rc=1')" ok
	doha_expect low_line "$(has 'sensors id 1 crit_mC 95000 irq_mask 1 status 0 LOW')" ok
	doha_expect low_driver_yes "$(has 'driver change needed: yes$')" ok
	doha_expect low_boundary_119999 "$(pa < <(tsc_tables a '0 119999 1 0'); has ' LOW$')" ok
	doha_expect boundary_120000_ok "$(pa < <(tsc_tables a '0 120000 1 0'); has ' OK$')" ok
	# 3 zero and negative
	pa < <(tsc_tables a '0 0 1 0' '1 -273000 1 0')
	doha_expect zero_line "$(has 'crit_mC 0 .* ZERO$')" ok
	doha_expect neg_line "$(has 'crit_mC -273000 .* NEG$')" ok
	doha_expect zero_neg_driver_yes "$(has 'driver change needed: yes$')" ok
	# 4 read error row: ERR, rc 1, driver change unknown
	pa < <(tsc_tables a '       0  120000 1 0' '       1 read error -22')
	doha_expect err_line "$(has 'sensors id 1 read error -22 ERR$')" ok
	doha_expect err_rc "$(has 'rc=1')" ok
	doha_expect err_unknown "$(has 'driver change needed: unknown$')" ok
	# 5 crit_status 1: HOT
	pa < <(tsc_tables a '0 120000 1 1')
	doha_expect hot_line "$(has 'status 1 HOT$')" ok
	doha_expect hot_rc "$(has 'rc=1')" ok
	# 6 irq not masked: WARN, still passes
	pa < <(tsc_tables a '0 120000 0 0')
	doha_expect warn_line "$(has 'irq_mask 0 status 0 WARN$')" ok
	doha_expect warn_rc0 "$(has 'rc=0')" ok
	# 7 two instances: per-instance labels, a bad sensor in the second is found
	pa < <({ tsc_tables 4410000.thermal-sensor '0 120000 1 0'; tsc_tables 4411000.thermal-sensor '0 120000 1 0' '1 90000 1 0'; })
	doha_expect two_tables "$(has '3 sensor\(s\) in 2 table\(s\)')" ok
	doha_expect two_label_second "$(has '^/sys/kernel/debug/tsens/4411000.thermal-sensor/sensors id 1 .* LOW$')" ok
	# 7b two instances without "==" labels: numbered
	pa < <(printf 'id crit_mC crit_irq_mask crit_status\n0 120000 1 0\n\nid crit_mC crit_irq_mask crit_status\n0 120000 1 0\n')
	doha_expect unlabeled_two "$(has '^inst2 id 0 ')" ok
	# 8 no crit table (kernel without 0240) and empty input: INCONCLUSIVE (rc 3), unknown
	pa < <(printf '== x\n      id  temp\n       0 31000\n')
	doha_expect no_table_rc "$(has 'rc=3')" ok
	doha_expect no_table_msg "$(has 'no crit table found')" ok
	doha_expect no_table_unknown "$(has 'driver change needed: unknown$')" ok
	pa < /dev/null; doha_expect empty_rc "$(has 'rc=3')" ok
	# 8b an unreadable instance must not be dropped: the readable one passes alone
	pa < <({ tsc_tables a '0 120000 1 0'; echo '== /sys/kernel/debug/tsens/b/sensors'; echo 'cat: /sys/kernel/debug/tsens/b/sensors: Permission denied'; })
	doha_expect unreadable_inst_rc "$(has 'rc=3')" ok
	doha_expect unreadable_inst_msg "$(has 'INCONCLUSIVE: no crit table read from 1 of 2 instance')" ok
	doha_expect unreadable_inst_not_pass "$(grep -c 'rc=0' <<< "$out")" 0
	# 8c a definite LOW still FAILs next to an unreadable instance
	pa < <({ tsc_tables a '0 95000 1 0'; echo '== /sys/kernel/debug/tsens/b/sensors'; echo 'cat: x: Permission denied'; })
	doha_expect low_beats_inconclusive "$(has 'rc=1')" ok
	# 8d no tsens instance at all: the glob stays literal and cat fails
	pa < <(printf '== /sys/kernel/debug/tsens/*/sensors\ncat: /sys/kernel/debug/tsens/*/sensors: No such file or directory\n')
	doha_expect no_instance_rc "$(has 'rc=3')" ok
	# 9 CRLF input (adb shell) and an unparsable row
	pa < <(tsc_tables a '0 120000 1 0' | sed 's/$/\r/'); doha_expect crlf_ok "$(has 'rc=0')" ok
	pa < <(tsc_tables a '0 120000 oops 0'); doha_expect junk_row_err "$(has 'unparsable row .* ERR$')" ok
	# 9b real p1223q-1 output (slope/offset table first, dashed separator rows): 16 x 204700 mC = PASS
	pa < "$(dirname "$0")/fixtures/tsens-sensors-p1223q-1.txt"
	doha_expect real_rc "$(has 'rc=0')" ok
	doha_expect real_ok_lines "$(grep -c 'crit_mC 204700 irq_mask 1 status 0 OK$' <<< "$out")" 16
	doha_expect real_summary "$(has '^16 sensor\(s\) in 1 table\(s\): OK 16, WARN 0, LOW 0, ZERO 0, NEG 0, ERR 0, HOT 0')" ok
	doha_expect real_no_err "$(grep -c 'ERR' <<< "$out" | awk '{print ($1>1)}')" 0
	doha_expect real_driver_no "$(has 'driver change needed: no$')" ok
	# 10 parse mode of the script: file argument and stdin
	tsc_tables a '0 95000 1 0' > "$t/in.txt"
	out=$(bash "$0" parse "$t/in.txt"; echo "rc=$?"); doha_expect parse_file_rc "$(has 'rc=1')" ok
	out=$(bash "$0" parse < "$t/in.txt"; echo "rc=$?"); doha_expect parse_stdin_low "$(has ' LOW$')" ok
	# 11 run against the fake adb: PASS, log written, only reads and the debugfs mount
	tsc_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_LOGS=$t/logs DOHA_ROOT_SLEEP=0; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	tsc_tables a '0 120000 1 0' '1 125000 1 0' > "$t/sensors"; : > "$t/log"
	out=$( DOHA_PASS=0 DOHA_FAIL=0; tsc_run ok1; echo "rc=$?" )
	doha_expect run_pass_rc "$(has 'rc=0')" ok
	doha_expect run_pass_line "$(has '^PASS tsens crit: every sensor')" ok
	doha_expect run_logs "$([ -s "$t/logs/ok1/sensors.txt" ] && [ -s "$t/logs/ok1/verdict.txt" ] && echo ok)" ok
	doha_expect run_reads_only "$(grep -cE ' >|>>|setprop|svc |settings put|tee |rm |kill' "$t/log")" 0
	doha_expect run_only_debugfs_mount "$(grep -c 'mount -t debugfs' "$t/log" | awk '{print ($1>0)}')" 1
	tsc_tables a '0 120000 1 0' '1 80000 1 0' > "$t/sensors"
	out=$( DOHA_PASS=0 DOHA_FAIL=0; tsc_run low1; echo "rc=$?" )
	doha_expect run_low_rc "$(has 'rc=1')" ok
	doha_expect run_low_line "$(has 'LOW$')" ok
	doha_expect run_low_driver "$(has 'driver change needed: yes')" ok
	touch "$t/gone"; out=$( DOHA_PASS=0 DOHA_FAIL=0; tsc_run gone1 2>&1; echo "rc=$?" )
	doha_expect run_unreadable_inconclusive "$(has 'rc=3')" ok
	doha_expect run_unreadable_msg "$(has 'INCONCLUSIVE tsens crit')" ok
	doha_expect run_unreadable_no_pass "$(has '^PASS')" no
	rm "$t/gone"
	printf '== /sys/kernel/debug/tsens/b/sensors\ncat: x: Permission denied\n' > "$t/sensors"
	out=$( DOHA_PASS=0 DOHA_FAIL=0; tsc_run perm1 2>&1; echo "rc=$?" )
	doha_expect run_permission_denied_rc3 "$(has 'rc=3')/$(has '^PASS')" ok/no
	PATH=$oldpath
	doha_refusal_case tsens-crit-check.sh "$0" run selftestrun
	rm -rf "$t"; doha_summary "tsens-crit-check.sh selftest"
}

case ${1:-} in
selftest) doha_int_default "$@"; tsc_selftest; exit $? ;;
run) [ -n "${2:-}" ] || { echo "usage: $0 run <runname>" >&2; exit 2; }
	tsc_run "$2"; exit $? ;;
parse) if [ -n "${2:-}" ]; then tsc_parse < "$2"; else tsc_parse; fi; exit $? ;;
*) echo "usage: $0 run <runname> | parse [FILE] | selftest" >&2; exit 2 ;;
esac
