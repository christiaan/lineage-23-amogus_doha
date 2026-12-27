// SPDX-License-Identifier: Apache-2.0
/*
 * doha's sensors HAL (Forgejo #225, S4): AIDL ISensors (V3) served from
 * the ADSP's SSC over QRTR, for the mainline-kernel Android image.
 * Same shape as AOSP's hardware/interfaces/sensors/aidl/default (event
 * FMQ, wake lock FMQ and its reader thread, flush meta events), written
 * anew for the SSC: one reader thread owns every QRTR socket.
 * Design notes: docs/mainline/SENSORS.md, "HAL".
 */
#pragma once

#include <atomic>  // before fmq: AidlMQDescriptorShimBase.h uses std::atomic
#include <aidl/android/hardware/common/fmq/SynchronizedReadWrite.h>
#include <aidl/android/hardware/sensors/BnSensors.h>
#include <fmq/AidlMessageQueue.h>

#include <condition_variable>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "ssc_core.h"

namespace aidl::android::hardware::sensors::doha {

using ::aidl::android::hardware::common::fmq::MQDescriptor;
using ::aidl::android::hardware::common::fmq::SynchronizedReadWrite;
using ::android::AidlMessageQueue;
using ::android::hardware::EventFlag;

class SscSensors : public BnSensors {
  public:
    SscSensors();
    ~SscSensors() override;

    // Starts the reader thread and waits up to waitMs for the SSC to list
    // its sensors; the sensor list is fixed after that. False if no
    // sensor was found (the service still runs, with an empty list).
    bool start(int waitMs);

    ndk::ScopedAStatus activate(int32_t handle, bool enabled) override;
    ndk::ScopedAStatus batch(int32_t handle, int64_t samplingPeriodNs,
                             int64_t maxReportLatencyNs) override;
    ndk::ScopedAStatus configDirectReport(int32_t, int32_t, ISensors::RateLevel,
                                          int32_t* _aidl_return) override;
    ndk::ScopedAStatus flush(int32_t handle) override;
    ndk::ScopedAStatus getSensorsList(std::vector<SensorInfo>* _aidl_return) override;
    ndk::ScopedAStatus initialize(
            const MQDescriptor<Event, SynchronizedReadWrite>& eventQueueDescriptor,
            const MQDescriptor<int32_t, SynchronizedReadWrite>& wakeLockDescriptor,
            const std::shared_ptr<ISensorsCallback>& sensorsCallback) override;
    ndk::ScopedAStatus injectSensorData(const Event& event) override;
    ndk::ScopedAStatus registerDirectChannel(const ISensors::SharedMemInfo&,
                                             int32_t* _aidl_return) override;
    ndk::ScopedAStatus setOperationMode(ISensors::OperationMode mode) override;
    ndk::ScopedAStatus unregisterDirectChannel(int32_t) override;
    binder_status_t dump(int fd, const char** args, uint32_t numArgs) override;

  private:
    enum class Kind { ACCEL, GYRO, GYRO_UNCAL, MAG, MAG_UNCAL, LIGHT, PROX };

    // One SSC data type; one QRTR socket (= one QMI client) while on.
    struct Stream {
        std::string type;          // SSC data type, e.g. "accel"
        bool wakeup = false;       // SSC delivery WAKEUP (proximity only)
        int calFor = -1;           // gyro_cal/mag_cal: index of the stream it calibrates
        ssc::Suid suid;
        ssc::Attrs attrs;
        bool found = false;        // SUID seen in the current SSC session
        bool everFound = false;
        int fd = -1;
        bool on = false;
        float hz = 0;
        uint32_t batchUs = 0;
        ssc::AxisMap axes;
        float bias[3] = {0, 0, 0}; // calibration streams: last bias
        int calStatus = 0;
        bool hasBias = false;
        bool tsFallback = false;   // event ticks unusable: stamp on arrival
        uint64_t events = 0;
        float physRate = -1;       // 768 physical config event
        bool flushToSend = false;  // flush (msg 2) to send from the reader thread
        int64_t flushDeadlineMs = 0;
    };

    struct HalSensor {
        SensorInfo info;
        Kind kind;
        int stream;                // index into mStreams
        int calStream = -1;        // gyro_cal / mag_cal, -1 if none
        bool enabled = false;
        int64_t periodNs = 200000000;
        int64_t latencyNs = 0;
        int64_t lastTs = 0;
        int pendingFlushes = 0;    // answered after the stream's flush (129)
    };

    // reader thread
    void run();
    void openNameService();
    void onNameServicePacket();
    bool discover(bool initial);
    bool requestSync(const std::vector<uint8_t>& msg, uint32_t wantMsgId,
                     const std::function<void(const ssc::RawEvent&)>& onEvent, int ms);
    void reconcileLocked();
    void streamOff(Stream& s);
    void streamOn(int idx, float hz, uint32_t batchUs);
    void readStream(int idx);
    void handleEventLocked(int idx, const ssc::RawEvent& e, int64_t arrivalNs,
                           std::vector<Event>* out, std::vector<Event>* outWake);
    void completeFlushesLocked(int idx, std::vector<Event>* out, std::vector<Event>* outWake);
    void kick();
    bool sendTo(int fd, const std::vector<uint8_t>& msg);

    void buildSensorListLocked();
    HalSensor* findLocked(int32_t handle);

    // event delivery, as AOSP's default HAL
    void postEvents(const std::vector<Event>& events, bool wakeup);
    void readWakeLockFmq();
    void updateWakeLock(int32_t written, int32_t handled);

    std::mutex mLock;  // streams, sensors, SSC session
    std::vector<Stream> mStreams;
    std::map<int32_t, HalSensor> mSensors;
    bool mListFixed = false;
    std::condition_variable mDiscovered;
    bool mDiscoveryDone = false;

    // SSC session
    bool mSscUp = false;
    bool mNeedDiscovery = false;
    uint32_t mSscNode = 0, mSscPort = 0;
    int mNsFd = -1, mEpollFd = -1, mKickFd = -1;
    int64_t mNextDiscoveryMs = 0;
    ssc::TimeSync mTime;
    std::atomic_bool mStop{false};
    std::thread mThread;
    std::mutex mSendLock;
    unsigned mSessions = 0;

    // FMQs
    std::mutex mWriteLock;
    std::unique_ptr<AidlMessageQueue<Event, SynchronizedReadWrite>> mEventQueue;
    std::unique_ptr<AidlMessageQueue<int32_t, SynchronizedReadWrite>> mWakeLockQueue;
    EventFlag* mEventQueueFlag = nullptr;
    std::shared_ptr<ISensorsCallback> mCallback;
    std::mutex mInitLock;  // serialises initialize()'s join/restart of mWakeLockThread
    std::thread mWakeLockThread;
    std::atomic_bool mWakeLockRun{false};
    std::mutex mWakeLockLock;
    int32_t mOutstandingWake = 0;
    int64_t mWakeReleaseMs = 0;
    bool mHasWakeLock = false;
};

}  // namespace aidl::android::hardware::sensors::doha
