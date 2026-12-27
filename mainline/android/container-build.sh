#!/bin/bash
# Runs inside the doha-mainline-build container (mainline/android/build.sh):
# builds boot.img and the target files of lineage_amogus_doha_mainline in
# /src and copies the images to /images.
set -euo pipefail

# The pure checks of the build output: each reads $product and sets missing=1
# with a message on a failure. Functions so that container-build-selftest.sh
# can feed them a fake tree (source this file with --source-only).
# ALLOW_MISSING_DEPENDENCIES lets a PRODUCT_PACKAGES entry drop out
# silently (the first M0 build lost Gatekeeper that way), so check the
# HALs device.mk asks for, and Mesa with its gralloc module and the GPU
# firmware (M5; the zap shader is a wildcard copy in device.mk), and the
# Bluetooth HAL, address helper and firmware (M7a, wildcard copies too),
# and the modem services and the modem and ath10k firmware (M7b), and the
# Wi-Fi HAL, supplicant, hostapd, their config and regulatory.db (M7c),
# and the audio policy, mixer setup, tinyalsa tools, the framework test
# tool and the ADSP firmware (M8a).
# Every file device.mk asks for is in the product output
check_files() {
	for f in \
		vendor/bin/hw/android.hardware.boot-service.qti \
		vendor/bin/hw/android.hardware.graphics.allocator-service.minigbm \
		vendor/bin/hw/android.hardware.health-service.example \
		vendor/bin/hw/android.hardware.power-service.example \
		vendor/bin/hw/android.hardware.security.keymint-service.nonsecure \
		vendor/bin/hw/android.hardware.usb-service.example \
		vendor/bin/hw/android.hardware.usb.gadget-service.example \
		vendor/apex/com.android.hardware.gatekeeper.nonsecure.apex \
		vendor/apex/com.android.hardware.graphics.composer.drm_hwcomposer.apex \
		vendor/apex/com.android.hardware.audio.apex \
		vendor/etc/audio_policy_configuration.xml \
		vendor/etc/r_submix_audio_policy_configuration.xml \
		vendor/etc/audio_effects_config.xml \
		vendor/lib64/hw/mapper.minigbm.so \
		vendor/lib64/egl/libEGL_mesa.so \
		vendor/lib64/egl/libGLESv1_CM_mesa.so \
		vendor/lib64/egl/libGLESv2_mesa.so \
		vendor/lib64/egl/libgallium_dri.so \
		vendor/lib64/hw/vulkan.freedreno.so \
		vendor/lib64/hw/gralloc.minigbm.so \
		vendor/lib64/libhardware.so \
		vendor/firmware/qcom/a630_sqe.fw \
		vendor/firmware/qcom/sm6125/motorola/doha/a610_zap.mdt \
		vendor/firmware/qcom/sm6125/motorola/doha/a610_zap.b00 \
		vendor/firmware/qcom/sm6125/motorola/doha/a610_zap.b01 \
		vendor/firmware/qcom/sm6125/motorola/doha/a610_zap.b02 \
		vendor/bin/hw/android.hardware.bluetooth-service.default \
		vendor/bin/doha_btaddr \
		vendor/etc/permissions/android.hardware.bluetooth_le.xml \
		vendor/firmware/qca/cmbtfw12.tlv \
		vendor/firmware/qca/cmnv12.bin \
		ramdisk/lib/firmware/qca/cmbtfw12.tlv \
		ramdisk/lib/firmware/qca/cmnv12.bin \
		vendor/bin/rmtfs \
		vendor/bin/tqftpserv \
		vendor/bin/qrtr-lookup \
		vendor/bin/doha-partition-ro \
		vendor/bin/doha-rmtfs-prep \
		vendor/etc/init/doha-modem.rc \
		vendor/firmware/qcom/sm6125/motorola/doha/modem.mdt \
		vendor/firmware/qcom/sm6125/motorola/doha/modem.b00 \
		vendor/firmware/qcom/sm6125/motorola/doha/mcfg_sw.mbn \
		vendor/firmware/qcom/sm6125/motorola/doha/wlanmdsp.mbn \
		vendor/firmware/ath10k/WCN3990/hw1.0/firmware-5.bin \
		vendor/firmware/ath10k/WCN3990/hw1.0/board-2.bin \
		vendor/bin/hw/android.hardware.wifi-service \
		vendor/lib64/libwifi-hal.so \
		vendor/bin/hw/wpa_supplicant \
		vendor/etc/init/android.hardware.wifi.supplicant-service.rc \
		vendor/etc/init/hostapd.android.rc \
		vendor/bin/doha-wifi-hal \
		vendor/etc/init/doha-wifi.rc \
		vendor/bin/hw/hostapd \
		vendor/etc/permissions/android.hardware.wifi.xml \
		vendor/etc/wifi/wpa_supplicant.conf \
		vendor/etc/wifi/wpa_supplicant_overlay.conf \
		vendor/firmware/regulatory.db \
		vendor/firmware/regulatory.db.p7s \
		ramdisk/lib/firmware/regulatory.db \
		ramdisk/lib/firmware/regulatory.db.p7s \
		vendor/etc/primary_audio_policy_configuration.xml \
		vendor/bin/doha-audio-init \
		vendor/etc/init/doha-audio.rc \
		vendor/firmware/qcom/sm6125/motorola/doha/adsp.mdt \
		vendor/firmware/qcom/sm6125/motorola/doha/adsp.b00 \
		system/bin/tinymix \
		vendor/bin/tinymix \
		system/bin/tinyplay \
		system/bin/tinycap \
		system_ext/bin/doha_audiotest \
		system_ext/bin/doha_proxinject \
		vendor/bin/hw/android.hardware.camera.provider-V1-libcamera-service \
		vendor/etc/vintf/manifest/android.hardware.camera.provider-V1-libcamera-service.xml \
		vendor/etc/init/android.hardware.camera.provider-V1-libcamera-service.rc \
		vendor/lib64/hw/camera.libcamera.so \
		vendor/lib64/libcamera.so \
		vendor/lib64/libcamera-base.so \
		vendor/lib64/libcamera/ipa/ipa_softisp.so \
		vendor/etc/libcamera/configuration.yaml \
		vendor/etc/libcamera/ipa/softisp/s5k2x5.yaml \
		vendor/etc/libcamera/ipa/softisp/s5kgm1.yaml \
		vendor/etc/libcamera/ipa-nocolour/softisp/s5kgm1.yaml \
		vendor/etc/media_profiles_V1_0.xml \
		vendor/etc/permissions/doha-camera-features.xml \
		vendor/etc/doha-camera/features-0.xml \
		vendor/etc/doha-camera/features-1.xml \
		vendor/bin/doha-camera \
		vendor/etc/init/doha-camera.rc \
		vendor/lib/modules/doha-camera/kernel-build-id \
		vendor/lib/modules/doha-camera/qcom-camss.ko \
		vendor/lib/modules/doha-camera/i2c-qcom-cci.ko \
		vendor/lib/modules/doha-camera/v4l2-cci.ko \
		vendor/lib/modules/doha-camera/videobuf2-dma-sg.ko \
		vendor/lib/modules/doha-camera/motorola-doha-camera.ko \
		vendor/etc/fstab.doha \
		system/bin/watchdogd \
		vendor/bin/doha_rtc.sh \
		vendor/bin/doha_spk_prot.sh \
		vendor/etc/init/doha_spk_prot.rc \
		vendor/etc/init/hw/init.doha.rc; do
		[ -e "$product/$f" ] || { echo "missing from the build: /$f"; missing=1; }
	done
}
# Camera (#239) properties and boot-time module loading
check_camera() {
	# The camera (#239) can be turned off, and nothing loads its modules at boot:
	# wrong register accesses hang the phone.
	# Public copy: s5k2x5.ko and s5kgm1.ko need patches 0158, 0196 and 0204, which are not in this
	# repository, so the camera is off (=0) and check_files doesn't look for the two modules.
	grep -qx 'persist.vendor.doha.camera=0' "$product/vendor/build.prop" ||
		{ echo "vendor/build.prop lacks persist.vendor.doha.camera"; missing=1; }
	# What the provider needs to register, or init restarts it forever
	grep -q '^android.hardware.camera.provider.ICameraProvider/libcamera/0[[:space:]]*u:object_r:hal_camera_service:s0' \
		"$product/vendor/etc/selinux/vendor_service_contexts" ||
		{ echo "the camera provider has no service label"; missing=1; }
	if grep -rqs 'camss\|s5k2x5\|cci' "$product"/vendor/lib/modules/modules.load "$product"/ramdisk/lib/modules; then
		echo "a camera module is loaded at boot"; missing=1
	fi
}
# ADB key and test helpers: present exactly when the build is keyed
check_keying() {
	# adb key: present exactly when the build is keyed (build.sh sets
	# BUILD_NUMBER=adbkey.* then)
	# (and the rc that turns on adb root, M2 #172)
	for key in $product/product/etc/security/adb_keys $product/product/etc/init/doha-adbroot.rc; do
		case ${BUILD_NUMBER:-} in
		adbkey.*) [ -e "$key" ] || { echo "keyed build without $key"; missing=1; } ;;
		*) [ ! -e "$key" ] || { echo "$key in a build without ADB_KEY"; missing=1; } ;;
		esac
	done
	# The test helpers (device-test.mk, #231): installed exactly when the build
	# is keyed. debug.doha.return wipes userdata for any shell user, so a build
	# without ADB_KEY must have no trace of it.
	for f in vendor/bin/doha_timeout.sh vendor/bin/doha_return.sh vendor/bin/doha-adbwifi.sh \
		vendor/bin/doha_slot.sh vendor/bin/doha_slot_count.sh \
		vendor/bin/doha-usb-dmesg.sh vendor/bin/doha_usb_unbind_test.sh \
		vendor/bin/doha_bootlog.sh vendor/etc/init/doha-test.rc; do
		case ${BUILD_NUMBER:-} in
		adbkey.*) [ -e "$product/$f" ] || { echo "keyed build without /$f"; missing=1; } ;;
		*) [ ! -e "$product/$f" ] || { echo "/$f in a build without ADB_KEY"; missing=1; } ;;
		esac
	done
	case ${BUILD_NUMBER:-} in
	adbkey.*) ;;
	*) ! grep -rqs 'debug.doha.return\|doha_timeout\|u:r:su:s0' "$product/vendor/etc/init" ||
		{ echo "test helpers or su in /vendor/etc/init of a build without ADB_KEY"; missing=1; } ;;
	esac
}
# Permissive SELinux domains
check_selinux() {
	# SELinux (#231): no domain of ours may be permissive. `su` is (userdebug
	# policy), and so is Lineage's `backuptool`. A keyed build needs a
	# permissive su: the timer and the return to LineageOS run in it, and
	# without it an enforcing boot that hangs stays hung.
	if perm=$("${SEPOLICY_ANALYZE:-out/host/linux-x86/bin/sepolicy-analyze}" "$product/vendor/etc/selinux/precompiled_sepolicy" permissive); then
		for d in $perm; do
			case $d in su|backuptool) ;; *) echo "permissive SELinux domain: $d"; missing=1 ;; esac
		done
		case ${BUILD_NUMBER:-} in
		adbkey.*) grep -qx su <<< "$perm" || { echo "keyed build without a permissive su domain"; missing=1; } ;;
		esac
	else
		echo "could not read the permissive domains of the SELinux policy"; missing=1
	fi
}
# The test-build marker in vendor build.prop
check_marker() {
	# The test-build marker (doha-audio-init's test hook, #194): in the
	# vendor build.prop exactly when the build is keyed
	case ${BUILD_NUMBER:-} in
	adbkey.*) grep -qx 'ro.vendor.doha.adbkey_build=1' "$product/vendor/build.prop" ||
		{ echo "keyed build without ro.vendor.doha.adbkey_build=1"; missing=1; } ;;
	*) ! grep -q 'ro.vendor.doha.adbkey_build' "$product/vendor/build.prop" ||
		{ echo "ro.vendor.doha.adbkey_build in a build without ADB_KEY"; missing=1; } ;;
	esac
}
# TEMPORARY (#302) shutdown-at-0 % overlay
check_shutdown() {
	# TEMPORARY (#302): overlay-temp-302-no-battery-shutdown keeps the phone on at
	# 0 %, which would drain the battery of a release. Read the value that got into
	# the framework, whatever put it there. Goes with the overlay.
	shutdown=$("${AAPT2:-out/host/linux-x86/bin/aapt2}" dump resources "$product/system/framework/framework-res.apk" |
		grep -A1 ' bool/config_shutdownIfNoPower$' | tail -1 | tr -d ' ') || true
	case ${BUILD_NUMBER:-} in
	adbkey.*) ;;
	*) [ "$shutdown" = '()true' ] ||
		{ echo "no shutdown at 0 % battery ('$shutdown') in a build without ADB_KEY"; missing=1; } ;;
	esac
}
# No modem EFS in the image
check_efs() {
	# The modem's EFS (IMEI, calibration) must never be in an image: rmtfs
	# reads each phone's own partitions (M7b). Look for rmtfs' file names
	# and the test init's /efs anywhere in the product output but obj/.
	efs=$(find "$product" -path "$product/obj" -prune -o \
		\( -name 'modem_fs*' -o -name efs -o -name modemst1 -o -name 'fsg_*' \) -print 2>/dev/null || true)
	[ -z "$efs" ] || { echo "EFS files in the build:"; echo "$efs" | head -5; missing=1; }
}
# Wi-Fi HAL, Bluetooth, mobile data, audio and codec checks
check_props() {
	# The Wi-Fi HAL's libwifi-hal.so must carry the emulator's nl80211 legacy HAL
	# (BOARD_WLAN_DEVICE := emulator); a stale Soong config would link the
	# fallback, whose IWifi.start() always fails (M7c, #186).
	grep -q 'Unable to get interface index for' "$product/vendor/lib64/libwifi-hal.so" 2>/dev/null ||
		{ echo "libwifi-hal.so lacks the emulator legacy HAL (libwifi-hal-emu)"; missing=1; }
	# Bluetooth profiles (#199): the stack starts only the profile services
	# whose property is true, and A2DP must stay on the software path (an
	# offload flag would make the stack ask the HAL for a session it can't
	# serve), and HFP off the software datapath (inert without SCO managed
	# by audio, but it would make the stack offer super-wideband). The BT
	# audio provider ships in the audio HAL's APEX, whose uncompressed
	# payload holds its VINTF fragment (the <fqname> is only there; the
	# interface name alone is in the libraries too).
	for p in hid.host a2dp.source avrcp.target hfp.ag opp pan.panu pan.nap bas.client; do
		grep -qx "bluetooth.profile.$p.enabled=true" "$product/vendor/build.prop" ||
			{ echo "vendor/build.prop lacks bluetooth.profile.$p.enabled=true"; missing=1; }
	done
	for f in system/build.prop vendor/build.prop system_ext/etc/build.prop product/etc/build.prop; do
		if grep -qsE '^ro\.bluetooth\.a2dp_offload\.supported=true' "$product/$f"; then
			echo "/$f turns on A2DP offload"; missing=1
		fi
	done
	for p in bluetooth.sco.managed_by_audio bluetooth.hfp.software_datapath.enabled; do
		grep -qx "$p=true" "$product/vendor/build.prop" ||
			{ echo "vendor/build.prop lacks $p=true (SCO over HCI, #233)"; missing=1; }
	done
	grep -q 'BT SCO Headset' "$product/vendor/etc/bluetooth_audio_policy_configuration_7_0.xml" 2>/dev/null ||
		{ echo "vendor/etc/bluetooth_audio_policy_configuration_7_0.xml has no BT SCO ports"; missing=1; }
	grep -qa '<fqname>IBluetoothAudioProviderFactory/default</fqname>' "$product/vendor/apex/com.android.hardware.audio.apex" 2>/dev/null ||
		{ echo "the audio HAL APEX lacks the Bluetooth audio provider"; missing=1; }
	# Mobile data stays off until someone turns it on (#229)
	for p in ro.com.android.mobiledata ro.com.android.prov_mobiledata; do
		grep -qx "$p=false" "$product/product/etc/build.prop" ||
			{ echo "product/etc/build.prop lacks $p=false"; missing=1; }
	done
	# Audio (M8a, #189): the HAL's PCMs only open on q6asm with the fixed
	# period that patches/system/media adds to libalsautils and device.mk sets.
	# Codec2 on AIDL, or only the in-process AAC decoder is listed (#203)
	grep -qx 'media.c2.hal.selection=aidl' "$product/vendor/build.prop" ||
		{ echo "vendor/build.prop lacks media.c2.hal.selection=aidl"; missing=1; }
	# ... and an input surface without the OMX HAL, or screenrecord crashes (#238)
	grep -qx 'debug.stagefright.c2inputsurface=-1' "$product/vendor/build.prop" ||
		{ echo "vendor/build.prop lacks debug.stagefright.c2inputsurface=-1"; missing=1; }
	# Venus gives no output format before the first source change; without the
	# patch c2.v4l2.avc.decoder never starts and no H.264 plays (#238).
	grep -rqa 'no initial output queue' "$product"/vendor/lib64/libv4l2_codec2*.so "$product"/vendor/bin/hw/android.hardware.media.c2-service-v4l2 2>/dev/null ||
		{ echo "the V4L2 Codec2 HAL lacks patches/external/v4l2_codec2"; missing=1; }
	# Without 0003 every bitstream QBUF of c2.v4l2.avc.encoder fails on Venus
	# (buffer size) and recording stops at the first frame.
	grep -rqa 'output, after DQBUF' "$product"/vendor/lib64/libv4l2_codec2*.so "$product"/vendor/bin/hw/android.hardware.media.c2-service-v4l2 2>/dev/null ||
		{ echo "the V4L2 Codec2 HAL lacks patches/external/v4l2_codec2/0003 (encoder)"; missing=1; }
	grep -qx 'ro.hardware.audio.tinyalsa.period_size=960' "$product/vendor/build.prop" ||
		{ echo "vendor/build.prop lacks ro.hardware.audio.tinyalsa.period_size"; missing=1; }
	# libalsautils ships inside the HAL's vendor APEX, whose payload image is
	# stored uncompressed, so the patch's property name can be found in it
	# (the intermediates would keep a patched build from an earlier run).
	grep -qaP 'tinyalsa\.period_size\x00' "$product/vendor/apex/com.android.hardware.audio.apex" 2>/dev/null ||
		{ echo "the audio HAL APEX's libalsautils lacks patches/system/media"; missing=1; }
	# Call audio (#268): without the patch the HAL ignores calls.
	grep -qa 'doha-call-audio' "$product/vendor/apex/com.android.hardware.audio.apex" 2>/dev/null ||
		{ echo "the audio HAL APEX lacks the call audio of patches/hardware/interfaces"; missing=1; }
	# Earpiece (#224): without the patch the policy's earpiece does nothing.
	grep -qa 'Earpiece Switch' "$product/vendor/apex/com.android.hardware.audio.apex" 2>/dev/null ||
		{ echo "the audio HAL APEX lacks the earpiece of patches/hardware/interfaces"; missing=1; }
	# ... on by default, and the volume keys work in a call (0006).
	grep -qa 'earpiece turned off by ' "$product/vendor/apex/com.android.hardware.audio.apex" 2>/dev/null ||
		{ echo "the audio HAL APEX lacks patches/hardware/interfaces/0006 (earpiece default, call volume)"; missing=1; }
	# ... at stock's gain, and never with another output's volume (0010, #982).
	grep -qa 'output: earpiece, gain ' "$product/vendor/apex/com.android.hardware.audio.apex" 2>/dev/null ||
		{ echo "the audio HAL APEX lacks patches/hardware/interfaces/0010 (earpiece gain)"; missing=1; }
	# Headphone jack (#224): without the patch the HAL refuses a headset.
	grep -qa 'HPHL Volume' "$product/vendor/apex/com.android.hardware.audio.apex" 2>/dev/null ||
		{ echo "the audio HAL APEX lacks patches/hardware/interfaces/0011 (headphone jack)"; missing=1; }
	# doha-audio-init sets and verifies the speaker gain cap before the
	# route (#194); an older copy turned the route on first.
	grep -q 'gain cap set and verified' "$product/vendor/bin/doha-audio-init" 2>/dev/null ||
		{ echo "vendor/bin/doha-audio-init is not the #194 version"; missing=1; }
}
# boot.img kernel command line
check_bootimg() {
	# Kernel command line: a v2 boot header holds 512 bytes in cmdline and
	# puts the rest in extra_cmdline, which this bootloader isn't known to
	# pass on (the end, e.g. androidboot.super_partition, would be lost), so
	# all of it must fit in the first field. USB audio stays off card 0 (#194).
	# SELinux in the mode build.sh was asked for, named once (#231).
	python3 - "$product/boot.img" "${DOHA_SELINUX:?}" "${DOHA_NO_RETURN:-}" <<'PY' || missing=1
import struct, sys
h = open(sys.argv[1], "rb").read(1632)
cmdline = h[64:576].rstrip(b"\0").decode()
if struct.unpack_from("<I", h, 40)[0] > 2:
    sys.exit("boot.img: header v3+, cmdline check needs updating")
if h[608:1632].strip(b"\0"):
    sys.exit("boot.img: kernel command line longer than 511 bytes")
if "snd_usb_audio.index=-2" not in cmdline:
    sys.exit("boot.img: no snd_usb_audio.index on the command line")
mode = [a for a in cmdline.split() if a.startswith("androidboot.selinux=")]
if mode != ["androidboot.selinux=" + sys.argv[2]]:
    sys.exit(f"boot.img: {mode} on the command line, not {sys.argv[2]}")
# The command line comes from sync, so check what really got in (#231).
if sys.argv[2] == "enforcing" and sys.argv[3] != "1":
    args = dict(a.split("=", 1) for a in cmdline.split() if "=" in a)
    if not args.get("androidboot.doha.timeout", "0").strip("0"):
        sys.exit("boot.img: enforcing without a bring-up timer")
    if args.get("androidboot.slot_suffix") != "_b":
        sys.exit("boot.img: enforcing without slot_suffix=_b")
print(f"boot.img command line: {len(cmdline)} of 511 bytes")
PY
}

doha_check_product() {
	check_files
	check_camera
	check_keying
	check_selinux
	check_marker
	check_shutdown
	check_efs
	check_props
	check_bootimg
}

# container-build-selftest.sh sources this file to get the checks above
[ "${1:-}" != --source-only ] || return 0

cd /src
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'
export ALLOW_MISSING_DEPENDENCIES=true
# The ccache is shared with the 4.14 build; leave its size setting
# (doha-lineage's build.sh) alone.
if command -v ccache >/dev/null; then
	export USE_CCACHE=1 CCACHE_EXEC=$(command -v ccache)
fi

# envsetup.sh and breakfast aren't errexit/nounset-clean
set +eu
source build/envsetup.sh
breakfast "$DEVICE" userdebug || exit 1
m -j"$(nproc)" bootimage target-files-package || exit 1
set -eu

product=out/target/product/$DEVICE

missing=0
doha_check_product
[ "$missing" = 0 ] || exit 1

tf=$(ls -t "$product"/obj/PACKAGING/target_files_intermediates/lineage_"$DEVICE"-target_files*.zip | head -1)
echo "target files: $tf"

# doha has no super partition: with retrofit dynamic partitions the
# "super" of a slot is system_<slot> + vendor_<slot>, so the build gives
# one split image per block device (super_system.img, super_vendor.img).
rm -rf /tmp/super && mkdir -p /tmp/super
PATH=$PWD/out/host/linux-x86/bin:$PATH \
	build/make/tools/releasetools/build_super_image.py "$tf" /tmp/super

cp "$product/boot.img" /images/
cp /tmp/super/*.img /images/
python3 -c 'import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
for n in ("META/misc_info.txt", "META/dynamic_partitions_info.txt"):
    try:
        open("/images/" + n.split("/")[1], "wb").write(z.read(n))
    except KeyError:
        pass' "$tf"
cp "$product"/system/build.prop /images/system-build.prop
ls -l /images
