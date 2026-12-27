// SPDX-License-Identifier: Apache-2.0
/*
 * Venus decoder with dma-buf buffers from /dev/dma_heap/system (doha_android
 * #238). Decodes an Annex-B H.264 or HEVC stream on a V4L2 stateful decoder
 * with V4L2_MEMORY_DMABUF on both queues, the way Android's
 * external/v4l2_codec2 does (V4L2Decoder.cpp: input and capture are DMABUF),
 * one access unit per input buffer, then prints the sha256 of the visible
 * NV12 frames, to compare with a software-decoded reference (run.sh).
 *
 * Usage: vdec-dmabuf [-d /dev/videoN] [-c h264|hevc] [-s] [-i] [-o out.nv12] CLIP WIDTH HEIGHT
 *        vdec-dmabuf [-c h264|hevc] --selftest CLIP
 *   -d  decoder node; default: the node whose card name is "Qualcomm Venus video decoder"
 *   -c  codec of CLIP, default h264
 *   -s  the parameter sets (and SEI) in front of the first slice go in a
 *       buffer of their own, the way Codec2 sends the CSD from the
 *       container (avcC/hvcC); default: with the first slice, as in an
 *       Annex-B file (backlog 1031: Codec2 HEVC stalled on p1230)
 *   -i  bitstream (OUTPUT queue) in MMAP instead of dma-buf (isolates the
 *       capture side)
 *   -o  also write the visible NV12 frames to a file
 * Exit 0 if the decode ran and the frame size matches WIDTH x HEIGHT; the
 * checksum comparison is up to the caller. "RESULT" lines are for scripts.
 *
 * Capture layout assumed (venus_helper_get_framesz, vdec_try_fmt): NV12,
 * one plane, Y rows at bytesperline, UV plane starts at
 * bytesperline * fmt.height (height is the aligned scanline count).
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <linux/dma-heap.h>
#include <linux/videodev2.h>
#include <poll.h>
#include <sys/stat.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

/* A test tool: DIE/PDIE exit at once and leave the mmaps, fds and heap
 * buffers to the kernel (process exit frees them). They do remove a half
 * written -o file, so a failed decode leaves no output that looks valid. */
static const char *out_created;
static void die_cleanup(void) { if (out_created) unlink(out_created); }
#define DIE(...) do { fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); die_cleanup(); exit(2); } while (0)
#define PDIE(...) do { int e_ = errno; fprintf(stderr, __VA_ARGS__); fprintf(stderr, ": %s\n", strerror(e_)); die_cleanup(); exit(2); } while (0)

/* The Venus decoder on sdm665 decodes up to 4096x2304. */
#define MAX_DIM 4096u
#define MAX_PIXELS (4096u * 2304u)
#define MAX_CLIP ((size_t)1 << 30) /* clips are a few MiB; refuse 0 and absurd sizes */

/* Whole decimal number in [1, max], nothing else (no sign, space, 0x, tail). */
static unsigned parse_dim(const char *s, unsigned max, const char *what)
{
	unsigned long v = 0;
	const char *p = s;
	if (!*p) DIE("%s: empty", what);
	for (; *p; p++) {
		if (*p < '0' || *p > '9') DIE("%s: '%s' is not a decimal number", what, s);
		v = v * 10 + (unsigned)(*p - '0');
		if (v > max) DIE("%s: '%s' is above %u", what, s, max);
	}
	if (!v) DIE("%s: must be at least 1", what);
	return (unsigned)v;
}

/* ---- sha256 ---- */
struct sha { uint32_t h[8]; uint64_t len; uint8_t buf[64]; unsigned n; };
static const uint32_t K[64] = {
	0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
	0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
	0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
	0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
	0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
	0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
	0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
	0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2 };
#define ROR(x, n) (((x) >> (n)) | ((x) << (32 - (n))))
static void sha_init(struct sha *s)
{
	static const uint32_t i[8] = { 0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,
				       0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19 };
	memcpy(s->h, i, sizeof(i)); s->len = 0; s->n = 0;
}
static void sha_block(struct sha *s, const uint8_t *p)
{
	uint32_t w[64], a, b, c, d, e, f, g, h, t1, t2;
	int i;
	for (i = 0; i < 16; i++)
		w[i] = (uint32_t)p[4*i] << 24 | p[4*i+1] << 16 | p[4*i+2] << 8 | p[4*i+3];
	for (; i < 64; i++) {
		uint32_t s0 = ROR(w[i-15], 7) ^ ROR(w[i-15], 18) ^ (w[i-15] >> 3);
		uint32_t s1 = ROR(w[i-2], 17) ^ ROR(w[i-2], 19) ^ (w[i-2] >> 10);
		w[i] = w[i-16] + s0 + w[i-7] + s1;
	}
	a = s->h[0]; b = s->h[1]; c = s->h[2]; d = s->h[3];
	e = s->h[4]; f = s->h[5]; g = s->h[6]; h = s->h[7];
	for (i = 0; i < 64; i++) {
		t1 = h + (ROR(e, 6) ^ ROR(e, 11) ^ ROR(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + w[i];
		t2 = (ROR(a, 2) ^ ROR(a, 13) ^ ROR(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		h = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
	}
	s->h[0] += a; s->h[1] += b; s->h[2] += c; s->h[3] += d;
	s->h[4] += e; s->h[5] += f; s->h[6] += g; s->h[7] += h;
}
static void sha_update(struct sha *s, const uint8_t *p, size_t n)
{
	s->len += n;
	while (n) {
		size_t k = 64 - s->n < n ? 64 - s->n : n;
		memcpy(s->buf + s->n, p, k); s->n += k; p += k; n -= k;
		if (s->n == 64) { sha_block(s, s->buf); s->n = 0; }
	}
}
static void sha_final(struct sha *s, char *hex)
{
	uint64_t bits = s->len * 8;
	uint8_t pad = 0x80, z = 0, l[8];
	int i;
	sha_update(s, &pad, 1);
	while (s->n != 56) sha_update(s, &z, 1);
	for (i = 0; i < 8; i++) l[i] = bits >> (56 - 8 * i);
	sha_update(s, l, 8);
	for (i = 0; i < 8; i++) sprintf(hex + 8 * i, "%08x", s->h[i]);
}

/* ---- Annex-B access unit splitter ---- */
static int hevc; /* -c hevc */
struct au { size_t off, len; };
static size_t find_sc(const uint8_t *d, size_t n, size_t from, size_t *sclen)
{
	for (size_t i = from; i + 3 <= n; i++)
		if (d[i] == 0 && d[i+1] == 0 && (d[i+2] == 1 || (d[i+2] == 0 && i + 4 <= n && d[i+3] == 1))) {
			*sclen = d[i+2] == 1 ? 3 : 4;
			return i;
		}
	return n;
}
/* NAL classes for the splitter. H.264: slices 1 and 5, a first slice has
 * first_mb_in_slice == 0 (first payload bit set); 12 (filler) stays in the
 * AU. HEVC: VCL types 0-31, first_slice_segment_in_pic_flag is the first bit
 * after the two-byte header; suffix SEI (40), end of sequence/bitstream (36,
 * 37) and filler (38) stay in the AU; every other non-VCL NAL (VPS, SPS, PPS,
 * AUD, prefix SEI, ...) starts the next one. */
static int nal_is_slice(const uint8_t *d, size_t n, size_t nal)
{
	if (nal >= n) return 0;
	if (hevc) return ((d[nal] >> 1) & 0x3f) < 32;
	return (d[nal] & 0x1f) == 1 || (d[nal] & 0x1f) == 5;
}
static int nal_is_first_slice(const uint8_t *d, size_t n, size_t nal)
{
	size_t hdr = hevc ? 2 : 1;
	return nal_is_slice(d, n, nal) && nal + hdr < n && (d[nal + hdr] & 0x80);
}
static int nal_stays_in_au(const uint8_t *d, size_t n, size_t nal)
{
	int t;
	if (nal >= n) return 1;
	if (!hevc) return (d[nal] & 0x1f) == 12;
	t = (d[nal] >> 1) & 0x3f;
	return t == 36 || t == 37 || t == 38 || t == 40;
}
/* Offset of the start code of the first slice in [off, off + len), or len
 * if there is none (relative to off). */
static size_t first_slice_offset(const uint8_t *d, size_t off, size_t len)
{
	size_t sl, pos = find_sc(d, off + len, off, &sl);
	while (pos < off + len) {
		size_t next, nsl;
		if (nal_is_slice(d, off + len, pos + sl)) return pos - off;
		next = find_sc(d, off + len, pos + sl, &nsl);
		pos = next; sl = nsl;
	}
	return len;
}
/* One AU = optional AUD/parameter sets/SEI plus the slice(s) of one picture.
 * A new AU starts at a NAL that does not stay in the AU once a slice was
 * seen, or at a first slice once a slice was seen. */
static int split_aus(const uint8_t *d, size_t n, struct au **out)
{
	size_t cap = 64, cnt = 0, pos, sl, start = n;
	int seen_slice = 0;
	struct au *a = malloc(cap * sizeof(*a));
	if (!a) DIE("out of memory");
	pos = find_sc(d, n, 0, &sl);
	if (pos == n) { free(a); *out = NULL; return 0; }
	start = pos;
	while (pos < n) {
		size_t nal = pos + sl, next, nsl;
		int slice = nal_is_slice(d, n, nal);
		if (seen_slice && (!slice ? !nal_stays_in_au(d, n, nal) : nal_is_first_slice(d, n, nal))) {
			if (cnt == cap) { a = realloc(a, (cap *= 2) * sizeof(*a)); if (!a) DIE("out of memory"); }
			a[cnt].off = start; a[cnt].len = pos - start; cnt++;
			start = pos; seen_slice = 0;
		}
		if (slice) seen_slice = 1;
		next = find_sc(d, n, nal, &nsl);
		pos = next; sl = nsl;
	}
	if (cnt == cap) { a = realloc(a, (cap + 1) * sizeof(*a)); if (!a) DIE("out of memory"); }
	a[cnt].off = start; a[cnt].len = n - start; cnt++;
	*out = a;
	return cnt;
}

static uint8_t *slurp(const char *path, size_t *n)
{
	FILE *f = fopen(path, "rb");
	struct stat st;
	size_t sz;
	uint8_t *b;
	if (!f) PDIE("open %s", path);
	if (fstat(fileno(f), &st) < 0) PDIE("stat %s", path);
	if (!S_ISREG(st.st_mode)) DIE("%s is not a regular file", path);
	if (st.st_size <= 0 || (uint64_t)st.st_size > MAX_CLIP)
		DIE("%s: size %lld is not between 1 and %zu bytes", path, (long long)st.st_size, MAX_CLIP);
	sz = (size_t)st.st_size;
	b = malloc(sz);
	if (!b) DIE("out of memory for %s", path);
	if (fread(b, 1, sz, f) != sz) DIE("short read %s", path);
	fclose(f);
	*n = sz;
	return b;
}

/* ---- dma-heap ---- */
static int heap_fd = -1;
static int heap_alloc(size_t len)
{
	struct dma_heap_allocation_data a = { .len = len, .fd_flags = O_RDWR | O_CLOEXEC };
	if (heap_fd < 0 && (heap_fd = open("/dev/dma_heap/system", O_RDWR | O_CLOEXEC)) < 0)
		PDIE("open /dev/dma_heap/system");
	if (ioctl(heap_fd, DMA_HEAP_IOCTL_ALLOC, &a) < 0) PDIE("DMA_HEAP_IOCTL_ALLOC %zu", len);
	return a.fd;
}
static void sync_buf(int fd, uint64_t flags)
{
	struct dma_buf_sync s = { .flags = flags };
	ioctl(fd, DMA_BUF_IOCTL_SYNC, &s); /* best effort */
}

struct buf { int fd; void *map; size_t size; int queued; };

static int xioctl(int fd, unsigned long req, void *arg, const char *name)
{
	int r;
	do r = ioctl(fd, req, arg); while (r < 0 && errno == EINTR);
	if (r < 0 && name) PDIE("%s", name);
	return r;
}

static int find_decoder(char *path, size_t pl)
{
	for (int i = 0; i < 32; i++) {
		struct v4l2_capability cap;
		int fd;
		snprintf(path, pl, "/dev/video%d", i);
		fd = open(path, O_RDWR | O_CLOEXEC);
		if (fd < 0) continue;
		memset(&cap, 0, sizeof(cap));
		if (!ioctl(fd, VIDIOC_QUERYCAP, &cap) && strstr((char *)cap.card, "Venus video decoder")) {
			close(fd); return 0;
		}
		close(fd);
	}
	return -1;
}

static int selftest(const char *clip)
{
	struct sha s; char hex[65]; struct au *a = NULL; size_t n; uint8_t *d;
	sha_init(&s); sha_update(&s, (const uint8_t *)"abc", 3); sha_final(&s, hex);
	printf("sha256(abc) = %s\n", hex);
	if (strcmp(hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")) return 1;
	d = slurp(clip, &n);
	int nau = split_aus(d, n, &a);
	printf("access units: %d\n", nau);
	if (nau > 0)
		printf("first access unit: %zu bytes, %zu before its first slice\n", a[0].len,
		       first_slice_offset(d, a[0].off, a[0].len));
	free(a); free(d);
	return nau > 0 ? 0 : 1;
}

int main(int argc, char **argv)
{
	char devpath[64] = "", hex[65];
	const char *outpath = NULL;
	int in_dmabuf = 1, c, vfd, i;
	FILE *outf = NULL;
	enum v4l2_buf_type OT = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE, CT = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;

	int split_ps = 0;
	if (argc == 5 && !strcmp(argv[1], "-c") && !strcmp(argv[3], "--selftest")) {
		if (strcmp(argv[2], "h264") && strcmp(argv[2], "hevc")) DIE("-c: h264 or hevc");
		hevc = !strcmp(argv[2], "hevc");
		return selftest(argv[4]);
	}
	if (argc == 3 && !strcmp(argv[1], "--selftest")) return selftest(argv[2]);
	while ((c = getopt(argc, argv, "c:d:io:s")) != -1) {
		if (c == 'd') {
			if (!*optarg || snprintf(devpath, sizeof(devpath), "%s", optarg) >= (int)sizeof(devpath))
				DIE("-d: empty or longer than %zu characters", sizeof(devpath) - 1);
		}
		else if (c == 'c') {
			if (strcmp(optarg, "h264") && strcmp(optarg, "hevc")) DIE("-c: h264 or hevc");
			hevc = !strcmp(optarg, "hevc");
		}
		else if (c == 's') split_ps = 1;
		else if (c == 'i') in_dmabuf = 0;
		else if (c == 'o') outpath = optarg;
		else DIE("usage: %s [-d dev] [-c h264|hevc] [-s] [-i] [-o out.nv12] CLIP WIDTH HEIGHT", argv[0]);
	}
	if (argc - optind != 3) DIE("usage: %s [-d dev] [-c h264|hevc] [-s] [-i] [-o out.nv12] CLIP WIDTH HEIGHT", argv[0]);
	const char *clip = argv[optind];
	/* every argument is checked before the clip is read or a device opened */
	unsigned exp_w = parse_dim(argv[optind + 1], MAX_DIM, "WIDTH");
	unsigned exp_h = parse_dim(argv[optind + 2], MAX_DIM, "HEIGHT");
	if ((uint64_t)exp_w * exp_h > MAX_PIXELS) DIE("%ux%u is above the decoder maximum 4096x2304 pixels", exp_w, exp_h);

	size_t n; uint8_t *data = slurp(clip, &n);
	struct au *aus; int nau = split_aus(data, n, &aus);
	if (nau <= 0) DIE("no %s access units in %s", hevc ? "HEVC" : "H.264", clip);
	fprintf(stderr, "%d access units\n", nau);
	if (split_ps) {
		/* The first AU's NALs in front of its first slice become buffer 0. */
		size_t pre = first_slice_offset(data, aus[0].off, aus[0].len);
		if (pre == 0 || pre == aus[0].len) DIE("-s: the first access unit has no NAL before its first slice, or no slice");
		struct au *a2 = malloc((nau + 1) * sizeof(*a2));
		if (!a2) DIE("out of memory");
		a2[0].off = aus[0].off; a2[0].len = pre;
		a2[1].off = aus[0].off + pre; a2[1].len = aus[0].len - pre;
		memcpy(a2 + 2, aus + 1, (nau - 1) * sizeof(*a2));
		free(aus); aus = a2; nau++;
		fprintf(stderr, "-s: %zu bytes of parameter sets/SEI in buffer 0, the first slice in buffer 1\n", pre);
	}

	if (!devpath[0] && find_decoder(devpath, sizeof(devpath))) DIE("no Venus decoder node found");
	vfd = open(devpath, O_RDWR | O_NONBLOCK | O_CLOEXEC);
	if (vfd < 0) PDIE("open %s", devpath);

	struct v4l2_event_subscription sub = { .type = V4L2_EVENT_SOURCE_CHANGE };
	xioctl(vfd, VIDIOC_SUBSCRIBE_EVENT, &sub, "subscribe SOURCE_CHANGE");
	sub.type = V4L2_EVENT_EOS;
	xioctl(vfd, VIDIOC_SUBSCRIBE_EVENT, &sub, "subscribe EOS");

	/* OUTPUT queue, size 0x0 like V4L2Decoder.cpp:205 */
	size_t insize = 1 << 20;
	struct v4l2_format f = { .type = OT };
	f.fmt.pix_mp.pixelformat = hevc ? V4L2_PIX_FMT_HEVC : V4L2_PIX_FMT_H264;
	f.fmt.pix_mp.num_planes = 1;
	f.fmt.pix_mp.plane_fmt[0].sizeimage = insize;
	xioctl(vfd, VIDIOC_S_FMT, &f, "S_FMT OUTPUT");
	if (f.fmt.pix_mp.pixelformat != (hevc ? V4L2_PIX_FMT_HEVC : V4L2_PIX_FMT_H264))
		DIE("the decoder does not take %s on its OUTPUT queue", hevc ? "HEVC" : "H.264");
	insize = f.fmt.pix_mp.plane_fmt[0].sizeimage;
	if (!insize || insize > MAX_CLIP) DIE("driver reports input buffer size %zu", insize);
	for (i = 0; i < nau; i++) if (aus[i].len > insize) DIE("AU %d (%zu) larger than input buffer %zu", i, aus[i].len, insize);

	struct v4l2_requestbuffers rb = { .type = OT, .count = 4,
		.memory = in_dmabuf ? V4L2_MEMORY_DMABUF : V4L2_MEMORY_MMAP };
	xioctl(vfd, VIDIOC_REQBUFS, &rb, "REQBUFS OUTPUT");
	int nin = rb.count;
	if (nin < 1 || nin > 16) DIE("REQBUFS OUTPUT gave %d buffers (1..16 supported)", nin);
	struct buf *in = calloc(nin, sizeof(*in));
	if (!in) DIE("out of memory");
	for (i = 0; i < nin; i++) {
		if (in_dmabuf) {
			in[i].size = insize;
			in[i].fd = heap_alloc(insize);
			in[i].map = mmap(NULL, insize, PROT_READ | PROT_WRITE, MAP_SHARED, in[i].fd, 0);
		} else {
			struct v4l2_plane pl[VIDEO_MAX_PLANES] = {0};
			struct v4l2_buffer b = { .type = OT, .memory = V4L2_MEMORY_MMAP, .index = i, .m.planes = pl, .length = 1 };
			xioctl(vfd, VIDIOC_QUERYBUF, &b, "QUERYBUF OUTPUT");
			in[i].size = pl[0].length;
			in[i].map = mmap(NULL, pl[0].length, PROT_READ | PROT_WRITE, MAP_SHARED, vfd, pl[0].m.mem_offset);
		}
		if (in[i].map == MAP_FAILED) PDIE("mmap input %d", i);
	}
	enum v4l2_buf_type t = OT;
	xioctl(vfd, VIDIOC_STREAMON, &t, "STREAMON OUTPUT");
	/* created only now: an early failure above leaves no (or no emptied) file */
	if (outpath) {
		if (!(outf = fopen(outpath, "wb"))) PDIE("open %s", outpath);
		out_created = outpath;
	}

	struct buf *cap = NULL; int ncap = 0, cap_on = 0;
	unsigned w = 0, h = 0, stride = 0, sclines = 0, frames = 0, next_au = 0, stop_sent = 0, done = 0, returned = 0;
	size_t csize = 0;
	struct sha sh; sha_init(&sh);
	int in_free[16], nfree = 0;
	for (i = 0; i < nin; i++) in_free[nfree++] = i;

	for (int idle = 0; !done && idle < 50; ) { /* 50 x 200 ms = 10 s without progress */
		/* feed */
		while (nfree && next_au < (unsigned)nau) {
			int k = in_free[--nfree];
			struct v4l2_plane pl[VIDEO_MAX_PLANES] = {0};
			struct v4l2_buffer b = { .type = OT, .index = k, .m.planes = pl, .length = 1,
				.memory = in_dmabuf ? V4L2_MEMORY_DMABUF : V4L2_MEMORY_MMAP };
			if (aus[next_au].len > in[k].size) DIE("AU %u (%zu) larger than input buffer %d (%zu)", next_au, aus[next_au].len, k, in[k].size);
			memcpy(in[k].map, data + aus[next_au].off, aus[next_au].len);
			if (in_dmabuf) { sync_buf(in[k].fd, DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE); pl[0].m.fd = in[k].fd; pl[0].length = in[k].size; }
			pl[0].bytesused = aus[next_au].len;
			xioctl(vfd, VIDIOC_QBUF, &b, "QBUF OUTPUT");
			next_au++; idle = 0;
		}
		if (next_au == (unsigned)nau && !stop_sent) {
			struct v4l2_decoder_cmd dc = { .cmd = V4L2_DEC_CMD_STOP };
			/* all AUs are queued; STOP after the last one is queued */
			xioctl(vfd, VIDIOC_DECODER_CMD, &dc, "DECODER_CMD STOP");
			stop_sent = 1;
		}
		struct pollfd p = { .fd = vfd, .events = POLLIN | POLLOUT | POLLPRI };
		if (poll(&p, 1, 200) <= 0) { idle++; continue; }
		if (p.revents & POLLPRI) {
			struct v4l2_event ev;
			while (!ioctl(vfd, VIDIOC_DQEVENT, &ev)) {
				if (ev.type == V4L2_EVENT_SOURCE_CHANGE) {
					if (cap_on) DIE("second source change (resolution change is not part of this test)");
					/* Only read the format, NV12 is Venus' default. S_FMT
					 * with 0x0 means its minimum, 96x96, and any S_FMT
					 * resets the crop to the aligned height (720 -> 736). */
					struct v4l2_format cf = { .type = CT };
					xioctl(vfd, VIDIOC_G_FMT, &cf, "G_FMT CAPTURE");
					if (cf.fmt.pix_mp.pixelformat != V4L2_PIX_FMT_NV12 || cf.fmt.pix_mp.num_planes != 1)
						DIE("capture is not single-plane NV12 (fourcc %08x, %u planes)", cf.fmt.pix_mp.pixelformat, cf.fmt.pix_mp.num_planes);
					stride = cf.fmt.pix_mp.plane_fmt[0].bytesperline;
					sclines = cf.fmt.pix_mp.height;
					csize = cf.fmt.pix_mp.plane_fmt[0].sizeimage;
					w = cf.fmt.pix_mp.width; h = cf.fmt.pix_mp.height;
					struct v4l2_selection sel = { .type = V4L2_BUF_TYPE_VIDEO_CAPTURE, .target = V4L2_SEL_TGT_COMPOSE };
					if (!ioctl(vfd, VIDIOC_G_SELECTION, &sel)) { w = sel.r.width; h = sel.r.height; }
					struct v4l2_control ctl = { .id = V4L2_CID_MIN_BUFFERS_FOR_CAPTURE };
					xioctl(vfd, VIDIOC_G_CTRL, &ctl, "G_CTRL MIN_BUFFERS_FOR_CAPTURE");
					fprintf(stderr, "capture: visible %ux%u, fmt %ux%u stride %u sizeimage %zu, min buffers %d\n",
						w, h, cf.fmt.pix_mp.width, cf.fmt.pix_mp.height, stride, csize, ctl.value);
					struct v4l2_requestbuffers cr = { .type = CT, .memory = V4L2_MEMORY_DMABUF, .count = ctl.value + 2 };
					xioctl(vfd, VIDIOC_REQBUFS, &cr, "REQBUFS CAPTURE DMABUF");
					ncap = cr.count;
					if (ncap < 1 || ncap > 64) DIE("REQBUFS CAPTURE gave %d buffers", ncap);
					/* every frame read below stays inside one buffer */
					if (!stride || !sclines || w > stride || (w + 1) / 2 * 2 > stride || h > sclines ||
					    (size_t)stride * sclines + (size_t)stride * ((h + 1) / 2) > csize)
						DIE("capture layout does not fit its buffer (visible %ux%u, stride %u, scanlines %u, sizeimage %zu)", w, h, stride, sclines, csize);
					cap = calloc(ncap, sizeof(*cap));
					if (!cap) DIE("out of memory");
					for (i = 0; i < ncap; i++) {
						cap[i].size = (csize + 4095) & ~4095UL;
						cap[i].fd = heap_alloc(cap[i].size);
						cap[i].map = mmap(NULL, cap[i].size, PROT_READ | PROT_WRITE, MAP_SHARED, cap[i].fd, 0);
						if (cap[i].map == MAP_FAILED) PDIE("mmap capture %d", i);
						memset(cap[i].map, 0xA5, cap[i].size); /* unwritten data shows in the checksum */
						sync_buf(cap[i].fd, DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE);
						struct v4l2_plane pl[VIDEO_MAX_PLANES] = {0};
						struct v4l2_buffer b = { .type = CT, .memory = V4L2_MEMORY_DMABUF, .index = i, .m.planes = pl, .length = 1 };
						pl[0].m.fd = cap[i].fd; pl[0].length = cap[i].size;
						xioctl(vfd, VIDIOC_QBUF, &b, "QBUF CAPTURE (dmabuf import)");
					}
					t = CT;
					xioctl(vfd, VIDIOC_STREAMON, &t, "STREAMON CAPTURE");
					cap_on = 1;
					fprintf(stderr, "dma-buf import into CAPTURE queue accepted (%d buffers of %zu)\n", ncap, cap[0].size);
				} else if (ev.type == V4L2_EVENT_EOS) {
					fprintf(stderr, "EOS event\n");
				}
			}
		}
		/* reclaim input buffers */
		for (;;) {
			struct v4l2_plane pl[VIDEO_MAX_PLANES] = {0};
			struct v4l2_buffer b = { .type = OT, .m.planes = pl, .length = 1,
				.memory = in_dmabuf ? V4L2_MEMORY_DMABUF : V4L2_MEMORY_MMAP };
			if (ioctl(vfd, VIDIOC_DQBUF, &b) < 0) break;
			if (b.index >= (unsigned)nin || nfree >= nin) DIE("driver returned input buffer %u of %d", b.index, nin);
			in_free[nfree++] = b.index; idle = 0; returned++;
		}
		/* decoded frames */
		while (cap_on) {
			struct v4l2_plane pl[VIDEO_MAX_PLANES] = {0};
			struct v4l2_buffer b = { .type = CT, .memory = V4L2_MEMORY_DMABUF, .m.planes = pl, .length = 1 };
			if (ioctl(vfd, VIDIOC_DQBUF, &b) < 0) break;
			idle = 0;
			if (pl[0].bytesused) {
				if (b.index >= (unsigned)ncap) DIE("driver returned capture buffer %u of %d", b.index, ncap);
				struct buf *cb = &cap[b.index];
				if (b.flags & V4L2_BUF_FLAG_ERROR) DIE("frame %u has V4L2_BUF_FLAG_ERROR", frames);
				sync_buf(cb->fd, DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ);
				const uint8_t *base = cb->map;
				for (unsigned y = 0; y < h; y++) {
					sha_update(&sh, base + (size_t)y * stride, w);
					if (outf) fwrite(base + (size_t)y * stride, 1, w, outf);
				}
				for (unsigned y = 0; y < (h + 1) / 2; y++) {
					const uint8_t *r = base + (size_t)stride * sclines + (size_t)y * stride;
					sha_update(&sh, r, (w + 1) & ~1u);
					if (outf) fwrite(r, 1, (w + 1) & ~1u, outf);
				}
				sync_buf(cb->fd, DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ);
				frames++;
			}
			if (b.flags & V4L2_BUF_FLAG_LAST) { done = 1; break; }
			struct v4l2_plane qp[VIDEO_MAX_PLANES] = {0};
			struct v4l2_buffer q = { .type = CT, .memory = V4L2_MEMORY_DMABUF, .index = b.index, .m.planes = qp, .length = 1 };
			qp[0].m.fd = cap[b.index].fd; qp[0].length = cap[b.index].size;
			xioctl(vfd, VIDIOC_QBUF, &q, "QBUF CAPTURE (requeue)");
		}
	}
	if (!done) DIE("timeout: %u frames out, no LAST buffer (stop_sent=%u, cap_on=%d, %u of %u queued input buffers returned)", frames, stop_sent, cap_on, returned, next_au);
	sha_final(&sh, hex);
	if (outf && (ferror(outf) || fclose(outf))) PDIE("write %s", outpath);
	out_created = NULL;
	printf("RESULT size=%ux%u frames=%u sha256=%s\n", w, h, frames, hex);
	if (w != exp_w || h != exp_h) { fprintf(stderr, "size %ux%u, expected %ux%u\n", w, h, exp_w, exp_h); return 1; }
	return 0;
}
