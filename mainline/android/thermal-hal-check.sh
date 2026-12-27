#!/bin/bash
# Phone check for the clean-room thermal HAL (doha_android#232, backlog 649).
# Written at the desk, NOT yet run on the phone: no image has carried the HAL.
# Read-only: it only reads service lists, dumpsys, /sys/class/thermal,
# /sys/class/power_supply, dmesg and logcat over adb. Drives only the test
# unit (doha_guard).
#
# What the HAL is (PR 671, branch thermal-hal-wiring-631): the PRODUCT_PACKAGE
# thermal-hal-open (/vendor/bin/hw/thermal-hal-open, SELinux domain
# hal_thermal_default) registers android.hardware.thermal.IThermal/default and
# reads /sys/class/thermal (the battery from power_supply). Its dumpsys prints
# one line per entry: "<name> type=<n> <value> C <severity> ...".
#
# Lines (each PASS, FAIL or INCONCLUSIVE; exit 1 if any FAIL, else 3 if any
# INCONCLUSIVE, 2 for usage/guard errors). INCONCLUSIVE = the input could not
# be read (adb failed or timed out, dmesg "Operation not permitted" or empty,
# tombstones unreadable): that never counts as a PASS.
#   service  `service list` shows android.hardware.thermal.IThermal/default
#   temps    the dumpsys (or, if empty, `cmd thermalservice list`) has entries
#   match    every HAL entry has a /sys zone and is within 2 C of it, or
#            between the zone's samples taken right before and after the
#            dump, or within 2 C of either (matched
#            by name = zone type, else all by position when no name agrees and
#            the counts are equal; the battery against power_supply type
#            Battery). An entry without a zone, or a zone whose temp is
#            unreadable ("unknown"), is a FAIL; no match at all too.
#   avc      no "avc: denied" for scontext hal_thermal_default (dmesg, logcat)
#   crash    no crash/tombstone/death line for thermal-hal-open
#
# Usage: thermal-hal-check.sh run <runname>
#        thermal-hal-check.sh selftest        (fake adb, no phone)
# Env: THC_TOL_C (default 2), THC_SVC (default
# android.hardware.thermal.IThermal/default), THC_DOMAIN (default
# hal_thermal_default), THC_BIN (default thermal-hal-open).
# Log: ~/doha/mainline/logs/<runname>/thermal-hal.txt (raw replies).
set -u
. "$(dirname "$0")/lib/doha-test.sh"

THC_TOL_C=${THC_TOL_C:-2}
THC_SVC=${THC_SVC:-android.hardware.thermal.IThermal/default}
THC_DOMAIN=${THC_DOMAIN:-hal_thermal_default}
THC_BIN=${THC_BIN:-thermal-hal-open}

# thc_entries: dumpsys text on stdin; prints "name value" per entry. Takes the
# HAL's own format and `cmd thermalservice` ("mValue=36.5, mType=0, mName=cpu1").
thc_entries() {
	awk '
	/^[A-Za-z0-9_.-]+ +type=-?[0-9]+ +-?[0-9.]+ C / { print $1, $3; next }
	/mValue=-?[0-9.]+/ && /mName=/ {
		v = $0; sub(/.*mValue=/, "", v); sub(/[,}].*/, "", v)
		n = $0; sub(/.*mName=/, "", n); sub(/[,} ].*/, "", n)
		print n, v }'
}

# thc_service_verdict <service list text>
thc_service_verdict() {
	if grep -qF "$THC_SVC" <<< "$1"; then echo "PASS service: $THC_SVC is registered"
	else echo "FAIL service: $THC_SVC not in service list"; fi
}

# thc_temps_verdict <entries "name value" lines>
thc_temps_verdict() {
	local n; n=$(grep -c . <<< "$1")
	if [ "$n" -ge 1 ]; then echo "PASS temps: $n entries"
	else echo "FAIL temps: no temperatures (dumpsys and cmd thermalservice gave none)"; fi
}

# thc_match_verdict <entries> <zones "type mC" lines> <battery dC or empty>
#   [zones read after the dump] [battery after]
# The zones are sampled right before AND right after the HAL dump (the dump
# is not atomic with the sysfs reads, and a CPU zone moves several C in
# seconds): an entry passes when it is within THC_TOL_C of either sample or
# between them. Without the second sample the first stands for both.
# PASS only when EVERY HAL entry is matched (by name, or all by position when
# no name agrees and the counts are equal) and within tolerance. The HAL has
# one entry per tsens zone plus the battery and no skin entry (PR 671), so an
# entry without a /sys zone is a fault, not a design case. A zone whose temp
# is unreadable is "unknown", not 0 C.
thc_match_verdict() {
	awk -v tol="$THC_TOL_C" -v bat="$3" -v bat2="${5:-$3}" '
	# kernel zone types are "<name>-thermal" (cpu4-thermal, mdm-core-thermal);
	# the HAL reports "<name>" and calls mdm-core "modem" (THERMAL.md table)
	function norm(s) { s = tolower(s); sub(/-thermal$/, "", s); gsub(/[^a-z0-9]/, "", s); if (s == "mdmcore") s = "modem"; return s }
	FNR == 1 { f++ }
	f == 1 { if ($0 != "") { en[++ne] = $1; ev[ne] = $2 } next }
	f == 2 { if ($0 != "") { zt[++nz] = $1; zk[nz] = ($2 ~ /^-?[0-9]+$/); zv[nz] = $2 / 1000 } next }
	{ if ($0 != "") { n2++; zw[n2] = ($2 ~ /^-?[0-9]+$/) ? $2 / 1000 : "" } }
	END {
		if (bat != "") { zt[++nz] = "battery"; zk[nz] = 1; zv[nz] = bat / 10; zw[++n2] = (bat2 != "") ? bat2 / 10 : bat / 10 }
		for (i = 1; i <= ne; i++) { mz[i] = 0
			for (j = 1; j <= nz; j++) if (norm(zt[j]) == norm(en[i])) { mz[i] = j; break }
			if (mz[i]) named++ }
		if (!named && ne == nz && ne > 0) { by = " by position"; for (i = 1; i <= ne; i++) mz[i] = i }
		for (i = 1; i <= ne; i++) { m = mz[i]
			if (!m) { unm++; um = um " " en[i]; continue }
			if (!zk[m]) { unk++; uk = uk " " en[i]; continue }
			lo = zv[m]; hi = lo
			if (n2 == nz && zw[m] != "") { if (zw[m] < lo) lo = zw[m]; if (zw[m] > hi) hi = zw[m] }
			d = 0; if (ev[i] < lo) d = lo - ev[i]; else if (ev[i] > hi) d = ev[i] - hi
			cmp++
			if (d > tol) { bad++
				if (lo == hi) rng = sprintf("%.1f", lo); else rng = sprintf("%.1f..%.1f", lo, hi)
				msg = msg sprintf(" %s hal=%.1f sys=%s;", en[i], ev[i], rng) } }
		if (!cmp && !unk) { print "FAIL match: no HAL entry matches a /sys zone (" ne " entries, " nz " zones): nothing compared"; exit }
		if (bad || unm || unk) {
			out = "FAIL match:"
			if (bad) out = out " " bad " of " cmp " beyond " tol " C:" msg
			if (unm) out = out " " unm " of " ne " HAL entries without a /sys zone:" um ";"
			if (unk) out = out " unknown (temp unreadable, not compared) for:" uk ";"
			print out
		} else print "PASS match: " cmp " entries within " tol " C of /sys" by
	}' <(printf '%s\n' "$1") <(printf '%s\n' "$2") <(printf '%s\n' "${4:-$2}")
}

# thc_unreadable <text> <adb rc> [dmesg|logcat]: 0 when the text cannot be
# proof: adb failed, empty, or no line of the kind the log must have. A log is
# readable only if it holds a real log line (dmesg: a "[  12.345678]" kernel
# timestamp; logcat: its "--------- beginning of" header or a "MM-DD
# HH:MM:SS.mmm pid tid P" line). Refusal text (usage, "Permission denied",
# "Operation not permitted") is judged by that absence alone, not by length
# (a refusal can run to many lines), and is ignored in a readable log:
# p1225-r1's dmesg and logcat both hold init lines such as "failed: ...
# Operation not permitted".
thc_unreadable() {
	[ "${2:-0}" != 0 ] || [ -z "$1" ] && return 0
	case ${3:-logcat} in
	dmesg) grep -qE '^\[ *[0-9]+\.[0-9]+\]' <<< "$1" ;;
	*) grep -qE '^--------- beginning of |^[0-9]{2}-[0-9]{2} [0-9:.]+ +[0-9]+ +[0-9]+ [VDIWEF] ' <<< "$1" ;;
	esac && return 1
	return 0
}

# thc_avc_verdict <dmesg text> <logcat text> [dmesg rc] [logcat rc]
# A denial found in whatever was readable is a FAIL; "none" needs both logs.
thc_avc_verdict() {
	local d; d=$(grep 'avc: *denied' <<< "$1
$2" | grep "scontext=u:r:$THC_DOMAIN:" | sort -u)
	if [ -n "$d" ]; then echo "FAIL avc: $(grep -c . <<< "$d") denial(s) for $THC_DOMAIN: $(head -1 <<< "$d" | cut -c1-160)"
	elif thc_unreadable "$1" "${3:-0}" dmesg && ! thc_unreadable "$2" "${4:-0}" && grep -q 'beginning of kernel' <<< "$2"; then
		# no root: logcat -b all carries the kernel buffer (auditd lines). The
		# ring rotates, so early denials may be gone: only a buffer that still
		# starts at boot (kernel banner present) rules them out
		if grep -qE 'Booting Linux|Linux version' <<< "$2"; then
			echo "PASS avc: no denial for $THC_DOMAIN (dmesg unreadable, checked logcat's kernel buffer)"
		else echo "INCONCLUSIVE avc: no denial in logcat's kernel buffer (dmesg unreadable), but it has no boot marker (Booting Linux / Linux version): the ring rotated, early denials may be lost"; fi
	elif thc_unreadable "$1" "${3:-0}" dmesg; then echo "INCONCLUSIVE avc: dmesg unreadable (adb failure, empty or not permitted), so no denial was ruled out"
	elif thc_unreadable "$2" "${4:-0}" logcat; then echo "INCONCLUSIVE avc: logcat unreadable (adb failure or empty), so no denial was ruled out"
	else echo "PASS avc: no denial for $THC_DOMAIN"; fi
}

# thc_crash_verdict <logcat crash/main/system text> <tombstone scan output>
# [logcat rc]. The tombstone scan ends in THC_TOMB_OK (directory listed) or
# THC_TOMB_UNREADABLE; without the OK marker (adb error, no root) the
# tombstones were not looked at.
thc_crash_verdict() {
	local c tl
	tl=$(grep -vE '^THC_TOMB_' <<< "$2")
	c=$(grep -F "$THC_BIN" <<< "$1" | grep -E 'Fatal signal|SIG[A-Z]+|crash|died|killed|exited|tombstone|panicked|backtrace' | head -2)
	[ -n "$tl" ] && c="$c ${tl}"
	c=$(echo "$c" | sed 's/^ *//')
	if [ -n "$c" ]; then echo "FAIL crash: $(echo "$c" | head -1 | cut -c1-160)"
	elif thc_unreadable "$1" "${3:-0}" logcat; then echo "INCONCLUSIVE crash: logcat unreadable (adb failure or empty), so no crash was ruled out"
	elif ! grep -qx THC_TOMB_OK <<< "$2"; then echo "INCONCLUSIVE crash: /data/tombstones unreadable (needs adb root), so no tombstone was ruled out"
	else echo "PASS crash: no crash, death or tombstone line for $THC_BIN"; fi
}

THC_ZONES='for z in /sys/class/thermal/thermal_zone*; do [ -d "$z" ] && { t=$(cat $z/type 2>/dev/null); echo "${t:-unknown} $(cat $z/temp 2>/dev/null)"; }; done'
# shellcheck disable=SC2016 # runs on the phone
THC_BATT='for d in /sys/class/power_supply/*; do [ "$(cat $d/type 2>/dev/null)" = Battery ] && { cat $d/temp 2>/dev/null; break; }; done'

# thc_sample <phone command...>: ONE adb shell call that reads the zones and
# the battery, runs the command, and reads them again. Sets $zones, $bat
# (before), $zones2, $bat2 (after), $dump (the command's output) and
# $r_zones (adb rc). Phone-side: only sh, cat and echo, no arithmetic.
thc_sample() {
	local o
	o=$(AT=60 doha_sh "$THC_ZONES; echo THC_BAT \$($THC_BATT); echo THC_SEP; $*; echo THC_SEP; $THC_ZONES; echo THC_BAT \$($THC_BATT)"); r_zones=$?
	zones=$(awk '/^THC_SEP$/ { exit } !/^THC_BAT/' <<< "$o")
	bat=$(awk '/^THC_SEP$/ { exit } /^THC_BAT/ { print $2 }' <<< "$o" | tr -cd '0-9-')
	dump=$(awk '/^THC_SEP$/ { n++; next } n == 1' <<< "$o")
	zones2=$(awk '/^THC_SEP$/ { n++; next } n == 2 && !/^THC_BAT/' <<< "$o")
	bat2=$(awk '/^THC_SEP$/ { n++; next } n == 2 && /^THC_BAT/ { print $2 }' <<< "$o" | tr -cd '0-9-')
}

thc_run() {
	local run=$1 L svc dump ent zones zones2 bat bat2 logs crash tomb v rc=0 inc=0 r_svc r_dump r_zones r_dm r_lc r_cr
	local dm lc
	L=$(doha_rundir "$run") || return 2
	doha_root > /dev/null 2>&1 || echo "no adb root: dmesg/tombstones may be unreadable (then avc/crash are INCONCLUSIVE)"
	svc=$(doha_sh service list); r_svc=$?
	thc_sample dumpsys "$THC_SVC"; r_dump=$r_zones
	ent=$(thc_entries <<< "$dump")
	if [ -z "$ent" ]; then thc_sample cmd thermalservice list; r_dump=$((r_dump + r_zones)); ent=$(thc_entries <<< "$dump"); fi
	dm=$(AT=60 doha_sh "dmesg 2>&1"); r_dm=$?
	lc=$(AT=60 doha_sh "logcat -d -b all 2>&1"); r_lc=$?
	crash=$(AT=60 doha_sh "logcat -d -b crash,main,system 2>&1"); r_cr=$?
	tomb=$(doha_sh "if ls /data/tombstones >/dev/null 2>&1; then grep -l $THC_BIN /data/tombstones/* 2>/dev/null; echo THC_TOMB_OK; else echo THC_TOMB_UNREADABLE; fi")
	{ echo "== service list"; echo "$svc"; echo "== dumpsys"; echo "$dump"; echo "== zones (before dump)"; echo "$zones"; echo "== zones (after dump)"; echo "$zones2"; echo "== battery temp (before, after)"; echo "$bat"; echo "$bat2"; } | doha_redact > "$L/thermal-hal.txt"
	# an adb failure on the input of a line makes that line INCONCLUSIVE, not FAIL or PASS
	for v in "$(if [ "$r_svc" != 0 ]; then echo "INCONCLUSIVE service: adb failed (rc $r_svc)"; else thc_service_verdict "$svc"; fi)" \
		"$(if [ "$r_dump" != 0 ] && [ -z "$ent" ]; then echo "INCONCLUSIVE temps: adb failed (rc $r_dump)"; else thc_temps_verdict "$ent"; fi)" \
		"$(if { [ "$r_dump" != 0 ] && [ -z "$ent" ]; } || [ "$r_zones" != 0 ]; then echo "INCONCLUSIVE match: adb failed (dumpsys rc $r_dump, zones rc $r_zones)"; else thc_match_verdict "$ent" "$zones" "$bat" "$zones2" "$bat2"; fi)" \
		"$(thc_avc_verdict "$dm" "$lc" "$r_dm" "$r_lc")" "$(thc_crash_verdict "$crash" "$tomb" "$r_cr")"; do
		echo "$v"; case $v in FAIL*) rc=1 ;; INCONCLUSIVE*) inc=1 ;; esac
	done
	[ "$rc" = 0 ] && [ "$inc" = 1 ] && rc=3
	return $rc
}

# ---- selftest ---------------------------------------------------------------
thc_fake() {
	local t=$1; doha_fake_adb "$t"
	cat > "$t/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")")
echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in
devices) printf 'List of devices attached\r\nTESTUNIT01\tdevice\r\n\r\n'; exit 0 ;;
shell) shift ;;
*) exit 0 ;;
esac
case "$*" in
*THC_SEP*) cat "$d/zones"; echo THC_BAT "$(cat "$d/bat")"; echo THC_SEP
	case "$*" in *"cmd thermalservice"*) cat "$d/tsvc" 2>/dev/null ;; *) cat "$d/dumpsys" 2>/dev/null ;; esac
	echo THC_SEP; cat "$d/zones2" 2>/dev/null || cat "$d/zones"; echo THC_BAT "$(cat "$d/bat2" 2>/dev/null || cat "$d/bat")" ;;
"service list") cat "$d/svclist" ;;
dumpsys*) cat "$d/dumpsys" 2>/dev/null ;;
"cmd thermalservice list") cat "$d/tsvc" 2>/dev/null ;;
*thermal_zone*) cat "$d/zones" ;;
*power_supply*) cat "$d/bat" ;;
"id -u") echo 0 ;;
*dmesg*) [ -e "$d/dmgone" ] && exit 255; cat "$d/dmesg" 2>/dev/null ;;
*"logcat -d -b crash"*) [ -e "$d/crgone" ] && exit 255; cat "$d/crash" 2>/dev/null ;;
*"logcat -d -b all"*) cat "$d/logall" 2>/dev/null ;;
*tombstones*) if [ -e "$d/tombbad" ]; then echo THC_TOMB_UNREADABLE; else cat "$d/tomb" 2>/dev/null; echo THC_TOMB_OK; fi ;;
esac
exit 0
FAKE
	chmod +x "$t/bin/adb"
	echo "  17: android.hardware.thermal.IThermal/default: [android.hardware.thermal.IThermal]" > "$t/svclist"
	{ printf 'cpu1       type=0   36.5 C NONE      thresholds: SEVERE=90\n'
	  printf 'gpu        type=1   40.0 C NONE      thresholds: SEVERE=90\n'
	  printf 'battery    type=2   27.3 C NONE      thresholds: none\n'; } > "$t/dumpsys"
	printf 'cpu1 37000\ngpu 40500\n' > "$t/zones"; echo 275 > "$t/bat"
	echo '[    0.000000] Booting Linux on physical CPU 0x0' > "$t/dmesg"
	echo '01-01 00:00:01.000  1  1 I init: started' > "$t/logall"
	echo '01-01 00:00:01.000  1  1 I init: started' > "$t/crash"; : > "$t/tomb"
}

thc_selftest() {
	local t out r oldpath=$PATH; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0; export DOHA_LOGS=$t/logs; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	export DOHA_ROOT_SLEEP=0
	thc_fake "$t"; PATH=$t/bin:$PATH; doha_serial || { PATH=$oldpath; rm -rf "$t"; return 1; }
	has() { grep -q "$1" <<< "$out" && echo y || echo n; }
	go() { rm -rf "$t/logs"; out=$(thc_run "$1" 2>&1; echo "rc=$?"); }
	go good; doha_expect good_all "$(grep -c '^PASS' <<< "$out")/$(has rc=0)" 5/y
	doha_expect good_logged "$([ -s "$t/logs/good/thermal-hal.txt" ] && echo y)" y
	doha_expect good_readonly "$(grep -cE 'shell (rm|echo|mount|setprop|svc|start|stop|kill)|tee |> /' "$t/log")" 0
	echo "  9: other" > "$t/svclist"; go nosvc
	doha_expect nosvc "$(has 'FAIL service')/$(has rc=1)" y/y
	: > "$t/dumpsys"; go empty; doha_expect empty_fails "$(has 'FAIL temps')/$(has 'FAIL match')" y/y
	printf 'Temperature{mValue=37.0, mType=0, mName=cpu1, mStatus=0}\nTemperature{mValue=40.5, mType=1, mName=gpu, mStatus=0}\n' > "$t/tsvc"
	go viatsvc; doha_expect thermalservice_fallback "$(has 'PASS temps: 2')/$(has 'PASS match: 2')" y/y
	printf 'cpu1       type=0   36.5 C NONE\ngpu        type=1   45.0 C NONE\n' > "$t/dumpsys"
	go off; doha_expect mismatch_3C "$(has 'FAIL match: 1 of 2 beyond 2 C: gpu hal=45.0 sys=40.5')/$(has rc=1)" y/y
	printf 'cpu1       type=0   38.9 C NONE\n' > "$t/dumpsys"
	go edge; doha_expect within_tol "$(has 'PASS match')" y
	printf 'foo        type=0   37.0 C NONE\nbar        type=0   40.0 C NONE\nbaz        type=2   27.5 C NONE\n' > "$t/dumpsys"
	go pos; doha_expect by_position "$(has 'PASS match: 3 entries within 2 C of /sys by position')" y
	printf 'foo        type=0   37.0 C NONE\n' > "$t/dumpsys"
	go nomatch; doha_expect nothing_compared "$(has 'FAIL match: no HAL entry matches')" y
	printf 'cpu1       type=0   37.0 C NONE\nbogus      type=0   50.0 C NONE\nbattery    type=2   27.5 C NONE\n' > "$t/dumpsys"
	go partial; doha_expect partial_match_fails "$(has 'FAIL match: 1 of 3 HAL entries without a /sys zone: bogus')/$(has 'PASS match')/$(has rc=1)" y/n/y
	printf 'cpu1       type=0   37.0 C NONE\ngpu        type=1   40.0 C NONE\n' > "$t/dumpsys"
	printf 'cpu1 37000\ngpu \n' > "$t/zones"
	go unreadable; doha_expect unreadable_zone_unknown "$(has 'FAIL match: unknown (temp unreadable, not compared) for: gpu')/$(has 'beyond')/$(has rc=1)" y/n/y
	printf 'cpu1 37000\ngpu 40500\n' > "$t/zones"
	cp "$t/tsvc" "$t/dumpsys"; : > "$t/tsvc"
	printf '[    5.000000] avc: denied { read } scontext=u:r:shell:s0 tcontext=u:object_r:x:s0\n' > "$t/dmesg"
	go avcother; doha_expect avc_other_domain_ignored "$(has 'PASS avc')" y
	printf 'type=1400 avc: denied { read } for comm="thermal-hal-ope" scontext=u:r:hal_thermal_default:s0 tcontext=u:object_r:sysfs:s0\n' > "$t/dmesg"
	go avc; doha_expect avc_denial "$(has 'FAIL avc: 1 denial')/$(has rc=1)" y/y
	echo '[    0.000000] Booting Linux on physical CPU 0x0' > "$t/dmesg"; echo 'DEBUG : Fatal signal 11 (SIGSEGV) >>> /vendor/bin/hw/thermal-hal-open <<<' > "$t/crash"
	go crash; doha_expect crash_log "$(has 'FAIL crash')/$(has rc=1)" y/y
	printf '01-01 00:00:01.000  1  1 I init: started\n01-01 00:00:02.000  9  9 F DEBUG : Fatal signal 6 (SIGABRT) >>> /system/bin/other <<<\n' > "$t/crash"
	go crashother; doha_expect crash_other_ignored "$(has 'PASS crash')" y
	echo '01-01 00:00:01.000  1  1 I init: started' > "$t/crash"; echo /data/tombstones/tombstone_03 > "$t/tomb"
	go tomb; doha_expect tombstone "$(has 'FAIL crash: /data/tombstones/tombstone_03')" y
	# false-PASS paths: unreadable input is INCONCLUSIVE (rc 3), never PASS
	echo "  17: $THC_SVC: [x]" > "$t/svclist"; : > "$t/tomb"; : > "$t/dmesg"
	go dmempty; doha_expect dmesg_empty_inconclusive "$(has 'INCONCLUSIVE avc')/$(has 'PASS avc')/$(has rc=3)" y/n/y
	echo 'dmesg: klogctl: Operation not permitted' > "$t/dmesg"
	go dmperm; doha_expect dmesg_not_permitted_inconclusive "$(has 'INCONCLUSIVE avc')/$(has 'PASS avc')/$(has rc=3)" y/n/y
	printf 'type=1400 avc: denied { read } scontext=u:r:hal_thermal_default:s0 tcontext=u:object_r:sysfs:s0\n' > "$t/dmesg"
	echo 'dmesg: klogctl: Operation not permitted' > "$t/logall"
	go dmdeny_plus_perm; doha_expect denial_beats_inconclusive "$(has 'FAIL avc')/$(has rc=1)" y/y
	echo '[    0.000000] Booting Linux on physical CPU 0x0' > "$t/dmesg"; : > "$t/logall"
	go lcempty; doha_expect logcat_empty_inconclusive "$(has 'INCONCLUSIVE avc: logcat')/$(has rc=3)" y/y
	echo '01-01 00:00:01.000  1  1 I init: started' > "$t/logall"
	touch "$t/tombbad"; go tombbad; doha_expect tombstones_unreadable_inconclusive "$(has 'INCONCLUSIVE crash: /data/tombstones')/$(has 'PASS crash')/$(has rc=3)" y/n/y
	rm "$t/tombbad"; : > "$t/crash"
	go crempty; doha_expect crash_log_empty_inconclusive "$(has 'INCONCLUSIVE crash: logcat')/$(has rc=3)" y/y
	echo '01-01 00:00:01.000  1  1 I init: started' > "$t/crash"
	touch "$t/dmgone"; go dmadb; doha_expect dmesg_adb_fail_inconclusive "$(has 'INCONCLUSIVE avc')/$(has 'PASS avc')" y/n; rm "$t/dmgone"
	touch "$t/crgone"; go cradb; doha_expect crash_adb_fail_inconclusive "$(has 'INCONCLUSIVE crash')/$(has 'PASS crash')" y/n; rm "$t/crgone"
	# p1225-r1: real zone types end in -thermal, mdm-core is the HAL's "modem"
	printf 'cpu1       type=0   36.5 C NONE\ngpu        type=1   40.0 C NONE\nmodem      type=12  30.1 C NONE\nbattery    type=2   27.3 C NONE\n' > "$t/dumpsys"
	printf 'cpu1-thermal 37000\ngpu-thermal 40500\nmdm-core-thermal 30100\npmi632-charger 23200\n' > "$t/zones"
	go suffix; doha_expect zone_thermal_suffix "$(has 'PASS match: 4 entries within 2 C of /sys$')/$(has rc=0)" y/y
	# p1225-r1: readable logs that merely contain "Operation not permitted" /
	# "Permission denied" lines (init) are data, not a refusal
	{ echo '[   12.084306] init: Command chmod 0444 /sys/fs/selinux/policy failed: fchmodat() failed: Operation not permitted'
	  echo '[   12.1] init: write failed: Permission denied'; echo '[   13.0] booted'; echo '[   14.0] more'; } > "$t/dmesg"
	{ echo '01-01 00:00:01.000  1  1 W init: Command chmod failed: fchmodat() failed: Operation not permitted'
	  echo '01-01 00:00:02.000  1  1 W init: write failed: Permission denied'; } > "$t/crash"; cp "$t/crash" "$t/logall"
	go lines_in_log; doha_expect not_permitted_inside_log "$(has 'PASS avc: no denial for hal_thermal_default$')/$(has 'PASS crash')/$(has rc=0)" y/y/y
	# no root: dmesg refused, logcat's kernel buffer stands in (and still catches a denial)
	echo 'dmesg: klogctl: Permission denied' > "$t/dmesg"
	{ echo '--------- beginning of kernel'; echo '02-20 12:18:13.662 0 0 I : Booting Linux'; echo '02-20 12:18:30.000 0 0 I auditd : type=1400 avc: denied { read } scontext=u:r:shell:s0 tcontext=u:object_r:x:s0'; } > "$t/logall"
	go dmlc; doha_expect dmesg_refused_logcat_kernel "$(has 'PASS avc: .*checked logcat.s kernel buffer')/$(has rc=0)" y/y
	echo '02-20 12:18:31.000 0 0 I auditd : type=1400 avc: denied { read } scontext=u:r:hal_thermal_default:s0 tcontext=u:object_r:sysfs:s0' >> "$t/logall"
	go dmlc2; doha_expect dmesg_refused_logcat_denial "$(has 'FAIL avc')/$(has rc=1)" y/y
	# a longer refusal (usage + Permission denied, more than 3 lines) is still no log
	printf 'usage: dmesg [-C] [-c]\n  -r raw\n  -w wait\n  -x decode\ndmesg: klogctl: Permission denied\n' > "$t/dmesg"
	: > "$t/logall"; go dmlong; doha_expect long_refusal_dmesg_unreadable "$(has 'PASS avc')/$(has rc=3)" n/y
	printf 'Usage: logcat [options]\n  -d dump\n  -b buffer\n  -v fmt\nlogcat: Permission denied\n' > "$t/logall"
	echo '[    0.000000] Booting Linux on physical CPU 0x0' > "$t/dmesg"
	go lclong; doha_expect long_refusal_logcat_unreadable "$(has 'INCONCLUSIVE avc: logcat')/$(has rc=3)" y/y
	cp "$t/logall" "$t/crash"; go crlong; doha_expect long_refusal_crash_unreadable "$(has 'INCONCLUSIVE crash: logcat')/$(has 'PASS crash')" y/n
	# no root, logcat kernel buffer rotated past boot: no PASS, INCONCLUSIVE (rc 3)
	echo 'dmesg: klogctl: Permission denied' > "$t/dmesg"
	printf -- '--------- beginning of kernel\n02-20 12:18:30.000 0 0 I auditd : type=1400 avc: denied { read } scontext=u:r:shell:s0 tcontext=u:object_r:x:s0\n' > "$t/logall"
	echo '01-01 00:00:01.000  1  1 I init: started' > "$t/crash"
	go lcrot; doha_expect logcat_kernel_no_boot_marker_inconclusive "$(has 'INCONCLUSIVE avc: .*no boot marker')/$(has 'PASS avc')/$(has rc=3)" y/n/y
	echo '01-01 00:00:01.000  1  1 I init: started' > "$t/logall"; echo '[    0.000000] Booting Linux on physical CPU 0x0' > "$t/dmesg"
	echo '01-01 00:00:01.000  1  1 I init: started' > "$t/crash"
	# HAL read between two zone samples (p1225-r1: cpu7 hal 32.6, sysfs 35.9 read later)
	printf 'cpu1       type=0   36.5 C NONE\ngpu        type=1   40.0 C NONE\nbattery    type=2   27.3 C NONE\n' > "$t/dumpsys"
	printf 'cpu1 40000\ngpu 40500\n' > "$t/zones"; printf 'cpu1 33000\ngpu 40500\n' > "$t/zones2"
	go between; doha_expect hal_between_samples "$(has 'PASS match: 3 entries')/$(has rc=0)" y/y
	printf 'cpu1 41000\ngpu 40500\n' > "$t/zones"; printf 'cpu1 38000\ngpu 40500\n' > "$t/zones2"
	go tol2; doha_expect hal_within_tol_of_one_sample "$(has 'PASS match')" y
	printf 'cpu1 45000\ngpu 40500\n' > "$t/zones"; printf 'cpu1 43000\ngpu 40500\n' > "$t/zones2"
	go outside; doha_expect hal_outside_both_samples "$(has 'FAIL match: 1 of 3 beyond 2 C: cpu1 hal=36.5 sys=43.0..45.0')/$(has rc=1)" y/y
	printf 'cpu1 37000\ngpu 40500\n' > "$t/zones"; rm -f "$t/zones2"
	printf 'cpu1 37000\ngpu 40500\n' > "$t/zones"
	printf 'cpu1       type=0   36.5 C NONE      thresholds: SEVERE=90\ngpu        type=1   40.0 C NONE      thresholds: SEVERE=90\nbattery    type=2   27.3 C NONE      thresholds: none\n' > "$t/dumpsys"
	go good2; doha_expect good_again "$(grep -c '^PASS' <<< "$out")/$(has rc=0)" 5/y
	PATH=$oldpath
	doha_refusal_case thermal-hal-check.sh "$0" run selftestrun
	rm -rf "$t"; doha_summary "thermal-hal-check.sh selftest"
}

case ${1:-} in
selftest) doha_int_default "$@"; thc_selftest; exit $? ;;
run) [ -n "${2:-}" ] || { echo "usage: $0 run <runname> | selftest" >&2; exit 2; }
	doha_guard || exit 2; thc_run "$2"; exit $? ;;
*) echo "usage: $0 run <runname> | selftest" >&2; exit 2 ;;
esac
