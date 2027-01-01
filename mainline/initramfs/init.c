// SPDX-License-Identifier: GPL-2.0
/*
 * Tiny /init for doha's mainline boots (Forgejo #87).
 * Built against the kernel's nolibc (see mainline/build.sh).
 *
 * 1. Mounts devtmpfs, proc, sysfs, configfs, debugfs; prints what probed.
 * 2. Sets up a USB ACM gadget (host sees /dev/ttyACM*) and copies the
 *    kernel log to it.
 * 3. Boot 5: after SETTLE_SECONDS, writes a bounded report to the kernel
 *    log (/dev/kmsg), so it lands in ramoops' console record and can be
 *    read on LineageOS after the reboot (docs/mainline/BOOT5.md). Then
 *    opens the GPU render node once (loads the SQE microcode and the zap
 *    shader) and writes a short second report. With doha.blanktest,
 *    first blanks and unblanks the panel three times and logs the
 *    PMI632 LCDB registers (#154, docs/mainline/LCDB.md).
 * 3b. Speaker test: sets the mixer, plays a quiet test tone through the
 *    CS35L41 speaker amp with tinyplay and reports DAPM and amp state
 *    (#155, docs/mainline/AUDIO.md). Skipped with doha.noaudio.
 * 4. Starts hexagonrpcd for the ADSP sensors PD and lists the SSC's
 *    sensors with ssc-list before and after (#156, docs/mainline/SENSORS.md).
 * 5. Starts tqftpserv, rmtfs (read-only, on EFS copies in the initramfs)
 *    and the modem, and lists the QRTR services (#150,
 *    docs/mainline/MODEM.md).
 * 6. Waits for wlan0 (ath10k snoc, its firmware on the modem), brings it
 *    up and runs one scan, reporting counts only; never associates (#151,
 *    docs/mainline/WIFI.md).
 * 7. Brings up Bluetooth (hci0) with the BD address from the command line
 *    and reports it (#152, docs/mainline/BLUETOOTH.md).
 * With doha.tatest=1 (#130) it reboots TATEST_SECONDS after report 1
 * and skips steps 3b-7: the kernel's TA load test logs by itself.
 * 8. After HOLD_SECONDS, syncs and reboots (PSCI reset), so the phone
 *    returns to the flashed LineageOS with ramoops intact. Since #176
 *    (qcom-pon built in) the pm8941-pwrkey driver sets the PMIC's PS_HOLD
 *    reset type to hard reset on every reboot; ramoops survived that on
 *    the Android product, not yet checked with this init (reboot=warm on
 *    the command line would make it a warm reset again).
 *
 * Never touches block devices or storage: nothing is mounted but the
 * pseudo filesystems above, and the only files written are in configfs,
 * /dev/kmsg, /dev/ttyGS0, the modem's remoteproc state, and (by
 * tqftpserv) /var/lib/tqftpserv in the initramfs. Never reads /sys/kernel/debug/gpio or the
 * pinctrl debugfs files (reading those rebooted the phone on 4.14, #132).
 * With msm.modeset=0 only (the -fb image), disp_regs() also reads display
 * and SMMU registers and the splash framebuffer through /dev/mem (#149).
 */

#ifndef HOLD_SECONDS
#define HOLD_SECONDS 180
#endif
#ifndef TATEST_SECONDS
#define TATEST_SECONDS 30	/* doha.tatest=1: wait after report 1 (#130) */
#endif
#ifndef SETTLE_SECONDS
#define SETTLE_SECONDS 20	/* after interconnect sync_state (~10 s) */
#endif
#define GPU_WAIT_SECONDS 10
#ifndef REPORT_BUDGET
#define REPORT_BUDGET 32768	/* bytes of report in the kernel log, all sections */
#endif
#define LINE_MAX_LEN 480	/* per report line, without the prefix (ssc-stream hex, #225) */

static void out(const char *s)
{
	write(1, s, strlen(s));
}

static void outnum(long v)
{
	char b[24];
	int i = sizeof(b);

	b[--i] = 0;
	if (v == 0)
		b[--i] = '0';
	while (v > 0 && i > 0) {
		b[--i] = '0' + v % 10;
		v /= 10;
	}
	out(b + i);
}

/* ---- report lines into the kernel log ---- */

static int kmsg_w = -1;
static long budget = REPORT_BUDGET;

/* One record "doha5: <label><text>", text cut at LINE_MAX_LEN or '\n'. */
static void rep2(const char *label, const char *text, int len)
{
	static int dropped;
	char b[LINE_MAX_LEN + 80];
	int n = 0, i;

	if (len < 0)
		len = strlen(text);
	if (budget <= 0) {
		if (!dropped++ && kmsg_w >= 0)
			write(kmsg_w, "<4>doha5: report budget used up, rest dropped\n", 46);
		return;
	}
	memcpy(b, "<6>doha5: ", 10);
	n = 10;
	for (i = 0; label && label[i] && n < 60; i++)
		b[n++] = label[i];
	for (i = 0; i < len && i < LINE_MAX_LEN && text[i] != '\n'; i++) {
		unsigned char c = text[i];

		b[n++] = (c >= 32 && c < 127) ? c : (c == '\t' ? ' ' : (c ? '?' : ' '));
	}
	if (i == LINE_MAX_LEN && i < len && text[i] != '\n') {
		memcpy(b + n, "...", 3);
		n += 3;
	}
	b[n++] = '\n';
	budget -= n;
	if (kmsg_w < 0 || write(kmsg_w, b, n) < 0)
		write(1, b + 3, n - 3);	/* no /dev/kmsg: console only */
}

static void rep(const char *text)
{
	rep2(NULL, text, -1);
}

/* Status line outside the budget (alive/reboot messages). */
static void note(const char *text)
{
	long b = budget;

	budget = LINE_MAX_LEN + 80;
	rep(text);
	budget = b;
}

static void repnum(const char *label, long v)
{
	char b[24];

	snprintf(b, sizeof(b), "%ld", v);
	rep2(label, b, -1);
}

static char big[16384];

/* Read a file into big[]; returns length (0 if missing). */
static int slurp(const char *path)
{
	int fd = open(path, O_RDONLY), n = 0, r;

	if (fd < 0)
		return -1;
	while (n < (int)sizeof(big) - 1 &&
	       (r = read(fd, big + n, sizeof(big) - 1 - n)) > 0)
		n += r;
	close(fd);
	big[n] = 0;
	return n;
}

/* Small file -> one value (first line), "-" if missing. */
static const char *value(const char *path, char *buf, int len)
{
	int fd = open(path, O_RDONLY), n;

	strcpy(buf, "-");
	if (fd < 0)
		return buf;
	n = read(fd, buf, len - 1);
	close(fd);
	if (n <= 0) {
		strcpy(buf, n < 0 ? "(err)" : "");
		return buf;
	}
	buf[n] = 0;
	while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == 0 || buf[n - 1] == ' '))
		buf[--n] = 0;
	for (int i = 0; i < n; i++)
		if (buf[i] == '\n' || buf[i] == 0)
			buf[i] = ' ';
	return buf;
}

typedef int (*line_filter)(const char *line, int len);

/* Report a file line by line (at most maxlines lines kept by filter). */
static void rep_file(const char *label, const char *path, int maxlines, line_filter keep)
{
	int n = slurp(path), shown = 0, skipped = 0, i = 0;
	char l[80];

	if (n < 0) {
		snprintf(l, sizeof(l), "%s(missing %s)", label, path);
		rep(l);
		return;
	}
	while (i < n) {
		int s = i;

		while (i < n && big[i] != '\n')
			i++;
		if (i > s && (!keep || keep(big + s, i - s))) {
			if (shown < maxlines)
				rep2(label, big + s, i - s);
			else
				skipped++;
			shown++;
		}
		i++;
	}
	if (skipped) {
		snprintf(l, sizeof(l), "%s... %d more lines not shown", label, skipped);
		rep(l);
	}
	if (n == sizeof(big) - 1)
		rep2(label, "(file cut at 16 KiB)", -1);
}

/* interconnect_summary: drop nodes and requests with avg = peak = 0 */
static int icc_keep(const char *s, int len)
{
	int e = len, tok = 0, zeros = 0;

	while (e > 0 && tok < 2) {
		int b;

		while (e > 0 && s[e - 1] == ' ')
			e--;
		b = e;
		while (b > 0 && s[b - 1] != ' ')
			b--;
		if (e > b) {
			tok++;
			zeros += (e - b == 1 && s[b] == '0');
		}
		e = b;
	}
	return !(tok == 2 && zeros == 2);
}

/* /proc/meminfo: total and available only */
static int mem_keep(const char *s, int len)
{
	(void)len;
	return !strncmp(s, "MemTotal:", 9) || !strncmp(s, "MemAvailable:", 13);
}

/* /proc/bus/input/devices: name, phys, sysfs path, handlers */
static int input_keep(const char *s, int len)
{
	return len > 2 && s[1] == ':' && (s[0] == 'N' || s[0] == 'P' || s[0] == 'S' || s[0] == 'H');
}

/* One line per directory entry, built by fn(dir, name, line, len). */
static void each_entry(const char *dir, const char *prefix, int max,
		       void (*fn)(const char *path, const char *name))
{
	struct dirent ent, *res;
	DIR *d = opendir(dir);
	int n = 0;
	char p[160];

	if (!d) {
		snprintf(p, sizeof(p), "%s: (missing)", dir);
		rep(p);
		return;
	}
	while (readdir_r(d, &ent, &res) == 0 && res) {
		if (ent.d_name[0] == '.')
			continue;
		if (prefix[0] && strncmp(ent.d_name, prefix, strlen(prefix)))
			continue;
		if (n++ >= max)
			continue;
		snprintf(p, sizeof(p), "%s/%s", dir, ent.d_name);
		fn(p, ent.d_name);
	}
	closedir(d);
	if (!n) {
		snprintf(p, sizeof(p), "%s: no %s%sentries", dir, prefix, prefix[0] ? " " : "");
		rep(p);
	}
	if (n > max) {
		snprintf(p, sizeof(p), "%s: %d more entries not shown", dir, n - max);
		rep(p);
	}
}

/* Entry names on one line */
static void rep_dir(const char *label, const char *dir)
{
	struct dirent ent, *res;
	DIR *d = opendir(dir);
	char l[LINE_MAX_LEN + 1];
	int n = 0;

	l[0] = 0;
	if (d) {
		while (readdir_r(d, &ent, &res) == 0 && res) {
			if (ent.d_name[0] == '.')
				continue;
			if (n + strlen(ent.d_name) + 2 >= sizeof(l))
				break;
			n += snprintf(l + n, sizeof(l) - n, " %s", ent.d_name);
		}
		closedir(d);
	} else {
		strcpy(l, " (none)");
	}
	rep2(label, l, -1);
}

static void rproc_line(const char *p, const char *name)
{
	char a[40], b[40], c[96], f[200], l[300];

	snprintf(f, sizeof(f), "%s/name", p);
	value(f, a, sizeof(a));
	snprintf(f, sizeof(f), "%s/state", p);
	value(f, b, sizeof(b));
	snprintf(f, sizeof(f), "%s/firmware", p);
	value(f, c, sizeof(c));
	snprintf(l, sizeof(l), "rproc %s name=%s state=%s fw=%s", name, a, b, c);
	rep(l);
}

static void thermal_line(const char *p, const char *name)
{
	char a[40], b[24], f[200], l[200];

	snprintf(f, sizeof(f), "%s/type", p);
	value(f, a, sizeof(a));
	snprintf(f, sizeof(f), "%s/temp", p);
	value(f, b, sizeof(b));
	snprintf(l, sizeof(l), "thermal %s %s %s mC", name + 12, a, b);
	rep(l);
}

static void cpufreq_line(const char *p, const char *name)
{
	char cpus[24], cur[16], hw[16], gov[24], f[200], l[220];
	static char avail[160];

	snprintf(f, sizeof(f), "%s/affected_cpus", p);
	value(f, cpus, sizeof(cpus));
	snprintf(f, sizeof(f), "%s/scaling_cur_freq", p);
	value(f, cur, sizeof(cur));
	snprintf(f, sizeof(f), "%s/cpuinfo_cur_freq", p);
	value(f, hw, sizeof(hw));
	snprintf(f, sizeof(f), "%s/scaling_governor", p);
	value(f, gov, sizeof(gov));
	snprintf(l, sizeof(l), "cpufreq %s cpus %s cur %s hw %s gov %s", name, cpus, cur, hw, gov);
	rep(l);
	snprintf(f, sizeof(f), "%s/scaling_available_frequencies", p);
	value(f, avail, sizeof(avail));
	snprintf(l, sizeof(l), "cpufreq %s avail %s", name, avail);
	rep(l);
}

static void soc0_line(const char *p, const char *name)
{
	char v[80], l[160];

	/* serial_number: not needed, and it identifies the chip */
	if (!strcmp(name, "serial_number") || !strcmp(name, "uevent") ||
	    !strcmp(name, "power") || !strcmp(name, "subsystem"))
		return;
	value(p, v, sizeof(v));
	snprintf(l, sizeof(l), "soc0 %s = %s", name, v);
	rep(l);
}

static void backlight_line(const char *p, const char *name)
{
	char a[16], b[16], m[16], f[200], l[200];

	snprintf(f, sizeof(f), "%s/brightness", p);
	value(f, a, sizeof(a));
	snprintf(f, sizeof(f), "%s/actual_brightness", p);
	value(f, b, sizeof(b));
	snprintf(f, sizeof(f), "%s/max_brightness", p);
	value(f, m, sizeof(m));
	snprintf(l, sizeof(l), "backlight %s %s (actual %s) of %s", name, a, b, m);
	rep(l);
}

/* ---- kernel log scan (/dev/kmsg records "prio,seq,usec,flags;text") ---- */

struct scan {
	const char *label;
	unsigned long min_seq;	/* only records after this one */
	int max_level;		/* keep records with level <= this, or -1 */
	const char *const *any;	/* or containing any of these */
	const char *const *also;	/* ...and, if set, one of these too */
	int max;		/* lines shown */
};

static int has_any(const char *s, const char *const *w)
{
	for (; w && *w; w++)
		if (strstr(s, *w))
			return 1;
	return 0;
}

/* Returns the last sequence number seen. */
static unsigned long kmsg_scan(const struct scan *sc)
{
	static char rec[1100];
	unsigned long seq, last = sc->min_seq;
	int fd = open("/dev/kmsg", O_RDONLY | O_NONBLOCK), shown = 0, more = 0;
	char l[96];

	if (fd < 0) {
		rep2(sc->label, "(cannot open /dev/kmsg)", -1);
		return last;
	}
	for (;;) {
		ssize_t n = read(fd, rec, sizeof(rec) - 1);
		char *text, *nl, *p;
		int prio, lvl, hit;

		if (n < 0) {
			if (errno == EPIPE)	/* record overwritten, go on */
				continue;
			break;		/* EAGAIN: end of the buffer */
		}
		if (n == 0)
			break;
		rec[n] = 0;
		text = strchr(rec, ';');
		if (!text)
			continue;
		*text++ = 0;
		nl = strchr(text, '\n');
		if (nl)
			*nl = 0;
		prio = atoi(rec);
		p = strchr(rec, ',');
		seq = p ? strtoul(p + 1, NULL, 10) : 0;
		if (seq > last)
			last = seq;
		if (seq <= sc->min_seq && sc->min_seq)
			continue;
		if (prio >= 8)		/* not a kernel message (e.g. ours) */
			continue;
		if (!strncmp(text, "doha5: ", 7) ||
		    !strncmp(text, "Kernel command line:", 20))	/* reported already */
			continue;
		lvl = prio & 7;
		hit = (sc->max_level >= 0 && lvl <= sc->max_level) ||
		      (has_any(text, sc->any) && (!sc->also || has_any(text, sc->also)));
		if (!hit)
			continue;
		if (shown++ < sc->max)
			rep2(sc->label, text, -1);
		else
			more++;
	}
	close(fd);
	if (more) {
		snprintf(l, sizeof(l), "%s... %d more not shown", sc->label, more);
		rep(l);
	}
	if (!shown)
		rep2(sc->label, "(none)", -1);
	return last;
}

static const char *const w_firmware[] = { "firmware", "Firmware", ".mdt", "zap", NULL };
static const char *const w_failed[] = { "fail", "error", "Error", "unable", "Unable", "-2", NULL };
static const char *const w_variant[] = { "doha-variant", NULL };
static const char *const w_audio[] = { "cs35l41", "cs48l32", "CS35L41", "CS48L32", "codec_1p2",
	"codec_bob", "4c8c000", "4a8c000", "apr", "q6afe", "q6asm", "q6adm", "q6core", "asoc", "ASoC",
	"doha-snd", "snd-", "wm_adsp", "cs_dsp", "DSP1", NULL };
static const char *const w_bt[] = { "Bluetooth", "hci0", "qca", "QCA", "4c90000", "serdev", NULL };
static const char *const w_rproc[] = { "remoteproc", "qcom_q6v5", "q6v5", "glink", "sysmon",
				       "pd-mapper", "pdr", "rmtfs", "qrtr", NULL };
static const char *const w_gpu[] = { "adreno", "a6xx", "a610", "5900000.gpu", "zap", "sqe",
				     "msm_dpu", "gpu", NULL };
static const char *const w_touch[] = { "ft8719", "FT8719", "hx83112a", "HX83112A",
				       "Himax", "FocalTech", "spi2", "4a88000", NULL };

/* doha's bootloader makes the command line ~1 KB: keep room to spare */
static int read_cmdline(char *b, int len)
{
	int fd = open("/proc/cmdline", O_RDONLY), n;

	b[0] = 0;
	if (fd < 0)
		return 0;
	n = read(fd, b, len - 1);
	close(fd);
	if (n <= 0)
		return 0;
	b[n] = 0;
	return n;
}

static int cmdline_has(const char *word)
{
	char b[4096];

	return read_cmdline(b, sizeof(b)) && strstr(b, word) != NULL;
}

/*
 * Display state for the -fb image (#149): apps_smmu stream mapping, the
 * DPU blocks and the framebuffer contents, read through /dev/mem.
 * Only with msm.modeset=0 (no msm driver to power MDSS down) and with
 * clk_ignore_unused and pd_ignore_unused on the command line, so the
 * MDSS clocks and GDSC stay as the bootloader left them. Reading MDSS
 * registers with its clocks or GDSC off can hang the bus.
 */
static int disp_map_failed;

static uint32_t rd32(int fd, unsigned long pa)
{
	unsigned long pg = pa & ~0xfffUL;
	volatile uint32_t *p = mmap(NULL, 0x1000, PROT_READ, MAP_SHARED, fd, pg);
	uint32_t v;

	if (p == MAP_FAILED) {
		disp_map_failed = 1;
		return 0;
	}
	v = p[(pa - pg) / 4];
	munmap((void *)p, 0x1000);
	return v;
}

static void disp_regs(const char *when)
{
	/* DPU blocks: MDP at 0x5e01000 plus the dpu_5_4_sm6125.h offsets */
	static const struct { const char *name; unsigned long pa; } sspp[] = {
		{ "vig0", 0x05e05000 }, { "dma0", 0x05e25000 }, { "dma1", 0x05e27000 },
	};
	char l[LINE_MAX_LEN];
	int fd, i, n;

	int nsmr;

	if (!cmdline_has("msm.modeset=0") || !cmdline_has("clk_ignore_unused") ||
	    !cmdline_has("pd_ignore_unused"))
		return;
	fd = open("/dev/mem", O_RDONLY | O_SYNC);
	if (fd < 0) {
		rep("disp: /dev/mem not available");
		return;
	}
	disp_map_failed = 0;
	rep2("disp: ", when, -1);
	/*
	 * apps_smmu GR0: IDR0 0x20 (NUMSMRG in bits 7:0), SMR(i) at 0x800,
	 * S2CR(i) at 0xc00; valid SMRs only
	 */
	nsmr = rd32(fd, 0x0c600020) & 0xff;
	for (i = 0, n = 0; i < nsmr; i++) {
		uint32_t smr = rd32(fd, 0x0c600800 + 4 * i);

		if (disp_map_failed || !(smr & 0x80000000))
			continue;
		if (n++ == 32) {
			rep("disp: smmu: more than 32 valid SMRs, rest not shown");
			break;
		}
		snprintf(l, sizeof(l), "smmu smr%d=%08x s2cr=%08x", i, smr,
			 rd32(fd, 0x0c600c00 + 4 * i));
		rep2("disp: ", l, -1);
	}
	for (i = 0; i < 3; i++) {
		unsigned long b = sspp[i].pa;

		snprintf(l, sizeof(l), "%s size=%08x addr0=%08x stride=%08x fmt=%08x op=%08x",
			 sspp[i].name, rd32(fd, b), rd32(fd, b + 0x14), rd32(fd, b + 0x24),
			 rd32(fd, b + 0x30), rd32(fd, b + 0x38));
		rep2("disp: ", l, -1);
	}
	/* INTF_TIMING_ENGINE_EN 0x00, BORDER/UNDERFLOW_COLOR 0x44/0x48, FRAME_COUNT 0xac */
	for (i = 0; i < 2; i++) {
		unsigned long b = 0x05e01000 + (i ? 0x6a000 : 0x6a800);
		uint32_t f0 = rd32(fd, b + 0xac);

		usleep(100000);
		snprintf(l, sizeof(l), "intf%d en=%08x cfg=%08x border=%08x underflow=%08x frames=%08x->%08x",
			 i ? 0 : 1, rd32(fd, b), rd32(fd, b + 4), rd32(fd, b + 0x44),
			 rd32(fd, b + 0x48), f0, rd32(fd, b + 0xac));
		rep2("disp: ", l, -1);
	}
	/*
	 * MDP top INTR_STATUS (0x14): bit 26 INTF1 underrun, bit 27 INTF1
	 * vsync. Raw status: it latches even with INTR_EN (0x10) at 0.
	 */
	snprintf(l, sizeof(l), "mdp intr_en=%08x intr_status=%08x",
		 rd32(fd, 0x05e01010), rd32(fd, 0x05e01014));
	rep2("disp: ", l, -1);
	/* DSI0, 6G registers start at +4 (DSI_6G_REG_SHIFT): CTRL, STATUS0, VID_CFG0 */
	snprintf(l, sizeof(l), "dsi0 ctrl=%08x status0=%08x vid_cfg0=%08x",
		 rd32(fd, 0x05e94000 + 4), rd32(fd, 0x05e94000 + 8), rd32(fd, 0x05e94000 + 0x10));
	rep2("disp: ", l, -1);
	/* raw words: LM0 0x00-0xbf (blend stages), VIG0 0x00-0x7f */
	{
		static const struct { const char *name; unsigned long pa; int words; } dump[] = {
			{ "lm0", 0x05e45000, 48 }, { "vig0", 0x05e05000, 32 },
		};

		for (int d = 0; d < 2; d++)
			for (int w = 0; w < dump[d].words; w += 8) {
				unsigned long b = dump[d].pa + 4 * w;

				snprintf(l, sizeof(l), "%s+%02x: %08x %08x %08x %08x %08x %08x %08x %08x",
					 dump[d].name, 4 * w, rd32(fd, b), rd32(fd, b + 4),
					 rd32(fd, b + 8), rd32(fd, b + 12), rd32(fd, b + 16),
					 rd32(fd, b + 20), rd32(fd, b + 24), rd32(fd, b + 28));
				rep2("disp: ", l, -1);
			}
	}
	/*
	 * CTL_0..5 (0x1000 + 0x200 * n): LAYER(LM0..2) 0x00-0x08, TOP 0x14,
	 * FLUSH 0x18, INTF_ACTIVE 0xf4 (bit n: INTF_n; DPU 5 "v1" CTL)
	 */
	for (i = 0; i < 6; i++) {
		unsigned long b = 0x05e02000 + 0x200 * i;

		snprintf(l, sizeof(l), "ctl%d layer=%08x %08x %08x top=%08x flush=%08x intf_active=%08x", i,
			 rd32(fd, b), rd32(fd, b + 4), rd32(fd, b + 8), rd32(fd, b + 0x14),
			 rd32(fd, b + 0x18), rd32(fd, b + 0xf4));
		rep2("disp: ", l, -1);
	}
	/*
	 * Framebuffer (1080x2280 a8r8g8b8, simplefb): pixels that are not
	 * opaque black (0xff000000, fbcon's background), i.e. text.
	 */
	{
		const unsigned long size = 1080UL * 2280 * 4;
		unsigned long n_fg = 0, first_off = 0;
		uint32_t first_v = 0;

		for (unsigned long off = 0; off < size; off += 0x1000) {
			volatile uint32_t *p = mmap(NULL, 0x1000, PROT_READ, MAP_SHARED, fd,
						    0x5c000000 + off);
			int words = size - off < 0x1000 ? (size - off) / 4 : 0x1000 / 4;

			if (p == MAP_FAILED) {
				snprintf(l, sizeof(l), "fb: mmap failed at +0x%lx", off);
				rep2("disp: ", l, -1);
				break;
			}
			for (i = 0; i < words; i++) {
				uint32_t v = p[i];

				if (v != 0xff000000 && !n_fg++) {
					first_off = off + 4 * i;
					first_v = v;
				}
			}
			munmap((void *)p, 0x1000);
		}
		snprintf(l, sizeof(l), "fb 0x5c000000: %lu pixels not opaque black, first at +0x%lx (row %lu) = %08x",
			 n_fg, first_off, first_off / 4320, first_v);
		rep2("disp: ", l, -1);
	}
	if (disp_map_failed)
		rep("disp: some register mmaps failed, their values above read as 0");
	close(fd);
}

static unsigned long report1(void)
{
	struct scan sc = { 0 };
	unsigned long last;

	rep("==== report 1 (boot 5), see docs/mainline/BOOT5.md ====");
	rep_file("version: ", "/proc/version", 1, NULL);
	rep_file("cmdline: ", "/proc/cmdline", 2, NULL);
	rep_file("consoles: ", "/proc/consoles", 4, NULL);
	rep_dir("chosen:", "/proc/device-tree/chosen");
	rep_file("chosen mmi,panel_name: ", "/proc/device-tree/chosen/mmi,panel_name", 1, NULL);
	rep_file("model: ", "/proc/device-tree/model", 1, NULL);

	sc.label = "variant: ";
	sc.max_level = -1;
	sc.any = w_variant;
	sc.max = 6;
	last = kmsg_scan(&sc);

	each_entry("/sys/devices/soc0", "", 16, soc0_line);
	rep_file("mem: ", "/proc/meminfo", 2, mem_keep);
	each_entry("/sys/class/remoteproc", "remoteproc", 6, rproc_line);
	each_entry("/sys/class/thermal", "thermal_zone", 20, thermal_line);
	each_entry("/sys/devices/system/cpu/cpufreq", "policy", 4, cpufreq_line);
	rep_dir("block:", "/sys/class/block");
	rep_dir("drm:", "/sys/class/drm");
	each_entry("/sys/class/backlight", "", 2, backlight_line);
	rep_dir("udc:", "/sys/class/udc");
	rep_file("input: ", "/proc/bus/input/devices", 24, input_keep);
	disp_regs("report 1");
	rep_file("deferred: ", "/sys/kernel/debug/devices_deferred", 30, NULL);
	rep_file("icc: ", "/sys/kernel/debug/interconnect/interconnect_summary", 70, icc_keep);

	sc.label = "fw: ";
	sc.any = w_firmware;
	sc.also = w_failed;
	sc.max = 20;
	kmsg_scan(&sc);

	sc.label = "rproc log: ";
	sc.any = w_rproc;
	sc.also = NULL;
	sc.max = 30;
	kmsg_scan(&sc);

	sc.label = "touch log: ";
	sc.any = w_touch;
	sc.max = 16;
	kmsg_scan(&sc);

	sc.label = "audio log: ";	/* #155, docs/mainline/AUDIO.md */
	sc.any = w_audio;
	sc.max = 40;
	kmsg_scan(&sc);
	rep_dir("cs35l41 bound:", "/sys/bus/i2c/drivers/cs35l41");
	rep_dir("cs48l32 bound:", "/sys/bus/spi/drivers/cs48l32");
	rep_file("asound: ", "/proc/asound/cards", 8, NULL);

	sc.label = "err: ";		/* KERN_ERR and worse */
	sc.max_level = 3;
	sc.any = NULL;
	sc.max = 40;
	kmsg_scan(&sc);

	sc.label = "warn: ";		/* KERN_WARNING only */
	sc.max_level = -1;
	sc.any = (const char *const[]){ "WARNING:", "Call trace", "Unable to handle", NULL };
	sc.max = 12;
	kmsg_scan(&sc);

	repnum("report 1 bytes left in budget: ", budget);
	rep("==== end of report 1 ====");
	return last;
}

/* Open each render node once: msm_open() loads the GPU (SQE, zap shader). */
static void gpu_poke(void)
{
	char p[32], l[80];
	int i, fd, found = 0;

	if (cmdline_has("doha.nogpu")) {
		rep("gpu: doha.nogpu on the command line, not opening the GPU");
		return;
	}
	for (i = 128; i < 132; i++) {
		snprintf(p, sizeof(p), "/dev/dri/renderD%d", i);
		fd = open(p, O_RDWR | O_CLOEXEC);
		if (fd < 0) {
			if (errno != ENOENT) {
				snprintf(l, sizeof(l), "gpu: open %s failed, errno %d", p, errno);
				rep(l);
			}
			continue;
		}
		found++;
		snprintf(l, sizeof(l), "gpu: opened %s (GPU load, SQE + zap)", p);
		rep(l);
		close(fd);
	}
	if (!found)
		rep("gpu: no /dev/dri/renderD* node");
}

static unsigned long report2(unsigned long since, const char *title)
{
	struct scan sc = { 0 };
	unsigned long last;

	rep(title);
	each_entry("/sys/class/remoteproc", "remoteproc", 6, rproc_line);
	each_entry("/sys/class/thermal", "thermal_zone", 20, thermal_line);
	each_entry("/sys/devices/system/cpu/cpufreq", "policy", 4, cpufreq_line);
	rep_file("input: ", "/proc/bus/input/devices", 12, input_keep);

	sc.min_seq = since;
	sc.max_level = -1;
	sc.label = "gpu log: ";
	sc.any = w_gpu;
	sc.max = 16;
	last = kmsg_scan(&sc);

	sc.label = "fw: ";
	sc.any = w_firmware;
	sc.also = w_failed;
	sc.max = 12;
	kmsg_scan(&sc);

	sc.label = "rproc log: ";
	sc.any = w_rproc;
	sc.also = NULL;
	sc.max = 16;
	kmsg_scan(&sc);

	sc.label = "err: ";
	sc.max_level = 3;
	sc.any = NULL;
	sc.max = 20;
	kmsg_scan(&sc);
	repnum("bytes left in budget: ", budget);
	return last;
}

/* ---- Bluetooth (#152, docs/mainline/BLUETOOTH.md) ---- */

/*
 * The WCN3950 starts with the NVM file's placeholder BD address, so
 * hci_qca registers hci0 unconfigured (HCI_QUIRK_USE_BDADDR_PROPERTY,
 * and the DT has no local-bd-address). Motorola's bootloader passes the
 * real address on the command line, androidboot.btmacaddr=, as it does
 * for Android. bt_up() sets it through the management socket, as
 * "btmgmt public-addr" would, brings hci0 up, reads the address back
 * and runs a short discovery. Nothing is written to the phone's storage.
 */
#define BT_AF_BLUETOOTH		31
#define BT_PROTO_HCI		1
#define BT_SOCK_RAW		3
#define BT_CHANNEL_CONTROL	3	/* mgmt */
#define BT_DEV_NONE		0xffff
#define BT_HCIDEVUP		_IOW('H', 201, int)
#define BT_HCIGETDEVINFO	_IOR('H', 211, int)
#define MGMT_EV_CMD_COMPLETE	0x0001
#define MGMT_EV_CMD_STATUS	0x0002
#define MGMT_EV_DEVICE_FOUND	0x0012
#define MGMT_EV_DISCOVERING	0x0013
#define MGMT_OP_SET_DISCOVERABLE	0x0006
#define MGMT_OP_SET_CONNECTABLE	0x0007
#define MGMT_OP_SET_LE		0x000d
#define MGMT_OP_SET_ADVERTISING	0x0029
#define MGMT_OP_START_DISCOVERY	0x0023
#define MGMT_OP_READ_UNCONF_INDEX_LIST	0x0036
#define MGMT_OP_SET_PUBLIC_ADDRESS	0x0039

struct bt_sockaddr_hci {
	unsigned short family, dev, channel;
};

/* struct hci_dev_info up to the fields we read (the kernel copies the
 * whole struct, about 90 bytes, so the buffer is larger). */
struct bt_dev_info {
	uint16_t dev_id;
	char name[8];
	uint8_t bdaddr[6];	/* little endian: bdaddr[5] is printed first */
	uint32_t flags;
	uint8_t type;
	uint8_t rest[107];
};

static int bt_socket(unsigned short dev, unsigned short channel)
{
	struct bt_sockaddr_hci a = { BT_AF_BLUETOOTH, dev, channel };
	int s = syscall(__NR_socket, BT_AF_BLUETOOTH, BT_SOCK_RAW | O_CLOEXEC, BT_PROTO_HCI);

	if (s < 0)
		return -errno;
	if (channel && syscall(__NR_bind, s, &a, sizeof(a)) < 0) {
		int e = errno;

		close(s);
		return -e;
	}
	return s;
}

static void bt_fmt(char *b, const uint8_t *a)
{
	snprintf(b, 18, "%02X:%02X:%02X:%02X:%02X:%02X", a[5], a[4], a[3], a[2], a[1], a[0]);
}

/* androidboot.btmacaddr=AA:BB:CC:DD:EE:FF -> a[] little endian. */
static int bt_hex(char c)
{
	return c >= '0' && c <= '9' ? c - '0' :
	       c >= 'a' && c <= 'f' ? c - 'a' + 10 :
	       c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
}

static int bt_cmdline_addr(uint8_t *a)
{
	const char *p;
	int i;

	if (slurp("/proc/cmdline") <= 0 || !(p = strstr(big, "androidboot.btmacaddr=")))
		return -1;
	p += 22;
	for (i = 5; i >= 0; i--, p += 3) {
		int hi = bt_hex(p[0]), lo = hi < 0 ? -1 : bt_hex(p[1]);
		char sep = lo < 0 ? 0 : p[2];

		/* two hex digits, then ':' (or the end of the argument) */
		if (lo < 0 || (i ? sep != ':' : (sep && sep != ' ' && sep != '\n')))
			return -1;
		a[i] = hi << 4 | lo;
	}
	for (i = 0; i < 6 && !a[i]; i++)
		;
	return i == 6 ? -1 : 0;	/* 00:00:00:00:00:00 is no address */
}

/* One mgmt command; returns the status (0 ok), -errno, or -ETIMEDOUT.
 * The reply's parameters after opcode+status go to rsp (rsplen max). */
static int bt_mgmt(int s, uint16_t op, uint16_t index, const void *p, int plen,
		   uint8_t *rsp, int rsplen)
{
	uint8_t b[300];
	time_t end = time(NULL) + 4;	/* 3-4 s for the reply */
	int n;

	b[0] = op;
	b[1] = op >> 8;
	b[2] = index;
	b[3] = index >> 8;
	b[4] = plen;
	b[5] = plen >> 8;
	memcpy(b + 6, p, plen);
	if (write(s, b, 6 + plen) < 0)
		return -errno;
	while (time(NULL) < end) {	/* skip events, e.g. DEVICE_FOUND */
		struct pollfd pfd = { .fd = s, .events = POLLIN };
		uint16_t ev, eidx, eop;

		if (poll(&pfd, 1, 1000) <= 0)
			continue;
		n = read(s, b, sizeof(b));
		if (n < 9)
			continue;
		ev = b[0] | b[1] << 8;
		eidx = b[2] | b[3] << 8;
		eop = b[6] | b[7] << 8;
		if ((ev != MGMT_EV_CMD_COMPLETE && ev != MGMT_EV_CMD_STATUS) ||
		    eidx != index || eop != op)
			continue;
		if (rsp && n > 9)
			memcpy(rsp, b + 9, n - 9 < rsplen ? n - 9 : rsplen);
		return b[8];
	}
	return -ETIMEDOUT;
}

/*
 * Discovery through mgmt (BR/EDR inquiry and LE scan, about 10 s) shows
 * that the radio receives. Only counts are reported: the addresses are
 * other people's devices.
 */
static void bt_discover(int ms)
{
	uint8_t b[300], seen[64][6], one = 1, type = 0x07;	/* BR/EDR, LE public, LE random */
	int n_seen = 0, n_le = 0, n_bredr = 0, events = 0, r, n, i;
	time_t start = time(NULL);
	char l[120];

	r = bt_mgmt(ms, MGMT_OP_SET_LE, 0, &one, 1, NULL, 0);
	if (r)
		repnum("bt: set LE failed, status ", r);
	r = bt_mgmt(ms, MGMT_OP_START_DISCOVERY, 0, &type, 1, NULL, 0);
	if (r) {
		repnum("bt: start discovery failed, status ", r);
		return;
	}
	while (time(NULL) - start < 20) {
		struct pollfd pfd = { .fd = ms, .events = POLLIN };
		uint16_t ev;

		if (poll(&pfd, 1, 1000) <= 0)
			continue;
		n = read(ms, b, sizeof(b));
		if (n < 8)
			continue;
		ev = b[0] | b[1] << 8;
		if (ev == MGMT_EV_DISCOVERING && !b[7])
			break;		/* discovery finished */
		if (ev != MGMT_EV_DEVICE_FOUND || n < 6 + 14)
			continue;
		events++;
		for (i = 0; i < n_seen && memcmp(seen[i], b + 6, 6); i++)
			;
		if (i < n_seen || n_seen == 64)
			continue;
		memcpy(seen[n_seen++], b + 6, 6);
		if (b[12])
			n_le++;
		else
			n_bredr++;
	}
	snprintf(l, sizeof(l), "bt: discovery (%ld s): %d device(s), %d BR/EDR, %d LE, %d reports",
		 (long)(time(NULL) - start), n_seen, n_bredr, n_le, events);
	rep(l);
}

static void bt_up(void)
{
	struct bt_dev_info di = { 0 };
	uint8_t want[6], rsp[64];
	char l[160], got[18], cmd[18];
	int ms, hs, r, i, unconf = 0, have = bt_cmdline_addr(want) == 0;

	struct scan sc = { .label = "bt log: ", .max_level = -1, .any = w_bt, .max = 24 };

	rep("==== Bluetooth (#152) ====");
	kmsg_scan(&sc);
	rep_dir("bluetooth:", "/sys/class/bluetooth");
	if (have)
		bt_fmt(cmd, want);
	rep2("bt: androidboot.btmacaddr ", have ? cmd : "(missing or invalid)", -1);

	ms = bt_socket(BT_DEV_NONE, BT_CHANNEL_CONTROL);
	if (ms < 0) {
		repnum("bt: mgmt socket failed, errno ", -ms);
	} else {
		memset(rsp, 0, sizeof(rsp));
		r = bt_mgmt(ms, MGMT_OP_READ_UNCONF_INDEX_LIST, BT_DEV_NONE, NULL, 0, rsp, sizeof(rsp));
		for (i = 0; r == 0 && i < rsp[0] && i < 8; i++)
			if ((rsp[2 + 2 * i] | rsp[3 + 2 * i] << 8) == 0)
				unconf = 1;
		snprintf(l, sizeof(l), "bt: unconfigured controllers: %d (status %d), hci0 %s",
			 r == 0 ? rsp[0] : -1, r, unconf ? "unconfigured" : "configured or absent");
		rep(l);
		if (unconf && have) {
			r = bt_mgmt(ms, MGMT_OP_SET_PUBLIC_ADDRESS, 0, want, 6, NULL, 0);
			snprintf(l, sizeof(l), "bt: set public address %s: status %d", cmd, r);
			rep(l);
			sleep(3);	/* hci_power_on: the controller's setup runs again */
		}
	}

	hs = bt_socket(BT_DEV_NONE, 0);
	if (hs < 0) {
		repnum("bt: HCI socket failed, errno ", -hs);
		goto out;
	}
	for (i = 0; i < 5; i++) {
		r = ioctl(hs, BT_HCIDEVUP, 0);
		if (r == 0 || errno == EALREADY)
			break;
		sleep(1);
	}
	snprintf(l, sizeof(l), "bt: HCIDEVUP hci0: %s (errno %d)",
		 r == 0 ? "ok" : errno == EALREADY ? "already up" : "failed", r == 0 ? 0 : errno);
	rep(l);

	if (ioctl(hs, BT_HCIGETDEVINFO, &di) < 0) {
		repnum("bt: HCIGETDEVINFO failed, errno ", errno);
	} else {
		bt_fmt(got, di.bdaddr);
		snprintf(l, sizeof(l), "bt: hci0 name %.8s bdaddr %s flags 0x%x (%s%s) type %u, %s",
			 di.name, got, di.flags, di.flags & 1 ? "UP" : "DOWN",
			 di.flags & 4 ? " RUNNING" : "", di.type,
			 have && !memcmp(di.bdaddr, want, 6) ? "matches the command line" :
			 "does NOT match the command line");
		rep(l);
	}

	if ((di.flags & 1) && ms >= 0)
		bt_discover(ms);
	/*
	 * doha.btadv: stay discoverable and advertise until the reboot, so
	 * another Bluetooth adapter can see the phone transmit.
	 */
	if ((di.flags & 1) && ms >= 0 && cmdline_has("doha.btadv")) {
		uint8_t on[3] = { 1, 0, 0 };	/* val, timeout 0 (none) */
		int c = bt_mgmt(ms, MGMT_OP_SET_CONNECTABLE, 0, on, 1, NULL, 0);
		int d = bt_mgmt(ms, MGMT_OP_SET_DISCOVERABLE, 0, on, 3, NULL, 0);
		int a = bt_mgmt(ms, MGMT_OP_SET_ADVERTISING, 0, on, 1, NULL, 0);

		snprintf(l, sizeof(l), "bt: doha.btadv: connectable %d, discoverable %d, advertising %d (0 = ok)",
			 c, d, a);
		rep(l);
	}
	close(hs);
out:
	if (ms >= 0)
		close(ms);
}

/* ---- modem (#150, docs/mainline/MODEM.md) ---- */

#define MODEM_FW "/lib/firmware/qcom/sm6125/motorola/doha/modem.mdt"
#define RMTFS_DEV "/dev/qcom_rmtfs_mem1"

/*
 * Lines a daemon prints over and over: only counted. rmtfs -v prints a
 * line per sector, per packet and per closed client, tqftpserv one per
 * finished transfer, and hexagonrpcd (verbose build, #156) one per
 * read/lseek/close/readdir the DSP asks for, and one per stat and open of
 * a sensor registry file (failed opens are still shown).
 */
static int routine_line(const char *s)
{
	static const char *const w[] = { "[RMTFS]       ", "packet; from", "del_client",
					 "end of transfer", "Ignoring unknown option",
					 "read(", "lseek(", "close(", "readdir(", "closedir(",
					 "ignore fflush", NULL };

	if (has_any(s, w))
		return 1;
	return (strstr(s, "openat(") || strstr(s, "stat(")) && strstr(s, "/registry/") &&
	       !strstr(s, "-> -");
}

/* routine lines between two count lines; set before spawn() */
static int log_every = 500;

/*
 * Child side of a daemon's pipe: one report line per line read, at most
 * max; routine lines (above) are only counted, with a count line every
 * log_every.
 */
static void log_lines(const char *label, int fd, int max)
{
	char b[512], l[64];
	int n = 0, shown = 0, quiet = 0;
	ssize_t r;

	budget = 16384;		/* this process's own share, not the init's */
	while ((r = read(fd, b + n, sizeof(b) - 1 - n)) > 0) {
		char *nl;

		n += r;
		b[n] = 0;
		while ((nl = strchr(b, '\n')) || n == (int)sizeof(b) - 1) {
			int len = nl ? nl - b : n;

			/*
			 * Match this line only: one read() often returns several,
			 * and a sector line further on used to hide this one.
			 */
			if (nl)
				*nl = 0;
			if (routine_line(b)) {
				if (++quiet % log_every == 0 && shown < max) {
					snprintf(l, sizeof(l), "(%d routine lines so far)", quiet);
					rep2(label, l, -1);
					shown++;
				}
			} else if (shown < max) {
				rep2(label, b, len);
				if (++shown == max)
					rep2(label, "(line cap reached, rest dropped)", -1);
			}
			n -= nl ? len + 1 : len;
			memmove(b, b + (nl ? len + 1 : len), n + 1);
		}
	}
	exit(0);
}

/*
 * Start argv[0] with stdout and stderr into a pipe. wait=0: a logger
 * child copies the output to the report while the program runs (for
 * daemons); returns the pid. wait=1: copy until EOF, then reap it.
 */
/* >0: the next spawn()ed program gets SIGALRM after this many s (ITIMER_REAL survives execve) */
static long spawn_timeout;

static int spawn(const char *label, char *const argv[], int max, int wait)
{
	static char *const envp[] = { "PATH=/bin", NULL };
	int p[2], pid, st;

	if (pipe(p) < 0)
		return -errno;
	pid = fork();
	if (pid == 0) {
		close(p[0]);
		dup2(p[1], 1);
		dup2(p[1], 2);
		close(p[1]);
		if (spawn_timeout > 0) {
			long itv[4] = { 0, 0, spawn_timeout, 0 };	/* struct itimerval */

			syscall(__NR_setitimer, 0 /* ITIMER_REAL */, itv, NULL);
		}
		execve(argv[0], argv, envp);
		dprintf(2, "exec %s failed, errno %d\n", argv[0], errno);
		exit(127);
	}
	close(p[1]);
	if (pid < 0) {
		close(p[0]);
		return pid;
	}
	if (!wait) {
		int lp = fork();

		if (lp == 0)
			log_lines(label, p[0], max);
		close(p[0]);
		if (lp < 0) {	/* no reader: its first line would SIGPIPE it */
			int e = errno;

			kill(pid, SIGKILL);
			waitpid(pid, &st, 0);
			return -e;
		}
		return pid;
	}
	{
		/* same as log_lines(), in this process, without its exit() */
		char b[512];
		int n = 0, shown = 0;
		ssize_t r;

		while ((r = read(p[0], b + n, sizeof(b) - 1 - n)) > 0) {
			char *nl;

			n += r;
			b[n] = 0;
			while ((nl = strchr(b, '\n')) || n == (int)sizeof(b) - 1) {
				int len = nl ? nl - b : n;

				if (shown++ < max)
					rep2(label, b, len);
				n -= nl ? len + 1 : len;
				memmove(b, b + (nl ? len + 1 : len), n + 1);
			}
		}
		if (shown > max) {
			char l[48];

			snprintf(l, sizeof(l), "(%d more lines not shown)", shown - max);
			rep2(label, l, -1);
		}
	}
	close(p[0]);
	waitpid(pid, &st, 0);
	return st;
}

/*
 * ---- speaker test (#155, docs/mainline/AUDIO.md) ----
 * Sets the mixer for MultiMedia1 -> primary MI2S -> CS48L31 ASP1 ->
 * ASP2 -> CS35L41 speaker amp, plays /usr/share/sounds/tone.wav (three
 * 1 kHz beeps at -20 dBFS) with tinyplay, and reports what the hardware
 * says while it plays: the DAPM widgets that are on and the amplifier's
 * power, clock and error registers (read over /dev/i2c-0 with I2C_RDWR,
 * which doesn't disturb the bound driver).
 */
#include <linux/i2c.h>
#include <linux/i2c-dev.h>

#define AUDIO_CARD_WAIT	30	/* s, for the ADSP's APR services and the card */
#define TONE		"/usr/share/sounds/tone.wav"
#define SPK_AMP		0x41
#define ADSP_FW		"/lib/firmware/qcom/sm6125/motorola/doha/adsp.mdt"

/* /dev/i2c-N of the speaker amp, from its device name "N-0041" */
static int amp_bus(char *dev, int len)
{
	struct dirent ent, *res;
	DIR *d = opendir("/sys/bus/i2c/drivers/cs35l41");
	int found = 0;

	if (!d)
		return 0;
	while (!found && readdir_r(d, &ent, &res) == 0 && res) {
		char *dash = strchr(ent.d_name, '-');

		if (dash && !strcmp(dash, "-0041")) {
			*dash = 0;
			snprintf(dev, len, "/dev/i2c-%s", ent.d_name);
			found = 1;
		}
	}
	closedir(d);
	return found;
}

static int amp_read(int fd, int addr, uint32_t reg, uint32_t *val)
{
	uint8_t a[4] = { reg >> 24, reg >> 16, reg >> 8, reg }, v[4];
	struct i2c_msg m[2] = {
		{ .addr = addr, .flags = 0, .len = 4, .buf = a },
		{ .addr = addr, .flags = I2C_M_RD, .len = 4, .buf = v },
	};
	struct i2c_rdwr_ioctl_data d = { .msgs = m, .nmsgs = 2 };

	if (ioctl(fd, I2C_RDWR, &d) < 0)
		return -errno;
	*val = (uint32_t)v[0] << 24 | v[1] << 16 | v[2] << 8 | v[3];
	return 0;
}

static void amp_regs(const char *when)
{
	static const struct { uint32_t reg; const char *name; } r[] = {
		{ 0x00002014, "PWR_CTRL1" },	/* bit 0 GLOBAL_EN */
		{ 0x00002018, "PWR_CTRL2" },	/* bit 0 AMP_EN, bits 5:4 BST_EN */
		{ 0x00002908, "PWRMGT_STS" },
		{ 0x00002c04, "PLL_CLK_CTRL" },
		{ 0x00002c0c, "GLOBAL_CLK_CTRL" },
		{ 0x00004800, "SP_ENABLES" },
		{ 0x00004808, "SP_FORMAT" },
		{ 0x00004820, "SP_FRAME_RX_SLOT" },
		{ 0x00004c00, "DAC_PCM1_SRC" },
		{ 0x00006000, "AMP_DIG_VOL_CTRL" },
		{ 0x00006c04, "AMP_GAIN_CTRL" },
		{ 0x00010010, "IRQ1_STATUS1" },	/* errors, see below */
		{ 0x00010018, "IRQ1_STATUS3" },	/* bit 1 PLL lock */
		{ 0x00010090, "IRQ1_RAW_STATUS1" },
		{ 0x00010098, "IRQ1_RAW_STATUS3" },
	};
	char l[LINE_MAX_LEN + 1], bus[32];
	int fd, n, i;
	uint32_t v;

	if (!amp_bus(bus, sizeof(bus))) {
		rep("audio: speaker amp 0x41 not bound to cs35l41");
		return;
	}
	fd = open(bus, O_RDWR);
	if (fd < 0) {
		repnum("audio: cannot open the amp's i2c bus, errno ", errno);
		return;
	}
	n = snprintf(l, sizeof(l), "audio: spk amp %s:", when);
	for (i = 0; i < (int)(sizeof(r) / sizeof(r[0])); i++) {
		int e = amp_read(fd, SPK_AMP, r[i].reg, &v);

		if (n > (int)sizeof(l) - 40) {
			rep(l);
			n = snprintf(l, sizeof(l), "audio: spk amp %s:", when);
		}
		if (e)
			n += snprintf(l + n, sizeof(l) - n, " %s=err%d", r[i].name, e);
		else
			n += snprintf(l + n, sizeof(l) - n, " %s=%08x", r[i].name, v);
		if (r[i].reg == 0x00010010 && !e)	/* AMP_SHORT 31, TEMP_ERR 17,
							   TEMP_WARN 15, BST_SHORT 8,
							   BST_UVP 7, BST_OVP 6 */
			n += snprintf(l + n, sizeof(l) - n, "(%s)",
				      v & 0x800281c0 ? "ERRORS" : "no errors");
	}
	rep(l);
	close(fd);
}

/* Report the DAPM widgets that are on, for every component of the card */
static void dapm_on(const char *when)
{
	static const char root[] = "/sys/kernel/debug/asoc/Motorola-doha";
	struct dirent ent, *res, ent2, *res2;
	char p[300], l[LINE_MAX_LEN + 1], b[160];
	DIR *d = opendir(root), *w;
	int n, on = 0;

	if (!d) {
		rep("audio: no " "/sys/kernel/debug/asoc/Motorola-doha");
		return;
	}
	n = snprintf(l, sizeof(l), "audio: dapm on %s:", when);
	while (readdir_r(d, &ent, &res) == 0 && res) {
		if (ent.d_name[0] == '.')
			continue;
		/* components' widgets in <comp>/dapm, the card's in dapm */
		if (!strcmp(ent.d_name, "dapm"))
			snprintf(p, sizeof(p), "%s/dapm", root);
		else
			snprintf(p, sizeof(p), "%s/%s/dapm", root, ent.d_name);
		w = opendir(p);
		if (!w)
			continue;
		while (readdir_r(w, &ent2, &res2) == 0 && res2) {
			char f[400];
			int fd, r;

			if (ent2.d_name[0] == '.')
				continue;
			snprintf(f, sizeof(f), "%s/%s", p, ent2.d_name);
			fd = open(f, O_RDONLY);
			if (fd < 0)
				continue;
			r = read(fd, b, sizeof(b) - 1);
			close(fd);
			if (r <= 0)
				continue;
			b[r] = 0;
			{
				char *c = strstr(b, ": On");

				if (!c || strchr(b, '\n') < c)
					continue;
				*c = 0;
			}
			on++;
			if (n + strlen(b) + 3 >= sizeof(l)) {
				rep(l);
				n = snprintf(l, sizeof(l), "audio: dapm on %s:", when);
			}
			n += snprintf(l + n, sizeof(l) - n, " [%s]", b);
		}
		closedir(w);
	}
	closedir(d);
	rep(l);
	repnum("audio: dapm widgets on: ", on);
}

static void tinymix(const char *name, const char *value)
{
	char *set[] = { "/bin/tinymix", "-D", "0", "set", (char *)name, (char *)value, NULL };
	char *get[] = { "/bin/tinymix", "-D", "0", "get", (char *)name, NULL };

	spawn("audio: tinymix set: ", set, 4, 1);
	spawn("audio: tinymix get: ", get, 4, 1);
}

/*
 * Loopback of the speaker amp's own monitors: the CS35L41 sends its
 * current (IMON) and voltage (VMON) sense ADCs back over ASP2 to the
 * codec, which passes them to MI2S TX and MultiMedia2 capture. While
 * the tone plays, tinycap records them; this reports the level in 100 ms
 * blocks (the beeps should show as on/off) and how much of the energy
 * is at 1 kHz (Goertzel), i.e. whether the speaker really carries the
 * tone.
 */
#define IMON_WAV	"/tmp/imon.wav"

static unsigned long isqrt(unsigned long long v)
{
	unsigned long long r = 0, b = 1ULL << 62;

	while (b > v)
		b >>= 2;
	while (b) {
		if (v >= r + b) {
			v -= r + b;
			r = (r >> 1) + b;
		} else {
			r >>= 1;
		}
		b >>= 2;
	}
	return r;
}

static void imon_analyse(void)
{
	static int16_t buf[48000 * 2 * 4];	/* 4 s stereo */
	static const char *const name[2] = { "IMON", "VMON" };
	int fd = open(IMON_WAV, O_RDONLY), n, ch, i;
	char l[LINE_MAX_LEN + 1];

	if (fd < 0) {
		rep("audio: loopback: no " IMON_WAV);
		return;
	}
	n = read(fd, buf, sizeof(buf));
	close(fd);
	if (n <= 44 + 4 * 4800) {
		repnum("audio: loopback: short capture, bytes: ", n);
		return;
	}
	n = (n - 44) / 4;		/* frames after the 44-byte header */
	for (ch = 0; ch < 2; ch++) {
		const int16_t *x = (const int16_t *)((const char *)buf + 44) + ch;
		const double coeff = 1.98288972274762;	/* 2 cos(2 pi 1000 / 48000) */
		double s1 = 0, s2 = 0;
		unsigned long long sum = 0, blk = 0;
		int len, peak = 0, f = 0;

		len = snprintf(l, sizeof(l), "audio: loopback %s rms per 100 ms:", name[ch]);
		for (i = 0; i < n; i++) {
			int v = x[2 * i];
			double s0;

			if (v < 0 ? -v > peak : v > peak)
				peak = v < 0 ? -v : v;
			sum += (long long)v * v;
			blk += (long long)v * v;
			s0 = v + coeff * s1 - s2;
			s2 = s1;
			s1 = s0;
			if (++f == 4800) {
				if (len < (int)sizeof(l) - 8)
					len += snprintf(l + len, sizeof(l) - len, " %lu",
							isqrt(blk / 4800));
				blk = 0;
				f = 0;
			}
		}
		rep(l);
		{
			/* pure tone: |X|^2 = (A n / 2)^2, energy n A^2 / 2 */
			double x2 = s1 * s1 + s2 * s2 - coeff * s1 * s2;
			double tot = (double)sum;
			int pct = tot > 0 ? (int)(200.0 * x2 / ((double)n * tot)) : 0;

			snprintf(l, sizeof(l),
				 "audio: loopback %s: %d frames, rms %lu, peak %d, 1 kHz share of the energy %d%% (the 2/3-duty beeps alone give ~67%%)",
				 name[ch], n, isqrt(sum / n), peak, pct);
			rep(l);
		}
	}
}

static void loopback_test(void)
{
	char *play[] = { "/bin/tinyplay", TONE, "-D", "0", "-d", "0", NULL };
	char *cap[] = { "/bin/tinycap", IMON_WAV, "-D", "0", "-d", "1", "-c", "2",
			"-r", "48000", "-b", "16", "-t", "3",
			"-p", "960", "-n", "4", NULL };	/* q6asm: periods of 480n frames */
	int pid, st;

	if (access("/bin/tinycap", X_OK)) {
		rep("audio: no tinycap, loopback skipped");
		return;
	}
	rep("---- loopback of the speaker amp's IMON/VMON ----");
	mkdir("/tmp", 0755);
	tinymix("SPK ASP TX1 Source", "IMON");
	tinymix("SPK ASP TX2 Source", "VMON");
	tinymix("ASP1TX1 Input 1", "ASP2RX1");
	tinymix("ASP1TX2 Input 1", "ASP2RX2");
	tinymix("MultiMedia2 Mixer PRI_MI2S_TX", "1");
	pid = spawn("audio: tinyplay: ", play, 6, 0);
	if (pid < 0)
		return;
	spawn("audio: tinycap: ", cap, 6, 1);
	waitpid(pid, &st, 0);
	repnum("audio: tinyplay exit status: ", st);
	imon_analyse();
	tinymix("MultiMedia2 Mixer PRI_MI2S_TX", "0");
}

static void audio_test(void)
{
	char *play[] = { "/bin/tinyplay", TONE, "-D", "0", "-d", "0", NULL };
	struct scan sc = { 0 };
	unsigned long seq;
	int i, pid, st;

	budget += 16384;
	rep("==== speaker test (#155) ====");
	if (access(ADSP_FW, F_OK)) {
		rep("audio: no ADSP firmware in this image, skipped");
		return;
	}
	for (i = 0; i < AUDIO_CARD_WAIT && access("/dev/snd/pcmC0D0p", F_OK); i++)
		sleep(1);
	repnum("audio: waited for the card, s: ", i);
	rep_file("audio: cards: ", "/proc/asound/cards", 6, NULL);
	rep_file("audio: pcm: ", "/proc/asound/pcm", 10, NULL);
	sc.label = "audio log: ";
	sc.max_level = -1;
	sc.any = w_audio;
	sc.max = 60;
	seq = kmsg_scan(&sc);
	if (access("/dev/snd/pcmC0D0p", F_OK) || access("/bin/tinyplay", X_OK)) {
		rep("audio: no playback device or no tinyplay, skipped");
		return;
	}
	amp_regs("idle");
	tinymix("PRI_MI2S_RX Audio Mixer MultiMedia1", "1");
	tinymix("ASP2TX1 Input 1", "ASP1RX1");
	tinymix("ASP2TX2 Input 1", "ASP1RX2");
	tinymix("SPK PCM Source", "ASP");
	tinymix("SPK Digital PCM Volume", "817");	/* 0 dB */
	tinymix("SPK Analog PCM Volume", "10");		/* 10.5 dB */
	dapm_on("before");

	pid = spawn("audio: tinyplay: ", play, 12, 0);
	if (pid < 0) {
		repnum("audio: tinyplay spawn failed: ", pid);
		return;
	}
	sleep(1);		/* in the first beep */
	dapm_on("playing");
	amp_regs("playing");
	waitpid(pid, &st, 0);
	repnum("audio: tinyplay exit status: ", st);
	sleep(1);
	amp_regs("after");
	sc.label = "audio log after: ";
	sc.min_seq = seq;
	seq = kmsg_scan(&sc);
	rep_file("audio: pcm0p status: ", "/proc/asound/card0/pcm0p/sub0/status", 4, NULL);
	loopback_test();
	sc.label = "audio log after loopback: ";
	sc.min_seq = seq;
	seq = kmsg_scan(&sc);
	rep("==== end of speaker test ====");
}

/* "remoteprocN" whose name is "modem", or "" */
static void modem_rproc(char *dir, int len)
{
	char p[64], v[32];

	dir[0] = 0;
	for (int i = 0; i < 8; i++) {
		snprintf(p, sizeof(p), "/sys/class/remoteproc/remoteproc%d/name", i);
		if (!strcmp(value(p, v, sizeof(v)), "modem")) {
			snprintf(dir, len, "/sys/class/remoteproc/remoteproc%d", i);
			return;
		}
	}
}

static void qrtr_services(const char *when)
{
	static char *const argv[] = { "/bin/qrtr-lookup", NULL };

	rep2("qrtr services ", when, -1);
	spawn("qrtr: ", argv, 100, 1);
}

/*
 * The EFS copies hold one phone's IMEI and calibration: start the modem
 * only on that phone. stage-firmware.sh writes its serial to /efs/serial;
 * the bootloader passes the running phone's as androidboot.serialno.
 * Returns 1 on a match, else 0 with the reason in why.
 */
static int efs_is_this_phone(char *why, int len)
{
	char want[32], b[4096], *p;
	size_t n;

	value("/efs/serial", want, sizeof(want));	/* "-" if missing */
	n = strlen(want);
	if (access("/efs/serial", R_OK) || !n || want[0] == '(') {
		snprintf(why, len, "no /efs/serial");
		return 0;
	}
	read_cmdline(b, sizeof(b));
	p = strstr(b, "androidboot.serialno=");
	if (!p) {
		snprintf(why, len, "no androidboot.serialno on the command line");
		return 0;
	}
	p += strlen("androidboot.serialno=");
	if (strncmp(p, want, n) || (p[n] && p[n] != ' ' && p[n] != '\n')) {
		snprintf(why, len, "this phone is not %s, whose EFS is in the image", want);
		return 0;
	}
	return 1;
}

/*
 * Start tqftpserv and rmtfs, then the modem. rmtfs runs read-only (-r)
 * on the EFS copies in /efs (initramfs, i.e. RAM): its -r mode opens
 * them O_RDONLY into a buffer and drops writes, and without -P it never
 * looks at a block device. doha.nomodem on the command line skips it.
 */
static int modem_up(void)
{
	static char *const tftp_argv[] = { "/bin/tqftpserv", NULL };
	static char *const rmtfs_argv[] = { "/bin/rmtfs", "-r", "-v", "-o", "/efs", NULL };
	char dir[48], p[80], v[48], l[160], why[96];
	time_t start = time(NULL);
	int fd, r, i;

	rep("==== modem (#150) ====");
	if (cmdline_has("doha.nomodem")) {
		rep("modem: doha.nomodem on the command line, not starting it");
		return 0;
	}
	if (!efs_is_this_phone(why, sizeof(why))) {
		snprintf(l, sizeof(l), "modem: not starting it: %s", why);
		rep(l);
		return 0;
	}
	modem_rproc(dir, sizeof(dir));
	snprintf(l, sizeof(l), "modem: rproc %s, %s %s, %s %s", dir[0] ? dir : "(none)",
		 RMTFS_DEV, access(RMTFS_DEV, F_OK) ? "missing" : "present",
		 MODEM_FW, access(MODEM_FW, F_OK) ? "missing" : "present");
	rep(l);
	snprintf(l, sizeof(l), "modem: rmtfs region phys %s",
		 value("/sys/class/rmtfs/qcom_rmtfs_mem1/phys_addr", v, sizeof(v)));
	snprintf(l + strlen(l), sizeof(l) - strlen(l), " size %s",
		 value("/sys/class/rmtfs/qcom_rmtfs_mem1/size", v, sizeof(v)));
	rep(l);
	if (!dir[0] || access(RMTFS_DEV, F_OK) || access(MODEM_FW, F_OK) ||
	    access("/bin/rmtfs", X_OK) || access("/bin/tqftpserv", X_OK)) {
		rep("modem: something is missing, not starting it");
		return time(NULL) - start;
	}
	qrtr_services("before the modem:");

	repnum("modem: tqftpserv pid ", spawn("tqftpserv: ", tftp_argv, 120, 0));
	r = spawn("rmtfs: ", rmtfs_argv, 80, 0);
	repnum("modem: rmtfs -r -v -o /efs pid ", r);
	if (r < 0)
		return time(NULL) - start;	/* the modem would stall at its EFS */
	sleep(2);

	/* The write returns once TZ has started the image and it said ready. */
	snprintf(p, sizeof(p), "%s/state", dir);
	fd = open(p, O_WRONLY);
	r = fd < 0 ? -1 : write(fd, "start", 5);
	snprintf(l, sizeof(l), "modem: echo start > %s: %s (errno %d) after %ld s",
		 p, r == 5 ? "ok" : "failed", r == 5 ? 0 : errno, (long)(time(NULL) - start));
	rep(l);
	if (fd >= 0)
		close(fd);
	if (r != 5)
		return time(NULL) - start;	/* the kernel log says why */
	for (i = 0; i < 30; i++) {
		if (!strcmp(value(p, v, sizeof(v)), "running"))
			break;
		sleep(1);
	}
	snprintf(l, sizeof(l), "modem: state %s after %ld s", v, (long)(time(NULL) - start));
	rep(l);
	sleep(10);	/* services come up after "ready" */
	qrtr_services("10 s after the modem start:");
	return time(NULL) - start;
}

/* ---- sensors on the ADSP SSC (#156, docs/mainline/SENSORS.md) ---- */

#define SNS_TREE	"/usr/share/qcom/sm6125/Motorola/doha"
#define SNS_FASTRPC	"/dev/fastrpc-adsp"
#define SNS_BUDGET	40	/* s of ssc-list retries after hexagonrpcd starts */
#ifndef WNOHANG
#define WNOHANG		1
#endif

static const char *const w_sns[] = { "fastrpc", "arm-smmu", "remoteproc1", "adsp", "lpass",
				     "sensor", NULL };

/* ssc-list's exit status: 0 = physical sensors listed, 3 = none, 1 = no SSC answer */
static int ssc_list(const char *when)
{
	static char *const argv[] = { "/bin/ssc-list", "-t", "3000", NULL };
	int st;

	rep2("sensors: ssc-list ", when, -1);
	/* ~10 lines: one per physical sensor, the rest packed (ssc-list.c) */
	st = spawn("", argv, 30, 1);
	return st >= 0 && WIFEXITED(st) ? WEXITSTATUS(st) : 255;
}

/*
 * #225 S2 (docs/mainline/SENSORS.md, "ssc-stream and the S2 test"):
 * enable the physical sensors and log their samples, then check that the
 * SSC still lists them. Read only on the phone's side; every stream is
 * disabled by ssc-stream on exit. Its own report budget, as the daemons.
 */
static void ssc_stream_test(void)
{
	static char *const v[] = { "/bin/ssc-stream", "-V", NULL };
	static char *const imu[] = { "/bin/ssc-stream", "-n", "20", "accel", "gyro", "mag", NULL };
	static char *const lp[] = { "/bin/ssc-stream", "-d", "6", "ambient_light", "proximity", NULL };
	static char *const all[] = { "/bin/ssc-stream", "-a", "-n", "5", "accel", "proximity", NULL };
	static char *const r50[] = { "/bin/ssc-stream", "-n", "50", "-r", "100", "accel", NULL };
	static char *const *const steps[] = { v, imu, lp, all, r50, NULL };
	char l[80];
	long b = budget;

	rep("==== ssc-stream (#225 S2) ====");
	budget = 24576;
	for (int i = 0; steps[i]; i++) {
		int st;

		rep2("ssc-stream: step ", steps[i][1], -1);
		spawn_timeout = 40;	/* -d is 10 s by default; a stuck poll must not stop the reboot */
		st = spawn("ssc-stream: ", steps[i], 160, 1);
		spawn_timeout = 0;
		snprintf(l, sizeof(l), "ssc-stream: step %d exit %d signal %d", i + 1,
			 st >= 0 && WIFEXITED(st) ? WEXITSTATUS(st) : -1,
			 st >= 0 && WIFSIGNALED(st) ? WTERMSIG(st) : 0);
		rep(l);
	}
	ssc_list("after ssc-stream:");
	budget = b;
}

/* soc0 as hexagonrpcd serves it (the tree's shim) next to mainline's debugfs numbers */
static void sns_soc0(void)
{
	static const char *const shim[] = { "hw_platform", "platform_subtype",
					    "platform_subtype_id", "platform_version",
					    "soc_id", "revision", NULL };
	static const char *const dbg[] = { "hardware_platform", "hardware_platform_subtype",
					   "platform_version", NULL };
	char p[120], v[40], l[400];
	int n = snprintf(l, sizeof(l), "sensors: soc0 shim:");

	for (int i = 0; shim[i] && n < (int)sizeof(l); i++) {
		snprintf(p, sizeof(p), SNS_TREE "/socinfo/%s", shim[i]);
		n += snprintf(l + n, sizeof(l) - n, " %s=%s", shim[i], value(p, v, sizeof(v)));
	}
	rep(l);
	n = snprintf(l, sizeof(l), "sensors: mainline debugfs qcom_socinfo:");
	for (int i = 0; dbg[i] && n < (int)sizeof(l); i++) {
		snprintf(p, sizeof(p), "/sys/kernel/debug/qcom_socinfo/%s", dbg[i]);
		n += snprintf(l + n, sizeof(l) - n, " %s=%s", dbg[i], value(p, v, sizeof(v)));
	}
	rep(l);
}

/*
 * Serve the sensors PD its registry and config (hexagonrpcd -s, FastRPC
 * INIT_ATTACH_SNS) and ask the SSC (QMI service 400) for its sensors
 * before and after. Read only: hexagonrpcd serves the tree read only, and
 * ssc-list only looks sensors up and reads their attributes. The
 * registry in the tree is one phone's calibration; on another phone it
 * still runs (nothing is written), and the report says so.
 * doha.nosensors on the command line skips it. Returns the seconds used.
 */
static int sensors_up(unsigned long since)
{
	char dev[40], p[80], v[48], l[200];
	char *hargv[] = { "/bin/hexagonrpcd", "-f", dev, "-d", "adsp", "-s", "-R", SNS_TREE, NULL };
	time_t start = time(NULL), hstart;
	int pid, st, r = 255, i;

	rep("==== sensors (#156) ====");
	if (cmdline_has("doha.nosensors")) {
		rep("sensors: doha.nosensors on the command line, skipped");
		return 0;
	}
	for (i = 0; i < 8; i++) {
		snprintf(p, sizeof(p), "/sys/class/remoteproc/remoteproc%d/name", i);
		if (!strcmp(value(p, v, sizeof(v)), "adsp"))
			break;
	}
	snprintf(p, sizeof(p), "/sys/class/remoteproc/remoteproc%d/state", i);
	snprintf(l, sizeof(l), "sensors: adsp %s, %s %s, %s %s, tree %s", i < 8 ? value(p, v, sizeof(v)) : "(no rproc)",
		 SNS_FASTRPC, access(SNS_FASTRPC, F_OK) ? "missing" : "present",
		 SNS_FASTRPC "-secure", access(SNS_FASTRPC "-secure", F_OK) ? "missing" : "present",
		 access(SNS_TREE "/sensors/sns_reg.conf", R_OK) ? "missing" : "present");
	rep(l);
	if (!access(SNS_TREE "/serial", R_OK)) {
		char want[32], b[4096], *q;
		size_t n;

		value(SNS_TREE "/serial", want, sizeof(want));
		n = strlen(want);
		read_cmdline(b, sizeof(b));
		q = strstr(b, "androidboot.serialno=");
		if (q)
			q += strlen("androidboot.serialno=");
		snprintf(l, sizeof(l), "sensors: registry from %s; this phone %s", want,
			 q && n && want[0] != '(' && !strncmp(q, want, n) &&
			 (!q[n] || q[n] == ' ' || q[n] == '\n') ? "is that phone" :
			 "is another one or unknown (its own calibration is not in the image)");
		rep(l);
	}
	sns_soc0();
	if (access("/bin/hexagonrpcd", X_OK) || access("/bin/ssc-list", X_OK) ||
	    access(SNS_TREE "/sensors/sns_reg.conf", R_OK)) {
		rep("sensors: hexagonrpcd, ssc-list or the tree is missing, not starting");
		return time(NULL) - start;
	}

	/* Before: does the SSC answer without its registry? */
	ssc_list("before hexagonrpcd:");

	/* -secure only if the plain node is missing or the attach fails */
	for (i = 0; i < 2; i++) {
		snprintf(dev, sizeof(dev), "%s%s", SNS_FASTRPC, i ? "-secure" : "");
		if (access(dev, F_OK))
			continue;
		log_every = 100;
		pid = spawn("hexagonrpcd: ", hargv, 120, 0);
		log_every = 500;
		snprintf(l, sizeof(l), "sensors: hexagonrpcd -f %s -d adsp -s -R " SNS_TREE ": pid %d", dev, pid);
		rep(l);
		if (pid < 0)
			continue;
		sleep(2);
		if (waitpid(pid, &st, WNOHANG) == pid) {
			snprintf(l, sizeof(l), "sensors: hexagonrpcd exited (status 0x%x)", st);
			rep(l);
			continue;
		}
		break;
	}
	if (i == 2) {
		rep("sensors: no hexagonrpcd running, giving up");
		return time(NULL) - start;
	}

	/* The sensors PD reads its registry, then the drivers probe */
	hstart = time(NULL) - 2;	/* the liveness check above slept 2 s */
	for (int t = 0; time(NULL) - hstart < SNS_BUDGET; t++) {
		sleep(t ? 10 : 5);
		snprintf(l, sizeof(l), "%ld s after hexagonrpcd:", (long)(time(NULL) - hstart));
		r = ssc_list(l);
		if (!r)
			break;
	}
	snprintf(l, sizeof(l), "sensors: %s after %ld s", r ? "no physical sensor listed" : "sensor list received",
		 (long)(time(NULL) - start));
	rep(l);
	if (!r && !access("/bin/ssc-stream", X_OK))
		ssc_stream_test();
	{
		struct scan sc = { .label = "sensors log: ", .min_seq = since, .max_level = -1,
				   .any = w_sns, .max = 30 };

		kmsg_scan(&sc);
	}
	return time(NULL) - start;
}

/* ---- Wi-Fi (#151, docs/mainline/WIFI.md) ---- */

#include <linux/netlink.h>
#include <linux/genetlink.h>
#include <linux/nl80211.h>
#include <linux/sockios.h>

/*
 * ath10k snoc registers wlan0 once the modem's WLAN PD answers on WLFW
 * (QRTR service 69) and has taken the board data. wifi_up() waits for
 * it, brings it up (SIOCSIFFLAGS, which starts the WLAN firmware) and
 * runs one nl80211 scan, as "ip link set wlan0 up; iw wlan0 scan" would.
 * It never associates: no network is configured and no credentials are
 * in the image. Only counts, bands and channels are reported, no SSIDs
 * or BSSIDs: those are the neighbours'.
 */
#define WIFI_IF		"wlan0"
#define WIFI_WAIT	30	/* s for wlan0 after the modem start */
#define WIFI_BUDGET	75	/* s for all of wifi_up(); scans aren't retried past it */
#define NL_AF_NETLINK	16
#define NL_SOL_NETLINK	270
#define NL_ADD_MEMBERSHIP	1
#define NL_DATA(a)	((char *)(a) + NLA_HDRLEN)

/* no plain "wlan": it would catch the boot-time wlan_msa_mem lines */
static const char *const w_wifi[] = { "ath10k", "wlan_process", "wlan0", "wlfw", "WLFW",
				      "c800000.wifi", "cfg80211", "phy0", NULL };
static char nlb[32768];		/* netlink replies; scan dumps fill several KB per read */
static unsigned int nl_seq;

/* Start a generic netlink message in m (header and genl header only). */
static void genl_msg(struct nlmsghdr *m, uint16_t family, uint8_t cmd, uint16_t flags)
{
	struct genlmsghdr *g = NLMSG_DATA(m);

	memset(m, 0, NLMSG_HDRLEN + GENL_HDRLEN);
	m->nlmsg_len = NLMSG_HDRLEN + GENL_HDRLEN;
	m->nlmsg_type = family;
	m->nlmsg_flags = NLM_F_REQUEST | flags;
	m->nlmsg_seq = ++nl_seq;
	g->cmd = cmd;
	g->version = 1;
}

static void nla_add(struct nlmsghdr *m, uint16_t type, const void *d, int len)
{
	struct nlattr *a = (struct nlattr *)((char *)m + NLMSG_ALIGN(m->nlmsg_len));

	a->nla_type = type;
	a->nla_len = NLA_HDRLEN + len;
	memcpy(NL_DATA(a), d, len);
	m->nlmsg_len = NLMSG_ALIGN(m->nlmsg_len) + NLA_ALIGN(a->nla_len);
}

/* Attribute of type t among the attributes in [p, p + len), or NULL. */
static struct nlattr *nla_get(void *p, int len, int t)
{
	struct nlattr *a = p;

	while (len >= NLA_HDRLEN && a->nla_len >= NLA_HDRLEN && a->nla_len <= len) {
		if ((a->nla_type & NLA_TYPE_MASK) == t)
			return a;
		len -= NLA_ALIGN(a->nla_len);
		a = (struct nlattr *)((char *)a + NLA_ALIGN(a->nla_len));
	}
	return NULL;
}

/* One read with a timeout: bytes, or -errno (-ETIMEDOUT). */
static int nl_read(int s, int ms)
{
	struct pollfd pfd = { .fd = s, .events = POLLIN };
	int n;

	if (poll(&pfd, 1, ms) <= 0)
		return -ETIMEDOUT;
	n = read(s, nlb, sizeof(nlb));
	return n < 0 ? -errno : n;
}

/*
 * nl80211's family id and its "scan" multicast group (CTRL_CMD_GETFAMILY).
 * Returns the family id, or -errno.
 */
static int nl80211_family(int s, uint32_t *scan_grp)
{
	char b[128];
	struct nlmsghdr *m = (struct nlmsghdr *)b;
	int n;

	genl_msg(m, GENL_ID_CTRL, CTRL_CMD_GETFAMILY, 0);
	nla_add(m, CTRL_ATTR_FAMILY_NAME, "nl80211", 8);
	if (write(s, m, m->nlmsg_len) < 0)
		return -errno;
	while ((n = nl_read(s, 2000)) > 0) {
		struct nlmsghdr *r = (struct nlmsghdr *)nlb;
		struct nlattr *id, *grps, *g;
		int alen, glen;

		if (!NLMSG_OK(r, n) || r->nlmsg_seq != m->nlmsg_seq)
			continue;
		if (r->nlmsg_type == NLMSG_ERROR)
			return ((struct nlmsgerr *)NLMSG_DATA(r))->error ?: -ENOENT;
		alen = r->nlmsg_len - NLMSG_HDRLEN - GENL_HDRLEN;
		id = nla_get((char *)NLMSG_DATA(r) + GENL_HDRLEN, alen, CTRL_ATTR_FAMILY_ID);
		grps = nla_get((char *)NLMSG_DATA(r) + GENL_HDRLEN, alen, CTRL_ATTR_MCAST_GROUPS);
		if (!id)
			return -ENOENT;
		*scan_grp = 0;
		/* a list of nested groups, each with a name and an id */
		for (g = grps ? (struct nlattr *)NL_DATA(grps) : NULL,
		     glen = grps ? grps->nla_len - NLA_HDRLEN : 0;
		     g && glen >= NLA_HDRLEN && g->nla_len >= NLA_HDRLEN && g->nla_len <= glen;
		     glen -= NLA_ALIGN(g->nla_len), g = (struct nlattr *)((char *)g + NLA_ALIGN(g->nla_len))) {
			struct nlattr *nm = nla_get(NL_DATA(g), g->nla_len - NLA_HDRLEN, CTRL_ATTR_MCAST_GRP_NAME);
			struct nlattr *gi = nla_get(NL_DATA(g), g->nla_len - NLA_HDRLEN, CTRL_ATTR_MCAST_GRP_ID);

			if (nm && gi && !strcmp(NL_DATA(nm), "scan"))
				memcpy(scan_grp, NL_DATA(gi), 4);
		}
		return *(uint16_t *)NL_DATA(id);
	}
	return n < 0 ? n : -EIO;
}

/*
 * Trigger a scan on ifindex and wait for its end (NEW_SCAN_RESULTS or
 * SCAN_ABORTED on the "scan" group). Returns 0 when results are ready,
 * 1 if aborted, or -errno (the trigger's own error, or -ETIMEDOUT).
 */
static int nl80211_scan(int s, int fam, uint32_t ifindex)
{
	/* one wildcard SSID (an empty attribute): an active scan, as iw's */
	static const struct nlattr wildcard = { .nla_len = NLA_HDRLEN, .nla_type = 1 };
	char b[64];
	struct nlmsghdr *m = (struct nlmsghdr *)b;
	time_t end = time(NULL) + 20;
	int n;

	genl_msg(m, fam, NL80211_CMD_TRIGGER_SCAN, NLM_F_ACK);
	nla_add(m, NL80211_ATTR_IFINDEX, &ifindex, 4);
	/* without NL80211_ATTR_SCAN_SSIDS the scan would be passive only */
	nla_add(m, NL80211_ATTR_SCAN_SSIDS, &wildcard, sizeof(wildcard));
	if (write(s, m, m->nlmsg_len) < 0)
		return -errno;
	while (time(NULL) < end) {
		struct nlmsghdr *r;

		n = nl_read(s, 1000);
		if (n == -ETIMEDOUT)
			continue;
		if (n < 0)
			return n;
		for (r = (struct nlmsghdr *)nlb; NLMSG_OK(r, n); r = NLMSG_NEXT(r, n)) {
			struct genlmsghdr *g = NLMSG_DATA(r);

			if (r->nlmsg_type == NLMSG_ERROR) {
				int e = ((struct nlmsgerr *)NLMSG_DATA(r))->error;

				if (r->nlmsg_seq == m->nlmsg_seq && e)
					return e;	/* the trigger failed */
				continue;
			}
			if (r->nlmsg_type != fam)
				continue;
			if (g->cmd == NL80211_CMD_NEW_SCAN_RESULTS)
				return 0;
			if (g->cmd == NL80211_CMD_SCAN_ABORTED)
				return 1;
		}
	}
	return -ETIMEDOUT;
}

/*
 * Dump the scan results (NL80211_CMD_GET_SCAN) and report counts only:
 * BSSes per band, hidden SSIDs, strongest signal, BSSes per channel.
 */
static void nl80211_results(int s, int fam, uint32_t ifindex)
{
	char b[64], l[LINE_MAX_LEN], ch[LINE_MAX_LEN] = "";
	struct nlmsghdr *m = (struct nlmsghdr *)b;
	int n, total = 0, b24 = 0, b5 = 0, b6 = 0, hidden = 0, no_ie = 0, done = 0;
	int best = 0, have_sig = 0;
	static uint16_t freqs[96];
	static uint8_t cnt[96];
	int nf = 0, i;

	genl_msg(m, fam, NL80211_CMD_GET_SCAN, NLM_F_DUMP);
	nla_add(m, NL80211_ATTR_IFINDEX, &ifindex, 4);
	if (write(s, m, m->nlmsg_len) < 0) {
		repnum("wifi: GET_SCAN write failed, errno ", errno);
		return;
	}
	while (!done && (n = nl_read(s, 3000)) > 0) {
		struct nlmsghdr *r;

		for (r = (struct nlmsghdr *)nlb; NLMSG_OK(r, n); r = NLMSG_NEXT(r, n)) {
			struct nlattr *bss, *f, *sig, *ies;
			int alen, freq, ssid_len = -1;

			if (r->nlmsg_seq != m->nlmsg_seq)
				continue;	/* a scan event, not our dump */
			if (r->nlmsg_type == NLMSG_DONE) {
				done = 1;
				break;
			}
			if (r->nlmsg_type == NLMSG_ERROR) {
				repnum("wifi: GET_SCAN error ", ((struct nlmsgerr *)NLMSG_DATA(r))->error);
				done = 1;
				break;
			}
			alen = r->nlmsg_len - NLMSG_HDRLEN - GENL_HDRLEN;
			bss = nla_get((char *)NLMSG_DATA(r) + GENL_HDRLEN, alen, NL80211_ATTR_BSS);
			if (!bss)
				continue;
			f = nla_get(NL_DATA(bss), bss->nla_len - NLA_HDRLEN, NL80211_BSS_FREQUENCY);
			sig = nla_get(NL_DATA(bss), bss->nla_len - NLA_HDRLEN, NL80211_BSS_SIGNAL_MBM);
			ies = nla_get(NL_DATA(bss), bss->nla_len - NLA_HDRLEN, NL80211_BSS_INFORMATION_ELEMENTS);
			freq = f ? *(uint32_t *)NL_DATA(f) : 0;
			total++;
			if (freq >= 5925)
				b6++;
			else if (freq >= 4900)
				b5++;
			else if (freq)
				b24++;
			if (sig && (!have_sig || *(int32_t *)NL_DATA(sig) / 100 > best)) {
				best = *(int32_t *)NL_DATA(sig) / 100;
				have_sig = 1;
			}
			if (ies) {	/* SSID element (id 0): length only */
				uint8_t *e = (uint8_t *)NL_DATA(ies);
				int elen = ies->nla_len - NLA_HDRLEN, k;

				for (k = 0; k + 2 <= elen && k + 2 + e[k + 1] <= elen; k += 2 + e[k + 1]) {
					if (e[k] == 0) {
						int z = 0;

						for (int j = 0; j < e[k + 1]; j++)
							z += e[k + 2 + j] == 0;
						ssid_len = z == e[k + 1] ? 0 : e[k + 1];
						break;
					}
				}
			}
			if (ssid_len == 0)
				hidden++;
			else if (ssid_len < 0)
				no_ie++;	/* no IEs or no SSID element */
			for (i = 0; i < nf && freqs[i] != freq; i++)
				;
			if (i == nf && nf < 96) {
				freqs[nf] = freq;
				cnt[nf++] = 0;
			}
			if (i < nf && cnt[i] < 255)
				cnt[i]++;
		}
	}
	snprintf(l, sizeof(l), "wifi: scan results: %d BSS(es): %d at 2.4 GHz, %d at 5 GHz, %d at 6 GHz; "
		 "%d hidden, %d without SSID element; ", total, b24, b5, b6, hidden, no_ie);
	if (have_sig)
		snprintf(l + strlen(l), sizeof(l) - strlen(l), "strongest %d dBm", best);
	else
		snprintf(l + strlen(l), sizeof(l) - strlen(l), "no signal values");
	if (!done)
		snprintf(l + strlen(l), sizeof(l) - strlen(l), " (dump incomplete)");
	rep(l);
	for (i = 0; i < nf; i++) {	/* "MHz:count" pairs, in the order seen */
		int k = strlen(ch);

		if (k > (int)sizeof(ch) - 12) {
			rep2("wifi: channels (MHz:BSSes) ", ch, -1);
			ch[0] = 0;
			k = 0;
		}
		snprintf(ch + k, sizeof(ch) - k, "%s%u:%u", k ? " " : "", freqs[i], cnt[i]);
	}
	if (ch[0])
		rep2("wifi: channels (MHz:BSSes) ", ch, -1);
}

/* SIOCGIFFLAGS/SIOCSIFFLAGS: struct ifreq is 40 bytes on arm64. */
struct wifi_ifreq {
	char name[16];
	short flags;
	char pad[22];
};

static int wifi_set_up(int up)
{
	struct wifi_ifreq r = { WIFI_IF };
	int s = syscall(__NR_socket, 2 /* AF_INET */, 2 /* SOCK_DGRAM */ | O_CLOEXEC, 0), e = 0;

	if (s < 0)
		return -errno;
	if (ioctl(s, SIOCGIFFLAGS, &r) < 0)
		e = -errno;
	if (!e) {
		r.flags = up ? r.flags | 1 : r.flags & ~1;	/* IFF_UP */
		if (ioctl(s, SIOCSIFFLAGS, &r) < 0)
			e = -errno;
	}
	close(s);
	return e;
}

static void wifi_up(void)
{
	char dir[48], p[80], v[48], l[160];
	struct scan sc = { .label = "wifi log: ", .max_level = -1, .any = w_wifi, .max = 40 };
	uint32_t ifindex, scan_grp = 0;
	time_t start = time(NULL);
	int i, s, fam, r;

	rep("==== Wi-Fi (#151) ====");
	modem_rproc(dir, sizeof(dir));
	snprintf(p, sizeof(p), "%s/state", dir);
	if (!dir[0] || strcmp(value(p, v, sizeof(v)), "running")) {
		snprintf(l, sizeof(l), "wifi: the modem is not running (state %s; its WLAN PD runs "
			 "the firmware), skipping", dir[0] ? v : "-");
		rep(l);
		kmsg_scan(&sc);	/* e.g. a crash loop after the board data */
		return;
	}
	for (i = 0; i < WIFI_WAIT && access("/sys/class/net/" WIFI_IF, F_OK); i++)
		sleep(1);
	snprintf(l, sizeof(l), "wifi: %s %s after %ld s", WIFI_IF,
		 access("/sys/class/net/" WIFI_IF, F_OK) ? "missing" : "present",
		 (long)(time(NULL) - start));
	rep(l);
	rep_dir("net:", "/sys/class/net");
	rep_dir("ieee80211:", "/sys/class/ieee80211");
	if (access("/sys/class/net/" WIFI_IF, F_OK)) {
		kmsg_scan(&sc);
		return;
	}
	ifindex = atoi(value("/sys/class/net/" WIFI_IF "/ifindex", v, sizeof(v)));

	r = wifi_set_up(1);
	repnum("wifi: " WIFI_IF " up (SIOCSIFFLAGS IFF_UP), errno ", -r);
	sleep(2);
	snprintf(l, sizeof(l), "wifi: operstate %s, flags %s",
		 value("/sys/class/net/" WIFI_IF "/operstate", v, sizeof(v)),
		 value("/sys/class/net/" WIFI_IF "/flags", p, sizeof(p)));
	rep(l);

	s = syscall(__NR_socket, NL_AF_NETLINK, 3 /* SOCK_RAW */ | O_CLOEXEC, NETLINK_GENERIC);
	if (s < 0) {
		repnum("wifi: netlink socket failed, errno ", errno);
		goto log;
	}
	fam = nl80211_family(s, &scan_grp);
	snprintf(l, sizeof(l), "wifi: nl80211 family %d, scan group %u", fam, scan_grp);
	rep(l);
	if (fam < 0 || !scan_grp)
		goto out;
	if (syscall(__NR_setsockopt, s, NL_SOL_NETLINK, NL_ADD_MEMBERSHIP, &scan_grp, 4) < 0) {
		repnum("wifi: joining the scan group failed, errno ", errno);
		goto out;
	}
	for (i = 0; i < 3; i++) {	/* -EBUSY right after the up */
		time_t t0 = time(NULL);

		r = nl80211_scan(s, fam, ifindex);
		snprintf(l, sizeof(l), "wifi: scan %d: %s (%d) after %ld s", i + 1,
			 r == 0 ? "done" : r == 1 ? "aborted" : "failed", r, (long)(time(NULL) - t0));
		rep(l);
		if ((r != -EBUSY && r != 1) || time(NULL) - start > WIFI_BUDGET - 25)
			break;
		sleep(2);
	}
	if (r == 0)
		nl80211_results(s, fam, ifindex);
out:
	close(s);
log:
	repnum("wifi: " WIFI_IF " down, errno ", -wifi_set_up(0));
	kmsg_scan(&sc);
}

/* ---- boot 1: USB ACM gadget with the kernel log ---- */

static void put(const char *path, const char *val)
{
	int fd = open(path, O_WRONLY);

	if (fd < 0) {
		out("init: cannot open ");
		out(path);
		out("\n");
		return;
	}
	if (write(fd, val, strlen(val)) < 0) {
		out("init: write failed: ");
		out(path);
		out("\n");
	}
	close(fd);
}

/* Return the first UDC name. */
static void first_udc(char *first, int firstlen)
{
	struct dirent ent, *res;
	DIR *d = opendir("/sys/class/udc");

	if (!d)
		return;
	while (readdir_r(d, &ent, &res) == 0 && res) {
		if (ent.d_name[0] == '.')
			continue;
		if (!first[0] && (int)strlen(ent.d_name) < firstlen)
			strcpy(first, ent.d_name);
	}
	closedir(d);
}

static void gadget(const char *udc, const char *product, const char *serial)
{
	const char *g = "/config/usb_gadget/doha";

	if (!udc[0]) {
		rep("init: no UDC, no USB gadget");
		return;
	}
	mkdir(g, 0755);
	put("/config/usb_gadget/doha/idVendor", "0x1d6b");
	put("/config/usb_gadget/doha/idProduct", "0x0104");
	mkdir("/config/usb_gadget/doha/strings/0x409", 0755);
	put("/config/usb_gadget/doha/strings/0x409/manufacturer", "doha mainline");
	put("/config/usb_gadget/doha/strings/0x409/product", product);
	put("/config/usb_gadget/doha/strings/0x409/serialnumber", serial);
	mkdir("/config/usb_gadget/doha/configs/c.1", 0755);
	mkdir("/config/usb_gadget/doha/functions/acm.usb0", 0755);
	symlink("/config/usb_gadget/doha/functions/acm.usb0",
		"/config/usb_gadget/doha/configs/c.1/acm.usb0");
	put("/config/usb_gadget/doha/UDC", udc);
	rep2("init: ACM gadget bound to ", udc, -1);
}

/* set when /dev/console didn't open: the kernel log then has no console */
static int no_console;

/*
 * Child: copy /dev/kmsg records to the ACM port; drop them if nobody reads.
 * Without a kernel console, also copy the message text to the first VT.
 */
static void kmsg_pump(void)
{
	char buf[1024];
	int in = open("/dev/kmsg", O_RDONLY);
	int tty = -1, vt = -1;
	ssize_t n;
	char *msg;

	if (in < 0)
		exit(1);
	if (no_console)
		vt = open("/dev/tty1", O_WRONLY | O_NOCTTY | O_NONBLOCK);
	for (;;) {
		n = read(in, buf, sizeof(buf) - 1);
		if (n < 0)
			continue;
		/* the screen gets the message text only, without the record header */
		buf[n] = 0;
		msg = strchr(buf, ';');
		if (vt >= 0 && msg) {
			char *end = strchr(msg + 1, '\n');

			write(vt, msg + 1, end ? end - msg : strlen(msg + 1));
		}
		if (tty < 0)
			tty = open("/dev/ttyGS0", O_WRONLY | O_NOCTTY | O_NONBLOCK);
		if (tty >= 0 && write(tty, buf, n) < 0) {
			close(tty);
			tty = -1;
		}
	}
}

/*
 * Child: log touches on the touchscreen (boot 6). Finds the input device
 * whose name contains "Touchscreen", then writes one kernel log line per
 * finger down/up with the last reported position, at most 100 lines.
 */
struct ev {
	long sec, usec;
	unsigned short type, code;
	int value;
};

static void touch_log(void)
{
	char path[64], name[96], line[120];
	int fd = -1, x = -1, y = -1, lines = 0, i, n;
	struct ev e;

	for (int tries = 0; fd < 0 && tries < 60; tries++) {
		for (i = 0; i < 16 && fd < 0; i++) {
			snprintf(path, sizeof(path), "/sys/class/input/event%d/device/name", i);
			int nf = open(path, O_RDONLY);

			if (nf < 0)
				continue;
			n = read(nf, name, sizeof(name) - 1);
			close(nf);
			if (n <= 0)
				continue;
			name[n] = 0;
			if (strstr(name, "Touchscreen")) {
				snprintf(path, sizeof(path), "/dev/input/event%d", i);
				fd = open(path, O_RDONLY);
			}
		}
		if (fd < 0)
			sleep(1);
	}
	if (fd < 0) {
		note("doha6: touch: no touchscreen input device");
		exit(0);
	}
	snprintf(line, sizeof(line), "doha6: touch: reading %s, touch the screen", path);
	note(line);
	while (lines < 100 && read(fd, &e, sizeof(e)) == sizeof(e)) {
		if (e.type == 3 && e.code == 0x35)		/* ABS_MT_POSITION_X */
			x = e.value;
		else if (e.type == 3 && e.code == 0x36)		/* ABS_MT_POSITION_Y */
			y = e.value;
		else if (e.type == 1 && e.code == 0x14a) {	/* BTN_TOUCH */
			snprintf(line, sizeof(line), "doha6: touch %s x=%d y=%d",
				 e.value ? "down" : "up", x, y);
			note(line);
			lines++;
		}
	}
	exit(0);
}

/*
 * ---- panel blank/unblank with the PMI632 LCDB (#154, docs/mainline/LCDB.md) ----
 * Only with doha.blanktest on the command line. Blanks and unblanks the
 * panel through fbdev (DPMS off/on: panel unprepare/prepare, so the
 * LCDB bias goes off and on), and logs the LCDB registers straight from
 * the PMIC (regmap debugfs of SPMI slave 3, read only), the regulator
 * state and a DCS brightness read-back after each step.
 */
#define LCDB_BASE	0xec00
#define FB_BLANK	"/sys/class/graphics/fb0/blank"

static int lcdb_regmap_open(void)
{
	char p[96];
	int fd = open("/sys/kernel/debug/regmap/0-03/registers", O_RDONLY);

	if (fd >= 0)
		return fd;
	for (int c = 1; c < 4 && fd < 0; c++) {
		snprintf(p, sizeof(p), "/sys/kernel/debug/regmap/%d-03/registers", c);
		fd = open(p, O_RDONLY);
	}
	return fd;
}

/* "ec46: 80\n": 4 hex digits of address, 2 of value, 9 bytes per line */
static int lcdb_reg(int fd, unsigned int off)
{
	unsigned int reg = LCDB_BASE + off;
	char b[10];

	if (lseek(fd, (off_t)reg * 9, SEEK_SET) < 0 || read(fd, b, 9) != 9)
		return -1;
	b[9] = 0;
	if (strtoul(b, NULL, 16) != reg || b[4] != ':')
		return -2;
	return strtoul(b + 6, NULL, 16);
}

static int lcdb_mv(int sel)
{
	sel &= 0x1f;
	return sel < 10 ? 4000 + sel * 100 : 4950 + (sel - 10) * 50;
}

static void lcdb_regulator(const char *name, char *out, int len)
{
	char p[96], v[48], st[16], uv[16];

	snprintf(out, len, "%s ?", name);
	for (int i = 0; i < 200; i++) {
		snprintf(p, sizeof(p), "/sys/class/regulator/regulator.%d/name", i);
		if (strcmp(value(p, v, sizeof(v)), name))
			continue;
		snprintf(p, sizeof(p), "/sys/class/regulator/regulator.%d/state", i);
		value(p, st, sizeof(st));
		snprintf(p, sizeof(p), "/sys/class/regulator/regulator.%d/microvolts", i);
		value(p, uv, sizeof(uv));
		snprintf(out, len, "%s %s %s uV", name, st, uv);
		return;
	}
}

static void lcdb_state(const char *when)
{
	char l[200], ldo[48], ncp[48], bl[16] = "-", p[96];
	int fd = lcdb_regmap_open();
	int en, rt, sts1, lv, nv, bv, pd, type;

	if (fd < 0) {
		snprintf(l, sizeof(l), "lcdb %s: no regmap debugfs for SPMI slave 3", when);
		note(l);
		return;
	}
	type = lcdb_reg(fd, 0x04);
	en = lcdb_reg(fd, 0x46);
	rt = lcdb_reg(fd, 0x10);
	sts1 = lcdb_reg(fd, 0x08);
	lv = lcdb_reg(fd, 0x71);
	nv = lcdb_reg(fd, 0x81);
	bv = lcdb_reg(fd, 0x41);
	pd = lcdb_reg(fd, 0x79);
	close(fd);
	lcdb_regulator("lcdb_ldo", ldo, sizeof(ldo));
	lcdb_regulator("lcdb_ncp", ncp, sizeof(ncp));
	/* actual_brightness is a DCS read from the panel over DSI */
	{
		struct dirent ent, *res;
		DIR *d = opendir("/sys/class/backlight");

		while (d && readdir_r(d, &ent, &res) == 0 && res) {
			if (ent.d_name[0] == '.')
				continue;
			snprintf(p, sizeof(p), "/sys/class/backlight/%s/actual_brightness",
				 ent.d_name);
			value(p, bl, sizeof(bl));
			break;
		}
		if (d)
			closedir(d);
	}
	snprintf(l, sizeof(l),
		 "lcdb %s: type %#x EN %#04x RT_STS %#04x STS1 %#04x LDO %#04x %d mV NCP %#04x -%d mV BST %#04x %d mV FORCE_PD %#04x",
		 when, type, en, rt, sts1, lv, lcdb_mv(lv), nv, lcdb_mv(nv), bv,
		 4700 + (bv & 0x3f) * 25, pd);
	note(l);
	snprintf(l, sizeof(l), "lcdb %s: %s, %s, backlight actual %s", when, ldo, ncp, bl);
	note(l);
}

/* Write FB_BLANK; report a failure, so it isn't mistaken for an LCDB fault */
static int fb_blank(const char *v)
{
	int fd = open(FB_BLANK, O_WRONLY), ok;
	char l[80];

	ok = fd >= 0 && write(fd, v, strlen(v)) == (ssize_t)strlen(v);
	if (fd >= 0)
		close(fd);
	if (!ok) {
		snprintf(l, sizeof(l), "lcdb: writing %s to %s failed (errno %d)", v, FB_BLANK, errno);
		note(l);
	}
	return ok;
}

/* Returns the last kernel log sequence number seen. */
static unsigned long blank_test(unsigned long since)
{
	static const char *const w_blank[] = { "dsi", "DSI", "dpu", "DPU", "panel", "lcdb",
		"underrun", "regulator", "vsp", "vsn", "mdss", NULL };
	struct scan sc = { 0 };
	char w[32];

	note("==== blank test (#154): DPMS off/on through fbdev ====");
	lcdb_state("before");
	for (int c = 1; c <= 3; c++) {
		if (!fb_blank("4"))	/* FB_BLANK_POWERDOWN */
			break;
		sleep(3);
		snprintf(w, sizeof(w), "blanked %d", c);
		lcdb_state(w);
		fb_blank("0");		/* FB_BLANK_UNBLANK */
		sleep(3);
		snprintf(w, sizeof(w), "unblanked %d", c);
		lcdb_state(w);
	}
	sc.label = "blank log: ";
	sc.min_seq = since;
	sc.max_level = 4;
	sc.any = w_blank;
	sc.max = 40;
	since = kmsg_scan(&sc);
	note("==== end of blank test ====");
	return since;
}

/*
 * #153: PMI632 type-C and charger check (doha.chgtest), read only.
 * Dumps the charger's CHGR, DCDC, BATIF and USBIN peripherals
 * (0x1000-0x13ff) and the type-C block (0x1500-0x15ff) of SPMI slave 2
 * through regmap debugfs at /init (dump A), loads the charger module,
 * reads every power supply property a few times, dumps again (B) and
 * reports which registers changed. It never writes a charger or type-C
 * register and never touches charge_control, so charging stays as the
 * bootloader left it. (ADC readings, here and through the driver, start
 * ADC5 conversions, i.e. write the ADC peripheral at 0x3100, which the
 * dumps don't cover.) docs/mainline/PMI632-CHARGER.md.
 */
#define CHG_DUMP_BASE	0x1000
#define CHG_DUMP_LEN	0x600
#define CHG_MODULE	"/lib/modules/qcom_pmi632_charger.ko"

static short chg_a[CHG_DUMP_LEN], chg_a2[CHG_DUMP_LEN], chg_b[CHG_DUMP_LEN];
static char chg_raw[0x100 * 9 + 1];

static int chg_skip(unsigned int reg)
{
	return reg >= 0x1400 && reg < 0x1500;	/* no DCIN on PMI632 */
}

static int chg_regmap_open(void)
{
	char p[96];
	int fd = open("/sys/kernel/debug/regmap/0-02/registers", O_RDONLY);

	for (int c = 1; c < 4 && fd < 0; c++) {
		snprintf(p, sizeof(p), "/sys/kernel/debug/regmap/%d-02/registers", c);
		fd = open(p, O_RDONLY);
	}
	return fd;
}

/* One 256-register peripheral range; "1000: xx\n" lines, 9 bytes each */
static void chg_dump_page(int fd, unsigned int start, short *d)
{
	int n = 0, r;

	for (int i = 0; i < 0x100; i++)
		d[i] = -1;
	if (lseek(fd, (off_t)start * 9, SEEK_SET) < 0)
		return;
	while (n < 0x100 * 9 && (r = read(fd, chg_raw + n, 0x100 * 9 - n)) > 0)
		n += r;
	for (int i = 0; i + 1 <= n / 9; i++) {
		char *l = chg_raw + i * 9;

		l[8] = 0;
		if (l[4] != ':' || strtoul(l, NULL, 16) != start + i)
			break;
		/* regmap debugfs prints "XX" for a failed read: keep -1 */
		if (!isxdigit((unsigned char)l[6]) || !isxdigit((unsigned char)l[7]))
			continue;
		d[i] = strtoul(l + 6, NULL, 16);
	}
}

static int chg_dump(short *d)
{
	int fd = chg_regmap_open();

	for (int i = 0; i < CHG_DUMP_LEN; i++)
		d[i] = -1;
	if (fd < 0)
		return -1;
	for (unsigned int p = 0; p < CHG_DUMP_LEN; p += 0x100)
		if (!chg_skip(CHG_DUMP_BASE + p))
			chg_dump_page(fd, CHG_DUMP_BASE + p, d + p);
	close(fd);
	return 0;
}

static void chg_row(const char *tag, unsigned int off, const short *d, const short *ref)
{
	char l[120];
	int n = snprintf(l, sizeof(l), "chg %s %04x:", tag, CHG_DUMP_BASE + off);

	for (int i = 0; i < 16; i++) {
		short v = d[off + i];

		if (v < 0)
			n += snprintf(l + n, sizeof(l) - n, " ??");
		else if (ref && ref[off + i] == v)
			n += snprintf(l + n, sizeof(l) - n, " ..");
		else
			n += snprintf(l + n, sizeof(l) - n, " %02x", v);
	}
	rep(l);
}

static void chg_print(const char *tag, const short *d, const short *ref)
{
	int differ = 0, rows = 0;
	char l[120];

	for (unsigned int off = 0; off < CHG_DUMP_LEN; off += 16) {
		int row_differs = 0;

		if (chg_skip(CHG_DUMP_BASE + off))
			continue;
		for (int i = 0; i < 16; i++)
			if (!ref || ref[off + i] != d[off + i]) {
				row_differs = 1;
				if (ref)
					differ++;
			}
		/* all-zero rows (unused offsets) only in the full dump's count */
		if (!ref) {
			int zero = 1;

			for (int i = 0; i < 16; i++)
				if (d[off + i] != 0)
					zero = 0;
			if (zero) {
				rows++;
				continue;
			}
		}
		if (row_differs)
			chg_row(tag, off, d, ref);
	}
	if (ref)
		snprintf(l, sizeof(l), "chg %s: %d registers differ from the dump it is compared with (\"..\" = same)",
			 tag, differ);
	else
		snprintf(l, sizeof(l), "chg %s: %d all-zero rows of 16 not shown", tag, rows);
	note(l);
}

static void chg_typec_state(const char *when)
{
	char l[240], a[48], b[48], c[48], d[48];
	struct dirent ent, *res;
	DIR *dir;

	snprintf(l, sizeof(l), "chg typec %s: power %s, data %s, opmode %s, partner %s", when,
		 value("/sys/class/typec/port0/power_role", a, sizeof(a)),
		 value("/sys/class/typec/port0/data_role", b, sizeof(b)),
		 value("/sys/class/typec/port0/power_operation_mode", c, sizeof(c)),
		 access("/sys/class/typec/port0-partner", F_OK) ? "none" : "present");
	rep(l);
	dir = opendir("/sys/class/usb_role");
	while (dir && readdir_r(dir, &ent, &res) == 0 && res) {
		char p[160];

		if (ent.d_name[0] == '.')
			continue;
		snprintf(p, sizeof(p), "/sys/class/usb_role/%s/role", ent.d_name);
		snprintf(l, sizeof(l), "chg usb_role %s %s: %s", when, ent.d_name,
			 value(p, d, sizeof(d)));
		rep(l);
	}
	if (dir)
		closedir(dir);
	dir = opendir("/sys/class/udc");
	while (dir && readdir_r(dir, &ent, &res) == 0 && res) {
		char p[160];

		if (ent.d_name[0] == '.')
			continue;
		snprintf(p, sizeof(p), "/sys/class/udc/%s/state", ent.d_name);
		snprintf(l, sizeof(l), "chg udc %s %s: %s", when, ent.d_name,
			 value(p, d, sizeof(d)));
		rep(l);
	}
	if (dir)
		closedir(dir);
}

static void chg_psy(const char *when)
{
	struct dirent ent, *res;
	DIR *dir = opendir("/sys/class/power_supply");
	char p[160], l[80];

	while (dir && readdir_r(dir, &ent, &res) == 0 && res) {
		if (ent.d_name[0] == '.')
			continue;
		snprintf(l, sizeof(l), "chg psy %s %s: ", when, ent.d_name);
		snprintf(p, sizeof(p), "/sys/class/power_supply/%s/uevent", ent.d_name);
		rep_file(l, p, 30, NULL);
		snprintf(p, sizeof(p), "/sys/class/power_supply/%s/charge_control", ent.d_name);
		if (!access(p, F_OK))
			rep_file(l, p, 2, NULL);
		snprintf(p, sizeof(p), "/sys/class/power_supply/%s/regs", ent.d_name);
		if (!access(p, F_OK))
			rep_file(l, p, 2, NULL);
	}
	if (dir)
		closedir(dir);
}

static void chg_iio(void)
{
	struct dirent ent, *res;
	DIR *dir = opendir("/sys/bus/iio/devices");
	char p[200], l[240], v[32];

	while (dir && readdir_r(dir, &ent, &res) == 0 && res) {
		char name[48];

		if (ent.d_name[0] == '.')
			continue;
		snprintf(p, sizeof(p), "/sys/bus/iio/devices/%s/name", ent.d_name);
		value(p, name, sizeof(name));
		if (!strstr(name, "adc"))
			continue;
		snprintf(p, sizeof(p), "/sys/bus/iio/devices/%s", ent.d_name);
		{
			struct dirent e2, *r2;
			DIR *d2 = opendir(p);
			int n = snprintf(l, sizeof(l), "chg iio %s:", ent.d_name);

			while (d2 && readdir_r(d2, &e2, &r2) == 0 && r2) {
				if (!strstr(e2.d_name, "_input"))
					continue;
				snprintf(p, sizeof(p), "/sys/bus/iio/devices/%s/%s",
					 ent.d_name, e2.d_name);
				value(p, v, sizeof(v));
				if (n > 160) {
					rep(l);
					n = snprintf(l, sizeof(l), "chg iio %s:", ent.d_name);
				}
				n += snprintf(l + n, sizeof(l) - n, " %s=%s", e2.d_name, v);
			}
			if (d2)
				closedir(d2);
			rep(l);
		}
	}
	if (dir)
		closedir(dir);
}


/*
 * #153 attended charging test (doha.chgon=<minutes>): ONLY with the owner
 * at the phone, see the test plan in docs/mainline/PMI632-CHARGER.md.
 * After the read-only part of chg_test() it writes "on" to the driver's
 * charge_control (float 4.2 V, fast charge 500 mA, input 500 mA), logs
 * every 10 s, and switches charging off again and reboots when the time
 * is up or when one of its own stop limits trips. The limits here are
 * stricter than the driver's and independent of it.
 */
#define CHGON_CTRL	"/sys/class/power_supply/pmi632-charger/charge_control"
#define CHGON_PSY_C	"/sys/class/power_supply/pmi632-charger/"
#define CHGON_PSY_B	"/sys/class/power_supply/pmi632-battery/"
#define CHGON_MAX_MIN	30
#define CHGON_BAT_TEMP_MAX	400	/* decidegrees C */
/*
 * USB counts as unplugged (charger temperature not checked) only when its
 * voltage was read and is below 2.5 V. A removed source reads near 0 V; a
 * connected one sagging under load stays far above (the PMI632 buck can't
 * run from USBIN below about 3.6 V, so it isn't charging there anyway),
 * so a sagging source can't skip the temperature stop. Same threshold as
 * the driver's VBUS_ABSENT_UV.
 */
#define CHGON_VBUS_ABSENT_UV	2500000
#define CHGON_BAT_TEMP_MIN	50	/* decidegrees C: the test is at room temperature */
#define CHGON_TEMP_DIFF		30	/* driver vs direct ADC reading, decidegrees */
#define CHGON_CHG_TEMP_MAX	700	/* decidegrees C */
#define CHGON_VBAT_MAX		4250000	/* uV */
#define CHGON_USBIN_I_MAX	650000	/* uA, input limit is 500 mA */
#define CHGON_FV_MAX		4200000	/* uV */
#define CHGON_FCC_MAX		500000	/* uA */

static long chgon_num(const char *path, int *ok)
{
	char v[32];

	value(path, v, sizeof(v));
	if (v[0] == '-' && !v[1]) {
		*ok = 0;
		return 0;
	}
	if (!((v[0] >= '0' && v[0] <= '9') || (v[0] == '-' && v[1] >= '0' && v[1] <= '9'))) {
		*ok = 0;
		return 0;
	}
	return strtol(v, NULL, 10);
}

static int chgon_minutes(void)
{
	char b[4096], *p;
	int n = read_cmdline(b, sizeof(b));

	if (n <= 0 || !(p = strstr(b, "doha.chgon=")))
		return 0;
	n = strtol(p + 11, NULL, 10);
	return n < 1 ? 0 : n > CHGON_MAX_MIN ? CHGON_MAX_MIN : n;
}

/* The battery thermistor straight from the ADC5 (millidegrees), not via the driver */
static int chgon_adc_bat_temp(long *mdeg)
{
	static char path[96];
	int ok = 1;

	if (!path[0]) {
		struct dirent ent, *res;
		DIR *d = opendir("/sys/bus/iio/devices");

		while (d && readdir_r(d, &ent, &res) == 0 && res) {
			if (ent.d_name[0] == '.')
				continue;
			snprintf(path, sizeof(path),
				 "/sys/bus/iio/devices/%s/in_temp_bat_therm_input", ent.d_name);
			if (!access(path, R_OK))
				break;
			path[0] = 0;
		}
		if (d)
			closedir(d);
		if (!path[0])
			return 0;
	}
	*mdeg = chgon_num(path, &ok);
	return ok;
}

/* Returns 1 if the registers show charging off and the input suspended */
static int chgon_off(const char *why)
{
	char l[240];
	int fd = open(CHGON_CTRL, O_WRONLY), ok, off;

	ok = fd >= 0 && write(fd, "off", 3) == 3;
	if (fd >= 0)
		close(fd);
	sleep(1);
	off = slurp(CHGON_PSY_C "regs") > 0 && strstr(big, "chg_en=00") &&
	      strstr(big, "usb_il=01");
	snprintf(l, sizeof(l), "chgon: charging off (%s): write %s, registers %s", why,
		 ok ? "ok" : "FAILED", off ? "confirm it (chg_en=00, usb_il=01)" :
		 "DO NOT CONFIRM IT: UNPLUG THE CABLE");
	note(l);
	if (slurp(CHGON_PSY_C "regs") > 0)
		note(big);
	return off;
}

static long chgon_now(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec;
}

static void chgon_test(int minutes)
{
	char l[240], ctrl[96], st[24], ct[24];
	long start = chgon_now(), end = start + minutes * 60;
	int fd, ok;

	snprintf(l, sizeof(l), "==== attended charging test (#153): %d min ====", minutes);
	note(l);
	fd = open(CHGON_CTRL, O_WRONLY);
	ok = fd >= 0 && write(fd, "on", 2) == 2;
	if (fd >= 0)
		close(fd);
	snprintf(l, sizeof(l), "chgon: charge_control on: %s (errno %d), state: %s",
		 ok ? "accepted" : "refused", ok ? 0 : errno,
		 value(CHGON_CTRL, ctrl, sizeof(ctrl)));
	note(l);
	if (!ok)
		return;

	while (chgon_now() < end) {
		long bt, btv, vb, ct_c, ui, uv, fv, fcc, cap, adc_mdeg = 0;
		const char *stop = NULL;
		int okb = 1, okc = 1, okv = 1, oka, vbus_absent;

		sleep(10);
		bt = chgon_num(CHGON_PSY_B "temp", &okb);
		vb = chgon_num(CHGON_PSY_B "voltage_now", &okb);
		cap = chgon_num(CHGON_PSY_B "capacity", &okb);
		ct_c = chgon_num(CHGON_PSY_C "temp", &okc);
		ui = chgon_num(CHGON_PSY_C "current_now", &okc);
		uv = chgon_num(CHGON_PSY_C "voltage_now", &okv);
		fv = chgon_num(CHGON_PSY_C "constant_charge_voltage", &okc);
		fcc = chgon_num(CHGON_PSY_C "constant_charge_current", &okc);
		oka = chgon_adc_bat_temp(&adc_mdeg);
		btv = bt < 0 ? -bt : bt;
		value(CHGON_PSY_C "status", st, sizeof(st));
		value(CHGON_PSY_C "charge_type", ct, sizeof(ct));
		value(CHGON_CTRL, ctrl, sizeof(ctrl));
		snprintf(l, sizeof(l),
			 "chgon +%lds: bat %s%ld.%ld C (adc %ld) %ld uV ~%ld%%, chg %ld.%ld C, usb %ld uV %ld uA, fv %ld fcc %ld, %s/%s, %s",
			 chgon_now() - start, bt < 0 ? "-" : "", btv / 10, btv % 10,
			 adc_mdeg / 100, vb, cap, ct_c / 10, ct_c % 10, uv, ui, fv, fcc, st, ct,
			 ctrl);
		note(l);
		/* note(), not rep(): the 10 s lines must not eat the report budget */
		if (slurp(CHGON_PSY_C "regs") > 0)
			note(big);

		/* a failed VBUS read counts as present */
		vbus_absent = okv && uv < CHGON_VBUS_ABSENT_UV;
		if (!okb || !okc || !okv || !oka)
			stop = "a reading failed";
		else if (strcmp(ctrl, "on"))
			stop = "the driver is not plainly on (paused or off)";
		else if (bt >= CHGON_BAT_TEMP_MAX || adc_mdeg / 100 >= CHGON_BAT_TEMP_MAX)
			stop = "battery at 40 C";
		else if (bt < CHGON_BAT_TEMP_MIN || adc_mdeg / 100 < CHGON_BAT_TEMP_MIN)
			stop = "battery below 5 C";
		else if (bt - adc_mdeg / 100 > CHGON_TEMP_DIFF ||
			 adc_mdeg / 100 - bt > CHGON_TEMP_DIFF)
			stop = "driver and ADC battery temperatures disagree";
		/*
		 * Without USB input the charger temperature reads nonsense
		 * (377 C right after the unplug on 2026-12-06) and nothing
		 * charges, so it is skipped only while VBUS is clearly gone.
		 */
		else if (!vbus_absent && ct_c >= CHGON_CHG_TEMP_MAX)
			stop = "charger at 70 C";
		else if (vb >= CHGON_VBAT_MAX)
			stop = "battery at 4.25 V";
		else if (ui >= CHGON_USBIN_I_MAX)
			stop = "USB input above 650 mA";
		else if (fv > CHGON_FV_MAX || fcc > CHGON_FCC_MAX)
			stop = "limits above 4.2 V / 500 mA";
		if (stop) {
			chgon_off(stop);
			return;
		}
	}
	chgon_off("time up");
}

/* Returns the last kernel log sequence number seen. */
static unsigned long chg_test(unsigned long since)
{
	static const char *const w_chg[] = { "pmi632", "typec", "tcpm", "dwc3", "vbus",
		"4e00000", "usb_role", "spmi-adc5", "adc5", "charger", NULL };
	struct scan sc = { 0 };
	char l[120];
	int fd, ret;

	note("==== charger test (#153): read only ====");
	chg_print("A", chg_a, NULL);
	chg_typec_state("at report");
	chg_iio();

	/*
	 * A2: the same registers ~25 s after A, still without the charger
	 * driver, to tell registers the hardware changes by itself from any
	 * the driver would change (B vs A2).
	 */
	chg_dump(chg_a2);
	chg_print("A2", chg_a2, chg_a);
	fd = open(CHG_MODULE, O_RDONLY | O_CLOEXEC);
	ret = fd < 0 ? -errno : syscall(__NR_finit_module, fd, "allow_control=1", 0);
	if (fd >= 0)
		close(fd);
	snprintf(l, sizeof(l), "chg: finit_module(%s) = %d", CHG_MODULE, ret);
	note(l);
	for (int i = 0; i < 3; i++) {
		sleep(3);
		snprintf(l, sizeof(l), "read %d", i + 1);
		chg_psy(l);
	}
	chg_dump(chg_b);
	chg_print("B", chg_b, chg_a2);
	chg_typec_state("at the end");
	if (chgon_minutes()) {
		short *c = chg_b;	/* reused: dump C after the charging test */

		/* a fresh budget for dump C, the readings and the log scan */
		budget = REPORT_BUDGET;
		chgon_test(chgon_minutes());
		sleep(2);
		chg_dump(c);
		chg_print("C", c, chg_a);
		chg_psy("after charging");
	}

	sc.label = "chg log: ";
	sc.min_seq = since;	/* after report 1: the module load and later */
	sc.max_level = 4;
	sc.any = w_chg;
	sc.max = 60;
	since = kmsg_scan(&sc);
	note("==== end of charger test ====");
	return since;
}

int main(void)
{
	char udc[64] = "", l[80];
	unsigned long seq;
	int fd, t = 0;

	mount("devtmpfs", "/dev", "devtmpfs", 0, "");
	fd = open("/dev/console", O_RDWR);
	/*
	 * Motorola's boot loader turns every console= on our command line
	 * into console=null. cmdline-doha.txt has no console= any more,
	 * so the kernel picks tty0 itself (#157); should /dev/console still
	 * be missing, use the first VT (fbcon) directly.
	 */
	if (fd < 0) {
		no_console = 1;
		fd = open("/dev/tty1", O_RDWR | O_NOCTTY);
	}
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
	/* #153: the charger registers before anything else runs */
	if (cmdline_has("doha.chgtest") || cmdline_has("doha.chgon"))
		chg_dump(chg_a);

	note("==== doha mainline boot 5: init reached ====");
	/* boot 1's early lines, in case the phone dies before the report */
	rep_file("cmdline: ", "/proc/cmdline", 2, NULL);
	rep_dir("block:", "/sys/class/block");
	rep_dir("input:", "/sys/class/input");
	rep_dir("regulators:", "/sys/class/regulator");
	disp_regs("at /init");
	/*
	 * Since #153 dwc3 is dual role (dr_mode "otg" with a role switch):
	 * the gadget side may register a moment after probe, from a work
	 * item. Wait up to 5 s for the UDC.
	 */
	for (int i = 0; i < 50 && !udc[0]; i++) {
		first_udc(udc, sizeof(udc));
		if (!udc[0])
			usleep(100000);
	}
	gadget(udc, "Moto G8 Plus mainline boot 5", "doha-mainline");

	if (fork() == 0)
		kmsg_pump();
	if (fork() == 0)
		touch_log();

	out("init: report in ");
	outnum(SETTLE_SECONDS);
	out(" s, reboot to LineageOS in ");
	outnum(HOLD_SECONDS);
	out(" s\n");
	sleep(SETTLE_SECONDS);
	t += SETTLE_SECONDS;
	seq = report1();
	if (cmdline_has("doha.tatest=1")) {
		/*
		 * #130: the kernel's TA load test runs from a late initcall
		 * and logs "TATEST:" lines; give it TATEST_SECONDS more, then
		 * reboot without the GPU, audio, sensor, modem, Wi-Fi and
		 * Bluetooth steps (short run, no charger on mainline).
		 */
		sleep(TATEST_SECONDS);
		report2(seq, "==== report 2 (TA test) ====");
		note("init: TA test, rebooting");
		syscall(__NR_sync);
		reboot(LINUX_REBOOT_CMD_RESTART);
		for (;;)	/* never fall through into the radio steps */
			sleep(60);
	}
	if (cmdline_has("doha.chgtest") || cmdline_has("doha.chgon")) {
		/*
		 * #153: short run, as the TA test: no charging on mainline,
		 * so skip the GPU, audio, sensor, modem, Wi-Fi and Bluetooth
		 * steps and reboot to LineageOS.
		 */
		chg_test(seq);
		note("init: charger test, rebooting");
		syscall(__NR_sync);
		reboot(LINUX_REBOOT_CMD_RESTART);
		for (;;)
			sleep(60);
	}
	if (cmdline_has("doha.blanktest")) {
		time_t blank_start = time(NULL);

		seq = blank_test(seq);	/* ~20 s */
		t += time(NULL) - blank_start;
	}

	gpu_poke();
	sleep(GPU_WAIT_SECONDS);
	t += GPU_WAIT_SECONDS;
	seq = report2(seq, "==== report 2 (after GPU open) ====");
	if (!cmdline_has("doha.noaudio")) {
		time_t audio_start = time(NULL);

		audio_test();	/* ~10 s, at most ~45 s */
		t += time(NULL) - audio_start;
	}
	t += sensors_up(seq);	/* ~10 s with sensors, at most ~60 s */
	t += modem_up();	/* ~15-50 s */
	{
		time_t wifi_start = time(NULL);

		wifi_up();	/* ~10-20 s, at most ~80 s (WIFI_BUDGET) */
		t += time(NULL) - wifi_start;
	}
	{
		time_t bt_start = time(NULL);

		bt_up();	/* 15-25 s, more if mgmt commands time out */
		t += time(NULL) - bt_start;
	}

	while (t < HOLD_SECONDS - 15) {
		sleep(15);
		t += 15;
		snprintf(l, sizeof(l), "init: alive at +%d s, reboot in %d s", t, HOLD_SECONDS - t);
		note(l);
	}
	if (t < HOLD_SECONDS) {
		sleep(HOLD_SECONDS - t);
		t = HOLD_SECONDS;
	}
	report2(seq, "==== report 3 (before reboot) ====");
	if (!cmdline_has("doha.nomodem") && !access("/bin/qrtr-lookup", X_OK))
		qrtr_services("before the reboot:");
	note("init: rebooting");
	syscall(__NR_sync);
	reboot(LINUX_REBOOT_CMD_RESTART);
	for (;;)
		sleep(60);
	return 0;
}
