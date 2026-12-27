#!/bin/bash
# Host selftest of userspace/build-userspace.sh (doha_android#87, backlog 888):
# fake git, docker, file and stat on PATH, a copy of the script next to a fake
# pins.txt, so no network, no container and no build is started and no adb is
# called. Checks: usage exits 2; a pin with an empty/short/non-hex hash, a
# branch name, a bad name or an extra field stops BEFORE any git call; a good
# pin set clones and builds (fake) and writes VERSIONS.
# Run: bash mainline/tests/build-userspace-selftest.sh
d=$(cd "$(dirname "$0")" && pwd)
w=$(mktemp -d "${TMPDIR:-/tmp}/bu-selftest.XXXXXX") || exit 1
trap '[ -z "${KEEP:-}" ] && rm -rf "$w"' EXIT
fails=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fails=$((fails+1)); }

mkdir -p "$w/bin" "$w/m/userspace" "$w/m/sensors"
cp "$d/../userspace/build-userspace.sh" "$w/m/userspace/"
touch "$w/m/sensors/ssc-list.c" "$w/m/sensors/ssc-stream.c" "$w/m/sensors/ssc-common.h"
cat > "$w/bin/git" <<'X'
#!/bin/bash
echo "git $*" >> "$FAKE_DIR/git.log"
# clone -q URL DIR / -C DIR cat-file|fetch|checkout|clean|rev-parse
if [ "$1" = clone ]; then mkdir -p "$4/.git"; exit 0; fi
if [ "$1" = -C ]; then
	case $3 in
	rev-parse) cat "$2/.pin" 2> /dev/null || echo "${FAKE_HEAD:-0000000000000000000000000000000000000000}"; exit 0;;
	checkout) printf '%s\n' "${@: -1}" > "$2/.pin"; [ -z "${FAKE_BADCHECKOUT:-}" ] || echo 1 > "$2/.pin"; exit 0;;
	esac
fi
exit 0
X
cat > "$w/bin/docker" <<'X'
#!/bin/bash
echo "docker $*" >> "$FAKE_DIR/docker.log"
case $1 in
run) out=$(printf '%s\n' "$@" | sed -n 's/^\(.*\):\/out$/\1/p' | head -1)
	for f in rmtfs tqftpserv qrtr-lookup hexagonrpcd ssc-list ssc-stream tinymix tinyplay tinycap tinypcminfo; do echo x > "$out/$f"; done;;
esac
exit 0
X
printf '#!/bin/sh\necho ELF 64-bit, ARM aarch64, x\n' > "$w/bin/file"
chmod +x "$w/bin/"*
export FAKE_DIR=$w PATH=$w/bin:$PATH SRC=$w/src
S=$w/m/userspace/build-userspace.sh
H=0123456789abcdef0123456789abcdef01234567

run() { # run NAME EXPECTED_RC PINS_TEXT [args...]
	local n=$1 want=$2 pins=$3; shift 3
	rm -f "$w/git.log" "$w/docker.log"; rm -rf "$w/src" "$w/out"
	printf '%b' "$pins" > "$w/m/userspace/pins.txt"
	bash "$S" "$@" > "$w/log" 2>&1; rc=$?
	[ $rc = "$want" ] && ok "$n (exit $rc)" || { bad "$n: exit $rc, want $want"; sed 's/^/     | /' "$w/log" | head -5; }
}
nogit() { [ ! -e "$w/git.log" ] && ok "$1: no git call" || bad "$1: git was called"; }

run "no argument" 2 "a http://x $H\n"; grep -q usage "$w/log" && ok "usage text" || bad "no usage text"
run "option as OUTDIR" 2 "a http://x $H\n" --bogus
run "empty hash" 1 "a http://x \n" "$w/out"; nogit "empty hash"
grep -q 'bad pin line' "$w/log" && ok "empty hash named" || bad "empty hash not named"
run "no hash field" 1 "a http://x\n" "$w/out"; nogit "no hash field"
run "short hash" 1 "a http://x abc123\n" "$w/out"; nogit "short hash"
run "branch name" 1 "a http://x main\n" "$w/out"; nogit "branch name"
run "upper-case hex" 1 "a http://x ${H^^}\n" "$w/out"; nogit "upper-case hex"
run "name with slash" 1 "../a http://x $H\n" "$w/out"; nogit "name with slash"
run "extra field" 1 "a http://x $H junk\n" "$w/out"; nogit "extra field"
run "second line bad" 1 "a http://x $H\nb http://y \n" "$w/out"; nogit "second line bad"
run "only comments" 1 "# none\n\n" "$w/out"; nogit "only comments"
run "good pins" 0 "# c\na http://x $H\n\nb http://y $H\n" "$w/out"
[ "$(grep -c '^git clone' "$w/git.log")" = 2 ] && ok "cloned both pins" || bad "clone count"
grep -q "^b http://y $H$" "$w/out/VERSIONS" && ok "VERSIONS written" || bad "VERSIONS"
FAKE_BADCHECKOUT=1 run "checkout lands elsewhere" 1 "a http://x $H\n" "$w/out"

[ $fails = 0 ] && echo "selftest: ok" || { echo "selftest: FAILED ($fails)"; exit 1; }
