// SPDX-License-Identifier: Apache-2.0
/*
 * android.hardware.sensors-service.doha (Forgejo #225, S4): registers
 * ISensors/default once the SSC has listed its sensors (or after
 * ro.vendor.doha.sensors.wait_s, default 30 s: hexagonrpcd starts at
 * post-fs-data and the SSC lists its physical sensors some seconds
 * after it attaches). The sensor list is fixed from then on.
 */
#define LOG_TAG "doha-sensors-hal"

#include <android-base/properties.h>
#include <android/binder_manager.h>
#include <android/binder_process.h>
#include <log/log.h>

#include "SscSensors.h"

using aidl::android::hardware::sensors::doha::SscSensors;

int main() {
    ABinderProcess_setThreadPoolMaxThreadCount(0);
    auto hal = ndk::SharedRefBase::make<SscSensors>();
    int waitS = android::base::GetIntProperty("ro.vendor.doha.sensors.wait_s", 30, 1, 300);
    if (!hal->start(waitS * 1000)) ALOGE("no SSC sensors found (or start failed); serving an empty list");
    const std::string name = std::string(SscSensors::descriptor) + "/default";
    binder_status_t st = AServiceManager_addService(hal->asBinder().get(), name.c_str());
    LOG_ALWAYS_FATAL_IF(st != STATUS_OK, "addService %s: %d", name.c_str(), st);
    ABinderProcess_joinThreadPool();
    return 1;  // not reached
}
