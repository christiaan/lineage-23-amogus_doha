#!/vendor/bin/sh
# Reports whether this doha has an NFC controller (doha_android#235).
# Run once by init.doha.rc at "on init". Kernel patch 0214 sends CORE_RESET
# at probe and creates /dev/nq-nci only if the PN553 answers, so the node
# is the test. init.doha.rc sets ro.boot.product.vendor.sku=nfc from
# "present", which makes SystemConfig read the NFC feature files in
# /vendor/etc/permissions/sku_nfc. A doha without the chip then doesn't
# advertise NFC (only init and vendor_init may set ro.boot.*).
# A deferred probe can make the node appear a little after init starts:
# wait up to 2 s (20 x 0.1 s) before calling the chip absent.
# Limit: absent is decided once, after those 2 s, and never corrected. A
# probe that finishes later (slow I2C) leaves NFC off until the next boot;
# the rc exec is synchronous, so a longer wait would delay init (#87).
# DOHA_NFC_NODE: host selftest override only (tests/doha-init-helpers-selftest.sh);
# unset it is /dev/nq-nci.
node=${DOHA_NFC_NODE:-/dev/nq-nci}
i=0
while [ ! -c "$node" ] && [ $i -lt 20 ]; do
    sleep 0.1
    i=$((i+1))
done
if [ -c "$node" ]; then
    setprop vendor.doha.nfc present
else
    setprop vendor.doha.nfc absent
fi
