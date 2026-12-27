// SPDX-License-Identifier: GPL-2.0
/*
 * ssc-stream: enable SSC sensors (QMI service 400 over QRTR), print the
 * samples they send, then disable them again. For doha's mainline
 * sensor bring-up (Forgejo #225, step S2; protocol and field numbers:
 * docs/mainline/SENSORS.md and the #225 S1 spec, from Qualcomm's BSD
 * sensinghub .proto files). Written to run in the init's initramfs
 * (static binary next to ssc-list) and on the host side of a test.
 *
 * Usage: ssc-stream [-t MS] [-r HZ] [-n COUNT] [-d SECONDS] [-b BATCH_US]
 *                   [-a] [-V] TYPE...
 *   TYPE: accel gyro mag ambient_light proximity (any SSC data type).
 *   -r  rate in Hz for STREAMING sensors (default 50)
 *   -n  stop a sensor after COUNT events (default 20)
 *   -d  overall time limit in seconds (default 10)
 *   -b  batch_period in us (default 0: every sample at once)
 *   -a  also print physical config events (768) and every unknown event
 *       with its payload as hex (without -a: the first 8 per sensor)
 *   -V  only ask the SSC for its version (QMI message 0x24), print it
 *   -t  ms for the QRTR lookup and each SUID/attribute request (3000)
 *
 * Per TYPE: SUID lookup (msg 512, first SUID), attribute request (msg 1)
 * for name and STREAM_TYPE (attr 16), then on a fresh socket (= own QMI
 * client, so a stream lives as long as its socket) msg 513
 * sns_std_sensor_config {1 sample_rate} for STREAMING sensors or msg 514
 * (no body) for ON_CHANGE ones. Events: 1025 sns_std_sensor_event
 * {1* float data, 2 status}; proximity 769 / 1031 {1 near(1)/far(0),
 * 2 raw_adc, 3 status}; ambient_light data[0] lux, data[1] raw ADC.
 * On exit or SIGINT every stream gets msg 10 (disable), then the
 * socket is closed.
 *
 * Output, one line per event, line-buffered:
 *   ssc-stream: accel suid <hi><lo> lsm6dso stream_type=streaming
 *   accel ticks=318579842210 t=12.345678 data=0.12,9.78,0.31 status=3
 *   ambient_light ticks=.. t=.. lux=123.4 raw=4567 status=3
 *   proximity ticks=.. t=.. near=0 raw=12 status=3 msg=769
 * t= is CLOCK_BOOTTIME seconds at arrival; ticks is the SSC's own
 * timestamp (19.2 MHz QTimer ticks, checked in S2).
 *   accel config ticks=.. rate=52 water_mark=1 resolution=.. mode=HIGH_PERF ... (768, -a)
 *   accel cal ticks=.. status=3 bias=0,0,0 matrix=1,0,0,0,1,0,0,0,1 (1022)
 * Exit status: 0 if every TYPE printed a sample with status != 0, 3 if
 * some had only status 0 (UNRELIABLE) samples, 1 if one had no event
 * or the SSC did not answer, 2 on usage.
 */
#include <math.h>
#include <signal.h>
#include "ssc-common.h"

#define MAX_TYPES	8
#define MSG_ENABLE_RATE	513
#define MSG_ENABLE_OC	514
#define MSG_DISABLE	10
#define MSG_PHYS_CONFIG	768
#define MSG_SENSOR_EVT	1025
#define MSG_PROX_EVT	769
#define MSG_PROX_RECUR	1031
#define MSG_CAL_EVT	1022	/* sns_cal_event, seen on doha's ADSP right after each enable (S2) */
#define TICK_HZ		19.2e6	/* SSC timestamp unit, QTimer: checked in S2 (ticks/s 1.922e7) */
#define MAX_UNKNOWN	8

struct sensor {
	const char *type;
	struct suid id;
	int have_suid;
	char name[48];
	int stream_type;	/* attr 16: 0 streaming, 1 on-change, 2 single, -1 unknown */
	int fd;			/* the stream's socket, -1 if none */
	int enabled, done;
	int qmi_result, resp_count;
	int events, reliable;	/* decoded sample events, with status != 0 */
	int unknown;
	double t_first, t_last, mag_sum;
	uint64_t ticks_first, ticks_last;
};

static struct sensor sens[MAX_TYPES];
static int n_sens;
static int opt_all, opt_count = 20;
static volatile sig_atomic_t stop;

static void on_sig(int s)
{
	(void)s;
	stop = 1;
}

static double boot_s(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_BOOTTIME, &ts);
	return ts.tv_sec + ts.tv_nsec / 1e9;
}

static void hex(const uint8_t *d, size_t len)
{
	for (size_t i = 0; i < len; i++)
		printf("%02x", d[i]);
}

static float f32(uint64_t v)
{
	uint32_t u = v;
	float f;

	memcpy(&f, &u, 4);
	return f;
}

/* repeated float field (packed or not) into v[], returns the new count */
static int floats(const struct pbf *f, float *v, int n, int max)
{
	if (f->wt == 5 && n < max)
		v[n++] = f32(f->v);
	else if (f->wt == 2)
		for (size_t i = 0; i + 4 <= f->len && n < max; i += 4)
			v[n++] = f32(f->d[i] | f->d[i + 1] << 8 | f->d[i + 2] << 16 |
				     (uint32_t)f->d[i + 3] << 24);
	return n;
}

static void print_floats(const char *label, const float *v, int n)
{
	printf(" %s=", label);
	for (int i = 0; i < n; i++)
		printf("%s%.4g", i ? "," : "", v[i]);
}

/*
 * 768 sns_std_sensor_physical_config_event {1 sample_rate float,
 * 2 water_mark, 3 range[2] float, 4 resolution float, 5 operation_mode
 * string, 6 active_current, 7 stream_is_synchronous, 8 dri_enabled,
 * 9 fifo_size}; 1022 sns_cal_event {1 bias[], 2 scale_factor[],
 * 3 comp_matrix[], 4 status, 5 cal_id}. Payloads as seen in S2.
 */
static void print_config(struct sensor *s, uint64_t ticks, const uint8_t *p, const uint8_t *end)
{
	struct pbf f;
	float range[2];
	int nr = 0;

	printf("%s config ticks=%llu", s->type, (unsigned long long)ticks);
	while (!pb_next(&p, end, &f)) {
		if (f.field == 1 && f.wt == 5)
			printf(" rate=%.4g", f32(f.v));
		else if (f.field == 2 && f.wt == 0)
			printf(" water_mark=%llu", (unsigned long long)f.v);
		else if (f.field == 3)
			nr = floats(&f, range, nr, 2);
		else if (f.field == 4 && f.wt == 5)
			printf(" resolution=%.4g", f32(f.v));
		else if (f.field == 5 && f.wt == 2)
			printf(" mode=%.*s", (int)strnlen((const char *)f.d, f.len), (const char *)f.d);
		else if (f.field == 6 && f.wt == 0)
			printf(" current_uA=%llu", (unsigned long long)f.v);
		else if (f.field == 7 && f.wt == 0)
			printf(" sync=%llu", (unsigned long long)f.v);
		else if (f.field == 8 && f.wt == 0)
			printf(" dri=%llu", (unsigned long long)f.v);
		else if (f.field == 9 && f.wt == 0)
			printf(" fifo=%llu", (unsigned long long)f.v);
		else
			printf(" f%u/wt%u", f.field, f.wt);
	}
	if (nr)
		print_floats("range", range, nr);
	printf("\n");
}

static void print_cal(struct sensor *s, uint64_t ticks, const uint8_t *p, const uint8_t *end)
{
	struct pbf f;
	float bias[4], scale[4], m[9];
	int nb = 0, ns = 0, nm = 0;

	printf("%s cal ticks=%llu", s->type, (unsigned long long)ticks);
	while (!pb_next(&p, end, &f)) {
		if (f.field == 1)
			nb = floats(&f, bias, nb, 4);
		else if (f.field == 2)
			ns = floats(&f, scale, ns, 4);
		else if (f.field == 3)
			nm = floats(&f, m, nm, 9);
		else if (f.field == 4 && f.wt == 0)
			printf(" status=%llu", (unsigned long long)f.v);
		else if (f.field == 5 && f.wt == 0)
			printf(" cal_id=%llu", (unsigned long long)f.v);
		else
			printf(" f%u/wt%u", f.field, f.wt);
	}
	if (nb)
		print_floats("bias", bias, nb);
	if (ns)
		print_floats("scale", scale, ns);
	if (nm)
		print_floats("matrix", m, nm);
	printf("\n");
}

/* ---- sending ---- */

static int open_to_ssc(void)
{
	return socket(AF_QIPCRTR, SOCK_DGRAM, 0);
}

static int send_to_ssc(int fd, struct suid target, uint32_t msg_id, const uint8_t *payload,
		       size_t plen, int has_payload, uint32_t batch_us)
{
	struct sockaddr_qrtr sq = { .sq_family = AF_QIPCRTR };
	uint8_t msg[600];
	size_t n = build_msg_ex(msg, target, msg_id, payload, plen, has_payload, batch_us);

	if (!n)
		return -1;
	sq.sq_node = ssc_node;
	sq.sq_port = ssc_port;
	return sendto(fd, msg, n, 0, (void *)&sq, sizeof(sq)) < 0 ? -1 : 0;
}

/* ---- decoding one indication ---- */

struct evctx {
	struct sensor *s;
	/* the answers the lookup and attribute phases wait for */
	struct suid first_suid;
	int got_suid, got_attrs;
};

static void copy_str(char *dst, size_t cap, const uint8_t *d, size_t len)
{
	size_t i;

	for (i = 0; i < len && i < cap - 1 && d[i]; i++)
		dst[i] = d[i] >= 0x20 && d[i] <= 0x7e ? d[i] : '?';
	dst[i] = 0;
}

/* attribute 128 payload: 1* {1 id, 2 {1* value {2 str, 4 int, ...}}}; first value only */
static void attrs(struct sensor *s, const uint8_t *d, size_t len)
{
	const uint8_t *p = d, *end = d + len;
	struct pbf f;

	while (!pb_next(&p, end, &f)) {
		const uint8_t *q, *val = NULL;
		size_t vlen = 0;
		struct pbf g;
		long id = -1;

		if (f.field != 1 || f.wt != 2)
			continue;
		q = f.d;
		while (!pb_next(&q, f.d + f.len, &g)) {
			if (g.field == 1 && g.wt == 0)
				id = (long)g.v;
			else if (g.field == 2 && g.wt == 2) {
				const uint8_t *r = g.d;
				struct pbf h;

				while (!pb_next(&r, g.d + g.len, &h))
					if (h.field == 1 && h.wt == 2 && !val) {
						val = h.d;
						vlen = h.len;
					}
			}
		}
		if (!val || (id != 0 && id != 16))
			continue;
		q = val;
		while (!pb_next(&q, val + vlen, &g)) {
			if (id == 0 && g.field == 2 && g.wt == 2)
				copy_str(s->name, sizeof(s->name), g.d, g.len);
			else if (id == 16 && g.field == 4)
				s->stream_type = (int)g.v;
		}
	}
}

static void print_sample(struct sensor *s, uint32_t msg_id, uint64_t ticks, const float *data,
			 int nd, int status, int near, uint32_t raw, int prox)
{
	double t = boot_s();

	if (s->events >= opt_count)
		return;
	if (!s->events) {
		s->t_first = t;
		s->ticks_first = ticks;
	}
	s->t_last = t;
	s->ticks_last = ticks;
	s->events++;
	s->reliable += status != 0;
	printf("%s ticks=%llu t=%.6f ", s->type, (unsigned long long)ticks, t);
	if (prox)
		printf("near=%d raw=%u status=%d msg=%u\n", near, raw, status, msg_id);
	else if (!strcmp(s->type, "ambient_light") && nd >= 1) {
		printf("lux=%.2f", data[0]);
		if (nd >= 2)
			printf(" raw=%.0f", data[1]);
		printf(" status=%d\n", status);
	} else {
		printf("data=");
		for (int i = 0; i < nd; i++)
			printf("%s%.4f", i ? "," : "", data[i]);
		printf(" status=%d\n", status);
		if (nd >= 3)
			s->mag_sum += sqrt((double)data[0] * data[0] + (double)data[1] * data[1] +
					   (double)data[2] * data[2]);
	}
	if (s->events >= opt_count)
		s->done = 1;
}

/* one event of an indication: msg id, timestamp (ticks), payload */
static void one_event(struct evctx *c, uint32_t msg_id, uint64_t ticks, const uint8_t *pl,
		      size_t pll)
{
	struct sensor *s = c->s;
	const uint8_t *p = pl, *end = pl + pll;
	struct pbf f;

	if (msg_id == MSG_SUID_EVENT && !s->enabled) {
		while (!pb_next(&p, end, &f))
			if (f.field == 2 && f.wt == 2 && !c->got_suid) {
				c->first_suid = pb_suid(f.d, f.len);
				c->got_suid = 1;
			}
		return;
	}
	if (msg_id == MSG_ATTR_EVENT && !s->enabled) {
		attrs(s, pl, pll);
		c->got_attrs = 1;
		return;
	}
	if (!s->enabled || s->done)
		return;	/* a done sensor's socket is only drained (see the stream loop) */
	if (msg_id == MSG_SENSOR_EVT ||
	    ((msg_id == MSG_PROX_EVT || msg_id == MSG_PROX_RECUR) && strcmp(s->type, "proximity"))) {
		float data[8];
		int nd = 0, status = 0;

		if (msg_id != MSG_SENSOR_EVT)
			goto unknown;
		while (!pb_next(&p, end, &f)) {
			if (f.field == 1)
				nd = floats(&f, data, nd, 8);
			else if (f.field == 2 && f.wt == 0)
				status = f.v;
		}
		print_sample(s, msg_id, ticks, data, nd, status, 0, 0, 0);
		return;
	}
	if (msg_id == MSG_PROX_EVT || msg_id == MSG_PROX_RECUR) {
		int near = 0, status = 0;
		uint32_t raw = 0;

		while (!pb_next(&p, end, &f)) {
			if (f.field == 1 && f.wt == 0)
				near = f.v;
			else if (f.field == 2 && f.wt == 0)
				raw = f.v;
			else if (f.field == 3 && f.wt == 0)
				status = f.v;
		}
		print_sample(s, msg_id, ticks, NULL, 0, status, near, raw, 1);
		return;
	}
	if (msg_id == MSG_PHYS_CONFIG) {
		if (opt_all)	/* only with -a */
			print_config(s, ticks, pl, pl + pll);
		return;
	}
	if (msg_id == MSG_CAL_EVT) {
		print_cal(s, ticks, pl, pl + pll);
		return;
	}
unknown:
	if (opt_all || s->unknown++ < MAX_UNKNOWN) {
		printf("%s unknown msg=%u ticks=%llu payload=", s->type, msg_id,
		       (unsigned long long)ticks);
		hex(pl, pll);
		printf("\n");
	}
}

/* indication payload: sns_client_event_msg {1 suid, 2* event} */
static void on_ind(void *ctx, const uint8_t *d, size_t len)
{
	const uint8_t *p = d, *end = d + len;
	struct pbf f;

	while (!pb_next(&p, end, &f)) {
		const uint8_t *q, *pl = NULL;
		uint32_t msg_id = 0;
		uint64_t ticks = 0;
		size_t pll = 0;
		struct pbf g;

		if (f.field != 2 || f.wt != 2)
			continue;
		q = f.d;
		while (!pb_next(&q, f.d + f.len, &g)) {
			if (g.field == 1)
				msg_id = g.v;
			else if (g.field == 2)
				ticks = g.v;
			else if (g.field == 3 && g.wt == 2) {
				pl = g.d;
				pll = g.len;
			}
		}
		if (!pl)
			pl = (const uint8_t *)"", pll = 0;
		one_event(ctx, msg_id, ticks, pl, pll);
	}
}

/* Read what is waiting on fd; response bookkeeping goes to s. */
static void drain(struct evctx *c, int fd)
{
	struct qmi_rx rx;

	while (qmi_receive(fd, &rx, c, on_ind)) {
		if (rx.type == QMI_RESPONSE && rx.msg_id == QMI_SNS_CLIENT && c->s) {
			c->s->resp_count++;
			if (c->s->enabled == 1 && c->s->resp_count == 1)
				printf("ssc-stream: %s enable: qmi result %d sns result %d client_id 0x%llx\n",
				       c->s->type, rx.result, rx.sns_result,
				       (unsigned long long)rx.client_id);
			c->s->qmi_result = rx.result;
		}
	}
}

/* One request/answer on a temporary socket: until *flag is set or ms pass. */
static int request(struct evctx *c, struct suid target, uint32_t msg_id, const uint8_t *pl,
		   size_t plen, int *flag, int ms)
{
	int fd = open_to_ssc();
	struct timespec ts;
	long end;

	if (fd < 0 || send_to_ssc(fd, target, msg_id, pl, plen, 1, 0)) {
		if (fd >= 0)
			close(fd);
		return -1;
	}
	clock_gettime(CLOCK_MONOTONIC, &ts);
	end = ts.tv_sec * 1000L + ts.tv_nsec / 1000000 + ms;
	while (!*flag && !stop) {
		struct pollfd pfd = { .fd = fd, .events = POLLIN };
		long left;

		clock_gettime(CLOCK_MONOTONIC, &ts);
		left = end - (ts.tv_sec * 1000L + ts.tv_nsec / 1000000);
		if (left <= 0 || poll(&pfd, 1, left) <= 0)
			break;
		if (pfd.revents & POLLIN)
			drain(c, fd);
		else
			break;
	}
	close(fd);
	return *flag ? 0 : -1;
}

/* -V: QMI message 0x24, TLV 0x10 = u16 length + empty version request */
static int do_version(int ms)
{
	static const uint8_t req[] = { QMI_REQUEST, 1, 0, QMI_SNS_VERSION, 0, 5, 0,
				       0x10, 2, 0, 0, 0 };
	struct sockaddr_qrtr sq = { .sq_family = AF_QIPCRTR, .sq_node = ssc_node,
				    .sq_port = ssc_port };
	struct pollfd pfd;
	ssize_t n;
	int fd = open_to_ssc();

	if (fd < 0 || sendto(fd, req, sizeof(req), 0, (void *)&sq, sizeof(sq)) < 0) {
		printf("ssc-stream: version request: %s\n", strerror(errno));
		if (fd >= 0)
			close(fd);
		return 1;
	}
	pfd.fd = fd;
	pfd.events = POLLIN;
	if (poll(&pfd, 1, ms) <= 0 || (n = recv(fd, qmi_buf, BUF_SIZE, 0)) < 7) {
		printf("ssc-stream: version: no answer in %d ms\n", ms);
		close(fd);
		return 1;
	}
	/* the TLVs end at the length in the header, not at the end of the datagram */
	if ((size_t)(qmi_buf[5] | qmi_buf[6] << 8) < (size_t)n - 7)
		n = 7 + (qmi_buf[5] | qmi_buf[6] << 8);
	printf("ssc-stream: version response (qmi type %u msg 0x%x) tlvs: ", qmi_buf[0],
	       qmi_buf[3] | qmi_buf[4] << 8);
	hex(qmi_buf + 7, n - 7);
	printf("\n");
	/* TLV 0x10: u16 length + {1 major, 2 minor, 3 patch, 4-6 sensor_*} */
	for (size_t off = 7; off + 3 <= (size_t)n;) {
		unsigned int t = qmi_buf[off], l = qmi_buf[off + 1] | qmi_buf[off + 2] << 8;
		const uint8_t *v = qmi_buf + off + 3;

		if (off + 3 + l > (size_t)n)
			break;
		if (t == 0x10 && l >= 2) {
			const uint8_t *p = v + 2, *end = v + l;
			struct pbf f;
			unsigned int val[7] = { 0 };

			while (!pb_next(&p, end, &f))
				if (f.field >= 1 && f.field <= 6 && f.wt == 0)
					val[f.field] = f.v;
			printf("ssc-stream: version %u.%u.%u (sensor %u.%u.%u)\n", val[1], val[2],
			       val[3], val[4], val[5], val[6]);
		}
		off += 3 + l;
	}
	close(fd);
	return 0;
}

static void summary(struct sensor *s)
{
	double dt = s->t_last - s->t_first;

	printf("ssc-stream: %s %d events (%d reliable)", s->type, s->events, s->reliable);
	if (s->events && s->mag_sum > 0)
		printf(", mean %.2f magnitude", s->mag_sum / s->events);
	if (s->events > 1 && dt > 0)
		printf(", %.1f Hz (arrival), ticks/s %.4g", (s->events - 1) / dt,
		       (double)(s->ticks_last - s->ticks_first) / dt);
	/* the arrival rate counts the FIFO burst after enable; the timestamps don't */
	if (s->events > 1 && s->ticks_last > s->ticks_first)
		printf(", %.1f Hz (timestamps)",
		       (s->events - 1) * TICK_HZ / (double)(s->ticks_last - s->ticks_first));
	printf("\n");
}

int main(int argc, char **argv)
{
	int ms = 3000, limit_s = 10, opt, version = 0, rc = 0;
	double rate = 50;
	unsigned long ul;
	char *endp;
	unsigned int batch_us = 0;
	struct sigaction sa = { .sa_handler = on_sig };
	struct suid lookup = { SUID_LOOKUP, SUID_LOOKUP };
	double t_end;

	ssc_prog = "ssc-stream";
	setvbuf(stdout, NULL, _IOLBF, 0);
	while ((opt = getopt(argc, argv, "t:r:n:d:b:aV")) != -1) {
		switch (opt) {
		/* digits only and bounded: a negative -t made poll() wait for ever in -V */
		case 't':
			if (ssc_parse_uint(optarg, 600000, &ul))
				goto usage;
			ms = ul;
			break;
		case 'r':
			rate = strtod(optarg, &endp);
			if (endp == optarg || *endp || !isfinite(rate) || rate > 1e6)
				goto usage;
			break;
		case 'n':
			if (ssc_parse_uint(optarg, 1000000000, &ul))
				goto usage;
			opt_count = ul;
			break;
		case 'd':
			if (ssc_parse_uint(optarg, 10000000, &ul))
				goto usage;
			limit_s = ul;
			break;
		case 'b':
			if (ssc_parse_uint(optarg, 0xffffffffUL, &ul))
				goto usage;
			batch_us = ul;
			break;
		case 'a': opt_all = 1; break;
		case 'V': version = 1; break;
		default: goto usage;
		}
	}
	if (rate <= 0 || opt_count <= 0 || limit_s <= 0 || (!version && optind >= argc))
		goto usage;
	for (int i = optind; i < argc && n_sens < MAX_TYPES; i++) {
		memset(&sens[n_sens], 0, sizeof(sens[0]));
		sens[n_sens].type = argv[i];
		sens[n_sens].stream_type = -1;
		sens[n_sens].fd = -1;
		n_sens++;
	}
	sigaction(SIGINT, &sa, NULL);
	sigaction(SIGTERM, &sa, NULL);

	if (find_ssc(ms)) {
		printf("ssc-stream: no QRTR service %d within %d ms\n", SSC_SERVICE, ms);
		return 1;
	}
	printf("ssc-stream: SSC service %d at node %u port %u\n", SSC_SERVICE, ssc_node, ssc_port);
	if (version)
		return do_version(ms);

	/* lookup, attributes, enable: one sensor at a time */
	for (int i = 0; i < n_sens && !stop; i++) {
		struct sensor *s = &sens[i];
		struct evctx c = { .s = s };
		uint8_t pl[64], rq[16];
		struct pb b = { pl, 0, sizeof(pl) };
		int k, oc;

		pb_bytes(&b, 1, s->type, strlen(s->type));
		pb_tag(&b, 2, 0);
		pb_varint(&b, 0);
		pb_tag(&b, 3, 0);
		pb_varint(&b, 0);	/* all instances, take the first */
		if (b.n > b.cap) {	/* a long TYPE: build_msg would read past pl[] */
			printf("ssc-stream: %s: type name too long\n", s->type);
			continue;
		}
		if (request(&c, lookup, MSG_SUID_REQ, pl, b.n, &c.got_suid, ms) || !c.got_suid) {
			printf("ssc-stream: %s: no SUID\n", s->type);
			continue;
		}
		s->id = c.first_suid;
		s->have_suid = 1;
		request(&c, s->id, MSG_ATTR_REQ, (const uint8_t *)"", 0, &c.got_attrs, ms);
		printf("ssc-stream: %s suid %016llx%016llx %s stream_type=%s\n", s->type,
		       (unsigned long long)s->id.hi, (unsigned long long)s->id.lo,
		       s->name[0] ? s->name : "?",
		       s->stream_type == 0 ? "streaming" : s->stream_type == 1 ? "on-change" :
		       s->stream_type == 2 ? "single-output" : "unknown");

		/* on-change if the attribute says so; unknown: accel/gyro/mag stream */
		oc = s->stream_type == 1 ||
		     (s->stream_type < 0 && strcmp(s->type, "accel") && strcmp(s->type, "gyro") &&
		      strcmp(s->type, "mag"));
		s->fd = open_to_ssc();
		if (s->fd < 0)
			continue;
		s->enabled = 1;
		s->resp_count = 0;	/* responses of the lookup sockets were counted too */
		if (oc) {
			k = send_to_ssc(s->fd, s->id, MSG_ENABLE_OC, NULL, 0, 0, batch_us);
		} else {
			struct pb r = { rq, 0, sizeof(rq) };

			float fr = rate;
			uint32_t fu;

			memcpy(&fu, &fr, 4);
			pb_fixed(&r, 1, fu, 4);
			k = send_to_ssc(s->fd, s->id, MSG_ENABLE_RATE, rq, r.n, 1, batch_us);
		}
		if (k) {
			printf("ssc-stream: %s enable: send failed: %s\n", s->type, strerror(errno));
			close(s->fd);
			s->fd = -1;
			s->enabled = 0;
		} else if (oc) {
			printf("ssc-stream: %s enable on-change\n", s->type);
		} else {
			printf("ssc-stream: %s enable rate %g Hz\n", s->type, rate);
		}
	}

	/* the stream loop */
	t_end = boot_s() + limit_s;
	while (!stop && boot_s() < t_end) {
		struct pollfd pfd[MAX_TYPES];
		int map[MAX_TYPES], n = 0, busy = 0;

		/*
		 * Done sensors stay in the set and are drained without
		 * printing: in S2 their unread samples filled the socket and
		 * the disable response was lost ("no response in 500 ms").
		 */
		for (int i = 0; i < n_sens; i++)
			if (sens[i].fd >= 0) {
				pfd[n].fd = sens[i].fd;
				pfd[n].events = POLLIN;
				map[n++] = i;
				busy += !sens[i].done;
			}
		if (!busy)
			break;
		if (poll(pfd, n, 200) <= 0)
			continue;
		for (int j = 0; j < n; j++) {
			struct evctx c = { .s = &sens[map[j]] };

			if (pfd[j].revents & POLLIN)
				drain(&c, pfd[j].fd);
			else if (pfd[j].revents & (POLLERR | POLLHUP | POLLNVAL)) {
				close(sens[map[j]].fd);	/* else poll returns at once forever */
				sens[map[j]].fd = -1;
				sens[map[j]].done = 1;
			}
		}
	}

	/* disable (msg 10) on the same socket, wait for the response, close */
	for (int i = 0; i < n_sens; i++) {
		struct sensor *s = &sens[i];
		struct evctx c = { .s = s };
		int before = s->resp_count;

		if (s->fd < 0)
			continue;
		s->enabled = 2;
		if (send_to_ssc(s->fd, s->id, MSG_DISABLE, NULL, 0, 0, 0)) {
			printf("ssc-stream: %s disable: send failed: %s\n", s->type, strerror(errno));
		} else {
			for (int w = 0; w < 5 && s->resp_count == before; w++) {
				struct pollfd pfd = { .fd = s->fd, .events = POLLIN };

				if (poll(&pfd, 1, 100) > 0 && (pfd.revents & POLLIN))
					drain(&c, s->fd);
			}
			if (s->resp_count > before)
				printf("ssc-stream: %s disable: qmi result %d\n", s->type,
				       s->qmi_result);
			else
				printf("ssc-stream: %s disable: no response in 500 ms\n", s->type);
		}
		close(s->fd);
		s->fd = -1;
	}

	for (int i = 0; i < n_sens; i++) {
		summary(&sens[i]);
		if (!sens[i].events)
			rc = 1;
		else if (!sens[i].reliable && rc != 1)
			rc = 3;
	}
	return rc;
usage:
	fprintf(stderr, "usage: %s [-t MS] [-r HZ] [-n COUNT] [-d SECONDS] [-b BATCH_US] [-a] [-V] TYPE...\n",
		argv[0]);
	return 2;
}
