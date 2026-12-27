#!/bin/bash
# Selftest of the serial guard in tools/debug/smoke-test.sh (#87): unset and
# <himax-unit> refused, <test-unit> accepted. Uses --check-serial-only; a fake
# adb on PATH records any call, and there must be none.
d=$(cd "$(dirname "$0")" && pwd)
t=$d/../../tools/debug/smoke-test.sh
w=$(mktemp -d) || exit 1; trap 'rm -rf "$w"' EXIT
printf '#!/bin/sh\necho "$*" >> "%s/adb-called"\nexit 99\n' "$w" > "$w/adb"; chmod +x "$w/adb"
export PATH=$w:$PATH
fail=0
chk() { # name want-rc  env...
  local n=$1 want=$2 rc; shift 2
  env -u ANDROID_SERIAL "$@" sh "$t" --check-serial-only >/dev/null 2>&1; rc=$?
  if [ "$rc" = "$want" ]; then echo "PASS $n"; else echo "FAIL $n (rc $rc, want $want)"; fail=1; fi
}
chk unset-refused 2
chk himax-refused 2 ANDROID_SERIAL=HIMAXUNIT1
chk other-refused 2 ANDROID_SERIAL=XYZ
chk test-unit-accepted 0 ANDROID_SERIAL=TESTUNIT01
[ ! -e "$w/adb-called" ] || { echo "FAIL adb was called"; fail=1; }
exit $fail
