/*
 * doha on a mainline kernel (doha_android#189, M8a): play a tone and
 * record through the Android framework (AAudio -> AudioFlinger -> audio
 * HAL), from the shell, for unattended tests. tinyplay/tinycap talk to
 * ALSA directly and bypass all of that.
 *
 *   doha_audiotest play [-f HZ] [-a DBFS] [-n BEEPS] [-t ON_MS] [-p OFF_MS]
 *       Beeps of a sine (default 3 x 800 ms of 1 kHz at -20 dBFS, 400 ms
 *       apart, as #155's test tone), both channels, 48 kHz 16-bit stereo,
 *       usage MEDIA, so it is scaled by the music volume.
 *   doha_audiotest record SECONDS OUT.wav
 *       Records 48 kHz 16-bit stereo from the default input (built-in
 *       mic), streams it to OUT.wav.tmp and renames that over OUT.wav when
 *       done (refuses if the .tmp exists), and prints the RMS of each 100 ms block
 *       and the peak, per channel.
 *
 * Needs RECORD_AUDIO for "record": run it as root (adb root).
 */
#include <aaudio/AAudio.h>

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

#include <vector>

namespace {

constexpr int32_t kRate = 48000;
constexpr int32_t kChannels = 2;
constexpr int64_t kTimeoutNs = 2000000000LL;

int usage() {
    fprintf(stderr,
            "usage: doha_audiotest play [-f HZ] [-a DBFS] [-n BEEPS] [-t ON_MS] [-p OFF_MS]\n"
            "       doha_audiotest record SECONDS OUT.wav\n"
            "  -f 20..20000 (Hz, digits and one dot), -a -90..0 (dBFS), -n 1..1000,\n"
            "  -t 1..60000, -p 0..60000 (ms, digits only),\n"
            "  SECONDS 1..3600 (digits only)\n");
    return 2;
}

// Strict number parsing (as doha_proxinject's SECONDS): the whole string must
// be a number, no spaces, no sign other than a leading '-' when allowNeg, no
// exponent or hex, at most 9 integer digits, and (only when allowFrac) one
// '.' with 1..3 digits. atoi/atof turned "abc" into 0 and wrapped big values.
bool parseNum(const char* s, bool allowNeg, bool allowFrac, double lo, double hi, double* out) {
    if (!s) return false;
    const char* p = s;
    bool neg = false;
    if (allowNeg && *p == '-') { neg = true; p++; }
    int ni = 0;
    double v = 0;
    while (*p >= '0' && *p <= '9') { v = v * 10 + (*p - '0'); p++; ni++; }
    if (ni < 1 || ni > 9) return false;
    if (*p == '.') {
        if (!allowFrac) return false;
        p++;
        int nf = 0;
        double scale = 0.1;
        while (*p >= '0' && *p <= '9') { v += (*p - '0') * scale; scale /= 10; p++; nf++; }
        if (nf < 1 || nf > 3) return false;
    }
    if (*p != '\0') return false;
    if (neg) v = -v;
    if (v < lo || v > hi) return false;
    *out = v;
    return true;
}

bool parseInt(const char* s, int lo, int hi, int* out) {
    double d;
    if (!parseNum(s, false, false, lo, hi, &d)) return false;
    *out = (int)d;
    return true;
}

AAudioStream* openStream(aaudio_direction_t dir) {
    AAudioStreamBuilder* b = nullptr;
    if (AAudio_createStreamBuilder(&b) != AAUDIO_OK) return nullptr;
    AAudioStreamBuilder_setDirection(b, dir);
    AAudioStreamBuilder_setSampleRate(b, kRate);
    AAudioStreamBuilder_setChannelCount(b, kChannels);
    AAudioStreamBuilder_setFormat(b, AAUDIO_FORMAT_PCM_I16);
    AAudioStreamBuilder_setSharingMode(b, AAUDIO_SHARING_MODE_SHARED);
    AAudioStreamBuilder_setPerformanceMode(b, AAUDIO_PERFORMANCE_MODE_NONE);
    if (dir == AAUDIO_DIRECTION_OUTPUT) {
        AAudioStreamBuilder_setUsage(b, AAUDIO_USAGE_MEDIA);
        AAudioStreamBuilder_setContentType(b, AAUDIO_CONTENT_TYPE_MUSIC);
    } else {
        AAudioStreamBuilder_setInputPreset(b, AAUDIO_INPUT_PRESET_GENERIC);
    }
    AAudioStream* s = nullptr;
    aaudio_result_t r = AAudioStreamBuilder_openStream(b, &s);
    AAudioStreamBuilder_delete(b);
    if (r != AAUDIO_OK) {
        fprintf(stderr, "openStream: %s\n", AAudio_convertResultToText(r));
        return nullptr;
    }
    printf("stream: %s, device %d, %d Hz, %d ch, format %d, burst %d frames, buffer %d/%d\n",
           dir == AAUDIO_DIRECTION_OUTPUT ? "output" : "input", AAudioStream_getDeviceId(s),
           AAudioStream_getSampleRate(s), AAudioStream_getChannelCount(s),
           AAudioStream_getFormat(s), AAudioStream_getFramesPerBurst(s),
           AAudioStream_getBufferSizeInFrames(s), AAudioStream_getBufferCapacityInFrames(s));
    if (AAudioStream_getSampleRate(s) != kRate || AAudioStream_getChannelCount(s) != kChannels ||
        AAudioStream_getFormat(s) != AAUDIO_FORMAT_PCM_I16) {
        fprintf(stderr, "openStream: got another format than 48 kHz 16-bit stereo\n");
        AAudioStream_close(s);
        return nullptr;
    }
    return s;
}

int play(int argc, char** argv) {
    double freq = 1000, dbfs = -20;
    int beeps = 3, onMs = 800, offMs = 400;
    if (argc % 2) return usage();
    for (int i = 0; i + 1 < argc; i += 2) {
        const char* v = argv[i + 1];
        bool ok;
        if (!strcmp(argv[i], "-f")) ok = parseNum(v, false, true, 20, 20000, &freq);
        else if (!strcmp(argv[i], "-a")) ok = parseNum(v, true, true, -90, 0, &dbfs);
        else if (!strcmp(argv[i], "-n")) ok = parseInt(v, 1, 1000, &beeps);
        else if (!strcmp(argv[i], "-t")) ok = parseInt(v, 1, 60000, &onMs);
        else if (!strcmp(argv[i], "-p")) ok = parseInt(v, 0, 60000, &offMs);
        else ok = false;
        if (!ok) return usage();
    }
    // The signal is generated chunk by chunk while playing, so memory use
    // doesn't depend on its length (a buffer of the whole signal would be
    // up to 1000 x 60 s = 23 GB). Frame counts are int64: the total can pass
    // 2^31 frames (-n 1000 -t 60000 -p 60000 is ~5.8e9).
    const double amp = 32767.0 * pow(10.0, dbfs / 20.0);
    const int64_t onFrames = (int64_t)kRate * onMs / 1000, offFrames = (int64_t)kRate * offMs / 1000;
    const int64_t pad = kRate / 5;  // 200 ms of silence before and after
    const int64_t total = 2 * pad + beeps * onFrames + (beeps - 1) * offFrames;
    const int64_t period = onFrames + offFrames;
    const int64_t ramp = kRate / 200;  // 5 ms raised-cosine ramps: no clicks
    auto sample = [&](int64_t f) -> int16_t {
        const int64_t t = f - pad;
        if (t < 0) return 0;
        const int64_t i = t % period;
        if (t / period >= beeps || i >= onFrames) return 0;
        double env = 1.0;
        if (i < ramp) env = 0.5 - 0.5 * cos(M_PI * i / ramp);
        else if (onFrames - 1 - i < ramp) env = 0.5 - 0.5 * cos(M_PI * (onFrames - 1 - i) / ramp);
        return (int16_t)lrint(amp * env * sin(2 * M_PI * freq * i / kRate));
    };
    printf("play: %d x %d ms of %.0f Hz at %.1f dBFS, %d ms apart\n", beeps, onMs, freq, dbfs,
           offMs);
    AAudioStream* s = openStream(AAUDIO_DIRECTION_OUTPUT);
    if (!s) return 1;
    aaudio_result_t r = AAudioStream_requestStart(s);
    if (r != AAUDIO_OK) {
        fprintf(stderr, "requestStart: %s\n", AAudio_convertResultToText(r));
        AAudioStream_close(s);
        return 1;
    }
    std::vector<int16_t> pcm(kRate / 10 * kChannels);
    int64_t done = 0;
    while (done < total) {
        const int32_t chunk = (int32_t)std::min<int64_t>(total - done, kRate / 10);
        for (int32_t k = 0; k < chunk; k++)
            pcm[k * kChannels] = pcm[k * kChannels + 1] = sample(done + k);
        r = AAudioStream_write(s, pcm.data(), chunk, kTimeoutNs);
        if (r < 0) {
            fprintf(stderr, "write: %s\n", AAudio_convertResultToText(r));
            break;
        }
        if (r == 0) {
            fprintf(stderr, "write: timeout after %lld frames\n", (long long)done);
            break;
        }
        done += r;
    }
    // Let the buffered frames play out before stopping.
    AAudioStream_requestStop(s);
    aaudio_stream_state_t st = AAUDIO_STREAM_STATE_UNINITIALIZED;
    AAudioStream_waitForStateChange(s, AAUDIO_STREAM_STATE_STOPPING, &st, kTimeoutNs);
    printf("play: wrote %lld of %lld frames, xruns %d, state %s\n", (long long)done,
           (long long)total,
           AAudioStream_getXRunCount(s), AAudio_convertStreamStateToText(st));
    AAudioStream_close(s);
    return done == total ? 0 : 1;
}

void put16(uint8_t* p, uint16_t v) { p[0] = v & 0xff; p[1] = v >> 8; }
void put32(uint8_t* p, uint32_t v) { put16(p, v & 0xffff); put16(p + 2, v >> 16); }

// 44-byte canonical PCM WAV header for `bytes` of 48 kHz 16-bit stereo data.
void wavHeader(uint8_t* h, uint32_t bytes) {
    memcpy(h, "RIFF", 4); put32(h + 4, 36 + bytes); memcpy(h + 8, "WAVEfmt ", 8);
    put32(h + 16, 16); put16(h + 20, 1); put16(h + 22, kChannels); put32(h + 24, kRate);
    put32(h + 28, kRate * kChannels * 2); put16(h + 32, kChannels * 2); put16(h + 34, 16);
    memcpy(h + 36, "data", 4); put32(h + 40, bytes);
}

bool writeAll(int fd, const void* buf, size_t n) {
    const uint8_t* p = (const uint8_t*)buf;
    while (n > 0) {
        const ssize_t w = write(fd, p, n);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) return false;  // error, or a 0-byte write: no progress
        p += w;
        n -= (size_t)w;
    }
    return true;
}

int record(int argc, char** argv) {
    if (argc != 2) return usage();
    int seconds;
    if (!parseInt(argv[0], 1, 3600, &seconds)) return usage();
    const char* path = argv[1];

    // Capture goes to <out>.tmp as it arrives (RAM stays one chunk, a 1 h
    // recording is ~691 MB) and is renamed over <out> only when complete:
    // a bad path or a full disk fails before/while capturing instead of after
    // an hour, and a failed run leaves <out> untouched. The tmp is opened
    // before the stream. O_EXCL|O_NOFOLLOW: never reuse or follow anything
    // already there. fchmod: O_CREAT's mode is subject to umask.
    const std::string tmp = std::string(path) + ".tmp";
    const int fd = open(tmp.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (fd < 0) {
        if (errno == EEXIST) fprintf(stderr, "%s: exists already (stale or another recording?)\n", tmp.c_str());
        else perror(tmp.c_str());
        return 1;
    }
    auto fail = [&](const char* what) {
        fprintf(stderr, "%s: %s: %s\n", tmp.c_str(), what, strerror(errno));
        close(fd);
        unlink(tmp.c_str());
        return 1;
    };
    uint8_t hdr[44];
    wavHeader(hdr, 0);  // placeholder, sizes patched at the end
    if (!writeAll(fd, hdr, sizeof hdr)) return fail("write");

    AAudioStream* s = openStream(AAUDIO_DIRECTION_INPUT);
    if (!s) { close(fd); unlink(tmp.c_str()); return 1; }
    aaudio_result_t r = AAudioStream_requestStart(s);
    if (r != AAUDIO_OK) {
        fprintf(stderr, "requestStart: %s\n", AAudio_convertResultToText(r));
        AAudioStream_close(s);
        close(fd);
        unlink(tmp.c_str());
        return 1;
    }

    // Results as before: per channel the RMS of each full 100 ms block, and
    // the peak over the full blocks (a trailing partial block counts for
    // neither), computed as chunks arrive.
    constexpr int32_t kBlock = kRate / 10;
    const int32_t total = kRate * seconds;  // 172.8e6 frames max, fits int32
    std::vector<int16_t> pcm((size_t)kBlock * kChannels);
    std::string lines[kChannels];
    int peak[kChannels] = {};
    double sum[kChannels] = {};
    int blockPeak[kChannels] = {};
    int32_t inBlock = 0, done = 0;
    bool ioFailed = false;
    int ioErrno = 0;  // errno of the failed write; requestStop/close below may clobber errno
    while (done < total) {
        r = AAudioStream_read(s, pcm.data(), std::min<int32_t>(total - done, kBlock), kTimeoutNs);
        if (r < 0) {
            fprintf(stderr, "read: %s\n", AAudio_convertResultToText(r));
            break;
        }
        if (r == 0) {
            fprintf(stderr, "read: timeout after %d frames\n", done);
            break;
        }
        if (!writeAll(fd, pcm.data(), (size_t)r * kChannels * 2)) { ioFailed = true; ioErrno = errno; break; }
        for (int32_t i = 0; i < r; i++) {
            for (int c = 0; c < kChannels; c++) {
                const int v = pcm[(size_t)i * kChannels + c];
                sum[c] += (double)v * v;
                blockPeak[c] = std::max(blockPeak[c], std::abs(v));
            }
            if (++inBlock == kBlock) {
                for (int c = 0; c < kChannels; c++) {
                    lines[c] += " " + std::to_string(lrint(sqrt(sum[c] / kBlock)));
                    peak[c] = std::max(peak[c], blockPeak[c]);
                    sum[c] = 0;
                    blockPeak[c] = 0;
                }
                inBlock = 0;
            }
        }
        done += r;
    }
    AAudioStream_requestStop(s);
    printf("record: read %d of %d frames, xruns %d\n", done, total, AAudioStream_getXRunCount(s));
    AAudioStream_close(s);
    if (ioFailed) { errno = ioErrno; return fail("write"); }

    // Patch the sizes (at most 3600 s x 192000 B/s = 691 MB, well inside the
    // 32-bit WAV fields), then make it durable before it replaces <out>.
    const uint32_t bytes = (uint32_t)done * kChannels * 2;
    wavHeader(hdr, bytes);
    if (pwrite(fd, hdr, sizeof hdr, 0) != (ssize_t)sizeof hdr) return fail("header write");
    if (fchmod(fd, 0644) != 0) return fail("fchmod");
    if (fsync(fd) != 0) return fail("fsync");
    if (close(fd) != 0) { unlink(tmp.c_str()); fprintf(stderr, "%s: close: %s\n", tmp.c_str(), strerror(errno)); return 1; }
    if (rename(tmp.c_str(), path) != 0) {
        fprintf(stderr, "rename %s -> %s: %s\n", tmp.c_str(), path, strerror(errno));
        unlink(tmp.c_str());
        return 1;
    }

    for (int c = 0; c < kChannels; c++)
        printf("record: channel %d peak %d, rms per 100 ms:%s\n", c, peak[c], lines[c].c_str());
    return done == total ? 0 : 1;
}

}  // namespace

int main(int argc, char** argv) {
    setvbuf(stdout, nullptr, _IONBF, 0);
    if (argc >= 2 && !strcmp(argv[1], "play")) return play(argc - 2, argv + 2);
    if (argc >= 2 && !strcmp(argv[1], "record")) return record(argc - 2, argv + 2);
    return usage();
}
