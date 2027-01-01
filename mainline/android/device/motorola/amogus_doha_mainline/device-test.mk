# Bring-up helpers of test builds only (doha_android#231): the safety
# timer, the return-to-LineageOS wipe, adb over Wi-Fi, stay-on and the early
# USB log copy, the previous-boot log and
# boot notification, with their rc file (rootdir/test/doha-test.rc). Not part of
# device.mk: a release image must not have them (debug.doha.return wipes
# userdata for any shell user). mainline/android/build.sh inherits this file
# from vendor/extra/product.mk exactly when ADB_KEY is given, together with
# the adb key and ro.vendor.doha.adbkey_build=1, and container-build.sh
# checks that a build has them exactly then.
DOHA_TEST_PATH := device/motorola/amogus_doha_mainline

PRODUCT_COPY_FILES += \
    $(DOHA_TEST_PATH)/rootdir/test/doha_timeout.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_timeout.sh \
    $(DOHA_TEST_PATH)/rootdir/test/doha_return.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_return.sh \
    $(DOHA_TEST_PATH)/rootdir/test/doha_slot.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_slot.sh \
    $(DOHA_TEST_PATH)/rootdir/test/doha_slot_count.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_slot_count.sh \
    $(DOHA_TEST_PATH)/rootdir/test/doha_cycles.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_cycles.sh \
    $(DOHA_TEST_PATH)/rootdir/test/doha_usb_unbind_test.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_usb_unbind_test.sh \
    $(DOHA_TEST_PATH)/rootdir/test/doha-adbwifi.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha-adbwifi.sh \
    $(DOHA_TEST_PATH)/rootdir/test/doha-usb-dmesg.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha-usb-dmesg.sh \
    $(DOHA_TEST_PATH)/rootdir/test/doha_bootlog.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_bootlog.sh \
    $(DOHA_TEST_PATH)/rootdir/test/doha_stayon.sh:$(TARGET_COPY_OUT_VENDOR)/bin/doha_stayon.sh \
    $(DOHA_TEST_PATH)/rootdir/test/doha-test.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/doha-test.rc \
    $(DOHA_TEST_PATH)/recovery/doha-recovery-test.rc:$(TARGET_COPY_OUT_RECOVERY)/root/system/etc/init/doha-recovery-test.rc

# TEMPORARY (#302): no shutdown at 0 % for the first boots with a battery.
# Here and not in device.mk, so a release image can't get it by accident.
# Remove with the folder, see its config.xml.
DEVICE_PACKAGE_OVERLAYS += $(DOHA_TEST_PATH)/overlay-temp-302-no-battery-shutdown

# f2fs_io (/product/bin) for doha_return.sh: it shuts /data down
# (F2FS_IOC_SHUTDOWN) before the wipe, so the reboot's sync() has no /data
# work over the zeroed metadata (p1223f-1 hung there for 300 s, #87).
PRODUCT_PACKAGES += \
    f2fs_io \
    bootctl
