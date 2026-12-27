#!/bin/bash
# Selftest for the host-only packaging scripts (#257): make-set.sh builds a set
# and MANIFEST from an image dir, check-no-firmware.sh refuses firmware and
# images. Both only read and copy files. A fake `fastboot` first in PATH logs
# every call and the test proves none happens. No phone, no real fastboot, no
# real firmware (a fixture reference dir via FW_HASH_DIRS). Usage: selftest.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'chmod -R u+rwx "$t" 2>/dev/null; rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
mkdir "$t/bin"
printf '#!/bin/sh\necho "$*" >> "%s/calls"\nexit 0\n' "$t" > "$t/bin/fastboot"
cp "$t/bin/fastboot" "$t/bin/adb"; chmod +x "$t/bin/fastboot" "$t/bin/adb"
export PATH="$t/bin:$PATH"; : > "$t/calls"

# 1. make-set.sh on a fake image dir.
mkdir "$t/img"
{ printf 'ANDROID!'; head -c 100 /dev/zero | tr '\0' ' '; printf 'androidboot.slot_suffix=_b'; } > "$t/img/boot.img"
echo system > "$t/img/super_system.img"; echo vendor > "$t/img/super_vendor.img"
(cd "$t/img" && sha256sum boot.img super_system.img super_vendor.img > SHA256SUMS)
"$here/make-set.sh" --build-type user --variants test-var "$t/img" "$t/set" > "$t/make.out" 2>&1 && ok "make-set.sh builds a set" || { cat "$t/make.out"; bad "make-set.sh failed"; }
m=$t/set/MANIFEST
grep -qx 'build_type user' "$m" && grep -qx 'variants test-var' "$m" && ok "MANIFEST carries the build-type and variants labels" || bad "MANIFEST labels"
[ "$(grep -c '^flash ' "$m")" = 3 ] && grep -q '^flash boot_b ' "$m" && grep -q '^flash system_b ' "$m" && grep -q '^flash vendor_b ' "$m" && ok "MANIFEST lists exactly boot_b, system_b, vendor_b" || bad "MANIFEST flash lines"
h=$(sha256sum "$t/set/boot.img" | cut -d' ' -f1); grep -q "^flash boot_b $h " "$m" && ok "MANIFEST sha256 matches the copied boot.img" || bad "MANIFEST sha256"
[ -f "$t/set/PRIVATE-CONTAINS-FIRMWARE" ] && [ ! -e "$t/set/install.sh" ] && ok "set has the private marker and no installer" || bad "marker or stray installer"
# refusals
"$here/make-set.sh" "$t/img" "$t/set" > /dev/null 2>&1 && bad "non-empty outdir accepted" || ok "non-empty outdir refused"
mkdir "$t/img2"; cp "$t/img"/* "$t/img2/"; echo x >> "$t/img2/super_system.img"
"$here/make-set.sh" "$t/img2" "$t/set2" > /dev/null 2>&1 && bad "bad SHA256SUMS accepted" || ok "SHA256SUMS mismatch refused"
mkdir "$t/img3"; cp "$t/img"/* "$t/img3/"; echo 'ANDROID! no suffix' > "$t/img3/boot.img"
(cd "$t/img3" && sha256sum boot.img super_system.img super_vendor.img > SHA256SUMS)
"$here/make-set.sh" "$t/img3" "$t/set3" > /dev/null 2>&1 && bad "boot.img without _b accepted" || ok "boot.img without slot_suffix=_b refused"
rm -f "$t/img3/super_vendor.img"
"$here/make-set.sh" "$t/img3" "$t/set4" > /dev/null 2>&1 && bad "missing file accepted" || ok "missing image refused"
# review #259 c18969: false passes of make-set.sh
mkdir "$t/img5"; cp "$t/img"/* "$t/img5/"; (cd "$t/img5" && sha256sum boot.img > SHA256SUMS)
"$here/make-set.sh" "$t/img5" "$t/set5" > /dev/null 2>&1 && bad "SHA256SUMS listing only boot.img accepted" || ok "SHA256SUMS that leaves out an image refused"
mkdir "$t/img6"; cp "$t/img"/* "$t/img6/"; echo ro.x=1 > "$t/img6/system-build.prop"
"$here/make-set.sh" "$t/img6" "$t/set6" > /dev/null 2>&1 && bad "system-build.prop outside SHA256SUMS accepted" || ok "system-build.prop not in SHA256SUMS refused"
(cd "$t/img6" && sha256sum boot.img super_system.img super_vendor.img system-build.prop > SHA256SUMS)
"$here/make-set.sh" "$t/img6" "$t/set6" > /dev/null 2>&1 && grep -q '^file - .* system-build.prop$' "$t/set6/MANIFEST" && ok "system-build.prop covered by SHA256SUMS is copied and in MANIFEST" || bad "system-build.prop set"
mkdir "$t/repo"; git -C "$t/repo" init -q && git -C "$t/repo" remote add origin https://github.com/example/example.git
"$here/make-set.sh" "$t/img" "$t/repo/sub/set" > /dev/null 2>&1 && bad "outdir inside a git work tree accepted" || { [ ! -e "$t/repo/sub" ] && ok "outdir inside a git work tree (GitHub remote) refused, nothing written" || bad "git work tree refusal wrote files"; }
mkdir -p "$t/repo/.git/x"; "$here/make-set.sh" "$t/img" "$t/repo/.git/x/set" > /dev/null 2>&1 && bad "outdir inside .git accepted" || ok "outdir inside a .git dir refused"
"$here/make-set.sh" "$t/img" "$HOME/doha_android/out/selftest-never-$$" > /dev/null 2>&1 && bad "outdir under ~/doha_android accepted" || { [ ! -e "$HOME/doha_android/out/selftest-never-$$" ] && ok "outdir under ~/doha_android refused" || bad "doha_android refusal wrote files"; }
mkdir "$t/badcp"; printf '#!/bin/sh\nfor a; do case $a in *super_vendor.img) exit 1;; esac; done\nexec /bin/cp "$@"\n' > "$t/badcp/cp"; chmod +x "$t/badcp/cp"
PATH="$t/badcp:$PATH" "$here/make-set.sh" "$t/img" "$t/set7" > /dev/null 2>&1 && bad "failed cp not reported" || { [ -f "$t/set7/PRIVATE-CONTAINS-FIRMWARE" ] && ok "failed cp: make-set fails and the outdir keeps its PRIVATE marker" || bad "failed cp left an outdir without the marker"; }
[ ! -s "$t/calls" ] && ok "make-set.sh made no fastboot/adb call" || bad "make-set.sh called fastboot/adb"

# 2. the scripts contain no write verb or device access.
bad_verbs=$(grep -nE 'fastboot|adb |sgdisk|parted|gdisk|avbtool|dd +[^|]*of=|/dev/block' "$here/make-set.sh" "$here/check-no-firmware.sh" | grep -v '^[^:]*:[0-9]*:\s*#')
[ -z "$bad_verbs" ] && ok "no fastboot/adb/partition-tool text in the scripts" || bad "device verb: $bad_verbs"

# 3. check-no-firmware.sh against a fixture reference dir (no real firmware).
cnf="$here/check-no-firmware.sh"
mkdir "$t/ref"; head -c 4096 /dev/urandom > "$t/ref/blob.dat"
export FW_HASH_DIRS="$t/ref"
mkdir "$t/pk"; cp "$here"/*.sh "$t/pk/"; echo "docs only" > "$t/pk/README.md"
"$cnf" "$t/pk" > "$t/cnf.out" 2>&1 && ok "check-no-firmware: scripts and docs pass" || { bad "clean tree refused"; cat "$t/cnf.out"; }
fresh_pk2() { chmod -R u+rwx "$t/pk2" 2>/dev/null; rm -rf "$t/pk2"; cp -r "$t/pk" "$t/pk2"; }
cnf_fail() { local l=$1; shift; fresh_pk2; "$@"
	"$cnf" "$t/pk2" > "$t/cnf.out" 2>&1; [ $? = 1 ] && ok "check-no-firmware: $l refused" || bad "check-no-firmware: $l not refused"; }
# as cnf_fail, and the output must name the reason (a refusal for another
# reason, e.g. "unknown binary", must not hide a missing magic check)
cnf_why() { local l=$1 why=$2; shift 2; fresh_pk2; "$@"
	"$cnf" "$t/pk2" > "$t/cnf.out" 2>&1; [ $? = 1 ] && grep -q -- "$why" "$t/cnf.out" && ok "check-no-firmware: $l refused ($why)" || { bad "check-no-firmware: $l not refused for '$why'"; cat "$t/cnf.out"; }; }
# fake image: zero-filled file with magic bytes (octal escapes) at an offset
fake() { head -c 8192 /dev/zero > "$1"; printf "$3" | dd of="$1" bs=1 seek="$2" conv=notrunc status=none; }
cnf_fail "renamed copy of a reference file (hash)" cp "$t/ref/blob.dat" "$t/pk2/notes.dat"
cnf_fail ".mbn name" sh -c "echo x > $t/pk2/foo.mbn"
cnf_fail ".img" sh -c "echo x > $t/pk2/boot.img"
cnf_fail "a folder holding an image" sh -c "mkdir $t/pk2/out && echo x > $t/pk2/out/system.img"
cnf_fail "sparse image under another name" sh -c "printf '\\072\\377\\046\\355rest' > $t/pk2/data.bin"
cnf_fail "Android boot magic under another name" sh -c "printf 'ANDROID!rest' > $t/pk2/data2.bin"
cnf_fail "firmware path component" sh -c "mkdir $t/pk2/firmware && echo x > $t/pk2/firmware/a.txt"
# hardening rules (PR 708 review): each refused, plus clean look-alikes pass
for n in a630_gpmu.fw bdwlan.bin qwlan.bin wcnss.bin keymaster.bin gpu.fw x.hex x.tlv x.b01 x.jsn qca_x.dat wcnss_x.dat venus_x.dat bdwlan_x.dat qwlan_x.dat mba_x.dat a650_x.dat keymaster_x.dat km4_x.dat cmnlib_x.dat widevine_x.dat tz_x.dat hyp_x.dat abl_x.dat xbl_x.dat cs35l41-dsp1-prot.wmfw cs35l41-tune.bin; do
	cnf_fail "name/extension rule $n" sh -c "echo x > $t/pk2/$n"; done
cnf_fail "ELF magic under a plain name" sh -c "printf '\\177ELFrest' > $t/pk2/notes.dat"
cnf_fail "symlink pointing outside the set" ln -s /etc/hostname "$t/pk2/link"
cnf_fail "dangling symlink" ln -s nowhere "$t/pk2/dangle"
cnf_fail "symlink to a reference file outside" ln -s "$t/ref/blob.dat" "$t/pk2/l2"
cnf_fail "zip archive inside" sh -c "printf 'PK\\003\\004rest' > $t/pk2/data.dat"
cnf_fail "tar inside" sh -c "tar -cf $t/pk2/data.dat -C $t/pk README.md"
cnf_fail "gzip inside" sh -c "echo hi | gzip > $t/pk2/data.dat"
cnf_fail "xz inside" sh -c "echo hi | xz > $t/pk2/data.dat"
cnf_fail "lz4 inside" sh -c "printf '\\004\\042\\115\\030rest' > $t/pk2/data.dat"
cnf_fail "cpio inside" sh -c "printf '070701rest' > $t/pk2/data.dat"
# review #259 c18969: each of these passed before
if [ "$(id -u)" != 0 ]; then
	cnf_why "mode-000 ELF" "unreadable file" sh -c "printf '\\177ELFrest' > $t/pk2/notes.dat; chmod 000 $t/pk2/notes.dat"
	cnf_why "mode-000 copy of a reference blob" "unreadable file" sh -c "cp $t/ref/blob.dat $t/pk2/x.dat; chmod 000 $t/pk2/x.dat"
	cnf_why "unreadable subdirectory" "find could not read" sh -c "mkdir $t/pk2/d; echo x > $t/pk2/d/fw.mbn; chmod 000 $t/pk2/d"
	cnf_why "untraversable subdirectory" "unreadable directory\\|find could not read" sh -c "mkdir $t/pk2/d; echo x > $t/pk2/d/a.md; chmod 444 $t/pk2/d"
	python3 -I -c 'import io,sys,tarfile
with tarfile.open(sys.argv[1],"w") as z:
  for n,m,d in (("README.md",0o644,b"docs\n"),("blob.dat",0o000,b"\x7fELF"+bytes(64))):
    i=tarfile.TarInfo(n); i.mode=m; i.size=len(d); z.addfile(i,io.BytesIO(d))' "$t/m000.tar"
	"$cnf" "$t/m000.tar" > "$t/cnf.out" 2>&1; [ $? = 1 ] && grep -q "unreadable file" "$t/cnf.out" && ok "check-no-firmware: tar with a mode-000 member refused" || { bad "mode-000 tar member not refused"; cat "$t/cnf.out"; }
else
	echo "skip mode-000 cases: running as root reads everything"
fi
cnf_why "raw ext4 under a neutral name" "ext4" fake "$t/pk2/data.dat" 1080 '\123\357'
cnf_why "raw erofs under a neutral name" "erofs" fake "$t/pk2/data.dat" 1024 '\342\341\365\340'
cnf_why "LP metadata at 4096 under a neutral name" "LP/super" fake "$t/pk2/data.dat" 4096 'gDla'
cnf_why "LP metadata at 0 under a neutral name" "LP/super" fake "$t/pk2/data.dat" 0 'gDla'
cnf_why "vendor_boot under a neutral name" "VNDRBOOT" fake "$t/pk2/data.dat" 0 'VNDRBOOT'
cnf_why "squashfs under a neutral name" "squashfs" fake "$t/pk2/data.dat" 0 'hsqs'
cnf_why "lz4 legacy (Android ramdisk)" "archive" sh -c "printf '\\002\\041\\114\\030rest' > $t/pk2/data.dat"
cnf_why "random blob named modem.txt" "unknown binary" sh -c "head -c 4096 /dev/urandom > $t/pk2/modem.txt"
cnf_why "random blob under a neutral name" "unknown binary" sh -c "head -c 4096 /dev/urandom > $t/pk2/notes.dat"
cnf_why "firmware_mnt directory" "firmware path" sh -c "mkdir $t/pk2/firmware_mnt && echo x > $t/pk2/firmware_mnt/a.md"
cnf_why "image directory (modem partition)" "firmware path" sh -c "mkdir -p $t/pk2/x/image && echo x > $t/pk2/x/image/a.md"
cnf_why "lib/firmware path" "firmware path" sh -c "mkdir -p $t/pk2/lib/firmware && echo x > $t/pk2/lib/firmware/a.md"
cnf_why "fifo" "special file" mkfifo "$t/pk2/pipe"
mkdir "$t/empty"; "$cnf" "$t/empty" > "$t/cnf.out" 2>&1; [ $? = 2 ] && ok "check-no-firmware: empty dir is an error (2), not clean" || bad "empty dir not refused"
fresh_pk2; head -c 512 /dev/urandom > "$t/pk2/ours.dat"; printf '%s  ours.dat  # selftest\n' "$(sha256sum < "$t/pk2/ours.dat" | cut -d' ' -f1)" > "$t/allow"
BLOB_ALLOWLIST="$t/allow" "$cnf" "$t/pk2" > "$t/cnf.out" 2>&1 && ok "check-no-firmware: a blob listed in the allowlist passes" || { bad "allowlisted blob refused"; cat "$t/cnf.out"; }
fresh_pk2; printf '\177ELF' > "$t/pk2/ours.dat"; head -c 64 /dev/zero >> "$t/pk2/ours.dat"; printf '%s  ours.dat\n' "$(sha256sum < "$t/pk2/ours.dat" | cut -d' ' -f1)" > "$t/allow"
BLOB_ALLOWLIST="$t/allow" "$cnf" "$t/pk2" > "$t/cnf.out" 2>&1; [ $? = 1 ] && ok "check-no-firmware: the allowlist does not lift the ELF rule" || bad "allowlist lifted ELF"
BLOB_ALLOWLIST="$t/nonexistent" "$cnf" "$t/pk" > /dev/null 2>&1; [ $? = 2 ] && ok "check-no-firmware: missing allowlist is a setup error (2)" || bad "missing allowlist exit"
printf '\211PNG\r\n\032\n' > "$t/pk3png"; head -c 64 /dev/zero >> "$t/pk3png"
rm -rf "$t/pk3"; cp -r "$t/pk" "$t/pk3"; echo "plain data" > "$t/pk3/notes.dat"; echo ok > "$t/pk3/table.csv"; ln -s README.md "$t/pk3/inner-link"; cp "$t/pk3png" "$t/pk3/shot.png"; printf 'tekst \303\251\n' > "$t/pk3/utf8.md"; : > "$t/pk3/empty.txt"
"$cnf" "$t/pk3" > "$t/cnf.out" 2>&1; [ $? = 1 ] && grep -q 'shot.png' "$t/cnf.out" && ok "check-no-firmware: an unlisted picture is refused (no header exemption)" || { bad "unlisted picture passed"; cat "$t/cnf.out"; }
printf '%s  shot.png  # selftest\n' "$(sha256sum < "$t/pk3png" | cut -d' ' -f1)" > "$t/allow3"
BLOB_ALLOWLIST="$t/allow3" "$cnf" "$t/pk3" > "$t/cnf.out" 2>&1 && ok "check-no-firmware: clean data files, an inside symlink and a listed picture pass" || { bad "clean look-alikes refused"; cat "$t/cnf.out"; }
for hdr in '\211PNG\r\n\032\n' '\377\330\377\340' 'GIF89a' '%%PDF-1.4\n'; do
	rm -rf "$t/pk4"; cp -r "$t/pk" "$t/pk4"; { printf "$hdr"; head -c 256 /dev/urandom; } > "$t/pk4/img.dat"
	"$cnf" "$t/pk4" > /dev/null 2>&1; [ $? = 1 ] && ok "check-no-firmware: blob behind a picture/PDF header refused" || bad "blob behind header passed ($hdr)"
done
"$cnf" "$t/set" > /dev/null 2>&1; [ $? = 1 ] && ok "check-no-firmware: a make-set.sh set itself is refused" || bad "make-set set not refused"
rm -rf "$t/pk2"; cp -r "$t/pk" "$t/pk2"; cp "$t/ref/blob.dat" "$t/pk2/notes.dat"; tar -czf "$t/bad.tar.gz" -C "$t/pk2" .
"$cnf" "$t/bad.tar.gz" > /dev/null 2>&1; [ $? = 1 ] && ok "check-no-firmware: archive with firmware refused" || bad "archive not refused"
tar -czf "$t/good.tar.gz" -C "$t/pk" .
"$cnf" "$t/good.tar.gz" > /dev/null 2>&1 && ok "check-no-firmware: clean archive passes" || bad "clean archive refused"
FW_HASH_DIRS="$t/nonexistent" "$cnf" "$t/pk" > /dev/null 2>&1; [ $? = 2 ] && ok "check-no-firmware: no reference dir is a setup error (2)" || bad "missing reference dir exit"
[ ! -s "$t/calls" ] && ok "no fastboot/adb call in the whole selftest" || bad "fastboot/adb called"

[ $fail = 0 ] && echo "selftest passed" || { echo "selftest FAILED"; exit 1; }
