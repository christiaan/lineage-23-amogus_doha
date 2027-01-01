// SPDX-License-Identifier: GPL-2.0
/*
 * Host test of the coulomb counter and the capacity learning in
 * qcom_pmi632_charger (doha_android#302). Built by pmi632-learn-test.sh,
 * which puts the driver's own functions in driver.inc. -DNEW: with patches
 * 0291-0293.
 */
#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>

typedef long long s64;
typedef unsigned long long u64;
typedef uint32_t u32;
typedef uint16_t u16;
typedef uint8_t u8;
typedef s64 time64_t;
typedef s64 ktime_t;
struct device { int x; };
struct device_attribute { int x; };
struct power_supply { int x; };
struct delayed_work { int x; };
struct work_struct { int x; };
struct alarm { int x; };
struct mutex { int held; };
struct notifier_block { int x; };
struct ratelimit_state { int x; };
struct device_node { int x; };
struct regmap;
struct iio_channel;
struct wakeup_source;

enum { POWER_SUPPLY_STATUS_UNKNOWN, POWER_SUPPLY_STATUS_CHARGING,
       POWER_SUPPLY_STATUS_DISCHARGING, POWER_SUPPLY_STATUS_NOT_CHARGING,
       POWER_SUPPLY_STATUS_FULL };
enum { POWER_SUPPLY_PROP_CURRENT_NOW = 1, POWER_SUPPLY_PROP_CURRENT_AVG };

#define BIT(n) (1U << (n))
#define GENMASK(h, l) (((~0U) << (l)) & (~0U >> (31 - (h))))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define static_assert(c) _Static_assert(c, #c)
#define module_param(a, b, c) extern int unused_param
#define MODULE_PARM_DESC(a, b) extern int unused_param
#define IS_ENABLED(x) 1
#define HZ 100
#define msecs_to_jiffies(x) (x)
#define MSEC_PER_SEC 1000L
#define NSEC_PER_MSEC 1000000L
#define NSEC_PER_SEC 1000000000L
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))
#define clamp(v, lo, hi) ({ __auto_type _v = (v); __typeof__(_v) _l = (lo), _h = (hi); \
			    _v < _l ? _l : _v > _h ? _h : _v; })
#define clamp_t(t, v, lo, hi) clamp((t)(v), (t)(lo), (t)(hi))
#define min_t(t, a, b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define max_t(t, a, b) ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define max(a, b) ((a) > (b) ? (a) : (b))
#define DIV_ROUND_CLOSEST(x, d) ((((x) > 0) == ((d) > 0)) ? \
				 ((x) + (d) / 2) / (d) : ((x) - (d) / 2) / (d))
/* do_div() in the kernel: a 64-bit value by a 32-bit one */
#define DIV_ROUND_CLOSEST_ULL(x, d) ({ __typeof__(d) _d = (d); \
	if (_d <= 0 || (u64)_d > UINT32_MAX) abort(); \
	((u64)(x) + (u64)_d / 2) / (u64)_d; })
#define __ratelimit(x) ((void)(x), 1)
#define strscpy(d, s) snprintf(d, sizeof(d), "%s", s)
#define strnstr(s, f, n) strstr(s, f)

static s64 div_s64(s64 a, s64 b)
{
	if (b > INT32_MAX || b < INT32_MIN || !b)
		abort();	/* the kernel's divisor is an s32 */
	return a / b;
}

static u64 div_u64(u64 a, u32 b) { return a / b; }

#include "driver.inc"

#if 0
/* BEGIN mock: what the driver's functions call, the hardware is in m */
static struct {
	s64 mono_ns, boot_ns;
	int status, vbat, avg_uv, avg_ua, last_ua, qg_ret, temp, s3_raw, pon_raw;
	const char *id;
	u8 reg[0x100];
	int writes;
	bool print;
	char log[256];
} m = { .temp = 250 };

static void say(const char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	vsnprintf(m.log, sizeof(m.log), fmt, ap);
	va_end(ap);
	if (m.print)
		printf("log %s", m.log);
}
#define dev_info(d, ...) say(__VA_ARGS__)
#define dev_warn(d, ...) say(__VA_ARGS__)
#define dev_warn_ratelimited(d, ...) say(__VA_ARGS__)
#define dev_warn_once(d, ...) say(__VA_ARGS__)

static struct pmi632_chg *the_chg;
#define to_power_supply(dev) ((void)(dev), (struct power_supply *)0)
static void *power_supply_get_drvdata(struct power_supply *p) { (void)p; return the_chg; }
static s64 ktime_get_ns(void) { return m.mono_ns; }
static s64 ktime_get_boottime_ns(void) { return m.boot_ns; }
static time64_t ktime_get_boottime_seconds(void) { return m.boot_ns / NSEC_PER_SEC; }
static void mutex_lock(struct mutex *l) { if (l->held++) abort(); }
static void mutex_unlock(struct mutex *l) { if (--l->held) abort(); }
#define sysfs_emit(buf, ...) sprintf(buf, __VA_ARGS__)
static bool sysfs_streq(const char *a, const char *b)
{
	size_t n = strlen(b);

	return !strncmp(a, b, n) && (!a[n] || (a[n] == '\n' && !a[n + 1]));
}
static char *strim(char *s)
{
	size_t n;

	while (isspace((unsigned char)*s))
		s++;
	n = strlen(s);
	while (n && isspace((unsigned char)s[n - 1]))
		s[--n] = 0;
	return s;
}
static int kstrtoll(const char *s, int b, long long *v)
{
	char *e;

	errno = 0;
	*v = strtoll(s, &e, b);
	return errno || e == s || *e || isspace((unsigned char)*s) ? -EINVAL : 0;
}
static int kstrtoint(const char *s, int b, int *v)
{
	long long l;

	if (kstrtoll(s, b, &l) || l != (int)l)
		return -EINVAL;
	*v = l;
	return 0;
}
static struct device_node *of_find_node_by_path(const char *p) { (void)p; return (void *)&m; }
static int of_property_read_string(struct device_node *n, const char *p, const char **s)
{
	(void)n; (void)p;
	if (!m.id)
		return -EINVAL;
	*s = m.id;
	return 0;
}
static void of_node_put(struct device_node *n) { (void)n; }

static int pmi632_status(struct pmi632_chg *c) { (void)c; return m.status; }
static int pmi632_iio(struct iio_channel *c, int *v) { (void)c; *v = m.vbat; return 0; }
static int pmi632_bat_temp(struct pmi632_chg *c, int *t) { (void)c; *t = m.temp; return 0; }
static int pmi632_qg_get(struct pmi632_chg *c, int psp, int *v)
{
	(void)c;
	if (m.qg_ret)
		return m.qg_ret;
	*v = psp == POWER_SUPPLY_PROP_CURRENT_AVG ? m.avg_ua : m.last_ua;
	return 0;
}
static int pmi632_qg_s2_uv(struct pmi632_chg *c, int *v) { (void)c; *v = m.avg_uv; return 0; }
static int pmi632_qg_read16(struct pmi632_chg *c, u16 off, bool sign, int *raw)
{
	(void)c; (void)sign;
	*raw = off == QG_S3_GOOD_OCV_V ? m.s3_raw : m.pon_raw;
	return 0;
}
static int pmi632_read(struct pmi632_chg *c, u16 off, unsigned int *v)
{
	(void)c;
	*v = m.reg[off];
	return 0;
}
static int pmi632_write_check(struct pmi632_chg *c, u16 off, u8 mask, u8 v)
{
	(void)c;
	m.writes++;
	m.reg[off] = (m.reg[off] & ~mask) | v;
	return 0;
}
/* END mock */
#endif

static struct pmi632_chg chg;
static int fails;

static void check(bool ok, const char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	printf(ok ? "ok   " : "FAIL ");
	vprintf(fmt, ap);
	printf("\n");
	va_end(ap);
	fails += !ok;
}

/* what probe does for the level */
static void boot(const char *id)
{
	memset(&chg, 0, sizeof(chg));
	the_chg = &chg;
	chg.cc_saved_nah = -1;
	chg.qg_na_per_lsb = QG_I_5A_NA_PER_LSB;
#ifdef NEW
	chg.full_uah = BAT_DESIGN_UAH;
#endif
	m.mono_ns = m.boot_ns = 60 * NSEC_PER_SEC;
	m.qg_ret = 0;
	m.s3_raw = m.pon_raw = 0;
	m.id = id;
	pmi632_ocv_select(&chg);
}

static void poll(double awake_s, double asleep_s)
{
	m.mono_ns += (s64)(awake_s * 1e9);
	m.boot_ns += (s64)((awake_s + asleep_s) * 1e9);
	pmi632_cc_update(&chg);
}

static int full_mah(void)
{
#ifdef NEW
	return chg.full_uah / 1000;
#else
	return BAT_DESIGN_UAH / 1000;
#endif
}

/* ---- the log of 2026-12-29/30 ---- */

struct row { double t; char hm[8], st[16]; int cap, uv, ua, temp; double cnt; };
static struct row rows[4000];
static int nrows;

static void load(const char *dir, const char *name)
{
	char p[512], l[2048], when[64];
	FILE *f;

	snprintf(p, sizeof(p), "%s/%s", dir, name);
	f = fopen(p, "r");
	if (!f) { perror(p); exit(1); }
	while (fgets(l, sizeof(l), f)) {
		struct row *r = &rows[nrows];
		int h, mi;

		if (sscanf(l, "%63s %lf %d %15[^\t] %d %d %d %lf", when, &r->t, &r->cap,
			   r->st, &r->uv, &r->ua, &r->temp, &r->cnt) != 8)
			continue;
		h = atoi(when + 11); mi = atoi(when + 14);
		if (strstr(when, "+0100"))	/* show UTC throughout */
			h = (h + 23) % 24;
		snprintf(r->hm, sizeof(r->hm), "%02d:%02d", h % 24, mi % 60);
		nrows++;
	}
	fclose(f);
}

static double night_h, night_mah;
static int night_from, night_to;

/* the last night on battery: the driver's own "resume OCV" lines */
static int night(const char *dir)
{
	char p[512], l[1024];
	double at, last = 0;
	int first = 1, uv, ua, s, a, b, n = 0;
	FILE *f;

	snprintf(p, sizeof(p), "%s/dmesg.txt", dir);
	f = fopen(p, "r");
	if (!f) { perror(p); exit(1); }
	m.status = POWER_SUPPLY_STATUS_DISCHARGING;
	night_h = night_mah = 0;
	while (fgets(l, sizeof(l), f)) {
		char *q = strstr(l, "resume OCV");

		if (!q || sscanf(l, "[%lf]", &at) != 1 ||
		    sscanf(strstr(q, "(S2"), "(S2 avg %d uV at %d uA, %d s asleep), %d %% -> %d",
			   &uv, &ua, &s, &a, &b) != 5)
			continue;
		m.vbat = m.avg_uv = uv;
		m.avg_ua = m.last_ua = ua;
		if (first)
			night_from = b;
		night_to = b;
		night_h += s / 3600.0;
		night_mah += -ua / 1000.0 * s / 3600;
		if (first && !chg.cc_valid) {
			poll(10, 0);
#ifdef NEW
			chg.cc_nah = pmi632_cc_nah(&chg, b);
#else
			chg.cc_nah = pmi632_cc_nah(b);
#endif
		} else {
			poll(first ? 10 : fmin(at - last, 60), s);
		}
		first = 0;
		last = at;
		n++;
	}
	fclose(f);
	return n;
}

static int st(const char *s)
{
	return !strcmp(s, "Charging") ? POWER_SUPPLY_STATUS_CHARGING :
	       !strcmp(s, "Full") ? POWER_SUPPLY_STATUS_FULL :
	       !strcmp(s, "Discharging") ? POWER_SUPPLY_STATUS_DISCHARGING :
	       POWER_SUPPLY_STATUS_NOT_CHARGING;
}

/* charge between two rows, uAh: the logged count, without its corrections */
static double moved(const struct row *a, const struct row *b)
{
	double d = b->cnt - a->cnt, e = (a->ua + b->ua) / 2.0 * (b->t - a->t) / 3600;

	if (!strcmp(a->st, "Full") && !strcmp(b->st, "Full"))
		return 0;
	return fabs(d - e) > 8000 ? e : d;
}

static int replay(const char *d29, const char *d30)
{
	double in = 0, total = 0;
	int i, c, cycles = 1, last;

#ifdef NEW
	cycles = 6;
#endif
	/* the last night by itself, with the capacity this cell ends up at */
	boot("SB18C52858");
	m.temp = 250;
#ifdef NEW
	cc_full_store(NULL, NULL, "2490000 SB18C52858", 18);
#endif
	i = night(d29);
	printf("night: %d resume OCVs, %.1f h, %.0f mAh, logged %d -> %d %%, replayed to %d %%\n",
	       i, night_h, night_mah, night_from, night_to, pmi632_bat_capacity(&chg));
	load(d29, "charge.tsv");
	load(d30, "chglog/charge.tsv");
	boot("SB18C52858");
	/* until the battery rested at the end of the charge, 19:38 */
	for (last = 0; last + 1 < nrows && rows[last].cap < 86; last++)
		total += moved(&rows[last], &rows[last + 1]);
	printf("log charge from rest at 20-21 %% to rest at 86 %%: %.0f mAh\n", total / 1000);
	for (c = 1; c <= cycles; c++) {
		if (c > 1) {
			/* a day of use, 46 points of a cell of 2370 mAh */
			m.status = POWER_SUPPLY_STATUS_DISCHARGING;
			m.avg_ua = m.last_ua = -400000;
			m.avg_uv = m.vbat = 3950000;
			for (i = 0; i < 46 * 23700 / 400 * 36 / 100 / 1; i++)
				poll(10, 0);
		}
		night(d29);
		m.print = true;
		in = 0;
		for (i = 0; i + 1 < nrows; i++) {
			struct row *a = &rows[i], *b = &rows[i + 1];
			double dt = b->t - a->t, q = moved(a, b), s;
			bool show = i == 0 || i == last ||
				    (strcmp(a->st, "Full") == 0 && in > 1.4e6 && !(i % 60) && i < last) ||
				    (i < last && !(i % 60));

			/* the level as shown at this row, then on to the next */
			m.vbat = a->uv;
			printf("row %d %s %s %d %d %.1f %d\n", c, a->hm, a->st, a->cap,
			       pmi632_bat_capacity(&chg),
			       i <= last ? 20.5 + in / total * 65.5 : a->cap, show);
			m.status = st(a->st);
			m.temp = a->temp;
			m.avg_uv = a->uv;
			m.avg_ua = m.last_ua = (int)(q / dt * 3600);
			if (dt > 90) {	/* asleep, on battery */
				poll(60, dt - 60);
			} else {
				for (s = 0; s < 6; s++)
					poll(dt / 6, 0);
			}
			in += q;
			if (i > last)
				break;
		}
		m.print = false;
		printf("log cycle %d: full capacity %d mAh, count %lld mAh\n", c, full_mah(),
		       chg.cc_nah / 1000000);
	}
	return 0;
}

/* ---- simulated batteries ---- */

struct cell {
	double mah, q;		/* capacity and charge left */
	const u16 *ocv;
	double r;		/* ohm */
	double relax, tau;	/* V per A of slow polarisation, s */
	double pol;
	double iscale;		/* what QG reads of a real 1 A */
};

static double soc(const struct cell *c) { return c->q / c->mah * 100; }

static double cell_ocv(const struct cell *c)
{
	double p = soc(c);
	unsigned int i;

	if (p >= 100)
		return c->ocv[0] / 1e4;
	for (i = 1; i < ARRAY_SIZE(pmi632_ocv_pct); i++)
		if (p >= pmi632_ocv_pct[i]) {
			double k = (p - pmi632_ocv_pct[i]) /
				   (pmi632_ocv_pct[i - 1] - pmi632_ocv_pct[i]);

			return (c->ocv[i] + k * (c->ocv[i - 1] - c->ocv[i])) / 1e4;
		}
	return 3.0;
}

static int prev_cap = -1, max_step;
static double max_err;
static bool measure;

/* run for dt seconds at i A (positive: charging), then one driver poll */
static void run(struct cell *c, double i, double awake, double asleep)
{
	double dt = awake + asleep, v;
	int cap;

	c->q += i * dt / 3.6;
	c->pol += (i * c->relax - c->pol) * (1 - exp(-dt / c->tau));
	v = cell_ocv(c) + c->pol + i * c->r;
	m.vbat = m.avg_uv = (int)(v * 1e6);
	m.avg_ua = m.last_ua = (int)(i * c->iscale * 1e6);
	poll(awake, asleep);
	cap = pmi632_bat_capacity(&chg);
	if (measure && prev_cap >= 0 && asleep == 0) {
		static double t;

		t += awake;
		if (t >= 60) {	/* what Android sees, once a minute */
			if (abs(cap - prev_cap) > max_step)
				max_step = abs(cap - prev_cap);
			prev_cap = cap;
			t = 0;
		}
		max_err = fmax(max_err, fabs(cap - soc(c)));
	} else {
		prev_cap = cap;
	}
}

/* a day: use in bursts with sleep in between, down to lo % */
static void use(struct cell *c, double lo)
{
	int n = 0;

	m.status = POWER_SUPPLY_STATUS_DISCHARGING;
	while (soc(c) > lo) {
		int k;

		for (k = 0; k < 60 && soc(c) > lo; k++)		/* 10 min awake */
			run(c, k % 12 < 3 ? -0.7 : -0.25, 10, 0);
		for (k = 0; k < 3; k++)				/* 30 min asleep */
			run(c, -0.036, 10, 590);
		if (++n > 500)
			abort();
	}
	for (n = 0; n < 6; n++)		/* an hour asleep before the charger */
		run(c, -0.036, 10, 590);
}

/* 400 mA to the battery, 4.22 V, until 100 mA or hi %; then rest */
static void charge(struct cell *c, double hi, double rest_h)
{
	int n;

	m.status = POWER_SUPPLY_STATUS_CHARGING;
	while (soc(c) < hi) {
		double i = fmin(0.4, (4.222 - cell_ocv(c) - c->pol) / c->r);

		if (i < 0.1) {
			m.status = POWER_SUPPLY_STATUS_FULL;
			break;
		}
		run(c, i, 10, 0);
	}
	if (m.status == POWER_SUPPLY_STATUS_FULL) {
		for (n = 0; n < rest_h * 360; n++)
			run(c, 0, 10, 0);
	} else {
		m.status = POWER_SUPPLY_STATUS_DISCHARGING;
		for (n = 0; n < rest_h * 6; n++)
			run(c, -0.036, 10, 590);
	}
}

static void days(struct cell *c, int n, double lo, double hi, double rest_h)
{
	while (n--) {
		use(c, lo);
		charge(c, hi, rest_h);
	}
}

/* start at a level, on battery, like the first boot of a flashed phone */
static void first(struct cell *c, const char *id, double at)
{
	int i;

	boot(id);
	m.temp = 250;
	c->q = c->mah * at / 100;
	c->pol = 0;
	m.status = POWER_SUPPLY_STATUS_DISCHARGING;
	for (i = 0; i < 6; i++)
		run(c, -0.2, 10, 0);
}

static void sim(const char *what, struct cell c, const char *id, double lo, double hi,
		int full_lo, int full_hi, int err_max)
{
	int d1, d3;

	first(&c, id, 70);
	measure = false;
	days(&c, 1, lo, hi, 6); d1 = full_mah();
	days(&c, 2, lo, hi, 6); d3 = full_mah();
	days(&c, 5, lo, hi, 6);
	max_err = max_step = 0; prev_cap = -1;
	measure = true;
	days(&c, 2, lo, hi, 6);
#ifndef NEW
	printf("before: %s: level at most %.0f points off, %d per minute\n",
	       what, max_err, max_step);
	return;
#endif
	check(full_mah() >= full_lo && full_mah() <= full_hi && max_err <= err_max && max_step <= 2,
	      "%s: %.0f mAh, learned %d / %d / %d after 1 / 3 / 10 charges; level at most %.0f points off, %d per minute",
	      what, c.mah, d1, d3, full_mah(), max_err, max_step);
	measure = false;
}

static void sims(void)
{
	const u16 *S = pmi632_ocv_scud, *A = pmi632_ocv_atl;
	const char *scud = "SB18C52858", *atl = "SB18C52857";
	struct cell c = { .mah = 4000, .ocv = S, .r = 0.15, .relax = 0.05, .tau = 600, .iscale = 1 };
	struct cell t;

	sim("new SCUD cell", c, scud, 20, 100, 3800, 4200, 4);
	t = c; t.ocv = A;
	sim("new ATL cell", t, atl, 20, 100, 3800, 4200, 4);
	sim("new ATL cell, no id", t, NULL, 20, 100, 3800, 4200, 4);
	sim("new ATL cell, SCUD id", t, scud, 20, 100, 3700, 4200, 7);
	t.ocv = S;
	sim("new SCUD cell, no id (ATL table)", t, NULL, 20, 100, 3800, 4200, 7);
	t = c; t.mah = 2370; t.r = 0.3;
	sim("worn SCUD cell", t, scud, 20, 100, 2200, 2550, 6);
	sim("worn SCUD cell, no id", t, NULL, 20, 100, 2150, 2600, 8);
	t.mah = 3200; t.r = 0.2;
	sim("half worn SCUD cell", t, scud, 30, 100, 3000, 3400, 5);
	t.mah = 1300; t.r = 0.4;
	sim("dying cell: held at the lower limit", t, scud, 20, 100, 1600, 1600, 25);
	t = c; t.mah = 2370; t.r = 0.3;
	sim("worn cell, only 45 to 75 %: no learning", t, scud, 45, 75, 4000, 4000, 25);
	sim("worn cell, only 30 to 75 %", t, scud, 30, 75, 2100, 2650, 8);
	t = c;
	sim("new cell, only 45 to 75 %: no learning", t, scud, 45, 75, 4000, 4000, 4);
	t.iscale = 1.1;	/* learned in the gauge's own mAh, so the level is right */
	sim("new cell, QG reads 10 % too much", t, scud, 20, 100, 4200, 4200, 5);
	t = c; t.mah = 2370; t.r = 0.3; t.iscale = 0.9;
	sim("worn cell, QG reads 10 % too little", t, scud, 20, 100, 1950, 2300, 6);
}

#ifdef NEW
/* one worn cell through special cases */
static void cases(void)
{
	struct cell c = { .mah = 2370, .ocv = pmi632_ocv_scud, .r = 0.3, .relax = 0.05,
			  .tau = 600, .iscale = 1 };
	char a[128], b[128];
	int cap, i, before;

	/* across a reboot, as doha_battery.sh does it */
	first(&c, "SB18C52858", 70);
	cc_full_show(NULL, NULL, a);
	check(!strcmp(a, "none\n"), "nothing learned yet reads none");
	days(&c, 5, 20, 100, 6);
	cc_full_show(NULL, NULL, a);
	cc_saved_show(NULL, NULL, b);
	b[strcspn(b, "\n")] = 0;
	strcat(b, " 60");
	cap = pmi632_bat_capacity(&chg);
	before = full_mah();
	boot("SB18C52858");
	check(cc_full_store(NULL, NULL, a, strlen(a)) == (ssize_t)strlen(a) && full_mah() == before,
	      "the learned %d mAh come back after a reboot", before);
	cc_saved_store(NULL, NULL, b, strlen(b));
	m.status = POWER_SUPPLY_STATUS_DISCHARGING;
	for (i = 0; i < 12; i++)
		run(&c, -0.05, 10, 0);
	check(abs(pmi632_bat_capacity(&chg) - cap) <= 1, "and the level: %d %%, was %d %%",
	      pmi632_bat_capacity(&chg), cap);
	check(cc_full_store(NULL, NULL, a, strlen(a)) == -EBUSY, "a second write is refused");
	cap = pmi632_bat_capacity(&chg);
	check(cc_full_store(NULL, NULL, "none\n", 5) == 5 && full_mah() == 4000 &&
	      pmi632_bat_capacity(&chg) == cap, "none: back to 4000 mAh, the level stays %d %%", cap);
	cc_full_show(NULL, NULL, b);
	check(!strcmp(b, "forgotten\n"), "and it reads forgotten, not none");

	boot("SB18C52857");
	check(cc_full_store(NULL, NULL, a, strlen(a)) == -ESTALE && full_mah() == 4000,
	      "a value of another battery type is refused");
	boot(NULL);
	check(!strcmp(chg.batt_id, "none"), "no battery id: none");
	boot("a b\nc");
	check(!strcmp(chg.batt_id, "a_b_c"), "a strange battery id is made one word");
	boot(NULL);
	{
		static const char *const bad[] = { "", "\n", "2400000", "2400000 ", "1599999 none",
			"4200001 none", "-1 none", "99999999999 none", "x none",
			"2400000 none none", "2400000 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" };
		bool ok = true;

		for (i = 0; i < (int)ARRAY_SIZE(bad); i++)
			ok &= cc_full_store(NULL, NULL, bad[i], strlen(bad[i])) < 0 &&
			      full_mah() == 4000 && !chg.cl_learned;
		check(ok, "bad or out of range values are refused");
	}

	/* QG stops halfway a charge: no result from a count with a hole */
	first(&c, "SB18C52858", 70);
	use(&c, 20);
	check(chg.cl_valid, "a low point before the charge");
	charge(&c, 50, 0);
	m.status = POWER_SUPPLY_STATUS_CHARGING;
	m.qg_ret = -ENODATA;
	poll(10, 0);
	m.qg_ret = 0;
	charge(&c, 100, 6);
	check(full_mah() == 4000 && !chg.cl_learned, "QG stopped during the charge: nothing learned");

	/* cold */
	first(&c, "SB18C52858", 70);
	m.temp = 120;
	days(&c, 1, 20, 100, 6);
	check(!chg.cl_learned, "12 C: nothing learned");

	/* an S3 OCV far off moves the level a point a minute */
	first(&c, "SB18C52858", 70);
	m.temp = 250;
	cap = pmi632_bat_capacity(&chg);
	m.s3_raw = (int)(3800000LL * 1000 / QG_V_NV_PER_LSB);
	m.qg_ret = 0;
	poll(10, 0);
	i = pmi632_bat_capacity(&chg);
	check(cap - i <= 1, "S3 OCV 40 points away: %d -> %d %% in 10 s", cap, i);
	for (i = 0; i < 6 * 60; i++)
		poll(10, 0);
	check(chg.cc_adj_nah == 0, "and it gets there: %d %%", pmi632_bat_capacity(&chg));
}

/* QG gives no current (S3, or stuck): the holds */
static void holds(void)
{
	const struct cell worn = { .mah = 2370, .ocv = pmi632_ocv_scud, .r = 0.3,
				   .relax = 0.05, .tau = 600, .iscale = 1 };
	struct cell c;
	int s3, i, cap, last, step, at, low;
	double ocv;

	/* first charge of a worn cell, QG asleep 40 min from Full on */
	for (s3 = 0; s3 < 2; s3++) {
		const char *w = s3 ? "with an S3 OCV" : "without S3 OCV";
		bool stopped = false;

		c = worn;
		first(&c, "SB18C52858", 70);
		use(&c, 20);
		charge(&c, 100, 0);
		m.qg_ret = -ENODATA;
		at = last = pmi632_bat_capacity(&chg);
		step = 0;
		for (i = 1; i <= 240; i++) {
			if (s3 && i == 30)
				m.s3_raw = (int)(cell_ocv(&c) * 1e9 / QG_V_NV_PER_LSB);
			run(&c, 0, 10, 0);
			stopped |= !chg.cc_valid;
			if (i % 6)
				continue;
			cap = pmi632_bat_capacity(&chg);
			step = max(step, abs(cap - last));
			last = cap;
		}
		check(!stopped && step <= 2, "40 min hold at Full, %s: no stop, %d -> %d %%, at most %d per minute",
		      w, at, last, step);
		check(fabs(last - soc(&c)) <= 3, "and the level gets to the real %.0f %%", soc(&c));
		check(chg.cl_learned && full_mah() == 3600, "and the capacity is learned: %d mAh", full_mah());

		/* unplugged, QG still gives nothing: now the 30 min count */
		m.status = POWER_SUPPLY_STATUS_DISCHARGING;
		for (i = 0; i < 6 * 25 && chg.cc_valid; i++)
			run(&c, -0.01, 10, 0);
		check(chg.cc_valid, "25 min on battery after that: still counting");
		for (i = 0; i < 6 * 10 && chg.cc_valid; i++)
			run(&c, -0.01, 10, 0);
		check(!chg.cc_valid, "more than 30 min: stopped");
	}

	/* QG stops under load on battery: VBAT is no rest voltage */
	c = worn;
	first(&c, "SB18C52858", 40);
	m.qg_ret = -ENODATA;
	for (i = 0; i < 6 * 28; i++)
		run(&c, -0.2, 10, 0);
	check(!chg.cl_valid, "28 min hold with 200 mA on battery: no low point from the loaded VBAT");
	if (chg.cl_valid)
		printf("     it was %d %%, the battery is at %.0f %%\n", chg.cl_pct, soc(&c));

	/* too high a level near empty */
	c = worn;
	first(&c, "SB18C52858", 20);
	c.q = c.mah * 0.03;
	cap = pmi632_bat_capacity(&chg);
	for (i = 0; i < 6 * 9; i++)
		run(&c, -0.005, 10, 0);
	low = pmi632_bat_capacity(&chg);
	check(low <= 5, "shows %d %% with 3 %% left, at rest: %d %% after 9 min", cap, low);
	c = worn;
	first(&c, "SB18C52858", 20);
	c.q = c.mah * 0.03;
	ocv = cell_ocv(&c);
	m.s3_raw = (int)(ocv * 1e9 / QG_V_NV_PER_LSB);
	for (i = 0; i < 6 * 3; i++)
		run(&c, -0.1, 10, 0);
	low = pmi632_bat_capacity(&chg);
	check(low <= 5, "the same from an S3 OCV: %d %% after 3 min", low);
}

static void recharge(void)
{
	int uv;

	boot(NULL);
	m.reg[CHGR_CFG2] = 0x2c;
	m.reg[CHGR_RECHG_VBAT_MSB] = 0x54;	/* 4.2 V */
	m.reg[CHGR_RECHG_VBAT_LSB] = 0x4a;
	pmi632_set_recharge(&chg, 4200000);
	uv = (int)((m.reg[CHGR_RECHG_VBAT_MSB] << 8 | m.reg[CHGR_RECHG_VBAT_LSB]) *
		   QG_V_NV_PER_LSB / 1000);
	check(m.writes == 2 && uv <= 4100000 && uv > 4099000, "recharge at %d uV for a 4.2 V float", uv);
	pmi632_set_recharge(&chg, 4200000);
	check(m.writes == 2, "written once");
	boot(NULL); m.writes = 0;
	m.reg[CHGR_CFG2] = 0x2e;
	pmi632_set_recharge(&chg, 4200000);
	check(!m.writes, "left alone if the charger recharges by level");
	boot(NULL);
	m.reg[CHGR_CFG2] = 0x2c;
	m.reg[CHGR_RECHG_VBAT_MSB] = 0;
	pmi632_set_recharge(&chg, 4200000);
	check(!m.writes, "left alone if the value found is no battery voltage");
}
#endif

int main(int argc, char **argv)
{
	if (argc == 4 && !strcmp(argv[1], "replay"))
		return replay(argv[2], argv[3]);
	sims();
#ifdef NEW
	cases();
	holds();
	recharge();
#endif
	printf("%s\n", fails ? "FAILED" : "all passed");
	return fails != 0;
}
