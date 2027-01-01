// SPDX-License-Identifier: GPL-2.0
/*
 * /init of the RAM-only session image for the borrowed Himax phone (#237,
 * docs/mainline/HIMAX-TEST-PLAN.md, "Session image himax-6a").
 *
 * The normal test init (init.c, included below for its report, touch, panel
 * and audio helpers) runs one fixed list of steps. This one waits for
 * commands on the USB ACM port, so that each step a person has to see or do
 * starts only when that person is ready. The PC side is
 * mainline/android/himax-check.sh --session.
 *
 *   PC to phone:  !hx6 <number> <step> [arg]
 *   phone to PC:  the kernel log; ours are the "hx6:" lines, among them
 *                 "hx6: ack <number> <step>" and "hx6: done <number> <step> <result>"
 *
 * Steps: facts, bright, blank, touch [s], camera, audio, suspend [rounds],
 * bye.
 *
 * It writes nothing to the phone: no block device is opened, nothing but
 * pseudo filesystems is mounted, and the image is booted with the eMMC driver
 * switched off (initcall_blacklist=sdhci_msm_driver_init), so there is no
 * block device to open. The charger driver is loaded report-only.
 *
 * Back to the phone's own system, always by a normal restart:
 *  - "bye", or doha.himax6=<seconds> after the boot, counted on
 *    CLOCK_BOOTTIME so that sleep counts too;
 *  - LINK_WAIT seconds after the boot when no command came at all, or
 *    IDLE_MAX seconds without a new one;
 *  - the RTC alarm is set to that deadline from the start, and during a
 *    suspend test to the earlier of the wake time and the deadline. It is
 *    never left off while the phone may sleep.
 * The PMIC watchdog is never used here: it stays armed through the reset and
 * then keeps resetting the phone's own system (#232).
 */
#define main doha_init_main
#include "init.c"
#undef main

#include <asm/termbits.h>
#include <linux/input-event-codes.h>
#include <linux/tiocl.h>
#include <linux/vt.h>

#ifndef HX_TTY
#define HX_TTY "/dev/ttyGS0"
#endif
#ifndef HX_TS_NAME		/* the desk test in QEMU changes these two */
#define HX_TS_NAME "Touchscreen"
#endif
#define HX_TOKEN "!hx6 "
#define HX_LINKED "/hx6-linked"		/* in the initramfs: a command came */
#define DEADLINE_MIN 300
#define DEADLINE_MAX 1800
#define DEADLINE_DEF 1500
#ifndef LINK_WAIT
#define LINK_WAIT 240
#endif
#define IDLE_MAX 600
#define RTC "/sys/class/rtc/rtc0"
#define DSP_PARK "/lib/firmware-dsp"	/* ADSP files, out of the kernel's sight */
#define DSP_DIR "/lib/firmware/qcom/sm6125/motorola/doha"
#define QUIET_TONE "/usr/share/sounds/quiet.wav"
#define VA_CODEC "/sys/bus/platform/devices/a4a0000.codec"
#define MIC_WAV "/tmp/mic.wav"

static long deadline = DEADLINE_DEF;	/* s, CLOCK_BOOTTIME */

static void hx(const char *f, ...)
{
	char b[400];
	int n = snprintf(b, sizeof(b), "hx6: ");
	va_list a;

	va_start(a, f);
	vsnprintf(b + n, sizeof(b) - n, f, a);
	va_end(a);
	note(b);
}

static long clock_ms(int clk)
{
	struct timespec t = { 0 };

	clock_gettime(clk, &t);
	return t.tv_sec * 1000L + t.tv_nsec / 1000000;
}

static long boot_s(void)
{
	return clock_ms(CLOCK_BOOTTIME) / 1000;
}

/* A quiet put(): 1 when the whole value was written. */
static int wr(const char *path, const char *val)
{
	int fd = open(path, O_WRONLY), n;

	if (fd < 0)
		return 0;
	n = write(fd, val, strlen(val));
	close(fd);
	return n == (int)strlen(val);
}

static long num(const char *path, long dflt)
{
	char v[48];

	value(path, v, sizeof(v));
	return (v[0] >= '0' && v[0] <= '9') || (v[0] == '-' && v[1]) ? atol(v) : dflt;
}

/* ---- screen: 5x7 letters of half-block characters on the first console ---- */

static int vt = -1, cols = 67, rows = 71;

/* columns of the letter, bit 0 at the top; from '!' (0x21) to 'Z' (0x5a) */
static const unsigned char font[][5] = {
	['!' - 0x21] = { 0x00, 0x00, 0x5f, 0x00, 0x00 },
	['%' - 0x21] = { 0x23, 0x13, 0x08, 0x64, 0x62 },
	['-' - 0x21] = { 0x08, 0x08, 0x08, 0x08, 0x08 },
	['.' - 0x21] = { 0x00, 0x60, 0x60, 0x00, 0x00 },
	['/' - 0x21] = { 0x20, 0x10, 0x08, 0x04, 0x02 },
	['0' - 0x21] = { 0x3e, 0x51, 0x49, 0x45, 0x3e },
	['1' - 0x21] = { 0x00, 0x42, 0x7f, 0x40, 0x00 },
	['2' - 0x21] = { 0x42, 0x61, 0x51, 0x49, 0x46 },
	['3' - 0x21] = { 0x21, 0x41, 0x45, 0x4b, 0x31 },
	['4' - 0x21] = { 0x18, 0x14, 0x12, 0x7f, 0x10 },
	['5' - 0x21] = { 0x27, 0x45, 0x45, 0x45, 0x39 },
	['6' - 0x21] = { 0x3c, 0x4a, 0x49, 0x49, 0x30 },
	['7' - 0x21] = { 0x01, 0x71, 0x09, 0x05, 0x03 },
	['8' - 0x21] = { 0x36, 0x49, 0x49, 0x49, 0x36 },
	['9' - 0x21] = { 0x06, 0x49, 0x49, 0x29, 0x1e },
	[':' - 0x21] = { 0x00, 0x36, 0x36, 0x00, 0x00 },
	['?' - 0x21] = { 0x02, 0x01, 0x51, 0x09, 0x06 },
	['A' - 0x21] = { 0x7e, 0x11, 0x11, 0x11, 0x7e },
	['B' - 0x21] = { 0x7f, 0x49, 0x49, 0x49, 0x36 },
	['C' - 0x21] = { 0x3e, 0x41, 0x41, 0x41, 0x22 },
	['D' - 0x21] = { 0x7f, 0x41, 0x41, 0x22, 0x1c },
	['E' - 0x21] = { 0x7f, 0x49, 0x49, 0x49, 0x41 },
	['F' - 0x21] = { 0x7f, 0x09, 0x09, 0x09, 0x01 },
	['G' - 0x21] = { 0x3e, 0x41, 0x49, 0x49, 0x7a },
	['H' - 0x21] = { 0x7f, 0x08, 0x08, 0x08, 0x7f },
	['I' - 0x21] = { 0x00, 0x41, 0x7f, 0x41, 0x00 },
	['J' - 0x21] = { 0x20, 0x40, 0x41, 0x3f, 0x01 },
	['K' - 0x21] = { 0x7f, 0x08, 0x14, 0x22, 0x41 },
	['L' - 0x21] = { 0x7f, 0x40, 0x40, 0x40, 0x40 },
	['M' - 0x21] = { 0x7f, 0x02, 0x0c, 0x02, 0x7f },
	['N' - 0x21] = { 0x7f, 0x04, 0x08, 0x10, 0x7f },
	['O' - 0x21] = { 0x3e, 0x41, 0x41, 0x41, 0x3e },
	['P' - 0x21] = { 0x7f, 0x09, 0x09, 0x09, 0x06 },
	['Q' - 0x21] = { 0x3e, 0x41, 0x51, 0x21, 0x5e },
	['R' - 0x21] = { 0x7f, 0x09, 0x19, 0x29, 0x46 },
	['S' - 0x21] = { 0x46, 0x49, 0x49, 0x49, 0x31 },
	['T' - 0x21] = { 0x01, 0x01, 0x7f, 0x01, 0x01 },
	['U' - 0x21] = { 0x3f, 0x40, 0x40, 0x40, 0x3f },
	['V' - 0x21] = { 0x1f, 0x20, 0x40, 0x20, 0x1f },
	['W' - 0x21] = { 0x3f, 0x40, 0x38, 0x40, 0x3f },
	['X' - 0x21] = { 0x63, 0x14, 0x08, 0x14, 0x63 },
	['Y' - 0x21] = { 0x07, 0x08, 0x70, 0x08, 0x07 },
	['Z' - 0x21] = { 0x61, 0x51, 0x49, 0x45, 0x43 },
};

static void vtw(const char *s)
{
	if (vt >= 0)
		write(vt, s, strlen(s));
}

static void ui_open(void)
{
	/* TIOCL_SETKMSGREDIRECT: kernel messages go to console 2, unseen */
	char redirect[2] = { TIOCL_SETKMSGREDIRECT, 2 };
	int two = open("/dev/tty2", O_WRONLY | O_NOCTTY);	/* allocates it */

	vt = open("/dev/tty1", O_RDWR | O_NOCTTY);
	if (vt < 0) {
		hx("no /dev/tty1, errno %d: nothing on the screen", errno);
		return;
	}
	if (two < 0 || ioctl(vt, TIOCLINUX, redirect) < 0)
		hx("kernel messages stay on the screen, errno %d", errno);
	vtw("\033[?25l\033[0m\033[2J");
}

/* One line of large text; at most cols / 6 letters. */
static void big_line(int row, const char *s)
{
	static const char *const half[4] = { " ", "\xe2\x96\x80", "\xe2\x96\x84", "\xe2\x96\x88" };
	char b[1200];

	for (int r = 0; r < 4; r++) {
		int n = snprintf(b, sizeof(b), "\033[%d;1H", row + r);

		for (int i = 0; s[i] && i < cols / 6; i++) {
			unsigned char c = s[i];
			const unsigned char *g = c > 0x20 && c <= 'Z' ? font[c - 0x21] : NULL;

			for (int x = 0; x < 6; x++) {
				int bits = g && x < 5 ? (g[x] >> (2 * r)) & 3 : 0;

				if (n < (int)sizeof(b) - 4)
					n += snprintf(b + n, sizeof(b) - n, "%s", half[bits]);
			}
		}
		snprintf(b + n, sizeof(b) - n, "\033[K");
		vtw(b);
	}
}

static void ui(const char *a, const char *b, const char *c, const char *d)
{
	const char *l[4] = { a, b, c, d };
	unsigned short ws[4] = { 0 };

	/* each time: the DRM driver may take over the console after we started */
	if (vt >= 0 && ioctl(vt, TIOCGWINSZ, ws) == 0 && ws[0] && ws[1] &&
	    (ws[0] != rows || ws[1] != cols)) {
		rows = ws[0];
		cols = ws[1];
		hx("screen: %d columns, %d rows", cols, rows);
	}
	vtw("\033[0m\033[2J");
	for (int i = 0; i < 4; i++)
		if (l[i])
			big_line(4 + i * 6, l[i]);
}

/* ---- RTC alarm ---- */

static int alarm_empty(void)
{
	char v[32];

	value(RTC "/wakealarm", v, sizeof(v));
	return v[0] < '0' || v[0] > '9';
}

/* Alarm in s seconds, or at the deadline if that is earlier. Checked. */
static int arm(long s)
{
	long left = deadline - boot_s(), at, now;
	char v[24];

	if (s > left)
		s = left;
	if (s < 1)
		s = 1;
	snprintf(v, sizeof(v), "+%ld", s);
	for (int i = 0; i < 3; i++) {
		wr(RTC "/wakealarm", "0");
		wr(RTC "/wakealarm", v);
		at = num(RTC "/wakealarm", -1);
		now = num(RTC "/since_epoch", -1);
		if (at > 0 && now > 0 && at >= now + s - 2 && at <= now + s)
			return 1;
	}
	hx("RTC alarm %s did not hold (alarm %ld, clock %ld)", v, at, now);
	return 0;
}

/* Does the alarm fire at all? Tried while awake, before the first sleep. */
static int rtc_proof(void)
{
	int fired = 0;

	if (!arm(3) || alarm_empty())
		return 0;
	for (int i = 0; i < 16 && !fired; i++) {
		usleep(500000);
		fired = alarm_empty();
	}
	hx("RTC alarm while awake: %s", fired ? "fired" : "did NOT fire");
	return arm(DEADLINE_MAX) && fired;
}

/* ---- the way back ---- */

static void go_home(const char *why)
{
	hx("%s: init: rebooting", why);
	ui("BACK TO", "YOUR OWN", "SYSTEM", NULL);
	sleep(2);			/* the last lines go out */
	/* Nothing sleeps from here on, and the alarm mustn't outlive us. */
	wr(RTC "/wakealarm", "0");
	reboot(LINUX_REBOOT_CMD_RESTART);
	for (;;)
		sleep(60);
}

static void guard(void)
{
	int warned = 0;

	for (;;) {
		long t = boot_s();

		if (t >= deadline)
			go_home("deadline");
		if (t >= LINK_WAIT && access(HX_LINKED, F_OK))
			go_home("no command from the PC");
		if (!warned && t >= deadline - 60) {
			warned = 1;
			hx("restart in 60 s");
		}
		sleep(1);
	}
}

/* ---- USB: kernel log out, commands in ---- */

static int tty_open(void)
{
	struct termios t;
	int fd = open(HX_TTY, O_RDWR | O_NOCTTY | O_NONBLOCK);

	if (fd < 0)
		return -1;
	if (ioctl(fd, TCGETS, &t) == 0) {
		t.c_iflag = 0;
		t.c_oflag = 0;
		t.c_lflag = 0;	/* no echo: the log must not come back as input */
		t.c_cc[VMIN] = 1;
		t.c_cc[VTIME] = 0;
		ioctl(fd, TCSETS, &t);
	}
	return fd;
}

/*
 * Child: every kernel log record from sequence number "from" on, to the PC.
 * Unlike init.c's pump it waits when nobody reads, so nothing is lost while
 * the link is down: the log stays in the kernel's buffer (log_buf_len).
 */
static void pump(unsigned long from)
{
	char buf[1200];
	int in = open("/dev/kmsg", O_RDONLY), tty = -1;

	if (in < 0)
		exit(1);
	for (;;) {
		int n = read(in, buf, sizeof(buf)), off = 0;
		char *c;

		if (n <= 0)
			continue;
		c = memchr(buf, ',', n);
		if (c && strtoul(c + 1, NULL, 10) < from)
			continue;
		while (off < n) {
			int w = -1;

			if (tty < 0)
				tty = tty_open();
			if (tty >= 0)
				w = write(tty, buf + off, n - off);
			if (w > 0) {
				off += w;
				continue;
			}
			if (tty >= 0 && w < 0 && errno != EAGAIN) {
				close(tty);
				tty = -1;
				off = 0;
			}
			usleep(50000);
		}
	}
}

static int pump_pid = -1;

static void pump_start(unsigned long from)
{
	int st;

	if (pump_pid > 0) {
		kill(pump_pid, SIGKILL);
		waitpid(pump_pid, &st, 0);
	}
	pump_pid = fork();
	if (pump_pid == 0)
		pump(from);
}

/* Sequence number of the newest kernel log record */
static unsigned long last_seq(void)
{
	char buf[1200], *c;
	unsigned long s = 0;
	int fd = open("/dev/kmsg", O_RDONLY | O_NONBLOCK), n;

	while (fd >= 0 && ((n = read(fd, buf, sizeof(buf) - 1)) > 0 || (n < 0 && errno == EPIPE))) {
		if (n < 0)
			continue;
		buf[n] = 0;
		c = strchr(buf, ',');
		if (c)
			s = strtoul(c + 1, NULL, 10);
	}
	if (fd >= 0)
		close(fd);
	return s;
}

/* ---- facts ---- */

static int secret(const char *s)
{
	static const char *const w[] = { "serial", "mac", "cid=", "uid", "imei", "barcode", NULL };

	return has_any(s, w);
}

static void chosen_line(const char *p, const char *name)
{
	char b[200], l[320];
	int fd, n, text = 1, k;

	if (!strncmp(name, "linux,", 6) || !strcmp(name, "bootargs") || strstr(name, "seed") ||
	    !strcmp(name, "name") || !strcmp(name, "phandle"))
		return;
	if (secret(name)) {
		snprintf(l, sizeof(l), "hx6: chosen %s: (not shown)", name);
		rep(l);
		return;
	}
	fd = open(p, O_RDONLY);
	if (fd < 0)
		return;
	n = read(fd, b, sizeof(b) - 1);
	close(fd);
	if (n < 0)
		return;
	b[n] = 0;
	for (int i = 0; i < n - 1; i++)
		if (b[i] < 32 || b[i] > 126)
			text = 0;
	if (n && b[n - 1])
		text = 0;
	k = snprintf(l, sizeof(l), "hx6: chosen %s: ", name);
	if (text && n > 1) {
		snprintf(l + k, sizeof(l) - k, "%s", b);
	} else {
		for (int i = 0; i < n && i < 32; i++)
			k += snprintf(l + k, sizeof(l) - k, "%s%02x", i % 4 ? "" : " ",
				      (unsigned char)b[i]);
	}
	rep(l);
}

static void cmdline_facts(void)
{
	static char b[4096];
	char l[200];
	int n = read_cmdline(b, sizeof(b)), i = 0;

	while (i < n) {
		int s = i;

		while (i < n && b[i] != ' ' && b[i] != '\n')
			i++;
		b[i++] = 0;
		if (!b[s])
			continue;
		if (secret(b + s)) {
			char *eq = strchr(b + s, '=');

			if (eq)
				*eq = 0;
			snprintf(l, sizeof(l), "hx6: cmdline %s=(not shown)", b + s);
		} else {
			snprintf(l, sizeof(l), "hx6: cmdline %s", b + s);
		}
		rep(l);
	}
}

static void image_line(const char *p, const char *name)
{
	char f[220], a[64], b[64], l[300];

	snprintf(f, sizeof(f), "%s/name", p);
	if (access(f, F_OK))
		return;
	value(f, a, sizeof(a));
	snprintf(f, sizeof(f), "%s/variant", p);
	value(f, b, sizeof(b));
	snprintf(l, sizeof(l), "hx6: firmware %s: %s %s", name, a, b);
	rep(l);
}

static void bound(const char *bus)
{
	char p[64], l[200], drv[220];
	struct dirent ent, *res;
	DIR *d;

	snprintf(p, sizeof(p), "/sys/bus/%s/devices", bus);
	d = opendir(p);
	while (d && readdir_r(d, &ent, &res) == 0 && res) {
		char f[360], *s;
		int n;

		if (ent.d_name[0] == '.')
			continue;
		snprintf(f, sizeof(f), "%s/%s/driver", p, ent.d_name);
		n = readlink(f, drv, sizeof(drv) - 1);
		drv[n > 0 ? n : 0] = 0;
		s = strrchr(drv, '/');
		snprintf(f, sizeof(f), "%s/%s/name", p, ent.d_name);
		value(f, l, 60);
		snprintf(f, sizeof(f), "hx6: %s %s %s driver %s", bus, ent.d_name, l,
			 s ? s + 1 : "(none)");
		rep(f);
	}
	if (d)
		closedir(d);
}

/* The battery id resistor: 100 kohm pull-up to the ADC's 1.875 V reference. */
static void battery_id(void)
{
	char p[96];
	long uv = -1;

	for (int i = 0; i < 6 && uv < 0; i++) {
		snprintf(p, sizeof(p), "/sys/bus/iio/devices/iio:device%d/in_temp_bat_id_input", i);
		uv = num(p, -1);
	}
	if (uv < 0)
		hx("battery id: no ADC channel");
	else if (uv >= 1870000)
		hx("battery id: %ld uV, open circuit", uv);
	else
		hx("battery id: %ld uV, about %ld ohm", uv,
		   (long)(100000LL * uv / (1875000 - uv)));
}

static int insmod(const char *path, const char *args)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC), r;

	if (fd < 0)
		return -errno;
	r = syscall(__NR_finit_module, fd, args, 0);
	if (r < 0)
		r = -errno;
	close(fd);
	return r;
}

static const char *facts(void)
{
	static const char *const w[] = { "himax", "Himax", "hx83112a", "focaltech", "ft8719", "FT8719",
		"doha-variant", "panel", "fpc", "mmi", "battery id", "pm6125", "pmi632", "rtc-pm8xxx",
		"rtc", "aw8695", "sx933x", "initcall blacklisted", "nxp-nci", NULL };
	struct scan sc = { .label = "hx6: log: ", .max_level = 3, .any = w, .max = 90 };
	int r;

	ui("READING", "FACTS", "NOTHING", "TO DO");
	budget = 60000;
	rep_file("hx6: version: ", "/proc/version", 1, NULL);
	rep_file("hx6: model: ", "/proc/device-tree/model", 1, NULL);
	cmdline_facts();
	each_entry("/proc/device-tree/chosen", "", 80, chosen_line);
	each_entry("/sys/devices/soc0", "", 24, soc0_line);
	each_entry("/sys/kernel/debug/qcom_socinfo", "", 40, image_line);
	rep_dir("hx6: block devices:", "/sys/class/block");
	bound("i2c");
	bound("spi");
	rep_file("hx6: input: ", "/proc/bus/input/devices", 40, input_keep);
	each_entry("/sys/class/backlight", "", 2, backlight_line);
	each_entry("/sys/class/thermal", "thermal_zone", 24, thermal_line);

	/* report only: allow_control=0 means that it never writes a register */
	r = insmod(CHG_MODULE, "allow_control=0 charge_on_boot=0 wall_charge=0");
	hx("charger driver, report only: %d", r);
	sleep(3);
	battery_id();
	chg_iio();
	chg_psy("facts");
	kmsg_scan(&sc);
	return "ok";
}

/* ---- panel ---- */

static int backlight(char *path, int len)
{
	struct dirent ent, *res;
	DIR *d = opendir("/sys/class/backlight");
	int ok = 0;

	while (d && !ok && readdir_r(d, &ent, &res) == 0 && res) {
		if (ent.d_name[0] == '.')
			continue;
		snprintf(path, len, "/sys/class/backlight/%s", ent.d_name);
		ok = 1;
	}
	if (d)
		closedir(d);
	return ok;
}

static const char *bright(void)
{
	static const int pct[] = { 5, 25, 60, 100, 5 };
	char dir[120], p[160], v[24];
	long max, old;
	int bad = 0;

	if (!backlight(dir, sizeof(dir)))
		return "FAIL no backlight";
	snprintf(p, sizeof(p), "%s/max_brightness", dir);
	max = num(p, 0);
	snprintf(p, sizeof(p), "%s/brightness", dir);
	old = num(p, max / 2);
	for (int i = 0; i < 5; i++) {
		snprintf(v, sizeof(v), "%ld", max * pct[i] / 100);
		if (!wr(p, v))
			bad++;
		hx("brightness %d%% = %s of %ld, write %s", pct[i], v, max, bad ? "FAILED" : "ok");
		snprintf(v, sizeof(v), "%d %%", pct[i]);
		ui("BRIGHTNESS", v, NULL, NULL);
		sleep(3);
	}
	snprintf(v, sizeof(v), "%ld", old ? old : max / 2);
	wr(p, v);
	return bad ? "FAIL a write failed" : "ok";
}

static const char *blank(void)
{
	int bad = 0;

	ui("SCREEN OFF", "AND ON", "3 TIMES", NULL);
	sleep(2);
	lcdb_state("before");
	for (int i = 1; i <= 3; i++) {
		char t[16];

		bad += !fb_blank("4");	/* FB_BLANK_POWERDOWN */
		sleep(3);
		lcdb_state("off");
		bad += !fb_blank("0");
		snprintf(t, sizeof(t), "ON: %d", i);
		ui(t, NULL, NULL, NULL);
		sleep(3);
		lcdb_state("on");
	}
	return bad ? "FAIL a write failed" : "ok";
}

/* ---- touch ---- */

#define SLOTS 10

struct touch {
	int down, max, ids;	/* contacts seen, most at once, different ids */
	int minx, maxx, miny, maxy;
	int outside;		/* positions outside the panel */
};

static int touch_open(void)
{
	char p[64], name[96];

	for (int i = 0; i < 24; i++) {
		snprintf(p, sizeof(p), "/sys/class/input/event%d/device/name", i);
		if (!strstr(value(p, name, sizeof(name)), HX_TS_NAME))
			continue;
		snprintf(p, sizeof(p), "/dev/input/event%d", i);
		hx("touch: %s is \"%s\"", p, name);
		return open(p, O_RDONLY | O_NONBLOCK);
	}
	return -1;
}

/* What the kernel holds for each slot now: it only reports changes. */
static void slots_now(int fd, int code, int *out)
{
	int b[1 + SLOTS] = { code };

	if (ioctl(fd, _IOC(_IOC_READ, 'E', 0x0a, sizeof(b)), b) < 0)	/* EVIOCGMTSLOTS */
		return;
	for (int i = 0; i < SLOTS; i++)
		out[i] = b[1 + i];
}

static void spot(int slot, int x, int y, int on)
{
	char b[64];
	int c = 1 + x * cols / 1080, r = 1 + y * rows / 2280;

	if (c > cols - 4)
		c = cols - 4;
	if (r > rows - 2)
		r = rows - 2;
	for (int i = 0; i < 2; i++) {
		if (on)
			snprintf(b, sizeof(b), "\033[%d;%dH\033[30;%dm %d  \033[0m",
				 r + i, c, 41 + slot % 6, slot);
		else
			snprintf(b, sizeof(b), "\033[%d;%dH    ", r + i, c);
		vtw(b);
	}
}

/*
 * Reads the touchscreen for up to ms milliseconds. Ends early once "want"
 * fingers have been down together and all are up again. Draws a block at
 * each finger, and the count in the first line.
 */
static void touch_run(struct touch *t, int ms, int want)
{
	int id[SLOTS], x[SLOTS], y[SLOTS], dx[SLOTS], dy[SLOTS], drawn[SLOTS];
	int fd = touch_open(), slot = 0, lines = 0, shown = -1;
	long end = clock_ms(CLOCK_MONOTONIC) + ms, up_since = 0;
	struct ev e[32];

	memset(t, 0, sizeof(*t));
	t->minx = t->miny = 99999;
	t->maxx = t->maxy = -1;
	for (int i = 0; i < SLOTS; i++) {
		id[i] = -1;
		x[i] = y[i] = -1;
		drawn[i] = 0;
	}
	if (fd < 0) {
		hx("touch: no touchscreen input device");
		return;
	}
	{
		int info[6] = { 0 };	/* struct input_absinfo, the value first */

		slots_now(fd, ABS_MT_TRACKING_ID, id);
		slots_now(fd, ABS_MT_POSITION_X, x);
		slots_now(fd, ABS_MT_POSITION_Y, y);
		if (ioctl(fd, _IOC(_IOC_READ, 'E', 0x40 + ABS_MT_SLOT, sizeof(info)), info) >= 0)
			slot = info[0];
	}
	for (;;) {
		struct pollfd pf = { .fd = fd, .events = POLLIN };
		long now = clock_ms(CLOCK_MONOTONIC);
		int n, cnt = 0;

		if (now >= end)
			break;
		if (up_since && now - up_since > 1500)
			break;
		poll(&pf, 1, 200);
		n = read(fd, e, sizeof(e)) / (int)sizeof(e[0]);
		for (int k = 0; k < n; k++) {
			if (e[k].type == EV_ABS && e[k].code == ABS_MT_SLOT) {
				slot = e[k].value;
			} else if (slot < 0 || slot >= SLOTS) {
				continue;
			} else if (e[k].type == EV_ABS && e[k].code == ABS_MT_TRACKING_ID) {
				if (e[k].value >= 0 && id[slot] < 0)
					t->down++;
				if (lines++ < 60)
					hx("touch: slot %d id %d %s", slot,
					   e[k].value >= 0 ? e[k].value : id[slot],
					   e[k].value >= 0 ? "down" : "up");
				id[slot] = e[k].value;
			} else if (e[k].type == EV_ABS && e[k].code == ABS_MT_POSITION_X) {
				x[slot] = e[k].value;
			} else if (e[k].type == EV_ABS && e[k].code == ABS_MT_POSITION_Y) {
				y[slot] = e[k].value;
			} else if (e[k].type != EV_SYN || e[k].code != SYN_REPORT) {
				continue;
			} else {
				int c = 0;

				for (int i = 0; i < SLOTS; i++) {
					if (id[i] < 0)
						continue;
					c++;
					if (x[i] < 0 || x[i] > 1079 || y[i] < 0 || y[i] > 2279)
						t->outside++;
					if (x[i] < t->minx)
						t->minx = x[i];
					if (x[i] > t->maxx)
						t->maxx = x[i];
					if (y[i] < t->miny)
						t->miny = y[i];
					if (y[i] > t->maxy)
						t->maxy = y[i];
				}
				if (c > t->max) {
					char l[200];
					int o = snprintf(l, sizeof(l), "touch: %d at once:", c);

					t->max = c;
					for (int i = 0; i < SLOTS; i++)
						if (id[i] >= 0)
							o += snprintf(l + o, sizeof(l) - o,
								      " s%d/id%d(%d,%d)", i, id[i],
								      x[i], y[i]);
					hx("%s", l);
				}
			}
		}
		/* the drawing: once per wake-up, not per report */
		for (int i = 0; i < SLOTS; i++) {
			if (drawn[i] && (id[i] < 0 || x[i] != dx[i] || y[i] != dy[i])) {
				spot(i, dx[i], dy[i], 0);
				drawn[i] = 0;
			}
			if (id[i] >= 0) {
				cnt++;
				if (!drawn[i] && x[i] >= 0 && y[i] >= 0) {
					spot(i, x[i], y[i], 1);
					dx[i] = x[i];
					dy[i] = y[i];
					drawn[i] = 1;
				}
			}
		}
		if (cnt != shown) {
			char l[16];

			shown = cnt;
			snprintf(l, sizeof(l), "FINGERS: %d", cnt);
			big_line(4, l);
		}
		if (cnt == 0 && t->max >= want) {
			if (!up_since)
				up_since = clock_ms(CLOCK_MONOTONIC);
		} else {
			up_since = 0;
		}
	}
	close(fd);
	hx("touch: %d contacts, at most %d at once, x %d-%d, y %d-%d, %d outside the panel",
	   t->down, t->max, t->maxx < 0 ? -1 : t->minx, t->maxx,
	   t->maxy < 0 ? -1 : t->miny, t->maxy, t->outside);
}

static const char *touch(int secs)
{
	static char res[64];
	struct touch t;

	if (secs < 5 || secs > 120)
		secs = 45;
	ui("FINGERS: 0", "PUT DOWN", "1 2 3 4 5", "THEN LIFT");
	touch_run(&t, secs * 1000, 5);
	snprintf(res, sizeof(res), "%s max=%d contacts=%d outside=%d",
		 t.max >= 5 && !t.outside ? "ok" : "FAIL", t.max, t.down, t.outside);
	return res;
}

/* ---- camera sensor ids ---- */

static const char *camera(void)
{
	/* the order of mainline/camera/modules.txt, without CAMSS and the lens */
	static const char *const m[] = { "v4l2-cci", "i2c-qcom-cci", "s5k2x5", "s5kgm1",
		"motorola-doha-camera", NULL };
	static const char *const w[] = { "s5k2x5", "s5kgm1", "cci", "doha_camera", "doha-camera", NULL };
	struct scan sc = { .label = "hx6: camera log: ", .max_level = -1, .any = w, .max = 30 };
	unsigned long from = last_seq();
	int bad = 0;

	ui("CAMERA IDS", "NOTHING", "TO DO", NULL);
	for (int i = 0; m[i]; i++) {
		char p[96];
		int r;

		snprintf(p, sizeof(p), "/lib/modules/%s.ko", m[i]);
		r = insmod(p, !strcmp(m[i], "motorola-doha-camera") ? "rear=1" : "");
		hx("camera: %s: %d", m[i], r);
		if (r) {
			bad = 1;
			break;
		}
	}
	sleep(3);
	budget = 16384;
	sc.min_seq = from;
	kmsg_scan(&sc);
	return bad ? "FAIL a module did not load" : "ok";
}

/* ---- sound ---- */

/* Level per 100 ms and the 1 kHz share of one channel of a WAV file. */
static void wav_level(const char *path, const char *name, int ch, int chans)
{
	static int16_t buf[48000 * 2 * 4];
	const double coeff = 1.98288972274762;	/* 2 cos(2 pi 1000 / 48000) */
	char l[LINE_MAX_LEN + 1];
	int fd = open(path, O_RDONLY), n = -1, len, f = 0, peak = 0, best = 0;
	unsigned long long blk = 0, tot = 0;
	double s1 = 0, s2 = 0;

	if (fd >= 0) {
		int r;

		n = 0;
		while (n < (int)sizeof(buf) && (r = read(fd, (char *)buf + n, sizeof(buf) - n)) > 0)
			n += r;
		close(fd);
	}
	if (n < 44 + 9600 * 2 * chans) {
		hx("sound: %s: no recording (%d bytes)", name, n);
		return;
	}
	n = (n - 44) / (2 * chans);
	len = snprintf(l, sizeof(l), "hx6: sound: %s rms/1kHz%% per 100 ms:", name);
	for (int i = 0; i < n; i++) {
		int v = buf[22 + i * chans + ch];
		double s0 = v + coeff * s1 - s2;

		s2 = s1;
		s1 = s0;
		blk += (long long)v * v;
		if (v > peak || -v > peak)
			peak = v < 0 ? -v : v;
		if (++f == 4800) {
			double x2 = s1 * s1 + s2 * s2 - coeff * s1 * s2;
			int rms = isqrt(blk / 4800);
			int pct = blk ? (int)(200.0 * x2 / (4800.0 * (double)blk)) : 0;

			if (len < (int)sizeof(l) - 14)
				len += snprintf(l + len, sizeof(l) - len, " %d/%d", rms, pct);
			if (pct > best)
				best = pct;
			tot += blk;
			blk = 0;
			f = 0;
			s1 = s2 = 0;
		}
	}
	budget = 8192;
	rep(l);
	hx("sound: %s: rms %lu, peak %d, best 1 kHz share of a 100 ms block %d%%",
	   name, isqrt(tot / n), peak, best);
}

static int record_and_play(const char *wav, const char *dev, const char *chans)
{
	char *play[] = { "/bin/tinyplay", QUIET_TONE, "-D", "0", "-d", "0", NULL };
	char *cap[] = { "/bin/tinycap", (char *)wav, "-D", "0", "-d", (char *)dev,
			"-c", (char *)chans, "-r", "48000", "-b", "16", "-t", "3",
			"-p", "960", "-n", "4", NULL };	/* q6asm: periods of 480n frames */
	int c, p, st = -1;

	c = spawn("hx6: tinycap: ", cap, 6, 0);
	sleep(1);		/* a second of room noise first */
	p = spawn("hx6: tinyplay: ", play, 6, 0);
	usleep(700000);
	amp_regs("playing");
	if (p > 0)
		waitpid(p, &st, 0);
	if (c > 0)
		waitpid(c, &p, 0);
	amp_regs("after");
	return st;
}

static const char *sound(void)
{
	static const char *const w[] = { "cs35l41", "cs48l32", "wcd937", "q6a", "asoc", "ASoC",
		"soundwire", "remoteproc", "qcom_q6v5", "apr", NULL };
	struct scan sc = { .label = "hx6: sound log: ", .max_level = 4, .any = w, .max = 40 };
	unsigned long from = last_seq();
	struct dirent ent, *res;
	char p[300], q[300], v[48];
	DIR *d;
	int i, st, codec, ok = 0;

	ui("SOUND", "2 SHORT", "SOFT BEEPS", "BE QUIET");
	budget = 32768;
	spawn_timeout = 20;	/* no helper may hang the session */
	/*
	 * The DSP's firmware was kept aside, so that it starts only here.
	 * Moving a file out changes the directory that is being read, and the
	 * listing then skips others (first rehearsal: adsp.b02 stayed behind).
	 * So read it again until a pass finds nothing to move.
	 */
	for (st = 1, i = 0; st && i < 64; i++) {
		st = 0;
		d = opendir(DSP_PARK);
		if (!d)
			return "FAIL no DSP firmware in this image";
		while (readdir_r(d, &ent, &res) == 0 && res) {
			if (ent.d_name[0] == '.')
				continue;
			snprintf(p, sizeof(p), DSP_PARK "/%s", ent.d_name);
			snprintf(q, sizeof(q), DSP_DIR "/%s", ent.d_name);
			if (syscall(__NR_renameat2, AT_FDCWD, p, AT_FDCWD, q, 0))
				hx("sound: rename of %s failed, errno %d", ent.d_name, errno);
			else
				st++;
		}
		closedir(d);
	}
	for (i = 0; i < 8; i++) {
		snprintf(p, sizeof(p), "/sys/class/remoteproc/remoteproc%d/name", i);
		if (strcmp(value(p, v, sizeof(v)), "adsp"))
			continue;
		snprintf(p, sizeof(p), "/sys/class/remoteproc/remoteproc%d/state", i);
		if (strcmp(value(p, v, sizeof(v)), "running")) {
			st = wr(p, "start");
			hx("sound: DSP start %s, now %s", st ? "ok" : "FAILED",
			   value(p, v, sizeof(v)));
		}
		break;
	}
	for (i = 0; i < AUDIO_CARD_WAIT && access("/dev/snd/pcmC0D0p", F_OK); i++) {
		sleep(1);
		/*
		 * The codec asks the DSP for its clocks right after the DSP's
		 * services appear. Less than about 50 ms after the DSP start
		 * the DSP refuses (error 0x16), and the driver core doesn't
		 * try that probe again by itself. The driver has no "bind" file
		 * (suppress_bind_attrs), so ask the bus. That write succeeds
		 * even if the probe fails: look for the driver afterwards.
		 */
		if (access(VA_CODEC "/driver", F_OK) && (i < 3 || i % 5 == 4)) {
			st = wr("/sys/bus/platform/drivers_probe", "a4a0000.codec");
			codec = !access(VA_CODEC "/driver", F_OK);
			hx("sound: codec probe again, %d s after the DSP start: %s",
			   i + 1, !st ? "NOT ASKED (write failed)" :
			   codec ? "ok, the first one was too early" : "refused again");
		}
	}
	codec = !access(VA_CODEC "/driver", F_OK);
	hx("sound: waited %d s for the card, codec driver %s", i,
	   codec ? "bound" : "NOT bound");
	if (access("/dev/snd/pcmC0D0p", F_OK)) {
		sc.min_seq = from;
		kmsg_scan(&sc);
		return codec ? "FAIL no sound card, but the codec has its clocks" :
			       "FAIL no sound card, the DSP gives the codec no clocks";
	}
	rep_file("hx6: sound: pcm: ", "/proc/asound/pcm", 10, NULL);
	mkdir("/tmp", 0755);
	amp_regs("idle");
	tinymix("SPK Digital PCM Volume", "817");	/* 0 dB; the tone is at -30 dBFS */
	tinymix("SPK Analog PCM Volume", "10");		/* 10.5 dB, as in #155 */
	tinymix("ASP2TX1 Input 1", "ASP1RX1");
	tinymix("ASP2TX2 Input 1", "ASP1RX2");
	tinymix("SPK PCM Source", "ASP");
	tinymix("PRI_MI2S_RX Audio Mixer MultiMedia1", "1");

	/* beep 1: the amplifier's own current and voltage, recorded */
	tinymix("SPK ASP TX1 Source", "IMON");
	tinymix("SPK ASP TX2 Source", "VMON");
	tinymix("ASP1TX1 Input 1", "ASP2RX1");
	tinymix("ASP1TX2 Input 1", "ASP2RX2");
	tinymix("MultiMedia2 Mixer PRI_MI2S_TX", "1");
	st = record_and_play(IMON_WAV, "1", "2");
	hx("sound: beep 1, tinyplay status %d", st);
	ok += st == 0;
	wav_level(IMON_WAV, "speaker current", 0, 2);
	wav_level(IMON_WAV, "speaker voltage", 1, 2);
	tinymix("MultiMedia2 Mixer PRI_MI2S_TX", "0");

	/* beep 2: the main microphone, as mic-test.sh setup 1 */
	tinymix("MultiMedia3 Mixer TX_CODEC_DMA_TX_3", "1");
	tinymix("TX DEC0 MUX", "SWR_MIC");
	tinymix("TX_AIF1_CAP Mixer DEC0", "1");
	tinymix("TX SMIC MUX0", "SWR_MIC0");
	tinymix("ADC1 Switch", "1");
	tinymix("ADC1_MIXER Switch", "1");
	tinymix("ADC1 Volume", "8");
	st = record_and_play(MIC_WAV, "2", "1");
	hx("sound: beep 2, tinyplay status %d", st);
	ok += st == 0;
	wav_level(MIC_WAV, "microphone", 0, 1);
	tinymix("MultiMedia3 Mixer TX_CODEC_DMA_TX_3", "0");
	tinymix("PRI_MI2S_RX Audio Mixer MultiMedia1", "0");
	sc.min_seq = from;
	kmsg_scan(&sc);
	return ok == 2 ? "ok" : "FAIL a beep did not play";
}

/* ---- suspend ---- */

static void usb_link(const char *udc, int on)
{
	char p[128];

	snprintf(p, sizeof(p), "/sys/class/udc/%s/soft_connect", udc);
	if (!udc[0] || !wr(p, on ? "connect" : "disconnect"))
		hx("usb: %s failed", on ? "connect" : "disconnect");
}

/* Wakeup sources that keep the phone awake now */
static void awake_line(const char *p, const char *name)
{
	char f[200], n[64];

	snprintf(f, sizeof(f), "%s/active_time_ms", p);
	if (num(f, 0) <= 0)
		return;
	snprintf(f, sizeof(f), "%s/name", p);
	value(f, n, sizeof(n));
	hx("suspend: %s (%s) keeps the phone awake", n, name);
}

static void irq_name(char *out, int len)
{
	char v[24], key[24], *l, *nl;
	int k;

	value("/sys/power/pm_wakeup_irq", v, sizeof(v));
	snprintf(out, len, "irq %s", v);
	if (v[0] < '0' || v[0] > '9')
		return;
	k = snprintf(key, sizeof(key), "%s:", v);
	if (slurp("/proc/interrupts") <= 0)
		return;
	for (l = big; l; l = nl ? nl + 1 : NULL) {
		nl = strchr(l, '\n');
		while (*l == ' ')
			l++;
		if (strncmp(l, key, k))
			continue;
		if (nl)
			*nl = 0;
		l = strrchr(l, ' ');
		if (l)
			snprintf(out, len, "irq %s%s", v, l);
		return;
	}
}

/*
 * One sleep. The child does what Android's suspend service does: read
 * wakeup_count (waits until nothing keeps the phone awake), then write it
 * back, so that a wake-up in between stops the suspend instead of getting
 * lost. The alarm is set between the two, never before the wait.
 */
static int one_sleep(int secs, long *asleep_ms, long *rtc_s)
{
	long r0 = num(RTC "/since_epoch", 0);
	long gap0 = clock_ms(CLOCK_BOOTTIME) - clock_ms(CLOCK_MONOTONIC);
	long t0 = clock_ms(CLOCK_MONOTONIC);
	int pid, st = -1, r = 0;

	pid = fork();
	if (pid == 0) {
		for (int i = 0; i < 5; i++) {
			char v[24];

			value("/sys/power/wakeup_count", v, sizeof(v));
			if (!arm(secs))
				exit(3);
			if (!wr("/sys/power/wakeup_count", v))
				continue;
			exit(wr("/sys/power/state", "mem") ? 0 : 1);
		}
		exit(2);
	}
	while (pid > 0 && (r = waitpid(pid, &st, WNOHANG)) == 0) {
		/* awake time only: this clock stops during the sleep */
		if (clock_ms(CLOCK_MONOTONIC) - t0 > 45000) {
			hx("suspend: still awake after 45 s, giving up this round");
			each_entry("/sys/class/wakeup", "wakeup", 200, awake_line);
			kill(pid, SIGKILL);
			waitpid(pid, &st, 0);
			st = -1;
			break;
		}
		usleep(100000);
	}
	*rtc_s = num(RTC "/since_epoch", 0) - r0;
	arm(DEADLINE_MAX);
	*asleep_ms = clock_ms(CLOCK_BOOTTIME) - clock_ms(CLOCK_MONOTONIC) - gap0;
	return st;
}

static const char *suspend(const char *udc, int rounds)
{
	static char res[96];
	const int secs = 10;
	unsigned long from = last_seq();
	int slept = 0, touched = 0, done = 0, unblank_bad = 0;
	char v[64], l[16];

	if (rounds < 1 || rounds > 6)
		rounds = 3;
	hx("suspend: mem_sleep %s, rtc %s", value("/sys/power/mem_sleep", v, sizeof(v)),
	   value(RTC "/name", l, sizeof(l)));
	/* 45 s awake, 10 s asleep, 20 s for the touch check, and some room */
	if (deadline - boot_s() < 90L * rounds + 30)
		return "FAIL too close to the automatic restart, nothing tried";
	if (!rtc_proof())
		return "FAIL the RTC alarm does not work, nothing tried";
	for (int i = 1; i <= rounds; i++) {
		long s0 = num("/sys/power/suspend_stats/success", -1), s1, ms, rs;
		struct touch t;
		char irq[80];
		int st;

		snprintf(l, sizeof(l), "SLEEP %d/%d", i, rounds);
		ui(l, "HANDS OFF", "DARK FOR", "20 SECONDS");
		sleep(4);
		hx("suspend: round %d: screen off, USB off", i);
		unblank_bad += !fb_blank("4");
		usb_link(udc, 0);
		sleep(6);	/* the cable keeps the phone awake for 5 s more (0290) */
		st = one_sleep(secs, &ms, &rs);
		s1 = num("/sys/power/suspend_stats/success", -1);
		done++;
		irq_name(irq, sizeof(irq));
		/* ms is 0 when the CPUs never stopped the clock (no deep idle) */
		hx("suspend: round %d: %s, %ld s on the RTC, clock stopped for %ld ms, status %d, success %ld to %ld, woken by %s",
		   i, st == 0 && s1 > s0 ? "slept" : "did NOT sleep", rs, ms, st, s0, s1, irq);
		if (st || s1 <= s0)
			rep_file("hx6: suspend: last failed device: ",
				 "/sys/power/suspend_stats/last_failed_dev", 2, NULL);
		else
			slept++;
		unblank_bad += !fb_blank("0");
		ui("FINGERS: 0", "AWAKE", "TOUCH THE", "SCREEN NOW");
		touch_run(&t, 15000, 1);
		touched += t.down > 0 && !t.outside;
		hx("suspend: round %d: touch after the wake-up: %s", i, t.down ? "yes" : "NO");
	}
	ui("SLEEP TEST", "DONE", NULL, NULL);
	usb_link(udc, 1);
	sleep(3);
	pump_start(from);	/* again from the start of this step */
	snprintf(res, sizeof(res), "%s rounds=%d slept=%d touched=%d screen_errors=%d",
		 slept == rounds && touched == rounds && !unblank_bad ? "ok" : "FAIL",
		 done, slept, touched, unblank_bad);
	return res;
}

/* ---- commands ---- */

static void run(int id, char *cmd, const char *udc)
{
	char *arg = strchr(cmd, ' ');
	const char *r = "";
	int n = 0;

	if (arg) {
		*arg++ = 0;
		n = atoi(arg);
	}
	hx("ack %d %s", id, cmd);
	if (!strcmp(cmd, "facts"))
		r = facts();
	else if (!strcmp(cmd, "bright"))
		r = bright();
	else if (!strcmp(cmd, "blank"))
		r = blank();
	else if (!strcmp(cmd, "touch"))
		r = touch(n);
	else if (!strcmp(cmd, "camera"))
		r = camera();
	else if (!strcmp(cmd, "audio"))
		r = sound();
	else if (!strcmp(cmd, "suspend"))
		r = suspend(udc, n);
	else if (!strcmp(cmd, "bye"))
		go_home("bye");
	else
		r = "FAIL unknown step";
	hx("done %d %s %s", id, cmd, r);
	ui("READY", "WAIT FOR", "THE NEXT", "STEP");
}

static void commands(const char *udc)
{
	static char line[160];
	int fd = -1, n = 0, last = 0;
	long since = boot_s();

	for (;;) {
		struct pollfd pf;
		char c;
		int r;

		if (!access(HX_LINKED, F_OK) && boot_s() - since > IDLE_MAX)
			go_home("no new command for 10 minutes");
		if (fd < 0)
			fd = tty_open();
		if (fd < 0) {
			usleep(300000);
			continue;
		}
		pf.fd = fd;
		pf.events = POLLIN;
		pf.revents = 0;
		if (poll(&pf, 1, 1000) <= 0)
			continue;
		r = read(fd, &c, 1);
		if (r <= 0) {
			if (r < 0 && errno == EAGAIN)
				continue;
			close(fd);	/* the link went down */
			fd = -1;
			n = 0;
			usleep(300000);
			continue;
		}
		if (c != '\n' && c != '\r') {
			if (n < (int)sizeof(line) - 1)
				line[n++] = c;
			continue;
		}
		line[n] = 0;
		n = 0;
		if (!strncmp(line, HX_TOKEN, strlen(HX_TOKEN))) {
			char *p = line + strlen(HX_TOKEN), *cmd = strchr(p, ' ');
			int id = atoi(p);

			if (!cmd || id <= 0)
				continue;
			if (id <= last) {	/* sent again: it was done already */
				hx("dup %d", id);
				continue;
			}
			last = id;
			close(open(HX_LINKED, O_CREAT | O_WRONLY, 0600));
			run(id, cmd + 1, udc);
			since = boot_s();
		}
	}
}

int main(void)
{
	char udc[64] = "", b[4096], *p;
	int fd;

	mount("devtmpfs", "/dev", "devtmpfs", 0, "");
	fd = open("/dev/console", O_RDWR);
	if (fd < 0)
		fd = open("/dev/tty1", O_RDWR | O_NOCTTY);
	if (fd >= 0) {
		dup2(fd, 0);
		dup2(fd, 1);
		dup2(fd, 2);
	}
	mount("proc", "/proc", "proc", 0, "");
	mount("sysfs", "/sys", "sysfs", 0, "");
	mount("configfs", "/config", "configfs", 0, "");
	mount("debugfs", "/sys/kernel/debug", "debugfs", 0, "");
	kmsg_w = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);

	read_cmdline(b, sizeof(b));
	p = strstr(b, "doha.himax6=");
	if (p)
		deadline = atol(p + 12);
	if (deadline < DEADLINE_MIN || deadline > DEADLINE_MAX)
		deadline = DEADLINE_DEF;
	hx("session init, restarts by itself %ld s after the boot", deadline);
	arm(DEADLINE_MAX);
	ui_open();
	if (fork() == 0)
		guard();

	for (int i = 0; i < 50 && !udc[0]; i++) {
		first_udc(udc, sizeof(udc));
		if (!udc[0])
			usleep(100000);
	}
	gadget(udc, "Moto G8 Plus mainline session", "doha-himax6");
	pump_start(0);
	ui("TEST IMAGE", "RUNNING", "WAIT FOR", "STEP 1");
	hx("ready");
	commands(udc);
	return 0;
}
