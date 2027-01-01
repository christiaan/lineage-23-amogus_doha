# doha on mainline Linux: Venus video decode and encode

Ticket #223, part of #87 (`SM6125-STATUS.md`). Research: section 7 of
`CAMERA.md` (#221). Result: hardware H.264 decode and encode work through
the mainline `venus` driver (`/dev/video0` encoder, `/dev/video1` decoder).

## Kernel patches (mainline/patches)
| Patch | What |
|---|---|
| 0067 | binding and header for `qcom,sm6125-videocc` |
| 0068 | `videocc-sm6125.c`: videocc driver (PLL, venus RCG, clocks, venus and vcodec0 GDSCs) |
| 0069 | `qcom,sm6125-venus` added to `qcom,sc7180-venus.yaml` with the `qcom,sc7180-venus` fallback |
| 0070 | `sm6125.dtsi`: `videocc` and `venus` nodes |
| 0071 | doha DT: enable Venus, `firmware-name` |

Config: `CONFIG_SM_VIDEOCC_6125=y` plus the media and Venus options in
`mainline/config-doha.fragment`.

## Why the sc7180 fallback and not qcm2290
SM6115 uses `qcm2290-venus` (AR50_LITE, firmware 6.0.55 or newer,
`venus-6.0`). SM6125's Venus is AR50 (downstream `VPU_VERSION_4`, like
sdm845 and sm6150) and the stock firmware is VIDEO.VE.5.4, the same
family as sc7180's `venus-5.4`. QCS615 already uses the sc7180 fallback
with the same clocks and power domains. The qcm2290 entry would have the
wrong VPU and its `min_fw` would reject the 5.4 firmware.

## DT values and their sources
Downstream `trinket.dtsi` and `trinket-vidc.dtsi`, with mainline's
`videocc-qcs615.c` as the driver template:
- Venus at 0x5a00000, IRQ SPI 225. Window 1 MiB (downstream says 2 MiB,
  which would overlap the videocc at 0x5b00000).
- videocc at 0x5b00000: PLL 600 MHz (L 0x1f, alpha 0x40) and the venus RCG
  table are the same in downstream `videocc-trinket.c` and `videocc-qcs615.c`.
  Trinket differences: TEST_CTL_U bit 0 cleared, the APB clock, XO critical.
  GDSC wait values and resets come from QCS615.
- IOMMU: `venus_ns` stream IDs 0x840/0x20 on `apps_smmu` (secure context
  banks left to TZ).
- Interconnect: `video-mem` qxm_venus0 (mmnrt) to EBI, `cpu-cfg` to
  qhs_venus_cfg.
- OPPs from the downstream clock plan: 133/240/300/380/410 MHz at
  low_svs, svs, svs_plus, nom, nom_plus.
- `venus_mem` (0x52e00000, 5 MiB) was already reserved.

## Firmware
`venus.mdt` and `venus.b00`-`venus.b04` from the stock modem partition
(`/image`), version VIDEO.VE.5.4-00032. Loaded by the AP through PAS 9
into `venus_mem`, `firmware-name = "qcom/sm6125/motorola/doha/venus.mdt"`.
`mainline/firmware/stage-firmware.sh` stages them with the modem firmware
(`FW_MODEM=1`) for the kernel-only images. Never committed. The Android image reads
them from the phone's own modem partition since #1091; the driver is a module
there, loaded once that is mounted (`FIRMWARE.md`).

## Test results (hardware, 2026-12-13)
Logs: `~/doha/mainline/logs/v223a-run1`, `-run2`.
- Probe: firmware boots, `/dev/video0` (qcom-venus-encoder) and
  `/dev/video1` (qcom-venus-decoder) appear.
- Decode: 90 frames of 640x480 H.264 (Constrained Baseline) to NV12 in
  1.34 s, 90 x 460800 bytes of output.
- Encode: 30 frames NV12 to H.264 (`enc.h264`, 38032 bytes).

## Tools
`~/doha/mainline/tools/v4l2/` (README there): static aarch64 `v4l2-ctl`
1.32.0, `clip.h264` test clip, `build.sh`. On the phone:

    adb push v4l2-ctl clip.h264 /data/local/tmp/
    ./v4l2-ctl -d /dev/video1 --set-fmt-video-out=pixelformat=H264 \
      --stream-mmap --stream-out-mmap --stream-from=clip.h264 \
      --stream-to=out.nv12 --stream-count=90
    ./v4l2-ctl -d /dev/video0 --set-fmt-video-out=width=640,height=480,pixelformat=NV12 \
      --set-fmt-video=pixelformat=H264 --stream-mmap --stream-out-mmap \
      --stream-from=out.nv12 --stream-to=enc.h264 --stream-count=30

## Left
- Android's Codec2 HAL on top of the V4L2 devices (#238, below): H.264 decode and encode.
- `gcc_video_axi0_clk` has no consumer in the Venus node, and none is
  needed (settled by source, 2026-12-24): the downstream trinket Venus node
  takes only five videocc clocks (`trinket-vidc.dtsi:29-35`: venus_ctl_core,
  venus_ahb, venus_ctl_axi, vcodec0_core, vcodec0_axi), while the sm8150 and
  sdmshrike nodes also list `GCC_VIDEO_AXI0_CLK` (`sm8150-vidc.dtsi:38`).
  `gcc-trinket.c` and our `gcc-sm6125.c` only define the clock. The
  `sc7180-venus` fallback wants the same five (`core`, `iface`, `bus` plus
  `vcodec0_core`, `vcodec0_bus` in `venus/core.c` `sc7180_res`). Nothing to
  wire, no work needed.
- H.264, HEVC and VP9 run in Android. HEVC was off from p1230 (it stalled through Codec2, see "HEVC through
  Codec2 stalls") and is back on with PR 952's 0005: on p1231a, 2026-12-24, 7 plays each of HEVC and VP9 at 720p and
  1080p in Glimpse, also right after each other, used the hardware decoders without a stall or an error
  (#238 comment 21122). The picture itself wasn't compared there; `v4l2-ctl` decodes bit-exact. If HEVC fails on a
  later image, set `ro.vendor.v4l2_codec2.decoder.supported.hevc` to false and take `c2.v4l2.hevc.decoder` out of
  `media_codecs_c2.xml`: apps don't fall back to software when the hardware decoder is listed.

## Codec2 hardware decode (#238)
Base: `external/v4l2_codec2` from the Android tree, H.264 decode first.
The overlay change is in `mainline/android/device/.../device.mk` ("Hardware
video decode"), `rootdir/media/`, `ueventd.doha.rc` and
`sepolicy/vendor/file_contexts`. The Codec2 HAL needs dma-buf import on
both Venus queues (V4L2Decoder.cpp uses `V4L2_MEMORY_DMABUF` for input and
capture), which #223 never tried (v4l2-ctl used MMAP). Test that first:
`mainline/android/vdec-dmabuf/` (`build.sh`, then `run.sh gen` on the host
and `run.sh phone SERIAL`) decodes 640x480 and 1280x720 clips into
dma-heap buffers and compares the sha256 of the NV12 output with ffmpeg's.

On p1217a the tool passes for both sizes, with dma-buf on both queues
(7 capture buffers; Venus asks for at least 5). Two lessons from it: the
capture format may only be read on the source change (S_FMT with size 0x0
gives 96x96 buffers, p1216c), and any S_FMT resets the crop to the aligned
height (720 becomes 736).

### What broke on p1217a, fixed in p1217b (not yet tested on the phone)
- **screenrecord crashed** (null input surface in
  `CCodec::createInputSurface`): without an OMX HAL,
  `debug.stagefright.c2inputsurface` must be -1. device.mk sets it in the
  vendor build.prop; init may set `debug.*` from there
  (`set_prop(vendor_init, debug_prop)`). Setting it by hand on p1217a made
  screenrecord work.
- **No app could play H.264**: `c2.v4l2.avc.decoder` starts its capture
  queue before any input, and Venus answers `VIDIOC_G_FMT` there with
  EINVAL until the first SOURCE_CHANGE (`vdec_check_src_change()`), as the
  stateful decoder API allows. Fixed by
  `mainline/android/patches/external/v4l2_codec2/0001-*`; its header
  explains the drain, flush, polling and crop handling. Upstream has no
  fix (history up to 2026-06-17 checked).

Checked in code, not on hardware:
- Layout: the pool allocates the coded size (1280x736) as
  `YCBCR_420_888`, which minigbm's msm backend makes linear NV12 with
  stride 128-aligned and 32-line-aligned luma, the same as Venus
  (`get_framesize_raw_nv12`), 12 KiB larger than Venus needs. Apps get the
  1280x720 crop.
- Buffers: max(Venus' minimum + 4, the component's own count) = 25 for
  H.264, below the V4L2 limit of 32.
- Input buffers are 16 MiB each (`kInputBufferSizeFor1080p`); Venus caps
  its own size at 8 MiB and takes larger ones.

Open risks: a Venus session error (corrupt stream) isn't noticed, because
the poll thread ignores POLLERR; playback then hangs until the app closes
the codec. A drain while a mid-stream resolution change is pending is
untested.

### Switch back to software decode
Apps don't fall back when the hardware decoder fails, so a broken one
takes all H.264 playback down. To leave it out, set
`DOHA_HW_VIDEO_DECODE := false` in device.mk and rebuild: the component
store then doesn't offer `c2.v4l2.avc.decoder` (its XML entry alone
does nothing) and apps get `c2.android.avc.decoder`.

## Codec2 hardware encode (#238)
Owner's decision (2026-12-18): no 720p cap for camera video; the software
`c2.android.avc.encoder` manages only ~26 fps at 1080p (trace on #239), so
`c2.v4l2.avc.encoder` (Venus `/dev/video0`) is enabled next to the
decoder. Branch `video-enc-238`. Run on the phone on p1221u (below).

What it took:
- Nothing blocked it but the switch: the component store offers an
  encoder only if `ro.vendor.v4l2_codec2.encoder.supported.h264` is true
  and `media_codecs_c2.xml` lists it, and neither was set. device.mk now
  has `DOHA_HW_VIDEO_ENCODE := true` (property plus
  `encode_concurrent_instances=1`); the XML entry allows 96x96 to
  1920x1088, 30 fps (244800 blocks/s), up to 40 Mbit/s, VBR and CBR, one
  instance. The software encoders stay listed after it as the fallback.
- Same service binary, SELinux domain (`mediacodec`, allowed
  `video_device` already), seccomp file and ueventd rule (`/dev/video0`
  is `media:media` since the decoder work) as the decoder. Nothing new
  there; the extra ioctl and `lseek` are in the default policy.
- `patches/external/v4l2_codec2/0003-*` (read against `venc.c` and
  videobuf2; its header has the details):
  - Bitstream buffers: Venus' `G_FMT` reports 1.5 MiB for 1920x1088
    while its `REQBUFS` keeps the 2 MiB set by `S_FMT` as the plane
    length; the HAL took the G_FMT size, so every capture `QBUF` would
    fail. Now the size only grows.
  - Frames: Venus wants a plane length of at least its NV12 size rounded
    to 4 KiB, more than the HAL passed at e.g. 640x480. The plane length
    is now the dma-buf size (minigbm pads NV12).
  - Cache: the bitstream comes back in cached system-heap blocks, and
    videobuf2 never syncs dma-bufs on `DQBUF` (same cause as the decode
    smear, 0002). `DMA_BUF_SYNC_START|READ` after `DQBUF`,
    `END` before `QBUF`; frames get `END` (a no-op for minigbm's
    write-combined msm buffers).
  - `container-build.sh` fails a build whose HAL lacks 0003.

How the frames get there: the camera writes `IMPLEMENTATION_DEFINED`
buffers with camera and video-encoder usage, which minigbm makes linear
NV12 with Venus' own layout (stride 128-aligned, luma height 32-aligned,
`msm.c`), so they go to Venus as dma-bufs without a copy. RGB input
(`screenrecord`) goes through the HAL's `FormatConverter` (libyuv, CPU)
first.

Driver controls (mainline `venc_ctrls.c`) against what the HAL sets:
- Set and supported: bitrate, peak bitrate, bitrate mode (VBR/CBR),
  H.264 profile and level (up to 5.1), B-frames 0, max QP, header mode
  joined (Venus then puts SPS/PPS before every sync frame), frame-rate
  through `S_PARM`, `FORCE_KEY_FRAME`, `ENC_CMD_STOP`/`START`, crop
  through `S_SELECTION`.
- Not supported: `PREPEND_SPSPPS_TO_IDR` (the HAL then adds SPS/PPS to
  key frames itself, one extra copy per key frame) and
  `MB_RC_ENABLE`. The latter goes in one `S_EXT_CTRLS` call with
  `GOP_SIZE`, so that call fails and Venus keeps its own GOP of 30: a
  non-IDR I-frame every 30 frames, which Venus flags as a key frame. The
  HAL still forces an IDR every key-frame interval (1 s at 30 fps for
  camera apps, the same frames). Harmless for playback; CTS-style checks
  that sync frames are IDR could notice.
- `FORCE_KEY_FRAME` before streaming is ignored by Venus; the first frame
  is an IDR anyway.

Risks: a Venus session error isn't noticed (the poll thread ignores
POLLERR, as for decode), so recording would hang rather than fail.
Venus' `data_offset` on bitstream buffers is ignored by the HAL (assumed
0). Sizes whose width isn't a multiple of 16 are untested. Venus' 1080p30
budget is shared: recording while something decodes may drop frames.

Phone checks for the next image (silent; no audio track needed):
1. `adb shell dumpsys media.codec | grep -i -A3 'c2.v4l2.avc.encoder'`
   lists it; `getprop ro.vendor.v4l2_codec2.encoder.supported.h264` is
   `true`; logcat has no `SECCOMP` or `avc: denied` for the service.
2. `adb shell screenrecord --time-limit 10 /sdcard/rec.mp4`, then
   `logcat -d | grep -i -E 'V4L2Encoder|c2.v4l2.avc.encoder'` shows the
   hardware encoder in use and no `Failed to queue`; pull the file and
   `ffprobe` it (H.264, ~10 s, plays in a player).
3. Aperture, 1080p video, 30 s: `dumpsys media.codec` names
   `c2.v4l2.avc.encoder` while recording; `top -b -n 5 -d 2` shows the
   camera and codec processes well under the software encoder's load;
   `ffprobe -show_streams` on the file gives 1920x1080 and an average of
   ~30 fps (`nb_frames / duration`); the file plays without smear (check
   moving parts: the cache sync).
4. A 640x480 and a 1280x720 recording (or `screenrecord --size`) to cover
   the plane-length fix.
5. If it fails: `DOHA_HW_VIDEO_ENCODE := false` in device.mk and rebuild
   brings back the software encoder.

### Phone results (p1221s, p1221t, p1221u; 2026-12-18)
Silent, no SIM; logs in `~/doha/mainline/logs/p1221s/`, `p1221t/`, `p1221u/`.
- p1221s: the encoder was listed and Venus' queues set up, but screenrecord's
  RGBA frames failed in `FormatConverter::lock()` ("not allocated with a
  CPU usage"; encoder error 0xe, empty mp4). The interface asked for
  `VIDEO_ENCODER` usage only. Patch 0004 adds CPU read.
- p1221t: first try used `BufferUsage::CPU_READ_OFTEN`. In a C2 usage word
  that is `CPU_READ|CPU_WRITE`, and minigbm refused every RGBA allocation
  ("Unsupported combination", 0x14303), so the mp4 stayed empty with no
  error from the HAL. Lesson: C2 usage words use `C2MemoryUsage` bits.
- p1221u (0004 with `C2MemoryUsage::CPU_READ`), all checks pass:
  1. `c2.v4l2.avc.encoder` is in `dumpsys media.player` (the
     `media.codec` service doesn't exist here); the vendor properties are
     `true`; no SECCOMP, no `avc: denied` for the service, no venus
     errors in dmesg. The HAL process kept its pid through all runs.
  2. screenrecord 1280x720, 10 s (screen scrolling): `V4L2Device` queues
     set up, no "Failed to queue"; H.264 Baseline, 283 frames in 9.4 s
     (~30 fps), decodes cleanly with ffmpeg, frame looks right.
     Static screens give 0 frames (screenrecord only encodes changes).
     screenrecord's default 1080x2280 exceeds Venus' 1920 limit: use
     `--size`.
  3. Aperture video, 31.8 s: 1920x1080 H.264, 953 frames, 29.94 fps, one
     interval over 50 ms (66.7 ms), max 66.7 ms. `top` while recording:
     `android.hardware.media.c2-service-v4l2` 18 % (software encoder on
     p1221q: 272 %), camera provider 216 % (203 %), aperture 63 %,
     surfaceflinger 25 %, swcodec (AAC) 7 %. Frames at 3, 15 and 28 s
     decode clean, no smear (static scene).
  4. screenrecord 640x480: 242 frames in 9.4 s, 25.9 fps average (screen
     content), decodes. 720p: see 2. Aperture's video quality selector
     wasn't reachable by uiautomator, so only 1080p was run from Aperture.
     screenrecord 1080x1920 gave only 32 frames (static screen), decodes.
  5. No hang.
Not tested: moving camera scenes for smear, the front camera.

### Phone results, long, concurrent and start/stop (p1221u-long; 2026-12-18)
Same image as p1221u (slot B), silent, no SIM, fresh `/data`. Logs, scripts
and media in `~/doha/mainline/logs/p1221u-long/` (`tools/t1.sh` to `t3.sh`,
`tools/an.sh` for the mp4 analysis; videos stay local). The codec HAL
(pid 682) and the camera provider (pid 2421) kept their pids through all
three tests, no venus line in dmesg, no SECCOMP or `avc: denied`.
1. Aperture 1080p, 179 s (`media/long.mp4`, 267 MB, ~12 Mbit/s): H.264
   Baseline, 5243 frames, 29.3 fps average. Decodes completely in ffmpeg
   (5243 frames, no errors; the first run's "non monotonically increasing
   dts" lines came from ffmpeg's `null` muxer, not the decoder). Gaps over
   50 ms: 39, of which 36 are 67 ms (one frame missing each) and **three
   are 1.03 s** (at 79.8, 112.6 and 156.4 s). The encoder was fed without
   a pause then (logcat's input-buffer lines run every ~33 ms; 5247 frames
   in, 5243 in the file), so these look like jumps in the frame
   timestamps, not a stall of the encoder. Cause: CAMSS drops a whole frame drop period (CAMERA.md 6.1.4); the same
   ~1 s jump shows in one of ten 5 s recordings (test 3, rec 2), so it is
   not tied to length. `top` every 30 s was flat: camera provider
   206-215 %, Aperture 59-78 %, codec HAL 16-19 %, surfaceflinger 21-26 %.
   Temperatures start to end: cpu5 39.8 to 47.5 C, cpu6 38.5 to 46.9, cpu4
   41.7 to 45.6, gpu 35.6 to 39.8, battery 22.9 to 24.4; no throttling seen.
2. Concurrent: the 1080p test clip (looped 3x, 60 s, no audio) in Glimpse
   (`c2.v4l2.avc.decoder`, 1920x1088) while `screenrecord --size 1280x720`
   recorded 30 s (`c2.v4l2.avc.encoder`): both hardware, one instance each,
   no instance-limit error, no `reportError`. The file (`media/sr2.mp4`) has
   772 frames, 26.3 fps average (screenrecord's own pacing), longest gap
   under 100 ms, decodes without errors. The codec HAL used ~110 % CPU
   for both together, Glimpse 28 %. Smear check: luma SSIM of the
   recording against the source clip's frames, best match, 0.88 at four
   moments (the recording is also scaled and letterboxed); looking at a
   frame shows the sweeping line and the checkerboard intact. PSNR is
   useless here (19.8 dB): the display path shifts the colours (red
   255,58,0 instead of 255,0,0), and a `screencap` of the decoded
   playback has the same shift, so it comes with the decoder's output or
   SurfaceFlinger's colour handling, not the encoder (side finding; the
   clip has no colour tags, the encoder tags its output BT.709 limited).
3. Ten Aperture 1080p recordings of 5 s: all ten decode (0 errors), 107
   to 134 frames, 29.7 to 30 fps, no hang. Tap to first muxed frame was
   0.8 s in the six cycles whose logcat survived (the rest had rolled
   out of the buffer), and 2.0 s once (rec 10: 1.1 s from the start
   event to the first key frame, so that file is 3.6 s). Rec 2 has the
   1.03 s timestamp jump at 2.07 s; no other start has a gap over 67 ms.
   **`Can't dequeue next output buffer: Connection timed out`: zero
   occurrences** (the software encoder had it on every stop on p1221o,
   p1221p and p1221q). The preview produced ~90 frames per 3 s at 3 s and
   6 s after every stop.

### Colour shift of the 1080p test clip: the clip, not the decoder (2026-12-18)
Desk analysis of p1221u-long test 2 (the side finding above). Files and
new test clips: `~/doha/mainline/logs/color-238/`.
- The clip (`media/v1080x3.mp4`, ffmpeg `testsrc2`) has **no colour tags**
  (no VUI colour description), but its pixels were converted with
  **BT.601** limited: the red bar is Y 81, U 90, V 240.
- The decoder's output format in `t2-logcat.txt` (pid 4422,
  `c2.v4l2.avc.decoder`): `color-standard = 1` (BT.709), `color-range = 2`
  (limited), `color-transfer = 3` (SMPTE 170M), `android._dataspace = 260`
  (`HAL_DATASPACE_BT709`). That is the framework's default for an
  untagged stream of 720p or more; a tagged stream overrides it, because
  `DecodeComponent` parses the VUI from the SPS (`parseCodedColorAspects`)
  and merges it over the defaults, as the software decoder does.
- SurfaceFlinger's GPU composition then decodes with the BT.709 matrix,
  limited range, and converts the SMPTE 170M transfer to sRGB. Computed
  for the six bars of the source YUV, that gives exactly the
  `t2-screen.png` pixels (sum of errors 1 over 18 values): red 255,40,0,
  green 0,220,0, yellow 255,242,0, blue 0,30,255, magenta 255,55,255,
  cyan 0,233,255. BT.709 without the transfer step gives red 255,24,0;
  BT.601 limited (what the clip needs) gives 254,0,0. Range, plane swap or
  chroma siting don't fit. The 255,58,0 quoted above came from
  `screenrecord`'s re-encoded file, one more conversion.
- So no fix in v4l2_codec2: an untagged BT.601 clip at 1080p looks the same
  with the software decoder or on a stock phone. The 170M-to-sRGB step is
  stock SurfaceFlinger behaviour (`ro.surface_flinger.treat_170m_as_sRGB`
  turns it off; not worth changing).

Phone checks for the next session (desk step only, not run yet):
1. Play `color-238/v1080-709.mp4` and `v1080-601.mp4` (same `testsrc2`,
   converted and tagged BT.709 resp. SMPTE 170M, limited) in Glimpse with
   the hardware decoder; `screencap` the red and blue bars at
   x=340, y=1000 and x=1300, y=1000 (landscape, 2280x1080): expect about
   255,0,0 and 0,0,255 for both. The logcat output format should say
   `color-standard = 1` for the first and `4` (`COLOR_STANDARD_BT601_NTSC`,
   from the SMPTE 170M tags) for the second, i.e. not the default.
2. Play a camera recording (e.g. p1221u-long `media/long.mp4`, tagged
   BT.601 matrix, full range) and check its output format says full range
   (`color-range = 1`); colours should match the preview.
3. HEVC and VP9 (clips made 2026-12-25, #238): `sc7180_res` in the driver
   (`venus/core.c`, the fallback of `qcom,sm6125-venus`) sets no
   `dec_codec_blacklist`, so the driver does not hide either codec and the
   firmware decides. Play each clip in Glimpse and note in `logcat` whether
   the decoder is `c2.v4l2.hevc.decoder` / `c2.v4l2.vp9.decoder` or a
   software fallback `c2.android.*`; record which per clip. The clips (not
   in git, 8 MB in all, in `~/doha/mainline/video-fixtures/`) are 5 s of
   `testsrc2` at 30 fps: `hevc-1080.mp4` and `hevc-720.mp4` (libx265, Main
   profile), `vp9-1080.webm` and `vp9-720.webm` (libvpx-vp9, profile 0),
   plus `clip.hevc` (640x480, 3 s, Annex-B, for `v4l2-ctl` like
   `clip.h264`; VP9 has no raw stream, use the webm in Glimpse). Made by
   `gen.sh` in that folder (it holds the exact `ffmpeg` lines and writes
   `SHA256SUMS`, `probe.txt`) in debian:12 with ffmpeg 5.1.9:
   `docker run --rm -v $PWD:/w debian:12 sh -c 'apt-get update -qq && apt-get install -y -qq ffmpeg && sh /w/gen.sh'`.
   sha256:

       f630c2b045058d0f7e68819d041cd173968943cb5191d73d02f83f5c85255bc7  hevc-1080.mp4
       58778bb457072939f4cb0264887ad4d7c64468bbc0e5dd35e1cad1988c84a85c  hevc-720.mp4
       e8d20140b3f5b4fb2cb17b0edf3e2ebe8cfefedc26d78a4b2ac2cc18f4881976  vp9-1080.webm
       9abf3ffbaaef9eea533840ead5527f89f066591c98826c7360b57dedaaa19f61  vp9-720.webm
       c0fe6d282f5b4da3b7bd9c44278eb68e91f01996bf83ce6d5a9404cd75a53a8d  clip.hevc

   Registration check first: `dumpsys media.player` (or `media_codecs`
   list) must show `c2.v4l2.vp9.decoder` under `video/x-vnd.on2.vp9` (and `c2.v4l2.hevc.decoder` under `video/hevc`)
   next to the
   `c2.android.*` ones (a hardware one is listed first); if absent, check
   `getprop ro.vendor.v4l2_codec2.decoder.supported.vp9` is `true` and the
   service log. Then play the clips and confirm in logcat that the v4l2
   component is allocated, not `c2.android.*`. If a codec decodes wrongly
   in Android, set its property to false (VIDEO.md: apps do not fall back).

   Not run on the phone yet; joins the next video session. The existing
   `clip.h264` is kept out of git the same way (`~/doha/mainline/tools/v4l2/`).
   `video-long-238.sh` checks only `c2.v4l2.avc.decoder` (line 698); it does
   not enumerate codecs, so it is unchanged.

4. VP9 right after HEVC (backlog 1041, #238). On p1230 one VP9 1080p run
   failed once with `VIDIOC_REQBUFS failed` / `Failed to allocate input
   buffer`, 1.03 s after "Requesting 16 buffers" (`logs/p1230-1/play-vp9-1080.log`),
   straight after the stalled HEVC runs; the repeat alone (`-b`) passed.
   1.03 s is the Venus `TIMEOUT` of 1000 ms (`venus/hfi.c:18`).
   What the code says (kernel p1231k, `venus/vdec.c`, `hfi.c`): REQBUFS on
   the OUTPUT queue runs `vdec_queue_setup` -> `vdec_session_init` ->
   `hfi_session_init`, which waits for the firmware's SESSION_INIT reply
   (`wait_session_msg`, 1 s). A timeout there is the firmware not
   answering, so a failure at exactly 1 s is a firmware-side wait, not a
   host resource limit (no instance-count check is on this path;
   `max_sessions_supported` is 16). The previous HEVC instance is only
   torn down when its last buffer is freed (`vdec_buf_cleanup` ->
   `vdec_session_release`: stop, unload_res, deinit, and `hfi_session_abort`
   if any step failed). Its return codes are ignored, and each step can
   itself wait 1 s. So a never-finished HEVC session can still occupy
   the firmware (or be mid-teardown with a timed-out SESSION_END) when
   the next client opens the device. We could not tell stale session from
   a flaky first run: the capture has no kernel log after the failure
   (`dmesg-final.txt` ends before it). A web search found no upstream
   report of this (linux-media/lore); the code paths are in the Venus
   `hfi.c` ([upstream copy](https://iris.cs.tu-dortmund.de/linux-lockdoc/latest/source/drivers/media/platform/qcom/venus/hfi.c)).
   Does it matter once PR 952 removes the stall? Probably not: with the
   parameter sets sent with the first frame, an HEVC run finishes and
   releases its session like H.264 and VP9 do. But a seek or a Glimpse
   exit mid-stream still tears down a busy session, so test the order.
   Test, on the next image, with `dmesg -w` saved next to the logcat:
   a. HEVC 1080p (play, seek once, leave playing 3 s, exit Glimpse), then at
      once VP9 1080p. Repeat three times, in this order, with no pause.
   b. Same with HEVC 720p first.
   c. Reverse (VP9 then HEVC) once, as a control.
   Pass: all VP9 runs reach frames, no `VIDIOC_REQBUFS failed`, and
   `dmesg` has no `venus ... timeout`/`session error`/`sys error` lines.
   If a REQBUFS timeout shows again, keep the `dmesg` and `ps`/`lsof` for
   `/dev/video*` (is the media codec process of the HEVC run still alive?),
   and test the VP9 run again at once: a second failure means a stuck
   session, a pass means a one-off. Run with the old (no 0005) image
   too only if the first image fails and we need to tell the two causes
   apart. `vdec-dmabuf/run.sh` runs one codec per call; a `hevc then vp9`
   loop (two calls back to back, same device) could be added there once
   PR 952's branch (hevc-c2-1031) has merged. Until then use Glimpse.

## HEVC through Codec2 stalls (p1230, backlog 1031)
p1230 with PR 937 (`venus-hevc-vp9-999`, registers `c2.v4l2.hevc.decoder`
and `c2.v4l2.vp9.decoder`): VP9 720p and 1080p decode; HEVC 720p and
1080p do not (#254 comment 20796, logs `~/doha/mainline/logs/p1230-1/`).
Not fixed on hardware yet. Candidate 1 below is confirmed (p1230-2,
#238 comment 20886: `run.sh phone-hevc` decoded HEVC bit-exact at
640x480, 720p and 1080p with the parameter sets in the frame's buffer,
and stalled at all three with them in a buffer of their own; H.264 `-s`
passed). Part 2 of the phone step (an image with 0005) is still to run.

### What the logs show
- `play-hevc-720.log`: `c2.v4l2.hevc.decoder` created, "No output format
  before the first resolution change" (patch 0001), "Set state Idle =>
  Decoding", then nothing from the HAL until Glimpse is killed 10 s later.
  No "Need N output buffers" (that line follows the first SOURCE_CHANGE);
  no venus line in dmesg (`hevc720-dmesg.txt`).
- The app's input pool: `bufferpool2 ... 7(117440512 size) total buffers -
  7 used - 0/7 (recycle/alloc) - 7/7 (fetch/transfer)`. Seven 16 MiB input
  blocks went to the HAL and **none came back**. `DecodeComponent` drops a
  block in `onDecodeDone()`, i.e. when `V4L2Decoder` dequeues the V4L2
  input buffer. So Venus kept every input buffer, the first one included.
  The VP9 runs of the same session show `162/170 (recycle/alloc)`.
- The kernel side is silent by construction: `vdec_event_change()`
  (`venus/vdec.c`) queues a V4L2 SOURCE_CHANGE for every sequence-change
  event the firmware sends, and a session error logs `dec: event session
  error`. Neither happened, so the firmware sent nothing.

### What Codec2 fed Venus, and what the working test fed it
- The clips (`video-fixtures/hevc-720.mp4`, `hevc-1080.mp4`): x265 Main,
  8 bit (`profile_idc` 1), `level_idc` 93 (3.1) and 120 (4.0), `hvc1`. The
  `hvcC` holds VPS (24 bytes), SPS (43), PPS (7) **and x265's prefix SEI
  (2294 bytes)**; the first sample is one IDR_N_LP slice. ExoPlayer
  (Glimpse, Media3 1.10) passes all four as `csd-0`, and CCodec queues it
  as a `FLAG_CODEC_CONFIG` work.
- `DecodeComponent::processCSDWork()` sends an HEVC CSD to the decoder as
  a normal input buffer (it only parses the colour aspects first). So V4L2
  buffer 0 held VPS+SPS+PPS+SEI and no slice; buffers 1-6 held one frame
  each. VP9 never has such a buffer: `processCSDWork()` drops a VP9 CSD.
- The bit-exact test on p1228 (`v4l2-ctl --stream-from=clip.hevc`,
  640x480) reads the file in plane-sized chunks (`fill_buffer_from_file()`
  in `v4l2-ctl-streaming.cpp`: one `fread` of the plane length, no NAL
  parser). Its first buffer held VPS+SPS+PPS+SEI **and** the first slices;
  no buffer was ever parameter sets alone.
- Qualcomm's own stack marks a CSD buffer: msm_vidc maps
  `V4L2_QCOM_BUF_FLAG_CODECCONFIG` to `HFI_BUFFERFLAG_CODECCONFIG`
  (`msm_vidc_common.c:4252` in the downstream 4.14 tree). Mainline venus
  defines `HFI_BUFFERFLAG_CODECCONFIG` (`hfi_helper.h`) but never sets it,
  and the stateful V4L2 API has no such flag (`session_process_buf()` in
  `helpers.c` sets only EOS).

### Candidates, most likely first
1. **The parameter-set-only buffer.** Venus (firmware VIDEO.VE.5.4-00032)
   holds an unmarked HEVC buffer that has parameter sets but no slice, and
   everything queued after it. Fits: nothing returned, not even buffer 0;
   the only working HEVC run never had such a buffer; VP9 never sends one.
   Against: H.264 works with SPS and PPS in buffers of their own (Media3
   sends `csd-0`/`csd-1` separately, and `c2.v4l2.avc.decoder` plays
   them), so it would be HEVC-specific firmware behaviour. In HEVC the
   active SPS is only known from a slice's PPS id, which is a plausible
   reason the firmware treats the two codecs differently, but nothing
   public documents it.
2. **HEVC at 720p and above.** Only 640x480 HEVC has decoded on this
   phone; 720p/1080p HEVC never ran outside Codec2. A 2020 report of
   `hevc_v4l2m2m` on a Venus board failing at 720p/1080p while 1600p/2160p
   worked has no answer
   ([ffmpeg-user](https://ffmpeg.org/pipermail/ffmpeg-user/2020-July/049262.html)).
   Against: both are far inside the caps (`hfi_platform_v4.c`: HEVC Main
   and Main10 up to level 6, 4096x4096), a caps refusal would be a session
   error, and VP9/H.264 1080p start from the same 96x96 session (Codec2's
   OUTPUT `S_FMT` has size 0x0).
3. Ruled out from code and logs: profile/level (above) and 10 bit (the
   clips are 8 bit); decoder controls (`V4L2Decoder` sets none, it only
   reads `V4L2_CID_MIN_BUFFERS_FOR_CAPTURE`; `vdec_set_properties()` is the
   same for all codecs); `ro.vendor.v4l2_codec2.*` (they only decide which
   components `V4L2ComponentStore.cpp` registers); a stream-parse switch
   (`HFI_PROPERTY_PARAM_VDEC_FRAME_ASSEMBLY` is defined but mainline never
   sets it, for any codec); the kernel event path (above).

Web search (lore linux-media, Chromium, AOSP, postmarketOS, ffmpeg and
GStreamer lists, 2026-12-24) found no report of this exact stall.
Chromium's stateful V4L2 decoder sends H.264 SPS and PPS as buffers of
their own and has no HEVC path at all (`v4l2_stateful_video_decoder.cc`:
`NOTIMPLEMENTED()` for HEVC), so ChromeOS never exercised HEVC on Venus.
The 2022 "venus: Fix for H265 decoding failure" patch is about HFI v6
scratch buffer sizes (`hfi_plat_bufs_v6.c`); SM6125 is HFI v4 and gets
its sizes from the firmware.

### Fix (for candidate 1)
`mainline/android/patches/external/v4l2_codec2/0005-*`: for HEVC (not
secure), `DecodeComponent` keeps the CSD, finishes its work at once (as
for an empty CSD), and copies it in front of the next frame into one
linear block from the basic linear pool, so Venus gets
VPS+SPS+PPS+SEI+slice in one buffer, the layout of the working test.
Details (PR 952 review):
- The block is as large as the input queue's sizeimage (what Venus chose
  in `S_FMT`; Codec2 asks for 16 MiB), which `V4L2Decoder` now reports
  through `VideoDecoder::getInputBufferSize()`: videobuf2 rejects a
  dma-buf smaller than the plane length, and `V4L2Decoder` rejects more
  data than that.
- If the CSD and the frame together exceed it, or the pool, a map or the
  allocation fails, the frame goes alone (`ALOGW` "Sending work(N)
  without the pending CSD") and the CSD stays pending for the next frame.
  Sending the CSD alone, the old path, is exactly the layout that stalls
  Venus, so it is not the fallback. A frame within a few KB of 16 MiB is
  the only realistic way to get there.
- `V4L2Decoder` drops its reference to an input block once it is queued
  (it passes the fd without a dup; the kernel's videobuf2 then holds the
  dma-buf). A client block stays alive in its work until the input
  buffer is dequeued; the merged block is kept the same way, in
  `DecodeComponent::mMergedInputs` until `onDecodeDone()`.
- After a flush (seek) the CSD goes out again with the next frame, since
  the flush may have dropped the buffer that carried it. If the client
  sends its CSD again after the seek, that CSD replaces the held one
  (`mCSDOpen`: only CSD works with no frame or flush between them are
  joined), so `mCSD` does not grow by one copy per seek (PR 952 review).
  **Limitation:** only the latest CSD is kept. A stream whose parameter sets change
  mid-stream (a second CSD work, e.g. a resolution switch) and is then
  sought back before the change gets the newer parameter sets. Streams
  that repeat VPS/SPS/PPS in-band at each IRAP picture (x265
  `--repeat-headers`, broadcast streams, usually `hev1` tracks) recover at the
  next IRAP; others may show broken frames until then. Keeping one CSD
  per resolution would fix it but is not worth the complexity until a
  real stream shows it.

H.264 and VP9 are unchanged. The patched `DecodeComponent.cpp`,
`V4L2Decoder.cpp` and `V4L2DecodeComponent.cpp` compile to objects with
the build's own flags (clang r596125, `-Werror` set, taken from the
mainline tree's Soong ninja); not built into an image, not run.

If candidate 2 turns out true instead, 0005 does not help and HEVC needs
a firmware-side answer; ship VP9 only (below).

### PR 937: ship VP9 only until this passes (over: HEVC is on since p1231a, see "Left")
Apps do not fall back to software when a hardware decoder stalls
("Switch back to software decode" above), and on p1228 HEVC played in
software (`c2.android.hevc.decoder`). So PR 937 should keep
`ro.vendor.v4l2_codec2.decoder.supported.hevc` false (VP9 only) until an
image with 0005 passes the HEVC playback step below; then set it true.

### Phone step (next image; part 1 runs on any mainline image)
1. Decide the cause with the raw decoder, no Codec2 (root adb):

       bash mainline/android/vdec-dmabuf/build.sh      # NDK if the cross image is gone
       bash mainline/android/vdec-dmabuf/run.sh gen-hevc   # done 2026-12-24, clips in ~/doha/mainline/codec2-238/clips
       bash mainline/android/vdec-dmabuf/run.sh phone-hevc <test-unit>

   It decodes the same bitstreams Codec2 got (`hevc-720.mp4`,
   `hevc-1080.mp4` unpacked to Annex B, plus `clip.hevc`) one access unit
   per dma-buf, first with the parameter sets in the first frame's buffer,
   then with `-s` (parameter sets in a buffer of their own, as Codec2
   does), plus H.264 `-s` as a control, and compares the sha256 of the
   frames with ffmpeg's (`ref-hevc-*.sha256`). A stall prints `timeout: 0
   frames out ... N of M queued input buffers returned`. Reading:
   - merged PASS, `-s` STALL: candidate 1, 0005 is the fix.
   - 1280x720 merged STALL or FAIL: candidate 2 (or other firmware
     trouble); 0005 is not enough, PR 937 ships VP9 only.
   - both PASS: the stall is elsewhere in the Codec2 path; record
     `logcat -s V4L2Decoder V4L2Device DecodeComponent` with
     `setprop log.tag.V4L2Decoder V` before playing.
2. On an image with PR 937, HEVC enabled, and 0005: play `hevc-720.mp4`
   and `hevc-1080.mp4` in Glimpse. Pass: logcat shows
   `c2.v4l2.hevc.decoder` with "Need N output buffers. coded size:
   1280x736" (1920x1088 for 1080p), the picture moves, and the input pool
   line shows recycling (`N/M (recycle/alloc)` with N > 0). Seek once in
   each clip (flush: the CSD is sent again) and play to the end twice;
   seek 20 times in one clip (Glimpse scrubbing): no "don't fit an input
   buffer" warning, i.e. `mCSD` stays one copy.
   Then VP9 720p/1080p and an H.264 clip again (unchanged paths).
