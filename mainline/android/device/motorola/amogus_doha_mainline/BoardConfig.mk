# doha (Moto G8 Plus, SM6125) on a mainline kernel, milestone M0 of
# docs/mainline/ANDROID-USERSPACE.md (doha_android#158). Nothing here
# comes from device/motorola/amogus*, no Qualcomm HALs; the only vendor
# blobs are the touch firmware files that device.mk copies from
# vendor/motorola/amogus_doha (#176), so the tree must have that project.

DEVICE_PATH := device/motorola/amogus_doha_mainline
# Written by mainline/android/build.sh from the mainline/build.sh output.
KERNEL_PATH := device/motorola/amogus_doha_mainline-kernel

# Arch: 64-bit only, no TARGET_2ND_ARCH (see the M0 section of the doc).
# The CPU variants are the ones the 4.14 build uses, so the reflinked
# out/ of ~/android/doha-24.0 can be reused.
TARGET_ARCH := arm64
TARGET_ARCH_VARIANT := armv8-a
TARGET_CPU_ABI := arm64-v8a
TARGET_CPU_VARIANT := cortex-a73
TARGET_CPU_VARIANT_RUNTIME := cortex-a73

TARGET_BOARD_PLATFORM := sm6125
TARGET_BOOTLOADER_BOARD_NAME := doha
TARGET_NO_BOOTLOADER := true

# Kernel: Image.gz with the DTB appended, plus the same DTB in the boot
# image's dtb section, exactly as mainline/build.sh packs boot-mainline-*
# (the layout Motorola's bootloader accepted on hardware, BOOT6.md).
TARGET_PREBUILT_KERNEL := $(KERNEL_PATH)/Image.gz-dtb
BOARD_KERNEL_IMAGE_NAME := Image.gz-dtb
BOARD_INCLUDE_DTB_IN_BOOTIMG := true
BOARD_PREBUILT_DTBIMAGE_DIR := $(KERNEL_PATH)/dtbs
BOARD_BOOT_HEADER_VERSION := 2
BOARD_KERNEL_BASE := 0x00000000
BOARD_KERNEL_PAGESIZE := 4096
BOARD_MKBOOTIMG_ARGS += \
    --header_version $(BOARD_BOOT_HEADER_VERSION) \
    --kernel_offset 0x00008000 \
    --ramdisk_offset 0x01000000 \
    --tags_offset 0x00000100 \
    --dtb_offset 0x01f00000
# kernel.mk sets BOARD_KERNEL_CMDLINE to mainline/cmdline-doha.txt plus
# the CMDLINE_EXTRA that mainline/build.sh adds.
include $(KERNEL_PATH)/kernel.mk
# hardware=doha: the bootloader passes no androidboot.hardware, and init
# looks for fstab.doha and init.doha.rc by it. boot_devices: first-stage
# init only creates /dev/block/by-name/ for this device; on mainline the
# eMMC is /sys/devices/platform/soc@0/4744000.mmc (the 4.14 kernel used
# soc/4744000.sdhci). kernel.mk also sets DOHA_SELINUX from build.sh's
# SELINUX (#231). init only honours "permissive"; anything else, also an
# empty value, means enforcing; enforcing is the default (#231).
DOHA_SELINUX ?= enforcing
BOARD_KERNEL_CMDLINE += \
    androidboot.hardware=doha \
    androidboot.boot_devices=soc@0/4744000.mmc \
    androidboot.selinux=$(DOHA_SELINUX)
# Kernel firmware loads (request_firmware, no user helper) also look in
# /vendor/firmware, where Android keeps firmware; touch (device.mk) first.
BOARD_KERNEL_CMDLINE += \
    firmware_class.path=/vendor/firmware
# Since qcom-pon is built in (#176) the kernel honours reboot modes:
# "reboot bootloader" now reaches fastboot. init's fatal reboots (init
# crash, a critical service dying, first-stage failures) target
# "bootloader" by default, and a trip through fastboot clears ramoops,
# the only log of a failed boot. A target that matches no reboot mode
# makes them a plain restart into the active slot (LineageOS) with pstore
# intact, as before #176. Bring-up only. Note: AOSP's
# SetFatalRebootTarget() skips 23 characters (sizeof(std::string) - 1)
# instead of the key's length, so the kernel gets
# "reboot_target=doha-init-fatal": any value set here arrives mangled,
# and a real mode such as "recovery" would silently not take effect.
BOARD_KERNEL_CMDLINE += \
    androidboot.init_fatal_reboot_target=doha-init-fatal
# The example audio HAL's primary module (device.mk) plays and records on
# ALSA card 0 since #189. Until then
# androidboot.audio.tinyalsa.ignore_output=1 and
# androidboot.audio.tinyalsa.simulate_input=1 made its streams stubs (as
# on Cuttlefish); adding them with CMDLINE_EXTRA still does, e.g. to boot
# without the ADSP.
# The HAL can't find a card by name: the policy says CARD_0_DEV_1 and
# the HAL records from card 0. Our card registers late (after
# doha-audio-init starts the ADSP), so a USB audio device present at boot
# would take slot 0 first (#194). An index of -2 is a slot mask without
# bit 0: USB audio cards (snd-usb-audio, a module, not shipped yet) never
# take card 0. One entry per USB audio card: only the first one since
# #302 (was 4), because the boot image's 512-byte command line field is
# full (container-build.sh checks it) and the charging tests need
# qcom_pmi632_charger.allow_control on it. snd-usb-audio isn't shipped
# yet; when it is, a second USB audio card could take slot 0 again.
BOARD_KERNEL_CMDLINE += \
    snd_usb_audio.index=-2

# Partitions. doha has no super partition: system_a/b (3238002688) and
# vendor_a/b (620756992) are physical partitions in the GPT. Retrofit
# dynamic partitions turn each slot's system + vendor into one "super"
# (metadata at the start of system_<slot>), so the other slot keeps the
# 4.14 LineageOS build untouched.
BOARD_BOOTIMAGE_PARTITION_SIZE := 67108864
BOARD_FLASH_BLOCK_SIZE := 131072
BOARD_SUPER_PARTITION_SIZE := 3858759680
BOARD_SUPER_PARTITION_METADATA_DEVICE := system
BOARD_SUPER_PARTITION_BLOCK_DEVICES := system vendor
BOARD_SUPER_PARTITION_SYSTEM_DEVICE_SIZE := 3238002688
BOARD_SUPER_PARTITION_VENDOR_DEVICE_SIZE := 620756992
BOARD_SUPER_PARTITION_GROUPS := doha_dynamic_partitions
# Super size minus 4 MiB for the LP metadata and alignment.
BOARD_DOHA_DYNAMIC_PARTITIONS_SIZE := 3854565376
BOARD_DOHA_DYNAMIC_PARTITIONS_PARTITION_LIST := \
    system \
    system_ext \
    product \
    vendor

TARGET_COPY_OUT_PRODUCT := product
TARGET_COPY_OUT_SYSTEM_EXT := system_ext
TARGET_COPY_OUT_VENDOR := vendor
# ext4 with room to spare, as in device/motorola/amogus, so that recovery can
# mount them read-write and add a package such as MindTheGapps (#1093,
# docs/mainline/GAPPS.md). Nobody adds to vendor, so it stays compressed.
# The smaller of LineageOS's two reserves for product (1.1 GiB): the other
# one doesn't fit in the group above.
BOARD_SYSTEMIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_SYSTEM_EXTIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_PRODUCTIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_VENDORIMAGE_FILE_SYSTEM_TYPE := erofs
BOARD_PRODUCTIMAGE_MINIMAL_PARTITION_RESERVED_SIZE := true
ifneq ($(wildcard vendor/gapps/arm64/arm64-vendor.mk),)
# GAPPS=1: the Google apps are in the images already
WITHOUT_RESERVED_SIZE := true
endif
include vendor/lineage/config/BoardConfigReservedSize.mk
TARGET_USERIMAGES_USE_EXT4 := true
TARGET_USERIMAGES_USE_F2FS := true
# Android 17's aconfigd keeps its flag storage in /metadata/aconfig.
BOARD_USES_METADATA_PARTITION := true

# Recovery is in the boot image (#1080): doha has no recovery partition, and
# the 4.14 build does the same. The ramdisk is recovery's; first-stage init
# starts Android from its first_stage_ramdisk/ unless the bootloader says
# androidboot.mode=recovery (patches/system/core/0003). docs/mainline/RECOVERY.md
BOARD_USES_RECOVERY_AS_BOOT := true
TARGET_RECOVERY_FSTAB := $(DEVICE_PATH)/rootdir/fstab.doha
# Below the camera notch, as in the 4.14 build
TARGET_RECOVERY_UI_MARGIN_HEIGHT := 80
TARGET_RECOVERY_UI_BRIGHTNESS_FILE := /sys/class/backlight/5e94000.dsi.0/brightness
TARGET_RECOVERY_UI_MAX_BRIGHTNESS_FILE := /sys/class/backlight/5e94000.dsi.0/max_brightness

# Not only for recovery: this becomes ro.minui.pixel_format in
# /vendor/build.prop, which the charging picture (vendor.charger) uses too.
# Without it minui takes an RGB565 buffer but draws 32-bit pixels, writes
# past its end and crashes (#1051). The 4.14 build has the same value from
# device/motorola/common.
TARGET_RECOVERY_PIXEL_FORMAT := RGBX_8888

# AVB off: no vbmeta, no dm-verity during bring-up (CONFIG_DM_VERITY
# isn't in the mainline config either). Turn on with --flags 2 later.
BOARD_AVB_ENABLE := false

# Wi-Fi (M7c, #186): ath10k_snoc is a mac80211 driver, so everything
# speaks nl80211. BOARD_WLAN_DEVICE picks the Wi-Fi HAL's legacy HAL
# (frameworks/opt/net/wifi/libwifi_hal): unset, it is the fallback whose
# init returns NOT_SUPPORTED and IWifi.start() fails; "emulator" is
# goldfish's nl80211 one (device/generic/goldfish/wifi/wifi_hal), which
# lists wlan0 and answers the rest with stubs, as on Cuttlefish. No
# driver module or firmware path: ath10k is built in and the modem loads
# the WLAN firmware. No private driver library for the supplicant or
# hostapd (stub).
BOARD_WLAN_DEVICE := emulator
BOARD_WPA_SUPPLICANT_DRIVER := NL80211
BOARD_HOSTAPD_DRIVER := NL80211
WPA_SUPPLICANT_VERSION := VER_0_8_X
# Installs wpa_supplicant's init rc (service with the AIDL interface
# line). Without it the binary and its VINTF entry are there but init
# can't start it: system_server's Wi-Fi thread then waits forever for
# ISupplicant/default and every `cmd wifi` call is refused (run
# m7c-186a-run1). The 4.14 product sets it in device/motorola/common.
WIFI_HIDL_UNIFIED_SUPPLICANT_SERVICE_RC_ENTRY := true
# Hotspot (#255): (1 STA + 1 AP) or (1 STA + 1 P2P) at once, the format of
# AOSP's WIFI_HIDL_FEATURE_DUAL_INTERFACE default
# (hardware/interfaces/wifi/aidl/default/wifi_feature_flags.cpp:84-89,
# device/google_car/tangorpro_car/BoardConfig.mk:25). Without it AOSP's
# default has AP only in a separate mode, so a hotspot switches Wi-Fi off.
# ath10k offers STA+AP on one channel (4 vdevs); doha-wifi-hal.sh makes the
# AP's netdev since goldfish's legacy HAL cannot.
WIFI_HAL_INTERFACE_COMBINATIONS := {{{STA}, 1}, {{AP}, 1}}, {{{STA}, 1}, {{P2P}, 1}}

# VINTF
DEVICE_MANIFEST_FILE := $(DEVICE_PATH)/manifest.xml
# Added to it on phones with the FPC fingerprint sensor (#130):
# /vendor/odm/etc/vintf/manifest_fpc.xml, for ro.boot.product.hardware.sku=fpc
ODM_MANIFEST_SKUS := fpc
ODM_MANIFEST_FPC_FILES := $(DEVICE_PATH)/fingerprint/manifest_fpc.xml
# Vendor interfaces our HALs declare (the NXP NFC HAL's INxpNfc, #235):
# with target level 202604 check_vintf refuses any manifest HAL that no
# framework matrix lists.
DEVICE_FRAMEWORK_COMPATIBILITY_MATRIX_FILE := $(DEVICE_PATH)/framework_compatibility_matrix.xml

# SELinux (#231): our services, devices and labels on top of the platform
# policy and the generic system/sepolicy/vendor domains. Permissive or
# enforcing by BOARD_KERNEL_CMDLINE above (build.sh: SELINUX=enforcing).
BOARD_VENDOR_SEPOLICY_DIRS += $(DEVICE_PATH)/sepolicy/vendor
SYSTEM_EXT_PRIVATE_SEPOLICY_DIRS += $(DEVICE_PATH)/sepolicy/system_ext/private

# KeyMint needs a date here, or it drops the OS version and patch level too
# (#230). Only a label: the modem and TrustZone firmware is Motorola's, from
# 2021. The boot level is ro.vendor.boot_security_patch in device.mk.
VENDOR_SECURITY_PATCH = $(PLATFORM_SECURITY_PATCH)

# HWUI on GLES (Mesa freedreno, M5 #180): ro.hwui.use_vulkan=false. A610
# is a6xx gen1 with an old Vulkan level; turnip is only there for apps.
TARGET_USES_VULKAN := false

# device.mk copies kernel modules to /vendor/lib/modules. The build takes any
# ELF file under <partition>/lib for a library and stops.
BUILD_BROKEN_ELF_PREBUILT_PRODUCT_COPY_FILES := true
