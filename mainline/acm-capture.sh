#!/bin/bash
# Wait for the mainline test init's ACM port and copy it to $1 for $2 s
# (default 150). The host user isn't in dialout, so the port is read
# through Docker (docs/mainline/BOOT6.md). Start it before fastboot boot.
out=$1; secs=${2:-150}
acm=${DOHA_ACM:-/dev/ttyACM0}
wait=${DOHA_ACM_WAIT:-120}   # only the selftest changes it
for i in $(seq 1 "$wait"); do [ -e "$acm" ] && break; sleep 1; done
[ -e "$acm" ] || { echo "no $acm after $wait s" > "$out"; exit 1; }
timeout "$secs" docker run --rm --device "$acm" debian:stable-slim \
	sh -c 'stty -F "$1" raw -echo 2>/dev/null; cat "$1"' sh "$acm" > "$out" 2>&1
echo "capture ended ($(wc -l < "$out") lines)" >&2
