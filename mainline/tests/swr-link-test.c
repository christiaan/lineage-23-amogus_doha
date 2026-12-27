// SPDX-License-Identifier: GPL-2.0
/*
 * Harness for swr-link-test.sh: the runtime PM functions of the SoundWire
 * controller driver, before and after patch 0280 (driver.inc is cut from the
 * patch at run time), on a model of the data pin, the wake irq and the link.
 * The model is what was measured on the phone (docs/mainline/AUDIO.md,
 * "link failed to connect"): a bus that runs or stops without its data pin is
 * out of step, and then has no frames when its clock is started.
 */
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef unsigned int u32;
#define HZ 1
#define min(a, b) ((unsigned int)(a) < (unsigned int)(b) ? (unsigned int)(a) : (unsigned int)(b))
#define clamp(v, lo, hi) ((v) < (lo) ? (lo) : (v) > (hi) ? (hi) : (v))
#define container_of(p, t, m) ((t *)((char *)(p) - offsetof(t, m)))
#define to_delayed_work(w) ((struct delayed_work *)(w))
#define SDW_MAX_DEVICES 11
#define SWRM_RETRY_MIN_S 5
#define SWRM_RETRY_MAX_S 60
#define __maybe_unused __attribute__((unused))
#define BIT(n) (1u << (n))
#define READ_ONCE(x) (x)
#define MAX_ERRNO 4095
#define IS_ERR(p) ((unsigned long)(p) >= (unsigned long)-MAX_ERRNO)
#define PTR_ERR(p) ((long)(p))
#define ERR_PTR(e) ((void *)(long)(e))
#define msecs_to_jiffies(x) (x)
#define usleep_range(a, b) ((void)(a))
#define scoped_guard(...)
#define TIMEOUT_MS 100
#define SWRM_LINK_STATUS_RETRY_CNT 100
#define SWRM_LINK_RESET_TRIES 3
#define SWRM_FRM_GEN_ENABLED BIT(0)
#define SWRM_INTERRUPT_STATUS_MASTER_CLASH_DET BIT(5)
#define SWRM_MCP_STATUS_BANK_NUM_MASK BIT(0)
#define SWRM_EE_CPU 1
#define SWRM_V2_REG_EE_STRIDE 0x1000
#define SWRM_V2_0_CLK_CTRL_CLK_START 1
#define SWRM_MCP_BUS_CLK_START 2
#define SWRM_VERSION_1_7_0 0x01070000
#define SWRM_VERSION_2_0_0 0x02000000
enum { SWRM_REG_FRAME_GEN_ENABLED, SWRM_REG_INTERRUPT_MASK_ADDR, SWRM_REG_INTERRUPT_CLEAR,
       SWRM_REG_INTERRUPT_CPU_EN, SWRM_LINK_MANAGER_EE = 0x100, SWRM_V2_0_CLK_CTRL,
       SWRM_MCP_BUS_CTRL, SWRM_COMP_SW_RESET, SWRM_MCP_STATUS };
enum { SDW_UNATTACH_REQUEST_MASTER_RESET = 1 };

enum sdw_slave_status { SDW_SLAVE_UNATTACHED, SDW_SLAVE_ATTACHED, SDW_SLAVE_ALERT };
struct work_struct { int x; };
struct delayed_work { struct work_struct work; };
struct pinctrl { int x; };
struct pinctrl_state { const char *name; bool gpio; };
struct device { void *drvdata; };
struct sdw_bus_params { u32 curr_bank, next_bank; };
struct sdw_bus { struct sdw_bus_params params; };
struct qcom_swrm_ctrl {
	struct device *dev;
	struct sdw_bus bus;
	int irq, wake_irq, hclk, audio_cgcr, enumeration;
	enum sdw_slave_status status[SDW_MAX_DEVICES + 1];
	u32 version, ee, intr_mask, slave_status;
	const unsigned int *reg_layout;
	bool clock_stop_not_supported, reset_needed, down;
	struct pinctrl *pinctrl;
	struct pinctrl_state *pins_run, *pins_stop;
	struct delayed_work retry_work;
	unsigned int bad_starts;
	void (*reg_read)(struct qcom_swrm_ctrl *c, int reg, u32 *v);
	void (*reg_write)(struct qcom_swrm_ctrl *c, int reg, u32 v);
};

/* ---- the model ---- */
static const unsigned int layout[] = { 0, 1, 2, 3 };
static struct device dev;
static struct qcom_swrm_ctrl C;
static struct pinctrl P;
static struct pinctrl_state S[2] = { { PIN_RUN, false }, { PIN_STOP, true } };
static struct pinctrl_state *cur;
static bool muxed_off;		/* pinctrl-msm keeps the irq of a muxed pin off */
static int wake_depth, irq_depth, clk;
static bool active, clock_on, in_step, attached, thread_waits;
static int live_wake;		/* wake irq enabled while the bus runs */
static int no_frames;		/* injected: no frames until that many resets */
static int stop_err;		/* injected: result of the clock stop */
static int resets, deadlocks;
static bool no_device;		/* injected: frames, but nobody on the bus */
static bool alert;		/* injected: the codec has an alert pending */
static long now, retry_at = -1;	/* seconds; -1: no retry queued */
enum { system_freezable_wq };
static __maybe_unused void queue_delayed_work(int wq, struct delayed_work *w, long d)
{ (void)wq; (void)w; if (retry_at < 0) retry_at = now + d; }
static __maybe_unused void cancel_delayed_work(struct delayed_work *w) { (void)w; retry_at = -1; }
static char lastlog[200];

#define dev_get_drvdata(d) ((d)->drvdata)
#define dev_err(d, ...) ((void)(d), (void)snprintf(lastlog, sizeof(lastlog), __VA_ARGS__))
#define dev_warn dev_err

static void pin_step(void) { if (clock_on && cur->gpio) in_step = false; }
static int pinctrl_select_state(struct pinctrl *p, struct pinctrl_state *s)
{
	(void)p;
	if (s == cur)
		return 0;
	cur = s;
	if (!s->gpio && !muxed_off) { muxed_off = true; wake_depth++; }
	if (s->gpio && muxed_off) { muxed_off = false; wake_depth--; }
	pin_step();
	if (active && !wake_depth)
		live_wake++;
	return 0;
}
static struct pinctrl_state *pinctrl_lookup_state(struct pinctrl *p, const char *n)
{
	(void)p;
	for (int i = 0; i < 2; i++)
		if (!strcmp(S[i].name, n))
			return &S[i];
	return ERR_PTR(-ENODEV);
}
static __maybe_unused struct pinctrl *devm_pinctrl_get(struct device *d) { (void)d; return &P; }
static int by_name(const char *n)
{
	struct pinctrl_state *s = pinctrl_lookup_state(&P, n);

	/* the driver core has no "sleep" either if there is no "default" */
	if (IS_ERR(s) || IS_ERR(pinctrl_lookup_state(&P, "default")))
		return 0;
	return pinctrl_select_state(&P, s);
}
static __maybe_unused int pinctrl_pm_select_default_state(struct device *d) { (void)d; return by_name("default"); }
static __maybe_unused int pinctrl_pm_select_sleep_state(struct device *d) { (void)d; return by_name("sleep"); }

struct irq_data { int irq; };
static struct irq_data *irq_get_irq_data(int irq) { static struct irq_data d; d.irq = irq; return &d; }
static bool irqd_irq_disabled(struct irq_data *d) { return d->irq == C.wake_irq ? wake_depth > 0 : irq_depth > 0; }
static void disable_irq_nosync(int irq) { if (irq == C.wake_irq) wake_depth++; else irq_depth++; }
static __maybe_unused void disable_irq(int irq)
{
	/* the thread waits for the bus, the bus would wait for the thread */
	if (thread_waits)
		deadlocks++;
	disable_irq_nosync(irq);
}
static void enable_irq(int irq)
{
	int *d = irq == C.wake_irq ? &wake_depth : &irq_depth;

	if (--*d < 0) { printf("FAIL unbalanced enable_irq(%d)\n", irq); exit(1); }
}
static int clk_prepare_enable(int c) { (void)c; clk++; return 0; }
static void clk_disable_unprepare(int c)
{
	(void)c;
	if (--clk < 0) { printf("FAIL unbalanced clock\n"); exit(1); }
	clock_on = false;
}
static void reset_control_reset(int c) { (void)c; }

static void start_clock(void) { clock_on = true; pin_step(); }
static void rd(struct qcom_swrm_ctrl *c, int reg, u32 *v)
{
	(void)c; *v = 0;
	if (reg == SWRM_REG_FRAME_GEN_ENABLED)
		*v = clock_on && in_step && !no_frames;
}
static void wr(struct qcom_swrm_ctrl *c, int reg, u32 v)
{
	(void)c; (void)v;
	if (reg == SWRM_MCP_BUS_CTRL)
		start_clock();
	if (reg == SWRM_COMP_SW_RESET) {
		resets++; attached = false;
		if (no_frames)
			no_frames--;
		in_step = true;
	}
}
static int qcom_swrm_init(struct qcom_swrm_ctrl *c) { (void)c; start_clock(); return 0; }
static void reinit_completion(int *c) { *c = 0; }
static int wait_for_completion_timeout(int *c, int t) { (void)c; (void)t; attached = in_step && !no_frames && !no_device; return attached; }
static void qcom_swrm_get_device_status(struct qcom_swrm_ctrl *c)
{
	c->status[1] = !attached ? SDW_SLAVE_UNATTACHED : alert ? SDW_SLAVE_ALERT : SDW_SLAVE_ATTACHED;
	c->slave_status = c->status[1] << 2;
}
static void sdw_handle_slave_status(struct sdw_bus *b, enum sdw_slave_status *st)
{
	(void)b;
	/* it resumes the device, which waits for the bus that is resuming here */
	for (int i = 0; i <= SDW_MAX_DEVICES; i++)
		if (st[i] == SDW_SLAVE_ALERT && !active)
			deadlocks++;
}
static __maybe_unused void sdw_clear_slave_status(struct sdw_bus *b, int r) { (void)b; (void)r; attached = false; }
static void swrm_wait_for_wr_fifo_done(struct qcom_swrm_ctrl *c) { (void)c; }
static int sdw_bus_prep_clk_stop(struct sdw_bus *b) { (void)b; return 0; }
static int sdw_bus_clk_stop(struct sdw_bus *b) { (void)b; clock_on = false; return stop_err; }
static int sdw_bus_exit_clk_stop(struct sdw_bus *b) { (void)b; return 0; }

static int pm_runtime_resume_and_get(struct device *d);
#define pm_runtime_mark_last_busy(d) ((void)(d))
#define pm_runtime_put_autosuspend(d) ((void)(d))
#include "driver.inc"

/* ---- the runtime PM core and ASoC, as far as they matter ---- */
static int runtime_error;	/* only a failed suspend sets it (7.4) */
static int bus_resume(void)
{
	int ret;

	if (runtime_error)
		return -EINVAL;
	if (active)
		return 0;
	ret = swrm_runtime_resume(&dev);
	active = !ret;
	if (active && !wake_depth)
		live_wake++;
	return ret;
}
static __maybe_unused int pm_runtime_resume_and_get(struct device *d) { (void)d; return bus_resume(); }
static int bus_suspend(void)
{
	int ret;

	if (runtime_error || !active)
		return -EINVAL;
	active = false;
	ret = swrm_runtime_suspend(&dev);
	if (ret) {
		active = true;
		if (ret != -EAGAIN && ret != -EBUSY)
			runtime_error = ret;
	}
	return ret;
}
static bool mic(void) { return active && clock_on && in_step && !no_frames && attached && !cur->gpio; }
static int pcm_open(void) { pinctrl_pm_select_default_state(&dev); return bus_resume(); }
static void pcm_close(void) { pinctrl_pm_select_sleep_state(&dev); }

static void boot(void)
{
	memset(&C, 0, sizeof(C)); dev.drvdata = &C; C.dev = &dev; C.irq = 1; C.wake_irq = 2;
	C.version = 0x01050001; C.reg_layout = layout; C.reg_read = rd; C.reg_write = wr;
	cur = &S[1]; muxed_off = false; wake_depth = irq_depth = 0; clk = 1; runtime_error = 0;
	live_wake = no_frames = stop_err = resets = deadlocks = 0; no_device = alert = false; now = 0; retry_at = -1; thread_waits = false; clock_on = false;
#ifdef NEW
	if (qcom_swrm_get_pins(&C) || !C.pins_run || !C.pins_stop) { printf("FAIL no pin states\n"); exit(1); }
#endif
	pinctrl_select_state(&P, &S[0]);
	active = in_step = attached = clock_on = true;
}
static bool armed(void) { return !active && !wake_depth && cur->gpio; }
/*
 * Time passes: the bus suspends 3 s after its start, the wake irq fires at
 * once if it is armed and the line is high. Returns the number of starts.
 */
static __maybe_unused int run(long secs, bool line_high)
{
	long end = now + secs, idle_at = now + 3;
	int starts = 0;

	for (; now < end; now++) {
		if (active) {
			if (now >= idle_at)
				bus_suspend();
			continue;
		}
		if (armed() && line_high) {
			starts++;
			bus_resume();
			if (wake_depth == 0)
				wake_depth++;	/* the handler, after an error */
			idle_at = now + 3;
		} else if (retry_at >= 0 && now >= retry_at) {
			retry_at = -1; starts++;
#ifdef NEW
			qcom_swrm_retry_work(&C.retry_work.work);
#endif
			idle_at = now + 3;
		}
	}
	return starts;
}
static int bad;
static void check(const char *what, bool ok)
{
	printf("%s %s\n", ok ? "PASS" : "FAIL", what);
	bad += !ok;
}

int main(void)
{
	int i, dead = 0, wakes = 0, unbal = 0, lost = 0;

	/* 1. recordings, nothing injected */
	boot();
	for (i = 0; i < 100; i++) {
		if (pcm_open() || !mic())
			dead++;
		pcm_close();
		wakes += live_wake; live_wake = 0;
		bus_suspend();
	}
	check("100 recordings: the microphone works in each", !dead);
	check("the wake irq is off while the bus runs", !wakes);
	check("no reset was needed", !resets);

	/* 2. the link does not start */
	for (i = 1; i <= 3; i++) {
		char t[80];

		boot(); bus_suspend(); no_frames = i;
		snprintf(t, sizeof(t), "no frames, back after reset %d: the microphone works", i);
		check(t, !pcm_open() && mic());
	}
	boot(); bus_suspend(); no_frames = 1000;
	i = pcm_open();
	check("no frames at all: the resume says so", i == -EBUSY);
	check("... clock and irq are off again", clk == 0 && irq_depth == 1);
	no_frames = 0;
	check("... and the next recording works", !pcm_open() && mic());
	check("... clock and irq are on once", clk == 1 && irq_depth == 0);

	/* 3. the clock stop fails */
	boot(); stop_err = -EIO; bus_suspend(); stop_err = 0;
	check("clock stop failed: no lasting runtime PM error", !runtime_error);
	resets = 0;
	check("... and the next recording works, after a reset", !pcm_open() && mic() && resets == 1);

	/* 4. an alert comes in while the bus suspends */
	boot(); thread_waits = true; bus_suspend();
	check("an alert during the suspend: no deadlock", !deadlocks);

	/* the same during a start that resets, with the alert already there */
	boot(); bus_suspend(); no_frames = 1; alert = true;
	check("an alert during a start with a reset: no deadlock", !pcm_open() && mic() && !deadlocks);

#ifdef NEW
	/* an hour with a bus that stays bad, its data line high */
	for (i = 0; i < 3; i++) {
		static const char * const what[] = { "no device", "no frames", "failing clock stop" };
		char t[100];
		int n;

		boot();
		no_device = i == 0; no_frames = i == 1 ? 1000000 : 0; stop_err = i == 2 ? -EIO : 0;
		if (i < 2) { bus_suspend(); C.reset_needed = true; bus_resume(); }
		n = run(3600, true);
		snprintf(t, sizeof(t), "an hour of %s: %d starts, not one after the other", what[i], n);
		check(t, n >= 50 && n <= 75);
		no_device = false; no_frames = stop_err = 0;
		run(200, false);
		if (active) bus_suspend();
		check("... then it recovers by itself: the wake irq is armed", armed() && retry_at < 0);
		check("... and a recording works", !pcm_open() && mic());
	}
#endif

	/* 5. anything in any order */
	srand(224); boot(); dead = 0;
	for (i = 0; i < 200000; i++) {
		if (!active && !(rand() % 10)) no_frames = rand() % 6;
		stop_err = rand() % 10 ? 0 : -EIO;
		thread_waits = rand() % 2; alert = rand() % 2; now++;
		if (!active) no_device = !(rand() % 10);
		if (rand() % 2) { if (!pcm_open() && !mic() && !no_device) dead++; pcm_close(); }
		else bus_suspend();
		if (clk != active || irq_depth != !active || wake_depth < 0) unbal++;
#ifdef NEW
		if (!active && !armed() && retry_at < 0) lost++;
#endif
	}
	no_frames = stop_err = 0; no_device = false;
	bus_suspend();
	check("200000 random steps: no open that succeeds with a dead microphone", !dead);
	check("... clock and irqs stay balanced", !unbal);
	check("... asleep, the wake irq is armed or a retry is queued", !lost);
	check("... no deadlock, no lasting error", !deadlocks && !runtime_error);
	check("... and a recording works at the end", !pcm_open() && mic());
	return !!bad;
}
