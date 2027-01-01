#!/bin/bash
# Selftest of make-sideload-zip.sh and sideload-update-binary.sh (#257,
# PACKAGING.md section 8). No phone: small fake images and partitions are plain
# files, and getprop, blockdev and bootctl are fakes. Covers a good install
# (written data equals the images), every refusal before a write (wrong phone,
# slot, battery, data, firmware, damaged zip ...), a killed and a failing
# write, a failed slot switch, and a sweep in which every single command the
# installer starts fails once. Cases run side by side.
# Usage: selftest-sideload.sh
#   CASES=REGEX only the cases whose name matches
#   SWEEP=all   fail every call in the sweep (several minutes), not a sample;
#               SWEEP=no skips it
#   JOBS=N      cases at a time (default: the number of processors, 8 at most)
#   SH="<cmd>"  shell to run update-binary with (default: sh). With
#               recovery's own shell and tools: a wrapper that starts its
#               /system/bin/sh under qemu (PACKAGING.md 8.10).
#   TREE, OUTTREE: as in make-sideload-zip.sh; without them the zip is not
#               signed and the signature test is skipped.
set -u
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
read -ra SHELLCMD <<< "${SH:-sh}"
command -v unzip > /dev/null || { echo "SKIP: no unzip"; exit 0; }

# --- fake images: super with holes and fill chunks over both partitions, boot ---
mkdir -p "$t/img" "$t/tools" "$t/out" "$t/ref"
for o in img/boot.img: boot.encrypted:fileencryption=aes-256-xts:aes-256-cts:v2,; do
	python3 -I "$here/../tests/fake-bootimg.py" "$t/${o%%:*}" 'androidboot.slot_suffix=_b androidboot.hardware=doha' "${o#*:}" 307200
done
python3 -I - "$t" <<'PY'
import hashlib, os, random, struct, sys, zlib
t = sys.argv[1]; r = random.Random(257); B = 4096
def sparse(path, parts):
    out, raw, blocks = b"", b"", 0
    for kind, n in parts:
        if kind == "raw": d = r.randbytes(n * B); out += struct.pack("<2H2I", 0xCAC1, 0, n, 12 + len(d)) + d; raw += d
        elif kind == "fill": out += struct.pack("<2H2I", 0xCAC2, 0, n, 16) + b"\0\0\0\0"; raw += bytes(n * B)
        else: out += struct.pack("<2H2I", 0xCAC3, 0, n, 12); raw += b"\xee" * (n * B)
        blocks += n
    open(path, "wb").write(struct.pack("<I4H4I", 0xED26FF3A, 1, 0, 28, 12, B, blocks, len(parts), 0) + out)
    return raw
i = t + "/img/"
# want.*: what the partition must hold afterwards (0xEE = its old content)
open(t + "/want.system_b", "wb").write(sparse(i + "super_system.img",
    [("fill", 1), ("raw", 66), ("skip", 9), ("raw", 300), ("raw", 200), ("fill", 2), ("skip", 190)]))
open(t + "/want.vendor_b", "wb").write(sparse(i + "super_vendor.img", [("raw", 20), ("fill", 30), ("skip", 14)]))
boot = open(i + "boot.img", "rb").read()
open(t + "/want.boot_b", "wb").write(boot.ljust(1 << 20, b"\xee"))
open(i + "dynamic_partitions_info.txt", "w").write(f"super_system_device_size={768 * B}\nsuper_vendor_device_size={64 * B}\n")
open(i + "misc_info.txt", "w").write(f"boot_size={1 << 20}\n")
open(i + "SHA256SUMS", "w").write("".join(f"{hashlib.sha256(open(i + f, 'rb').read()).hexdigest()}  ./{f}\n"
    for f in ("boot.img", "super_system.img", "super_vendor.img")))

# --- fake phone ---
d = t + "/phone/"; by = d + "dev/block/bootdevice/by-name/"
os.makedirs(by); os.makedirs(d + "tmp"); os.makedirs(d + "state")
os.makedirs(d + "sys/class/power_supply/battery"); os.makedirs(d + "sys/class/block/mmcblk0")
w = lambda p, b: open(p, "wb").write(b)
for s in "ab":
    w(by + "system_" + s, b"\xee" * (768 * B)); w(by + "vendor_" + s, b"\xee" * (64 * B)); w(by + "boot_" + s, b"\xee" * (1 << 20))
    w(by + "dtbo_" + s, b"dtbo" * 100)
    w(by + "vbmeta_" + s, (b"AVB0" + bytes(116) + b"\0\0\0\2").ljust(8192, b"\0"))
ref = ref2 = ""
for p in ("xbl xbl_config abl tz hyp rpm devcfg cmnlib cmnlib64 keymaster qupfw uefisecapp "
          "prov multiimgoem multiimgqti modem dsp bluetooth fsg").split():
    c = (p * 50).encode()
    w(by + p + "_a", c); w(by + p + "_b", c); ref += f"{hashlib.sha256(c).hexdigest()}  {p}_b.img\n"
    w(t + "/ref/v2." + p, c + b"v2"); ref2 += f"{hashlib.sha256(c + b'v2').hexdigest()}  {p}_b.img\n"
open(t + "/ref/SHA256SUMS", "w").write(ref)
open(t + "/ref/SHA256SUMS.2", "w").write(ref2)
def f2fs(path, inodes):
    b = bytearray(12 << 20)
    b[1024:1028] = struct.pack("<I", 0xF2F52010); b[1100:1104] = struct.pack("<I", 512)
    for blk, n in zip((512, 1024), inodes): b[blk * B + 148:blk * B + 152] = struct.pack("<I", n)
    b[8192:8200] = b"oldstuff"
    w(path, b)
f2fs(by + "userdata", (4, 4)); f2fs(t + "/used", (51234, 51230)); f2fs(t + "/used1", (4, 51230)); f2fs(t + "/huge", (4, 3000000000))
w(by + "misc", bytes(4096))
# /metadata: ext4 with that many inodes in use (superblock, group descriptor)
def ext4(path, sb, gd):
    b = bytearray(64 << 10)
    b[1024:1028] = struct.pack("<I", 4096); b[1040:1044] = struct.pack("<I", 4096 - sb)
    b[1080:1082] = b"\x53\xef"; b[4110:4112] = struct.pack("<H", 4096 - gd)
    w(path, b)
ext4(by + "metadata", 12, 12); ext4(t + "/meta-used", 43, 43); ext4(t + "/meta-used1", 12, 43)
# partition table of 92 entries, as on doha: slot A active, slot B active
SECT = 2048
def gpt(name, attr):
    e = bytearray(16384)
    for i in range(92): e[i * 128:i * 128 + 128] = random.Random(i).randbytes(128)
    for i, (nm, at) in enumerate(zip(("boot_a", "boot_b"), attr)):
        e[i * 128 + 54] = at; e[i * 128 + 56:i * 128 + 128] = nm.encode("utf-16le").ljust(72, b"\0")
    def head(own, other, at):
        h = bytearray(struct.pack("<8s4I4Q16sQ3I", b"EFI PART", 0x10000, 92, 0, 0, own, other, 34, SECT - 34, b"G" * 16, at, 92, 128, zlib.crc32(e[:92 * 128])))
        h[16:20] = struct.pack("<I", zlib.crc32(h)); return bytes(h).ljust(512, b"\0")
    w(t + "/gpt." + name + ".p", bytes(510) + b"\x55\xaa" + head(1, SECT - 1, 2) + e)
    w(t + "/gpt." + name + ".b", bytes(e) + head(SECT - 1, 1, SECT - 33))
gpt("a", (0x7F, 0x3B)); gpt("a7", (0x7F, 0x7B)); gpt("b", (0x7B, 0x3F)); gpt("none", (0x7B, 0x3B)); gpt("both", (0x7F, 0x3F))
# a write cut off after the header: new header, old entries
x = open(t + "/gpt.b.p", "rb").read(); w(t + "/gpt.torn.p", x[:1024] + open(t + "/gpt.a.p", "rb").read()[1024:])
disk = bytearray(SECT * 512)
disk[:34 * 512] = open(t + "/gpt.a.p", "rb").read(); disk[-33 * 512:] = open(t + "/gpt.a.b", "rb").read()
w(d + "dev/block/mmcblk0", disk)
open(d + "sys/class/block/mmcblk0/size", "w").write("2048\n")
open(d + "sys/class/power_supply/battery/capacity", "w").write("91\n")
open(d + "state/active", "w").write("0\n")
os.makedirs(d + "proc", exist_ok=True); os.makedirs(d + "mnt")
open(d + "proc/mounts", "w").write("rootfs / rootfs rw 0 0\ntmpfs /tmp tmpfs rw 0 0\n")
open(d + "proc/cmdline", "w").write("quiet androidboot.hardware=qcom androidboot.verifiedbootstate=orange androidboot.bl_state=2\n")
PY
cat > "$t/phone/state/props" <<'EOP'
ro.boot.hardware=qcom
ro.product.device=doha
ro.boot.device=doha
ro.boot.hardware.sku=XT2019-1
ro.lineage.version=24.0-20261201-UNOFFICIAL-amogus_doha
ro.boot.slot_suffix=_a
EOP

# --- fake tools; dd fails or kills the installer on request (state/dd-*) ---
cat > "$t/tools/getprop" <<'EOP'
#!/bin/sh
sed -n "s/^$1=//p" "$DOHA_SIDELOAD_TEST_ROOT/state/props"
EOP
cat > "$t/tools/blockdev" <<'EOP'
#!/bin/sh
case $1 in --getsize64) stat -c %s "$2" ;; --getro) cat "$DOHA_SIDELOAD_TEST_ROOT/state/ro" 2>/dev/null || echo 0 ;; --setro|--setrw) echo "blockdev $1 ${2##*/}" >> "$DOHA_SIDELOAD_TEST_ROOT/state/calls" ;; --flushbufs) case $2 in *mmcblk0) [ ! -e "$DOHA_SIDELOAD_TEST_ROOT/state/noflush" ] ;; esac ;; *) exit 1 ;; esac
EOP
cat > "$t/tools/dd" <<'EOP'
#!/bin/sh
s=$DOHA_SIDELOAD_TEST_ROOT/state
for a in "$@"; do case $a in of=*/by-name/*) of=${a##*/} ;; if=*) if=${a##*/} ;; esac; done
[ "$(cat "$s/dd-noread" 2>/dev/null)" != "${if:-}" ] || [ -z "${if:-}" ] || exit 1
[ "$(cat "$s/dd-shortread" 2>/dev/null)" != "${if:-}" ] || [ -z "${if:-}" ] || { REALDD "$@" count=0; exit; }
if [ -n "${of:-}" ]; then
	echo "write $of" >> "$s/calls"
	if [ -e "$s/dd-kill" ] && [ "$(grep -c "^write $(cat "$s/dd-kill")" "$s/calls")" = 2 ]; then
		REALDD "$@" count=1 bs=5000; kill -9 "$(cat "$s/pid")"; exit 1
	fi
	[ "$(cat "$s/dd-fail" 2>/dev/null)" != "$of" ] || exit 1
	[ "$(cat "$s/dd-lose" 2>/dev/null)" != "$of" ] || exit 0
fi
exec REALDD "$@"
EOP
# /data of the fake phone: the folder state/data. It must be read-only for the
# kernel first, and is mounted on an empty folder outside /tmp.
cat > "$t/tools/mount" <<'EOP'
#!/bin/sh
s=$DOHA_SIDELOAD_TEST_ROOT/state
[ "$*" = "-t f2fs -o ro,norecovery $DOHA_SIDELOAD_TEST_ROOT/dev/block/bootdevice/by-name/userdata $DOHA_SIDELOAD_TEST_ROOT/mnt/doha-userdata" ] &&
	[ "$(grep '^blockdev' "$s/calls" | tail -n 1)" = "blockdev --setro userdata" ] && [ -d "$s/data" ] && rmdir "$6" && ln -s "$s/data" "$6"
EOP
cat > "$t/tools/umount" <<'EOP'
#!/bin/sh
[ -L "$1" ] && rm "$1" && mkdir "$1"
EOP
# a real sync waits for everything else this PC is writing
printf '#!/bin/sh\nexit 0\n' > "$t/tools/sync"
cat > "$t/bootctl" <<'EOP'
#!/bin/sh
s=$DOHA_SIDELOAD_TEST_ROOT/state; d=$DOHA_SIDELOAD_TEST_ROOT/dev/block/mmcblk0
echo "bootctl $*" >> "$s/calls"
[ ! -e "$s/hal-broken" ] || exit 70
sw=" $(cat "$s/switch" 2>/dev/null) "
gpt() { REALDD if="$s/../../gpt.$1.p" of="$d" conv=notrunc 2>/dev/null; [ -n "${2:-}" ] || REALDD if="$s/../../gpt.$1.b" of="$d" seek=2015 conv=notrunc 2>/dev/null; }
case $1 in
get-number-slots) echo 2 ;;
get-current-slot) grep -q 'slot_suffix=_a' "$s/props" && echo 0 || echo 1 ;;
get-active-boot-slot) case $sw in *" dies "*) [ ! -e "$s/switched" ] || { echo 0; exit 0; } ;; esac; cat "$s/active" ;;
is-slot-bootable) [ ! -e "$s/a-unbootable" ] && echo 1 || { echo 0; exit 70; } ;;
is-slot-marked-successful) [ ! -e "$s/a-unsuccessful" ] && echo 1 || { echo 0; exit 70; } ;;
set-active-boot-slot)
	touch "$s/switched"
	case $sw in
	*" torn "*) gpt torn half ;;
	*" fails "*|*" nothing "*) ;;
	*" primary "*) gpt b half ;;
	*) gpt b ;;
	esac
	case $sw in *" fails "*|*" nothing "*|*" torn "*) ;; *) echo "$2" > "$s/active" ;; esac
	case $sw in *" noflush "*) touch "$s/noflush" ;; esac
	case $sw in *" fails "*|*" lies "*) exit 70 ;; esac ;;
*) exit 64 ;;
esac
EOP
sed -i "s#REALDD#${REALDD:-$(command -v dd)}#g" "$t/tools/dd" "$t/bootctl"
# For the sweep: a wrapper around every other command. state/fault holds
# "<command> <n> <how>": that call fails without output (gone), after half of
# it (cut), or claims success without output (silent).
cat > "$t/wrap" <<'EOP'
#!/bin/sh
s=$DOHA_SIDELOAD_TEST_ROOT/state c=${0##*/}
# commands of this wrapper and of the fakes are real, or it would call itself
[ -z "${INWRAP:-}" ] || exec "REAL/$c" "$@"
export INWRAP=1
echo "$c" >> "$s/count"
if read -r fc fn how < "$s/fault" && [ "$fc" = "$c" ] && [ "$(grep -cx "$c" "$s/count")" = "$fn" ]; then
	case $how in gone) exit 1 ;; silent) exit 0 ;; esac
	"REAL/$c" "$@" > "$s/out"; n=$(wc -c < "$s/out"); head -c $((n / 2)) "$s/out"; exit 1
fi
exec "REAL/$c" "$@"
EOP
FAULTY="unzip dd od sha256sum cut sed tr head tail grep cat stat gzip timeout blockdev sync mkdir mv chmod getprop mount umount ls"
mkdir "$t/real" "$t/faulty"
for c in $FAULTY; do
	if [ -e "$t/tools/$c" ]; then cp "$t/tools/$c" "$t/real/$c"; else ln -s "$(command -v "$c")" "$t/real/$c"; fi
	sed "s#REAL/#$t/real/#g" "$t/wrap" > "$t/faulty/$c"
done
chmod +x "$t"/real/* "$t"/faulty/* 2>/dev/null
printf '#!/bin/sh\necho "ELF 64-bit LSB pie executable, ARM aarch64, interpreter /system/bin/linker64"\n' > "$t/tools-file"
mkdir "$t/hostbin"; mv "$t/tools-file" "$t/hostbin/file"
chmod +x "$t"/tools/* "$t"/hostbin/* "$t/bootctl"

# --- 1. the zip ---
TREE=${TREE:-$HOME/android/doha-24.0} OUTTREE=${OUTTREE:-$HOME/android/doha-24.0-mainline}
export TREE OUTTREE
sign=()
[ -d "$TREE/build/target/product/security" ] && [ -f "$OUTTREE/out/host/linux-x86/framework/signapk.jar" ] || sign=(--unsigned)
mk() { PATH="$t/hostbin:$PATH" "$here/make-sideload-zip.sh" "${sign[@]}" --chunk-mib 1 --fw-reference "$t/ref/SHA256SUMS" --fw-name one --fw-reference "$t/ref/SHA256SUMS.2" --fw-name two --bootctl "$t/bootctl" "$@" > "$t/mk.out" 2>&1; }
mk "$t/img" "$t/out" && ok "zip made" || { cat "$t/mk.out"; bad "make-sideload-zip.sh failed"; exit 1; }
zip=$(ls "$t"/out/*.zip)
# the same image, but for an encrypted /data, as all were up to p1261
cp -r "$t/img" "$t/old"; cp "$t/boot.encrypted" "$t/old/boot.img"
(cd "$t/old" && sha256sum boot.img super_system.img super_vendor.img > SHA256SUMS)
mk "$t/old" "$t/out-old" || { cat "$t/mk.out"; bad "no zip of an image that encrypts /data"; }
oldzip=$(ls "$t"/out-old/*.zip)
unzip -v "$zip" 'mainline/data/*' | awk '/\.bin$/ && $2 !~ /^Defl/ { exit 1 }' && ok "the pieces are deflated (zeros in the free space)" || bad "pieces stored in the zip"
[ "$(unzip -p "$zip" mainline/manifest | grep '^data ')-$(unzip -p "$oldzip" mainline/manifest | grep '^data ')" = "data plain-data encrypted" ] &&
	ok "the zip says how the image uses /data" || bad "data line in the manifest"
case $zip in *PRIVATE*) ok "the name says PRIVATE" ;; *) bad "name $zip" ;; esac
if [ ${#sign[@]} = 0 ]; then ok "signed with the test key and verified (make-sideload-zip.sh checks it with openssl)"
else echo "SKIP signature: no source tree"; fi
mk "$t/img" "$t/out" && bad "overwrote a zip" || ok "refuses to overwrite a zip"
mkbad() { # <text> <sed for boot.img>
	rm -rf "$t/img2"; cp -r "$t/img" "$t/img2"; sed -i "$2" "$t/img2/boot.img"
	(cd "$t/img2" && sha256sum boot.img super_system.img super_vendor.img > SHA256SUMS)
	mk "$t/img2" "$t/out2" && bad "made a zip: $1" || ok "maker refuses: $1"
}
mkbad "image for slot A" 's/slot_suffix=_b/slot_suffix=_a/'
mkbad "image without a readable ramdisk" '$ s/$/x/; s/fstab/x/; s/\x1f\x8b/xx/'
mkbad "image with the bring-up timer" 's/androidboot.hardware=doha/androidboot.doha.timeout=9/'
rm -rf "$t/img2"; cp -r "$t/img" "$t/img2"; echo x >> "$t/img2/super_system.img"
mk "$t/img2" "$t/out2" && bad "made a zip from changed images" || ok "maker refuses: SHA256SUMS doesn't match"
unzip -p "$zip" META-INF/com/google/android/update-binary | cmp -s - "$here/sideload-update-binary.sh" && ok "update-binary is in the zip" || bad "update-binary"


# the manifest names modem, bluetooth and dsp too, and the default reference is
# named after the firmware that it is
m=$(unzip -p "$zip" mainline/manifest | grep '^fw ')
[ "$(grep -cE ' modem:[0-9a-f]{64} bluetooth:[0-9a-f]{64} dsp:[0-9a-f]{64}$' <<< "$m")" = 2 ] && ok "the package knows modem, bluetooth and dsp" || bad "no modem, bluetooth or dsp in the manifest: $m"
grep -q "fwnames=(\"Motorola's QPIS30.28-Q3-28-26-4-1-7\")" "$here/make-sideload-zip.sh" && ok "the default firmware name is 4-1-7" || bad "default firmware name"
grep -v ' dsp_b.img$' "$t/ref/SHA256SUMS" > "$t/ref/nodsp"; rm -rf "$t/out3"
mk --fw-reference "$t/ref/nodsp" --fw-name three "$t/img" "$t/out3" && bad "made a zip from a reference without dsp" || ok "maker refuses: reference without dsp_b.img"

# damaged zips: one byte in a data piece, cut off
python3 -I - "$zip" "$t" <<'PY'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1]); b = bytearray(open(sys.argv[1], "rb").read())
i = max(z.infolist(), key=lambda i: i.header_offset if i.filename.startswith("mainline/data/") else -1)
b[i.header_offset + 30 + len(i.filename) + 5000] ^= 1
open(sys.argv[2] + "/flip.zip", "wb").write(b); open(sys.argv[2] + "/cut.zip", "wb").write(b[:len(b) // 2])
PY
unzip -p "$zip" META-INF/com/google/android/update-binary > "$t/ub"

# --- 2. runs on the fake phone; each case has its own folder $j ---
by=dev/block/bootdevice/by-name
sums() { (cd "$1/dev" && find . -type f | sort | xargs sha256sum); }
sums "$t/phone" > "$t/before"
fresh() { rm -rf "$j/p"; cp -r --sparse=always "$t/phone" "$j/p"; cp "$t"/gpt.* "$j/"; }
P=   # extra PATH entry of the sweep
run() { # [<zip>]: exit code in rc, everything for recovery in ui.all, messages in ui
	rm -f "$j/pipe"; mkfifo "$j/pipe"; cat "$j/pipe" > "$j/ui.all" & local c=$!
	(
		export DOHA_SIDELOAD_TEST_ROOT=$j/p PATH=$P$t/tools:$PATH
		echo "$BASHPID" > "$j/p/state/pid"
		[ -n "${SH:-}" ] || [ -e "$j/p/state/dd-kill" ] || exec "$TIMEOUT" -k 2 60 "${SHELLCMD[@]}" "$t/ub" 3 9 "${1:-$zip}" 9> "$j/pipe"
		exec "${SHELLCMD[@]}" "$t/ub" 3 9 "${1:-$zip}" 9> "$j/pipe"
	) > "$j/log" 2>&1 < /dev/null
	rc=$?; wait $c; grep '^ui_print' "$j/ui.all" > "$j/ui"
}
prop() { sed -i "s/^$1=.*/$1=$2/" "$j/p/state/props"; }
st() { echo "$2" > "$j/p/state/$1"; }
bootstate() { # what the bootloader says about its lock, as in /proc/cmdline
	if [ "$1" = none ]; then set -- quiet; else set -- "quiet androidboot.verifiedbootstate=$1 androidboot.bl_state=2"; fi
	echo "$1" > "$j/p/proc/cmdline"
}
disk() { dd if="$t/gpt.$1.p" of="$j/p/dev/block/mmcblk0" conv=notrunc 2> /dev/null; dd if="$t/gpt.${2:-$1}.b" of="$j/p/dev/block/mmcblk0" seek=2015 conv=notrunc 2> /dev/null; }
put() { cp "$1" "$j/p/$by/$2"; }
poke() { printf "$3" | dd of="$j/p/$1" bs=1 seek="$2" conv=notrunc 2> /dev/null; }
untouched() { sums "$j/p" | cmp -s "${1:-$j/before}" - && ! grep -qE '^write|set-active' "$j/p/state/calls" 2> /dev/null; }
refuse() { # <text> <expected message> [<zip>]: exit 1, nothing written, no switch
	sums "$j/p" > "$j/before"
	run "${3:-}"
	if [ $rc = 1 ] && grep -q "$2" "$j/ui" && grep -q "Nothing was changed" "$j/ui" && untouched; then ok "refused, nothing written: $1"
	else bad "$1 (rc=$rc)"; cat "$j/ui"; tail -n 5 "$j/log"; fi
}
is_image() { local p; for p in system_b vendor_b boot_b; do cmp -s "$t/want.$p" "$j/p/$by/$p" || { echo "$p is not the image"; return 1; }; done; }
good() { # <text>
	local w; run
	[ $rc = 0 ] || { bad "$1 (rc=$rc)"; cat "$j/log"; return; }
	w=$(is_image) && ok "$1: written data equals the images" || bad "$1: $w"
}
only_b() { sums "$j/p" | diff "$t/before" - | sed -n 's/^> .*\///p' | sort | tr '\n' ' '; } # partitions that changed
active() { cat "$j/p/state/active"; }
keeps_a() { # <text> <rc> <partitions that may have changed>
	local c; c=$(only_b)
	if [ "$rc" = "$2" ] && [ "$c" = "$3" ] && [ "$(active)" = 0 ] && ! grep -q set-active "$j/p/state/calls"; then ok "$1: slot A stays active, changed: $c"
	else bad "$1 (rc=$rc, changed: $c)"; cat "$j/log"; fi
}
says() { grep -q "$1" "$j/ui" && ok "and says: $1" || { bad "doesn't say: $1"; cat "$j/ui"; }; }

# case <name> <<body: runs side by side with the others, output in order
TIMEOUT=$(command -v timeout) JOBS=${JOBS:-$(n=$(nproc); echo $((n < 8 ? n : 8)))} ncase=0
case_() {
	local body; body=$(cat)
	[[ $1 =~ ${CASES:-.} ]] || return 0
	ncase=$((ncase + 1))
	while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n; done
	( trap - EXIT; j=$t/j$ncase; mkdir "$j"; fresh; eval "$body"; rm -rf "$j/p" ) > "$t/r.$(printf %04d $ncase)" 2>&1 < /dev/null &
}

case_ "good install" <<'C'
good "good install"
[ "$(only_b)" = "boot_b mmcblk0 system_b userdata vendor_b " ] && ok "only slot B, userdata and the partition table changed" || bad "changed: $(only_b)"
[ "$(head -c 8388608 "$j/p/$by/userdata" | tr -d '\0' | wc -c)" = 0 ] && ok "userdata header is zeros, mainline formats it" || bad "userdata"
[ "$(active)" = 1 ] && ok "slot B is active" || bad "slot"
[ "$(grep -E '^write|set-active' "$j/p/state/calls" | uniq | tr '\n' ' ')" = "write system_b write vendor_b write boot_b write userdata bootctl set-active-boot-slot 1 " ] &&
	ok "order: system_b, boot_b, userdata, slot switch last" || bad "order: $(uniq "$j/p/state/calls")"
[ ! -e "$j/p/tmp/doha-mainline" ] && ok "temporary files removed" || bad "temporary files left"
cmp -s "$t/gpt.a.p" "$j/p/tmp/doha-mainline-gpt/primary.bin" && cmp -s "$t/gpt.a.b" "$j/p/tmp/doha-mainline-gpt/backup.bin" && ok "old partition table is kept in /tmp" || bad "no copy of the old partition table"
grep -vqE '^(ui_print .*|set_progress [01]\.[0-9]+|progress 1 0)$' "$j/ui.all" && bad "unknown command to recovery" || ok "only commands recovery knows"
for m in "Power + Volume down" "fastboot erase userdata" "fastboot set_active a"; do says "$m"; done
C
case_ "erased" <<'C'
head -c 12582912 /dev/zero > "$j/p/$by/userdata"; head -c 65536 /dev/zero > "$j/p/$by/metadata"; good "install after 'fastboot erase userdata'"
C
case_ "second firmware version" <<'C'
for f in "$t"/ref/v2.*; do put "$f" "${f##*.}_a"; put "$f" "${f##*.}_b"; done; good "phone with the other known firmware"
C
# bad <name> | <change> | <expected message> [| <zip>]
while IFS='|' read -r n c m z; do
	case_ "$n" <<< "$c
refuse '$n' '$m' ${z:-}"
done <<'L'
wrong device|prop ro.product.device ginkgo|not a Moto G8 Plus
bootloader names another device|prop ro.boot.device ginkgo|bootloader says
wrong model|prop ro.boot.hardware.sku XT2015-2|unknown model
locked bootloader|bootstate green|the bootloader is locked
locked bootloader, own key|bootstate yellow|the bootloader is locked
two boot states on the command line|bootstate "orange androidboot.verifiedbootstate=green"|the bootloader is locked
no boot state on the command line|bootstate none|the bootloader is locked
empty command line|: > "$j/p/proc/cmdline"|kernel command line
old recovery|prop ro.lineage.version 23.2-20261001-UNOFFICIAL-amogus_doha|not LineageOS 24.0
unknown recovery|prop ro.boot.hardware other|unknown recovery
LineageOS in slot B|prop ro.boot.slot_suffix _b|runs from slot B
no slot property|prop ro.boot.slot_suffix ''|which slot
another slot already active|st active 1|other slot is already active
HAL says slot A, partition table says B|disk b|names another active slot
HAL says slot A, the copies disagree|disk a b|copies differ
no active slot in the partition table|disk none|names another active slot
two active slots in the partition table|disk both|names another active slot
partition table can not be flushed|st noflush 1|partition table
slot A not marked successful|st a-unsuccessful 1|Start LineageOS once first
slot A not bootable|st a-unbootable 1|Start LineageOS once first
battery too low|echo 79 > "$j/p/sys/class/power_supply/battery/capacity"|battery is at 79%
battery unreadable|echo oops > "$j/p/sys/class/power_supply/battery/capacity"|can.t read the battery
read-only partition|st ro 1|read-only
boot HAL does not answer|st hal-broken 1|can.t read the slots
started with sideload-auto-reboot|poke $by/misc 64 'recovery\n--sideload_auto_reboot\n'|adb reboot sideload
phone with data|put "$t/used" userdata|still has data
data in the second checkpoint only|put "$t/used1" userdata|still has data
count beyond 32 bits|put "$t/huge" userdata|still has data
unknown data|head -c 12582912 /dev/urandom > "$j/p/$by/userdata"|still has data
metadata in use|put "$t/meta-used" metadata|still has data
metadata in use by its group descriptor|put "$t/meta-used1" metadata|still has data
userdata unreadable, phone with data|put "$t/used" userdata; st dd-noread userdata|unknown if this phone holds data
userdata reads as empty, phone with data|put "$t/used" userdata; st dd-shortread userdata|unknown if this phone holds data
metadata unreadable|st dd-noread metadata|unknown if this phone holds data
firmware A and B differ|echo x >> "$j/p/$by/tz_b"|slot A and B differs (tz)
modem A and B differ|echo x >> "$j/p/$by/modem_b"|slot A and B differs (modem)
unknown modem firmware|echo x >> "$j/p/$by/modem_a"; echo x >> "$j/p/$by/modem_b"|unknown firmware version (modem)
unknown bluetooth firmware|echo x >> "$j/p/$by/bluetooth_a"; echo x >> "$j/p/$by/bluetooth_b"|unknown firmware version (bluetooth)
unknown dsp firmware|echo x >> "$j/p/$by/dsp_a"; echo x >> "$j/p/$by/dsp_b"|unknown firmware version (dsp)
unknown dsp firmware, and the text names the tested one|echo x >> "$j/p/$by/dsp_a"; echo x >> "$j/p/$by/dsp_b"|only tested with: one two
known boot firmware with the modem of another version|put "$t/ref/v2.modem" modem_a; put "$t/ref/v2.modem" modem_b|mix of versions
empty modem partitions|: > "$j/p/$by/modem_a"; : > "$j/p/$by/modem_b"|modem_b can.t be read
no bluetooth partition|rm "$j/p/$by/bluetooth_b"|bluetooth_b is missing
unknown firmware version|echo x >> "$j/p/$by/tz_a"; echo x >> "$j/p/$by/tz_b"|unknown firmware version (tz)
mix of two known firmware versions|put "$t/ref/v2.tz" tz_a; put "$t/ref/v2.tz" tz_b|mix of versions
firmware of both slots unreadable|st dd-noread modem_a; rm "$j/p/$by/modem_b"; ln -s modem_a "$j/p/$by/modem_b"|can.t be read
empty vbmeta_b|head -c 8192 /dev/zero > "$j/p/$by/vbmeta_b"|no vbmeta
vbmeta_b with verification on|poke $by/vbmeta_b 123 '\0'|no vbmeta
another dtbo_b|echo x >> "$j/p/$by/dtbo_b"|another dtbo
missing partition|rm "$j/p/$by/fsg_b"|fsg_b is missing
wrong partition size|truncate -s 2097152 "$j/p/$by/boot_b"|boot_b has another size
partition tables differ|poke dev/block/mmcblk0 1031800 x|partition table
primary partition table: entry changed in both copies|poke dev/block/mmcblk0 5000 x; poke dev/block/mmcblk0 1035656 x|partition table
primary partition table: bad header CRC|poke dev/block/mmcblk0 568 x|partition table
backup partition table: no header|dd if=/dev/zero of="$j/p/dev/block/mmcblk0" bs=512 seek=2047 count=1 conv=notrunc 2> /dev/null|partition table
partition table unreadable|st dd-noread mmcblk0|partition table
partition table reads as empty|st dd-shortread mmcblk0|partition table
damaged zip (one byte)|:|package is damaged|"$t/flip.zip"
damaged zip (cut off)|:|package is damaged|"$t/cut.zip"
L
# where the shell under test finds the real command
real() { if [ -n "${SH:-}" ]; then echo "/system/bin/$1"; else command -v "$1"; fi; }
# the cable is pulled: from the Nth unpacked file on, the package is gone
gone() { # <n>
	cp "$zip" "$j/p/package.zip"
	mkdir "$j/tools"; printf '#!/bin/sh\necho x >> "%s"\n[ "$(wc -l < "%s")" -lt %s ] || rm -f "%s"\nexec "%s" "$@"\n' "$j/n" "$j/n" "$1" "$j/p/package.zip" "$(real unzip)" > "$j/tools/unzip"
	chmod +x "$j/tools/unzip"; P=$j/tools:; run "$j/p/package.zip"; P=
}
case_ "cable pulled while checking" <<'C'
sums "$j/p" > "$j/before"; gone 4
[ $rc = 1 ] && untouched && ok "cable pulled while checking: nothing written" || bad "cable pulled while checking (rc=$rc)"; says "connection to the PC was lost"
C
case_ "cable pulled while writing" <<'C'
gone $(($(unzip -p "$zip" mainline/manifest | sed -n "s/^chunks //p") + 4)); keeps_a "cable pulled while writing" 1 "system_b "; says "connection to the PC was lost"
C

# tools that fail for one input only, on a phone where it matters
tool() { mkdir -p "$j/tools"; printf '#!/bin/sh\n%s\nexec "%s" "$@"\n' "$2" "$(real "$1")" > "$j/tools/$1"; chmod +x "$j/tools/$1"; }
case_ "hash fails" <<'C'
echo x >> "$j/p/$by/modem_b"; sums "$j/p" > "$j/before"
tool sha256sum 'f=$(mktemp); cat > "$f"; if grep -q "^modem" "$f"; then rm "$f"; exit 1; fi; exec < "$f"; rm "$f"'
P=$j/tools:; run; P=
[ $rc = 1 ] && untouched && ok "modem A and B differ and neither can be hashed: refused" || bad "accepted two failed hashes (rc=$rc)"
C
whole_or_a() { { [ $rc = 0 ] && [ "$(active)" = 1 ] && is_image > /dev/null; } || { [ $rc != 0 ] && [ "$(active)" = 0 ]; }; }
case_ "list lost" <<'C'
tool grep 'case $1 in " system_b ") exit 2 ;; esac'; P=$j/tools:; run; P=
whole_or_a && ok "list of pieces lost (memory full): no half install that says Done" || bad "list of pieces lost: rc=$rc, slot $(active) active, $(is_image)"
C
case_ "list cut" <<'C'
tool sed 'case $2 in "s/^chunk //p") "'"$(real sed)"'" "$@" | head -n 1; exit 0 ;; esac'; P=$j/tools:; run; P=
whole_or_a && ok "list of pieces cut off: no half install that says Done" || bad "list of pieces cut off: rc=$rc, slot $(active) active"
C

# failures while writing: LineageOS must stay the active slot
if [ -z "${SH:-}" ]; then case_ "killed" <<'C'
st dd-kill system_b; run 2> /dev/null; keeps_a "killed while writing system_b" 137 "system_b "
rm "$j/p/state/dd-kill"; good "installing again after that"
C
fi
case_ "write fails" <<'C'
st dd-fail system_b; run; keeps_a "system_b can't be written" 1 ""
C
case_ "system_b lost" <<'C'
st dd-lose system_b; run; keeps_a "system_b reads back wrong" 1 ""; says "does not hold what was written"
C
case_ "boot_b lost" <<'C'
st dd-lose boot_b; run; keeps_a "boot_b reads back wrong" 1 "system_b vendor_b "
C
case_ "userdata fails" <<'C'
st dd-fail userdata; run; keeps_a "userdata can't be prepared" 1 "boot_b system_b vendor_b "
C

# the slot switch: what the script says must fit what is in the partition table
gpt_is() { # <primary> [<backup>]
	cmp -s -n 17408 "$t/gpt.$1.p" "$j/p/dev/block/mmcblk0" && tail -c 16896 "$j/p/dev/block/mmcblk0" | cmp -s - "$t/gpt.${2:-$1}.b"
}
one_switch() { [ "$(grep -c set-active "$j/p/state/calls")" = 1 ] && ok "and writes the partition table only once" || bad "more than one slot switch"; }
uncertain() { # <text> <primary> <backup>
	[ $rc = 1 ] && gpt_is "$2" "$3" && ! grep -qiE "is still active|safe to" "$j/ui" && ok "$1: exit 1, nothing repaired" || { bad "$1 (rc=$rc)"; cat "$j/ui"; }
	says "NOT certain"; says "Do NOT restart"; says "adb pull /tmp/doha-mainline-gpt"; one_switch
	cmp -s "$t/gpt.a.p" "$j/p/tmp/doha-mainline-gpt/primary.bin" && ok "and the old partition table is there" || bad "old partition table is gone"
}
case_ "slot B marked successful" <<'C'
disk a7; good "phone whose slot B is marked successful"; gpt_is b && ok "and slot B is active in both copies" || bad "partition table"
C
case_ "switch fails" <<'C'
st switch 'fails'; run
[ $rc = 1 ] && gpt_is a && ok "failed slot switch: nothing changed" || bad "failed slot switch (rc=$rc)"
says "It is safe to restart"; says "Slot A is still active"; says "start of the empty userdata"; one_switch
C
case_ "switch fails, B successful" <<'C'
disk a7; st switch 'fails'; run
[ $rc = 1 ] && gpt_is a7 && ok "failed slot switch, slot B marked successful: nothing changed" || bad "failed slot switch (rc=$rc)"
says "It is safe to restart"
C
case_ "switch fails, HAL dead" <<'C'
st switch 'fails dies'; run
[ $rc = 1 ] && gpt_is a && ok "HAL dead after a failed switch: nothing changed" || bad "HAL dead (rc=$rc)"
says "It is safe to restart"; one_switch
C
case_ "switch lies" <<'C'
st switch 'lies'; run
[ $rc = 0 ] && gpt_is b && is_image > /dev/null && ok "complete slot switch that reports an error: installed" || bad "complete switch with error (rc=$rc)"
says "reported error 70"; says "Done"; one_switch
C
case_ "switch says yes, does nothing" <<'C'
st switch 'nothing'; run
[ $rc = 1 ] && gpt_is a && ok "slot switch that only claims success: not Done" || bad "claimed switch (rc=$rc)"
says "It is safe to restart"
C
case_ "half switch" <<'C'
st switch 'primary'; run; uncertain "only the primary copy switched" b a
C
case_ "half switch, B successful" <<'C'
disk a7; st switch 'primary'; run
[ $rc = 1 ] && gpt_is b a7 && ok "only the primary copy switched, slot B marked successful: exit 1, nothing repaired" || bad "half switch (rc=$rc)"; says "NOT certain"
C
case_ "torn primary" <<'C'
st switch 'torn'; run; uncertain "primary copy torn, backup good" torn a
C
case_ "torn primary, HAL dead" <<'C'
st switch 'torn dies fails'; run; uncertain "primary copy torn, HAL dead" torn a
C
case_ "unreadable after the switch" <<'C'
st switch 'noflush'; run; uncertain "partition table can't be flushed after the switch" b b
C
case_ "saved table" <<'C'
mkdir -p "$j/p/tmp/doha-mainline-gpt"; echo precious > "$j/p/tmp/doha-mainline-gpt/primary.bin"
good "install with a table saved by an earlier run"
[ "$(cat "$j/p/tmp/doha-mainline-gpt/primary.bin")" = precious ] && cmp -s "$t/gpt.a.p" "$j/p/tmp/doha-mainline-gpt-2/primary.bin" && cmp -s "$t/gpt.a.b" "$j/p/tmp/doha-mainline-gpt-2/backup.bin" &&
	ok "the saved table is kept, the new one is next to it" || bad "saved table"
C
case_ "saved table, refused" <<'C'
mkdir -p "$j/p/tmp/doha-mainline-gpt"; echo precious > "$j/p/tmp/doha-mainline-gpt/primary.bin"; disk torn a; run
[ $rc = 1 ] && [ "$(cat "$j/p/tmp/doha-mainline-gpt/primary.bin")" = precious ] && ok "a refused run keeps the saved table" || bad "saved table lost (rc=$rc)"
C

# mainline's own recovery: same zip, own slot, /data kept. The battery has the
# name it has there (measured in p1260's recovery), and no other.
ps=sys/class/power_supply
updating() {
	prop ro.boot.hardware doha; prop ro.boot.slot_suffix _b; prop ro.product.device amogus_doha_mainline
	st active 1; disk b; put "$t/used" userdata; put "$t/meta-used" metadata
	mkdir -p "$j/p/state/data/misc" "$j/p/state/data/system"
	mv "$j/p/$ps/battery" "$j/p/$ps/pmi632-battery"; echo 55 > "$j/p/$ps/pmi632-battery/capacity"
	sums "$j/p" > "$j/before"
}
# partitions an update changed; it may never be more than these three
changed() { sums "$j/p" | diff "$j/before" - | sed -n 's/^> .*\///p' | sort | tr '\n' ' '; }
own_only() { [ -z "$(changed | tr ' ' '\n' | grep -vxE 'system_b|vendor_b|boot_b|')" ] && ! grep -q set-active "$j/p/state/calls" 2> /dev/null; }
case_ "update" <<'C'
updating; good "update from mainline's own recovery"
[ "$(changed)" = "boot_b system_b vendor_b " ] && own_only && ok "update changes only system_b, vendor_b and boot_b: /data, slot A, vbmeta, dtbo and the partition table stay" || bad "update changed: $(changed)"
C
rw_again() { ! grep -q '^blockdev --setr[ow] userdata' "$j/p/state/calls" || [ "$(grep '^blockdev' "$j/p/state/calls" | tail -n 1)" = "blockdev --setrw userdata" ]; }
encrypted() { mkdir -p "$j/p/state/data/unencrypted/key"; }
mounted_data() { rmdir "$j/p/data" 2> /dev/null; ln -s state/data "$j/p/data"; echo "/dev/block/mmcblk0p79 /data f2fs rw 0 0" >> "$j/p/proc/mounts"; }
case_ "update, other data" <<'C'
updating; good "update with a plain /data"; rw_again && ok "userdata is writable again" || bad "userdata stays read-only"
[ -d "$j/p/state/data/misc" ] && ok "/data is untouched" || bad "/data is gone"
fresh; updating; mounted_data; good "update, plain /data already mounted by recovery"
! grep -q '^blockdev --setro' "$j/p/state/calls" && ok "and it isn't made read-only" || bad "made a mounted /data read-only"
fresh; updating; rm -r "$j/p/state/data"; put "$t/phone/$by/userdata" userdata; good "update, /data just formatted"
fresh; updating; rm -r "$j/p/state/data"; head -c 12582912 /dev/zero > "$j/p/$by/userdata"; good "update, /data erased"
C
case_ "update, encrypted data" <<'C'
updating; encrypted; refuse "update, encrypted /data" "can't read the data"
for m in "data is encrypted, this version needs it plain" "Factory reset, Format data" "erases EVERYTHING"; do says "$m"; done
rw_again && ok "userdata is writable again" || bad "userdata stays read-only"
fresh; updating; encrypted; mounted_data; refuse "update, encrypted /data already mounted by recovery" "can't read the data"
fresh; updating; refuse "update to an image that encrypts, plain /data" "can't read the data" "$oldzip"
fresh; updating; encrypted; cp "$t/boot.encrypted" "$t/want.old"; run "$oldzip"
[ $rc = 0 ] && own_only && ok "update to an image that encrypts, encrypted /data" || { bad "old image over encrypted data (rc=$rc)"; cat "$j/ui"; }
C
while IFS='|' read -r n c m; do
	case_ "$n" <<< "updating; $c
refuse '$n' '$m'"
done <<'L'
update, /data can not be mounted|rm -r "$j/p/state/data"|can.t see whether
update, /data without a first start|rm -r "$j/p/state/data/misc"|can.t see whether
update, mounts unreadable|rm "$j/p/proc/mounts"|can.t read what is mounted
update, battery too low|echo 49 > "$j/p/$ps/pmi632-battery/capacity"|battery is at 49%
update, battery unreadable|echo oops > "$j/p/$ps/pmi632-battery/capacity"|can.t read the battery
update, no battery|rm -r "$j/p/$ps/pmi632-battery"|can.t read the battery
update, slot A active|disk a|names another active slot
update, started with sideload-auto-reboot|poke $by/misc 64 'recovery\n--sideload_auto_reboot\n'|adb reboot sideload
update, unknown firmware|echo x >> "$j/p/$by/tz_b"|unknown firmware version (tz)
update, unknown modem firmware|echo x >> "$j/p/$by/modem_b"|unknown firmware version (modem)
update, unknown bluetooth firmware|echo x >> "$j/p/$by/bluetooth_b"|unknown firmware version (bluetooth)
update, unknown dsp firmware|echo x >> "$j/p/$by/dsp_b"|unknown firmware version (dsp)
update, modem of another version|put "$t/ref/v2.modem" modem_b|mix of versions
update, modem unreadable|st dd-noread modem_b|modem_b can.t be read
update, read-only partition|st ro 1|read-only
L
for part in system_b boot_b; do case_ "update, $part lost" <<C
updating; st dd-lose $part; run
[ \$rc = 1 ] && own_only && ok "update, $part reads back wrong: stops, nothing else touched" || bad "update, $part lost (rc=\$rc, changed: \$(changed))"
says "does not hold what was written"; says "Stay in recovery and install this package again"
C
done

# --- 3. sweep: each command call fails once ---
# On a good phone the end must be either a complete install or slot A active;
# on a phone with data nothing may be written at all. An update may only say
# Done with the whole image written, and never touch anything but slot B.
sweep() { # <how> <command> <call>...
	local how=$1 c=$2 n runs=0; shift 2
	for n in "$@"; do
		fresh; echo "$c $n $how" > "$j/p/state/fault"; P=$t/faulty:; run; P=
		if [ $rc = 0 ]; then { [ "$(active)" = 1 ] && gpt_is b && is_image > /dev/null; } || bad "$c call $n $how: says Done, but the install is not complete"
		elif gpt_is b; then ! grep -qiE "is still active|safe to" "$j/ui" && grep -q "NOT certain" "$j/ui" || bad "$c call $n $how: slot B is active, but the text says something else"
		else gpt_is a || bad "$c call $n $how: exit $rc, partition table is neither old nor new"; fi
		if [ "$n" -le "$(grep -cx "$c" "$t/count.data")" ]; then
			fresh; put "$t/used" userdata; put "$t/meta-used" metadata; sums "$j/p" > "$j/before"
			echo "$c $n $how" > "$j/p/state/fault"; P=$t/faulty:; run; P=
			[ $rc = 1 ] && untouched || bad "$c call $n $how: wrote to a phone with data (exit $rc)"
		fi
		if [ "$n" -le "$(grep -cx "$c" "$t/count.up")" ]; then
			fresh; updating; echo "$c $n $how" > "$j/p/state/fault"; P=$t/faulty:; run; P=
			own_only && { [ $rc != 0 ] || is_image > /dev/null; } || bad "$c call $n $how: update ends with exit $rc, changed: $(changed)"
		fi
		if [ "$n" -le "$(grep -cx "$c" "$t/count.enc")" ]; then
			fresh; updating; encrypted; echo "$c $n $how" > "$j/p/state/fault"; P=$t/faulty:; run; P=
			[ $rc = 1 ] && untouched || bad "$c call $n $how: wrote over a system with encrypted data (exit $rc)"
		fi
		runs=$((runs + 1))
	done
	echo "sweep $runs"
}
if [ -z "${SH:-}" ] && [ "${SWEEP:-}" != no ] && [[ "sweep" =~ ${CASES:-.} ]]; then
	wait
	j=$t/j0; mkdir "$j"; P=$t/faulty:
	fresh; echo none > "$j/p/state/fault"; run; [ $rc = 0 ] || { bad "sweep: the run without a fault failed"; tail -n 5 "$j/log"; }; cp "$j/p/state/count" "$t/count"
	fresh; echo none > "$j/p/state/fault"; put "$t/used" userdata; run; cp "$j/p/state/count" "$t/count.data"
	fresh; updating; echo none > "$j/p/state/fault"; run; [ $rc = 0 ] || { bad "sweep: the update without a fault failed"; tail -n 5 "$j/log"; }; cp "$j/p/state/count" "$t/count.up"
	fresh; updating; encrypted; echo none > "$j/p/state/fault"; run; cp "$j/p/state/count" "$t/count.enc"; P=
	for c in $FAULTY; do
		max=$(for f in count count.up; do grep -cx "$c" "$t/$f"; done | sort -n | tail -n 1) # mount and ls: updates only
		[ "$max" -gt 0 ] || continue
		for how in gone silent cut; do
			if [ "${SWEEP:-}" = all ]; then seq "$max" | paste -sd ' \n' | paste -sd ' \n'
			else printf '%s\n' 1 $(((max + 1) / 2)) "$max" | sort -nu | paste -sd ' '; fi > "$t/calls"
			while read -r calls; do case_ "sweep" <<< "sweep $how $c $calls"; done < "$t/calls"
		done
	done
fi
wait
cat "$t"/r.* 2>/dev/null | grep -v '^sweep '
! grep -q '^FAIL' "$t"/r.* 2>/dev/null || fail=1
# a case with a syntax error says neither ok nor FAIL
for r in "$t"/r.*; do [ ! -e "$r" ] || grep -qE "^(ok|FAIL|sweep) " "$r" || { echo "FAIL a case that did not run: $(head -1 "$r")"; fail=1; }; done
n=0; while read -r _ k; do n=$((n + k)); done < <(cat "$t"/r.* 2>/dev/null | grep '^sweep ')
if [ $n -gt 0 ]; then
	[ $fail = 1 ] && echo "sweep: $n single failures tried" || ok "sweep: $n single failures, never a wrong Done, never a write to a phone with data, an update only writes slot B"
fi

[ $fail = 0 ] && echo "selftest-sideload: PASS" || echo "selftest-sideload: FAIL"
exit $fail
