// SPDX-License-Identifier: Apache-2.0
//
// When the TrustZone half hears of a PIN check (doha_android#130). A template
// over AOSP's device class, so that mainline/tests/gatekeeper-tz-child-test.sh
// can test it on a PC with a fake one.
#pragma once

#include <stdint.h>

#include <string>
#include <utility>
#include <vector>

#include "tz_child.h"

namespace doha {

// Only `verify` is overridden: enrolling and deleting users stay AOSP's alone
// and never get to TrustZone.
template <typename Base, typename Status, typename Response>
class TzForward : public Base {
  public:
    using GetProperty = std::string (*)(const char* name);
    using LogError = void (*)(int error);

    template <typename Implementation>
    TzForward(Implementation&& impl, TzChild& tz, GetProperty get, LogError log)
        : Base(std::forward<Implementation>(impl)), tz_(tz), get_(get), log_(log) {}

    // Android's answer comes first and is returned as it is.
    Status verify(int32_t uid, int64_t challenge, const std::vector<uint8_t>& handle,
                  const std::vector<uint8_t>& secret, Response* rsp) override {
        Status answer = Base::verify(uid, challenge, handle, secret, rsp);
        // A challenge: perhaps a finger is about to be added (an app's PIN
        // prompt can have one too). A plain unlock has none.
        // The properties are read each time, as the first check can be
        // earlier than init's answer. Without the drivers nobody will ask, so
        // the secret stays here.
        if (challenge != 0 && answer.isOk() &&
            (rsp->statusCode == Base::STATUS_OK || rsp->statusCode == Base::STATUS_REENROLL) &&
            get_("ro.vendor.hw.fps_id") == "fpc" && get_("vendor.doha.fp.modules") == "1") {
            const int error = tz_.offer(static_cast<uint32_t>(uid),
                                        static_cast<uint64_t>(challenge), secret.data(),
                                        secret.size());
            if (error != 0) log_(error);
        }
        return answer;
    }

  private:
    TzChild& tz_;
    GetProperty get_;
    LogError log_;
};

}  // namespace doha
