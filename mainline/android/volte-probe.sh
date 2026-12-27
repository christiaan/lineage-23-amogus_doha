#!/bin/bash
# VoLTE phase B1: read-only IMS state probe (doha_android#240, #87 line 4,
# docs/mainline/VOLTE-PLAN.md section 4). Written at the desk, NOT yet run on
# the phone. Drives only the test unit, over adb.
#
# What it does, in this order:
#   1. SIM check first: the SIM must be DataSIM (public copy: a placeholder;
#      put your operator's name and network code in this script, code in
#      gsm.sim.operator.numeric). othersim, no SIM or an unknown operator ends
#      the run (exit 3) before anything else is asked.
#   2. Reads the mobile data state (dumpsys connectivity, ip addr) and logs
#      it. It never changes data: no `svc data`, no `settings put`, never
#      enable. A data session that is already up is only reported.
#   3. `adb root`, pushes an aarch64 qmi-probe built from qcom-open-daemons
#      with `ims-status` (PR christiaan/qcom-open-daemons#36) to
#      /data/local/tmp, runs `qrtr-lookup`, `qmi-probe pdc-list` and
#      `qmi-probe ims-status`, collects the radio and IMS logcat lines, and
#      removes the pushed file again.
# Every phone-side step reads: the three QMI commands send only queries
# (the qmi guard allow-lists them), nothing is written to the modem, EFS or
# the phone's settings. The one write is the pushed binary.
#
# Usage: volte-probe.sh run <tag>     logs in ~/doha/mainline/logs/<tag>/
#        volte-probe.sh selftest      fake adb, SIM/data guard only
# Env:   QMI_PROBE  host path of the aarch64 qmi-probe (default
#                   ~/doha/mainline/qod-19df01a/qmi-probe, built from the pin 19df01a;
#                   refused unless it contains "ims-status")
# Exit:  0 ran, 1 a phone-side step failed, 2 usage/guard, 3 SIM refused.
#
# Phone-side commands use no shell arithmetic (mksh is 32-bit,
# docs/mainline/ANDROID-USERSPACE.md "Shell arithmetic on the phone").
set -u
. "$(dirname "$0")/lib/doha-test.sh"

VP_DIR=/data/local/tmp
VP_BIN=$VP_DIR/qmi-probe-volte
VP_NUMERIC=20499
VP_PROPS='gsm.sim.state gsm.sim.operator.alpha gsm.sim.operator.numeric gsm.operator.alpha gsm.operator.numeric gsm.network.type ro.boot.radio ro.boot.dualsim persist.vendor.radio.open.data persist.vendor.radio.open.ims'

# vp_sim_check: 0 only for a DataSIM (a slot with numeric 20499 and no
# othersim alpha). Prints the reason on stderr otherwise. Reads two properties.
vp_sim_check() {
	local num alpha
	num=$(doha_sh_out getprop gsm.sim.operator.numeric) || { echo "refusing: phone not reachable, SIM unknown" >&2; return 3; }
	alpha=$(doha_sh_out getprop gsm.sim.operator.alpha) || { echo "refusing: phone not reachable, SIM unknown" >&2; return 3; }
	if printf '%s' "$alpha" | grep -qi othersim; then
		echo "refusing: SIM is '$alpha' (othersim): mobile data costs money. Put the DataSIM in." >&2; return 3
	fi
	if ! printf '%s' "$num" | tr ',' '\n' | grep -qx "$VP_NUMERIC"; then
		echo "refusing: SIM operator '${num:-none}' ('${alpha:-none}') is not DataSIM ($VP_NUMERIC). Nothing was run." >&2; return 3
	fi
	return 0
}

vp_run() {
	local tag=$1 bin=${QMI_PROBE:-$HOME/doha/mainline/qod-19df01a/qmi-probe} dir rc=0 p n
	doha_guard || return 2
	vp_sim_check || return 3
	dir=$(doha_logdir "$tag") || return 2
	echo "log dir $dir"
	if [ ! -f "$bin" ] || ! grep -q 'ims-status' "$bin"; then
		echo "refusing: $bin missing or has no ims-status (build qcom-open-daemons PR 36 for aarch64-linux-android, or set QMI_PROBE)" >&2; return 2
	fi
	{
		echo "date $(date -Is)"
		echo "sim operator: $(doha_sh_out getprop gsm.sim.operator.alpha) / $(doha_sh_out getprop gsm.sim.operator.numeric)"
		doha_data_check
	} | tee "$dir/preflight.txt"
	# Data state is information only: the script has no way to change it.
	for p in $VP_PROPS; do printf '%s=%s\n' "$p" "$(doha_sh_out getprop "$p")"; done > "$dir/props.txt"
	doha_root || { echo "adb root failed" >&2; return 1; }
	doha_adb push "$bin" "$VP_BIN" > "$dir/push.txt" 2>&1 || { echo "push failed, see $dir/push.txt" >&2; return 1; }
	doha_sh chmod 755 "$VP_BIN" > /dev/null
	AT=60 doha_sh_out 'qrtr-lookup 2>&1; echo rc=$?' | doha_redact > "$dir/qrtr-lookup.txt" || rc=1
	AT=90 doha_sh_out "$VP_BIN -t 8000 pdc-list 2>&1; echo rc=\$?" | doha_redact > "$dir/pdc-list.txt" || rc=1
	AT=60 doha_sh_out "$VP_BIN -t 8000 ims-status 2>&1; echo rc=\$?" | doha_redact > "$dir/ims-status.txt" || rc=1
	AT=60 doha_sh_out 'logcat -d -b radio,main -t 4000 -v threadtime 2>&1' \
		| grep -iE 'ims|vops|volte|radio-hal|RILJ|DataCallResponse' | sed -E 's/[0-9]{11,}/<digits>/g' \
		| doha_redact > "$dir/logcat-radio.txt"
	doha_sh rm -f "$VP_BIN" > /dev/null
	for n in qrtr-lookup pdc-list ims-status; do
		[ "$(tail -1 "$dir/$n.txt")" = rc=0 ] || { echo "step $n: no rc=0 (see $dir/$n.txt)"; rc=1; }
	done
	{
		echo "== services (qrtr-lookup): IMSA 33, IMS settings 18, IMS data 770"
		grep -E '^ *(33|18|770|77) ' "$dir/qrtr-lookup.txt" || echo "(none of 18/33/77/770 listed)"
		echo "== pdc"; grep -E '^PDC' "$dir/pdc-list.txt" | head -8
		echo "== ims"; grep -E '^(IMSA|IMS )' "$dir/ims-status.txt"
		echo "== data after"; doha_data_check
	} | tee "$dir/summary.txt"
	return $rc
}

# ---- selftest: SIM and data guard only --------------------------------------
vp_fake() {
	local d=$1; mkdir -p "$d/bin"
	echo "$DOHA_TEST_SERIAL" > "$d/serial"
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")")
echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in
get-state) printf 'device\r\n'; exit 0 ;;
devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
push) echo "1 file pushed"; exit 0 ;;
root|wait-for-device) exit 0 ;;
shell) shift ;;
*) exit 0 ;;
esac
c="$*"; case $c in *"; echo DOHA_EOT") c=${c%"; echo DOHA_EOT"}; trap 'echo DOHA_EOT' EXIT ;; esac
case "$c" in
"true") ;;
"id -u") echo 0 ;;
"getprop gsm.sim.operator.numeric") printf '%s\r\n' "$(cat "$d/num")" ;;
"getprop gsm.sim.operator.alpha") printf '%s\r\n' "$(cat "$d/alpha")" ;;
"getprop "*) ;;
qrtr-lookup*) printf 'Service Version Instance Node Port\r\n 33 1 0 0 5\r\n rc=0\r\n' | sed 's/^ rc=0//'; echo rc=0 ;;
*qmi-probe-volte*pdc-list*) echo "PDC   active: carrier_x  pending: "; echo rc=0 ;;
*qmi-probe-volte*ims-status*) echo "IMSA  registration: not-registered(0)"; echo rc=0 ;;
"dumpsys connectivity") printf '  ni{MOBILE[LTE] DISCONNECTED/DISCONNECTED}\r\n' ;;
"ip addr") printf '2: wlan0: <UP>\r\n    inet 192.168.77.5/24\r\n' ;;
logcat*) echo "12-24 ImsPhone: registered" ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}

vp_selftest() {
	local t oldpath=$PATH rc x; t=$(mktemp -d) || return 1
	DOHA_PASS=0 DOHA_FAIL=0
	vp_fake "$t"; PATH=$t/bin:$PATH; export DOHA_LOGS=$t/logs DOHA_ROOT_SLEEP=0 DOHA_POLL=0 DOHA_SIM_WAIT=0
	printf 'fake binary with ims-status\n' > "$t/qmi-probe"; export QMI_PROBE=$t/qmi-probe
	unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	# DataSIM: runs, writes the logs, no data or settings change, binary removed
	echo 20499 > "$t/num"; echo DataSIM > "$t/alpha"; : > "$t/log"
	vp_run ok > "$t/out" 2>&1; rc=$?
	doha_expect datasim_runs "$rc" 0
	doha_expect datasim_logs "$(ls "$t/logs/ok" | tr '\n' ' ')" "ims-status.txt logcat-radio.txt pdc-list.txt preflight.txt props.txt push.txt qrtr-lookup.txt summary.txt "
	grep -q 'IMSA  registration' "$t/logs/ok/summary.txt" && x=ok || x=no; doha_expect datasim_summary "$x" ok
	grep -E 'svc |settings put|settings delete|setprop|cmd phone|content ' "$t/log" > "$t/bad" || true
	doha_expect never_changes_data "$([ -s "$t/bad" ] && head -3 "$t/bad" || echo clean)" clean
	grep -q 'rm -f /data/local/tmp/qmi-probe-volte' "$t/log" && x=ok || x=no; doha_expect binary_removed "$x" ok
	# dual-SIM numeric list with DataSIM in one slot still passes
	echo "20499,204" > "$t/num"; vp_sim_check 2> /dev/null && x=ok || x=no; doha_expect datasim_second_slot "$x" ok
	# refused: othersim, other operator, no SIM, and each leaves the phone alone
	for x in "othersim:20498:othersim" "other:20496:Another" "nosim::" "lookalike:204990:DataSIM"; do
		echo "${x#*:}" | cut -d: -f1 > "$t/num"; echo "${x##*:}" > "$t/alpha"; : > "$t/log"
		vp_run "bad-${x%%:*}" > "$t/out" 2>&1; rc=$?
		doha_expect "refused_${x%%:*}_rc3" "$rc" 3
		grep -q refusing "$t/out" && x2=ok || x2=no; doha_expect "refused_${x%%:*}_message" "$x2" ok
		grep -vE '^(-s [A-Z0-9]+ )?(devices|get-state|shell getprop gsm\.sim\.operator\.(numeric|alpha)(; echo DOHA_EOT)?)$' "$t/log" > "$t/bad" || true
		doha_expect "refused_${x%%:*}_no_other_call" "$([ -s "$t/bad" ] && head -3 "$t/bad" || echo clean)" clean
		[ ! -e "$t/logs/bad-${x%%:*}" ] && x2=none || x2=made; doha_expect "refused_${x%%:*}_no_logdir" "$x2" none
	done
	# a binary without ims-status is refused before anything is pushed
	echo 20499 > "$t/num"; echo DataSIM > "$t/alpha"; : > "$t/log"; echo old > "$t/qmi-probe"
	vp_run oldbin > "$t/out" 2>&1; rc=$?; doha_expect old_binary_rc2 "$rc" 2
	grep -q '^-s [A-Z0-9]* push\|^push' "$t/log" && x=pushed || x=none; doha_expect old_binary_no_push "$x" none
	# no phone-side shell arithmetic or wide literal in this script's remote commands
	grep -nE "adb.*\\$\(\(|doha_sh[^#]*\\$\(\(" "$0" > "$t/bad" || true
	doha_expect no_phone_arithmetic "$([ -s "$t/bad" ] && head -2 "$t/bad" || echo clean)" clean
	PATH=$oldpath; unset QMI_PROBE DOHA_LOGS
	doha_refusal_case volte-probe.sh "$0" run selftestrun
	rm -rf "$t"; doha_summary "volte-probe.sh selftest"
}

case ${1:-} in
selftest) vp_selftest; exit $? ;;
run) [ -n "${2:-}" ] || { echo "usage: $0 run <tag>" >&2; exit 2; }
	vp_run "$2"; exit $? ;;
*) echo "usage: $0 run <tag> | selftest" >&2; exit 2 ;;
esac
