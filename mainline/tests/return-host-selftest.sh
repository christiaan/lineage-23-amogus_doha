#!/bin/bash
# Selftest for `test-boot.sh return <run>` (#232): fake adb/fastboot, no phone.
# Cases: success (order: adb root, doha_return -tobootloader, erase, reboot,
# data verdict), fastboot never appears (exit 3, "stuck, owner needed", no
# erase), adb root refused (exit 4, nothing started, no fastboot call),
# LineageOS adb never comes back (exit 3), slot B active at fastboot (exit 1,
# no erase), LineageOS running instead of mainline (exit 4, nothing started).
A=$(cd "$(dirname "$0")/../android" && pwd)
. "$A/lib/doha-test.sh"
DOHA_PASS=0 DOHA_FAIL=0
t=$(mktemp -d) || exit 1
trap 'rm -rf "$t"' EXIT
doha_fake_adb "$t"; mv "$t/bin/adb" "$t/bin/adb.base"
cat > "$t/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); st=$(cat "$d/state")
args=("$@"); [ "$1" = -s ] && args=("${@:3}")
echo "adb ${args[*]}" >> "$d/steps"
case ${args[0]} in
devices)
	printf 'List of devices attached\r\n'
	case $st in android|lineage) printf '%s\tdevice\r\n' "$(cat "$d/serial")" ;; esac
	printf '\r\n'; exit 0 ;;
shell)
	case "${args[*]:1}" in
	/vendor/bin/doha_return.sh*) [ -e "$d/nofb" ] || echo fastboot > "$d/state"; exit 0 ;;
	"id -u") [ -e "$d/noroot" ] && echo 2000 || echo 0; exit 0 ;;
	"getprop ro.lineage.version") echo 24.0-fake; exit 0 ;;
	"getprop ro.product.device") case $st in android) echo amogus_doha_mainline ;; lineage) echo doha ;; esac; exit 0 ;;
	esac ;;
esac
exec "$(dirname "$0")/adb.base" "$@"
FAKE
cat > "$t/bin/fastboot" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); st=$(cat "$d/state")
args=("$@"); [ "$1" = -s ] && args=("${@:3}")
echo "fastboot ${args[*]}" >> "$d/steps"
case ${args[0]} in erase|reboot) { [ "$1" = -s ] && [ "$2" = "$(cat "$d/serial")" ]; } || echo "${args[*]}" >> "$d/unscoped" ;; esac
case ${args[0]} in
devices) [ "$st" = fastboot ] && printf '%s\tfastboot\n' "$(cat "$d/serial")"; [ "$st" = fastboot ] && [ -e "$d/other" ] && printf 'OTHER123\tfastboot\n'; exit 0 ;;
getvar) echo "current-slot: $(cat "$d/slot" 2> /dev/null || echo a)" >&2; exit 0 ;;
reboot) [ -e "$d/noboot" ] && echo dead > "$d/state" || echo lineage > "$d/state"; exit 0 ;;
erase) [ -e "$d/eraserr" ] && exit 1; echo "erased ${args[1]}" >> "$d/erased"; exit 0 ;;
esac
exit 1
FAKE
chmod +x "$t/bin/adb" "$t/bin/fastboot"
mk() { rm -f "$t/slot" "$t/sticky" "$t/unscoped" "$t/other" "$t/conn" "$t/eraserr" "$t/steps" "$t/erased" "$t/nofb" "$t/noroot" "$t/noboot"; echo android > "$t/state"; rm -rf "$t/logs"; }
runr() { PATH=$t/bin:$PATH HOME=$t LOGS=$t/logs RET_POLL=0.05 RET_FB_TIMEOUT=${FBT:-5} RET_BOOT_TIMEOUT=${BT:-5} \
	bash -c 'S=${SER:-TESTUNIT01}; TB_SOURCE_ONLY=1 . "$0"; do_return r1' "$A/test-boot.sh" 2>&1; }

mk; o=$(runr); rc=$?
doha_expect success_rc "$rc" 0
order=$(grep -E '^(adb root|adb shell /vendor/bin/doha_return.sh r1 -tobootloader|fastboot erase userdata|fastboot reboot)$' "$t/steps" | tr '\n' ';')
doha_expect success_order "$order" "adb root;adb shell /vendor/bin/doha_return.sh r1 -tobootloader;fastboot erase userdata;fastboot reboot;"
doha_expect success_data_verdict "$(grep -c '^PASS mobile data off' <<< "$o")" 1
doha_expect success_verdict_file "$(tail -n1 "$t/logs/r1/data-verdict.txt")" "data_verdict OK"
doha_expect success_reminder "$(grep -c 'mobile-data steps' <<< "$o")" 1
doha_expect success_no_set_active "$(grep -c set_active "$t/steps")" 0
mk; touch "$t/nofb"; o=$(FBT=1 runr); rc=$?
doha_expect fb_timeout_rc "$rc" 3
doha_expect fb_timeout_msg "$(grep -c 'stuck, owner needed' <<< "$o")" 1
doha_expect fb_timeout_no_erase "$([ -e "$t/erased" ] && echo y || echo n)" n
mk; echo 2000 > "$t/uid"; touch "$t/noroot"; o=$(runr); rc=$?
doha_expect noroot_rc "$rc" 4
doha_expect noroot_nothing_started "$(grep -c 'doha_return' "$t/steps")" 0
doha_expect noroot_no_fastboot "$(grep -c '^fastboot' "$t/steps")" 0
mk; touch "$t/noboot"; o=$(BT=2 runr); rc=$?
doha_expect boot_timeout_rc "$rc" 3
doha_expect boot_timeout_msg "$(grep -c 'stuck, owner needed' <<< "$o")" 1
mk; touch "$t/conn" "$t/sticky"; o=$(runr); rc=$?
doha_expect verdict_fail_rc "$([ "$rc" != 0 ] && echo nz)" nz
doha_expect verdict_fail_text "$(grep -c '^FAIL mobile data is ON' <<< "$o")" 1
doha_expect verdict_fail_file "$(tail -n1 "$t/logs/r1/data-verdict.txt")" "data_verdict FAIL"
mk; touch "$t/eraserr"; o=$(runr); rc=$?
doha_expect erase_fail_rc "$rc" 1
doha_expect erase_fail_no_reboot "$(grep -c '^fastboot reboot' "$t/steps")" 0
doha_expect erase_fail_msg "$(grep -c 'erase userdata failed' <<< "$o")" 1
mk; touch "$t/other"; o=$(runr); rc=$?
doha_expect other_dev_rc "$rc" 0
doha_expect other_dev_only_own_erase "$(cat "$t/erased")" "erased userdata"
doha_expect other_dev_calls_scoped "$([ -e "$t/unscoped" ] && echo n || echo y)" y
# slot B active when fastboot appears: no erase, no reboot (exit 1)
mk; echo b > "$t/slot"; o=$(runr); rc=$?
doha_expect slot_b_rc "$rc" 1
doha_expect slot_b_no_erase "$([ -e "$t/erased" ] && echo y || echo n)" n
doha_expect slot_b_no_reboot "$(grep -c '^fastboot reboot' "$t/steps")" 0
# on LineageOS (not the mainline image): refused at once, nothing started
mk; echo lineage > "$t/state"; o=$(runr); rc=$?
doha_expect lineage_rc "$rc" 4
doha_expect lineage_nothing_started "$(grep -c 'doha_return\|^adb root' "$t/steps")" 0
doha_summary "return-host selftest"
