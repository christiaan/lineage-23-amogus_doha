#!/bin/bash
# FPC1020 sideband driver check for draft kernel patch 0252 (doha_android#130,
# backlog item 1048). Written at the desk, NOT yet run on the phone: it is
# meant for the first image that carries 0252 (p1231). Drives only the test
# unit (doha_guard). Reads sysfs, procfs, debugfs (if already mounted), dmesg
# and properties; NO writes by default.
#
# Usage: fpc-sideband-check.sh run <runname> [-f] [--reset]   (logs: ~/doha/mainline/logs/<runname>/)
#        fpc-sideband-check.sh selftest                       (fake adb + fake sysfs tree, no phone)
# Env: FPC_WAIT (seconds between the two irq_cnt reads, default 5),
#      FPC_IRQ_MAX (largest irq_cnt increase accepted over that window, default 0).
#
# --reset (off by default): after the read-only checks, writes 1 to
#   /sys/class/fingerprint/fpc1020/hw_reset ONCE (the driver pulses the sensor's
#   reset line: released 100 us, asserted 5 ms, released 5 ms) and reports the
#   irq level and irq_cnt change plus new dmesg lines. This is the only write.
#   It never touches SPI or the trusted app. Keep a finger off the sensor.
#
# Verdicts: PASS / FAIL / SKIP / INCONCLUSIVE (the phone could not be asked, or
# a node was unreadable, e.g. no root: never a PASS).
# Exit codes: 0 all PASS/SKIP, 1 a FAIL, 2 refused (not the test unit, log dir
# exists), 3 INCONCLUSIVE (and no FAIL), 4 not an FPC unit (ro.vendor.hw.fps_id
# or vendor.doha.fps_id says egis/none: nothing checked, an Egis unit has no
# 0252 driver to test).
#
# Checks:
#  1. fps_id: vendor.doha.fps_id and ro.vendor.hw.fps_id (PR 951). Both empty =
#     an image without PR 951: info, the check goes on. Either set and not
#     "fpc": exit 4. The two disagreeing is a FAIL.
#  2. driver bound: /sys/bus/platform/drivers/fpc1020-tee exists and has a
#     device link (the DT node "fingerprint"). No dir: FAIL (module not
#     loaded / not built: /sys/module/fpc1020_tee is mentioned). Dir without
#     device: FAIL (not bound, probe failed or deferred).
#  3. sysfs nodes /sys/class/fingerprint/fpc1020/{irq,irq_cnt,hw_reset,
#     modalias,vendor}: present; irq, irq_cnt, modalias, vendor readable (and
#     "fpc1020" / "fpc"); hw_reset is write-only, only its presence is tested.
#  4. irq is 0 or 1; irq_cnt read twice FPC_WAIT s apart, unchanged (no finger).
#  5. wake IRQ: an "fpc1020" line in /proc/interrupts, and the device's
#     power/wakeup says enabled.
#  6. regulators fp_1p8 and fp_3p3 (the two fixed regulators on tlmm 128/127)
#     exist in /sys/class/regulator and are enabled; the debugfs regulator
#     summary and gpio list are shown if debugfs is mounted (info, never mounted
#     here).
#  7. dmesg: no fpc1020 error/failure/deferral and no WARNING/BUG/Oops naming
#     fpc1020 (whole buffer: the driver probes at boot).
# LIMITS: a passing run says the sideband lines come up and are quiet. It does
# not show that the sensor answers, that a finger is seen, or that the HAL runs.
set -u
. "$(dirname "$0")/lib/doha-test.sh"
DOHA_SKIP=0 DOHA_INCONC=0
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }
fpc_inconc() { DOHA_INCONC=$((DOHA_INCONC + 1)); echo "INCONCLUSIVE $*"; }
FPC_C=/sys/class/fingerprint/fpc1020 FPC_D=/sys/bus/platform/drivers/fpc1020-tee
NOREAD=__NOREAD__

# fpc_rd path: prints the file's content, or NOREAD; rc 1 = adb failed.
fpc_rd() { doha_sh_out "if [ -r $1 ]; then cat $1; else echo $NOREAD; fi"; }
fpc_end() {
	echo "fpc-sideband-check: $DOHA_PASS passed, $DOHA_FAIL failed, $DOHA_SKIP skipped, $DOHA_INCONC inconclusive"
	[ "$DOHA_FAIL" = 0 ] || return 1
	[ "$DOHA_INCONC" = 0 ] || return 3
	return 0
}

fpc_run() {
	local DM_N=0 run=$1 force='' reset=0 a v id1 id2 o drv dev n1 n2 irq wk w name st uv found reg
	shift; for a in "$@"; do case $a in -f) force=-f ;; --reset) reset=1 ;; *) echo "unknown option $a" >&2; return 2 ;; esac; done
	doha_guard || return 2
	L=$(doha_logdir "$run" $force) || return 2
	echo "limits: sideband lines only; says nothing about the sensor answering, a finger being seen or the HAL. $([ $reset = 1 ] && echo 'WRITE: --reset pulses hw_reset once.' || echo 'Read-only.')"
	if ! doha_sh_out true > /dev/null; then fpc_inconc "start: adb does not answer shell commands: nothing was checked"; fpc_end; return $?; fi
	doha_root > /dev/null 2>&1; [ $? = 2 ] && { fpc_inconc "start: adb did not come back after 'adb root'"; fpc_end; return $?; }
	# 1. unit variant
	id1=$(doha_sh_out getprop vendor.doha.fps_id) || { fpc_inconc "fps_id: adb failed reading the property"; fpc_end; return $?; }
	id2=$(doha_sh_out getprop ro.vendor.hw.fps_id)
	echo "fps_id: vendor.doha.fps_id='$id1' ro.vendor.hw.fps_id='$id2'"
	if [ -z "$id1$id2" ]; then echo "note: both fps_id properties empty (image without PR 951): assuming an FPC unit"
	else
		if [ -n "$id1" ] && [ -n "$id2" ] && [ "$id1" != "$id2" ]; then doha_fail "fps_id: the two properties disagree ('$id1' vs '$id2')"; fi
		for v in $id1 $id2; do
			[ "$v" = fpc ] || { echo "SKIP fps_id '$v': not an FPC unit (an Egis unit has no 0252 driver); nothing else checked"; DOHA_SKIP=$((DOHA_SKIP + 1)); fpc_end > /dev/null; return 4; }
		done
		[ "$DOHA_FAIL" = 0 ] && doha_pass "fps_id: fpc"
	fi
	# 2. driver bound
	drv=$(doha_sh_out "[ -d $FPC_D ] && ls $FPC_D || echo __NODIR__") || { fpc_inconc "driver: adb failed"; fpc_end; return $?; }
	if [ "$drv" = __NODIR__ ]; then
		doha_fail "driver: $FPC_D does not exist (module fpc1020-tee not loaded or not built; /sys/module/fpc1020_tee: $(doha_sh_out '[ -d /sys/module/fpc1020_tee ] && echo present || echo absent'))"
	else
		dev=$(printf '%s\n' "$drv" | grep -vE '^(bind|unbind|module|uevent)$' | head -1)
		if [ -n "$dev" ]; then doha_pass "driver: fpc1020-tee bound to $dev"
		else doha_fail "driver: fpc1020-tee registered but bound to no device (probe failed or deferred; see dmesg below)"; fi
	fi
	# 3. sysfs nodes
	if [ "$(doha_sh_out "[ -d $FPC_C ] && echo y || echo n")" != y ]; then
		doha_fail "nodes: $FPC_C missing"
	else
		for n1 in irq irq_cnt hw_reset modalias vendor; do
			[ "$(doha_sh_out "[ -e $FPC_C/$n1 ] && echo y || echo n")" = y ] && doha_pass "node $n1: present" || doha_fail "node $n1: missing"
		done
		for n1 in modalias:fpc1020 vendor:fpc; do
			v=$(fpc_rd "$FPC_C/${n1%%:*}") || { fpc_inconc "${n1%%:*}: adb failed"; continue; }
			case $v in "$NOREAD") fpc_inconc "${n1%%:*}: unreadable (not root?)" ;; "${n1##*:}") doha_pass "${n1%%:*}: $v" ;; *) doha_fail "${n1%%:*}: '$v', want '${n1##*:}'" ;; esac
		done
		# 4. irq level and count
		irq=$(fpc_rd $FPC_C/irq) || irq=$NOREAD
		case $irq in 0|1) doha_pass "irq: level $irq" ;; "$NOREAD") fpc_inconc "irq: unreadable (not root?)" ;; *) doha_fail "irq: '$irq', want 0 or 1" ;; esac
		n1=$(fpc_rd $FPC_C/irq_cnt) || n1=$NOREAD; sleep "${FPC_WAIT:-5}"; n2=$(fpc_rd $FPC_C/irq_cnt) || n2=$NOREAD
		case "$n1$n2" in *"$NOREAD"*) fpc_inconc "irq_cnt: unreadable (not root? adb lost?)" ;;
		*[!0-9]*) doha_fail "irq_cnt: not numbers ('$n1', '$n2')" ;;
		*) if [ "$n1" = "$n2" ]; then doha_pass "irq_cnt: $n1, unchanged over ${FPC_WAIT:-5} s"
		   elif [ "$((n2 - n1))" -le "${FPC_IRQ_MAX:-0}" ]; then doha_pass "irq_cnt: $n1 -> $n2 (within FPC_IRQ_MAX=${FPC_IRQ_MAX:-0})"
		   else doha_fail "irq_cnt: $n1 -> $n2 over ${FPC_WAIT:-5} s with no finger (stuck or noisy IRQ line)"; fi ;; esac
	fi
	# 5. wake IRQ
	o=$(doha_sh_out 'grep fpc1020 /proc/interrupts') || o=''
	[ -n "$o" ] && doha_pass "wake irq: /proc/interrupts has an fpc1020 line ($(printf '%s' "$o" | awk '{s=0; for(i=2;i<=NF&&$i~/^[0-9]+$/;i++) s+=$i; print "count " s}'))" || doha_fail "wake irq: no fpc1020 line in /proc/interrupts"
	w=$(doha_sh_out "cat $FPC_D/*/power/wakeup 2>/dev/null | head -1") || w=''
	case $w in enabled) doha_pass "wake irq: power/wakeup enabled" ;; '') fpc_inconc "wake irq: power/wakeup not readable (no bound device?)" ;; *) doha_fail "wake irq: power/wakeup is '$w', want enabled" ;; esac
	# 6. regulators
	o=$(doha_sh_out 'for r in /sys/class/regulator/regulator.*; do echo "$(cat $r/name) $(cat $r/state) $(cat $r/microvolts)"; done') || o=''
	printf '%s\n' "$o" > "$L/regulators.txt"
	for reg in fp_1p8:1800000 fp_3p3:3300000; do
		name=${reg%%:*}; uv=${reg##*:}; found=$(printf '%s\n' "$o" | grep "^$name " | head -1)
		if [ -z "$found" ]; then doha_fail "regulator $name: not in /sys/class/regulator"
		else st=$(echo "$found" | awk '{print $2}')
			[ "$st" = enabled ] && doha_pass "regulator $name: enabled ($(echo "$found" | awk '{print $3}') uV)" || doha_fail "regulator $name: state '$st', want enabled"; fi
	done
	o=$(doha_sh_out '[ -r /sys/kernel/debug/regulator/regulator_summary ] && grep fp_ /sys/kernel/debug/regulator/regulator_summary || echo "debugfs not mounted"') || o='adb failed'
	echo "info regulator_summary: $o" | tee -a "$L/debugfs.txt" | head -5
	o=$(doha_sh_out '[ -r /sys/kernel/debug/gpio ] && grep -E "gpio-(92|93|127|128) " /sys/kernel/debug/gpio || echo "debugfs gpio not readable"') || o='adb failed'
	echo "info gpio: $o" | tee -a "$L/debugfs.txt" | head -6
	# 7. dmesg
	o=$(doha_sh_out dmesg) || o=''
	if [ -z "$o" ] || printf '%s\n' "$o" | head -1 | grep -qiE 'not permitted|denied'; then fpc_inconc "dmesg: unreadable (not root? adb lost?)"
	else printf '%s\n' "$o" | grep -i 'fpc1020' > "$L/dmesg-fpc.txt"
		DM_N=$(printf '%s\n' "$o" | wc -l)
		if grep -qiE 'fail|error|defer|-EPROBE|WARNING|BUG:|Oops|splat' "$L/dmesg-fpc.txt"; then doha_fail "dmesg: fpc1020 problem: $(grep -iE 'fail|error|defer|-EPROBE|WARNING|BUG:|Oops' "$L/dmesg-fpc.txt" | head -2 | tr '\n' '|')"
		else doha_pass "dmesg: no fpc1020 errors, deferrals or splats ($(wc -l < "$L/dmesg-fpc.txt") fpc1020 lines)"; fi
	fi
	# --reset
	if [ $reset = 1 ]; then
		echo "WRITE: pulsing hw_reset once (--reset)"
		n1=$(fpc_rd $FPC_C/irq_cnt) || n1=$NOREAD
		doha_sh_out "echo 1 > $FPC_C/hw_reset" > /dev/null || fpc_inconc "reset: adb failed writing hw_reset"
		sleep 1; n2=$(fpc_rd $FPC_C/irq_cnt) || n2=$NOREAD; irq=$(fpc_rd $FPC_C/irq) || irq=$NOREAD
		echo "info reset: irq_cnt $n1 -> $n2, irq level $irq (a reset may or may not raise the IRQ)"
		o=$(doha_sh_out dmesg | tail -n +$((${DM_N:-0} + 1)) | grep -iE 'WARNING|BUG:|Oops|fpc1020.*(fail|error)')
		[ -z "$o" ] && doha_pass "reset: no dmesg splat after the pulse" || doha_fail "reset: dmesg after the pulse: $(echo "$o" | head -2 | tr '\n' '|')"
	fi
	fpc_end; return $?
}

# ---- selftest ---------------------------------------------------------------
# The fake adb runs shell commands for real against a fake tree in $d/root: the
# command text has /sys/ and /proc/ rewritten into it. getprop reads $d/props/<name>,
# dmesg prints $d/root/dmesg (or a denial if $d/dmdenied exists). State files:
# gone (adb dead), moving (every irq_cnt read adds 1).
fpc_fake() {
	local d=$1; mkdir -p "$d/bin"; echo "$DOHA_TEST_SERIAL" > "$d/serial"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; root|wait-for-device) exit 0 ;; shell) shift ;; *) exit 0 ;; esac
[ -e "$d/gone" ] && exit 1
c="$*"; case $c in *"; echo DOHA_EOT") c=${c%"; echo DOHA_EOT"}; trap 'echo DOHA_EOT' EXIT ;; esac
case "$c" in
true) exit 0 ;;
"id -u") echo 0; exit 0 ;;
"getprop "*) cat "$d/props/${c#getprop }" 2> /dev/null; exit 0 ;;
dmesg) [ -e "$d/dmdenied" ] && { echo "dmesg: klogctl: Operation not permitted"; exit 0; }; cat "$d/root/dmesg"; exit 0 ;;
esac
case "$c" in *irq_cnt*) [ -e "$d/moving" ] && echo $(( $(cat "$d/root/sys/class/fingerprint/fpc1020/irq_cnt") + 1 )) > "$d/root/sys/class/fingerprint/fpc1020/irq_cnt" ;; esac
c=${c//\/sys\//$d/root/sys/}; c=${c//\/proc\//$d/root/proc/}
bash -c "$c"
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
# fpc_tree dir: a good FPC unit as p1231 should show it.
fpc_tree() {
	local d=$1 r=$1/root c=$1/root/sys/class/fingerprint/fpc1020 k
	rm -rf "$r" "$d/props" "$d/moving" "$d/dmdenied" "$d/gone"; mkdir -p "$c" "$r/proc" "$d/props" "$r/sys/bus/platform/drivers/fpc1020-tee/fingerprint-dev/power"
	echo 0 > "$c/irq"; echo 3 > "$c/irq_cnt"; : > "$c/hw_reset"; echo fpc1020 > "$c/modalias"; echo fpc > "$c/vendor"
	touch "$r/sys/bus/platform/drivers/fpc1020-tee/bind" "$r/sys/bus/platform/drivers/fpc1020-tee/unbind"
	echo enabled > "$r/sys/bus/platform/drivers/fpc1020-tee/fingerprint-dev/power/wakeup"
	echo " 92:  0  0  0  0  0  0  0  0  msmgpio  92 Edge  fpc1020" > "$r/proc/interrupts"
	k=$r/sys/class/regulator; mkdir -p "$k/regulator.1" "$k/regulator.2" "$k/regulator.3"
	echo fp_1p8 > "$k/regulator.1/name"; echo enabled > "$k/regulator.1/state"; echo 1800000 > "$k/regulator.1/microvolts"
	echo fp_3p3 > "$k/regulator.2/name"; echo enabled > "$k/regulator.2/state"; echo 3300000 > "$k/regulator.2/microvolts"
	echo vreg_s6a > "$k/regulator.3/name"; echo enabled > "$k/regulator.3/state"; echo 1100000 > "$k/regulator.3/microvolts"
	echo "[    5.1] some other line" > "$r/dmesg"
	echo "[    6.0] fpc1020-tee fingerprint: ready" >> "$r/dmesg"
	echo fpc > "$d/props/vendor.doha.fps_id"; echo fpc > "$d/props/ro.vendor.hw.fps_id"
}
fpc_selftest() {
	local t oldpath=$PATH out r; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0 DOHA_INCONC=0; fpc_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_ROOT_SLEEP=0 DOHA_LOGS=$t/logs DOHA_POLL=0 FPC_WAIT=0; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	local n=0 c=$t/root/sys/class/fingerprint/fpc1020 dr=$t/root/sys/bus/platform/drivers/fpc1020-tee
	go() { n=$((n + 1)); : > "$t/log"; out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0 DOHA_INCONC=0; fpc_run "r$n" "$@" 2>&1; echo "rc=$?" ); }
	has() { echo "$out" | grep -qE "$1" && echo ok || echo no; }
	# good unit
	fpc_tree "$t"; go
	doha_expect good_rc "$(has 'rc=0')" ok
	doha_expect good_counts "$(has '16 passed, 0 failed, 0 skipped, 0 inconclusive')" ok
	doha_expect good_bound "$(has 'PASS driver: fpc1020-tee bound to fingerprint-dev')" ok
	doha_expect good_irqcnt_steady "$(has 'PASS irq_cnt: 3, unchanged')" ok
	doha_expect good_regs "$(has 'PASS regulator fp_3p3: enabled .3300000 uV')" ok
	doha_expect good_wake "$(has 'PASS wake irq: power/wakeup enabled')" ok
	doha_expect good_debugfs_info "$(has 'info regulator_summary: debugfs not mounted')" ok
	doha_expect good_irqcnt_read_twice "$(grep -c 'irq_cnt' "$t/log" | awk '{print ($1 >= 2) ? "y" : "n"}')" y
	doha_expect good_no_write "$(grep -cE 'echo 1 >|hw_reset' "$t/log")" 1   # only the existence test mentions hw_reset
	doha_expect good_no_write_redirect "$(grep -c '> .*hw_reset' "$t/log")" 0
	doha_expect good_hw_reset_untouched "$(wc -c < "$c/hw_reset" | tr -d ' ')" 0
	doha_expect good_logs "$([ -s "$t/logs/r$n/dmesg-fpc.txt" ] && echo y)" y
	# --reset writes once, and says so
	fpc_tree "$t"; go --reset
	doha_expect reset_written "$(grep -c 'echo 1 > .*fingerprint/fpc1020/hw_reset' "$t/log")" 1
	doha_expect reset_announced "$(has 'WRITE: pulsing hw_reset once')" ok
	doha_expect reset_rc "$(has 'rc=0')" ok
	doha_expect reset_pass_dmesg "$(has 'PASS reset: no dmesg splat')" ok
	go --bogus; doha_expect bad_option_rc "$(has 'rc=2')" ok
	# driver loaded but not bound
	fpc_tree "$t"; rm -rf "$dr/fingerprint-dev"; go
	doha_expect unbound_fails "$(has 'FAIL driver: fpc1020-tee registered but bound to no device')" ok; doha_expect unbound_rc "$(has 'rc=1')" ok
	# no driver at all (module not loaded)
	fpc_tree "$t"; rm -rf "$dr" "$c"; go
	doha_expect nodir_fails "$(has 'FAIL driver: .*does not exist')" ok
	doha_expect nodir_nodes_fail "$(has 'FAIL nodes: .*missing')" ok; doha_expect nodir_rc "$(has 'rc=1')" ok
	doha_expect nodir_no_pass_driver "$(has 'PASS driver')" no
	# one node missing
	fpc_tree "$t"; rm -f "$c/vendor"; go
	doha_expect node_missing_fails "$(has 'FAIL node vendor: missing')" ok; doha_expect node_missing_rc "$(has 'rc=1')" ok
	# wrong content
	fpc_tree "$t"; echo egis > "$c/vendor"; go; doha_expect vendor_wrong "$(has "FAIL vendor: 'egis', want 'fpc'")" ok
	fpc_tree "$t"; echo 7 > "$c/irq"; go; doha_expect irq_bad "$(has "FAIL irq: '7'")" ok
	# irq_cnt moves with no finger
	fpc_tree "$t"; touch "$t/moving"; FPC_WAIT=0 go; doha_expect irqcnt_moving_fails "$(has 'FAIL irq_cnt: .* -> .* with no finger')" ok
	FPC_IRQ_MAX=5 go; FPC_IRQ_MAX=5 go; doha_expect irqcnt_max_allows "$(has "PASS irq_cnt: .* .within FPC_IRQ_MAX=5")" ok
	# unreadable node (no root): INCONCLUSIVE, never PASS
	fpc_tree "$t"; chmod 000 "$c/irq" "$c/irq_cnt"; go
	doha_expect unreadable_inconc "$(has 'INCONCLUSIVE irq_cnt: unreadable')" ok; doha_expect unreadable_rc "$(has 'rc=3')" ok
	doha_expect unreadable_no_pass "$(has 'PASS irq')" no; chmod 644 "$c/irq" "$c/irq_cnt"
	# regulator off / missing
	fpc_tree "$t"; echo disabled > "$t/root/sys/class/regulator/regulator.2/state"; go
	doha_expect reg_off_fails "$(has 'FAIL regulator fp_3p3: state .disabled.')" ok
	fpc_tree "$t"; rm -rf "$t/root/sys/class/regulator/regulator.1"; go; doha_expect reg_missing_fails "$(has 'FAIL regulator fp_1p8: not in')" ok
	# no wake IRQ
	fpc_tree "$t"; : > "$t/root/proc/interrupts"; go; doha_expect nowake_fails "$(has 'FAIL wake irq: no fpc1020 line')" ok
	fpc_tree "$t"; echo disabled > "$dr/fingerprint-dev/power/wakeup"; go; doha_expect wakeup_off_fails "$(has "FAIL wake irq: power/wakeup is 'disabled'")" ok
	# dmesg: error, splat, denied
	fpc_tree "$t"; echo "[ 6.1] fpc1020-tee fingerprint: probe with driver fpc1020-tee failed with error -517" >> "$t/root/dmesg"; go
	doha_expect dmesg_err_fails "$(has 'FAIL dmesg: fpc1020 problem')" ok
	fpc_tree "$t"; echo "[ 6.1] WARNING: CPU: 0 at drivers/misc/fpc1020-tee.c:90 fpc1020_reset" >> "$t/root/dmesg"; go
	doha_expect dmesg_warn_fails "$(has 'FAIL dmesg: fpc1020 problem')" ok
	fpc_tree "$t"; touch "$t/dmdenied"; go
	doha_expect dmesg_denied_inconc "$(has 'INCONCLUSIVE dmesg: unreadable')" ok; doha_expect dmesg_denied_rc "$(has 'rc=3')" ok
	# Egis / unknown units: exit 4, nothing read from the sysfs tree, no writes
	fpc_tree "$t"; echo egis > "$t/props/ro.vendor.hw.fps_id"; echo egis > "$t/props/vendor.doha.fps_id"; go --reset
	doha_expect egis_rc "$(has 'rc=4')" ok; doha_expect egis_skip_line "$(has 'SKIP fps_id .egis.: not an FPC unit')" ok
	doha_expect egis_nothing_read "$(grep -cE 'fingerprint|fpc1020|regulator|dmesg|hw_reset' "$t/log")" 0
	fpc_tree "$t"; echo none > "$t/props/vendor.doha.fps_id"; echo none > "$t/props/ro.vendor.hw.fps_id"; go; doha_expect none_rc "$(has 'rc=4')" ok
	# properties disagree
	fpc_tree "$t"; echo egis > "$t/props/vendor.doha.fps_id"; echo fpc > "$t/props/ro.vendor.hw.fps_id"; go
	doha_expect disagree_rc "$(has 'rc=[14]')" ok
	# an image without PR 951: both props empty, checks go on
	fpc_tree "$t"; rm -f "$t/props/"*; go
	doha_expect noprops_note "$(has 'both fps_id properties empty')" ok; doha_expect noprops_rc "$(has 'rc=0')" ok
	# adb dead
	fpc_tree "$t"; touch "$t/gone"; go
	doha_expect adb_dead_inconc "$(has 'INCONCLUSIVE start: adb does not answer')" ok; doha_expect adb_dead_rc "$(has 'rc=3')" ok
	doha_expect adb_dead_no_pass "$(has '^PASS')" no
	# existing log dir refused unless -f
	fpc_tree "$t"; out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0 DOHA_INCONC=0; fpc_run r1 2>&1; echo "rc=$?" ); doha_expect exists_refused "$(has 'rc=2')" ok
	out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0 DOHA_INCONC=0; fpc_run r1 -f 2>&1; echo "rc=$?" ); doha_expect exists_force "$(has 'rc=0')" ok
	PATH=$oldpath
	doha_refusal_case fpc-sideband-check.sh "$0" run selftestrun
	rm -rf "${t:?}"; doha_summary "fpc-sideband-check.sh selftest"
}

case ${1:-} in
selftest) doha_int_default "$@"; fpc_selftest; exit $? ;;
run) doha_int_default "$@"; [ -n "${2:-}" ] || { echo "usage: $0 run <runname> [-f] [--reset]" >&2; exit 2; }
	shift; r=$1; shift; fpc_run "$r" "$@"; exit $? ;;
*) echo "usage: $0 run <runname> [-f] [--reset] | selftest" >&2; exit 2 ;;
esac
