#!/bin/bash
# NFC check for the mainline-era Android image (doha_android#235, backlog
# 152). Written at the desk, NOT yet run on the phone; modelled on the
# p1222d results (logs/p1222d/nfc1-3.txt). Drives only the test unit
# (doha_guard).
#
# Usage: nfc-check.sh run <runname> [-f]   (-f: reuse an existing log dir; logs: ~/doha/mainline/logs/<runname>/)
#        nfc-check.sh selftest        (fake adb, no phone)
# Env: NFC_WAIT (seconds between the two IRQ samples, default 10),
#      NFC_IRQ_MAX (max IRQ increase per sample window, default 50).
#
# Verdicts per check: PASS / FAIL / SKIP / INCONCLUSIVE. INCONCLUSIVE means
# the phone could not be asked (adb lost at the start or mid-run, an
# unreadable dmesg, an empty feature list): never a PASS and never a SKIP.
# Exit codes: 0 all PASS/SKIP, 1 a FAIL, 2 refused (not the test unit, log
# dir exists), 3 INCONCLUSIVE (and no FAIL), 4 NFC could NOT be restored to
# its original state (a WARNING says how to do it by hand; wins over the rest).
# SKIP "no NFC" only when the phone answered, lists features and has neither
# the node nor android.hardware.nfc.
#
# Checks:
#  1. /dev/nq-nci exists (ls only). No node and no android.hardware.nfc
#     feature = a unit without NFC: everything is SKIP, not FAIL. A feature
#     without the node is a FAIL.
#  2. the NFC service is registered (`service list`) and `dumpsys nfc`
#     shows a mState line.
#  3. the nq-nci IRQ count (found by name in /proc/interrupts) grows by at
#     most NFC_IRQ_MAX over NFC_WAIT s with NFC off, and again with NFC on
#     (a one-off jump while switching on is normal: p1222d saw 164 -> 300
#     once, then steady). Toggled only with `svc nfc enable|disable`; the
#     original state is restored on every exit path (trap).
#  4. dmesg has no nq-nci errors (error/fail/timeout/-EIO lines naming
#     nq-nci, or an "irq N: nobody cared") in lines NEWER than a baseline
#     (the last dmesg timestamp) taken at the start, so boot-time lines
#     don't count. An unreadable dmesg (non-root, denied, adb lost, a
#     buffer that went backwards = reboot) is INCONCLUSIVE.
#  5. /sys/module/nq_nci/parameters/allow_fw_dl reads off: 0, or N/false (a bool module
#     param prints N) (FAIL if 1/Y/true;
#     SKIP if the phone says the parameter does not exist; INCONCLUSIVE if
#     it can't be read).
#  6. the NFC firmware version, if dumpsys/logcat shows one (info only).
#  7. logcat "NxpFwDnld: NULL handler : unable to load the library file" is
#     printed as WARN, never counted as a fail: the HAL looks for an optional
#     firmware-download library and we do not want a download.
# NEVER opens /dev/nq-nci, issues ioctls or SET_PWR, or downloads NFC
# firmware: it only reads sysfs, procfs, dmesg, logcat and dumpsys.
# LIMITS (tag-less): no tag or reader is presented, so this proves the
# driver, the HAL service and the IRQ line are healthy and quiet, NOT that
# a tag can be read, a card emulated or a payment made. A passing run is
# necessary, not sufficient, for working NFC.
set -u
. "$(dirname "$0")/lib/doha-test.sh"
DOHA_SKIP=0 DOHA_INCONC=0
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }
nfc_inconc() { DOHA_INCONC=$((DOHA_INCONC + 1)); echo "INCONCLUSIVE $*"; }
NFC_ORIG='' NFC_CHANGED=0 NFC_RESTORE_FAILED=0 NFC_PEND='' NFC_DM_TS='' NFC_DM_OK=0

# nfc_state: prints mState (empty if the line is missing); rc 1 = adb failed.
nfc_state() { local o; o=$(doha_sh_out dumpsys nfc) || return 1; printf '%s\n' "$o" | sed -n 's/^ *mState=//p' | head -1; }
# nfc_settled: like nfc_state, but waits (NFC_TRANS_WAIT s) out turning_on/turning_off.
nfc_settled() {
	local dl=$(( $(date +%s) + ${NFC_TRANS_WAIT:-20} )) s
	while :; do
		s=$(nfc_state) || return 1
		case $s in turning*) [ "$(date +%s)" -lt "$dl" ] || { echo "$s"; return 0; }; sleep "${DOHA_POLL:-2}" ;; *) echo "$s"; return 0 ;; esac
	done
}
# nfc_set on|off: svc nfc enable|disable, then wait for the state to settle.
# 0 reached, 1 not reached (state readable), 2 the last state read failed (adb).
nfc_set() {
	local want=$1 dl s cmd=disable rc=1
	[ "$want" = on ] && cmd=enable
	doha_sh "svc nfc $cmd" > /dev/null 2>&1
	dl=$(( $(date +%s) + ${NFC_SET_WAIT:-20} ))
	while :; do
		if s=$(nfc_state); then rc=1; [ "$s" = "$want" ] && return 0; else rc=2; fi
		[ "$(date +%s)" -lt "$dl" ] || return "$rc"
		sleep "${DOHA_POLL:-2}"
	done
}
# nfc_restore: put NFC back to NFC_ORIG and VERIFY it. A signal during it is
# only recorded (NFC_PEND), never aborts it. NFC_CHANGED stays 1 until the
# original state was read back; on failure it warns and sets NFC_RESTORE_FAILED.
nfc_restore() {
	trap 'NFC_PEND=130' INT; trap 'NFC_PEND=143' TERM; trap 'NFC_PEND=129' HUP
	[ "$NFC_CHANGED" = 1 ] || return 0
	local o=$NFC_ORIG s='' i
	for i in 1 2 3; do
		if s=$(AT=10 nfc_state) && [ "$s" = "$o" ]; then NFC_CHANGED=0; return 0; fi
		[ "$i" = 3 ] && break
		AT=10 nfc_set "$o"
	done
	NFC_RESTORE_FAILED=1
	echo "WARNING: NFC RESTORE FAILED: NFC was '$o' before this run and is now '${s:-unreadable (adb lost?)}'. Restore it by hand: adb -s ${DOHA_S:-<test unit>} shell svc nfc $([ "$o" = on ] && echo enable || echo disable)" >&2
	return 1
}
nfc_arm() { trap 'nfc_sig 130' INT; trap 'nfc_sig 143' TERM; trap 'nfc_sig 129' HUP; }
# nfc_sig rc: a second signal must not cut the restore short.
nfc_sig() { trap '' INT TERM HUP; trap - EXIT; nfc_restore; [ "$NFC_RESTORE_FAILED" = 1 ] && exit 4; exit "$1"; }
nfc_exit() { local rc=$?; trap '' INT TERM HUP; trap - EXIT; nfc_restore; [ "$NFC_RESTORE_FAILED" = 1 ] && exit 4; exit "$rc"; }
# nfc_restore_safe: the normal-path restore; re-arms the traps and honours a
# signal that arrived meanwhile.
nfc_restore_safe() {
	local r; NFC_PEND=''; nfc_restore; r=$?; nfc_arm
	[ -z "$NFC_PEND" ] || nfc_sig "$NFC_PEND"
	return "$r"
}
trap nfc_exit EXIT
nfc_arm

# nfc_irq: sum of the per-CPU counts on the nq-nci line. Prints nothing if
# there is no such line; rc 1 = adb failed.
nfc_irq() {
	local o; o=$(doha_sh_out 'grep nq-nci /proc/interrupts') || return 1
	printf '%s\n' "$o" | awk '/nq-nci/ { s = 0; for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) s += $i; print s; exit }'
}
# nfc_irq_steady label: two samples NFC_WAIT s apart. rc 2 = adb lost.
nfc_irq_steady() {
	local lb=$1 a b ra=0 rb=0 max=${NFC_IRQ_MAX:-50}
	a=$(nfc_irq) || ra=1; sleep "${NFC_WAIT:-10}"; b=$(nfc_irq) || rb=1
	echo "irq $lb: ${a:-?} -> ${b:-?} over ${NFC_WAIT:-10} s" | tee -a "$L/irq.txt"
	if [ "$ra$rb" != 00 ]; then nfc_inconc "irq $lb: adb failed reading /proc/interrupts: not judged"; return 2; fi
	case $a$b in ''|*[!0-9]*) doha_fail "irq $lb: can't read the nq-nci count from /proc/interrupts"; return 0 ;; esac
	if [ "$((b - a))" -le "$max" ]; then doha_pass "irq $lb: steady ($a -> $b, +$((b - a)), limit $max)"
	else doha_fail "irq $lb: storm, +$((b - a)) in ${NFC_WAIT:-10} s (limit $max)"; fi
	return 0
}
# dmesg helpers (stdin = dmesg text): last "[ secs.usecs]" timestamp, and the
# lines after a timestamp.
nfc_dm_lastts() { awk 'match($0, /^\[ *[0-9]+\.[0-9]+\]/) { t = substr($0, RSTART + 1, RLENGTH - 2); gsub(/ /, "", t); l = t } END { if (l != "") print l }'; }
nfc_dm_after() { awk -v b="$1" 'match($0, /^\[ *[0-9]+\.[0-9]+\]/) { t = substr($0, RSTART + 1, RLENGTH - 2); gsub(/ /, "", t); p = (t + 0 > b + 0) } p'; }
# nfc_dm_baseline: remember where dmesg stands now. NFC_DM_OK=1 only if it was
# readable (timestamped lines).
# nfc_bootid: this boot's id; empty if unreadable. A changed id is the only
# reliable reboot sign: after a reboot the new uptime can pass the old timestamp.
nfc_bootid() { local b; b=$(doha_sh_out cat /proc/sys/kernel/random/boot_id) || return 0; b=$(printf '%s\n' "$b" | head -1 | tr -d ' \t'); case $b in *[!0-9a-fA-F-]*|'') return 0 ;; esac; echo "$b"; }
nfc_dm_baseline() {
	local o
	NFC_DM_OK=0 NFC_DM_TS='' NFC_BOOT0=$(nfc_bootid)
	o=$(doha_sh_out dmesg) || return 0
	NFC_DM_TS=$(printf '%s\n' "$o" | nfc_dm_lastts)
	[ -n "$NFC_DM_TS" ] && NFC_DM_OK=1
	return 0
}
nfc_dm_verdict() {
	local o e bad b
	if [ "$NFC_DM_OK" != 1 ]; then nfc_inconc "dmesg: unreadable at the start (no root, denied, or adb failed): no baseline, not judged"; return; fi
	[ -n "$NFC_BOOT0" ] || { nfc_inconc "dmesg: boot_id unreadable at the start: a reboot could not be told apart, not judged"; return; }
	b=$(nfc_bootid)
	[ -n "$b" ] || { nfc_inconc "dmesg: boot_id unreadable at the end: not judged"; return; }
	[ "$b" = "$NFC_BOOT0" ] || { nfc_inconc "dmesg: boot_id changed since the start: the phone rebooted, not judged"; return; }
	o=$(doha_sh_out dmesg) || { nfc_inconc "dmesg: adb failed reading it: not judged"; return; }
	e=$(printf '%s\n' "$o" | nfc_dm_lastts)
	[ -n "$e" ] || { nfc_inconc "dmesg: unreadable at the end (no timestamped lines): not judged"; return; }
	if awk -v e="$e" -v b="$NFC_DM_TS" 'BEGIN { exit !(e + 0 < b + 0) }'; then
		nfc_inconc "dmesg: newest line ($e) is older than the baseline ($NFC_DM_TS): the phone rebooted? not judged"; return
	fi
	printf '%s\n' "$o" | nfc_dm_after "$NFC_DM_TS" | grep -iE 'nq-nci|nq_nci|nobody cared' | doha_redact > "$L/dmesg-nfc.txt"
	bad=$(grep -iE 'nobody cared|(nq-nci|nq_nci).*(error|fail|timeout|-110|-121|-5\b|storm)|(error|fail|timeout).*(nq-nci|nq_nci)' "$L/dmesg-nfc.txt" | head -3)
	if [ -n "$bad" ]; then doha_fail "dmesg: nq-nci errors since the baseline ($NFC_DM_TS): $bad"
	else doha_pass "dmesg: no nq-nci errors since the baseline ($NFC_DM_TS; $(wc -l < "$L/dmesg-nfc.txt") new nq-nci lines)"; fi
}

nfc_run() {
	local run=$1 force=${2:-} feat node st fw v r lost=0 o
	doha_guard || return 2
	L=$(doha_logdir "$run" $force) || return 2
	echo "limits: no tag or reader is presented; this checks driver, HAL service and IRQ quietness only, not tag read, card emulation or payment. Read-only: /dev/nq-nci is never opened, no ioctl, no firmware download."
	# 0. the phone must answer at all: otherwise nothing below means anything
	if ! doha_sh_out true > /dev/null; then
		nfc_inconc "start: adb does not answer shell commands (offline? unauthorized?): nothing was checked"
		nfc_end; return $?
	fi
	doha_root > /dev/null 2>&1; r=$?
	case $r in
	0) ;;
	2) nfc_inconc "start: adb did not come back after 'adb root': nothing was checked"; nfc_end; return $? ;;
	*) echo "note: no adb root, dmesg may be unreadable" >&2 ;;
	esac
	nfc_dm_baseline
	# 1. node
	o=$(doha_sh_out pm list features) || { nfc_inconc "node: adb failed listing features: not judged (no NFC verdict)"; nfc_end; return $?; }
	printf '%s\n' "$o" | grep -q '^feature:' || { nfc_inconc "node: 'pm list features' returned no feature lines: can't tell whether this unit has NFC"; nfc_end; return $?; }
	feat=$(printf '%s\n' "$o" | grep -ci 'android.hardware.nfc')
	node=$(doha_sh_out '[ -e /dev/nq-nci ] && echo present || echo absent') || { nfc_inconc "node: adb failed checking /dev/nq-nci: not judged"; nfc_end; return $?; }
	if [ "$node" = present ]; then doha_pass "node: /dev/nq-nci exists"
	elif [ "$node" != absent ]; then nfc_inconc "node: unexpected answer '$node' checking /dev/nq-nci"; nfc_end; return $?
	elif [ "${feat:-0}" = 0 ]; then
		doha_skip "node: no /dev/nq-nci and no android.hardware.nfc feature: this unit has no NFC"
		doha_skip "service, irq, dmesg, allow_fw_dl, firmware: no NFC"
		nfc_end; return $?
	else doha_fail "node: /dev/nq-nci missing although the NFC feature is declared"
		doha_skip "irq/service checks: no node"; nfc_end; return $?; fi
	# 2. service
	if o=$(doha_sh_out service list); then
		printf '%s\n' "$o" | grep -i nfc > "$L/service-list.txt"
		if [ -s "$L/service-list.txt" ]; then doha_pass "service: NFC service registered ($(head -1 "$L/service-list.txt" | cut -c1-60))"
		else doha_fail "service: nothing NFC in 'service list'"; fi
	else nfc_inconc "service: adb failed running 'service list': not judged"; fi
	doha_sh_out dumpsys nfc | doha_redact > "$L/dumpsys-nfc.txt"
	st=''
	if o=$(nfc_settled); then
		case $o in
		on|off) st=$o; NFC_ORIG=$o; doha_pass "service: dumpsys nfc mState=$o" ;;
		'') doha_fail "service: dumpsys nfc shows no mState line" ;;
		*) doha_fail "service: dumpsys nfc mState=$o (not on/off)" ;; esac
	else nfc_inconc "service: adb failed reading dumpsys nfc: not judged, NFC not toggled"; fi
	# 3. irq, NFC off then on
	if [ -n "$st" ]; then
		NFC_CHANGED=1
		nfc_set off; r=$?
		case $r in 0) nfc_irq_steady "NFC off" || lost=1 ;; 1) doha_fail "irq NFC off: state did not become off" ;; *) lost=1; nfc_inconc "irq NFC off: adb lost while switching NFC off: not judged" ;; esac
		if [ "$lost" = 1 ]; then nfc_inconc "irq NFC on: not run, adb lost"
		else
			nfc_set on; r=$?
			case $r in 0) sleep "${NFC_SETTLE:-3}"; nfc_irq_steady "NFC on" || lost=1 ;; 1) doha_fail "irq NFC on: state did not become on" ;; *) lost=1; nfc_inconc "irq NFC on: adb lost while switching NFC on: not judged" ;; esac
		fi
		if nfc_restore_safe; then doha_pass "restore: NFC back to its original state ($st), verified"
		else doha_fail "restore: NFC is NOT back to '$st' (see the WARNING)"; fi
	else doha_skip "irq: no usable NFC state, not toggling"; fi
	# 4. dmesg, against the baseline from the start
	nfc_dm_verdict
	# 5. firmware download gate
	if v=$(doha_sh_out 'if [ -e /sys/module/nq_nci/parameters/allow_fw_dl ]; then cat /sys/module/nq_nci/parameters/allow_fw_dl 2>&1; else echo ABSENT; fi'); then
		v=$(printf '%s' "$v" | tr -d ' \n')
		case $v in
		0|N|n|false|False|no) doha_pass "allow_fw_dl: $v" ;;
		1|Y|y|true|True|yes) doha_fail "allow_fw_dl: $v (NFC firmware download is enabled; it must stay 0)" ;;
		ABSENT) doha_skip "allow_fw_dl: parameter not present (the phone answered)" ;;
		''|*[Dd]enied*|*ermission*) nfc_inconc "allow_fw_dl: unreadable ('${v:-empty}', no root?): not judged" ;;
		*) doha_fail "allow_fw_dl: unexpected value '$v'" ;; esac
	else nfc_inconc "allow_fw_dl: adb failed reading it: not judged"; fi
	# 6. firmware version (info)
	{ doha_sh_out dumpsys nfc; doha_sh_out logcat -d; } 2> /dev/null | grep -iE 'fw ?version|firmware ?version|fw_ver' | doha_redact | head -3 > "$L/fwver.txt"
	fw=$(head -1 "$L/fwver.txt")
	echo "firmware version: ${fw:-not shown by dumpsys or logcat}"
	# 7. the HAL's optional firmware-download library (WARN only, never a fail)
	if doha_sh_out logcat -d 2> /dev/null | grep -q 'NxpFwDnld: NULL handler : unable to load the library file'; then
		echo "WARN logcat: NxpFwDnld 'unable to load the library file': the HAL looks for an optional firmware-download library; none is installed and no download is wanted, so this is expected (not a fail)"
	fi
	# the info reads above can't fail a run, but a phone that vanished must show
	doha_sh_out true > /dev/null || nfc_inconc "end: adb no longer answers: the info reads (firmware version, logcat) were not made"
	nfc_end
}
nfc_end() {
	echo "nfc-check: $DOHA_PASS passed, $DOHA_FAIL failed, $DOHA_SKIP skipped, $DOHA_INCONC inconclusive" | tee "$L/summary.txt"
	if [ "$NFC_RESTORE_FAILED" = 1 ]; then echo "nfc-check: NFC WAS NOT RESTORED to its original state: see the WARNING above"; return 4; fi
	[ "$DOHA_FAIL" = 0 ] || return 1
	[ "$DOHA_INCONC" = 0 ] || { echo "nfc-check: INCONCLUSIVE (rc 3): the phone could not always be asked; this is neither a PASS nor a FAIL"; return 3; }
	return 0
}

# ---- selftest ---------------------------------------------------------------
# State files in the fake's dir: nonode, nofeature, nofeatempty (pm prints no
# feature lines), nosvc, fwdl (value of allow_fw_dl), nofwdl (parameter
# absent), fwdenied, dmesgerr (errors NEWER than the baseline), dmold (errors
# already in the buffer at the baseline), dmesgdenied, dmdie (the 2nd dmesg
# kills adb), dmreboot (the 2nd dmesg is shorter: a reboot), fwver,
# stormoff / stormon (IRQ step added per read while NFC is off / on), stuck
# (svc ignored), stuckon (svc enable ignored), slowon (svc enable takes 2 s),
# shelldead (every shell command fails), die_on_off (adb dies when NFC is
# switched off), transient (first dumpsys nfc says turning_on).
nfc_fake() {
	local d=$1 f=$(dirname "$0")/tests/fixtures/nfc; mkdir -p "$d/bin"
	echo TESTUNIT01 > "$d/serial"; echo on > "$d/state"; echo 154 > "$d/irq"; echo 0 > "$d/fwdl"; cp -r "$f" "$d/fx"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; root|wait-for-device) exit 0 ;; shell) shift ;; *) exit 0 ;; esac
[ -e "$d/shelldead" ] && exit 1
fx=$d/fx; st=$(cat "$d/state"); c="$*"
case $c in *"; echo DOHA_EOT") c=${c%"; echo DOHA_EOT"}; trap 'echo DOHA_EOT' EXIT ;; esac
case "$c" in
true) ;;
"id -u") echo 0 ;;
"[ -e /dev/nq-nci ] && echo present || echo absent") [ -e "$d/nonode" ] && echo absent || echo present ;;
"pm list features") [ -e "$d/nofeatempty" ] && exit 0; echo feature:android.hardware.touchscreen; [ -e "$d/nofeature" ] || echo feature:android.hardware.nfc ;;
"service list") [ -e "$d/nosvc" ] || { echo "Found 2 services:"; sed 's/^/0\t/' "$fx/service-list.txt"; } ;;
"dumpsys nfc") echo "NFC Service"
	if [ -e "$d/transient" ]; then rm -f "$d/transient"; echo "mState=turning_on"; else echo "mState=$st"; fi
	cat "$fx/dumpsys-nfc-rest.txt" ;;
"grep nq-nci /proc/interrupts")
	n=$(cat "$d/irq"); [ -e "$d/storm$st" ] && n=$((n + $(cat "$d/storm$st"))); echo $n > "$d/irq"
	sed -E "s/^( 164: +)[0-9]+/\1$n/" "$fx/interrupts-line.txt" ;;
"svc nfc enable"|"svc nfc disable")
	[ -e "$d/stuck" ] && exit 0
	case "$c" in
	*enable) [ -e "$d/stuckon" ] && exit 0; [ -e "$d/slowon" ] && sleep 2; echo on > "$d/state"; echo $(( $(cat "$d/irq") + 146 )) > "$d/irq" ;;
	*) echo off > "$d/state"; [ -e "$d/die_on_off" ] && touch "$d/shelldead" ;; esac ;;
*allow_fw_dl*)
	if [ -e "$d/nofwdl" ]; then echo ABSENT; elif [ -e "$d/fwdenied" ]; then echo "cat: /sys/module/nq_nci/parameters/allow_fw_dl: Permission denied"; else cat "$d/fwdl"; fi ;;
"cat /proc/sys/kernel/random/boot_id")
	[ -e "$d/bidnone" ] && { echo "cat: boot_id: No such file"; exit 1; }
	b=$(( $(cat "$d/bn" 2>/dev/null || echo 0) + 1 )); echo $b > "$d/bn"
	if [ "$b" -ge 2 ] && [ -e "$d/bidchg" ]; then echo 22222222-2222-2222-2222-222222222222; else echo 11111111-1111-1111-1111-111111111111; fi ;;
dmesg) n=$(( $(cat "$d/dmn" 2>/dev/null || echo 0) + 1 )); echo $n > "$d/dmn"
	[ -e "$d/dmesgdenied" ] && { echo "dmesg: klogctl: Operation not permitted"; exit 0; }
	[ "$n" -ge 2 ] && [ -e "$d/dmdie" ] && { touch "$d/shelldead"; trap - EXIT; exit 1; }
	[ "$n" -ge 2 ] && [ -e "$d/dmreboot" ] && { head -2 "$fx/dmesg-clean.txt"; exit 0; }
	cat "$fx/dmesg-clean.txt"; [ -e "$d/dmold" ] && cat "$fx/dmesg-err.txt"
	[ "$n" -ge 2 ] && { echo "[  900.000000] nq-nci 0-0028: nfc on"; [ -e "$d/dmesgerr" ] && sed 's/^\[ *[0-9.]*\]/[  950.000000]/' "$fx/dmesg-err.txt"; }
	exit 0 ;;
"logcat -d") cat "$fx/logcat-nxp.txt"; [ -e "$d/fwdlmsg" ] && cat "$fx/logcat-fwdl.txt"; [ -e "$d/fwver" ] && cat "$fx/logcat-fwver.txt" ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
# nfc_sigcase DIR SIG RC [slowon|stuckon] [second]: `run` for real with INT/HUP
# ignored at entry (`&`, nohup), NFC off while it samples; SIG there; expect
# RC, NFC back on (stuckon: still off, rc 4 and a WARNING). With `second`,
# INT, HUP and TERM arrive again while the slow restore runs: it must still
# complete.
nfc_sigcase() {
	local d=$1 sg=$2 want=$3 extra=${4:-} second=${5:-} pid i rc tag=sig$2${4:-}${5:-}
	nfc_clr; : > "$d/log"; echo on > "$d/state"; echo 154 > "$d/irq"
	[ -n "$extra" ] && touch "$d/$extra"
	NFC_WAIT=3 bash -c 'trap "" INT HUP; exec bash "$0" run "$1"' "$0" "$tag" > "$d/sig.out" 2>&1 &
	pid=$!
	for i in $(seq 100); do [ "$(cat "$d/state")" = off ] && break; sleep 0.1; done
	sleep 0.3; : > "$d/log"; kill -"$sg" "$pid"
	if [ -n "$second" ]; then
		for i in $(seq 100); do grep -q 'svc nfc enable' "$d/log" && break; sleep 0.1; done
		kill -INT "$pid"; kill -HUP "$pid"; kill -TERM "$pid"
	fi
	wait "$pid"; rc=$?
	if [ "$extra" = stuckon ]; then
		doha_expect "${tag}_rc" "$rc" 4
		doha_expect "${tag}_state_left_off" "$(cat "$d/state")" off
		doha_expect "${tag}_warns" "$(grep -c 'NFC RESTORE FAILED' "$d/sig.out")" 1
	else
		doha_expect "${tag}_rc" "$rc" "$want"
		doha_expect "${tag}_restored" "$(cat "$d/state")" on
		doha_expect "${tag}_no_warning" "$(grep -c 'RESTORE FAILED' "$d/sig.out")" 0
	fi
	doha_expect "${tag}_no_verdict" "$(grep -c -E '^(PASS|FAIL) restore' "$d/sig.out")" 0
	nfc_clr; pkill -f "sleep 3" -P "$pid" 2> /dev/null; true
}
nfc_selftest() {
	local t r oldpath=$PATH out; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0 DOHA_INCONC=0; nfc_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_ROOT_SLEEP=0 DOHA_LOGS=$t/logs DOHA_POLL=0 NFC_WAIT=0 NFC_SETTLE=0 NFC_SET_WAIT=2 NFC_TRANS_WAIT=2; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	nfc_clr() { rm -f "$t"/{nonode,nofeature,nofeatempty,nosvc,nofwdl,fwdenied,dmesgerr,dmold,dmesgdenied,dmdie,dmreboot,bidchg,bidnone,bn,fwver,fwdlmsg,stormon,stormoff,stuck,stuckon,slowon,shelldead,die_on_off,transient,dmn}; echo 0 > "$t/fwdl"; }
	# go: a run on the fake with the state files the caller set after nfc_clr (go does not clear them)
	go() { : > "$t/log"; echo on > "$t/state"; echo 154 > "$t/irq"; rm -f "$t/dmn" "$t/bn"
		out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0 DOHA_INCONC=0; nfc_run "$@" 2>&1; echo "rc=$?" ); }
	has() { echo "$out" | grep -qE "$1" && echo ok || echo no; }
	# good unit (the real p1222d values)
	nfc_clr; go good1
	doha_expect good_rc "$(has 'rc=0')" ok
	doha_expect good_counts "$(has '8 passed, 0 failed, 0 skipped, 0 inconclusive')" ok
	doha_expect good_irq_off "$(has 'PASS irq NFC off: steady')" ok
	doha_expect good_irq_on "$(has 'PASS irq NFC on: steady')" ok
	doha_expect good_enable_jump_ok "$(has 'PASS irq NFC on')" ok
	doha_expect good_fwdl "$(has 'PASS allow_fw_dl: 0')" ok
	doha_expect good_fwver_unshown "$(has 'firmware version: not shown')" ok
	doha_expect good_limits_stated "$(has 'limits: no tag or reader')" ok
	doha_expect good_restore_verified "$(has 'PASS restore: NFC back to its original state \(on\), verified')" ok
	doha_expect good_dmesg_baseline "$(has 'PASS dmesg: no nq-nci errors since the baseline .*1 new nq-nci lines')" ok
	doha_expect good_restored "$(cat "$t/state")" on
	doha_expect good_logs "$([ -s "$t/logs/good1/summary.txt" ] && echo y)" y
	# never opens the node, no ioctl, only the allowed commands
	grep -E 'nq-nci' "$t/log" | grep -vE '^(-s [A-Z0-9]+ )?shell (\[ -e /dev/nq-nci \] && echo present \|\| echo absent|grep nq-nci /proc/interrupts)(; echo DOHA_EOT)?$' > "$t/bad" || true
	grep -E 'cat /dev|ioctl|dd |SET_PWR|fw_dl|firmware' "$t/log" | grep -v allow_fw_dl >> "$t/bad" || true
	doha_expect never_opens_node "$([ -s "$t/bad" ] && cat "$t/bad" || echo clean)" clean
	grep -vE '^(-s [A-Z0-9]+ )?(devices|get-state|root|wait-for-device|shell (true|id -u|cat /proc/sys/kernel/random/boot_id|\[ -e /dev/nq-nci \] && echo present \|\| echo absent|pm list features|service list|dumpsys nfc|grep nq-nci /proc/interrupts|svc nfc (enable|disable)|if \[ -e /sys/module/nq_nci/parameters/allow_fw_dl \].*|dmesg|logcat -d)(; echo DOHA_EOT)?)$' "$t/log" > "$t/bad" || true
	doha_expect only_read_commands "$([ -s "$t/bad" ] && head -3 "$t/bad" || echo clean)" clean
	# existing log dir: refused (rc=2, nothing touched) unless -f
	go good1; doha_expect exists_refused_rc "$(has 'rc=2')" ok
	go good1 -f; doha_expect exists_force_rc "$(has 'rc=0')" ok
	# originally off: restored to off
	echo off > "$t/state"; : > "$t/log"; rm -f "$t/dmn"; out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0 DOHA_INCONC=0; nfc_run off1 2>&1; echo "rc=$?" )
	doha_expect off_restored "$(cat "$t/state")" off
	doha_expect off_rc "$(has 'rc=0')" ok
	# transitional mState at the start: waited out, not a FAIL
	nfc_clr; touch "$t/transient"; go trans1
	doha_expect trans_rc "$(has 'rc=0')" ok; doha_expect trans_state_ok "$(has 'PASS service: dumpsys nfc mState=on')" ok
	# IRQ storm, NFC on / NFC off
	nfc_clr; echo 5000 > "$t/stormon"; go storm1
	doha_expect storm_on_fails "$(has 'FAIL irq NFC on: storm')" ok; doha_expect storm_on_rc "$(has 'rc=1')" ok
	doha_expect storm_off_still_ok "$(has 'PASS irq NFC off: steady')" ok
	nfc_clr; echo 5000 > "$t/stormoff"; go storm2; doha_expect storm_off_fails "$(has 'FAIL irq NFC off: storm')" ok
	doha_expect storm_restored "$(cat "$t/state")" on
	# allow_fw_dl
	nfc_clr; echo 1 > "$t/fwdl"; go fwdl1; doha_expect fwdl1_fails "$(has 'FAIL allow_fw_dl: 1')" ok; doha_expect fwdl1_rc "$(has 'rc=1')" ok
	nfc_clr; touch "$t/nofwdl"; go fwdl2; doha_expect fwdl_absent_skips "$(has 'SKIP allow_fw_dl: parameter not present')" ok; doha_expect fwdl_absent_rc "$(has 'rc=0')" ok
	nfc_clr; echo N > "$t/fwdl"; go fwdlN; doha_expect fwdlN_passes "$(has 'PASS allow_fw_dl: N')" ok
	nfc_clr; echo Y > "$t/fwdl"; go fwdlY; doha_expect fwdlY_fails "$(has 'FAIL allow_fw_dl: Y')" ok
	nfc_clr; touch "$t/fwdenied"; go fwdl3
	doha_expect fwdl_denied_inconc "$(has 'INCONCLUSIVE allow_fw_dl: unreadable')" ok; doha_expect fwdl_denied_rc "$(has 'rc=3')" ok
	# dmesg errors newer than the baseline: FAIL; already in the buffer at the baseline: not counted
	nfc_clr; touch "$t/dmesgerr"; go dm1; doha_expect dmesg_err_fails "$(has 'FAIL dmesg: nq-nci errors')" ok; doha_expect dmesg_err_rc "$(has 'rc=1')" ok
	nfc_clr; touch "$t/dmold"; go dm2
	doha_expect dmesg_old_not_counted "$(has 'PASS dmesg: no nq-nci errors since the baseline')" ok; doha_expect dmesg_old_rc "$(has 'rc=0')" ok
	# dmesg unreadable (non-root): INCONCLUSIVE, never PASS, rc 3
	nfc_clr; touch "$t/dmesgdenied"; go dm3
	doha_expect dmesg_denied_inconc "$(has 'INCONCLUSIVE dmesg: unreadable at the start')" ok
	doha_expect dmesg_denied_no_pass "$(has 'PASS dmesg')" no; doha_expect dmesg_denied_rc "$(has 'rc=3')" ok
	# adb dies at the 2nd dmesg read (mid-run): INCONCLUSIVE for dmesg and the later reads, never PASS
	nfc_clr; touch "$t/dmdie"; go dm4
	doha_expect dmesg_midrun_inconc "$(has 'INCONCLUSIVE dmesg: adb failed reading it')" ok
	doha_expect dmesg_midrun_no_pass "$(has 'PASS dmesg')" no
	doha_expect midrun_fwdl_inconc "$(has 'INCONCLUSIVE allow_fw_dl: adb failed')" ok
	doha_expect midrun_no_skip "$(has 'SKIP allow_fw_dl')" no; doha_expect midrun_rc "$(has 'rc=3')" ok
	doha_expect midrun_state_on "$(cat "$t/state")" on
	# the buffer went backwards (reboot): not judged
	nfc_clr; touch "$t/dmreboot"; go dm5; doha_expect dmesg_reboot_inconc "$(has 'INCONCLUSIVE dmesg: newest line .* older than the baseline')" ok
	# a reboot whose new uptime passes the baseline timestamp: dmesg looks normal, boot_id differs
	nfc_clr; touch "$t/bidchg"; go bid1; doha_expect bootid_changed_inconc "$(has 'INCONCLUSIVE dmesg: boot_id changed')" ok
	doha_expect bootid_changed_no_pass "$(has 'PASS dmesg')" no; doha_expect bootid_changed_rc "$(has 'rc=3')" ok
	nfc_clr; touch "$t/bidnone"; go bid2; doha_expect bootid_unreadable_inconc "$(has 'INCONCLUSIVE dmesg: boot_id unreadable at the start')" ok
	doha_expect bootid_unreadable_no_pass "$(has 'PASS dmesg')" no; doha_expect bootid_unreadable_rc "$(has 'rc=3')" ok
	# firmware version shown
	nfc_clr; touch "$t/fwver"; go fw1; doha_expect fwver_shown "$(has 'firmware version: .*FW Version: 12.50.9')" ok
	# HAL's missing firmware-download library: WARN only, no fail, counts unchanged
	doha_expect warn_absent_when_clean "$(has 'WARN logcat: NxpFwDnld')" no
	nfc_clr; touch "$t/fwdlmsg"; go warn1
	doha_expect warn_shown "$(has 'WARN logcat: NxpFwDnld .unable to load the library file')" ok
	doha_expect warn_not_fail "$(has 'rc=0')" ok
	doha_expect warn_counts_same "$(has '8 passed, 0 failed, 0 skipped, 0 inconclusive')" ok
	# no service
	nfc_clr; touch "$t/nosvc"; go svc1; doha_expect nosvc_fails "$(has 'FAIL service: nothing NFC')" ok
	# state cannot be changed: fails, never loops forever
	nfc_clr; touch "$t/stuck"; go stuck1; doha_expect stuck_fails "$(has 'FAIL irq NFC off: state did not become off')" ok
	# restore cannot get NFC back on (svc enable ignored): FAIL, WARNING, rc 4, state left off
	nfc_clr; touch "$t/stuckon"; go stuckon1
	doha_expect restorefail_rc "$(has 'rc=4')" ok
	doha_expect restorefail_warns "$(has 'WARNING: NFC RESTORE FAILED: NFC was .on. before this run and is now .off.')" ok
	doha_expect restorefail_fail_line "$(has 'FAIL restore: NFC is NOT back')" ok
	doha_expect restorefail_no_pass_restore "$(has 'PASS restore')" no
	doha_expect restorefail_hint "$(has 'svc nfc enable')" ok
	doha_expect restorefail_state "$(cat "$t/state")" off
	# no-NFC SKU: the phone answered, no node, no feature: SKIP, rc 0
	nfc_clr; touch "$t/nonode" "$t/nofeature"; go nonfc1
	doha_expect nonfc_rc0 "$(has 'rc=0')" ok; doha_expect nonfc_skips "$(has 'SKIP node: no /dev/nq-nci')" ok
	doha_expect nonfc_no_fail "$(echo "$out" | grep -c '^FAIL')" 0
	doha_expect nonfc_no_inconc "$(echo "$out" | grep -c '^INCONCLUSIVE')" 0
	grep -qE 'svc nfc|dumpsys' "$t/log" && r=touched || r=quiet; doha_expect nonfc_nothing_toggled "$r" quiet
	# an EMPTY feature list is not "no NFC": INCONCLUSIVE, no SKIP
	nfc_clr; touch "$t/nonode" "$t/nofeatempty"; go nonfc2
	doha_expect emptyfeat_inconc "$(has "INCONCLUSIVE node: 'pm list features' returned no feature lines")" ok
	doha_expect emptyfeat_no_skip "$(has 'SKIP')" no; doha_expect emptyfeat_rc "$(has 'rc=3')" ok
	# feature declared but node missing: FAIL
	nfc_clr; touch "$t/nonode"; go nonode1; doha_expect nonode_feature_fails "$(has 'FAIL node: /dev/nq-nci missing')" ok
	# adb lost at the start: INCONCLUSIVE rc 3, no SKIP, no PASS, nothing toggled
	nfc_clr; touch "$t/shelldead"; go lost1
	doha_expect lost_start_inconc "$(has 'INCONCLUSIVE start: adb does not answer')" ok
	doha_expect lost_start_rc "$(has 'rc=3')" ok
	doha_expect lost_start_no_skip_pass "$(has '^(SKIP|PASS)')" no
	grep -qE 'svc nfc' "$t/log" && r=touched || r=quiet; doha_expect lost_start_nothing_toggled "$r" quiet
	# adb lost mid-run, right after NFC went off: INCONCLUSIVE, restore impossible: rc 4 + WARNING
	nfc_clr; touch "$t/die_on_off"; go lost2
	doha_expect lost_mid_inconc "$(has 'INCONCLUSIVE irq NFC off: adb lost while switching NFC off')" ok
	doha_expect lost_mid_no_pass_irq "$(has 'PASS irq')" no
	doha_expect lost_mid_restore_failed "$(has 'rc=4')" ok
	doha_expect lost_mid_warns "$(has 'WARNING: NFC RESTORE FAILED.*unreadable')" ok
	doha_expect lost_mid_no_skip "$(has '^SKIP (dmesg|allow_fw_dl)')" no
	# signals while NFC is switched off: state restored, INT/HUP ignored at entry
	for sg in TERM:143 HUP:129 INT:130; do nfc_sigcase "$t" "${sg%:*}" "${sg#*:}"; done
	# a second (and third) signal during a slow restore must not cut it short
	nfc_sigcase "$t" TERM 143 slowon second
	nfc_sigcase "$t" HUP 129 slowon second
	# a restore that fails on the signal path: rc 4 and a WARNING
	nfc_sigcase "$t" TERM 143 stuckon
	PATH=$oldpath
	doha_refusal_case nfc-check.sh "$0" run selftestrun
	rm -rf "${t:?}"; doha_summary "nfc-check.sh selftest"
}

case ${1:-} in
selftest) doha_int_default "$@"; nfc_selftest; exit $? ;;
run) doha_int_default "$@"; [ -n "${2:-}" ] || { echo "usage: $0 run <runname> [-f]" >&2; exit 2; }
	nfc_run "$2" "${3:-}"; exit $? ;;
*) echo "usage: $0 run <runname> [-f] | selftest" >&2; exit 2 ;;
esac
