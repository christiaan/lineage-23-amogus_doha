// Host test of gatekeeper/tz_child.h and tz_forward.h (doha_android#130): what a PIN check can
// be held up by, and what happens to the HAL's process when the child hangs or
// dies. gatekeeper_tz_run() is a fake here; the real one has its own tests in
// qcom-open-daemons, daemons/gatekeeper-tz.
// Run by gatekeeper-tz-child-test.sh.
#include <fcntl.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <time.h>

#include <gatekeeper_tz.h>

static_assert(sizeof(gatekeeper_tz_job) == 16 + GATEKEEPER_TZ_MAX_SECRET);
static_assert(offsetof(gatekeeper_tz_job, secret_len) == 4);
static_assert(offsetof(gatekeeper_tz_job, challenge) == 8);
static_assert(offsetof(gatekeeper_tz_job, secret) == 16);

#include "tz_forward.h"

enum Mode { ECHO, HANG, DIE, ERROR, CRASH_ON_JOB };
static Mode mode;
static int report[2];  // what the child saw, to the test
static int starts[2];  // a byte for each start of the child

extern "C" void gatekeeper_tz_run(int jobs_fd, int token_fd) {
    char name[16] = "";
    prctl(PR_GET_NAME, name);
    if (strcmp(name, "gatekeeper-tz") != 0 || fcntl(token_fd, F_GETFD) < 0) abort();
    // Before it has seen anything
    rlimit core;
    struct sigaction abrt;
    if (prctl(PR_GET_DUMPABLE) != 0 || getrlimit(RLIMIT_CORE, &core) != 0 || core.rlim_cur != 0 ||
        core.rlim_max != 0 || sigaction(SIGABRT, nullptr, &abrt) != 0 ||
        abrt.sa_handler != SIG_DFL) {
        puts("FAIL the child can be dumped");
        fflush(stdout);
        _exit(1);
    }
    if (write(starts[1], "s", 1) != 1) abort();
    if (mode == DIE) abort();
    if (mode == ERROR) _exit(1);
    char buf[1024];
    while (mode == HANG) pause();
    for (;;) {
        const ssize_t n = recv(jobs_fd, buf, sizeof(buf), 0);
        if (n <= 0) _exit(0);
        if (mode == CRASH_ON_JOB) abort();
        if (write(report[1], buf, n) != n) abort();
    }
}

static int failed;
#define CHECK(x) \
    do { \
        if (!(x)) printf("FAIL line %d: %s\n", __LINE__, #x), failed++; \
    } while (0)

static double now() {
    timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

static int token_socket() { return socket(AF_UNIX, SOCK_SEQPACKET, 0); }

// AOSP's device, as far as TzForward sees it
struct Status {
    bool ok;
    bool isOk() const { return ok; }
};
struct Response {
    int statusCode;
};
struct Device {
    static constexpr int STATUS_REENROLL = 1, STATUS_OK = 0, ERROR_RETRY_TIMEOUT = -2;
    explicit Device(int) {}
    virtual ~Device() = default;
    virtual Status verify(int32_t, int64_t, const std::vector<uint8_t>&,
                          const std::vector<uint8_t>&, Response* rsp) {
        rsp->statusCode = code;
        return {ok};
    }
    virtual Status enroll(const std::vector<uint8_t>&) { return {true}; }
    virtual Status deleteUser(int32_t) { return {true}; }
    virtual Status deleteAllUsers() { return {true}; }
    bool ok = true;
    int code = STATUS_OK;
};
static std::string fps_id, modules;
static std::string property(const char* name) {
    return !strcmp(name, "ro.vendor.hw.fps_id")   ? fps_id
           : !strcmp(name, "vendor.doha.fp.modules") ? modules
                                                     : "?";
}
static int logged;

static void test_forward() {
    mode = ECHO;
    doha::TzChild c;
    CHECK(c.start(token_socket()));
    doha::TzForward<Device, Status, Response> d(0, c, property, [](int e) { logged = e; });
    Device& base = d;
    const std::vector<uint8_t> secret(32, 0x42), handle(58, 1);
    gatekeeper_tz_job j;
    // How many bytes the child got for this check; 0: nothing. The marker
    // after it shows that nothing came, without waiting for a time to pass.
    auto check = [&](int64_t challenge, bool ok, int code) -> ssize_t {
        d.ok = ok, d.code = code;
        Response r{99};
        const Status s = base.verify(10, challenge, handle, secret, &r);
        CHECK(s.ok == ok && r.statusCode == code);  // Android's answer, untouched
        CHECK(c.offer(0, 0xeeee, handle.data(), 0) == 0);
        ssize_t got = 0;
        for (int i = 0; i < 5000; i++) {
            // A pipe has no message borders: header first, then the secret
            gatekeeper_tz_job n;
            if (read(report[0], &n, 16) != 16) {
                usleep(1000);
                continue;
            }
            if (n.challenge == 0xeeee) return got;
            if (n.secret_len) CHECK(read(report[0], n.secret, n.secret_len) == n.secret_len);
            got += 16 + n.secret_len;
            j = n;
        }
        CHECK(!"the marker came");
        return -1;
    };
    fps_id = "fpc", modules = "1";
    CHECK(check(7, true, Device::STATUS_OK) == 48);
    CHECK(j.uid == 10 && j.challenge == 7 && memcmp(j.secret, secret.data(), 32) == 0);
    CHECK(check(8, true, Device::STATUS_REENROLL) == 48);
    CHECK(check(0, true, Device::STATUS_OK) == 0);   // a plain unlock
    // The wrong PIN is an error, and the response then still has its zeros
    CHECK(check(9, false, Device::STATUS_OK) == 0);
    CHECK(check(9, true, Device::ERROR_RETRY_TIMEOUT) == 0);
    for (const char* other : {"failed", ""}) {
        modules = other;
        CHECK(check(10, true, Device::STATUS_OK) == 0);
    }
    modules = "1";
    for (const char* other : {"egis", "none", ""}) {
        fps_id = other;
        CHECK(check(11, true, Device::STATUS_OK) == 0);
    }
    fps_id = "fpc";
    base.enroll(secret);
    base.deleteUser(10);
    base.deleteAllUsers();
    CHECK(check(0, true, Device::STATUS_OK) == 0);  // none of them was sent
    CHECK(logged == 0);

    doha::TzChild none;  // no child: logged, and the answer is the same
    doha::TzForward<Device, Status, Response> e(0, none, property, [](int e) { logged = e; });
    Response r{99};
    CHECK(e.verify(0, 7, handle, secret, &r).ok && r.statusCode == Device::STATUS_OK);
    CHECK(logged == ENOTCONN);
}

static int count_starts() {
    char b[64];
    const ssize_t n = read(starts[0], b, sizeof(b));
    return n > 0 ? n : 0;
}

int main() {
    alarm(30);  // a test that hangs is a failure
    uint8_t secret[300];
    for (size_t i = 0; i < sizeof(secret); i++) secret[i] = i * 7;
    if (pipe2(report, O_NONBLOCK) != 0 || pipe2(starts, O_NONBLOCK) != 0) return 2;

    {  // what arrives
        mode = ECHO;
        doha::TzChild c;
        CHECK(c.start(token_socket()));
        gatekeeper_tz_job j;
        auto next = [&]() -> ssize_t {
            for (int i = 0; i < 2000; i++) {
                const ssize_t n = read(report[0], &j, sizeof(j));
                if (n > 0) return n;
                usleep(1000);
            }
            return -1;
        };
        CHECK(c.offer(10, 0x1122334455667788, secret, 32) == 0);
        CHECK(next() == 48);
        CHECK(j.uid == 10 && j.secret_len == 32 && j.challenge == 0x1122334455667788);
        CHECK(memcmp(j.secret, secret, 32) == 0);
        CHECK(c.offer(0, 5, secret, 256) == 0);
        CHECK(next() == 272);
        CHECK(c.offer(0, 5, secret, 257) == EMSGSIZE);
    }
    test_forward();
    {  // TrustZone hangs, and the child with it: never a wait
        mode = HANG;
        doha::TzChild c;
        CHECK(c.start(token_socket()));
        double worst = 0;
        int full = 0;
        for (int i = 0; i < 20000; i++) {
            const double t = now();
            const int e = c.offer(0, i + 1, secret, 32);
            const double took = now() - t;
            if (took > worst) worst = took;
            CHECK(e == 0 || e == EAGAIN);
            full += e == EAGAIN;
        }
        printf("child hangs: 20000 offers, %d refused, the slowest took %.3f ms\n", full, worst);
        CHECK(full > 0);
        CHECK(worst < 100);  // a loaded PC's scheduler; a wait would be for ever
    }
    // It dies each time, by a signal or with an error: started again three
    // times and no more, and the HAL's process goes on, without a zombie.
    for (Mode m : {DIE, ERROR}) {
        count_starts();
        mode = m;
        doha::TzChild c;
        CHECK(c.start(token_socket()));
        int e = 0;
        double worst = 0;
        for (int i = 0; i < 5000 && e != EPIPE; i++) {
            const double t = now();
            e = c.offer(0, 1, secret, 32);
            const double took = now() - t;
            if (took > worst) worst = took;
            usleep(1000);
        }
        CHECK(e == EPIPE);
        CHECK(worst < 100);
        CHECK(count_starts() == 1 + doha::TzChild::kRestarts);
        CHECK(waitpid(-1, nullptr, WNOHANG) <= 0);
    }
    {  // one crash: the next check gets to a new child
        mode = CRASH_ON_JOB;
        doha::TzChild c;
        CHECK(c.start(token_socket()));
        int n = 0;
        for (int i = 0; i < 5000 && n < 2; i++) {
            if (i == 0) CHECK(c.offer(0, 1, secret, 32) == 0);
            n += count_starts();
            usleep(1000);
        }
        CHECK(n == 2);
        CHECK(c.offer(0, 2, secret, 32) == 0);
        for (int i = 0; i < 5000 && n < 3; i++, usleep(1000)) n += count_starts();
        CHECK(n == 3);
    }
    {  // the HAL's process ends: so do both of the child, and nothing starts
        mode = ECHO;
        count_starts();
        int alive[2];
        CHECK(pipe(alive) == 0);
        const pid_t hal = fork();
        if (hal == 0) {
            doha::TzChild c;
            c.start(token_socket());
            while (count_starts() == 0) usleep(1000);
            _exit(0);
        }
        close(alive[1]);
        char b;
        CHECK(read(alive[0], &b, 1) == 0);  // the end of the last one that has it
        CHECK(count_starts() == 0);
        close(alive[0]);
    }
    {  // no socket from init: no child, and nothing else
        doha::TzChild c;
        CHECK(!c.start(-1));
        CHECK(c.offer(0, 1, secret, 32) == ENOTCONN);
    }
    signal(SIGTERM, SIG_IGN);
    kill(0, SIGTERM);  // the hanging child
    puts(failed ? "FAILED" : "all passed");
    return failed != 0;
}
