// SPDX-License-Identifier: Apache-2.0
/*
 * Holds both directions of a hostless ALSA PCM open and prepared: doha's
 * "VoiceMMode1", call audio on a mainline kernel (doha_android#268). Used
 * by call-audio.sh.
 *
 * A shell can open the two device nodes, which starts the ADSP's voice
 * session, but the speaker and microphone ports behind it only start on
 * the HW_PARAMS and PREPARE ioctls. tinyplay and tinycap do those and then
 * exit, because the front end transfers no data.
 *
 * Usage: voice-hold CARD DEVICE SECONDS
 * Prints "ready" once both are prepared, then waits for SIGTERM, SIGINT,
 * SIGHUP, the timeout or the death of its parent. The kernel closes the
 * PCMs when it exits, however it exits.
 */
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <unistd.h>
#include <sound/asound.h>

static struct snd_interval *interval(struct snd_pcm_hw_params *p, int var)
{
	return &p->intervals[var - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
}

static void set_mask(struct snd_pcm_hw_params *p, int var, unsigned int bit)
{
	struct snd_mask *m = &p->masks[var - SNDRV_PCM_HW_PARAM_FIRST_MASK];

	memset(m, 0, sizeof(*m));
	m->bits[bit / 32] = 1U << (bit % 32);
}

static void set_int(struct snd_pcm_hw_params *p, int var, unsigned int value)
{
	struct snd_interval *i = interval(p, var);

	i->min = i->max = value;
	i->integer = 1;
}

/* digits only, 1..maxlen of them: strtol/atoi accept signs, blanks and
 * "../" must not reach the device path */
static int number(const char *s, size_t maxlen, long *out)
{
	size_t n = strlen(s), i;
	long v = 0;

	if (n == 0 || n > maxlen)
		return -1;
	for (i = 0; i < n; i++) {
		if (s[i] < '0' || s[i] > '9')
			return -1;
		v = v * 10 + (s[i] - '0');
	}
	*out = v;
	return 0;
}

/* Returns the fd, kept open on purpose: the PCM stays prepared while it is
 * open. On an error the fd is closed. */
static int hold(const char *card, const char *device, char direction)
{
	struct snd_pcm_hw_params p;
	char path[64];
	int fd, i;

	snprintf(path, sizeof(path), "/dev/snd/pcmC%sD%s%c", card, device, direction);
	/* non-blocking: fail with EBUSY if someone else has it */
	fd = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0) {
		fprintf(stderr, "open %s: %s\n", path, strerror(errno));
		return -1;
	}

	memset(&p, 0, sizeof(p));
	memset(p.masks, 0xff, sizeof(p.masks));
	for (i = SNDRV_PCM_HW_PARAM_FIRST_INTERVAL; i <= SNDRV_PCM_HW_PARAM_LAST_INTERVAL; i++)
		interval(&p, i)->max = ~0U;
	p.rmask = ~0U;
	p.info = ~0U;
	/* the only format the voice front end takes */
	set_mask(&p, SNDRV_PCM_HW_PARAM_ACCESS, SNDRV_PCM_ACCESS_RW_INTERLEAVED);
	set_mask(&p, SNDRV_PCM_HW_PARAM_FORMAT, SNDRV_PCM_FORMAT_S16_LE);
	set_int(&p, SNDRV_PCM_HW_PARAM_CHANNELS, 1);
	set_int(&p, SNDRV_PCM_HW_PARAM_RATE, 8000);
	set_int(&p, SNDRV_PCM_HW_PARAM_PERIOD_SIZE, 1024);
	set_int(&p, SNDRV_PCM_HW_PARAM_PERIODS, 2);
	if (ioctl(fd, SNDRV_PCM_IOCTL_HW_PARAMS, &p) < 0) {
		fprintf(stderr, "hw_params %s: %s\n", path, strerror(errno));
		close(fd);
		return -1;
	}
	return fd;
}

int main(int argc, char **argv)
{
	long seconds = 0, card, device;
	int playback, capture, sig = 0, err;
	pid_t parent = getppid();
	sigset_t set;

	/* at most 86400 s (a day), 7 digits at most, digits only */
	if (argc != 4 || number(argv[1], 3, &card) || number(argv[2], 3, &device) ||
	    number(argv[3], 7, &seconds) || seconds <= 0 || seconds > 86400) {
		fprintf(stderr, "usage: %s CARD DEVICE SECONDS\n", argv[0]);
		return 2;
	}
	sigemptyset(&set);
	sigaddset(&set, SIGTERM);
	sigaddset(&set, SIGINT);
	sigaddset(&set, SIGHUP);
	sigaddset(&set, SIGALRM);
	sigprocmask(SIG_BLOCK, &set, NULL);
	prctl(PR_SET_PDEATHSIG, SIGTERM);
	/* the parent may have died before the prctl: no signal will come */
	if (getppid() != parent)
		return 1;

	playback = hold(argv[1], argv[2], 'p');
	if (playback < 0)
		return 1;
	capture = hold(argv[1], argv[2], 'c');
	if (capture < 0) {
		close(playback);
		return 1;
	}
	if (ioctl(playback, SNDRV_PCM_IOCTL_PREPARE) < 0) {
		perror("prepare playback");
		return 1;
	}
	if (ioctl(capture, SNDRV_PCM_IOCTL_PREPARE) < 0) {
		perror("prepare capture");
		return 1;
	}
	printf("ready\n");
	fflush(stdout);

	alarm((unsigned int)seconds);
	/* sigwait returns an error number (not -1) and leaves sig alone */
	while ((err = sigwait(&set, &sig)) != 0) {
		if (err != EINTR)
			return 1;
	}
	printf("%s\n", sig == SIGALRM ? "timeout" : "stopped");
	return 0;
}
