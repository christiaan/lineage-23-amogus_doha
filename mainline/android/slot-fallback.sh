#!/bin/bash
# Phase 1 of docs/mainline/SLOT-SWITCH-252.md (#252): flash mainline's boot
# image to boot_b, make slot B active, reboot into it; abl's retry counter is
# the fallback to slot A. Steps 3a, 3b, 4a, 4b of the design.
#
# Usage: slot-fallback.sh [--probe] [--go --battery-pct N --fw-hashes FILE]
#                         [--serial S] <image-dir>
#        slot-fallback.sh selftest
#
#   (default)  Dry run: prints every command it would run, each partition
#              write with partition, slot, image path and sha256. Runs
#              nothing and doesn't even look at a phone.
#   --probe    Also runs the read-only fastboot getvars (all, current-slot,
#              slot-retry-count:*, slot-successful:*, slot-unbootable:*,
#              partition-size:boot_b) and prints them. It only prints, it
#              checks nothing. No writes.
#   --go       Really writes, after the checks below pass and after a typed
#              confirmation per write step. Needs an interactive terminal
#              (stdin a tty, always: no environment variable relaxes this).
#   --battery-pct N   battery percent as read on the phone's screen (fastboot
#              has no percent, only battery-voltage); --go refuses below 80.
#   --fw-hashes FILE  sha256sum-style dump from design phase 0 step 2 (lines
#              "<sha256>  <partition>_a" and "..._b", made with root adb on
#              LineageOS); --go refuses unless every firmware partition
#              present as _a and _b has equal hashes.
#
# Checks before --go (any failure refuses): serial is <test-unit> and listed by
# fastboot; current slot is a; boot.img exists, is no larger than boot_b,
# carries androidboot.slot_suffix=_b and androidboot.doha.timeout=<seconds>
# (the bring-up timer) in its command line; before set_active b (4a): battery
# percent given and >= 80, fastboot battery-voltage readable and >= 3900 mV,
# firmware hashes A = B in the dump (boot, dtbo, vbmeta excluded: they differ
# on purpose). Unknown means refuse.
#
# Never touches <himax-unit> (the borrowed daily-use phone): any other serial
# is refused. Never touches vbmeta, dtbo, firmware or the GPT directly; the
# only GPT write is abl's own "fastboot set_active b" (step 4a).
# Never run this against the phone without the owner present (design, 4a/4b).
set -u

TEST_SERIAL=TESTUNIT01
SERIAL=$TEST_SERIAL
PROBE=0
GO=0
BATPCT=
MINPCT=80 # install-slotb.sh update lowers it: no GPT writes there
FWHASH=
TESTMODE=0
DIR=

die() { echo "slot-fallback: $*" >&2; exit 1; }
# Same text as doha_guard's refusal (lib/doha-test.sh); here the unit is in fastboot.
not_attached() { echo "refusing: test unit $SERIAL is not attached (state 'device'); no other phone is driven" >&2; exit 2; }

# The only things that run fastboot. Reads: fb_read. Writes: fb_write.
fb_read() { fastboot -s "$SERIAL" "$@" 2>&1; }

sha() { sha256sum "$1" | cut -d' ' -f1; }

fsize() { stat -c %s "$1"; }

cmdline_of() { head -c 4096 "$1" | tr -d '\0' ; }

# Properties of the image; prints problems, returns 1 if any.
check_image() {
	local img=$1 bad=0 cl
	[ -f "$img" ] || { echo "no $img"; return 1; }
	cl=$(head -c 4096 "$img" | tr '\0' '\n')
	grep -aq 'androidboot.slot_suffix=_b' <<< "$cl" ||
		{ echo "image lacks androidboot.slot_suffix=_b in its command line"; bad=1; }
	grep -aEq 'androidboot.doha.timeout=[1-9][0-9]*' <<< "$cl" ||
		{ echo "image lacks androidboot.doha.timeout=<s> (bring-up timer) in its command line"; bad=1; }
	return $bad
}

# value of "partition-size:boot_b" as decimal, empty on failure
part_size() {
	local out hex
	out=$(fb_read getvar partition-size:boot_b) || true
	hex=$(grep -aoE 'partition-size:boot_b: *0x[0-9a-fA-F]+' <<< "$out" | grep -aoE '0x[0-9a-fA-F]+' | head -1)
	[ -n "$hex" ] && echo $((hex))
}

cur_slot() {
	fb_read getvar current-slot | sed -n 's/^current-slot: *\([ab]\).*/\1/p' | head -1
}

# Design 4a precondition: firmware _a == _b. Prints the problem, returns 1.
check_fw_hashes() {
	local f=$1 n
	[ -n "$f" ] || { echo "no --fw-hashes FILE given"; return 1; }
	[ -r "$f" ] || { echo "can't read $f"; return 1; }
	n=$(awk '
		NF>=2 && $1 ~ /^[0-9a-fA-F]{64}$/ { p=$2; sub(/^.*\//,"",p)
			if (p ~ /_[ab]$/) { b=substr(p,1,length(p)-2); sl=substr(p,length(p))
				if (b=="boot"||b=="dtbo"||b=="vbmeta") next
				h[b,sl]=tolower($1); names[b]=1 } }
		END { pairs=0; bad=0
			for (b in names) { if ((b,"a") in h && (b,"b") in h) { pairs++
				if (h[b,"a"]!=h[b,"b"]) { print "DIFF " b > "/dev/stderr"; bad++ } }
				else { print "UNPAIRED " b > "/dev/stderr"; bad++ } }
			print pairs, bad }' "$f") || { echo "couldn't parse $f"; return 1; }
	set -- $n
	[ "$1" -ge 5 ] || { echo "only $1 firmware partitions have both _a and _b in $f (need 5+)"; return 1; }
	[ "$2" = 0 ] || { echo "firmware A and B differ or are unpaired in $f (see above)"; return 1; }
}

# Design 4a precondition: battery 80%+. Percent from the owner, voltage from fastboot.
check_battery() {
	local mv
	case $BATPCT in ''|*[!0-9]*) echo "no --battery-pct N given (read it on the phone)"; return 1 ;; esac
	[ "$BATPCT" -ge "$MINPCT" ] || { echo "battery $BATPCT% is below $MINPCT%"; return 1; }
	mv=$(fb_read getvar battery-voltage | sed -n 's/.*battery-voltage: *\([0-9][0-9]*\).*/\1/p' | head -1)
	[ -n "$mv" ] || { echo "couldn't read battery-voltage from fastboot"; return 1; }
	[ "$mv" -ge 3900 ] || { echo "battery-voltage $mv mV is below 3900 mV"; return 1; }
}

confirm() { # step-name expected-word
	local word=$2 ans
	echo
	echo ">>> WRITE STEP $1"
	echo ">>> Type exactly '$word' to run it, anything else aborts:"
	# TESTMODE is set only by run_selftest's own subshell, never from the
	# environment (the real path ignores any variable and needs a tty).
	if [ "$TESTMODE" = 1 ]; then read -r ans; else
		[ -t 0 ] || die "--go needs an interactive terminal"
		read -r ans </dev/tty
	fi
	[ "$ans" = "$word" ] || die "not confirmed, stopped before: $1"
}

show() { echo "+ $*"; }

# Planned steps are printed in every mode.
plan() {
	local img=$DIR/boot.img sum=
	[ -f "$img" ] && sum=$(sha "$img")
	echo "== Plan (phase 1, design steps 3a-4b), serial $SERIAL"
	echo "-- 3a read-only"
	show fastboot -s "$SERIAL" getvar all
	show fastboot -s "$SERIAL" getvar current-slot
	for s in a b; do
		show fastboot -s "$SERIAL" getvar slot-retry-count:$s
		show fastboot -s "$SERIAL" getvar slot-successful:$s
		show fastboot -s "$SERIAL" getvar slot-unbootable:$s
	done
	show fastboot -s "$SERIAL" getvar partition-size:boot_b
	echo "-- 3b WRITE partition=boot_b slot=b image=$img sha256=${sum:-<missing>}"
	show fastboot -s "$SERIAL" flash boot_b "$img"
	show fastboot -s "$SERIAL" getvar current-slot   "# must still be a"
	echo "-- 4a WRITE GPT slot bits, both copies (abl's own set_active), slot=b"
	echo "   RISK (design section 5): low; abl has done this here many times. Firmware"
	echo "   hashes A = B (--fw-hashes, phase 0 step 2) and battery 80%+ (--battery-pct)"
	echo "   are enforced by --go; PC attached. If abl prints 'There is risk of bricking HW': STOP, never repeat."
	show fastboot -s "$SERIAL" set_active b
	show fastboot -s "$SERIAL" getvar current-slot "# expect b, retry 7, not successful"
	echo "-- 4b WRITE (costs one try of slot B)"
	show fastboot -s "$SERIAL" reboot
	echo "-- afterwards, by hand (design steps 5-8): adb getprop ro.boot.slot_suffix;"
	echo "   uname -r; cat /proc/cmdline. In fastboot instead of mainline: getvar reason,"
	echo "   'fastboot set_active a', 'fastboot reboot', stop."
	echo "   Session stops after 4a: fastboot erase userdata; set_active a; reboot."
	echo "   Never mark slot B successful; never leave B active unattended (#302)."
}

probe() {
	echo "== Probe (read-only getvars)"
	fb_read getvar all
	fb_read getvar current-slot
	for s in a b; do
		fb_read getvar slot-retry-count:$s
		fb_read getvar slot-successful:$s
		fb_read getvar slot-unbootable:$s
	done
	fb_read getvar partition-size:boot_b
}

run_selftest() {
	local rc fail=0
	t=$(mktemp -d) || exit 1
	trap 'rm -rf "$t"' EXIT
	mkdir "$t/bin" "$t/img"
	cat > "$t/bin/fastboot" <<SHIM
#!/bin/bash
echo "\$*" >> "$t/calls"
case "\$*" in
 *"-s TESTUNIT01 devices"*|"devices") [ -e "$t/nodev" ] || echo "TESTUNIT01	fastboot" ;;
 *current-slot) echo "current-slot: \$(cat "$t/slot" 2>/dev/null || echo "\${FAKE_SLOT:-a}")" >&2 ;;
 *set_active*) echo "\${@: -1}" > "$t/slot"; echo OKAY >&2 ;;
 *battery-voltage) echo "battery-voltage: \${FAKE_MV:-4100}" >&2 ;;
 *partition-size:boot_b) echo "partition-size:boot_b: 0x4000000" >&2 ;;
 *getvar*) echo "(bootloader) fake" >&2 ;;
 *) echo "OKAY" >&2 ;;
esac
SHIM
	chmod +x "$t/bin/fastboot"
	# good image: cmdline in the first bytes
	{ printf 'ANDROID!'; printf '\0%.0s' $(seq 1 40)
	  printf 'console=ttyMSM0 androidboot.slot_suffix=_b androidboot.doha.timeout=600'
	  head -c 4000 /dev/zero; } > "$t/img/boot.img"
	mkdir "$t/nocmd"; { printf 'ANDROID!'; head -c 3000 /dev/zero; } > "$t/nocmd/boot.img"
	local self; self=$(readlink -f "$0")
	ok() { echo "ok   $1"; }
	bad() { echo "FAIL $1"; fail=1; }
	writes() { grep -Ecq '(^| )(flash|set_active|reboot|erase|format|oem)( |$)' "$t/calls" 2>/dev/null; }
	export PATH="$t/bin:$PATH"

	: > "$t/calls"; "$self" "$t/img" > "$t/o1" 2>&1; rc=$?
	if [ $rc = 0 ] && [ ! -s "$t/calls" ] && grep -q 'sha256=[0-9a-f]\{64\}' "$t/o1"; then ok "default mode: no fastboot call, sha256 printed"; else bad "default mode"; fi

	: > "$t/calls"; "$self" --probe "$t/img" > "$t/o2" 2>&1; rc=$?
	if [ $rc = 0 ] && [ -s "$t/calls" ] && ! writes; then ok "--probe: only getvars/devices"; else bad "--probe ran a write or failed"; fi

	touch "$t/nodev"; : > "$t/calls"; "$self" --probe "$t/img" > "$t/o2b" 2>&1; rc=$?
	if [ $rc != 0 ] && ! grep -q getvar "$t/calls" && ! writes; then ok "--probe, no device attached: refused, no getvar"; else bad "--probe without device ran getvar (rc=$rc)"; fi
	: > "$t/calls"; "$self" --go "$t/img" < /dev/null > "$t/o2c" 2>&1; rc=$?
	if [ $rc != 0 ] && ! grep -q getvar "$t/calls" && ! writes; then ok "--go, no device attached: refused, no getvar"; else bad "--go without device ran getvar (rc=$rc)"; fi
	rm "$t/nodev"

	: > "$t/calls"; "$self" --serial HIMAXUNIT1 --probe "$t/img" > "$t/o3" 2>&1; rc=$?
	if [ $rc != 0 ] && [ ! -s "$t/calls" ]; then ok "daily-use serial refused, no call"; else bad "daily-use serial"; fi

	: > "$t/calls"; "$self" --go "$t/img" < /dev/null > "$t/o4" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "--go without terminal: no write"; else bad "--go without terminal"; fi

	# fake firmware dump: 6 pairs equal, plus boot/dtbo/vbmeta that differ on purpose
	for p in modem aop xbl tz hyp devcfg; do for sl in a b; do echo "$(printf '%s' "$p" | sha256sum | cut -d' ' -f1)  ${p}_$sl"; done; done > "$t/fw.ok"
	for p in boot dtbo vbmeta; do for sl in a b; do echo "$(printf '%s%s' "$p" "$sl" | sha256sum | cut -d' ' -f1)  ${p}_$sl"; done; done >> "$t/fw.ok"
	sed "s/^[0-9a-f]*  tz_b$/$(printf other | sha256sum | cut -d' ' -f1)  tz_b/" "$t/fw.ok" > "$t/fw.bad"
	# in-process entry for confirmed runs: TESTMODE lives only in this subshell
	go() { ( TESTMODE=1; main --go "$@" ); }
	GOARGS=(--battery-pct 90 --fw-hashes "$t/fw.ok")
	ANS=$'flash boot_b\nset_active b\nreboot'

	: > "$t/calls"; go "${GOARGS[@]}" "$t/nocmd" <<< "yes" > "$t/o5" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "--go refused for image without cmdline"; else bad "--go bad image"; fi

	: > "$t/calls"; FAKE_SLOT=b go "${GOARGS[@]}" "$t/img" <<< "x" > "$t/o6" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "--go refused when current slot is b"; else bad "--go slot b"; fi

	: > "$t/calls"; go "${GOARGS[@]}" "$t/img" <<< "no" > "$t/o7" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes; then ok "--go with wrong confirmation: no write"; else bad "--go wrong confirm"; fi

	# the old env var must not matter: a real --go with piped answers writes nothing
	: > "$t/calls"; SLOT_FALLBACK_SELFTEST_STDIN=1 "$self" --go "${GOARGS[@]}" "$t/img" <<< "$ANS" > "$t/o9" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes && grep -q 'interactive terminal' "$t/o9"; then ok "env var set, real --go, piped answers: refused, no write"; else bad "env var bypass (rc=$rc)"; fi

	: > "$t/calls"; go --fw-hashes "$t/fw.ok" "$t/img" <<< "$ANS" > "$t/o10" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes && grep -q 'battery-pct' "$t/o10"; then ok "--go without --battery-pct refused"; else bad "no battery pct"; fi

	: > "$t/calls"; go --battery-pct 79 --fw-hashes "$t/fw.ok" "$t/img" <<< "$ANS" > "$t/o11" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes && grep -q 'below 80' "$t/o11"; then ok "--go at 79% refused"; else bad "79 pct"; fi

	: > "$t/calls"; FAKE_MV=3700 go "${GOARGS[@]}" "$t/img" <<< "$ANS" > "$t/o12" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes && grep -q 'mV' "$t/o12"; then ok "--go with low battery-voltage refused"; else bad "low mV"; fi

	: > "$t/calls"; go --battery-pct 90 "$t/img" <<< "$ANS" > "$t/o13" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes && grep -q 'fw-hashes' "$t/o13"; then ok "--go without firmware hashes refused"; else bad "no fw hashes"; fi

	: > "$t/calls"; go --battery-pct 90 --fw-hashes "$t/fw.bad" "$t/img" <<< "$ANS" > "$t/o14" 2>&1; rc=$?
	if [ $rc != 0 ] && ! writes && grep -q 'differ' "$t/o14"; then ok "--go with firmware A != B refused"; else bad "fw differ"; fi

	rm -f "$t/slot"; : > "$t/calls"; go "${GOARGS[@]}" "$t/img" <<< "$ANS" > "$t/o8" 2>&1; rc=$?
	if [ $rc = 0 ] && grep -q 'flash boot_b' "$t/calls" && grep -q 'set_active b' "$t/calls" && ! grep -q 'set_active a' "$t/calls"; then ok "--go with confirmations runs the three writes"; else bad "--go full path (rc=$rc)"; fi
	[ $fail = 0 ] && echo "selftest passed" || { echo "selftest FAILED"; exit 1; }
}

main() {
	while [ $# -gt 0 ]; do
		case $1 in
		--probe) PROBE=1 ;;
		--go) GO=1 ;;
		--serial) shift; SERIAL=${1:-} ;;
		--battery-pct) shift; BATPCT=${1:-} ;;
		--fw-hashes) shift; FWHASH=${1:-} ;;
		-h|--help) sed -n '2,30p' "$0"; exit 0 ;;
		-*) die "unknown option $1" ;;
		*) DIR=$1 ;;
		esac
		shift
	done
	# Refusal texts identical to lib/doha-test.sh's doha_serial (no prefix).
	if [ "$SERIAL" = HIMAXUNIT1 ]; then echo "refusing serial $SERIAL: the daily-use phone, never touched" >&2; exit 2; fi
	[ "$SERIAL" = "$TEST_SERIAL" ] || { echo "refusing serial '$SERIAL': only $TEST_SERIAL (the test unit) is allowed" >&2; exit 2; }
	[ -n "$DIR" ] || die "usage: $0 [--probe] [--go] <image-dir> | selftest"

	plan
	# One attached check, before any getvar or write in every mode that
	# talks to fastboot (the default mode makes no fastboot call at all).
	if [ "$PROBE" = 1 ] || [ "$GO" = 1 ]; then
		fastboot devices 2>&1 | grep -aq "^$SERIAL[[:space:]]" || not_attached
	fi
	if [ "$PROBE" = 1 ]; then probe; fi

	if [ "$GO" = 0 ]; then
		echo
		echo "Dry run: nothing was written. Use --go for the real run (owner present)."
		exit 0
	fi

	# --go: all checks first
	img=$DIR/boot.img
	problems=$(check_image "$img") || die "refusing --go: $problems"
	slot=$(cur_slot)
	[ "$slot" = a ] || die "refusing --go: current slot is '${slot:-unknown}', must be a"
	size=$(part_size)
	[ -n "$size" ] || die "refusing --go: couldn't read partition-size:boot_b"
	[ "$(fsize "$img")" -le "$size" ] || die "refusing --go: boot.img ($(fsize "$img") B) larger than boot_b ($size B)"
	sum=$(sha "$img")
	problems=$(check_fw_hashes "$FWHASH") || die "refusing --go: $problems"
	problems=$(check_battery) || die "refusing --go: $problems"
	echo "checks passed: slot a, image $(fsize "$img") B <= $size B, slot suffix _b, bring-up timer present, firmware A = B, battery $BATPCT%"

	confirm "3b flash boot_b slot=b image=$img sha256=$sum" "flash boot_b"
	fastboot -s "$SERIAL" flash boot_b "$img" || die "flash failed"
	[ "$(cur_slot)" = a ] || die "slot is no longer a after flash: stop"

	confirm "4a set_active b (GPT slot bits, both copies; if abl warns 'risk of bricking HW' STOP)" "set_active b"
	fastboot -s "$SERIAL" set_active b 2>&1 | tee /dev/stderr | grep -aqi 'risk of bricking' &&
		die "abl warned about bricking: STOP, do not repeat. Recover with: fastboot -s $SERIAL set_active a"
	[ "$(cur_slot)" = b ] || die "slot is not b after set_active: check by hand"

	confirm "4b reboot into mainline (uses one try of slot B)" "reboot"
	fastboot -s "$SERIAL" reboot
	echo "Rebooted. Continue with design steps 5-8 by hand."
}

# install-slotb.sh sources this file for its checks (fw hashes, battery,
# boot_b size, current slot, typed confirmation): run only when executed.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
	[ "${1:-}" = selftest ] && { run_selftest; exit; }
	main "$@"
fi
