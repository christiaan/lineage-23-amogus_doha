/* SPDX-License-Identifier: LGPL-2.1-or-later */
/*
 * How the colours of the software ISP settle when the camera starts (#347),
 * on a PC: libcamera's own statistics, IPA (exposure, white balance, matrix)
 * and CPU debayer in a closed loop with a simple model of the S5KGM1.
 *
 * The scene is a synthetic colour chart, or a recorded RAW10 frame of the rear
 * camera (-i, 4000x3000 GRBG packed). It is scaled with the exposure and gain
 * the IPA asked for, two frames late as in the sensor, plus noise, and cut off
 * at 10 bits. Built and run by colour-start.sh.
 *
 * With -p the ISP is slower than the sensor, as the CPU ISP on the phone: the
 * sensor runs on, frames without a request are dropped, and the exposure of a
 * frame comes from libcamera's list of delayed controls (a copy of its logic,
 * as the class needs a device). -q looks it up as libcamera did before patch
 * 0045, by the number of the request instead of the sensor's frame.
 *
 * -f is the longest frame that the app allows, as the HAL asks for it; -o writes
 * the last picture. -D covers the lens for that many frames in the middle, and
 * "uncovered" is the time from then on until the brightness stays near the last.
 * -F makes the scene 8 times brighter for that many frames instead; "flash" is
 * the lowest exposure after it, in percent of the one before.
 *
 * -y makes NV12, as the HAL uses, where the colour matrix comes after the gamma
 * and works on blocks; without it RGB, with the matrix before the gamma. -H is
 * the half size that the preview gets. -g is a scene of grey steps down to
 * black. With -y it prints what is left of the grey: "step" is the mean colour of
 * each step, "shadows" the largest distance from grey in U and V of those with a luma below 30.
 *
 * "cast" is the distance in Lab a, b between the mean of a frame and that of
 * the last frame. 5 is a small difference, 20 is an obvious tint.
 */

#include <algorithm>
#include <cmath>
#include <deque>
#include <dlfcn.h>
#include <fstream>
#include <getopt.h>
#include <iostream>
#include <map>
#include <memory>
#include <random>
#include <stdio.h>
#include <string>
#include <vector>

#include <linux/v4l2-controls.h>

#include <libcamera/base/memfd.h>

#include <libcamera/camera_manager.h>
#include <libcamera/control_ids.h>
#include <libcamera/formats.h>
#include <libcamera/framebuffer.h>
#include <libcamera/property_ids.h>
#include <libcamera/stream.h>

#include <libcamera/ipa/softisp_ipa_interface.h>

#include "libcamera/internal/framebuffer.h"
#include "libcamera/internal/mapped_framebuffer.h"
#include "libcamera/internal/shared_mem_object.h"
#include "libcamera/internal/software_isp/debayer_params.h"
#include "libcamera/internal/software_isp/swstats_cpu.h"

#include "libcamera/software_isp/debayer_cpu.h"

using namespace libcamera;

namespace {

/* The simulated frame: a quarter of the sensor's width and height */
constexpr unsigned int kWidth = 1000, kHeight = 748;
constexpr unsigned int kStride = kWidth * 5 / 4;
constexpr double kBlack = 64;

/* The first frame with a covered lens, and the time of a line in seconds */
constexpr unsigned int kCovered = 60;
constexpr double kLine = 5024 / 482e6;

/* The control values are lines and 1/32 of a gain */
struct SensorState {
	int exposure;
	int gain;
};

struct Row {
	SensorState sensor;
	double red, blue;
	double r, g, b;
	double labA, labB;
};

/* DelayedControls for exposure and gain, both with a delay of 2 frames */
class Delayed
{
public:
	Delayed(unsigned int size, SensorState first)
		: ring_(size)
	{
		ring_[0] = { first, false };
	}

	void push(SensorState s) { ring_[queue_++ % ring_.size()] = { s, true }; }

	SensorState get(unsigned int sequence) const
	{
		return ring_[std::max<int>(0, sequence - 2) % ring_.size()].state;
	}

	/* At the start of a frame: the state to write to the sensor, if any */
	bool apply(unsigned int sequence, SensorState *s)
	{
		Entry &e = ring_[write_ % ring_.size()];
		const bool updated = e.updated;
		*s = e.state;
		e.updated = false;
		for (write_ = sequence + 1; write_ > queue_; queue_++)
			ring_[queue_ % ring_.size()] = {
				ring_[(queue_ - 1) % ring_.size()].state, false
			};
		return updated;
	}

private:
	struct Entry {
		SensorState state;
		bool updated;
	};
	std::vector<Entry> ring_;
	unsigned int queue_ = 1, write_ = 0;
};

std::unique_ptr<FrameBuffer> makeBuffer(size_t size)
{
	std::vector<FrameBuffer::Plane> planes(1);
	planes[0].fd = SharedFD(MemFd::create("colour-start", size));
	planes[0].offset = 0;
	planes[0].length = size;

	return std::make_unique<FrameBuffer>(planes);
}

/*
 * The scene in 10-bit levels above black, at the exposure of the reference:
 * 3100 lines with gain 8. GRBG.
 */
std::vector<float> chart()
{
	/* Linear RGB of 12 patches, a grey one between every two colours */
	static const double patches[12][3] = {
		{ 0.17, 0.08, 0.05 }, { 0.2, 0.2, 0.2 }, { 0.54, 0.30, 0.22 },
		{ 0.4, 0.4, 0.4 }, { 0.11, 0.19, 0.33 }, { 0.1, 0.1, 0.1 },
		{ 0.10, 0.15, 0.05 }, { 0.6, 0.6, 0.6 }, { 0.23, 0.22, 0.42 },
		{ 0.2, 0.2, 0.2 }, { 0.13, 0.51, 0.41 }, { 0.8, 0.8, 0.8 },
	};
	/* The inverse of the tuning files' matrix, as its rows sum to 1 too */
	static const double inv[3][3] = {
		{ 0.6881, 0.1874, 0.1245 },
		{ 0.1255, 0.6883, 0.1862 },
		{ 0.0387, 0.2512, 0.7101 },
	};
	/* What the rear camera needs in warm indoor light, measured */
	static const double gains[3] = { 1.26, 1.0, 2.51 };

	std::vector<float> scene(kWidth * kHeight);
	for (unsigned int y = 0; y < kHeight; y++) {
		for (unsigned int x = 0; x < kWidth; x++) {
			const double *p = patches[y * 3 / kHeight * 4 + x * 4 / kWidth];
			const unsigned int c = (y & 1) ? ((x & 1) ? 1 : 2)
						       : ((x & 1) ? 0 : 1);
			scene[y * kWidth + x] = 1000 / gains[c] *
				(inv[c][0] * p[0] + inv[c][1] * p[1] + inv[c][2] * p[2]);
		}
	}

	return scene;
}

/* Steps of grey from black to light, in the same light as the chart */
constexpr double kSteps[12] = { 0, 0.005, 0.01, 0.02, 0.03, 0.05, 0.08, 0.12, 0.2, 0.3, 0.5, 0.8 };

std::vector<float> greySteps()
{
	std::vector<float> scene(kWidth * kHeight);
	for (unsigned int y = 0; y < kHeight; y++) {
		for (unsigned int x = 0; x < kWidth; x++) {
			const double gain = (y & 1) ? ((x & 1) ? 1.0 : 2.51)
						    : ((x & 1) ? 1.26 : 1.0);
			scene[y * kWidth + x] =
				1000 / gain * kSteps[y * 3 / kHeight * 4 + x * 4 / kWidth];
		}
	}

	return scene;
}

/* NV12 or NV21 in full range to the R, G, B, X that the rest here takes */
void toRgb(const uint8_t *data, unsigned int stride, const Size &size, std::vector<uint8_t> *rgb)
{
	const uint8_t *uv = data + static_cast<size_t>(stride) * size.height;

	rgb->resize(static_cast<size_t>(size.width) * size.height * 4);
	for (unsigned int y = 0; y < size.height; y++) {
		for (unsigned int x = 0; x < size.width; x++) {
			const uint8_t *c = uv + y / 2 * stride + x / 2 * 2;
			const double l = data[y * stride + x], u = c[0] - 128.0, v = c[1] - 128.0;
			uint8_t *p = &(*rgb)[(static_cast<size_t>(y) * size.width + x) * 4];
			p[0] = std::clamp(std::lround(l + 1.402 * v), 0L, 255L);
			p[1] = std::clamp(std::lround(l - 0.344 * u - 0.714 * v), 0L, 255L);
			p[2] = std::clamp(std::lround(l + 1.772 * u), 0L, 255L);
		}
	}
}

/* The mean of each grey step, away from its edges, and the largest cast */
void printSteps(const uint8_t *data, unsigned int stride, const Size &size)
{
	const uint8_t *uv = data + static_cast<size_t>(stride) * size.height;
	double worst = 0;

	for (unsigned int step = 0; step < 12; step++) {
		const unsigned int w = size.width / 4, h = size.height / 3;
		const unsigned int x0 = step % 4 * w, y0 = step / 4 * h;
		double l = 0, u = 0, v = 0;
		unsigned int n = 0;
		for (unsigned int y = (y0 + h / 10) & ~1; y < y0 + h * 9 / 10; y += 2) {
			for (unsigned int x = (x0 + w / 10) & ~1; x < x0 + w * 9 / 10; x += 2, n++) {
				l += (data[y * stride + x] + data[y * stride + x + 1] +
				      data[(y + 1) * stride + x] + data[(y + 1) * stride + x + 1]) / 4.0;
				u += uv[y / 2 * stride + x] - 128.0;
				v += uv[y / 2 * stride + x + 1] - 128.0;
			}
		}
		l /= n, u /= n, v /= n;
		printf("step %.3f: %.1f %.1f %.1f, U %.1f V %.1f\n", kSteps[step],
		       l + 1.402 * v, l - 0.344 * u - 0.714 * v, l + 1.772 * u, u, v);
		/* Brighter is no shadow; there U is up to 4 below grey */
		if (l < 30)
			worst = std::max(worst, std::hypot(u, v));
	}
	printf("shadows: %.1f\n", worst);
}

/* Every 4th 2x2 block of the last frame in the file */
std::vector<float> recording(const std::string &name)
{
	constexpr unsigned int width = 4000, height = 3000, stride = 5000;
	std::ifstream file(name, std::ios::binary | std::ios::ate);
	const long frames = file ? static_cast<long>(file.tellg()) / (stride * height) : 0;
	if (!frames)
		return {};

	std::vector<uint8_t> raw(stride * height);
	file.seekg((frames - 1) * static_cast<long>(raw.size()));
	file.read(reinterpret_cast<char *>(raw.data()), raw.size());
	if (!file)
		return {};

	std::vector<float> scene(kWidth * kHeight);
	for (unsigned int y = 0; y < kHeight; y++) {
		for (unsigned int x = 0; x < kWidth; x++) {
			const unsigned int sx = x / 2 * 8 + x % 2;
			const unsigned int sy = y / 2 * 8 + y % 2;
			const uint8_t *g = &raw[sy * stride + sx / 4 * 5];
			const int v = g[sx % 4] << 2 | (g[4] >> (2 * (sx % 4)) & 3);
			scene[y * kWidth + x] = v - kBlack;
		}
	}
	static_assert(width / 4 == kWidth);

	return scene;
}

double linear(double v)
{
	v /= 255;
	return v <= 0.04045 ? v / 12.92 : std::pow((v + 0.055) / 1.055, 2.4);
}

void measure(const uint8_t *data, unsigned int stride, const Size &size, Row *row)
{
	double r = 0, g = 0, b = 0, lr = 0, lg = 0, lb = 0;
	unsigned int n = 0;

	for (unsigned int y = 0; y < size.height; y += 2) {
		for (unsigned int x = 0; x < size.width; x += 2, n++) {
			const uint8_t *p = data + y * stride + x * 4;
			r += p[0], g += p[1], b += p[2];
			lr += linear(p[0]), lg += linear(p[1]), lb += linear(p[2]);
		}
	}
	row->r = r / n, row->g = g / n, row->b = b / n;
	lr /= n, lg /= n, lb /= n;

	auto f = [](double t) { return t > 0.008856 ? std::cbrt(t) : 7.787 * t + 16.0 / 116; };
	const double fx = f((0.4124 * lr + 0.3576 * lg + 0.1805 * lb) / 0.9505);
	const double fy = f(0.2126 * lr + 0.7152 * lg + 0.0722 * lb);
	const double fz = f((0.0193 * lr + 0.1192 * lg + 0.9505 * lb) / 1.089);
	row->labA = 500 * (fx - fy);
	row->labB = 200 * (fy - fz);
}

} /* namespace */

int main(int argc, char **argv)
{
	std::string input, module, tuning, picture;
	unsigned int frames = 120, latency = 2;
	double light = 1, redLight = 1, blueLight = 1;
	double period = 0;
	int64_t longest = 0;
	unsigned int covered = 0, flash = 0;
	unsigned int depth = 4;
	bool verbose = false, byRequest = false, nv12 = false, half = false, grey = false;
	int c;

	while ((c = getopt(argc, argv, "i:I:T:n:l:L:R:B:p:d:f:o:D:F:qvyHg")) != -1) {
		switch (c) {
		case 'i': input = optarg; break;
		case 'I': module = optarg; break;
		case 'T': tuning = optarg; break;
		case 'n': frames = std::max(2, atoi(optarg)); break;
		case 'l': latency = std::max(1, atoi(optarg)); break;
		case 'L': light = atof(optarg); break;
		case 'R': redLight = atof(optarg); break;
		case 'B': blueLight = atof(optarg); break;
		case 'p': period = std::max(1.0, atof(optarg)); break;
		case 'd': depth = std::max(1, atoi(optarg)); break;
		case 'f': longest = std::max(33333, atoi(optarg)); break;
		case 'o': picture = optarg; break;
		case 'D': covered = std::max(0, atoi(optarg)); break;
		case 'F': flash = std::max(0, atoi(optarg)); break;
		case 'q': byRequest = true; break;
		case 'v': verbose = true; break;
		case 'y': nv12 = true; break;
		case 'H': nv12 = half = true; break;
		case 'g': grey = true; break;
		default:
			std::cerr << "Usage: colour-start -I ipa_softisp.so -T tuning.yaml\n"
				     "  -i frames.raw  a recording instead of the chart\n"
				     "  -n frames -l   latency of the parameters in frames\n"
				     "  -L -R -B       factors for the light, its red and its blue\n"
				     "  -p -d          sensor frames per picture, requests in flight\n"
				     "  -f             longest frame in us\n"
				     "  -o file.ppm    the last picture\n"
				     "  -D             frames with the lens covered, after 60\n"
				     "  -F             frames of a bright flash, after 60\n"
				     "  -q             exposure by request number, as before 0045\n"
				     "  -y -H          NV12 as in the HAL, and at half the size\n"
				     "  -g             steps of grey instead of the chart\n"
				     "  -v             print the frames where something changes\n";
			return 2;
		}
	}

	std::vector<float> scene = !input.empty() ? recording(input) :
				   grey ? greySteps() : chart();
	if (scene.empty()) {
		std::cerr << "no complete frame in " << input << "\n";
		return 2;
	}
	for (unsigned int i = 0; i < scene.size(); i++) {
		const bool oddLine = i / kWidth & 1, oddColumn = i % kWidth & 1;
		scene[i] *= light;
		if (!oddLine && oddColumn)
			scene[i] *= redLight;
		else if (oddLine && !oddColumn)
			scene[i] *= blueLight;
	}

	/* The camera manager is only there for its configuration */
	CameraManager cm;
	auto stats = std::make_unique<SwStatsCpu>(cm);
	SwStatsCpu *statsPtr = stats.get();
	auto debayer = std::make_unique<DebayerCpu>(std::move(stats), cm);

	void *handle = dlopen(module.c_str(), RTLD_NOW);
	void *create = handle ? dlsym(handle, "ipaCreate") : nullptr;
	if (!create) {
		std::cerr << dlerror() << "\n";
		return 2;
	}
	std::unique_ptr<ipa::softisp::IPASoftIspInterface> ipa(
		static_cast<ipa::softisp::IPASoftIspInterface *>(
			reinterpret_cast<IPAInterface *(*)()>(create)()));

	/* The S5KGM1 driver's controls and full mode */
	const auto dir = ControlId::DirectionFlags(ControlId::Direction::In) |
			 ControlId::Direction::Out;
	const ControlId exposureId(V4L2_CID_EXPOSURE, "exposure", "v4l2",
				   ControlTypeInteger32, dir);
	const ControlId gainId(V4L2_CID_ANALOGUE_GAIN, "gain", "v4l2",
			       ControlTypeInteger32, dir);
	const ControlId vblankId(V4L2_CID_VBLANK, "vblank", "v4l2",
				 ControlTypeInteger32, dir);
	const ControlIdMap idMap{
		{ V4L2_CID_EXPOSURE, &exposureId },
		{ V4L2_CID_ANALOGUE_GAIN, &gainId },
		{ V4L2_CID_VBLANK, &vblankId },
	};
	const ControlInfoMap sensorControls(
		ControlInfoMap::Map{
			{ &exposureId, ControlInfo(int32_t{ 8 }, int32_t{ 3188 }, int32_t{ 1000 }) },
			{ &gainId, ControlInfo(int32_t{ 32 }, int32_t{ 512 }, int32_t{ 32 }) },
			{ &vblankId, ControlInfo(int32_t{ 196 }, int32_t{ 62535 }, int32_t{ 196 }) },
		},
		idMap);

	IPACameraSensorInfo info{};
	info.model = "s5kgm1";
	info.bitsPerPixel = 10;
	info.cfaPattern = properties::draft::ColorFilterArrangementGRBG;
	info.pixelArrayArea = info.activeArea = info.analogCrop = Rectangle(0, 0, 8000, 6000);
	info.outputSize = Size(4000, 3000);
	info.pixelRate = 482000000;
	info.minLineLength = info.maxLineLength = 5024;
	info.minFrameLength = 3196;
	info.maxFrameLength = 65535;

	SharedMemObject<DebayerParams> params("softisp_params");
	ControlInfoMap ipaControls;
	bool ccm, lsc;
	if (!params ||
	    ipa->init(IPASettings{ tuning, info.model }, debayer->getStatsFD(),
		      params.fd(), info, sensorControls, {}, &ipaControls, &ccm, &lsc) ||
	    ipa->configure(ipa::softisp::IPAConfigInfo{ info, sensorControls, ControlInfoMap{} },
			   &ipaControls)) {
		std::cerr << "the IPA doesn't start\n";
		return 2;
	}

	StreamConfiguration in, out;
	in.pixelFormat = formats::SGRBG10_CSI2P;
	in.size = Size(kWidth, kHeight);
	in.stride = kStride;
	in.frameSize = kStride * kHeight;
	in.bufferCount = 1;
	out.pixelFormat = nv12 ? formats::NV12 : formats::ABGR8888;
	out.size = debayer->sizes(in.pixelFormat, in.size).max;
	std::tie(out.stride, out.frameSize) =
		debayer->strideAndFrameSize(out.pixelFormat, out.size);
	out.bufferCount = 1;
	if (debayer->configure(in, { std::cref(out) }, ccm, lsc)) {
		std::cerr << "the debayer doesn't take the format\n";
		return 2;
	}
	auto input_ = makeBuffer(in.frameSize), output = makeBuffer(out.frameSize);
	output->_d()->setHalfSize(half);

	/* What the sensor uses, from the frame in the key on */
	std::map<unsigned int, SensorState> sensor{ { 0, { 1000, 32 } } };
	auto stateOf = [&](unsigned int frame) {
		return std::prev(sensor.upper_bound(frame))->second;
	};
	unsigned int frame = 0, sensorFrame = 0;
	Delayed delayed(byRequest ? 16 : 64, { 1000, 32 });

	statsPtr->statsReady.connect(ipa.get(), [&](uint32_t f, uint32_t id) {
		const SensorState s = period ? delayed.get(byRequest ? f : sensorFrame)
					     : stateOf(f);
		ControlList used(sensorControls);
		used.set(V4L2_CID_EXPOSURE, s.exposure);
		used.set(V4L2_CID_ANALOGUE_GAIN, s.gain);
		ipa->processStats(f, id, used, {});
	});
	ipa->setSensorControls.connect(ipa.get(), [&](const ControlList &ctrls, const ControlList &) {
		const SensorState s = {
			ctrls.get(V4L2_CID_EXPOSURE).get<int32_t>(),
			ctrls.get(V4L2_CID_ANALOGUE_GAIN).get<int32_t>(),
		};
		if (period)
			delayed.push(s);
		else
			sensor[frame + latency + 2] = s;
	});

	ipa->start();
	debayer->start();

	/* Parameters are computed some frames before they are used */
	ControlList request(controls::controls);
	if (longest)
		request.set(controls::FrameDurationLimits,
			    std::array<int64_t, 2>{ 33333, longest });
	std::deque<DebayerParams> queue;
	auto compute = [&](unsigned int f) {
		ipa->queueRequest(f, request);
		ipa->computeParams(f);
		queue.push_back(*params);
	};
	for (unsigned int f = 0; f < latency && !period; f++)
		compute(f);

	/*
	 * With -p: the sensor frame of each picture. A frame that comes in takes
	 * a request, or is dropped if none is free. The request is free again
	 * when its picture is done. Runs the sensor until picture f is done.
	 */
	struct Job {
		unsigned int sensorFrame;
		double end;
	};
	std::deque<Job> jobs;
	unsigned int next = 0, computed = 0;
	double busy = 0;
	auto nextPicture = [&]() {
		while (jobs.empty() || jobs.front().end > next) {
			SensorState s;
			if (delayed.apply(next, &s))
				sensor[next + 2] = s;
			/* Frame next - 1 is complete; the first request is late */
			if (next > 3 && jobs.size() < depth) {
				compute(computed++);
				busy = std::max<double>(next, busy) + period;
				jobs.push_back({ next - 1, busy });
			}
			next++;
		}
		sensorFrame = jobs.front().sensorFrame;
		jobs.pop_front();
	};

	std::vector<Row> rows;
	std::vector<uint8_t> rgb;
	std::mt19937 random(1);
	std::normal_distribution<float> normal;
	for (frame = 0; frame < frames; frame++) {
		if (period)
			nextPicture();
		const SensorState s = stateOf(period ? sensorFrame : frame);
		const double gain = s.gain / 32.0;
		const bool dark = frame >= kCovered && frame < kCovered + covered;
		const bool flashed = frame >= kCovered && frame < kCovered + flash;
		const double scale = dark ? 0 : s.exposure * gain / (3100 * 8) * (flashed ? 8 : 1);
		{
			MappedFrameBuffer map(input_.get(), MappedFrameBuffer::MapFlag::Write);
			uint8_t *data = map.planes()[0].data();
			for (unsigned int i = 0; i < scene.size(); i++) {
				/*
				 * Read noise, and shot noise of 6 electrons a
				 * level: as in recordings with gain 1 and 8
				 */
				double v = scene[i] * scale;
				v += normal(random) * std::sqrt(0.35 + 0.04 * gain * gain +
								std::max(v, 0.0) * gain / 6);
				const int q = std::clamp<int>(std::lround(v + kBlack), 0, 1023);
				uint8_t *group = data + i / 4 * 5;
				if (i % 4 == 0)
					group[4] = 0;
				group[i % 4] = q >> 2;
				group[4] |= (q & 3) << (2 * (i % 4));
			}
		}

		const DebayerParams p = queue.front();
		queue.pop_front();
		debayer->process(frame, input_.get(), output.get(), p);
		if (!period)
			compute(frame + latency);

		Row row{};
		row.sensor = s;
		row.red = p.gains.r();
		row.blue = p.gains.b();
		MappedFrameBuffer map(output.get(), MappedFrameBuffer::MapFlag::Read);
		const uint8_t *data = map.planes()[0].data();
		unsigned int stride = out.stride;
		Size size = out.size;
		if (nv12) {
			if (half) {
				size = output->_d()->contentSize();
				stride = std::get<0>(debayer->strideAndFrameSize(out.pixelFormat, size));
			}
			if (grey && frame + 1 == frames)
				printSteps(data, stride, size);
			toRgb(data, stride, size, &rgb);
			data = rgb.data();
			stride = size.width * 4;
		}
		measure(data, stride, size, &row);
		if (frame + 1 == frames && !picture.empty()) {
			std::ofstream file(picture, std::ios::binary);
			file << "P6 " << size.width << " " << size.height << " 255\n";
			for (unsigned int y = 0; y < size.height; y++)
				for (unsigned int x = 0; x < size.width; x++)
					file.write(reinterpret_cast<const char *>(
							   data + y * stride + x * 4), 3);
		}
		rows.push_back(row);
	}

	debayer->stop();
	ipa->stop();

	if (verbose)
		printf("frame lines  gain | red  blue | mean picture | cast\n");
	const Row &last = rows.back();
	double worst = 0, time = 0, recovered = 0;
	unsigned int settled = 0, steady = 0;
	for (unsigned int f = 0; f < rows.size(); f++) {
		const Row &r = rows[f];
		const Row &before = rows[f ? f - 1 : 0];
		const double cast = std::hypot(r.labA - last.labA, r.labB - last.labB);
		worst = std::max(worst, cast);
		if (cast > 5)
			settled = f + 1;
		if (f >= kCovered + covered) {
			time += std::max(1 / 30.0, (r.sensor.exposure + 8) * kLine);
			if (std::abs(r.g - last.g) > 25)
				recovered = time;
		}
		if (std::abs(r.g - last.g) > 10)
			steady = f + 1;
		if (verbose && (!f || r.red != before.red || r.blue != before.blue ||
				r.sensor.exposure != before.sensor.exposure ||
				r.sensor.gain != before.sensor.gain))
			printf("%5u %5d %5.2f | %.2f %.2f |  %3.0f %3.0f %3.0f | %4.1f\n",
			       f, r.sensor.exposure, r.sensor.gain / 32.0, r.red,
			       r.blue, r.r, r.g, r.b, cast);
	}
	printf("last: %d lines, gain %.2f, mean %.0f %.0f %.0f\n", last.sensor.exposure,
	       last.sensor.gain / 32.0, last.r, last.g, last.b);
	if (covered)
		printf("uncovered: normal after %.1f s\n", recovered);
	if (flash) {
		auto exposed = [&](unsigned int f) {
			return rows[f].sensor.exposure * (rows[f].sensor.gain / 32.0);
		};
		double lowest = exposed(kCovered);
		for (unsigned int f = kCovered; f < rows.size(); f++)
			lowest = std::min(lowest, exposed(f));
		printf("flash: down to %.0f %%\n", 100 * lowest / exposed(kCovered));
	}
	printf("worst %.1f settled %u gains %.2f %.2f brightness steady %u\n",
	       worst, settled, last.red, last.blue, steady);

	return 0;
}
