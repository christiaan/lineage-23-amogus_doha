// SPDX-License-Identifier: GPL-2.0
/*
 * ssc-list: ask the ADSP sensor core (SSC, QMI service 400 over QRTR)
 * which sensors it has, and print one line per sensor with its
 * attributes. For doha's mainline init report (Forgejo #156,
 * docs/mainline/SENSORS.md).
 *
 * Usage: ssc-list [-t MS] [DATATYPE...]
 *   Looks up every SUID ("" = all sensors) plus each DATATYPE given
 *   (default: accel gyro mag ambient_light proximity), then reads the
 *   attributes (name, vendor, type, availability, ...) of every SUID
 *   found. -t is the time each of the two phases may take (default
 *   3000 ms). Exit status: 0 if at least one physical sensor was
 *   listed, 3 if the SSC answered but listed none (as before hexagonrpcd
 *   has served the registry), 1 if it did not answer, 2 on usage.
 *
 * Protocol (docs/clean-room/sensors.md, "Messages and sequences"; field
 * numbers also in libssc's .proto files):
 *   QMI message 0x20 to service 400: TLV 0x01 = u16 length + protobuf
 *   request, TLV 0x10 = 1 (large reports). Response 0x20 (TLV 0x02 =
 *   QMI result), then indications 0x21/0x22 with TLV 0x02 = u16 length
 *   + protobuf event.
 *   request: 1 suid {1 low, 2 high: fixed64}, 2 msg_id fixed32,
 *            3 config {1 processor = 1 (APSS), 2 suspend mode = 0},
 *            4 body {2 payload bytes}
 *   event:   1 suid, 2* {1 msg_id fixed32, 2 timestamp fixed64, 3 payload}
 *   msg 512 to the lookup sensor (suid all 0xAB): {1 data_type,
 *            2 register_updates, 3 default_only}; answer msg 768:
 *            {1 data_type, 2* suid}
 *   msg 1 to a sensor: attribute request (empty payload); answer msg
 *            128: {1* attr {1 id, 2 {1* value {1 array, 2 string,
 *            3 float, 4 int (fixed64), 5 bool}}}}
 *
 * Each request goes out on its own QRTR socket (its own QMI client), as
 * the Android HAL does; one client per stream keeps requests to the same
 * sensor from replacing each other. Read only: it never enables a
 * stream or changes a setting.
 */
#include "ssc-common.h"

#define MAX_TYPES	64	/* lookups: "" plus up to 63 data types */
#define MAX_SUID	128
#define MAX_REQ		(MAX_TYPES + MAX_SUID)

struct req {
	int fd;
	struct suid target;
	char type[40];		/* lookup: the data type asked for */
	int sensor;		/* attribute request: index into sensors[] */
	int answered;		/* got the event we wait for */
	int dead;		/* socket error (e.g. the SSC went away) */
	int qmi_result;		/* -1 until a QMI response came */
	int n_suid;		/* lookup: SUIDs in the answer */
};

struct sensor {
	struct suid id;
	char name[48], vendor[48], type[40];
	long long hw_id, version;
	int available, physical, have_attrs;
};

static struct req reqs[MAX_REQ];
static int n_reqs;
static struct sensor sensors[MAX_SUID];
static int n_sensors;

/* Send one SSC request on a new socket; returns the reqs[] index or -1. */
static int send_req(struct suid target, uint32_t msg_id, const uint8_t *payload,
		    size_t plen)
{
	struct sockaddr_qrtr sq = { .sq_family = AF_QIPCRTR };
	uint8_t msg[600];
	size_t n;
	struct req *r;

	if (n_reqs >= MAX_REQ)
		return -1;
	n = build_msg(msg, target, msg_id, payload, plen);
	if (!n)
		return -1;
	r = &reqs[n_reqs];
	memset(r, 0, sizeof(*r));
	r->target = target;
	r->sensor = -1;
	r->qmi_result = -1;
	r->fd = socket(AF_QIPCRTR, SOCK_DGRAM, 0);
	if (r->fd < 0)
		return -1;
	sq.sq_node = ssc_node;
	sq.sq_port = ssc_port;
	if (sendto(r->fd, msg, n, 0, (void *)&sq, sizeof(sq)) < 0) {
		close(r->fd);
		return -1;
	}
	return n_reqs++;
}

static int sensor_index(struct suid id)
{
	for (int i = 0; i < n_sensors; i++)
		if (sensors[i].id.lo == id.lo && sensors[i].id.hi == id.hi)
			return i;
	if (n_sensors >= MAX_SUID)
		return -1;
	memset(&sensors[n_sensors], 0, sizeof(sensors[0]));
	sensors[n_sensors].id = id;
	sensors[n_sensors].hw_id = -1;
	sensors[n_sensors].version = -1;
	sensors[n_sensors].available = -1;
	sensors[n_sensors].physical = -1;
	return n_sensors++;
}

/* The SSC's strings carry their NUL; stop there, mask anything unprintable. */
static void copy_str(char *dst, size_t cap, const uint8_t *d, size_t len)
{
	size_t i;

	for (i = 0; i < len && i < cap - 1 && d[i]; i++)
		dst[i] = d[i] >= 0x20 && d[i] <= 0x7e ? d[i] : '?';
	dst[i] = 0;
}

/* attribute: 1 id, 2 {1* value {2 str, 4 int, 5 bool, ...}}; first value only */
static void attr(struct sensor *s, const uint8_t *d, size_t len)
{
	const uint8_t *p = d, *end = d + len;
	const uint8_t *val = NULL;
	size_t vlen = 0;
	struct pbf f;
	long id = -1;

	while (!pb_next(&p, end, &f)) {
		if (f.field == 1 && f.wt == 0)
			id = (long)f.v;
		else if (f.field == 2 && f.wt == 2) {
			const uint8_t *q = f.d;
			struct pbf g;

			while (!pb_next(&q, f.d + f.len, &g))
				if (g.field == 1 && g.wt == 2 && !val) {
					val = g.d;
					vlen = g.len;
				}
		}
	}
	if (!val)
		return;
	p = val;
	end = val + vlen;
	while (!pb_next(&p, end, &f)) {
		switch (id) {
		case 0:		/* name */
			if (f.field == 2 && f.wt == 2)
				copy_str(s->name, sizeof(s->name), f.d, f.len);
			break;
		case 1:		/* vendor */
			if (f.field == 2 && f.wt == 2)
				copy_str(s->vendor, sizeof(s->vendor), f.d, f.len);
			break;
		case 2:		/* data type */
			if (f.field == 2 && f.wt == 2)
				copy_str(s->type, sizeof(s->type), f.d, f.len);
			break;
		case 3:		/* available */
			if (f.field == 5)
				s->available = !!f.v;
			break;
		case 4:		/* version */
			if (f.field == 4)
				s->version = (long long)f.v;
			break;
		case 18:	/* hw_id */
			if (f.field == 4)
				s->hw_id = (long long)f.v;
			break;
		case 21:	/* physical sensor */
			if (f.field == 5)
				s->physical = !!f.v;
			break;
		}
	}
}

/* One protobuf event (indication payload) for request r. */
static void event(struct req *r, const uint8_t *d, size_t len)
{
	const uint8_t *p = d, *end = d + len;
	struct pbf f;

	while (!pb_next(&p, end, &f)) {
		const uint8_t *q, *pl = NULL;
		uint32_t msg_id = 0;
		size_t pll = 0;
		struct pbf g;

		if (f.field != 2 || f.wt != 2)
			continue;
		q = f.d;
		while (!pb_next(&q, f.d + f.len, &g)) {
			if (g.field == 1)
				msg_id = g.v;
			else if (g.field == 3 && g.wt == 2) {
				pl = g.d;
				pll = g.len;
			}
		}
		if (!pl)
			continue;
		q = pl;
		if (msg_id == MSG_SUID_EVENT && r->sensor < 0) {
			while (!pb_next(&q, pl + pll, &g))
				if (g.field == 2 && g.wt == 2) {
					sensor_index(pb_suid(g.d, g.len));
					r->n_suid++;
				}
			r->answered = 1;
		} else if (msg_id == MSG_ATTR_EVENT && r->sensor >= 0) {
			struct sensor *s = &sensors[r->sensor];

			while (!pb_next(&q, pl + pll, &g))
				if (g.field == 1 && g.wt == 2)
					attr(s, g.d, g.len);
			s->have_attrs = 1;
			r->answered = 1;
		}
	}
}

/* Indication payload (protobuf event) for request r. */
static void on_ind(void *ctx, const uint8_t *pb, size_t len)
{
	event(ctx, pb, len);
}

/* Read one QMI message from r's socket. */
static void receive(struct req *r)
{
	struct qmi_rx rx;

	if (qmi_receive(r->fd, &rx, r, on_ind) && rx.type == QMI_RESPONSE &&
	    rx.msg_id == QMI_SNS_CLIENT && rx.result >= 0)
		r->qmi_result = rx.result;
}


/* Poll reqs[first..n_reqs) until all are answered or ms have passed. */
static void wait_all(int first, int ms)
{
	long end = now_ms() + ms;
	struct pollfd pfd[MAX_REQ];

	for (;;) {
		int n = 0, left = end - now_ms();

		for (int i = first; i < n_reqs; i++)
			if (!reqs[i].answered && !reqs[i].dead) {
				pfd[n].fd = reqs[i].fd;
				pfd[n].events = POLLIN;
				n++;
			}
		if (!n || left <= 0 || poll(pfd, n, left) <= 0)
			return;
		for (int i = 0; i < n; i++) {
			for (int j = first; j < n_reqs; j++) {
				if (reqs[j].fd != pfd[i].fd)
					continue;
				if (pfd[i].revents & POLLIN)
					receive(&reqs[j]);
				else if (pfd[i].revents & (POLLERR | POLLHUP | POLLNVAL))
					reqs[j].dead = 1;	/* else poll() spins */
			}
		}
	}
}

int main(int argc, char **argv)
{
	static const char *const def_types[] = { "accel", "gyro", "mag", "ambient_light",
						 "proximity", NULL };
	const char *types[MAX_TYPES];
	int n_types = 0, ms = 3000, first_attr, replied = 0, with_attrs = 0, physical = 0;
	int i, opt;
	unsigned long ul;
	struct suid lookup = { SUID_LOOKUP, SUID_LOOKUP };

	setvbuf(stdout, NULL, _IOLBF, 0);
	while ((opt = getopt(argc, argv, "t:")) != -1) {
		if (opt != 't') {
			fprintf(stderr, "usage: %s [-t MS] [DATATYPE...]\n", argv[0]);
			return 2;
		}
		if (ssc_parse_uint(optarg, 600000, &ul)) {
			fprintf(stderr, "usage: %s [-t MS] [DATATYPE...]\n", argv[0]);
			return 2;
		}
		ms = ul;
	}
	types[n_types++] = "";
	if (optind < argc)
		for (i = optind; i < argc && n_types < MAX_TYPES; i++)
			types[n_types++] = argv[i];
	else
		for (i = 0; def_types[i]; i++)
			types[n_types++] = def_types[i];

	if (find_ssc(ms)) {
		printf("ssc-list: no QRTR service %d within %d ms\n", SSC_SERVICE, ms);
		return 1;
	}
	printf("ssc-list: SSC service %d at node %u port %u\n", SSC_SERVICE, ssc_node, ssc_port);

	/* Phase 1: SUID lookups */
	for (i = 0; i < n_types; i++) {
		uint8_t pl[64];
		struct pb b = { pl, 0, sizeof(pl) };
		int k;

		pb_bytes(&b, 1, types[i], strlen(types[i]));
		pb_tag(&b, 2, 0);
		pb_varint(&b, 0);	/* no updates */
		pb_tag(&b, 3, 0);
		pb_varint(&b, 0);	/* all sensors, not only the default */
		if (b.n > b.cap)
			continue;
		k = send_req(lookup, MSG_SUID_REQ, pl, b.n);
		if (k < 0)
			printf("ssc-list: lookup '%s': send failed: %s\n", types[i], strerror(errno));
		else
			snprintf(reqs[k].type, sizeof(reqs[k].type), "%s", types[i]);
	}
	wait_all(0, ms);
	{
		char l[512];
		int len = snprintf(l, sizeof(l), "ssc-list: lookups (data type:SUIDs):");

		for (i = 0; i < n_reqs; i++)
			replied += reqs[i].qmi_result >= 0;
		for (i = 0; i < n_reqs && len < (int)sizeof(l); i++) {
			if (reqs[i].answered)
				len += snprintf(l + len, sizeof(l) - len, " %s:%d",
						reqs[i].type[0] ? reqs[i].type : "(all)",
						reqs[i].n_suid);
			else
				len += snprintf(l + len, sizeof(l) - len, " %s:%s",
						reqs[i].type[0] ? reqs[i].type : "(all)",
						reqs[i].dead ? "error" :
						reqs[i].qmi_result < 0 ? "no-reply" : "no-event");
		}
		printf("%s\n", l);
	}
	for (i = 0; i < n_reqs; i++)
		if (reqs[i].qmi_result > 0)
			printf("ssc-list: lookup '%s': QMI result %d\n", reqs[i].type,
			       reqs[i].qmi_result);

	/* Phase 2: attributes of every SUID found */
	first_attr = n_reqs;
	for (i = 0; i < n_sensors; i++) {
		uint8_t empty = 0;
		int k = send_req(sensors[i].id, MSG_ATTR_REQ, &empty, 0);

		if (k >= 0)
			reqs[k].sensor = i;
		else
			printf("ssc-list: attribute request %d: send failed: %s\n", i, strerror(errno));
	}
	wait_all(first_attr, ms);

	for (i = 0; i < n_sensors; i++)
		with_attrs += sensors[i].have_attrs;
	printf("ssc-list: %d sensor(s) (SUIDs), %d with attributes\n", n_sensors, with_attrs);
	/* physical sensors: one line each */
	for (i = 0; i < n_sensors; i++) {
		struct sensor *s = &sensors[i];

		if (!s->have_attrs || s->physical != 1)
			continue;
		physical++;
		printf("ssc: %-18s %s (%s) physical%s", s->type[0] ? s->type : "?",
		       s->name[0] ? s->name : "?", s->vendor[0] ? s->vendor : "?",
		       s->available == 0 ? " UNAVAILABLE" : "");
		if (s->hw_id >= 0)
			printf(" hw_id %lld", s->hw_id);
		printf("\n");
	}
	/* the rest (algorithms, helpers): their data types, a few lines */
	{
		char l[180];
		int len = 0;

		for (i = 0; i <= n_sensors; i++) {
			struct sensor *s = &sensors[i];
			char t[64];
			int tl = 0;

			if (i < n_sensors) {
				if (s->have_attrs && s->physical == 1)
					continue;
				if (!s->have_attrs)
					tl = snprintf(t, sizeof(t), " %016llx%016llx(no attributes)",
						      (unsigned long long)s->id.hi,
						      (unsigned long long)s->id.lo);
				else
					tl = snprintf(t, sizeof(t), " %s%s", s->type[0] ? s->type : "?",
						      s->available == 0 ? "(unavailable)" : "");
				if (tl >= (int)sizeof(t))
					tl = sizeof(t) - 1;
			}
			if (len && (i == n_sensors || len + tl >= (int)sizeof(l) - 1)) {
				printf("ssc: other:%s\n", l);
				len = 0;
			}
			if (i < n_sensors) {
				memcpy(l + len, t, tl + 1);
				len += tl;
			}
		}
	}
	for (i = 0; i < n_reqs; i++)
		close(reqs[i].fd);
	return !replied ? 1 : physical ? 0 : 3;
}
