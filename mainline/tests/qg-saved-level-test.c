// SPDX-License-Identifier: GPL-2.0
/*
 * Host test of the cc_saved handlers, the saved-level check (patch 0215)
 * and the first-minute rule (patch 0224) of qcom_pmi632_charger (#302).
 *
 * Between the BEGIN/END markers the driver code is copied from kernel branch
 * qg-latch-302 (drivers/power/supply/qcom_pmi632_charger.c), unchanged:
 * the CC_SAVED_* defines, pmi632_capacity(), pmi632_ocv_uv(), pmi632_cc_pct(),
 * pmi632_cc_nah(), pmi632_cc_saved_check(), pmi632_cc_pending_pct(),
 * cc_saved_show(), cc_saved_store() and pmi632_bat_capacity(). The OCV
 * table, VBAT_* and BAT_DESIGN_* come from the driver (same values). Everything else is a stand-in: the struct holds only the
 * fields these functions touch, the mutex checks lock balance, dev_info()
 * records the last log line, and kstrtoll/kstrtoint/kstrtouint/strim follow
 * lib/kstrtox.c and lib/string_helpers.c
 * semantics checked in ~/android/doha-mainline-kernel (base handling, one
 * trailing '\n', overflow -ERANGE, junk/no digits -EINVAL, '-' for unsigned
 * -EINVAL).
 *
 * Since patches 0292 and 0293 the driver differs from this copy (a learned
 * capacity instead of 4000 mAh, a point a minute): pmi632-learn-test.sh runs
 * the current functions, with a saved level across a reboot as well.
 *
 * Build and run: tests/run-host-tests.sh
 *   gcc -std=gnu11 -Wall -Wextra -fsanitize=address,undefined
 */
#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>

typedef long long s64;
typedef uint64_t u64;
struct device { int unused; };
struct device_attribute { int unused; };
struct power_supply { int unused; };

#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define clamp_t(t, v, lo, hi) ((t)(v) < (t)(lo) ? (t)(lo) : \
			       (t)(v) > (t)(hi) ? (t)(hi) : (t)(v))
#define DIV_ROUND_CLOSEST_ULL(x, d) ((unsigned long long)((x) + (d) / 2) / (d))
#define DIV_ROUND_CLOSEST(x, d) ((((x) > 0) == ((d) > 0)) ? \
				 ((x) + (d) / 2) / (d) : ((x) - (d) / 2) / (d))

/* kernel lib/kstrtox.c semantics */
static int _kstrtoull(const char *s, unsigned int base, unsigned long long *res)
{
	unsigned long long r = 0;
	unsigned int n = 0, overflow = 0;

	if (base == 0) {
		if (s[0] == '0')
			base = (tolower(s[1]) == 'x' && isxdigit(s[2])) ? 16 : 8;
		else
			base = 10;
	}
	if (base == 16 && s[0] == '0' && tolower(s[1]) == 'x')
		s += 2;
	for (;; n++, s++) {
		unsigned int c = (unsigned char)*s, lc = tolower(c), val;

		if (isdigit(c))
			val = c - '0';
		else if (lc >= 'a' && lc <= 'f')
			val = lc - 'a' + 10;
		else
			break;
		if (val >= base)
			break;
		if (r > (ULLONG_MAX - val) / base) {
			r = ULLONG_MAX;
			overflow = 1;
		} else if (!overflow) {
			r = r * base + val;
		}
	}
	if (overflow)
		return -ERANGE;
	if (n == 0)
		return -EINVAL;
	if (*s == '\n')
		s++;
	if (*s)
		return -EINVAL;
	*res = r;
	return 0;
}

static int kstrtoull_k(const char *s, unsigned int base, unsigned long long *res)
{
	if (s[0] == '+')	/* one '+', never '-' */
		s++;
	return _kstrtoull(s, base, res);
}

static int kstrtoll(const char *s, unsigned int base, long long *res)
{
	unsigned long long tmp;
	int rv;

	if (s[0] == '-') {
		rv = _kstrtoull(s + 1, base, &tmp);
		if (rv < 0)
			return rv;
		if ((long long)-tmp > 0)
			return -ERANGE;
		*res = -tmp;
	} else {
		rv = kstrtoull_k(s, base, &tmp);
		if (rv < 0)
			return rv;
		if ((long long)tmp < 0)
			return -ERANGE;
		*res = tmp;
	}
	return 0;
}

static int kstrtoint(const char *s, unsigned int base, int *res)
{
	long long tmp;
	int rv = kstrtoll(s, base, &tmp);

	if (rv < 0)
		return rv;
	if (tmp != (int)tmp)
		return -ERANGE;
	*res = tmp;
	return 0;
}

static int kstrtouint(const char *s, unsigned int base, unsigned int *res)
{
	unsigned long long tmp;
	int rv;

	rv = kstrtoull_k(s, base, &tmp);
	if (rv < 0)
		return rv;
	if (tmp != (unsigned int)tmp)
		return -ERANGE;
	*res = tmp;
	return 0;
}

/* lib/string_helpers.c strim(); the kernel's isspace is the C one here */
static char *strim(char *s)
{
	size_t size = strlen(s);
	char *end;

	if (!size)
		return s;
	end = s + size - 1;
	while (end >= s && isspace((unsigned char)*end))
		end--;
	*(end + 1) = '\0';
	while (isspace((unsigned char)*s))
		s++;
	return s;
}

/* The harness's stand-ins */
struct pmi632_chg {
	struct device *dev;
	int lock;		/* mutex: 0 free, 1 held */
	s64 cc_saved_nah;
	int cc_saved_age;
	bool cc_saved_taken;
	s64 cc_adj_nah;
	bool cc_first;		/* the count is still the boot's first one */
	bool cc_started;
	int cc_start_uv, cc_start_pct;
	s64 cc_start_nah;
	/* added for patch 0224 (the first minute) */
	bool cc_saved_shown;	/* the last capacity read reported it */
	long long cc_saved_at;	/* boottime when written */
	bool cc_valid;
	s64 cc_nah;
	int capacity;
	long long empty_since;
	struct iio_channel *vbat;
};
static int lock_errors;
static void mutex_lock(int *m) { if (*m) lock_errors++; *m = 1; }
static void mutex_unlock(int *m) { if (!*m) lock_errors++; *m = 0; }
static long long boot_seconds;
static long long ktime_get_boottime_seconds(void) { return boot_seconds; }
typedef long long time64_t;
struct iio_channel { int uv; int err; };
static int pmi632_iio(struct iio_channel *ch, int *val)
{
	if (ch->err)
		return ch->err;
	*val = ch->uv;
	return 0;
}
#define dev_warn_ratelimited(d, ...) ((void)(d))
#define sysfs_emit(buf, ...) snprintf(buf, 4096, __VA_ARGS__)
#define div_s64(a, b) ((long long)(a) / (b))
#define max(a, b) ((a) > (b) ? (a) : (b))
#define max_t(t, a, b) ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define clamp(v, lo, hi) ((v) < (lo) ? (lo) : (v) > (hi) ? (hi) : (v))
static char logbuf[512];
static int nlog;
static void dev_info(struct device *d, const char *fmt, ...)
{
	va_list ap;

	(void)d;
	va_start(ap, fmt);
	vsnprintf(logbuf, sizeof(logbuf), fmt, ap);
	va_end(ap);
	nlog++;
}

#define to_power_supply(d) ((struct power_supply *)(d))
#define power_supply_get_drvdata(p) ((struct pmi632_chg *)(p))

#define BAT_DESIGN_UAH		4000000
#define BAT_DESIGN_NAH		(BAT_DESIGN_UAH * 1000LL)
#define VBAT_EMPTY_UV		3200000
#define VBAT_EMPTY_SECS		50
#define VBAT_PLAUSIBLE_MIN_UV	2500000
#define VBAT_PLAUSIBLE_MAX_UV	4700000
static const struct {
	int uv;
	int pct;
} pmi632_ocv[] = {
	{ 4382000, 100 }, { 4261000, 90 }, { 4145000, 80 }, { 4041000, 70 },
	{ 3959000, 60 }, { 3863000, 50 }, { 3826000, 40 }, { 3802000, 30 },
	{ 3770000, 20 }, { 3707000, 10 }, { 3669000, 5 }, { 3400000, 0 },
};

/* kernel idioms the extracted code uses trip these two warnings (unchanged code) */
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wsign-compare"
#pragma GCC diagnostic ignored "-Wunused-parameter"
/* ---- BEGIN code copied from kernel branch qg-latch-302 ---- */
#define CC_SAVED_MAX_BOOT_S	600
#define CC_SAVED_MAX_AGE_S	1800
#define CC_SAVED_TOL_UV		120000
#define CC_SAVED_TOL_PCT	10
#define CC_SAVED_STEP_NAH	(BAT_DESIGN_NAH / 100)
/* From the OCV; rough from the loaded voltage, wrong while charging or under load */
static int pmi632_capacity(int uv)
{
	int i;

	if (uv >= pmi632_ocv[0].uv)
		return 100;
	for (i = 1; i < ARRAY_SIZE(pmi632_ocv); i++) {
		if (uv >= pmi632_ocv[i].uv) {
			int du = pmi632_ocv[i - 1].uv - pmi632_ocv[i].uv;
			int dp = pmi632_ocv[i - 1].pct - pmi632_ocv[i].pct;

			return pmi632_ocv[i].pct +
			       DIV_ROUND_CLOSEST((uv - pmi632_ocv[i].uv) * dp, du);
		}
	}
	return 0;
}
/* The OCV for a level, the inverse of pmi632_capacity() */
static int pmi632_ocv_uv(int pct)
{
	int i;

	if (pct >= pmi632_ocv[0].pct)
		return pmi632_ocv[0].uv;
	for (i = 1; i < ARRAY_SIZE(pmi632_ocv); i++) {
		if (pct >= pmi632_ocv[i].pct) {
			int du = pmi632_ocv[i - 1].uv - pmi632_ocv[i].uv;
			int dp = pmi632_ocv[i - 1].pct - pmi632_ocv[i].pct;

			return pmi632_ocv[i].uv +
			       DIV_ROUND_CLOSEST((pct - pmi632_ocv[i].pct) * du, dp);
		}
	}
	return pmi632_ocv[ARRAY_SIZE(pmi632_ocv) - 1].uv;
}
static int pmi632_cc_pct(struct pmi632_chg *chg)
{
	return clamp_t(int, DIV_ROUND_CLOSEST_ULL(max_t(s64, chg->cc_nah, 0) * 100,
				      BAT_DESIGN_NAH), 0, 100);
}
static s64 pmi632_cc_nah(int pct)
{
	return div_s64(BAT_DESIGN_NAH * clamp(pct, 0, 100), 100);
}
/*
 * Under lock, once the first start is known: take the saved level (moved
 * to by pmi632_cc_update(), see CC_SAVED_MAX_AGE_S) or log why not.
 */
static void pmi632_cc_saved_check(struct pmi632_chg *chg)
{
	s64 saved = chg->cc_saved_nah;
	bool shown = chg->cc_saved_shown;
	int pct, duv;

	chg->cc_saved_nah = -1;
	chg->cc_saved_shown = false;
	if (saved < 0)
		return;
	/* the first start can come late: the level is then too old to use */
	if (ktime_get_boottime_seconds() > CC_SAVED_MAX_BOOT_S) {
		dev_info(chg->dev, "coulomb counter: saved level dropped: used later than %d s after boot\n",
			 CC_SAVED_MAX_BOOT_S);
		return;
	}
	pct = clamp_t(int, DIV_ROUND_CLOSEST_ULL(saved * 100, BAT_DESIGN_NAH),
		      0, 100);
	if (!chg->cc_first) {
		dev_info(chg->dev, "coulomb counter: saved level %d %% (%d s old) ignored: the count was restarted or reset by S3\n",
			 pct, chg->cc_saved_age);
		return;
	}
	duv = pmi632_ocv_uv(pct) - chg->cc_start_uv;
	if (abs(duv) > CC_SAVED_TOL_UV ||
	    abs(pct - chg->cc_start_pct) > CC_SAVED_TOL_PCT) {
		dev_info(chg->dev, "coulomb counter: saved level %d %% (%d s old) rejected: start %d %% at %d uV, saved level's OCV %d uV from it\n",
			 pct, chg->cc_saved_age, chg->cc_start_pct,
			 chg->cc_start_uv, duv);
		return;
	}
	if (shown) {
		/* already the reported level: a gradual move would dip */
		chg->cc_nah = clamp_t(s64, chg->cc_nah + saved - chg->cc_start_nah,
				      0, BAT_DESIGN_NAH);
		chg->cc_adj_nah = 0;
	} else {
		chg->cc_adj_nah = saved - chg->cc_start_nah;
	}
	dev_info(chg->dev, "coulomb counter: saved level %d %% (%d s old) taken: start %d %% at %d uV, saved level's OCV %d uV from it, %s\n",
		 pct, chg->cc_saved_age, chg->cc_start_pct, chg->cc_start_uv,
		 duv, shown ? "already shown, applied at once" :
		 "moving at most 1 point per poll");
}
/*
 * Under lock: the saved level waiting for the first start in %, if it may
 * be reported instead of vbat_pct (see CC_SAVED_MAX_AGE_S), else -1.
 */
static int pmi632_cc_pending_pct(struct pmi632_chg *chg, int vbat_pct)
{
	int pct;

	if (chg->cc_started || chg->cc_saved_nah < 0 ||
	    ktime_get_boottime_seconds() > CC_SAVED_MAX_BOOT_S)
		return -1;
	pct = clamp_t(int, DIV_ROUND_CLOSEST_ULL(chg->cc_saved_nah * 100,
						 BAT_DESIGN_NAH), 0, 100);
	/*
	 * Once shown, keep showing it: a VBAT sag under load must not flip
	 * the level for a read. The start judges it against cc_start_pct.
	 */
	if (chg->cc_saved_shown)
		return pct;
	return abs(pct - vbat_pct) <= CC_SAVED_TOL_PCT ? pct : -1;
}
/*
 * cc_saved (charger's sysfs), see CC_SAVED_MAX_AGE_S. Read: the count in
 * uAh with any taken saved level still to move; before the first start
 * "pending <uAh> <age s>" while a written level waits, else "none".
 * Write: "<uAh> <age s>", once per boot (any write counts, even a bad one).
 */
static ssize_t cc_saved_show(struct device *dev, struct device_attribute *attr,
			     char *buf)
{
	struct pmi632_chg *chg = power_supply_get_drvdata(to_power_supply(dev));
	ssize_t n;

	mutex_lock(&chg->lock);
	if (chg->cc_valid)
		n = sysfs_emit(buf, "%lld\n",
			       div_s64(clamp_t(s64, chg->cc_nah + chg->cc_adj_nah,
					       0, BAT_DESIGN_NAH), 1000));
	else if (!chg->cc_started && chg->cc_saved_nah >= 0)
		n = sysfs_emit(buf, "pending %lld %lld\n",
			       div_s64(chg->cc_saved_nah, 1000),
			       (long long)chg->cc_saved_age +
			       ktime_get_boottime_seconds() - chg->cc_saved_at);
	else
		n = sysfs_emit(buf, "none\n");
	mutex_unlock(&chg->lock);
	return n;
}
static ssize_t cc_saved_store(struct device *dev, struct device_attribute *attr,
			      const char *buf, size_t count)
{
	struct pmi632_chg *chg = power_supply_get_drvdata(to_power_supply(dev));
	char tmp[48], *p, *age_s;
	long long uah;
	int age, ret = 0;

	mutex_lock(&chg->lock);
	if (chg->cc_saved_taken) {
		mutex_unlock(&chg->lock);
		return -EBUSY;
	}
	/* once per boot, whatever this write holds */
	chg->cc_saved_taken = true;
	mutex_unlock(&chg->lock);

	if (count >= sizeof(tmp))
		return -EINVAL;
	memcpy(tmp, buf, count);
	tmp[count] = '\0';
	p = strim(tmp);
	age_s = strchr(p, ' ');
	if (!age_s)
		return -EINVAL;
	*age_s++ = '\0';
	if (kstrtoll(p, 10, &uah) || kstrtoint(strim(age_s), 10, &age) ||
	    uah < 0 || uah > BAT_DESIGN_UAH || age < 0)
		return -EINVAL;

	mutex_lock(&chg->lock);
	if (age > CC_SAVED_MAX_AGE_S) {
		dev_info(chg->dev, "coulomb counter: saved level %lld uAh (%d s old) ignored: older than %d s\n",
			 uah, age, CC_SAVED_MAX_AGE_S);
		ret = -ESTALE;
	} else {
		chg->cc_saved_nah = uah * 1000;
		chg->cc_saved_age = age;
		chg->cc_saved_at = ktime_get_boottime_seconds();
		/* before the first start pmi632_cc_start() checks it */
		if (chg->cc_started)
			pmi632_cc_saved_check(chg);
	}
	mutex_unlock(&chg->lock);
	return ret ? ret : count;
}
/*
 * Never an error, and never 0 from a failed, implausible or single low read
 * (see VBAT_EMPTY_UV). Without any good read yet it is 1: low enough to be
 * noticed, and it doesn't switch Android off.
 */
static int pmi632_bat_capacity(struct pmi632_chg *chg)
{
	time64_t now;
	int uv, ret, cap;

	mutex_lock(&chg->lock);
	ret = pmi632_iio(chg->vbat, &uv);
	if (!ret && (uv < VBAT_PLAUSIBLE_MIN_UV || uv > VBAT_PLAUSIBLE_MAX_UV)) {
		dev_warn_ratelimited(chg->dev, "implausible battery voltage %d uV\n", uv);
		ret = -ERANGE;
	}
	now = ktime_get_boottime_seconds();
	if (ret) {
		cap = max(chg->cc_valid ? pmi632_cc_pct(chg) : chg->capacity, 1);
		dev_warn_ratelimited(chg->dev, "no battery voltage (%d), capacity stays at %d\n",
				     ret, cap);
	} else if (uv >= VBAT_EMPTY_UV) {
		chg->empty_since = 0;
		if (chg->cc_valid) {
			cap = pmi632_cc_pct(chg);
		} else {
			int pend;

			cap = pmi632_capacity(uv);
			pend = pmi632_cc_pending_pct(chg, cap);
			chg->cc_saved_shown = pend >= 0;
			if (pend >= 0)
				cap = pend;
		}
		cap = max(cap, 1);
	} else {
		chg->cc_saved_shown = false;
		if (!chg->empty_since)
			chg->empty_since = max(now, 1);
		cap = now - chg->empty_since >= VBAT_EMPTY_SECS ? 0 : 1;
	}
	chg->capacity = cap;
	mutex_unlock(&chg->lock);
	return cap;
}
/* ---- END code copied from kernel branch qg-latch-302 ---- */
#pragma GCC diagnostic pop


/* ---- the table ---- */
#define PCT(p)		((long long)(p) * BAT_DESIGN_UAH / 100)	/* uAh of a level */
#define START_87_NAH	(PCT(87) * 1000)

struct row {
	const char *name;
	const char *doc_rule;	/* the PMI632-CHARGER.md table row, or "edge" */
	/* state before the write */
	long long boot_s;
	bool started, first, taken_before;
	int start_pct, start_uv;
	/* the write: buf (NULL: build fill bytes), count (-1: strlen) */
	const char *buf;
	int count;
	/* the first start comes only after the write, at start_boot_s (0: off) */
	long long start_boot_s;
	/* expected */
	int ret;		/* -E*, or 0 meaning "count" */
	const char *log;	/* substring of the new log line, NULL: none */
	bool adj_set;		/* a taken level: cc_adj_nah must be saved - start */
	long long pending_uah;	/* cc_saved_nah / 1000 left waiting, -1: none */
};

static int fails, checks;
#define CHECK(c, ...) do { checks++; if (!(c)) { fails++; \
	printf("FAIL %s: ", r->name); printf(__VA_ARGS__); printf("\n"); } } while (0)

static void run_row(const struct row *r, int *ids)
{
	struct pmi632_chg chg = {
		.cc_saved_nah = -1, .cc_started = r->started, .cc_first = r->first,
		.cc_saved_taken = r->taken_before,
		.cc_start_pct = r->start_pct ? r->start_pct : 87,
		.cc_start_uv = r->start_uv ? r->start_uv : 4228000,
		.cc_start_nah = START_87_NAH,
	};
	char fill[128];
	const char *buf = r->buf;
	size_t count = r->count < 0 ? strlen(buf) : (size_t)r->count;
	ssize_t ret;
	int want;

	(void)ids;
	if (!buf) {	/* count bytes of a valid line padded with spaces, '\n' last */
		memset(fill, ' ', sizeof(fill));
		memcpy(fill, "3720000 100", 11);
		fill[count - 1] = '\n';
		buf = fill;
	}
	boot_seconds = r->boot_s;
	lock_errors = 0;
	nlog = 0;
	logbuf[0] = 0;
	ret = cc_saved_store((struct device *)&chg, NULL, buf, count);
	if (r->start_boot_s) {	/* pmi632_cc_start() path: the check at the start */
		boot_seconds = r->start_boot_s;
		mutex_lock(&chg.lock);
		if (ret >= 0)
			chg.cc_started = true;
		pmi632_cc_saved_check(&chg);
		mutex_unlock(&chg.lock);
	}
	want = r->ret ? r->ret : (int)count;
	CHECK(ret == want, "returned %zd, want %d", ret, want);
	CHECK(lock_errors == 0, "mutex not balanced (%d)", lock_errors);
	CHECK(chg.cc_saved_taken, "write not counted as the boot's one");
	if (r->log)
		CHECK(nlog >= 1 && strstr(logbuf, r->log), "log '%s' lacks '%s'", logbuf, r->log);
	else
		CHECK(nlog == 0, "unexpected log '%s'", logbuf);
	if (r->adj_set)
		CHECK(chg.cc_adj_nah != 0 || chg.cc_start_nah == 3000000000LL,
		      "adj not set");
	else
		CHECK(chg.cc_adj_nah == 0, "adj %lld set, want none", chg.cc_adj_nah);
	if (r->adj_set) {
		long long uah;
		int a;

		sscanf(buf, "%lld %d", &uah, &a);
		CHECK(chg.cc_adj_nah == uah * 1000 - chg.cc_start_nah,
		      "adj %lld, want %lld", chg.cc_adj_nah, uah * 1000 - chg.cc_start_nah);
		CHECK(chg.cc_saved_nah == -1, "pending level kept after taken");
	}
	CHECK(chg.cc_saved_nah == (r->pending_uah < 0 ? -1 : r->pending_uah * 1000),
	      "pending %lld, want %lld", chg.cc_saved_nah / 1000, r->pending_uah);
}

/* "uAh age" for the common cases */
#define L(u, a) #u " " #a
#define OK_TAKEN .adj_set = true, .pending_uah = -1, .log = "taken: "

static const struct row rows[] = {
	/* --- one row per rule of the table --- */
	{ "R1 second write (valid content)", "second write in a boot (any content)",
	  .boot_s = 100, .started = true, .first = true, .taken_before = true,
	  .buf = "3720000 10", .count = -1, .ret = -EBUSY, .pending_uah = -1 },
	{ "R1 second write (garbage)", "second write in a boot (any content)",
	  .boot_s = 100, .started = true, .first = true, .taken_before = true,
	  .buf = "xyz", .count = -1, .ret = -EBUSY, .pending_uah = -1 },
	{ "R2 first write 48 bytes", "first write, 48 bytes or more",
	  .boot_s = 100, .started = true, .first = true, .buf = NULL, .count = 48,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "R2 first write 64 bytes", "first write, 48 bytes or more",
	  .boot_s = 100, .started = true, .first = true, .buf = NULL, .count = 64,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "R3 no space", "no space",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "R3 12a 5", "kstrtoll fails",
	  .boot_s = 100, .started = true, .first = true, .buf = "12a 5", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "R3 1 2x", "kstrtoint fails",
	  .boot_s = 100, .started = true, .first = true, .buf = "1 2x", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "R3 1 2 3", "kstrtoint fails",
	  .boot_s = 100, .started = true, .first = true, .buf = "1 2 3", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "R3 negative uAh", "negative uAh",
	  .boot_s = 100, .started = true, .first = true, .buf = "-1 5", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "R3 negative age", "negative age",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 -1", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "R4 uAh above design", "uAh above BAT_DESIGN_UAH",
	  .boot_s = 100, .started = true, .first = true, .buf = "4000001 5", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "R4 uAh at design (100 %)", "edge: range end",
	  .boot_s = 100, .started = true, .first = true, .start_pct = 100, .start_uv = 4382000,
	  .buf = "4000000 5", .count = -1, OK_TAKEN },
	{ "R5 age 1800", "age 1800 accepted",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 1800", .count = -1,
	  OK_TAKEN },
	{ "R6 age 1801", "age 1801 -ESTALE",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 1801", .count = -1,
	  .ret = -ESTALE, .log = "ignored: older than 1800 s", .pending_uah = -1 },
	{ "R7 used at 601 s on write (started)", "accepted, boot age > 600 s",
	  .boot_s = 601, .started = true, .first = true, .buf = "3720000 5", .count = -1,
	  .log = "dropped: used later than 600 s after boot", .pending_uah = -1 },
	{ "R7 used at 601 s at the first start", "accepted, boot age > 600 s",
	  .boot_s = 100, .started = false, .first = true, .buf = "3720000 5", .count = -1,
	  .start_boot_s = 601, .log = "dropped: used later than 600 s after boot",
	  .pending_uah = -1 },
	{ "R8 count restarted/S3 (at write)", "count already restarted or reset by S3",
	  .boot_s = 100, .started = true, .first = false, .buf = "3720000 5", .count = -1,
	  .log = "ignored: the count was restarted or reset by S3", .pending_uah = -1 },
	{ "R8 count reset by S3 (before start)", "count already restarted or reset by S3",
	  .boot_s = 100, .started = false, .first = false, .buf = "3720000 5", .count = -1,
	  .start_boot_s = 200, .log = "ignored: the count was restarted or reset by S3",
	  .pending_uah = -1 },
	{ "R9 OCV 69 mV / 6 points (p302z)", "OCV differs: taken",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 120", .count = -1,
	  OK_TAKEN },
	{ "R9 OCV +121 mV rejected (pct diff 10)", "OCV differs > 120 mV",
	  .boot_s = 100, .started = true, .first = true, .start_pct = 100, .start_uv = 4382000,
	  .buf = "3600000 5", .count = -1, .log = "rejected: ", .pending_uah = -1 },
	{ "R9 OCV 120 mV taken", "OCV differs > 120 mV (edge: = 120)",
	  .boot_s = 100, .started = true, .first = true, .start_pct = 90, .start_uv = 4381000,
	  .buf = "3600000 5", .count = -1, OK_TAKEN },
	{ "R9 OCV 121 mV rejected (edge)", "OCV differs > 120 mV (edge: 121)",
	  .boot_s = 100, .started = true, .first = true, .start_pct = 90, .start_uv = 4382000,
	  .buf = "3600000 5", .count = -1, .log = "rejected: ", .pending_uah = -1 },
	{ "R9 10 points taken", "OCV differs > 10 points (edge: = 10)",
	  .boot_s = 100, .started = true, .first = true, .start_pct = 60, .start_uv = 3959000,
	  .buf = "2000000 5", .count = -1, OK_TAKEN },
	{ "R9 11 points rejected (uV fine)", "OCV differs > 10 points (edge: 11)",
	  .boot_s = 100, .started = true, .first = true, .start_pct = 61, .start_uv = 3959000,
	  .buf = "2000000 5", .count = -1, .log = "rejected: ", .pending_uah = -1 },
	{ "R10 within both, written before the start", "accepted, within both: taken",
	  .boot_s = 100, .started = false, .first = true, .buf = "3720000 120", .count = -1,
	  .start_boot_s = 150, .log = "taken: ", .adj_set = true, .pending_uah = -1 },
	{ "R10 boot 600 s at the start (edge)", "accepted, within both: taken",
	  .boot_s = 100, .started = false, .first = true, .buf = "3720000 120", .count = -1,
	  .start_boot_s = 600, .log = "taken: ", .adj_set = true, .pending_uah = -1 },
	/* --- edge cases --- */
	{ "E empty write", "edge",
	  .boot_s = 100, .started = true, .first = true, .buf = "", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E only newline", "edge",
	  .boot_s = 100, .started = true, .first = true, .buf = "\n", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E 47 bytes accepted", "edge: size limit",
	  .boot_s = 100, .started = true, .first = true, .buf = NULL, .count = 47,
	  OK_TAKEN },
	{ "E 49 bytes", "edge: size limit",
	  .boot_s = 100, .started = true, .first = true, .buf = NULL, .count = 49,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E trailing newline", "edge",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 120\n", .count = -1,
	  OK_TAKEN },
	{ "E two trailing newlines", "edge (strim takes all)",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 120\n\n", .count = -1,
	  OK_TAKEN },
	{ "E CRLF", "edge",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 120\r\n", .count = -1,
	  OK_TAKEN },
	{ "E leading and double spaces", "edge",
	  .boot_s = 100, .started = true, .first = true, .buf = "  3720000   120  ", .count = -1,
	  OK_TAKEN },
	{ "E tab separator", "edge: no space",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000\t120", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E trailing junk on age", "edge",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 120x", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E trailing junk on uAh", "edge",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000x 120", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E hex rejected (base 10)", "edge",
	  .boot_s = 100, .started = true, .first = true, .buf = "0x10 5", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E leading plus accepted", "edge (kstrtoll takes one +)",
	  .boot_s = 100, .started = true, .first = true, .buf = "+3720000 +120", .count = -1,
	  OK_TAKEN },
	{ "E uAh overflow u64", "edge: ERANGE -> EINVAL",
	  .boot_s = 100, .started = true, .first = true, .buf = "99999999999999999999 5", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E uAh LLONG_MAX+1", "edge: ERANGE -> EINVAL",
	  .boot_s = 100, .started = true, .first = true, .buf = "9223372036854775808 5", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E age INT_MAX+1", "edge: ERANGE -> EINVAL",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 2147483648", .count = -1,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E age INT_MAX", "edge: stale",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 2147483647", .count = -1,
	  .ret = -ESTALE, .log = "ignored: older than 1800 s", .pending_uah = -1 },
	{ "E uAh 0 (0 %) vs start 87 %", "edge: range end low, rejected by window",
	  .boot_s = 100, .started = true, .first = true, .buf = "0 5", .count = -1,
	  .log = "rejected: ", .pending_uah = -1 },
	{ "E uAh 0 with a start at 3 %", "edge: range end low",
	  .boot_s = 100, .started = true, .first = true, .start_pct = 3, .start_uv = 3500000,
	  .buf = "0 5", .count = -1, OK_TAKEN },
	{ "E age 0", "edge",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000 0", .count = -1,
	  OK_TAKEN },
	{ "E embedded NUL ends the string", "edge",
	  .boot_s = 100, .started = true, .first = true, .buf = "3720000\0 120", .count = 12,
	  .ret = -EINVAL, .pending_uah = -1 },
	{ "E written before start, boot 0", "edge: pending until the start",
	  .boot_s = 0, .started = false, .first = true, .buf = "3720000 5", .count = -1,
	  .pending_uah = 3720000 },
};

static void test_kstrto(void)
{
	static const struct { const char *s; int rv; long long v; } ll[] = {
		{ "0", 0, 0 }, { "5\n", 0, 5 }, { "5\n\n", -EINVAL, 0 }, { "5 ", -EINVAL, 0 },
		{ "", -EINVAL, 0 }, { "\n", -EINVAL, 0 }, { "-", -EINVAL, 0 },
		{ "+5", 0, 5 }, { "-5", 0, -5 }, { "+-5", -EINVAL, 0 }, { "-+5", -EINVAL, 0 },
		{ "9223372036854775807", 0, LLONG_MAX }, { "9223372036854775808", -ERANGE, 0 },
		{ "-9223372036854775808", 0, LLONG_MIN }, { "-9223372036854775809", -ERANGE, 0 },
		{ "18446744073709551616", -ERANGE, 0 }, { "0x10", -EINVAL, 0 }, { "010", 0, 10 },
		{ "1a", -EINVAL, 0 },
	};
	unsigned int i;

	for (i = 0; i < ARRAY_SIZE(ll); i++) {
		long long v = 0;
		int rv = kstrtoll(ll[i].s, 10, &v);

		checks++;
		if (rv != ll[i].rv || (!rv && v != ll[i].v)) {
			fails++;
			printf("FAIL stub kstrtoll(\"%s\"): %d %lld\n", ll[i].s, rv, v);
		}
	}
	{
		int v = 0;
		unsigned int u = 0;
		long long h = 0;

		checks += 7;
		if (kstrtoint("2147483647", 10, &v) || v != INT_MAX) { fails++; puts("FAIL kstrtoint max"); }
		if (kstrtoint("2147483648", 10, &v) != -ERANGE) { fails++; puts("FAIL kstrtoint ERANGE"); }
		if (kstrtoint("-2147483649", 10, &v) != -ERANGE) { fails++; puts("FAIL kstrtoint -ERANGE"); }
		if (kstrtouint("-1", 10, &u) != -EINVAL) { fails++; puts("FAIL kstrtouint neg"); }
		if (kstrtouint("4294967296", 10, &u) != -ERANGE) { fails++; puts("FAIL kstrtouint ERANGE"); }
		if (kstrtouint("4294967295\n", 10, &u) || u != UINT_MAX) { fails++; puts("FAIL kstrtouint max"); }
		if (kstrtoll("0x1f", 16, &h) || h != 31) { fails++; puts("FAIL kstrtoll base 16"); }
	}
}

/* pmi632_ocv_uv(): table ends and one interpolated value (p302z: 93 % = 4297 mV) */
static void test_ocv(void)
{
	checks += 5;
	if (pmi632_ocv_uv(100) != 4382000 || pmi632_ocv_uv(0) != 3400000 ||
	    pmi632_ocv_uv(90) != 4261000 || pmi632_ocv_uv(93) != 4297300 ||
	    pmi632_ocv_uv(-5) != 3400000) {
		fails++;
		printf("FAIL pmi632_ocv_uv: %d %d %d %d\n", pmi632_ocv_uv(100),
		       pmi632_ocv_uv(0), pmi632_ocv_uv(93), pmi632_ocv_uv(-5));
	}
}

/* two writes in a row on one chg, as the script and a stray root write would */
static void test_two_writes(void)
{
	struct pmi632_chg chg = { .cc_saved_nah = -1, .cc_started = true,
		.cc_first = true, .cc_start_pct = 87, .cc_start_uv = 4228000,
		.cc_start_nah = START_87_NAH };
	const char *b1 = "3720000 120", *b2 = "3720000 120";
	ssize_t r1, r2;

	boot_seconds = 100;
	r1 = cc_saved_store((struct device *)&chg, NULL, b1, strlen(b1));
	r2 = cc_saved_store((struct device *)&chg, NULL, b2, strlen(b2));
	checks += 2;
	if (r1 != (ssize_t)strlen(b1)) { fails++; printf("FAIL two writes: first %zd\n", r1); }
	if (r2 != -EBUSY) { fails++; printf("FAIL two writes: second %zd\n", r2); }
}

/* ---- patch 0224: the first minute (#302) ---- */
#define SCN(n) struct { const char *name; } scn_ = { n }; \
	const typeof(scn_) *r = &scn_

/* A phone on battery, VBAT at the OCV of vbat_pct, count not started */
static void fm_boot(struct pmi632_chg *chg, struct iio_channel *ch, int vbat_pct)
{
	memset(chg, 0, sizeof(*chg));
	chg->cc_saved_nah = -1;
	ch->uv = pmi632_ocv_uv(vbat_pct);
	ch->err = 0;
	chg->vbat = ch;
	chg->capacity = 50;
	lock_errors = 0;
}

/*
 * The tail of pmi632_cc_start() for the boot's first start (a stand-in:
 * the real function reads QG): the count starts at start_pct, then the
 * copied check runs.
 */
static void fm_start(struct pmi632_chg *chg, int start_pct)
{
	mutex_lock(&chg->lock);
	chg->cc_nah = pmi632_cc_nah(start_pct);
	chg->cc_valid = true;
	chg->cc_started = true;
	chg->cc_adj_nah = 0;
	chg->cc_first = true;
	chg->cc_start_pct = start_pct;
	chg->cc_start_uv = pmi632_ocv_uv(start_pct);
	chg->cc_start_nah = chg->cc_nah;
	pmi632_cc_saved_check(chg);
	mutex_unlock(&chg->lock);
}

static void fm_write(struct pmi632_chg *chg, int pct, int age)
{
	char b[48];

	snprintf(b, sizeof(b), "%lld %d", PCT(pct), age);
	cc_saved_store((struct device *)chg, NULL, b, strlen(b));
}

static void test_first_minute(void)
{
	struct pmi632_chg c;
	struct iio_channel ch;
	char out[64];
	int p, v, step, maxstep = 0;

	{ SCN("fm: pending level shown within 10 points");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 93, 100);
	  boot_seconds = 25;
	  CHECK(pmi632_bat_capacity(&c) == 93, "shows %d, want 93", c.capacity);
	  CHECK(c.cc_saved_shown, "not marked shown");
	  CHECK(c.cc_saved_nah == PCT(93) * 1000, "level lost"); }
	{ SCN("fm: window edge, 10 points shown, 11 not");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 97, 0);
	  CHECK(pmi632_bat_capacity(&c) == 97 && c.cc_saved_shown, "97 vs 87 not shown");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 98, 0);
	  CHECK(pmi632_bat_capacity(&c) == 87 && !c.cc_saved_shown, "98 vs 87 shown (%d)", c.capacity);
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 77, 0);
	  CHECK(pmi632_bat_capacity(&c) == 77 && c.cc_saved_shown, "77 vs 87 not shown");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 76, 0);
	  CHECK(pmi632_bat_capacity(&c) == 87 && !c.cc_saved_shown, "76 vs 87 shown"); }
	{ SCN("fm: shown only up to 600 s of boottime");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 93, 0);
	  boot_seconds = 600;
	  CHECK(pmi632_bat_capacity(&c) == 93, "at 600 s not shown");
	  boot_seconds = 601;
	  CHECK(pmi632_bat_capacity(&c) == 87 && !c.cc_saved_shown, "at 601 s still shown"); }
	{ SCN("fm: nothing written, nothing shown");
	  fm_boot(&c, &ch, 87); boot_seconds = 20;
	  CHECK(pmi632_bat_capacity(&c) == 87 && !c.cc_saved_shown, "shows %d", c.capacity); }
	{ SCN("fm: taken at the start, shown level applied at once, no dip");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 93, 0);
	  boot_seconds = 40;
	  CHECK(pmi632_bat_capacity(&c) == 93, "before the start %d", c.capacity);
	  boot_seconds = 60; nlog = 0; fm_start(&c, 87);
	  CHECK(strstr(logbuf, "already shown, applied at once"), "log '%s'", logbuf);
	  CHECK(c.cc_adj_nah == 0, "adj %lld left to move", c.cc_adj_nah);
	  CHECK(pmi632_bat_capacity(&c) == 93, "after the start %d, want 93", c.capacity);
	  CHECK(c.cc_saved_nah == -1 && !c.cc_saved_shown, "level or flag left"); }
	{ SCN("fm: the same level not shown moves gradually (unchanged 0215 path)");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 93, 0);
	  boot_seconds = 60; fm_start(&c, 87);	/* no capacity read before */
	  CHECK(strstr(logbuf, "moving at most 1 point per poll"), "log '%s'", logbuf);
	  CHECK(c.cc_adj_nah == PCT(93) * 1000 - pmi632_cc_nah(87), "adj %lld", c.cc_adj_nah);
	  CHECK(pmi632_bat_capacity(&c) == 87, "jumped to %d", c.capacity); }
	{ SCN("fm: shown level dropped at the start when out of the window of the start");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 97, 0);
	  CHECK(pmi632_bat_capacity(&c) == 97, "not shown");
	  boot_seconds = 60; fm_start(&c, 77);	/* 20 points under the shown level */
	  CHECK(strstr(logbuf, "rejected"), "log '%s'", logbuf);
	  CHECK(c.cc_adj_nah == 0 && !c.cc_saved_shown, "state left");
	  CHECK(pmi632_bat_capacity(&c) == 77, "after %d", c.capacity); }
	{ SCN("fm: shown level dropped: first start later than 600 s");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 93, 0);
	  boot_seconds = 590;
	  CHECK(pmi632_bat_capacity(&c) == 93, "not shown");
	  boot_seconds = 650; fm_start(&c, 87);
	  CHECK(strstr(logbuf, "dropped: used later than 600 s"), "log '%s'", logbuf);
	  CHECK(pmi632_bat_capacity(&c) == 87, "after %d", c.capacity); }
	{ SCN("fm: one VBAT sag keeps the shown level (p1223d: 4.200063 V = 85 %, 97 vs 85)");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 97, 0);
	  ch.uv = pmi632_ocv_uv(94); boot_seconds = 40;
	  CHECK(pmi632_bat_capacity(&c) == 97 && c.cc_saved_shown, "not shown first");
	  ch.uv = 4200063; boot_seconds = 42;
	  CHECK(pmi632_capacity(ch.uv) == 85, "sag VBAT is %d %%, want 85", pmi632_capacity(ch.uv));
	  CHECK(pmi632_bat_capacity(&c) == 97 && c.cc_saved_shown, "sag flipped it to %d", c.capacity);
	  CHECK(c.cc_saved_nah == PCT(97) * 1000, "level lost");
	  boot_seconds = 60; fm_start(&c, 96);
	  CHECK(strstr(logbuf, "already shown, applied at once"), "log '%s'", logbuf);
	  CHECK(pmi632_bat_capacity(&c) == 97, "after the start %d, want 97", c.capacity);
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 97, 0);
	  ch.uv = pmi632_ocv_uv(94); boot_seconds = 40;
	  CHECK(pmi632_bat_capacity(&c) == 97, "second boot not shown");
	  ch.uv = 4200063; boot_seconds = 42;
	  CHECK(pmi632_bat_capacity(&c) == 97, "sag showed %d", c.capacity);
	  ch.uv = VBAT_EMPTY_UV - 1; boot_seconds = 44;
	  CHECK(pmi632_bat_capacity(&c) == 1 && !c.cc_saved_shown, "empty read shows %d", c.capacity); }
	{ SCN("fm: empty VBAT wins over a pending level");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 93, 0);
	  CHECK(pmi632_bat_capacity(&c) == 93, "not shown");
	  ch.uv = VBAT_EMPTY_UV - 1;
	  CHECK(pmi632_bat_capacity(&c) == 1 && !c.cc_saved_shown, "low VBAT shows %d", c.capacity);
	  boot_seconds = 80;
	  CHECK(pmi632_bat_capacity(&c) == 0, "after %d s still %d", VBAT_EMPTY_SECS, c.capacity);
	  ch.uv = pmi632_ocv_uv(87); boot_seconds = 90;
	  CHECK(pmi632_bat_capacity(&c) == 93 && c.cc_saved_shown, "VBAT back: %d", c.capacity); }
	{ SCN("fm: empty VBAT before the start: level is moved gradually, not applied");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 93, 0);
	  pmi632_bat_capacity(&c);
	  ch.uv = VBAT_EMPTY_UV - 1; pmi632_bat_capacity(&c);
	  boot_seconds = 60; fm_start(&c, 87);
	  CHECK(strstr(logbuf, "moving at most 1 point"), "log '%s'", logbuf); }
	{ SCN("fm: a failed VBAT read keeps the capacity and the shown flag");
	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 93, 0);
	  pmi632_bat_capacity(&c);
	  ch.err = -EIO;
	  CHECK(pmi632_bat_capacity(&c) == 93 && c.cc_saved_shown, "%d", c.capacity); }
	{ SCN("fm: first start with no level: no log, count from the start");
	  fm_boot(&c, &ch, 87); boot_seconds = 60; nlog = 0; fm_start(&c, 87);
	  CHECK(nlog == 0, "log '%s'", logbuf); }

	/* low and middle levels (STATUS: the phone only ever ran 97 %) */
	{ int lv[] = { 35, 60, 85 }, off[] = { -4, 4 }, i, j, t, before;
	  static char nm[3][2][64];

	  for (i = 0; i < 3; i++)
	    for (j = 0; j < 2; j++) {
	      int vp = lv[i] + off[j];
	      static const int ts[] = { 5, 20, 40, 59 };

	      snprintf(nm[i][j], sizeof(nm[i][j]),
		       "fm: level %d %% saved 60 s ago, VBAT reads %d %%", lv[i], vp);
	      { SCN(nm[i][j]);
		fm_boot(&c, &ch, vp); boot_seconds = 5; fm_write(&c, lv[i], 60);
		CHECK(pmi632_capacity(ch.uv) == vp, "OCV estimate %d != %d",
		      pmi632_capacity(ch.uv), vp);
		for (t = 0; t < 4; t++) {
		  boot_seconds = ts[t];
		  CHECK(pmi632_bat_capacity(&c) == lv[i] && c.cc_saved_shown,
			"at %d s shows %d, want saved %d", ts[t], c.capacity, lv[i]);
		}
		before = c.capacity;
		boot_seconds = 60; fm_start(&c, vp);
		CHECK(strstr(logbuf, "already shown, applied at once"), "log '%s'", logbuf);
		CHECK(abs(pmi632_bat_capacity(&c) - before) <= 1,
		      "step at 60 s %d -> %d", before, c.capacity);
		CHECK(c.capacity == lv[i], "after the start %d, want %d", c.capacity, lv[i]);
		CHECK(c.cc_saved_nah == -1 && !c.cc_saved_shown, "level or flag left"); }
	    }
	  /* not shown (no read in the first minute): at most one step per poll */
	  { SCN("fm: low level, no read before the start: one point per poll (the slew itself is the 0215 path)");
	    fm_boot(&c, &ch, 31); boot_seconds = 5; fm_write(&c, 35, 60);
	    boot_seconds = 60; fm_start(&c, 31);
	    CHECK(strstr(logbuf, "moving at most 1 point per poll"), "log '%s'", logbuf);
	    CHECK(pmi632_bat_capacity(&c) == 31, "jumped to %d", c.capacity);
	    CHECK(c.cc_adj_nah == PCT(35) * 1000 - pmi632_cc_nah(31), "adj %lld", c.cc_adj_nah); }
	}
	{ SCN("fm: chain age 1799 s accepted (1800 and 1801 are R5/R6 and below)");
	  fm_boot(&c, &ch, 60); boot_seconds = 20;
	  snprintf(out, sizeof(out), "%lld %d", PCT(60), CC_SAVED_MAX_AGE_S - 1);
	  CHECK(cc_saved_store((struct device *)&c, NULL, out, strlen(out)) > 0 &&
		c.cc_saved_nah >= 0, "age 1799 not kept");
	  boot_seconds = 25;
	  CHECK(pmi632_bat_capacity(&c) == 60, "shows %d", c.capacity); }

	/* a second quick restart: what doha_battery.sh save reads back */
	{ SCN("fm: cc_saved reads none, then pending (age grows), then the count");
	  fm_boot(&c, &ch, 87); boot_seconds = 5;
	  cc_saved_show((struct device *)&c, NULL, out);
	  CHECK(!strcmp(out, "none\n"), "'%s'", out);
	  boot_seconds = 20; fm_write(&c, 93, 100);
	  boot_seconds = 50; cc_saved_show((struct device *)&c, NULL, out);
	  snprintf(logbuf, sizeof(logbuf), "pending %lld 130\n", PCT(93));
	  CHECK(!strcmp(out, logbuf), "'%s' want '%s'", out, logbuf);
	  boot_seconds = 60; fm_start(&c, 87);
	  cc_saved_show((struct device *)&c, NULL, out);
	  CHECK(atoll(out) == PCT(93), "count '%s'", out); }
	{ SCN("fm: chain of quick restarts keeps the level and its real age");
	  struct pmi632_chg b;
	  long long uah; int age;

	  fm_boot(&c, &ch, 87); boot_seconds = 20; fm_write(&c, 93, 100);
	  boot_seconds = 45; cc_saved_show((struct device *)&c, NULL, out);
	  CHECK(sscanf(out, "pending %lld %d", &uah, &age) == 2 && uah == PCT(93) &&
		age == 125, "'%s'", out);
	  /* restart: 30 s down, the script adds them to the age */
	  fm_boot(&b, &ch, 87); boot_seconds = 20;
	  snprintf(out, sizeof(out), "%lld %d", uah, age + 30);
	  CHECK(cc_saved_store((struct device *)&b, NULL, out, strlen(out)) > 0, "write");
	  boot_seconds = 25;
	  CHECK(pmi632_bat_capacity(&b) == 93, "2nd boot shows %d", b.capacity);
	  cc_saved_show((struct device *)&b, NULL, out);
	  CHECK(!strcmp(out + strlen("pending "), "3720000 160\n") ||
		strstr(out, " 160"), "'%s'", out);
	  /* the chain ends at CC_SAVED_MAX_AGE_S */
	  fm_boot(&b, &ch, 87); boot_seconds = 20;
	  snprintf(out, sizeof(out), "%lld %d", uah, CC_SAVED_MAX_AGE_S);
	  CHECK(cc_saved_store((struct device *)&b, NULL, out, strlen(out)) > 0 &&
		b.cc_saved_nah >= 0, "age 1800 not kept");
	  fm_boot(&b, &ch, 87);
	  snprintf(out, sizeof(out), "%lld %d", uah, CC_SAVED_MAX_AGE_S + 1);
	  CHECK(cc_saved_store((struct device *)&b, NULL, out, strlen(out)) == -ESTALE &&
		b.cc_saved_nah < 0, "age 1801 kept");
	  CHECK(pmi632_bat_capacity(&b) == 87, "stale level shown"); }

	/*
	 * The step at the start. A shown level is within 10 points of VBAT,
	 * the start within 10 of the shown level or the level is dropped, so
	 * when the start is up to 10 points from VBAT the step is up to 20
	 * (PMI632-CHARGER.md). Sweep every saved level and start.
	 */
	for (v = 20; v <= 95; v += 5)
		for (p = 0; p <= 100; p++) {
			int s;

			for (s = v - 10; s <= v + 10; s++) {
				int shown, after;

				if (s < 0 || s > 100)
					continue;
				fm_boot(&c, &ch, v); boot_seconds = 20;
				fm_write(&c, p, 0);
				shown = pmi632_bat_capacity(&c);
				boot_seconds = 60; fm_start(&c, s);
				after = pmi632_bat_capacity(&c);
				step = abs(shown - after);
				if (step > maxstep)
					maxstep = step;
				if (step > 2 * CC_SAVED_TOL_PCT + 1) {
					static int n;

					if (n++ < 5)
						printf("FAIL step %d: VBAT %d saved %d start %d shown %d after %d\n",
						       step, v, p, s, shown, after);
					fails++;
				}
				checks++;
			}
		}
	checks++;
	printf("largest step at the start in the sweep: %d points\n", maxstep);
	if (maxstep < 19) {
		fails++;
		printf("FAIL sweep never reached the ~20 point step (%d)\n", maxstep);
	}
}

int main(void)
{
	unsigned int i;

	for (i = 0; i < ARRAY_SIZE(rows); i++)
		run_row(&rows[i], NULL);
	test_kstrto();
	test_ocv();
	test_two_writes();
	test_first_minute();
	printf("qg-saved-level-test: %d checks, %d failed\n", checks, fails);
	return fails ? 1 : 0;
}
