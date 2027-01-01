# doha on a mainline kernel, M0 product skeleton (doha_android#158).
# AOSP generic HALs, Mesa freedreno (M5), blobs only as firmware files.

LOCAL_PATH := device/motorola/amogus_doha_mainline

# doha launched with Android 9 (API 28). It must stay below 29 for
# retrofit dynamic partitions (build/make/core/config.mk refuses them
# from 29 on), and 28 is the true launch level anyway.
PRODUCT_SHIPPING_API_LEVEL := 28

# The fingerprint of Motorola's last stock version, as in the regular build
# (device/motorola/amogus_doha/device.mk), or apps and Google see a test-keys
# userdebug build (#1093). Without its DeviceName=doha: our scripts and the
# sideload zip tell mainline from LineageOS by ro.product.device.
PRODUCT_BUILD_PROP_OVERRIDES += \
    BuildDesc="doha_retail-user 10 QPIS30.28-Q3-28-26-4-1-3 f0a9a release-keys" \
    BuildFingerprint=motorola/doha_retail/doha:10/QPIS30.28-Q3-28-26-4-1-3/f0a9a:user/release-keys

# Moto gestures menu, as in the regular build (device/motorola/common). Patched
# to leave out what has no sensor here (patches/hardware/motorola, #1093).
PRODUCT_PACKAGES += \
    MotoActions

# Dynamic partitions on the physical system + vendor (BoardConfig.mk)
PRODUCT_USE_DYNAMIC_PARTITIONS := true
PRODUCT_RETROFIT_DYNAMIC_PARTITIONS := true

# A/B
AB_OTA_UPDATER := true
AB_OTA_PARTITIONS := \
    boot \
    system \
    system_ext \
    product \
    vendor
PRODUCT_PACKAGES += \
    update_engine \
    update_engine_sideload \
    update_verifier

# Boot control. Motorola's bootloader keeps the slot state in the GPT
# partition attributes (Qualcomm layout), not in misc like AOSP's
# android.hardware.boot-service.default, so use the open-source qti HAL
# (hardware/qcom-caf/bootctrl, built from source, no blob).
PRODUCT_SOONG_NAMESPACES += hardware/qcom-caf/bootctrl
PRODUCT_PACKAGES += \
    android.hardware.boot-service.qti

# The boot image's ramdisk is recovery's (BoardConfig.mk, #1080). The kernel's
# built-in drivers look for firmware in its /lib/firmware before init runs.
# For Android, first-stage init then makes first_stage_ramdisk/ the root, and
# a driver still busy looks there until /vendor is mounted. So $(call doha-ramdisk-fw,<source dir>,<files>,<subdir/>)
# copies firmware to both.
DOHA_RAMDISK := $(TARGET_COPY_OUT_RECOVERY)/root
doha-ramdisk-fw = $(foreach r,$(DOHA_RAMDISK) $(DOHA_RAMDISK)/first_stage_ramdisk,\
    $(foreach f,$(2),$(1)/$(f):$(r)/lib/firmware/$(3)$(f)))

# Recovery (#1080): USB and watchdog setup, the boot and health HALs (slots for
# sideload, battery level), and fastbootd for the logical partitions.
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/recovery/doha-recovery-start.sh:$(DOHA_RAMDISK)/system/bin/doha-recovery-start.sh \
    $(LOCAL_PATH)/recovery/init.recovery.doha.rc:$(DOHA_RAMDISK)/init.recovery.doha.rc
PRODUCT_PACKAGES += \
    android.hardware.boot-service.qti.recovery \
    android.hardware.fastboot-service.example_recovery \
    android.hardware.health-service.example_recovery \
    fastbootd

# fstab: in the ramdisk for first-stage mount, and in /vendor for the
# rest (mount_all in init.doha.rc).
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/rootdir/fstab.doha:$(DOHA_RAMDISK)/first_stage_ramdisk/fstab.doha \
    $(LOCAL_PATH)/rootdir/fstab.doha:$(TARGET_COPY_OUT_VENDOR)/etc/fstab.doha

# Uncompressed APEXes. Android 17's apexd mounts every APEX in the
# bootstrap step when init runs with one mount namespace
# (ro.init.mnt_ns.count=1, "mount_before_data"), before /data exists to
# decompress .capex files into, and refuses compressed ones there: the
# tethering APEX (netbpfload) never came up and init rebooted with
# "netbpfload-missing" (M1 run m1-170d, #170). The 4.14 product turns
# compression off too (device/motorola/common, for other reasons).
OVERRIDE_PRODUCT_COMPRESSED_APEX := false

# Mainline has no ashmem. libcutils only uses memfd instead when
# sys.use_memfd is true or the vendor API level is >= 202604; ours is 28
# (first API level), so without it every ashmem_create_region() fails
# (docs/mainline/ANDROID-USERSPACE.md, section 13). A system property:
# sys.use_memfd is system_restricted_prop, which vendor_init may not set
# once SELinux enforces.
PRODUCT_SYSTEM_PROPERTIES += \
    sys.use_memfd=true

# cgroups: with first API level 28, libprocessgroup also loads
# /system/etc/task_profiles/cgroups_28.json, which mounts the schedtune
# cgroup as required. schedtune only exists in Android's 4.x kernels, so
# init's SetupCgroups failed and no service could start (M1, #170). The
# vendor cgroups.json overrides that entry with "Optional": true, as
# cgroups_30.json has it.
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/rootdir/cgroups.json:$(TARGET_COPY_OUT_VENDOR)/etc/cgroups.json

# And its task_profiles_28.json puts the app on screen, the background apps and
# so on in schedtune groups. There are none here, so every task stayed in the
# root cpu group and the power HAL's boost of the top-app group did nothing
# (#1093). The vendor file, read last, has AOSP's own profiles back (cpu groups,
# as on a device that launched with a newer Android).
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/rootdir/task_profiles.json:$(TARGET_COPY_OUT_VENDOR)/etc/task_profiles.json

# The phone's own firmware (#1091, docs/mainline/FIRMWARE.md): modem, ADSP, GPU
# zap shader, IPA, Venus, Wi-Fi and Bluetooth are read from the phone's modem,
# bluetooth and dsp partitions, as in the regular build. fstab.doha mounts them
# on these directories, and links in /vendor/firmware lead the drivers there.
# The image has no copy of any file of those partitions.
PRODUCT_PACKAGES += \
    doha_firmware_folders \
    doha_firmware_modem_symlink \
    doha_firmware_bt_symlink \
    doha_firmware_wlan_bdf_symlink
# IPA, Venus and Bluetooth ask for their firmware when they start, so they are
# modules, which doha-firmware loads once the partitions are mounted. From this
# very kernel build, with its build ID; not in a modules.load.
DOHA_FIRMWARE_MODULES := $(notdir $(wildcard $(LOCAL_PATH)-kernel/firmware-modules/*))
PRODUCT_COPY_FILES += \
    $(foreach f,$(DOHA_FIRMWARE_MODULES),$(LOCAL_PATH)-kernel/firmware-modules/$(f):$(TARGET_COPY_OUT_VENDOR)/lib/modules/doha-firmware/$(f)) \
    $(LOCAL_PATH)/rootdir/firmware/doha-firmware.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/doha-firmware.rc \
    $(LOCAL_PATH)/rootdir/firmware/doha-firmware.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha-firmware
# Open data that build.sh sync stages: ath10k's firmware-5.bin and regulatory.db
DOHA_OPEN_FW := $(LOCAL_PATH)-firmware/lib/firmware

# Touch firmware for both doha variants (FocalTech FT8719 on Tianma
# panels, Himax HX83112A on DS panels; the kernel's variant selector
# enables one driver). Both controllers are zero flash: the driver writes
# the blob into the controller's RAM at every panel power-up and keeps it
# in memory after the first load (docs/mainline/TOUCH.md). Without it
# touch never started in Android (#176: -2 at 2 s, 50 s and on wake).
# - ramdisk /lib/firmware: the drivers are built in and the panel comes
#   up at ~2 s, before first-stage init runs; that first load is the one
#   that normally succeeds (the kernel looks in /lib/firmware, as with
#   the test-init initramfs of boot 6).
# - /vendor/firmware, with firmware_class.path=/vendor/firmware
#   (BoardConfig.mk): for a load after first-stage init has freed the
#   ramdisk, e.g. if the panel comes up later than now. Same place as in the
#   regular build.
# Copied from the 4.14 build's vendor tree, never committed.
DOHA_TOUCH_FW_SRC := vendor/motorola/amogus_doha/proprietary/vendor/firmware
DOHA_TOUCH_FW := focaltech-ft8719-a0-0000-doha.bin ds_Himax_firmware.bin
PRODUCT_COPY_FILES += \
    $(call doha-ramdisk-fw,$(DOHA_TOUCH_FW_SRC),$(DOHA_TOUCH_FW),) \
    $(foreach f,$(DOHA_TOUCH_FW),$(DOHA_TOUCH_FW_SRC)/$(f):$(TARGET_COPY_OUT_VENDOR)/firmware/$(f))

# AW8695 haptic driver (#234): request_firmware("aw8695_haptic_doha.bin")
# directly under /vendor/firmware (the DT's firmware-name has no
# directory). Motorola's RAM waveform image, copied from the 4.14
# build's vendor tree, never committed.
PRODUCT_COPY_FILES += \
    $(DOHA_TOUCH_FW_SRC)/aw8695_haptic_doha.bin:$(TARGET_COPY_OUT_VENDOR)/firmware/aw8695_haptic_doha.bin

# CS35L41 speaker protection firmware (#366). The ASoC driver asks for
# cirrus/cs35l41-dsp1-spk-prot-doha-<spk|rcv>.wmfw and the same name with
# .bin (wm_adsp naming, AUDIO.md "Exact load sequence"). Stock has one
# wmfw for both amps and one tuning bin per amp, so the wmfw is installed
# twice. A suffixed wmfw takes only the suffixed bin, so the stock names
# (cs35l41-dsp1-spk-prot.*) are never installed: the loader's last-resort
# fallback to them would pair the firmware with an unvouched tuning.
# Nothing loads at probe; the load happens when DAPM powers the DSP1
# widget (DSP1 Preload Switch or a stream). doha_spk_prot.sh checks the
# files, writes the calibration and only then switches the SPK amp's PCM
# Source to the DSP (#366, backlog 1036). Copied from the vendor tree, never
# committed; a missing source file fails the build (no rule to make
# target), which is wanted: a bin-less load is silent.
DOHA_SPKPROT_SRC := vendor/motorola/amogus/proprietary/vendor/firmware
DOHA_SPKPROT_DST := $(TARGET_COPY_OUT_VENDOR)/firmware/cirrus/cs35l41-dsp1-spk-prot-doha
PRODUCT_COPY_FILES += \
    $(DOHA_SPKPROT_SRC)/cs35l41-dsp1-prot.wmfw:$(DOHA_SPKPROT_DST)-spk.wmfw \
    $(DOHA_SPKPROT_SRC)/cs35l41-dsp1-prot.wmfw:$(DOHA_SPKPROT_DST)-rcv.wmfw \
    $(DOHA_SPKPROT_SRC)/cs35l41-dsp1-spk-prot.bin:$(DOHA_SPKPROT_DST)-spk.bin \
    $(DOHA_SPKPROT_SRC)/cs35l41-dsp1-rcv-prot.bin:$(DOHA_SPKPROT_DST)-rcv.bin

# init and ueventd
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/rootdir/init.doha.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/hw/init.doha.rc \
    $(LOCAL_PATH)/rootdir/doha_rtc.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_rtc.sh \
    $(LOCAL_PATH)/rootdir/doha_battery.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_battery.sh \
    $(LOCAL_PATH)/rootdir/doha_usb_bind.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_usb_bind.sh \
    $(LOCAL_PATH)/rootdir/doha_usb_wd.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_usb_wd.sh \
    $(LOCAL_PATH)/rootdir/doha_nfc_sku.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_nfc_sku.sh \
    $(LOCAL_PATH)/rootdir/doha_fps_id.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_fps_id.sh \
    $(LOCAL_PATH)/rootdir/doha_spk_prot.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_spk_prot.sh \
    $(LOCAL_PATH)/rootdir/doha_spk_prot.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/doha_spk_prot.rc \
    $(LOCAL_PATH)/rootdir/ueventd.doha.rc:$(TARGET_COPY_OUT_VENDOR)/etc/ueventd.rc

# Graphics (M5, #180): Mesa freedreno for EGL/GLES on the Adreno 610,
# prebuilt by mainline/android/mesa/build-mesa.sh (meson + NDK; Soong has
# no freedreno recipes) into $(LOCAL_PATH)-mesa by build.sh sync. Until
# M4 this was ANGLE on SwiftShader Vulkan, as Cuttlefish does: correct
# but very slow. angle_default.mk is no longer inherited: its
# persist.graphics.egl=angle would make libEGL pick ANGLE over
# ro.hardware.egl.
PRODUCT_PACKAGES += \
    libEGL_mesa \
    libGLESv1_CM_mesa \
    libGLESv2_mesa \
    vulkan.freedreno
# ro.opengles.version: GLES 3.2 (0x30002), what freedreno reports on A610;
# without it ActivityManager tells apps reqGlEsVersion 0 and apps that
# require GLES 2/3 refuse to run. No android.hardware.vulkan.* feature is
# declared on purpose: turnip only exposes Vulkan 1.0 on A610, so apps
# that check the feature stay on GLES.
PRODUCT_VENDOR_PROPERTIES += \
    ro.hardware.egl=mesa \
    ro.hardware.vulkan=freedreno \
    ro.opengles.version=196610
# SurfaceFlinger's RenderEngine on GLES (HWUI too: TARGET_USES_VULKAN
# in BoardConfig.mk sets ro.hwui.use_vulkan). Turnip (Vulkan) is
# installed for apps, but A610 is "a6xx gen1" with an old Vulkan level
# (ANDROID-USERSPACE.md section 4), so the system UI doesn't depend on
# it: without the property RenderEngine would take Vulkan when the
# vulkan_renderengine flag is on and the driver can do it.
PRODUCT_VENDOR_PROPERTIES += \
    debug.renderengine.backend=skiaglthreaded
# Mesa's Android EGL gets each buffer's layout (fds, strides, offsets,
# modifier) from minigbm through its gralloc0 "perform" call (Mesa's
# cros_api u_gralloc); hw_get_module("gralloc") finds
# hw/gralloc.<ro.hardware.gralloc>.so. It must be gralloc.minigbm, not
# gralloc.minigbm_msm: perform only knows buffers that its own minigbm
# driver instance has imported, and the buffers are imported by
# mapper.minigbm, which links libminigbm_gralloc.so (msm backend through
# the soong config); gralloc.minigbm links the same library, so both
# share one driver instance in the process. With gralloc.minigbm_msm
# (libminigbm_gralloc_msm.so, a second instance) every lookup failed
# ("resource_info() called on unregistered handle", run m5-180a-run1).
# Without a gralloc module Mesa falls back to guessing the layout from
# the handle (single-plane RGB only, no modifier).
PRODUCT_PACKAGES += \
    gralloc.minigbm
PRODUCT_VENDOR_PROPERTIES += \
    ro.hardware.gralloc=minigbm

# GPU firmware: the A6xx SQE microcode, Motorola's a630_sqe.fw, which the A610
# entry of a6xx_catalog.c asks for. At the same place as in the regular build:
# msm looks for qcom/a630_sqe.fw first and then for the bare name. The zap
# shader (a610_zap.mdt, Motorola-signed, moves the GPU out of secure mode) is in
# the phone's modem partition. msm loads both when the render node is first
# opened, long after the partitions are mounted.
PRODUCT_COPY_FILES += \
    vendor/motorola/amogus/proprietary/vendor/firmware/a630_sqe.fw:$(TARGET_COPY_OUT_VENDOR)/firmware/a630_sqe.fw

# Bluetooth (M7a, #182): the WCN3950's Bluetooth core on uart9, driven by
# the kernel's hci_qca (docs/mainline/BLUETOOTH.md). AOSP's generic HAL
# hands the stack the controller through a raw HCI_CHANNEL_USER socket,
# as Linaro's db845c does; no Qualcomm HAL or vendor library. Until #182
# no IBluetoothHci was registered and com.android.bluetooth crash-looped
# in HciBackend::CreateHidl. doha_btaddr (btaddr/) gives hci0 the
# phone's own address from ro.boot.btmacaddr first: without an address
# hci0 is unconfigured and the HAL never sees it.
PRODUCT_PACKAGES += \
    android.hardware.bluetooth-service.default \
    doha_btaddr
# handheld_core_hardware.xml already declares android.hardware.bluetooth;
# Bluetooth LE needs its own feature (apps filter on it).
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.bluetooth_le.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.bluetooth_le.xml
# The WCN3950's patch and NVM files, qca/cmbtfw<rom>.tlv and qca/cmnv<rom>.bin,
# are in the phone's bluetooth partition. hci_qca downloads them at every
# power-on (see doha-firmware above).
# Bluetooth profiles (#199). The stack (com.android.btservices) starts a
# profile service only when its bluetooth.profile.*.enabled property is
# true (btservice/Config.java); until #199 only GATT and ASHA (hearing
# aids), both on by default, ran, so a speaker the owner paired bonded
# and then dropped at once: no classic profile was there to connect.
# The set is Cuttlefish's phone set minus what needs hardware or data we
# don't have yet (LE audio, MAP/PBAP, HID device); ASHA stays at its
# default. bluetooth_config_prop is a vendor config property, hence
# vendor/build.prop.
# - HID host: keyboards and mice, through /dev/uhid (CONFIG_UHID; core
#   ueventd.rc and platform.xml already give the stack the uhid group).
# - A2DP source, AVRCP target: music to headsets and speakers. Software
#   encoding in the stack; the PCM comes from the example audio HAL's
#   bluetooth module, whose process also serves
#   IBluetoothAudioProviderFactory (com.android.hardware.audio, M8a).
#   No ro.bluetooth.a2dp_offload.supported: there is no offload path,
#   and with it the stack would ask the HAL for an offload session.
# - HFP AG: the headset's call controls and volume (signalling over
#   RFCOMM), and since #233 call audio as SCO over HCI with a software
#   datapath (no slimbus/btfm, which mainline doesn't drive).
#   bluetooth.sco.managed_by_audio (system/libsysprop BluetoothProperties
#   .sysprop; AudioDeviceBroker ANDs it with the aconfig flag
#   android.media.audio.scoManagedByAudio, ENABLED in the 24.0 release
#   configs) and bluetooth.hfp.software_datapath.enabled (read in
#   bta_ag_sco.cc and btm_sco_hfp_hal.cc) go together: the second alone
#   offers LC3-SWB without a data path. The policy's BT SCO devices are
#   in rootdir/audio/bluetooth_audio_policy_configuration_7_0.xml.
#   Untested on the phone. See docs/mainline/AUDIO.md, "BT SCO (#233)".
# - OPP, PAN (user and NAP), BAS (LE battery levels): no audio, no extra
#   hardware.
# Class of device as Cuttlefish: smartphone, with the telephony, object
# transfer, capturing and networking service bits.
PRODUCT_VENDOR_PROPERTIES += \
    bluetooth.device.class_of_device=90,2,12 \
    bluetooth.sco.managed_by_audio=true \
    bluetooth.hfp.software_datapath.enabled=true \
    bluetooth.profile.hid.host.enabled=true \
    bluetooth.profile.a2dp.source.enabled=true \
    bluetooth.profile.avrcp.target.enabled=true \
    bluetooth.profile.hfp.ag.enabled=true \
    bluetooth.profile.opp.enabled=true \
    bluetooth.profile.pan.panu.enabled=true \
    bluetooth.profile.pan.nap.enabled=true \
    bluetooth.profile.bas.client.enabled=true

# Parity with the LineageOS 24.0 build (docs/mainline/LINEAGE-PARITY.md):
# contacts and messages for car kits (PBAP, MAP servers) and the phone as a
# Bluetooth keyboard (HID device). The stack alone, no HAL or kernel part.
PRODUCT_VENDOR_PROPERTIES += \
    bluetooth.profile.pbap.server.enabled=true \
    bluetooth.profile.map.server.enabled=true \
    bluetooth.profile.hid.device.enabled=true

# Modem (M7b, #184): the MPSS remoteproc with its helpers from linux-msm,
# as the test init of #150 runs it (docs/mainline/MODEM.md, "Android").
# Wi-Fi depends on it: the WLAN firmware runs on the modem, and ath10k_snoc
# registers wlan0 once its QMI service (WLFW) appears. build.sh sync puts
# modem/Android.bp and the pinned sources into $(LOCAL_PATH)-modem.
# - rmtfs (doha-modem.rc): read-only (-r) on each phone's own EFS
#   partitions, after doha-partition-ro has made them read-only in the
#   kernel; starts and stops the modem (-s).
# - tqftpserv: the modem's files from /vendor/firmware, scratch files in
#   /data/vendor/tmp/tqftpserv.
# - qrtr-lookup: lists QRTR services, for tests.
# The QRTR name server and the PD mapper are in the kernel.
PRODUCT_SOONG_NAMESPACES += $(LOCAL_PATH)-modem
PRODUCT_PACKAGES += \
    rmtfs \
    tqftpserv \
    qrtr-lookup \
    doha-partition-ro \
    doha-rmtfs-prep \
    doha-modem-rfs
# The modem's firmware is in the phone's modem partition, and so is what
# tqftpserv serves (it looks in modem.mdt's directory): the carrier
# configurations and the WLAN firmware wlanmdsp.mbn, which must match the modem
# firmware. No EFS in the image: rmtfs reads the phone's partitions.
# ath10k's firmware-5.bin for the WCN3950 (docs/mainline/WIFI.md), from
# linux-firmware: interface versions and feature flags only. Its board data is
# Motorola's, in the modem partition: board.bin is a link to it.
PRODUCT_COPY_FILES += \
    $(DOHA_OPEN_FW)/ath10k/WCN3990/hw1.0/firmware-5.bin:$(TARGET_COPY_OUT_VENDOR)/firmware/ath10k/WCN3990/hw1.0/firmware-5.bin

# Sensors (#225, S3): hexagonrpcd, the FastRPC listener the ADSP's sensors
# PD (SSC) needs, with ssc-list and ssc-stream for debugging; build.sh sync
# puts sensors/Android.bp and the pinned hexagonrpc sources into
# $(LOCAL_PATH)-sensors. doha-sensors.rc builds the file tree it serves
# at boot from Motorola's sns_reg_config (below) and the phone's own
# persist registry (read only, never in the image) and starts it once the
# ADSP runs (docs/mainline/SENSORS.md, "Android"). Not built or run yet.
PRODUCT_SOONG_NAMESPACES += $(LOCAL_PATH)-sensors
PRODUCT_PACKAGES += \
    hexagonrpcd \
    ssc-list \
    ssc-stream \
    doha-sensors-prep \
    doha-sensors-run
# Sensors HAL (#225, S4): our AIDL ISensors over the SSC (accel, gyro,
# mag, light, proximity; calibrated gyro/mag from gyro_cal/mag_cal).
PRODUCT_PACKAGES += android.hardware.sensors-service.doha
PRODUCT_COPY_FILES += \
    $(foreach f,accelerometer gyroscope compass light proximity,frameworks/native/data/etc/android.hardware.sensor.$(f).xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.sensor.$(f).xml)
DOHA_SNS_REG := vendor/motorola/amogus/proprietary/vendor/etc/sensors/sns_reg_config
PRODUCT_COPY_FILES += \
    $(DOHA_SNS_REG):$(TARGET_COPY_OUT_VENDOR)/etc/hexagonrpcd/sensors/sns_reg.conf

# Wi-Fi in Android (M7c, #186): AOSP's AIDL Wi-Fi HAL, wpa_supplicant and
# hostapd, all on nl80211 (docs/mainline/WIFI.md, "Android"). The HAL's
# vendor part (legacy HAL) is the emulator's small nl80211 one
# (BOARD_WLAN_DEVICE := emulator in BoardConfig.mk, as Cuttlefish), since
# ath10k is a plain mac80211 driver; Qualcomm's qcwcn legacy HAL speaks
# qcacld's vendor commands. wificond (system) does the scans.
PRODUCT_PACKAGES += \
    android.hardware.wifi-service \
    wpa_supplicant \
    hostapd \
    iw_vendor \
    doha-wifi-hal
# iw_vendor installs /vendor/bin/iw (external/iw/Android.bp, stem iw) for
# doha-wifi-hal's wlan1 (#255); a vendor service shouldn't exec /system/bin/iw.
# The HAL is started through doha-wifi-hal, which waits for wlan0 first
# (goldfish's legacy HAL only sees the interfaces present when Wi-Fi
# starts, and wlan0 comes with the modem). doha-wifi.rc overrides the
# HAL's own service definition; it must sort after
# android.hardware.wifi-service.rc in /vendor/etc/init.
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/rootdir/wifi/doha-wifi.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/doha-wifi.rc
# wifi.direct since #255 (ath10k advertises P2P). The P2P interface is the
# P2P-device wdev wpa_supplicant makes itself, see doha-wifi-hal.sh.
PRODUCT_VENDOR_PROPERTIES += \
    wifi.direct.interface=p2p-dev-wlan0
# No wifi.passpoint (needs a Passpoint network to test).
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.wifi.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.wifi.xml \
    frameworks/native/data/etc/android.hardware.wifi.direct.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.wifi.direct.xml
# wpa_supplicant copies the vendor template to /data/vendor/wifi/wpa/ on
# first start and reads the overlay on top of it.
PRODUCT_COPY_FILES += \
    external/wpa_supplicant_8/wpa_supplicant/wpa_supplicant_template.conf:$(TARGET_COPY_OUT_VENDOR)/etc/wifi/wpa_supplicant.conf \
    $(LOCAL_PATH)/rootdir/wifi/wpa_supplicant_overlay.conf:$(TARGET_COPY_OUT_VENDOR)/etc/wifi/wpa_supplicant_overlay.conf
# cfg80211's regulatory database (upstream wireless-regdb, staged by
# build.sh sync with fetch-regdb.sh; open data). cfg80211 asks for it
# once, at ~1 s (late_initcall), and keeps the world domain for good if
# it isn't there, so it goes into the ramdisk's /lib/firmware; the
# /vendor/firmware copy serves a later reload (iw reg reload).
DOHA_REGDB := regulatory.db regulatory.db.p7s
PRODUCT_COPY_FILES += \
    $(call doha-ramdisk-fw,$(DOHA_OPEN_FW),$(DOHA_REGDB),) \
    $(foreach f,$(DOHA_REGDB),$(DOHA_OPEN_FW)/$(f):$(TARGET_COPY_OUT_VENDOR)/firmware/$(f))

# Composer and gralloc on the msm DRM driver: drm_hwcomposer (HWC3 AIDL)
# and minigbm with its msm backend. Nothing uses them until the display
# milestone (M3), but they build now.
PRODUCT_PACKAGES += \
    com.android.hardware.graphics.composer.drm_hwcomposer \
    android.hardware.graphics.allocator-service.minigbm \
    mapper.minigbm
$(call soong_config_set,minigbm,platform,msm)
# Linear buffers only: minigbm's msm backend picks UBWC-compressed
# layouts for GPU render/texture use, and those can't be mapped by the CPU
# (msm_bo_map refuses any modifier). Rendering was SwiftShader, which needs
# a CPU mapping of every buffer: on M1 SurfaceFlinger's RenderEngine
# aborted on "Mapping failed" / "Failed to create a valid texture" and
# zygote restarted with it (M2, #172). Kept with Mesa (M5): UBWC needs
# the DPU and the GPU to agree on the layout, untested on SM6125.
PRODUCT_VENDOR_PROPERTIES += \
    vendor.minigbm.debug=nocompression
# No vendor.hwc.drm.device: with msm.separate_gpu_kms=1 the GPU and the
# display are separate DRM devices and probe order decides which is
# card0, so let drm_hwcomposer pick the card that has KMS resources.

# Generic AOSP HALs. The Gatekeeper is AOSP's software one in a service of our
# own (gatekeeper/, #130), which also gets the fingerprint TA's token; not
# AOSP's APEX com.android.hardware.gatekeeper.nonsecure next to it.
PRODUCT_PACKAGES += \
    android.hardware.gatekeeper-service.doha \
    android.hardware.health-service.example \
    android.hardware.security.keymint-service.nonsecure \
    android.hardware.usb-service.example \
    android.hardware.usb.gadget-service.example

# Power HAL (#1093): the regular build's, Google's libperfmgr HAL in Motorola's
# common tree. It raises the clocks while the screen is touched and while an
# app starts; AOSP's example HAL, used before, ignores every hint.
# rootdir/power/powerhint.json is the regular build's (device/motorola/amogus)
# on mainline's nodes; ANDROID-USERSPACE.md, "Power HAL", has what differs.
PRODUCT_SOONG_NAMESPACES += \
    device/motorola/common \
    hardware/google/interfaces \
    hardware/google/pixel \
    hardware/google/pixel/power-libperfmgr
PRODUCT_PACKAGES += \
    android.hardware.power-service.moto-common
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/rootdir/power/powerhint.json:$(TARGET_COPY_OUT_VENDOR)/etc/powerhint.json

# The hardware_keystore feature file (#293): without it PackageManager
# reports no hardware keystore and apps that check
# hasSystemFeature(FEATURE_HARDWARE_KEYSTORE) treat the keystore as
# software. The unversioned module is the latest version (500 = KeyMint V5,
# the version the nonsecure service declares in its VINTF fragment);
# Cuttlefish ships it the same way. Installed to vendor/etc/permissions.
# Deliberately absent: android.hardware.strongbox_keystore (no secure
# element) and android.hardware.keystore.app_attest_key.
PRODUCT_PACKAGES += \
    android.hardware.hardware_keystore.xml

# KeyMint's boot patch level (#230), as Cuttlefish sets it: kernel and
# ramdisk are built with the platform, so they share its level.
PRODUCT_VENDOR_PROPERTIES += \
    ro.vendor.boot_security_patch=$(PLATFORM_SECURITY_PATCH)

# USB accessory feature (#254): SystemServer starts UsbService (the
# "usb" service MtpServer/UsbDeviceManager need for the MTP/PTP modes)
# only if the package manager has FEATURE_USB_HOST or
# FEATURE_USB_ACCESSORY. p1215a had neither: "Can't find service: usb".
# Accessory (device side) is what MTP needs. FEATURE_USB_HOST is not
# claimed: dwc3 has a role switch (#153) but host mode with a OTG cable
# is untested; add android.hardware.usb.host.xml once it is.
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.usb.accessory.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.usb.accessory.xml

# Audio (M8a, #189): AOSP's example AIDL HAL (primary, r_submix, usb,
# bluetooth modules) and its effects, as Cuttlefish ships them. Since
# #189 its primary module plays and records on the real card ("Motorola-doha",
# #155) through tinyalsa: playback on card 0 device 1 (MultiMedia2),
# capture on device 0 (MultiMedia1); docs/mainline/AUDIO.md, "Android".
# M2 ran it with stub streams.
# Without any audio HAL audioserver segfaults in AudioFlinger::onFirstRef()
# and restarts in a loop (M1 log); with a HAL but no modules, AudioService
# blocks system_server's main thread until the watchdog kills it (M2
# run m2-172a). audio_effects.mk adds
# /vendor/etc/audio_effects_config.xml for the effect HAL.
PRODUCT_PACKAGES += \
    com.android.hardware.audio
$(call inherit-product, hardware/interfaces/audio/aidl/default/audio_effects.mk)
# The HAL builds its modules from the policy XML (M2 run m2-172a: no XML,
# no IModule, audioserver and then system_server stuck). Copied, not
# installed as frameworks/av's prebuilt_etc modules: those sit in a Soong
# namespace, and ALLOW_MISSING_DEPENDENCIES silently dropped them (run
# m2-172b). The primary module is our own (rootdir/audio): 48 kHz 16-bit
# stereo only, Speaker and Built-In Mic, which is all the card does.
AUDIO_POLICY_DIR := frameworks/av/services/audiopolicy/config
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/rootdir/audio/audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_policy_configuration.xml \
    $(LOCAL_PATH)/rootdir/audio/primary_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/primary_audio_policy_configuration.xml \
    $(AUDIO_POLICY_DIR)/r_submix_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/r_submix_audio_policy_configuration.xml \
    $(LOCAL_PATH)/rootdir/audio/bluetooth_audio_policy_configuration_7_0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/bluetooth_audio_policy_configuration_7_0.xml \
    $(AUDIO_POLICY_DIR)/audio_policy_volumes.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_policy_volumes.xml \
    $(AUDIO_POLICY_DIR)/default_volume_tables.xml:$(TARGET_COPY_OUT_VENDOR)/etc/default_volume_tables.xml
# ALSA period for the HAL's PCMs: q6asm only takes periods of a multiple
# of 480 frames (2-8 of them; capture at most 4096 bytes each, i.e. 1024
# frames of 16-bit stereo). The HAL derives the period from its stream
# buffer (4096 frames, a power of two), which no
# period_count/period_size_multiplier pair turns into one q6asm accepts,
# so patches/system/media adds a fixed period size: 4 x 960 frames
# (80 ms) for playback and capture.
PRODUCT_VENDOR_PROPERTIES += \
    ro.hardware.audio.tinyalsa.period_size=960 \
    ro.hardware.audio.tinyalsa.period_count=4
# Codec2 (#203): media.swcodec registers only the AIDL software store
# (the HIDL one is deprecated and not registered), but Codec2Client
# picks the HIDL HAL unless ro.vendor.api_level >= 202404 or this
# property says aidl (HalSelection.cpp). doha's vendor API level is 28
# (it launched on Pie), so without it the codec list held only the
# in-process AAC decoder and an MP3 played silently. Cuttlefish and
# goldfish set the same.
PRODUCT_VENDOR_PROPERTIES += \
    media.c2.hal.selection=aidl
# An encoder's input surface (screenrecord, screen casting, camera video)
# comes from the OMX HAL by default, which doesn't exist here: CCodec then
# uses a null surface and the app crashes. -1 selects CCodec's own one
# (#238); Cuttlefish and goldfish set the same.
PRODUCT_VENDOR_PROPERTIES += \
    debug.stagefright.c2inputsurface=-1
# Hardware video decode (#238): AOSP's external/v4l2_codec2 (Codec2 on
# V4L2 stateful devices) on top of the mainline Venus driver (#223,
# /dev/video1 = decoder), with patches/external/v4l2_codec2 for Venus.
# DOHA_HW_VIDEO_DECODE := false leaves c2.v4l2.avc.decoder out, and apps
# then use the software decoder: a broken hardware decoder takes all H.264
# playback down, apps don't fall back by themselves. The module has its own
# Soong namespace. H.264 and VP9 decode, H.264 encode;
# VP8 would need its supported.vp8 property and XML entry. VP9 was missing
# from the store only because its supported.* property was unset
# (V4L2ComponentStore.cpp reads one per codec); the HAL has it.
# HEVC is on again (#238): it stalled on image p1230 (no frames), which PR 952's
# 0005 fixes (VIDEO.md "HEVC through Codec2 stalls"); property true plus the
# XML entry register c2.v4l2.hevc.decoder. To turn it off again set
# supported.hevc=false and wrap its XML entry in a comment.
# The software c2.android.* codecs stay registered as the fallback (#203).
# Hardware H.264 encode (c2.v4l2.avc.encoder, Venus /dev/video0) for camera
# recording: the software encoder manages only ~26 fps at 1080p (#239).
# Same service, sepolicy and seccomp file as the decoder; the HAL needs
# patches/external/v4l2_codec2/0003 (buffer sizes, cache sync).
# DOHA_HW_VIDEO_ENCODE := false leaves it out, and recording falls back to
# c2.android.avc.encoder: like decode, a broken hardware encoder isn't
# skipped by apps (an encoder that fails to configure takes recording down).
# Components are only offered if the XML lists them AND the property is
# true (V4L2ComponentStore.cpp:51). libv4l2_codec2_vendor_allocator is
# optional (dlopen in VendorAllocatorLoader.cpp:17, only logs if absent)
# and not in the tree, so it isn't added (the README still names it).
DOHA_HW_VIDEO_DECODE := true
DOHA_HW_VIDEO_ENCODE := true
PRODUCT_SOONG_NAMESPACES += external/v4l2_codec2
PRODUCT_PACKAGES += \
    android.hardware.media.c2-service-v4l2 \
    libc2plugin_store
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/rootdir/media/media_codecs_c2.xml:$(TARGET_COPY_OUT_VENDOR)/etc/media_codecs_c2.xml \
    $(LOCAL_PATH)/rootdir/media/android.hardware.media.c2-extended-seccomp_policy:$(TARGET_COPY_OUT_VENDOR)/etc/seccomp_policy/android.hardware.media.c2-extended-seccomp_policy
PRODUCT_VENDOR_PROPERTIES += \
    ro.vendor.v4l2_codec2.decoder.supported.h264=$(DOHA_HW_VIDEO_DECODE) \
    ro.vendor.v4l2_codec2.decoder.supported.hevc=true \
    ro.vendor.v4l2_codec2.decoder.supported.vp9=$(DOHA_HW_VIDEO_DECODE) \
    ro.vendor.v4l2_codec2.decode_concurrent_instances=2 \
    ro.vendor.v4l2_codec2.encoder.supported.h264=$(DOHA_HW_VIDEO_ENCODE) \
    ro.vendor.v4l2_codec2.encode_concurrent_instances=1
# Call volume (#224): start at the highest of the 5 steps, the level found good
# in a real call. Android's default, step 3, is 8 dB softer. The HAL maps the
# steps to the amplifier's gain (patches/hardware/interfaces/0006).
PRODUCT_PRODUCT_PROPERTIES += \
    ro.config.vc_call_vol_default=5
# The HAL does no routing: doha-audio-init (rootdir/audio) starts the
# ADSP and sets the speaker and capture mixer once at boot, with tinymix
# and a capped speaker gain (the amp's protection firmware is untried).
# Only call audio is routed by the HAL itself, while the audio mode is
# IN_CALL (#268, patches/hardware/interfaces/0002), and it selects the
# earpiece or the speaker in a call (#224, 0003).
# tinymix.vendor is the script's: SELinux allows no /system tools there
# (#231). tinymix, tinyplay and tinycap are for tests on the raw card.
PRODUCT_PACKAGES += \
    doha-audio-init \
    tinymix.vendor \
    tinymix \
    tinyplay \
    tinycap
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/rootdir/audio/doha-audio.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/doha-audio.rc
# Tone and recording through the framework (AAudio), for unattended
# tests (mainline/android/audio-check.sh); test builds only.
PRODUCT_PACKAGES_DEBUG += \
    doha_audiotest \
    doha_proxinject
# The ADSP runs the audio services (APR). Its firmware is in the phone's modem
# partition; doha-audio-init boots it once that is mounted. Nothing uses the
# CDSP yet.

# Dalvik heap for a 4 GB phone. Without it ART's default 16 MB growth
# limit applies and system_server and SystemUI died of OutOfMemoryError a
# minute after boot_completed (M2, #172). The 4.14 build gets the same
# values from the Motorola common tree.
$(call inherit-product, frameworks/native/build/phone-xhdpi-4096-dalvik-heap.mk)

# Screen: 1080x2280 (both doha panels), density as in the 4.14 build
# (amogus_doha/props/build_doha.prop)
PRODUCT_AAPT_CONFIG := normal
PRODUCT_AAPT_PREF_CONFIG := xhdpi
PRODUCT_VENDOR_PROPERTIES += \
    ro.sf.lcd_density=380

# Stay awake for 2 s after each resume (#256). system_suspend's default is
# 100 ms, and AlarmManager drops its wake lock before a service that gets
# an alarm (DeskClock) has taken its own: the phone slept again without
# ringing.
PRODUCT_VENDOR_PROPERTIES += \
    suspend.post_resume_min_stay_awake_time_millis=2000

# Radio (#222): clean-room radio AIDL HAL (qcom-open-daemons
# daemons/radio-hal, pinned in userspace/pins.txt, put into
# vendor/open/qcom-daemons by build.sh sync) over QMI on QRTR. It brings
# its own init service and VINTF fragment. AOSP's rild is not installed (there is
# no vendor RIL for it to load): patches/build/make removes it from
# telephony_vendor.mk, as an inherited makefile's entry can't be filtered here.
PRODUCT_PACKAGES += radio-hal-open
# Mobile data (#229) is off until someone turns on the switch in Settings,
# also right after a wipe: data costs money on some SIMs. vendor/lineage and
# AOSP have both of Android's defaults off already (the switch, and data
# before setup is finished); repeated here so that a change there fails the
# build instead of turning data on. The radio service makes no data call
# while the switch is off; there is no consent per SIM (owner, 2026-12-18),
# data follows Android's switch as on stock. persist.vendor.radio.open.data=1
# lets it look at the switch at all, and "setprop
# persist.vendor.radio.open.data 0" keeps data off for good.
PRODUCT_PRODUCT_PROPERTIES += \
    ro.com.android.mobiledata=false \
    ro.com.android.prov_mobiledata=false
PRODUCT_VENDOR_PROPERTIES += \
    persist.vendor.radio.open.data=1
# Allowed network types on a fresh /data (#240): without this property
# Android 17 falls back to NETWORK_MODE_WCDMA_PREF (0, GSM/UMTS only, no
# LTE), so VoLTE and data never saw LTE until `cmd phone
# set-allowed-network-types-for-users` was run by hand. 9 is
# NETWORK_MODE_LTE_GSM_WCDMA (the SM6125 has no NR). RILConstants reads
# only the first entry of the list and uses it for every slot, so a plain
# "9" covers this dual-SIM phone; "9,9" would behave the same.
PRODUCT_PRODUCT_PROPERTIES += \
    ro.telephony.default_network=9
# IMS data (#240, VoLTE) is on by default. The radio service opens an IMS
# PDN only when the registered network is in ims_plmn, a comma-separated list
# of network codes (MCC and MNC, e.g. 00101). Public copy: these three are only
# placeholders. Put your own operator's codes here for VoLTE; on any network
# that isn't in the list the radio service refuses the IMS PDN. This is a PDN
# to the operator's IMS APN, not internet data: Android's mobile-data switch
# stays off by default.
# persist.* values stored in /data/property (setprop) override these
# defaults; init only loads the build.prop value when nothing is stored.
PRODUCT_VENDOR_PROPERTIES += \
    persist.vendor.radio.open.ims=1 \
    persist.vendor.radio.open.ims_plmn=20499,20497,20498
# VoLTE on operator B's network (#240): the modem has no carrier profile (MBN)
# for it and falls back to a generic one with IMS off. mbn_fallback then selects
# CARRIER_B over QMI PDC, as in our LineageOS build (#61): only for SIMs in its
# table (public copy: a placeholder, see mbn_fallback.c), at most once per
# boot, never during a call. The modem's storage is a copy in rmtfs's memory, so a reboot undoes it. Off: setprop
# persist.vendor.doha.mbn_fallback 0. docs/mainline/VOLTE-PLAN.md section 11.
PRODUCT_PACKAGES += doha_mbn_fallback
PRODUCT_VENDOR_PROPERTIES += \
    persist.vendor.doha.mbn_fallback=1
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.telephony.radio.access.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.telephony.radio.access.xml \
    frameworks/native/data/etc/android.hardware.telephony.subscription.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.telephony.subscription.xml \
    frameworks/native/data/etc/android.hardware.telephony.gsm.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.telephony.gsm.xml \
    frameworks/native/data/etc/android.hardware.telephony.data.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.telephony.data.xml \
    frameworks/native/data/etc/android.hardware.telephony.messaging.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.telephony.messaging.xml \
    frameworks/native/data/etc/android.hardware.telephony.calling.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.telephony.calling.xml

# Navigation bar: doha has no hardware keys (#245). Static overlay of
# frameworks/base's config.xml.
DEVICE_PACKAGE_OVERLAYS += $(LOCAL_PATH)/overlay

# NCM USB tethering (#254): RRO for the Tethering module (ncm0 regex).
PRODUCT_PACKAGES += DohaTetheringOverlay

# Parity with the LineageOS 24.0 build (docs/mainline/LINEAGE-PARITY.md).
# DohaFrameworkOverlay: status bar height; DohaWifiOverlay: randomized MAC.
# The features: apps that require them would not be offered or would not use
# them (multi-finger games; the built-in IKEv2 VPN, kernel XFRM is built in;
# MIDI).
PRODUCT_PACKAGES += \
    DohaFrameworkOverlay \
    DohaWifiOverlay
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.touchscreen.multitouch.jazzhand.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.touchscreen.multitouch.jazzhand.xml \
    frameworks/native/data/etc/android.software.ipsec_tunnels.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.software.ipsec_tunnels.xml \
    frameworks/native/data/etc/android.software.midi.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.software.midi.xml

# GNSS (#227): clean-room GNSS AIDL HAL (daemons/gnss-hal, same pinned
# qcom-open-daemons as the radio HAL) over QMI LOC on QRTR; standalone
# fixes only, no SUPL/XTRA, so GNSS never uses mobile data. It brings its
# init service and VINTF fragment (android.hardware.gnss IGnss/default). No
# stock GNSS HAL is in this product (common-treble.mk's gnss@x.y is not
# inherited), so there is nothing to remove.
PRODUCT_PACKAGES += gnss-hal-open
PRODUCT_COPY_FILES += \
    frameworks/native/data/etc/android.hardware.location.gps.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.location.gps.xml

# Vibrator (#234): clean-room IVibrator V4 HAL (daemons/vibrator-hal, same
# pinned qcom-open-daemons) over the AW8695 driver's force-feedback input
# device. It brings its init service and VINTF fragment. AOSP's example
# vibrator service is not in this product, so nothing to remove.
PRODUCT_PACKAGES += vibrator-hal-open

# Thermal (#232): clean-room read-only IThermal V3 HAL (daemons/thermal-hal,
# same pinned qcom-open-daemons) over /sys/class/thermal. It brings its init
# service and VINTF fragment. Without an IThermal service ThermalManagerService
# has no HAL; there is no SKIN entry (no skin sensor), see its README. AOSP's
# example thermal service is not in this product.
PRODUCT_PACKAGES += thermal-hal-open

# Lights (#236): LineageOS's AIDL lights HAL (hardware/lineage/interfaces/light).
# It finds red:status, green:status and blue:status in /sys/class/leds for
# the notification, battery and attention lights. The panel's backlight
# class device is named after its DSI device (5e94000.dsi.0), not one of
# the names the HAL looks for, so it leaves the backlight to the composer
# HAL (#285), as before.
PRODUCT_PACKAGES += android.hardware.light-service.lineage

# NFC (#235, docs/mainline/NFC.md): the NXP PN553 through NXP's open AIDL HAL
# (hardware/nxp/nfc/snxxx, the one the 4.14 build uses), which speaks raw NCI
# to /dev/nq-nci from kernel patch 0214. The NFC stack itself
# (com.android.nfcservices) comes with base_system.mk. The config files are
# Motorola's (RF tuning, clock, /dev/nq-nci), copied from the 4.14 build's
# vendor tree, never committed.
# No NXP firmware library (lib*_fw.so) is installed, on purpose: the HAL
# rewrites the PN553's flash when it finds one whose version differs from
# the chip's, and a failed write can leave the controller dead. Without a
# library its download step fails to load an image and changes nothing.
# Installing one needs the owner's go-ahead (NFC.md). NXP_FW_NAME in
# libnfc-nxp.conf is only read by the older pn8x HAL, not by snxxx.
# Not every doha has the chip: the feature files sit in sku_nfc, which
# SystemConfig reads only when ro.boot.product.vendor.sku=nfc, and
# init.doha.rc sets that only when kernel patch 0214 found a controller and
# created /dev/nq-nci (doha_nfc_sku.sh). Without the feature the framework
# doesn't start the NFC stack and the idle HAL finds no device.
DOHA_NFC_CONF_SRC := vendor/motorola/amogus_doha/proprietary/vendor/etc
PRODUCT_PACKAGES += \
    android.hardware.nfc-service.nxp \
    Tag
PRODUCT_COPY_FILES += \
    $(DOHA_NFC_CONF_SRC)/libnfc-nci.conf:$(TARGET_COPY_OUT_VENDOR)/etc/libnfc-nci.conf \
    $(DOHA_NFC_CONF_SRC)/libnfc-nxp.conf:$(TARGET_COPY_OUT_VENDOR)/etc/libnfc-nxp.conf \
    frameworks/native/data/etc/android.hardware.nfc.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/sku_nfc/android.hardware.nfc.xml \
    frameworks/native/data/etc/android.hardware.nfc.hce.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/sku_nfc/android.hardware.nfc.hce.xml

# Front camera (#239, docs/mainline/CAMERA.md section 6): libcamera with its
# software ISP on the CPU, behind the AIDL camera provider. build.sh sync puts
# the pinned source with android/camera/patches into $(LOCAL_PATH)-camera.
# doha-camera loads the drivers after boot, unless
# persist.vendor.doha.camera is 0, and then init starts the provider.
# setprop persist.vendor.doha.camera.gpu_isp 1 (as root, then restart the
# provider) moves the software ISP to the GPU (#317, docs/mainline/GPU-ISP.md);
# unset or 0 keeps it on the CPU. persist.vendor.doha.camera.gpu_isp_fast 0
# selects the GPU path's old shader (A/B comparison, same restart).
# persist.vendor.doha.camera.ccm 1 or 0 forces the colour matrix on or off
# (#239); unset: on with the GPU ISP, off with the CPU ISP. On by default since
# the owner's comparison with the regular build on 2026-12-31, which was made
# with it on; it costs about 1 fps.
# persist.vendor.doha.camera.rear 1 also loads the rear main camera (#347),
# on by default since the owner's check on 2026-12-26. Both cameras share
# CAMSS: if the rear one fails to probe, the front one is gone too; set it
# to 0 and reboot for the front camera only.
# persist.vendor.doha.camera.lens 1 also enables the rear camera's focus
# motor and with it the autofocus (#347), on by default since the owner's
# check on 2026-12-30. The motor's driver doesn't talk to the chip when it
# loads, and libcamera goes on without focus if the motor can't be opened, so
# one that doesn't answer doesn't cost the cameras. 0 and a reboot: off.
PRODUCT_VENDOR_PROPERTIES += \
    persist.vendor.doha.camera.ccm=1 \
    persist.vendor.doha.camera.lens=1 \
    persist.vendor.doha.camera.rear=1
PRODUCT_PACKAGES += \
    android.hardware.camera.provider-V1-libcamera-service \
    camera.libcamera \
    ipa_softisp \
    libcamera-s5k2x5.yaml \
    libcamera-s5kgm1.yaml \
    doha-camera \
    doha-camera-features.xml
PRODUCT_VENDOR_PROPERTIES += \
    ro.hardware.camera=libcamera \
    persist.vendor.doha.camera=1

# Deep sleep on by default (#232, #252): init.doha.rc writes the gates at
# boot completion. "setprop persist.vendor.doha.deepsleep 0" (root) writes
# them off now and keeps them off after a reboot.
PRODUCT_VENDOR_PROPERTIES += \
    persist.vendor.doha.deepsleep=1

# DRM (#368): AOSP's ClearKey AIDL HAL as a plain vendor binary
# (/vendor/bin/hw, with its own .rc and VINTF fragment). Cuttlefish uses
# the APEX variant; the plain one needs no vendor APEX. No Widevine: it
# is closed source and needs a licence.
PRODUCT_PACKAGES += android.hardware.drm-service.clearkey
# The front camera's sensor doesn't start without Samsung's code for it, which
# the driver loads from /vendor/firmware/s5k2x5.bin at the first picture. The
# regular build has that code inside its camera library; build.sh sync takes it
# from there (camera/s5k2x5-fw.py, docs/mainline/FIRMWARE.md). Never committed.
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)-firmware/camera/s5k2x5.bin:$(TARGET_COPY_OUT_VENDOR)/firmware/s5k2x5.bin
# The drivers of this very kernel build, with its build ID (checked by
# doha-camera). Not in a modules.load: nothing else may load them.
DOHA_CAMERA_MODULES := $(notdir $(wildcard $(LOCAL_PATH)-kernel/camera-modules/*))
PRODUCT_COPY_FILES += \
    $(foreach f,$(DOHA_CAMERA_MODULES),$(LOCAL_PATH)-kernel/camera-modules/$(f):$(TARGET_COPY_OUT_VENDOR)/lib/modules/doha-camera/$(f)) \
    $(LOCAL_PATH)/rootdir/camera/doha-camera.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/doha-camera.rc \
    $(LOCAL_PATH)/rootdir/camera/configuration.yaml:$(TARGET_COPY_OUT_VENDOR)/etc/libcamera/configuration.yaml \
    $(LOCAL_PATH)/rootdir/camera/media_profiles_V1_0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/media_profiles_V1_0.xml \
    $(LOCAL_PATH)/rootdir/camera/doha-camera-features.xml:$(TARGET_COPY_OUT_VENDOR)/etc/doha-camera/features-0.xml \
    $(LOCAL_PATH)/rootdir/camera/doha-camera-features-rear.xml:$(TARGET_COPY_OUT_VENDOR)/etc/doha-camera/features-1.xml

# Fingerprint, phones with the FPC sensor (#130): the HAL and TrustZone's
# listeners from qcom-open-daemons, started by doha-fingerprint.rc. Egis phones
# have the files too, but nothing starts them there, and Android isn't told of a
# sensor: the HAL is declared in the manifest of the hardware SKU "fpc"
# (BoardConfig.mk), the feature in that SKU's permissions directory.
# The sensor's place and strength come from the HAL (AIDL): no overlay.
# The two modules aren't in a modules.load: only doha-fingerprint loads them.
PRODUCT_PACKAGES += \
    android.hardware.biometrics.fingerprint-service.doha \
    tz-listenerd
DOHA_FINGERPRINT_MODULES := $(notdir $(wildcard $(LOCAL_PATH)-kernel/fingerprint-modules/*))
PRODUCT_COPY_FILES += \
    $(foreach f,$(DOHA_FINGERPRINT_MODULES),$(LOCAL_PATH)-kernel/fingerprint-modules/$(f):$(TARGET_COPY_OUT_VENDOR)/lib/modules/doha-fingerprint/$(f)) \
    $(LOCAL_PATH)/rootdir/fingerprint/doha-fingerprint.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/doha-fingerprint.rc \
    $(LOCAL_PATH)/rootdir/fingerprint/doha-fingerprint.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha-fingerprint \
    frameworks/native/data/etc/android.hardware.fingerprint.xml:$(TARGET_COPY_OUT_ODM)/etc/permissions/sku_fpc/android.hardware.fingerprint.xml

# Google apps (#1041, docs/mainline/GAPPS.md): only when build.sh GAPPS=1 put
# MindTheGapps into the tree. Such an image is private, never published. Its
# makefiles export their Soong namespaces through LOCAL_PATH, so name them here.
ifneq ($(wildcard vendor/gapps/arm64/arm64-vendor.mk),)
$(call inherit-product, vendor/gapps/arm64/arm64-vendor.mk)
PRODUCT_SOONG_NAMESPACES += vendor/gapps/common vendor/gapps/arm64
PRODUCT_VENDOR_PROPERTIES += ro.vendor.doha.gapps=1
endif
