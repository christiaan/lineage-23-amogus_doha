// SPDX-License-Identifier: Apache-2.0
//
// The child process in which the TrustZone half of the Gatekeeper HAL runs
// (doha_android#130; qcom-open-daemons, daemons/gatekeeper-tz). Plain POSIX,
// so that mainline/tests/gatekeeper-tz-child-test.sh can test it on a PC.
#pragma once

#include <errno.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

#include <initializer_list>

#include <gatekeeper_tz.h>

namespace doha {

// The child is two processes: one that does the work and has the secrets, and
// a second one with a single thread that starts it again after a crash. The
// HAL itself couldn't: its own threads may hold any lock when it forks, and it
// would have secrets to copy.
class TzChild {
  public:
    // After so many crashes no finger can be added until the next boot.
    static constexpr int kRestarts = 3;

    // Makes the child. To be called before this process has a second thread
    // or a secret: the child is a copy of it. `token_fd` is init's listening
    // socket for the fingerprint HAL; the child gets it. False: no child,
    // and every offer() is ignored.
    bool start(int token_fd) {
        int pair[2];
        if (token_fd < 0) return false;
        if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, pair) != 0) {
            close(token_fd);
            return false;
        }
        // Nobody waits for the child: the kernel removes it when it ends.
        signal(SIGCHLD, SIG_IGN);
        const pid_t pid = fork();
        if (pid == 0) {
            close(pair[0]);
            harden();
            prctl(PR_SET_NAME, "gatekeeper-tz-w");
            watch(pair[1], token_fd);
        }
        close(pair[1]);
        close(token_fd);
        if (pid < 0) {
            close(pair[0]);
            return false;
        }
        fd_ = pair[0];
        return true;
    }

    // Tells the child about a PIN check that succeeded, without waiting for
    // anything. Returns 0 or an errno: EAGAIN if a hanging child has left the
    // socket full, EPIPE if it is gone for good.
    int offer(uint32_t uid, uint64_t challenge, const uint8_t* secret, size_t len) {
        if (fd_ < 0) return ENOTCONN;
        gatekeeper_tz_job job;
        memset(&job, 0, sizeof(job));
        if (len > sizeof(job.secret)) return EMSGSIZE;
        job.uid = uid;
        job.challenge = challenge;
        job.secret_len = static_cast<uint32_t>(len);
        memcpy(job.secret, secret, len);
        const size_t size = offsetof(gatekeeper_tz_job, secret) + job.secret_len;
        const ssize_t sent = send(fd_, &job, size, MSG_DONTWAIT | MSG_NOSIGNAL);
        const int error = sent < 0 ? errno : 0;
        memset(&job, 0, sizeof(job));
        // Keeps the compiler from dropping that memset
        __asm__ __volatile__("" : : "r"(&job) : "memory");
        return error;
    }

  private:
    // No other process may read this one's memory, and no crash may write it
    // to a file. Both processes, as a fork copies all of it.
    static void harden() {
        signal(SIGCHLD, SIG_DFL);
        prctl(PR_SET_DUMPABLE, 0);
        const rlimit none = {0, 0};
        setrlimit(RLIMIT_CORE, &none);
        // Bionic's handlers make the process dumpable again and let
        // crash_dump write registers and the memory near them to a tombstone.
        for (int s : {SIGABRT, SIGBUS, SIGFPE, SIGILL, SIGSEGV, SIGSTKFLT, SIGSYS, SIGTRAP}) {
            signal(s, SIG_DFL);
        }
    }

    // Status 0 means that the HAL has closed its end, so nobody needs a child.
    [[noreturn]] static void watch(int jobs_fd, int token_fd) {
        for (int starts = 0; starts <= kRestarts; starts++) {
            const pid_t pid = fork();
            if (pid < 0) break;
            if (pid == 0) {
                prctl(PR_SET_NAME, "gatekeeper-tz");
                gatekeeper_tz_run(jobs_fd, token_fd);
            }
            int status = 0;
            pid_t r;
            do {
                r = waitpid(pid, &status, 0);
            } while (r < 0 && errno == EINTR);
            if (r != pid) break;
            if (WIFEXITED(status) && WEXITSTATUS(status) == 0) _exit(0);
        }
        _exit(1);
    }

    int fd_ = -1;
};

}  // namespace doha
