/* SPDX-License-Identifier: LGPL-2.1-or-later */
/*
 * The autofocus of the rear camera (#347) on a PC: libcamera's own focus
 * statistics, IPA and CPU debayer in a closed loop with a simple model of the
 * S5KGM1, its lens and an ISP slower than the sensor. Built and run by
 * focus-scan.sh; exits with 1 if a scenario fails.
 *
 * The scene is a texture that is sharp at one lens position and blurred by
 * the distance to it, by as much as measured on the phone (a letter close by,
 * 2026-12-30: contrast 29 at 512, 45 at the best position 640, 30 at 768). What
 * tells a frame's lens position is a copy of the logic in the simple pipeline
 * handler, as that class needs a device.
 */

#include <algorithm>
#include <cmath>
#include <deque>
#include <dlfcn.h>
#include <functional>
#include <iostream>
#include <map>
#include <memory>
#include <optional>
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

/* A quarter of the sensor's width and height */
constexpr int kWidth = 1000, kHeight = 748;
constexpr unsigned int kStride = kWidth * 5 / 4;
constexpr double kBlack = 64;
/* Times are in sensor frames of 33.3 ms */
constexpr double kFrameMs = 33.3;
constexpr int kMin = 256, kMax = 768, kRest = 512;

struct Scenario {
	std::string name;
	/* The sharp lens position of the middle, and of the rest */
	double middle, border;
	/* Pictures per second, requests in flight */
	double fps = 20;
	unsigned int depth = 4;
	/* How bright, and how much contrast the texture has */
	double light = 1, texture = 1;
	/* What the app asks for at a picture */
	std::map<unsigned int, std::function<void(ControlList &)>> controls = {};
	/* The middle becomes sharp at another position, at a time in seconds */
	double changeAt = 1e9, changeTo = 0;
	/* Count the time to the last change of the state from here */
	double from = 0;
	bool lensFails = false;
	unsigned int pictures = 100;
	/* What it must end with */
	int32_t state = controls::AfStateFocused;
	double target = 0;
	double maxSeconds = 3;
	/* Lens may not have moved at all */
	bool still = false;
	/* More moves than this is hunting */
	unsigned int maxMoves = 1000;
	/* What it must end with: paused or not */
	int32_t pause = controls::AfPauseStateRunning;
	/* The statistics as the GPU debayer takes them, without a GPU */
	bool gpu = false;
	/* A move by hand: the distance must not be reported before it is reached */
	bool manual = false;
};

std::unique_ptr<FrameBuffer> makeBuffer(size_t size)
{
	std::vector<FrameBuffer::Plane> planes(1);
	planes[0].fd = SharedFD(MemFd::create("focus-scan", size));
	planes[0].offset = 0;
	planes[0].length = size;

	return std::make_unique<FrameBuffer>(planes);
}

/* Blotches and lines of several sizes, around 1 */
std::vector<float> texture(double contrast)
{
	std::mt19937 random(7);
	std::uniform_real_distribution<float> uniform(-1, 1);
	std::vector<float> scene(kWidth * kHeight, 1.0f);
	for (int size : { 3, 7, 19 }) {
		std::vector<float> cells((kWidth / size + 1) * (kHeight / size + 1));
		for (float &c : cells)
			c = uniform(random);
		for (int y = 0; y < kHeight; y++)
			for (int x = 0; x < kWidth; x++)
				scene[y * kWidth + x] += contrast * 0.25f *
					cells[y / size * (kWidth / size + 1) + x / size];
	}

	return scene;
}

/* Three box filters are nearly a Gaussian */
std::vector<float> blur(const std::vector<float> &in, double sigma)
{
	std::vector<float> a = in, b(in.size());
	const double width = std::sqrt(4 * sigma * sigma + 1);
	const int r = static_cast<int>((width - 1) / 2);
	const float edge = (width - 1) / 2 - r;

	auto pass = [&](int n, int step, size_t start) {
		auto at = [&](int i) { return a[start + std::clamp(i, 0, n - 1) * step]; };
		float sum = at(0);
		for (int i = 1; i <= r; i++)
			sum += at(i) + at(-i);
		for (int i = 0; i < n; i++) {
			b[start + i * step] = (sum + edge * (at(i - r - 1) + at(i + r + 1))) / width;
			sum += at(i + r + 1) - at(i - r);
		}
	};
	for (int i = 0; i < 3; i++) {
		for (int y = 0; y < kHeight; y++)
			pass(kWidth, 1, y * kWidth);
		std::swap(a, b);
		for (int x = 0; x < kWidth; x++)
			pass(kHeight, kWidth, x);
		std::swap(a, b);
	}

	return a;
}

class Lens
{
public:
	void set(double now, int position)
	{
		from_ = at(now);
		to_ = position;
		/* The driver: steps of at most 64 with 7 ms in between */
		moved_ = now;
		ready_ = now + 7 / kFrameMs * std::ceil(std::abs(to_ - from_) / 64);
	}

	double at(double now) const
	{
		if (now < ready_)
			return from_ + (to_ - from_) * (now - moved_) / (ready_ - moved_);
		/* Rings out in about 10 ms */
		const double t = (now - ready_) * kFrameMs;
		return to_ + (to_ - from_) * 0.1 * std::exp(-t / 5) * std::cos(t);
	}

	double ready() const { return ready_; }

private:
	double from_ = kRest, to_ = kRest;
	double moved_ = -10, ready_ = -10;
};

bool run(const Scenario &sc, const std::string &module, const std::string &tuning,
	 bool verbose)
{
	CameraManager cm;
	auto stats = std::make_unique<SwStatsCpu>(cm);
	SwStatsCpu *statsPtr = stats.get();
	auto debayer = std::make_unique<DebayerCpu>(std::move(stats), cm);

	void *handle = dlopen(module.c_str(), RTLD_NOW);
	void *create = handle ? dlsym(handle, "ipaCreate") : nullptr;
	if (!create) {
		std::cerr << dlerror() << "\n";
		return false;
	}
	std::unique_ptr<ipa::softisp::IPASoftIspInterface> ipa(
		static_cast<ipa::softisp::IPASoftIspInterface *>(
			reinterpret_cast<IPAInterface *(*)()>(create)()));

	const auto dir = ControlId::DirectionFlags(ControlId::Direction::In) |
			 ControlId::Direction::Out;
	const ControlId exposureId(V4L2_CID_EXPOSURE, "exposure", "v4l2", ControlTypeInteger32, dir);
	const ControlId gainId(V4L2_CID_ANALOGUE_GAIN, "gain", "v4l2", ControlTypeInteger32, dir);
	const ControlId vblankId(V4L2_CID_VBLANK, "vblank", "v4l2", ControlTypeInteger32, dir);
	const ControlId focusId(V4L2_CID_FOCUS_ABSOLUTE, "focus", "v4l2", ControlTypeInteger32, dir);
	const ControlIdMap idMap{
		{ V4L2_CID_EXPOSURE, &exposureId },
		{ V4L2_CID_ANALOGUE_GAIN, &gainId },
		{ V4L2_CID_VBLANK, &vblankId },
	};
	const ControlIdMap lensIdMap{ { V4L2_CID_FOCUS_ABSOLUTE, &focusId } };
	const ControlInfoMap sensorControls(
		ControlInfoMap::Map{
			{ &exposureId, ControlInfo(int32_t{ 8 }, int32_t{ 3188 }, int32_t{ 1000 }) },
			{ &gainId, ControlInfo(int32_t{ 32 }, int32_t{ 512 }, int32_t{ 32 }) },
			{ &vblankId, ControlInfo(int32_t{ 196 }, int32_t{ 62535 }, int32_t{ 196 }) },
		},
		idMap);
	const ControlInfoMap lensControls(
		ControlInfoMap::Map{
			{ &focusId, ControlInfo(int32_t{ kMin }, int32_t{ kMax }, int32_t{ kRest }) },
		},
		lensIdMap);

	IPACameraSensorInfo info{};
	info.model = "s5kgm1";
	info.bitsPerPixel = 10;
	info.cfaPattern = properties::draft::ColorFilterArrangementGRBG;
	info.pixelArrayArea = info.activeArea = info.analogCrop = Rectangle(0, 0, 8000, 6000);
	info.outputSize = Size(kWidth, kHeight);
	info.pixelRate = 482000000;
	info.minLineLength = info.maxLineLength = 5024;
	info.minFrameLength = 3196;
	info.maxFrameLength = 65535;

	SharedMemObject<DebayerParams> params("softisp_params");
	ControlInfoMap ipaControls;
	bool ccm, lsc;
	if (!params ||
	    ipa->init(IPASettings{ tuning, info.model }, debayer->getStatsFD(), params.fd(),
		      info, sensorControls, lensControls, &ipaControls, &ccm, &lsc) ||
	    ipa->configure(ipa::softisp::IPAConfigInfo{ info, sensorControls, lensControls },
			   &ipaControls)) {
		std::cerr << "the IPA doesn't start\n";
		return false;
	}
	if (!ipaControls.count(&controls::AfMode)) {
		std::cerr << "no focus controls\n";
		return false;
	}

	StreamConfiguration in, out;
	in.pixelFormat = formats::SGRBG10_CSI2P;
	in.size = Size(kWidth, kHeight);
	in.stride = kStride;
	in.frameSize = kStride * kHeight;
	in.bufferCount = 1;
	out.pixelFormat = formats::ABGR8888;
	out.size = debayer->sizes(in.pixelFormat, in.size).max;
	std::tie(out.stride, out.frameSize) = debayer->strideAndFrameSize(out.pixelFormat, out.size);
	out.bufferCount = 1;
	if (debayer->configure(in, { std::cref(out) }, ccm, lsc)) {
		std::cerr << "the debayer doesn't take the format\n";
		return false;
	}
	if (sc.gpu) {
		/* As DebayerEGL::configure() does it, with its fast shader */
		statsPtr->setWindow(Rectangle((kWidth / 4) & ~3, (kHeight / 4) & ~1,
					      (kWidth / 2) & ~3, (kHeight / 2) & ~1));
		statsPtr->setFocusWindow(Rectangle(0, 0, kWidth, kHeight));
	}
	auto input = makeBuffer(in.frameSize), output = makeBuffer(out.frameSize);

	/* The sensor's exposure and gain from a frame on: right at once */
	struct Exposure {
		int lines, gain;
	};
	std::map<unsigned int, Exposure> exposures{ { 0, { 1000, 32 } } };
	auto exposureOf = [&](unsigned int f) { return std::prev(exposures.upper_bound(f))->second; };

	/* The pipeline handler's idea of the lens */
	Lens lens;
	std::optional<int32_t> commanded;
	std::optional<unsigned int> steadyFrom;
	double settled = 0, now = 0;
	int lowest = kRest, highest = kRest;
	unsigned int moves = 0;

	unsigned int sensorFrame = 0;
	statsPtr->statsReady.connect(ipa.get(), [&](uint32_t f, uint32_t id) {
		const Exposure e = exposureOf(sensorFrame);
		ControlList used(sensorControls), position(lensControls);
		used.set(V4L2_CID_EXPOSURE, e.lines);
		used.set(V4L2_CID_ANALOGUE_GAIN, e.gain);
		if (steadyFrom && sensorFrame >= *steadyFrom)
			position.set(V4L2_CID_FOCUS_ABSOLUTE, *commanded);
		ipa->processStats(f, id, used, position);
	});
	ipa->setSensorControls.connect(ipa.get(), [&](const ControlList &ctrls, const ControlList &lensCtrls) {
		exposures[static_cast<unsigned int>(now) + 2] = {
			ctrls.get(V4L2_CID_EXPOSURE).get<int32_t>(),
			ctrls.get(V4L2_CID_ANALOGUE_GAIN).get<int32_t>(),
		};
		if (!lensCtrls.contains(V4L2_CID_FOCUS_ABSOLUTE))
			return;
		const int p = lensCtrls.get(V4L2_CID_FOCUS_ABSOLUTE).get<int32_t>();
		lowest = std::min(lowest, p);
		highest = std::max(highest, p);
		if (commanded == p)
			return;
		if (commanded)
			moves++;
		commanded = p;
		steadyFrom.reset();
		if (!sc.lensFails)
			lens.set(now, p);
		settled = sc.lensFails ? 1e9 : lens.ready() + 30 / kFrameMs;
	});
	int32_t state = -1, pause = -1;
	bool early = false;
	std::optional<double> focusedAt;
	float dioptres = -1;
	ipa->metadataReady.connect(ipa.get(), [&](uint32_t f, const ControlList &metadata) {
		const int32_t s = metadata.get(controls::AfState).value_or(-1);
		dioptres = metadata.get(controls::LensPosition).value_or(-1);
		pause = metadata.get(controls::AfPauseState).value_or(-1);
		if (sc.manual && dioptres > 9.9 && lens.at(sensorFrame) < kMax - 8)
			early = true;
		if (verbose && s != state)
			printf("    %5.2f s picture %u: state %d, lens %d\n",
			       now * kFrameMs / 1000, f, s, commanded.value_or(0));
		if (s != state && s != controls::AfStateScanning)
			focusedAt = now * kFrameMs / 1000;
		state = s;
	});

	ipa->start();
	debayer->start();

	const std::vector<float> scene = texture(sc.texture);
	std::map<int, std::vector<float>> blurred;
	auto sharpAt = [&](double distance) -> const std::vector<float> & {
		const int key = std::min<int>(std::lround(std::abs(distance) / 4), 128);
		auto it = blurred.find(key);
		if (it == blurred.end())
			it = blurred.emplace(key, blur(scene, 0.4 + key * 4 * 0.012)).first;
		return it->second;
	};

	std::deque<DebayerParams> queue;
	unsigned int computed = 0;
	auto compute = [&]() {
		ControlList controls(controls::controls);
		if (!computed)
			controls.set(controls::AfMode, controls::AfModeContinuous);
		if (auto it = sc.controls.find(computed); it != sc.controls.end())
			it->second(controls);
		ipa->queueRequest(computed, controls);
		ipa->computeParams(computed++);
		queue.push_back(*params);
	};

	struct Job {
		unsigned int sensorFrame;
		double end;
	};
	std::deque<Job> jobs;
	const double period = 1000 / sc.fps / kFrameMs;
	double busy = 0;
	unsigned int next = 0;
	std::mt19937 random(1);
	std::normal_distribution<float> normal;

	for (unsigned int picture = 0; picture < sc.pictures; picture++) {
		/* The start of each sensor frame until the next picture is done */
		while (jobs.empty() || jobs.front().end > next) {
			now = next;
			if (commanded && !steadyFrom && now >= settled)
				steadyFrom = next + 1;
			if (next > 3 && jobs.size() < sc.depth) {
				compute();
				busy = std::max<double>(next, busy) + period;
				jobs.push_back({ next - 1, busy });
			}
			next++;
		}
		sensorFrame = jobs.front().sensorFrame;
		now = jobs.front().end;
		jobs.pop_front();

		const Exposure e = exposureOf(sensorFrame);
		const double gain = e.gain / 32.0;
		const double scale = 400 * sc.light * e.lines * gain / (3100 * 8);
		const double where = lens.at(sensorFrame);
		const bool changed = sensorFrame * kFrameMs / 1000 >= sc.changeAt;
		const std::vector<float> &middle = sharpAt(where - (changed ? sc.changeTo : sc.middle));
		const std::vector<float> &border = sharpAt(where - sc.border);
		{
			MappedFrameBuffer map(input.get(), MappedFrameBuffer::MapFlag::Write);
			uint8_t *data = map.planes()[0].data();
			for (int y = 0; y < kHeight; y++) {
				for (int x = 0; x < kWidth; x++) {
					const int i = y * kWidth + x;
					const bool inside = std::abs(x - kWidth / 2) < kWidth / 4 &&
							    std::abs(y - kHeight / 2) < kHeight / 4;
					double v = (inside ? middle : border)[i] * scale;
					if ((x ^ y) & 1)
						v *= y & 1 ? 0.4 : 0.8;
					v += normal(random) * std::sqrt(0.6 + std::max(v, 0.0) * gain / 6);
					const int q = std::clamp<int>(std::lround(v + kBlack), 0, 1023);
					uint8_t *group = data + i / 4 * 5;
					if (i % 4 == 0)
						group[4] = 0;
					group[i % 4] = q >> 2;
					group[4] |= (q & 3) << (2 * (i % 4));
				}
			}
		}

		const DebayerParams p = queue.front();
		queue.pop_front();
		if (sc.gpu) {
			MappedFrameBuffer map(input.get(), MappedFrameBuffer::MapFlag::Read);
			statsPtr->setFocusMode(p.focusStats);
			statsPtr->processFrame(picture, 0, map);
		} else {
			debayer->process(picture, input.get(), output.get(), p);
		}
	}

	debayer->stop();
	ipa->stop();

	const double seconds = focusedAt.value_or(1e9) - sc.from;
	const double error = commanded.value_or(0) - sc.target;
	const bool ok = state == sc.state && pause == sc.pause && !early && moves <= sc.maxMoves && lowest >= kMin && highest <= kMax &&
			(!sc.target || std::abs(error) <= 24) &&
			seconds <= sc.maxSeconds && seconds > 0 && (!sc.still || !moves);
	printf("%s  %-44s lens %3d", ok ? "ok  " : "FAIL", sc.name.c_str(), commanded.value_or(0));
	if (sc.target)
		printf(" (best %3.0f)", sc.target);
	else
		printf("           ");
	printf("  %4.1f D  state %d%s  after %4.1f s  %2u moves, %d..%d\n",
	       dioptres, state, pause == controls::AfPauseStateRunning ? " " : pause == controls::AfPauseStatePaused ? "p" : "P", seconds, moves, lowest, highest);

	return ok;
}

} /* namespace */

int main(int argc, char **argv)
{
	if (argc < 3) {
		std::cerr << "Usage: focus-scan ipa_softisp.so tuning.yaml [-v] [name]\n";
		return 2;
	}
	const bool verbose = argc > 3 && std::string(argv[3]) == "-v";
	const std::string only = argc > 3 + verbose ? argv[3 + verbose] : "";

	std::vector<Scenario> scenarios;
	auto add = [&](Scenario s) { scenarios.push_back(s); };
	for (double fps : { 30, 20, 12 })
		for (double at : { 300, 440, 512, 640, 750 })
			add({ .name = "sharp at " + std::to_string((int)at) + ", " +
				      std::to_string((int)fps) + " fps",
			      .middle = at, .border = at, .fps = fps, .target = at,
			      .maxSeconds = fps > 25 ? 3.0 : fps > 15 ? 4.0 : 6.0 });

	add({ .name = "dark: a 20th of the light", .middle = 640, .border = 640,
	      .light = 0.05, .target = 640, .maxSeconds = 4.5 });
	add({ .name = "the middle counts, not the border", .middle = 640, .border = 380,
	      .target = 640, .maxSeconds = 4 });
	add({ .name = "nothing to focus on: rest position", .middle = 640, .border = 640,
	      .texture = 0, .state = controls::AfStateFailed, .target = 512, .maxSeconds = 6 });
	add({ .name = "the scene comes nearer after 5 s", .middle = 480, .border = 480,
	      .changeAt = 5, .changeTo = 700, .from = 5, .pictures = 200, .target = 700, .maxSeconds = 4 });
	add({ .name = "nothing changes: no second search", .middle = 640, .border = 640,
	      .pictures = 300, .target = 640, .maxSeconds = 4 });
	add({ .name = "the lens fails: gives up", .middle = 640, .border = 640,
	      .lensFails = true, .state = controls::AfStateFailed, .maxSeconds = 5 });

	const std::vector<Rectangle> corner{ Rectangle(200, 200, 1200, 900) };
	const std::span<const Rectangle> corners{ corner };
	add({ .name = "tap: auto mode, a window in the corner", .middle = 640, .border = 420,
	      .controls = { { 60, [=](ControlList &c) {
					c.set(controls::AfMode, controls::AfModeAuto);
					c.set(controls::AfMetering, controls::AfMeteringWindows);
					c.set(controls::AfWindows, corners);
					c.set(controls::AfTrigger, controls::AfTriggerStart);
				} } },
	      .from = 3, .pictures = 160, .target = 420, .maxSeconds = 4 });
	add({ .name = "pause: the scene changes, the lens doesn't", .middle = 480, .border = 480,
	      .controls = { { 80, [=](ControlList &c) {
					c.set(controls::AfPause, controls::AfPauseImmediate);
				} } },
	      .changeAt = 5, .changeTo = 700, .pictures = 200, .target = 480, .maxSeconds = 4,
	      .pause = controls::AfPauseStatePaused });
	add({ .name = "manual: 10 dioptres", .middle = 512, .border = 512,
	      .controls = { { 0, [=](ControlList &c) {
					c.set(controls::AfMode, controls::AfModeManual);
					c.set(controls::LensPosition, 10.0f);
				} } },
	      .state = controls::AfStateIdle, .target = 768, .maxSeconds = 1, .manual = true });
	add({ .name = "auto without a trigger: stays put", .middle = 640, .border = 640,
	      .controls = { { 0, [=](ControlList &c) {
					c.set(controls::AfMode, controls::AfModeAuto);
				} } },
	      .state = controls::AfStateIdle, .target = 512, .maxSeconds = 1, .still = true });

	/* The camera HAL puts the mode and the metering in every request */
	Scenario hal{ .name = "the HAL's controls in every request", .middle = 640, .border = 420 };
	for (unsigned int i = 0; i < 300; i++)
		hal.controls[i] = [=](ControlList &c) {
			const bool tapped = i >= 60 && i < 160;
			c.set(controls::AfMode, tapped ? controls::AfModeAuto : controls::AfModeContinuous);
			c.set(controls::AfMetering, tapped ? controls::AfMeteringWindows : controls::AfMeteringAuto);
			if (tapped)
				c.set(controls::AfWindows, corners);
			if (i == 61)
				c.set(controls::AfTrigger, controls::AfTriggerStart);
			if (i == 160)
				c.set(controls::AfPause, controls::AfPauseResume);
		};
	/* Requests are ahead of the pictures: stop before the next change */
	hal.pictures = 55;
	hal.target = 640;
	add(hal);
	hal.name = "the same, then a tap in the corner";
	hal.pictures = 155;
	hal.target = 420;
	hal.from = 3;
	add(hal);
	hal.name = "the same, and back to continuous";
	hal.pictures = 300;
	hal.target = 640;
	hal.from = 8;
	add(hal);

	/* A region that follows something: elsewhere in every 3rd request */
	Scenario follow{ .name = "a region that keeps moving", .middle = 640, .border = 640 };
	for (unsigned int i = 0; i < 400; i++)
		follow.controls[i] = [=](ControlList &c) {
			const Rectangle region(i / 3 % 2 ? 2000 : 4500, 2000, 1500, 1500);
			c.set(controls::AfMode, controls::AfModeContinuous);
			c.set(controls::AfMetering, controls::AfMeteringWindows);
			c.set(controls::AfWindows, std::span<const Rectangle>(&region, 1));
			if (i == 20)
				c.set(controls::AfPause, controls::AfPauseDeferred);
		};
	follow.pictures = 200;
	follow.target = 640;
	follow.pause = controls::AfPauseStatePaused;
	add(follow);
	follow.name = "a region that keeps moving, the lens fails";
	follow.lensFails = true;
	follow.state = controls::AfStateFailed;
	follow.target = 0;
	follow.maxSeconds = 5;
	add(follow);
	/* Without a trigger: a scan that ends, and then rest for 60 frames */
	follow = { .name = "a region that keeps moving, no trigger", .middle = 640, .border = 640,
		   .controls = follow.controls };
	follow.controls[20] = follow.controls[21];
	follow.pictures = 85;
	follow.target = 640;
	follow.maxMoves = 6;
	add(follow);
	/* A hand that shakes: a region that hardly moves is the same one */
	Scenario shake{ .name = "a region that shakes: one search", .middle = 610, .border = 610 };
	for (unsigned int i = 0; i < 300; i++)
		shake.controls[i] = [=](ControlList &c) {
			const Rectangle region(3000 + i / 3 % 2 * 100, 2500, 1500, 1500);
			c.set(controls::AfMode, controls::AfModeContinuous);
			c.set(controls::AfMetering, controls::AfMeteringWindows);
			c.set(controls::AfWindows, std::span<const Rectangle>(&region, 1));
		};
	shake.pictures = 295;
	shake.target = 610;
	add(shake);

	/* The GPU's statistics for the exposure cover only the middle half */
	add({ .name = "GPU: the middle", .middle = 640, .border = 380, .target = 640, .gpu = true });
	add({ .name = "GPU: a tap in the corner", .middle = 640, .border = 420,
	      .controls = { { 60, [=](ControlList &c) {
					c.set(controls::AfMode, controls::AfModeAuto);
					c.set(controls::AfMetering, controls::AfMeteringWindows);
					c.set(controls::AfWindows, corners);
					c.set(controls::AfTrigger, controls::AfTriggerStart);
				} } },
	      .from = 3, .pictures = 160, .target = 420, .maxSeconds = 4, .gpu = true });

	/* A second tap while the first still scans */
	Scenario taps{ .name = "a tap, and another one in the middle of it", .middle = 640, .border = 420 };
	for (unsigned int i : { 60, 72 })
		taps.controls[i] = [=](ControlList &c) {
			const Rectangle region = i == 60 ? corner[0] : Rectangle(3500, 2500, 1000, 1000);
			c.set(controls::AfMode, controls::AfModeAuto);
			c.set(controls::AfMetering, controls::AfMeteringWindows);
			c.set(controls::AfWindows, std::span<const Rectangle>(&region, 1));
			c.set(controls::AfTrigger, controls::AfTriggerStart);
		};
	taps.pictures = 160;
	taps.target = 640;
	taps.from = 3;
	taps.maxSeconds = 4;
	add(taps);

	/* A lock right after a scan has started, before it measured anything */
	Scenario lock{ .name = "locked at the start of a scan: as it was", .middle = 480, .border = 700 };
	lock.controls[100] = [=](ControlList &c) {
		c.set(controls::AfMetering, controls::AfMeteringWindows);
		c.set(controls::AfWindows, corners);
	};
	lock.controls[101] = [=](ControlList &c) {
		c.set(controls::AfPause, controls::AfPauseImmediate);
	};
	lock.pictures = 150;
	lock.target = 480;
	lock.maxSeconds = 6;
	lock.pause = controls::AfPauseStatePaused;
	add(lock);
	lock.name = "the same, unlocked: scans after all";
	lock.controls[150] = [=](ControlList &c) {
		c.set(controls::AfPause, controls::AfPauseResume);
	};
	lock.pictures = 230;
	lock.target = 700;
	lock.from = 7;
	lock.maxSeconds = 4;
	lock.pause = controls::AfPauseStateRunning;
	add(lock);

	bool ok = true;
	/* PART=1/4: the second quarter of them, to run the parts side by side */
	unsigned int part = 0, parts = 1, number = 0;
	const char *env = getenv("PART");
	if (env && (sscanf(env, "%u/%u", &part, &parts) != 2 || part >= parts)) {
		std::cerr << "PART has to be like 1/4\n";
		return 2;
	}
	for (const Scenario &s : scenarios)
		if (s.name.find(only) != std::string::npos && number++ % parts == part)
			ok &= run(s, argv[1], argv[2], verbose);

	return ok ? 0 : 1;
}
