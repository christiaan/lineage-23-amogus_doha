#!/bin/bash
# Make a zip that installs a mainline image folder into slot B with
# `adb sideload` from LineageOS 24.0's recovery (#257, PACKAGING.md section 8).
#
# Usage: make-sideload-zip.sh [options] <imagedir> [<outdir>]
#   <outdir>            default ~/doha/zips-mainline
#   --fw-reference F    SHA256SUMS of a partition backup; its *_b.img lines name
#                       the firmware the package accepts (default: the test
#                       unit's backup). Repeat for more known versions; a phone
#                       must match one of them completely, not a mix.
#   --fw-name TEXT      name of that firmware, for the message on the phone; with
#                       --fw-reference give one for each, in the same order
#   --bootctl F         arm64 bootctl of the 24.0 tree (slot switch)
#   --unsigned          don't sign (selftest without the source tree); recovery
#                       asks before it installs such a zip
#   --chunk-mib N       default 64: recovery's unzip holds one entry in memory
#
# Not an A/B payload: recovery runs META-INF/com/google/android/update-binary
# (sideload-update-binary.sh here), as it does for GApps packages. The zip is
# signed with the AOSP test key, which our recoveries trust.
# The images hold Qualcomm and Motorola firmware (FIRMWARE.md): the zip is
# PRIVATE. This script only reads and writes files; no adb, no fastboot.
set -euo pipefail
die() { echo "make-sideload-zip: $*" >&2; exit 1; }
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TREE=${TREE:-$HOME/android/doha-24.0}
OUTTREE=${OUTTREE:-$HOME/android/doha-24.0-mainline}
fwrefs=() fwnames=() signed=1 mib=64
bootctl=$OUTTREE/out/target/product/amogus_doha/system/bin/bootctl
while [ $# -gt 0 ]; do
	case $1 in
	--fw-reference) fwrefs+=("${2:?}"); shift 2 ;;
	--fw-name) fwnames+=("${2:?}"); shift 2 ;;
	--bootctl) bootctl=${2:?}; shift 2 ;;
	--unsigned) signed=0; shift ;;
	--chunk-mib) mib=${2:?}; shift 2 ;;
	-*) die "unknown option $1" ;;
	*) break ;;
	esac
done
[ $# -ge 1 ] && [ $# -le 2 ] || die "usage: $0 [options] <imagedir> [<outdir>]"
[ $# = 2 ] || set -- "$1" "$HOME/doha/zips-mainline"
if [ ${#fwrefs[@]} = 0 ]; then
	fwrefs=("$HOME/doha/backup-20261110-TESTUNIT01/SHA256SUMS")
	[ ${#fwnames[@]} -gt 0 ] || fwnames=("Motorola's QPIS30.28-Q3-28-26-4-1-7")
fi
[ ${#fwrefs[@]} = ${#fwnames[@]} ] || die "give one --fw-name for each --fw-reference"
src=$(realpath "$1") out=$(realpath -m "$2")
[[ $mib =~ ^[1-9][0-9]{0,2}$ ]] || die "--chunk-mib must be 1 to 999"

java=${JAVA:-}
[ -n "$java" ] || for java in "$TREE"/prebuilts/jdk/jdk2*/linux-x86/bin/java; do [ -x "$java" ] && break; done
signapk=${SIGNAPK:-$OUTTREE/out/host/linux-x86/framework/signapk.jar}
[ -f "$signapk" ] || signapk=$TREE/prebuilts/sdk/tools/lib/signapk.jar
siglib=${SIGNAPK_LIB:-$OUTTREE/out/host/linux-x86/lib64}
[ -d "$siglib" ] || siglib=$TREE/prebuilts/sdk/tools/linux/lib64
key=${KEY:-$TREE/build/target/product/security/testkey}
[ $signed = 0 ] || set -- "$@" "$java" "$signapk" "$key.x509.pem" "$key.pk8"
for f in "${@:3}" "$bootctl" "$here/sideload-update-binary.sh" "${fwrefs[@]}" \
	"$src"/{boot.img,super_system.img,super_vendor.img,SHA256SUMS,dynamic_partitions_info.txt,misc_info.txt}; do
	[ -r "$f" ] || die "can't read $f"
done

# --- the image folder ---
[ ! -e "$src/DO-NOT-PUBLISH.txt" ] || die "$src may not be packaged: $(head -n 1 "$src/DO-NOT-PUBLISH.txt")"
for f in boot.img super_system.img super_vendor.img; do
	[ "$(grep -cE "^[0-9a-f]{64} [ *](\./)?${f//./\\.}\$" "$src/SHA256SUMS")" = 1 ] || die "SHA256SUMS does not list $f exactly once"
done
(cd "$src" && sha256sum -c --quiet SHA256SUMS) || die "SHA256SUMS of $src does not verify"
words=$(head -c 2048 "$src/boot.img" | tr -c '[:graph:]' '\n' | grep -a '^androidboot\.' || true)
[ "$(grep '^androidboot\.slot_suffix=' <<< "$words")" = androidboot.slot_suffix=_b ] || die "boot.img is not built for slot _b"
! grep -q '^androidboot\.doha\.timeout=' <<< "$words" || die "boot.img has the bring-up timer: it would wipe /data and leave slot B"
file -b "$bootctl" | grep -q 'ELF 64-bit.*aarch64.*interpreter /system/bin/linker64' || die "$bootctl is not an arm64 Android program"
data=$(python3 -I "$here/../lib/image-data.py" "$src/boot.img") || die "can't read how the image uses /data"
size() { sed -n "s/^$2=\([0-9]*\)\$/\1/p" "$src/$1"; }
sys=$(size dynamic_partitions_info.txt super_system_device_size)
ven=$(size dynamic_partitions_info.txt super_vendor_device_size)
boot=$(size misc_info.txt boot_size)
[ -n "$sys" ] && [ -n "$ven" ] && [ -n "$boot" ] || die "no partition sizes in the image folder"

mkdir -p "$out"
work=$(mktemp -d -p "$out" .make-sideload.XXXXXX); trap 'rm -rf "$work"' EXIT
name=$(basename "$src")
zip=$out/doha-mainline-$name-PRIVATE.zip
[ $signed = 1 ] || zip=${zip%.zip}-UNSIGNED.zip
[ ! -e "$zip" ] || die "$zip exists"

# --- firmware the package accepts (hashes only, no file of it) ---
tested=$(sed -n 's/^FW_TESTED="\(.*\)"$/\1/p' "$here/sideload-update-binary.sh")
[ -n "$tested" ] || die "no FW_TESTED in sideload-update-binary.sh"
for i in "${!fwrefs[@]}"; do
	r=${fwrefs[i]} line=fw
	for p in $tested; do
		h=$(sed -n "s/^\([0-9a-f]\{64\}\)  ${p}_b\.img\$/\1/p" "$r")
		[ ${#h} = 64 ] || die "$r does not list ${p}_b.img exactly once"
		line+=" $p:$h"
	done
	echo "$line"; echo "fwname ${fwnames[i]}"
done > "$work/fw"

# --- images to chunks (plain data at an offset; the holes of a sparse image
# are left alone, as fastboot does) and the zip. The pieces are deflated, fast:
# the free space in the ext4 images is more than 2 GB of zeros ---
python3 -I - "$src" "$work" "$sys" "$ven" "$boot" "$mib" "$name" "$bootctl" "$here/sideload-update-binary.sh" "$data" <<'PY'
import hashlib, os, struct, sys, zipfile
src, work, sys_size, ven_size, boot_size, mib, name, bootctl, ub, data = sys.argv[1:]
limit = int(mib) << 20

def die(m): sys.exit("make-sideload-zip: " + m)

def sparse(path, size):
    """yields (offset, bytes) of the RAW and FILL parts of a sparse image"""
    f = open(path, "rb")
    magic, major, _, fh, ch, blk, blocks, chunks, _ = struct.unpack("<I4H4I", f.read(28))
    if magic != 0xED26FF3A or major != 1 or fh != 28 or ch != 12: die(path + ": not a sparse image")
    if blocks * blk != size: die(f"{path}: {blocks * blk} bytes, the partition has {size}")
    pos = 0
    for _ in range(chunks):
        kind, _, n, total = struct.unpack("<2H2I", f.read(12))
        left = n * blk
        if kind == 0xCAC1:
            if total != 12 + left: die(path + ": bad raw chunk")
            while left:
                d = f.read(min(left, 1 << 20))
                if not d: die(path + ": truncated")
                yield pos, d
                pos += len(d); left -= len(d)
        elif kind == 0xCAC2:
            fill = f.read(4)
            while left:
                d = fill * (min(left, 1 << 20) // 4)
                yield pos, d
                pos += len(d); left -= len(d)
        elif kind == 0xCAC3: pos += left
        elif kind == 0xCAC4: f.read(4)
        else: die(f"{path}: unknown chunk {kind:#x}")
    if pos != size: die(path + ": sizes don't add up")

def plain(path, size):
    if os.path.getsize(path) > size: die(path + ": larger than its partition")
    if open(path, "rb").read(8) != b"ANDROID!": die(path + ": not a boot image")
    f = open(path, "rb"); pos = 0
    while d := f.read(1 << 20):
        yield pos, d
        pos += len(d)

z = zipfile.ZipFile(work + "/unsigned.zip", "w", zipfile.ZIP_STORED)
lines, n = [], 0
def info(fn, mode=0o644):
    i = zipfile.ZipInfo(fn, (2009, 1, 1, 0, 0, 0)); i.external_attr = mode << 16; i.create_system = 3
    return i
# update-binary first: recovery and people reading the zip find it at once
z.writestr(info("META-INF/com/google/android/update-binary", 0o755), open(ub, "rb").read())
z.writestr(info("META-INF/com/google/android/updater-script"), "# not used, see update-binary\n")
z.writestr(info("PRIVATE-CONTAINS-FIRMWARE.txt"),
           "Contains Qualcomm and Motorola firmware. Don't publish or pass on.\n")

class Chunk:
    def __init__(self, part, off):
        global n
        self.id, self.part, self.off, self.len, self.h = f"{n:03d}.bin", part, off, 0, hashlib.sha256()
        n += 1
        i = info("mainline/data/" + self.id)
        i.compress_type = zipfile.ZIP_DEFLATED; i._compresslevel = i.compress_level = 1
        self.f = z.open(i, "w")
    def add(self, d): self.f.write(d); self.h.update(d); self.len += len(d)
    def close(self):
        self.f.close()
        lines.append(f"chunk {self.id} {self.part} {self.off} {self.len} {self.h.hexdigest()}")

for part, it in (("system_b", sparse(src + "/super_system.img", int(sys_size))),
                 ("vendor_b", sparse(src + "/super_vendor.img", int(ven_size))),
                 ("boot_b", plain(src + "/boot.img", int(boot_size)))):
    c = None
    for off, d in it:
        while d:
            if c and (c.off + c.len != off or c.len == limit): c.close(); c = None
            if not c: c = Chunk(part, off)
            take = d[:limit - c.len]
            c.add(take); d = d[len(take):]; off += len(take)
    if c: c.close()

b = open(bootctl, "rb").read()
z.writestr(info("mainline/bootctl", 0o755), b)
z.writestr(info("mainline/manifest"), "\n".join(
    ["doha-mainline 2", "name " + name, "battery_install 80", "battery_update 50", "data " + data,
     f"size boot_b {boot_size}", f"size system_b {sys_size}", f"size vendor_b {ven_size}",
     "bootctl " + hashlib.sha256(b).hexdigest()]
    + open(work + "/fw").read().split("\n")[:-1] + [f"chunks {len(lines)}"] + lines + ["end"]) + "\n")
z.close()
PY

if [ $signed = 1 ]; then
# --- sign the whole file, as recovery wants it, and check the result ---
"$java" -Xmx2g -Djava.library.path="$siglib" -jar "$signapk" -w "$key.x509.pem" "$key.pk8" "$work/unsigned.zip" "$work/signed.zip"
rm "$work/unsigned.zip"
python3 -I - "$work" <<'PY'
import os, struct, sys
w = sys.argv[1]; p = w + "/signed.zip"; size = os.path.getsize(p)
f = open(p, "rb"); f.seek(-6, 2); start, ff, comment = struct.unpack("<HHH", f.read(6))
f.seek(-(comment + 22), 2)
if ff != 0xFFFF or f.read(4) != b"PK\5\6": sys.exit("make-sideload-zip: signapk made no whole-file signature")
f.seek(-start, 2); open(w + "/sig.der", "wb").write(f.read(start - 6))
open(w + "/signed-bytes", "w").write(str(size - comment - 2))
PY
head -c "$(cat "$work/signed-bytes")" "$work/signed.zip" |
	openssl cms -verify -binary -inform DER -in "$work/sig.der" -content /dev/stdin -CAfile "$key.x509.pem" \
		-purpose any -no_check_time -out /dev/null 2> "$work/cms.log" || { cat "$work/cms.log" >&2; die "the signature does not verify"; }
else mv "$work/unsigned.zip" "$work/signed.zip"; fi
python3 -I -c 'import sys, zipfile; b = zipfile.ZipFile(sys.argv[1]).testzip(); sys.exit(b and "make-sideload-zip: damaged entry " + b)' "$work/signed.zip"
mv "$work/signed.zip" "$zip"
(cd "$out" && sha256sum "$(basename "$zip")" > "$(basename "$zip").sha256sum")
echo "$zip"
echo "$(stat -c %s "$zip") bytes, $([ $signed = 1 ] && echo "signed with $(basename "$key")" || echo NOT SIGNED). PRIVATE: contains firmware, don't publish or pass on."
