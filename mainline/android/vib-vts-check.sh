#!/bin/bash
# Runs the AOSP vibrator VTS (VtsHalVibratorTargetTest) on the test unit
# (doha_android#234, docs/mainline/HAPTICS.md "VTS walk-through"). The
# vibrator really vibrates, so a run needs the OWNER's go-ahead (token, below).
#
#   vib-vts-check.sh build            print the build command (nothing is run)
#   vib-vts-check.sh run <runname>    push the binary, run it, judge the log
#   vib-vts-check.sh parse <logfile>  judge a saved gtest log (no phone)
#   vib-vts-check.sh selftest         fake adb, fixture logs, no phone
#
# Build (the cc_test is already in hardware/interfaces/vibrator/aidl/vts, no
# product package needed; build in the container like the KeyMint VTS):
#   m VtsHalVibratorTargetTest
# gives out/target/product/amogus_doha_mainline/testcases/VtsHalVibratorTargetTest/arm64/VtsHalVibratorTargetTest
# (override with VIB_VTS_BIN).
#
# Vibration cap (owner: each vibration 1 s or less). Maximum vibration time of
# every test in VtsHalVibratorTargetTest.cpp (AOSP 24.0 tree), re-read:
#  - OnThenOffBeforeTimeout 1 s + RPC, ChangeVibrationAmplitude 2 s,
#    ChangeVibrationExternalControl ~1 s (2 sleeps, may drive the motor):
#    EXCLUDED (>= 1 s)
#  - ComposeValidPrimitives, ComposeCallback, ComposeValidPwle,
#    ComposeValidPwleWithCallback, ComposeValidPwleV2Effect,
#    ComposeValidPwleV2EffectWithCallback, ExternalAmplitudeControl,
#    PerformVendorEffect{Supported,Stability}, AlwaysOn: duration set by the
#    HAL's reported limits (composition delay/size, PWLE segments, vendor data),
#    unbounded here: EXCLUDED. Our HAL (vibrator-hal-open, qcom-open-daemons
#    daemons/vibrator-hal, CAPABILITIES = on callback | perform callback |
#    amplitude, no compose/PWLE/external/vendor/always-on) skips them anyway,
#    but the bound is not taken from the skip.
#  - OnWithCallback 250 ms; ValidateEffect and ValidateEffectWithCallback play
#    each effect x 3 strengths for its returned length, at most 74 ms per
#    effect (about 0.35 s per test, 4 effects x 3 strengths)
#  - no vibration: OnCallbackNotSupported, ValidateEffectWithCallbackNotSupported,
#    InvalidEffectsUnsupported, PerformVendorEffect{EmptyVendorData,InvalidScale,
#    Unsupported}, AmplitudeOutsideRangeFails,
#    AmplitudeReturnsUnsupportedMatchingCapabilities,
#    ExternalControlUnsupportedMatchingCapabilities, GetSupportedPrimitives,
#    GetPrimitiveDuration, ComposeUnsupportedPrimitives, Compose{Scale,Delay,
#    Size}Boundary (rejected inputs), Get*/Validate*/Pwle boundary and
#    FrequencyToOutputAcceleration tests, ComposePwleV2Unsupported,
#    composePwleV2EffectWithTooManyPoints, composeInvalidPwleV2Effect
# VIB_FILTER overrides (e.g. VIB_FILTER='*' for the full suite, which is over
# the cap and needs its own explicit go). VIB_FILTER may hold only letters,
# digits and _ . * : - (a gtest filter); anything else, such as ', is refused
# before it reaches the device shell.
# The HAL's own timeout (on() stops by itself) is the real guard; the EXIT/INT/
# TERM trap only sends a best-effort `cmd vibrator_manager cancel`.
#
# `run` refuses unless the owner put today's date (YYYY-MM-DD, first line) in
#   ${VIB_GO_TOKEN:-$HOME/doha/mainline/vib-go-token}
# Never create that file yourself. One-shot: moved to <token>.used when accepted,
# which happens BEFORE the push, so an adb failure uses up the GO.
#
# Verdict of a log: PASS = at least one test OK, none FAILED. "Running 0
# tests" is INCONCLUSIVE (exit 3): the suite is allowed to be uninstantiated,
# so a missing IVibrator/default service gives 0 tests and a green gtest.
# Exit: 0 PASS, 1 FAIL, 2 usage/refused, 3 INCONCLUSIVE.
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib/doha-test.sh"
TOKEN=${VIB_GO_TOKEN:-$HOME/doha/mainline/vib-go-token}
BIN=${VIB_VTS_BIN:-$HOME/android/doha-24.0-mainline/out/target/product/amogus_doha_mainline/testcases/VtsHalVibratorTargetTest/arm64/VtsHalVibratorTargetTest}
FILTER=${VIB_FILTER:--*ChangeVibrationAmplitude*:*OnThenOffBeforeTimeout*:*ChangeVibrationExternalControl*:*ExternalAmplitudeControl*:*ComposeValidPrimitives*:*ComposeCallback*:*ComposeValidPwleWithCallback*:*ComposeValidPwleV2EffectWithCallback*:*ComposeValidPwle:*ComposeValidPwleV2Effect:*PerformVendorEffectSupported*:*PerformVendorEffectStability*:*AlwaysOn*}
ADB=${ADB:-adb}

judge() {
	local f=$1 ok failed ran
	[ -r "$f" ] || { echo "cannot read $f" >&2; return 2; }
	ok=$(grep -c '^\[       OK \]' "$f"); failed=$(grep -c '^\[  FAILED  \] .*/.*[^:]$' "$f")
	grep -E '^\[  FAILED  \] ' "$f" | grep -v 'listed below\|tests\? *, ' | sort -u | sed 's/ (.*//; s/^/FAIL  /'
	ran=$(grep -oE 'Running [0-9]+ tests?' "$f" | head -1 | grep -oE '[0-9]+')
	echo "INFO  tests running: ${ran:-?}, OK lines: $ok"
	if [ "$failed" -gt 0 ]; then echo "VERDICT: FAIL"; return 1; fi
	if [ "$ok" -eq 0 ] || [ "${ran:-0}" = 0 ]; then echo "VERDICT: INCONCLUSIVE (no test ran: is IVibrator/default registered?)"; return 3; fi
	echo "VERDICT: PASS"; return 0
}

run() {
	local name=$1 d out
	[[ $name =~ ^[A-Za-z0-9._-]+$ ]] || { echo "usage: $0 run <runname>" >&2; return 2; }
	[ -x "$BIN" ] || { echo "REFUSED  no test binary $BIN (build: m VtsHalVibratorTargetTest)" >&2; return 2; }
	[ -f "$TOKEN" ] || { echo "REFUSED  no token file $TOKEN (the owner creates it, containing today's date, to allow vibration)" >&2; return 2; }
	[ "$(head -1 "$TOKEN" | tr -d ' \r')" = "$(date +%F)" ] || { echo "REFUSED  token does not contain today's date $(date +%F)" >&2; return 2; }
	[[ $FILTER =~ ^[A-Za-z0-9_.*:-]+$ ]] || { echo "REFUSED  VIB_FILTER may only hold letters, digits and _ . * : -" >&2; return 2; }
	doha_guard || return 2
	mv -f "$TOKEN" "$TOKEN.used" || { echo "REFUSED  cannot consume the token" >&2; return 2; }
	trap 'timeout -k 2 10 "$ADB" shell cmd vibrator_manager cancel < /dev/null > /dev/null 2>&1' EXIT INT TERM
	d=$DOHA_LOGS/$name; mkdir -p "$d" || return 2; out=$d/vib-vts.txt
	timeout -k 2 30 "$ADB" push "$BIN" /data/local/tmp/VtsHalVibratorTargetTest > /dev/null 2>&1 < /dev/null || { echo "adb push failed" >&2; return 2; }
	timeout -k 2 30 "$ADB" shell chmod 755 /data/local/tmp/VtsHalVibratorTargetTest < /dev/null
	# bounded: 60 s is far over the ~1 s of vibration the default filter makes
	timeout -k 5 60 "$ADB" shell "timeout -k 2 50 /data/local/tmp/VtsHalVibratorTargetTest --gtest_filter='$FILTER'" < /dev/null 2>&1 | tr -d '\r' > "$out"
	timeout -k 2 10 "$ADB" shell rm -f /data/local/tmp/VtsHalVibratorTargetTest < /dev/null
	echo "log: $out"; judge "$out"
}

selftest() {
	local t p=0 n=0 rc d; t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
	chk() { n=$((n+1)); if [ "$2" = "$3" ]; then p=$((p+1)); else echo "FAIL  $1: got $2, want $3"; fi; }
	for c in pass:0 fail:1 zero:3; do judge "$here/tests/fixtures/vib-vts/${c%%:*}.txt" > "$t/o" 2>&1; chk "parse ${c%%:*}" $? "${c##*:}"; done
	grep -q 'FAIL  .*InvalidEffectsUnsupported' <<< "$(judge "$here/tests/fixtures/vib-vts/fail.txt")"; chk "names the failed test" $? 0
	# run: refusals and a full pass with a fake adb that prints the pass fixture
	mkdir "$t/bin"; printf '#!/bin/bash\ncase "$1" in devices) printf "List of devices attached\\nTESTUNIT01\\tdevice\\n";; shell) case "$*" in *vibrator_manager*cancel*) echo cancel >> "$FAKE_LOG";; *VtsHal*--gtest_filter*) echo "$*" >> "$FAKE_LOG"; cat "$FX";; esac;; push) echo push >> "$FAKE_LOG";; esac\nexit 0\n' > "$t/bin/adb"; chmod +x "$t/bin/adb"
	touch "$t/bin/vts"; chmod +x "$t/bin/vts"
	e() { env ADB="$t/bin/adb" PATH="$t/bin:$PATH" FAKE_LOG="$t/calls" FX="$here/tests/fixtures/vib-vts/pass.txt" DOHA_LOGS="$t/logs" VIB_VTS_BIN="$t/bin/vts" VIB_GO_TOKEN="$t/tok" bash "$here/vib-vts-check.sh" run "$@" > "$t/out" 2>&1; }
	e r1; chk "no token refused" $? 2; [ ! -e "$t/calls" ]; chk "no phone call without token" $? 0
	date -d yesterday +%F > "$t/tok"; e r1; chk "stale token refused" $? 2
	date +%F > "$t/tok"; e r1; chk "token run passes" $? 0
	[ ! -e "$t/tok" ] && [ -e "$t/tok.used" ]; chk "token consumed" $? 0
	grep -q -- "-\*ChangeVibrationAmplitude\*" "$t/calls"; chk "default filter excludes the 2 s test" $? 0
	grep -q -- ":\*ChangeVibrationExternalControl\*" "$t/calls" && grep -q -- "ComposeValidPwleWithCallback" "$t/calls" && grep -q -- "ComposeValidPwleV2EffectWithCallback" "$t/calls"; chk "default filter excludes external control and PWLE" $? 0
	grep -q '^cancel$' "$t/calls"; chk "exit trap sends vibrator cancel" $? 0
	e r2; chk "second run refused" $? 2
	: > "$t/calls"; date +%F > "$t/tok"; VIB_FILTER="x'; reboot; '" e r3; chk "quote in VIB_FILTER refused" $? 2
	[ ! -s "$t/calls" ] && [ -e "$t/tok" ]; chk "bad filter: no phone call, token kept" $? 0
	VIB_FILTER='*OnWithCallback*' e r4; chk "plain custom filter accepted" $? 0
	echo "selftest: $p/$n passed"; [ "$p" = "$n" ]
}

case ${1:-} in
build) echo "in the userspace build container: m VtsHalVibratorTargetTest   (binary: $BIN)" ;;
run) shift; run "$@" ;;
parse) shift; judge "${1:-}" ;;
selftest) doha_int_default "$@"; selftest ;;
*) echo "usage: $0 build | run <runname> | parse <log> | selftest" >&2; exit 2 ;;
esac
