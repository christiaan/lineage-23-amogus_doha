#!/bin/bash
# repack-cmdline.sh <src-image-dir> <dst-image-dir> <token>
# repack-cmdline.sh selftest
#
# Copy a mainline image dir and append one token (e.g. qcom_pmi632_charger.allow_control=1)
# to its boot.img command line (#302, backlog 622/623: the charger driver's charge_control
# file takes writes only with that argument, and the image has none). Same method as
# repack-timeout.sh: the header is rebuilt from `unpack_bootimg --format=mkbootimg`, then
# the new boot.img is unpacked again and kernel, ramdisk, dtb and header fields must be
# byte-identical to the original's, else dst is deleted and the script fails.
# Super images (symlinks) stay symlinks. SHA256SUMS in dst, if any, is regenerated for the
# files it lists. Refuses a token not on the allowlist, one already present (or the same key), a source without exactly one androidboot.doha.timeout=, a command line over 1535 chars,
# or if dst exists (a dangling symlink counts). Prints old/new cmdline and sha256s.
# The selftest builds a synthetic boot.img with mkbootimg: no image dir needed.
# MKBOOTIMG_DIR=<dir with unpack_bootimg.py and mkbootimg.py> overrides the lookup.
set -euo pipefail

die() { echo "repack-cmdline: $*" >&2; exit 1; }

TMP=""; DST_CREATED=""; OK=0
cleanup() {
	[ -n "$TMP" ] && rm -rf "$TMP"
	# DST_CREATED is set only after our own cp -a created dst: never a pre-existing path
	if [ -n "$DST_CREATED" ] && [ "$OK" != 1 ]; then
		rm -rf "$DST_CREATED"; echo "repack-cmdline: failed, $DST_CREATED removed" >&2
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
	local src=$1 dst=$2 tok=$3
	# allowlist of the words our runs pass (discharge-run.sh, backlog 622/623): the charger
	# switch and androidboot.doha.* test flags. Not init=, rdinit=, androidboot.selinux=, root=...
	[[ $tok =~ ^(qcom_pmi632_charger\.allow_control=[01]|androidboot\.doha\.[a-z0-9_]+=[A-Za-z0-9_.:,-]+)$ ]] \
		|| die "token not on the allowlist (qcom_pmi632_charger.allow_control=0|1, androidboot.doha.<name>=<value>): $tok"
	[ -f "$src/boot.img" ] || die "$src/boot.img missing"
	{ [ -e "$dst" ] || [ -L "$dst" ]; } && die "$dst exists, refusing (nothing is deleted)"
	T=$(find_tools)
	TMP=$(mktemp -d)
	DST_CREATED=$dst; cp -a "$src" "$dst"

	unpack "$dst/boot.img" "$TMP/old" > "$TMP/old.args"
	python3 -I - "$TMP/old.args" "$tok" "$TMP/new.args" "$TMP/old.cmdline" "$TMP/new.cmdline" <<'PY'
import shlex, sys
args = shlex.split(open(sys.argv[1]).read())
tok = sys.argv[2]
i = args.index("--cmdline")
toks = [t for t in args[i + 1].split(" ") if t]
key = tok.split("=", 1)[0]
if any(t == tok or t.split("=", 1)[0] == key for t in toks):
    sys.exit("repack-cmdline: %s is already in the command line, refusing" % key)
if sum(1 for t in toks if t.startswith("androidboot.doha.timeout=")) != 1:
    sys.exit("repack-cmdline: the source image needs exactly one androidboot.doha.timeout= (no timer, refusing; use repack-timeout.sh first)")
import re
tv = [t for t in toks if t.startswith("androidboot.doha.timeout=")][0].split("=", 1)[1]
# same rule as the phone (doha_timeout.sh) and repack-timeout.sh: 60 s or more, no leading zero, under 9 digits
if not re.fullmatch(r"[1-9][0-9]{1,7}", tv) or int(tv) < 60:
    sys.exit("repack-cmdline: source timer androidboot.doha.timeout=%s is not 60..99999999 s without a leading zero (the phone would fall back to 1800), refusing" % tv)
if "androidboot.slot_suffix=_b" not in toks:
    sys.exit("repack-cmdline: source command line lacks the word androidboot.slot_suffix=_b")
open(sys.argv[4], "w").write(args[i + 1])
args[i + 1] = args[i + 1] + " " + tok
# header v2 allows 512 + 1024 extra, minus the NULs: mkbootimg.py's max is 1535 chars
if len(args[i + 1]) > 1535:
    sys.exit("repack-cmdline: new command line is %d chars, max 1535 (header v2: 512 + 1024 extra); refusing" % len(args[i + 1]))
open(sys.argv[5], "w").write(args[i + 1])
open(sys.argv[3], "w").write("\0".join(args))
PY
	tr ' ' '\n' < "$TMP/new.cmdline" | grep -qxF 'androidboot.slot_suffix=_b' || die "new command line lacks androidboot.slot_suffix=_b"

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
	tr ' ' '\n' <<<"$nc" | grep -qxF 'androidboot.slot_suffix=_b' || die "repacked boot.img lacks slot_suffix=_b"
	[ "$(tr ' ' '\n' <<<"$nc" | grep -c '^androidboot\.doha\.timeout=')" = 1 ] || die "repacked boot.img lacks exactly one androidboot.doha.timeout="

	if [ -f "$dst/SHA256SUMS" ]; then
		(cd "$dst" && awk '{print $2}' SHA256SUMS | xargs sha256sum > SHA256SUMS.new && mv SHA256SUMS.new SHA256SUMS)
	fi
	echo "old cmdline: $(cat "$TMP/old.cmdline")"
	echo "new cmdline: $nc"
	echo "old boot.img sha256: $(sha256sum "$src/boot.img" | cut -d' ' -f1)"
	echo "new boot.img sha256: $(sha256sum "$dst/boot.img" | cut -d' ' -f1)"
	echo "OK: kernel, ramdisk, dtb and header fields identical, only the token $tok added"
	OK=1
}

selftest() {
	local w; w=$(mktemp -d "${TMPDIR:-/tmp}/rc-self.XXXXXX")
	TMP=$w
	local me; me=$(readlink -f "$0") fails=0
	pass() { echo "PASS $1"; }
	fail() { echo "FAIL $1"; fails=$((fails+1)); }
	T=$(find_tools)
	mkdir "$w/src"
	head -c 70000 /dev/urandom > "$w/kernel"; head -c 30000 /dev/urandom > "$w/ramdisk"; head -c 5000 /dev/urandom > "$w/dtb"
	python3 "$T/mkbootimg.py" --kernel "$w/kernel" --ramdisk "$w/ramdisk" --dtb "$w/dtb" --header_version 2 \
		--base 0x0 --pagesize 4096 --cmdline "console=ttyMSM0 androidboot.slot_suffix=_b androidboot.doha.timeout=7800 msm.separate_gpu_kms=1" \
		--output "$w/src/boot.img"
	echo "super" > "$w/real_super"; ln -s "$w/real_super" "$w/src/super_system.img"
	(cd "$w/src" && sha256sum boot.img super_system.img > SHA256SUMS)
	local tok=qcom_pmi632_charger.allow_control=1

	if "$me" "$w/src" "$w/dst" "$tok" >"$w/out.txt" 2>&1; then pass "repack adds the token"; else fail "repack adds the token"; cat "$w/out.txt"; fi
	local oldc newc
	oldc=$(grep '^old cmdline: ' "$w/out.txt" | cut -d' ' -f3-); newc=$(grep '^new cmdline: ' "$w/out.txt" | cut -d' ' -f3-)
	[ "$newc" = "$oldc $tok" ] && pass "new cmdline = old + token at the end" || fail "cmdline diff: '$newc'"
	[ "$(grep -o "$tok" <<<"$newc" | wc -l)" = 1 ] && pass "token once" || fail "token once"
	grep -qa 'allow_control' "$w/src/boot.img" && fail "src untouched" || pass "src untouched"
	grep -qa "$tok" "$w/dst/boot.img" && pass "dst boot.img carries the token" || fail "dst boot.img carries the token"
	[ -L "$w/dst/super_system.img" ] && pass "super images still symlinks" || fail "symlinks"
	(cd "$w/dst" && sha256sum -c --quiet SHA256SUMS) && pass "SHA256SUMS matches" || fail "SHA256SUMS"
	[ "$(sha256sum < "$w/dst/boot.img")" != "$(sha256sum < "$w/src/boot.img")" ] && pass "boot.img changed" || fail "boot.img changed"
	if "$me" "$w/src" "$w/dst" "$tok" >/dev/null 2>&1; then fail "refuse: dst exists"; else pass "refuse: dst exists"; fi
	[ -f "$w/dst/boot.img" ] && pass "existing dst left alone" || fail "existing dst left alone"
	if "$me" "$w/dst" "$w/dst2" "$tok" >"$w/dup.txt" 2>&1; then fail "refuse: token already present"
	elif [ -e "$w/dst2" ]; then fail "refuse: token already present (dst left behind)"
	elif grep -q 'already in the command line' "$w/dup.txt"; then pass "refuse: token already present"
	else fail "refuse: token already present (wrong message)"; fi
	if "$me" "$w/dst" "$w/dst3" qcom_pmi632_charger.allow_control=0 >/dev/null 2>&1 || [ -e "$w/dst3" ]; then fail "refuse: same key, other value"; else pass "refuse: same key, other value"; fi
	if "$me" "$w/src" "$w/bad" "a b=1" >/dev/null 2>&1 || [ -e "$w/bad" ]; then fail "refuse: token with a space"; else pass "refuse: token with a space"; fi
	if "$me" "$w/nope" "$w/x" "$tok" >/dev/null 2>&1 || [ -e "$w/x" ]; then fail "refuse: no src boot.img"; else pass "refuse: no src boot.img"; fi
	# --- #302 review 824: more refusals; each must leave no dst and pre-existing paths alone
	mkimg() { # <dir> <cmdline>
		mkdir -p "$1"; python3 "$T/mkbootimg.py" --kernel "$w/kernel" --ramdisk "$w/ramdisk" --dtb "$w/dtb" --header_version 2 \
			--base 0x0 --pagesize 4096 --cmdline "$2" --output "$1/boot.img"; }
	ln -s "$w/nonexistent-target" "$w/dangling"
	if "$me" "$w/src" "$w/dangling" "$tok" >/dev/null 2>&1; then fail "refuse: dangling symlink dst"
	elif [ -L "$w/dangling" ] && [ "$(readlink "$w/dangling")" = "$w/nonexistent-target" ]; then pass "refuse: dangling symlink dst, left alone"
	else fail "dangling symlink dst was deleted"; fi
	mkimg "$w/nt" "console=ttyMSM0 androidboot.slot_suffix=_b"
	if "$me" "$w/nt" "$w/nt-out" "$tok" >"$w/nt.txt" 2>&1 || [ -e "$w/nt-out" ]; then fail "refuse: no timer"
	elif grep -q 'androidboot.doha.timeout' "$w/nt.txt"; then pass "refuse: no timer"; else fail "refuse: no timer (wrong message)"; fi
	for bt in 0 05 59 123456789 12x; do
		mkimg "$w/bt$bt" "console=ttyMSM0 androidboot.slot_suffix=_b androidboot.doha.timeout=$bt"
		if "$me" "$w/bt$bt" "$w/bt$bt-out" "$tok" >"$w/bt.txt" 2>&1 || [ -e "$w/bt$bt-out" ]; then fail "refuse: source timer $bt"
		elif grep -q 'fall back to 1800' "$w/bt.txt"; then pass "refuse: source timer $bt"; else fail "refuse: source timer $bt (wrong message)"; fi
	done
	mkimg "$w/bb" "console=ttyMSM0 androidboot.slot_suffix=_bb androidboot.doha.timeout=7800"
	if "$me" "$w/bb" "$w/bb-out" "$tok" >/dev/null 2>&1 || [ -e "$w/bb-out" ]; then fail "refuse: slot_suffix=_bb"; else pass "refuse: slot_suffix=_bb"; fi
	mkimg "$w/pre" "console=ttyMSM0 foo.androidboot.slot_suffix=_b androidboot.doha.timeout=7800"
	if "$me" "$w/pre" "$w/pre-out" "$tok" >/dev/null 2>&1 || [ -e "$w/pre-out" ]; then fail "refuse: slot_suffix lookalike prefix"; else pass "refuse: slot_suffix lookalike prefix"; fi
	local bt
	for bt in init=/x rdinit=/x androidboot.selinux=permissive root=/dev/x qcom_pmi632_charger.allow_control=2 '-x'; do
		if "$me" "$w/src" "$w/tok-out" "$bt" >/dev/null 2>&1 || [ -e "$w/tok-out" ]; then fail "refuse: token $bt"; else pass "refuse: token $bt"; fi
	done
	if "$me" "$w/src" "$w/ok2" androidboot.doha.foo=1 >/dev/null 2>&1; then pass "allowlist: androidboot.doha.foo=1"; else fail "allowlist: androidboot.doha.foo=1"; fi
	mkimg "$w/long" "console=ttyMSM0 androidboot.slot_suffix=_b androidboot.doha.timeout=7800 $(head -c 1440 /dev/zero | tr '\0' 'x')"
	if "$me" "$w/long" "$w/long-out" "$tok" >"$w/long.txt" 2>&1 || [ -e "$w/long-out" ]; then fail "refuse: cmdline too long"
	elif grep -q 'max 1535' "$w/long.txt" && ! grep -q 'Encoded asciiz' "$w/long.txt"; then pass "refuse: cmdline too long (own message)"; else fail "refuse: too long (wrong message)"; fi
	rm -rf "$w"; TMP=""
	[ "$fails" = 0 ] && echo "selftest: all passed" || { echo "selftest: $fails FAILED"; return 1; }
}

case "${1:-}" in
selftest) selftest ;;
*) [ $# = 3 ] || die "usage: $0 <src-image-dir> <dst-image-dir> <token> | selftest"
   repack "$1" "$2" "$3" ;;
esac
