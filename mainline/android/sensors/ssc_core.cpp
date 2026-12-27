// SPDX-License-Identifier: Apache-2.0
/*
 * ssc_core: see ssc_core.h. Our own code (Forgejo #225, S4); field
 * numbers from Qualcomm's BSD sensinghub .proto files, as in ssc-stream.c.
 */
#include "ssc_core.h"

#include <math.h>
#include <string.h>

#include <mutex>

#include "ssc-common.h"

namespace ssc {

namespace {

std::mutex gTxnLock;  // build_msg_full() bumps ssc-common.h's global txn

std::vector<uint8_t> build(Suid s, uint32_t msgId, const uint8_t* payload, size_t plen,
                           bool hasPayload, uint32_t batchUs, bool wakeup) {
    std::vector<uint8_t> msg(700);
    struct suid t = {s.lo, s.hi};
    std::lock_guard<std::mutex> l(gTxnLock);
    size_t n = build_msg_full(msg.data(), t, msgId, payload, plen, hasPayload ? 1 : 0, batchUs,
                              wakeup ? 1 : 0);
    msg.resize(n);
    return msg;
}

float f32(uint64_t v) {
    uint32_t u = (uint32_t)v;
    float f;
    memcpy(&f, &u, 4);
    return f;
}

uint32_t f32bits(float f) {
    uint32_t u;
    memcpy(&u, &f, 4);
    return u;
}

// repeated float, packed (wire type 2) or not (5)
int floats(const pbf& f, float* v, int n, int max) {
    if (f.wt == 5 && n < max)
        v[n++] = f32(f.v);
    else if (f.wt == 2)
        for (size_t i = 0; i + 4 <= f.len && n < max; i += 4)
            v[n++] = f32(f.d[i] | f.d[i + 1] << 8 | f.d[i + 2] << 16 | (uint32_t)f.d[i + 3] << 24);
    return n;
}

std::string str(const uint8_t* d, size_t len) {
    std::string s;
    for (size_t i = 0; i < len && d[i]; i++) s += (d[i] >= 0x20 && d[i] <= 0x7e) ? (char)d[i] : '?';
    return s;
}

// One sns_std_attr_value_data: {1 subtype (nested value), 2 str, 3 flt, 4 sint, 5 boolean}.
struct AttrData {
    bool hasStr = false, hasFlt = false, hasInt = false, hasBool = false, hasSub = false;
    std::string s;
    float f = 0;
    int64_t i = 0;
    bool b = false;
    std::vector<AttrData> sub;
};

void parseValue(const uint8_t* d, size_t len, std::vector<AttrData>* out, int depth);

AttrData parseData(const uint8_t* d, size_t len, int depth) {
    AttrData a;
    const uint8_t *p = d, *end = d + len;
    pbf f;
    while (!pb_next(&p, end, &f)) {
        if (f.field == 1 && f.wt == 2 && depth < 3) {
            a.hasSub = true;
            parseValue(f.d, f.len, &a.sub, depth + 1);
        } else if (f.field == 2 && f.wt == 2) {
            a.hasStr = true;
            a.s = str(f.d, f.len);
        } else if (f.field == 3 && f.wt == 5) {
            a.hasFlt = true;
            a.f = f32(f.v);
        } else if (f.field == 4) {  // sfixed64 (wt 1); accept a varint too
            a.hasInt = true;
            a.i = (int64_t)f.v;
        } else if (f.field == 5 && f.wt == 0) {
            a.hasBool = true;
            a.b = f.v != 0;
        }
    }
    return a;
}

// sns_std_attr_value {1* data}
void parseValue(const uint8_t* d, size_t len, std::vector<AttrData>* out, int depth) {
    const uint8_t *p = d, *end = d + len;
    pbf f;
    while (!pb_next(&p, end, &f))
        if (f.field == 1 && f.wt == 2) out->push_back(parseData(f.d, f.len, depth));
}

float num(const AttrData& a) {
    return a.hasFlt ? a.f : a.hasInt ? (float)a.i : 0.f;
}

// a (min, max) pair: a subtype of two numbers
bool pairOf(const AttrData& a, std::pair<float, float>* r) {
    if (!a.hasSub || a.sub.size() < 2) return false;
    *r = {num(a.sub[0]), num(a.sub[1])};
    return true;
}

}  // namespace

// ---- requests ----

std::vector<uint8_t> buildSuidLookup(const std::string& dataType, bool defaultOnly) {
    uint8_t pl[96];
    pb b = {pl, 0, sizeof(pl)};
    pb_bytes(&b, 1, dataType.data(), dataType.size());  // data_type
    pb_tag(&b, 2, 0);
    pb_varint(&b, 0);  // register_updates
    pb_tag(&b, 3, 0);
    pb_varint(&b, defaultOnly ? 1 : 0);
    if (b.n > b.cap) return {};
    return build(kLookupSuid, kMsgSuidReq, pl, b.n, true, 0, true);
}

std::vector<uint8_t> buildAttrReq(Suid s) {
    return build(s, kMsgAttrReq, (const uint8_t*)"", 0, true, 0, true);
}

std::vector<uint8_t> buildEnableRate(Suid s, float hz, uint32_t batchUs, bool wakeup) {
    uint8_t rq[8];
    pb r = {rq, 0, sizeof(rq)};
    pb_fixed(&r, 1, f32bits(hz), 4);  // sns_std_sensor_config.sample_rate
    return build(s, kMsgEnableRate, rq, r.n, true, batchUs, wakeup);
}

std::vector<uint8_t> buildEnableOnChange(Suid s, uint32_t batchUs, bool wakeup) {
    return build(s, kMsgEnableOnChange, nullptr, 0, false, batchUs, wakeup);
}

std::vector<uint8_t> buildFlush(Suid s, bool wakeup) {
    return build(s, kMsgFlushReq, nullptr, 0, false, 0, wakeup);
}

std::vector<uint8_t> buildDisable(Suid s) {
    return build(s, kMsgDisable, nullptr, 0, false, 0, true);
}

// ---- receiving ----

namespace {
void collect(void* ctx, const uint8_t* pb, size_t len) {
    static_cast<QmiMessage*>(ctx)->payloads.emplace_back(pb, pb + len);
}
}  // namespace

bool receiveQmi(int fd, QmiMessage* m) {
    qmi_rx rx;
    *m = QmiMessage();
    if (!qmi_receive(fd, &rx, m, collect)) return false;
    m->type = rx.type;
    m->msgId = rx.msg_id;
    m->result = rx.result;
    m->snsResult = rx.sns_result;
    return true;
}

// ---- decoding ----

bool parseIndication(const uint8_t* d, size_t len, Suid* src, std::vector<RawEvent>* out) {
    const uint8_t *p = d, *end = d + len;
    pbf f;
    bool any = false;
    while (!pb_next(&p, end, &f)) {
        if (f.field == 1 && f.wt == 2) {
            struct suid s = pb_suid(f.d, f.len);
            src->lo = s.lo;
            src->hi = s.hi;
            continue;
        }
        if (f.field != 2 || f.wt != 2) continue;
        RawEvent e;
        const uint8_t* q = f.d;
        pbf g;
        while (!pb_next(&q, f.d + f.len, &g)) {
            if (g.field == 1)
                e.msgId = (uint32_t)g.v;
            else if (g.field == 2)
                e.ticks = g.v;
            else if (g.field == 3 && g.wt == 2) {
                e.payload = g.d;
                e.len = g.len;
            }
        }
        if (!e.payload) e.payload = (const uint8_t*)"";
        out->push_back(e);
        any = true;
    }
    return any;
}

void parseSuidEvent(const uint8_t* d, size_t len, std::string* dataType, std::vector<Suid>* out) {
    const uint8_t *p = d, *end = d + len;
    pbf f;
    while (!pb_next(&p, end, &f)) {
        if (f.field == 1 && f.wt == 2) {
            *dataType = str(f.d, f.len);
        } else if (f.field == 2 && f.wt == 2) {
            struct suid s = pb_suid(f.d, f.len);
            out->push_back(Suid{s.lo, s.hi});
        }
    }
}

void parseAttrs(const uint8_t* d, size_t len, Attrs* a) {
    const uint8_t *p = d, *end = d + len;
    pbf f;
    while (!pb_next(&p, end, &f)) {
        if (f.field != 1 || f.wt != 2) continue;
        long id = -1;
        std::vector<AttrData> v;
        const uint8_t* q = f.d;
        pbf g;
        while (!pb_next(&q, f.d + f.len, &g)) {
            if (g.field == 1 && g.wt == 0)
                id = (long)g.v;
            else if (g.field == 2 && g.wt == 2)
                parseValue(g.d, g.len, &v, 0);
        }
        if (v.empty()) continue;
        const AttrData& v0 = v[0];
        switch (id) {
            case 0: a->name = v0.s; break;
            case 1: a->vendor = v0.s; break;
            case 2: a->type = v0.s; break;
            case 3: a->available = v0.hasBool ? v0.b : true; break;
            case 4: a->version = v0.i; break;
            case 6:
                for (auto& x : v) a->rates.push_back(num(x));
                break;
            case 7:
                for (auto& x : v) a->resolutions.push_back(num(x));
                break;
            case 8: a->fifoSize = v0.i; break;
            case 9:
                for (auto& x : v) a->activeCurrentUa.push_back(x.i);
                break;
            case 11:
                for (auto& x : v) {
                    std::pair<float, float> r;
                    if (pairOf(x, &r)) a->ranges.push_back(r);
                }
                break;
            case 16: a->streamType = (int)v0.i; break;
            case 18: a->hwId = v0.i; break;
            case 21: a->physical = v0.b; break;
            case 23: a->selResolution = num(v0); break;
            case 24:
                // "float array with 2 elements": two plain values, or one pair
                if (v.size() >= 2 && !v0.hasSub) {
                    a->selRange = {num(v[0]), num(v[1])};
                    a->hasSelRange = true;
                } else if (pairOf(v0, &a->selRange)) {
                    a->hasSelRange = true;
                }
                break;
        }
    }
}

bool decodeSensorEvent(const uint8_t* d, size_t len, Sample* s) {
    const uint8_t *p = d, *end = d + len;
    pbf f;
    *s = Sample();
    while (!pb_next(&p, end, &f)) {
        if (f.field == 1)
            s->n = floats(f, s->data, s->n, 8);
        else if (f.field == 2 && f.wt == 0)
            s->status = (int)f.v;
    }
    return s->n > 0;
}

bool decodeProxEvent(const uint8_t* d, size_t len, ProxSample* x) {
    const uint8_t *p = d, *end = d + len;
    pbf f;
    bool got = false;
    *x = ProxSample();
    while (!pb_next(&p, end, &f)) {
        if (f.field == 1 && f.wt == 0) {
            x->near = f.v ? 1 : 0;
            got = true;
        } else if (f.field == 2 && f.wt == 0) {
            x->raw = (uint32_t)f.v;
        } else if (f.field == 3 && f.wt == 0) {
            x->status = (int)f.v;
        }
    }
    return got;
}

bool decodeCalEvent(const uint8_t* d, size_t len, CalSample* c) {
    const uint8_t *p = d, *end = d + len;
    pbf f;
    *c = CalSample();
    while (!pb_next(&p, end, &f)) {
        if (f.field == 1)
            c->nBias = floats(f, c->bias, c->nBias, 3);
        else if (f.field == 4 && f.wt == 0)
            c->status = (int)f.v;
    }
    return c->nBias == 3;
}

float decodePhysConfigRate(const uint8_t* d, size_t len) {
    const uint8_t *p = d, *end = d + len;
    pbf f;
    while (!pb_next(&p, end, &f))
        if (f.field == 1 && f.wt == 5) return f32(f.v);
    return -1;
}

// ---- rates ----

RateRequest mapRate(int64_t periodNs, int64_t latencyNs, const std::vector<float>& rates,
                    int32_t minDelayUs, int32_t maxDelayUs, bool fifo) {
    RateRequest r;
    int64_t minNs = (int64_t)minDelayUs * 1000, maxNs = (int64_t)maxDelayUs * 1000;
    if (minNs > 0 && periodNs < minNs) periodNs = minNs;
    if (maxNs > 0 && periodNs > maxNs) periodNs = maxNs;
    if (periodNs <= 0) periodNs = 200000000;  // SENSOR_DELAY_NORMAL
    r.hz = (float)(1e9 / (double)periodNs);
    // The SSC picks the next supported rate itself; asking for exactly
    // one of attr 6's rates keeps the result predictable (Android allows
    // faster than asked, not slower).
    float best = 0;
    for (float x : rates)
        if (x >= r.hz * 0.999f && (best == 0 || x < best)) best = x;
    if (best > 0) r.hz = best;
    if (fifo && latencyNs > periodNs) {
        int64_t us = latencyNs / 1000;
        r.batchUs = us > 0xffffffffLL ? 0xffffffffu : (uint32_t)us;
    }
    return r;
}

// ---- timestamps ----

int64_t ticksToNs(uint64_t ticks, uint64_t hz) {
    // ticks * 1e9 / hz in 128 bits, saturating: a bogus DSP timestamp must
    // not wrap to a negative time (or divide by zero).
    if (!hz) return 0;
    unsigned __int128 ns = (unsigned __int128)ticks * 1000000000ULL / hz;
    return ns > (unsigned __int128)INT64_MAX ? INT64_MAX : (int64_t)ns;
}

void TimeSync::update(uint64_t nowTicks, int64_t nowBootNs) {
    mOffset = nowBootNs - ticksToNs(nowTicks, mHz);
    mLastBoot = nowBootNs;
    mValid = true;
}

int64_t TimeSync::toBoottime(uint64_t ticks) const {
    if (!mValid || !ticks) return mLastBoot;
    int64_t t = ticksToNs(ticks, mHz) + mOffset;
    // An event can't be from the future; a slightly later stamp is the
    // jitter of reading the two clocks.
    return t > mLastBoot ? mLastBoot : t;
}

// ---- axes ----

bool AxisMap::parse(const std::string& spec) {
    AxisMap m;
    int used = 0;
    size_t pos = 0;
    for (int i = 0; i < 3; i++) {
        size_t comma = spec.find(',', pos);
        std::string t = spec.substr(pos, comma == std::string::npos ? std::string::npos : comma - pos);
        pos = comma == std::string::npos ? spec.size() : comma + 1;
        if (t.size() != 2 || (t[0] != '+' && t[0] != '-') || t[1] < 'x' || t[1] > 'z') return false;
        m.sign[i] = t[0] == '-' ? -1.f : 1.f;
        m.src[i] = t[1] - 'x';
        used |= 1 << m.src[i];
        if ((i < 2) != (comma != std::string::npos)) return false;  // exactly two commas
    }
    if (pos < spec.size() || used != 7) return false;
    *this = m;
    return true;
}

void AxisMap::apply(const float in[3], float out[3]) const {
    float t[3];
    for (int i = 0; i < 3; i++) t[i] = sign[i] * in[src[i]];
    memcpy(out, t, sizeof(t));
}

}  // namespace ssc
