#!/bin/bash
# Host selftest of the pure checks in container-build.sh (doha_android#87,
# #232): feeds them fake product trees in a temp dir. No docker, no build,
# no Android tree. Run: bash mainline/android/container-build-selftest.sh
d=$(cd "$(dirname "$0")" && pwd)
cb=$d/container-build.sh
w=$(mktemp -d "${TMPDIR:-/tmp}/cb-selftest.XXXXXX") || exit 1
trap '[ -z "${KEEP:-}" ] && rm -rf "$w"' EXIT
fails=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fails=$((fails+1)); }

# The list of required files comes from check_files itself.
sed -n '/^\tfor f in \\$/,/; do$/p' "$cb" | sed '1d;$s/; do$//;s/ *\\$//;s/^[[:space:]]*//' > "$w/files.txt"
n=$(wc -l < "$w/files.txt")
[ "$n" -gt 100 ] && ok "read $n required files from check_files" || bad "required-file list too short ($n)"

cat > "$w/sepolicy-analyze" <<'X'
#!/bin/sh
case $1 in *recovery/root/sepolicy) printf '%s\n' ${FAKE_RPERM-su backuptool recovery} ;; *) printf '%s\n' $FAKE_PERM ;; esac
X
cat > "$w/aapt2" <<'X'
#!/bin/sh
printf 'resource 0x1 bool/config_shutdownIfNoPower\n    () %s\n' "$FAKE_SHUTDOWN"
X
chmod +x "$w/sepolicy-analyze" "$w/aapt2"

# ext4img PRODUCT NAME FREE_MB [RO_COMPAT [INODES [sparse]]]: the superblock of an image
ext4img() {
	mkdir -p "$1/$IMGS"
	python3 -I - "$1/$IMGS/$2.img" "${@:3}" <<'PY'
import struct, sys
out, mb, ro, inodes, sparse = (sys.argv[1:] + ["0", "9000", ""][len(sys.argv) - 3:])[:5]
b = bytearray(4096)
struct.pack_into("<4I", b, 1024 + 12, int(mb) * 1000000 // 4096 + 1, int(inodes), 0, 2)
b[1080:1082] = b"\x53\xef"; struct.pack_into("<I", b, 1124, int(ro, 0))
if sparse: b = struct.pack("<I4H4I2H2I", 0xED26FF3A, 1, 0, 28, 12, 4096, 1, 1, 0, 0xCAC1, 0, 1, 12 + 4096) + b
open(out, "wb").write(b)
PY
}
export DEVICE=amogus_doha_mainline
IMGS=obj/PACKAGING/target_files_intermediates/lineage_$DEVICE-target_files/IMAGES

# mk DIR keyed|unkeyed: a product tree that passes every check
mk() {
	local p=$1/product mode=$2 f
	mkdir -p "$p/vendor/etc/selinux" "$p/vendor/lib64" "$p/vendor/apex" "$p/vendor/bin" "$p/product/etc"
	while read -r f; do mkdir -p "$p/$(dirname "$f")"; : > "$p/$f"; done < "$w/files.txt"
	# the phone's own firmware partitions (#1091)
	mkdir -p "$p"/vendor/{firmware_mnt,bt_firmware,dsp} "$p/vendor/firmware/qcom/sm6125/motorola"
	ln -s /vendor/firmware_mnt/image "$p/vendor/firmware/qcom/sm6125/motorola/doha"
	ln -s /vendor/bt_firmware/image "$p/vendor/firmware/qca"
	ln -s /vendor/firmware_mnt/image/bdwlan_doha_ipa.bin "$p/vendor/firmware/ath10k/WCN3990/hw1.0/board.bin"
	cp "$d/device/motorola/amogus_doha_mainline/rootdir/fstab.doha" "$p/vendor/etc/fstab.doha"
	{ printf S5K2X5FW; head -c 10760 /dev/zero; } > "$p/vendor/firmware/s5k2x5.bin"	# made-up: no code
	{
		echo persist.vendor.doha.camera=1
		echo ro.vendor.build.fingerprint=motorola/doha_retail/doha:10/QPIS30.28-Q3-28-26-4-1-3/f0a9a:user/release-keys
		echo ro.product.vendor.device=amogus_doha_mainline
		echo ro.minui.pixel_format=RGBX_8888
		for x in hid.host a2dp.source avrcp.target hfp.ag opp pan.panu pan.nap bas.client; do echo "bluetooth.profile.$x.enabled=true"; done
		echo bluetooth.sco.managed_by_audio=true
		echo bluetooth.hfp.software_datapath.enabled=true
		echo media.c2.hal.selection=aidl
		echo debug.stagefright.c2inputsurface=-1
		echo ro.hardware.audio.tinyalsa.period_size=960
		[ "$mode" = keyed ] && echo ro.vendor.doha.adbkey_build=1
	} > "$p/vendor/build.prop"
	printf 'ro.com.android.mobiledata=false\nro.com.android.prov_mobiledata=false\n' > "$p/product/etc/build.prop"
	printf 'android.hardware.camera.provider.ICameraProvider/libcamera/0 u:object_r:hal_camera_service:s0\n' > "$p/vendor/etc/selinux/vendor_service_contexts"
	echo 'Unable to get interface index for' > "$p/vendor/lib64/libwifi-hal.so"
	echo 'BT SCO Headset' > "$p/vendor/etc/bluetooth_audio_policy_configuration_7_0.xml"
	printf '<fqname>IBluetoothAudioProviderFactory/default</fqname> tinyalsa.period_size\0 doha-call-audio Earpiece Switch earpiece turned off by output: earpiece, gain HPHL Volume \n' > "$p/vendor/apex/com.android.hardware.audio.apex"
	echo 'no initial output queue output, after DQBUF' > "$p/vendor/lib64/libv4l2_codec2.so"
	echo 'gain cap set and verified' > "$p/vendor/bin/doha-audio-init"
	ext4img "$p" system 94; ext4img "$p" system_ext 94; ext4img "$p" product 1188
	# keyed-only files: the ADB key, its rc and the test helpers
	mkdir -p "$p/product/etc/security" "$p/product/etc/init" "$p/vendor/etc/init"
	if [ "$mode" = keyed ]; then
		mkdir -p "$p/recovery/root/product/etc/security" "$p/recovery/root/system/etc/init"
		for f in product/etc/security/adb_keys product/etc/init/doha-adbroot.rc \
			recovery/root/product/etc/security/adb_keys recovery/root/system/etc/init/doha-recovery-test.rc \
			vendor/bin/doha_timeout.sh vendor/bin/doha_return.sh vendor/bin/doha-adbwifi.sh \
			vendor/bin/doha_slot.sh vendor/bin/doha_slot_count.sh \
			vendor/bin/doha-usb-dmesg.sh vendor/bin/doha_usb_unbind_test.sh vendor/bin/doha_bootlog.sh vendor/bin/doha_stayon.sh vendor/etc/init/doha-test.rc; do : > "$p/$f"; done
	fi
}

# run DIR FUNC BUILD_NUMBER [ENV=val ...]: output of one check, then "missing=N"
run() {
	local dir=$1 fn=$2 bn=$3; shift 3
	( cd "$dir" || exit 1
	  export BUILD_NUMBER=$bn SEPOLICY_ANALYZE=$w/sepolicy-analyze AAPT2=$w/aapt2 "$@"
	  source "$cb" --source-only; set +u
	  product=$dir/product missing=0
	  $fn; echo "missing=$missing" ) 2>&1
}
# expect NAME OUTPUT missing|clean [REGEX]
expect() {
	local name=$1 out=$2 want=$3 re=${4:-}
	out=$(grep -v '^boot.img command line:\|^[a-z_]*\.img: [0-9]* MB and ' <<< "$out")
	if [ "$want" = clean ]; then
		[ "$out" = missing=0 ] && ok "$name" || bad "$name: expected clean, got: $out"
	else
		grep -qx missing=1 <<< "$out" && grep -q -- "$re" <<< "$out" && ok "$name" || bad "$name: expected '$re', got: $out"
	fi
}

mk "$w/k" keyed; mk "$w/u" unkeyed
mk "$w/g" unkeyed
for f in $(sed -n '/^check_gapps() {/,/^\t)$/p' "$cb" | grep -oE '(product|system_ext)/[^ ]+'); do
	mkdir -p "$w/g/product/$(dirname "$f")"; : > "$w/g/product/$f"
done
echo ro.vendor.doha.gapps=1 >> "$w/g/product/vendor/build.prop"
expect "gapps build" "$(run "$w/g" check_gapps 20261222 DOHA_GAPPS=1)" clean
expect "plain build, no gapps" "$(run "$w/u" check_gapps 20261222 DOHA_GAPPS=0)" clean
expect "gapps files in a plain build" "$(run "$w/g" check_gapps 20261222 DOHA_GAPPS=0)" missing 'in a build without GAPPS=1'
expect "gapps build without them" "$(run "$w/u" check_gapps 20261222 DOHA_GAPPS=1)" missing 'gapps build without /product/priv-app/Phonesky'
checks="check_files check_firmware check_camera check_fingerprint check_keying check_marker check_efs check_props"
for fn in $checks; do
	expect "keyed $fn" "$(run "$w/k" $fn adbkey.1)" clean
	expect "unkeyed $fn" "$(run "$w/u" $fn 20261222)" clean
done
expect "keyed check_selinux" "$(run "$w/k" check_selinux adbkey.1 FAKE_PERM='su backuptool')" clean
expect "unkeyed check_selinux" "$(run "$w/u" check_selinux 20261222 FAKE_PERM=backuptool)" clean
expect "unkeyed check_shutdown" "$(run "$w/u" check_shutdown 20261222 FAKE_SHUTDOWN=true)" clean
expect "keyed check_shutdown (not checked)" "$(run "$w/k" check_shutdown adbkey.1 FAKE_SHUTDOWN=false)" clean

# a tree synced in the other mode is refused
expect "keyed tree, unkeyed build number" "$(run "$w/k" check_keying 20261222)" missing 'in a build without ADB_KEY'
expect "keyed tree, unkeyed: marker" "$(run "$w/k" check_marker 20261222)" missing 'adbkey_build in a build without ADB_KEY'
expect "unkeyed tree, keyed build number" "$(run "$w/u" check_keying adbkey.1)" missing 'keyed build without'
expect "unkeyed tree, keyed: marker" "$(run "$w/u" check_marker adbkey.1)" missing 'keyed build without ro.vendor.doha.adbkey_build'
printf 'debug.doha.return\n' > "$w/u/product/vendor/etc/init/x.rc"
expect "unkeyed tree with return hook in init" "$(run "$w/u" check_keying 20261222)" missing 'test helpers or su'
rm "$w/u/product/vendor/etc/init/x.rc"

# ext4 with room for Google apps (#1093)
expect "room in the images" "$(run "$w/u" check_space 20261222)" clean
mk "$w/s" unkeyed; ext4img "$w/s/product" product 1188 0 9000 sparse
expect "room in a sparse image" "$(run "$w/s" check_space 20261222)" clean
ext4img "$w/s/product" product 600
expect "product too full" "$(run "$w/s" check_space 20261222)" missing 'product.img: no room for Google apps'
expect "product full of Google apps" "$(run "$w/s" check_space 20261222 DOHA_GAPPS=1)" clean
ext4img "$w/s/product" product 1188 0 10
expect "no inodes left" "$(run "$w/s" check_space 20261222)" missing 'product.img: no room'
ext4img "$w/s/product" product 1188 0x4000
expect "deduplicated image" "$(run "$w/s" check_space 20261222)" missing 'deduplicated'
head -c 4096 /dev/zero > "$w/s/product/$IMGS/product.img"
expect "product not ext4" "$(run "$w/s" check_space 20261222)" missing 'product.img: not ext4'
rm "$w/s/product/$IMGS/product.img"
expect "no product image" "$(run "$w/s" check_space 20261222)" missing 'product.img'

# individual failures
expect "permissive foreign domain in recovery" "$(run "$w/u" check_selinux 20261222 FAKE_PERM=su FAKE_RPERM='su recovery fastbootd')" missing 'permissive SELinux domain in recovery: fastbootd'
expect "recovery permissive in Android's policy" "$(run "$w/u" check_selinux 20261222 FAKE_PERM='su recovery')" missing 'permissive SELinux domain: recovery'
mk "$w/m" unkeyed; rm "$w/m/product/vendor/bin/doha-camera"
expect "missing file named" "$(run "$w/m" check_files 20261222)" missing 'missing from the build: /vendor/bin/doha-camera'
expect "permissive foreign domain" "$(run "$w/u" check_selinux 20261222 FAKE_PERM='su foo')" missing 'permissive SELinux domain: foo'
expect "keyed build without permissive su" "$(run "$w/k" check_selinux adbkey.1 FAKE_PERM=backuptool)" missing 'without a permissive su'
expect "unkeyed build, no shutdown at 0 %" "$(run "$w/u" check_shutdown 20261222 FAKE_SHUTDOWN=false)" missing 'no shutdown at 0 %'
mk "$w/e" unkeyed; mkdir -p "$w/e/product/vendor/efs"
expect "EFS dir refused" "$(run "$w/e" check_efs 20261222)" missing 'EFS files in the build'
mk "$w/c" unkeyed; mkdir -p "$w/c/product/vendor/lib/modules"; echo camss > "$w/c/product/vendor/lib/modules/modules.load"
expect "camera module loaded at boot" "$(run "$w/c" check_camera 20261222)" missing 'camera module is loaded at boot'
mk "$w/f" unkeyed; : > "$w/f/product/vendor/apex/com.android.hardware.gatekeeper.nonsecure.apex"
expect "a second Gatekeeper" "$(run "$w/f" check_fingerprint 20261222)" missing 'a second Gatekeeper HAL'
mk "$w/f5" unkeyed; mkdir -p "$w/f5/product/vendor/odm/etc/vintf/manifest"; echo '<name>android.hardware.gatekeeper</name>' > "$w/f5/product/vendor/odm/etc/vintf/manifest/x.xml"
expect "a second Gatekeeper, declared" "$(run "$w/f5" check_fingerprint 20261222)" missing 'a second Gatekeeper HAL'
mk "$w/f6" unkeyed; for f in init/android.hardware.gatekeeper-service.doha.rc vintf/manifest/android.hardware.gatekeeper-service.doha.xml; do echo android.hardware.gatekeeper > "$w/f6/product/vendor/etc/$f"; done
expect "our Gatekeeper alone" "$(run "$w/f6" check_fingerprint 20261222)" clean
echo 'service x /vendor/bin/hw/android.hardware.gatekeeper-service.software' > "$w/f6/product/vendor/etc/init/x.rc"
expect "a second Gatekeeper's service" "$(run "$w/f6" check_fingerprint 20261222)" missing 'a second Gatekeeper HAL'
mk "$w/f2" unkeyed; echo '<name>android.hardware.biometrics.fingerprint</name>' > "$w/f2/product/vendor/etc/vintf/manifest/hal.xml"
expect "fingerprint declared on every phone" "$(run "$w/f2" check_fingerprint 20261222)" missing 'declared for every phone'
mk "$w/f3" unkeyed; echo fpc1020-tee.ko > "$w/f3/product/vendor/lib/modules/modules.load"
expect "fingerprint module loaded at boot" "$(run "$w/f3" check_fingerprint 20261222)" missing 'fingerprint module is loaded at boot'
mk "$w/f4" unkeyed; : > "$w/f4/product/vendor/firmware/fpctzapp.mdt"
expect "trustlet in the image" "$(run "$w/f4" check_fingerprint 20261222)" missing 'trustlets in the build'
# the phone's own firmware partitions (#1091)
fwbad() { # NAME REGEX COMMAND: what COMMAND (in the product tree) breaks is found
	rm -rf "${w:?}/w"; mk "$w/w" unkeyed; ( cd "$w/w/product/vendor" && eval "$3" )
	expect "$1" "$(run "$w/w" check_firmware 20261222)" missing "$2"
}
fwbad "firmware: no link" '/vendor/firmware/qca must be a link to /vendor/bt_firmware/image, is: not a link' 'rm firmware/qca'
fwbad "firmware: a directory where the link should be" 'motorola/doha must be a link.*not a link' 'rm firmware/qcom/sm6125/motorola/doha; mkdir firmware/qcom/sm6125/motorola/doha'
fwbad "firmware: a link to somewhere else" 'board.bin must be a link.*is: /x' 'ln -sf /x firmware/ath10k/WCN3990/hw1.0/board.bin'
fwbad "firmware: no mount point" 'no mount point /vendor/dsp' 'rmdir dsp'
fwbad "firmware: files in the mount point" "/vendor/firmware_mnt isn't empty" ': > firmware_mnt/x'
fwbad "firmware: no fstab line" "fstab.doha doesn't mount bluetooth on /vendor/bt_firmware" 'sed -i "/bt_firmware/d" etc/fstab.doha'
for f in firmware/modem.b00 firmware/venus.mdt firmware/wlanmdsp.mbn firmware/cmnv12.bin firmware/ath10k/WCN3990/hw1.0/board-2.bin ../recovery/root/lib/firmware/cmbtfw12.tlv; do
	fwbad "firmware: ${f##*/} in the image" "files of the phone's firmware partitions in the build" ": > $f"
done
fwbad "firmware: no camera file" "s5k2x5.bin isn't the front camera's firmware file" 'rm firmware/s5k2x5.bin'
fwbad "firmware: another camera file" "s5k2x5.bin isn't the front camera's firmware file" 'echo x > firmware/s5k2x5.bin'
fwbad "firmware: a driver in modules.load" 'loaded before they are mounted' 'echo ipa.ko > lib/modules/modules.load'
mk "$w/j" unkeyed; sed -i 's/HPHL Volume//' "$w/j/product/vendor/apex/com.android.hardware.audio.apex"
expect "audio HAL without the headphone jack" "$(run "$w/j" check_props 20261222)" missing 'interfaces/0011'
mk "$w/n" unkeyed; sed -i 's/vendor.device=.*/vendor.device=doha/' "$w/n/product/vendor/build.prop"
expect "the regular build's device name" "$(run "$w/n" check_props 20261222)" missing 'lacks ro.product.vendor.device=amogus'
mk "$w/p" unkeyed; sed -i '/a2dp.source/d' "$w/p/product/vendor/build.prop"
expect "missing bluetooth profile" "$(run "$w/p" check_props 20261222)" missing 'bluetooth.profile.a2dp.source'
echo 'ro.bluetooth.a2dp_offload.supported=true' >> "$w/p/product/vendor/build.prop"
cp "$w/p/product/vendor/build.prop" "$w/p/product/system/build.prop" 2>/dev/null || { mkdir -p "$w/p/product/system"; cp "$w/p/product/vendor/build.prop" "$w/p/product/system/build.prop"; }
expect "A2DP offload refused" "$(run "$w/p" check_props 20261222)" missing 'turns on A2DP offload'

# boot.img command line: header v0 with a 512 byte cmdline field
bootimg() { python3 -I - "$1" "$2" <<'PY'
import struct, sys
h = bytearray(1632)
h[:8] = b"ANDROID!"
struct.pack_into("<I", h, 40, 2)
c = sys.argv[2].encode()
h[64:64 + len(c)] = c
open(sys.argv[1], "wb").write(h)
PY
}
mk "$w/b" unkeyed
bootimg "$w/b/product/boot.img" 'console=null vt.global_cursor_default=0 ignore_loglevel snd_usb_audio.index=-2 androidboot.selinux=permissive'
expect "boot.img permissive" "$(run "$w/b" check_bootimg 20261222 DOHA_SELINUX=permissive)" clean
expect "boot.img wrong selinux mode" "$(run "$w/b" check_bootimg 20261222 DOHA_SELINUX=enforcing)" missing 'not enforcing'
bootimg "$w/b/product/boot.img" 'console=null vt.global_cursor_default=0 ignore_loglevel androidboot.selinux=permissive'
expect "boot.img without snd_usb_audio.index" "$(run "$w/b" check_bootimg 20261222 DOHA_SELINUX=permissive)" missing 'no snd_usb_audio.index'
bootimg "$w/b/product/boot.img" 'console=null vt.global_cursor_default=0 ignore_loglevel snd_usb_audio.index=-2 androidboot.selinux=enforcing androidboot.doha.timeout=0 androidboot.slot_suffix=_b'
expect "boot.img enforcing without timer" "$(run "$w/b" check_bootimg 20261222 DOHA_SELINUX=enforcing)" missing 'without a bring-up timer'
bootimg "$w/b/product/boot.img" 'console=null vt.global_cursor_default=0 ignore_loglevel snd_usb_audio.index=-2 androidboot.selinux=enforcing androidboot.doha.timeout=300 androidboot.slot_suffix=_b'
expect "boot.img enforcing with timer" "$(run "$w/b" check_bootimg 20261222 DOHA_SELINUX=enforcing)" clean
# kernel text on the display (#1051)
expect "boot.img console=null in a keyed build" "$(run "$w/b" check_bootimg adbkey.1 DOHA_SELINUX=enforcing)" missing 'console=null in a keyed build'
bootimg "$w/b/product/boot.img" 'ignore_loglevel snd_usb_audio.index=-2 androidboot.selinux=permissive'
expect "boot.img keyed with the log on the screen" "$(run "$w/b" check_bootimg adbkey.1 DOHA_SELINUX=permissive)" clean
expect "boot.img unkeyed with the log on the screen" "$(run "$w/b" check_bootimg 20261222 DOHA_SELINUX=permissive)" missing 'kernel text on the display'
bootimg "$w/b/product/boot.img" 'console=null vt.global_cursor_default=0 console=tty0 ignore_loglevel snd_usb_audio.index=-2 androidboot.selinux=permissive'
expect "boot.img unkeyed with a second console" "$(run "$w/b" check_bootimg 20261222 DOHA_SELINUX=permissive)" missing 'kernel text on the display'
bootimg "$w/b/product/boot.img" 'console=null vt.global_cursor_default=0 snd_usb_audio.index=-2 androidboot.selinux=permissive'
expect "boot.img without ignore_loglevel" "$(run "$w/b" check_bootimg 20261222 DOHA_SELINUX=permissive)" missing 'no ignore_loglevel'
# image_cmdline on the real cmdline-doha.txt
real=$(cat "$d/../cmdline-doha.txt")
icl() { (die() { echo "$*"; exit 1; }; . "$d/build-guards.sh"; ADB_KEY=$1 image_cmdline "$2"); }
[ "$(icl key "$real")" = "$real" ] && ok "image_cmdline keyed: unchanged" || bad "image_cmdline keyed"
[ "$(icl "" "$real")" = "console=null vt.global_cursor_default=0 ${real#fbcon=font:TER16x32 }" ] && ok "image_cmdline unkeyed: no text on the display" || bad "image_cmdline unkeyed: $(icl "" "$real")"
icl "" "quiet" | grep -q 'to replace' && ok "image_cmdline refuses a file without the font" || bad "image_cmdline without the font"

# the whole chain, as the container runs it: a good keyed tree passes, a stray test helper fails
bootimg "$w/k/product/boot.img" 'ignore_loglevel snd_usb_audio.index=-2 androidboot.selinux=permissive'
expect "doha_check_product keyed" "$(run "$w/k" doha_check_product adbkey.1 FAKE_PERM=su FAKE_SHUTDOWN=false DOHA_SELINUX=permissive)" clean
bootimg "$w/u/product/boot.img" 'console=null vt.global_cursor_default=0 ignore_loglevel snd_usb_audio.index=-2 androidboot.selinux=permissive'
expect "doha_check_product unkeyed" "$(run "$w/u" doha_check_product 20261222 FAKE_PERM=backuptool FAKE_SHUTDOWN=true DOHA_SELINUX=permissive)" clean
: > "$w/u/product/vendor/bin/doha_return.sh"
expect "doha_check_product unkeyed with a helper" "$(run "$w/u" doha_check_product 20261222 FAKE_PERM=backuptool FAKE_SHUTDOWN=true DOHA_SELINUX=permissive)" missing 'doha_return.sh in a build without ADB_KEY'
# LineageOS's vendor/lineage/build/envsetup.sh defines its own check_product();
# the build script sources envsetup.sh after our functions, so a same-named
# function of ours was shadowed (build "succeeded", no images copied)
rm -f "$w/u/product/vendor/bin/doha_return.sh"
shadow() { source "$w/fake-envsetup.sh"; doha_check_product; }
echo 'check_product() { echo "lineage check_product called"; missing=1; }' > "$w/fake-envsetup.sh"
expect "doha_check_product survives envsetup's check_product" "$(run "$w/u" shadow 20261222 FAKE_PERM=backuptool FAKE_SHUTDOWN=true DOHA_SELINUX=permissive)" clean
# --- host guards of build.sh (build-guards.sh), with fake docker, pgrep and df.
# Nothing real runs: docker and pgrep are shell scripts in $w/fb.
fb=$w/fb; mkdir -p "$fb" "$w/hg/tree/device/motorola/amogus_doha_mainline" "$w/hg/tree/device/motorola/amogus_doha_mainline-kernel"
echo 'DOHA_SELINUX := permissive' > "$w/hg/tree/device/motorola/amogus_doha_mainline-kernel/kernel.mk"
cat > "$fb/docker" <<'X'
#!/bin/bash
case $1 in
ps) [ -z "${FAKE_DOCKER_DOWN:-}" ] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
    printf '%s\n' ${FAKE_PS:-} ;;
rm) ;;
run) img=; for a in "$@"; do case $a in *:/images) img=${a%:/images} ;; esac; done
     case ${FAKE_RUN:-ok} in
     ok) echo x > "$img/boot.img"; echo x > "$img/super_a.img" ;;
     fail) echo x > "$img/boot.img"; echo "error: boom" >&2; exit 1 ;;
     kill) echo x > "$img/boot.img"; kill -9 "$PPID"; sleep 5 ;;
     esac ;;
*) echo "fake docker: unexpected $*" >&2; exit 99 ;;
esac
X
cat > "$fb/pgrep" <<'X'
#!/bin/bash
[ "${FAKE_PGREP:-1}" = 0 ] && echo "4242 soong_ui --make-mode"
exit "${FAKE_PGREP:-1}"
X
cat > "$fb/df" <<'X'
#!/bin/bash
[ -z "${FAKE_DF_NONE:-}" ] || exit "${FAKE_DF_RC:-0}"
printf 'Filesystem 1024-blocks Used Available Capacity Mounted\nfake 999999999 1 %s 1%% /\n' "${FAKE_DF_KB:-209715200}"
X
chmod +x "$fb/docker" "$fb/pgrep" "$fb/df"
# hb NAME [ENV=val ...]: build.sh build with the fakes; prints the output, then rc=N
hb() {
	local n=$1; shift
	( env PATH="$fb:$PATH" TREE="$w/hg/tree" BASE="$w/hg/tree" OUTDIR="$w/hg/out" LOGDIR="$w/hg/logs" \
		CCACHE="$w/hg/cc" NAME="$n" SELINUX=permissive "$@" bash "$d/build.sh" build 2>&1; echo "rc=$?" ) | tail -4
}
hexpect() { # label output pattern rc
	if printf '%s' "$2" | grep -q -- "$3" && printf '%s' "$2" | grep -q "rc=$4\$"; then ok "$1"; else bad "$1: $2"; fi
}
hexpect "docker down refused" "$(hb g1 FAKE_DOCKER_DOWN=1)" 'docker ps failed' 2
hexpect "another build container refused" "$(hb g2 FAKE_PS=doha-24-build)" 'build container still running' 2
hexpect "host soong refused" "$(hb g4 FAKE_PGREP=0)" 'host build or sync' 2
hexpect "pgrep error refused" "$(hb g5 FAKE_PGREP=2)" 'pgrep failed' 2
hexpect "low disk refused" "$(hb g6 FAKE_DF_KB=1048576)" 'only 1G free' 2
hexpect "bad DOHA_MIN_FREE_GB refused" "$(hb g6b DOHA_MIN_FREE_GB=x)" 'must be a number' 1
hexpect "df prints nothing refused" "$(hb g6c FAKE_DF_NONE=1)" "can't read the free space" 2
hexpect "df fails refused" "$(hb g6d FAKE_DF_NONE=1 FAKE_DF_RC=1)" "can't read the free space" 2
hexpect "29G free refused (floor, not round)" "$(hb g6e FAKE_DF_KB=31457279)" 'only 29G free' 2
hexpect "exactly 30G free builds" "$(hb g6f FAKE_DF_KB=31457280)" 'ok: images' 0
hexpect "other containers don't block a build" "$(hb g3d FAKE_PS='other-test other-builder')" 'ok: images' 0
hexpect "every real *-build name refused" "$(hb g2b FAKE_PS='other-test doha-mainline-build')" 'build container still running: doha-mainline-build' 2
hexpect "two build containers refused" "$(hb g2c FAKE_PS='other-build doha-lineage-build')" 'build container still running: other-build doha-lineage-build' 2
hexpect "name only ending -build-x is not a build container" "$(hb g2d FAKE_PS=doha-build-x)" 'ok: images' 0
[ ! -e "$w/hg/out/g1-permissive" ] && [ ! -e "$w/hg/out/.g1-permissive.partial" ] && ok "refusals leave no output" || bad "refusals left output"
hexpect "nothing in the way: builds" "$(hb g7)" 'ok: images' 0
[ -f "$w/hg/out/g7-permissive/SHA256SUMS" ] && [ ! -e "$w/hg/out/.g7-permissive.partial" ] && ok "success: final dir, no .partial" || bad "success layout"
hexpect "failed build" "$(hb g8 FAKE_RUN=fail)" 'build failed' 1
[ ! -e "$w/hg/out/g8-permissive" ] && [ ! -e "$w/hg/out/.g8-permissive.partial" ] && ok "failed build: trap removed its .partial, no final dir" || bad "failed build left output"
hb g9 FAKE_RUN=kill > /dev/null
[ -d "$w/hg/out/.g9-permissive.partial" ] && [ ! -e "$w/hg/out/g9-permissive" ] && ok "killed build: only .partial, no final dir" || bad "killed build layout"
hexpect "leftover .partial refused" "$(hb g9)" 'left over from an interrupted build' 1
hexpect "existing NAME refused" "$(hb g7)" 'exists; pick another NAME' 1

echo
[ "$fails" = 0 ] && echo "container-build-selftest: all passed" || { echo "container-build-selftest: $fails FAILED"; exit 1; }
