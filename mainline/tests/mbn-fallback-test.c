/*
 * Fake modem and fake clock for mbn_fallback.c (doha_android#240): QRTR name
 * service, PDC, Voice and the radio service's IMS data service, as far as
 * the service talks to them. Built and run by mbn-fallback-test.sh.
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

static int fk_socket(int, int, int);
static int fk_close(int);
static int fk_getsockname(int, struct sockaddr *, socklen_t *);
static ssize_t fk_sendto(int, const void *, size_t, int, const struct sockaddr *, socklen_t);
static ssize_t fk_recvfrom(int, void *, size_t, int, struct sockaddr *, socklen_t *);
static int fk_poll(struct pollfd *, nfds_t, int);
static unsigned fk_sleep(unsigned);
static int fk_gettime(clockid_t, struct timespec *);
#define socket fk_socket
#define close fk_close
#define getsockname fk_getsockname
#define sendto fk_sendto
#define recvfrom fk_recvfrom
#define poll fk_poll
#define sleep fk_sleep
#define clock_gettime fk_gettime
#define main service_main
#include "mbn_fallback.c"
#undef main

#define DIR "/readonly/vendor/fsg/doha/rown/customer/"
enum { PORT_PDC = 10, PORT_VOICE = 11, PORT_IMS = 12 };

static struct {
    long ms;
    char sim[92], enable[92], tried[92];
    char active[128], pending[128];
    int no_mbn;                 /* PDC: nothing selected */
    long ims_from;              /* IMS data service since, -1 never */
    long call_from, call_to;
    int voice_err;              /* QMI error without a call, 0: empty answer */
    int set_err, no_act_ind, act_ignored, prop_ro, no_pdc;
    const char *sim_after_call, *enable_after_call, *active_after_call;
    int sets, acts, qmi, open;
    long set_ms;
} m;

static struct { uint8_t b[512]; size_t n; struct sockaddr_qrtr from; } q[16];
static int qh, qt;

static void push(uint32_t node, uint32_t port, const void *b, size_t n)
{
    if (qt - qh >= 16 || n > sizeof(q[0].b)) abort();
    memcpy(q[qt % 16].b, b, n);
    q[qt % 16].n = n;
    q[qt % 16].from = (struct sockaddr_qrtr){ .sq_family = AF_QIPCRTR, .sq_node = node, .sq_port = port };
    qt++;
}

static int in_call(void) { return m.ms >= m.call_from && m.ms < m.call_to; }

/* What happens while the service waits */
static void events(void)
{
    if (m.call_to && m.ms >= m.call_to) {
        if (m.sim_after_call) strcpy(m.sim, m.sim_after_call);
        if (m.enable_after_call) strcpy(m.enable, m.enable_after_call);
        if (m.active_after_call) strcpy(m.active, m.active_after_call);
        m.sim_after_call = m.enable_after_call = m.active_after_call = NULL;
    }
}

static unsigned fk_sleep(unsigned s) { m.ms += s * 1000L; events(); return 0; }
static int fk_gettime(clockid_t c, struct timespec *t)
{
    (void)c;
    t->tv_sec = m.ms / 1000; t->tv_nsec = m.ms % 1000 * 1000000;
    return 0;
}
static int fk_socket(int a, int b, int c) { (void)a; (void)b; (void)c; qh = qt = 0; m.open++; return 7; }
static int fk_close(int fd) { if (fd != 7) abort(); m.open--; return 0; }
static int fk_getsockname(int fd, struct sockaddr *a, socklen_t *l)
{
    struct sockaddr_qrtr s = { .sq_family = AF_QIPCRTR, .sq_node = 1, .sq_port = 0x4000 };
    (void)fd;
    memcpy(a, &s, sizeof(s)); *l = sizeof(s);
    return 0;
}
static int fk_poll(struct pollfd *p, nfds_t n, int t)
{
    (void)n;
    if (qh == qt) { m.ms += t; return 0; }
    p->revents = POLLIN;
    return 1;
}
static ssize_t fk_recvfrom(int fd, void *b, size_t n, int f, struct sockaddr *a, socklen_t *l)
{
    size_t k = q[qh % 16].n;
    (void)fd; (void)f;
    if (qh == qt) abort();
    if (k > n) k = n;
    memcpy(b, q[qh % 16].b, k);
    memcpy(a, &q[qh % 16].from, sizeof(q[0].from)); *l = sizeof(q[0].from);
    qh++;
    return k;
}

static void name_service(unsigned service)
{
    struct qrtr_ctrl_pkt r = { .cmd = QRTR_TYPE_NEW_SERVER };
    unsigned node = 0, port = 0;
    if (service == PDC_SERVICE && !m.no_pdc) port = PORT_PDC;
    if (service == VOICE_SERVICE) port = PORT_VOICE;
    if (service == IMS_DATA_SERVICE && m.ims_from >= 0 && m.ms >= m.ims_from) { port = PORT_IMS; node = 1; }
    if (port) {
        r.server.service = service; r.server.node = node; r.server.port = port;
        push(1, QRTR_PORT_CTRL, &r, sizeof(r));
    }
    memset(&r.server, 0, sizeof(r.server)); /* end of the list */
    push(1, QRTR_PORT_CTRL, &r, sizeof(r));
}

static void reply(int port, uint8_t type, const uint8_t *req, const struct tlvbuf *t)
{
    uint8_t b[512] = { type, req[1], req[2], req[3], req[4], t->len & 0xff, t->len >> 8 };
    if (type == QMI_INDICATION) b[1] = b[2] = 0;
    memcpy(b + 7, t->b, t->len);
    push(0, port, b, 7 + t->len);
}

static void result(int port, const uint8_t *req, uint16_t err)
{
    struct tlvbuf t = { .len = 0 };
    uint8_t r[4] = { err ? 1 : 0, 0, err & 0xff, err >> 8 };
    tlv_add(&t, 0x02, r, 4);
    reply(port, QMI_RESPONSE, req, &t);
}

static void indication(const uint8_t *req, uint32_t token, uint16_t err, const char *id)
{
    struct tlvbuf t = { .len = 0 };
    uint8_t e[2] = { err & 0xff, err >> 8 }, v[130];
    tlv_add(&t, 0x01, e, 2);
    tlv_add_u32(&t, 0x10, token);
    if (id) {
        v[0] = strlen(id);
        memcpy(v + 1, id, v[0]);
        tlv_add(&t, 0x11, v, 1 + v[0]);
    }
    reply(PORT_PDC, QMI_INDICATION, req, &t);
}

static ssize_t fk_sendto(int fd, const void *b, size_t n, int f, const struct sockaddr *a, socklen_t l)
{
    const struct sockaddr_qrtr *to = (const void *)a;
    const uint8_t *p = b, *v;
    (void)fd; (void)f; (void)l;
    if (to->sq_port == QRTR_PORT_CTRL) {
        name_service(((const struct qrtr_ctrl_pkt *)b)->server.service);
        return n;
    }
    m.qmi++;
    if (p[0] != QMI_REQUEST || n != 7u + le16(p + 5)) abort();
    if (to->sq_port == PORT_VOICE) {
        if (le16(p + 3) != VOICE_GET_ALL_CALL_INFO) abort(); /* reads only */
        if (in_call()) {
            struct tlvbuf t = { .len = 0 };
            uint8_t ok[4] = { 0 }, c[8] = { 1, 1, 3, 0, 1, 4, 0, 0 };
            tlv_add(&t, 0x02, ok, 4);
            tlv_add(&t, 0x10, c, 8);
            reply(PORT_VOICE, QMI_RESPONSE, p, &t);
        } else {
            result(PORT_VOICE, p, m.voice_err);
        }
        return n;
    }
    if (to->sq_port != PORT_PDC || to->sq_node != 0) abort();
    if (tlv_find(p + 7, n - 7, 0x10, &v) != 4) abort();
    uint32_t token = le32(v);
    switch (le16(p + 3)) {
    case PDC_GET_SELECTED_CONFIG:
        result(PORT_PDC, p, 0);
        indication(p, token + 1, 0, DIR "other.mbn"); /* another client's */
        if (m.no_mbn) indication(p, token, QMI_ERR_NOT_PROVISIONED, NULL);
        else indication(p, token, 0, m.active);
        break;
    case PDC_SET_SELECTED_CONFIG: {
        int k = tlv_find(p + 7, n - 7, 0x01, &v);
        if (k < 6 || le32(v) != PDC_CONFIG_SOFTWARE || v[4] != k - 5) abort();
        m.sets++;
        m.set_ms = m.ms;
        if (!m.tried[0]) abort(); /* never a write without the mark */
        if (in_call()) abort();   /* never during a call */
        if (!m.set_err) { memcpy(m.pending, v + 5, k - 5); m.pending[k - 5] = 0; }
        result(PORT_PDC, p, m.set_err);
        if (!m.set_err) indication(p, token, 0, NULL);
        break;
    }
    case PDC_ACTIVATE_CONFIG:
        m.acts++;
        if (!m.pending[0]) abort();
        if (!m.act_ignored) strcpy(m.active, m.pending);
        m.pending[0] = 0;
        result(PORT_PDC, p, 0);
        if (!m.no_act_ind) indication(p, token, 0, NULL);
        break;
    default: abort();
    }
    return n;
}

int __system_property_get(const char *k, char *v)
{
    const char *s = !strcmp(k, "gsm.sim.operator.numeric") ? m.sim : !strcmp(k, ENABLE_PROP) ? m.enable :
                    !strcmp(k, TRIED_PROP) ? m.tried : (abort(), "");
    strcpy(v, s);
    return strlen(v);
}
int __system_property_set(const char *k, const char *v)
{
    if (strcmp(k, TRIED_PROP) || m.tried[0]) abort(); /* set once, nothing else */
    if (m.prop_ro) return -1;
    strcpy(m.tried, v);
    return 0;
}

static int fails;
static void check(const char *what, int ok)
{
    printf("%s %s\n", ok ? "PASS" : "FAIL", what);
    fails += !ok;
}
/* A phone that has booted with this SIM and this active MBN */
static void boot(const char *sim, const char *mbn)
{
    memset(&m, 0, sizeof(m));
    strcpy(m.sim, sim);
    strcpy(m.enable, "1");
    snprintf(m.active, sizeof(m.active), DIR "%s", mbn);
}
static int run(void)
{
    char *argv[] = { "mbn_fallback", NULL };
    optind = 1;
    m.sets = m.acts = m.qmi = 0;
    int r = service_main(1, argv);
    if (m.open) { printf("FAIL %d sockets left open\n", m.open); fails++; }
    return r;
}
static int is(const char *mbn) { return !strcmp(base_name(m.active), mbn); }
#define UNTOUCHED (m.sets == 0 && m.acts == 0 && !m.tried[0])

int main(void)
{
    int r;

    boot("20498", SUPER_MBN);
    r = run();
    check("operator B's SIM on the generic MBN: one switch to CARRIER_B",
          r == 0 && m.sets == 1 && m.acts == 1 && !strcmp(m.active, DIR "carrier_b.mbn"));
    check("... after the settle time", m.set_ms >= 15000);
    check("... and it is marked", !strcmp(m.tried, "20498:carrier_b.mbn"));
    r = run();
    check("modem restart, profile kept: no write", r == 0 && !m.sets && !m.acts);
    strcpy(m.active, DIR SUPER_MBN);
    r = run();
    check("modem restart, profile lost: no second switch this boot", r == 0 && !m.sets && !m.acts);

    boot("20498,", SUPER_MBN); run();
    check("dual SIM phone, operator B's SIM in slot 1: switched", m.sets == 1 && is("carrier_b.mbn"));
    boot(",20498", SUPER_MBN); run();
    check("operator B's SIM in slot 2: left alone", UNTOUCHED && m.qmi == 0);
    boot("", SUPER_MBN); run();
    check("no SIM: left alone", UNTOUCHED && m.qmi == 0);

    boot("20499", "carrier_x.mbn"); r = run();
    check("operator A's SIM on its own MBN: the modem isn't even asked", r == 0 && UNTOUCHED && m.qmi == 0);
    boot("20499", SUPER_MBN); run();
    check("operator A's SIM on the generic MBN: left alone", UNTOUCHED && m.qmi == 0);
    boot("20497", SUPER_MBN); run();
    check("operator A's second code: left alone", UNTOUCHED && m.qmi == 0);
    boot("204980", SUPER_MBN); run();
    check("a longer PLMN doesn't match", UNTOUCHED && m.qmi == 0);
    boot("20498", "carrier_b.mbn"); r = run();
    check("operator B's SIM with CARRIER_B already: no write", r == 0 && UNTOUCHED);
    boot("20498", "carrier_x.mbn"); run();
    check("operator B's SIM with another carrier's MBN: no write", UNTOUCHED);
    boot("20498", SUPER_MBN); m.no_mbn = 1; r = run();
    check("no MBNs in the modem: no write", r == 0 && UNTOUCHED);
    boot("20498", SUPER_MBN); m.no_pdc = 1; r = run();
    check("no PDC service: error, no write", r == 1 && UNTOUCHED);

    boot("20498", SUPER_MBN); m.ims_from = -1; r = run();
    check("no IMS data service: no write, may try again", r == 1 && UNTOUCHED);
    boot("20498", SUPER_MBN); m.ims_from = 30000; run();
    check("IMS data service comes late: switched after it", m.sets == 1 && m.set_ms >= 30000);

    boot("20498", SUPER_MBN); m.ims_from = 70000; run();
    check("... also when the first look gave up", m.sets == 1 && m.set_ms >= 70000);

    boot("20498", SUPER_MBN); m.call_to = 200000; run();
    check("call: switched 30 s after its end", m.sets == 1 && m.set_ms >= 230000 && is("carrier_b.mbn"));
    boot("20498", SUPER_MBN); m.call_to = 1L << 40; r = run();
    check("endless call: gives up without a write", r == 1 && UNTOUCHED);
    boot("20498", SUPER_MBN); m.voice_err = QMI_ERR_OUT_OF_CALL; run();
    check("\"out of call\" means no call", m.sets == 1);
    boot("20498", SUPER_MBN); m.voice_err = 3; r = run();
    check("calls unreadable: no write", r == 1 && UNTOUCHED);
    boot("20498", SUPER_MBN); m.call_to = 60000; m.sim_after_call = "20499"; run();
    check("SIM swapped during the call: no write", UNTOUCHED);
    boot("20498", SUPER_MBN); m.call_to = 60000; m.enable_after_call = "0"; run();
    check("switched off during the call: no write", UNTOUCHED);
    boot("20498", SUPER_MBN); m.call_to = 60000; m.active_after_call = DIR "carrier_x.mbn"; run();
    check("the modem picked another MBN during the call: no write", UNTOUCHED);

    boot("20498", SUPER_MBN); m.set_err = 0x30; r = run();
    check("modem refuses the MBN: error", r == 1 && m.sets == 1 && m.acts == 0);
    m.set_err = 0; run();
    check("... and no second try this boot", !m.sets && !m.acts);
    boot("20498", SUPER_MBN); m.no_act_ind = 1; r = run();
    check("no indication for Activate: the result counts", r == 0 && is("carrier_b.mbn"));
    boot("20498", SUPER_MBN); m.act_ignored = 1; r = run();
    check("Activate without effect: error", r == 1 && m.sets == 1 && m.acts == 1);
    boot("20498", SUPER_MBN); m.prop_ro = 1; r = run();
    check("can't mark the switch: no write", r == 1 && UNTOUCHED);
    return fails != 0;
}
