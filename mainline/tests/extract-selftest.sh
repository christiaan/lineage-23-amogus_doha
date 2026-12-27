#!/bin/bash
# Host selftest of firmware/extract.sh (doha_android#259, backlog 886).
# SAFETY / LICENCE: every input is SYNTHETIC: a few bytes and a tiny ext4
# image made here in a temp dir (HOME and TMPDIR point there). No real
# vendor file or partition image is read. Needs mkfs.ext4 -d and debugfs.
# Run: bash mainline/tests/extract-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
x=$here/../firmware/extract.sh
. "$here/../android/lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
for c in mkfs.ext4 debugfs zstd sha256sum; do
	command -v $c > /dev/null || [ -x /usr/sbin/$c ] || { echo "SKIP: no $c"; exit 0; }
done
export PATH=$PATH:/usr/sbin HOME=$t/home TMPDIR="$t/tmp dir"; mkdir -p "$HOME" "$TMPDIR"
cd "$t" || exit 1
mkdir -p vr/firmware br/image
printf 'haptic' > vr/firmware/aw8695_haptic_doha.bin
printf 'q' > 'vr/firmware/a"b; dump x.bin'
printf 'tlv' > br/image/cmbtfw12.tlv; printf 'nv' > br/image/cmnv12.bin
printf 'evil' > 'br/image/cmnv13" x.bin'; printf 'evil' > 'br/image/cmnv14 b.bin'
mkfs.ext4 -q -d vr vend.img 4M 2>/dev/null; mkfs.ext4 -q -d br bt.img 4M 2>/dev/null
[ -s bt.img ] || { echo "SKIP: mkfs.ext4 -d failed"; exit 0; }
run() { bash "$x" "$@" > out 2>&1; }
S="--skip-vendor --skip-modem --skip-bt"

# (a) --out guard: each of these must be refused (2), with no ALLOW_ROOT
mkdir full; touch full/f; ln -s full lnk
for o in / . full lnk ""; do
	ALLOW_ROOT= run --out "$o" $S; doha_expect "out_refused[$o]" "$?" 2
done
run --out; doha_expect out_no_value "$?" 2
run --out "$t/o space" --allow-missing $S --vendor vend.img; doha_expect out_with_space "$? $(ls "$t/o space" | wc -l)" "0 4"
# (e) manifest hash column = sha256sum of the staged file; (c) odd names are
# never listed (the regex filter), so nothing reaches debugfs -R
doha_expect manifest_hash "$(cut -f1 "$t/o space/MANIFEST.tsv" | sed 1d)" "$(sha256sum < "$t/o space/aw8695_haptic_doha.bin" | cut -d' ' -f1)"
run --out bt --skip-vendor --skip-modem --bt bt.img; doha_expect bt_image "$? $(ls bt/qca | tr '\n' ' ')" "0 cmbtfw12.tlv cmnv12.bin "
doha_expect bt_hash "$(sed 1d bt/MANIFEST.tsv | cut -f1,3 | sort -k2 | tr '\t\n' '  ')" "$(for f in cmbtfw12.tlv cmnv12.bin; do echo -n "$(sha256sum < bt/qca/$f | cut -d' ' -f1) qca/$f "; done)"
doha_expect scratch_gone "$(ls "$TMPDIR" | wc -l)" 0
# (d) sparse image (also inside .zst): refused, exit 2, nothing created
printf '\x3a\xff\x26\xed\0\0\0\0' > sp.img; zstd -q sp.img -o sp.img.zst
for i in sp.img sp.img.zst; do
	run --out "sp-$i" --vendor $i --skip-modem --skip-bt; doha_expect "sparse[$i]" "$? $(grep -c 'sparse image' out) $([ -e sp-$i ] && echo made)" "2 1 "
done
doha_expect scratch_gone_sparse "$(ls "$TMPDIR" | wc -l)" 0
# (b) a TERM while a child runs: scratch is gone once the script exits
mkdir fb; printf '#!/bin/sh\nsleep 5\n' > fb/zstd; chmod +x fb/zstd; : > z.img.zst
( PATH=$t/fb:$PATH bash "$x" --out oz --vendor z.img.zst $S > /dev/null 2>&1 & echo $! > pid; wait ) &
sleep 1; n1=$(ls "$TMPDIR" | wc -l); kill -TERM "$(cat pid)"; wait; sleep 0.5
doha_expect cleanup_on_term "$n1 $(ls "$TMPDIR" | wc -l)" "1 0"
doha_summary "extract selftest"
