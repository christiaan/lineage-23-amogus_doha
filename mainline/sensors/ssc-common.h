/* SPDX-License-Identifier: GPL-2.0 OR Apache-2.0 */
/*
 * ssc-common.h: what ssc-list and ssc-stream share: the protobuf
 * encoder/decoder for the few wire types the SSC uses, the QRTR name
 * server lookup of QMI service 400, and the QMI framing of SSC client
 * requests (0x20) and of the answers (response 0x20, indications
 * 0x21/0x22). Moved out of ssc-list.c unchanged for ssc-stream
 * (Forgejo #225); protocol notes are in ssc-list.c and
 * docs/mainline/SENSORS.md. Static inline only: include it once per
 * program.
 */
#ifndef SSC_COMMON_H
#define SSC_COMMON_H

#include <errno.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include <linux/qrtr.h>

#define SSC_SERVICE	400
#define QMI_REQUEST	0
#define QMI_RESPONSE	2
#define QMI_INDICATION	4
#define QMI_SNS_CLIENT	0x20
#define QMI_SNS_REPORT	0x21
#define QMI_SNS_JUMBO	0x22
#define QMI_SNS_VERSION	0x24

#define MSG_ATTR_REQ	1
#define MSG_ATTR_EVENT	128
#define MSG_SUID_REQ	512
#define MSG_SUID_EVENT	768
#define SUID_LOOKUP	0xababababababababULL

#define BUF_SIZE	65536

struct suid {
	uint64_t lo, hi;
};

/* program name for find_ssc's messages ("ssc-list: ..."); main() may set it */
static const char *ssc_prog = "ssc-list";
static uint32_t ssc_node, ssc_port;
static uint16_t txn = 1;
static uint8_t qmi_buf[BUF_SIZE];

/*
 * Option value: decimal digits only (no sign, no space, no 0x or octal
 * prefix: atoi/strtoul(.., 0) took "-1" as 4294967295 and "010" as 8) and
 * at most max. 0 and *out set, or -1.
 */
static inline int ssc_parse_uint(const char *s, unsigned long max, unsigned long *out)
{
	unsigned long v = 0;

	if (!*s)
		return -1;
	for (; *s; s++) {
		unsigned long d = (unsigned long)(*s - '0');

		/* max - d would wrap for max < 9 and let "9" pass a max of 5 */
		if (*s < '0' || *s > '9' || v > max / 10 || (v == max / 10 && d > max % 10))
			return -1;
		v = v * 10 + d;
	}
	*out = v;
	return 0;
}

/* ---- protobuf, the few wire types the SSC uses ---- */

struct pb {
	uint8_t *p;
	size_t n, cap;
};

static inline void pb_byte(struct pb *b, uint8_t v)
{
	if (b->n < b->cap)
		b->p[b->n] = v;
	b->n++;
}

static inline void pb_varint(struct pb *b, uint64_t v)
{
	do {
		pb_byte(b, (v & 0x7f) | (v > 0x7f ? 0x80 : 0));
		v >>= 7;
	} while (v);
}

static inline void pb_tag(struct pb *b, unsigned int field, unsigned int wt)
{
	pb_varint(b, field << 3 | wt);
}

static inline void pb_fixed(struct pb *b, unsigned int field, uint64_t v, int bytes)
{
	pb_tag(b, field, bytes == 8 ? 1 : 5);
	for (int i = 0; i < bytes; i++)
		pb_byte(b, v >> (8 * i));
}

static inline void pb_bytes(struct pb *b, unsigned int field, const void *d, size_t len)
{
	pb_tag(b, field, 2);
	pb_varint(b, len);
	for (size_t i = 0; i < len; i++)
		pb_byte(b, ((const uint8_t *)d)[i]);
}

/* One field from [*p, end): 0 on success, -1 at the end or on bad data. */
struct pbf {
	unsigned int field, wt;
	uint64_t v;		/* varint / fixed value */
	const uint8_t *d;	/* length-delimited data */
	size_t len;
};

static inline int pb_get_varint(const uint8_t **p, const uint8_t *end, uint64_t *v)
{
	*v = 0;
	for (int s = 0; s < 64 && *p < end; s += 7) {
		uint8_t c = *(*p)++;

		*v |= (uint64_t)(c & 0x7f) << s;
		if (!(c & 0x80))
			return 0;
	}
	return -1;
}

static inline int pb_next(const uint8_t **p, const uint8_t *end, struct pbf *f)
{
	uint64_t key;

	if (*p >= end || pb_get_varint(p, end, &key))
		return -1;
	f->field = key >> 3;
	f->wt = key & 7;
	f->v = 0;
	f->d = NULL;
	f->len = 0;
	switch (f->wt) {
	case 0:
		return pb_get_varint(p, end, &f->v);
	case 1:
	case 5: {
		int n = f->wt == 1 ? 8 : 4;

		if (end - *p < n)
			return -1;
		for (int i = 0; i < n; i++)
			f->v |= (uint64_t)(*p)[i] << (8 * i);
		*p += n;
		return 0;
	}
	case 2:
		if (pb_get_varint(p, end, &f->v) || f->v > (uint64_t)(end - *p))
			return -1;
		f->d = *p;
		f->len = f->v;
		*p += f->len;
		return 0;
	}
	return -1;
}

static inline struct suid pb_suid(const uint8_t *d, size_t len)
{
	const uint8_t *p = d, *end = d + len;
	struct suid s = { 0, 0 };
	struct pbf f;

	while (!pb_next(&p, end, &f)) {
		if (f.field == 1 && f.wt == 1)
			s.lo = f.v;
		else if (f.field == 2 && f.wt == 1)
			s.hi = f.v;
	}
	return s;
}

/* ---- QRTR / QMI ---- */

static inline long now_ms(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec * 1000L + ts.tv_nsec / 1000000;
}

/* Ask the name server for service 400; 0 and ssc_node/port set if found. */
static inline int find_ssc(int ms)
{
	struct sockaddr_qrtr sq;
	socklen_t sl = sizeof(sq);
	struct qrtr_ctrl_pkt pkt;
	long end = now_ms() + ms;
	int fd, found = -1;

	fd = socket(AF_QIPCRTR, SOCK_DGRAM, 0);
	if (fd < 0 || getsockname(fd, (struct sockaddr *)&sq, &sl)) {
		printf("%s: QRTR socket: %s\n", ssc_prog, strerror(errno));
		if (fd >= 0)
			close(fd);
		return -1;
	}
	sq.sq_port = QRTR_PORT_CTRL;
	memset(&pkt, 0, sizeof(pkt));
	pkt.cmd = QRTR_TYPE_NEW_LOOKUP;
	pkt.server.service = SSC_SERVICE;
	if (sendto(fd, &pkt, sizeof(pkt), 0, (struct sockaddr *)&sq, sizeof(sq)) < 0) {
		printf("%s: lookup: %s\n", ssc_prog, strerror(errno));
		close(fd);
		return -1;
	}
	while (found < 0 && now_ms() < end) {
		struct pollfd pfd = { .fd = fd, .events = POLLIN, .revents = 0 };
		long left = end - now_ms();
		ssize_t r;

		/* the clock moved on since the loop test: a negative timeout would block for good */
		if (left <= 0 || poll(&pfd, 1, left > 0x7fffffff ? 0x7fffffff : (int)left) <= 0)
			break;
		r = recv(fd, &pkt, sizeof(pkt), 0);
		if (r < (ssize_t)sizeof(pkt) || pkt.cmd != QRTR_TYPE_NEW_SERVER)
			continue;
		if (!pkt.server.service && !pkt.server.node && !pkt.server.port)
			continue;	/* end of the current list; keep waiting */
		if (pkt.server.service == SSC_SERVICE) {
			ssc_node = pkt.server.node;
			ssc_port = pkt.server.port;
			found = 0;
		}
	}
	close(fd);
	return found;
}


/*
 * QMI message 0x20 carrying one SSC request; returns its length or 0.
 * body: sns_std_request {1 batching {1 batch_period us} (only if
 * batch_us), 2 payload (only if has_payload)}; field 4 of the request
 * is always sent, empty if there is neither (a disable, or on-change
 * enable).
 */
static inline size_t build_msg_full(uint8_t *msg, struct suid target, uint32_t msg_id,
				    const uint8_t *payload, size_t plen, int has_payload,
				    uint32_t batch_us, int wakeup)
{
	uint8_t pbuf[512], suid[24], cfg[8], body[300], bat[8];
	struct pb s = { suid, 0, sizeof(suid) }, c = { cfg, 0, sizeof(cfg) };
	struct pb bd = { body, 0, sizeof(body) }, rq = { pbuf, 0, sizeof(pbuf) };
	struct pb bt = { bat, 0, sizeof(bat) };
	size_t n = 0;

	pb_fixed(&s, 1, target.lo, 8);
	pb_fixed(&s, 2, target.hi, 8);
	pb_tag(&c, 1, 0);
	pb_varint(&c, 1);	/* processor: APSS */
	pb_tag(&c, 2, 0);
	pb_varint(&c, wakeup ? 0 : 1);	/* delivery: 0 wakeup, 1 no-wakeup */
	if (batch_us) {
		pb_tag(&bt, 1, 0);
		pb_varint(&bt, batch_us);
		pb_bytes(&bd, 1, bat, bt.n);
	}
	if (has_payload)
		pb_bytes(&bd, 2, payload, plen);
	if (bd.n > bd.cap)
		return 0;
	pb_bytes(&rq, 1, suid, s.n);
	pb_fixed(&rq, 2, msg_id, 4);
	pb_bytes(&rq, 3, cfg, c.n);
	pb_bytes(&rq, 4, body, bd.n);
	if (rq.n > rq.cap)
		return 0;

	/* QMI header: type, txn, msg id, length of the TLVs */
	msg[n++] = QMI_REQUEST;
	msg[n++] = txn & 0xff;
	msg[n++] = txn >> 8;
	txn++;
	msg[n++] = QMI_SNS_CLIENT & 0xff;
	msg[n++] = QMI_SNS_CLIENT >> 8;
	n += 2;			/* length, below */
	msg[n++] = 0x01;	/* TLV 0x01: u16 length + request */
	msg[n++] = (rq.n + 2) & 0xff;
	msg[n++] = (rq.n + 2) >> 8;
	msg[n++] = rq.n & 0xff;
	msg[n++] = rq.n >> 8;
	memcpy(msg + n, pbuf, rq.n);
	n += rq.n;
	msg[n++] = 0x10;	/* TLV 0x10: large reports */
	msg[n++] = 1;
	msg[n++] = 0;
	msg[n++] = 1;
	msg[5] = (n - 7) & 0xff;
	msg[6] = (n - 7) >> 8;
	return n;
}

/*
 * The tools' form: wakeup delivery (the ADSP wakes the AP for every
 * event; nothing suspends in the initramfs). The HAL asks no-wakeup for
 * everything but proximity, so the SSC buffers while the AP sleeps.
 */
static inline size_t build_msg_ex(uint8_t *msg, struct suid target, uint32_t msg_id,
				  const uint8_t *payload, size_t plen, int has_payload,
				  uint32_t batch_us)
{
	return build_msg_full(msg, target, msg_id, payload, plen, has_payload, batch_us, 1);
}

/* The ssc-list form: a payload field is always sent, no batching. */
static inline size_t build_msg(uint8_t *msg, struct suid target, uint32_t msg_id,
			       const uint8_t *payload, size_t plen)
{
	return build_msg_ex(msg, target, msg_id, payload, plen, 1, 0);
}

/* What qmi_receive() saw in one QMI message. */
struct qmi_rx {
	unsigned int type, msg_id;
	int result;		/* response 0x20: QMI result (TLV 0x02), else -1 */
	int sns_result;		/* response 0x20: TLV 0x11 (SSC error code), else -1 */
	uint64_t client_id;	/* response 0x20 TLV 0x10 or indication TLV 0x01 */
	int have_client_id;
	const uint8_t *tlvs;	/* all TLVs (in qmi_buf), for msg ids the caller decodes */
	size_t tlvs_len;
};

/*
 * Read one QMI message from fd (non-blocking). Returns 1 if one was
 * read, else 0. Event payloads of indications 0x21/0x22 (TLV 0x02,
 * with or without the u16 length prefix) go to ind(ctx, pb, len).
 */
static inline int qmi_receive(int fd, struct qmi_rx *rx, void *ctx,
			      void (*ind)(void *ctx, const uint8_t *pb, size_t len))
{
	uint8_t *buf = qmi_buf;
	ssize_t n = recv(fd, buf, BUF_SIZE, MSG_DONTWAIT);
	unsigned int type, msg_id, tlen;
	size_t off = 7;

	memset(rx, 0, sizeof(*rx));
	rx->result = rx->sns_result = -1;
	if (n < 7)
		return 0;
	type = buf[0];
	msg_id = buf[3] | buf[4] << 8;
	tlen = buf[5] | buf[6] << 8;
	if (tlen > n - 7)
		tlen = n - 7;
	rx->type = type;
	rx->msg_id = msg_id;
	rx->tlvs = buf + 7;
	rx->tlvs_len = tlen;
	while (off + 3 <= 7 + tlen) {
		unsigned int t = buf[off], l = buf[off + 1] | buf[off + 2] << 8;
		const uint8_t *v = buf + off + 3;

		if (off + 3 + l > 7 + tlen)
			break;
		if (type == QMI_RESPONSE && msg_id == QMI_SNS_CLIENT && t == 0x02 && l >= 4)
			rx->result = v[0] | v[1] << 8;
		else if (type == QMI_RESPONSE && msg_id == QMI_SNS_CLIENT && t == 0x10 && l >= 8) {
			for (int i = 0; i < 8; i++)
				rx->client_id |= (uint64_t)v[i] << (8 * i);
			rx->have_client_id = 1;
		} else if (type == QMI_RESPONSE && msg_id == QMI_SNS_CLIENT && t == 0x11 && l >= 4)
			rx->sns_result = v[0] | v[1] << 8 | v[2] << 16 | (unsigned int)v[3] << 24;
		else if (type == QMI_INDICATION &&
			 (msg_id == QMI_SNS_REPORT || msg_id == QMI_SNS_JUMBO) &&
			 t == 0x01 && l >= 8) {
			for (int i = 0; i < 8; i++)
				rx->client_id |= (uint64_t)v[i] << (8 * i);
			rx->have_client_id = 1;
		} else if (type == QMI_INDICATION &&
			 (msg_id == QMI_SNS_REPORT || msg_id == QMI_SNS_JUMBO) &&
			 t == 0x02 && l >= 2) {
			unsigned int pl = v[0] | v[1] << 8;

			if (pl == l - 2)
				ind(ctx, v + 2, pl);
			else
				ind(ctx, v, l);	/* no length prefix */
		}
		off += 3 + l;
	}
	return 1;
}

#endif /* SSC_COMMON_H */
