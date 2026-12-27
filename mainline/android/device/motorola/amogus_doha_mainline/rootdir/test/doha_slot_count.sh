#!/system/bin/sh
# Slot B lease counter (doha_android#252, docs/mainline/SLOT-SWITCH-252.md
# 8.2-8.5; backlog 956). Started on late-fs of a test build (doha-test.rc): the
# earliest stage where both things it needs exist. init queues
# wait_for_coldboot_done after early-init (system/core/init/init.cpp:1239-1243),
# so /dev/block/mmcblk0 (the GPT "--active" reads) may still be missing at
# early-init (first-stage init creates only the partitions it mounts); and
# "a --auto" calls bootctl, which needs servicemanager (init.rc:513, on init)
# and the qti boot HAL vendor.boot-qti (class early_hal, started by
# "class_start early_hal" on late-fs, init.rc:691). /metadata is mounted in
# first stage (fstab.doha first_stage_mount). It still waits, bounded, for
# both the disk and the HAL, and never writes when either is missing.
# DECIDED 2026-12-24 (orchestrator, option A of 8.8): nothing resets the file
# between leases; a stale count only makes the next lease shorter and that
# fails toward A. The owner can delete $F before `set_active b`.
#
# Counts one start in /metadata/doha/slotb_starts (temp file + rename), only
# when ro.boot.slot_suffix=_b AND the GPT says B is really active (a RAM boot
# with A active carries the _b cmdline too and must not count). Count above N
# (7), a corrupt or unwritable counter, or a battery under 25 % and not
# charging means "give up on B": doha_slot.sh a --auto, clear the counter,
# then setprop debug.doha.slot_giveup 1. doha-test.rc starts doha_return.sh
# (reason doha-slot-lease) from that property only once sys.boot_completed=1:
# this service runs from late-fs, where doha_return (misc BCB, keep logs,
# sys.powerctl) was never tested. With A active the BCB recovery is
# LineageOS's (ANDROID-USERSPACE.md "Return through recovery"). If B never
# completes its boot, the bring-up timer's doha_return (or any reboot) still
# finds A active.
# Without /metadata/doha/slot_switch_enabled (the owner's marker, created only
# after the first doha_slot.sh run was approved) it only logs "would switch":
# abl's own 7 tries stay the fallback, and nothing here writes the GPT.
# Never marks B successful itself (init.doha.rc's boot-time link lets vold do
# that on images without the timer; then this exits), never touches misc or
# the GPT itself, never switches to B. Healthy (adb, or debug.doha.healthy=1)
# after 120 s is logged only; the counter is not reset.
DIR=${DOHA_COUNT_DIR:-/metadata/doha}
F=$DIR/slotb_starts
KMSG=${DOHA_COUNT_KMSG:-/dev/kmsg}
SLOT=${DOHA_COUNT_SLOT:-/vendor/bin/doha_slot.sh}
BATT=${DOHA_COUNT_BATT:-/sys/class/power_supply/battery}
MOUNTS=${DOHA_COUNT_MOUNTS:-/proc/mounts}
DEV=${DOHA_COUNT_DEV:-/dev/block/mmcblk0}
OUT=${DOHA_COUNT_SLOTOUT:-/dev/doha_count.slot}
T1=${DOHA_COUNT_T1:-20}
T2=${DOHA_COUNT_T2:-120}
HAL=init.svc.vendor.boot-qti
WAITMAX=${DOHA_COUNT_WAITMAX:-20}
HEALTHY_AFTER=${DOHA_COUNT_HEALTHY_AFTER:-120}
N=7
msg() { echo "doha_slot_count: $*" > "$KMSG" 2> /dev/null; log -t doha_slot_count "$*" 2> /dev/null; }

[ "$(getprop ro.boot.slot_suffix)" = _b ] || exit 0
# init.doha.rc has vold mark B successful at each boot without the timer
# (#252, 10.6): abl then never counts B's starts, so there is no lease to
# count or end. Set at early-init, before this late-fs service starts.
case "$(getprop vendor.doha.slotb_mark)" in armed|linked|done)
    msg "slot B is marked successful at each boot (vendor.doha.slotb_mark): no lease, not counting"; exit 0;; esac
# both helper calls are bounded (a hung dd or bootctl must not hold the lease)
command -v timeout > /dev/null 2>&1 || { msg "no timeout command: not counting"; exit 0; }
w=0
while ! grep -q ' /metadata ' "$MOUNTS" 2> /dev/null; do
    [ $w -ge $WAITMAX ] && break
    sleep 1; w=$((w + 1))
done
w=0
while [ ! -e "$DEV" ]; do
    [ $w -ge $WAITMAX ] && { msg "$DEV missing after $WAITMAX s"; break; }
    sleep 1; w=$((w + 1))
done
mkdir -p "$DIR" 2> /dev/null

give_up() { # WHY
    msg "giving up on slot B: $1"
    if [ ! -e "$DIR/slot_switch_enabled" ]; then
        msg "switch not enabled ($DIR/slot_switch_enabled missing): would switch to A, doing nothing; abl's tries are the fallback"
        exit 0
    fi
    # bootctl waits for the boot HAL; started on late-fs like this service, so
    # this wait is short. Not running: nothing is written (abl's tries).
    w=0
    while [ "$(getprop $HAL)" != running ]; do
        [ $w -ge $WAITMAX ] && { msg "boot HAL not running ($HAL='$(getprop $HAL)') after $WAITMAX s: not switching, nothing written; abl's tries are the fallback"; exit 1; }
        sleep 1; w=$((w + 1))
    done
    timeout -k 5 "$T2" sh "$SLOT" a --auto > /dev/null 2>&1; src=$?
    case "$src" in
    0) ;;
    1|3|4) msg "slot switch refused (rc $src, nothing written): not wiping, not rebooting"; exit 1;;
    *) # 5, or killed by timeout: the write was tried and is unchecked.
       # doha_slot.sh's contract: do NOT reboot into an OS; stop in the
       # bootloader, nothing else written (its slot_switch_failed marker
       # and dumps stay for the owner)
       msg "slot switch failed or timed out (rc $src), GPT state unknown: rebooting to the bootloader, no further write"
       setprop sys.powerctl reboot,bootloader
       exit 1;;
    esac
    rm -f "$F" 2> /dev/null
    msg "slot A active: doha_return (doha-slot-lease) starts once the boot has completed"
    setprop debug.doha.slot_giveup 1
    exit 0
}

# read-only query, bounded; output through a file so a hung child can't hold
# a pipe open
rm -f "$OUT" 2> /dev/null
timeout -k 5 "$T1" sh "$SLOT" --active > "$OUT" 2> /dev/null; arc=$?
act=$(head -n 1 "$OUT" 2> /dev/null); rm -f "$OUT" 2> /dev/null
[ "$arc" = 0 ] && [ "$act" = b ] || { msg "GPT does not show B as active ('${act:-?}', rc $arc: RAM boot, unreadable or timed out): not counting"; exit 0; }

# low battery first: no tries are used in charger mode, so leave B early
cap=$(cat "$BATT/capacity" 2> /dev/null); st=$(cat "$BATT/status" 2> /dev/null)
case "$cap" in ''|*[!0-9]*) ;; *)
    if [ "$cap" -lt 25 ] && [ "$st" != Charging ] && [ "$st" != Full ]; then give_up "battery $cap % and $st"; fi;; esac

# read: missing file = 0; anything but 1-3 digits = corrupt = N+1 (give up)
if [ -e "$F" ]; then
    read -r c < "$F" 2> /dev/null
    case "$c" in ''|*[!0-9]*|????*) c=$((N + 1)); msg "counter corrupt, reading it as $c";; esac
    case "$c" in 0?*) c=$((N + 1));; esac
else c=0; fi
c=$((c + 1))
if { echo "$c" > "$F.tmp" && mv "$F.tmp" "$F" && sync; } 2> /dev/null; then
    msg "start $c/$N"
else
    give_up "can't write $F"
fi
[ "$c" -gt $N ] && give_up "start $c is above $N"

# healthy check, log only
sleep "$HEALTHY_AFTER"
if [ "$(getprop debug.doha.healthy)" = 1 ] || getprop sys.usb.state | grep -q adb; then
    msg "start $c/$N, healthy"
else msg "start $c/$N, not healthy after $HEALTHY_AFTER s"; fi
