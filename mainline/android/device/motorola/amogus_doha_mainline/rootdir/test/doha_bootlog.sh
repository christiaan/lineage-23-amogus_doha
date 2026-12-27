#!/system/bin/sh
# Once per boot (doha-test.rc, service doha_bootlog): keep the previous boot's
# log and say in a notification when and why the phone started (#87 line 8,
# #998). Dropbox keeps only the tail of the console (SYSTEM_LAST_KMSG).
# Runs as uid shell, group log: as root "cmd notification post" returns 0 but
# posts nothing, and pstore is readable through the log group.

PSTORE=${PSTORE:-/sys/fs/pstore}
LOGS=${LOGS:-/data/local/tmp/bootlogs}
UPTIME=${UPTIME:-/proc/uptime}
KEEP=10
TAG=doha_boot

# sys.boot_completed=1 is set again when system_server restarts.
[ "$(getprop debug.doha.bootlog_done)" = 1 ] && exit 0
setprop debug.doha.bootlog_done 1
# bootstat rewrites the reason at boot_completed too (reboot,ota after an update).
sleep 5

reason=$(getprop sys.boot.reason)
[ -n "$reason" ] || reason=unknown
console=$PSTORE/console-ramoops-0

# A panic wins over the reason. A bare "reboot" or an unknown reason is normal
# only if the previous kernel got as far as its own restart line: a hang that
# ends in a reset leaves neither.
self=1
if grep -aq 'Kernel panic - not syncing' "$console" 2>/dev/null; then
	why="kernel panic, $reason"
# init's own fatal reboot (BoardConfig.mk, reboot_target) restarts cleanly, so
# match the restart line; the bare word is in every logged command line.
elif grep -aqE "Restarting system with command '.*doha-init-fatal" "$console" 2>/dev/null; then
	why="init crashed, $reason"
else
	why=$reason
	case $reason in
	kernel_panic*|watchdog*|*hardware_reset*|*failed*|*fail,*|*-fail|*crash*|*rescueparty*) ;;
	shutdown,thermal*|shutdown,battery*|reboot,thermal*) ;;
	reboot,?*|shutdown*|bootloader*|recovery*|cold,?*) self=0 ;;
	*) grep -aqE 'reboot: (Restarting system|Power down)' "$console" 2>/dev/null && self=0 ;;
	esac
fi

# Start time = now - uptime. A time before the build date means the clock has
# not been set (doha_rtc.sh or the network does that).
now=$(date +%s)
read -r up _ < "$UPTIME"
start=$((now - ${up%.*}))
built=$(getprop ro.build.date.utc)
if [ "$now" -gt "${built:-0}" ]; then
	when=$(date -d "@$start" '+%d %b %H:%M')
else
	when="at an unknown time (clock not set)"
fi

saved=
for f in "$console" "$PSTORE"/dmesg-ramoops-*; do
	[ -r "$f" ] || continue
	if [ -z "$saved" ]; then
		name=$(echo "$reason" | tr -c 'A-Za-z0-9,._\n-' _)
		saved=$LOGS/$(date -d "@$start" +%Y%m%d-%H%M%S)-$name
		mkdir -p "$saved" || break
	fi
	cp "$f" "$saved/"
done

# Keep the new directory (whatever its date) and the newest others by name.
if [ -n "$saved" ]; then
	others=
	n=0
	for d in "$LOGS"/[0-9]*-*; do
		[ -d "$d" ] && [ "$d" != "$saved" ] || continue
		others="$others $d"
		n=$((n + 1))
	done
	for d in $others; do
		[ "$n" -ge "$KEEP" ] || break
		rm -rf "$d"
		n=$((n - 1))
	done
fi

if [ "$self" = 1 ]; then
	title="Phone restarted by itself"
else
	title="Phone started"
fi
text="Started $when. Reason: $why."
[ -n "$saved" ] && text="$text Log: $saved"

# The exit code says nothing about whether it was posted: look in the list.
i=0
while [ "$i" -lt 30 ]; do
	cmd notification post -t "$title" "$TAG" "$text" >/dev/null 2>&1
	sleep 2
	cmd notification list 2>/dev/null | grep -qF "|$TAG|" && exit 0
	i=$((i + 1))
done
log -t doha_bootlog "notification not posted: $title: $text"
exit 1
