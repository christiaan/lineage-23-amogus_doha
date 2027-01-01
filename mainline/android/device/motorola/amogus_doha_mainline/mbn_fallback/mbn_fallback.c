/*
 * mbn_fallback: give SIMs without a carrier profile a modem profile
 * with IMS (VoLTE) on. Mainline version (doha_android#240) of the service of the
 * same name in our LineageOS build (doha_android#61, doha-lineage
 * patches/device/motorola/amogus_doha.patch); the QRTR and QMI code is that
 * version's.
 *
 * The modem selects a carrier MBN (modem configuration) by matching the
 * SIM's IIN and PLMN against lists in each MBN's trailer. A SIM that
 * matches nothing (every SIM on operator B's network, VOLTE-PLAN.md)
 * gets the generic EMEA_APAC_SUPER, which has
 * /nv/item_files/ims/IMS_enable = 0, so there's no VoLTE. The MBNs are
 * signed, so they can't be edited. This selects and activates another MBN
 * with IMS on over the modem's PDC service (QMI 0x24 on QRTR).
 *
 * It switches only when all of these hold, else it changes nothing:
 * - the SIM in slot 1 is in the table below;
 * - the active MBN is the generic one;
 * - it hasn't tried to switch yet this boot;
 * - the radio service serves IMS data (QRTR service 770): the modem asks
 *   there for its IMS connection, so without it the switch gains nothing;
 * - the modem has no call. What activating does to a call isn't known;
 * - persist.vendor.doha.mbn_fallback is 1.
 *
 * What differs from the LineageOS version: at most one switch per boot (it
 * allows one per SIM and target); no switch back for a foreign SIM (here a
 * reboot does that: the modem's storage is a copy in rmtfs's memory); a
 * list of networks instead of a country with exceptions; the checks for a
 * call, for service 770 and of the result; the off switch. The start on
 * persist.vendor.radio.mcfg_version is gone: only QCRIL sets that.
 *
 * Run as a oneshot service from init on SIM changes; see doha_mbn_fallback.rc and
 * docs/mainline/VOLTE-PLAN.md section 11.
 */

#include <errno.h>
#include <poll.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/system_properties.h>
#include <time.h>
#include <unistd.h>

#include <linux/qrtr.h>

#ifndef AF_QIPCRTR
#define AF_QIPCRTR 42
#endif

#ifdef MBN_FALLBACK_NO_LIBLOG
#define LOGI(...) do { fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } while (0)
#define LOGE(...) LOGI(__VA_ARGS__)
#else
#include <android/log.h>
#define LOG_TAG "mbn_fallback"
#define LOGI(...) do { __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__); if (verbose) { fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } } while (0)
#define LOGE(...) do { __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__); if (verbose) { fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } } while (0)
#endif

static int verbose;

/* The off switch (device.mk sets 1), and the one switch tried this boot. */
#define ENABLE_PROP "persist.vendor.doha.mbn_fallback"
#define TRIED_PROP "vendor.doha.mbn_fallback"

#define PDC_SERVICE 0x24
#define VOICE_SERVICE 0x09
#define IMS_DATA_SERVICE 770 /* served by radio-hal-open */

#define PDC_GET_SELECTED_CONFIG 0x22
#define PDC_SET_SELECTED_CONFIG 0x23
#define PDC_ACTIVATE_CONFIG 0x27
#define VOICE_GET_ALL_CALL_INFO 0x2f

#define QMI_REQUEST 0x00
#define QMI_RESPONSE 0x02
#define QMI_INDICATION 0x04

#define PDC_CONFIG_SOFTWARE 1

#define QMI_ERR_NOT_PROVISIONED 0x0010
/* Get All Call Info without a call (radio-hal-open's means_no_calls) */
#define QMI_ERR_NO_ENTRY 0x0032
#define QMI_ERR_OUT_OF_CALL 0x000f

#define TIMEOUT_MS 10000

/* Seconds. A call can't be interrupted, so waiting for its end is long. */
#define IMS_DATA_WAIT 30
#define CALL_WAIT (60 * 60)
#define CALL_POLL 5
#define AFTER_CALL 30 /* the other side may call back, e.g. 112 */
#define VERIFY_WAIT 60

#define SUPER_MBN "emea_apac_super.mbn"

/*
 * SIM networks (MCC + MNC) without an MBN of their own, and the MBN to use.
 * Only tested ones. SIMs that have their own MBN must not be here: the
 * modem selects those itself. A network here must also be in
 * persist.vendor.radio.open.ims_plmn (device.mk), or the radio service refuses
 * the IMS connection.
 *
 * Public copy: 20498 is only a placeholder for operator B's code. Put your own
 * operator's here if its SIMs get the generic MBN; until then this does nothing.
 * Operator B: CARRIER_B gave IMS registration and VoLTE calls on our
 * LineageOS build (doha_android#61, 2026-11-14 and -26).
 */
static const struct fallback {
    const char *plmn;
    const char *mbn;
} fallbacks[] = {
    { "20498", "carrier_b.mbn" },
};

struct qmi_conn {
    int fd;
    struct sockaddr_qrtr srv;
    unsigned int service;
    uint16_t txn;
};

/* ---- QRTR / QMI plumbing ---- */

static long now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}

static int qrtr_recv(int fd, void *buf, size_t len, struct sockaddr_qrtr *from, long deadline)
{
    for (;;) {
        long left = deadline - now_ms();
        if (left <= 0)
            return -ETIMEDOUT;
        struct pollfd p = { .fd = fd, .events = POLLIN };
        int r = poll(&p, 1, (int)left);
        if (r < 0) {
            if (errno == EINTR)
                continue;
            return -errno;
        }
        if (r == 0)
            return -ETIMEDOUT;
        socklen_t sl = sizeof(*from);
        ssize_t n = recvfrom(fd, buf, len, 0, (struct sockaddr *)from, &sl);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            return -errno;
        }
        return (int)n;
    }
}

/* Find `service` on QRTR and open a socket for it. Returns 0, or -1. */
static int qmi_open(struct qmi_conn *c, unsigned int service)
{
    memset(c, 0, sizeof(*c));
    c->service = service;
    c->txn = 1;
    c->fd = socket(AF_QIPCRTR, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (c->fd < 0) {
        LOGE("socket(AF_QIPCRTR): %s", strerror(errno));
        return -1;
    }

    struct sockaddr_qrtr local;
    socklen_t sl = sizeof(local);
    if (getsockname(c->fd, (struct sockaddr *)&local, &sl) < 0) {
        LOGE("getsockname: %s", strerror(errno));
        return -1;
    }

    struct qrtr_ctrl_pkt pkt;
    memset(&pkt, 0, sizeof(pkt));
    pkt.cmd = QRTR_TYPE_NEW_LOOKUP;
    pkt.server.service = service;
    pkt.server.instance = 0; /* any version and instance */

    struct sockaddr_qrtr ctrl = local;
    ctrl.sq_port = QRTR_PORT_CTRL;
    if (sendto(c->fd, &pkt, sizeof(pkt), 0, (struct sockaddr *)&ctrl, sizeof(ctrl)) < 0) {
        LOGE("QRTR lookup: %s", strerror(errno));
        return -1;
    }

    long deadline = now_ms() + TIMEOUT_MS;
    for (;;) {
        struct qrtr_ctrl_pkt in;
        struct sockaddr_qrtr from;
        int n = qrtr_recv(c->fd, &in, sizeof(in), &from, deadline);
        if (n < 0) {
            LOGE("QRTR lookup of service %u: %s", service, strerror(-n));
            return -1;
        }
        if (from.sq_port != QRTR_PORT_CTRL || n < (int)sizeof(in))
            continue;
        if (in.cmd != QRTR_TYPE_NEW_SERVER)
            continue;
        if (in.server.service == 0 && in.server.node == 0 && in.server.port == 0) {
            return -1; /* end of the list: not there */
        }
        if (in.server.service != service)
            continue;
        c->srv.sq_family = AF_QIPCRTR;
        c->srv.sq_node = in.server.node;
        c->srv.sq_port = in.server.port;
        return 0;
    }
}

static void qmi_close(struct qmi_conn *c)
{
    if (c->fd >= 0)
        close(c->fd);
    c->fd = -1;
}

struct tlvbuf {
    uint8_t b[512];
    size_t len;
};

static void tlv_add(struct tlvbuf *t, uint8_t type, const void *v, uint16_t len)
{
    if (t->len + 3 + len > sizeof(t->b))
        abort();
    t->b[t->len++] = type;
    t->b[t->len++] = len & 0xff;
    t->b[t->len++] = len >> 8;
    memcpy(t->b + t->len, v, len);
    t->len += len;
}

static void tlv_add_u32(struct tlvbuf *t, uint8_t type, uint32_t v)
{
    uint8_t le[4] = { v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, v >> 24 };
    tlv_add(t, type, le, 4);
}

/* Find TLV `type` in a QMI message body. Returns its length or -1. */
static int tlv_find(const uint8_t *body, size_t len, uint8_t type, const uint8_t **val)
{
    size_t off = 0;
    while (off + 3 <= len) {
        uint8_t t = body[off];
        uint16_t l = body[off + 1] | (body[off + 2] << 8);
        if (off + 3 + l > len)
            return -1;
        if (t == type) {
            *val = body + off + 3;
            return l;
        }
        off += 3 + l;
    }
    return -1;
}

static uint16_t le16(const uint8_t *p) { return p[0] | (p[1] << 8); }
static uint32_t le32(const uint8_t *p) { return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24); }

static int copy_body(const uint8_t *body, size_t len, uint8_t *out, size_t *out_len)
{
    if (out && out_len) {
        size_t l = len < *out_len ? len : *out_len;
        memcpy(out, body, l);
        *out_len = l;
    }
    return 0;
}

/*
 * Send a request and wait for its response. PDC (token != 0) answers in
 * two parts: then also wait for the indication with the same message ID and
 * token. The body of the last part is copied to ind/ind_len. Returns 0, -1
 * on any failure, or -2 when the modem says there is nothing (no config
 * selected, no call).
 */
static int qmi_call(struct qmi_conn *c, uint16_t msg, struct tlvbuf *req, uint32_t token,
                    uint8_t *ind, size_t *ind_len)
{
    uint8_t out[7 + sizeof(req->b)];
    uint16_t txn = c->txn++;
    out[0] = QMI_REQUEST;
    out[1] = txn & 0xff;
    out[2] = txn >> 8;
    out[3] = msg & 0xff;
    out[4] = msg >> 8;
    out[5] = req->len & 0xff;
    out[6] = req->len >> 8;
    memcpy(out + 7, req->b, req->len);

    if (sendto(c->fd, out, 7 + req->len, 0, (struct sockaddr *)&c->srv, sizeof(c->srv)) < 0) {
        LOGE("QMI 0x%02x/0x%02x: send: %s", c->service, msg, strerror(errno));
        return -1;
    }

    long deadline = now_ms() + TIMEOUT_MS;
    int got_resp = 0;
    for (;;) {
        uint8_t in[4096];
        struct sockaddr_qrtr from;
        int n = qrtr_recv(c->fd, in, sizeof(in), &from, deadline);
        if (n < 0) {
            LOGE("QMI 0x%02x/0x%02x: no %s (%s)", c->service, msg, got_resp ? "indication" : "response", strerror(-n));
            return -1;
        }
        if (from.sq_node != c->srv.sq_node || from.sq_port != c->srv.sq_port || n < 7)
            continue;
        uint8_t type = in[0];
        uint16_t rtxn = le16(in + 1), rmsg = le16(in + 3), rlen = le16(in + 5);
        if (rmsg != msg || 7 + rlen > n)
            continue;
        const uint8_t *body = in + 7, *v;

        if (type == QMI_RESPONSE && rtxn == txn) {
            if (tlv_find(body, rlen, 0x02, &v) < 4) {
                LOGE("QMI 0x%02x/0x%02x: response without result", c->service, msg);
                return -1;
            }
            if (le16(v) != 0) {
                uint16_t err = le16(v + 2);
                if (c->service == PDC_SERVICE && err == QMI_ERR_NOT_PROVISIONED)
                    return -2;
                if (c->service == VOICE_SERVICE &&
                    (err == QMI_ERR_NO_ENTRY || err == QMI_ERR_OUT_OF_CALL))
                    return -2;
                LOGE("QMI 0x%02x/0x%02x: failed, QMI error 0x%04x", c->service, msg, le16(v + 2));
                return -1;
            }
            if (!token)
                return copy_body(body, rlen, ind, ind_len);
            got_resp = 1;
            continue;
        }
        if (type == QMI_INDICATION) {
            /* Only our own indication: other PDC clients (qmi-probe) and
             * earlier timed-out calls use other tokens. */
            if (tlv_find(body, rlen, 0x10, &v) != 4 || le32(v) != token)
                continue;
            if (tlv_find(body, rlen, 0x01, &v) >= 2 && le16(v) != 0) {
                if (le16(v) == QMI_ERR_NOT_PROVISIONED)
                    return -2; /* e.g. no config selected */
                LOGE("QMI 0x%02x/0x%02x: indication error 0x%04x", c->service, msg, le16(v));
                return -1;
            }
            return copy_body(body, rlen, ind, ind_len);
        }
    }
}

static void add_sub(struct tlvbuf *t, int sub)
{
    /* Subscription ID TLV; left out for SUB0, as qmicli does. */
    if (sub > 0)
        tlv_add_u32(t, 0x11, (uint32_t)sub);
}

/* Read the active software MBN config ID of `sub` into id (NUL-terminated). */
static int pdc_get_selected(struct qmi_conn *c, int sub, char *id, size_t idlen)
{
    struct tlvbuf req = { .len = 0 };
    uint32_t token = 0x6d620000 | (sub << 8) | PDC_GET_SELECTED_CONFIG;
    tlv_add_u32(&req, 0x01, PDC_CONFIG_SOFTWARE);
    tlv_add_u32(&req, 0x10, token);
    add_sub(&req, sub);

    uint8_t ind[1024];
    size_t ind_len = sizeof(ind);
    int r = qmi_call(c, PDC_GET_SELECTED_CONFIG, &req, token, ind, &ind_len);
    if (r == -2) {
        id[0] = 0; /* nothing selected for this subscription */
        return 0;
    }
    if (r < 0)
        return -1;

    const uint8_t *v;
    int l = tlv_find(ind, ind_len, 0x11, &v);
    if (l < 1 || v[0] + 1 > l || v[0] == 0) {
        id[0] = 0;
        return 0; /* nothing active */
    }
    size_t n = v[0] < idlen - 1 ? v[0] : idlen - 1;
    memcpy(id, v + 1, n);
    id[n] = 0;
    return 0;
}

static int pdc_select_and_activate(struct qmi_conn *c, int sub, const char *id)
{
    size_t idl = strlen(id);
    if (idl > 255)
        return -1;

    struct tlvbuf req = { .len = 0 };
    uint32_t token = 0x6d620000 | (sub << 8) | PDC_SET_SELECTED_CONFIG;
    uint8_t cfg[4 + 1 + 255];
    cfg[0] = PDC_CONFIG_SOFTWARE; cfg[1] = cfg[2] = cfg[3] = 0;
    cfg[4] = (uint8_t)idl;
    memcpy(cfg + 5, id, idl);
    tlv_add(&req, 0x01, cfg, 5 + idl);
    tlv_add_u32(&req, 0x10, token);
    add_sub(&req, sub);
    if (qmi_call(c, PDC_SET_SELECTED_CONFIG, &req, token, NULL, NULL) < 0)
        return -1;

    struct tlvbuf act = { .len = 0 };
    token = 0x6d620000 | (sub << 8) | PDC_ACTIVATE_CONFIG;
    tlv_add_u32(&act, 0x01, PDC_CONFIG_SOFTWARE);
    tlv_add_u32(&act, 0x10, token);
    add_sub(&act, sub);
    /* A missing indication isn't fatal: the caller looks at the result. */
    uint8_t ind[64];
    size_t ind_len = sizeof(ind);
    if (qmi_call(c, PDC_ACTIVATE_CONFIG, &act, token, ind, &ind_len) < 0)
        LOGI("SUB%d: the modem didn't confirm the activation", sub);
    return 0;
}

/* ---- policy ---- */

static const char *base_name(const char *path)
{
    const char *s = strrchr(path, '/');
    return s ? s + 1 : path;
}

static void get_prop(const char *name, char *buf)
{
    buf[0] = 0;
    __system_property_get(name, buf);
}

/*
 * The home PLMN of the SIM in slot 1. gsm.sim.operator.numeric holds one per
 * slot, separated by commas. Slot 1 only, as in the LineageOS version: no public
 * source gives the subscription TLV of Activate Config, so an activation
 * meant for the second SIM of the XT2019-2 could hit the first.
 */
static void sim_plmn(const char *numeric, char *plmn, size_t len)
{
    size_t n = strcspn(numeric, ",");
    snprintf(plmn, len, "%.*s", (int)n, numeric);
}

static int same_sim(const char *plmn)
{
    char numeric[PROP_VALUE_MAX], now[16];
    get_prop("gsm.sim.operator.numeric", numeric);
    sim_plmn(numeric, now, sizeof(now));
    return !strcmp(now, plmn);
}

static int enabled(void)
{
    char v[PROP_VALUE_MAX];
    get_prop(ENABLE_PROP, v);
    return !strcmp(v, "1");
}

/* Number of calls the modem has, or -1 if it can't be read. */
static int modem_calls(void)
{
    struct qmi_conn c;
    struct tlvbuf req = { .len = 0 };
    uint8_t body[1024];
    size_t len = sizeof(body);
    const uint8_t *v;
    int r = -1;

    if (qmi_open(&c, VOICE_SERVICE) == 0)
        r = qmi_call(&c, VOICE_GET_ALL_CALL_INFO, &req, 0, body, &len);
    qmi_close(&c);
    if (r == -2)
        return 0;
    if (r < 0)
        return -1;
    r = tlv_find(body, len, 0x10, &v);
    return r < 1 ? 0 : v[0];
}

/* Wait until the modem has no call. Returns 0, or -1 to give up. */
static int wait_no_call(void)
{
    int waited = 0, busy = 0;
    for (;;) {
        int n = modem_calls();
        if (n < 0) {
            LOGE("can't read the modem's calls: not switching");
            return -1;
        }
        if (n == 0 && !busy)
            return 0;
        if (n > 0 && !busy)
            LOGI("a call is active: waiting for its end");
        if (waited >= CALL_WAIT) {
            LOGE("still a call after %d s: not switching", waited);
            return -1;
        }
        busy = n > 0;
        int t = busy ? CALL_POLL : AFTER_CALL;
        sleep(t);
        waited += t;
    }
}

/* Wait until the radio service serves the modem's IMS client. */
static int wait_ims_data(void)
{
    for (int waited = 0;; waited += 2) {
        struct qmi_conn c;
        int r = qmi_open(&c, IMS_DATA_SERVICE);
        qmi_close(&c);
        if (r == 0)
            return 0;
        if (waited >= IMS_DATA_WAIT)
            return -1;
        sleep(2);
    }
}

/* Read the active MBN of SUB0 on a socket of its own. */
static int active_mbn(char *id, size_t len)
{
    struct qmi_conn c;
    int r = -1;
    if (qmi_open(&c, PDC_SERVICE) == 0)
        r = pdc_get_selected(&c, 0, id, len);
    else
        LOGE("no PDC service: is the modem up?");
    qmi_close(&c);
    return r;
}

/*
 * Look at the SIM and the active MBN, and switch if needed. Returns -1 if
 * the modem couldn't be read or the switch failed, else 0.
 */
static int process(const char *numeric, int dry_run)
{
    char plmn[16];
    sim_plmn(numeric, plmn, sizeof(plmn));
    if (!plmn[0])
        return 0; /* no SIM, or not read yet: its change starts us again */

    const struct fallback *f = NULL;
    for (size_t i = 0; i < sizeof(fallbacks) / sizeof(fallbacks[0]); i++)
        if (!strcmp(fallbacks[i].plmn, plmn))
            f = &fallbacks[i];
    if (!f) {
        LOGI("SIM %s: not in the table, nothing to do", plmn);
        return 0;
    }

    char active[256];
    if (active_mbn(active, sizeof(active)) < 0)
        return -1;
    const char *base = base_name(active);
    size_t dirlen = base - active;
    if (!active[0]) {
        /* The modem's storage holds no MBNs (never ran stock or a build
         * with an MBN loader). Loading them is not done here. */
        LOGI("SIM %s: the modem has no MBN active, nothing to do", plmn);
        return 0;
    }
    if (strcmp(base, SUPER_MBN)) {
        LOGI("SIM %s, MBN %s: nothing to do", plmn, base);
        return 0;
    }

    char tried[PROP_VALUE_MAX];
    get_prop(TRIED_PROP, tried);
    if (tried[0]) {
        LOGE("SIM %s, MBN %s: already switched this boot (%s), not again until a reboot",
             plmn, base, tried);
        return 0;
    }

    char target[256];
    if (dirlen + strlen(f->mbn) >= sizeof(target)) {
        LOGE("config ID too long");
        return -1;
    }
    memcpy(target, active, dirlen);
    strcpy(target + dirlen, f->mbn);

    if (wait_ims_data() < 0) {
        LOGE("SIM %s, MBN %s: no IMS data service (persist.vendor.radio.open.ims=1?), not switching",
             plmn, base);
        return -1;
    }
    if (wait_no_call() < 0)
        return -1;
    /* The waits can be long: is all of it still true? */
    if (!same_sim(plmn)) {
        LOGI("the SIM changed meanwhile: not switching for %s", plmn);
        return 0;
    }
    if (!enabled()) {
        LOGI("SIM %s, MBN %s: switched off (%s), not switching", plmn, base, ENABLE_PROP);
        return 0;
    }

    struct qmi_conn c;
    char again[256];
    if (qmi_open(&c, PDC_SERVICE) < 0 || pdc_get_selected(&c, 0, again, sizeof(again)) < 0) {
        LOGE("PDC service gone: not switching");
        qmi_close(&c);
        return -1;
    }
    if (strcmp(again, active)) {
        LOGI("the modem selected %s meanwhile: nothing to do", base_name(again));
        qmi_close(&c);
        return 0;
    }
    LOGI("SIM %s, MBN %s: selecting %s%s", plmn, base, target, dry_run ? " (dry run)" : "");
    if (dry_run) {
        qmi_close(&c);
        return 0;
    }

    /* Marked before the first write, and no write without the mark: whatever
     * the modem does next, this happens once per boot. */
    char mark[PROP_VALUE_MAX];
    snprintf(mark, sizeof(mark), "%s:%s", plmn, f->mbn);
    if (__system_property_set(TRIED_PROP, mark) != 0) {
        LOGE("can't set %s: not switching", TRIED_PROP);
        qmi_close(&c);
        return -1;
    }
    int r = pdc_select_and_activate(&c, 0, target);
    qmi_close(&c);
    if (r < 0) {
        LOGE("selecting %s failed; no VoLTE for this SIM until a reboot", f->mbn);
        return -1;
    }

    for (int waited = 0; waited < VERIFY_WAIT; waited += 5) {
        sleep(5);
        if (active_mbn(active, sizeof(active)) == 0 && !strcmp(active, target)) {
            LOGI("MBN %s is active, IMS can register now", f->mbn);
            return 0;
        }
    }
    LOGE("MBN %s is not active after %d s", f->mbn, VERIFY_WAIT);
    return -1;
}

/* -q: print the active MBN of each subscription. -f MBN: select MBN (a file
 * name in the active MBN's directory) on SUB0, for testing by hand: without
 * any of the checks above. */
static int query_or_force(const char *force)
{
    struct qmi_conn c;
    if (qmi_open(&c, PDC_SERVICE) < 0) {
        LOGE("no PDC service: is the modem up?");
        qmi_close(&c);
        return 1;
    }
    int ret = 0;
    for (int sub = 0; sub < (force ? 1 : 2); sub++) {
        char active[256];
        if (pdc_get_selected(&c, sub, active, sizeof(active)) < 0) {
            ret = 1;
            continue;
        }
        printf("SUB%d: %s\n", sub, active[0] ? active : "(none)");
        if (force && active[0]) {
            size_t dirlen = base_name(active) - active;
            char target[256];
            snprintf(target, sizeof(target), "%.*s%s", (int)dirlen, active, force);
            printf("SUB%d: selecting %s\n", sub, target);
            if (pdc_select_and_activate(&c, sub, target) < 0)
                ret = 1;
        }
    }
    qmi_close(&c);
    return ret;
}

int main(int argc, char **argv)
{
    int dry_run = 0, settle = 15, query = 0;
    const char *force = NULL;
    int opt;
    while ((opt = getopt(argc, argv, "nvqf:s:")) != -1) {
        switch (opt) {
        case 'n': dry_run = 1; break;
        case 'v': verbose = 1; break;
        case 'q': query = 1; break;
        case 'f': force = optarg; break;
        case 's': settle = atoi(optarg); break;
        default:
            fprintf(stderr, "usage: %s [-n] [-v] [-s settle_seconds] | -q | -f MBN\n", argv[0]);
            return 2;
        }
    }
    if (query || force) {
        verbose = 1;
        return query_or_force(force);
    }

    /*
     * Let the modem finish its own MBN selection after a SIM change before
     * looking. init can't start a oneshot service that is still running, so
     * a SIM change during this run would be lost: look again while the
     * SIM keeps changing. Also when something couldn't be read, but not
     * after a switch.
     */
    int ret = 0;
    for (int round = 0; round < 4; round++) {
        char seen[PROP_VALUE_MAX], now[PROP_VALUE_MAX], tried[PROP_VALUE_MAX];
        if (settle > 0)
            sleep(settle);
        get_prop("gsm.sim.operator.numeric", seen);
        ret = process(seen, dry_run) < 0;
        get_prop("gsm.sim.operator.numeric", now);
        get_prop(TRIED_PROP, tried);
        if (!strcmp(seen, now) && (!ret || tried[0]))
            break;
    }
    return ret;
}
