#!/system/bin/sh
# Connect checks for the mainline product (doha_android#190), run on the
# phone as root: adb push wifi-connect-check.sh wifi-guard.sh /data/local/tmp/ &&
# adb shell sh /data/local/tmp/wifi-connect-check.sh
# Needs a saved network (entered on the phone by its owner) and, for the
# test-AP part, wifi-ap/run-ap.sh running on the host. Prints counts,
# timings and link rates only: no SSID, BSSID or MAC address.
# Exit: 0 all fine, 1 a step failed, 3 INCONCLUSIVE (also a hung cmd wifi call) or
# REFUSED (adb over TCP), 4 Wi-Fi NOT RESTORED.
# Wi-Fi, SoftAP, stay-on and the saved test network go back to their state at
# the start on any exit or signal (wifi-guard.sh, doha_android#87 review 809a).
# test -r first: under sh/dash a failing `.` of a missing file ends the shell
# before any `||` runs, so the message would never print
[ -r "$(dirname "$0")/wifi-guard.sh" ] || { echo "INCONCLUSIVE: wifi-guard.sh not found next to the script: not starting"; exit 3; }
. "$(dirname "$0")/wifi-guard.sh"
doha_int_default "$@"
RC=0
# 1 (failed) outranks 3 (inconclusive). A FAIL recorded after a cmd wifi call hung (doha_wc) is
# counted as 3: it can be the hang's own consequence (e.g. "not connected" because connect-network
# never ran). A FAIL recorded before the first hang stays 1.
bad() { r=$1; [ "$r" = 1 ] && doha_wc_hung && r=3; [ $RC = 1 ] || RC=$r; }
mask() { sed -E 's/([0-9a-f]{2}:){5}[0-9a-f]{2}/<mac>/g; s/"[^"]*"/<ssid>/g'; }
waitconn() { i=0; until doha_wc status | grep -q "^Wifi is connected"; do i=$((i+1)); [ $i -gt 60 ] && { echo "not connected after 120 s"; return 1; }; sleep 2; done; echo "connected after ~$((i*2)) s"; }
# a failed waitconn is a verdict, never silent: FAIL, and no timing or link claim follows it
conn() { waitconn && linkinfo || { echo "FAIL: $1: no connection"; bad 1; return 1; }; }
linkinfo() { iw dev wlan0 link | grep -E "freq|rx bitrate|tx bitrate" | tr -s '\t ' ' '; }
T=${DOHA_WIFI_T:-/data/local/tmp/doha-wifi-connect}   # private (0700), gone at any exit
doha_early_trap   # also when the arm fails
rm -rf "$T"; mkdir -p "$T"; chmod 0700 "$T"
doha_refuse_tcp || exit 3
WG_CLEANUP='rm -rf "$T"'; WG_NETS=doha190test; WG_TOUCH_STAY=1
doha_wifi_arm $WG_NETS || exit 3
svc power stayon true; input keyevent KEYCODE_WAKEUP
# fresh baseline for the kernel log: a marker, counted from there on
MARK="doha190 run $$ $(cut -d' ' -f1 /proc/uptime)"; echo "$MARK" >> ${DOHA_KMSG:-/dev/kmsg}
echo "== own network after boot"; conn "own network" || echo "INCONCLUSIVE: no own network to compare with"
# the image prints ni{WIFI CONNECTED ...}; older text was ni{[type: WIFI] ...}
wl=$(dumpsys connectivity | grep -E "NetworkAgentInfo.*(ni\{WIFI|type: WIFI)" | head -1)
if [ -z "$wl" ]; then echo "NO Wi-Fi network in dumpsys connectivity"; bad 1
elif echo "$wl" | grep -q "VALIDATED"; then echo VALIDATED
else echo "NOT VALIDATED"; bad 1; fi
for c in 1 2 3; do
  echo "== off/on cycle $c"; doha_wc set-wifi-enabled disabled; sleep 3; doha_wc set-wifi-enabled enabled; conn "cycle $c"
done
echo "== desktop test AP (open, 2437 MHz HT20)"
doha_wc connect-network doha190test open 2>&1 >/dev/null; i=0
until ip -4 addr show wlan0 | grep -q "192.168.190"; do i=$((i+1)); [ $i -gt 30 ] && break; sleep 2; done
if [ $i -gt 30 ]; then echo "FAIL: no 192.168.190.x address after 60 s"; bad 1
else linkinfo; ping -I wlan0 -c 5 -q 192.168.190.1 | tail -2 | head -1; fi
id=$(doha_wc list-networks | grep doha190test | awk '{print $1}'); [ -n "$id" ] && doha_wc forget-network $id
echo "== back to own network"
if conn "back to own network"; then
  echo "== softAP"; doha_wc set-wifi-enabled disabled; sleep 3
  n=$(doha_wc start-softap doha190s open -b 2 2>&1 | grep -c "enabled successfully"); echo "$n"
  [ "$n" = 1 ] || { echo "FAIL: softAP did not report enabled"; bad 1; }
  sleep 8
  iw dev | grep -E "type AP" | tr -s '\t ' ' '; doha_wc stop-softap | tail -1
  doha_wc set-wifi-enabled enabled; conn "after softAP"
else
  echo "INCONCLUSIVE: softAP part skipped (own network not back, so Wi-Fi is not switched off again)"; bad 3
fi
echo "== kernel log (since this run's marker)"
if dmesg > $T/dmesg 2>/dev/null && grep -qF "$MARK" $T/dmesg; then
  D=$(awk -v m="$MARK" 'f { print } index($0, m) { f = 1 }' $T/dmesg)
  echo "vdev-start-response status errors: $(echo "$D" | grep -c "vdev-start-response reports status error")"
  echo "$D" | grep -E "ath10k" | grep -i -E "warn|fail|crash|error" | grep -v "chan info" | mask | cut -c1-140 | tail -5
  w=$(echo "$D" | grep -c "WARNING:"); echo "WARNING: lines: $w"; [ "$w" = 0 ] || bad 1
else
  echo "INCONCLUSIVE: dmesg unreadable (or this run's marker not in it): no kernel counts"; bad 3
fi
# a hung cmd wifi call (doha_wc) makes the run INCONCLUSIVE (rc 3) unless a FAIL (rc 1) was
# recorded before the hang (see bad()): precedence 4 > 1 > 3 > 0; rc 4 comes from the guard's exit trap
if doha_wc_hung; then echo "INCONCLUSIVE: cmd wifi $(cat "$T/hung") hung (> $WG_TMO s): the result is not a pass; FAIL lines above, if any, may come from the hang"; bad 3; fi
exit $RC
