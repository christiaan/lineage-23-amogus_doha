// SPDX-License-Identifier: GPL-2.0
/*
 * Harness for s5k2x5-fw-test.sh: the S5K2X5 driver's own stream start and
 * firmware loading (driver.inc is cut from the patches at run time), with an
 * I2C bus that prints every write.
 *   s5k2x5-fw-test FILE    start twice, print the writes of the first start
 */
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef uint32_t __be32;
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define BIT(n) (1u << (n))
#define USEC_PER_MSEC 1000
#define CCI_REG8(x) ((1 << 16) | (x))
#define CCI_REG16(x) ((2 << 16) | (x))
#define be32_to_cpu(x) __builtin_bswap32(x)
#define dev_err(dev, ...) fprintf(stderr, __VA_ARGS__)

struct device { int powered, powered_ever; };
struct regmap { int unused; };
struct v4l2_ctrl_handler { int unused; };
struct v4l2_subdev_state { int unused; };
struct v4l2_subdev { struct v4l2_ctrl_handler *ctrl_handler; };
struct firmware { size_t size; const u8 *data; };
struct s5k2x5 {
	struct device *dev;
	struct regmap *regmap;
	const struct firmware *fw;
	struct v4l2_subdev sd;
};
#define to_s5k2x5(_sd) ((struct s5k2x5 *)((char *)(_sd) - offsetof(struct s5k2x5, sd)))

static const char *path;
static bool quiet;
static int requests, held;

static u16 get_unaligned_be16(const void *p)
{
	const u8 *b = p;

	return b[0] << 8 | b[1];
}

/* As in the kernel: no inversion before or after */
static u32 crc32_le(u32 crc, const u8 *p, size_t len)
{
	while (len--) {
		crc ^= *p++;
		for (int i = 0; i < 8; i++)
			crc = crc >> 1 ^ (crc & 1 ? 0xedb88320 : 0);
	}
	return crc;
}

static int request_firmware(const struct firmware **fw, const char *name, struct device *dev)
{
	struct firmware *f;
	FILE *in;
	u8 *data;

	(void)dev;
	requests++;
	*fw = NULL;
	if (strcmp(name, "s5k2x5.bin"))
		return -EINVAL;
	in = fopen(path, "rb");
	if (!in)
		return -ENOENT;
	/* exactly as long as the file, so that the sanitizer sees a read past it */
	fseek(in, 0, SEEK_END);
	f = malloc(sizeof(*f));
	f->size = ftell(in);
	rewind(in);
	data = malloc(f->size);
	if (fread(data, 1, f->size, in) != f->size)
		exit(3);
	fclose(in);
	f->data = data;
	*fw = f;
	held++;
	return 0;
}

static void release_firmware(const struct firmware *fw)
{
	if (!fw)
		return;
	free((void *)fw->data);
	free((void *)fw);
	held--;
}

static int cci_write(struct regmap *map, u32 reg, u64 val, int *err)
{
	(void)map; (void)err;
	if (!quiet)
		printf("%u %04x %04x\n", reg >> 16, reg & 0xffff, (unsigned int)val);
	return 0;
}

static void fsleep(unsigned long us)
{
	if (!quiet)
		printf("sleep %lu\n", us);
}

static int pm_runtime_resume_and_get(struct device *dev)
{
	dev->powered++;
	dev->powered_ever++;
	return 0;
}

static void pm_runtime_put_autosuspend(struct device *dev) { dev->powered--; }

static int __v4l2_ctrl_handler_setup(struct v4l2_ctrl_handler *hdl)
{
	(void)hdl;
	if (!quiet)
		printf("controls\n");
	return 0;
}

#include "driver.inc"

int main(int argc, char **argv)
{
	struct device dev = { 0 };
	struct s5k2x5 s = { .dev = &dev };
	int ret;

	if (argc != 2)
		return 2;
	path = argv[1];
	ret = s5k2x5_enable_streams(&s.sd, NULL, 0, 1);
	if (ret) {
		/* Nothing may be powered or held; the next start looks again */
		if (dev.powered_ever || held || s.fw)
			return 4;
		if (s5k2x5_enable_streams(&s.sd, NULL, 0, 1) != ret || requests != 2)
			return 5;
		fprintf(stderr, "refused: %d\n", ret);
		return 1;
	}
	quiet = true;
	if (s5k2x5_enable_streams(&s.sd, NULL, 0, 1) || dev.powered != 2)
		return 6;
#ifndef OLD
	/* read once, then kept */
	if (requests != 1 || held != 1)
		return 7;
#endif
	release_firmware(s.fw);
	return 0;
}
