// SPDX-License-Identifier: Apache-2.0
/*
 * Host test of ssc_core (Forgejo #225, S4): no Android, no phone.
 *   g++ -std=c++17 -Wall -I<this dir> -I<mainline/sensors> \
 *       ssc_core.cpp ssc_core_test.cpp -o ssc_core_test && ./ssc_core_test
 * Not built by Soong (build.sh copies it along; Android.bp ignores it).
 */
#include "ssc_core.h"
#include "ssc-common.h"  // the raw header functions: qmi_receive, build_msg_full, ssc_parse_uint

#include <math.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include <string>
#include <vector>

using namespace ssc;

static int fails, checks;
#define CHECK(c)                                                         \
    do {                                                                 \
        checks++;                                                        \
        if (!(c)) {                                                      \
            fails++;                                                     \
            fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #c); \
        }                                                                \
    } while (0)
#define NEAR(a, b, e) CHECK(fabs((double)(a) - (double)(b)) <= (e))

static std::string hex(const std::vector<uint8_t>& v) {
    std::string s;
    char b[3];
    for (uint8_t c : v) {
        snprintf(b, sizeof(b), "%02x", c);
        s += b;
    }
    return s;
}

// minimal protobuf writer for test inputs
struct W {
    std::vector<uint8_t> b;
    void varint(uint64_t v) {
        do {
            b.push_back((v & 0x7f) | (v > 0x7f ? 0x80 : 0));
            v >>= 7;
        } while (v);
    }
    W& tag(unsigned f, unsigned wt) { varint(f << 3 | wt); return *this; }
    W& u(unsigned f, uint64_t v) { tag(f, 0); varint(v); return *this; }
    W& fx32(unsigned f, uint32_t v) { tag(f, 5); for (int i = 0; i < 4; i++) b.push_back(v >> 8 * i); return *this; }
    W& fx64(unsigned f, uint64_t v) { tag(f, 1); for (int i = 0; i < 8; i++) b.push_back(v >> 8 * i); return *this; }
    W& flt(unsigned f, float x) { uint32_t u; memcpy(&u, &x, 4); return fx32(f, u); }
    W& bytes(unsigned f, const std::vector<uint8_t>& d) { tag(f, 2); varint(d.size()); b.insert(b.end(), d.begin(), d.end()); return *this; }
    W& str(unsigned f, const char* s) { return bytes(f, std::vector<uint8_t>(s, s + strlen(s))); }
};

static std::vector<uint8_t> suidMsg(Suid s) { W w; w.fx64(1, s.lo).fx64(2, s.hi); return w.b; }
static std::vector<uint8_t> event(uint32_t id, uint64_t ticks, const std::vector<uint8_t>& pl) {
    W w; w.fx32(1, id).fx64(2, ticks).bytes(3, pl); return w.b;
}

static void testRequests() {
    // S1 spec section 4: accel at 50 Hz, no batching, wakeup, txn 1 (first message built)
    Suid s{0x0123456789abcdefULL, 0xfedcba9876543210ULL};
    auto m = buildEnableRate(s, 50.f, 0, true);
    CHECK(hex(m) == "00010020003100012a0028000a1209efcdab8967452301111032547698badcfe15010200001a0408011000220712050d0000484210010001");
    // no-wakeup flips susp_config.delivery_type to 1; txn 2
    auto n = buildEnableRate(s, 50.f, 0, false);
    CHECK(n.size() == m.size() && n[1] == 2 && n[7 + 5 + 20 + 5 + 5] == 0x01);
    // batching 1 s: sns_std_request = 0a 04 08 c0 84 3d 12 05 ...
    auto b = buildEnableRate(s, 50.f, 1000000, false);
    std::string hb = hex(b);
    CHECK(hb.find("220d0a0408c0843d12050d00004842") != std::string::npos);
    // disable: msg 10, empty request (S1: 0a1209<suid>15 0a000000 1a0408011000 2200)
    auto d = buildDisable(s);
    CHECK(hex(d).find("150a0000001a04080110002200") != std::string::npos);
    // on-change enable: msg 514, empty request, no-wakeup
    auto oc = buildEnableOnChange(s, 0, false);
    CHECK(hex(oc).find("15020200001a04080110012200") != std::string::npos);
    auto lk = buildSuidLookup("accel", true);
    CHECK(hex(lk).find("0a0561636365") != std::string::npos);  // data_type "acce..."
    CHECK(hex(lk).find("10001801") != std::string::npos);  // register_updates 0, default_only 1
}

static void testIndication() {
    Suid s{0x1111, 0x2222};
    W ev;  // accel, unpacked floats then status
    ev.flt(1, 0.0096f).flt(1, -0.0575f).flt(1, 9.8685f).u(2, 3);
    W packed;  // gyro-like, packed floats
    {
        std::vector<uint8_t> fl;
        float v[3] = {0.5f, -1.f, 2.f};
        for (float x : v) { uint8_t t[4]; memcpy(t, &x, 4); fl.insert(fl.end(), t, t + 4); }
        packed.bytes(1, fl).u(2, 2);
    }
    W ind;
    ind.bytes(1, suidMsg(s)).bytes(2, event(1025, 1278090769ULL, ev.b)).bytes(2, event(1025, 1278090769ULL + 384000, packed.b));
    Suid src;
    std::vector<RawEvent> evs;
    CHECK(parseIndication(ind.b.data(), ind.b.size(), &src, &evs));
    CHECK(src == s);
    CHECK(evs.size() == 2);
    Sample a;
    CHECK(decodeSensorEvent(evs[0].payload, evs[0].len, &a));
    CHECK(a.n == 3 && a.status == 3);
    NEAR(a.data[2], 9.8685, 1e-4);
    CHECK(evs[0].ticks == 1278090769ULL);
    CHECK(decodeSensorEvent(evs[1].payload, evs[1].len, &a));
    CHECK(a.n == 3 && a.status == 2);
    NEAR(a.data[1], -1.0, 1e-6);

    W px; px.u(1, 1).u(2, 1010).u(3, 3);
    ProxSample p;
    CHECK(decodeProxEvent(px.b.data(), px.b.size(), &p) && p.near == 1 && p.raw == 1010 && p.status == 3);

    W cal; cal.flt(1, 1.5f).flt(1, -2.f).flt(1, 0.25f).flt(3, 1.f).u(4, 1);
    CalSample c;
    CHECK(decodeCalEvent(cal.b.data(), cal.b.size(), &c) && c.status == 1);
    NEAR(c.bias[1], -2.0, 1e-6);

    W pc; pc.flt(1, 52.f).u(2, 1);
    NEAR(decodePhysConfigRate(pc.b.data(), pc.b.size()), 52.0, 1e-6);

    W se; se.str(1, "accel").bytes(2, suidMsg(s)).bytes(2, suidMsg(Suid{5, 6}));
    std::string dt;
    std::vector<Suid> suids;
    parseSuidEvent(se.b.data(), se.b.size(), &dt, &suids);
    CHECK(dt == "accel" && suids.size() == 2 && suids[1].lo == 5);
}

static std::vector<uint8_t> attr(int id, const std::vector<std::vector<uint8_t>>& datas) {
    W val;
    for (auto& d : datas) val.bytes(1, d);
    W a;
    a.u(1, id).bytes(2, val.b);
    return a.b;
}
static std::vector<uint8_t> dStr(const char* s) { W w; w.str(2, s); return w.b; }
static std::vector<uint8_t> dFlt(float f) { W w; w.flt(3, f); return w.b; }
static std::vector<uint8_t> dInt(int64_t i) { W w; w.fx64(4, (uint64_t)i); return w.b; }
static std::vector<uint8_t> dBool(bool b) { W w; w.u(5, b); return w.b; }
static std::vector<uint8_t> dPair(float a, float b) {
    W sub; sub.bytes(1, dFlt(a)).bytes(1, dFlt(b));
    W w; w.bytes(1, sub.b); return w.b;
}

static void testAttrs() {
    W ev;
    ev.bytes(1, attr(0, {dStr("lsm6dso")}))
      .bytes(1, attr(1, {dStr("STMicro")}))
      .bytes(1, attr(2, {dStr("accel")}))
      .bytes(1, attr(4, {dInt(0x10203)}))
      .bytes(1, attr(6, {dFlt(13), dFlt(26), dFlt(52), dFlt(104), dFlt(208), dFlt(416)}))
      .bytes(1, attr(7, {dFlt(0.0006f), dFlt(0.0048f)}))
      .bytes(1, attr(8, {dInt(500)}))
      .bytes(1, attr(9, {dInt(25), dInt(240)}))
      .bytes(1, attr(11, {dPair(-19.6f, 19.6f), dPair(-156.9f, 156.9f)}))
      .bytes(1, attr(16, {dInt(0)}))
      .bytes(1, attr(21, {dBool(true)}))
      .bytes(1, attr(24, {dFlt(-156.9f), dFlt(156.9f)}));
    Attrs a;
    parseAttrs(ev.b.data(), ev.b.size(), &a);
    CHECK(a.name == "lsm6dso" && a.vendor == "STMicro" && a.type == "accel");
    CHECK(a.version == 0x10203);
    CHECK(a.rates.size() == 6);
    NEAR(a.rates.back(), 416, 1e-3);
    CHECK(a.resolutions.size() == 2 && a.fifoSize == 500);
    CHECK(a.activeCurrentUa.size() == 2 && a.activeCurrentUa[1] == 240);
    CHECK(a.ranges.size() == 2);
    NEAR(a.ranges[1].second, 156.9, 1e-3);
    CHECK(a.streamType == kStreaming && a.physical);
    CHECK(a.hasSelRange);
    NEAR(a.selRange.second, 156.9, 1e-3);

    W oc;
    oc.bytes(1, attr(16, {dInt(1)})).bytes(1, attr(24, {dPair(0, 5)}));
    Attrs b;
    parseAttrs(oc.b.data(), oc.b.size(), &b);
    CHECK(b.streamType == kOnChange && b.hasSelRange);
    NEAR(b.selRange.second, 5, 1e-6);
}

static void testRates() {
    std::vector<float> rates = {13, 26, 52, 104, 208, 416};
    // SENSOR_DELAY_GAME 20 ms -> 50 Hz -> next supported 52
    auto r = mapRate(20000000, 0, rates, 2404, 1000000, true);
    NEAR(r.hz, 52, 1e-3);
    CHECK(r.batchUs == 0);
    // NORMAL 200 ms -> 5 Hz -> 13
    r = mapRate(200000000, 0, rates, 2404, 1000000, true);
    NEAR(r.hz, 13, 1e-3);
    // faster than minDelay: clamped to 1/2404us = 416 Hz
    r = mapRate(1000000, 0, rates, 2404, 1000000, true);
    NEAR(r.hz, 416, 1e-3);
    // batching: latency 1 s with a FIFO -> 1000000 us; without one -> 0
    r = mapRate(20000000, 1000000000, rates, 2404, 1000000, true);
    CHECK(r.batchUs == 1000000);
    r = mapRate(20000000, 1000000000, rates, 2404, 1000000, false);
    CHECK(r.batchUs == 0);
    // no rate list: exact
    r = mapRate(10000000, 0, {}, 5000, 1000000, false);
    NEAR(r.hz, 100, 1e-3);
    // slower than maxDelay: clamped to 1 Hz
    r = mapRate(5000000000LL, 0, {}, 5000, 1000000, false);
    NEAR(r.hz, 1, 1e-6);
}

static void testTime() {
    CHECK(ticksToNs(19200000, 19200000) == 1000000000);
    CHECK(ticksToNs(UINT64_MAX, 19200000) > 0);  // saturates, no wrap
    CHECK(ticksToNs(UINT64_MAX, 1) == INT64_MAX);
    CHECK(ticksToNs(5, 0) == 0);
    CHECK(ticksToNs(384000, 19200000) == 20000000);  // one 50 Hz period
    CHECK(ticksToNs(1278090769ULL, 19200000) == 66567227552LL);  // 66.567 s
    uint64_t big = 0xfffffffffffULL;  // no overflow on large counts
    CHECK(ticksToNs(big, 19200000) == (int64_t)((unsigned __int128)big * 1000000000 / 19200000));

    TimeSync t(19200000);
    CHECK(t.toBoottime(123) == 0);  // no pair yet: arrival (0)
    // counter at 100 s, boottime 130 s (30 s of suspend before the counter... whatever: an offset)
    t.update(1920000000ULL, 130000000000LL);
    CHECK(t.offsetNs() == 30000000000LL);
    // event 20 ms before the pair
    CHECK(t.toBoottime(1920000000ULL - 384000) == 130000000000LL - 20000000);
    // event "after" the pair (read jitter): clamped to the pair's boottime
    CHECK(t.toBoottime(1920000000ULL + 1000) == 130000000000LL);
    CHECK(t.toBoottime(0) == 130000000000LL);
}

static void testAxes() {
    AxisMap m;
    float in[3] = {1, 2, 3}, out[3];
    m.apply(in, out);
    CHECK(out[0] == 1 && out[1] == 2 && out[2] == 3);
    CHECK(m.parse("-y,+x,+z"));
    m.apply(in, out);
    CHECK(out[0] == -2 && out[1] == 1 && out[2] == 3);
    CHECK(!m.parse("+x,+x,+z"));
    CHECK(!m.parse("+x,+y"));
    CHECK(!m.parse("x,y,z"));
    CHECK(!m.parse("+x,+y,+z,"));
    // a failed parse keeps the last good map
    m.apply(in, out);
    CHECK(out[0] == -2);
}

static void testReceive() {
    int sv[2];
    CHECK(!socketpair(AF_UNIX, SOCK_DGRAM, 0, sv));
    // response 0x20: result 0 (TLV 0x02), client id (0x10), sns result 0 (0x11)
    std::vector<uint8_t> r = {2, 1, 0, 0x20, 0, 0, 0,
                              0x02, 4, 0, 0, 0, 0, 0,
                              0x10, 8, 0, 1, 0, 0, 0, 0, 0, 0, 0,
                              0x11, 4, 0, 0, 0, 0, 0};
    r[5] = r.size() - 7;
    CHECK(write(sv[0], r.data(), r.size()) == (ssize_t)r.size());
    // jumbo indication 0x22: TLV 0x01 client id, TLV 0x02 u16 length + payload
    W ev; ev.flt(1, 1.f).flt(1, 2.f).flt(1, 3.f).u(2, 3);
    W ind; ind.bytes(1, suidMsg(Suid{7, 8})).bytes(2, event(1025, 42, ev.b));
    std::vector<uint8_t> q = {4, 0, 0, 0x22, 0, 0, 0, 0x01, 8, 0, 1, 0, 0, 0, 0, 0, 0, 0};
    q.push_back(0x02);
    q.push_back((ind.b.size() + 2) & 0xff);
    q.push_back((ind.b.size() + 2) >> 8);
    q.push_back(ind.b.size() & 0xff);
    q.push_back(ind.b.size() >> 8);
    q.insert(q.end(), ind.b.begin(), ind.b.end());
    q[5] = (q.size() - 7) & 0xff;
    q[6] = (q.size() - 7) >> 8;
    CHECK(write(sv[0], q.data(), q.size()) == (ssize_t)q.size());

    QmiMessage m;
    CHECK(receiveQmi(sv[1], &m) && m.type == 2 && m.msgId == 0x20 && m.result == 0 && m.snsResult == 0);
    CHECK(receiveQmi(sv[1], &m) && m.type == 4 && m.msgId == 0x22 && m.payloads.size() == 1);
    Suid src;
    std::vector<RawEvent> evs;
    CHECK(parseIndication(m.payloads[0].data(), m.payloads[0].size(), &src, &evs) && src.lo == 7);
    Sample s;
    CHECK(evs.size() == 1 && decodeSensorEvent(evs[0].payload, evs[0].len, &s) && s.data[2] == 3.f);
    CHECK(!receiveQmi(sv[1], &m));
    close(sv[0]);
    close(sv[1]);
}

// ---- ssc-common.h cases (#232 c19737: run ad hoc, never added) ----

struct IndLog { std::vector<std::vector<uint8_t>> got; };
static void indCb(void* ctx, const uint8_t* pb, size_t len) {
    static_cast<IndLog*>(ctx)->got.emplace_back(pb, pb + len);
}

// one datagram through qmi_receive()
static int rxOnce(const std::vector<uint8_t>& d, struct qmi_rx* rx, IndLog* log) {
    int sv[2];
    CHECK(!socketpair(AF_UNIX, SOCK_DGRAM, 0, sv));
    CHECK(write(sv[0], d.data(), d.size()) == (ssize_t)d.size());
    int r = qmi_receive(sv[1], rx, log, indCb);
    close(sv[0]);
    close(sv[1]);
    return r;
}

static std::vector<uint8_t> indDgram(uint8_t t, std::vector<uint8_t> v, int tlenOverride = -1) {
    std::vector<uint8_t> d = {4, 0, 0, 0x21, 0, 0, 0, t, (uint8_t)(v.size() & 0xff), (uint8_t)(v.size() >> 8)};
    d.insert(d.end(), v.begin(), v.end());
    unsigned tl = tlenOverride >= 0 ? (unsigned)tlenOverride : (unsigned)(d.size() - 7);
    d[5] = tl & 0xff;
    d[6] = tl >> 8;
    return d;
}

static void testQmiEdges() {
    struct qmi_rx rx;
    IndLog log;
    // TLV 0x02, prefix == l - 2: it is the length prefix, payload is what follows
    CHECK(rxOnce(indDgram(0x02, {3, 0, 0xaa, 0xbb, 0xcc}), &rx, &log) == 1);
    CHECK(log.got.size() == 1 && log.got[0] == (std::vector<uint8_t>{0xaa, 0xbb, 0xcc}));
    // ambiguity: an unprefixed payload {02 00 x y} (l=4) reads as prefix 2 == l-2:
    // the first two bytes are taken as the prefix. Documented behaviour.
    log.got.clear();
    CHECK(rxOnce(indDgram(0x02, {2, 0, 0x11, 0x22}), &rx, &log) == 1);
    CHECK(log.got.size() == 1 && log.got[0] == (std::vector<uint8_t>{0x11, 0x22}));
    // prefix != l - 2: no prefix, whole value delivered
    log.got.clear();
    CHECK(rxOnce(indDgram(0x02, {9, 0, 0x11, 0x22}), &rx, &log) == 1);
    CHECK(log.got.size() == 1 && log.got[0] == (std::vector<uint8_t>{9, 0, 0x11, 0x22}));
    // l == 2, prefix 0 == l - 2: an empty payload with a prefix
    log.got.clear();
    CHECK(rxOnce(indDgram(0x02, {0, 0}), &rx, &log) == 1);
    CHECK(log.got.size() == 1 && log.got[0].empty());
    // l == 2, prefix != 0: a 2-byte unprefixed payload
    log.got.clear();
    CHECK(rxOnce(indDgram(0x02, {5, 0}), &rx, &log) == 1);
    CHECK(log.got.size() == 1 && log.got[0] == (std::vector<uint8_t>{5, 0}));
    // l == 1: too short for a prefix, ignored
    log.got.clear();
    CHECK(rxOnce(indDgram(0x02, {7}), &rx, &log) == 1 && log.got.empty());

    // tlen larger than the datagram: clamped to n - 7, TLVs inside still parsed
    log.got.clear();
    std::vector<uint8_t> cid = {1, 2, 3, 4, 5, 6, 7, 8};
    CHECK(rxOnce(indDgram(0x01, cid, 500), &rx, &log) == 1);
    CHECK(rx.tlvs_len == 3 + 8 && rx.have_client_id && rx.client_id == 0x0807060504030201ULL);
    // TLV whose l runs past tlen (and the datagram): not read, no callback
    log.got.clear();
    std::vector<uint8_t> big = {0x02, 50, 0, 0, 0, 1, 2};
    std::vector<uint8_t> bd = {4, 0, 0, 0x21, 0, 7, 0};
    bd.insert(bd.end(), big.begin(), big.end());
    CHECK(rxOnce(bd, &rx, &log) == 1 && log.got.empty() && !rx.have_client_id);
    // l fits the datagram but not the (smaller) tlen: also dropped
    log.got.clear();
    CHECK(rxOnce(indDgram(0x01, cid, 6), &rx, &log) == 1 && !rx.have_client_id && rx.tlvs_len == 6);
    // datagram of exactly 7 bytes: a message with no TLVs
    CHECK(rxOnce({4, 0, 0, 0x21, 0, 0, 0}, &rx, &log) == 1);
    CHECK(rx.type == 4 && rx.msg_id == 0x21 && rx.tlvs_len == 0 && !rx.have_client_id &&
          rx.result == -1 && rx.sns_result == -1);
    // 7 bytes claiming tlen 9: clamped to 0
    CHECK(rxOnce({4, 0, 0, 0x21, 0, 9, 0}, &rx, &log) == 1 && rx.tlvs_len == 0);
    // 6 bytes: not a message
    CHECK(rxOnce({4, 0, 0, 0x21, 0, 0}, &rx, &log) == 0);
    // TLV header cut off after 2 bytes (off + 3 > 7 + tlen): loop does not run
    CHECK(rxOnce({4, 0, 0, 0x21, 0, 2, 0, 0x01, 8}, &rx, &log) == 1 && !rx.have_client_id);
}

static void testBuildMsgFull() {
    uint8_t msg[700];
    Suid t{1, 2};
    struct suid ts = {t.lo, t.hi};
    std::vector<uint8_t> pl(400, 0x5a);
    // body is 300 bytes: tag + 2-byte varint length + plen must fit, so 297 is the largest
    CHECK(build_msg_full(msg, ts, 1, pl.data(), 297, 1, 0, 1) > 0);
    CHECK(build_msg_full(msg, ts, 1, pl.data(), 298, 1, 0, 1) == 0);
    CHECK(build_msg_full(msg, ts, 1, pl.data(), 300, 1, 0, 1) == 0);
    CHECK(build_msg_full(msg, ts, 1, pl.data(), 301, 1, 0, 1) == 0);
    // has_payload 0: plen is ignored
    CHECK(build_msg_full(msg, ts, 1, pl.data(), 400, 0, 0, 1) > 0);
    // the longest accepted request: 7 header + TLV 1 (3 + 2 + request) + TLV 0x10 (4)
    size_t n = build_msg_full(msg, ts, 1, pl.data(), 297, 1, 0, 1);
    CHECK(n > 0 && n <= 350 && (size_t)(msg[5] | msg[6] << 8) == n - 7);
    // batch_us 0xffffffff: 5-byte varint inside a 6-byte batching message
    n = build_msg_full(msg, ts, 1, nullptr, 0, 0, 0xffffffffu, 1);
    CHECK(n > 0 && (size_t)(msg[5] | msg[6] << 8) == n - 7);
    std::string h = hex(std::vector<uint8_t>(msg, msg + n));
    CHECK(h.find("0a0608ffffffff0f") != std::string::npos);
    // batch_us 0xffffffff with the largest payload that still fits (297 - 8 = 289)
    CHECK(build_msg_full(msg, ts, 1, pl.data(), 289, 1, 0xffffffffu, 1) > 0);
    CHECK(build_msg_full(msg, ts, 1, pl.data(), 290, 1, 0xffffffffu, 1) == 0);
    // wakeup 0 sets delivery 1 (cfg: 08 01 10 01), wakeup 1 delivery 0
    n = build_msg_full(msg, ts, 1, nullptr, 0, 0, 0, 0);
    CHECK(hex(std::vector<uint8_t>(msg, msg + n)).find("1a0408011001") != std::string::npos);
}

static int pu(const char* s, unsigned long max, unsigned long* out) { return ssc_parse_uint(s, max, out); }

static void testParseUint() {
    unsigned long v = 77;
    CHECK(pu("0", 0, &v) == 0 && v == 0);
    CHECK(pu("1", 0, &v) == -1);
    CHECK(pu("5", 5, &v) == 0 && v == 5);
    CHECK(pu("6", 5, &v) == -1);
    CHECK(pu("9", 5, &v) == -1);  // the max < 9 wrap fixed on #232
    CHECK(pu("10", 5, &v) == -1);
    CHECK(pu("600000", 600000, &v) == 0 && v == 600000);
    CHECK(pu("600001", 600000, &v) == -1);
    CHECK(pu("0", 600000, &v) == 0 && v == 0);
    CHECK(pu("4294967295", 0xffffffffUL, &v) == 0 && v == 0xffffffffUL);
    CHECK(pu("4294967296", 0xffffffffUL, &v) == -1);
    CHECK(pu("18446744073709551615", ~0UL, &v) == 0 && v == ~0UL);
    CHECK(pu("18446744073709551616", ~0UL, &v) == -1);  // overflow by one
    CHECK(pu("99999999999999999999999", ~0UL, &v) == -1);
    v = 77;
    CHECK(pu("", 600000, &v) == -1 && v == 77);
    CHECK(pu("-1", 600000, &v) == -1 && v == 77);
    CHECK(pu("+1", 600000, &v) == -1);
    CHECK(pu("010", 600000, &v) == 0 && v == 10);  // decimal, not octal 8
    CHECK(pu("0x10", 600000, &v) == -1);
    CHECK(pu(" 1", 600000, &v) == -1);
    CHECK(pu("1 ", 600000, &v) == -1);
    v = 77;
    CHECK(pu("12a", 600000, &v) == -1 && v == 77);  // *out untouched on failure
}

int main() {
    testRequests();  // first: the S1 example needs txn 1
    testIndication();
    testAttrs();
    testRates();
    testTime();
    testAxes();
    testReceive();
    testQmiEdges();
    testBuildMsgFull();
    testParseUint();
    printf("ssc_core_test: %d checks, %d failed\n", checks, fails);
    return fails ? 1 : 0;
}
