// SPDX-License-Identifier: GPL-2.0
/*
 * Host test of the battery-voltage pause/resume logic of qcom_pmi632_charger
 * (patch 0241, #302): VBAT above min(float, 4.2 V) + 0.1 V pauses charging
 * without a latch, 3 checks in a row at or below the float voltage resume,
 * above VBAT_OV_FAULT_UV (4.45 V) is a latched fault and "on" returns
 * -EBUSY, "on" above the float voltage starts paused, and a resume writes
 * the float voltage register before the enable bit.
 *
 * Between each BEGIN/END pair the driver code is copied unchanged:
 *   "0241 fault+pause" and "0241 on" from patch
 *      mainline/patches/0241-*.patch (its added and context lines),
 *   "apply writes" from drivers/power/supply/qcom_pmi632_charger.c,
 *      pmi632_apply() (kernel branch p1223q), the limits-before-enable part.
 * The defines (VBAT_OV_*, FV_*) are the driver's values. The rest is
 * stand-in glue: the struct holds only the fields these lines touch,
 * pmi632_fault() latches control off, register writes are logged in order.
 * run-host-tests.sh greps every block against the patch (and the kernel file
 * when ~/android/doha-mainline-kernel is there), so an edit to the driver
 * logic fails the test until the copy here is updated.
 *
 * Patch 0242 (#302, pet the watchdog while paused) is covered the same way:
 *   "0242 pet guard" and "0242 pause pet" from mainline/patches/0242-*.patch
 *   (the guard line of pmi632_wdog_pet() without the removed `|| chg->paused`,
 *   and the added call in the pause branch of pmi632_check()).
 * The pet's register write is a counter, with a switch to make it fail
 * ("watchdog pet failed" is only logged). A bite is modelled as no pet for
 * more than BITE_CHECKS checks of MONITOR_PERIOD (5 s): BITE_CHECKS is
 * 25 = 128 s rounded down: the phone's wd_bb=8c has bark field 3 =
 * 128 s (downstream smb5-lib's ilog2(bark/16) table; the bite field
 * reads 0, length unknown, downstream defines only the 8 s value) and
 * #153's bite at about 80 s after switch-on was the timer running from
 * LineageOS's last pet. Strict, so a pause that ever goes 26 checks
 * without a pet fails the test; once bitten the PMIC stays in
 * DISABLE (st1 7) in the model, as run 1 of #153 did until the reboot.
 *
 * Build and run: tests/run-host-tests.sh
 *   gcc -std=gnu11 -Wall -Wextra -fsanitize=address,undefined
 */
#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#define min(a, b) ((a) < (b) ? (a) : (b))
#define min3(a, b, c) min(min(a, b), c)

/* driver values */
#define FV_MIN_UV		3600000
#define FV_STEP_UV		10000
#define FV_MAX_UV		4200000
#define FCC_STEP_UA		25000
#define VBAT_OV_MARGIN_UV	100000
#define VBAT_OV_FAULT_UV	4450000
#define VBAT_OV_RESUME_CHECKS	3

enum { CTRL_OFF, CTRL_ON };
enum { CHGR_FLOAT_VOLTAGE_CFG = 1, CHGR_FAST_CHARGE_CURRENT_CFG,
       USBIN_CMD_IL, CHGR_CHARGING_ENABLE_CMD };
#define USBIN_SUSPEND_BIT	1
#define CHGR_CHARGING_ENABLE_BIT 1

struct device { int unused; };
struct zone { int fv_uv, fcc_ua; };
struct pmi632_chg {
	struct device *dev;
	int control;
	bool paused, chg_hot, applied;
	bool vbat_high;
	int vbat_ok_checks;
	int fv_uv, fcc_ua;
	char reason[96];
	/* stand-ins */
	bool faulted;
	int writes[1024], nwrites;
	int off_calls;
	bool off_fails;		/* pmi632_charge_off() fails (readback) */
	bool pet_fails;		/* the pet's register write fails */
	int pets, pet_fail_logs, warns;
	int since_pet;		/* checks since the last pet */
	bool bitten;
};

#define dev_warn(d, ...) ((void)(d))
#define WARN_ON_ONCE(c) ({ bool w_ = (c); if (w_) chg->warns++; w_; })
#define lockdep_assert_held(l) ((void)0)
#define BITE_CHECKS		25	/* 128 s bark (wd_bb=8c f3) / 5 s, floor */
#define PET_EVT			99
static const bool allow_control = true;
static void pmi632_fault(struct pmi632_chg *chg, const char *why, int v)
{
	(void)why; (void)v;
	chg->control = CTRL_OFF;
	chg->faulted = true;
}
static int pmi632_charge_off(struct pmi632_chg *chg)
{
	chg->off_calls++;
	if (chg->off_fails)
		return -EIO;
	chg->writes[chg->nwrites++] = -CHGR_CHARGING_ENABLE_CMD;
	return 0;
}
static int pmi632_write_check(struct pmi632_chg *chg, int reg, int mask, int val)
{
	(void)mask; (void)val;
	chg->writes[chg->nwrites++] = reg;
	return 0;
}

/* pmi632_apply() reduced to its limits-before-enable writes */
static int apply(struct pmi632_chg *chg, const struct zone *z)
{
	int ret = 0;
/* ---- BEGIN apply writes ---- */
	int fv = min3(chg->fv_uv, z->fv_uv, FV_MAX_UV);
	int fcc = min3(chg->fcc_ua, z->fcc_ua, 1000000);
	/* Limits before the enable */
	if (!ret)
		ret = pmi632_write_check(chg, CHGR_FLOAT_VOLTAGE_CFG, 0xff,
					 (fv - FV_MIN_UV) / FV_STEP_UV);
	if (!ret)
		ret = pmi632_write_check(chg, CHGR_FAST_CHARGE_CURRENT_CFG, 0xff,
					 fcc / FCC_STEP_UA);
	if (!ret)
		ret = pmi632_write_check(chg, USBIN_CMD_IL, USBIN_SUSPEND_BIT, 0);
	if (!ret)
		ret = pmi632_write_check(chg, CHGR_CHARGING_ENABLE_CMD,
					 CHGR_CHARGING_ENABLE_BIT,
					 CHGR_CHARGING_ENABLE_BIT);
/* ---- END apply writes ---- */
	return ret;
}

/* pmi632_wdog_pet(): the guard from patch 0242, the register write stubbed */
static void pmi632_wdog_pet(struct pmi632_chg *chg)
{
	lockdep_assert_held(&chg->lock);
/* ---- BEGIN 0242 pet guard ---- */
	if (WARN_ON_ONCE(!allow_control || chg->control != CTRL_ON))
/* ---- END 0242 pet guard ---- */
		return;
	if (chg->pet_fails) {
		chg->pet_fail_logs++;	/* "watchdog pet failed": only logged */
		return;
	}
	chg->pets++;
	chg->since_pet = -1;	/* tick() counts this check: 0 after it */
	chg->writes[chg->nwrites++] = PET_EVT;
}

static const struct zone zone = { .fv_uv = 4400000, .fcc_ua = 500000 };

/* pmi632_check() reduced to the VBAT part and the pause/apply decision */
static bool pmi632_check(struct pmi632_chg *chg, int vbat)
{
	bool was_paused = chg->paused;
	int fv;

/* ---- BEGIN 0241 fault+pause ---- */
	if (vbat > VBAT_OV_FAULT_UV) {
		pmi632_fault(chg, "battery voltage above the cell's rating (uV)", vbat);
		return true;
	}
	/* Above the float voltage: pause, see VBAT_OV_MARGIN_UV */
	fv = min(chg->fv_uv, FV_MAX_UV);
	if (vbat > fv + VBAT_OV_MARGIN_UV) {
		chg->vbat_high = true;
		chg->vbat_ok_checks = 0;
	} else if (chg->vbat_high) {
		if (vbat > fv)
			chg->vbat_ok_checks = 0;
		else if (++chg->vbat_ok_checks >= VBAT_OV_RESUME_CHECKS)
			chg->vbat_high = false;
	}
/* ---- END 0241 fault+pause ---- */

	if (chg->chg_hot || chg->vbat_high) {
		if (pmi632_charge_off(chg)) {
			pmi632_fault(chg, "disable write failed", -EIO);
			return true;
		}
		chg->paused = true;
/* ---- BEGIN 0242 pause pet ---- */
		/* Charging is off (read back): keep the bite out of the pause */
		pmi632_wdog_pet(chg);
/* ---- END 0242 pause pet ---- */
		return !was_paused;
	}
	if (apply(chg, &zone))
		return true;
	chg->applied = true;
	chg->paused = false;
	pmi632_wdog_pet(chg);
	return was_paused;
}

/* pmi632_monitor(): one check per MONITOR_PERIOD while control is "on", and
 * the bite when nothing petted for more than BITE_CHECKS of them */
static void tick(struct pmi632_chg *chg, int vbat)
{
	if (chg->control == CTRL_ON)
		pmi632_check(chg, vbat);
	if (++chg->since_pet > BITE_CHECKS)
		chg->bitten = true;
}

/* pmi632_control_on() reduced to the VBAT part */
static int pmi632_control_on(struct pmi632_chg *chg, int vbat)
{
/* ---- BEGIN 0241 on ---- */
	if (vbat > VBAT_OV_FAULT_UV) {
		dev_warn(chg->dev, "not enabling: battery at %d uV, above the cell's rating\n",
			 vbat);
		return -EBUSY;
	}
/* ---- END 0241 on ---- */
/* ---- BEGIN 0241 on resets ---- */
	chg->control = CTRL_ON;
	chg->paused = false;
	chg->chg_hot = false;
	chg->vbat_high = false;
	chg->vbat_ok_checks = 0;
	chg->applied = false;
	chg->reason[0] = 0;
/* ---- END 0241 on resets ---- */
	pmi632_check(chg, vbat);
	if (chg->control != CTRL_ON)
		return -EIO;
	return 0;
}

static int fails, checks;
#define CHECK(c, ...) do { checks++; if (!(c)) { fails++; \
	printf("FAIL line %d: %s: ", __LINE__, #c); printf(__VA_ARGS__); \
	printf("\n"); } } while (0)

/* one step: VBAT (uV), expected vbat_high after it, expected ok_checks */
struct step { int vbat; bool high; int oks; };
struct seq { const char *name; int float_uv; const struct step *s; int n; };

static const struct step s_start4[] = {
	{ 4320000, true, 0 },	/* above 4.3 V: pause */
	{ 4210000, true, 0 },	/* above float: stays, counter stays 0 */
	{ 4190000, true, 1 }, { 4190000, true, 2 },
	{ 4190000, false, 3 },	/* third check at or below float: resume */
};
static const struct step s_reset[] = {
	{ 4320000, true, 0 },
	{ 4190000, true, 1 }, { 4210000, true, 0 },	/* counter reset */
	{ 4190000, true, 1 }, { 4190000, true, 2 }, { 4190000, false, 3 },
};
static const struct step s_two[] = {	/* fewer than 3 do not resume */
	{ 4310000, true, 0 }, { 4200000, true, 1 }, { 4200000, true, 2 },
};
static const struct step s_nopause[] = {	/* 4.3 V exactly: not above */
	{ 4300000, false, 0 }, { 4250000, false, 0 }, { 4200000, false, 0 },
};
static const struct step s_lowfloat[] = {	/* float 4.0 V: margin 4.1 V */
	{ 4100000, false, 0 }, { 4100001, true, 0 }, { 4000000, true, 1 },
};
static const struct seq seqs[] = {
	{ "pause/resume on 3rd", 4200000, s_start4, 5 },
	{ "counter reset", 4200000, s_reset, 6 },
	{ "two checks not enough", 4200000, s_two, 3 },
	{ "4.3 V no pause", 4200000, s_nopause, 3 },
	{ "float 4.3133 V uses 4.2 V", 4313343, s_start4, 5 },
	{ "float 4.0 V", 4000000, s_lowfloat, 3 },
};

int main(void)
{
	unsigned int i;
	int j;

	for (i = 0; i < sizeof(seqs) / sizeof(seqs[0]); i++) {
		const struct seq *q = &seqs[i];
		struct pmi632_chg c = { .control = CTRL_ON, .fv_uv = q->float_uv,
					.fcc_ua = 500000 };

		for (j = 0; j < q->n; j++) {
			pmi632_check(&c, q->s[j].vbat);
			CHECK(c.vbat_high == q->s[j].high && c.vbat_ok_checks == q->s[j].oks,
			      "%s step %d (%d uV): high %d oks %d", q->name, j,
			      q->s[j].vbat, c.vbat_high, c.vbat_ok_checks);
			CHECK(!c.faulted && c.control == CTRL_ON, "%s step %d latched", q->name, j);
			CHECK(c.paused == c.vbat_high, "%s step %d paused %d", q->name, j, c.paused);
		}
	}

	/* fault: above 4.45 V latches, 4.45 V itself does not */
	{
		struct pmi632_chg c = { .control = CTRL_ON, .fv_uv = 4200000, .fcc_ua = 500000 };

		pmi632_check(&c, 4450000);
		CHECK(!c.faulted && c.vbat_high, "4.45 V is a pause, not a fault");
		pmi632_check(&c, 4451000);
		CHECK(c.faulted && c.control == CTRL_OFF, "4.451 V latches the fault");
	}
	/* "on": above 4.45 V refused, nothing changed */
	{
		struct pmi632_chg c = { .fv_uv = 4200000, .fcc_ua = 500000, .control = CTRL_OFF };

		CHECK(pmi632_control_on(&c, 4451000) == -EBUSY, "on at 4.451 V");
		CHECK(c.control == CTRL_OFF && c.nwrites == 0, "refused on wrote or armed");
	}
	/* "on" above 4.3 V: accepted, starts paused, nothing enabled */
	{
		struct pmi632_chg c = { .fv_uv = 4200000, .fcc_ua = 500000, .control = CTRL_OFF,
					.vbat_high = true, .vbat_ok_checks = 2 };

		CHECK(pmi632_control_on(&c, 4320000) == 0, "on at 4.32 V");
		CHECK(c.control == CTRL_ON && c.paused && c.vbat_high && c.vbat_ok_checks == 0,
		      "on at 4.32 V starts paused");
		/* with 0242 the pause also pets, after the disable */
		CHECK(c.nwrites == 2 && c.writes[0] == -CHGR_CHARGING_ENABLE_CMD &&
		      c.writes[1] == PET_EVT,
		      "paused start only turns charging off and pets (%d writes)", c.nwrites);
	}
	/* "on" at 4.3 V or below: charging, stale vbat_high cleared */
	{
		struct pmi632_chg c = { .fv_uv = 4200000, .fcc_ua = 500000, .control = CTRL_OFF,
					.vbat_high = true };

		CHECK(pmi632_control_on(&c, 4300000) == 0 && !c.paused && !c.vbat_high,
		      "on at 4.3 V charges");
	}
	/* resume: float register written before the enable */
	{
		struct pmi632_chg c = { .control = CTRL_ON, .fv_uv = 4313343, .fcc_ua = 500000 };
		int fvi = -1, eni = -1;

		pmi632_check(&c, 4320000);
		CHECK(c.paused, "paused");
		c.nwrites = 0;
		pmi632_check(&c, 4190000); pmi632_check(&c, 4190000);
		c.nwrites = 0;
		pmi632_check(&c, 4190000);
		CHECK(!c.paused, "resumed on the third check");
		for (j = 0; j < c.nwrites; j++) {
			if (c.writes[j] == CHGR_FLOAT_VOLTAGE_CFG && fvi < 0)
				fvi = j;
			if (c.writes[j] == CHGR_CHARGING_ENABLE_CMD && eni < 0)
				eni = j;
		}
		CHECK(fvi >= 0 && eni >= 0 && fvi < eni, "float write %d before enable %d", fvi, eni);
	}

	/* 0242 (1): a pause of 60 checks (5 min, past the bite) pets on every
	 * check, each pet right after the disable; a long pause then ends in
	 * plain charging (4) */
	{
		struct pmi632_chg c = { .control = CTRL_ON, .fv_uv = 4200000, .fcc_ua = 500000 };

		for (j = 0; j < 60; j++)
			tick(&c, 4320000);
		CHECK(c.paused && c.pets == 60 && c.off_calls == 60,
		      "60 pause checks: pets %d off %d", c.pets, c.off_calls);
		CHECK(!c.bitten, "pet kept the bite out of a 5 min pause");
		for (j = 0; j + 1 < c.nwrites; j += 2)
			CHECK(c.writes[j] == -CHGR_CHARGING_ENABLE_CMD && c.writes[j + 1] == PET_EVT,
			      "write %d: disable then pet", j);
		for (j = 0; j < 100; j++)	/* 8 min more, drained slowly */
			tick(&c, 4320000);
		CHECK(!c.bitten && c.pets == 160, "pause of 160 checks: pets %d", c.pets);
		tick(&c, 4190000); tick(&c, 4190000);
		CHECK(c.paused, "still paused after 2 low checks");
		c.nwrites = 0;
		tick(&c, 4190000);
		CHECK(!c.paused && c.applied && !c.bitten && c.writes[c.nwrites - 1] == PET_EVT,
		      "resumed to plain charging, enable then pet");
		for (j = 0; j < 100; j++)
			tick(&c, 4190000);
		CHECK(!c.bitten && !c.paused, "charging goes on after the long pause");
	}
	/* 0242 (2): the disable not read back: a fault, no pet at all */
	{
		struct pmi632_chg c = { .control = CTRL_ON, .fv_uv = 4200000, .fcc_ua = 500000,
					.off_fails = true };

		tick(&c, 4320000);
		CHECK(c.faulted && c.control == CTRL_OFF && c.pets == 0 && c.warns == 0,
		      "failed disable: faulted %d pets %d", c.faulted, c.pets);
	}
	/* 0242 (2b): the pet's own write fails: only logged, the pause goes on,
	 * and with no pet the bite lands (the safe direction) */
	{
		struct pmi632_chg c = { .control = CTRL_ON, .fv_uv = 4200000, .fcc_ua = 500000,
					.pet_fails = true };

		for (j = 0; j < 40; j++)
			tick(&c, 4320000);
		CHECK(!c.faulted && c.control == CTRL_ON && c.paused && c.pets == 0,
		      "failed pet is not a fault");
		CHECK(c.pet_fail_logs == 40 && c.bitten, "40 failed pets logged %d, bitten %d",
		      c.pet_fail_logs, c.bitten);
	}
	/* 0241 alone (no pet): the strict model bites on the 26th pet-less
	 * check, not on the 25th, so a 128 s bark window is what a pause
	 * must beat */
	{
		struct pmi632_chg c = { .control = CTRL_ON, .fv_uv = 4200000, .fcc_ua = 500000,
					.pet_fails = true };

		for (j = 0; j < BITE_CHECKS; j++)
			tick(&c, 4320000);
		CHECK(!c.bitten, "no pet: not bitten after %d checks", BITE_CHECKS);
		tick(&c, 4320000);
		CHECK(c.bitten, "no pet: bitten on check %d", BITE_CHECKS + 1);
	}
	/* 0242 (3): "off" ends the pets (the monitor stops, the guard refuses) */
	{
		struct pmi632_chg c = { .control = CTRL_ON, .fv_uv = 4200000, .fcc_ua = 500000 };

		for (j = 0; j < 10; j++)
			tick(&c, 4320000);
		c.control = CTRL_OFF;
		for (j = 0; j < 30; j++)
			tick(&c, 4320000);
		CHECK(c.pets == 10 && c.bitten, "off: pets %d bitten %d", c.pets, c.bitten);
		pmi632_wdog_pet(&c);
		CHECK(c.pets == 10 && c.warns == 1, "guard refuses a pet with control off");
	}
	/* 0242 (3b): a latched fault in the middle of a pause ends the pets */
	{
		struct pmi632_chg c = { .control = CTRL_ON, .fv_uv = 4200000, .fcc_ua = 500000 };

		for (j = 0; j < 10; j++)
			tick(&c, 4320000);
		tick(&c, 4451000);
		for (j = 0; j < 30; j++)
			tick(&c, 4320000);
		CHECK(c.faulted && c.pets == 10 && c.bitten && c.warns == 0,
		      "fault: pets %d bitten %d warns %d", c.pets, c.bitten, c.warns);
	}
	/* 0242: a hot pause (charger temperature) pets the same way */
	{
		struct pmi632_chg c = { .control = CTRL_ON, .fv_uv = 4200000, .fcc_ua = 500000,
					.chg_hot = true };

		for (j = 0; j < 30; j++)
			tick(&c, 4000000);
		CHECK(c.paused && c.pets == 30 && !c.bitten, "hot pause pets: %d", c.pets);
	}

	printf("pmi632-pause-test: %d checks, %d failed\n", checks, fails);
	return fails ? 1 : 0;
}
