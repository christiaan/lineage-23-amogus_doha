# The mount points of the phone's own firmware partitions (#1091), as
# device/motorola/common/hardware/firmware makes them for the regular build.
# That one is only read with PRODUCT_PLATFORM_MOT, which brings the closed
# drivers' makefiles with it. Empty here; /vendor/etc/fstab.doha mounts them.
LOCAL_PATH := $(call my-dir)

include $(CLEAR_VARS)
LOCAL_MODULE := doha_firmware_folders
LOCAL_MODULE_PATH := $(TARGET_OUT_VENDOR)

LOCAL_POST_INSTALL_CMD := mkdir -p \
    $(TARGET_OUT_VENDOR)/dsp \
    $(TARGET_OUT_VENDOR)/firmware_mnt \
    $(TARGET_OUT_VENDOR)/bt_firmware

include $(BUILD_PHONY_PACKAGE)
