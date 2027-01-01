/*
 * Host tests of the camera HAL's checks (doha_android#239): buffers that don't
 * fit, sizes an app makes up, and where the size of a JPEG goes.
 * Built and run by run.sh.
 */
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <random>
#include <stdlib.h>
#include <sys/mman.h>
#include <string.h>
#include <unistd.h>
#include <vector>

#include <libcamera/base/log.h>
#include <libcamera/stream.h>

#include "af_state.h"
#include "buffer_layout.h"
#include "camera_buffer.h"
#include "jpeg/chroma_noise.h"
#include "jpeg/encoder_libjpeg.h"
#include "jpeg/exif.h"
#include "nv12_view.h"
#include "request_checks.h"

using namespace libcamera;

LOG_DEFINE_CATEGORY(HAL)
LOG_DEFINE_CATEGORY(JPEG)
namespace libcamera {
LOG_DEFINE_CATEGORY(V4L2)
}

static int failures;
#define CHECK(c)                                                         \
	do {                                                             \
		if (!(c)) {                                              \
			printf("FAILED: line %d: %s\n", __LINE__, #c);   \
			failures++;                                      \
		}                                                        \
	} while (0)

/* A gralloc handle as minigbm makes it: 3 fds used of 5, the rest are ints */
struct Handle {
	std::vector<int> store = std::vector<int>(sizeof(native_handle_t) / sizeof(int) + 40, 0);
	native_handle_t *h = reinterpret_cast<native_handle_t *>(store.data());

	Handle(int fd, uint32_t width, uint32_t height, uint32_t stride0,
	       uint32_t stride1 = 0, uint32_t offset1 = 0)
	{
		h->version = sizeof(native_handle_t);
		h->numFds = 3;
		h->numInts = 37;
		h->data[0] = h->data[1] = h->data[2] = fd;
		h->data[5] = stride0;
		h->data[6] = stride1;
		h->data[10] = offset1;
		h->data[18] = width;
		h->data[19] = height;
		h->data[26] = 0xabcddcba;
	}
};

static void testLayout()
{
	const Size size(1920, 1080);
	std::vector<PlaneLayout> planes;
	/* what minigbm's msm backend makes of it */
	const uint32_t uv = 1920 * 1088;
	const uint64_t length = uv + 1920 * 544 + 12288;

	Handle good(0, 1920, 1080, 1920, 1920, uv);
	CHECK(bufferLayout(*good.h, length, formats::NV12, size, &planes) == 0);
	CHECK(planes.size() == 2 && planes[0].size == 1920 * 1080 &&
	      planes[1].offset == uv && planes[1].size == 1920 * 540);

	/* exactly big enough, and one byte less */
	CHECK(!bufferLayout(*good.h, uv + 1920 * 540, formats::NV12, size, &planes));
	CHECK(bufferLayout(*good.h, uv + 1920 * 540 - 1, formats::NV12, size, &planes));
	CHECK(planes.empty());

	/* for another size, rows too short, planes over each other, no rows */
	CHECK(bufferLayout(*Handle(0, 1280, 720, 1920, 1920, uv).h, length, formats::NV12, size, &planes));
	CHECK(bufferLayout(*Handle(0, 1920, 1080, 1919, 1920, uv).h, length, formats::NV12, size, &planes));
	CHECK(bufferLayout(*Handle(0, 1920, 1080, 1920, 1024, uv).h, length, formats::NV12, size, &planes));
	CHECK(bufferLayout(*Handle(0, 1920, 1080, 1920, 1920, 4096).h, length, formats::NV12, size, &planes));
	CHECK(bufferLayout(*Handle(0, 1920, 1080, 0, 0, uv).h, length, formats::NV12, size, &planes));
	/* these wrap in 32 bits: 0x800000 * 1080, an offset near 4 GiB */
	CHECK(bufferLayout(*Handle(0, 1920, 1080, 0x80000000, 1920, uv).h, length, formats::NV12, size, &planes));
	CHECK(bufferLayout(*Handle(0, 1920, 1080, 1920, 1920, 0xffffff00).h, length, formats::NV12, size, &planes));

	/* not minigbm's: packed, or refused */
	Handle other(0, 0, 0, 0);
	other.h->data[26] = 0;
	CHECK(!bufferLayout(*other.h, 1920 * 1080 * 3 / 2, formats::NV12, size, &planes));
	CHECK(planes[1].offset == 1920 * 1080);
	CHECK(bufferLayout(*other.h, 1920 * 1080 * 3 / 2 - 1, formats::NV12, size, &planes));
	other.h->numFds = 0;
	CHECK(bufferLayout(*other.h, 1920 * 1080 * 3 / 2, formats::NV12, size, &planes));

	/* a JPEG's buffer has the bytes Android asked for, not its pages */
	Handle blob(0, 300001, 1, 300032);
	CHECK(!bufferLayout(*blob.h, 303104, formats::MJPEG, { 640, 480 }, &planes));
	CHECK(planes.size() == 1 && planes[0].size == 300001);
	CHECK(bufferLayout(*blob.h, 300000, formats::MJPEG, { 640, 480 }, &planes));
	CHECK(bufferLayout(*Handle(0, 640, 480, 640).h, 1 << 20, formats::MJPEG, { 640, 480 }, &planes));
}

/* CameraBuffer itself, on real memory */
static void testBuffer()
{
	const int fd = memfd_create("buffer", 0);
	CHECK(!ftruncate(fd, 4096 * 100));

	Handle small(fd, 1920, 1080, 1920, 1920, 1920 * 1088);
	CameraBuffer bad(small.h, formats::NV12, { 1920, 1080 }, PROT_READ | PROT_WRITE);
	CHECK(!bad.isValid());
	CHECK(bad.plane(0).empty());

	Handle fits(fd, 320, 240, 384, 384, 384 * 256);
	CameraBuffer good(fits.h, formats::NV12, { 320, 240 }, PROT_READ | PROT_WRITE);
	CHECK(good.isValid());
	CHECK(good.numPlanes() == 2 && good.stride(0) == 384);
	CHECK(good.plane(1).size() == 384 * 120);
	CHECK(good.plane(1).data() == good.plane(0).data() + 384 * 256);

	Handle blob(fd, 300001, 1, 300032);
	CameraBuffer jpeg(blob.h, formats::MJPEG, { 640, 480 }, PROT_READ | PROT_WRITE);
	CHECK(jpeg.isValid() && jpeg.numPlanes() == 1);
	CHECK(jpeg.plane(0).size() == 300001);
	close(fd);
}

static void testRequest()
{
	const std::vector<int32_t> offered{ 0, 0, 160, 90, 160, 120 };
	CHECK(isListedSize(offered, 160, 120));
	CHECK(isListedSize(offered, 0, 0));
	CHECK(!isListedSize(offered, 90, 160));
	CHECK(!isListedSize(offered, 161, 121));
	CHECK(!isListedSize(offered, 1, 1));
	CHECK(!isListedSize(offered, 65536, 65536));
	CHECK(!isListedSize(offered, -160, -120));
	CHECK(!isListedSize({}, 0, 0));
	CHECK(nv12Size(65536, 65536) == 6442450944u);

	const double good[] = { 52.1, 5.2, 3 }, nan[] = { NAN, 5.2, 3 },
		     far[] = { 52.1, 1e300, 3 };
	CHECK(isGpsLocation(good));
	CHECK(!isGpsLocation(nan));
	CHECK(!isGpsLocation(far));
	CHECK(!isGpsLocation({ good, 2 }));
}

/* The states and transitions are those of android.control.afState */
static void testAfState()
{
	enum { Off = ANDROID_CONTROL_AF_MODE_OFF, Auto = ANDROID_CONTROL_AF_MODE_AUTO,
	       Picture = ANDROID_CONTROL_AF_MODE_CONTINUOUS_PICTURE,
	       Video = ANDROID_CONTROL_AF_MODE_CONTINUOUS_VIDEO };
	enum { None = ANDROID_CONTROL_AF_TRIGGER_IDLE, Start = ANDROID_CONTROL_AF_TRIGGER_START,
	       Cancel = ANDROID_CONTROL_AF_TRIGGER_CANCEL };
	const auto idle = controls::AfStateIdle, scan = controls::AfStateScanning,
		   sharp = controls::AfStateFocused, failed = controls::AfStateFailed;
	const auto running = controls::AfPauseStateRunning, pausing = controls::AfPauseStatePausing,
		   paused = controls::AfPauseStatePaused;
	AfState af;

	CHECK(af.update(Off, None, idle, running) == ANDROID_CONTROL_AF_STATE_INACTIVE);

	/* A tap: the scan starts some results before the one with the trigger */
	CHECK(af.update(Auto, None, idle, running) == ANDROID_CONTROL_AF_STATE_INACTIVE);
	CHECK(af.update(Auto, None, scan, running) == ANDROID_CONTROL_AF_STATE_INACTIVE);
	CHECK(af.update(Auto, Start, scan, running) == ANDROID_CONTROL_AF_STATE_ACTIVE_SCAN);
	CHECK(af.update(Auto, None, scan, running) == ANDROID_CONTROL_AF_STATE_ACTIVE_SCAN);
	CHECK(af.update(Auto, None, std::nullopt, std::nullopt) == ANDROID_CONTROL_AF_STATE_ACTIVE_SCAN);
	CHECK(af.update(Auto, None, sharp, running) == ANDROID_CONTROL_AF_STATE_FOCUSED_LOCKED);
	/* The next tap, seen early again */
	CHECK(af.update(Auto, None, scan, running) == ANDROID_CONTROL_AF_STATE_FOCUSED_LOCKED);
	CHECK(af.update(Auto, Start, scan, running) == ANDROID_CONTROL_AF_STATE_ACTIVE_SCAN);
	CHECK(af.update(Auto, None, failed, running) == ANDROID_CONTROL_AF_STATE_NOT_FOCUSED_LOCKED);
	CHECK(af.update(Auto, Cancel, failed, running) == ANDROID_CONTROL_AF_STATE_INACTIVE);
	CHECK(af.update(Auto, None, failed, running) == ANDROID_CONTROL_AF_STATE_INACTIVE);

	/* By itself, then locked for a picture halfway a scan */
	CHECK(af.update(Picture, None, scan, running) == ANDROID_CONTROL_AF_STATE_PASSIVE_SCAN);
	CHECK(af.update(Picture, None, sharp, running) == ANDROID_CONTROL_AF_STATE_PASSIVE_FOCUSED);
	CHECK(af.update(Picture, None, failed, running) == ANDROID_CONTROL_AF_STATE_PASSIVE_UNFOCUSED);
	CHECK(af.update(Picture, Start, scan, pausing) == ANDROID_CONTROL_AF_STATE_PASSIVE_SCAN);
	CHECK(af.update(Picture, None, sharp, paused) == ANDROID_CONTROL_AF_STATE_FOCUSED_LOCKED);
	CHECK(af.update(Picture, Start, sharp, paused) == ANDROID_CONTROL_AF_STATE_FOCUSED_LOCKED);
	CHECK(af.update(Picture, None, scan, running) == ANDROID_CONTROL_AF_STATE_FOCUSED_LOCKED);
	CHECK(af.update(Picture, Cancel, scan, running) == ANDROID_CONTROL_AF_STATE_PASSIVE_SCAN);

	/* For video it locks at once; another mode unlocks */
	CHECK(af.update(Video, Start, failed, paused) == ANDROID_CONTROL_AF_STATE_NOT_FOCUSED_LOCKED);
	CHECK(af.update(Picture, None, sharp, running) == ANDROID_CONTROL_AF_STATE_PASSIVE_FOCUSED);
	CHECK(af.update(Off, None, idle, running) == ANDROID_CONTROL_AF_STATE_INACTIVE);

	/* By hand: moving until the lens is where the request wants it */
	CHECK(AfState::lensState(scan, {}, 5.0f, 0.1f) == ANDROID_LENS_STATE_MOVING);
	CHECK(AfState::lensState(sharp, {}, 5.0f, 0.1f) == ANDROID_LENS_STATE_STATIONARY);
	CHECK(AfState::lensState(idle, 10.0f, 0.0f, 0.1f) == ANDROID_LENS_STATE_MOVING);
	CHECK(AfState::lensState(idle, 10.0f, 9.96f, 0.1f) == ANDROID_LENS_STATE_STATIONARY);
	CHECK(AfState::lensState({}, 10.0f, {}, 0.1f) == ANDROID_LENS_STATE_STATIONARY);
}

static void testEncoder()
{
	const Size size(160, 120);
	std::vector<uint8_t> nv12(nv12Size(size.width, size.height));
	srand(1);
	for (uint8_t &b : nv12)
		b = rand();
	const std::vector<std::span<uint8_t>> planes{
		{ nv12.data(), 160 * 120 }, { nv12.data() + 160 * 120, 160 * 60 }
	};

	StreamConfiguration cfg;
	cfg.size = size;
	cfg.pixelFormat = formats::NV12;
	cfg.stride = 160;
	EncoderLibJpeg encoder;
	CHECK(!encoder.configure(cfg));

	/* guard bytes behind the room it gets */
	std::vector<uint8_t> out(100000, 0xa5);
	const int size95 = encoder.encode(planes, std::span(out).first(60000), {}, 95);
	CHECK(size95 > 10000 && size95 < 60000);
	CHECK(out[0] == 0xff && out[1] == 0xd8 && out[size95 - 1] == 0xd9);

	std::fill(out.begin(), out.end(), 0xa5);
	CHECK(encoder.encode(planes, std::span(out).first(5000), {}, 95) == -ENOSPC);
	CHECK(out[5000] == 0xa5);

	/* the encoder still works after that, at any quality an app can send */
	for (int quality = 0; quality < 256; quality += 5)
		CHECK(encoder.encode(planes, out, {}, quality) > 0);

	/* too much EXIF is left out; libjpeg would end the process */
	std::vector<uint8_t> exif(70000);
	CHECK(encoder.encode(planes, out, exif, 95) == size95);
}

static void testExif()
{
	for (int64_t time : { INT64_MIN, int64_t(-1), int64_t(0), int64_t(1) << 40, INT64_MAX }) {
		Exif exif;
		exif.setGPSDateTimestamp(time);
		const double edge[] = { -90, 180, 1e6 };
		exif.setGPSLocation(edge);
		exif.setGPSMethod(std::string(kMaxGpsMethod, 'x'));
		CHECK(exif.generate() == 0);
		CHECK(exif.data().size() > 0 && exif.data().size() < 2000);
	}
}

/* Two colours with a sharp edge between them, as in a photo in the dark (#347) */
static void testChromaNoise()
{
	constexpr unsigned int width = 200, height = 100, stride = 2 * width + 16;
	std::vector<uint8_t> source(stride * height, 0xa5), smooth(stride * height, 0x5a);
	std::mt19937 random(1);
	std::normal_distribution<double> noise(0, 8);
	auto colour = [](unsigned int x, unsigned int c) { return (x < width / 2) == !c ? 70 : 170; };

	for (unsigned int y = 0; y < height; y++)
		for (unsigned int x = 0; x < width; x++)
			for (unsigned int c = 0; c < 2; c++)
				source[y * stride + 2 * x + c] =
					lround(colour(x, c) + noise(random));

	const double measured = chromaNoise(source.data(), stride, width, height);
	CHECK(measured > 7 && measured < 9);
	smoothChroma(source.data(), stride, smooth.data(), stride, width, height, measured);

	double flat = 0, edge = 0;
	unsigned int flats = 0, edges = 0;
	bool padding = true;
	for (unsigned int y = 0; y < height; y++) {
		for (unsigned int x = 0; x < width; x++) {
			for (unsigned int c = 0; c < 2; c++) {
				const double off = smooth[y * stride + 2 * x + c] - colour(x, c);
				const bool far = abs(static_cast<int>(x) - 100) > 4;
				(far ? flat : edge) += far ? off * off : off * (colour(x, c) - 120) / 50;
				(far ? flats : edges)++;
			}
		}
		for (unsigned int i = 2 * width; i < stride; i++)
			padding = padding && smooth[y * stride + i] == 0x5a;
	}
	/* less than a quarter of the noise, and the colours don't run into each other */
	CHECK(sqrt(flat / flats) < 2);
	CHECK(fabs(edge / edges) < 5);
	CHECK(padding);

	/* no noise: the same picture; and pictures smaller than the filter */
	const std::vector<uint8_t> plain(64, 255);
	std::vector<uint8_t> out(64, 0);
	for (unsigned int w = 1; w <= 8; w++) {
		CHECK(chromaNoise(plain.data(), 16, w, 4) < 1);
		smoothChroma(plain.data(), 16, out.data(), 16, w, 4, 0);
		CHECK(out[0] == 255 && out[3 * 16 + 2 * w - 1] == 255);
	}
}

/* A hot pixel loses its colour, a small lamp doesn't (#347) */
static void testDots()
{
	constexpr unsigned int width = 200, height = 100, stride = 2 * width + 16;
	constexpr double kNoise = 5;
	std::vector<uint8_t> y(stride * height * 2), uv(stride * height), out(uv.size(), 0x5a);
	std::mt19937 random(1);
	std::normal_distribution<double> noise(0, kNoise);
	/* Light in U and luma from the middle of pixel (px, py) of the luma */
	auto add = [&](int px, int py, auto light) {
		for (int dy = -12; dy <= 12; dy++)
			for (int dx = -12; dx <= 12; dx++)
				if (px + dx >= 0 && px + dx < 400 && py + dy >= 0 && py + dy < 200) {
					uint8_t &l = y[(py + dy) * stride + px + dx];
					uint8_t &u = uv[(py + dy) / 2 * stride + (px + dx) / 2 * 2];
					l = std::min(255.0, l + 60 * light(dx, dy));
					u = std::min(255.0, u + 40 * light(dx, dy));
				}
	};
	/* The interpolation of a single pixel, and a point of light through a lens */
	auto hot = [](int dx, int dy) {
		return abs(dx) > 1 || abs(dy) > 1 ? 0 : 1.0 / ((1 + abs(dx)) * (1 + abs(dy)));
	};
	auto lamp = [](int dx, int dy) { return exp(-(dx * dx + dy * dy) / 8.0); };

	for (uint8_t &l : y)
		l = lround(30 + noise(random));
	for (uint8_t &c : uv)
		c = lround(120 + noise(random));
	const std::vector<uint8_t> plain = uv;
	for (int i = 0; i < 36; i++) {
		add(40 + i % 9 * 40 + i % 2, 30 + i / 9 * 40 + i / 2 % 2, hot);
		add(60 + i % 9 * 40 + i % 2, 50 + i / 9 * 40 + i / 2 % 2, lamp);
	}
	/* in the corners there is no room for the test, only for mistakes */
	add(0, 0, hot);
	add(399, 199, hot);

	removeDots(y.data(), uv.data(), out.data(), stride, width, height, kNoise);
	unsigned int hotLeft = 0, lampsLeft = 0;
	for (int i = 0; i < 36; i++) {
		auto left = [&](int px, int py) {
			const size_t at = py / 2 * stride + px / 2 * 2;
			return out[at] - 120 > (uv[at] - 120) / 2;
		};
		hotLeft += left(40 + i % 9 * 40 + i % 2, 30 + i / 9 * 40 + i / 2 % 2);
		lampsLeft += left(60 + i % 9 * 40 + i % 2, 50 + i / 9 * 40 + i / 2 % 2);
	}
	CHECK(hotLeft <= 18);
	CHECK(lampsLeft == 36);

	/* noise is seldom a dot (4 deviations: 6 of 20000), and small pictures stay */
	CHECK(removeDots(y.data(), plain.data(), out.data(), stride, width, height, kNoise) < 15);
	for (unsigned int size = 1; size <= 12; size++) {
		removeDots(y.data(), uv.data(), out.data(), stride, size, size, kNoise);
		CHECK(out[0] == uv[0]);
	}
}

/* A photo a little smaller than the picture is cut from it, not scaled (#347) */
static void testCrop()
{
	const auto crop = [](const Size &from, const Size &to) {
		return Nv12View{ nullptr, nullptr, 0, from }.croppedTo(to).size;
	};

	CHECK(crop({ 3992, 3000 }, { 3992, 2994 }) == Size(3992, 2994));
	CHECK(crop({ 3992, 3000 }, { 3968, 2232 }) == Size(3968, 2232));
	CHECK(crop({ 2872, 2160 }, { 2848, 1602 }) == Size(2848, 1602));
	/* others are the whole width or height, scaled */
	CHECK(crop({ 3992, 3000 }, { 1920, 1080 }) == Size(3992, 2244));
	CHECK(crop({ 1996, 1500 }, { 1920, 1440 }) == Size(1996, 1496));
	CHECK(crop({ 1996, 1500 }, { 3968, 2232 }) == Size(1996, 1122));
}

int main()
{
	testLayout();
	testBuffer();
	testRequest();
	testAfState();
	testEncoder();
	testExif();
	testChromaNoise();
	testDots();
	testCrop();
	printf("%s\n", failures ? "FAILED" : "ok: all camera HAL checks");
	return failures != 0;
}
