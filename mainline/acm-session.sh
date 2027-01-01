#!/bin/bash
# Two-way link to the session image's USB serial port (#237,
# initramfs/himax-session.c). Copies everything the phone sends to OUT and
# sends each line added to CMDS to the phone, for SECS seconds. The port may
# go away and come back (the suspend step switches USB off).
#
# Usage: acm-session.sh OUT CMDS SECS
#
# Only a port whose USB serial number says "doha-himax6" is opened, so another
# phone or image on this PC is left alone. As in acm-capture.sh the port is
# reached through Docker, because the user isn't in the dialout group.
set -u
out=$1 cmds=$2 secs=$3
glob=${DOHA_SESSION_GLOB:-/dev/serial/by-id/usb-*doha-himax6*}
inner='
glob=$1
port() { for p in $glob; do [ -e "$p" ] && { echo "$p"; return 0; }; done; return 1; }
tail -n +1 -f "$2" | while read -r l; do
	n=0
	while [ $n -lt 50 ]; do
		p=$(port) && printf "%s\n" "$l" 2>/dev/null > "$p" && break
		n=$((n + 1)); sleep 0.2
	done
done &
while :; do
	p=$(port) || { sleep 0.2; continue; }
	stty -F "$p" raw -echo 2>/dev/null
	cat "$p" 2>/dev/null
	sleep 0.2
done'
[ -e "$cmds" ] || : > "$cmds"
if [ -n "${DOHA_SESSION_LOCAL:-}" ]; then	# the selftest, on a pty
	exec timeout "$secs" sh -c "$inner" sh "$glob" "$cmds" > "$out" 2>&1
fi
name=doha-himax6-link-$$
trap 'docker kill "$name" > /dev/null 2>&1; exit 0' TERM INT
timeout "$secs" docker run --rm --init --name "$name" -v /dev:/dev \
	--device-cgroup-rule 'c 166:* rw' -v "$(readlink -f "$cmds")":/cmds:ro \
	debian:stable-slim sh -c "$inner" sh "$glob" /cmds > "$out" 2>&1 &
wait $!
docker kill "$name" > /dev/null 2>&1
exit 0
