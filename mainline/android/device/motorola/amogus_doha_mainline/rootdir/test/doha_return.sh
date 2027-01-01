#!/system/bin/sh
# Return to LineageOS (slot A) from a mainline test image (doha_android#215).
# Usage: doha_return.sh [reason] [-tobootloader|-nobcb]  (default reason
# doha-return).
#
# Default since #232 option A (owner, comment 16632): write the misc BCB
# (AOSP bootloader_message: command "boot-recovery", status zero, recovery
# "recovery\n--wipe_data\n--reason=<reason>\n", bytes 0-831 of misc only)
# and reboot,recovery. LineageOS recovery (slot A, its 4.14 kernel) then
# formats /data (recovery.fstab: formattable) and /metadata without a prompt
# (recovery.cpp: should_wipe_data -> WipeData), clears the BCB and boots
# LineageOS. No wipe here in that mode: the 7.4 kernel itself writes the f2fs
# superblocks back during the reboot (comment 16146), so an in-mainline wipe
# can't stick, and its sysrq-reset fallbacks would drop the reboot,recovery
# reason. A clean reboot lets init unmount /data as usual. The old first
# 2 KiB of misc go to kmsg (od, zero runs folded) and $KEEP_DIR/misc-before.bin
# (/metadata survives unless recovery ran, i.e. exactly when the BCB has to
# be cleared by hand: docs/mainline/ANDROID-USERSPACE.md "Return through
# recovery"). Unproven on the phone (first test in a later image): that 7.4's
# reboot,recovery (qcom-pon reboot mode) reaches Motorola's bootloader as
# recovery, and that the bootloader and recovery take the BCB as AOSP does.
# If misc is not found, has the wrong size or name, or the read-back differs,
# no BCB is left behind (the old 2 KiB are written back and read back; if
# that fails too the script stops in the bootloader without a wipe) and the script falls
# back to the old wipe, ending in the bootloader (reason <reason>-nobcb):
# a plain reboot after that wipe is known to hang LineageOS (p1223g-l).
# -tobootloader (option B, unchanged) and -nobcb or the property
# debug.doha.return_mode=wipe (the old plain-reboot path, for debugging)
# never touch misc.
# -tobootloader (#232): do the whole wipe, lock, verify and marker as usual
# but end in the bootloader (reboot,bootloader) instead of slot A, so the
# host can read userdata from recovery and erase it without LineageOS ever
# booting over it. The reason stays in the "rebooting to the bootloader"
# kmsg line (reboot,bootloader carries no reason).
#
# LineageOS hangs on its boot animation over the /data that mainline
# Android leaves, and then needs the owner's hands for "fastboot erase
# userdata". Both sides are f2fs, but mainline mounts it with
# checkpoint=fs (up to p1261 also encrypted) and has written its own
# keys and layout; LineageOS can mount it yet can't use it. Zeroing the
# first 64 MiB of userdata (superblocks last, every block read back: see
# wipe() and leftover()) destroys both f2fs superblocks (blocks 0 and 1),
# the checkpoint packs and the start of the metadata area, so the next
# boot sees no filesystem and its "formattable" fstab flag makes vold
# format it, as after "fastboot erase userdata". /metadata is left alone,
# as fastboot does: neither fstab uses metadata_encryption, and mainline
# keeps nothing in /metadata that LineageOS reads.
# A plain reboot follows (not "reboot bootloader", except after a -nowipe
# result: see the end), so pstore keeps the
# console log of this mainline boot.
# Messages go to /dev/kmsg so they land in pstore; a failed wipe also
# changes the reboot reason ("-nowipe"), so the cause of a following
# LineageOS hang is visible.
#
# p1223f-1 (2026-12-22, #87): the return took 5 minutes instead of ~1. The
# wipe and its check went fine, but init's "sync() before umount" in the
# reboot never returned, and init's 300 s reboot monitor forced the reset.
# Every return before the buffered readback (84f69a7) synced in 24-63 ms;
# the first one that dropped the page cache hung. drop_caches had evicted
# f2fs's clean NAT/SIT pages, and the writes of the 146 services init
# stops before its sync then needed them back from the zeroed area.
# So /data is now shut down with F2FS_IOC_SHUTDOWN (f2fs_io shutdown 2,
# "nosync": nothing of it is worth saving) before the wipe: f2fs writes
# nothing to the device after that, so a later sync() has no /data work
# and nothing can bring a superblock back over the zeroes. Without
# f2fs_io (or if the ioctl fails), /data is still live: then the page
# cache is not dropped and the script resets the phone itself through
# sysrq after the wipe, without any sync (the reboot reason is lost; the
# kmsg line says which one it would have been).
#
# p1223j-1 (2026-12-22, #232): even so LineageOS stuck on its boot
# animation. Read from recovery afterwards, userdata's first 64 MiB were all
# zero except both superblocks (blocks 0 and 1), with s_stop_reason[SHUTDOWN]
# = 1 and s_errors all 0, so the wipe and its checks had run and the
# superblocks came back after the final check, during the reboot. Exactly
# one shutdown and no error is the in-memory superblock as our
# "f2fs_io shutdown 2" left it: f2fs_handle_critical_error ->
# schedule_work(s_error_work) -> f2fs_record_stop_reason ->
# f2fs_commit_super, which memcpy()s sbi->raw_super into the block device's
# page-cache folios of blocks 1 and 0 and writes them with FUA, whatever is
# on the disk. "sleep 1; sync" never waits for that work (only umount and
# remount flush it, see f2fs_put_super). init's own F2FS_IOC_SHUTDOWN at the
# end of a reboot is not the writer: f2fs_freeze fails with -EIO after our
# shutdown, so it never reaches f2fs_stop_checkpoint (it would read 2).
# So after the wipe the script now sets userdata read-only (BLKROSET,
# "blockdev --setro", in-kernel only, gone at the next boot): f2fs_commit_super
# and f2fs_write_checkpoint both return -EROFS first when
# f2fs_hw_is_readonly() (bdev_read_only of the device it is mounted on), and
# f2fs_handle_critical_error no longer even queues the work. A raw bio to a
# read-only device is only warned about (bio_check_ro), but every f2fs path
# that writes blocks 0-1 goes through f2fs_commit_super, so from the lock on
# nothing can bring a superblock back. A commit already past that check
# finishes within the 1 s wait before the readback, which then sees it (and
# the retry unlocks, wipes and locks again). If the lock fails (no
# blockdev), the superblocks are zeroed once more and the phone is reset
# through sysrq at once, as with a live /data.
# p1223k-1 (2026-12-22, #232): with the lock in place ("locked: set
# read-only (BLKROSET)", "verify ... 0 0") LineageOS stuck again, and the
# recovery dump held the same superblock pair as p1223j-1 (byte for byte
# but the uuid; stop_reason[SHUTDOWN] = 1, version 7.4.0-doha+). Every f2fs
# superblock write is refused once the lock is on, and the kmsg to the USB
# drop has neither "f2fs_commit_super fails to record stop_reason, err:-30"
# nor "Trying to write to read-only block-device", so the shutdown's own
# commit ran before the wipe. The pair on the flash is then most likely the
# one that commit wrote (FUA) before the wipe, and our later plain
# write + fsync of zeroes over blocks 0-1 did not survive the reset (the
# other 64 MiB were zeroes before or were written early in the stream, so
# they say nothing). Not proven: a raw write after the lock is only warned
# about. So the script now logs the disk's write-cache state and, as its
# very last write, a marker block at 65 MiB (MARK_BLOCK, outside the wiped
# area and the recovery dump of the first 64 MiB; LineageOS's mkfs zeroes it
# when it formats). Read it from recovery after the next return: marker
# there and superblocks back = something wrote blocks 0-1 after us; marker
# missing too = the last writes before the reboot were lost.
# Logs survive the wipe (backlog 539, SLEEP.md "Recovery after a lost
# phone"): p1223g-1's /data/local/tmp/cyc.log was lost because this wipe ran
# before anyone read it. Before stopping anything, keep_logs copies
# /data/local/tmp/*.log and *.txt (each the last 256 KiB, 2 MiB in all) and a
# dmesg tail to /metadata/doha/NNNN-<date>/ (/metadata is a 16 MiB ext4 shared
# with both slots and untouched by the wipe), keeping the 3 newest dirs (NNNN
# is a counter: the RTC may read 1970 on a mainline boot, so dates can't
# order them). It runs under a 5 s timeout and every failure is only logged:
# it never blocks the wipe.
REASON=
TOBL=0
NOBCB=0
for a in "$@"; do
    case "$a" in
        -tobootloader) TOBL=1 ;;
        -nobcb) NOBCB=1 ;;
        *) [ -n "$REASON" ] || REASON=$a ;;
    esac
done
REASON=${REASON:-doha-return}
# Path overrides for the host selftest (mainline/android/tests/
# doha-return-selftest.sh); unset = the device paths, so behaviour is unchanged.
# BLK is the test operator for "is the userdata device" (-b on the phone).
KMSG=${DOHA_RETURN_KMSG:-/dev/kmsg}
ERRF=${DOHA_RETURN_ERR:-/dev/doha_ret.err}
WHYF=${DOHA_RETURN_WHY:-/dev/doha_ret.why}
DROPC=${DOHA_RETURN_DROP:-/proc/sys/vm/drop_caches}
WAKEF=${DOHA_RETURN_WAKE:-/sys/power/wake_lock}
SYSRQ_EN=${DOHA_RETURN_SYSRQ_EN:-/proc/sys/kernel/sysrq}
SYSRQ_TRIG=${DOHA_RETURN_SYSRQ:-/proc/sysrq-trigger}
BLK=${DOHA_RETURN_BLK:--b}
BLOCKDEV=${DOHA_RETURN_BLOCKDEV:-blockdev}
MOUNTS=${DOHA_RETURN_MOUNTS:-/proc/mounts}
msg() { echo "doha_return: $*" > "$KMSG" 2> /dev/null; log -t doha_return "$*"; }
KEEP_TMP=${DOHA_RETURN_KEEP_SRC:-/data/local/tmp}
KEEP_DIR=${DOHA_RETURN_KEEP_DIR:-/metadata/doha}
KEEP_FILE_MAX=${DOHA_RETURN_KEEP_FILE_MAX:-262144}
KEEP_TOTAL_MAX=${DOHA_RETURN_KEEP_TOTAL_MAX:-2097152}
KEEP_DIRS=${DOHA_RETURN_KEEP_DIRS:-3}
KEEP_MIN_FREE_KB=${DOHA_RETURN_KEEP_MIN_FREE_KB:-4096}
# 32-bit shell arithmetic (#256, ANDROID-USERSPACE.md): mksh wraps above
# 2147483647, so a cap read from the environment must be 1-8 digits, no
# leading 0, before any -ge / $(( )) sees it; anything else is refused with a
# log line and the default is used (the wipe is not touched by these caps).
keep_num() { # NAME DEFAULT: validate the variable called NAME
    eval "kv=\$$1"
    case "$kv" in ''|*[!0-9]*|0?*|?????????*)
        msg "keep logs: bad $1 '$kv', using $2"; eval "$1=$2";; esac
}
keep_logs() {
    # (runs in the 5 s child only: the parent never uses the caps)
    keep_num KEEP_FILE_MAX 262144
    keep_num KEEP_TOTAL_MAX 2097152
    keep_num KEEP_DIRS 3
    keep_num KEEP_MIN_FREE_KB 4096
    mkdir -p "$KEEP_DIR" 2> /dev/null || { msg "keep logs: cannot create $KEEP_DIR"; return 1; }
    free=$(df -k "$KEEP_DIR" 2> /dev/null | tail -n 1 | tr -s ' ' | cut -d' ' -f4)
    # 10 or more digits (2^31 KiB = 2 TiB and up) is "plenty": no -lt on it
    case "$free" in ''|*[!0-9]*|??????????*) ;; *)
        [ "$free" -lt "$KEEP_MIN_FREE_KB" ] && { msg "keep logs: only ${free} KiB free in $KEEP_DIR, skipped"; return 1; } ;;
    esac
    # next counter = highest NNNN + 1; then drop the oldest dirs so that
    # KEEP_DIRS remain including the new one
    n=0
    for d in "$KEEP_DIR"/*/; do
        b=${d%/}; b=${b##*/}; b=${b%%-*}
        # 9+ digits would wrap in -gt (a wrapped counter sorts the new dir
        # below the old ones and the rotation deletes it): not our counter
        case "$b" in ''|*[!0-9]*|?????????*) continue;; esac
        b=$(expr "$b" + 0)
        [ "$b" -gt "$n" ] && n=$b
    done
    n=$(expr "$n" + 1)
    dest=$KEEP_DIR/$(printf '%04d' "$n")-$(date +%Y%m%d-%H%M%S 2> /dev/null)
    mkdir "$dest" 2> /dev/null || { msg "keep logs: cannot create $dest"; return 1; }
    total=0
    ${DOHA_RETURN_DMESG:-dmesg} 2> /dev/null | tail -c "$KEEP_FILE_MAX" > "$dest/dmesg.txt" 2> /dev/null
    total=$(wc -c < "$dest/dmesg.txt" 2> /dev/null); total=${total:-0}
    for f in "$KEEP_TMP"/*.log "$KEEP_TMP"/*.txt; do
        [ -f "$f" ] || continue
        [ "$total" -ge "$KEEP_TOTAL_MAX" ] && { msg "keep logs: total cap reached, skipped $f"; continue; }
        tail -c "$KEEP_FILE_MAX" "$f" > "$dest/${f##*/}" 2> /dev/null || continue
        sz=$(wc -c < "$dest/${f##*/}" 2> /dev/null)
        total=$(( total + ${sz:-0} ))
    done
    i=0
    for d in $(ls -1d "$KEEP_DIR"/[0-9]*/ 2> /dev/null | sort -r); do
        i=$(( i + 1 ))
        [ "$i" -le "$KEEP_DIRS" ] || rm -rf "$d" 2> /dev/null
    done
    msg "kept logs in $dest ($total bytes)"
}
if [ "$DOHA_RETURN_KEEP_RUN" = 1 ]; then keep_logs; exit; fi
# Non-zero bytes left in the wiped area, as "<blocks 0-1> <blocks 2-16383>",
# or "unreadable" when a readback doesn't return every byte (a failed read
# must not pass as a clean wipe). Backlog 556 (2026-12-22): up to then only
# blocks 0-1 were read back, but p1223g-1's /data came back with a valid
# superblock over zeroed checkpoint packs, which that check cannot see; now
# every block of the 64 MiB is read back.
# p1223b (2026-12-22): the O_DIRECT read (iflag=direct) failed on every call,
# so a wipe that had worked read as "did not stick" (LineageOS booted fine).
# toybox dd reads into an unaligned static buffer and O_DIRECT on the block
# device wants an aligned one, so the read most likely failed with EINVAL.
# Now: try the direct read; if that is short, drop the page cache and read
# buffered, and log dd's own error text (via /dev/doha_ret.why, since
# leftover runs in a subshell) so the next pstore says why.
# Only with /data shut down (SHUT=1) may the buffered read drop caches.
WIPE_BLOCKS=16384   # 64 MiB in 4 KiB blocks. Fixed, not from the environment;
# nz's $3 * 4096 stays 32-bit safe up to 524287 blocks (the selftest checks it)
LEFT_WHY=
SHUT=0
WIPED=0
# nz <dd read flags> <first block> <count>: non-zero bytes, or "" if short
nz() {
    n=$(dd if="$UD" $1 bs=4096 skip=$2 count=$3 2> "$ERRF" | tr -d '\000' | wc -c)
    full=$(dd if="$UD" $1 bs=4096 skip=$2 count=$3 2> "$ERRF" | wc -c)
    [ "$full" = $(( $3 * 4096 )) ] && echo $n
}
leftover() {
    LEFT_WHY=
    modes=direct
    [ "$SHUT" = 1 ] && modes="direct buffered"
    for mode in $modes; do
        if [ "$mode" = direct ]; then fl="iflag=direct"; else
            sync
            echo 3 > "$DROPC" 2> /dev/null ||
                LEFT_WHY="$LEFT_WHY drop_caches-failed"
            fl=
        fi
        sb=$(nz "$fl" 0 2)
        rest=
        [ -n "$sb" ] && rest=$(nz "$fl" 2 $(( WIPE_BLOCKS - 2 )))
        if [ -n "$rest" ]; then
            echo "$LEFT_WHY" > "$WHYF" 2> /dev/null
            echo "$sb $rest"; return
        fi
        LEFT_WHY="$LEFT_WHY $mode:$(head -c 120 "$ERRF" 2> /dev/null | tr '\n' ' ')"
    done
    echo "$LEFT_WHY" > "$WHYF" 2> /dev/null
    echo unreadable
}
# Zero the 64 MiB with the superblocks last (backlog 556): blocks 2-16383
# (checkpoint packs, SIT, NAT, ...) first, then blocks 0-1, each with
# conv=fsync. LineageOS formats /data only when its mount fails and block 0
# is all zeroes (fs_mgr.cpp: wiped = partition_wiped(), libcutils
# partition_utils.cpp: the first 4096 bytes all 0x00 or all 0xff). If the
# wipe stops halfway, the old superblock and an untouched or partly zeroed
# rest are left, and only the last, short write decides that the
# filesystem is gone.
wipe() {
    dd if=/dev/zero of="$UD" bs=4096 seek=2 count=$(( WIPE_BLOCKS - 2 )) conv=fsync 2>&1 &&
        dd if=/dev/zero of="$UD" bs=4096 count=2 conv=fsync 2>&1
}
# Lock the wipe in (p1223j-1, see the top): BLKROSET on userdata and, if
# /data was mounted from another block device (a dm device on top, not the
# case with today's fstab), on that one too, since f2fs checks the device it
# is mounted on. Kernel state only; the next boot starts read-write. Our own
# dd gets EPERM while it is set, so a retry unlocks first.
LOCKED=0
RO_DEVS=
lock_ud() {
    LOCKED=0
    command -v "$BLOCKDEV" > /dev/null 2>&1 || { msg "lock: no $BLOCKDEV, userdata stays writable"; return 1; }
    for d in $RO_DEVS; do
        out=$("$BLOCKDEV" --setro "$d" 2>&1)
        ro=$("$BLOCKDEV" --getro "$d" 2> /dev/null)
        [ "$ro" = 1 ] || { msg "lock: blockdev --setro $d failed (${out:-getro $ro}), userdata stays writable"; return 1; }
    done
    LOCKED=1
    msg "locked: set read-only (BLKROSET) $RO_DEVS: f2fs can't write a superblock or checkpoint any more"
}
unlock_ud() {
    for d in $RO_DEVS; do "$BLOCKDEV" --setrw "$d" > /dev/null 2>&1; done
    LOCKED=0
}
# Diagnostics for p1223k-1 (see the top). cache_state: what the block layer
# thinks of the disk's cache ("write back" means fsync sends a flush).
cache_state() {
    d=$(readlink -f "$UD" 2> /dev/null); d=${d##*/}
    q=$(readlink -f "/sys/class/block/$d/.." 2> /dev/null)/queue
    msg "disk of $d: write_cache=$(cat "$q/write_cache" 2> /dev/null) fua=$(cat "$q/fua" 2> /dev/null)"
}
# late_marker: one 4 KiB block at MARK_BLOCK (65 MiB), written and fsynced
# after the final check, right before the reboot. Unlocks userdata for that
# one dd and locks it again.
MARK_BLOCK=${DOHA_RETURN_MARK_BLOCK-16640}   # empty: no marker (host selftest)
late_marker() {
    [ -n "$MARK_BLOCK" ] || return 0
    [ "$LOCKED" = 1 ] && relock=1 || relock=0
    [ "$relock" = 1 ] && unlock_ud
    mark="DOHA_RETURN_LATE_MARKER $REASON uptime $(cut -d' ' -f1 /proc/uptime 2> /dev/null)"
    if printf '%s\n' "$mark" | dd of="$UD" bs=4096 seek=$MARK_BLOCK count=1 conv=sync,notrunc,fsync 2> /dev/null; then
        msg "late marker written at block $MARK_BLOCK: $mark"
    else
        msg "late marker: write at block $MARK_BLOCK failed"
    fi
    [ "$relock" = 1 ] && lock_ud
}
# --- misc BCB (#232 option A, see the top) ---------------------------------
MISC=${DOHA_RETURN_MISC:-/dev/block/by-name/misc}
MISC2=${DOHA_RETURN_MISC2:-/dev/block/bootdevice/by-name/misc}
MISC_SIZE=${DOHA_RETURN_MISC_SIZE:-1048576}   # doha's misc (GPT backup 2026-11-10)
SYSBLOCK=${DOHA_RETURN_SYSBLOCK:-/sys/class/block}
BCBF=${DOHA_RETURN_BCBF:-/dev/doha_bcb.new}
BCBO=${DOHA_RETURN_BCBO:-/dev/doha_bcb.old}
BCBR=${DOHA_RETURN_BCBR:-/dev/doha_bcb.read}
BCBW=${DOHA_RETURN_BCBW:-/dev/doha_bcb.full}
# the 832 bytes: command[32], status[32], recovery[768] (bootloader_message.h)
bcb_build() {
    r=$(printf '%s' "$REASON" | tr -c 'A-Za-z0-9_.,-' _ | head -c 64)
    { printf 'boot-recovery'; head -c 19 /dev/zero; head -c 32 /dev/zero
      printf 'recovery\n--wipe_data\n--reason=%s\n' "$r"
      head -c $(( 768 - 31 - ${#r} )) /dev/zero; } > "$BCBF"
    [ "$(wc -c < "$BCBF")" = 832 ]
}
# misc_ok: the by-name link is a block device of the right size whose sysfs
# PARTNAME is misc (a wrong link must never get the BCB)
misc_ok() {
    [ $BLK "$MISC" ] || MISC=$MISC2
    [ $BLK "$MISC" ] || { msg "bcb: no misc block device ($MISC), refusing"; return 1; }
    sz=$("$BLOCKDEV" --getsize64 "$MISC" 2> /dev/null)
    [ "$sz" = "$MISC_SIZE" ] || { msg "bcb: $MISC is ${sz:-?} bytes, not $MISC_SIZE, refusing"; return 1; }
    d=$(readlink -f "$MISC" 2> /dev/null); d=${d##*/}
    pn=$(grep '^PARTNAME=' "$SYSBLOCK/$d/uevent" 2> /dev/null | cut -d= -f2)
    [ "$pn" = misc ] || { msg "bcb: $MISC ($d) has PARTNAME '${pn}', not misc, refusing"; return 1; }
}
hx() { od -v -An -tx1 | tr -d ' \n'; }
# misc_read FILE: the first 2 KiB (the whole bootloader_message) as the disk
# has them, not the page cache: drop the page cache, then read buffered. A
# failed drop_caches write is a failed read (a stale page must not pass as
# the disk's content). No O_DIRECT: on the phone (p1223o) iflag=direct
# failed on every call. toybox dd does buflen = xmalloc(ibs+obs*!bs)
# (toys/posix/dd.c:190) and opens with O_DIRECT (dd.c:200) without aligning
# the buffer, and the misc block device wants a sector-aligned one, so the
# read gets EINVAL whatever bs is.
misc_read() {
    sync
    echo 3 > "$DROPC" 2> /dev/null || { msg "bcb: drop_caches failed, cannot read $MISC uncached"; return 1; }
    dd if="$MISC" of="$1" bs=2048 count=1 2> /dev/null && [ "$(wc -c < "$1")" = 2048 ]
}
# write_bcb returns 0 = BCB written and read back, 1 = nothing left behind
# (fall back to the wipe), 2 = misc could not be put back (stop, no more writes)
write_bcb() {
    misc_ok || return 1
    misc_read "$BCBO" || { msg "bcb: cannot read $MISC, refusing"; return 1; }
    # keep the old bytes: kmsg (pstore) and /metadata
    od -A x -t x1 "$BCBO" 2> /dev/null | while read -r l; do msg "bcb: misc before: $l"; done
    mkdir -p "$KEEP_DIR" 2> /dev/null && cp "$BCBO" "$KEEP_DIR/misc-before.bin" 2> /dev/null &&
        msg "bcb: old 2 KiB of misc kept in $KEEP_DIR/misc-before.bin" ||
        msg "bcb: could not keep the old misc in $KEEP_DIR (kmsg has it)"
    bcb_build || { msg "bcb: building the message failed, refusing"; return 1; }
    # one sector-aligned 2048-byte write: the new 832 bytes plus the old
    # bytes 832-2047 (stage, reserved), which are rewritten unchanged
    { cat "$BCBF"; tail -c 1216 "$BCBO"; } > "$BCBW" 2> /dev/null &&
        [ "$(wc -c < "$BCBW")" = 2048 ] || { msg "bcb: building the 2 KiB block failed, refusing"; return 1; }
    if ! out=$(dd if="$BCBW" of="$MISC" bs=2048 count=1 conv=notrunc,fsync 2>&1); then
        msg "bcb: write to $MISC failed: $out"
        misc_restore || return 2; return 1
    fi
    if ! misc_read "$BCBR"; then
        msg "bcb: read-back of $MISC failed"; misc_restore || return 2; return 1
    fi
    # bytes 0-831 as written, 832-2047 (stage, reserved) as before
    if [ "$(head -c 832 "$BCBR" | hx)" != "$(hx < "$BCBF")" ] ||
       [ "$(tail -c 1216 "$BCBR" | hx)" != "$(tail -c 1216 "$BCBO" | hx)" ]; then
        msg "bcb: read-back of $MISC differs from what was written"; misc_restore || return 2; return 1
    fi
    msg "bcb: wrote boot-recovery / recovery --wipe_data --reason to $MISC (bytes 0-831), read back ok"
}
# misc_restore: put the old 2 KiB back (one aligned write) and read them back,
# so no half BCB stays behind. Fails loudly if it can't be verified.
misc_restore() {
    if dd if="$BCBO" of="$MISC" bs=2048 count=1 conv=notrunc,fsync 2> /dev/null &&
       misc_read "$BCBR" && [ "$(hx < "$BCBR")" = "$(hx < "$BCBO")" ]; then
        msg "bcb: old 2 KiB of $MISC written back, read back ok"
        return 0
    fi
    msg "MISC RESTORE FAILED, misc may hold a partial BCB"
    return 1
}
MODE=bcb
[ "$TOBL" = 1 ] && MODE=tobootloader
[ "$NOBCB" = 1 ] && MODE=wipe
[ "$MODE" = bcb ] && [ "$(getprop debug.doha.return_mode)" = wipe ] && MODE=wipe

# Only ever wipe from a mainline test boot on slot B: LineageOS (slot A)
# must never run this, it would lose its /data.
if [ "$(getprop ro.boot.slot_suffix)" != _b ]; then
    msg "not on slot _b, refusing to wipe or reboot"
    exit 1
fi
# Real slot B (#252, backlog 956, SLOT-SWITCH-252.md 8.9). Recovery and the
# BCB follow the ACTIVE slot: Qualcomm's reference abl loads boot<suffix> of
# FindBootableSlot() for a recovery boot (doha has no recovery partition), so
# with B active "reboot,recovery" starts mainline's own recovery (since #1080),
# which would obey the BCB and wipe mainline's /data. So the BCB is only
# written with A active. The read-only "doha_slot.sh --active" decides
# (bounded, output through a file so a hung child can't hold a pipe open).
# "a" (every RAM boot over LineageOS): BCB, reboot,recovery. Unknown, a missing
# helper, an error or a timeout: no BCB and no wipe, stop in the bootloader
# (SLOTUNK=1 below). Not a plain reboot: with A active LineageOS would hang on
# mainline's /data and need the power key; from fastboot the PC can go on in
# both cases. "b" runs "a --auto" (writes the GPT only with the
# owner's marker): 0 switched, carry on; 5 or a timeout = the write was tried
# and is unchecked: stop in the bootloader with no further write (as a failed
# misc restore does) so no OS boots over a GPT the owner has to look at; any
# other refusal (no marker, guards) = B stays active, so no BCB (it would
# wipe mainline's /data, or LineageOS's on some later recovery boot), plain
# reboot into B instead (SLOTB=1 below):
# abl's tries remain the way back to A.
SLOTH=${DOHA_RETURN_SLOT:-/vendor/bin/doha_slot.sh}
SLOTO=${DOHA_RETURN_SLOTOUT:-/dev/doha_ret.slot}
SLOTT1=${DOHA_RETURN_SLOT_T1:-20}
SLOTT2=${DOHA_RETURN_SLOT_T2:-120}
SLOTF=${DOHA_RETURN_SLOTFAIL:-/metadata/doha/slot_switch_failed}
SLOTB=0 SLOTSTOP=0 SLOTUNK=1 # unknown until --active says a or b
# the wake lock first, as before (master took it right after the slot-suffix
# check): the query below can take up to SLOTT1+SLOTT2 seconds
echo doha_return > "$WAKEF" 2> /dev/null
if [ -e "$SLOTF" ]; then
    # an earlier "a --auto" tried the write and its check failed: the GPT state
    # is unknown and only the owner restores it (doha_slot.sh keeps the dumps);
    # no query, no BCB, no wipe: bootloader, as for rc 5 below
    SLOTSTOP=1; msg "slot: $SLOTF exists (an earlier switch failed its check): bootloader, no query, no further write"
elif [ -f "$SLOTH" ] && command -v timeout > /dev/null 2>&1; then
    rm -f "$SLOTO" 2> /dev/null
    timeout -k 5 "$SLOTT1" sh "$SLOTH" --active > "$SLOTO" 2> /dev/null; arc=$?
    act=$(head -n 1 "$SLOTO" 2> /dev/null)
    if [ "$arc" = 0 ] && [ "$act" = b ]; then
        SLOTUNK=0
        timeout -k 5 "$SLOTT2" sh "$SLOTH" a --auto > /dev/null 2>&1; src=$?
        case "$src" in
        0) msg "slot: GPT had B active, slot A made active" ;;
        3|4|1) SLOTB=1; msg "slot: GPT has B active and the switch was refused (rc $src): no BCB, plain reboot into B" ;;
        *) SLOTSTOP=1; msg "slot: switch to A failed or timed out (rc $src), GPT state unknown: bootloader, no further write" ;;
        esac
    elif [ "$arc" = 0 ] && [ "$act" = a ]; then
        SLOTUNK=0; msg "slot: A is active, no switch"
    else
        msg "slot: active slot unknown ('${act:-?}', rc $arc)"
    fi
else
    msg "slot: active slot unknown (no $SLOTH or no timeout command)"
fi
UD=${DOHA_RETURN_UD:-/dev/block/by-name/userdata}
[ $BLK "$UD" ] || UD=${DOHA_RETURN_UD2:-/dev/block/bootdevice/by-name/userdata}
cache_state
# Keep the test logs in /metadata first (bounded, 5 s at most, never fatal).
if command -v timeout > /dev/null 2>&1; then
    DOHA_RETURN_KEEP_RUN=1 timeout 5 sh "$0" > /dev/null 2>&1 ||
        msg "keep logs: failed or timed out (rc $?), going on with the wipe"
else
    # No timeout(1): an unbounded copy could stall the wipe on a hung
    # /metadata, so skip it (review of PR 623).
    msg "keep logs: no timeout command, skipped"
fi
sync
msg "mode $MODE, reason $REASON"
if [ "$SLOTSTOP" = 1 ]; then
    msg "reason $REASON: slot switch unchecked, rebooting to the bootloader without any further write"
    setprop sys.powerctl reboot,bootloader
    exit 0
fi
if [ "$MODE" = bcb ] && [ "$SLOTB" = 1 ]; then
    msg "reason $REASON: B still active, plain reboot (no BCB, no wipe)"
    setprop sys.powerctl "reboot,$REASON-slotb"
    exit 0
fi
if [ "$MODE" = bcb ] && [ "$SLOTUNK" = 1 ]; then
    msg "reason $REASON: active slot unknown, rebooting to the bootloader (no BCB, no wipe)"
    setprop sys.powerctl reboot,bootloader
    exit 0
fi
if [ "$MODE" = bcb ]; then
    write_bcb; rc=$?
    if [ "$rc" = 0 ]; then
        msg "reason $REASON: rebooting to recovery, which formats /data from the BCB"
        setprop sys.powerctl reboot,recovery
        exit 0
    elif [ "$rc" = 2 ]; then
        # misc may hold a partial BCB and can't be fixed from here: no more
        # writes (no wipe), stop where fastboot is visible. Clear it by hand
        # (ANDROID-USERSPACE.md "Return through recovery").
        msg "reason $REASON: misc restore failed, rebooting to the bootloader without any further write"
        setprop sys.powerctl reboot,bootloader
        exit 0
    fi
    # no BCB: the old wipe, then the bootloader (a plain reboot would hang
    # LineageOS over the superblocks the 7.4 kernel writes back)
    msg "bcb: not written, falling back to the wipe and the bootloader"
    REASON="$REASON-nobcb"
    TOBL=1
fi
if [ $BLK "$UD" ]; then
    # p1221w (2026-12-18): LineageOS once hung on its boot animation after
    # a return, with no "wiped" line kept. The wipe writes under a mounted
    # f2fs that is still being written to; f2fs can rewrite its superblock
    # (checkpoint, unmount) after the zeroes, and a surviving superblock
    # means mainline's /data is mounted again. So stop zygote (the framework), try
    # to unmount /data first (best effort: the dd runs either way; since
    # p1223f-1 a busy /data is shut down instead), and check afterwards
    # that the superblock is gone.
    # Devices to lock after the wipe: userdata, and the source of the
    # /data mount if that is another block device (read before umount).
    RO_DEVS=$UD
    src=$(grep ' /data ' "$MOUNTS" 2> /dev/null | tail -n 1 | cut -d' ' -f1)
    if [ -n "$src" ] && [ $BLK "$src" ] &&
            [ "$(readlink -f "$src")" != "$(readlink -f "$UD")" ]; then
        RO_DEVS="$UD $src"
    fi
    stop zygote 2> /dev/null
    sync
    UMOUNTED=0
    if umount /data 2> /dev/null; then
        msg "unmounted /data"
        SHUT=1
        UMOUNTED=1
    else
        # Busy as a rule (apps, vold's bind mounts, the test's logger
        # under /data/local/tmp): shut f2fs down instead (see the top).
        for io in ${DOHA_RETURN_F2FS_IO:-/product/bin/f2fs_io /system/bin/f2fs_io /vendor/bin/f2fs_io}; do
            [ -x "$io" ] && break
        done
        if [ ! -x "$io" ]; then
            msg "umount /data failed, no f2fs_io to shut it down, wiping under the live filesystem"
        elif out=$("$io" shutdown 2 /data 2>&1); then
            msg "umount /data failed, shut /data down (f2fs nosync) instead"
            SHUT=1
            # The shutdown records its stop reason in the superblock from
            # a workqueue (f2fs_handle_critical_error -> schedule_work ->
            # f2fs_record_stop_reason -> f2fs_commit_super, kernel 7.4),
            # through the block device's page cache, so it can land after
            # the wipe and put a valid superblock back over zeroed
            # checkpoints: p1223g-1's state ("shutdown(1)", "Can't find
            # valid checkpoint", EUCLEAN, no format). Give that write time
            # to finish before wiping, so it usually lands under the zeroes.
            # Not a guarantee: sleep and sync don't flush a workqueue, and
            # in p1223j-1 it landed during the reboot (see the top); the
            # read-only lock after the wipe is what stops it. The shutdown
            # stays: without it a live f2fs keeps writing and init's sync
            # can hang over the wipe (p1223f-1, see the top).
            sleep 1
            sync
        else
            msg "umount /data failed, f2fs shutdown failed too ($out), wiping under the live filesystem"
        fi
    fi
    WIPED=1
    if err=$(wipe); then
        # lock at once, then let a superblock write that was already past
        # f2fs's read-only check finish, so the readback sees it
        lock_ud
        sleep 1
        msg "first wipe: ok ${err:-no output}"
        msg "wiped the first 64 MiB of $UD (blocks 2-$(( WIPE_BLOCKS - 1 )) first, superblocks 0-1 last)"
        left=$(leftover)
        msg "verify: non-zero bytes left in blocks 0-1, 2-$(( WIPE_BLOCKS - 1 )): $left"
        if [ "$left" = unreadable ] && [ "$SHUT" != 1 ]; then
            # Only O_DIRECT is safe with /data live, and that read fails
            # (p1223b); a failed read is not a failed wipe.
            msg "wipe not verified (direct read failed:$(cat "$WHYF" 2> /dev/null))"
        elif [ "$left" != "0 0" ]; then
            msg "WIPE MISMATCH: userdata still has data after the wipe ($left), wiping again"
            unlock_ud
            err=$(wipe)
            lock_ud
            sleep 1
            left=$(leftover)
            msg "verify after retry: non-zero bytes left in blocks 0-1, 2-$(( WIPE_BLOCKS - 1 )): $left"
            if [ "$left" != "0 0" ]; then
                msg "WIPE MISMATCH: wipe did not stick ($left left)$(cat "$WHYF" 2> /dev/null) $err"
                REASON="$REASON-nowipe"
            fi
        fi
    else
        msg "wipe of $UD failed: $err"
        REASON="$REASON-nowipe"
    fi
else
    msg "no userdata block device, not wiping"
    REASON="$REASON-nowipe"
fi
if [ "$WIPED" = 1 ] && [ "$SHUT" = 1 ] && [ "$UMOUNTED" != 1 ] && [ "$LOCKED" != 1 ]; then
    case "$REASON" in
        *-nowipe) ;;
        *)  # Shut down but not locked: the shutdown's superblock write can
            # still land at any time (p1223j-1: during the reboot). Zero
            # the superblocks once more and reset at once, so nothing gets
            # the reboot's time to write them back.
            msg "not locked: zeroing blocks 0-1 again and resetting through sysrq instead of reboot,$REASON"
            dd if=/dev/zero of="$UD" bs=4096 count=2 conv=fsync 2> /dev/null
            echo 1 > "$SYSRQ_EN" 2> /dev/null
            echo b > "$SYSRQ_TRIG"
            sleep 5 ;;
    esac
fi
if [ "$WIPED" = 1 ] && [ "$SHUT" != 1 ]; then
    # /data is live over a wiped device: a sync() now (the script's or
    # init's) may hang for good (p1223f-1). Everything else was synced
    # before the wipe, so reset at once; pstore keeps this log, as after
    # the timer's own sysrq reset (#231). The lock (if it worked) keeps a
    # live f2fs from writing a superblock or checkpoint until then.
    msg "/data not shut down, resetting through sysrq instead of reboot,$REASON"
    echo 1 > "$SYSRQ_EN" 2> /dev/null
    echo b > "$SYSRQ_TRIG"
    sleep 5
fi
sync
# Check once more after the final sync: an f2fs checkpoint written between the
# wipe and here would bring the old superblock back. (A write during the
# reboot's own unmount can't be seen from here; with the lock there is none:
# p1223j-1's superblocks came back after this check.)
case "$REASON" in
    *-nowipe) ;;
    *) if [ $BLK "${UD:-}" ]; then
           left=$(leftover)
           if [ "$left" != "0 0" ]; then
               msg "userdata changed again after the wipe ($left), rebooting anyway"
               REASON="$REASON-nowipe"
           fi
       fi ;;
esac
case "$REASON" in
    *-nowipe) ;;
    *) [ "$WIPED" = 1 ] && late_marker ;;
esac
# A wipe that could not be verified (-nowipe): LineageOS would stick on its
# boot animation over the half-wiped userdata and not enumerate on USB, so
# stop in the bootloader, where fastboot is visible and the host can run
# "fastboot erase userdata". The reason stays in the kmsg line above and the
# reboot reason is only dropped (reboot,bootloader has none). The active slot
# is not touched here (nothing in this script ever sets it; slot A stays the
# one the bootloader boots after "fastboot reboot").
case "$REASON" in
    *-nowipe)
        msg "reason $REASON: rebooting to the bootloader for fastboot erase userdata"
        setprop sys.powerctl reboot,bootloader
        exit 0 ;;
esac
if [ "$TOBL" = 1 ]; then
    msg "reason $REASON: -tobootloader, rebooting to the bootloader after the wipe, lock and marker"
    setprop sys.powerctl reboot,bootloader
    exit 0
fi
setprop sys.powerctl "reboot,$REASON"
