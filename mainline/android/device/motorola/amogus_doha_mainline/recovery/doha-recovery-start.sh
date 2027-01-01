#!/system/bin/sh
# Runs once per start of recovery, before recovery itself
# (init.recovery.doha.rc, doha_android#1080). Selftest:
# mainline/android/tests/doha-recovery-start-selftest.sh.
#
# 1. The modem's calibration and EFS read-only, as doha-modem.rc does in
#    Android: AOSP's policy lets recovery, fastbootd and a sideloaded zip write
#    every partition. A guard against accidents: root can undo it.
# 2. A recovery that never gets to its menu must not lock the phone out of
#    Android. The bootloader starts recovery for as long as the bootloader
#    message (BCB, first 2 KiB of misc) asks for it, and recovery clears that
#    only when its menu is up or its job is done. So count the starts of one
#    request in the BCB's last reserved byte, as a digit. After 3 starts that
#    left the request in place (hang, panic, watchdog reset, init restarting the
#    phone), the 4th clears the BCB and starts Android.
#    Nothing resets the count here: recovery's own clearing zeroes all 2 KiB,
#    and a new request from Android is written over a zeroed struct. Recovery
#    keeps the byte when it writes a request back.
#    This runs before recovery, so never during a wipe; a wipe that was cut off
#    is repeated by the next start, up to the limit.
BY=${DOHA_RSTART_BYNAME:-/dev/block/by-name}
KMSG=${DOHA_RSTART_KMSG:-/dev/kmsg}
MISC=$BY/misc
MAX=3
msg() { echo "doha-recovery-start: $*" > "$KMSG"; }

for p in persist modemst1 modemst2 fsc fsg_a fsg_b; do
    blockdev --setro "$BY/$p" 2> /dev/null
    [ "$(blockdev --getro "$BY/$p" 2> /dev/null)" = 1 ] || msg "$p is NOT read-only"
done

count() { dd if="$MISC" bs=1 skip=2047 count=1 2> /dev/null | tr -d '\0'; }

cmd=$(dd if="$MISC" bs=32 count=1 2> /dev/null | tr -d '\0')
case $cmd in
    boot-*) ;;
    *) exit 0 ;; # started by hand (bootloader menu) or by a RAM test
esac
n=$(count)
case $n in [0-9]) ;; *) n=0 ;; esac
if [ "$n" -ge $MAX ]; then
    msg "'$cmd' was started $n times and never finished: clearing it, starting Android"
    dd if=/dev/zero of="$MISC" bs=2048 count=1 conv=notrunc,fsync 2> /dev/null
    # Only if it is gone: with the request still there the restart would loop.
    if [ "$(dd if="$MISC" bs=2048 count=1 2> /dev/null | wc -c)" = 2048 ] &&
        [ "$(dd if="$MISC" bs=2048 count=1 2> /dev/null | tr -d '\0' | wc -c)" = 0 ]; then
        setprop sys.powerctl reboot,doha-recovery-gave-up
        sleep 15 # init waits for this script, so recovery doesn't start now
    else
        msg "could not clear it, going on to recovery"
    fi
    exit 0
fi
n=$((n + 1))
printf %s $n | dd of="$MISC" bs=1 seek=2047 conv=notrunc,fsync 2> /dev/null
[ "$(count)" = $n ] && msg "'$cmd', start $n of $MAX" || msg "'$cmd', could not count this start"
