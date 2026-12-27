#!/bin/bash
# Host selftest of sensors/doha-sensors-prep.sh and sensors/doha-sensors-run.sh
# (doha_android#87/#225, backlog 512). SAFETY: every path is a temp-dir fake
# (DOHA_SENSORS_MNT/TREE/SRC, DOHA_REMOTEPROC, DOHA_DEVDIR, DOHA_HEXAGONRPCD);
# log, setprop and sleep are stubs first on PATH. The stub sleep ends the
# otherwise endless run loop by killing its parent shell after N calls.
# Documents current behaviour. Run: bash mainline/android/tests/sensors-helpers-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
prep=$here/../sensors/doha-sensors-prep.sh run=$here/../sensors/doha-sensors-run.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
cat > "$t/bin/log" <<'D'
#!/bin/sh
echo "$*" >> "$T/log.out"
D
cat > "$t/bin/setprop" <<'D'
#!/bin/sh
echo "$1=$2" >> "$T/props.out"
D
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
n=$(cat "$T/sleeps" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$T/sleeps"
[ -x "$T/hook" ] && . "$T/hook"
[ "$n" -ge "${MAXSLEEP:-3}" ] && kill $PPID
exit 0
D
cat > "$t/bin/hexagonrpcd" <<'D'
#!/bin/sh
echo "$*" >> "$T/hex.out"
exit 3
D
# fake cp: FAKE_CP_FAIL=1 fails the registry copy without copying,
# FAKE_CP_LATE=1 copies it and then exits 1 (toybox preserve failure)
cat > "$t/bin/cp" <<'D'
#!/bin/sh
case "$*" in
*registry*)
	[ -n "$FAKE_CP_FAIL" ] && exit 1
	[ -n "$FAKE_CP_LATE" ] && { /bin/cp "$@"; exit 1; }
	[ -n "$FAKE_CP_TRUNC" ] && { /bin/cp "$@"; : > "$T_TRUNC"; exit 1; } ;;
esac
exec /bin/cp "$@"
D
# fake mv: FAKE_MV_FAIL=1 fails the rename of $TR.old
cat > "$t/bin/mv" <<'D'
#!/bin/sh
[ -n "$FAKE_MV_FAIL" ] && case "$1" in *.old) exit 1 ;; esac
exec /bin/mv "$@"
D
chmod +x "$t/bin"/*
M=$t/mnt TR=$t/data/tree SRC=$t/src RP=$t/rproc DV=$t/dev
mk() {
	rm -rf "$t/mnt" "$t/data" "$t/src" "$t/rproc" "$t/dev" "$t"/*.out "$t/sleeps" "$t/hook"
	mkdir -p "$M/sensors/registry/registry" "$t/data" "$SRC/sensors" "$RP" "$DV"
	echo conf > "$SRC/sensors/sns_reg.conf"
	echo a > "$M/sensors/registry/registry/reg1"; echo b > "$M/sensors/registry/registry/.hidden"
}
cl() { ( DOHA_SENSORS_PREP_INNER=1 T=$t PATH=$t/bin:$PATH DOHA_SENSORS_MNT=$M DOHA_SENSORS_TREE=$TR DOHA_SENSORS_SRC=$SRC \
	 DOHA_REMOTEPROC=$RP DOHA_DEVDIR=$DV DOHA_HEXAGONRPCD=$t/bin/hexagonrpcd "$@"; exit $? ) > /dev/null 2>&1; }
props() { tr '\n' ' ' < "$t/props.out" 2>/dev/null; }

echo "== doha-sensors-prep.sh"
mk; cl sh "$prep"; rc=$?
doha_expect prep_ok_rc "$rc" 0
doha_expect prep_ok_props "$(props)" "vendor.doha.sensors.registry=none vendor.doha.sensors.registry=persist "
doha_expect prep_registry_copied "$(ls -A "$TR/sensors/registry" | tr '\n' ' ')" ".hidden reg1 "
doha_expect prep_conf_copied "$(cat "$TR/sensors/sns_reg.conf")" conf
doha_expect prep_config_empty_dir "$(ls -A "$TR/sensors/config" | wc -l)$([ -d "$TR/sensors/config" ] && echo d)" 0d
doha_expect prep_socinfo "$(cd "$TR/socinfo" && for f in *; do echo "$f=$(cat $f)"; done | tr '\n' ' ')" \
	"hw_platform=IDP platform_subtype=Unknown platform_subtype_id=0 platform_version=65536 revision=1.0 soc_id=394 "
doha_expect prep_logs_count "$(grep -c 'registry: 2 files copied' "$t/log.out")" 1
doha_expect prep_no_new_left "$([ -e "$TR.new" ] && echo yes || echo no)" no
doha_expect prep_umask "$(stat -c %a "$TR/sensors/sns_reg.conf")" 600
# a second boot replaces the old tree and a stale .new
mk; mkdir -p "$TR/sensors" "$TR.new/junk"; echo old > "$TR/stale"; cl sh "$prep"
doha_expect prep_replaces_old "$([ -e "$TR/stale" ] && echo kept || echo gone)$([ -e "$TR/junk" ] && echo j)" gone
# no persist registry: tree still built, registry empty, prop stays none, error logged
mk; rm -rf "$M/sensors"; cl sh "$prep"; rc=$?
doha_expect prep_no_registry_rc "$rc" 0
doha_expect prep_no_registry_props "$(props)" "vendor.doha.sensors.registry=none "
doha_expect prep_no_registry_empty "$(ls -A "$TR/sensors/registry" | wc -l)" 0
doha_expect prep_no_registry_logged "$(grep -c 'registry empty' "$t/log.out")" 1
doha_expect prep_no_registry_conf "$(cat "$TR/sensors/sns_reg.conf")" conf
# sns_reg.conf missing from the image: fails, the old tree is left alone
mk; rm "$SRC/sensors/sns_reg.conf"; mkdir -p "$TR"; echo old > "$TR/stale"; cl sh "$prep"; rc=$?
doha_expect prep_no_conf_closed "$rc$(props)$(cat "$TR/stale")" "1vendor.doha.sensors.registry=none vendor.doha.sensors.registry=failed old"
doha_expect prep_no_conf_logged "$(grep -c 'sns_reg.conf missing' "$t/log.out")" 1
# tree parent not creatable
mk; rm -rf "$t/data"; : > "$t/data"; cl sh "$prep"; rc=$?
doha_expect prep_mkdir_fails "$rc" 1
# cp failing is not "registry empty": reported as failed, old tree kept
mk; mkdir -p "$TR"; echo old > "$TR/stale"; cl env FAKE_CP_FAIL=1 sh "$prep"; rc=$?
doha_expect prep_cp_fail_closed "$rc $(props)$(cat "$TR/stale")" "1 vendor.doha.sensors.registry=none vendor.doha.sensors.registry=failed old"
doha_expect prep_cp_fail_logged "$(grep -c 'registry copy failed' "$t/log.out")$(grep -c 'registry empty' "$t/log.out")" 10
doha_expect prep_cp_fail_cleanup "$([ -e "$TR.new" ] || [ -e "$TR.old" ] && echo left || echo clean)" clean
# ... and with no previous tree a registry-less tree is still swapped in
mk; cl env FAKE_CP_FAIL=1 sh "$prep"; rc=$?
doha_expect prep_cp_fail_first_boot "$rc $(cat "$TR/sensors/sns_reg.conf") $(ls -A "$TR/sensors/registry" | wc -l)" "1 conf 0"
# cp exits 1 after copying everything (toybox preserve): success, warning
mk; cl env FAKE_CP_LATE=1 sh "$prep"; rc=$?
doha_expect prep_cp_late_ok "$rc $(props)$(ls -A "$TR/sensors/registry" | tr '\n' ' ')" "0 vendor.doha.sensors.registry=none vendor.doha.sensors.registry=persist .hidden reg1 "
doha_expect prep_cp_late_warned "$(grep -c 'all 2 registry files' "$t/log.out")" 1
# cp exits 1 after truncating a file: same names but not the same data, so
# it is a failed copy: not marked persist, the previous tree is kept
mk; mkdir -p "$TR"; echo old > "$TR/stale"; echo data > "$M/sensors/registry/registry/reg1"
cl env FAKE_CP_TRUNC=1 T_TRUNC="$t/data/tree.new/sensors/registry/reg1" sh "$prep"; rc=$?
doha_expect prep_cp_trunc_closed "$rc $(props)$(cat "$TR/stale")" "1 vendor.doha.sensors.registry=none vendor.doha.sensors.registry=failed old"
# a truncated file in a subdirectory is caught too
mk; mkdir -p "$M/sensors/registry/registry/sub"; echo data > "$M/sensors/registry/registry/sub/f"
cl env FAKE_CP_TRUNC=1 T_TRUNC="$t/data/tree.new/sensors/registry/sub/f" sh "$prep"; rc=$?
doha_expect prep_cp_trunc_subdir "$rc $(props)" "1 vendor.doha.sensors.registry=none vendor.doha.sensors.registry=failed "
# $TR.old that can't be moved back is the only good tree: kept, exit 1
mk; mkdir -p "$TR.old"; echo prev > "$TR.old/marker"; cl env FAKE_MV_FAIL=1 sh "$prep"; rc=$?
doha_expect prep_restore_fail_keeps_old "$rc $(cat "$TR.old/marker" 2>/dev/null) $([ -e "$TR" ] && echo tree)" "1 prev "
# swap: the old tree is gone only after the new one is in; a crash that left only $TR.old is recovered
mk; mkdir -p "$TR.old"; echo prev > "$TR.old/marker"; cl env FAKE_CP_FAIL=1 sh "$prep"
doha_expect prep_recovers_old "$(cat "$TR/marker" 2>/dev/null)" prev
# the outer run (#232): bounded by timeout -s KILL, always sets prep=done
cat > "$t/bin/hangsh" <<'D'
#!/bin/sh
exec /bin/sleep 30
D
chmod +x "$t/bin/hangsh"
mk; cl env -u DOHA_SENSORS_PREP_INNER DOHA_SH=/bin/sh sh "$prep"; rc=$?
doha_expect prep_outer_ok "$rc $(props)" "0 vendor.doha.sensors.registry=none vendor.doha.sensors.registry=persist vendor.doha.sensors.prep=done "
mk; mkdir -p "$TR.old" "$TR.new"; echo prev > "$TR.old/marker"
cl env -u DOHA_SENSORS_PREP_INNER DOHA_SH=$t/bin/hangsh DOHA_SENSORS_PREP_TMO=1 sh "$prep"; rc=$?
doha_expect prep_outer_timeout "$rc $(props)$(cat "$TR/marker" 2>/dev/null)$([ -e "$TR.new" ] && echo new)" "124 vendor.doha.sensors.registry=failed vendor.doha.sensors.prep=done prev"
doha_expect prep_outer_timeout_logged "$(grep -c 'timed out' "$t/log.out")" 1
doha_expect prep_rc_not_exec "$(grep -c '^ *exec .*doha-sensors-prep' "$here/../sensors/doha-sensors.rc")" 0
# defaults are the device paths
doha_expect prep_defaults "$(grep -c 'DOHA_SENSORS_MNT:-/mnt/vendor/persist-sns\|DOHA_SENSORS_TREE:-/data/vendor/sensors/tree\|DOHA_SENSORS_SRC:-/vendor/etc/hexagonrpcd' "$prep")" 3

echo "== doha-sensors-run.sh"
adsp() { mkdir -p "$TR" "$RP/remoteproc$1"; echo "$2" > "$RP/remoteproc$1/name"; echo "$3" > "$RP/remoteproc$1/state"; }
mk; adsp 0 modem running; adsp 1 adsp running; : > "$DV/fastrpc-adsp"; cl env MAXSLEEP=1 sh "$run"
doha_expect run_starts_on_adsp "$(cat "$t/hex.out")" "-f $DV/fastrpc-adsp -d adsp -s -R $TR"
doha_expect run_logs_exit "$(grep -c 'hexagonrpcd exited (3)' "$t/log.out")" 1
doha_expect run_logs_start "$(grep -c 'ADSP running, hexagonrpcd' "$t/log.out")" 1
mk; adsp 0 adsp running; : > "$DV/fastrpc-adsp-secure"; cl env MAXSLEEP=1 sh "$run"
doha_expect run_secure_node_fallback "$(cut -d' ' -f2 "$t/hex.out")" "$DV/fastrpc-adsp-secure"
mk; adsp 0 adsp running; : > "$DV/fastrpc-adsp"; : > "$DV/fastrpc-adsp-secure"; cl env MAXSLEEP=1 sh "$run"
doha_expect run_prefers_plain_node "$(cut -d' ' -f2 "$t/hex.out")" "$DV/fastrpc-adsp"
mk; adsp 0 adsp running; cl env MAXSLEEP=3 sh "$run"
doha_expect run_waits_for_node "$([ -e "$t/hex.out" ] && echo ran || echo waited)$(cat "$t/sleeps")" waited3
# the node appears while waiting (first sleep): hexagonrpcd runs once after it
mk; adsp 0 adsp running; echo ': > "$DV/fastrpc-adsp"' > "$t/hook"; chmod +x "$t/hook"
cl env DV="$DV" MAXSLEEP=2 sh "$run"
doha_expect run_node_appears "$(wc -l < "$t/hex.out")" 1
# ADSP not running: waits, runs nothing, does not start it while it is not offline
mk; adsp 0 adsp crashed; : > "$DV/fastrpc-adsp"; cl env MAXSLEEP=45 sh "$run"
doha_expect run_not_running_waits "$([ -e "$t/hex.out" ] && echo ran || echo waited)$(cat "$RP/remoteproc0/state")" waitedcrashed
# offline for 20 s (40 polls): starts it itself
mk; adsp 0 adsp offline; : > "$DV/fastrpc-adsp"; cl env MAXSLEEP=39 sh "$run"
doha_expect run_offline_before_20s "$(cat "$RP/remoteproc0/state")" offline
mk; adsp 0 adsp offline; : > "$DV/fastrpc-adsp"; cl env MAXSLEEP=40 sh "$run"
doha_expect run_offline_start "$(cat "$RP/remoteproc0/state")" start
doha_expect run_offline_logged "$(grep -c 'still offline after 20 s' "$t/log.out")" 1
# no adsp remoteproc at all: just waits
mk; adsp 0 modem running; cl env MAXSLEEP=3 sh "$run"
doha_expect run_no_adsp "$([ -e "$t/hex.out" ] && echo ran || echo waited)" waited
# ... bounded: after N polls logs, tells kmsg and exits 1
mk; adsp 0 modem running; cl env MAXSLEEP=50 DOHA_SENSORS_WAIT_POLLS=4 DOHA_KMSG=$t/kmsg sh "$run"; rc=$?
doha_expect run_no_adsp_gives_up "$rc $(cat "$t/sleeps") $(grep -c 'no remoteproc named adsp' "$t/log.out") $(grep -c 'no remoteproc named adsp' "$t/kmsg")" "1 3 1 1"
# a garbage poll limit (empty, text, 10+ digits: the 32-bit sh would never give up) falls back to 120
for lim in "" abc 3000000000; do
	mk; adsp 0 modem running; cl env MAXSLEEP=130 DOHA_SENSORS_WAIT_POLLS=$lim DOHA_KMSG=$t/kmsg sh "$run"; rc=$?
	doha_expect "run_bad_limit_${lim:-empty}_default" "$rc $(cat "$t/sleeps")" "1 119"
done
# fastrpc node never appears: same
mk; adsp 0 adsp running; cl env MAXSLEEP=50 DOHA_SENSORS_WAIT_POLLS=4 DOHA_KMSG=$t/kmsg sh "$run"; rc=$?
doha_expect run_no_node_gives_up "$rc $(cat "$t/sleeps") $(grep -c 'no fastrpc-adsp node' "$t/log.out") $(grep -c 'no fastrpc-adsp node' "$t/kmsg")" "1 3 1 1"
# tree missing (prep failed and no old tree): exit 1, hexagonrpcd not started
mk; adsp 0 adsp running; : > "$DV/fastrpc-adsp"; rm -rf "$TR"; cl env MAXSLEEP=50 DOHA_KMSG=$t/kmsg sh "$run"; rc=$?
doha_expect run_no_tree_exits "$rc $([ -e "$t/hex.out" ] && echo ran || echo none) $(grep -c 'tree .* missing' "$t/log.out")" "1 none 1"
doha_expect run_defaults "$(grep -c 'DOHA_SENSORS_TREE:-/data/vendor/sensors/tree\|DOHA_REMOTEPROC:-/sys/class/remoteproc\|DOHA_DEVDIR:-/dev\|DOHA_HEXAGONRPCD:-/vendor/bin/hexagonrpcd' "$run")" 6
doha_summary "sensors helpers selftest"
