#!/bin/bash
# First-boot pass/fail for the kernel hardening options (#364,
# docs/mainline/HARDENING.md, "First-boot pass/fail table"): kCFI
# (permissive) and Shadow Call Stack. Desk tool; the phone mode only reads.
#
# Usage: hardening-check.sh dmesg <file> [vmlinux [kernel-tree]]
#        hardening-check.sh phone [scs|cfi-permissive]
#        hardening-check.sh selftest
# dmesg: works on dmesg or pstore text; prints the CFI failure count, each
#   site/target pair with its count (both the "(target: ...)" and the
#   "(no target information)" form), SCS and Oops - CFI lines, and a final
#   VERDICT line (PASS only with zero of all three, and only on a log that is
#   proof: an empty file, "Operation not permitted" text or no boot marker
#   gives INCONCLUSIVE, exit 3, like phone mode). It also looks for
#   Oops/BUG/panic and the taint value, and prints the scripts/faddr2line
#   commands as text. It runs them only when
#   vmlinux AND <kernel-tree>/scripts/faddr2line exist.
# phone: only serial <test-unit> (checked with `adb devices`, nothing else
#   is touched). Pulls dmesg and /proc/config.gz, checks the CONFIG_ flags.
#   Unreadable input is INCONCLUSIVE, never PASS: adb failed or timed out,
#   dmesg empty or "Operation not permitted" (dmesg_restrict), no boot marker
#   ("Linux version"/"Booting Linux": the ring buffer wrapped and an early CFI
#   report may be gone), no /proc/config.gz, empty tainted.
# Exit status: 0 = no FAIL, 1 = at least one FAIL, 2 = usage, 3 = INCONCLUSIVE
# (and no FAIL: a definite FAIL wins).
set -u
SERIAL=TESTUNIT01
. "$(dirname "$0")/lib/doha-test.sh"
FAILS=0 INCONCL=0 DM_INCONCL=""
inconclusive() { echo "INCONCLUSIVE  $*"; INCONCL=1; }
pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAILS=$((FAILS+1)); }
info() { echo "INFO  $*"; }

# check_dmesg <file> [vmlinux] [tree]
check_dmesg() {
  local f=$1 vml=${2:-} tree=${3:-}
  [ -r "$f" ] || { echo "cannot read $f" >&2; return 2; }
  # Same INCONCLUSIVE rules as phone mode (empty, unreadable, no boot marker).
  dmesg_proof "$f"
  local n pairs
  n=$(grep -c 'CFI failure at' "$f")
  pairs=$(grep -o 'CFI failure at .*' "$f" | sed 's/^CFI failure at //; s/; expected type.*/)/' | sort | uniq -c | sort -rn)
  if [ "$n" -eq 0 ]; then
    pass "CFI failure lines: 0"
  else
    info "CFI failure lines: $n, unique site/target pairs: $(echo "$pairs" | wc -l)"
    echo "$pairs" | sed 's/^/        /'
    fail "CFI failures: $n line(s) (verdict needs zero)"
    [ "$n" -ge 1000 ] && fail "CFI report flood ($n lines): log flood slows the phone, note the site"
    # Classify: upstream vs ours needs the kernel tree (HARDENING.md).
    info "each site: git -C <kernel-tree> log --oneline v7.4..rebase-74-all -- <file>; non-empty = our patch, FAIL for enforcing"
    # faddr2line commands: caller (at) and callee (target) symbols.
    local syms sym cmd runnable=0
    syms=$(grep -o 'CFI failure at [^ ]*\( (target: [^;]*;\)\?' "$f" \
      | sed 's/^CFI failure at //; s/ (target: / /; s/;$//' | tr ' ' '\n' | grep '+0x' | sort -u)
    [ -n "$vml" ] && [ -f "$vml" ] && [ -n "$tree" ] && [ -x "$tree/scripts/faddr2line" ] && runnable=1
    for sym in $syms; do
      cmd="$tree/scripts/faddr2line ${vml:-<vmlinux>} $sym"
      [ -z "$tree" ] && cmd="scripts/faddr2line ${vml:-<vmlinux>} $sym"
      echo "        $cmd"
      [ $runnable -eq 1 ] && "$tree/scripts/faddr2line" "$vml" "$sym" 2>&1 | sed 's/^/          /'
    done
    [ $runnable -eq 0 ] && info "faddr2line not run (needs vmlinux and a kernel tree with scripts/faddr2line)"
  fi
  # Enforcing failure: CFI oops
  local oc; oc=$(grep -c 'Oops - CFI' "$f")
  if [ "$oc" -gt 0 ]; then
    fail "enforcing CFI failure (Oops - CFI) x$oc: CFI_PERMISSIVE unset or not applied"
    grep 'Oops - CFI' "$f" | head -3 | sed 's/^/        /'
  fi
  # SCS
  local scs
  scs=$(grep -c 'corrupted shadow stack' "$f")
  if [ "$scs" -eq 0 ]; then pass "SCS: no 'corrupted shadow stack'"
  else fail "SCS: 'corrupted shadow stack' x$scs (shadow stack end magic overwritten at task free)"
    grep 'corrupted shadow stack' "$f" | head -3 | sed 's/^/        /'; fi
  # Other oops/bug/panic (CFI oops already reported above)
  local bad
  bad=$(grep -E 'Internal error: Oops|BUG:|Kernel panic' "$f" | grep -vc 'Oops - CFI')
  if [ "$bad" -eq 0 ]; then pass "no Oops/BUG:/Kernel panic"
  else fail "Oops/BUG:/Kernel panic x$bad (compare with the p1222c baseline)"; grep -E 'Internal error: Oops|BUG:|Kernel panic' "$f" | grep -v 'Oops - CFI' | head -3 | sed 's/^/        /'; fi
  # Taint: flags after "Tainted:" in WARNING/Oops banners.
  local flags
  flags=$(grep -o 'Tainted: [A-Z_ ]*' "$f" | sed 's/Tainted: //' | tr -d ' G_\n')
  flags=$(echo "$flags" | fold -w1 | sort -u | tr -d '\n')
  taint_verdict "$flags" "$n"
  if [ "$n" -eq 0 ] && [ "$scs" -eq 0 ] && [ "$oc" -eq 0 ] && [ -n "$DM_INCONCL" ]; then
    inconclusive "$DM_INCONCL"
    echo "VERDICT: INCONCLUSIVE ($DM_INCONCL)"
  elif [ "$n" -eq 0 ] && [ "$scs" -eq 0 ] && [ "$oc" -eq 0 ]; then
    echo "VERDICT: PASS (CFI failures 0, SCS corruption 0, Oops - CFI 0)"
  else
    echo "VERDICT: FAIL (CFI failures $n, SCS corruption $scs, Oops - CFI $oc)"
  fi
}
# phone mode: is the dmesg text proof of anything? Sets DM_INCONCL (reason) if not.
dmesg_proof() {
  local f=$1
  DM_INCONCL=""
  if [ ! -s "$f" ]; then DM_INCONCL="dmesg empty"
  # real logs hold init lines like "failed: Permission denied": only a file with no
  # timestamped kernel line at all is an error message
  elif ! grep -qE '^\[ *[0-9]+\.[0-9]+\]' "$f" && grep -qiE 'operation not permitted|permission denied|klogctl' "$f"; then DM_INCONCL="dmesg not readable (dmesg_restrict? needs adb root)"
  elif ! grep -qE 'Linux version|Booting Linux' "$f"; then DM_INCONCL="no boot marker in dmesg, the ring buffer wrapped: an early CFI report may be gone"; fi
}

# taint_verdict <letters> <cfi count>: W is fine only with a CFI report.
taint_verdict() {
  local flags=$1 n=$2 other
  other=${flags//W/}
  if [ -z "$flags" ]; then pass "taint: none seen in banners"
  elif [ -n "$other" ]; then fail "taint flags '$flags': only W (with a CFI report) is allowed, unless p1222c has the same"
  elif [ "$n" -gt 0 ]; then pass "taint: W with $n CFI report(s)"
  else fail "taint W without a CFI report (some other WARNING; see the log)"; fi
}

# check_config <config text file> [profile]
check_config() {
  local c=$1 prof=${2:-} v
  has() { grep -q "^CONFIG_$1=y" "$c"; }
  if [ -z "$prof" ]; then if has CFI || has CFI_CLANG; then prof=cfi-permissive; else prof=scs; fi; fi
  info "profile: $prof"
  has SHADOW_CALL_STACK && pass "CONFIG_SHADOW_CALL_STACK=y" || fail "CONFIG_SHADOW_CALL_STACK not set"
  has DYNAMIC_SCS && fail "CONFIG_DYNAMIC_SCS set (not expected)" || pass "CONFIG_DYNAMIC_SCS unset"
  if [ "$prof" = scs ]; then
    if has CFI || has CFI_CLANG; then fail "CONFIG_CFI set in the SCS-only profile"; else pass "CONFIG_CFI(_CLANG) unset"; fi
  else
    if has CFI || has CFI_CLANG; then pass "CONFIG_CFI(_CLANG)=y"; else fail "CONFIG_CFI(_CLANG) not set"; fi
    has CFI_PERMISSIVE && pass "CONFIG_CFI_PERMISSIVE=y" || fail "CONFIG_CFI_PERMISSIVE not set (a CFI failure would panic)"
    has CFI_ICALL_NORMALIZE_INTEGERS && pass "CONFIG_CFI_ICALL_NORMALIZE_INTEGERS=y" || fail "CONFIG_CFI_ICALL_NORMALIZE_INTEGERS not set"
  fi
  for v in RUST ANDROID_BINDER_IPC_RUST; do
    has $v && pass "CONFIG_$v=y" || fail "CONFIG_$v not set (Rust binder must stay)"
  done
}

phone() {
  command -v adb >/dev/null || { echo "adb not found" >&2; return 2; }
  doha_guard "$SERIAL" || return 2
  local d; d=$(mktemp -d) || return 2
  local t=""
  if doha_sh_out 'dmesg 2>&1' > "$d/dmesg.txt"; then dmesg_proof "$d/dmesg.txt"
  else : > "$d/dmesg.txt"; DM_INCONCL="adb failed reading dmesg"; fi
  if doha_sh_out 'zcat /proc/config.gz 2>&1' > "$d/config" && grep -q '^CONFIG_' "$d/config"; then check_config "$d/config" "${1:-}"
  else inconclusive "no /proc/config.gz (adb failed, unreadable or empty)"; fi
  if [ -n "$DM_INCONCL" ] && ! grep -q . "$d/dmesg.txt"; then
    inconclusive "$DM_INCONCL"; echo "VERDICT: INCONCLUSIVE ($DM_INCONCL)"
  else check_dmesg "$d/dmesg.txt"; fi
  t=$(doha_sh_out 'cat /proc/sys/kernel/tainted 2>&1' | tr -d '\r ')
  case $t in
    ''|*[!0-9]*) inconclusive "tainted unreadable ('${t:-empty}')" ;;
    0) pass "tainted: 0" ;;
    512) local n; n=$(grep -c 'CFI failure at' "$d/dmesg.txt")
      [ "$n" -gt 0 ] && pass "tainted: 512 (W) with $n CFI report(s)" || fail "tainted: 512 without a CFI report" ;;
    *) fail "tainted: $t (only 0, or 512 with a CFI report; unless p1222c has it too)" ;;
  esac
  info "saved in $d (dmesg.txt, config)"
}

# fake adb for phone mode: files in $1: dmesg config tainted, gone (adb fails)
hc_fake() {
  mkdir -p "$1/bin"
  cat > "$1/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")")
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\nTESTUNIT01\tdevice\r\n\r\n'; exit 0 ;; shell) shift ;; *) exit 0 ;; esac
[ -e "$d/gone" ] && { echo "error: closed" >&2; exit 1; }
c="$*"; c=${c%"; echo DOHA_EOT"}
case $c in
dmesg*) cat "$d/dmesg" 2>/dev/null ;;
zcat*) cat "$d/config" 2>/dev/null ;;
*tainted*) cat "$d/tainted" 2>/dev/null ;;
esac
echo DOHA_EOT
FAKE
  chmod +x "$1/bin/adb"
}

selftest() {
  local d rc=0; d=$(mktemp -d) || return 1
  ST_TMP=$d; trap 'rm -rf "$ST_TMP"' EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
  local W='WARNING: kernel/cfi.c:30 at report_cfi_failure
CPU: 1 PID: 1 Comm: swapper Tainted: G        W          7.4.0 #1'
  printf '[ 0.1] Booting Linux\n[ 5.0] all fine\n' > "$d/clean"
  printf '[ 9.0] CFI failure at foo_cb+0x10/0x40 (target: bar+0x0/0x20; expected type: 0x1234abcd)\n[ 9.0] %s\n' "$W" > "$d/one"
  { for i in 1 2; do printf '[ 9.%s] CFI failure at foo_cb+0x10/0x40 (target: bar+0x0/0x20; expected type: 0x1234abcd)\n' $i; done; echo "$W"; } > "$d/two"
  printf '[ 9.0] WARNING: kernel/scs.c:60\nCPU: 0 PID: 5 Comm: x Tainted: G        W          7.4.0 #1\n[ 9.0] corrupted shadow stack detected when freeing task\n' > "$d/scs"
  printf '[ 9.0] CPU: 0 PID: 5 Comm: x Tainted: P        D          7.4.0 #1\n' > "$d/taint"
  local fx; fx="$(dirname "$0")/tests/hardening-fixtures"
  printf 'CONFIG_SHADOW_CALL_STACK=y\nCONFIG_CFI=y\nCONFIG_CFI_PERMISSIVE=y\nCONFIG_CFI_ICALL_NORMALIZE_INTEGERS=y\nCONFIG_RUST=y\nCONFIG_ANDROID_BINDER_IPC_RUST=y\n' > "$d/cfg"
  grep -v 'CFI' "$d/cfg" > "$d/cfg-scs"
  exp() { # name expected-exit cmd...
    local name=$1 want=$2; shift 2
    # through run(), the same exit mapping a real `phone`/`dmesg` call uses
    FAILS=0 INCONCL=0 DM_INCONCL=""; run "$@" > "$d/out" 2>&1; local got=$?
    if [ "$got" = "$want" ]; then echo "ok   $name"; else echo "BAD  $name (exit $got, want $want)"; sed 's/^/     /' "$d/out"; rc=1; fi
  }
  exp "clean boot" 0 check_dmesg "$d/clean"
  exp "one CFI line: 1 line, 1 pair" 1 check_dmesg "$d/one"
  grep -q 'lines: 1, unique site/target pairs: 1' "$d/out" || { echo "BAD  one: counts"; rc=1; }
  exp "two identical CFI lines" 1 check_dmesg "$d/two"
  grep -q 'lines: 2, unique site/target pairs: 1' "$d/out" || { echo "BAD  two: counts (want 2 lines, 1 pair)"; rc=1; }
  grep -q 'faddr2line <vmlinux> foo_cb+0x10/0x40' "$d/out" || { echo "BAD  two: faddr2line text"; rc=1; }
  exp "SCS WARN fails" 1 check_dmesg "$d/scs"
  exp "taint P/D fails" 1 check_dmesg "$d/taint"
  exp "fixture clean boot passes" 0 check_dmesg "$fx/clean.txt"
  grep -q '^VERDICT: PASS' "$d/out" || { echo "BAD  fixture clean: verdict"; rc=1; }
  exp "fixture CFI both forms fails" 1 check_dmesg "$fx/cfi.txt"
  grep -q 'lines: 4, unique site/target pairs: 3' "$d/out" || { echo "BAD  fixture cfi: want 4 lines, 3 pairs"; rc=1; }
  grep -q '^ *2 .*ufs_cb+0x20/0x80 (target: ufs_other+0x0/0x40)' "$d/out" || { echo "BAD  fixture cfi: duplicate site count 2"; rc=1; }
  grep -q 'no target information' "$d/out" || { echo "BAD  fixture cfi: no-target form"; rc=1; }
  grep -q '^VERDICT: FAIL (CFI failures 4, SCS corruption 0, Oops - CFI 0)' "$d/out" || { echo "BAD  fixture cfi: verdict"; rc=1; }
  exp "fixture SCS lines fail" 1 check_dmesg "$fx/scs.txt"
  grep -q 'SCS corruption 2,' "$d/out" || { echo "BAD  fixture scs: want 2 lines"; rc=1; }
  exp "fixture Oops - CFI fails" 1 check_dmesg "$fx/oops-cfi.txt"
  grep -q 'Oops - CFI 1)' "$d/out" || { echo "BAD  fixture oops: count"; rc=1; }
  # file mode applies the same INCONCLUSIVE rules as phone mode
  printf '[ 10.36] all fine\n[ 11.0] still fine\n' > "$d/nomarker"
  exp "file: no boot marker is INCONCLUSIVE" 3 check_dmesg "$d/nomarker"
  grep -q 'VERDICT: INCONCLUSIVE' "$d/out" || { echo "BAD  file no marker: verdict"; rc=1; }
  grep -q 'VERDICT: PASS' "$d/out" && { echo "BAD  file no marker printed PASS"; rc=1; }
  printf '[ 0.0] Booting Linux\n[ 5.0] init: failed: Permission denied\n[ 6.0] init: failed: Operation not permitted\n' > "$d/denied-text"
  exp "file: init 'Permission denied' lines in a real log still PASS" 0 check_dmesg "$d/denied-text"
  : > "$d/empty"
  exp "file: empty is INCONCLUSIVE" 3 check_dmesg "$d/empty"
  grep -q 'VERDICT: PASS' "$d/out" && { echo "BAD  file empty printed PASS"; rc=1; }
  exp "file: good log with boot marker is PASS" 0 check_dmesg "$d/clean"
  grep -q '^VERDICT: PASS' "$d/out" || { echo "BAD  file good: verdict"; rc=1; }
  printf '[ 9.0] CFI failure at foo_cb+0x10/0x40 (target: bar+0x0/0x20; expected type: 0x1)\n' > "$d/cfi-nomarker"
  exp "file: CFI failure without boot marker still FAILs" 1 check_dmesg "$d/cfi-nomarker"
  exp "config cfi-permissive" 0 check_config "$d/cfg"
  exp "config scs-only" 0 check_config "$d/cfg-scs"
  exp "config scs-only vs cfi profile fails" 1 check_config "$d/cfg-scs" cfi-permissive
  # phone mode against a fake adb: unreadable input is never a PASS
  local oldpath=$PATH
  hc_fake "$d/ph"; PATH=$d/ph/bin:$PATH
  unset S DOHA_SERIAL ANDROID_SERIAL
  local boot='[    0.000000] Linux version 7.4.0 (x)'
  printf '%s\n[ 5.0] all fine\n' "$boot" > "$d/ph/dmesg"; cp "$d/cfg" "$d/ph/config"; echo 0 > "$d/ph/tainted"
  exp "phone: readable clean" 0 phone
  grep -q '^VERDICT: PASS' "$d/out" || { echo "BAD  phone clean: verdict"; rc=1; }
  echo 'dmesg: klogctl: Operation not permitted' > "$d/ph/dmesg"
  exp "phone: dmesg not permitted is INCONCLUSIVE" 3 phone
  grep -q 'VERDICT: PASS' "$d/out" && { echo "BAD  phone not permitted printed PASS"; rc=1; }
  : > "$d/ph/dmesg"
  exp "phone: dmesg empty is INCONCLUSIVE" 3 phone
  grep -q 'VERDICT: PASS' "$d/out" && { echo "BAD  phone empty dmesg printed PASS"; rc=1; }
  printf '[ 5.0] no boot line, ring wrapped\n' > "$d/ph/dmesg"
  exp "phone: wrapped ring is INCONCLUSIVE" 3 phone
  printf '[ 9.0] CFI failure at foo_cb+0x10/0x40 (target: bar+0x0/0x20; expected type: 0x1)\n' > "$d/ph/dmesg"
  exp "phone: CFI line without boot marker still FAILs" 1 phone
  printf '%s\n' "$boot" > "$d/ph/dmesg"; : > "$d/ph/tainted"
  exp "phone: empty tainted is INCONCLUSIVE" 3 phone
  echo 0 > "$d/ph/tainted"; : > "$d/ph/config"
  exp "phone: no config.gz is INCONCLUSIVE" 3 phone
  cp "$d/cfg" "$d/ph/config"; touch "$d/ph/gone"
  exp "phone: adb failing is INCONCLUSIVE" 3 phone
  grep -q 'VERDICT: PASS' "$d/out" && { echo "BAD  phone adb fail printed PASS"; rc=1; }
  rm "$d/ph/gone"
  PATH=$oldpath
  rm -rf "$d"
  [ $rc = 0 ] && echo "selftest OK" || echo "selftest FAILED"
  return $rc
}

# Wrap so FAILS (rc 1, wins) and INCONCL (rc 3) map to the exit status.
run() { "$@"; local r=$?; [ $r -ge 2 ] && return $r; [ $FAILS -gt 0 ] && return 1; [ "${INCONCL:-0}" = 1 ] && return 3; return 0; }
case "${1:-}" in
  dmesg) [ $# -ge 2 ] || { sed -n '6,8p' "$0" >&2; exit 2; }; shift; run check_dmesg "$@" ;;
  phone) shift; run phone "$@" ;;
  selftest) doha_int_default "$@"; selftest ;;
  *) echo "usage: $0 dmesg <file> [vmlinux [kernel-tree]] | phone [scs|cfi-permissive] | selftest" >&2; exit 2 ;;
esac
