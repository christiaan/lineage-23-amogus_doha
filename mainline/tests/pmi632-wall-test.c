// SPDX-License-Identifier: GPL-2.0
/*
 * Harness for pmi632-wall-test.sh: fake registers around the functions of
 * patches 0275 and 0278 (driver.inc is cut from the patch at run time, so there is no
 * copy here that could drift).
 */
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define BIT(n) (1u << (n))
#define GENMASK(h, l) ((~0u >> (31 - (h))) & (~0u << (l)))
typedef long long time64_t;
typedef unsigned char u8;
typedef unsigned short u16;

/* context lines of the driver, not added by the patch */
#define USBIN_INT_RT_STS		0x310
#define USBIN_CMD_ICL_OVERRIDE		0x342
#define USBIN_ICL_OVERRIDE_BIT		BIT(0)
#define USBIN_LOAD_CFG			0x365
#define USBIN_ICL_OVERRIDE_AFTER_APSD	BIT(4)
#define USBIN_ICL_OPTIONS		0x366
#define USBIN_CFG_USB3P0_SEL		BIT(2)
#define USBIN_USB51_MODE		BIT(1)
#define USBIN_MODE_CHG			BIT(0)
#define USBIN_CURRENT_LIMIT_CFG		0x370
#define ICL_UA				500000
#define ICL_STEP_UA			50000
#define TEMP_HYST			20

#include "driver.inc"

#if 0
/* BEGIN glue */
struct pmi632_chg {
	void *dev;
	int *usbin_v;
	enum pmi632_source source;
	time64_t source_since;
	bool usb_host, wall_weak, wall_chg_hot, wall_bat_slow;
	int icl_ua, wall_drops;
	time64_t wall_raised_at, vbus_gone_at;
};
static bool wall_charge;
static unsigned int R[0x800];
static int fail_reg = -1;
static time64_t T;
static int vbus = 5000000;
#define READ_ONCE(x) (x)
#define dev_info(d, ...) ((void)(d), (void)snprintf(logbuf, sizeof(logbuf), __VA_ARGS__))
#define dev_warn dev_info
static char logbuf[400];
static time64_t ktime_get_boottime_seconds(void) { return T; }
static int pmi632_read(struct pmi632_chg *c, u16 r, unsigned int *v)
{ (void)c; if (r == fail_reg) return -5; *v = R[r]; return 0; }
static int pmi632_iio(int *ch, int *v) { *v = *ch; return 0; }
static int pmi632_usb_online(struct pmi632_chg *c) { (void)c; return !!(R[USBIN_INT_RT_STS] & BIT(4)); }
static bool pmi632_vbus_maybe_present(struct pmi632_chg *c)
{ return pmi632_usb_online(c) || *c->usbin_v >= 2500000; }
static int pmi632_write_check(struct pmi632_chg *c, u16 r, u8 m, u8 v)
{
	(void)c;
	if (r == fail_reg) return -5;
	R[r] = (R[r] & ~m) | v;
	return 0;
}
/* END glue */
#endif

static int bad;
static struct pmi632_chg c;
static void expect(const char *what, int got, int want)
{
	printf("%s %s: %d%s", got == want ? "PASS" : "FAIL", what, got, got == want ? "\n" : "");
	if (got != want) { printf(" want %d (%s)\n", want, logbuf); bad = 1; }
}
static void plug(int apsd, int snk, int cable)
{
	R[USBIN_INT_RT_STS] = BIT(4); R[USBIN_APSD_STATUS] = 1;
	R[USBIN_APSD_RESULT] = apsd; R[TYPEC_SNK_STATUS] = snk;
	R[TYPEC_LEGACY_CABLE_STATUS] = cable; vbus = 5000000;
}
static void check(int temp, int ctemp, bool ok) { T += 5; pmi632_choose_input(&c, temp, ctemp, ok); }
static void unplug(void)
{
	R[USBIN_INT_RT_STS] = 0; vbus = 0; R[TYPEC_SNK_STATUS] = 0; R[USBIN_APSD_STATUS] = 0;
	check(250, 300, false);
}
/* 6 checks (30 s) on a source, the highest limit seen */
static int settle(int temp, int ctemp, bool ok)
{
	int i, m = 0;
	for (i = 0; i < 6; i++) { check(temp, ctemp, ok); if (c.icl_ua > m) m = c.icl_ua; }
	return m;
}
static void fresh(int apsd, int snk, int cable)
{
	memset(&c, 0, sizeof(c)); c.usbin_v = &vbus; c.icl_ua = ICL_UA; c.source_since = T;
	fail_reg = -1; plug(apsd, snk, cable);
}

int main(void)
{
	static const int rp[] = { 0x08, 0x04, 0x02 };
	int a, s, k, n = 0, raised = 0;

	wall_charge = true;
	/* Every BC1.2 result x CC status x cable: only the listed ones go up */
	for (a = 0; a < 0x80; a++)
		for (s = 0; s < 0x80; s++)
			for (k = 0; k < 4; k++) {
				int sink = s == rp[0] || s == rp[1] || s == rp[2];
				int want = sink && (a == 0x08 || a == 0x28 || a == 0x48 ||
					((a == 0x10 || a == 0x02) && s != rp[0] && !k));
				fresh(a, s, k);
				if ((settle(250, 300, true) > ICL_UA) != want) {
					printf("FAIL apsd %#x snk %#x cable %d\n", a, s, k); bad = 1;
				}
				n++; raised += want;
			}
	printf("%s %d source combinations, %d raised\n", bad ? "FAIL" : "PASS", n, raised);
	fresh(0x01, 0x02, 0); expect("PC port advertising 3 A", settle(250, 300, true), ICL_UA);
	fresh(0x04, 0x02, 0); expect("CDP advertising 3 A", settle(250, 300, true), ICL_UA);
	/* the registers of #302's step 0: a 65 W PD charger, then a PC */
	fresh(0x02, 0x02, 4); expect("65 W PD charger (OCP, 3 A on CC)", settle(250, 300, true), WALL_ICL_UA);
	c.usb_host = true; check(250, 300, true); expect("OCP that turns out to be a USB host", c.icl_ua, ICL_UA);
	expect("stays down", settle(250, 300, true), ICL_UA);
	fresh(0x02, 0x02, 4); settle(250, 300, true); R[TYPEC_SNK_STATUS] = 0x08;
	check(250, 300, true); expect("OCP, CC drops to default USB", c.icl_ua, ICL_UA);
	fresh(0x02, 0x08, 4); expect("OCP, default USB on CC", settle(250, 300, true), ICL_UA);
	fresh(0x02, 0x02, 6); expect("OCP over an A-to-C cable", settle(250, 300, true), ICL_UA);
	fresh(0x01, 0x08, 6); expect("the PC of step 0", settle(250, 300, true), ICL_UA);
	/* OCP for one check only, during a detection: SDP right after it */
	fresh(0x02, 0x02, 0); check(250, 300, true); check(250, 300, true); R[USBIN_APSD_RESULT] = 0x01;
	expect("OCP for 5 s, then SDP", settle(250, 300, true), ICL_UA);
	fresh(0x02, 0x02, 0); R[USBIN_APSD_STATUS] = 0;
	expect("OCP, detection not done", settle(250, 300, true), ICL_UA);

	fresh(0x08, 0x08, 2);
	check(250, 300, true); expect("DCP, first check", c.icl_ua, ICL_UA);
	check(250, 300, true); expect("DCP, 5 s", c.icl_ua, ICL_UA);
	check(250, 300, true); expect("DCP, 10 s", c.icl_ua, WALL_ICL_UA);
	c.usb_host = true; check(250, 300, true); expect("host reset on a DCP", c.icl_ua, ICL_UA);
	expect("stays down", settle(250, 300, true), ICL_UA);
	unplug(); plug(0x08, 0x08, 2); expect("up again after a re-plug", settle(250, 300, true), WALL_ICL_UA);
	plug(0x01, 0x08, 2); check(250, 300, true); expect("swap to a PC, first check", c.icl_ua, ICL_UA);
	expect("PC stays", settle(250, 300, true), ICL_UA);

	fresh(0x08, 0x08, 2); wall_charge = false; expect("parameter off", settle(250, 300, true), ICL_UA); wall_charge = true;
	fresh(0x08, 0x08, 2); expect("charger temperature unreadable", settle(250, 0, false), ICL_UA);
	fresh(0x08, 0x08, 2); expect("charger 60 C", settle(250, 600, true), ICL_UA);
	fresh(0x08, 0x08, 2); settle(250, 300, true);
	check(250, 600, true); expect("60 C while up", c.icl_ua, ICL_UA);
	check(250, 560, true); expect("56 C: still down", c.icl_ua, ICL_UA);
	check(250, 549, true); expect("54.9 C: up", c.icl_ua, WALL_ICL_UA);
	vbus = 9000000; check(250, 300, true); expect("9 V", c.icl_ua, ICL_UA);
	vbus = 5000000; check(250, 300, true); expect("5 V again", c.icl_ua, WALL_ICL_UA);
	vbus = 4200000; check(250, 300, true); expect("VBUS 4.2 V", c.icl_ua, ICL_UA);
	vbus = 5000000; expect("weak: stays down", settle(250, 300, true), ICL_UA);
	unplug(); plug(0x08, 0x08, 2); expect("weak is forgotten after a re-plug", settle(250, 300, true), WALL_ICL_UA);

	/* a charger that switches off at 1.5 A: VBUS gone, back 5 s later */
	fresh(0x08, 0x08, 2);
	for (a = 0; a < 5; a++) {
		int want = a < 2 ? WALL_ICL_UA : ICL_UA;

		expect("charger that drops out, plug-in", settle(250, 300, true), want);
		unplug(); plug(0x08, 0x08, 2);
	}
	/* the same with a sag seen first (wall_weak) */
	fresh(0x08, 0x08, 2);
	for (a = 0; a < 3; a++) {
		expect("sags, then drops out", settle(250, 300, true), a < 2 ? WALL_ICL_UA : ICL_UA);
		vbus = 4200000; check(250, 300, true); unplug(); plug(0x08, 0x08, 2);
	}
	/* 1 + 10 checks without VBUS, the next one with: 55 s */
	for (a = 0; a < 10; a++) unplug();
	plug(0x08, 0x08, 2); expect("unplugged for 55 s: still remembered", settle(250, 300, true), ICL_UA);
	for (a = 0; a < 13; a++) unplug();
	plug(0x08, 0x08, 2); expect("unplugged for 60 s: forgotten", settle(250, 300, true), WALL_ICL_UA);
	/* the VBUS voltage still decaying at the first check after the loss */
	fresh(0x08, 0x08, 2);
	for (a = 0; a < 3; a++) {
		expect("drops out, slow decay", settle(250, 300, true), a < 2 ? WALL_ICL_UA : ICL_UA);
		R[USBIN_INT_RT_STS] = 0; vbus = 3000000; check(250, 300, true); plug(0x08, 0x08, 2);
	}
	/* pulled by hand after more than a minute: not a drop */
	fresh(0x08, 0x08, 2);
	for (a = 0; a < 4; a++) {
		for (k = 0; k < 3; k++) settle(250, 300, true);
		expect("unplugged after 80 s", c.icl_ua, WALL_ICL_UA); unplug(); plug(0x08, 0x08, 2);
	}
	/* one drop, then a good minute: the count starts again */
	fresh(0x08, 0x08, 2); settle(250, 300, true); unplug(); plug(0x08, 0x08, 2);
	expect("one drop", c.wall_drops, 1);
	for (k = 0; k < 3; k++) settle(250, 300, true);
	expect("forgotten after a minute at 1.5 A", c.wall_drops, 0);

	for (a = 0; a < 4; a++) {
		static const int regs[] = { USBIN_APSD_STATUS, USBIN_APSD_RESULT, TYPEC_SNK_STATUS, USBIN_INT_RT_STS };
		fresh(0x08, 0x08, 2); fail_reg = regs[a]; expect("a register unreadable", settle(250, 300, true), ICL_UA);
	}
	/* battery temperature: input up, battery current down */
	fresh(0x08, 0x08, 2); settle(250, 300, true); expect("25 C: full battery current", c.wall_bat_slow, 0);
	check(450, 300, true); expect("45 C: slow", c.wall_bat_slow, 1);
	check(431, 300, true); expect("43.1 C: still slow", c.wall_bat_slow, 1);
	check(429, 300, true); expect("42.9 C: full", c.wall_bat_slow, 0);
	check(149, 300, true); expect("14.9 C: slow", c.wall_bat_slow, 1);
	check(169, 300, true); expect("16.9 C: still slow", c.wall_bat_slow, 1);
	check(170, 300, true); expect("17 C: full", c.wall_bat_slow, 0);

	/* register values, against downstream's modes */
	memset(R, 0, sizeof(R)); R[USBIN_AICL_OPTIONS_CFG] = 0xd8; R[USBIN_LOAD_CFG] = 0x25;
	expect("wall write", pmi632_input_wall(&c), 0);
	expect("wall limit", R[USBIN_CURRENT_LIMIT_CFG] * ICL_STEP_UA, WALL_ICL_UA);
	expect("AICL on, rerun, no suspend", R[USBIN_AICL_OPTIONS_CFG], 0x54);
	expect("high-current mode", R[USBIN_ICL_OPTIONS] & USBIN_MODE_CHG, 1);
	expect("override after APSD", R[USBIN_LOAD_CFG], 0x35);
	expect("back to USB", pmi632_input_usb(&c), 0);
	expect("USB limit", R[USBIN_CURRENT_LIMIT_CFG] * ICL_STEP_UA, ICL_UA);
	expect("USB 500 mA mode", R[USBIN_ICL_OPTIONS], USBIN_USB51_MODE);
	expect("override", R[USBIN_CMD_ICL_OVERRIDE] * 100 + R[USBIN_LOAD_CFG], 100 + 0x25);
	memset(R, 0, sizeof(R)); R[USBIN_CURRENT_LIMIT_CFG] = 10; fail_reg = USBIN_AICL_OPTIONS_CFG;
	expect("AICL write fails", pmi632_input_wall(&c) != 0, 1);
	expect("then the limit is untouched", R[USBIN_CURRENT_LIMIT_CFG], 10);
	return bad;
}
