#!/bin/bash
# Host selftest of modem/doha-partition-ro.sh and modem/doha-rmtfs-prep.sh
# (doha_android#87, backlog 488). Both guard the modem's persistent
# partitions (persist, modemst1/2, fsc, fsg). SAFETY: every run uses a fake
# by-name directory of plain files, a fake rmtfs/fsg tree, and stubs of
# blockdev, getprop, setprop and log first on PATH, all in a temp dir. The
# stub blockdev only touches marker files there; nothing real is opened.
# The scripts' overrides (DOHA_BYNAME, DOHA_RMTFS_DIR, DOHA_FSG_DIR,
# DOHA_PROC_MOUNTS, DOHA_KMSG) default to the device paths; the "defaults"
# cases check that, with a blockdev stub that logs and fails.
# Documents current behaviour (fail closed: see the cases named *_closed).
# Run: bash mainline/android/tests/modem-helpers-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
ro=$here/../modem/doha-partition-ro.sh prep=$here/../modem/doha-rmtfs-prep.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
cat > "$t/bin/blockdev" <<'D'
#!/bin/sh
# fake: --setro DEV sets a marker unless DEV.stuck exists; --getro DEV prints
# 0/1; a missing DEV fails like the real tool (no output)
echo "$*" >> "$T/blockdev.log"
[ -n "$FAKE_BLOCKDEV_FAIL" ] && exit 1
dev=$2; [ -e "$dev" ] || { echo "blockdev: cannot open $dev" >&2; exit 1; }
case $1 in
--setro) [ -e "$dev.stuck" ] || touch "$dev.ro" ;;
--getro) if [ -e "$dev.ro" ]; then echo 1; else echo 0; fi ;;
esac
D
cat > "$t/bin/getprop" <<'D'
#!/bin/sh
sed -n "s/^$1=//p" "$T/props.in"
D
cat > "$t/bin/setprop" <<'D'
#!/bin/sh
echo "$1=$2" >> "$T/props.out"
D
cat > "$t/bin/log" <<'D'
#!/bin/sh
echo "$*" >> "$T/log.out"
D
chmod +x "$t/bin"/*
B=$t/by-name R=$t/rmtfs F=$t/fsg
mk() { # fresh world; ro-marks every partition when $1 = ro
	rm -rf "$B" "$R" "$F" "$t"/*.out "$t/blockdev.log" "$t/mounts" "$t/kmsg"; mkdir "$B" "$R" "$F"
	for p in persist modemst1 modemst2 fsc fsg_a fsg_b; do : > "$B/$p"; [ "$1" = ro ] && : > "$B/$p.ro"; done
	printf 'ro.boot.slot_suffix=_b\nro.boot.radio=EMEA\nro.boot.device=doha\n' > "$t/props.in"
	echo "/dev/x $F ext4 ro,noload 0 0" | sed "s/^/ /;s/^ \/dev/\/dev/" > "$t/mounts"
	: > "$t/kmsg"
}
cl() { # run a script under sh with the overrides; extra env via "$@" before
	( T=$t PATH=$t/bin:$PATH DOHA_BYNAME=$B DOHA_RMTFS_DIR=$R DOHA_FSG_DIR=$F \
	  DOHA_PROC_MOUNTS=$t/mounts DOHA_KMSG=$t/kmsg "$@" ) > /dev/null 2>&1
}
props() { sort "$t/props.out" 2>/dev/null | tr '\n' ' '; }
marks() { ls "$B" | grep '\.ro$' | tr '\n' ' '; }
mkimg() { printf '%s' "$2" | gzip > "$F/$1.img.gz"; }

echo "== doha-partition-ro.sh"
mk; cl sh "$ro" persist modemst1; rc=$?
doha_expect ro_sets_flag "$(marks)$rc" "modemst1.ro persist.ro 0"
doha_expect ro_sets_props "$(props)" "vendor.doha.ro.modemst1=1 vendor.doha.ro.persist=1 "
mk ro; cl sh "$ro" persist; rc=$?
doha_expect ro_already_ro "$(props)$rc" "vendor.doha.ro.persist=1 0"
mk; cl sh "$ro" persist nosuch; rc=$?
doha_expect ro_missing_device_closed "$(props)$rc" "vendor.doha.ro.persist=1 1"
doha_expect ro_missing_logged "$(grep -c 'nosuch: could not' "$t/log.out")" 1
mk; : > "$B/persist.stuck"; cl sh "$ro" persist modemst2; rc=$?
doha_expect ro_stuck_flag_closed "$(props)$rc" "vendor.doha.ro.modemst2=1 1"
doha_expect ro_stuck_no_prop "$(grep -c persist "$t/props.out")" 0
mk; cl sh "$ro"; doha_expect ro_no_args "$?$(props)" "0"
mk; cl env FAKE_BLOCKDEV_FAIL=1 sh "$ro" persist; rc=$?
doha_expect ro_blockdev_fails_closed "$(props)$rc" "1"
# defaults: with DOHA_BYNAME unset the path is the device's (blockdev stub fails)
mk; ( T=$t PATH=$t/bin:$PATH FAKE_BLOCKDEV_FAIL=1 sh "$ro" persist ) > /dev/null 2>&1
doha_expect ro_default_path "$(head -1 "$t/blockdev.log")" "--setro /dev/block/by-name/persist"

echo "== doha-rmtfs-prep.sh"
mk ro; mkimg doha_emea FSGDATA; cl sh "$prep"; rc=$?
doha_expect prep_ok "$rc$(props)" "0vendor.doha.efs_ro=1 "
doha_expect prep_fsg_image "$(cat "$R/fsg")" FSGDATA
doha_expect prep_fsg_regular_0400 "$([ -f "$R/fsg" ] && [ ! -L "$R/fsg" ] && stat -c %a "$R/fsg")" 400
doha_expect prep_links "$(readlink "$R/modemst1") $(readlink "$R/modemst2") $(readlink "$R/fsc")" "$B/modemst1 $B/modemst2 $B/fsc"
# already prepared tree (stale files and links): replaced, second run idempotent
mk ro; mkimg doha_emea NEW; ln -s /nonexistent "$R/modemst1"; echo old > "$R/fsg"; : > "$R/fsc"
cl sh "$prep"; cl sh "$prep"; rc=$?
doha_expect prep_rerun "$rc $(cat "$R/fsg") $(readlink "$R/modemst1") $(ls "$R" | tr '\n' ' ')" "0 NEW $B/modemst1 fsc fsg modemst1 modemst2 "
# any partition not read-only: exit 1, no efs_ro, rmtfs tree untouched (fail closed)
for p in modemst1 modemst2 fsc fsg_a fsg_b; do
	mk ro; rm "$B/$p.ro"; echo keep > "$R/fsg"; cl sh "$prep"; rc=$?
	doha_expect "prep_${p}_not_ro_closed" "$rc$(props)$(cat "$R/fsg")$(ls "$R" | tr '\n' ' ')" "1keepfsg "
done
# device missing: blockdev prints nothing, not "1": fail closed too
mk ro; rm "$B/fsc" "$B/fsc.ro"; cl sh "$prep"; rc=$?
doha_expect prep_device_missing_closed "$rc$(props)$(ls "$R")" "1"
# bad slot suffix
for s in "" _c a; do mk ro; echo "ro.boot.slot_suffix=$s" > "$t/props.in"; cl sh "$prep"; rc=$?
	doha_expect "prep_bad_slot[$s]" "$rc$(props)" "1"; done
mk ro; rmdir "$R"; mkimg doha_emea X; cl sh "$prep"; doha_expect prep_no_rmtfs_dir "$?$(props)" "1"
# fsc without a plain node: never links a slot-suffixed (unchecked) node (fsc_b)
mk ro; rm "$B/fsc" "$B/fsc.ro"; : > "$B/fsc_b"; : > "$B/fsc_b.ro"
cl sh "$prep" ; doha_expect prep_fsc_slot_missing_ro_closed "$?$(props)" "1"
doha_expect prep_fsc_slot_not_linked "$(ls "$R" | tr '\n' ' ')" ""
# node vanishing between the ro check and the link (blockdev stub removes it): refuse
mk ro; mkdir "$t/bin2"
sed -e 's|^--getro).*|--getro) if [ -e "$dev.ro" ]; then echo 1; [ "${dev##*/}" = fsc ] \&\& rm -f "$dev"; else echo 0; fi ;;|' "$t/bin/blockdev" > "$t/bin2/blockdev"
chmod +x "$t/bin2/blockdev"
cl env PATH="$t/bin2:$t/bin:$PATH" sh "$prep"; rc=$?
doha_expect prep_node_vanished_refuses "$rc$(props)$(grep -c 'missing, refusing' "$t/kmsg")" "11"
# fsg not mounted / no image / no radio: raw partition link, still efs_ro
mk ro; mkimg doha_emea X; : > "$t/mounts"; cl sh "$prep"; rc=$?
doha_expect prep_fsg_not_mounted "$rc $(readlink "$R/fsg") $(props)" "0 $B/fsg_b vendor.doha.efs_ro=1 "
doha_expect prep_fsg_kmsg "$(grep -c 'fsg not mounted at' "$t/kmsg")" 1
doha_expect prep_kmsg_no_empty_names "$(grep -c 'for /,\|for /$\|for / ' "$t/kmsg")" 0
mk ro; cl sh "$prep"; doha_expect prep_no_image_kmsg "$(grep -c 'no FSG image for doha/emea' "$t/kmsg")" 1
# corrupt (truncated) .img.gz: zcat fails, falls back to the raw link, still efs_ro
mk ro; mkimg doha_emea "$(head -c 3000 /dev/urandom | base64)"; head -c 40 "$F/doha_emea.img.gz" > "$F/c.gz"; mv "$F/c.gz" "$F/doha_emea.img.gz"
cl sh "$prep"; rc=$?
doha_expect prep_corrupt_image_fallback "$rc $(readlink "$R/fsg") $(props)" "0 $B/fsg_b vendor.doha.efs_ro=1 "
mk ro; cl sh "$prep"; doha_expect prep_no_image "$(readlink "$R/fsg")" "$B/fsg_b"
mk ro; mkimg doha_emea X; sed -i '/radio/d' "$t/props.in"; cl sh "$prep"; doha_expect prep_no_radio "$(readlink "$R/fsg")" "$B/fsg_b"
mk ro; mkimg doha_emea X; sed -i 's/EMEA/EM\/..\/EA/' "$t/props.in"; cl sh "$prep"; doha_expect prep_bad_chars "$(readlink "$R/fsg")" "$B/fsg_b"
mk ro; : > "$F/doha_emea.img.gz"; cl sh "$prep"; doha_expect prep_empty_image "$(readlink "$R/fsg")" "$B/fsg_b"
# image name choice: fsg-id and dsds variants, most specific first
mk ro; printf 'ro.boot.slot_suffix=_a\nro.boot.radio=EMEA\nro.boot.fsg-id=ABC\nro.boot.dualsim=true\n' > "$t/props.in"
mkimg doha_emea PLAIN; mkimg doha_abc_emea ID; mkimg doha_dsds_emea DSDS; cl sh "$prep"
doha_expect prep_pick_dsds "$(cat "$R/fsg")" DSDS
mkimg doha_abc_dsds_emea IDDSDS; cl sh "$prep"; doha_expect prep_pick_id_dsds "$(cat "$R/fsg")" IDDSDS
rm "$F/doha_abc_dsds_emea.img.gz" "$F/doha_dsds_emea.img.gz"; cl sh "$prep"; doha_expect prep_pick_id "$(cat "$R/fsg")" ID
doha_expect prep_slot_a "$(readlink "$R/modemst1")" "$B/modemst1"
# defaults: DOHA_BYNAME unset reads the device path (stub fails: exits before touching any tree)
mk; ( T=$t PATH=$t/bin:$PATH FAKE_BLOCKDEV_FAIL=1 sh "$prep" ) > /dev/null 2>&1; rc=$?
doha_expect prep_default_path "$rc $(cat "$t/blockdev.log")" "1 --getro /dev/block/by-name/modemst1"
doha_summary "modem helpers selftest"
