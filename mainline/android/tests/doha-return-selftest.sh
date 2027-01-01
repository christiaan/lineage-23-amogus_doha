#!/bin/bash
# Host selftest of rootdir/test/doha_return.sh (doha_android#215/#87, backlog
# 509): the script that zeroes the first 64 MiB of userdata and reboots the
# test phone into LineageOS. SAFETY: "userdata" is a 70 MiB sparse file in a
# temp dir, every destructive command (dd, sync, umount, stop, setprop, sleep,
# f2fs_io, blockdev, log, getprop) is a stub on PATH (the dd stub refuses any of= outside
# the temp dir), and kmsg, sysrq, wake_lock, drop_caches are temp files via the
# DOHA_RETURN_* overrides. The test refuses to run if the userdata path
# resolves under /dev. Touches no phone and no host device.
# #232 option A: "misc" is a 1 MiB file of random bytes in the temp dir;
# the tests pin the BCB bytes (offsets 0/32/64), that nothing from byte 832 on
# changes, the refusals and the fallback. All older cases run with
# debug.doha.return_mode=wipe (RMODE), the old path, unless RMODE= is given.
# Run: bash mainline/android/tests/doha-return-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../device/motorola/amogus_doha_mainline/rootdir/test/doha_return.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
ud=$t/userdata
case "$(realpath -m "$ud")" in /dev|/dev/*) echo "refusing: userdata path $ud is under /dev" >&2; exit 2;; esac
REALDD=$(command -v dd); REALSLEEP=$(command -v sleep); MB=1048576
mkdir "$t/bin"
cat > "$t/bin/dd" <<D
#!/bin/sh
# real dd on the temp file only; strips iflag=direct (tmpfs has no O_DIRECT)
for a in "\$@"; do case "\$a" in
  of=*) f=\${a#of=}; case "\$(realpath -m "\$f")" in "$t"/*) ;; *) echo "VIOLATION dd \$a" >> "$t/log"; exit 99;; esac ;;
esac; done
# a device set read-only by the blockdev stub refuses writes (EPERM)
for a in "\$@"; do case "\$a" in of=*) grep -qxF "\${a#of=}" "$t/ro" 2> /dev/null && { echo "dd: \${a#of=}: Operation not permitted" >&2; echo "dd-eperm" >> "$t/log"; exit 1; };; esac; done
# misc faults (#232): MISC_DD_FAIL fails every write to misc, MISC_DD_CORRUPT
# changes byte 0 after the first one (the read-back must catch it)
for a in "\$@"; do case "\$a" in "of=$t/misc") [ "\$MISC_DD_FAIL" = 1 ] && { echo "dd: misc write error" >&2; exit 1; }
  [ "\$MISC_DD_FAIL" = once ] && [ ! -e "$t/mf" ] && { : > "$t/mf"; echo "dd: misc write error" >&2; exit 1; }
  if [ "\$MISC_DD_CORRUPT" = all ] || { [ "\$MISC_DD_CORRUPT" = 1 ] && [ ! -e "$t/mc" ]; }; then : > "$t/mc"; $REALDD "\$@" 2> /dev/null || exit; printf X | $REALDD of="\${a#of=}" bs=1 conv=notrunc 2> /dev/null; echo misc-corrupt >> "$t/log"; exit 0; fi;; esac; done
[ "\$DD_FAIL" = 1 ] && for a in "\$@"; do case "\$a" in of=*) echo "dd: fake write error" >&2; exit 1;; esac; done
[ "\$DD_NOWIPE" = 1 ] && for a in "\$@"; do case "\$a" in of=*) echo "dd-skipped" >> "$t/log"; exit 0;; esac; done
[ "\$DD_NODIRECT" = 1 ] && for a in "\$@"; do [ "\$a" = iflag=direct ] && { echo "dd: direct read failed" >&2; exit 1; }; done
# backlog 556 faults, on writes only: seek= marks the blocks 2.. write, no
# seek= the superblock write (blocks 0-1)
w=; sk=; for a in "\$@"; do case "\$a" in of=*) w=1;; seek=*) sk=1;; esac; done
if [ -n "\$w" ] && [ -n "\$sk" ]; then
  [ "\$DD_SKIP_REST" = 1 ] && { echo "dd-rest-skipped" >> "$t/log"; exit 0; }
  [ "\$DD_SKIP_REST_ONCE" = 1 ] && [ ! -e "$t/once" ] && { : > "$t/once"; echo "dd-rest-skipped" >> "$t/log"; exit 0; }
fi
n=; for a in "\$@"; do [ "\$a" = iflag=direct ] || n="\$n \$a"; done
n=\$(echo " \$n" | sed "s/conv=fsync/conv=fsync,notrunc/")
# leave the last block of the region unwritten: only a full readback sees it
[ -n "\$w" ] && [ -n "\$sk" ] && [ "\$DD_SHORT_REST" = 1 ] && n=\$(echo "\$n" | sed "s/count=16382/count=16381/")
echo dd \$n >> "$t/log"
$REALDD \$n || exit
# f2fs's late stop-reason write: the superblock magic comes back once
if [ -n "\$w" ] && [ -z "\$sk" ] && [ "\$DD_SB_BACK_ONCE" = 1 ] && [ ! -e "$t/once" ]; then
  : > "$t/once"; printf '\\020\\040\\365\\362' | $REALDD of="$ud" bs=1 seek=1024 conv=notrunc 2> /dev/null
  echo "sb-back" >> "$t/log"
fi
exit 0
D
mk() { printf '#!/bin/sh\n%s\n' "$2" > "$t/bin/$1"; }
# blockdev: --setro/--setrw/--getro keep the read-only devices in $t/ro
# (BD_FAIL=1: setro does nothing, as a failing BLKROSET would)
cat > "$t/bin/blockdev" <<B
#!/bin/sh
echo "blockdev \$*" >> "$t/log"
case "\$1" in
  --setro) [ "\$BD_FAIL" = 1 ] && { echo "blockdev: BLKROSET: boom" >&2; exit 1; }; echo "\$2" >> "$t/ro" ;;
  --setrw) grep -vxF "\$2" "$t/ro" > "$t/ro.n" 2> /dev/null; mv "$t/ro.n" "$t/ro" ;;
  --getro) grep -qxF "\$2" "$t/ro" 2> /dev/null && echo 1 || echo 0 ;;
  --getsize64) echo "\${MISC_SZ:-\$(stat -c %s "\$2")}" ;;
esac
exit 0
B
mk dmesg 'echo "dmesg line one"; echo "dmesg line two"'
mk getprop 'case "$1" in debug.doha.return_mode) echo "${RMODE-wipe}";; *) echo "${SLOT-_b}";; esac'
mk log 'echo "$*" >> "$TD/kmsg"'
mk stop 'echo "stop $*" >> "$TD/log"'
mk sync 'echo sync >> "$TD/log"'
mk sleep 'echo "sleep $*" >> "$TD/log"'
mk setprop 'echo "setprop $*" >> "$TD/log"'
# p1223j-1: f2fs writes the superblock pair back during the reboot (after
# the script's last check), unless userdata is read-only by then
cat >> "$t/bin/setprop" <<S
if [ "\$F2FS_LATE" = 1 ] && ! grep -qxF "$ud" "$t/ro" 2> /dev/null; then
  for o in 1024 5120; do printf '\\020\\040\\365\\362' | $REALDD of="$ud" bs=1 seek=\$o conv=notrunc 2> /dev/null; done
  echo "late-sb-write" >> "$t/log"
fi
S
mk umount 'echo "umount $*" >> "$TD/log"; exit ${UMOUNT_RC:-0}'
mk f2fs_io 'echo "f2fs_io $*" >> "$TD/log"; [ "$IO_RC" = 0 ] || { echo ioctl-boom; exit 1; }'
chmod +x "$t/bin"/*
cp "$t/bin/f2fs_io" "$t/f2fs_io"
# fresh 70 MiB userdata: 0xFF in the first 64 MiB, marker block after it
mkud() {
	rm -f "$ud"; truncate -s 70M "$ud"
	tr '\0' '\377' < /dev/zero | $REALDD of="$ud" bs=$MB count=64 iflag=fullblock conv=notrunc 2> /dev/null
	printf 'MARKER-AFTER-64MiB' | $REALDD of="$ud" bs=1 seek=$((64*MB)) conv=notrunc 2> /dev/null
	# a valid-looking f2fs: magic 0xF2F52010 at byte 1024 of blocks 0 and 1,
	# a checkpoint pack at block 512 (2 MiB)
	for o in 1024 5120; do printf '\020\040\365\362' | $REALDD of="$ud" bs=1 seek=$o conv=notrunc 2> /dev/null; done
	printf 'CHECKPOINT-PACK' | $REALDD of="$ud" bs=1 seek=$((2*MB)) conv=notrunc 2> /dev/null
}
run() {
	rm -f "$t/log" "$t/kmsg" "$t/sysrq" "$t/sysrq_en" "$t/wake" "$t/drop" "$t/once" "$t/ro" "$t/mc" "$t/mf"; : > "$t/kmsg"
	mkud; cp "$t/misc.orig" "$t/misc"
	( TD=$t PATH=$t/bin:$PATH DOHA_RETURN_UD=${UDP-$ud} DOHA_RETURN_UD2=$t/none \
	  DOHA_RETURN_BLK=-f DOHA_RETURN_KMSG=$t/kmsg2 DOHA_RETURN_ERR=$t/err \
	  DOHA_RETURN_WHY=$t/why DOHA_RETURN_DROP=${DROPP-$t/drop} DOHA_RETURN_WAKE=$t/wake \
	  DOHA_RETURN_SYSRQ_EN=$t/sysrq_en DOHA_RETURN_SYSRQ=$t/sysrq \
	  DOHA_RETURN_F2FS_IO=${IOS-$t/f2fs_io} DOHA_RETURN_KEEP_SRC=$t/tmp \
	  DOHA_RETURN_KEEP_DIR=${KEEPDIR-$t/meta/doha} DOHA_RETURN_DMESG=$t/bin/dmesg \
	  DOHA_RETURN_BLOCKDEV=${BDS-$t/bin/blockdev} DOHA_RETURN_MOUNTS=${MNTS-$t/none} \
	  DOHA_RETURN_MARK_BLOCK=${MARKB-} \
	  DOHA_RETURN_MISC=${MISCP-$t/misc} DOHA_RETURN_MISC2=$t/none DOHA_RETURN_SYSBLOCK=$t/sys \
	  DOHA_RETURN_BCBF=$t/bcb.new DOHA_RETURN_BCBO=$t/bcb.old DOHA_RETURN_BCBR=$t/bcb.read DOHA_RETURN_BCBW=$t/bcb.full \
	  DOHA_RETURN_SLOT=${SLOTH-$t/fakeslot} DOHA_RETURN_SLOTOUT=${SLOTO-$t/slot.out} DOHA_RETURN_SLOT_T1=${T1-20} DOHA_RETURN_SLOT_T2=${T2-120} \
	  DOHA_RETURN_SLOTFAIL=${SLOTF-$t/slotfail} \
	  sh "$script" "$@" > /dev/null 2>&1 ); rc=$?
}
clr() { unset KEEPDIR KEEP_FILE_MAX SLOT UMOUNT_RC IO_RC IOS UDP DD_FAIL DD_NOWIPE DD_NODIRECT \
	DD_SKIP_REST DD_SKIP_REST_ONCE DD_SHORT_REST DD_SB_BACK_ONCE BD_FAIL BDS MNTS F2FS_LATE MARKB \
	RMODE MISCP MISC_SZ MISC_DD_FAIL MISC_DD_CORRUPT DROPP SLOTH T1 T2 FS_ACT FS_ARC FS_SRC FS_HANG FS_SWHANG SLOTF SLOTO; }
# Fake doha_slot.sh: --active prints FS_ACT (default a) with rc FS_ARC,
# "a --auto" exits FS_SRC; FS_HANG / FS_SWHANG make either hang (a real
# sleep, exec'd so the timeout's signal reaches it).
cat > "$t/fakeslot" <<F
#!/bin/sh
echo "slot \$*" >> "$t/log"
case "\$1" in
--active) [ -s "$t/wake" ] && echo "wake-held-at-query" >> "$t/log"
  [ "\$FS_HANG" = 1 ] && exec $REALSLEEP 30
  [ "\$FS_HANG" = ign ] && { trap '' TERM; $REALSLEEP 30; }
  [ "\$FS_HANG" = gc ] && { ( trap '' TERM; exec $REALSLEEP 5 ) & exit 0; }
  echo "\${FS_ACT-a}"; exit \${FS_ARC:-0};;
a) [ "\$FS_SWHANG" = 1 ] && exec $REALSLEEP 30; exit \${FS_SRC:-0};;
esac
exit 1
F
# misc (#232): 1 MiB of random bytes, sysfs says PARTNAME=misc
head -c $MB /dev/urandom > "$t/misc.orig"
# byte 0 fixed: the corrupting stub writes X there and must always change it
printf '\001' | $REALDD of="$t/misc.orig" bs=1 conv=notrunc 2> /dev/null
mkdir -p "$t/sys/misc"; echo PARTNAME=misc > "$t/sys/misc/uevent"
# the writes to userdata in order, as "<seek> <count>" per line
wr() { grep '^dd .*of=' "$t/log" | grep -v 'of=[^ ]*misc' | while read -r l; do
	sk=$(echo "$l" | grep -o 'seek=[0-9]*'); c=$(echo "$l" | grep -o 'count=[0-9]*')
	echo "${sk:-seek=0} $c"; done | tr '\n' '|'; }
sbmagic() { $REALDD if="$ud" bs=1 skip=$1 count=4 2> /dev/null | od -An -tx1 | tr -d ' '; }
sp() { grep '^setprop' "$t/log" 2>/dev/null | tr '\n' '|'; }
head64() { cmp -s -n $((64*MB)) "$ud" /dev/zero && echo zero || echo notzero; }
after64() { $REALDD if="$ud" bs=1 skip=$((64*MB)) count=18 2> /dev/null; }
viol() { cat "$t/log" 2> /dev/null | grep -c VIOLATION; }

# umount ok: wipe, no f2fs_io, no sysrq, reboot with the default reason
clr; run
doha_expect ok_rc "$rc" 0
doha_expect ok_head_zero "$(head64)" zero
doha_expect ok_marker_kept "$(after64)" "MARKER-AFTER-64MiB"
doha_expect ok_size "$(stat -c %s "$ud")" $((70*MB))
doha_expect ok_umount "$(grep -c '^umount /data' "$t/log")" 1
doha_expect ok_no_f2fs_io "$(grep -c '^f2fs_io' "$t/log")" 0
doha_expect ok_no_sysrq "$(ls "$t/sysrq" 2>&1 | grep -c 'No such')" 1
doha_expect ok_setprop "$(sp)" "setprop sys.powerctl reboot,doha-return|"
doha_expect ok_zygote_stopped "$(grep -c '^stop zygote' "$t/log")" 1
doha_expect ok_wakelock "$(cat "$t/wake")" doha_return
doha_expect ok_kmsg_unmounted "$(grep -c 'unmounted /data' "$t/kmsg")" 1
doha_expect ok_kmsg_wiped "$(grep -c 'wiped the first 64 MiB' "$t/kmsg")" 1
doha_expect ok_no_dd_violation "$(viol)" 0

# direct read fails, /data unmounted: buffered readback after drop_caches
clr; DD_NODIRECT=1 run
doha_expect buffered_drop "$(cat "$t/drop")" 3
doha_expect buffered_head_zero "$(head64)" zero
doha_expect buffered_setprop "$(sp)" "setprop sys.powerctl reboot,doha-return|"

# reason argument: only the reboot property carries it
clr; run mytest; doha_expect reason_setprop "$(sp)" "setprop sys.powerctl reboot,mytest|"
doha_expect reason_wiped "$(head64)" zero

# umount fails, f2fs_io shutdown works: shut down instead, no sysrq
clr; UMOUNT_RC=1 IO_RC=0 run
doha_expect shut_log "$(grep '^f2fs_io' "$t/log")" "f2fs_io shutdown 2 /data"
doha_expect shut_head_zero "$(head64)" zero
doha_expect shut_marker_kept "$(after64)" "MARKER-AFTER-64MiB"
doha_expect shut_no_sysrq "$(ls "$t/sysrq" 2>&1 | grep -c 'No such')" 1
doha_expect shut_setprop "$(sp)" "setprop sys.powerctl reboot,doha-return|"
doha_expect shut_kmsg "$(grep -c 'shut /data down' "$t/kmsg")" 1

# umount fails, f2fs_io fails too: wipe under the live fs, sysrq b
clr; UMOUNT_RC=1 IO_RC=1 run
doha_expect ioerr_kmsg "$(grep -c 'f2fs shutdown failed too (ioctl-boom)' "$t/kmsg")" 1
doha_expect ioerr_sysrq "$(cat "$t/sysrq")" b
doha_expect ioerr_sysrq_enabled "$(cat "$t/sysrq_en")" 1
doha_expect ioerr_head_zero "$(head64)" zero
doha_expect ioerr_no_drop "$(ls "$t/drop" 2>&1 | grep -c 'No such')" 1
# pinned: on the host the script carries on after the sysrq reset (on the
# phone the reset comes first and the reason is lost, per its header)
doha_expect ioerr_setprop_after_sysrq "$(sp)" "setprop sys.powerctl reboot,doha-return|"

# umount fails, f2fs_io missing: sysrq fallback
clr; UMOUNT_RC=1 IOS=$t/missing_io run
doha_expect noio_kmsg "$(grep -c 'no f2fs_io to shut it down' "$t/kmsg")" 1
doha_expect noio_sysrq "$(cat "$t/sysrq")" b
doha_expect noio_head_zero "$(head64)" zero
doha_expect noio_marker_kept "$(after64)" "MARKER-AFTER-64MiB"

# slot A: refuses, touches nothing
clr; SLOT=_a run
doha_expect slota_rc "$rc" 1
doha_expect slota_untouched "$(head -c 4 "$ud" | od -An -tx1 | tr -d ' ')" ffffffff
doha_expect slota_no_setprop "$(sp)" ""
doha_expect slota_kmsg "$(grep -c 'not on slot _b' "$t/kmsg")" 1

# no userdata device: no wipe, -nowipe reboot
clr; UDP=$t/nonexistent run
doha_expect nodev_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
doha_expect nodev_data_untouched "$(head -c 4 "$ud" | od -An -tx1 | tr -d ' ')" ffffffff

# wipe command fails: -nowipe, no wipe claim
clr; DD_FAIL=1 run
doha_expect ddfail_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
doha_expect ddfail_kmsg "$(grep -c 'wipe of .* failed: dd: fake write error' "$t/kmsg")" 1
doha_expect ddfail_no_wiped_claim "$(grep -c 'wiped the first' "$t/kmsg")" 0

# data stays (the dd does nothing): second wipe, then -nowipe
clr; DD_NOWIPE=1 run
doha_expect stuck_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
doha_expect stuck_kmsg "$(grep -c 'wipe did not stick' "$t/kmsg")" 1
doha_expect stuck_again "$(grep -c 'wiping again' "$t/kmsg")" 1
doha_expect stuck_first_wipe_logged "$(grep -c 'first wipe: ok' "$t/kmsg")" 1
doha_expect stuck_reason_kept "$(grep -c 'reason doha-return-nowipe: rebooting to the bootloader' "$t/kmsg")" 1

# direct read fails with /data live: "not verified", not a failed wipe
clr; UMOUNT_RC=1 IO_RC=1 DD_NODIRECT=1 run
doha_expect unverified_kmsg "$(grep -c 'wipe not verified' "$t/kmsg")" 1
# pinned: the final check after the sync is not as lenient, so the same
# unreadable device ends up as -nowipe (moot on the phone: sysrq resets first)
doha_expect unverified_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"

# backlog 556: the fake device holds an f2fs superblock pair and a checkpoint
clr; mkud
doha_expect fake_sb0 "$(sbmagic 1024)" 1020f5f2
doha_expect fake_sb1 "$(sbmagic 5120)" 1020f5f2
# (iflag=fullblock: a pipe gives short reads, and without it most of the
# 64 MiB stayed zero, so a wipe that skipped blocks could pass)
doha_expect fake_last_block "$($REALDD if="$ud" bs=1 skip=$((64*MB - 1)) count=1 2> /dev/null | od -An -tx1 | tr -d ' ')" ff
doha_expect fake_cp "$($REALDD if="$ud" bs=1 skip=$((2*MB)) count=15 2> /dev/null)" CHECKPOINT-PACK
# write order: blocks 2.. first, the superblocks (blocks 0-1) last, each fsynced
clr; run
doha_expect order_writes "$(wr)" "seek=2 count=16382|seek=0 count=2|"
doha_expect order_fsync "$(grep '^dd .*of=' "$t/log" | grep -vc 'conv=fsync')" 0
doha_expect order_sb_gone "$(sbmagic 1024)$(sbmagic 5120)" 0000000000000000
doha_expect order_verify_kmsg "$(grep -c 'verify: non-zero bytes left in blocks 0-1, 2-16383: 0 0' "$t/kmsg")" 1
doha_expect order_no_mismatch "$(grep -c 'WIPE MISMATCH' "$t/kmsg")" 0
# every block is read back: reads cover blocks 0-1 and 2-16383
doha_expect verify_reads_sb "$(grep -c '^dd if=.* bs=4096 skip=0 count=2$' "$t/log")" 4
doha_expect verify_reads_rest "$(grep -c '^dd if=.* bs=4096 skip=2 count=16382$' "$t/log")" 4
# shutdown path: settle (sleep 1 + sync) between the shutdown and the wipe
clr; UMOUNT_RC=1 IO_RC=0 run
doha_expect settle_order "$(grep -E '^(f2fs_io|sleep|sync|dd .*of=)' "$t/log" | sed -n '/^f2fs_io/,$p' | sed -n '1,4p' | cut -c1-7 | tr '\n' '|')" "f2fs_io|sleep 1|sync|dd if=/|"
# checkpoint survives (blocks 2.. never written), superblocks gone: the old
# 2-block check passed this; now mismatch, one retry, still bad -> -nowipe
clr; DD_SKIP_REST=1 run
doha_expect cpsurv_sb_gone "$(sbmagic 1024)" 00000000
doha_expect cpsurv_verify "$(grep -c 'verify: non-zero bytes left in blocks 0-1, 2-16383: 0 [1-9]' "$t/kmsg")" 1
doha_expect cpsurv_mismatch "$(grep -c 'WIPE MISMATCH: userdata still has data after the wipe' "$t/kmsg")" 1
doha_expect cpsurv_again "$(grep -c 'wiping again' "$t/kmsg")" 1
doha_expect cpsurv_stick "$(grep -c 'WIPE MISMATCH: wipe did not stick' "$t/kmsg")" 1
doha_expect cpsurv_retry_order "$(wr)" "seek=0 count=2|seek=0 count=2|"
doha_expect cpsurv_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
# only the last block of the region survives: seen only by the full readback
clr; DD_SHORT_REST=1 run
doha_expect lastblk_verify "$(grep -c 'verify: non-zero bytes left in blocks 0-1, 2-16383: 0 4096' "$t/kmsg")" 1
doha_expect lastblk_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
# first pass misses the checkpoint area, the retry fixes it: normal reboot
clr; DD_SKIP_REST_ONCE=1 run
doha_expect retryok_again "$(grep -c 'wiping again' "$t/kmsg")" 1
doha_expect retryok_verify "$(grep -c 'verify after retry: non-zero bytes left in blocks 0-1, 2-16383: 0 0' "$t/kmsg")" 1
doha_expect retryok_head_zero "$(head64)" zero
doha_expect retryok_writes "$(wr)" "seek=0 count=2|seek=2 count=16382|seek=0 count=2|"
doha_expect retryok_setprop "$(sp)" "setprop sys.powerctl reboot,doha-return|"
# the superblock comes back after the wipe (late f2fs write): retry fixes it
clr; UMOUNT_RC=1 IO_RC=0 DD_SB_BACK_ONCE=1 run
doha_expect sbback_verify "$(grep -c 'verify: non-zero bytes left in blocks 0-1, 2-16383: 4 0' "$t/kmsg")" 1
doha_expect sbback_again "$(grep -c 'wiping again' "$t/kmsg")" 1
doha_expect sbback_sb_gone "$(sbmagic 1024)" 00000000
doha_expect sbback_setprop "$(sp)" "setprop sys.powerctl reboot,doha-return|"

# p1223j-1: lock (BLKROSET) right after the superblock write, wait 1 s, then
# read back; our own writes never hit the lock
clr; UMOUNT_RC=1 IO_RC=0 run
doha_expect lock_order "$(grep -E '^(dd .*of=|blockdev|sleep|dd if=.* skip=0 )' "$t/log" | sed -n '/count=2 conv/,$p' | sed -n '1,4p' | cut -c1-16 | tr '\n' '|')" "dd if=/dev/zero |blockdev --setro|blockdev --getro|sleep 1|"
doha_expect lock_kmsg "$(grep -c "locked: set read-only (BLKROSET) $ud:" "$t/kmsg")" 1
doha_expect lock_ro "$(cat "$t/ro")" "$ud"
doha_expect lock_no_eperm "$(grep -c dd-eperm "$t/log")" 0
doha_expect lock_no_sysrq "$(ls "$t/sysrq" 2>&1 | grep -c 'No such')" 1
# f2fs writes the superblocks back during the reboot (p1223j-1's state): with
# the lock it can't, both superblocks stay zero and the reboot is normal
clr; UMOUNT_RC=1 IO_RC=0 F2FS_LATE=1 run
doha_expect late_locked_sb0 "$(sbmagic 1024)" 00000000
doha_expect late_locked_sb1 "$(sbmagic 5120)" 00000000
doha_expect late_locked_no_write "$(grep -c late-sb-write "$t/log")" 0
doha_expect late_locked_setprop "$(sp)" "setprop sys.powerctl reboot,doha-return|"
# the model itself: without the lock the late write puts the superblocks back
# (on the host the script carries on to setprop after the sysrq)
clr; UMOUNT_RC=1 IO_RC=0 F2FS_LATE=1 BDS=$t/missing_bd run
doha_expect late_unlocked_sb0 "$(sbmagic 1024)" 1020f5f2
# no blockdev: zero blocks 0-1 again and reset through sysrq at once
doha_expect nolock_kmsg "$(grep -c "lock: no $t/missing_bd" "$t/kmsg")" 1
doha_expect nolock_rezero "$(grep -c 'not locked: zeroing blocks 0-1 again' "$t/kmsg")" 1
doha_expect nolock_writes "$(wr)" "seek=2 count=16382|seek=0 count=2|seek=0 count=2|"
doha_expect nolock_sysrq "$(cat "$t/sysrq")" b
# BLKROSET fails: same fallback
clr; UMOUNT_RC=1 IO_RC=0 BD_FAIL=1 run
doha_expect bdfail_kmsg "$(grep -c 'lock: blockdev --setro .* failed (blockdev: BLKROSET: boom)' "$t/kmsg")" 1
doha_expect bdfail_sysrq "$(cat "$t/sysrq")" b
doha_expect bdfail_head_zero "$(head64)" zero
# /data unmounted: no f2fs left to write, so no lock is needed and no sysrq
clr; BDS=$t/missing_bd run
doha_expect umount_nolock_no_sysrq "$(ls "$t/sysrq" 2>&1 | grep -c 'No such')" 1
doha_expect umount_nolock_setprop "$(sp)" "setprop sys.powerctl reboot,doha-return|"
# retry after a superblock came back: unlock, wipe, lock again, no EPERM
clr; UMOUNT_RC=1 IO_RC=0 DD_SB_BACK_ONCE=1 run
doha_expect relock_setrw "$(grep -c "^blockdev --setrw $ud" "$t/log")" 1
doha_expect relock_setro "$(grep -c "^blockdev --setro $ud" "$t/log")" 2
doha_expect relock_no_eperm "$(grep -c dd-eperm "$t/log")" 0
doha_expect relock_sb_gone "$(sbmagic 1024)" 00000000
doha_expect relock_ro_end "$(cat "$t/ro")" "$ud"
# -tobootloader (#232): same wipe and marker, but the bootloader at the end
clr; UMOUNT_RC=1 IO_RC=0 MARKB=16640 run mytest -tobootloader
doha_expect tobl_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
doha_expect tobl_head_zero "$(head64)" zero
doha_expect tobl_marker "$($REALDD if="$ud" bs=4096 skip=16640 count=1 2> /dev/null | head -c 34)" "DOHA_RETURN_LATE_MARKER mytest upt"
doha_expect tobl_kmsg "$(grep -c 'reason mytest: -tobootloader' "$t/kmsg")" 1
clr; run -tobootloader
doha_expect tobl_first_arg "$(sp)" "setprop sys.powerctl reboot,bootloader|"
doha_expect tobl_first_wiped "$(head64)" zero

# p1223k-1: late marker at 65 MiB as the last write before the reboot, with
# the lock lifted for that dd only; the wiped 64 MiB and the 64 MiB marker stay
clr; UMOUNT_RC=1 IO_RC=0 MARKB=16640 run
doha_expect mark_writes "$(wr)" "seek=2 count=16382|seek=0 count=2|seek=16640 count=1|"
doha_expect mark_content "$($REALDD if="$ud" bs=4096 skip=16640 count=1 2> /dev/null | head -c 34)" "DOHA_RETURN_LATE_MARKER doha-retur"
doha_expect mark_head_zero "$(head64)" zero
doha_expect mark_after64 "$(after64)" "MARKER-AFTER-64MiB"
doha_expect mark_no_eperm "$(grep -c dd-eperm "$t/log")" 0
doha_expect mark_ro_end "$(cat "$t/ro")" "$ud"
doha_expect mark_kmsg "$(grep -c 'late marker written at block 16640' "$t/kmsg")" 1
doha_expect mark_before_setprop "$(grep -E '^(dd .*seek=16640|setprop)' "$t/log" | cut -c1-7 | tr '\n' '|')" "dd of=/|setprop|"
# -nowipe: no marker (the bootloader path)
clr; DD_NOWIPE=1 MARKB=16640 run
doha_expect mark_nowipe "$(grep -c 'seek=16640' "$t/log")" 0
# /data mounted from another block device (dm on top): lock that one too
: > "$t/dm9"; echo "$t/dm9 /data f2fs rw,lazytime 0 0" > "$t/mounts"
clr; UMOUNT_RC=1 IO_RC=0 MNTS=$t/mounts run
doha_expect dm_setro "$(grep '^blockdev --setro' "$t/log" | tr '\n' '|')" "blockdev --setro $ud|blockdev --setro $t/dm9|"
# the same device under another name is locked once
echo "$ud /data f2fs rw 0 0" > "$t/mounts"
clr; UMOUNT_RC=1 IO_RC=0 MNTS=$t/mounts run
doha_expect samedev_setro "$(grep -c '^blockdev --setro' "$t/log")" 1

# backlog 539: logs are kept in /metadata/doha before the wipe
rm -rf "$t/meta"; mkdir -p "$t/tmp"
printf 'cycle log\n' > "$t/tmp/cyc.log"; printf 'notes\n' > "$t/tmp/n.txt"; printf 'x' > "$t/tmp/skip.bin"
clr; run
k1=$(ls -d "$t"/meta/doha/0001-* 2> /dev/null)
doha_expect keep_dir_made "$(ls "$t/meta/doha" | wc -l)" 1
doha_expect keep_cyc_log "$(cat "$k1/cyc.log" 2> /dev/null)" "cycle log"
doha_expect keep_txt "$(cat "$k1/n.txt" 2> /dev/null)" notes
doha_expect keep_no_bin "$(ls "$k1/skip.bin" 2>&1 | grep -c 'No such')" 1
doha_expect keep_dmesg "$(head -n 1 "$k1/dmesg.txt")" "dmesg line one"
doha_expect keep_wiped_too "$(head64)" zero
doha_expect keep_kmsg "$(grep -c 'kept logs in' "$t/kmsg")" 1
# 5 more runs: counter goes on, only the 3 newest stay
for i in 2 3 4 5; do clr; run; done
doha_expect keep_rotate "$(ls "$t/meta/doha" | cut -c1-4 | tr '\n' ' ')" "0003 0004 0005 "
# per-file cap: only the tail of a big log is kept
seq 1 100000 > "$t/tmp/big.log"
clr; run
sz=$(wc -c < "$(ls -d "$t"/meta/doha/0006-*)/big.log")
doha_expect keep_file_cap "$sz" 262144
doha_expect keep_file_tail "$(tail -n 1 "$(ls -d "$t"/meta/doha/0006-*)/big.log")" 100000
# total cap: nine 256 KiB logs stay under 2 MiB + one file
for i in 1 2 3 4 5 6 7 8; do cp "$t/tmp/big.log" "$t/tmp/big$i.log"; done
clr; run
tot=$(cat "$(ls -d "$t"/meta/doha/0007-*)"/* | wc -c)
doha_expect keep_total_cap "$([ "$tot" -le $((2097152 + 262144)) ] && echo ok)" ok
rm -f "$t"/tmp/big*.log
# /metadata not writable (path is a file): logged, the wipe and reboot still happen
: > "$t/notadir"
clr; KEEPDIR=$t/notadir/doha run
doha_expect keep_fail_kmsg "$(grep -c 'keep logs: cannot create' "$t/kmsg")" 1
doha_expect keep_fail_wipe "$(head64)" zero
doha_expect keep_fail_setprop "$(sp)" "setprop sys.powerctl reboot,doha-return|"
# slot A: nothing kept
rm -rf "$t/meta"; clr; SLOT=_a run
doha_expect keep_slota_nothing "$(ls "$t/meta" 2>&1 | grep -c 'No such')" 1

# 32-bit shell (#256): the keep_logs caps from the environment are refused
# when they could wrap on the phone's mksh (9+ digits, leading 0, text), with a
# kmsg line and the built-in value, and the wipe is unaffected. A 10-digit
# KEEP_TOTAL_MAX used to wrap negative (every file then skipped or none).
rm -rf "$t/meta"; : > /dev/null
for v in KEEP_FILE_MAX KEEP_TOTAL_MAX KEEP_DIRS KEEP_MIN_FREE_KB; do
	for val in 3000000000 123456789 0600 abc; do
		rm -rf "$t/meta"; clr
		( export DOHA_RETURN_$v=$val; run )
		doha_expect "32bit_${v}_${val}_logged" "$(grep -c "keep logs: bad $v '$val'" "$t/kmsg")" 1
		doha_expect "32bit_${v}_${val}_wiped" "$(head64)" zero
		doha_expect "32bit_${v}_${val}_kept" "$(ls "$t/meta/doha" | wc -l)" 1
	done
done
# 8 digits are accepted as given (no log line)
rm -rf "$t/meta"; clr; ( export DOHA_RETURN_KEEP_TOTAL_MAX=99999999; run )
doha_expect 32bit_8digits_nolog "$(grep -c 'keep logs: bad' "$t/kmsg")" 0
# a counter dir with a 10-digit name is not a counter: the next one is 0001
rm -rf "$t/meta"; mkdir -p "$t/meta/doha/3000000000-x"; clr; run
doha_expect 32bit_counter_skip "$(ls "$t/meta/doha" | cut -c1-4 | tr '\n' ' ')" "0001 3000 "
# nz's $3 * 4096 and the wipe's counts stay inside 32 bits: WIPE_BLOCKS * 4096
# must not pass 2147483647 (524287 blocks), and the file keeps it a literal
wb=$(sed -n 's/^WIPE_BLOCKS=\([0-9]*\).*/\1/p' "$script")
doha_expect wipe_blocks_32bit "$([ -n "$wb" ] && [ "$wb" -le 524287 ] && echo ok)" ok
doha_expect wipe_blocks_not_env "$(grep -c 'WIPE_BLOCKS=\${' "$script")" 0

# not root: pinned. The script has no uid check; as a normal user the write to
# a read-only userdata fails like any dd error, so the reboot says -nowipe.
if [ "$(id -u)" != 0 ]; then
	clr; mkud; chmod 444 "$ud"
	rm -f "$t/log"; : > "$t/kmsg"
	( TD=$t PATH=$t/bin:$PATH DOHA_RETURN_UD=$ud DOHA_RETURN_UD2=$t/none DOHA_RETURN_BLK=-f \
	  DOHA_RETURN_KMSG=$t/kmsg2 DOHA_RETURN_ERR=$t/err DOHA_RETURN_WHY=$t/why \
	  DOHA_RETURN_DROP=$t/drop DOHA_RETURN_WAKE=$t/wake DOHA_RETURN_SYSRQ_EN=$t/sysrq_en \
	  DOHA_RETURN_SYSRQ=$t/sysrq DOHA_RETURN_F2FS_IO=$t/f2fs_io sh "$script" > /dev/null 2>&1 )
	doha_expect notroot_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
	doha_expect notroot_untouched "$(head -c 4 "$ud" | od -An -tx1 | tr -d ' ')" ffffffff
	chmod 644 "$ud"
else echo "SKIP notroot (running as root)"; fi

# ---- #232 option A: misc BCB, then reboot,recovery --------------------------
# hex of misc bytes [from, from+len)
mx() { $REALDD if="$t/misc" bs=1 skip=$1 count=$2 2> /dev/null | od -v -An -tx1 | tr -d ' \n'; }
hexs() { printf "$1" | od -v -An -tx1 | tr -d ' \n'; }
z() { head -c $1 /dev/zero | od -v -An -tx1 | tr -d ' \n'; }
tail_same() { cmp -s <(tail -c +833 "$t/misc") <(tail -c +833 "$t/misc.orig") && echo same || echo changed; }
head_same() { cmp -s -n 832 "$t/misc" "$t/misc.orig" && echo same || echo changed; }
udsb() { head -c 4 "$ud" | od -An -tx1 | tr -d ' '; }
rm -rf "$t/meta"
clr; RMODE= run
doha_expect bcb_rc "$rc" 0
doha_expect bcb_setprop "$(sp)" "setprop sys.powerctl reboot,recovery|"
doha_expect bcb_command "$(mx 0 32)" "$(hexs 'boot-recovery')$(z 19)"
doha_expect bcb_status "$(mx 32 32)" "$(z 32)"
r='recovery\n--wipe_data\n--reason=doha-return\n'
doha_expect bcb_recovery "$(mx 64 768)" "$(hexs "$r")$(z $((768 - $(printf "$r" | wc -c))))"
doha_expect bcb_tail_unchanged "$(tail_same)" same
doha_expect bcb_size "$(stat -c %s "$t/misc")" $MB
doha_expect bcb_one_misc_write "$(grep -c '^dd .*of=[^ ]*misc' "$t/log")" 1
doha_expect bcb_write_args "$(grep '^dd .*of=[^ ]*misc' "$t/log" | grep -c 'bs=2048 count=1 conv=notrunc,fsync')" 1
doha_expect bcb_backup "$(cmp -s "$t/meta/doha/misc-before.bin" <(head -c 2048 "$t/misc.orig") && echo same)" same
doha_expect bcb_kmsg_before "$(grep -c 'bcb: misc before: 000000 ' "$t/kmsg")" 1
doha_expect bcb_kmsg_ok "$(grep -c 'read back ok' "$t/kmsg")" 1
doha_expect bcb_kmsg_mode "$(grep -c 'mode bcb, reason doha-return' "$t/kmsg")" 1
doha_expect bcb_no_wipe "$(udsb)" ffffffff
doha_expect bcb_no_umount "$(grep -c '^umount' "$t/log")" 0
doha_expect bcb_no_f2fs_io "$(grep -c '^f2fs_io' "$t/log")" 0
doha_expect bcb_no_sysrq "$(ls "$t/sysrq" 2>&1 | grep -c 'No such')" 1
doha_expect bcb_logs_kept "$(ls -d "$t"/meta/doha/0001-* 2> /dev/null | wc -l)" 1
# the timer's reason, and a reason with odd characters (sanitized, bounded)
clr; RMODE= run doha-timeout
r='recovery\n--wipe_data\n--reason=doha-timeout\n'
doha_expect bcb_timer_recovery "$(mx 64 768)" "$(hexs "$r")$(z $((768 - $(printf "$r" | wc -c))))"
doha_expect bcb_timer_setprop "$(sp)" "setprop sys.powerctl reboot,recovery|"
clr; RMODE= run 'a b/c'
doha_expect bcb_reason_sanitized "$(mx 64 40)" "$(hexs 'recovery\n--wipe_data\n--reason=a_b_c\n')$(z 4)"
clr; RMODE= run "$(head -c 300 /dev/zero | tr '\0' x)"
doha_expect bcb_reason_capped "$(mx 94 66 | head -c 132)" "$(hexs "$(head -c 64 /dev/zero | tr '\0' x)")0a00"
doha_expect bcb_reason_capped_tail "$(tail_same)" same
# refusals: misc untouched, the old wipe, then the bootloader (-nobcb)
for c in nodev:MISCP=$t/nomisc size:MISC_SZ=4096 wfail:MISC_DD_FAIL=once; do
	n=${c%%:*}; clr; export ${c#*:}; RMODE= run; unset ${c#*:}
	doha_expect refuse_${n}_misc "$(head_same)$(tail_same)" samesame
	doha_expect refuse_${n}_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
	doha_expect refuse_${n}_wiped "$(head64)" zero
	doha_expect refuse_${n}_kmsg "$(grep -c 'falling back to the wipe and the bootloader' "$t/kmsg")" 1
	doha_expect refuse_${n}_reason "$(grep -c 'reason doha-return-nobcb: -tobootloader' "$t/kmsg")" 1
done
doha_expect refuse_wfail_restored_ok "$(grep -c 'written back, read back ok' "$t/kmsg")" 1
clr; echo PARTNAME=userdata > "$t/sys/misc/uevent"; RMODE= run
echo PARTNAME=misc > "$t/sys/misc/uevent"
doha_expect refuse_partname_misc "$(head_same)$(tail_same)" samesame
doha_expect refuse_partname_kmsg "$(grep -c "PARTNAME 'userdata', not misc, refusing" "$t/kmsg")" 1
doha_expect refuse_partname_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
doha_expect refuse_partname_no_write "$(grep -c '^dd .*of=[^ ]*misc' "$t/log")" 0
# read-back differs: the old bytes go back, then the fallback
clr; MISC_DD_CORRUPT=1 RMODE= run
doha_expect corrupt_seen "$(grep -c misc-corrupt "$t/log")" 1
doha_expect corrupt_kmsg "$(grep -c 'read-back of .* differs' "$t/kmsg")" 1
doha_expect corrupt_restored "$(head_same)$(tail_same)" samesame
doha_expect corrupt_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
# misc read-back: always drop_caches + buffered read (O_DIRECT never worked on
# the phone, p1223o); DD_NODIRECT must change nothing
clr; DD_NODIRECT=1 RMODE= run
doha_expect nodirect_rc "$rc" 0
doha_expect nodirect_dropped "$(cat "$t/drop")" 3
doha_expect nodirect_setprop "$(sp)" "setprop sys.powerctl reboot,recovery|"
doha_expect nodirect_bcb "$(mx 0 13)" "$(hexs 'boot-recovery')"
# drop_caches can't be written: a failed read, no BCB
clr; DROPP=$t/nodir/drop RMODE= run
doha_expect nodrop_kmsg "$(grep -c 'drop_caches failed' "$t/kmsg")" 1
doha_expect nodrop_misc "$(head_same)$(tail_same)" samesame
doha_expect nodrop_no_write "$(grep -c '^dd .*of=[^ ]*misc' "$t/log")" 0
doha_expect nodrop_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
# the 2 KiB write rewrites bytes 832-2047 unchanged (covered by bcb_tail_unchanged)
# restore that can't be verified: loud kmsg, bootloader, no wipe, no further write
clr; MISC_DD_CORRUPT=all RMODE= run
doha_expect restorefail_kmsg "$(grep -c 'MISC RESTORE FAILED, misc may hold a partial BCB' "$t/kmsg")" 1
doha_expect restorefail_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
doha_expect restorefail_no_wipe "$(udsb)" ffffffff
doha_expect restorefail_two_writes "$(grep -c misc-corrupt "$t/log")" 2
doha_expect restorefail_no_fallback "$(grep -c 'falling back to the wipe' "$t/kmsg")" 0
clr; MISC_DD_FAIL=1 RMODE= run
doha_expect restorefail_wfail_kmsg "$(grep -c 'MISC RESTORE FAILED' "$t/kmsg")" 1
doha_expect restorefail_wfail_no_wipe "$(udsb)" ffffffff
# -nobcb and debug.doha.return_mode=wipe: the old path, misc untouched
clr; RMODE= run mytest -nobcb
doha_expect nobcb_setprop "$(sp)" "setprop sys.powerctl reboot,mytest|"
doha_expect nobcb_misc "$(head_same)$(tail_same)" samesame
doha_expect nobcb_wiped "$(head64)" zero
clr; RMODE=wipe run
doha_expect propwipe_setprop "$(sp)" "setprop sys.powerctl reboot,doha-return|"
doha_expect propwipe_misc "$(head_same)$(tail_same)" samesame
# -tobootloader (option B) unchanged and never touches misc, whatever the prop
clr; RMODE= UMOUNT_RC=1 IO_RC=0 run mytest -tobootloader
doha_expect tobl_bcb_setprop "$(sp)" "setprop sys.powerctl reboot,bootloader|"
doha_expect tobl_bcb_misc "$(head_same)$(tail_same)" samesame
doha_expect tobl_bcb_wiped "$(head64)" zero
doha_expect tobl_bcb_no_misc_dd "$(grep -c 'misc' "$t/log")" 0
# slot A: misc untouched as well
clr; SLOT=_a RMODE= run
doha_expect bcb_slota_rc "$rc" 1
doha_expect bcb_slota_misc "$(head_same)$(tail_same)" samesame
doha_expect bcb_slota_no_setprop "$(sp)" ""

# ---- #252 slot helper (backlog 956): BCB only with A active (#1080) ------
# slot_bcb NAME: BCB written and reboot,recovery, no wipe (the master path)
slot_bcb() {
	doha_expect ${1}_rc "$rc" 0
	doha_expect ${1}_setprop "$(sp)" "setprop sys.powerctl reboot,recovery|"
	doha_expect ${1}_bcb "$(mx 0 13)" "$(hexs 'boot-recovery')"
	doha_expect ${1}_no_wipe "$(udsb)" ffffffff
}
# slot_nobcb NAME SETPROP: misc and userdata untouched, that reboot
slot_nobcb() {
	doha_expect ${1}_rc "$rc" 0
	doha_expect ${1}_setprop "$(sp)" "$2"
	doha_expect ${1}_misc "$(head_same)$(tail_same)" samesame
	doha_expect ${1}_no_wipe "$(udsb)" ffffffff
}
slotcalls() { grep '^slot' "$t/log" 2> /dev/null | tr '\n' '|'; }
# unknown slot: no BCB, no wipe, bootloader. Helper missing (the cases above
# have the fake one, which says "a")
clr; SLOTH=$t/none RMODE= run
slot_nobcb slot_missing "setprop sys.powerctl reboot,bootloader|"
doha_expect slot_missing_calls "$(slotcalls)" ""
# helper installed, GPT says A (RAM boot, the normal run today): only the
# read-only query, never "a --auto"
clr; SLOTH=$t/fakeslot FS_ACT=a RMODE= run
slot_bcb slot_a
doha_expect slot_a_calls "$(slotcalls)" "slot --active|"
clr; SLOTH=$t/fakeslot FS_ACT=unknown RMODE= run
slot_nobcb slot_unknown "setprop sys.powerctl reboot,bootloader|"
doha_expect slot_unknown_calls "$(slotcalls)" "slot --active|"
clr; SLOTH=$t/fakeslot FS_ACT=b FS_ARC=1 RMODE= run
slot_nobcb slot_query_err "setprop sys.powerctl reboot,bootloader|"
doha_expect slot_query_err_calls "$(slotcalls)" "slot --active|"
s0=$(date +%s); clr; SLOTH=$t/fakeslot FS_HANG=1 T1=1 RMODE= run
slot_nobcb slot_query_hang "setprop sys.powerctl reboot,bootloader|"
doha_expect slot_query_hang_calls "$(slotcalls)" "slot --active|"
doha_expect slot_query_hang_bounded "$([ $(( $(date +%s) - s0 )) -lt 15 ] && echo yes)" yes
# GPT says B: switch first, then the BCB
clr; SLOTH=$t/fakeslot FS_ACT=b FS_SRC=0 RMODE= run
slot_bcb slot_b_ok
doha_expect slot_b_ok_calls "$(slotcalls)" "slot --active|slot a --auto|"
doha_expect slot_b_ok_order "$(grep -n '^slot a\|^dd .*misc' "$t/log" | head -1 | grep -c 'slot a')" 1
# B and the switch refused (no marker, guards): no BCB (it would reach B's
# kernel), plain reboot into B
for r in 4 1; do clr; SLOTH=$t/fakeslot FS_ACT=b FS_SRC=$r RMODE= run
	slot_nobcb slot_b_refused$r "setprop sys.powerctl reboot,doha-return-slotb|"; done
# B and the switch failed its check (5) or hung: bootloader, nothing written
clr; SLOTH=$t/fakeslot FS_ACT=b FS_SRC=5 RMODE= run
slot_nobcb slot_b_failed "setprop sys.powerctl reboot,bootloader|"
clr; SLOTH=$t/fakeslot FS_ACT=b FS_SWHANG=1 T2=1 RMODE= run
slot_nobcb slot_b_hang "setprop sys.powerctl reboot,bootloader|"
# the old wipe path with B and a refused switch carries on as before
clr; SLOTH=$t/fakeslot FS_ACT=b FS_SRC=4 run
doha_expect slot_b_wipe_setprop "$(sp)" "setprop sys.powerctl reboot,doha-return|"
doha_expect slot_b_wipe_wiped "$(head64)" zero
# second PR 916 review: the wake lock is held before the slot query (the
# query can take T1+T2 s), and only taken once
clr; SLOTH=$t/fakeslot FS_ACT=b FS_SRC=0 RMODE= run
doha_expect slot_wake_before_query "$(grep -c '^wake-held-at-query' "$t/log")" 1
doha_expect slot_wake_value "$(cat "$t/wake")" doha_return
# a leftover slot_switch_failed (an earlier switch failed its check): the
# bootloader at once, no query, misc and userdata untouched
for a in a b; do clr; : > "$t/slotfail"; SLOTH=$t/fakeslot FS_ACT=$a RMODE= run
	slot_nobcb slot_failed_marker_$a "setprop sys.powerctl reboot,bootloader|"
	doha_expect slot_failed_marker_${a}_calls "$(slotcalls)" ""; done
clr; : > "$t/slotfail"; SLOTH=$t/none RMODE= run
slot_nobcb slot_failed_marker_nohelper "setprop sys.powerctl reboot,bootloader|"
rm -f "$t/slotfail"
# more ways not to answer: a TERM-proof hang, no output, an answer left behind by
# a grandchild, an output file that can't be written: all unknown
mkdir -p "$t/rodir"; chmod 555 "$t/rodir"
for c in hangign:FS_HANG=ign@T1=1 empty:FS_ACT= grandchild:FS_HANG=gc err2:FS_ACT=a@FS_ARC=2 nofile:FS_ACT=b@SLOTO=$t/rodir/x; do
	[ "${c%%:*}" = nofile ] && [ "$(id -u)" = 0 ] && continue
	clr; SLOTH=$t/fakeslot; eval "$(echo "${c#*:}" | tr @ ' ') RMODE= run"
	slot_nobcb slot_unk_${c%%:*} "setprop sys.powerctl reboot,bootloader|"
done
# the real doha_slot.sh on a fake GPT (A active, then B), with and without
# the owner's marker: the original blocker (#916 review) was "a --auto"
# exiting 4 on a RAM boot before the "A already active" check
mkgpt() { python3 -I - "$t/disk" "$1" <<'PY'
import sys,struct
f,act=sys.argv[1:3]; N=512; d=bytearray(N*512); ents=bytearray(16384)
for i,(n,x) in enumerate([("boot_a",0x3f if act=='a' else 0x1b),("boot_b",0x3f if act=='b' else 0x1b)]):
    e=bytearray(128); e[0:16]=bytes([0x10+i]*16); e[54]=x; e[56:56+2*len(n)]=n.encode('utf-16-le'); ents[i*128:(i+1)*128]=e
def hdr(elba):
    h=bytearray(92); h[0:8]=b"EFI PART"; h[72:80]=struct.pack('<Q',elba); h[80:84]=struct.pack('<I',128); h[84:88]=struct.pack('<I',128); return h
d[1024:1024+16384]=ents; d[512:604]=hdr(2); bk=(N-33)*512; d[bk:bk+16384]=ents; d[bk+16384:bk+16476]=hdr(N-33)
open(f,'wb').write(d)
PY
}
echo 512 > "$t/sectors"; mkdir -p "$t/slotmeta"
realslot=$here/../device/motorola/amogus_doha_mainline/rootdir/test/doha_slot.sh
for c in a:nomarker a:marker b:nomarker; do
	mkgpt ${c%%:*}; rm -rf "$t/slotmeta"/* "$t/slottmp"; [ ${c#*:} = marker ] && : > "$t/slotmeta/slot_switch_enabled"
	clr; SLOTH=$realslot DOHA_SLOT_DEV=$t/disk DOHA_SLOT_SECTORS=$t/sectors DOHA_SLOT_DIR=$t/slotmeta \
		DOHA_SLOT_TMP=$t/slottmp DOHA_SLOT_KMSG=$t/slotkmsg DOHA_SLOT_BOOTCTL=$t/none DOHA_SLOT_LINK=$t/slotlink RMODE= run
	n=real_${c%%:*}_${c#*:}
	if [ ${c%%:*} = a ]; then slot_bcb $n; doha_expect ${n}_query "$(grep -c "slot: A is active" "$t/kmsg")" 1
	else slot_nobcb $n "setprop sys.powerctl reboot,doha-return-slotb|"; fi
done

# Side by side with the default branch's doha_return.sh (second PR 916
# review): every case with A active, and every wipe or -tobootloader whatever
# the slot, must do exactly what the old script did: same rc, misc bytes, setprop, ordered
# device writes, kmsg (minus the new "slot:" lines and run dates) and wake
# lock. Reference: DOHA_RETURN_REF (default origin/master); skipped when git
# or the ref isn't there. A deliberate change of the default path compares
# against the commit that made it (DOHA_RETURN_REF=<commit>).
REF=${DOHA_RETURN_REF:-origin/master}
master=$t/master_return.sh newscript=$script
if git -C "$here" show "$REF:mainline/android/device/motorola/amogus_doha_mainline/rootdir/test/doha_return.sh" > "$master" 2> /dev/null && [ -s "$master" ]; then
	mkdir -p "$t/rodir"; chmod 555 "$t/rodir"
	snap() {
		echo "rc=$rc"; sha256sum < "$t/misc" | cut -c1-16; sp; echo
		grep -E '^(dd|setprop|stop|umount|f2fs_io|blockdev)' "$t/log" | md5sum | cut -c1-8
		sed 's/uptime [0-9.]*//; s/copied, .*/copied/; s/[0-9]\{4\}-[0-9]\{8\}-[0-9]\{6\}/DATE/g' "$t/kmsg" | grep -v 'slot:' | md5sum | cut -c1-8
		cat "$t/wake" 2> /dev/null; }
	cases="a:SLOTH=$t/fakeslot@FS_ACT=a tobl:SLOTH=$t/fakeslot@FS_ACT=a
		wipe:SLOTH=$t/fakeslot@FS_ACT=a unktobl:SLOTH=$t/fakeslot@FS_ACT=unknown
		unkwipe:SLOTH=$t/fakeslot@FS_ACT=unknown nonewipe:SLOTH=$t/none"
	# a read-only dir only refuses writes to a non-root user
	[ "$(id -u)" != 0 ] && cases="$cases nometa:SLOTH=$t/fakeslot@FS_ACT=a@KEEPDIR=$t/rodir/meta"
	for sc in $cases; do
		name=${sc%%:*}; envs=$(echo "${sc#*:}" | tr @ ' '); args=; rmode=
		case $name in *tobl) args=-tobootloader ;; *wipe) rmode=wipe ;; esac
		for which in master new; do
			clr; rm -rf "$t/meta"; [ $which = master ] && script=$master || script=$newscript
			eval "$envs RMODE=$rmode run $args"
			snap > "$t/$which.snap"
		done
		script=$newscript
		doha_expect "same_as_${REF##*/}_$name" "$(cmp -s "$t/master.snap" "$t/new.snap" && echo same || diff "$t/master.snap" "$t/new.snap" | tr '\n' ' ')" same
	done
else
	echo "SKIP side-by-side with $REF: no git or no such ref"
fi

# the guard itself: nothing ever ran with a path under /dev
doha_expect no_dd_violation_total "$(viol)" 0
doha_summary "doha_return.sh selftest"
