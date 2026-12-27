#!/system/bin/sh
# Helper of doha_android#87/#244 (USB plug-in wake); moved into the repo from outside it.
# Runs ON the phone as root (adb push, then run in the background); read-only, writes only /data/local/tmp/plug.txt.
# #244 plug-in wake test (owner-attended): every 2 s log uptime, suspend
# count, wakeup IRQ, the type-C IRQ counts, the UDC state, the dwc3 role
# (/sys/class/usb_role) and the dwc3-link wakeup source (active = held
# now if active_ms > 0; cnt = active_count, ev = event_count, tot =
# total_time_ms). Run as root in the background; output in $O.
# Usage: plug-log.sh [-n]. Appends to $O after a "# start" marker line; -n (new)
# truncates it first. The logger stops itself after PLUG_MAX samples (default
# 43200, about 1 day) or when $O passes PLUG_MAXBYTES (default 5000000), and
# says why in a "# stop" line. IRQ columns are the sum over all CPU columns
# of /proc/interrupts (first matching line only). mksh is 32-bit
# (ANDROID-USERSPACE.md "Shell arithmetic"): the shell only counts samples and
# compares a byte count, both far below 2^31 (caps are limited to 9 digits);
# the IRQ sums are done by awk. The script calls no adb. PLUG_SLEEP: selftest seam.
# PLUG_ROOT (selftest only, mainline/tests/plug-log-selftest.sh): prefix of /sys, /proc and the output; PLUG_ONCE=1 logs one line and stops.
R=${PLUG_ROOT:-}
O=${PLUG_OUT:-$R/data/local/tmp/plug.txt}
MAX=${PLUG_MAX:-43200}; MAXB=${PLUG_MAXBYTES:-5000000}
case "$MAX$MAXB" in *[!0-9]*|'') echo "PLUG_MAX/PLUG_MAXBYTES must be plain numbers" >&2; exit 2;; esac
[ ${#MAX} -le 9 ] && [ ${#MAXB} -le 9 ] || { echo "PLUG_MAX/PLUG_MAXBYTES too large (9 digits at most)" >&2; exit 2; }
case ${1:-} in
  -n) : > "$O" ;;
  '') ;;
  *) echo "usage: plug-log.sh [-n]" >&2; exit 2 ;;
esac
echo "# start $(cut -d' ' -f1 $R/proc/uptime) max=$MAX maxbytes=$MAXB" >> "$O"
irq() { awk -v p="$1" '$0 ~ p { s = 0; for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) s += $i; printf "%.0f", s; exit }' $R/proc/interrupts; }
N=0
WS=
for n in $R/sys/class/wakeup/*/name; do
  [ "$(cat $n)" = dwc3-link ] && WS=${n%/name}
done
[ -n "$WS" ] || echo "no dwc3-link wakeup source" >> "$O"
while :; do
  role=$(for r in $R/sys/class/usb_role/*/role; do printf '%s ' "$(cat $r)"; done)
  if [ -n "$WS" ]; then
    ws="cnt=$(cat $WS/active_count) ev=$(cat $WS/event_count) active_ms=$(cat $WS/active_time_ms) tot=$(cat $WS/total_time_ms)"
  else
    ws="ws=none"
  fi
  echo "$(cut -d' ' -f1 $R/proc/uptime) susp=$(cat $R/sys/power/suspend_stats/success) wirq=$(cat $R/sys/power/pm_wakeup_irq 2>/dev/null) cc=$(irq cc-state-change) vb=$(irq vbus-change) ad=$(irq attach-detach) udc=$(cat $R/sys/class/udc/*/state) role=${role% } $ws" >> "$O"
  [ -z "$PLUG_ONCE" ] || break
  N=$((N + 1))
  [ "$N" -lt "$MAX" ] || { echo "# stop: sample cap $MAX" >> "$O"; break; }
  [ "$(wc -c < "$O")" -lt "$MAXB" ] || { echo "# stop: size cap $MAXB" >> "$O"; break; }
  sleep ${PLUG_SLEEP:-2}
done
