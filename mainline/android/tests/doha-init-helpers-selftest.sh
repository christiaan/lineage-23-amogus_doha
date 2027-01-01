#!/bin/bash
# Host selftest of modem/doha-modem-rfs.sh, rootdir/doha_nfc_sku.sh and
# rootdir/doha_fps_id.sh (#130)
# (doha_android#87, backlog 504). SAFETY: everything runs in a temp dir:
# fake persist-ro and tqftpserv dirs, a fake NFC node, and stubs of log,
# setprop and sleep first on PATH. Overrides (DOHA_PERSIST_RO,
# DOHA_RFS_DST, DOHA_NFC_NODE) default to the device paths; the "defaults"
# cases check that with the real paths made unreachable.
# NFC sku: a PN553 answered (node exists) -> "present"; no chip -> "absent"
# after 20 polls. The node is a symlink to /dev/null (a char device, which
# is what `[ -c ]` tests; a real mknod needs root).
# Run: bash mainline/android/tests/doha-init-helpers-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
rfs=$here/../modem/doha-modem-rfs.sh
nfc=$here/../device/motorola/amogus_doha_mainline/rootdir/doha_nfc_sku.sh
fps=$here/../device/motorola/amogus_doha_mainline/rootdir/doha_fps_id.sh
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
# fake sleep: counts calls; the NFC node appears (symlink to a char device)
# after $FAKE_APPEAR_AFTER calls
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
echo "$1" >> "$T/sleep.out"
n=$(wc -l < "$T/sleep.out")
[ -n "$FAKE_APPEAR_AFTER" ] && [ "$n" -ge "$FAKE_APPEAR_AFTER" ] && ln -sf /dev/null "$DOHA_NFC_NODE"
exit 0
D
chmod +x "$t/bin"/*
P=$t/persist-ro D=$t/data/tqftpserv N=$t/nq-nci
mk() { rm -rf "$t/persist-ro" "$t/data" "$N" "$t"/*.out; mkdir -p "$P/rfs/msm/mpss" "$t/data"; }
run() { ( T=$t PATH=$t/bin:$PATH DOHA_PERSIST_RO=$P DOHA_RFS_DST=$D DOHA_NFC_NODE=$N "$@" ) > /dev/null 2>&1; }
mode() { stat -c %a "$1"; }

echo "== doha-modem-rfs.sh"
mk; echo shob > "$P/rfs/msm/mpss/shob.bin"; echo x > "$P/rfs/msm/mpss/.hid"; mkdir "$P/rfs/msm/mpss/sub"; echo y > "$P/rfs/msm/mpss/sub/f"
chmod 0640 "$P/rfs/msm/mpss/shob.bin"; chmod 0600 "$P/rfs/msm/mpss/sub/f"
mkdir "$D"; echo stale > "$D/old"      # init made $D, with leftovers
snap=$(cd "$P" && find . -printf '%p %m %T@ %s\n' | sort | cksum)
run sh "$rfs"; rc=$?
doha_expect rfs_ok_rc "$rc" 0
doha_expect rfs_copies_files "$(cat "$D/shob.bin" "$D/sub/f" "$D/.hid" | tr '\n' ' ')" "shob y x "
doha_expect rfs_keeps_modes "$(mode "$D/shob.bin") $(mode "$D/sub/f")" "640 600"
doha_expect rfs_marker "$([ -f "$D/.complete" ] && echo yes)" yes
doha_expect rfs_replaces_leftovers "$([ -e "$D/old" ] && echo kept || echo gone)" gone
doha_expect rfs_dst_mode "$(mode "$D")" 700
doha_expect rfs_no_tmp_left "$([ -e "$D.new" ] && echo left || echo none)" none
doha_expect rfs_logs_count "$(cat "$t/log.out")" "-p i -t doha-modem-rfs copied 3 entries from persist rfs/msm/mpss"
doha_expect rfs_source_untouched "$(ls -A "$P/rfs/msm/mpss" | wc -l)" 3
# the whole persist tree (names, modes, contents, mtimes) is unchanged by a run
doha_expect rfs_persist_tree_unchanged "$(cd "$P" && find . -printf '%p %m %T@ %s\n' | sort | cksum)" "$snap"
# complete marker: nothing copied, files kept
echo changed > "$D/shob.bin"; echo new > "$P/rfs/msm/mpss/new.bin"; rm -f "$t/log.out"
run sh "$rfs"; rc=$?
doha_expect rfs_complete_rc "$rc" 0
doha_expect rfs_complete_keeps "$(cat "$D/shob.bin")$([ -e "$D/new.bin" ] && echo +new)" changed
doha_expect rfs_complete_logged "$(cat "$t/log.out")" "-p i -t doha-modem-rfs $D complete, keeping the modem's files"
# empty persist dir: counts only, marker made, no abort
mk; run sh "$rfs"; rc=$?
doha_expect rfs_empty_rc "$rc$(ls -A "$D" | tr '\n' ' ')" "0.complete "
doha_expect rfs_empty_logged "$(cat "$t/log.out")" "-p i -t doha-modem-rfs copied 0 entries from persist rfs/msm/mpss"
# missing persist dir (mount failed): error log, dst stays an empty 0700 dir
mk; rm -rf "$P/rfs"; run sh "$rfs"; rc=$?
doha_expect rfs_missing_rc "$rc" 0
doha_expect rfs_missing_empty "$(ls -A "$D" | wc -l) $(mode "$D")" "0 700"
doha_expect rfs_missing_logged "$(cat "$t/log.out")" "-p e -t doha-modem-rfs copy from persist rfs/msm/mpss failed, /readwrite stays empty"
doha_expect rfs_missing_no_tmp "$([ -e "$D.new" ] && echo left || echo none)" none
# missing persist and no dst yet: dst is created
mk; rm -rf "$P/rfs" "$D"; run sh "$rfs"
doha_expect rfs_missing_creates_dst "$(mode "$D")" 700
# stale $dst.new from an aborted run is removed first
mk; mkdir "$D.new"; echo junk > "$D.new/junk"; echo a > "$P/rfs/msm/mpss/a"; run sh "$rfs"
doha_expect rfs_stale_tmp "$(ls -A "$D" | tr '\n' ' ')" ".complete a "
# umask: new files private even if source modes were open
mk; echo a > "$P/rfs/msm/mpss/a"; chmod 0666 "$P/rfs/msm/mpss/a"; run sh "$rfs"
doha_expect rfs_cp_a_modes_kept "$(mode "$D/a")" 666
# defaults: unset overrides are the device paths (unwritable here -> fails, nothing created in $t)
mk; ( T=$t PATH=$t/bin:$PATH sh "$rfs" ) > /dev/null 2>&1
doha_expect rfs_default_paths "$(cat "$t/log.out")" "-p e -t doha-modem-rfs copy from persist rfs/msm/mpss failed, /readwrite stays empty"

echo "== doha_nfc_sku.sh"
mk; ln -s /dev/null "$N"; run sh "$nfc"; rc=$?
doha_expect nfc_present "$rc $(cat "$t/props.out")" "0 vendor.doha.nfc=present"
doha_expect nfc_present_no_sleep "$([ -e "$t/sleep.out" ] && echo slept || echo none)" none
mk; run env FAKE_APPEAR_AFTER=5 sh "$nfc"
doha_expect nfc_late_present "$(cat "$t/props.out")" "vendor.doha.nfc=present"
doha_expect nfc_late_polls "$(wc -l < "$t/sleep.out")" 5
doha_expect nfc_poll_interval "$(sort -u "$t/sleep.out")" "0.1"
mk; run sh "$nfc"; rc=$?
doha_expect nfc_absent "$rc $(cat "$t/props.out")" "0 vendor.doha.nfc=absent"
doha_expect nfc_absent_20_polls "$(wc -l < "$t/sleep.out")" 20
# appears on the 20th sleep: the loop ends, the final test still sees it
mk; run env FAKE_APPEAR_AFTER=20 sh "$nfc"
doha_expect nfc_appears_at_limit "$(cat "$t/props.out")" "vendor.doha.nfc=present"
# a regular file or dangling node is not a char device: absent
mk; : > "$N"; run sh "$nfc"
doha_expect nfc_regular_file_absent "$(cat "$t/props.out")" "vendor.doha.nfc=absent"
# defaults: no /dev/nq-nci on the host -> absent after 20 polls
if [ ! -e /dev/nq-nci ]; then
	mk; ( T=$t PATH=$t/bin:$PATH sh "$nfc" ) > /dev/null 2>&1
	doha_expect nfc_default_node "$(cat "$t/props.out") $(wc -l < "$t/sleep.out")" "vendor.doha.nfc=absent 20"
fi

echo "== doha_fps_id.sh"
# Synthetic hw images (a minimal fake chain, no partition contents): tag NAME
# VALUE = 32-byte NUL-padded name, size/flags/util big-endian, payload (with
# its NUL) padded to 4 bytes. The real od and tr run; setprop and log are stubs.
byte() { printf "\\$(printf %03o "$1")"; }
tag() {
	{ printf '%s' "$1" | head -c 32; printf '%*s' $((32 - ${#1})) '' | tr ' ' '\0'; } > "$t/tag.out"
	v=$2; sz=$((${#v} + 1)); [ -n "$3" ] && sz=$3
	cat "$t/tag.out"
	for sh in 24 16 8 0; do byte $((sz >> sh & 255)); done; printf '\0\0\0\0\0\0\0\0'
	[ $sz -le 4096 ] || return 0
	printf '%s\0' "$v" | head -c $sz
	pad=$(( (4 - sz % 4) % 4 )); [ $pad -eq 0 ] || head -c $pad /dev/zero
}
H=$t/hw.img
chain() { { tag __UTAG_HEAD__ "" 0; tag fps_id/.range "none,egis,fpc"; for kv in "$@"; do tag "${kv%%=*}" "${kv#*=}"; done; tag __UTAG_TAIL__ "" 0; head -c 4096 /dev/zero; } > "$H"; }
fpsrun() { rm -f "$t/props.out"; : > "$t/kmsg.out"; ( T=$t PATH=$t/bin:$PATH DOHA_HW_DEV=$H DOHA_FPS_LOG=$t/kmsg.out sh "$fps" ) > /dev/null 2>&1; echo "$? $(cat "$t/props.out" 2> /dev/null)"; }
# fpsnone NAME REASON: reports none, and the log line says why (a case that
# passes for the wrong reason, e.g. another guard catching it, fails here)
fpsnone() {
	doha_expect "$1" "$(fpsrun)" "0 vendor.doha.fps_id=none"
	doha_expect "$1_reason" "$(grep -c "$2" "$t/kmsg.out")" 1
}
chain fps_id=fpc fps_id2=fpc;               doha_expect fps_fpc "$(fpsrun)" "0 vendor.doha.fps_id=fpc"
chain fps_id=egis fps_id2=egis;             doha_expect fps_egis "$(fpsrun)" "0 vendor.doha.fps_id=egis"
chain fps_id=fpc;                           doha_expect fps_no_id2 "$(fpsrun)" "0 vendor.doha.fps_id=fpc"
chain fps_id=fpc fps_id2=egis;              doha_expect fps_mismatch "$(fpsrun)" "0 vendor.doha.fps_id=fpc"
doha_expect fps_mismatch_logged "$(grep -c 'fps_id2 differs' "$t/kmsg.out")" 1
chain fps_id=none;                          doha_expect fps_none "$(fpsrun)" "0 vendor.doha.fps_id=none"
chain fps_id=FPC;                           doha_expect fps_upper_rejected "$(fpsrun)" "0 vendor.doha.fps_id=none"
chain fps_id=fpcx;                          doha_expect fps_garbled_value "$(fpsrun)" "0 vendor.doha.fps_id=none"
chain fps_id=fp;                            doha_expect fps_truncated_value "$(fpsrun)" "0 vendor.doha.fps_id=none"
chain fps_id/.auto_detected=fpc;            doha_expect fps_attribute_not_tag "$(fpsrun)" "0 vendor.doha.fps_id=none"
chain fps_id2=fpc;                          doha_expect fps_only_id2_not_used "$(fpsrun)" "0 vendor.doha.fps_id=none"
chain;                                      doha_expect fps_no_tag "$(fpsrun)" "0 vendor.doha.fps_id=none"
chain fps_id=fpc; before=$(cksum < "$H"); fpsrun > /dev/null
doha_expect fps_image_unchanged "$(cksum < "$H")" "$before"
# garbled chains
chain fps_id=fpcX; fpsrun > /dev/null
doha_expect fps_logs_hex "$(grep -c 'unknown fps_id, hex 66706358' "$t/kmsg.out")" 1
chain fps_id=fpc; { printf 'JUNK'; tail -c +5 "$H"; } > "$H.x"; mv "$H.x" "$H"
fpsnone fps_bad_head "no __UTAG_HEAD__"
{ tag __UTAG_HEAD__ "" 0; tag fps_id fpc 2147483648; tag __UTAG_TAIL__ "" 0; } > "$H"
fpsnone fps_size_huge_high_bit "bad size 80000000"
# size guards, each with a non-fps tag so the fps_id payload check can't be
# what rejects it: over LIMIT (0x00010001), the largest positive (0x7fffffff),
# exactly LIMIT (the next header is then past the end of the scan)
{ tag __UTAG_HEAD__ "" 0; tag x y 65537; tag __UTAG_TAIL__ "" 0; } > "$H"
fpsnone fps_size_over_limit "size 65537 too large"
{ tag __UTAG_HEAD__ "" 0; tag x y 2147483647; tag __UTAG_TAIL__ "" 0; } > "$H"
fpsnone fps_size_max_positive "size 2147483647 too large"
{ tag __UTAG_HEAD__ "" 0; tag x y 65536; tag __UTAG_TAIL__ "" 0; } > "$H"
fpsnone fps_size_runs_off "no __UTAG_TAIL__ within"
# fps_id with a payload over 16 bytes: its own guard
{ tag __UTAG_HEAD__ "" 0; tag fps_id fpc 60000; tag __UTAG_TAIL__ "" 0; } > "$H"
fpsnone fps_id_payload_too_big "odd payload size 60000"
# a valid head, then small tags for ever and no tail: the scan stops at LIMIT
# (1600 tags of 48 bytes are 76800 bytes; the cap n<2000 is behind LIMIT
# here, as a 44-byte tag still gives 1489 before 65536)
{ tag __UTAG_HEAD__ "" 0; tag x y > "$t/blk"; i=0; while [ $i -lt 1600 ]; do cat "$t/blk"; i=$((i+1)); done; } > "$H"
fpsnone fps_many_tags_no_tail "no __UTAG_TAIL__ within"
{ tag __UTAG_HEAD__ "" 0; tag x y; } > "$H"
fpsnone fps_no_tail_truncated "short read"
{ tag __UTAG_HEAD__ "" 0; tag fps_id fpc; } > "$H"; head -c 70 "$H" > "$H.x"; mv "$H.x" "$H"
fpsnone fps_cut_mid_tag "short read"
: > "$H";                                   fpsnone fps_empty "short read"
head -c 20000 /dev/zero > "$H";             fpsnone fps_all_zero "no __UTAG_HEAD__"
rm -f "$H";                                 fpsnone fps_missing_device "short read"
# a read doesn't end where a tag does, and one tag is longer than a read:
# fps_id at each offset around the 4096 bytes of the first one
for l in 3900 3904 3908 3912 3916 3920 3924 3928 3932 3936 3940 3944 3948 3952 3956 3960 3964 3968 4090; do
	{ tag __UTAG_HEAD__ "" 0; tag x "$(head -c $l /dev/zero | tr '\0' y)"; tag fps_id egis; tag fps_id2 fpc; tag __UTAG_TAIL__ "" 0; head -c 4096 /dev/zero; } > "$H"
	fpsrun > "$t/w.out"; [ "$(cat "$t/w.out") $(grep -c 'fps_id2 differs: hex 66706300' "$t/kmsg.out")" = "0 vendor.doha.fps_id=egis 1" ] || echo "$l"
done > "$t/window.out"
doha_expect fps_across_reads "$(cat "$t/window.out")" ""
# init waits for it: not a process per tag
chain a=1 b=2 c=3 d=4 e=5 f=6 g=7 fps_id=fpc
printf '#!/bin/sh\necho >> "$T/od.out"\nPATH=%s exec od "$@"\n' "$PATH" > "$t/bin/od"; chmod +x "$t/bin/od"; fpsrun > /dev/null
doha_expect fps_reads "$(wc -l < "$t/od.out")" 1
rm "$t/bin/od"
# a real unit's hw image: DOHA_HW_BACKUP names a private backup (hw.img.zst),
# decompressed to the tmp dir (never committed). This file is public, so no
# default path: skipped when unset or not on this host
B=${DOHA_HW_BACKUP:-}
if [ -n "$B" ] && [ -f "$B" ] && command -v zstd > /dev/null && zstd -dqf "$B" -o "$H"; then
	doha_expect fps_real_image "$(fpsrun)" "0 vendor.doha.fps_id=fpc"
fi
doha_summary doha-init-helpers-selftest
