#!/bin/bash
# Selftest of mainline/acm-capture.sh: a fake device node and a fake docker
# (no real docker, no phone). Run: bash mainline/tests/acm-capture-selftest.sh
d=$(cd "$(dirname "$0")" && pwd)
s=$d/../acm-capture.sh
w=$(mktemp -d "${TMPDIR:-/tmp}/acm-selftest.XXXXXX") || exit 1
trap 'rm -rf "$w"' EXIT
fails=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fails=$((fails+1)); }
bash -n "$s" && ok "bash -n" || bad "bash -n"
if command -v shellcheck > /dev/null; then
	shellcheck -S warning "$s" && ok shellcheck || bad shellcheck
fi
mkdir "$w/bin"
cat > "$w/bin/docker" <<'X'
#!/bin/sh
echo "$@" > "$FAKE_DOCKER_ARGS"
echo "line1"; echo "line2"
X
chmod +x "$w/bin/docker"
export PATH=$w/bin:$PATH FAKE_DOCKER_ARGS=$w/args

# no device node: exit 1 and the reason in the output file
DOHA_ACM=$w/nonexistent DOHA_ACM_WAIT=1 bash "$s" "$w/out1" 5 2> /dev/null; rc=$?
[ $rc = 1 ] && ok "missing node exits 1" || bad "missing node exit $rc"
grep -q "no $w/nonexistent after 1 s" "$w/out1" && ok "reason written" || bad "reason: $(cat "$w/out1")"
[ ! -e "$w/args" ] && ok "docker not started without a node" || bad "docker started without a node"

# node present: docker gets the device and the capture file gets its output
: > "$w/ttyACM9"
DOHA_ACM=$w/ttyACM9 bash "$s" "$w/out2" 5 2> "$w/err"; rc=$?
[ $rc = 0 ] && ok "capture exits 0" || bad "capture exit $rc"
grep -q -- "--device $w/ttyACM9" "$w/args" && ok "docker --device is the node" || bad "args: $(cat "$w/args")"
[ "$(wc -l < "$w/out2")" = 2 ] && ok "output captured" || bad "output: $(cat "$w/out2")"
grep -q 'capture ended (2 lines)' "$w/err" && ok "line count reported" || bad "stderr: $(cat "$w/err")"
[ "$fails" = 0 ] && echo "acm-capture-selftest: all passed" || { echo "acm-capture-selftest: $fails FAILED"; exit 1; }
