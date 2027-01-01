/*
 * Copyright (C) 2023 The Android Open Source Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// The Gatekeeper HAL of doha on a mainline kernel (doha_android#130): AOSP's
// software Gatekeeper (hardware/interfaces/gatekeeper/aidl/software, whose
// main() this is), compiled from the same sources. Everything Android is told
// comes from there: handles, tokens, waiting times, the shared secret.
//
// Added: after a check that succeeded for a challenge, which is what adding a
// finger begins with, a child process is told. It gets a token for the
// fingerprint TA from TrustZone when the fingerprint HAL asks for it
// (tz_forward.h, tz_child.h).

#define LOG_TAG "android.hardware.gatekeeper-service.doha"

#include <android-base/logging.h>
#include <android-base/properties.h>
#include <android/binder_manager.h>
#include <android/binder_process.h>
#include <cutils/sockets.h>

#include "GateKeeper.h"
#include "SharedSecret.h"
#include "SoftGateKeeper.h"
#include "tz_forward.h"

using aidl::android::hardware::gatekeeper::GatekeeperVerifyResponse;
using aidl::android::hardware::gatekeeper::SoftGateKeeperDevice;
using aidl::android::hardware::security::sharedsecret::SoftSharedSecret;

using DohaGateKeeperDevice =
        doha::TzForward<SoftGateKeeperDevice, ::ndk::ScopedAStatus, GatekeeperVerifyResponse>;

static std::string property(const char* name) {
    return android::base::GetProperty(name, "");
}

static void logError(int error) {
    LOG(ERROR) << "no finger can be added, the PIN isn't affected: " << strerror(error);
}

int main(int, char** argv) {
    // First, while there is one thread and no secret
    doha::TzChild tz;
    const bool child = tz.start(android_get_control_socket("tz_gk_token"));

    ::android::base::InitLogging(argv, ::android::base::KernelLogger);
    if (!child) LOG(ERROR) << "no child process: no finger can be added";
    ABinderProcess_setThreadPoolMaxThreadCount(0);

    auto secret = ndk::SharedRefBase::make<SoftSharedSecret>();
    std::string secret_instance = SoftSharedSecret::descriptor + std::string("/gatekeeper");
    auto status = AServiceManager_addService(secret->asBinder().get(), secret_instance.c_str());
    CHECK_EQ(status, STATUS_OK);

    ::gatekeeper::SoftGateKeeper implementation(*secret);
    auto gatekeeper = ndk::SharedRefBase::make<DohaGateKeeperDevice>(implementation, tz, property, logError);
    const std::string instance = SoftGateKeeperDevice::descriptor + std::string("/default");
    status = AServiceManager_addService(gatekeeper->asBinder().get(), instance.c_str());
    CHECK_EQ(status, STATUS_OK);

    ABinderProcess_joinThreadPool();
    return -1;  // Should never get here.
}
