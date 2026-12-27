#!/bin/bash
# Shared helpers for the host-side doha test scripts (doha_android#87,
# backlog item 102). SOURCE it: `. "$(dirname "$0")/lib/doha-test.sh"`.
# Sourcing defines functions and DOHA_* defaults only: no adb call, no
# output, no `set` option changed. Run it directly for its own selftest:
#   mainline/android/lib/doha-test.sh selftest   (fake adb, no phone)
#
# Rules it enforces (doha_android/CLAUDE.md):
#  - only the test unit <test-unit> is ever driven; <himax-unit> (daily-use
#    phone) and any other serial is refused (a bare `adb` would pick
#    whatever is attached);
#  - never mobile data with the othersim: the guard turns data off, aborts;
#  - the data check looks at IPv4 AND IPv6 (othersim's PDN can be IPv6-only),
#    ignoring link-local fe80 (present on any up interface), and matches
#    "CONNECTED" as a word (not DISCONNECTED);
#  - no coordinates or MAC addresses in saved output (doha_redact).

DOHA_TEST_SERIAL=TESTUNIT01
DOHA_FORBIDDEN_SERIAL=HIMAXUNIT1
DOHA_LOGS=${DOHA_LOGS:-${LOGS:-$HOME/doha/mainline/logs}}
DOHA_PASS=0 DOHA_FAIL=0

# ---- serial -----------------------------------------------------------------
# doha_serial [candidate]: sets DOHA_S. Candidate defaults to $S,
# $DOHA_SERIAL, $ANDROID_SERIAL, then the test unit. Returns 2 (message on
# stderr) for anything but the test unit; the caller decides to exit.
doha_serial() {
	local s=${1:-${S:-${DOHA_SERIAL:-${ANDROID_SERIAL:-$DOHA_TEST_SERIAL}}}}
	if [ "$s" = "$DOHA_FORBIDDEN_SERIAL" ]; then
		echo "refusing serial $s: the daily-use phone, never touched" >&2; return 2
	fi
	if [ "$s" != "$DOHA_TEST_SERIAL" ]; then
		echo "refusing serial '$s': only $DOHA_TEST_SERIAL (the test unit) is allowed" >&2; return 2
	fi
	DOHA_S=$s; return 0
}

# doha_guard [candidate]: the guard every script that drives a phone calls
# first, before any adb or fastboot command: `doha_guard || exit 2`. Picks
# the serial like doha_serial ($1, $SERIAL, $S, $DOHA_SERIAL,
# $ANDROID_SERIAL, then the test unit), refuses anything but the test unit,
# refuses if the test unit isn't attached (a bare `adb` would otherwise
# drive whatever is), then exports ANDROID_SERIAL. Only `adb devices` runs.
doha_guard() {
	doha_serial "${1:-${SERIAL:-}}" || return 2
	if ! timeout -k 2 15 adb devices 2> /dev/null | tr -d '\r' | awk -v s="$DOHA_S" '$1 == s && $2 == "device" { f = 1 } END { exit !f }'; then
		echo "refusing: test unit $DOHA_S is not attached (state 'device'); no other phone is driven" >&2; return 2
	fi
	export ANDROID_SERIAL=$DOHA_S
}
# doha_guard_tcp host:port: after adb over Wi-Fi is connected (or reconnected
# after a cable re-plug), check the endpoint is the test unit: its serial
# property must equal the serial doha_guard resolved. Returns 2 otherwise.
doha_guard_tcp() {
	local r; r=$(timeout -k 2 20 adb -s "$1" shell getprop ro.serialno 2> /dev/null < /dev/null | tr -d '\r')
	[ -n "${DOHA_S:-}" ] && [ "$r" = "$DOHA_S" ] && return 0
	echo "refusing: $1 reports serial '${r:-none}', not the test unit ${DOHA_S:-?}" >&2; return 2
}
# doha_refusal_case label script args...: selftest helper. Runs `bash script
# args...` with a fake adb/fastboot that list only the made-up serial
# TESTOTHER1, once with no serial set (default test unit not attached) and
# once with ANDROID_SERIAL=TESTOTHER1. Expects a non-zero exit, a "refusing"
# message and no adb/fastboot call but `devices`. Uses and counts DOHA_PASS/FAIL.
doha_refusal_case() {
	local label=$1 t tool rc bad envs; shift
	t=$(mktemp -d) || return 1
	mkdir -p "$t/bin" "$t/home"
	for tool in adb fastboot; do
		cat > "$t/bin/$tool" <<'FAKE'
#!/bin/bash
echo "$(basename "$0") $*" >> "$(dirname "$0")/../log"
if [ "$1" = devices ]; then
	[ "$(basename "$0")" = adb ] && printf 'List of devices attached\nTESTOTHER1\tdevice\n\n'
	exit 0
fi
echo "error: device not found" >&2; exit 1
FAKE
		chmod +x "$t/bin/$tool"
	done
	for envs in "X=1" "ANDROID_SERIAL=TESTOTHER1"; do
		: > "$t/log"
		env -u S -u SERIAL -u DOHA_SERIAL -u ANDROID_SERIAL "$envs" HOME="$t/home" PATH="$t/bin:$PATH" \
			timeout -k 2 60 bash "$@" > "$t/out" 2>&1 < /dev/null; rc=$?
		bad=$(grep -cvE '^(adb|fastboot) devices$' "$t/log")
		if [ "$rc" != 0 ] && [ "$bad" = 0 ] && grep -q refusing "$t/out"; then
			doha_pass "$label: refuses a non-test serial ($envs), no adb/fastboot call but devices"
		else
			doha_fail "$label ($envs): rc=$rc, other calls=$bad"; tail -3 "$t/out"
		fi
	done
	rm -rf "$t"
	[ "$DOHA_FAIL" = 0 ]
}

# ---- adb --------------------------------------------------------------------
# doha_adb args...: adb on the pinned serial (any subcommand), stdin closed.
doha_adb() { adb -s "${DOHA_S:?doha_serial not called}" "$@" < /dev/null; }
# doha_sh cmd...: adb shell under timeout ($AT s, default 30), CRs removed,
# stderr merged; returns adb's status (124 on timeout).
doha_sh() {
	local o rc
	o=$(timeout -k 2 "${AT:-30}" adb -s "${DOHA_S:?doha_serial not called}" shell "$@" 2>&1 < /dev/null); rc=$?
	[ -n "$o" ] && printf '%s\n' "$o" | tr -d '\r'
	return $rc
}
# doha_sh_out cmd...: for reads whose output is used as data. Like doha_sh
# (timeout $AT, CRs removed) but adb's stderr is dropped, not merged, and a
# marker echoed after the command tells "the phone ran it" from "adb failed"
# (offline, closed, timeout): 0 = ran (its own exit status is not reported,
# its stdout is printed), 1 = adb failed, nothing printed. doha_sh is left as
# it is: its callers (about 20 scripts) grep its merged output for errors.
doha_sh_out() {
	local o
	o=$(timeout -k 2 "${AT:-30}" adb -s "${DOHA_S:?doha_serial not called}" shell "$*; echo DOHA_EOT" 2> /dev/null < /dev/null | tr -d '\r')
	case $o in DOHA_EOT|*$'\n'DOHA_EOT) ;; *) return 1 ;; esac
	o=${o%DOHA_EOT}; o=${o%$'\n'}
	[ -n "$o" ] && printf '%s\n' "$o"
	return 0
}
doha_adb_up() { [ "$(timeout -k 2 15 adb -s "${DOHA_S:?}" get-state 2>/dev/null | tr -d '\r')" = device ]; }
# doha_wait_adb secs: poll until the device answers a shell command.
doha_wait_adb() {
	local dl=$(( $(date +%s) + $1 ))
	while [ "$(date +%s)" -lt "$dl" ]; do
		AT=5 doha_sh true > /dev/null 2>&1 && return 0
		sleep "${DOHA_POLL:-2}"
	done
	return 1
}
# doha_root: `adb root`, wait for adbd to come back (it restarts), verify uid
# 0. Returns 1 if root is refused; 2 if adbd never returns.
doha_root() {
	timeout -k 2 30 adb -s "${DOHA_S:?}" root > /dev/null 2>&1
	sleep "${DOHA_ROOT_SLEEP:-3}"
	timeout -k 2 60 adb -s "$DOHA_S" wait-for-device || return 2
	doha_wait_adb 30 || return 2
	[ "$(doha_sh id -u)" = 0 ]
}

# ---- cable-in suspend (backlog 633, doha_android#195/#256) -------------------
# With the cable in, a USB host keeps dwc3-link held and the phone never
# suspends. tools/c620-cable-suspend.sh in "hold" mode drops it (adb off, then
# soft_connect disconnect), arms one RTC wake, lets the phone suspend, and at
# the end connects USB and turns adb back on. Alarm rules are the script's own
# (docs/mainline/SLEEP.md "Cable in, suspend anyway"); it refuses unless the
# bring-up timer deadline is at least SECS + 60 s away. Needs a test build
# (root) and androidboot.doha.timeout.
# doha_cable_in_start SECS: push the helper, start it detached, and return
# once its log shows it started. 2 = refused or never started (adb still up).
doha_cable_in_start() {
	local secs=$1 src i l
	src=${DOHA_C620:-$(dirname "${BASH_SOURCE[0]}")/../tools/c620-cable-suspend.sh}
	case $secs in ''|*[!0-9]*) echo "doha_cable_in_start: bad seconds '$secs'" >&2; return 2 ;; esac
	[ -r "$src" ] || { echo "cannot read $src" >&2; return 2; }
	doha_adb push "$src" /data/local/tmp/c620.sh > /dev/null || { echo "push of the cable-in helper failed" >&2; return 2; }
	doha_sh "rmdir /data/local/tmp/c620.lock 2> /dev/null; setsid sh /data/local/tmp/c620.sh hold $secs < /dev/null > /dev/null 2>&1 &" > /dev/null
	for i in 1 2 3 4 5 6; do
		l=$(AT=5 doha_sh 'cat /data/local/tmp/c620/log.txt 2> /dev/null')
		case $l in
		*refusing*) echo "cable-in helper refused: $(echo "$l" | grep -m1 refusing)" >&2; return 2 ;;
		*" start "*) return 0 ;;
		esac
		sleep "${DOHA_POLL:-2}"
	done
	echo "cable-in helper did not start (no log line after ${DOHA_POLL:-2}x6 s)" >&2; return 2
}
# doha_cable_in_end DIR [WAIT]: after the hold, wait for adb (USB comes back
# by itself), get root again, pull the helper's log dir to DIR/c620 and
# release its wake lock. 1 if adb never came back.
doha_cable_in_end() {
	doha_wait_adb "${2:-180}" || { echo "adb did not come back after the cable-in hold" >&2; return 1; }
	doha_root || { echo "no root after the cable-in hold" >&2; return 1; }
	mkdir -p "$1"; doha_adb pull /data/local/tmp/c620 "$1/c620" > /dev/null 2>&1
	doha_sh 'echo c620 > /sys/power/wake_unlock' > /dev/null
	return 0
}

# ---- mobile data ------------------------------------------------------------
doha_sim_operator() { doha_sh getprop gsm.sim.operator.alpha; }
# doha_data_off: turn data off and stop provisioning from forcing it on
# (a wiped phone never finishes setup, device_provisioned=0).
doha_data_off() {
	doha_sh 'settings put global device_provisioning_mobile_data 0; svc data disable' > /dev/null 2>&1
}
# doha_sim_wait: prints the operator name; with a SIM present (any slot
# READY/LOADED, or a state still settling) it waits up to $DOHA_SIM_WAIT s
# (default 30) for a non-empty gsm.sim.operator.alpha. Prints nothing and
# returns 1 if it stays empty, 0 with empty output only for "no SIM at all".
doha_sim_wait() {
	local dl=$(( $(date +%s) + ${DOHA_SIM_WAIT:-30} )) st op
	while :; do
		st=$(doha_sh getprop gsm.sim.state | tr -d ' ')
		op=$(doha_sim_operator | tr -d ',' | tr -d ' ')
		[ -n "$op" ] && { doha_sim_operator; return 0; }
		# every slot ABSENT: no SIM, no mobile data possible
		[ -n "$st" ] && [ -z "$(printf '%s' "$st" | tr ',' '\n' | grep -vx ABSENT)" ] && return 0
		[ "$(date +%s)" -ge "$dl" ] && return 1
		sleep "${DOHA_POLL:-2}"
	done
}
# doha_othersim_guard: if the SIM is othersim (or the phone can't be asked, or the
# operator stays empty while a SIM is present), data off and return 3 with
# the CLAUDE.md message. Call before any step that could bring data up, and
# again after SIM swaps.
doha_othersim_guard() {
	doha_adb_up || { echo "ABORT: phone not reachable, mobile data state unknown" >&2; return 3; }
	local op
	if ! op=$(doha_sim_wait); then
		doha_data_off
		echo "ABORT: a SIM is present but its operator name stays empty: can't tell othersim from DataSIM, mobile data turned off." >&2
		return 3
	fi
	if printf '%s' "$op" | grep -qi othersim; then
		doha_data_off
		echo "ABORT: SIM is '$op' (othersim): mobile data costs money, turned off. Use the DataSIM." >&2
		return 3
	fi
	return 0
}
# doha_data_counts: prints "<connected MOBILE entries> <rmnet addresses>",
# or "unknown" with status 1 if dumpsys or `ip addr` failed, timed out or
# came back empty (fail closed: callers treat that as data possibly on).
# MOBILE entries count CONNECTED and CONNECTING. The rmnet count covers inet
# and inet6 on rmnet_data*, minus fe80.
doha_data_counts() {
	local d ip mc rm
	d=$(AT=60 doha_sh dumpsys connectivity) || { echo unknown; return 1; }
	[ -n "$d" ] || { echo unknown; return 1; }
	ip=$(doha_sh ip addr) || { echo unknown; return 1; }
	printf '%s\n' "$ip" | grep -qE '^[0-9]+: ' || { echo unknown; return 1; }
	mc=$(printf '%s\n' "$d" | grep -cE 'ni\{.*MOBILE.*[^A-Za-z](CONNECTED|CONNECTING)')
	rm=$(printf '%s\n' "$ip" | awk '/^[0-9]+: / { n = $2; sub(/[:@].*/, "", n) }
		n ~ /^rmnet_data/ && ($1 == "inet" || ($1 == "inet6" && $2 !~ /^fe80:/)) { c++ } END { print c + 0 }')
	echo "${mc:-0} ${rm:-0}"
}
# doha_data_check: returns 0 when no mobile data is up, 1 when it is, 2 when
# the state is unknown (unsafe: abort or retry); prints the counts.
doha_data_check() {
	local c; c=$(doha_data_counts) || { echo "mobile data state UNKNOWN (dumpsys/ip failed or empty)"; return 2; }
	echo "mobile CONNECTED/CONNECTING entries=${c% *}, rmnet addresses=${c#* }"
	[ "${c% *}" = 0 ] && [ "${c#* }" = 0 ]
}

# ---- run naming and log dir -------------------------------------------------
# doha_logdir run [-f]: creates and prints $DOHA_LOGS/<run>. The run name must
# be a plain word (no slashes); an existing dir is refused without -f.
doha_logdir() {
	case ${1:-} in ''|*/*|.*) echo "bad run name '${1:-}'" >&2; return 2 ;; esac
	[ ! -e "$DOHA_LOGS/$1" ] || [ "${2:-}" = -f ] || { echo "$DOHA_LOGS/$1 exists: new run name or -f" >&2; return 1; }
	mkdir -p "$DOHA_LOGS/$1" && echo "$DOHA_LOGS/$1"
}

# ---- redaction (stdin to stdout) --------------------------------------------
# lat,lon pairs, lat=/lon= fields and MAC addresses.
doha_redact() {
	sed -E 's/-?[0-9]{1,3}\.[0-9]{3,}, ?-?[0-9]{1,3}\.[0-9]{3,}/<latlon>/g; s/\b(lat(itude)?|lon(gitude)?)=-?[0-9.]+/\1=<x>/Ig; s/([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}/<mac>/g'
}

# ---- result records (check.txt / check.tsv) ----------------------------------
# doha_rundir run: like doha_logdir, but an existing dir is reused (collect
# and sleep runs write into a dir that is already there). Prints the path.
doha_rundir() {
	case ${1:-} in ''|*/*|.*) echo "bad run name '${1:-}'" >&2; return 2 ;; esac
	mkdir -p "$DOHA_LOGS/$1" && echo "$DOHA_LOGS/$1"
}
# doha_rec_open run [-f]: starts $DOHA_LOGS/<run>/check.tsv and check.txt
# (sets DOHA_TSV, DOHA_TXT, DOHA_REC_FAIL=0). Returns 1 with the message in
# DOHA_REC_ERR if check.tsv exists and no -f was given (nothing created).
doha_rec_open() {
	DOHA_TSV=$DOHA_LOGS/$1/check.tsv DOHA_TXT=$DOHA_LOGS/$1/check.txt DOHA_REC_FAIL=0
	if [ -e "$DOHA_TSV" ] && [ "${2:-}" != -f ]; then
		DOHA_REC_ERR="$DOHA_TSV exists: pick a new runname or pass -f to overwrite"; return 1
	fi
	mkdir -p "$DOHA_LOGS/$1" && : > "$DOHA_TSV" && : > "$DOHA_TXT"
}
# doha_rec item PASS|FAIL|SKIP detail: one tab-separated line in check.tsv
# (tabs and newlines in the detail become spaces, MAC addresses <mac>) and
# "RESULT item: detail" in check.txt and on stdout. FAIL sets DOHA_REC_FAIL.
doha_rec() {
	local d
	d=$(printf '%s' "$3" | tr '\t\n' '  ' | sed -E 's/([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}/<mac>/g')
	printf '%s\t%s\t%s\n' "$1" "$2" "$d" >> "$DOHA_TSV"
	printf '%s %s: %s\n' "$2" "$1" "$d" | tee -a "$DOHA_TXT"
	[ "$2" = FAIL ] && DOHA_REC_FAIL=1
	return 0
}
# For a script selftest that counts failures in DOHA_FAIL: doha_note_fail
# on each, doha_selftest_end prints the closing line and returns 1 on failure.
doha_note_fail() { DOHA_FAIL=$((DOHA_FAIL + 1)); }
doha_selftest_end() {
	[ "$DOHA_FAIL" = 0 ] && echo "selftest: all passed" || { echo "selftest: FAILED"; return 1; }
}

# ---- PASS/FAIL tally and selftest harness -----------------------------------
# doha_watchdog SECS: a selftest that hangs must fail, not hang. Prints a FAIL
# line and TERMs the calling shell after SECS; the watchdog ends with it.
doha_watchdog() {
	local pp=$$ n=$1
	( while [ "$n" -gt 0 ]; do sleep 1; kill -0 "$pp" 2> /dev/null || exit 0; n=$((n - 1)); done
	  echo "FAIL selftest watchdog: still running after $1 s (hung), killing it"; kill -TERM "$pp" ) > /dev/stderr 2>&1 &
}
# doha_int_default "$@": call first in a selftest entry. A shell started in the
# background (`x &` ignores SIGINT, `nohup x` ignores SIGHUP: agents and cron do
# both) passes that to its children, and bash cannot trap a signal ignored at
# entry, so every INT/HUP case would measure the inherited disposition instead
# of the script's trap. Re-exec once with both at their default.
doha_int_default() {
	[ -z "${DOHA_INT_RESET:-}" ] || { unset DOHA_INT_RESET; return 0; }  # do not leak the marker to children
	[ $(( 0x$(awk '/^SigIgn/{print $2}' /proc/$$/status) & 3 )) -ne 0 ] || return 0
	DOHA_INT_RESET=1 exec env --default-signal=INT,HUP bash "$0" "$@"
}
doha_pass() { DOHA_PASS=$((DOHA_PASS + 1)); echo "PASS $*"; }
doha_fail() { DOHA_FAIL=$((DOHA_FAIL + 1)); echo "FAIL $*"; }
# doha_expect name got want
doha_expect() { if [ "$2" = "$3" ]; then doha_pass "$1"; else doha_fail "$1: got '$2' want '$3'"; fi; }
# doha_summary [label]: prints the count line, returns 1 if anything failed.
doha_summary() {
	echo "${1:-summary}: $DOHA_PASS passed, $DOHA_FAIL failed"
	[ "$DOHA_FAIL" = 0 ]
}

# ---- fake adb ---------------------------------------------------------------
# doha_fake_adb dir: writes dir/bin/adb (prepend dir/bin to PATH). State
# files in dir: serial (the one fake device, default <test-unit>), op (SIM
# operator), conn (mobile CONNECTED), v6 (rmnet has an inet6 global address
# instead of inet), ll (also a link-local inet6), uid, gone, sticky (data
# disable does not drop conn). Calls are appended to dir/log. "-s X" with
# X != serial answers "device not found".
doha_fake_adb() {
	local d=$1; mkdir -p "$d/bin"
	[ -e "$d/serial" ] || echo "$DOHA_TEST_SERIAL" > "$d/serial"
	[ -e "$d/op" ] || echo DataSIM > "$d/op"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")")
echo "$*" >> "$d/log"
if [ "$1" = -s ]; then
	[ "$2" = "$(cat "$d/serial")" ] || { echo "error: device '$2' not found" >&2; exit 1; }
	shift 2
fi
[ -e "$d/gone" ] && { echo "error: no devices/emulators found" >&2; exit 1; }
case $1 in
get-state) printf 'device\r\n'; exit 0 ;;
devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
root|wait-for-device) exit 0 ;;
shell) shift ;;
*) exit 0 ;;
esac
c="$*"; case $c in *"; echo DOHA_EOT") c=${c%"; echo DOHA_EOT"}; trap 'echo DOHA_EOT' EXIT ;; esac
[ -e "$d/drop" ] && { echo "error: closed" >&2; trap - EXIT; exit 1; }
case "$c" in
"true") exit 0 ;;
"id -u") printf '%s\r\n' "$(cat "$d/uid" 2>/dev/null || echo 0)" ;;
"getprop gsm.sim.operator.alpha") [ -e "$d/opslow" ] && { [ -e "$d/opslow.n" ] || { touch "$d/opslow.n"; exit 0; }; }; printf '%s\r\n' "$(cat "$d/op")" ;;
"getprop gsm.sim.state") printf '%s\r\n' "$(cat "$d/simstate" 2>/dev/null || echo LOADED)" ;;
"getprop ro.product.device") echo amogus_doha_mainline ;;
"getprop persist.vendor.radio.open.data") [ -e "$d/persist" ] && printf '%s\r\n' "$(cat "$d/persist")" ;;
"setprop persist.vendor.radio.open.data "*) [ -e "$d/nosetprop" ] || echo "${c##* }" > "$d/persist" ;;
*"wifi-check.sh"*) echo "== privacy check"; [ -e "$d/wifinr" ] && echo "NOT RESTORED: Wi-Fi is 'enabled', should be disabled"; exit "$(cat "$d/wifirc" 2>/dev/null || echo 0)" ;;
"getprop ro.serialno") printf '%s\r\n' "$(cat "$d/serial")" ;;
*"svc data disable"*) echo disable >> "$d/disabled"; [ -e "$d/sticky" ] || rm -f "$d/conn" ;;
*"svc data enable"*) echo enable >> "$d/enabled" ;;
"dumpsys connectivity")
	[ -e "$d/dumpfail" ] && exit 1
	[ -e "$d/dumpempty" ] && exit 0
	if [ -e "$d/connecting" ]; then printf '  NetworkAgentInfo{ ni{MOBILE[LTE] CONNECTING/CONNECTING} }\r\n'
	elif [ -e "$d/conn" ]; then printf '  NetworkAgentInfo{ ni{MOBILE[LTE] CONNECTED/CONNECTED} }\r\n'
	else printf '  NetworkAgentInfo{ ni{MOBILE[LTE] DISCONNECTED/DISCONNECTED} }\r\n'; fi ;;
"ip addr")
	[ -e "$d/ipfail" ] && exit 1
	printf '2: wlan0: <UP>\r\n    inet 192.168.77.5/24\r\n'
	printf '5: rmnet_data0: <UP>\r\n    link/[530]\r\n'
	[ -e "$d/conn" ] && { if [ -e "$d/v6" ]; then printf '    inet6 2001:db8::1/64 scope global\r\n'; else printf '    inet 10.1.2.3/30\r\n'; fi; }
	[ -e "$d/ll" ] && printf '    inet6 fe80::1/64 scope link\r\n' ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}

# ---- own selftest -----------------------------------------------------------
doha_lib_selftest() {
	local t r oldpath=$PATH; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0
	doha_fake_adb "$t"; PATH=$t/bin:$PATH
	# serial
	( doha_serial TESTUNIT01 ) && r=ok || r=refused; doha_expect serial_test_unit "$r" ok
	( doha_serial HIMAXUNIT1 ) 2>/dev/null && r=ok || r=refused; doha_expect serial_daily_phone_refused "$r" refused
	( doha_serial other ) 2>/dev/null && r=ok || r=refused; doha_expect serial_other_refused "$r" refused
	( ANDROID_SERIAL=HIMAXUNIT1; unset S DOHA_SERIAL; doha_serial ) 2>/dev/null && r=ok || r=refused
	doha_expect serial_env_daily_refused "$r" refused
	doha_serial TESTUNIT01
	( unset SERIAL S DOHA_SERIAL ANDROID_SERIAL; doha_guard ) 2>/dev/null && r=ok || r=refused
	doha_expect guard_attached "$r" ok
	( unset SERIAL S DOHA_SERIAL ANDROID_SERIAL; doha_guard > /dev/null; echo "$ANDROID_SERIAL" ) 2>/dev/null | grep -qx TESTUNIT01 && r=ok || r=no
	doha_expect guard_exports_serial "$r" ok
	( SERIAL=HIMAXUNIT1 doha_guard ) 2>/dev/null && r=ok || r=refused; doha_expect guard_daily_refused "$r" refused
	echo TESTOTHER1 > "$t/serial"
	( unset SERIAL S DOHA_SERIAL ANDROID_SERIAL; doha_guard ) 2>/dev/null && r=ok || r=refused
	doha_expect guard_not_attached_refused "$r" refused
	echo TESTUNIT01 > "$t/serial"
	( DOHA_S=TESTUNIT01; doha_guard_tcp TESTUNIT01 ) && r=ok || r=refused; doha_expect guard_tcp_same_serial "$r" ok
	echo TESTOTHER1 > "$t/serial"; ( DOHA_S=TESTUNIT01; doha_guard_tcp TESTOTHER1 ) 2>/dev/null && r=ok || r=refused
	doha_expect guard_tcp_other_refused "$r" refused; echo TESTUNIT01 > "$t/serial"
	# adb helpers: CR stripped, wait, root
	doha_expect sh_cr "$(doha_sh id -u | od -c | grep -c '\\r')" 0
	doha_adb_up && r=up || r=down; doha_expect adb_up "$r" up
	doha_wait_adb 5 && r=ok || r=no; doha_expect wait_adb "$r" ok
	DOHA_ROOT_SLEEP=0 doha_root && r=root || r=no; doha_expect root "$r" root
	echo 1 > "$t/uid"; DOHA_ROOT_SLEEP=0 doha_root && r=root || r=no; doha_expect root_refused "$r" no; rm "$t/uid"
	# doha_sh_out: data only, adb errors are a non-zero status, not output
	doha_expect sh_out_data "$(doha_sh_out id -u)" 0
	doha_expect sh_out_remote_fail_ran "$(doha_sh_out 'dumpsys connectivity' > /dev/null; echo $?)" 0
	touch "$t/dumpfail"; doha_expect sh_out_remote_fail_rc "$(doha_sh_out 'dumpsys connectivity'; echo "rc=$?")" "rc=0"; rm "$t/dumpfail"
	touch "$t/drop"; doha_expect sh_out_adb_error "$(doha_sh_out id -u; echo "rc=$?")" "rc=1"
	doha_expect sh_merges_error "$(doha_sh id -u)" "error: closed"; rm "$t/drop"
	: > "$t/log"; doha_sh true > /dev/null
	doha_expect pinned_s "$(grep -c '^-s TESTUNIT01' "$t/log")" 1
	# othersim guard
	doha_othersim_guard && r=ok || r=abort; doha_expect guard_datasim "$r" ok
	echo othersim > "$t/op"; doha_othersim_guard 2>/dev/null; doha_expect guard_othersim_rc "$?" 3
	doha_expect guard_othersim_disabled "$([ -e "$t/disabled" ] && echo yes || echo no)" yes
	doha_expect guard_never_enables "$([ -e "$t/enabled" ] && echo yes || echo no)" no
	echo DataSIM > "$t/op"
	# empty operator with a SIM: waits, then aborts; late value passes; no SIM passes
	echo > "$t/op"; DOHA_SIM_WAIT=2 DOHA_POLL=1 doha_othersim_guard 2>/dev/null; doha_expect guard_empty_op_aborts "$?" 3
	echo ABSENT > "$t/simstate"; doha_othersim_guard 2>/dev/null; doha_expect guard_no_sim_passes "$?" 0
	echo READY > "$t/simstate"; echo DataSIM > "$t/op"; touch "$t/opslow"; rm -f "$t/opslow.n"
	DOHA_SIM_WAIT=10 DOHA_POLL=1 doha_othersim_guard 2>/dev/null; doha_expect guard_late_op_passes "$?" 0
	rm -f "$t/opslow" "$t/opslow.n"
	# data check: unknown fails closed
	touch "$t/dumpfail"; doha_data_check > /dev/null; doha_expect data_dumpsys_fail_unknown "$?" 2
	rm "$t/dumpfail"; touch "$t/dumpempty"; doha_data_check > /dev/null; doha_expect data_dumpsys_empty_unknown "$?" 2
	rm "$t/dumpempty"; touch "$t/ipfail"; doha_data_check > /dev/null; doha_expect data_ip_fail_unknown "$?" 2
	doha_expect data_counts_unknown "$(doha_data_counts)" unknown
	rm "$t/ipfail"
	touch "$t/connecting"; doha_data_check > /dev/null && r=off || r=up; doha_expect data_connecting_is_on "$r" up
	rm "$t/connecting"
	# data check: clean (DISCONNECTED word), ipv4, ipv6-only, link-local only
	doha_data_check > /dev/null && r=off || r=up; doha_expect data_clean "$r" off
	touch "$t/conn"; doha_data_check > /dev/null && r=off || r=up; doha_expect data_v4_seen "$r" up
	touch "$t/v6"; doha_data_check > /dev/null && r=off || r=up; doha_expect data_v6_only_seen "$r" up
	doha_expect data_v6_counts "$(doha_data_counts)" "1 1"
	rm "$t/conn" "$t/v6"; touch "$t/ll"
	doha_data_check > /dev/null && r=off || r=up; doha_expect data_linklocal_ignored "$r" off
	rm "$t/ll"; touch "$t/conn" "$t/v6"; doha_data_off
	doha_data_check > /dev/null && r=off || r=up; doha_expect data_off_clears "$r" off
	# log dir
	DOHA_LOGS=$t/logs doha_logdir r1 > /dev/null; doha_expect logdir "$([ -d "$t/logs/r1" ] && echo y)" y
	DOHA_LOGS=$t/logs doha_logdir r1 > /dev/null 2>&1; doha_expect logdir_exists "$?" 1
	DOHA_LOGS=$t/logs doha_logdir r1 -f > /dev/null; doha_expect logdir_force "$?" 0
	DOHA_LOGS=$t/logs doha_logdir ../x > /dev/null 2>&1; doha_expect logdir_bad "$?" 2
	# redact
	doha_expect redact "$(echo 'x 11.111111,22.222222 y lat=11.1 lon=-2.5 aa:BB:cc:00:11:22' | doha_redact)" "x <latlon> y lat=<x> lon=<x> <mac>"
	# result records
	DOHA_LOGS=$t/logs doha_rec_open rr; doha_expect rec_open "$?" 0
	DOHA_LOGS=$t/logs doha_rec_open rr; doha_expect rec_open_exists "$?" 1
	DOHA_LOGS=$t/logs; doha_rec_open rr -f; doha_expect rec_open_force "$?" 0
	doha_rec item1 PASS "fine" > /dev/null; doha_rec item2 FAIL "bad
	line aa:BB:cc:00:11:22" > /dev/null; doha_rec item3 SKIP "none" > /dev/null
	doha_expect rec_tsv "$(tr '\t' '|' < "$t/logs/rr/check.tsv")" "item1|PASS|fine
item2|FAIL|bad  line <mac>
item3|SKIP|none"
	doha_expect rec_txt "$(cat "$t/logs/rr/check.txt")" "PASS item1: fine
FAIL item2: bad  line <mac>
SKIP item3: none"
	doha_expect rec_fail_flag "$DOHA_REC_FAIL" 1
	doha_expect rundir_reuse "$(doha_rundir rr)" "$t/logs/rr"
	# a hung adb under an ignored TERM (a script's cleanup runs `trap '' TERM`,
	# children inherit it): plain `timeout N` never kills it, `timeout -k 2 N`
	# does, so each helper must return within N + 3 s (#87, PR 782 finding).
	mkdir -p "$t/hang/bin"; printf '#!/bin/bash\nexec sleep 30\n' > "$t/hang/bin/adb"; chmod +x "$t/hang/bin/adb"
	local h t0 el
	for h in doha_sh doha_sh_out; do
		t0=$SECONDS
		( trap '' TERM; PATH=$t/hang/bin:$PATH AT=1 $h true > /dev/null 2>&1 )
		el=$((SECONDS - t0)); [ "$el" -le 4 ] && r=ok || r="slow:${el}s"
		doha_expect "hung_adb_term_ignored_$h" "$r" ok
	done
	PATH=$oldpath; rm -rf "$t"
	doha_summary "doha-test.sh selftest"
}
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
	case ${1:-} in selftest) doha_lib_selftest; exit $? ;; *) echo "usage: . doha-test.sh (source), or: doha-test.sh selftest" >&2; exit 2 ;; esac
fi
