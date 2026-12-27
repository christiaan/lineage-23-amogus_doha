#!/bin/bash
# Emergency number / radio check (doha_android#295). Written at the desk,
# NOT yet run on the phone. Host-side over adb, READ-ONLY, test unit only.
#
# NEVER dials, never starts a call, never touches mobile data, never uses
# `cmd phone emergency-number-test-mode`, never writes anything on the phone.
# The only phone commands are `getprop`, `service list`, `dumpsys phone` and
# one `grep -c` on the radio daemon binary (the allowlist is checked in the
# selftest).
#
# Usage: emergency-check.sh run        (prints PASS/FAIL/SKIP per item)
#        emergency-check.sh selftest   (fake adb, no phone)
#
# Items:
#  1. SIM state and operator (informational); the script says whether it ran
#     in the "no SIM" or the "SIM" state (the list differs: without a SIM,
#     Android uses its built-in defaults).
#  2. The emergency number list Android holds: `dumpsys phone`, the
#     EmergencyNumberTracker dump. Format taken from the AOSP 24.0 source
#     (EmergencyNumberTracker.dump(), EmergencyNumber.toString()), NOT yet
#     from a phone dump: the effective list follows the header line
#     "Emergency Number List for Phone(<id>)" as one indented line
#     "[[EmergencyNumber: 112, countryIso=nl, mnc=, src=db def , routing=...,
#     categories=..., urns=], [EmergencyNumber: 911, ...]]" and ends at the
#     next "=====" line. Only that section is parsed (the earlier LocalLog
#     sections also hold EmergencyNumber entries, incl. test mode). Entries
#     whose src= is only "tst" (test mode) are dropped. PASS only if both 112
#     and 911 are present.
#  3. Radio HAL registered: `service list` shows android.hardware.radio.*.
#  4. Radio daemon binary /vendor/bin/hw/radio-hal-open: whether it carries
#     the string "emergency call guard ON" (the guard of #295 is compiled in,
#     expected on test images) and "emergencyDial". SKIP if the binary isn't
#     readable or is stripped of both. This cannot show that emergencyDial
#     works; it only shows the daemon is not the old build.
#  5. ro.boot.hwc and country properties: informational.
# This does NOT show that a real 112 call would connect (#295 says that can't
# be shown safely by us).
set -u
. "$(dirname "$0")/lib/doha-test.sh"
DOHA_SKIP=0
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }
EMG_BIN=${EMG_BIN:-/vendor/bin/hw/radio-hal-open}

# emg_section: only the effective list of `dumpsys phone` (stdin): from the
# "Emergency Number List for Phone(" header to the next "=====" line.
emg_section() {
	awk '/Emergency Number List for Phone\(/ { on=1; next } on && /=====/ { on=0 } on'
}
# emg_entries: one "<number> <src>" line per EmergencyNumber entry (stdin).
# The src field is e.g. "db def " or "tst ".
emg_entries() {
	sed 's/\[EmergencyNumber: /\n&/g' | sed -n 's/^\[EmergencyNumber: \([+0-9*#]*\),.* src=\([^,]*\),.*/\1 \2/p'
}
# emg_numbers: the numbers of the effective list, one per line, from
# `dumpsys phone` on stdin. Entries whose src is only "tst" are dropped.
emg_numbers() {
	emg_section | emg_entries | awk '{ s=$0; sub(/^[^ ]+ /, "", s); gsub(/[ ]+$/, "", s); if (s != "tst") print $1 }' | sort -u
}

emg_run() {
	local sim op iso st mode nums dp n bin g e
	# EMG_BIN comes from the environment and is pasted into phone-side shell
	# strings: only a plain absolute path is accepted, and it is quoted below.
	if ! [[ $EMG_BIN =~ ^/[A-Za-z0-9/._-]+$ ]]; then
		echo "refusing EMG_BIN '$EMG_BIN': must match ^/[A-Za-z0-9/._-]+\$ (an absolute path, no spaces or shell characters)" >&2; return 2
	fi
	doha_guard || return 2
	echo "Read-only: getprop, service list, dumpsys phone, grep on the daemon binary. No call is dialled."
	sim=$(doha_sh getprop gsm.sim.state | head -1)
	op=$(doha_sim_operator | head -1)
	# gsm.sim.state has one comma-separated entry per slot ("ABSENT,READY" on a
	# dual-SIM unit with the SIM in slot 2): any slot with a SIM counts.
	mode=no-SIM
	for st in ${sim//,/ }; do
		case $st in READY|LOADED|PIN_REQUIRED|PUK_REQUIRED|NETWORK_LOCKED|NOT_READY) mode=SIM ;; esac
	done
	echo "info: SIM state '${sim:-?}', operator '${op:-none}' -> running in the $mode state"
	# 2. number list
	dp=$(doha_sh dumpsys phone)
	nums=$(echo "$dp" | emg_numbers)
	if [ -z "$nums" ]; then
		doha_fail "emergency number list: no EmergencyNumber entry in the effective list of 'dumpsys phone' ($mode)"
	else
		n=$(echo "$nums" | wc -l)
		e=''
		for g in 112 911; do echo "$nums" | grep -qx "$g" || e="$e $g"; done
		if [ -z "$e" ]; then doha_pass "emergency number list ($mode): $n numbers, 112 and 911 present"
		else doha_fail "emergency number list ($mode): $n numbers, missing:$e"; fi
	fi
	echo "$dp" | emg_section | emg_entries | awk '$2 ~ /tst/ { f=1 } END { exit !f }' && echo "note: the test-mode list is not empty (ignored for the verdict)"
	# 3. radio HAL
	g=$(doha_sh service list | grep -c 'android\.hardware\.radio')
	if [ "${g:-0}" -gt 0 ]; then doha_pass "radio HAL registered ($g android.hardware.radio services)"
	else doha_fail "radio HAL: no android.hardware.radio service in 'service list'"; fi
	# 4. daemon binary
	if doha_sh "[ -r '$EMG_BIN' ]" > /dev/null 2>&1; then
		g=$(doha_sh "grep -c 'emergency call guard ON' '$EMG_BIN'")
		e=$(doha_sh "grep -c emergencyDial '$EMG_BIN'")
		case ${g:-x} in ''|*[!0-9]*) g=0 ;; esac
		case ${e:-x} in ''|*[!0-9]*) e=0 ;; esac
		if [ "$g" -gt 0 ]; then doha_pass "$EMG_BIN carries the emergency call guard log line (guard compiled in, as expected on test images)"
		elif [ "$e" -gt 0 ]; then doha_fail "$EMG_BIN mentions emergencyDial but has no 'emergency call guard ON' string: a build without the #295 guard?"
		else doha_skip "$EMG_BIN has neither string (stripped?): can't tell"; fi
	else doha_skip "$EMG_BIN not readable on the phone"; fi
	# 5. props
	echo "info: ro.boot.hwc=$(doha_sh getprop ro.boot.hwc) sim-country=$(doha_sh getprop gsm.sim.operator.iso-country) network-country=$(doha_sh getprop gsm.operator.iso-country) ro.boot.carrier=$(doha_sh getprop ro.boot.carrier)"
	echo "emergency-check: $DOHA_PASS passed, $DOHA_FAIL failed, $DOHA_SKIP skipped ($mode state). A passing run does not show that a real 112 call connects."
	[ "$DOHA_FAIL" = 0 ]
}

# ---- selftest ---------------------------------------------------------------
# Fake adb state files in $d: serial, simstate (gsm.sim.state), op, nolist,
# no911, nobin (binary unreadable), noguard (binary without the guard string),
# noradio, testmode (a SYNTHETIC extra 911 entry with src=tst, test mode only).
# All fixture text below is synthetic (the AOSP 24.0 dump format, see the header); the
# only numbers are the emergency numbers 112, 911, 999, 000.
emg_fake() {
	local d=$1; mkdir -p "$d/bin"; echo TESTUNIT01 > "$d/serial"; echo ABSENT > "$d/simstate"; : > "$d/op"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; shell) shift ;; *) exit 0 ;; esac
case "$*" in
"getprop gsm.sim.state") cat "$d/simstate" ;;
"getprop gsm.sim.operator.alpha") cat "$d/op" ;;
"getprop ro.boot.hwc") echo SYNTH ;;
"getprop gsm.sim.operator.iso-country"|"getprop gsm.operator.iso-country") echo nl ;;
"getprop ro.boot.carrier") echo reteu ;;
"service list") echo "Found 2 services:"; [ -e "$d/noradio" ] || echo "12	android.hardware.radio.voice.IRadioVoice/slot1: [android.hardware.radio.voice.IRadioVoice]"; echo "13	activity: [android.app.IActivityManager]" ;;
"dumpsys phone")
	echo "Phone Info (SYNTHETIC FIXTURE):"; echo "EmergencyNumberTracker - Phone 0:"
	[ -e "$d/nolist" ] && exit 0
	e112='[EmergencyNumber: 112, countryIso=nl, mnc=, src=db def , routing=unknown, categories=, urns=]'
	e911='[EmergencyNumber: 911, countryIso=, mnc=, src=def , routing=unknown, categories=, urns=]'
	e999='[EmergencyNumber: 999, countryIso=nl, mnc=, src=db , routing=normal, categories=police ambulance , urns=urn:service:sos,urn:service:sos.police]'
	e000='[EmergencyNumber: 000, countryIso=, mnc=, src=def , routing=unknown, categories=, urns=]'
	t911='[EmergencyNumber: 911, countryIso=, mnc=, src=tst , routing=unknown, categories=, urns=]'
	l="$e112, $e911"
	[ -e "$d/no911" ] && l="$e112, $e999"
	[ -e "$d/no112" ] && l="$e911, $e000"
	[ -e "$d/testmode" ] && l="$l, $t911"
	# decoy: a LocalLog section holds 911 and 000 (must be ignored)
	LL="  12-01 10:00:00.000 - [[EmergencyNumber: 911, countryIso=, mnc=, src=def , routing=unknown, categories=, urns=], [EmergencyNumber: 000, countryIso=, mnc=, src=def , routing=unknown, categories=, urns=]]"
	echo " Country Iso:nl"; echo " ========================================= "
	echo " Database Version:1"; echo " ========================================= "
	echo "mEmergencyNumberListDatabaseLocalLog:"; echo "$LL"; echo " ========================================= "
	echo "mEmergencyNumberListRadioLocalLog:"; echo " ========================================= "
	echo "mEmergencyNumberListPrefixLocalLog:"; echo " ========================================= "
	echo "mEmergencyNumberListTestModeLocalLog:"; echo "$LL"; echo " ========================================= "
	echo "mEmergencyNumberListLocalLog (valid >= 1.4 HAL):"; echo "$LL"; echo " ========================================= "
	echo "Emergency Number List for Phone(0)"
	echo "  [$l]"
	echo " ========================================= "
	echo "SomethingElse: [EmergencyNumber: 119, src=def ,]" ;;
"[ -r '/"*"' ]") [ -e "$d/nobin" ] && exit 1; exit 0 ;;
"grep -c 'emergency call guard ON' '/"*"'") [ -e "$d/noguard" ] && echo 0 || echo 1 ;;
"grep -c emergencyDial '/"*"'") echo 1 ;;
*) echo "UNEXPECTED $*" >> "$d/bad" ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
# emg_case name expected-rc 'grep pattern for output' [setup cmds]
emg_case() {
	local name=$1 want=$2 pat=$3 d out rc; shift 3
	d=$T/$name; emg_fake "$d"; ( cd "$d"; eval "$@" )
	local eb=/vendor/bin/hw/radio-hal-open; [ -e "$d/embin" ] && eb=$(cat "$d/embin")
	out=$(env -u S -u SERIAL -u DOHA_SERIAL -u ANDROID_SERIAL DOHA_LOGS=$d/logs EMG_BIN="$eb" PATH=$d/bin:$PATH timeout 60 bash "$0" run 2>&1 < /dev/null); rc=$?
	if [ "$rc" = "$want" ] && echo "$out" | tr "\n" " " | grep -qE "$pat"; then doha_pass "$name (rc=$rc)"
	else doha_fail "$name: rc=$rc want $want, pattern '$pat'"; echo "$out" | tail -6; fi
	if [ -e "$d/bad" ] || grep -E 'call|dial|svc|setprop|settings|emergency-number-test-mode|input|am |start' "$d/log" 2>/dev/null | grep -vE 'getprop|grep -c emergencyDial|emergency call guard' | grep -q .; then
		doha_fail "$name: phone commands outside the read-only allowlist: $(head -2 "$d/log" | tr '\n' ';')"
	fi
}
emg_selftest() {
	T=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0; DOHA_ROOT_SLEEP=0
	emg_case pass_no_sim 0 'PASS emergency number list \(no-SIM\).*112 and 911.*PASS radio HAL.*PASS .*guard' true
	emg_case pass_with_sim 0 'running in the SIM state.*PASS emergency number list \(SIM\)' 'echo READY > simstate; echo DataSIM > op'
	emg_case missing_112 1 'FAIL emergency number list.*missing: 112' 'touch no112'
	emg_case missing_911 1 'FAIL emergency number list.*missing: 911' 'touch no911'
	emg_case test_mode_ignored 1 'missing: 911.*test-mode list is not empty' 'touch no911 testmode'
	emg_case empty_list 1 'FAIL emergency number list: no EmergencyNumber' 'touch nolist'
	emg_case radio_hal_missing 1 'FAIL radio HAL' 'touch noradio'
	emg_case binary_unreadable 0 'SKIP .*not readable' 'touch nobin'
	emg_case binary_without_guard 1 'FAIL .*no .emergency call guard ON' 'touch noguard'
	# dual SIM: judged from both slots
	emg_case dual_sim_slot2 0 'running in the SIM state' 'echo ABSENT,READY > simstate'
	emg_case dual_sim_slot1 0 'running in the SIM state' 'echo READY,ABSENT > simstate'
	emg_case dual_sim_empty 0 'running in the no-SIM state' 'echo ABSENT,ABSENT > simstate'
	# EMG_BIN override: validated, quoted; a bad value never reaches the phone
	emg_case emg_bin_ok 0 'PASS .*/opt/x-1/radio.hal.*guard' 'echo /opt/x-1/radio.hal > embin'
	local b i=0
	for b in '/x;touch /sdcard/p' 'relative/bin' '/a b' "/a'b" '/a$(id)'; do
		i=$((i + 1))
		emg_case emg_bin_bad$i 2 'refusing EMG_BIN' "printf '%s' $(printf '%q' "$b") > embin"
		doha_expect "emg_bin_bad$i: no phone command" "$(cat "$T/emg_bin_bad$i/log" 2>/dev/null | grep -c shell)" 0
	done
	doha_refusal_case emergency-check.sh "$0" run
	rm -rf "$T"; doha_summary "emergency-check.sh selftest"
}

case ${1:-} in
selftest) emg_selftest; exit $? ;;
run) emg_run; exit $? ;;
*) echo "usage: $0 run | selftest" >&2; exit 2 ;;
esac
