# Mainline camera: the software ISP on the GPU (#317)

Research for Forgejo #317 (part of #87, follows #239), 2026-12-18: step 1
(research) and the start of step 2 (PC bench). No phone, no image build.
Steps 1-3 of the plan (series patches 0028-0031, Android build, HAL switch)
are done on the desk: section 10. The phone results of p1221w and the fixes after them
(input import, stage times, Mesa's property reads): section 11.
Labels as in CAMERA.md: *source* (code or page read), *observed* (run here
or in a log), *guess*.

## 1. Summary

- Our pinned libcamera (upstream `8b48f906`, 2026-12-16, plus patches
  0001-0026; upstream has nothing newer) already has a complete GPU debayer,
  `DebayerEGL`: RAW10 packed CSI-2 in, black level, white balance, colour
  matrix (so 0027's CCM costs nothing extra there), lens shading (LSC), contrast
  and gamma in one GLES 2 fragment shader, output **RGB only** (XRGB/ARGB/XBGR/ABGR8888).
- It already ran on this phone (#239, `~/doha/mainline/logs/p1221l-libcamera/`,
  libcamera's tools only, not the HAL): FD610, 1440x1080 and 1920x1080 at
  30 fps, full size 18 fps, about half the CPU of the CPU path (observed,
  section 3).
- **NV12 output does not exist upstream**, and no series on the list adds it
  (section 4). I wrote it (two extra passes, `317-gpu-nv12-bench.patch`), and
  on the PC with llvmpipe its NV12 matches a reference conversion of the same
  picture to within ±1 level (observed, section 5).
- Android: Android's `libEGL` refuses the surfaceless platform that libcamera
  asks for (source), so the provider must either load Mesa's EGL directly
  (what the phone test of #239 did) or libcamera must use `eglGetDisplay`
  there. The platform SELinux policy already gives `hal_camera_default` the
  GPU (`gpu_sphal_use`, source). The Android build excludes the EGL code today.
- Recommendation: go on (section 8), about 4-5 working days to the ticket's
  stop condition, with two real risks: picture quality of the GPU's
  downscale (no 2x2 binning) and importing gralloc's NV12 buffers.

## 2. What the GPU path does at our pin (source)

Files (in the pinned tree; same in upstream `8b48f906`):
`src/libcamera/software_isp/debayer_egl.{h,cpp}`, `src/libcamera/egl.cpp`,
`include/libcamera/internal/egl.h`, `src/libcamera/shaders/`.

| Item | What it does | Where |
|---|---|---|
| Selection | built when meson finds `egl` and `glesv2` (`-Dsoftisp-gpu`, default auto, sets `HAVE_DEBAYER_EGL`); at run time `software_isp.mode` in `configuration.yaml` or env `LIBCAMERA_SOFTISP_MODE=cpu\|gpu`. Unset means GPU first, CPU if no EGL display | `software_isp/meson.build`, `software_isp.cpp:108-133`, `global_configuration.cpp:121` |
| Display | `eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA)`, no GBM any more | `egl.cpp:316-334` (`probeDisplay`) |
| Context | `EGL_PBUFFER_BIT` config, `EGL_OPENGL_ES2_BIT`, context version 2, no surface (`EGL_KHR_surfaceless_context`) | `egl.cpp` `initEGLContext` |
| Input | 8-bit, RAW10/12 unpacked or CSI-2 packed, any standard Bayer order. Our sensor: `SGRBG10_CSI2P` through `bayer_1x_packed.frag` | `debayer_egl.cpp:54-98, 204-245` |
| Input buffer | dma-buf import as `DRM_FORMAT_R8` (`EGL_EXT_image_dma_buf_import`, linear, offset 0); if the import fails, mmap and `glTexImage2D` per frame | `debayer_egl.cpp:512-562`, `egl.cpp:174-240` |
| Output | `XRGB/ARGB/XBGR/ABGR8888` only; output dma-buf imported as `DRM_FORMAT_ARGB8888` and rendered into (FBO), stride aligned to 256 bytes | `debayer_egl.cpp:59-62, 374-379, 564-595` |
| Shader steps | black level, LSC (`texture2D(lsc_tex) * 4.0`, UQ2.6 table from the IPA's `Lsc`), clamp(rgb * awb), `ccm * rgb` (the IPA's combined matrix), contrast curve, `pow(rgb, gamma)` | `shaders/bayer_1x_packed.frag`, `bayer_unpacked.frag:116-136` |
| Size | one output, any size up to the input less a border. It **scales the whole view** (projection matrix, nearest raw texels), it doesn't crop like the CPU path, and it doesn't bin | `debayer_egl.cpp:400-457, 723-750` |
| Statistics | still on the CPU (`SwStatsCpu`), every 4th frame, from an mmap of the input | `debayer_egl.cpp:647-664` |
| Sync | `glFlush` after the draw, `glFinish` per frame before the buffers go back | `debayer_egl.cpp:620, 666`, `egl.cpp:91-108` |
| GLES needs | GLES 2.0 + `GL_OES_EGL_image_external` pragma, `glEGLImageTargetTexture2DOES`, `eglCreateImageKHR`, 4 texture units; GL_RG for unpacked input | `debayer_egl.cpp:146, 687-690` |

The front camera gives 2880x2160 RAW10 with a 3600-byte stride. The GPU
can't import that (freedreno wants a pitch aligned to 64 bytes, guess from
the failure; 3840 imports), so every frame goes the upload way: "Importing
input DMABuf failed, falling back to upload" (observed, p1221l). CAMSS
ignores a bigger stride ("Requested 3840, got 3600", observed).

## 3. Measured on the phone already (#239, observed)

From `~/doha/mainline/logs/p1221l-libcamera/` (2026-12-17, libcamera's
`cam`-based `phone-run.sh` and `softisp-bench`, Mesa from the image loaded
directly, root, no HAL, no SELinux in the way). The CPU numbers are from before
the NEON binned path (0011), so they overstate the CPU path a bit.

| Run | GPU | CPU path |
|---|---|---|
| live 1920x1080, 30 fps asked | 29.8 fps; 300 frames in 13.1 s, 2.9 s user + 3.6 s sys = about 50 % of a core (startup included) | 150 frames in 7.5 s, 6.7 + 1.8 s = about 114 % (after 0011) |
| live 1440x1080 / 1280x720 | 30.0 / 30.0 fps | 22.9 / 28.2 fps (2 threads, before 0011) |
| live full 2872x2160 | 18.2 fps (GPU at max clock: 18.3, so not GPU-bound) | 6.4 fps |
| bench 1920x1080, upload (stride 3600) | 23 ms/frame wall, 7.1 ms CPU | 51 ms wall, 90 ms CPU (2 threads) |
| bench 1920x1080, imported (stride 3840) | 16 ms wall, 3.3 ms CPU | - |
| bench 1440x1080, imported | 13 ms wall, 3.1 ms CPU | 40 ms wall, 69 ms CPU |

So the GPU path holds 30 fps at the preview and 1080p sizes, and the CPU
left per frame is mostly the upload copy and the statistics. Importing
instead of uploading halves it again.

## 4. Upstream after our pin

Our pin is upstream master (`git log 8b48f906..origin/master` is empty on
2026-12-18). On the mailing list (subject indexes October-December 2026,
https://lists.libcamera.org/pipermail/libcamera-devel/; patchwork refused
connections from here):

- **No NV12/YUV output for the GPU ISP** anywhere. The `YUV_*.frag` files in
  `src/libcamera/shaders/` are qcam's viewer shaders (YUV in, RGB out),
  not built into libcamera (`shaders/meson.build` lists only the Bayer ones).
- "[RFC PATCH v2 00/26] gpuisp multipass + fixes", Bryan O'Donoghue,
  2026-11-18 (https://lists.libcamera.org/pipermail/libcamera-devel/2026-November/063678.html):
  renames `DebayerEGL` (to `SoftwareIspInstance`/GPU pipeline classes),
  splits into passes (black level/normalise into a float texture, then one
  demosaic shader for packed and unpacked), ping/pong textures, fixes centre
  texel selection. RFC, not merged. "Once this series lands we are in pretty
  good shape to tackle GPU stats." An NV12 pass would fit its pass classes
  well, but it would conflict with a patch on today's `DebayerEGL`.
- Other series in flight: "Add GPU benchmarking to SoftISP eGL" v3, which adds
  GL extension and version checks ("Ensure required extensions are
  supported"); "Align GPU cropping and statistics" v5 (centre the GPU crop,
  statistics on the visible crop); monochrome formats on the GPU v10;
  "Primitive software ISP denoising" RFC (December).
- Merged before our pin (for the record): LSC on the GPU (2026-10-22),
  GL_RG dmabuf import fix, frame caching, 12-bit packed input, EGL probe
  before `DebayerEGL`.

Watch the extension-check series: Android's `libEGL` filters the extension
string to its own list, and `EGL_EXT_image_dma_buf_import` isn't on it
(`frameworks/native/opengl/libs/EGL/egl_platform_entries.cpp:85-150`,
source), although the call itself is passed down to Mesa. With that series
the GPU path would refuse to start under Android's libEGL.

## 5. NV12 output: the change and the PC bench

**Design** (`docs/mainline/317-gpu-nv12-bench.patch`, against upstream
`8b48f906`; the libcamera part also applies to our Android series):

1. The existing debayer shader renders into an internal RGBA8 texture of the
   output size (texture unit 3, linear filtering) instead of the output buffer.
2. Y pass: the Y plane of the output dma-buf is imported as `DRM_FORMAT_R8`
   (offset 0, the buffer's stride) and rendered at full size:
   `Y = 0.299 R + 0.587 G + 0.114 B`.
3. UV pass: the UV plane is imported as `DRM_FORMAT_GR88` (memory order
   R, G = U, V) at the plane's offset (`planes()[1]`, else stride x height),
   width/2 x height/2. Each fragment samples the RGB texture at the corner of
   its 2x2 block, where linear filtering gives the mean of the four pixels:
   `U = -0.1687 R - 0.3313 G + 0.5 B + 128`, `V = 0.5 R - 0.4187 G - 0.0813 B + 128`.

That is BT.601 full range (sYCC), the same as the CPU writer of 0002
(`debayerLinePair`: `(77 R + 150 G + 29 B + 128) >> 8`, chroma from the mean
of 2x2) and the colour space the pipeline reports; Android's JPEG and the
encoder path take it as the CPU path's output today. NV12 stride is aligned
to 128 bytes as in 0002 (Qualcomm minigbm). `eGLImage::offset_` (declared,
"reserved") is now used for the plane offset.

**Bench** (observed, 2026-12-18): `softisp-bench` (from #239, in
`~/doha/mainline/camera-tools/libcamera/src/libcamera`) with `-f nv12`,
built in `doha-libcamera-build:1` with Mesa llvmpipe, the recorded frames
from `p1221l` (`cam2-bright`, `cam3`), 9 frames each, then the last frame
compared with the RGB output of the same run converted in Python:

| Scene | Y mean / max diff | U mean / max | V mean / max | Y vs 0002's integer formula |
|---|---|---|---|---|
| bright, 1920x1080 | -0.04 / 0.62 | +0.04 / 1.03 | +0.01 / 1.03 | max 1.0 |
| dim, 1920x1080 | -0.02 / 0.59 | +0.05 / 1.01 | -0.01 / 0.99 | max 1.0 |

The 2872x2160 (stride 2944) and 1440x1080 outputs ran without errors too.
On llvmpipe the two passes add 25-30 % to the GPU time (1920x1080: 3.7 to
4.8 ms); that number means nothing for the Adreno. Pictures and the script stay
local (`bench-out`, `cmp.py`).

Not done yet: the NV12 path on the phone's GPU, the cost of the extra RGBA
round trip on the A610 (a 1080p RGBA8 texture is 8 MB written and read
again per frame; guess 2-4 ms), and a single-pass version (Y written by the
debayer pass through a second render target, UV from it at half size), which
would only matter if the A610 is short of time.

## 6. Android side

**Mesa in the product** (source: `device.mk`, `mesa/build-mesa.sh`,
`mesa/Android.bp`): Mesa 26.1 freedreno, meson + NDK, `-Dplatforms=android
-Dgbm=disabled`, installed as `/vendor/lib64/egl/libEGL_mesa.so`,
`libGLESv2_mesa.so`, `libgallium_dri.so`; `ro.hardware.egl=mesa`; GLES 3.2 on
FD610; SurfaceFlinger runs on it. Mesa's surfaceless platform is built in
whatever `-Dplatforms` says (it is how the #239 phone test got a display).

**Getting a display in the provider.** Android's `libEGL` loader accepts only
`EGL_PLATFORM_ANDROID_KHR` in `eglGetPlatformDisplay` and returns
`EGL_BAD_PARAMETER` for anything else (`egl_platform_entries.cpp:252-256`,
source), so `probeDisplay()` fails and libcamera falls back to the CPU. Two ways:

- A. Link libcamera to Mesa's `libEGL_mesa.so`/`libGLESv2_mesa.so`
  directly, as `camera-tools/libcamera/build.sh` did for the phone test
  (proven on this phone, observed, but there with `LD_LIBRARY_PATH`). In
  Soong: depend on the `libEGL_mesa`/`libGLESv2_mesa` prebuilts. No rpath
  needed: the vendor default linker namespace searches `/vendor/${LIB}/egl`
  (`system/linkerconfig/contents/namespace/vendordefault.cc:46`, source), so
  `libEGL_mesa.so` and its `libgallium_dri.so` are found there.
  No EGL blob cache: shaders compile at each provider start (tens of ms, guess).
- B. Patch `probeDisplay()` to use `eglGetDisplay(EGL_DEFAULT_DISPLAY)` on
  Android, through the platform `libEGL` (an LLNDK library, allowed for vendor
  code). Mesa's Android platform has pbuffer-less contexts
  (`EGL_KHR_surfaceless_context` is on Android's list) and its dma-buf import
  is in the common DRI2 code, so it should work, but not run yet (guess).
  It keeps the blob cache. Needs the extension-check caveat of section 4.

Start with A (known to work), keep B as the cleaner follow-up.

**SELinux** (source: `system/sepolicy` of the 24.0 mainline tree, our
`sepolicy/vendor/`):

| Need | Status |
|---|---|
| open `/dev/dri/renderD128` (`gpu_device`), read `sysfs_gpu` | platform: `vendor/hal_camera_default.te` has `gpu_sphal_use(hal_camera_default)`, and `private/gpu_sphal_domain.te` gives that attribute `gpu_device:chr_file rw_file_perms` |
| load the Mesa libraries | `/vendor/lib64/egl/*` and `libdrm.so` are `same_process_hal_file` (ours), which every domain may map (`private/domain.te:181-185`) |
| graphics properties (`graphics_config_prop`) | platform `hal_camera_default.te` |
| allocator client, mapper | ours (`hal_client_domain(hal_camera_default, hal_graphics_allocator)`) |
| `vendor_graphics_prop` | ours, for all allocator clients (`graphics.te`) |
| whatever else Mesa touches (e.g. `/sys/dev/char/226:*` lookups, debug properties) | unknown: look for `avc: denied` of `hal_camera_default` on the first run |

So probably no new rule, or one or two from the first run.

**Build** (source: 0013 `Android.bp`): `egl.cpp` and `debayer_egl.cpp` are
in `exclude_srcs`, `meson_generated/config.h` has no `HAVE_DEBAYER_EGL`, and
there is no generated `glsl_shaders.h` (meson makes it with
`utils/gen-shader-headers`). All three have to be added.

**HAL** (source: patches 0002, 0011, 0012, 0026): the HAL asks the software
ISP for one picture (binned 1440x1080, full size for a large photo, or a 1:1
crop for a large video) in NV12 and scales it with libyuv. With the GPU:
- its buffers come from gralloc (minigbm msm) through the HAL's frame buffer
  allocator; the GPU imports them by fd, so the planes' offsets and the
  stride must be right (2 planes or offset = stride x aligned height);
- the GPU always scales the whole view, so the "1:1 crop" case becomes a
  scaled full view, and the reported crop (0026) must say so;
- the GPU sampling at 2x downscale reads single demosaiced points, while 0011
  averages 2x2 (less noise); compare on the phone, and add a downscale pass if
  it looks worse (guess);
- the property to choose: read e.g. `persist.vendor.doha.camera.isp`
  (`cpu`/`gpu`) in the provider before the `CameraManager` starts and set
  `LIBCAMERA_SOFTISP_MODE` from it; the CPU path stays the fallback when EGL
  fails (libcamera already does that).

**Other devices**: Android camera HALs on Qualcomm use the hardware ISP, not
the GPU. GPU work in a camera provider is common in Google's own HALs
(the platform rule `gpu_sphal_use(hal_camera_default)` exists for it), and
the Pixel 4a / raspberry-vanilla libcamera ports (CAMERA.md 6.2) use the
CPU software ISP.

## 7. Lens shading

The shader applies LSC when the IPA's `Lsc` algorithm is in the tuning file
(`lscEnabled`). It needs tables: flat-field pictures (evenly lit white paper
or an opal diffuser, filling the frame) at two or three colour temperatures,
processed with the `softisp` tuning script that is on the list as an RFC
("softisp tuning script for LSC", October/November 2026). No chart needed.
Until then, a mild radial table made by hand from one flat-field frame would
already help the dark corners (guess).

## 8. Plan, stop conditions, effort

| Step | Work | Stop when | Effort (guess) |
|---|---|---|---|
| 1 | Turn the bench patch into a series patch (0028) on `DebayerEGL`; bench NV12 vs the CPU NV12 path of 0002 on the same frames (add 0002's writer to the bench tree) | mean difference within a few levels, no crash at all output sizes | 0.5 day |
| 2 | Android build: EGL sources in `Android.bp`, `HAVE_DEBAYER_EGL`, generated `glsl_shaders.h`, Mesa linked (way A) | `libcamera.so` builds and its `NEEDED` + runpath resolve on the image | 0.5-1 day |
| 3 | HAL: mode property, NV12 gralloc buffers imported (offsets, stride), view/crop reporting for the GPU's scaling | provider starts in both modes on the PC build, `test/run.sh` passes | 1 day |
| 4 | Phone: preview and 1080p recording in both modes, `avc: denied`, provider CPU (`top`), fps (`dumpsys media.camera`), temperatures, pictures side by side | ticket's stop condition, or a measured reason to stop | 1 day |
| 5 (optional) | CAMSS: honour a padded `bytesperline` so the input imports (saves the upload copy); LSC tables from flat-field frames | import works, CPU per frame lower again | 0.5-1 day each |

Stop early if step 4 shows the GPU path below 30 fps at 1080p with NV12, or
the provider's CPU not clearly below the CPU path: then keep the CPU path,
and keep only the lens shading idea for the CPU (CAMERA.md 6.1.4).

Total for steps 1-4: about 3-4 days, 4-5 with step 5.

## 9. Sources

- libcamera at our pin: `software_isp/debayer_egl.cpp`, `egl.cpp`,
  `shaders/bayer_*.frag`, `software_isp.cpp`, `global_configuration.cpp`
  (line numbers above are from the pinned tree with 0001-0026).
- Upstream git (`https://git.libcamera.org/libcamera/libcamera.git`, HEAD
  `8b48f906` on 2026-12-18) and its log of the GPU files.
- libcamera-devel subject indexes 2026-10 to 2026-12; the multipass cover
  letter linked in section 4. Search results: GPUISP series on patchwork
  (https://patchwork.libcamera.org/cover/25653/, v10), libcamera 0.7 release
  (https://lists.libcamera.org/pipermail/libcamera-devel/2026-January/057034.html),
  Phoronix on 0.7 (https://www.phoronix.com/news/libcamera-0.7: "15x" GPU
  debayer with CCM on an RB5).
- Android: `frameworks/native/opengl/libs/EGL/egl_platform_entries.cpp`,
  `egl_display.cpp`; `system/sepolicy/vendor/hal_camera_default.te`,
  `private/gpu_sphal_domain.te`, `public/te_macros` (24.0 mainline tree).
- Ours: `mainline/android/device/motorola/amogus_doha_mainline/device.mk`,
  `sepolicy/vendor/`, `mainline/android/mesa/`; camera patches 0002, 0011,
  0012, 0013, 0026; phone logs `~/doha/mainline/logs/p1221l-libcamera/`.

## 10. Implementation, desk part (2026-12-18)

Series patches in `mainline/android/camera/patches/`, after 0027 (colour
matrix, branch `camera-ccm-239`). They don't touch 0027's file, so they
apply with or without it; checked the way `build.sh sync` applies them (git
archive of the pin, `git apply` 0001-0031 in a directory outside git):
clean.

| Patch | What |
|---|---|
| 0028 | `DebayerEGL` NV12 output: debayer into an RGBA texture, then a Y pass and a half-size UV pass (BT.601 full range, as 0002). Y plane at `planes()[0].offset`, UV at `planes()[1]` fd/offset when the buffer has a second plane (gralloc), else after the Y rows; stride aligned to 128 (as 0002 and the HAL's allocator). After `glFinish`, a `DMA_BUF_IOCTL_SYNC` read on the planes, as the CPU reads them next from cached system dma-heap buffers |
| 0029 | Binned NV12: honours `FrameBuffer::Private::setHalfSize()` like 0011 (whole frame at half size, rows of the half width, content size reported); the scaled view is centred (upstream anchored it at the origin); `Debayer::scaledView()` so that the simple pipeline reports the GPU's ScalerCrop as the scaled whole view (0025's 1:1 crop stays for the CPU) |
| 0030 | Android.bp: `egl.cpp`, `debayer_egl.cpp` built; `HAVE_DEBAYER_EGL` in `meson_generated/config.h`; genrule `doha-libcamera-shaders` makes `shaders/glsl_shaders.h` with `od`/`sed` (a genrule has no python3; output byte-identical to `gen-shader-header.py`, checked); `gl_headers`; links `libEGL_mesa` and `libGLESv2_mesa` (way A of section 6) |
| 0031 | HAL: reads `persist.vendor.doha.camera.gpu_isp` in `CameraHalManager::init()` before the `CameraManager` and sets `LIBCAMERA_SOFTISP_MODE=gpu` for `1`, else `cpu` (libcamera would otherwise try the GPU first). An env variable set by hand wins |

Sepolicy: `persist.vendor.doha.camera.gpu_isp` labelled
`vendor_doha_camera_switch_prop` (the camera's off switch: root and the build
set it), `get_prop(hal_camera_default, ...)`. Nothing else added: GPU node,
`sysfs_gpu` and Mesa's libraries are allowed already (section 6).

### 10.1 Choices

- **EGL display: way A (Mesa's libEGL linked directly).** The note's choice,
  and libcamera's surfaceless code path is what already ran on this phone; no
  Android-only change to `probeDisplay()`; Mesa's own extension string, so
  the extension check that upstream plans can't trip on Android's filtered
  list (section 4). Costs: Mesa's libraries are mapped into the provider in
  CPU mode too (not initialised: no display is made); no EGL blob cache, so
  the shaders compile at each stream start. Way B (`eglGetDisplay` through
  Android's libEGL, Mesa loaded only in GPU mode) stays the follow-up if the
  mapping in CPU mode matters.
- **GPU path geometry**: the HAL's stream choices stay as for the CPU
  (0012/0022). Binned previews: whole frame at 1440x1080. Large photo: full
  size. Large video: the largest stream's size, now the whole view scaled
  (cut top and bottom for 16:9) instead of a 1:1 crop; ScalerCrop says so.
- **Binned quality**: the GPU draws demosaiced points at half size; 0011
  averages 2x2. Kept simple (cheapest on the GPU); if the phone shows more
  noise, debayer at full size into the RGBA texture and let the Y/UV passes
  average (linear filtering at block corners), at the cost of a full-size
  debayer per frame.

### 10.2 PC bench (observed, llvmpipe)

`softisp-bench` (camera-tools) with `-f nv12` and a new `-b` (binned), built
in `doha-libcamera-build:1` against the series tree 0001-0031 (+ 0027),
frames of `p1221l` (`cam2-bright`, `cam3`), 9 frames, last frame compared
(GPU minus CPU, levels):

| Scene, size | Y mean / mean abs / p99 abs | UV mean / mean abs / p99 abs |
|---|---|---|
| bright, full 2872x2160 | +0.98 / 0.98 / 2 | +0.09 / 0.30 / 2 |
| dim, full | +1.47 / 1.52 / 7 | +0.55 / 1.14 / 7 |
| bright, binned 1440x1080 | +0.88 / 2.09 / 10 | +0.12 / 1.49 / 8 |
| dim, binned | +1.26 / 2.03 / 9 | -0.13 / 1.55 / 7 |

Full size: the GPU is about 1 level brighter (shader `pow` gamma vs the CPU's
lookup table), otherwise equal, and on the same pixels (a 2-pixel shift makes
the mean abs difference 3x). Binned: same means, about 2 levels per pixel of
noise and aliasing difference (section 10.1). 1920x1080 and 1440x1080
(scaled) ran without errors too. Pictures stay local
(`g317/out`).

### 10.3 Builds checked on the desk

- Host meson build (gcc, `-Werror`) of the series tree with the GPU debayer
  and softisp-bench: clean. Needs upstream's `utils/codegen/gen-formats.py`
  in the tree (our tree's copy is older; the Android build doesn't use it).
- NDK r29 clang cross build (aarch64 android35, `-Werror`), linked against
  the image's `libEGL_mesa`/`libGLESv2_mesa`: clean; `libcamera.so` NEEDs
  `libEGL_mesa.so` and `libGLESv2_mesa.so`.
- `camera/test/run.sh` (HAL checks on the PC) against the patched tree: ok.
- Not done: the Soong build (no Android build container in this step). The
  genrule's toybox `od`/`sed` and the `gl_headers` dependency are unverified
  there.

### 10.4 Unverified (guesses)

- freedreno importing gralloc/dma-heap NV12 planes: Y as `R8`, UV as `GR88`
  at the UV offset. The UV offset of a HAL buffer (stride x height, e.g.
  1920 x 1080) is not page aligned; Mesa has no such rule as far as known
  (guess). Failure shows as "Importing the NV12 planes failed" and a frame
  error.
- SELinux: Mesa's surfaceless platform finds the render node with
  `drmGetDevices2`, which reads `/sys/dev/char/226:*` links and files under
  the GPU's sysfs node (`sysfs` label, not `sysfs_gpu`). If denied,
  `eglInitialize` fails and libcamera uses the CPU ("EGL not available,
  falling back to CPU debayer"). Rules to add then, from the denials.
- Fallback: only a failing EGL display falls back to the CPU. A shader or
  NV12 import failure in `DebayerEGL::start()`/`process()` fails the stream
  (camera error), not a CPU fallback.
- A610 cost of the extra RGBA round trip (section 5) and of the two passes.

### 10.5 Phone checks for the next image

1. CPU mode unchanged: property unset; preview, photo, 1080p recording as
   before; provider CPU as before; logcat `Software ISP on the CPU`.
2. GPU mode: `setprop persist.vendor.doha.camera.gpu_isp 1`, restart the
   provider (or reboot); logcat `Software ISP on the GPU`, no
   `EGL not available`; `avc: denied` of `hal_camera_default` (expect sysfs
   ones, section 10.4).
3. fps: preview (binned 1440x1080) and 1080p recording at 30 fps
   (`dumpsys media.camera`, the recorded file's frame count).
4. Provider CPU (`top -p`) GPU vs CPU mode, preview and recording; GPU
   temperature and clock.
5. Pictures side by side: colours (GPU about 1 level brighter), noise of the
   binned preview vs 0011, 16:9 video shows the whole width (ScalerCrop in
   the results: e.g. 1920x1080 -> (4, 272, 2872, 1616) of the 2880x2160
   frame, mapped to the sensor's analog crop).
6. Fallback and switching back: if step 2 shows EGL failing, the camera
   must still work (on the CPU). Then property 0, restart the provider, and
   the CPU path must work as in 1. (Way A makes Mesa's libraries a load-time
   dependency of `libcamera.so` in both modes: they are always in the image
   for SurfaceFlinger, so that only matters if Mesa is ever left out.)

## 11. Phone results of p1221w and the fixes after them (2026-12-18)

Phone runs of image p1221w (logs `~/doha/mainline/logs/p1221w/phone/`,
observed); analysis and fixes on the desk, no phone.

| Mode | Preview fps / provider CPU | 1080p recording fps / CPU |
|---|---|---|
| CPU, no colour matrix | 29.98 / 185-191 % | 29.85 |
| CPU, colour matrix (0027) | 26.6 / 227-233 % | 20.9 (21.3 in the later p239a run, see section on the colour matrix) |
| GPU (0028-0031), matrix in the shader | 24.8 / 76-111 % | 19.1 / 126-128 % |

`Benchmark`: the GPU path's `process()` took 42.7-43.2 ms per frame (first
30 measured frames of a stream with a 1600x1200 preview and a 1920x1080
video stream).

### 11.1 Where the GPU path's frame time goes

There is no per-stage measurement from the phone yet (0032 adds one, below).
What the code does per frame, on the one `SWIspWorker` thread, in order:

1. Input: the import of the CAMSS buffer fails (pitch 3600, section 11.2),
   so: `mmap` of the 7.8 MB buffer, `DMA_BUF_IOCTL_SYNC` (cache invalidate of
   7.8 MB), `glTexSubImage2D` of a 3600x2160 L8 texture (Mesa copies it
   into a staging buffer, then blits it on the GPU). The GPU is idle meanwhile.
2. Draw calls: debayer into the RGBA texture of the output size, Y pass,
   UV pass, `glFlush`.
3. CPU statistics every 4th frame, from the mapping, while the GPU runs.
4. `glFinish`: waits for the GPU.
5. Cache sync of the NV12 planes for the CPU (0028): about 3 MB, small.

The GPU works at the **output** size, not the sensor's: one fragment per
output pixel (viewport clipped to the RGBA texture), each sampling 9 raw
bytes. So the brief's "full resolution, then scaled" is not what happens;
in video mode the picture is 1920x1200 (the union of the 4:3 preview and
the 16:9 video, `camera_device.cpp`), 2.3 Mpixel.

Estimate from the p1221l tool runs (section 3, same GPU, no HAL): the
debayer costs the A610 about 5-6 ms per Mpixel (1440x1080 imported 13 ms,
1920x1080 imported 16 ms, each with about 3 ms CPU), the upload about 7 ms
of CPU plus about 3 ms of GPU. On llvmpipe the NV12 passes add 25-30 %. For
the 1920x1200 picture that gives about 7 ms upload + 13 ms debayer + 4 ms
NV12 = 24 ms, serial; the phone measured 40-43 ms. The rest is a guess:
the GPU shared with SurfaceFlinger's composition and the camera app's own
GL, and the GPU clock (devfreq) staying low because the GPU idles during
every upload. The stage log of 0032 will tell.

### 11.2 Fixes (branch `gpu-isp-317`)

- **0032: import the input by folding rows.** freedreno takes a linear R8
  dma-buf only if the pitch is a multiple of 64 bytes (source:
  Mesa `src/freedreno/fdl/fd6_layout.c`, `fdl6_layout_image()`: linear
  `pitchalign = cpp_shift + 6`; checked against the explicit pitch). 3600 is
  not; CAMSS's raw (RDI) outputs are frame based and ignore `bytesperline`
  (`camss-video.c` honours it only for `line_based` outputs, the PIX path).
  The rows lie back to back, so the texture now holds 4 frame rows per row:
  pitch 14400 (64-byte aligned, below the A610's 16384 texture size). The
  packed shader maps each frame row to a texture row and an offset, with
  the same edge clamping as before. Output on the PC: bit-identical with and
  without folding (full RGB, 1920x1080 and binned NV12, two scenes, llvmpipe).
  No kernel change needed, so no `camss-stride-317` branch: padding the RDI
  rows would need line-based write masters for RDI, untested hardware
  ground, for no gain over folding.
  Saves per frame (estimate): the 7.8 MB copy and cache sync (about 7 ms of
  CPU on the worker, 20-30 % of a core at 30 fps), the GPU's staging blit
  (about 3 ms), and the GPU's idle gap.
- **0032: stage times.** Every 300 frames the provider logs
  `GPU ISP ms/frame over 300 frames (N uploaded): input, draw calls, stats,
  GPU wait, output sync, total`. `N uploaded` must be 0 now.
- **sepolicy: Mesa's property reads.** Mesa reads `debug.mesa.*`,
  `vendor.mesa.*`, then `mesa.*` (`src/util/os_misc.c`). `mesa.*` is
  `default_prop`, which a vendor domain may never read (`system_internal_prop`
  neverallow), and a vendor `property_contexts` may only label `vendor.*`
  names (`check_prop_prefix`), so it can't be given a label of ours.
  Nothing sets `mesa.*`; the reads come 5 times per stream start, not per
  frame (dmesg timestamps). `dontaudit hal_camera_default
  default_prop:file read` (as Cuttlefish does for its composer).
- 0028 lost two build logs (`b.log`, `setup.log`) that it added to the
  libcamera tree by mistake.

Not changed, and why:

- **`glFinish` per frame**: the statistics already run between `glFlush`
  and `glFinish`, and with the import the CPU has little else to do per
  frame, so the frame time is about the GPU time either way. A fence and a
  one-frame delay would only help if CPU and GPU time each fit in 33 ms but
  not their sum, which is no longer the case.
- **Output sync for GPU/encoder consumers**: in every stream set but a
  single stream, the ISP writes a HAL buffer that the CPU scales or crops
  next, so the sync is needed; it is 3 MB of cache invalidation, well under
  1 ms.
- **ScalerCrop** in video mode `[16 372 5744 3590]` (x, y, width, height in
  sensor pixels) is right: the GPU draws the whole 2872-pixel width at
  1920x1200 (scale 0.6685, 1795 of 2160 rows, centred), times 2 for the
  sensor, plus the analog crop's (8, 8). Android's crop region is the union;
  each stream then takes its aspect from the middle, as the HAL's
  `Nv12View::croppedTo()` does (16:9 video 5744x3231, 4:3 preview
  4787x3590).

### 11.3 Expected and what the phone must show

Estimate with the import: preview (binned 1440x1080) about 13 ms of GPU,
video mode (1920x1200) about 18 ms, so 30 fps if the GPU isn't shared much;
provider CPU about 25 percentage points lower than p1221w (preview about
50-85 %, recording about 100 %). Phone checks:

1. GPU mode: logcat has `Input stride 3600: 4 rows per texture row` and no
   `Importing input DMABuf failed`; the stage log says `0 uploaded`.
2. Preview and 1080p recording fps, provider CPU, and the stage log (`GPU
   wait` is the GPU time; if it is above 25 ms, check `dumpsys
   SurfaceFlinger` for client (GPU) composition and the GPU clock,
   `/sys/class/devfreq/*gpu*/cur_freq`).
3. Pictures as before (folding must not change them: a wrong offset shows
   as stripes every 4 rows or a picture made of 4 strips).
4. No `avc: denied ... default_prop` from `hal_camera_default` any more.

If `GPU wait` stays too high, the next step is the shader: contrast and
gamma as one lookup texture instead of 6 `pow()` per pixel, and `mediump`
for the colour maths (Adreno runs fp16 at twice the rate).

## 12. Faster shader, image p1222c (2026-12-19, desk only)

p1221y (section 11): recording 27.3 fps, per frame input 0.03, draw 1.8,
stats 8.4, GPU wait 24.1, output sync 1.9, total 36.3 ms. 0033 changes
three things, all switchable back:

- **Contrast and gamma from a lookup texture.** Both depend on one channel
  value, so the six `pow()` per pixel (three contrast, three gamma) became
  three fetches from a 4096 x 1 L8 texture (GL_LINEAR, texture unit 6),
  rebuilt when gamma or contrastExp change.
- **mediump colour maths** (`CP` in `bayer_1x_packed.frag`): raw samples,
  black level, lens shading, white balance, colour matrix. Byte positions
  and texture coordinates stay highp (fp16 can't address 14400 bytes).
- **Statistics over the middle half** (each direction, a quarter of the
  pixels) instead of the whole picture. The statistics were not on the
  GPU's critical path in the sense of waiting for it (they run between
  `glFlush` and `glFinish`), but on a stats frame the CPU needs about
  33 ms, which is the whole frame budget. A separate stats thread was not
  done: the input buffer goes back to the camera when `process()` returns,
  so the thread would need its own buffer hold in the pipeline handler.
  Side effect: AE and AWB see the centre only (the bench shows the AWB gains
  moving by up to 1 %).

**Switch:** `setprop persist.vendor.doha.camera.gpu_isp_fast 0` (as root,
then restart the provider) gives the old shader and the full window;
unset or 1 is the fast one. The HAL turns it into `LIBCAMERA_GPU_FAST=0`;
the stage log line says `(fast shader)` or `(old shader)`. sepolicy: same
label as `gpu_isp`.

**Expected precision loss.** Output is 8 bit.
- Table: entries rounded to 8 bits (0.5 level), plus the linear
  interpolation between entries, about 1 level at the very darkest codes
  (gamma < 1 is steepest there), under 0.1 above.
- fp16: 11-bit mantissa, 2^-11 relative per operation, about 5-6
  operations before the table: 0.1-0.15 level each at full scale, so
  typically under 0.5, worst about 1.
- Together at most about 2 levels of 255, typically 0 or 1.
- Observed on the PC (llvmpipe computes in fp32, so this covers the table
  and the stats window, not fp16; old vs fast shader, same frames and
  same code, 9 frames, NV12, last frame; AWB gains differ a little because
  of the smaller window, which is included): 1080p bright Y mean -0.11,
  mean abs 0.13, p99 1, max 2; UV max 1. Binned bright Y -0.27 / 0.28 /
  1 / 2. Dim: Y mean abs 0.04-0.17, max 1. No pixel differs by more than 2.
  Whether the A610's fp16 adds more is for the phone (colour check below).

**Phone test plan** (same as p1221y): stage log at 1080p recording and
preview (`GPU wait`, `stats`, total), fps, provider CPU; run both settings
(fast, then `gpu_isp_fast 0`) on the same scene; compare a still of the
same scene (fast vs old vs CPU path): expect mean abs difference below 1
level and nothing above 3. Check no stripes or banding in smooth gradients
(sky, wall): the fp16 and table errors would show there first. If
`GPU wait` stays above 25 ms, the shader isn't the limit: next is
SurfaceFlinger's GPU composition (device composition) and the GPU clock.


## 13. Phone results of p1222e (2026-12-20, #317)

Logs `~/doha/mainline/logs/p1222e/phone/`. 1080p recording and preview both
29.98 fps with the fast shader. Stage log (recording, ms): draw 1.3-1.8,
stats 4.4-4.7, GPU wait 15.5-16.7, total 24-25 (p1221y: 1.8 / 8.4 / 24.1 /
36.3; `gpu_isp_fast 0`: 1.4 / 6.8 / 19.3 / 29.8). Provider CPU 50-58 % in
recording (one first run showed ~100 % with the same stage times; the
CPU path is 190 %). Stills: per-pixel differences between any two captures
are ~5.5 (sensor noise, AE); after 16x16 box averaging fast vs old 0.64
(max 4), fast vs CPU 1.28 (max 8), fast vs fast 1.49 (max 4). Smooth-patch
row profile: max 9-row step 0.60 levels fast, 0.60 old, 0.68 CPU: no
banding. No camera denials. Fast stays the default.

## 14. Colour matrix (#239, image p239a, 2026-12-20)

The GPU shader applies the IPA's combined matrix, but `s5k2x5.yaml` had no
`Ccm` entry, so the matrix was the identity. Patch 0035 (the borrowed IMX708
4640 K matrix, from branch `camera-ccm-239`, formerly 0027) adds it. On the CPU
path it costs 1080p its 30 fps (21.3 fps measured; the NEON variant of
`camera-ccm-239` still gave 24.7), so patch 0036 lets the HAL choose:
`persist.vendor.doha.camera.ccm` 1 or 0, unset = on with the GPU ISP, off
with the CPU ISP. Off means `LIBCAMERA_IPA_CONFIG_PATH=/vendor/etc/libcamera/ipa-nocolour`
(a `s5k2x5.yaml` without `Ccm`). Restart the provider after changing it.
Patches 0043 and 0044 give the files with the matrix a faster white balance
start (CAMERA.md, "Colour flashes at the start with the matrix on").
Patch 0047 makes the matrix about 3 times cheaper on the CPU path (estimate,
not measured on the phone; CAMERA.md, "Colours that pop").

Phone, logs `~/doha/mainline/logs/p239a/phone/` (`mode.sh`, `stills.sh`,
`stats.sh`, `stats.txt`): 1080p recording 29.98 fps with the matrix on the GPU
(provider 52-59 %, GPU stage log total 25 ms), 29.98 without (54-58 %), CPU
path off 29.78 (192-199 %), CPU path forced on 21.3 (199-207 %). Stills of
one scene (a near-grey wall): mean chroma 3.36-3.38 with the matrix vs
1.94-2.00 without (+70 %, as the PC bench), CPU path 1.90; mean RGB 123.2 /
126.9 / 128.4 with vs 125.0 / 127.1 / 128.2 without. No SELinux denials.
