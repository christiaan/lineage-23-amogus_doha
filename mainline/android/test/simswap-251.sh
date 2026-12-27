#!/bin/bash
# Guided SIM hot-swap check (doha_android#251). The owner only handles the SIM tray;
# this script waits, polls the phone and prints PASS/FAIL per step.
# Use the DataSIM only, never othersim (mobile data costs money, CLAUDE.md).
# Usage: simswap-251.sh [outdir]     (only the test unit <test-unit> is driven)
#        simswap-251.sh selftest     (fake adb, no phone; checks the data-off guards)
# Mobile data rules (owner: with othersim it costs money, never even briefly):
# - the script never enables data; it only switches it off and verifies that;
# - a phone-side guard (detached sh) keeps data off while the operator is not
#   DataSIM, also while this script waits for Enter or after adb is lost;
# - only the operator name "DataSIM" is allowed, per SIM slot (allowlist);
# - EXIT/INT/TERM/HUP switch data off and verify it; "Mobile data was turned off"
#   is printed only after that verification passed.
set -u
. "$(dirname "$0")/../lib/doha-test.sh"
doha_int_default "$@"   # a backgrounded or nohup run ignores INT/HUP otherwise; before any trap
nap=${SIMSWAP_NAP:-3}; settle=${SIMSWAP_SETTLE:-16}   # overridable for the selftest
glife=${SIMSWAP_GUARD_SECS:-3600}                     # phone-side guard lifetime (bounded)
gtick=${SIMSWAP_GUARD_TICK:-3}
# #256: glife/gtick is the phone-side loop bound in a 32-bit shell (`[ $i -lt $2 ]`). Over 8 digits, 0 or
# text would wrap or divide by zero and the guard would end at once, so refuse before anything is touched.
for v in glife gtick; do
  eval "x=\$$v"
  case $x in ''|*[!0-9]*|?????????*|0|0?*) echo "REFUSED: $v='$x' must be 1..99999999 with no leading zero (SIMSWAP_GUARD_SECS/TICK; the phone shell is 32-bit, #256)" >&2; exit 2 ;; esac
done
[ "$glife" -ge "$gtick" ] || { echo "REFUSED: SIMSWAP_GUARD_SECS=$glife is below SIMSWAP_GUARD_TICK=$gtick (the guard would run 0 loops)" >&2; exit 2; }
# Allowlist verdict, shared by the host and the phone-side guard (POSIX sh only,
# no single quotes). sim_verdict <gsm.sim.state> <gsm.sim.operator.alpha>, both
# comma-separated per slot. 0 = allowed (every present SIM is DataSIM, or all slots
# empty), 1 = unknown yet (state unreadable, or a SIM is present with no operator
# name), 2 = denied (any slot names an operator other than DataSIM: othersim, unknown).
SIMLIB='sim_verdict() {
 st=$1; op=$2; w=0
 [ -n "$st" ] || return 1
 while :; do
  s=${st%%,*}; o=${op%%,*}
  [ -z "$o" ] || [ "$o" = DataSIM ] || return 2
  [ "$s" = ABSENT ] || [ -n "$o" ] || w=1
  case $st$op in *,*) ;; *) break;; esac
  case $st in *,*) st=${st#*,};; *) st=;; esac
  case $op in *,*) op=${op#*,};; *) op=;; esac
 done
 return $w
}'
# Phone-side guard body: $1 = flag file, $2 = max loops. Runs while the flag exists.
GUARD='echo alive > "$1" || exit 1
i=0
while [ -e "$1" ] && [ "$i" -lt "$2" ]; do
 sim_verdict "$(getprop gsm.sim.state)" "$(getprop gsm.sim.operator.alpha)"
 if [ $? -ne 0 ]; then settings put global device_provisioning_mobile_data 0; svc data disable; fi
 sleep '"$gtick"'; i=$((i+1))
done
rm -f "$1"'
eval "$SIMLIB"
selftest() {
  local T d bad=0 rc g
  T=$(mktemp -d "${TMPDIR:-/tmp}/simswap-selftest.XXXXXX") || exit 1
  chmod 700 "$T"; mkdir "$T/bin"
  cat > "$T/bin/adb" <<'FAKE'
#!/bin/bash
# fake adb: state in $FAKE (op, conn, sticky, gone, swap_at, dataup_at, cr, lag, states,
# guard = phone-side guard running, guarddead = guard never acts, noguard = cannot start)
d=$FAKE; echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
[ -e "$d/lag" ] && sleep 0.2
n=$(( $(cat "$d/n" 2>/dev/null || echo 0) + 1 )); echo $n > "$d/n"
cr=; [ -e "$d/cr" ] && cr=$'\r'
opnow() { if [ -e "$d/swap_at" ] && [ "$n" -ge "$(cat "$d/swap_at")" ]; then echo othersim; else cat "$d/op"; fi; }
# the guard acts at each call while the operator is not DataSIM (time is call-driven here;
# the guard script itself is run for real in the selftest below)
if [ -e "$d/guard" ] && [ ! -e "$d/guarddead" ] && [ "$(opnow)" != DataSIM ]; then
  echo GUARD >> "$d/guardlog"; [ -e "$d/sticky" ] || rm -f "$d/conn"; fi
[ -e "$d/dataup_at" ] && [ "$n" -ge "$(cat "$d/dataup_at")" ] && touch "$d/conn"
[ "$1" = devices ] && { printf 'List of devices attached\nTESTUNIT01\tdevice\n'; exit 0; }   # the serial guard
[ "$1" = get-state ] && { [ -e "$d/gone" ] && exit 1; echo "device$cr"; exit 0; }
[ -e "$d/gone_at" ] && [ "$n" -ge "$(cat "$d/gone_at")" ] && touch "$d/gone"
[ -e "$d/gone" ] && { echo "error: no devices/emulators found" >&2; exit 1; }
[ "$1" = shell ] || exit 0; shift
case "$*" in *"svc data enable"*) echo "ENABLE" >> "$d/enabled";; esac
case "$*" in
 "getprop gsm.sim.operator.alpha; getprop gsm.sim.state")
   echo "$(opnow)$cr"; echo "$(head -n1 "$d/states")$cr";;
 "getprop gsm.sim.operator.alpha") echo "$(opnow)$cr";;
 "getprop gsm.sim.state")
   l=$(head -n1 "$d/states"); [ "$(wc -l < "$d/states")" -gt 1 ] && sed -i 1d "$d/states"; echo "$l$cr";;
 "cat /proc/sys/kernel/random/boot_id")
   if [ -e "$d/reboot_at" ] && [ "$n" -ge "$(cat "$d/reboot_at")" ]; then echo "bbbb$cr"; else echo "aaaa$cr"; fi;;
 "service list") [ -e "$d/noradio" ] || echo "12  android.hardware.radio.sim.IRadioSim/slot1: [x]$cr";;
 "svc data disable"|"settings put global device_provisioning_mobile_data 0; svc data disable")
   echo "DISABLE" >> "$d/disabled"; [ -e "$d/sticky" ] || rm -f "$d/conn";;
 *GUARD_STARTED*) [ -e "$d/noguard" ] || { touch "$d/guard"; echo "GUARD_STARTED"; };;
 "cat /data/local/tmp/simswap251-"*) [ -e "$d/guard" ] && echo "alive$cr";;
 "rm -f /data/local/tmp/simswap251-"*) rm -f "$d/guard";;
 "dumpsys connectivity") if [ -e "$d/conn" ]; then echo "  NetworkAgentInfo{ ni{MOBILE[LTE] CONNECTED/CONNECTED} }$cr"; else echo "  NetworkAgentInfo{ ni{MOBILE[LTE] DISCONNECTED/DISCONNECTED} }$cr"; fi;;
 "ip addr") printf '2: wlan0: <UP>\r\n'; [ -e "$d/conn" ] && printf '5: rmnet_data0: <UP>\r\n    inet 10.1.2.3/30\r\n'; true;;
esac
exit 0
FAKE
  chmod +x "$T/bin/adb"
  prep() { # prep <name>: fresh case dir with DataSIM and the default state sequence
    d=$T/$1; mkdir -p "$d"; : > "$d/log"; echo DataSIM > "$d/op"
    printf '%s\n' READY ABSENT ABSENT READY READY ABSENT ABSENT READY READY > "$d/states"
  }
  fakeenv() { FAKE=$d DOHA_SIM_WAIT=3 DOHA_POLL=1 PATH=$T/bin:$PATH SIMSWAP_NAP=1 SIMSWAP_SETTLE=0 "$@"; }
  run() { # run <name> <expected rc> <expect disabled yes|no> [setup cmds...]
    local name=$1 want=$2 wantdis=$3; shift 3
    prep "$name"
    ( cd "$d"; eval "$@" )
    fakeenv timeout 60 bash "$0" "$d/out" < <(yes '') > "$d/stdout" 2>&1
    rc=$?
    local ok=1
    [ "$rc" = "$want" ] || ok=0
    [ -e "$d/enabled" ] && ok=0                       # never "svc data enable"
    if [ "$wantdis" = yes ]; then [ -e "$d/disabled" ] || ok=0; fi
    # the claim "turned off" must be true: printed iff the data check passed after it
    if grep -q "Mobile data was turned off" "$d/stdout"; then [ -e "$d/conn" ] && ok=0; fi
    if [ "$ok" = 1 ]; then echo "selftest PASS: $name (rc=$rc)"; else echo "selftest FAIL: $name (rc=$rc, want $want)"; tail -5 "$d/stdout"; bad=1; fi
  }
  expect() { # expect <name> <grep -E pattern> [-v]: check a case's stdout
    if [ "${3:-}" = -v ]; then ! grep -Eq "$2" "$T/$1/stdout"; else grep -Eq "$2" "$T/$1/stdout"; fi \
      || { echo "selftest FAIL: $1 stdout ${3:-} /$2/"; bad=1; }
  }
  sigrun() { # sigrun <name> <signal> <rc> <plain|nohup> [twice] [setup]: signal at the Enter prompt
    local name=$1 sig=$2 want=$3 mode=$4 two=${5:-} setup=${6:-} pid i ok=1
    prep "$name"; ( cd "$d"; eval "$setup" )
    [ -n "$two" ] && touch "$d/lag"
    mkfifo "$d/in"; exec 7<>"$d/in"
    # exec, so $! is the script itself and the signal reaches it (a function call would fork a subshell)
    if [ "$mode" = nohup ]; then ( export FAKE=$d DOHA_SIM_WAIT=3 DOHA_POLL=1 PATH=$T/bin:$PATH SIMSWAP_NAP=1 SIMSWAP_SETTLE=0; exec nohup bash "$0" "$d/out" ) <&7 > "$d/stdout" 2>&1 &
    else ( export FAKE=$d DOHA_SIM_WAIT=3 DOHA_POLL=1 PATH=$T/bin:$PATH SIMSWAP_NAP=1 SIMSWAP_SETTLE=0; exec bash "$0" "$d/out" ) <&7 > "$d/stdout" 2>&1 & fi
    pid=$!
    for i in $(seq 1 150); do grep -q '^>>> ' "$d/stdout" 2>/dev/null && break; sleep 0.2; done
    grep -q '^>>> ' "$d/stdout" || { ok=0; echo "selftest FAIL: $name never reached the prompt"; }
    kill -"$sig" "$pid" 2> /dev/null; [ -n "$two" ] && { sleep 0.3; kill -"$sig" "$pid" 2> /dev/null; kill -INT "$pid" 2> /dev/null; }
    for i in $(seq 1 100); do kill -0 "$pid" 2> /dev/null || break; sleep 0.3; done
    kill -0 "$pid" 2> /dev/null && { ok=0; kill -KILL "$pid"; echo "selftest FAIL: $name did not exit"; }
    wait "$pid"; rc=$?; exec 7<&-
    [ "$rc" = "$want" ] || ok=0
    [ -e "$d/disabled" ] || ok=0; [ -e "$d/enabled" ] && ok=0
    grep -q "Mobile data was turned off" "$d/stdout" || ok=0
    [ -e "$d/guard" ] || [ -n "$setup" ] || ok=0     # the guard stays after an abnormal end
    if [ "$ok" = 1 ]; then echo "selftest PASS: $name (rc=$rc)"; else echo "selftest FAIL: $name (rc=$rc, want $want)"; tail -5 "$d/stdout"; bad=1; fi
  }
  run datasim 0 yes
  run datasim-crlf-lag 0 yes 'touch cr lag'
  run empty-op-sim-present 3 yes ': > op'
  run comma-op-sim-present 3 yes 'echo , > op'
  run unknown-op 3 yes 'echo SomeCarrier > op'
  run othersim 3 yes 'echo othersim > op'
  run othersim-dual-slot 3 yes 'echo DataSIM,othersim > op'
  run othersim-data-up-sticky 3 yes 'echo othersim > op; touch conn sticky'
  run swap-midrun 3 yes 'echo 60 > swap_at'
  run data-up-after-swap 3 yes 'echo 60 > swap_at; echo 60 > dataup_at'
  run data-up-after-swap-guard-dead 3 yes 'echo 60 > swap_at; echo 60 > dataup_at; touch guarddead'
  run disconnect 2 no 'touch gone'
  run disconnect-midrun 2 yes 'echo 50 > gone_at'
  run datasim-data-up 0 yes 'touch conn'
  run datasim-data-up-sticky 1 yes 'touch conn sticky'
  run reboot-happened 1 yes 'echo 80 > reboot_at'
  run radio-gone 1 yes 'touch noradio'
  run guard-cannot-start 2 no 'touch noguard'
  expect reboot-happened "FAIL: .*rebooted"
  expect radio-gone "FAIL: .*radio"
  expect othersim "Mobile data was turned off \(verified"
  expect othersim-dual-slot "Mobile data was turned off \(verified"
  expect unknown-op "Mobile data was turned off \(verified"
  expect othersim-data-up-sticky "NOT verified" ; expect othersim-data-up-sticky "Mobile data was turned off" -v
  expect disconnect-midrun "NOT verified" ; expect disconnect-midrun "Mobile data was turned off" -v
  expect disconnect "NOT verified"
  expect guard-cannot-start "guard" ; expect guard-cannot-start ">>> " -v
  expect datasim "ALL PASS"; expect datasim "Mobile data was turned off \(verified"
  expect datasim-data-up-sticky "FAIL: .*data" ; expect datasim-data-up-sticky "ALL PASS" -v
  # provisioning flag set before the prompt and again after the swap
  [ "$(grep -c 'device_provisioning_mobile_data 0' "$T/datasim/log")" -ge 4 ] || { echo "selftest FAIL: provisioning flag not set repeatedly"; bad=1; }
  # the guard is removed at a clean end and left running after an abort
  [ -e "$T/datasim/guard" ] && { echo "selftest FAIL: guard left after a clean end"; bad=1; }
  [ -e "$T/swap-midrun/guard" ] || { echo "selftest FAIL: guard removed after an abort"; bad=1; }
  # real signals at the Enter prompt (data must be switched off and verified; a second signal is ignored)
  sigrun sig-int INT 130 plain; sigrun sig-term TERM 143 plain; sigrun sig-hup HUP 129 plain
  sigrun sig-int-nohup INT 130 nohup; sigrun sig-hup-nohup HUP 129 nohup
  sigrun sig-term-twice TERM 143 plain twice
  sigrun sig-term-data-up TERM 143 plain "" 'touch conn'
  # phone-side guard script run for real (dash), with fake getprop/svc/settings
  P=$T/phone; mkdir -p "$P/bin"
  printf '#!/bin/sh\ncase "$1" in gsm.sim.state) cat "$P/st";; gsm.sim.operator.alpha) cat "$P/op";; esac\n' > "$P/bin/getprop"
  printf '#!/bin/sh\necho "svc $*" >> "$P/calls"; rm -f "$P/conn"\n' > "$P/bin/svc"
  printf '#!/bin/sh\necho "settings $*" >> "$P/calls"\n' > "$P/bin/settings"
  printf '#!/bin/sh\nexec /bin/sleep 0.1\n' > "$P/bin/sleep"
  chmod +x "$P"/bin/*
  guardcase() { # guardcase <name> <state> <operator> <want act yes|no>
    rm -f "$P/calls" "$P/flag"; printf '%s\n' "$2" > "$P/st"; printf '%s\n' "$3" > "$P/op"; : > "$P/flag"; touch "$P/conn"
    P=$P PATH=$P/bin:$PATH setsid sh -c "$SIMLIB
$GUARD" sh "$P/flag" 1000 > /dev/null 2>&1 < /dev/null &
    g=$!; sleep 1.2
    [ "$(cat "$P/flag" 2>/dev/null)" = alive ] || { echo "selftest FAIL: guard $1 did not write alive to its flag"; bad=1; }
    local act=no; [ -e "$P/conn" ] || act=yes
    if [ "$act" = yes ]; then grep -q 'svc data disable' "$P/calls" && grep -q 'device_provisioning_mobile_data 0' "$P/calls" || { echo "selftest FAIL: guard $1 lacks flag+disable calls"; bad=1; }
    else [ ! -e "$P/calls" ] || { echo "selftest FAIL: guard $1 acted on an allowed SIM"; bad=1; }; fi
    rm -f "$P/flag"; sleep 0.5
    if kill -0 "$g" 2> /dev/null; then echo "selftest FAIL: guard $1 still running after flag removal"; kill "$g"; bad=1; fi
    if [ "$act" = "$4" ]; then echo "selftest PASS: guard $1"; else echo "selftest FAIL: guard $1 (acted=$act, want $4)"; bad=1; fi
  }
  guardcase datasim READY DataSIM no
  guardcase absent ABSENT '' no
  guardcase absent-dual ABSENT,ABSENT , no
  guardcase othersim READY othersim yes
  guardcase empty-with-sim READY '' yes
  guardcase comma-with-sim READY , yes
  guardcase dual-othersim READY,READY DataSIM,othersim yes
  guardcase dual-second-empty READY,READY DataSIM, yes
  guardcase unknown-op READY Carrier yes
  guardcase unreadable-state '' DataSIM yes
  guardcase lingering-op ABSENT othersim yes
  # bounded lifetime: a guard that nobody stops ends by itself and removes its flag
  rm -f "$P/calls"; printf 'READY\n' > "$P/st"; echo DataSIM > "$P/op"; : > "$P/flag"
  P=$P PATH=$P/bin:$PATH timeout 10 sh -c "$SIMLIB
$GUARD" sh "$P/flag" 5 || { echo "selftest FAIL: guard lifetime not bounded"; bad=1; }
  [ -e "$P/flag" ] && { echo "selftest FAIL: guard left its flag"; bad=1; } || echo "selftest PASS: guard lifetime bounded"
  # the guard text must not hold a single quote (it is wrapped in one for the phone)
  case $SIMLIB$GUARD in *\'*) echo "selftest FAIL: single quote in guard text"; bad=1;; esac
  # #256: a guard lifetime or tick that would wrap, divide by zero or run 0 loops is refused before
  # any adb call (run under bash, 64-bit: the guard is the digit count)
  mkdir -p "$T/b32"; printf '#!/bin/sh\necho "$*" >> "%s/b32/calls"\nexit 1\n' "$T" > "$T/b32/adb"; chmod +x "$T/b32/adb"
  for ev in SIMSWAP_GUARD_SECS=3000000000 SIMSWAP_GUARD_SECS=99999999999 SIMSWAP_GUARD_TICK=0 SIMSWAP_GUARD_TICK=x SIMSWAP_GUARD_SECS=2 SIMSWAP_GUARD_SECS=0100 SIMSWAP_GUARD_TICK=08; do
    rm -f "$T/b32/calls"
    env "$ev" PATH="$T/b32:$PATH" timeout -k 2 20 bash "$0" "$T/b32/out" > /dev/null 2>&1; rc=$?
    [ "$rc:$(cat "$T/b32/calls" 2> /dev/null | wc -l)" = 2:0 ] && echo "selftest PASS: $ev refused (rc 2, no adb call)" || { echo "selftest FAIL: $ev gave rc $rc / adb calls"; bad=1; }
  done
  # a non-test serial is refused before any adb call
  DOHA_PASS=0 DOHA_FAIL=0; doha_refusal_case simswap-251 "$0" "$T/refuse-out" || bad=1
  rm -rf "$T"
  [ $bad = 0 ] && echo "selftest: ALL PASS"
  exit $bad
}
[ "${1:-}" = selftest ] && selftest
doha_guard || exit 2   # only the test unit; before any adb call but `devices`
out=${1:-simswap-251-$(date +%Y%m%d-%H%M%S)}
mkdir -p "$out"
fail=0 finished=0 guard_on=0
flag=/data/local/tmp/simswap251-$(date +%s)-$$.flag
AT=${SIMSWAP_AT:-20}
sh() { AT=$AT doha_sh "$@"; }          # adb shell under timeout -k 2, CRs removed
nap_() { sleep "$1" & wait $!; }        # interruptible by a trapped signal
data_off_cmd() { AT=$AT doha_data_off; }  # provisioning flag 0 + svc data disable
data_is_off() { AT=60 doha_data_check > /dev/null; }  # unknown counts as up
# Verified data off: disable, check; a few tries since the network may take a moment to drop.
verify_off() {
  local i
  for i in 1 2 3; do
    data_off_cmd || true
    data_is_off && return 0
    nap_ "${DOHA_POLL:-2}"
  done
  return 1
}
cleanup() { # EXIT trap: $1 = exit status
  local rc=$1 ok=0
  trap '' INT TERM HUP EXIT   # a second signal must not cut the data-off short
  if verify_off; then
    ok=1
    echo "Mobile data was turned off (verified: no MOBILE CONNECTED/CONNECTING, no global address on rmnet_data*)."
  else
    echo "FAIL: mobile data NOT verified off (phone unreachable or data still up). Run: adb -s $DOHA_S shell svc data disable"
    [ "$guard_on" = 1 ] && echo "The phone-side guard keeps data off while the operator is not DataSIM, for at most $glife s."
    [ "$rc" = 0 ] && rc=4
  fi
  if [ "$finished" = 1 ] && [ $ok = 1 ] && [ "$guard_on" = 1 ]; then
    sh rm -f "$flag" > /dev/null 2>&1   # clean end: the guard stops by itself within a tick
  elif [ "$guard_on" = 1 ]; then
    echo "Phone-side guard left running (stops by itself within $glife s)."
  fi
  if [ "$finished" = 1 ] && [ $rc = 0 ]; then echo "ALL PASS (logs in $out)"
  elif [ "$finished" = 1 ]; then echo "SOME STEPS FAILED (logs in $out)"; fi
  exit $rc
}
trap 'cleanup $?' EXIT
trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
abort() { echo "ABORT: ${*:2}"; exit "$1"; }   # the EXIT trap switches data off and verifies it
# Without a phone we cannot verify data, so stop (the EXIT trap still tries, the guard keeps going)
need_phone() { doha_adb_up || abort 2 "$1: phone not reachable (adb). Mobile data state unknown, check it by hand."; }
state() { sh getprop gsm.sim.state; }
# sim_read: sets ops and sts from one adb call (non-zero when adb failed)
sim_read() {
  local r; r=$(sh 'getprop gsm.sim.operator.alpha; getprop gsm.sim.state') || return 1
  ops=$(printf '%s\n' "$r" | sed -n 1p); sts=$(printf '%s\n' "$r" | sed -n 2p)
}
# Never run on any SIM but DataSIM (mobile data costs money): data off, then abort
check_sim() { # check_sim <when>
  local dl v; dl=$(( $(date +%s) + ${DOHA_SIM_WAIT:-30} ))
  need_phone "$1"
  while :; do
    data_off_cmd || true
    sim_read || need_phone "$1"
    sim_verdict "$sts" "$ops"; v=$?
    [ $v = 0 ] && return 0
    [ $v = 2 ] && abort 3 "$1: the SIM in the phone is '$ops' (state '$sts'), not DataSIM. Use the DataSIM only."
    [ "$(date +%s)" -ge "$dl" ] && abort 3 "$1: a SIM is present but its operator name is empty or unreadable (operator '$ops', state '$sts')."
    nap_ "${DOHA_POLL:-2}"
  done
}
start_guard() {
  local r i
  r=$(sh "F=$flag; : > \$F || exit 1; ( nohup setsid sh -c '$SIMLIB
$GUARD' sh \$F $((glife / gtick)) > /dev/null 2>&1 < /dev/null & ); echo GUARD_STARTED") || true
  case $r in *GUARD_STARTED*) ;; *) abort 2 "cannot start the phone-side data guard on the phone (needs root adb shell): $r" ;; esac
  guard_on=1
  for i in 1 2 3 4 5; do
    [ "$(sh cat "$flag")" = alive ] && return 0
    nap_ 1
  done
  abort 2 "the phone-side data guard did not report alive"
}
# state_match <regex> <states>: removal (ABSENT) wants every slot absent, otherwise any slot
state_match() {
  local re=$1 s any=0 all=1; [ -n "$2" ] || return 1
  for s in ${2//,/ }; do if [[ $s =~ ^($re)$ ]]; then any=1; else all=0; fi; done
  if [ "$re" = ABSENT ]; then [ $all = 1 ]; else [ $any = 1 ]; fi
}
# wait_state <regex> <seconds>
wait_state() {
  local t=$2 s
  while [ "$t" -gt 0 ]; do
    check_sim "while waiting for the SIM state"   # also switches data off each round
    s=$(state); state_match "$1" "$s" && return 0
    nap_ "$nap"; t=$((t-nap))
  done
  return 1
}
step() { # step <name> <prompt> <regex> <wait>
  check_sim "before step $1"
  echo ">>> $2 Press Enter when done."
  read -r _ || abort 2 "stdin closed while waiting for Enter at step $1"
  check_sim "after step $1 (SIM changed)"
  echo "waiting up to $4 s (> 15 s on purpose: the modem flips state late)..."
  nap_ "$settle"
  r=FAIL
  if wait_state "$3" "$4"; then r=PASS; else fail=1; fi
  s=$(state)
  echo "$r: $1 (gsm.sim.state=$s)"
  { date; echo "state=$s"; sh dumpsys telephony.registry | grep -iE 'mCallState|SimState|CardState'; } >> "$out/$1.txt"
  sh logcat -d -t 400 | grep -iE 'onIccSwap|hotswap|CARD_IO_ERROR|radio-hal' > "$out/$1-logcat.txt"
  if grep -q "reboot\|restart" "$out/$1-logcat.txt" && grep -qi "prompt" "$out/$1-logcat.txt" \
     && ! grep -qi "don't prompt" "$out/$1-logcat.txt"; then echo "FAIL: $1 restart prompt seen"; fail=1; fi
  # SIM state must never be CARD_IO_ERROR after removal
  if echo "$s" | grep -q CARD_IO_ERROR; then echo "FAIL: $1 shows CARD_IO_ERROR"; fail=1; fi
  [ "$(sh cat /proc/sys/kernel/random/boot_id)" = "$boot0" ] || { echo "FAIL: $1 phone rebooted (boot_id changed)"; fail=1; }
  sh service list | grep -q 'android.hardware.radio' || { echo "FAIL: $1 radio HAL service not listed"; fail=1; }
  # data up: switch it off right here and look again; still up is a FAIL
  data_is_off || { verify_off || { echo "FAIL: $1 mobile data is up and svc data disable did not take it down"; fail=1; }; }
}
doha_adb_up || { echo "no phone"; exit 2; }
check_sim "at start"
data_off_cmd || true   # flag + disable before the guard and before any prompt
start_guard
echo "start state: $(state); operator: $(sh getprop gsm.sim.operator.alpha)"
boot0=$(sh cat /proc/sys/kernel/random/boot_id)
[ -n "$boot0" ] || { echo "FAIL: cannot read boot_id, the reboot check would be meaningless"; exit 1; }
timeout -k 2 20 adb -s "$DOHA_S" logcat -c < /dev/null > /dev/null 2>&1
step 1-removed "Pull the SIM tray, take the SIM out, put the tray back." "ABSENT" 60
step 2-inserted "Put the DataSIM in and push the tray in." "READY|LOADED" 90
data_is_off && echo "operator now: $(sh getprop gsm.sim.operator.alpha)"
step 3-removed-again "Take the SIM out once more." "ABSENT" 60
step 4-reinserted "Put the SIM back." "READY|LOADED" 90
check_sim "at the end"
finished=1
exit $fail
