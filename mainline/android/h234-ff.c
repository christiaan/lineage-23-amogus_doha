/* h234-ff: upload a FF_RUMBLE effect to an evdev node, play it, wait, erase.
 * Freestanding aarch64 (raw syscalls): the image has no fftest.
 * usage: h234-ff /dev/input/eventN [length_ms] [magnitude 0-65535] */
#include <linux/input.h>
typedef unsigned long u64;
static long sc(long n, long a, long b, long c, long d)
{
	register long x8 __asm__("x8") = n, x0 __asm__("x0") = a, x1 __asm__("x1") = b,
		      x2 __asm__("x2") = c, x3 __asm__("x3") = d;
	__asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3) : "memory");
	return x0;
}
/* strict decimal: 1+ digits and nothing else; above max clamps to max;
 * empty, signed or trailing-garbage input returns -1 (refused by the caller) */
static int num(const char *s, int def, int max)
{
	long v = 0;
	if (!s) return def;
	if (*s < '0' || *s > '9') return -1;
	while (*s >= '0' && *s <= '9') { if (v <= max) v = v * 10 + (*s - '0'); s++; }
	if (*s) return -1;
	return v > max ? max : v;
}
static void msg(const char *s) { long n = 0; while (s[n]) n++; sc(64, 2, (long)s, n, 0); }
static volatile int stop;
static long fd = -1;
static int eff = -1;
/* struct sigaction for raw rt_sigaction on aarch64: handler, flags, restorer, mask */
struct ksa { void (*h)(int); unsigned long flags; void (*rest)(void); unsigned long mask; };
static void on_sig(int n) { (void)n; stop = 1; }
__asm__(".global sigret\nsigret:\n mov x8,#139\n svc 0\n");
extern void sigret(void);
static void zero(void *p, long n) { char *c = p; while (n-- > 0) *c++ = 0; }
static long bail(const char *m)
{
	msg(m);
	if (eff >= 0) sc(29, fd, EVIOCRMFF, eff, 0);	/* erase the uploaded effect */
	return 1;
}
long run(long argc, char **argv)
{
	struct ff_effect e;
	struct input_event ev;
	struct ksa sa;
	long ms, mag, r;
	zero(&e, sizeof(e)); zero(&ev, sizeof(ev)); zero(&sa, sizeof(sa));
	if (argc < 2 || argc > 4) { msg("usage: h234-ff /dev/input/eventN [ms] [mag]\n"); return 2; }
	ms = num(argc > 2 ? argv[2] : 0, 200, 1000);	/* owner rule: vibration <= 1 s */
	mag = num(argc > 3 ? argv[3] : 0, 65535, 65535);
	if (ms < 0 || mag < 0) { msg("bad number\n"); return 2; }	/* before any syscall that acts */
	if (ms < 1) ms = 1;
	fd = sc(56, -100, (long)argv[1], 2, 0);	/* openat O_RDWR */
	if (fd < 0) { msg("open failed\n"); return 1; }
	sa.h = on_sig; sa.flags = 0x04000000 /* SA_RESTORER */; sa.rest = sigret;
	sc(134, 2, (long)&sa, 0, 8);	/* SIGINT */
	sc(134, 15, (long)&sa, 0, 8);	/* SIGTERM */
	e.type = FF_RUMBLE; e.id = -1;
	e.u.rumble.strong_magnitude = mag;
	e.replay.length = ms;
	if (sc(29, fd, EVIOCSFF, (long)&e, 0) < 0) { msg("EVIOCSFF failed\n"); return 1; }
	eff = e.id;
	ev.type = EV_FF; ev.code = e.id; ev.value = 1;
	if (sc(64, fd, (long)&ev, sizeof(ev), 0) != sizeof(ev)) return bail("play failed\n");
	{ long ts[2] = { ms / 1000, (ms % 1000) * 1000000 + 300000000 };
	  if (ts[1] >= 1000000000) { ts[0]++; ts[1] -= 1000000000; }
	  /* EINTR: restart with the remaining time only if no stop was requested */
	  while (!stop && (r = sc(101, (long)ts, (long)ts, 0, 0)) == -4) ; }
	if (stop) {	/* stop playing, then erase */
		ev.value = 0;
		sc(64, fd, (long)&ev, sizeof(ev), 0);
		msg("interrupted\n");
	}
	sc(29, fd, EVIOCRMFF, e.id, 0);
	if (!stop) msg("played\n");
	return stop ? 130 : 0;
}
__asm__(".global _start\n_start:\n ldr x0,[sp]\n add x1,sp,#8\n bl run\n mov x8,#93\n svc 0\n");
