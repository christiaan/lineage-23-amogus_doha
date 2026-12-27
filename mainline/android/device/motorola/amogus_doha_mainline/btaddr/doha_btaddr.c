/*
 * doha_btaddr: give the Bluetooth controller its BD address (doha_android#182).
 *
 * doha's WCN3950 doesn't store an address: the NVM file carries a
 * placeholder, so hci_qca registers hci0 *unconfigured* (no
 * local-bd-address in the DT). The kernel's mgmt interface leaves
 * unconfigured controllers out of READ_INDEX_LIST and INDEX_ADDED, so
 * the generic Bluetooth HAL (android.hardware.bluetooth-service.default)
 * would wait for hci0 forever. Motorola's bootloader passes each phone's
 * own address on the command line (androidboot.btmacaddr=, i.e.
 * ro.boot.btmacaddr; the rc file passes it as the argument, because
 * SELinux keeps that property from vendor services); this sets it with
 * MGMT_OP_SET_PUBLIC_ADDRESS, as "btmgmt public-addr" or postmarketOS's
 * bootmac do. The kernel then marks hci0 configured and programs the
 * address at every power-on (hci_qca downloads the firmware again each
 * time). Nothing is written to
 * the phone's storage. Same steps as bt_up() in mainline/initramfs/init.c
 * (#152). docs/mainline/BLUETOOTH.md, "BD address" and "Android".
 *
 * Exit status 0 when the controller is configured (by us or already),
 * 1 otherwise; it is a oneshot service, so a failure doesn't loop.
 */
#define LOG_TAG "doha_btaddr"

#include <ctype.h>
#include <errno.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include <log/log.h>

/* <net/bluetooth/{bluetooth,hci_sock,mgmt}.h> aren't in bionic's UAPI */
#define BTPROTO_HCI 1
#define HCI_CHANNEL_CONTROL 3
#define HCI_DEV_NONE 0xffff
#define MGMT_INDEX_NONE 0xffff
#define MGMT_EV_CMD_COMPLETE 0x0001
#define MGMT_EV_CMD_STATUS 0x0002
#define MGMT_OP_READ_INDEX_LIST 0x0003
#define MGMT_OP_READ_UNCONF_INDEX_LIST 0x0036
#define MGMT_OP_SET_PUBLIC_ADDRESS 0x0039

struct sockaddr_hci {
    sa_family_t hci_family;
    unsigned short hci_dev;
    unsigned short hci_channel;
};

/* hci0 registers ~1.1 s after the kernel starts and finishes its setup
 * (firmware download) by ~2.1 s; this runs at early-boot, much later. */
#define WAIT_SECONDS 30

static int64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

/* "AA:BB:CC:DD:EE:FF" -> a[] little endian (a[5] = AA), as the kernel
 * wants it. Returns 0 if valid, -1 if not: exactly 17 characters, hex
 * digits and colons only (sscanf's %x would take a leading space or sign,
 * and a CR/LF or trailing text would shift the length), not all zero,
 * not broadcast, and not a multicast address (low bit of the first byte:
* a public device address is unicast). */
static int parse_addr(const char* s, uint8_t a[6]) {
    unsigned int b[6];
    int n = -1, i;

    if (strlen(s) != 17) return -1;
    for (i = 0; i < 17; i++) {
        if (i % 3 == 2 ? s[i] != ':' : !isxdigit((unsigned char)s[i])) return -1;
    }
    if (sscanf(s, "%2x:%2x:%2x:%2x:%2x:%2x%n", &b[0], &b[1], &b[2], &b[3], &b[4], &b[5], &n) !=
                6 ||
        n != 17)
        return -1;
    for (i = 0; i < 6; i++) a[5 - i] = (uint8_t)b[i];
    /* all-zero is refused; the multicast bit is not checked: a BD_ADDR has none, and
     * neither the kernel, LineageOS nor initramfs init.c refuse it (review of PR 855) */
    return (b[0] | b[1] | b[2] | b[3] | b[4] | b[5]) ? 0 : -1;
}

/*
 * One mgmt command. Returns the mgmt status (0 = success) or -errno /
 * -ETIMEDOUT; the reply parameters after opcode+status go to rsp.
 * Other events on the socket (index added/removed, ...) are skipped.
 */
static int mgmt(int s, uint16_t op, uint16_t index, const void* p, int plen, uint8_t* rsp,
                int rsplen, int* got) {
    uint8_t b[512];
    int64_t end = now_ms() + 3000;
    int n;

    if (got) *got = 0;
    if (plen < 0 || plen > (int)sizeof(b) - 6) return -EINVAL;
    b[0] = op & 0xff;
    b[1] = op >> 8;
    b[2] = index & 0xff;
    b[3] = index >> 8;
    b[4] = plen & 0xff;
    b[5] = plen >> 8;
    if (plen) memcpy(b + 6, p, plen);
    if (write(s, b, 6 + plen) != 6 + plen) return -errno;
    for (;;) {
        struct pollfd pfd = {.fd = s, .events = POLLIN};
        int64_t left = end - now_ms();
        uint16_t ev, eidx, eop;

        if (left <= 0) return -ETIMEDOUT;
        n = poll(&pfd, 1, (int)left);
        if (n < 0 && errno != EINTR) return -errno;
        if (n <= 0) continue;
        n = read(s, b, sizeof(b));
        if (n < 0 && errno != EINTR && errno != EAGAIN) return -errno; /* no busy loop */
        if (n < 9) continue;
        ev = b[0] | b[1] << 8;
        eidx = b[2] | b[3] << 8;
        eop = b[6] | b[7] << 8;
        if ((ev != MGMT_EV_CMD_COMPLETE && ev != MGMT_EV_CMD_STATUS) || eidx != index || eop != op)
            continue;
        /* b[4..5] is the event's parameter length: it must fit what we read */
        if ((b[4] | b[5] << 8) != n - 6) continue;
        if (rsp && n > 9) {
            int c = n - 9 < rsplen ? n - 9 : rsplen;
            memcpy(rsp, b + 9, c);
            if (got) *got = c;
        }
        return b[8];
    }
}

/* Lowest controller index in a READ_(UNCONF_)INDEX_LIST reply, -1 if none,
 * -2 if the command itself failed (timeout, error status). */
static int first_index(int s, uint16_t op) {
    uint8_t rsp[2 + 2 * 16] = {0};
    int got = 0;
    int r = mgmt(s, op, MGMT_INDEX_NONE, NULL, 0, rsp, sizeof(rsp), &got);
    int i, count, best = -1;

    if (r) return -2;
    if (got < 2) return -1;
    count = rsp[0] | rsp[1] << 8;
    /* only entries that were in the reply: the rest of rsp is zeros */
    for (i = 0; i < count && i < 16 && 2 + 2 * i + 2 <= got; i++) {
        int idx = rsp[2 + 2 * i] | rsp[3 + 2 * i] << 8;
        if (best < 0 || idx < best) best = idx;
    }
    return best;
}

int main(int argc, char** argv) {
    const char* arg = argc > 1 ? argv[1] : "";
    uint8_t addr[6];
    struct sockaddr_hci sa = {
            .hci_family = AF_BLUETOOTH,
            .hci_dev = HCI_DEV_NONE,
            .hci_channel = HCI_CHANNEL_CONTROL,
    };
    int64_t end = now_ms() + WAIT_SECONDS * 1000;
    int s, idx, r;

    /* The address isn't logged: it identifies the phone. */
    if (parse_addr(arg, addr)) {
        ALOGE("ro.boot.btmacaddr missing or invalid (%zu chars); hci0 stays unconfigured",
              strlen(arg));
        return 1;
    }

    s = socket(PF_BLUETOOTH, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI);
    if (s < 0) {
        ALOGE("Bluetooth socket: %s", strerror(errno));
        return 1;
    }
    /* The control channel is only "trusted" (may change settings) with
     * CAP_NET_ADMIN, which the rc file grants. */
    if (bind(s, (struct sockaddr*)&sa, sizeof(sa)) < 0) {
        ALOGE("bind mgmt channel: %s", strerror(errno));
        close(s);
        return 1;
    }

    for (;;) {
        idx = first_index(s, MGMT_OP_READ_UNCONF_INDEX_LIST);
        if (idx >= 0) break;
        if ((r = first_index(s, MGMT_OP_READ_INDEX_LIST)) >= 0) {
            /* e.g. a future bootloader or DT that sets local-bd-address */
            ALOGI("hci%d is already configured, nothing to do", r);
            close(s);
            return 0;
        }
        if (now_ms() > end) {
            ALOGE("no Bluetooth controller after %d s", WAIT_SECONDS);
            close(s);
            return 1;
        }
        usleep(500 * 1000);
    }

    r = mgmt(s, MGMT_OP_SET_PUBLIC_ADDRESS, (uint16_t)idx, addr, sizeof(addr), NULL, 0, NULL);
    if (r) {
        ALOGE("hci%d: set public address failed: %d", idx, r);
        close(s);
        return 1;
    }
    /* The kernel now powers the controller on once to program the address
     * (another firmware download, ~0.5 s) and then lists it as configured. */
    while (now_ms() < end && first_index(s, MGMT_OP_READ_UNCONF_INDEX_LIST) == idx)
        usleep(200 * 1000);
    /* a failed command (-2) is not "configured" either */
    r = first_index(s, MGMT_OP_READ_UNCONF_INDEX_LIST);
    if (r == idx || r == -2) {
        ALOGE("hci%d: public address set, but the controller is still unconfigured", idx);
        close(s);
        return 1;
    }
    ALOGI("hci%d: public address set from ro.boot.btmacaddr, controller configured", idx);
    close(s);
    return 0;
}
