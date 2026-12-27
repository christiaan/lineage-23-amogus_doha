// SPDX-License-Identifier: Apache-2.0
/*
 * Fuzzer for ssc_core's parsers (Forgejo #232): the bytes come from the
 * DSP and every length and varint in them is untrusted. No libFuzzer on
 * the host (no clang), so this is a seeded, deterministic mutation loop
 * for g++ -fsanitize=address,undefined -fno-sanitize-recover=all:
 *   g++ -std=c++17 -O1 -fsanitize=address,undefined -fno-sanitize-recover=all \
 *       -I<this dir> -I<mainline/sensors> ssc_core.cpp ssc_core_fuzz.cpp -o fuzz
 *   ./fuzz [iterations [seed]]     (same seed = same inputs)
 * Seeds are valid messages (the shapes ssc_core_test.cpp checks); each
 * round mutates one: bit and byte flips, length/varint fields set to
 * huge values, truncation, insertion, deletion, repeated chunks. Each
 * input goes to a heap block of exactly its size so ASan sees any read
 * past the end. A crash prints the seed and the hex of the input.
 * Not built by Soong (build.sh copies it along; Android.bp ignores it).
 */
#include "ssc_core.h"

#include <sanitizer/common_interface_defs.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include <string>
#include <vector>

using namespace ssc;
typedef std::vector<uint8_t> Buf;

struct W {
    Buf b;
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
    W& bytes(unsigned f, const Buf& d) { tag(f, 2); varint(d.size()); b.insert(b.end(), d.begin(), d.end()); return *this; }
    W& str(unsigned f, const char* s) { return bytes(f, Buf(s, s + strlen(s))); }
};

static Buf suidMsg(Suid s) { W w; w.fx64(1, s.lo).fx64(2, s.hi); return w.b; }
static Buf event(uint32_t id, uint64_t ticks, const Buf& pl) {
    W w; w.fx32(1, id).fx64(2, ticks).bytes(3, pl); return w.b;
}
static Buf attr(int id, const std::vector<Buf>& datas) {
    W val;
    for (auto& d : datas) val.bytes(1, d);
    W a; a.u(1, id).bytes(2, val.b); return a.b;
}
static Buf dStr(const char* s) { W w; w.str(2, s); return w.b; }
static Buf dFlt(float f) { W w; w.flt(3, f); return w.b; }
static Buf dInt(int64_t i) { W w; w.fx64(4, (uint64_t)i); return w.b; }
static Buf dBool(bool b) { W w; w.u(5, b); return w.b; }
static Buf dPair(float a, float b) {
    W sub; sub.bytes(1, dFlt(a)).bytes(1, dFlt(b));
    W w; w.bytes(1, sub.b); return w.b;
}

// what a seed is fed to
enum Kind { kIndication, kSuid, kAttrs, kSensor, kProx, kCal, kPhys, kQmi, kAxis, kNumKinds };
struct Seed { Kind kind; Buf data; };

static Buf qmiJumbo(const Buf& ind) {
    Buf q = {4, 0, 0, 0x22, 0, 0, 0, 0x01, 8, 0, 1, 0, 0, 0, 0, 0, 0, 0};
    q.push_back(0x02);
    q.push_back((ind.size() + 2) & 0xff);
    q.push_back((ind.size() + 2) >> 8);
    q.push_back(ind.size() & 0xff);
    q.push_back(ind.size() >> 8);
    q.insert(q.end(), ind.begin(), ind.end());
    q[5] = (q.size() - 7) & 0xff;
    q[6] = (q.size() - 7) >> 8;
    return q;
}

static std::vector<Seed> seeds() {
    std::vector<Seed> v;
    Suid s{0x1111, 0x2222};
    W ev; ev.flt(1, 0.0096f).flt(1, -0.0575f).flt(1, 9.8685f).u(2, 3);
    W packed;
    {
        Buf fl;
        float f[3] = {0.5f, -1.f, 2.f};
        for (float x : f) { uint8_t t[4]; memcpy(t, &x, 4); fl.insert(fl.end(), t, t + 4); }
        packed.bytes(1, fl).u(2, 2);
    }
    W ind;
    ind.bytes(1, suidMsg(s)).bytes(2, event(1025, 1278090769ULL, ev.b)).bytes(2, event(1025, 1278474769ULL, packed.b));
    v.push_back({kIndication, ind.b});
    v.push_back({kSensor, ev.b});
    v.push_back({kSensor, packed.b});
    W px; px.u(1, 1).u(2, 1010).u(3, 3);
    v.push_back({kProx, px.b});
    W cal; cal.flt(1, 1.5f).flt(1, -2.f).flt(1, 0.25f).flt(3, 1.f).u(4, 1);
    v.push_back({kCal, cal.b});
    W pc; pc.flt(1, 52.f).u(2, 1);
    v.push_back({kPhys, pc.b});
    W se; se.str(1, "accel").bytes(2, suidMsg(s)).bytes(2, suidMsg(Suid{5, 6}));
    v.push_back({kSuid, se.b});
    W at;
    at.bytes(1, attr(0, {dStr("lsm6dso")}))
      .bytes(1, attr(1, {dStr("STMicro")}))
      .bytes(1, attr(2, {dStr("accel")}))
      .bytes(1, attr(3, {dBool(true)}))
      .bytes(1, attr(4, {dInt(0x10203)}))
      .bytes(1, attr(5, {dInt(1)}))
      .bytes(1, attr(6, {dFlt(13), dFlt(26), dFlt(52), dFlt(104), dFlt(208), dFlt(416)}))
      .bytes(1, attr(7, {dFlt(0.0006f), dFlt(0.0048f)}))
      .bytes(1, attr(8, {dInt(500)}))
      .bytes(1, attr(9, {dInt(25), dInt(240)}))
      .bytes(1, attr(11, {dPair(-19.6f, 19.6f), dPair(-156.9f, 156.9f)}))
      .bytes(1, attr(18, {dInt(7)}))
      .bytes(1, attr(21, {dBool(true)}))
      .bytes(1, attr(23, {dFlt(0.01f)}))
      .bytes(1, attr(24, {dFlt(-156.9f), dFlt(156.9f)}));
    v.push_back({kAttrs, at.b});
    // QMI: response 0x20 and jumbo indication 0x22 (as in ssc_core_test testReceive)
    Buf r = {2, 1, 0, 0x20, 0, 0, 0, 0x02, 4, 0, 0, 0, 0, 0,
             0x10, 8, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0x11, 4, 0, 0, 0, 0, 0};
    r[5] = r.size() - 7;
    v.push_back({kQmi, r});
    v.push_back({kQmi, qmiJumbo(ind.b)});
    const char* ax = "-y,+x,+z";
    v.push_back({kAxis, Buf(ax, ax + strlen(ax))});
    return v;
}

// ---- deterministic PRNG (splitmix64): same seed, same inputs on any host ----
static uint64_t rngState;
static uint64_t rnd() {
    uint64_t z = (rngState += 0x9e3779b97f4a7c15ULL);
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    return z ^ (z >> 31);
}
static size_t below(size_t n) { return n ? rnd() % n : 0; }

static void mutate(Buf& b) {
    static const uint8_t interesting[] = {0x00, 0x01, 0x7f, 0x80, 0xff, 0xfe, 0x0a, 0x12};
    int rounds = 1 + below(4);
    while (rounds--) {
        switch (below(9)) {
        case 0:  // bit flip
            if (!b.empty()) b[below(b.size())] ^= 1 << below(8);
            break;
        case 1:  // interesting byte (usually a length or tag)
            if (!b.empty()) b[below(b.size())] = interesting[below(sizeof(interesting))];
            break;
        case 2:  // random byte
            if (!b.empty()) b[below(b.size())] = rnd();
            break;
        case 3: {  // varint bomb: max-length or overlong varint at a random place
            static const Buf bombs[] = {
                {0xff, 0xff, 0xff, 0xff, 0x0f},
                {0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01},
                {0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01},
                {0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80},
                {0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x00},
                {0xff, 0xff, 0x03}, {0x80, 0x01}, {0xff, 0x7f}};
            const Buf& x = bombs[below(sizeof(bombs) / sizeof(bombs[0]))];
            size_t at = below(b.size() + 1);
            if (below(2) && at < b.size()) {  // overwrite instead of insert
                for (size_t i = 0; i < x.size() && at + i < b.size(); i++) b[at + i] = x[i];
            } else {
                b.insert(b.begin() + at, x.begin(), x.end());
            }
            break;
        }
        case 4:  // truncate
            b.resize(below(b.size() + 1));
            break;
        case 5: {  // insert random bytes
            size_t n = 1 + below(8), at = below(b.size() + 1);
            for (size_t i = 0; i < n; i++) b.insert(b.begin() + at, (uint8_t)rnd());
            break;
        }
        case 6: {  // delete a run
            if (b.empty()) break;
            size_t at = below(b.size()), n = 1 + below(8);
            if (at + n > b.size()) n = b.size() - at;
            b.erase(b.begin() + at, b.begin() + at + n);
            break;
        }
        case 7: {  // repeat a chunk
            if (b.empty() || b.size() > 4096) break;
            size_t at = below(b.size()), n = 1 + below(b.size() - at);
            Buf c(b.begin() + at, b.begin() + at + n);
            b.insert(b.begin() + below(b.size() + 1), c.begin(), c.end());
            break;
        }
        case 8:  // 16-bit length in a QMI header or TLV: 0, 0xffff, or off by one
            if (b.size() >= 2) {
                size_t at = below(b.size() - 1);
                static const uint16_t l[] = {0, 1, 0xffff, 0x8000, 0x7fff};
                uint16_t x = l[below(5)];
                b[at] = x & 0xff;
                b[at + 1] = x >> 8;
            }
            break;
        }
    }
}

static std::string hex(const Buf& v) {
    std::string s;
    char t[3];
    for (uint8_t c : v) { snprintf(t, sizeof(t), "%02x", c); s += t; }
    return s;
}

// Run every parser the input could reach. The input sits in a heap block
// of exactly its size (malloc(0) for empty): ASan flags any overread.
static unsigned long sink;  // keeps results alive
static void feed(Kind k, const Buf& in) {
    size_t n = in.size();
    uint8_t* p = (uint8_t*)malloc(n ? n : 1);
    if (n) memcpy(p, in.data(), n);
    switch (k) {
    case kIndication: {
        Suid src;
        std::vector<RawEvent> evs;
        if (parseIndication(p, n, &src, &evs))
            for (auto& e : evs) {
                Sample s; ProxSample px; CalSample c;
                sink += decodeSensorEvent(e.payload, e.len, &s) + s.n;
                sink += decodeProxEvent(e.payload, e.len, &px);
                sink += decodeCalEvent(e.payload, e.len, &c);
                sink += decodePhysConfigRate(e.payload, e.len) > 0;
            }
        break;
    }
    case kSuid: {
        std::string dt; std::vector<Suid> v;
        parseSuidEvent(p, n, &dt, &v);
        sink += dt.size() + v.size();
        break;
    }
    case kAttrs: {
        Attrs a;
        parseAttrs(p, n, &a);
        sink += a.rates.size() + a.name.size();
        // a result later used by mapRate must not blow up either
        RateRequest r = mapRate(20000000, 1000000000, a.rates, 1000, 200000, true);
        sink += r.batchUs;
        break;
    }
    case kSensor: { Sample s; sink += decodeSensorEvent(p, n, &s) + s.n; break; }
    case kProx:   { ProxSample s; sink += decodeProxEvent(p, n, &s); break; }
    case kCal:    { CalSample s; sink += decodeCalEvent(p, n, &s) + s.nBias; break; }
    case kPhys:   sink += decodePhysConfigRate(p, n) > 0; break;
    case kAxis:   { AxisMap m; sink += m.parse(std::string((char*)p, n)); float i[3] = {1, 2, 3}, o[3]; m.apply(i, o); break; }
    case kQmi: {
        int sv[2];
        if (socketpair(AF_UNIX, SOCK_DGRAM, 0, sv)) { perror("socketpair"); exit(2); }
        if (n && write(sv[0], p, n) != (ssize_t)n) { perror("write"); exit(2); }
        QmiMessage m;
        if (receiveQmi(sv[1], &m)) {
            sink += m.type + m.payloads.size();
            for (auto& pl : m.payloads) {
                Suid src;
                std::vector<RawEvent> evs;
                sink += parseIndication(pl.data(), pl.size(), &src, &evs);
            }
        }
        close(sv[0]);
        close(sv[1]);
        break;
    }
    default: break;
    }
    free(p);
}

// On a sanitizer abort, say which input did it (paste into ssc_core_test.cpp).
static Buf gLast;
static Kind gKind;
static uint64_t gSeed;
static void report() {
    fprintf(stderr, "ssc_core_fuzz: CRASH seed %llu kind %d input (%zu bytes) %s\n",
            (unsigned long long)gSeed, (int)gKind, gLast.size(), hex(gLast).c_str());
}
static void onSignal(int) { report(); _exit(1); }

int main(int argc, char** argv) {
    unsigned long iters = argc > 1 ? strtoul(argv[1], 0, 0) : 200000;
    uint64_t seed = argc > 2 ? strtoull(argv[2], 0, 0) : 1;
    rngState = gSeed = seed;
    __sanitizer_set_death_callback(report);
    signal(SIGABRT, onSignal);
    signal(SIGSEGV, onSignal);
    std::vector<Seed> sd = seeds();
    for (auto& s : sd) feed(s.kind, s.data);  // unmutated seeds first
    for (unsigned long i = 0; i < iters; i++) {
        const Seed& s = sd[below(sd.size())];
        Buf b = s.data;
        if (below(20) == 0) {  // now and then, pure noise
            b.resize(below(64));
            for (auto& c : b) c = rnd();
        } else {
            mutate(b);
        }
        Kind k = s.kind;
        if (below(10) == 0 && k != kQmi) k = (Kind)below(kAxis);  // cross-feed other parsers
        gLast = b;
        gKind = k;
        feed(k, b);
    }
    printf("ssc_core_fuzz: %lu inputs, seed %llu, no crash (%lu)\n", iters, (unsigned long long)seed, sink & 1);
    return 0;
}
