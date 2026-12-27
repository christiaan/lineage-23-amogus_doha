#!/system/bin/sh
# Key removal / disconnect check for the mainline product (doha_android#206),
# run on the phone as root:
#   adb push wifi-key-check.sh wifi-guard.sh wifi-ap/wpa2.conf /data/local/tmp/ &&
#   adb shell sh /data/local/tmp/wifi-key-check.sh [cycles]
# Needs the WPA2 test AP on the host (wifi-ap/run-ap.sh start wpa2.conf):
# an open network installs no keys, so it can't show the problem.
# The test AP's SSID and passphrase are read here from that same wpa2.conf
# (DOHA_AP_CONF, default /data/local/tmp/wpa2.conf), never kept in this
# script and never printed. The pushed wpa2.conf is deleted from the phone at
# any exit (DOHA_AP_CONF_KEEP=1 keeps it), so push it again for each run. Connects to it, then runs <cycles> (default 3)
# Wi-Fi off/on cycles with the time until the link and wlan0 are gone,
# reconnects (with connect-network if the framework doesn't rejoin the
# no-internet test network by itself within 20 s), pings the host, and counts
# ath10k's key timeouts since this run's start. Prints timings only: no SSID,
# BSSID, passphrase or MAC address.
# Exit: 0 all fine, 1 a step failed, 3 INCONCLUSIVE (also a hung cmd wifi call) or
# REFUSED (adb over TCP), 4 Wi-Fi NOT RESTORED.
# Wi-Fi, SoftAP, stay-on and the saved test network go back to their state at
# the start on any exit or signal (wifi-guard.sh, doha_android#87 review 809a).
# test -r first: under sh/dash a failing `.` of a missing file ends the shell
# before any `||` runs, so the message would never print
[ -r "$(dirname "$0")/wifi-guard.sh" ] || { echo "INCONCLUSIVE: wifi-guard.sh not found next to the script: not starting"; exit 3; }
. "$(dirname "$0")/wifi-guard.sh"
doha_int_default "$@"
N=${1:-3}
case $N in ''|*[!0-9]*) echo "cycles must be a number: $N"; exit 2 ;; esac
# 32-bit sh (#256): `[ $c -le 3000000000 ]` is false, so the cycles would be skipped silently and
# the run could end PASS without testing anything. 0 would test nothing, a leading zero is octal in mksh.
case $N in 0*) echo "cycles must be 1 to 999, no leading zero: $N"; exit 2 ;; esac
[ ${#N} -le 3 ] || { echo "cycles must be at most 999: $N"; exit 2; }
RC=0
# 1 (failed) outranks 3 (inconclusive). A FAIL recorded after a cmd wifi call hung (doha_wc) is
# counted as 3: it can be the hang's own consequence (e.g. "not connected" because connect-network
# never ran). A FAIL recorded before the first hang stays 1.
bad() { r=$1; [ "$r" = 1 ] && doha_wc_hung && r=3; [ $RC = 1 ] || RC=$r; }
CONF=${DOHA_AP_CONF:-/data/local/tmp/wpa2.conf}
# DOHA_AP_CONF is deleted at exit, so it is checked before anything else: only the default
# path or /data/local/tmp/[<dir>/]wpa2.conf, no ".." component, no whitespace. Anything else is
# refused (rc 2) and never removed. DOHA_FK (the host selftest's marker) may prefix it.
case $CONF in
	*[[:space:]]*|*/../*|*/..|../*|..) echo "REFUSED: DOHA_AP_CONF '$CONF' has whitespace or a .. component: not starting, nothing deleted"; exit 2 ;;
esac
case $CONF in
	/data/local/tmp/wpa2.conf|/data/local/tmp/*/wpa2.conf) ;;
	"${DOHA_FK:-/nonexistent}"/data/local/tmp/wpa2.conf|"${DOHA_FK:-/nonexistent}"/data/local/tmp/*/wpa2.conf) ;;
	*) echo "REFUSED: DOHA_AP_CONF '$CONF' is not /data/local/tmp/wpa2.conf or /data/local/tmp/<dir>/wpa2.conf: not starting, nothing deleted"; exit 2 ;;
esac
rmconf() { [ "${DOHA_AP_CONF_KEEP:-0}" = 1 ] || rm -f "$CONF"; }   # the pushed copy holds the passphrase: gone at any exit
[ -r "$CONF" ] || { echo "INCONCLUSIVE: test-AP config $CONF not readable (push wifi-ap/wpa2.conf): not starting"; exit 3; }
SSID=$(sed -n 's/^ssid=//p' "$CONF" | head -1); PSK=$(sed -n 's/^wpa_passphrase=//p' "$CONF" | head -1)
[ -n "$SSID" ] && [ -n "$PSK" ] || { echo "INCONCLUSIVE: no ssid= / wpa_passphrase= in the test-AP config: not starting"; rmconf; exit 3; }
KMSG=${DOHA_KMSG:-/dev/kmsg}
T=${DOHA_WIFI_T:-/data/local/tmp/doha-wifi-key}   # private (0700), gone at any exit
waitconn() { i=0; until doha_wc status | grep -q "^Wifi is connected"; do i=$((i+1)); [ $i -gt 60 ] && { echo "not connected after 120 s"; return 1; }; sleep 2; done; echo "connected after ~$((i*2)) s"; }
waitip() { i=0; until ip -4 addr show wlan0 | grep -q "192.168.190"; do i=$((i+1)); [ $i -gt 30 ] && break; sleep 1; done; ping -I wlan0 -c 3 -q 192.168.190.1 2>/dev/null | grep transmitted; }
# ms: milliseconds since this script started (uptime has 2 decimals). Counting from the
# script's start keeps the product small whatever the phone's uptime: 32-bit mksh (#256).
MS0=$(cut -d" " -f1 /proc/uptime); MS0=${MS0%.*}
ms() { u=$(cut -d" " -f1 /proc/uptime); echo $(( (${u%.*} - MS0) * 1000 + 10 * 1${u#*.} - 1000 )); } # mksh32-ok: seconds counted from the script start (MS0), so the product stays below 2^31 for runs under 24 days
enabled() { doha_wc status | grep -q "^Wifi is enabled"; }
joined() { doha_wc status | grep -q "^Wifi is connected"; }
linked() { iw dev wlan0 link 2>/dev/null | grep -q "^Connected"; }
wlan_up() { ip link show wlan0 2>/dev/null | grep -q "state UP"; }
have_net() { doha_wc list-networks | grep -q "$SSID"; }
connect() { doha_wc connect-network "$SSID" wpa2 "$PSK" 2>&1 >/dev/null; }
doha_refuse_tcp || { rmconf; exit 3; }
rm -rf $T; mkdir -p $T; chmod 0700 $T
WG_CLEANUP='rm -rf $T; rmconf'; WG_NETS=$SSID; WG_TOUCH_STAY=1
doha_wifi_arm $WG_NETS || { rmconf; exit 3; }
svc power stayon true; input keyevent KEYCODE_WAKEUP
doha_wc set-wifi-enabled enabled
doha_until 60 1 enabled || { echo "INCONCLUSIVE: Wi-Fi not enabled after 60 s: nothing measured"; exit 3; }
sleep 10
# fresh baseline for the kernel log: a unique marker, counted from there on
MARK="doha206 run $$ $(cut -d' ' -f1 /proc/uptime)"; echo "$MARK" >> $KMSG
if have_net; then
  # saved by an earlier run: give the framework 20 s to rejoin; a no-internet WPA2 network often isn't, so forget it and connect fresh (like the fallback below)
  if ! doha_until 20 1 joined; then
    echo "saved network not rejoined in 20 s, forget + connect-network"
    id=$(doha_wc list-networks | grep "$SSID" | awk '{print $1}'); [ -n "$id" ] && doha_wc forget-network $id 2>&1 >/dev/null
  fi
fi
# at most 10 tries (30 s) to get the test network saved
i=0; until have_net; do connect; i=$((i+1)); [ $i -ge 10 ] && break; sleep 3; done
have_net || { echo "INCONCLUSIVE: the test network could not be saved after 10 tries: nothing measured"; exit 3; }
waitconn || { echo "INCONCLUSIVE: not connected to the test AP: no cycle timings measured"; exit 3; }
iw dev wlan0 link | grep -E "freq|rx bitrate" | tr -s '\t ' ' '; waitip
for c in $(seq 1 $N); do
  echo "== cycle $c"
  linked || { echo "INCONCLUSIVE cycle $c: not connected before Wi-Fi off, no timings"; bad 3; continue; }
  echo "doha206 cycle $c off" >> $KMSG
  t0=$(ms); doha_wc set-wifi-enabled disabled
  if doha_until 200 0.05 sh -c '! iw dev wlan0 link 2>/dev/null | grep -q "^Connected"'; then t1=$(ms)
    if doha_until 200 0.05 sh -c '! ip link show wlan0 2>/dev/null | grep -q "state UP"'; then t2=$(ms)
      echo "link gone after $((t1-t0)) ms, wlan0 down after $((t2-t0)) ms"
    else echo "FAIL cycle $c: wlan0 still UP 10 s after Wi-Fi off"; bad 1; fi
  else echo "FAIL cycle $c: link still up 10 s after Wi-Fi off"; bad 1; fi
  sleep 4; echo "doha206 cycle $c on" >> $KMSG
  doha_wc set-wifi-enabled enabled; t3=$(ms)
  doha_until 60 1 enabled || { echo "FAIL cycle $c: Wi-Fi not enabled 60 s after enable"; bad 1; continue; }
  if ! doha_until 20 1 joined; then echo "no auto-join in 20 s, connect-network"; connect; fi
  if waitconn; then echo "connected $(( $(ms) - t3 )) ms after enable"; waitip
  else echo "FAIL cycle $c: not reconnected"; bad 1; fi
done
# key timeouts since this run's marker only; an unreadable dmesg is not a pass
if dmesg > $T/dmesg 2>/dev/null && grep -qF "$MARK" $T/dmesg; then
  D=$(awk -v m="$MARK" 'f { print } index($0, m) { f = 1 }' $T/dmesg)
  k=$(echo "$D" | grep -c 'failed to install key'); r=$(echo "$D" | grep -c 'failed to remove key')
  echo "== key timeouts in dmesg: $k"
  echo "== failed to remove key: $r"
  [ "$k" = 0 ] && [ "$r" = 0 ] || bad 1
else
  echo "INCONCLUSIVE: dmesg unreadable (or this run's marker not in it): no key-timeout counts"; bad 3
fi
# a hung cmd wifi call (doha_wc) makes the run INCONCLUSIVE (rc 3) unless a FAIL (rc 1) was
# recorded before the hang (see bad()): precedence 4 > 1 > 3 > 0; rc 4 comes from the guard's exit trap
if doha_wc_hung; then echo "INCONCLUSIVE: cmd wifi $(cat "$T/hung") hung (> $WG_TMO s): the result is not a pass; FAIL lines above, if any, may come from the hang"; bad 3; fi
exit $RC
