#!/bin/sh
# Runs inside the run-p2p.sh container: wpa_supplicant with P2P, then
# wpa_cli -a p2p-action.sh so group events start DHCP. Env: IFACE, MODE, COUNTRY.
set -e
cat > /tmp/p2p.conf <<CONF
ctrl_interface=/var/run/wpa_supplicant
update_config=0
device_name=hostp2p
device_type=1-0050F204-1
config_methods=virtual_push_button push_button
country=${COUNTRY:-NL}
p2p_go_ht40=0
CONF
# the -dd log is bounded: appended (>>), emptied by the watcher below once over WPAS_LOG_MAX bytes
: > /tmp/wpas.log
wpa_supplicant -Dnl80211 -i "$IFACE" -c /tmp/p2p.conf -dd >> /tmp/wpas.log 2>&1 &
wpas=$!
# watcher: trims the log; when wpa_supplicant dies, ends this script (the container
# stops) instead of leaving wpa_cli -a reconnecting forever
me=$$
( while kill -0 "$wpas" 2>/dev/null; do
	[ "$(wc -c < /tmp/wpas.log)" -le "${WPAS_LOG_MAX:-5000000}" ] || : > /tmp/wpas.log
	sleep "${WPAS_WATCH_S:-5}"
done
echo "wpa_supplicant exited"; kill "$me" ) &
ok=
for _ in $(seq 1 20); do wpa_cli -i "$IFACE" ping 2>/dev/null | grep -q PONG && { ok=1; break; }; sleep 0.5; done
[ -n "$ok" ] || { echo "wpa_supplicant failed"; tail -20 /tmp/wpas.log; exit 1; }
echo "wpa_supplicant ready on $IFACE"
exec wpa_cli -i "$IFACE" -a /cfg/p2p-action.sh
