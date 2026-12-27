// SPDX-License-Identifier: Apache-2.0
/*
 * doha's sensors HAL (Forgejo #225, S4): see SscSensors.h and
 * docs/mainline/SENSORS.md, "HAL". Never built or run yet (desk work).
 */
#define LOG_TAG "doha-sensors-hal"

#include "SscSensors.h"

#include <android-base/properties.h>
#include <android-base/stringprintf.h>
#include <hardware_legacy/power.h>
#include <log/log.h>

#include <errno.h>
#include <linux/qrtr.h>
#include <poll.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <functional>

namespace aidl::android::hardware::sensors::doha {

using ::android::base::GetProperty;
using ::android::base::StringPrintf;
using ndk::ScopedAStatus;
using EventPayload = Event::EventPayload;
using MetaDataEventType = EventPayload::MetaData::MetaDataEventType;

namespace {

constexpr const char* kWakeLockName = "SensorsHAL_WAKEUP";  // same name as AOSP's HAL
constexpr uint32_t kTagNs = 1, kTagKick = 2, kTagStream = 100;
constexpr int kLookupMs = 1000;         // one SUID lookup / attribute request
constexpr int kRediscoverMs = 1000;     // retry period while sensors are missing
constexpr int kFlushTimeoutMs = 1000;   // flush complete even without the SSC's 129
constexpr int64_t kTsSaneNs = 1000000000LL;  // event older than this at arrival, unbatched: clock offset wrong

int64_t monoMs() {
    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000LL + ts.tv_nsec / 1000000;
}

int64_t bootNs() {
    timespec ts;
    clock_gettime(CLOCK_BOOTTIME, &ts);
    return ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

// The global counter the ADSP stamps its events with (QTimer). On arm64
// Linux lets user space read the virtual counter (the vDSO does).
// Guess, to verify on the phone (S6): CNTVOFF is 0 on doha, so the
// virtual count equals the physical QTimer count the ADSP sees; the HAL
// falls back to arrival stamps if the result is off by over a second.
uint64_t readCounter() {
#if defined(__aarch64__)
    uint64_t v;
    asm volatile("isb; mrs %0, cntvct_el0" : "=r"(v)::"memory");
    return v;
#else
    return 0;
#endif
}

uint64_t counterHz() {
#if defined(__aarch64__)
    uint64_t v;
    asm volatile("mrs %0, cntfrq_el0" : "=r"(v));
    return v ? v : 19200000;
#else
    return 19200000;
#endif
}

// counter and boottime read together: boottime around the counter read
void readClockPair(uint64_t* ticks, int64_t* boot) {
    int64_t a = bootNs();
    *ticks = readCounter();
    int64_t b = bootNs();
    *boot = a + (b - a) / 2;
}

bool isOnChange(const std::string& type, const ssc::Attrs& a) {
    if (a.streamType == ssc::kOnChange) return true;
    if (a.streamType == ssc::kStreaming) return false;
    return type != "accel" && type != "gyro" && type != "mag";
}

float maxAbsRange(const ssc::Attrs& a, float dflt) {
    if (a.hasSelRange) return std::max(std::abs(a.selRange.first), std::abs(a.selRange.second));
    float m = 0;
    for (auto& r : a.ranges) m = std::max({m, std::abs(r.first), std::abs(r.second)});
    return m > 0 ? m : dflt;
}

float resolutionOf(const ssc::Attrs& a, float dflt) {
    if (a.selResolution > 0) return a.selResolution;
    // resolutions pair up with ranges; take the one of the selected range
    if (a.hasSelRange && a.resolutions.size() == a.ranges.size())
        for (size_t i = 0; i < a.ranges.size(); i++)
            if (a.ranges[i] == a.selRange) return a.resolutions[i];
    if (!a.resolutions.empty()) return a.resolutions.back();
    return dflt;
}

}  // namespace

SscSensors::SscSensors() : mTime(counterHz()) {
    auto add = [this](const char* type, bool wakeup, int calFor) {
        Stream s;
        s.type = type;
        s.wakeup = wakeup;
        s.calFor = calFor;
        mStreams.push_back(s);
        return (int)mStreams.size() - 1;
    };
    // Stream indexes 0..4 are the physical sensors; the order is also the
    // order of the sensor handles (buildSensorListLocked).
    add("accel", false, -1);
    int gyro = add("gyro", false, -1);
    int mag = add("mag", false, -1);
    add("ambient_light", false, -1);
    add("proximity", true, -1);  // the only wake-up sensor
    add("gyro_cal", false, gyro);
    add("mag_cal", false, mag);
}

// Assumes the binder pool has stopped (process exit), as the thread joins
// below always did: no binder call may run concurrently with this.
SscSensors::~SscSensors() {
    mStop = true;
    kick();
    if (mThread.joinable()) mThread.join();
    mWakeLockRun = false;
    if (mWakeLockThread.joinable()) mWakeLockThread.join();
    {
        // the wake-lock thread is gone: don't leave a PARTIAL_WAKE_LOCK held
        std::lock_guard<std::mutex> l(mWakeLockLock);
        if (mHasWakeLock && release_wake_lock(kWakeLockName) == 0) mHasWakeLock = false;
    }
    // Both threads are joined, so nothing uses the fds any more: close
    // each once. Closing also removes it from the epoll set. The stream
    // fds belong to mStreams (nothing else closes them; streamOff and the
    // reader thread set fd to -1 when they do).
    for (auto& s : mStreams) {
        if (s.fd >= 0) close(s.fd);
        s.fd = -1;
    }
    if (mNsFd >= 0) close(mNsFd);
    mNsFd = -1;
    if (mKickFd >= 0) close(mKickFd);
    mKickFd = -1;
    if (mEpollFd >= 0) close(mEpollFd);
    mEpollFd = -1;
    std::lock_guard<std::mutex> l(mWriteLock);
    if (mEventQueueFlag) EventFlag::deleteEventFlag(&mEventQueueFlag);
}

bool SscSensors::start(int waitMs) {
    mEpollFd = epoll_create1(EPOLL_CLOEXEC);
    if (mEpollFd < 0) {
        ALOGE("epoll_create1: %s", strerror(errno));
        return false;
    }
    mKickFd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    if (mKickFd < 0) {
        ALOGE("eventfd: %s", strerror(errno));
        close(mEpollFd);
        mEpollFd = -1;
        return false;  // no reader thread: it would spin on epoll_wait EBADF
    }
    epoll_event ev = {};
    ev.events = EPOLLIN;
    ev.data.u32 = kTagKick;
    epoll_ctl(mEpollFd, EPOLL_CTL_ADD, mKickFd, &ev);
    openNameService();
    mThread = std::thread([this] { run(); });

    std::unique_lock<std::mutex> l(mLock);
    if (!mDiscovered.wait_for(l, std::chrono::milliseconds(waitMs), [this] { return mDiscoveryDone; }))
        ALOGW("SSC sensors not all listed after %d ms; serving what was found", waitMs);
    buildSensorListLocked();
    mListFixed = true;
    // From now on discovery only waits for the listed sensors' types
    // (discover(false)), so a type missing for good doesn't keep the
    // reader thread in lookups.
    mDiscoveryDone = true;
    ALOGI("%zu sensors", mSensors.size());
    return !mSensors.empty();
}

// ---- QRTR name service: SSC up / down ----

void SscSensors::openNameService() {
    sockaddr_qrtr sq = {};
    socklen_t sl = sizeof(sq);
    qrtr_ctrl_pkt pkt = {};

    mNsFd = socket(AF_QIPCRTR, SOCK_DGRAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (mNsFd < 0 || getsockname(mNsFd, (sockaddr*)&sq, &sl)) {
        ALOGE("QRTR socket: %s", strerror(errno));
        return;
    }
    // The lookup stays registered while the socket lives: the name server
    // sends NEW_SERVER for service 400 now or when it comes, and
    // DEL_SERVER when the ADSP goes down (crash, remoteproc stop).
    sq.sq_port = QRTR_PORT_CTRL;
    pkt.cmd = QRTR_TYPE_NEW_LOOKUP;
    pkt.server.service = 400;
    if (sendto(mNsFd, &pkt, sizeof(pkt), 0, (sockaddr*)&sq, sizeof(sq)) < 0)
        ALOGE("QRTR lookup: %s", strerror(errno));
    epoll_event ev = {};
    ev.events = EPOLLIN;
    ev.data.u32 = kTagNs;
    epoll_ctl(mEpollFd, EPOLL_CTL_ADD, mNsFd, &ev);
}

void SscSensors::onNameServicePacket() {
    qrtr_ctrl_pkt pkt;
    ssize_t r;
    while ((r = recv(mNsFd, &pkt, sizeof(pkt), MSG_DONTWAIT)) >= (ssize_t)sizeof(pkt)) {
        if (pkt.server.service != 400) continue;  // also skips the empty end-of-list packet
        std::lock_guard<std::mutex> l(mLock);
        if (pkt.cmd == QRTR_TYPE_NEW_SERVER) {
            ALOGI("SSC up at node %u port %u", pkt.server.node, pkt.server.port);
            mSscNode = pkt.server.node;
            mSscPort = pkt.server.port;
            mSscUp = true;
            mSessions++;
            mNeedDiscovery = true;
            mNextDiscoveryMs = 0;
        } else if (pkt.cmd == QRTR_TYPE_DEL_SERVER) {
            ALOGW("SSC gone (ADSP restart?): closing streams, waiting for it to come back");
            mSscUp = false;
            for (auto& s : mStreams) {
                if (s.fd >= 0) {
                    epoll_ctl(mEpollFd, EPOLL_CTL_DEL, s.fd, nullptr);
                    close(s.fd);  // its QMI client is gone with the ADSP anyway
                    s.fd = -1;
                }
                s.on = false;
                s.found = false;
            }
        }
    }
}

// ---- discovery: SUIDs and attributes ----

bool SscSensors::sendTo(int fd, const std::vector<uint8_t>& msg) {
    sockaddr_qrtr sq = {};
    sq.sq_family = AF_QIPCRTR;
    {
        std::lock_guard<std::mutex> l(mLock);
        sq.sq_node = mSscNode;
        sq.sq_port = mSscPort;
    }
    if (msg.empty()) return false;
    if (sendto(fd, msg.data(), msg.size(), 0, (sockaddr*)&sq, sizeof(sq)) < 0) {
        ALOGE("send to SSC: %s", strerror(errno));
        return false;
    }
    return true;
}

// One request on a temporary socket (a QMI client of its own); calls
// onEvent for each event until one with wantMsgId came or ms passed.
bool SscSensors::requestSync(const std::vector<uint8_t>& msg, uint32_t wantMsgId,
                             const std::function<void(const ssc::RawEvent&)>& onEvent, int ms) {
    int fd = socket(AF_QIPCRTR, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    bool got = false;
    if (fd < 0) return false;
    if (sendTo(fd, msg)) {
        int64_t end = monoMs() + ms;
        while (!got && !mStop) {
            pollfd p = {fd, POLLIN, 0};
            int64_t left = end - monoMs();
            if (left <= 0 || poll(&p, 1, (int)left) <= 0) break;
            ssc::QmiMessage m;
            while (ssc::receiveQmi(fd, &m)) {
                for (auto& pl : m.payloads) {
                    ssc::Suid src;
                    std::vector<ssc::RawEvent> evs;
                    ssc::parseIndication(pl.data(), pl.size(), &src, &evs);
                    for (auto& e : evs) {
                        onEvent(e);
                        got |= e.msgId == wantMsgId;
                    }
                }
            }
        }
    }
    close(fd);
    return got;
}

// Runs in the reader thread without mLock while it waits on the SSC.
bool SscSensors::discover(bool initial) {
    std::vector<std::pair<bool, ssc::Suid>> suids(mStreams.size());
    std::vector<ssc::Attrs> attrs(mStreams.size());
    std::vector<std::string> types;
    {
        std::lock_guard<std::mutex> l(mLock);
        for (auto& s : mStreams) types.push_back(s.type);
    }
    for (size_t i = 0; i < types.size() && !mStop; i++) {
        std::vector<ssc::Suid> found;
        requestSync(ssc::buildSuidLookup(types[i], true), ssc::kMsgSuidEvent,
                    [&](const ssc::RawEvent& e) {
                        std::string dt;
                        if (e.msgId == ssc::kMsgSuidEvent)
                            ssc::parseSuidEvent(e.payload, e.len, &dt, &found);
                    },
                    kLookupMs);
        if (found.empty()) continue;
        // doha has one SUID per type (SENSORS.md); default_only asks for the default one
        suids[i] = {true, found[0]};
        requestSync(ssc::buildAttrReq(found[0]), ssc::kMsgAttrEvent,
                    [&](const ssc::RawEvent& e) {
                        if (e.msgId == ssc::kMsgAttrEvent)
                            ssc::parseAttrs(e.payload, e.len, &attrs[i]);
                    },
                    kLookupMs);
    }

    std::lock_guard<std::mutex> l(mLock);
    if (!mSscUp) return false;  // went down meanwhile; NEW_SERVER starts again
    bool allPhysical = true, allKnown = true;
    for (size_t i = 0; i < mStreams.size(); i++) {
        Stream& s = mStreams[i];
        if (suids[i].first) {
            if (s.everFound && !(s.suid == suids[i].second))
                ALOGI("%s: new SUID after SSC restart", s.type.c_str());
            s.suid = suids[i].second;
            s.attrs = attrs[i];
            s.found = s.everFound = true;
            ALOGI("%s: suid %016llx%016llx %s (%s) stream_type %d", s.type.c_str(),
                  (unsigned long long)s.suid.hi, (unsigned long long)s.suid.lo,
                  s.attrs.name.c_str(), s.attrs.vendor.c_str(), s.attrs.streamType);
        } else {
            if (s.calFor < 0) allPhysical = false;
            if (s.everFound) allKnown = false;
        }
    }
    // First time: done when the five physical types are there (the
    // calibration ones are optional). After a restart: when everything
    // seen before is back; while hexagonrpcd re-attaches the SSC lists
    // only its framework sensors for some seconds.
    bool done = initial ? allPhysical : allKnown;
    if (mListFixed && !initial) {
        done = true;
        for (auto& [h, hs] : mSensors)
            if (!mStreams[hs.stream].found) done = false;
    }
    if (done) {
        mNeedDiscovery = false;
        if (!mDiscoveryDone) {
            mDiscoveryDone = true;
            mDiscovered.notify_all();
        }
        reconcileLocked();
    } else {
        mNextDiscoveryMs = monoMs() + kRediscoverMs;
    }
    return done;
}

// ---- the reader thread ----

void SscSensors::kick() {
    uint64_t one = 1;
    if (mKickFd >= 0) (void)!write(mKickFd, &one, sizeof(one));
}

void SscSensors::run() {
    while (!mStop) {
        int timeout = -1;
        {
            std::lock_guard<std::mutex> l(mLock);
            int64_t now = monoMs();
            if (mSscUp && mNeedDiscovery)
                timeout = (int)std::max<int64_t>(0, mNextDiscoveryMs - now);
            for (auto& [h, hs] : mSensors)
                if (hs.pendingFlushes) timeout = timeout < 0 ? kFlushTimeoutMs / 2
                                                             : std::min(timeout, kFlushTimeoutMs / 2);
        }
        epoll_event evs[16];
        int n = epoll_wait(mEpollFd, evs, 16, timeout);
        for (int i = 0; i < n; i++) {
            uint32_t tag = evs[i].data.u32;
            if (tag == kTagNs) {
                onNameServicePacket();
            } else if (tag == kTagKick) {
                uint64_t v;
                (void)!read(mKickFd, &v, sizeof(v));
                std::lock_guard<std::mutex> l(mLock);
                reconcileLocked();
            } else if (tag >= kTagStream) {
                int idx = tag - kTagStream;
                if (evs[i].events & EPOLLIN) readStream(idx);
                if (evs[i].events & (EPOLLERR | EPOLLHUP)) {
                    std::lock_guard<std::mutex> l(mLock);
                    ALOGW("%s: socket error, stream off until the next request",
                          mStreams[idx].type.c_str());
                    streamOff(mStreams[idx]);
                }
            }
        }
        bool disc;
        {
            std::lock_guard<std::mutex> l(mLock);
            disc = mSscUp && mNeedDiscovery && monoMs() >= mNextDiscoveryMs;
        }
        if (disc) discover(!mDiscoveryDone);

        // flushes the SSC did not answer
        std::vector<Event> out, outWake;
        {
            std::lock_guard<std::mutex> l(mLock);
            int64_t now = monoMs();
            for (size_t i = 0; i < mStreams.size(); i++)
                if (mStreams[i].flushDeadlineMs && now >= mStreams[i].flushDeadlineMs) {
                    ALOGW("%s: no flush event from the SSC, completing anyway",
                          mStreams[i].type.c_str());
                    completeFlushesLocked(i, &out, &outWake);
                }
        }
        if (!out.empty()) postEvents(out, false);
        if (!outWake.empty()) postEvents(outWake, true);
    }
}

// Brings each stream to what its enabled sensors need.
void SscSensors::reconcileLocked() {
    struct Want {
        bool on = false;
        float hz = 0;
        uint32_t batchUs = UINT32_MAX;
    };
    std::vector<Want> want(mStreams.size());
    for (auto& [h, hs] : mSensors) {
        if (!hs.enabled) continue;
        const Stream& s = mStreams[hs.stream];
        ssc::RateRequest r = ssc::mapRate(hs.periodNs, hs.latencyNs, s.attrs.rates,
                                          hs.info.minDelayUs, hs.info.maxDelayUs,
                                          hs.info.fifoMaxEventCount > 0);
        Want& w = want[hs.stream];
        w.on = true;
        w.hz = std::max(w.hz, r.hz);
        w.batchUs = std::min(w.batchUs, r.batchUs);
        if (hs.calStream >= 0) want[hs.calStream].on = true;
    }
    for (size_t i = 0; i < mStreams.size(); i++) {
        Stream& s = mStreams[i];
        Want& w = want[i];
        if (w.batchUs == UINT32_MAX) w.batchUs = 0;
        bool oc = s.calFor >= 0 || isOnChange(s.type, s.attrs);
        if (oc) w.hz = 0;
        if (!mSscUp || !s.found) continue;
        if (w.on && (!s.on || w.hz != s.hz || w.batchUs != s.batchUs))
            streamOn(i, w.hz, w.batchUs);
        else if (!w.on && s.on)
            streamOff(s);
        if (s.on && s.flushToSend) {
            s.flushToSend = false;
            std::vector<uint8_t> m = ssc::buildFlush(s.suid, s.wakeup);
            sockaddr_qrtr sq = {};
            sq.sq_family = AF_QIPCRTR;
            sq.sq_node = mSscNode;
            sq.sq_port = mSscPort;
            std::lock_guard<std::mutex> sl(mSendLock);
            if (sendto(s.fd, m.data(), m.size(), 0, (sockaddr*)&sq, sizeof(sq)) < 0)
                s.flushDeadlineMs = monoMs();  // complete at once
        }
    }
}

void SscSensors::streamOff(Stream& s) {
    if (s.fd >= 0) {
        // msg 10 then close; either alone ends the stream (S2: 10 is answered)
        std::vector<uint8_t> m = ssc::buildDisable(s.suid);
        sockaddr_qrtr sq = {};
        sq.sq_family = AF_QIPCRTR;
        sq.sq_node = mSscNode;
        sq.sq_port = mSscPort;
        {
            std::lock_guard<std::mutex> sl(mSendLock);
            sendto(s.fd, m.data(), m.size(), 0, (sockaddr*)&sq, sizeof(sq));
        }
        epoll_ctl(mEpollFd, EPOLL_CTL_DEL, s.fd, nullptr);
        close(s.fd);
        s.fd = -1;
    }
    s.on = false;
    s.hz = 0;
    s.batchUs = 0;
}

// (Re)starts a stream on a fresh socket: a rate change is a new QMI
// client rather than a second request on the old one, whose replace
// semantics on this ADSP are unverified. Costs a gap of a few samples.
void SscSensors::streamOn(int idx, float hz, uint32_t batchUs) {
    Stream& s = mStreams[idx];
    streamOff(s);
    // Axis remap for S6/S7: identity unless vendor.doha.sensors.axes.<type>
    // says otherwise (e.g. "-y,+x,+z"); read at each enable, so
    // `setprop` plus toggling the sensor tries a mapping without a rebuild.
    std::string spec = GetProperty("vendor.doha.sensors.axes." + s.type, "");
    ssc::AxisMap m;
    if (!spec.empty() && !m.parse(spec)) ALOGW("%s: bad axes '%s'", s.type.c_str(), spec.c_str());
    s.axes = m;
    s.tsFallback = GetProperty("vendor.doha.sensors.timestamps", "") == "arrival";

    s.fd = socket(AF_QIPCRTR, SOCK_DGRAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (s.fd < 0) {
        ALOGE("%s: socket: %s", s.type.c_str(), strerror(errno));
        return;
    }
    epoll_event ev = {};
    // EPOLLWAKEUP: the kernel holds a wakeup source from the moment a
    // proximity event is queued until the next epoll_wait, so the AP
    // can't suspend between the ADSP's wakeup and our wake lock
    // (needs CAP_BLOCK_SUSPEND; the rc grants it).
    ev.events = EPOLLIN | (s.wakeup ? EPOLLWAKEUP : 0);
    ev.data.u32 = kTagStream + idx;
    epoll_ctl(mEpollFd, EPOLL_CTL_ADD, s.fd, &ev);

    bool oc = s.calFor >= 0 || isOnChange(s.type, s.attrs);
    std::vector<uint8_t> msg = oc ? ssc::buildEnableOnChange(s.suid, batchUs, s.wakeup)
                                  : ssc::buildEnableRate(s.suid, hz, batchUs, s.wakeup);
    sockaddr_qrtr sq = {};
    sq.sq_family = AF_QIPCRTR;
    sq.sq_node = mSscNode;
    sq.sq_port = mSscPort;
    int r;
    {
        std::lock_guard<std::mutex> sl(mSendLock);
        r = sendto(s.fd, msg.data(), msg.size(), 0, (sockaddr*)&sq, sizeof(sq));
    }
    if (r < 0) {
        ALOGE("%s: enable: %s", s.type.c_str(), strerror(errno));
        epoll_ctl(mEpollFd, EPOLL_CTL_DEL, s.fd, nullptr);
        close(s.fd);
        s.fd = -1;
        return;
    }
    s.on = true;
    s.hz = hz;
    s.batchUs = batchUs;
    ALOGI("%s: on, %s %.1f Hz, batch %u us, %s", s.type.c_str(), oc ? "on-change" : "rate", hz,
          batchUs, s.wakeup ? "wakeup" : "no-wakeup");
}

void SscSensors::readStream(int idx) {
    int fd;
    {
        std::lock_guard<std::mutex> l(mLock);
        fd = mStreams[idx].fd;
    }
    if (fd < 0) return;
    ssc::QmiMessage m;
    for (int k = 0; k < 64 && ssc::receiveQmi(fd, &m); k++) {
        if (m.type == 2) {  // response to enable/disable/flush
            if (m.result != 0 || (m.snsResult > 0))
                ALOGW("%s: SSC refused a request: qmi %d sns %d", mStreams[idx].type.c_str(),
                      m.result, m.snsResult);
            continue;
        }
        if (m.payloads.empty()) continue;
        uint64_t ticks;
        int64_t arrival;
        readClockPair(&ticks, &arrival);
        std::vector<Event> out, outWake;
        {
            std::lock_guard<std::mutex> l(mLock);
            mTime.update(ticks, arrival);
            for (auto& pl : m.payloads) {
                ssc::Suid src;
                std::vector<ssc::RawEvent> evs;
                ssc::parseIndication(pl.data(), pl.size(), &src, &evs);
                for (auto& e : evs) handleEventLocked(idx, e, arrival, &out, &outWake);
            }
        }
        if (!out.empty()) postEvents(out, false);
        if (!outWake.empty()) postEvents(outWake, true);
    }
}

void SscSensors::handleEventLocked(int idx, const ssc::RawEvent& e, int64_t arrival,
                                   std::vector<Event>* out, std::vector<Event>* outWake) {
    Stream& s = mStreams[idx];
    switch (e.msgId) {
        case ssc::kMsgCalEvent: {
            // gyro_cal / mag_cal: runtime bias (uT / rad/s). The physical
            // sensors' own 1022 is the factory calibration, which the
            // SSC already applies to their samples (S2: bias 0).
            ssc::CalSample c;
            if (s.calFor >= 0 && ssc::decodeCalEvent(e.payload, e.len, &c)) {
                mStreams[s.calFor].axes.apply(c.bias, s.bias);
                s.calStatus = c.status;
                s.hasBias = true;
            }
            return;
        }
        case ssc::kMsgPhysConfig:  // 768 from a physical sensor: the real ODR
            if (s.calFor < 0) s.physRate = ssc::decodePhysConfigRate(e.payload, e.len);
            return;
        case ssc::kMsgFlushEvent:
            completeFlushesLocked(idx, out, outWake);
            return;
        case ssc::kMsgErrorEvent:
            ALOGW("%s: SSC error event", s.type.c_str());
            return;
        case ssc::kMsgSensorEvent:
        case ssc::kMsgProxEvent:
        case ssc::kMsgProxRecurrent:
            break;
        default:
            return;
    }
    if (s.calFor >= 0) return;
    bool prox = s.type == "proximity";
    if (!prox && e.msgId != ssc::kMsgSensorEvent) return;

    ssc::Sample smp;
    ssc::ProxSample px;
    if (prox && e.msgId != ssc::kMsgSensorEvent) {
        if (!ssc::decodeProxEvent(e.payload, e.len, &px)) return;
    } else {
        if (!ssc::decodeSensorEvent(e.payload, e.len, &smp)) return;
        if (prox) {  // older SSC form: data[0] near (1) / far (0)
            px.near = smp.data[0] != 0;
            px.status = smp.status;
        }
    }
    s.events++;

    // timestamp
    int64_t ts = arrival;
    if (!s.tsFallback && mTime.valid() && e.ticks) {
        int64_t t = ssc::ticksToNs(e.ticks, mTime.hz()) + mTime.offsetNs();
        if (s.batchUs == 0 && (arrival - t > kTsSaneNs || t - arrival > kTsSaneNs)) {
            ALOGW("%s: event time %lld ns off arrival; stamping on arrival from now on",
                  s.type.c_str(), (long long)(t - arrival));
            s.tsFallback = true;
        } else {
            ts = mTime.toBoottime(e.ticks);
        }
    }

    float v[3] = {0, 0, 0};
    if (!prox && smp.n >= 3) s.axes.apply(smp.data, v);
    for (auto& [h, hs] : mSensors) {
        if (hs.stream != idx || !hs.enabled) continue;
        Event ev;
        ev.sensorHandle = h;
        ev.sensorType = hs.info.type;
        ev.timestamp = ts <= hs.lastTs ? hs.lastTs + 1 : ts;  // strictly increasing per sensor
        hs.lastTs = ev.timestamp;
        const Stream* cal = hs.calStream >= 0 ? &mStreams[hs.calStream] : nullptr;
        float b[3] = {0, 0, 0};
        if (cal && cal->hasBias) memcpy(b, cal->bias, sizeof(b));
        switch (hs.kind) {
            case Kind::ACCEL:
            case Kind::GYRO:
            case Kind::MAG: {
                if (smp.n < 3) continue;
                EventPayload::Vec3 x;
                x.x = v[0] - b[0];
                x.y = v[1] - b[1];
                x.z = v[2] - b[2];
                int st = smp.status;
                // mag: the hard-iron offset is the phone's own (S2: |B| ~447 uT
                // flat on a desk); without a mag_cal bias it is unreliable
                if (hs.kind == Kind::MAG && cal) st = cal->hasBias ? cal->calStatus : 0;
                x.status = static_cast<SensorStatus>(std::clamp(st, 0, 3));
                ev.payload.set<EventPayload::Tag::vec3>(x);
                break;
            }
            case Kind::GYRO_UNCAL:
            case Kind::MAG_UNCAL: {
                if (smp.n < 3) continue;
                EventPayload::Uncal u;
                u.x = v[0];
                u.y = v[1];
                u.z = v[2];
                u.xBias = b[0];
                u.yBias = b[1];
                u.zBias = b[2];
                ev.payload.set<EventPayload::Tag::uncal>(u);
                break;
            }
            case Kind::LIGHT:
                if (smp.n < 1) continue;
                ev.payload.set<EventPayload::Tag::scalar>(std::max(0.f, smp.data[0]));
                break;
            case Kind::PROX:
                // near/far only: near = 0 cm, far = maxRange (Android's binary proximity)
                ev.payload.set<EventPayload::Tag::scalar>(px.near ? 0.f : hs.info.maxRange);
                break;
        }
        (hs.info.flags & SensorInfo::SENSOR_FLAG_BITS_WAKE_UP ? outWake : out)->push_back(ev);
    }
}

void SscSensors::completeFlushesLocked(int idx, std::vector<Event>* out,
                                       std::vector<Event>* outWake) {
    mStreams[idx].flushDeadlineMs = 0;
    for (auto& [h, hs] : mSensors) {
        if (hs.stream != idx) continue;
        for (; hs.pendingFlushes > 0; hs.pendingFlushes--) {
            Event ev;
            ev.sensorHandle = h;
            ev.sensorType = SensorType::META_DATA;
            ev.timestamp = 0;
            EventPayload::MetaData meta;
            meta.what = MetaDataEventType::META_DATA_FLUSH_COMPLETE;
            ev.payload.set<EventPayload::Tag::meta>(meta);
            (hs.info.flags & SensorInfo::SENSOR_FLAG_BITS_WAKE_UP ? outWake : out)->push_back(ev);
        }
    }
}

// ---- sensor list ----

void SscSensors::buildSensorListLocked() {
    struct Def {
        int stream;
        Kind kind;
        SensorType type;
        const char* what;
        int cal;            // calibration stream or -1
        float range, res;   // defaults if the SSC has no attribute
        float mA;
    };
    // handles: 1 accel, 2 gyro, 3 gyro uncal, 4 mag, 5 mag uncal, 6 light, 7 proximity
    const Def defs[] = {
            {0, Kind::ACCEL, SensorType::ACCELEROMETER, "Accelerometer", -1, 156.9f, 0.0048f, 0.17f},
            {1, Kind::GYRO, SensorType::GYROSCOPE, "Gyroscope", 5, 34.9f, 0.0011f, 0.55f},
            {1, Kind::GYRO_UNCAL, SensorType::GYROSCOPE_UNCALIBRATED, "Gyroscope Uncalibrated", 5,
             34.9f, 0.0011f, 0.55f},
            {2, Kind::MAG, SensorType::MAGNETIC_FIELD, "Magnetometer", 6, 3000.f, 0.0625f, 0.4f},
            {2, Kind::MAG_UNCAL, SensorType::MAGNETIC_FIELD_UNCALIBRATED,
             "Magnetometer Uncalibrated", 6, 3000.f, 0.0625f, 0.4f},
            {3, Kind::LIGHT, SensorType::LIGHT, "Ambient Light", -1, 10000.f, 0.01f, 0.1f},
            {4, Kind::PROX, SensorType::PROXIMITY, "Proximity", -1, 5.f, 5.f, 0.11f},
    };
    mSensors.clear();
    int32_t handle = 0;
    for (const Def& d : defs) {
        handle++;
        const Stream& s = mStreams[d.stream];
        if (!s.everFound) continue;
        const ssc::Attrs& a = s.attrs;
        bool oc = isOnChange(s.type, a);
        HalSensor hs;
        hs.kind = d.kind;
        hs.stream = d.stream;
        hs.calStream = d.cal >= 0 && mStreams[d.cal].everFound ? d.cal : -1;
        SensorInfo& i = hs.info;
        i.sensorHandle = handle;
        i.name = (a.name.empty() ? s.type : a.name) + " " + d.what;
        i.vendor = a.vendor.empty() ? "Qualcomm SSC" : a.vendor;
        i.version = a.version > 0 ? (int32_t)std::min<int64_t>(a.version, INT32_MAX) : 1;
        i.type = d.type;
        i.typeAsString = "";
        // SSC units are Android's (sns_accel.proto etc.: m/s^2, rad/s, uT,
        // lux, cm), ranges as (min, max); verify against dumpsys in S6.
        i.maxRange = maxAbsRange(a, d.range);
        i.resolution = d.kind == Kind::PROX ? i.maxRange : resolutionOf(a, d.res);
        int64_t ua = 0;
        for (int64_t c : a.activeCurrentUa) ua = std::max(ua, c);
        i.power = ua > 0 ? ua / 1000.f : d.mA;
        float maxHz = 0, minHz = 0;
        for (float r : a.rates) {
            maxHz = std::max(maxHz, r);
            if (r > 0) minHz = minHz == 0 ? r : std::min(minHz, r);
        }
        if (oc) {
            i.minDelayUs = 0;
            i.maxDelayUs = 0;
        } else {
            // the framework caps apps without HIGH_SAMPLING_RATE at 200 Hz itself
            // clamp in float first: a tiny DSP rate makes 1e6/x exceed int32
            // (undefined behaviour in the cast)
            auto periodUs = [](float hz) { return (int32_t)std::clamp(1e6f / hz, 0.f, 1e6f); };
            i.minDelayUs = maxHz > 0 ? periodUs(maxHz) : 2500;
            i.maxDelayUs = minHz > 0 ? std::min<int32_t>(1000000, periodUs(minHz)) : 1000000;
        }
        // Batching: the SSC buffers for no-wakeup clients while the AP
        // sleeps; advertise the hardware FIFO (attr 8) if it has one.
        i.fifoReservedEventCount = 0;
        i.fifoMaxEventCount = oc ? 0 : (int32_t)std::min<int64_t>(a.fifoSize, 10000);
        i.requiredPermission = "";
        i.flags = oc ? int32_t(SensorInfo::SENSOR_FLAG_BITS_ON_CHANGE_MODE)
                     : int32_t(SensorInfo::SENSOR_FLAG_BITS_CONTINUOUS_MODE);
        if (s.wakeup) i.flags |= SensorInfo::SENSOR_FLAG_BITS_WAKE_UP;
        mSensors[handle] = hs;
        ALOGI("handle %d: %s, range %g, resolution %g, delay %d..%d us, fifo %d", handle,
              i.name.c_str(), i.maxRange, i.resolution, i.minDelayUs, i.maxDelayUs,
              i.fifoMaxEventCount);
    }
}

SscSensors::HalSensor* SscSensors::findLocked(int32_t handle) {
    auto it = mSensors.find(handle);
    return it == mSensors.end() ? nullptr : &it->second;
}

// ---- ISensors ----

ScopedAStatus SscSensors::getSensorsList(std::vector<SensorInfo>* ret) {
    std::lock_guard<std::mutex> l(mLock);
    ret->clear();
    for (auto& [h, hs] : mSensors) ret->push_back(hs.info);
    return ScopedAStatus::ok();
}

ScopedAStatus SscSensors::activate(int32_t handle, bool enabled) {
    {
        std::lock_guard<std::mutex> l(mLock);
        HalSensor* hs = findLocked(handle);
        if (!hs) return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        if (hs->enabled == enabled) return ScopedAStatus::ok();
        hs->enabled = enabled;
        if (!enabled) hs->pendingFlushes = 0;
    }
    kick();
    return ScopedAStatus::ok();
}

ScopedAStatus SscSensors::batch(int32_t handle, int64_t periodNs, int64_t latencyNs) {
    if (periodNs < 0 || latencyNs < 0)
        return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
    {
        std::lock_guard<std::mutex> l(mLock);
        HalSensor* hs = findLocked(handle);
        if (!hs) return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        hs->periodNs = periodNs;
        hs->latencyNs = latencyNs;
    }
    kick();
    return ScopedAStatus::ok();
}

ScopedAStatus SscSensors::flush(int32_t handle) {
    std::vector<Event> out, outWake;
    {
        std::lock_guard<std::mutex> l(mLock);
        HalSensor* hs = findLocked(handle);
        if (!hs) return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        if (!hs->enabled)
            return ScopedAStatus::fromServiceSpecificError(ISensors::ERROR_BAD_VALUE);
        Stream& s = mStreams[hs->stream];
        hs->pendingFlushes++;
        if (!s.on || s.batchUs == 0) {
            // nothing buffered in the SSC: complete now (as AOSP's HAL does)
            completeFlushesLocked(hs->stream, &out, &outWake);
        } else {
            s.flushToSend = true;
            if (!s.flushDeadlineMs) s.flushDeadlineMs = monoMs() + kFlushTimeoutMs;
        }
    }
    if (!out.empty()) postEvents(out, false);
    if (!outWake.empty()) postEvents(outWake, true);
    kick();
    return ScopedAStatus::ok();
}

ScopedAStatus SscSensors::initialize(
        const MQDescriptor<Event, SynchronizedReadWrite>& eventQueueDescriptor,
        const MQDescriptor<int32_t, SynchronizedReadWrite>& wakeLockDescriptor,
        const std::shared_ptr<ISensorsCallback>& sensorsCallback) {
    ALOGI("initialize");
    ScopedAStatus result = ScopedAStatus::ok();
    {
        // a new framework connection (sensorservice restart): all off
        std::lock_guard<std::mutex> l(mLock);
        for (auto& [h, hs] : mSensors) {
            hs.enabled = false;
            hs.pendingFlushes = 0;
        }
    }
    kick();
    // Lock order: mInitLock is outermost and held to the end; inside it
    // mLock and mWriteLock are only taken one at a time, never nested, and
    // the wake-lock thread never takes mInitLock, so the join can't deadlock.
    std::lock_guard<std::mutex> initGuard(mInitLock);
    if (mWakeLockRun) {
        mWakeLockRun = false;
        if (mWakeLockThread.joinable()) mWakeLockThread.join();
    }
    {
        std::lock_guard<std::mutex> l(mWriteLock);
        mCallback = sensorsCallback;
        mEventQueue = std::make_unique<AidlMessageQueue<Event, SynchronizedReadWrite>>(
                eventQueueDescriptor, true /* resetPointers */);
        if (mEventQueueFlag) EventFlag::deleteEventFlag(&mEventQueueFlag);
        if (!mEventQueue->isValid() ||
            EventFlag::createEventFlag(mEventQueue->getEventFlagWord(), &mEventQueueFlag) !=
                    ::android::OK)
            result = ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        mWakeLockQueue = std::make_unique<AidlMessageQueue<int32_t, SynchronizedReadWrite>>(
                wakeLockDescriptor, true /* resetPointers */);
        if (!mCallback || !mEventQueue->isValid() || !mWakeLockQueue->isValid() ||
            !mEventQueueFlag)
            result = ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
    }
    // no reader thread on a bad queue: readBlocking would return at once
    if (!result.isOk()) return result;
    mWakeLockRun = true;
    mWakeLockThread = std::thread([this] { readWakeLockFmq(); });
    return result;
}

ScopedAStatus SscSensors::configDirectReport(int32_t, int32_t, ISensors::RateLevel,
                                             int32_t* ret) {
    *ret = EX_UNSUPPORTED_OPERATION;
    return ScopedAStatus::fromExceptionCode(EX_UNSUPPORTED_OPERATION);
}

ScopedAStatus SscSensors::registerDirectChannel(const ISensors::SharedMemInfo&, int32_t* ret) {
    *ret = EX_UNSUPPORTED_OPERATION;
    return ScopedAStatus::fromExceptionCode(EX_UNSUPPORTED_OPERATION);
}

ScopedAStatus SscSensors::unregisterDirectChannel(int32_t) {
    return ScopedAStatus::fromExceptionCode(EX_UNSUPPORTED_OPERATION);
}

ScopedAStatus SscSensors::injectSensorData(const Event& event) {
    // ADDITIONAL_INFO in NORMAL mode is information for the HAL: accepted, unused
    if (event.sensorType == SensorType::ADDITIONAL_INFO) return ScopedAStatus::ok();
    return ScopedAStatus::fromExceptionCode(EX_UNSUPPORTED_OPERATION);
}

ScopedAStatus SscSensors::setOperationMode(ISensors::OperationMode mode) {
    if (mode == ISensors::OperationMode::NORMAL) return ScopedAStatus::ok();
    return ScopedAStatus::fromExceptionCode(EX_UNSUPPORTED_OPERATION);  // no injection
}

// `dumpsys android.hardware.sensors.ISensors/default`: state for S6.
binder_status_t SscSensors::dump(int fd, const char**, uint32_t) {
    std::string s;
    {
        std::lock_guard<std::mutex> l(mLock);
        s += StringPrintf("SSC %s node %u port %u, session %u, counter %llu Hz, offset %lld ns\n",
                          mSscUp ? "up" : "down", mSscNode, mSscPort, mSessions,
                          (unsigned long long)mTime.hz(), (long long)mTime.offsetNs());
        for (auto& st : mStreams)
            s += StringPrintf("stream %-14s found %d on %d fd %d hz %.1f phys %.1f batch %u us "
                              "events %llu ts %s bias %d (%g,%g,%g) status %d\n",
                              st.type.c_str(), st.found, st.on, st.fd, st.hz, st.physRate,
                              st.batchUs, (unsigned long long)st.events,
                              st.tsFallback ? "arrival" : "ticks", st.hasBias, st.bias[0],
                              st.bias[1], st.bias[2], st.calStatus);
        for (auto& [h, hs] : mSensors)
            s += StringPrintf("sensor %d %-32s enabled %d period %lld ns latency %lld ns last %lld\n",
                              h, hs.info.name.c_str(), hs.enabled, (long long)hs.periodNs,
                              (long long)hs.latencyNs, (long long)hs.lastTs);
    }
    (void)!write(fd, s.data(), s.size());
    return STATUS_OK;
}

// ---- event delivery and the wake lock (AOSP's scheme) ----

void SscSensors::postEvents(const std::vector<Event>& events, bool wakeup) {
    std::lock_guard<std::mutex> l(mWriteLock);
    if (!mEventQueue || events.empty()) return;
    if (!mEventQueue->write(events.data(), events.size())) {
        ALOGW("event queue full, %zu events dropped", events.size());
        return;
    }
    if (!mEventQueueFlag) return;  // can't wake the reader: don't hold a wake lock either
    mEventQueueFlag->wake(static_cast<uint32_t>(BnSensors::EVENT_QUEUE_FLAG_BITS_READ_AND_PROCESS));
    if (wakeup) updateWakeLock(events.size(), 0);
}

void SscSensors::readWakeLockFmq() {
    while (mWakeLockRun) {
        int32_t handled = 0;
        mWakeLockQueue->readBlocking(&handled, 1, 0,
                                     static_cast<uint32_t>(WAKE_LOCK_QUEUE_FLAG_BITS_DATA_WRITTEN),
                                     500 * 1000 * 1000LL);
        updateWakeLock(0, handled);
    }
}

void SscSensors::updateWakeLock(int32_t written, int32_t handled) {
    std::lock_guard<std::mutex> l(mWakeLockLock);
    mOutstandingWake = std::max(0, mOutstandingWake + written - handled);
    if (written > 0) mWakeReleaseMs = monoMs() + WAKE_LOCK_TIMEOUT_SECONDS * 1000LL;
    if (!mHasWakeLock && mOutstandingWake > 0 &&
        acquire_wake_lock(PARTIAL_WAKE_LOCK, kWakeLockName) == 0) {
        mHasWakeLock = true;
    } else if (mHasWakeLock) {
        if (monoMs() > mWakeReleaseMs) mOutstandingWake = 0;  // framework never acknowledged
        if (mOutstandingWake == 0 && release_wake_lock(kWakeLockName) == 0) mHasWakeLock = false;
    }
}

}  // namespace aidl::android::hardware::sensors::doha
