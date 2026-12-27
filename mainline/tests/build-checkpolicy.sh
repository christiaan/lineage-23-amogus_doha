#!/bin/bash
# Usage: build-checkpolicy.sh <cache dir>      build checkpolicy into <cache dir>/bin/checkpolicy
#        build-checkpolicy.sh selftest         its refusals (no source tree, unwritable cache)
# Runs the recipe of docs/mainline/SEPOLICY.md section 1 outside the repo. Source is read-only:
# SELINUX_SRC (default ~/android/doha-24.0/external/selinux); flex/bison come from the host or
# from the tree's prebuilts/build-tools. Skips when the binary is newer than the source.
set -u
if [ "${1:-}" = selftest ]; then
	me=$(readlink -f "$0"); t=$(mktemp -d); trap 'rm -rf "$t"' EXIT; rc=0
	out=$(SELINUX_SRC=$t/none bash "$me" "$t/c" 2>&1) && { echo "FAIL: no source tree accepted"; rc=1; }
	echo "$out" | grep -q 'no selinux source' || { echo "FAIL: no-source message: $out"; rc=1; }
	mkdir -p "$t/src/libsepol" "$t/src/checkpolicy" "$t/ro"; chmod 555 "$t/ro"
	if [ "$(id -u)" != 0 ]; then
		out=$(SELINUX_SRC=$t/src bash "$me" "$t/ro/c" 2>&1) && { echo "FAIL: unwritable cache accepted"; rc=1; }
		echo "$out" | grep -q 'cannot create cache' || { echo "FAIL: cache message: $out"; rc=1; }
	fi
	out=$(bash "$me" 2>&1) && { echo "FAIL: missing argument accepted"; rc=1; }
	[ $rc = 0 ] && echo "build-checkpolicy selftest: PASS"; chmod 755 "$t/ro"; exit $rc
fi
[ $# = 1 ] || { echo "usage: $0 <cache dir> | selftest" >&2; exit 2; }
S=${SELINUX_SRC:-$HOME/android/doha-24.0/external/selinux}; C=$1
[ -d "$S/libsepol" ] && [ -d "$S/checkpolicy" ] || { echo "no selinux source tree at $S (SELINUX_SRC=)" >&2; exit 1; }
mkdir -p "$C/bin" 2> /dev/null && [ -w "$C" ] || { echo "cannot create cache dir $C" >&2; exit 1; }
C=$(cd "$C" && pwd); B=$C/build
if [ -x "$C/bin/checkpolicy" ] && [ -z "$(find "$S/libsepol" "$S/checkpolicy" -newer "$C/bin/checkpolicy" -type f -print -quit)" ]; then
	echo "up to date: $C/bin/checkpolicy"; exit 0
fi
T=$(cd "$S/../.." 2> /dev/null && pwd)/prebuilts/build-tools/linux-x86/bin
mkdir -p "$C/tools"
for x in flex bison; do
	command -v $x > /dev/null || { [ -x "$T/$x" ] && ln -sf "$T/$x" "$C/tools/$x"; } || { echo "need $x (host or $T)" >&2; exit 1; }
done
export PATH=$C/tools:$PATH
rm -rf "$B"; mkdir -p "$B"; cp -r "$S/libsepol" "$S/checkpolicy" "$B/"
{ make -C "$B/libsepol" -j"$(nproc)" CFLAGS="-O2 -Wall -Wno-error" &&
  make -C "$B/checkpolicy" checkpolicy LIBSEPOLA="$B/libsepol/src/libsepol.a" \
	CFLAGS="-O2 -Wno-error -fno-strict-aliasing -I$B/libsepol/include"; } > "$C/build.log" 2>&1 \
	|| { echo "build failed, see $C/build.log" >&2; exit 1; }
cp "$B/checkpolicy/checkpolicy" "$C/bin/checkpolicy" && rm -rf "$B"
echo "built $C/bin/checkpolicy"
