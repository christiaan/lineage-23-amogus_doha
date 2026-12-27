/* nfc-nl: power an NFC controller up or down through the kernel's "nfc"
 * generic-netlink family (NFC_CMD_DEV_UP / NFC_CMD_DEV_DOWN), #235.
 * Freestanding aarch64 (raw syscalls): the image has no nfctool or neard.
 * usage: nfc-nl up|down [device index, default 0]   (needs root)
 * Prints "ok" or "error <errno>" from the kernel's netlink ack.
 * build: clang --target=aarch64-linux-gnu -O2 -static -nostdlib
 *        -ffreestanding -fno-stack-protector -o nfc-nl nfc-nl.c */
typedef unsigned int u32;
typedef unsigned short u16;
typedef unsigned char u8;

static long sc(long n, long a, long b, long c, long d, long e, long f)
{
	register long x8 __asm__("x8") = n, x0 __asm__("x0") = a, x1 __asm__("x1") = b,
		      x2 __asm__("x2") = c, x3 __asm__("x3") = d, x4 __asm__("x4") = e,
		      x5 __asm__("x5") = f;
	__asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5) : "memory");
	return x0;
}
#define SYS_write 64
#define SYS_exit 93
#define SYS_socket 198
#define SYS_sendto 206
#define SYS_recvfrom 207

static int slen(const char *s) { int n = 0; while (s[n]) n++; return n; }
static void out(const char *s) { sc(SYS_write, 1, (long)s, slen(s), 0, 0, 0); }
static void outnum(long v)
{
	char b[24]; int i = 23; int neg = v < 0;
	b[i] = 0;
	if (neg) v = -v;
	do { b[--i] = '0' + v % 10; v /= 10; } while (v);
	if (neg) b[--i] = '-';
	out(b + i);
}
__attribute__((noreturn)) static void die(const char *s, long v) { out(s); out(" "); outnum(v); out("\n"); sc(SYS_exit, 1, 0, 0, 0, 0, 0); __builtin_unreachable(); }

struct nlh { u32 len; u16 type; u16 flags; u32 seq; u32 pid; };
struct genh { u8 cmd; u8 ver; u16 res; };
struct nla { u16 len; u16 type; };

static u8 buf[8192] __attribute__((aligned(8)));
static int sock;

/* send a genl request with one attribute, return the received length */
static long req(u16 family, u8 cmd, u16 atype, const void *aval, int alen)
{
	struct nlh *h = (struct nlh *)buf;
	struct genh *g = (struct genh *)(h + 1);
	struct nla *a = (struct nla *)(g + 1);
	int i, total = sizeof(*h) + sizeof(*g) + ((sizeof(*a) + alen + 3) & ~3);
	for (i = 0; i < total; i++) buf[i] = 0;
	h->len = total; h->type = family; h->flags = 1 | 4; /* REQUEST | ACK */
	h->seq = 1;
	g->cmd = cmd; g->ver = 1;
	a->len = sizeof(*a) + alen; a->type = atype;
	for (i = 0; i < alen; i++) ((u8 *)(a + 1))[i] = ((const u8 *)aval)[i];
	char sa[12] = { 16, 0 }; /* sockaddr_nl, AF_NETLINK, pid 0 */
	long r = sc(SYS_sendto, sock, (long)buf, total, 0, (long)sa, 12);
	if (r < 0) die("sendto", r);
	r = sc(SYS_recvfrom, sock, (long)buf, sizeof(buf), 0, 0, 0);
	if (r < 0) die("recvfrom", r);
	if (r < (long)sizeof(struct nlh)) die("short reply", r);
	return r;
}

static int ack_error(long r)
{
	struct nlh *h = (struct nlh *)buf;
	if (h->type == 2 && r >= (long)(sizeof(*h) + 4)) /* NLMSG_ERROR + errno */
		return *(int *)(h + 1);
	return 1; /* not an ack */
}

static u16 nfc_family(void)
{
	long r = req(0x10, 3, 2, "nfc", 4); /* GENL_ID_CTRL, CTRL_CMD_GETFAMILY, FAMILY_NAME */
	struct nlh *h = (struct nlh *)buf;
	if (h->type == 2) die("getfamily error", ack_error(r));
	/* the walk stops at the received length r, never at a longer nlmsg_len */
	long mlen = h->len < (u32)r ? (long)h->len : r;
	u8 *p = buf + sizeof(struct nlh) + sizeof(struct genh), *end = buf + mlen;
	while (end - p >= 4) {
		struct nla *a = (struct nla *)p;
		if (a->len < 4 || a->len > end - p) break;
		if (a->type == 1 && a->len >= 6) /* CTRL_ATTR_FAMILY_ID */
			return *(u16 *)(a + 1);
		p += (a->len + 3) & ~3;
	}
	die("no family id", 0);
	return 0;
}

static int run(int argc, char **argv)
{
	if (argc < 2 || argc > 3) die("usage: nfc-nl up|down [index]", 0);
	u32 idx = 0;
	/* index: 1-4 digits only; refuse anything else before any syscall that acts */
	if (argc > 2) {
		const char *s = argv[2]; int n = 0;
		for (; s[n] >= '0' && s[n] <= '9'; n++) idx = idx * 10 + (s[n] - '0');
		if (n < 1 || n > 4 || s[n]) die("bad index", 0);
	}
	const char *w = argv[1];
	u8 cmd = 0;
	if (w[0] == 'u' && w[1] == 'p' && !w[2]) cmd = 2; /* NFC_CMD_DEV_UP */
	else if (w[0] == 'd' && w[1] == 'o' && w[2] == 'w' && w[3] == 'n' && !w[4]) cmd = 3; /* DEV_DOWN */
	else die("usage: nfc-nl up|down [index]", 0);
	sock = sc(SYS_socket, 16, 3, 16, 0, 0, 0); /* AF_NETLINK, SOCK_RAW, NETLINK_GENERIC */
	if (sock < 0) die("socket", sock);
	u16 fam = nfc_family();
	long rl = req(fam, cmd, 1, &idx, 4); /* NFC_ATTR_DEVICE_INDEX */
	int e = ack_error(rl);
	if (e == 0) out("ok\n"); else die("error", e);
	return 0;
}

__attribute__((naked, noreturn)) void _start(void)
{
	__asm__ volatile("ldr x0, [sp]\n add x1, sp, #8\n bl cstart\n");
}

void cstart(long argc, char **argv)
{
	sc(SYS_exit, run((int)argc, argv), 0, 0, 0, 0, 0);
	__builtin_unreachable();
}
