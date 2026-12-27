#!/bin/bash
# repack-timeout.sh <src-image-dir> <dst-image-dir> <seconds>
# repack-timeout.sh selftest
#
# Copy a mainline image dir and change only the androidboot.doha.timeout=N token in
# its boot.img command line (#232: p1223e has 7800 s, a 120-minute run needs 8400 s).
# The header is rebuilt from `unpack_bootimg --format=mkbootimg` (header version, page
# size, os_version/patch level, base and offsets, dtb), so it round-trips exactly.
# Afterwards the new boot.img is unpacked again and kernel, ramdisk and dtb must be
# byte-identical to the original's; otherwise dst is deleted and the script fails.
# Super images (symlinks) stay symlinks. SHA256SUMS in dst, if any, is regenerated for
# the files it lists (boot.img gets the new sum). Refuses if the token is absent or
# appears twice, or if dst exists (file, directory or dangling symlink: nothing
# pre-existing is ever deleted; cleanup only removes what this run created).
# <seconds> must be decimal without a leading zero, MIN_T..MAX_T (300..86400; the
# phone side, rootdir/test/doha_timeout.sh, takes >= 60 s and under 9 digits and
# falls back to 1800 otherwise; a boot needs ~120 s, so 300 is the floor, and a
# day is the cap). Outside that: exit 2. A different old value is printed with
# the new one.
# MKBOOTIMG_DIR=<dir with unpack_bootimg.py and mkbootimg.py> overrides the lookup.
set -euo pipefail

die() { echo "repack-timeout: $*" >&2; exit 1; }
MIN_T=300; MAX_T=86400

TMP=""; DST_CREATED=""; OK=0
cleanup() {
	[ -n "$TMP" ] && rm -rf "$TMP"
	if [ -n "$DST_CREATED" ] && [ "$OK" != 1 ]; then
		rm -rf "$DST_CREATED"; echo "repack-timeout: failed, $DST_CREATED removed" >&2
	fi
}
trap cleanup EXIT

find_tools() {
	local d
	for d in "${MKBOOTIMG_DIR:-}" ~/android/doha-24.0/system/tools/mkbootimg \
		~/android/doha-24.0-mainline/system/tools/mkbootimg; do
		[ -n "$d" ] && [ -f "$d/unpack_bootimg.py" ] && [ -f "$d/mkbootimg.py" ] && { echo "$d"; return; }
	done
	die "no unpack_bootimg.py/mkbootimg.py found (set MKBOOTIMG_DIR)"
}

# unpack <boot.img> <outdir>: prints the mkbootimg argument line
unpack() { python3 "$T/unpack_bootimg.py" --boot_img "$1" --out "$2" --format=mkbootimg; }

# print the header arguments (no cmdline, no paths) of an argument line
hdr() { python3 -I -c 'import shlex,sys;a=shlex.split(open(sys.argv[1]).read());i=a.index("--cmdline");del a[i:i+2];print("\n".join(x for x in a if not x.startswith("/")))' "$1"; }
cmdl() { python3 -I -c 'import shlex,sys;a=shlex.split(open(sys.argv[1]).read());print(a[a.index("--cmdline")+1])' "$1"; }

repack() {
	local src=$1 dst=$2 secs=$3
	if ! [[ $secs =~ ^[1-9][0-9]{0,8}$ ]] || [ "$secs" -lt "$MIN_T" ] || [ "$secs" -gt "$MAX_T" ]; then
		echo "repack-timeout: seconds must be a decimal number without leading zero, $MIN_T..$MAX_T (a boot takes ~120 s, the cap is one day): '$secs'" >&2
		exit 2
	fi
	[ -f "$src/boot.img" ] || die "$src/boot.img missing"
	{ [ -e "$dst" ] || [ -L "$dst" ]; } && die "$dst exists, refusing (nothing is deleted)"
	T=$(find_tools)
	TMP=$(mktemp -d)
	DST_CREATED=$dst; cp -a "$src" "$dst"

	unpack "$dst/boot.img" "$TMP/old" > "$TMP/old.args"
	python3 -I - "$TMP/old.args" "$secs" "$TMP/new.args" "$TMP/old.cmdline" "$TMP/new.cmdline" <<'PY'
import shlex, sys
args = shlex.split(open(sys.argv[1]).read())
secs = sys.argv[2]
i = args.index("--cmdline")
toks = args[i + 1].split(" ")
idx = [n for n, t in enumerate(toks) if t.startswith("androidboot.doha.timeout=")]
if len(idx) != 1:
    sys.exit("repack-timeout: androidboot.doha.timeout appears %d times in the command line, need exactly 1" % len(idx))
old = toks[idx[0]].split("=", 1)[1]
print("androidboot.doha.timeout: %s -> %s%s" % (old, secs, " (unchanged)" if old == secs else ""))
open(sys.argv[4], "w").write(args[i + 1])
toks[idx[0]] = "androidboot.doha.timeout=" + secs
args[i + 1] = " ".join(toks)
open(sys.argv[5], "w").write(args[i + 1])
open(sys.argv[3], "w").write("\0".join(args))
PY
	grep -q 'androidboot.slot_suffix=_b' "$TMP/new.cmdline" || die "new command line lacks androidboot.slot_suffix=_b"

	local -a margs
	mapfile -d '' margs < "$TMP/new.args"
	python3 "$T/mkbootimg.py" "${margs[@]}" --output "$TMP/new.boot.img"
	# boot.img may be a symlink after cp -a: never write through it into src
	rm -f -- "$dst/boot.img"
	cp "$TMP/new.boot.img" "$dst/boot.img"

	unpack "$dst/boot.img" "$TMP/new" > "$TMP/new2.args"
	[ "$(cd "$TMP/old" && ls)" = "$(cd "$TMP/new" && ls)" ] || die "payload file lists differ"
	local f
	for f in $(cd "$TMP/old" && ls); do
		cmp -s "$TMP/old/$f" "$TMP/new/$f" || die "$f differs after repack"
	done
	diff <(hdr "$TMP/old.args") <(hdr "$TMP/new2.args") >/dev/null || die "header fields differ after repack"
	local nc; nc=$(cmdl "$TMP/new2.args")
	[ "$nc" = "$(cat "$TMP/new.cmdline")" ] || die "command line after repack differs from the intended one"
	grep -q 'androidboot.slot_suffix=_b' <<<"$nc" || die "repacked boot.img lacks slot_suffix=_b"

	if [ -f "$dst/SHA256SUMS" ]; then
		(cd "$dst" && awk '{print $2}' SHA256SUMS | xargs sha256sum > SHA256SUMS.new && mv SHA256SUMS.new SHA256SUMS)
	fi
	echo "old cmdline: $(cat "$TMP/old.cmdline")"
	echo "new cmdline: $nc"
	echo "old boot.img sha256: $(sha256sum "$src/boot.img" | cut -d' ' -f1)"
	echo "new boot.img sha256: $(sha256sum "$dst/boot.img" | cut -d' ' -f1)"
	echo "OK: kernel, ramdisk, dtb and header fields identical, only androidboot.doha.timeout changed"
	OK=1
}

selftest() {
	local base=${SELFTEST_SRC:-$HOME/doha/mainline/android/p1223e-deepsleep}
	local w; w=$(mktemp -d "${TMPDIR:-/tmp}/rt-self.XXXXXX")
	TMP=$w
	local me; me=$(readlink -f "$0")
	local fails=0
	pass() { echo "PASS $1"; }
	fail() { echo "FAIL $1"; fails=$((fails+1)); }
	cp -a "$base" "$w/src"

	if "$me" "$w/src" "$w/dst" 8400 >"$w/out.txt" 2>&1; then pass "repack to 8400"; else fail "repack to 8400"; cat "$w/out.txt"; fi
	local oldc newc
	oldc=$(grep '^old cmdline: ' "$w/out.txt" | cut -d' ' -f3-)
	newc=$(grep '^new cmdline: ' "$w/out.txt" | cut -d' ' -f3-)
	[ "$(sed 's/androidboot.doha.timeout=[0-9]*/T/' <<<"$oldc")" = "$(sed 's/androidboot.doha.timeout=[0-9]*/T/' <<<"$newc")" ] \
		&& [ "$oldc" != "$newc" ] && pass "cmdline differs only in the timeout value" || fail "cmdline diff"
	grep -q 'androidboot.doha.timeout=8400 ' <<<"$newc" && pass "new value 8400" || fail "new value"
	grep -qa 'androidboot.doha.timeout=7800' "$w/src/boot.img" && pass "src untouched" || fail "src untouched"
	[ -L "$w/dst/super_system.img" ] && pass "super images still symlinks" || fail "symlinks"
	(cd "$w/dst" && sha256sum -c --quiet SHA256SUMS) && pass "SHA256SUMS matches" || fail "SHA256SUMS"
	if "$me" "$w/src" "$w/dst" 9000 >/dev/null 2>&1; then fail "refuse: dst exists"; else pass "refuse: dst exists"; fi
	[ -f "$w/dst/boot.img" ] && pass "existing dst left alone" || fail "existing dst left alone"

	# image without the token
	T=$(find_tools)
	cp -a "$w/src" "$w/notok"
	unpack "$w/notok/boot.img" "$w/nt" > "$w/nt.args"
	python3 -I - "$w/nt.args" "$w/nt.argv" <<'PY'
import shlex, sys
a = shlex.split(open(sys.argv[1]).read()); i = a.index("--cmdline")
a[i+1] = " ".join(t for t in a[i+1].split(" ") if not t.startswith("androidboot.doha.timeout="))
open(sys.argv[2], "w").write("\0".join(a))
PY
	local -a ma; mapfile -d '' ma < "$w/nt.argv"
	python3 "$T/mkbootimg.py" "${ma[@]}" --output "$w/notok/boot.img"
	if "$me" "$w/notok" "$w/notok-out" 9000 >/dev/null 2>&1; then fail "refuse: token missing"
	elif [ -e "$w/notok-out" ]; then fail "refuse: token missing (dst left behind)"
	else pass "refuse: token missing"; fi
	local v rc
	for v in 12x 0 00 08400 5 299 86401 99999999999 -5 ""; do
		rc=0; "$me" "$w/src" "$w/bad" "$v" >/dev/null 2>&1 || rc=$?
		if [ "$rc" = 2 ] && [ ! -e "$w/bad" ]; then pass "refuse seconds '$v' (exit 2)"; else fail "refuse seconds '$v' (rc=$rc)"; fi
	done
	if "$me" "$w/src" "$w/ok9000" 9000 >"$w/o9.txt" 2>&1 && grep -q 'androidboot.doha.timeout: 7800 -> 9000' "$w/o9.txt" \
		&& grep -q 'androidboot.doha.timeout=9000 ' "$w/o9.txt"; then pass "accept 9000, old and new printed"; else fail "accept 9000"; cat "$w/o9.txt"; fi
	for v in 300 86400; do
		"$me" "$w/src" "$w/b$v" "$v" >/dev/null 2>&1 && pass "accept bound $v" || fail "accept bound $v"
	done
	# dangling symlink, file and dir at dst: refused, left alone
	ln -s /nonexistent-target "$w/dangle"; : > "$w/afile"; mkdir "$w/adir"; : > "$w/adir/keep"
	for v in dangle afile adir; do
		if "$me" "$w/src" "$w/$v" 9000 >/dev/null 2>&1; then fail "refuse dst $v"
		elif [ -e "$w/$v" ] || [ -L "$w/$v" ]; then pass "refuse dst $v, left alone"; else fail "dst $v was deleted"; fi
	done
	[ "$(readlink "$w/dangle")" = /nonexistent-target ] && [ -e "$w/adir/keep" ] && pass "pre-existing dst contents intact" || fail "pre-existing dst contents"
	[ "$fails" = 0 ] && echo "selftest: all passed" || { echo "selftest: $fails FAILED"; return 1; }
}

case "${1:-}" in
selftest) selftest ;;
*) [ $# = 3 ] || die "usage: $0 <src-image-dir> <dst-image-dir> <seconds> | selftest"
   repack "$1" "$2" "$3" ;;
esac
