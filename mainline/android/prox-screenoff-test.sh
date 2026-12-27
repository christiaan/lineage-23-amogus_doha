#!/bin/bash
# Proximity sensor -> screen off during a call (#225 S7, #268). Host-driven
# over adb (adb root needed for part A's sensorservice details; part B only
# reads dumpsys). The script NEVER dials. Never use 112 or any emergency
# number for part B.
#
# Usage: prox-screenoff-test.sh a            part A: no call, no owner
#        prox-screenoff-test.sh b [secs]     part B: owner in a call (default 90 s)
#        prox-screenoff-test.sh selftest     host only: parser checks
#
# Why: Android's in-call UI (Telecom) holds a PROXIMITY_SCREEN_OFF_WAKE_LOCK
# (level 32); system_server's display code then turns the screen off while
# the proximity sensor reads "near". From the shell nothing can take that
# lock (cmd power has no wake lock command, and the in-call UI needs a
# call), so without a call part A can only check the prerequisites:
# sensor listed, wake-up variant, near/far injection into SensorService, and that nobody
# holds the lock now. Part B is the real test.
#
# Verdict lines: PASS (rc 0), FAIL (rc 1), INCONCLUSIVE (rc 3: adb failed or
# timed out, an empty dumpsys, no injector in the image, no usable
# proximity value; never a PASS), usage/guard errors rc 2. A FAIL beats
# INCONCLUSIVE. Part A leaves the phone's SensorService in injection mode
# only while it runs: a trap on EXIT/INT/TERM/HUP kills doha_proxinject (host
# pid and the phone's pid) and runs `dumpsys sensorservice enable`.
# Part B only reads (and `settings get`); it changes no screen/wake state.
set -u
# Serial guard (only the test unit <test-unit> is driven): lib/doha-test.sh.
. "$(dirname "$0")/lib/doha-test.sh"
# every adb call under timeout -k 2 (an offline phone must not hang the run)
A() { timeout -k 2 "${PT:-30}" adb -s "$DOHA_S" "$@" < /dev/null; }

# --- parsers (fed with dumpsys text on stdin) ---
# Prints the wake-up state of the proximity sensor from the full dump:
# lines look like "0x00000008) ltr2568 Proximity | Lite-On | ver: 1 | type: android.sensor.proximity(8) | perm: n/a | flags: 0x00000003" followed by
# "wakeUp | on-change | ..." on the next line.
prox_wakeup() {
  awk '/type: android.sensor.proximity/ {f=1; print; next} f && /^[[:space:]]*(wakeUp|non-wakeUp)/ {print; f=0}'
}
# 1 if a PROXIMITY_SCREEN_OFF_WAKE_LOCK is listed in "dumpsys power".
prox_lock_held() { grep -q 'PROXIMITY_SCREEN_OFF_WAKE_LOCK' && echo 1 || echo 0; }
# Display state from "dumpsys power" (ON/OFF/DOZE...).
disp_state() { sed -nE 's/^ *Display Power: state=([A-Z_]+).*/\1/p' | head -1; }
# Last proximity event value from sensorservice recent events: "0.0" near? (Android: far = maxRange 5, near = 0)
prox_lastline() { awk '/Proximity/ {f=1} f && /^ *[0-9]+ \(ts=/ {l=$0} /^(Active sensors|Socket)/ {f=0} END{print l}'; }
prox_last() { prox_lastline | sed -E 's/.*\) *(.*)$/\1/'; }
# 0 if "<rc> <text>" is a readable sensorservice dump (adb rc 0 and a sensor list).
sv_ok() { [ "$1" = 0 ] && printf '%s\n' "$2" | grep -q 'type: android\.sensor\.'; }
# near / far / unknown from prox_last's value (first number: 0 = near, else far)
prox_class() { awk '{ v = $1; gsub(/,/, "", v); got = 1; if (v ~ /^-?[0-9.]+$/) print (v + 0 == 0 ? "near" : "far"); else print "unknown" } END { if (!got) print "unknown" }'; }

# Part B verdict. stdin: one sample per line "<sec> <ON|OFF|other|?> <lock 0|1> <near|far|unknown>".
# PASS needs the real chain: a transition ON -> OFF in a sample where the
# proximity lock is held AND the sensor reads near, and later OFF -> ON with the
# lock held and far. A screen timeout or power key (OFF without near) does not
# count. $BT = screen_off_timeout in ms (message only). rc 0/1/3.
b_verdict() {
  local sec d l p prev="" n=0 unread=0 lockseen=0 nearseen=0 offok=0 offbad=0 onok=0
  while read -r sec d l p; do
    [ -n "$sec" ] || continue
    n=$((n+1))
    # an unreadable sample still counts a lock the power dump did show
    [ "$l" = 1 ] && lockseen=$((lockseen+1))
    [ "$d" = "?" ] && { unread=$((unread+1)); continue; }
    [ "$p" = near ] && nearseen=$((nearseen+1))
    if [ "$prev" = ON ] && [ "$d" = OFF ]; then
      if [ "$l" = 1 ] && [ "$p" = near ]; then offok=$((offok+1)); else offbad=$((offbad+1)); fi
    fi
    if [ "$prev" = OFF ] && [ "$d" = ON ] && [ "$offok" -gt 0 ] && [ "$l" = 1 ] && [ "$p" = far ]; then onok=$((onok+1)); fi
    prev=$d
  done
  echo "samples=$n unreadable=$unread lock_held=$lockseen prox_near=$nearseen off_with_lock_and_near=$offok off_other=$offbad on_after_far=$onok"
  if [ "$n" -eq 0 ] || [ "$unread" -eq "$n" ]; then echo "INCONCLUSIVE: no readable dumpsys power sample (adb failure or empty)"; return 3; fi
  local rc=0 soft=0
  # no lock in the readable samples, but some were unreadable: the lock may sit in the gap
  if [ "$lockseen" -eq 0 ] && [ "$unread" -gt 0 ]; then echo "INCONCLUSIVE: no PROXIMITY_SCREEN_OFF_WAKE_LOCK in the readable samples, $unread unreadable sample(s) may hold it"; return 3; fi
  [ "$lockseen" -gt 0 ] || { echo "FAIL: no PROXIMITY_SCREEN_OFF_WAKE_LOCK seen (was the call up? in-call UI not taking the lock)"; rc=1; }
  if [ "$offok" -eq 0 ]; then
    echo "FAIL: screen never went off with the proximity lock held and the sensor near (OFF without that: $offbad; screen_off_timeout=${BT:-?} ms, a plain timeout or power key looks like that and does not count)"; rc=1; soft=1
  elif [ "$onok" -eq 0 ]; then echo "FAIL: screen did not come back on with the lock held and the sensor far"; rc=1; soft=1; fi
  # off/on transitions missing while samples were unreadable: the gap may hide them
  if [ "$rc" = 1 ] && [ "$soft" = 1 ] && [ "$unread" -gt 0 ] && [ "$lockseen" -gt 0 ]; then echo "INCONCLUSIVE: $unread unreadable sample(s) may hide the transition"; return 3; fi
  if [ "$rc" = 1 ] && [ "$nearseen" -eq 0 ] && [ "$lockseen" -gt 0 ]; then echo "note: the sensor never read near: sensor/HAL (#225) rather than Telecom"; fi
  [ "$rc" = 0 ] && echo "PASS: lock held, screen went off with the sensor near and on again with it far"
  return $rc
}

# fake adb for the part A/B selftest. State files in $1: mode, events, ctr; flags
# noeffect (injection changes nothing), invert (near/far swapped), nodump (sensorservice
# dump fails), emptypw (dumpsys power empty), noinj (no injector), noenter
# (injection mode refused), dumpfailfrom (file holds N: sensorservice dump from its
# Nth call on fails; with dumpgarbage it exits 0 with an unrecognised text), failafterenable
# (dump fails once "enable" ran), testrc (test -x answers yes but adb exits 1), slow (doha_proxinject hangs), lock/off (power state).
px_fake() {
  local d=$1; mkdir -p "$d/bin"; echo NORMAL > "$d/mode"; : > "$d/events"; echo 0 > "$d/ctr"
  cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\nTESTUNIT01\tdevice\r\n\r\n'; exit 0 ;; get-state) echo device; exit 0 ;; shell) shift ;; *) exit 0 ;; esac
c="$*"
case $c in
"dumpsys sensorservice")
	[ -e "$d/nodump" ] && exit 1
	n=$(( $(cat "$d/dumpctr" 2>/dev/null || echo 0) + 1 )); echo $n > "$d/dumpctr"
	if [ -e "$d/dumpfailfrom" ] && [ "$n" -ge "$(cat "$d/dumpfailfrom")" ]; then
		[ -e "$d/dumpgarbage" ] && { echo "Permission denied"; exit 0; }; exit 1
	fi
	[ -e "$d/failafterenable" ] && [ -e "$d/enabled" ] && exit 1
	echo "Sensor List:"
	echo "0x00000008) ltr2568 Proximity | Lite-On | ver: 1 | type: android.sensor.proximity(8) | perm: n/a | flags: 0x00000003"
	echo "	wakeUp | on-change | max-delay"
	echo "Mode : $(cat "$d/mode")"
	echo "Recent events:"; cat "$d/events"; echo "Active sensors:" ;;
"dumpsys sensorservice hal_bypass_replay_data_injection doha_proxinject")
	[ -e "$d/noenter" ] && { echo "INVALID_OPERATION"; exit 0; }; echo HAL_BYPASS_REPLAY_DATA_INJECTION > "$d/mode" ;;
"dumpsys sensorservice enable") echo NORMAL > "$d/mode"; touch "$d/enabled" ;;
"test -x "*) [ -e "$d/noinj" ] && echo no || echo yes; [ -e "$d/testrc" ] && exit 1 ;;
"doha_proxinject "*) set -- $c; v=$2
	if [ ! -e "$d/noeffect" ] && [ "$(cat "$d/mode")" != NORMAL ]; then
		n=$(( $(cat "$d/ctr") + 1 )); echo $n > "$d/ctr"
		val=5.0; [ "$v" = near ] && val=0.0; [ -e "$d/invert" ] && { [ "$val" = 0.0 ] && val=5.0 || val=0.0; }
		echo "   $n (ts=$n.5, wall=00:00:0$n) $val, 0.0, 0.0," >> "$d/events"
	fi
	[ -e "$d/slow" ] && { echo $$ > "$d/injpid"; exec sleep 30; } ;;
"pidof doha_proxinject") [ -e "$d/injpid" ] && echo 4242 ;;
"kill "*) echo "$c" >> "$d/kills" ;;
"dumpsys power") [ -e "$d/emptypw" ] && exit 0
	[ -e "$d/lock" ] && echo "  PROXIMITY_SCREEN_OFF_WAKE_LOCK 'x' ACQ=-1s"
	echo " Display Power: state=$([ -e "$d/off" ] && echo OFF || echo ON)" ;;
"settings get system screen_off_timeout") echo 60000 ;;
"getprop "*) echo user ;;
esac
exit 0
FAKE
  chmod +x "$d/bin/adb"
}

selftest() {
  local fail=0
  t() { [ "$2" = "$3" ] || { echo "FAIL $1: got '$2' want '$3'"; fail=1; }; }
  t lock-yes "$(printf '  PROXIMITY_SCREEN_OFF_WAKE_LOCK ''Prox'' ACQ=-1s\n' | prox_lock_held)" 1
  t lock-no "$(printf '  PARTIAL_WAKE_LOCK x\n' | prox_lock_held)" 0
  t disp-off "$(printf 'Display Power: state=OFF\n' | disp_state)" OFF
  t disp-on "$(printf ' Display Power: state=ON\n' | disp_state)" ON
  t wake "$(printf '0x8) x Proximity | y | ver: 1 | type: android.sensor.proximity(8) | perm: n/a | flags: 0x3\n\twakeUp | on-change | max-delay\n' | prox_wakeup | tail -1 | tr -d '\t ' | cut -c1-6)" wakeUp
  t cls-near "$(echo '0.0, 0.0, 0.0,' | prox_class)" near
  t cls-far "$(echo '5.0, 0.0' | prox_class)" far
  t cls-none "$(echo '' | prox_class)" unknown
  t cls-empty "$(printf '' | prox_class)" unknown
  # part B verdicts: only lock + near -> OFF, then lock + far -> ON passes
  bv() { printf '%s\n' "$@" | b_verdict > "$T/bv.out" 2>&1; echo $?; }
  t b-pass "$(bv '1 ON 1 far' '2 OFF 1 near' '3 OFF 1 near' '4 ON 1 far')" 0
  t b-timeout "$(bv '1 ON 1 far' '2 OFF 1 far' '3 OFF 1 far' '4 ON 1 far')" 1
  grep -q 'screen_off_timeout' "$T/bv.out" || { echo "FAIL b-timeout message"; fail=1; }
  t b-timeout-power-key "$(bv '1 ON 1 far' '2 OFF 0 far' '3 ON 1 far')" 1
  t b-off-without-lock "$(bv '1 ON 0 far' '2 OFF 0 near' '3 ON 0 far')" 1
  t b-never-on "$(bv '1 ON 1 far' '2 OFF 1 near' '3 OFF 1 near')" 1
  t b-starts-off "$(bv '1 OFF 1 near' '2 OFF 1 near' '3 ON 1 far')" 1
  t b-unreadable "$(bv '1 ? 0 unknown' '2 ? 0 unknown')" 3
  t b-empty "$(bv)" 3
  t b-unreadable-hides-transition "$(bv '1 ON 1 far' '2 ? 0 unknown' '3 ? 0 unknown' '4 ON 1 far')" 3
  t b-nolock-with-gap-inconclusive "$(bv '1 ? 0 unknown' '2 ON 0 far')" 3
  t b-nolock-all-readable-fail "$(bv '1 ON 0 far' '2 OFF 0 near' '3 ON 0 far')" 1
  t b-lock-in-unreadable-sample-counted "$(bv '1 ON 1 far' '2 ? 1 unknown' '3 ? 1 unknown' '4 ON 1 far')" 3
  t b-wrong-state-read-beats-gap "$(bv '1 ON 1 far' '2 OFF 0 far' '3 ON 1 far')" 1
  # part A / B against the fake adb; the script itself under a private temp dir
  local oldpath=$PATH o rc sig p i
  px_fake "$T/f"; PATH=$T/f/bin:$PATH; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
  export PROX_SETTLE=0.3 PT=5
  pa() { : > "$T/f/log"; bash "$0" a > "$T/a.out" 2>&1 < /dev/null; echo $?; }
  t a-healthy "$(pa)" 0
  grep -q '^VERDICT: PASS' "$T/a.out" || { echo "FAIL a-healthy: no PASS verdict"; fail=1; }
  t a-leaves-normal "$(cat "$T/f/mode")" NORMAL
  touch "$T/f/noeffect"; t a-injection-no-effect "$(pa)" 1; rm "$T/f/noeffect"
  grep -q 'no new proximity event' "$T/a.out" || { echo "FAIL a-no-effect message"; fail=1; }
  t a-no-effect-still-normal "$(cat "$T/f/mode")" NORMAL
  touch "$T/f/invert"; t a-injection-wrong-value "$(pa)" 1; rm "$T/f/invert"
  touch "$T/f/noenter"; t a-no-injection-mode "$(pa)" 1; rm "$T/f/noenter"
  touch "$T/f/nodump"; t a-dump-fails "$(pa)" 3; rm "$T/f/nodump"
  grep -q 'VERDICT: PASS' "$T/a.out" && { echo "FAIL a-dump-fails printed PASS"; fail=1; }
  # unreadable sensorservice dump mid-run (2nd dump = the injection-mode check): INCONCLUSIVE, never FAIL
  echo 2 > "$T/f/dumpfailfrom"; rm -f "$T/f/dumpctr"; t a-modecheck-dump-fails "$(pa)" 3
  grep -q 'VERDICT: FAIL' "$T/a.out" && { echo "FAIL a-modecheck-dump-fails printed FAIL"; fail=1; }
  t a-modecheck-dump-fails-normal "$(cat "$T/f/mode")" NORMAL
  touch "$T/f/dumpgarbage"; rm -f "$T/f/dumpctr"; t a-modecheck-dump-garbage "$(pa)" 3; rm -f "$T/f/dumpgarbage"
  rm -f "$T/f/dumpctr"; echo 3 > "$T/f/dumpfailfrom"; t a-prev-dump-fails "$(pa)" 3
  grep -q 'VERDICT: FAIL' "$T/a.out" && { echo "FAIL a-prev-dump-fails printed FAIL"; fail=1; }
  rm -f "$T/f/dumpfailfrom" "$T/f/dumpctr"
  touch "$T/f/failafterenable"; rm -f "$T/f/enabled"; t a-final-dump-unreadable "$(pa)" 3; rm -f "$T/f/failafterenable" "$T/f/enabled"
  grep -q 'VERDICT: FAIL' "$T/a.out" && { echo "FAIL a-final-dump-unreadable printed FAIL"; fail=1; }
  t a-final-unreadable-normal "$(cat "$T/f/mode")" NORMAL
  # adb's own rc must count: "yes" printed but adb exits 1 -> unknown, not a pass
  touch "$T/f/testrc"; t a-testx-adb-rc "$(pa)" 3; rm "$T/f/testrc"
  grep -q 'VERDICT: PASS' "$T/a.out" && { echo "FAIL a-testx-adb-rc printed PASS"; fail=1; }
  touch "$T/f/emptypw"; t a-empty-power-dump "$(pa)" 3; rm "$T/f/emptypw"
  touch "$T/f/noinj"; t a-no-injector "$(pa)" 3; rm "$T/f/noinj"
  # trap: a signal while doha_proxinject runs must leave injection mode and kill it
  touch "$T/f/slow"
  for sig in TERM INT HUP; do
    : > "$T/f/log"; rm -f "$T/f/kills" "$T/f/injpid"; echo NORMAL > "$T/f/mode"
    env --default-signal=INT,HUP,TERM bash "$0" a > "$T/sig.out" 2>&1 < /dev/null & p=$!
    for i in $(seq 1 50); do grep -q 'doha_proxinject near' "$T/f/log" && [ -e "$T/f/injpid" ] && break; sleep 0.2; done
    kill -$sig $p; wait $p; rc=$?
    case $sig in TERM) o=143 ;; INT) o=130 ;; HUP) o=129 ;; esac
    t "trap-$sig-rc" "$rc" "$o"
    t "trap-$sig-mode" "$(cat "$T/f/mode")" NORMAL
    t "trap-$sig-enable-after-inject" "$(awk '/doha_proxinject near/ {s=1} s && /dumpsys sensorservice enable/ {f=1} END {print f+0}' "$T/f/log")" 1
    t "trap-$sig-phone-pid-killed" "$(cat "$T/f/kills" 2>/dev/null)" "kill 4242"
    kill -0 "$(cat "$T/f/injpid" 2>/dev/null)" 2>/dev/null && { echo "FAIL trap-$sig: injector still running"; fail=1; kill "$(cat "$T/f/injpid")" 2>/dev/null; }
  done
  rm -f "$T/f/slow"
  # an adb that hangs (TERM ignored) must not hang the script: timeout -k 2
  mkdir -p "$T/h/bin"; printf '#!/bin/bash\ntrap "" TERM\n[ "$1" = devices ] && { printf "List of devices attached\\nTESTUNIT01\\tdevice\\n"; exit 0; }\nexec sleep 30\n' > "$T/h/bin/adb"; chmod +x "$T/h/bin/adb"
  local t0=$SECONDS
  PATH=$T/h/bin:$oldpath PT=1 bash "$0" a > "$T/hang.out" 2>&1 < /dev/null; rc=$?
  t a-hung-adb-returns "$([ $((SECONDS - t0)) -le 15 ] && echo ok || echo slow)" ok
  t a-hung-adb-rc "$rc" 3
  # part B through the script: no call, no lock -> FAIL; dumpsys failing -> INCONCLUSIVE
  PATH=$T/f/bin:$oldpath
  bash "$0" b 2 > "$T/b.out" 2>&1 < /dev/null; t b-no-call-fails "$?" 1
  touch "$T/f/nodump"; bash "$0" b 2 > "$T/b.out" 2>&1 < /dev/null; t b-sensor-dump-fails "$?" 3; rm "$T/f/nodump"
  grep -q 'FAIL' "$T/b.out" && { echo "FAIL b-sensor-dump-fails printed FAIL"; fail=1; }
  echo 1 > "$T/f/dumpfailfrom"; touch "$T/f/dumpgarbage"; bash "$0" b 2 > "$T/b.out" 2>&1 < /dev/null; t b-sensor-dump-garbage "$?" 3; rm -f "$T/f/dumpfailfrom" "$T/f/dumpgarbage" "$T/f/dumpctr"
  touch "$T/f/emptypw"; bash "$0" b 2 > "$T/b.out" 2>&1 < /dev/null; t b-empty-dump "$?" 3; rm "$T/f/emptypw"
  grep -q '^PASS' "$T/b.out" && { echo "FAIL b-empty-dump printed PASS"; fail=1; }
  PATH=$oldpath; unset PROX_SETTLE PT
  doha_refusal_case prox-screenoff "$0" a || fail=1
  [ $fail = 0 ] && echo "selftest OK" || return 1
}
# (selftest state lives in the private temp dir $T, set up at the entry point)

need_adb() {
  A get-state >/dev/null 2>&1 || { echo "INCONCLUSIVE: no adb device answering (offline or timed out)"; exit 3; }
}

# Injection mode state for the trap: set INJ_ACTIVE=1 BEFORE the command that
# enters it. inj_cleanup is idempotent (EXIT runs it after INT/TERM/HUP did).
INJ_PID="" INJ_ACTIVE=0
inj_cleanup() {
  local p
  if [ -n "$INJ_PID" ]; then kill "$INJ_PID" 2>/dev/null; wait "$INJ_PID" 2>/dev/null; INJ_PID=""; fi
  if [ "$INJ_ACTIVE" = 1 ]; then
    for p in $(A shell pidof doha_proxinject 2>/dev/null | tr -d '\r'); do
      case $p in ''|*[!0-9]*) continue ;; esac
      A shell kill "$p" >/dev/null 2>&1
    done
    if A shell dumpsys sensorservice enable >/dev/null 2>&1; then INJ_ACTIVE=0
    else echo "WARNING: could not leave injection mode; run: adb shell dumpsys sensorservice enable" >&2; fi
  fi
}

part_a() {
  need_adb
  trap inj_cleanup EXIT
  trap 'inj_cleanup; exit 130' INT; trap 'inj_cleanup; exit 143' TERM; trap 'inj_cleanup; exit 129' HUP
  local sv rc res=0 inc=0
  sv=$(A shell dumpsys sensorservice 2>&1); rc=$?
  if [ "$rc" != 0 ] || ! printf '%s\n' "$sv" | grep -q 'type: android\.sensor\.'; then
    echo "INCONCLUSIVE: dumpsys sensorservice failed, timed out or has no sensor list (rc $rc)"; echo "VERDICT: INCONCLUSIVE"; return 3
  fi
  echo "== A1 proximity sensors in sensorservice =="
  echo "$sv" | prox_wakeup
  local n; n=$(echo "$sv" | grep -c 'type: android.sensor.proximity')
  if [ "$n" -lt 1 ]; then echo "FAIL: no proximity sensor listed"; res=1
  else echo "proximity sensors listed: $n (Android lists the wake-up variant as the default one; framework uses the wake-up proximity)"; fi
  echo "$sv" | prox_wakeup | grep -qE "^[[:space:]]*wakeUp" || { echo "WARN: no wake-up proximity variant; screen-off while suspended may not work"; }
  echo "== A2 data injection =="
  echo "$sv" | grep -iE 'operating mode|inject' | head -5
  if echo "$sv" | grep -qi 'DATA_INJECTION'; then echo "mode shows DATA_INJECTION"; fi
  # Injection (#268): ro.build.type reads "user" on every Lineage build
  # (init's SetSafetyNetProps), which SensorService's isUserBuild() used to
  # refuse; patches/frameworks/native/0001 makes it read
  # ro.system.build.type. HAL_BYPASS_REPLAY_DATA_INJECTION is a userdebug-only
  # SensorService mode that never calls our HAL (SscSensors has no data
  # injection, setOperationMode returns UNSUPPORTED for the others):
  # SensorDevice reads injected events from its own queue instead of the
  # HAL's. doha_proxinject (system_ext, PRODUCT_PACKAGES_DEBUG) feeds it.
  # Real proximity events stop until "dumpsys sensorservice enable".
  # keep adb's own rc (a pipe into tr would report tr's): output first, then clean up
  local has_inj; has_inj=$(A shell 'test -x /system_ext/bin/doha_proxinject && echo yes || echo no' 2>/dev/null); rc=$?
  has_inj=$(printf '%s' "$has_inj" | tr -d '\r')
  [ "$rc" = 0 ] || has_inj=unknown
  if [ "$has_inj" = yes ]; then
    INJ_ACTIVE=1
    local mode_out; mode_out=$(A shell dumpsys sensorservice hal_bypass_replay_data_injection doha_proxinject 2>&1 | head -3)
    echo "$mode_out"
    local sv2 src2; sv2=$(A shell dumpsys sensorservice 2>&1); src2=$?
    if ! sv_ok "$src2" "$sv2"; then
      echo "INCONCLUSIVE: dumpsys sensorservice unreadable after asking for injection mode (rc $src2): mode unknown"; inc=1
    elif printf '%s\n' "$sv2" | grep -E 'HAL_BYPASS_REPLAY_DATA_INJECTION'; then
      local prev line last cls v tries
      prev=$(printf '%s\n' "$sv2" | prox_lastline)
      for v in near far near far; do
        # backgrounded directly (not via A) so $! is the timeout process and a kill reaches adb
        timeout -k 2 30 adb -s "$DOHA_S" shell doha_proxinject "$v" 2 </dev/null >/dev/null 2>&1 &
        INJ_PID=$!
        # the event reaches the ring a moment after the injector starts: poll up to 3 x PROX_SETTLE
        for tries in 1 2 3; do
          sleep "${PROX_SETTLE:-1}"
          line=$(A shell dumpsys sensorservice 2>&1 | prox_lastline)
          [ -n "$line" ] && [ "$line" != "$prev" ] && break
        done
        last=$(printf '%s\n' "$line" | sed -E 's/.*\) *(.*)$/\1/'); cls=$(printf '%s\n' "$last" | prox_class)
        echo "injected $v -> last proximity event: ${last:-none} ($cls)"
        if [ -z "$line" ]; then echo "INCONCLUSIVE: injected $v but no proximity event is visible (dump failed or the ring is empty)"; inc=1
        elif [ "$line" = "$prev" ]; then echo "FAIL: injected $v but no new proximity event appeared (injection did nothing)"; res=1
        elif [ "$cls" = unknown ]; then echo "INCONCLUSIVE: injected $v, new event has no numeric value"; inc=1
        elif [ "$cls" != "$v" ]; then echo "FAIL: injected $v but the new event reads $cls"; res=1; fi
        prev=$line
        wait "$INJ_PID" 2>/dev/null; INJ_PID=""
      done
    else
      echo "FAIL: service did not enter injection mode. INVALID_OPERATION = ro.build.type is user (needs the frameworks/native patch, rebuild), SensorService not in NORMAL mode (dumpsys sensorservice enable first) or <2 dumpsys args; ro.build.type=$(A shell getprop ro.build.type) ro.system.build.type=$(A shell getprop ro.system.build.type)"; res=1
    fi
    # FAIL only when the dump was read and shows a mode other than NORMAL; an
    # unreadable dump or a failed enable leaves INJ_ACTIVE=1 so the trap retries.
    local sv3 src3
    if ! A shell dumpsys sensorservice enable >/dev/null 2>&1; then
      echo "INCONCLUSIVE: 'dumpsys sensorservice enable' failed (adb): mode unknown; run: adb shell dumpsys sensorservice enable"; inc=1
    else
      sv3=$(A shell dumpsys sensorservice 2>&1); src3=$?
      if ! sv_ok "$src3" "$sv3"; then
        echo "INCONCLUSIVE: dumpsys sensorservice unreadable after 'enable' (rc $src3): cannot confirm NORMAL mode"; inc=1
      elif printf '%s\n' "$sv3" | grep -q '^Mode : NORMAL'; then
        INJ_ACTIVE=0; echo "sensorservice back to NORMAL"
      else
        echo "FAIL: sensorservice not back in NORMAL mode (real proximity events stay off): adb shell dumpsys sensorservice enable"; res=1
      fi
    fi
  elif [ "$has_inj" = no ]; then
    echo "INCONCLUSIVE: no /system_ext/bin/doha_proxinject (image built before #268's injector): near/far cannot be injected"; inc=1
  else
    echo "INCONCLUSIVE: could not ask the phone whether doha_proxinject exists (adb failed, rc $rc)"; inc=1
  fi
  echo "== A3 current proximity wake lock =="
  local pw; pw=$(A shell dumpsys power 2>&1); rc=$?
  if [ "$rc" != 0 ] || [ -z "$(echo "$pw" | disp_state)" ]; then echo "INCONCLUSIVE: dumpsys power failed or has no display state (rc $rc): lock state unknown"; inc=1
  elif [ "$(echo "$pw" | prox_lock_held)" = 1 ]; then echo "lock held now (a call is up?)"
  else echo "no PROXIMITY_SCREEN_OFF_WAKE_LOCK held (expected: no call)"; fi
  echo "display: $(echo "$pw" | disp_state)"
  echo "== A4 display's view of the sensor =="
  A shell dumpsys display 2>&1 | grep -iE 'proximity' | head -8
  echo "== A5 recent proximity events =="
  echo "$sv" | awk '/Proximity/ {f=1} f' | grep -E '^ *[0-9]+ \(ts=' | head -5
  echo "(no events means no client has enabled the sensor; the framework only enables it while a PROXIMITY lock is held)"
  echo
  echo "Cannot be tested without a call: taking the PROXIMITY_SCREEN_OFF lock (no shell command), the screen turning off. Injection (A2) replaces covering the sensor in part B, not the call."
  if [ "$res" != 0 ]; then echo "VERDICT: FAIL"; return 1; fi
  if [ "$inc" != 0 ]; then echo "VERDICT: INCONCLUSIVE"; return 3; fi
  echo "VERDICT: PASS (prerequisites only; the call test is part B)"; return 0
}

part_b() {
  need_adb
  local dur=${1:-90}
  cat <<MSG
Part B: proximity screen-off in a call.
1. Owner: place a call to a NON-EMERGENCY number of your choice (never 112 or any
   emergency number) and wait for the other side to pick up. This script never dials.
2. Press Enter here when the call is connected.
3. Then for $dur s: hold the phone to the ear (or cover the top of the screen with a
   hand) for ~10 s => the screen must go off; uncover for ~10 s => the screen must
   come back on. Repeat 2-3 times. Do not press the power button.
MSG
  read -r _
  BT=$(A shell settings get system screen_off_timeout 2>/dev/null | tr -d '\r'); echo "screen_off_timeout=${BT:-?} ms (read only)"
  local rows="" t0=$SECONDS
  while [ $((SECONDS-t0)) -lt "$dur" ]; do
    local pw d l p psv prc wrc
    pw=$(A shell dumpsys power 2>&1); wrc=$?
    if [ "$wrc" = 0 ] && [ -n "$pw" ]; then d=$(echo "$pw" | disp_state); l=$(echo "$pw" | prox_lock_held); else d=""; l=0; fi
    psv=$(A shell dumpsys sensorservice 2>&1); prc=$?
    # an unreadable sensor dump makes the whole sample unreadable ("?"), not a wrong state
    if sv_ok "$prc" "$psv"; then p=$(echo "$psv" | prox_last | prox_class); else p=unknown; d=""; fi
    printf '%3ds display=%s proxlock=%s prox=%s\n' $((SECONDS-t0)) "${d:-?}" "$l" "$p"
    rows="$rows$((SECONDS-t0)) ${d:-?} $l $p
"
    sleep "${PROX_B_STEP:-1}"
  done
  printf '%s' "$rows" | b_verdict
  # prox events are shown above; FAIL with lock held and off=0 means the sensor/HAL (#225) rather than Telecom.
}

case "${1:-}" in
  a) doha_guard || exit 2; part_a; exit $? ;;
  b) doha_guard || exit 2; part_b "${2:-90}"; exit $? ;;
  selftest) doha_int_default "$@"; T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP
    selftest; exit $? ;;
  *) sed -n '2,19p' "$0"; exit 2 ;;
esac
