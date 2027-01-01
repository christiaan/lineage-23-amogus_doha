# Android 17 userspace on a mainline kernel for doha

Ticket #87, hand-off item 5. Sections 1-11 are the plan, written before
anything was built; section 12 records what M0 built (#158). Nothing has
been booted yet. It says what a "doha on mainline" LineageOS 24.0 device
config needs, which parts become generic AOSP pieces, which stay closed, and
in what order to bring it up. Kernel-side gaps are in `SM6125-STATUS.md`
(cited as "STATUS"), the ADSP draft in `sm6125-adsp.md`, first boot in
`FIRST-BOOT.md`, fingerprint in `docs/clean-room/fingerprint-fpc.md` and
#130.

Evidence levels: **checked** (read in `~/android/doha-24.0` or a cited page),
**guess** (my inference, not verified). Web pages were read through search
snippets only unless noted; several Linaro pages could not be fetched.

## 1. What already exists to copy from

| Project | What it shows | Source |
|---|---|---|
| AOSP `device/linaro/dragonboard` (db845c, SDM845) | AOSP on a near-mainline kernel with Mesa freedreno, `drm_hwcomposer` and `minigbm_msm`; later switched to the generic AIDL allocator/mapper for minigbm | [Linaro blog](https://old.linaro.org/blog/dragonboard-845c-in-aosp), [device/linaro/dragonboard](https://android.googlesource.com/device/linaro/dragonboard/), [CNX](https://www.cnx-software.com/2020/04/08/dragonboard-845c-android-aosp-reference-board-supports-open-source-graphics-mainline-kernel/) |
| Linaro Mesa prebuilts for db845c | Mesa is built outside Soong and dropped in as prebuilts (`TARGET_BUILD_MESA=true`, a README on updating them) | [README_UpdateMesaPrebuilts](https://source.devboardsforandroid.linaro.org/plugins/gitiles/linaro-vendor-package/+/fbe06e33f4c4081ed91d6b54e796c1a0872aacd1/src/db845c/mesa_prebuilt/README_UpdateMesaPrebuilts) |
| AOSP-on-mainline for Pixel 3 / Poco F1 (Linaro) | The closest precedent for a phone: sdm845 forms factor devices on a mainline kernel | [Linaro blog](https://old.linaro.org/blog/aosp-on-pixel3-pocof1-running-aosp-with-mainline-kernel-on-form-factor-devices) (page not fetchable from here; title and search listing only) |
| **aospm** (AOSP Mainline) | Community org: generic sdm845 device tree (`android_device_generic_sdm845`), a Qualcomm RIL (`qrild`, `libqril`, `qmic`, `qrtr`, `uqmi`), an AIDL lights HAL, a force-feedback vibrator HAL, health HAL over the mainline SMB2 charger and gauge. Devices: Poco F1, OnePlus 6, Shift6mq, Fairphone 4. States no active development now; the author calls the RIL "a big mess" | [github.com/aospm](https://github.com/aospm) (fetched) |
| Mesa on Android CI (Collabora) | Turnip, SkiaVK and Cuttlefish are built for Android in Mesa CI; Turnip on A6xx is described as Vulkan 1.3 conformant | [Collabora](https://www.collabora.com/news-and-blog/news-and-events/mesa-on-android-how-we-brought-turnip,-skiavk,-and-cuttlefish-to-ci.html) |
| Collabora, "Android: enabling mainline graphics" | Why `drm_hwcomposer` exists: mainline has no HWC API, so a HAL bridges KMS | [Collabora](https://collabora.com/news-and-blog/blog/2017/03/29/android-enabling-mainline-graphics) |
| Cuttlefish in our own tree | A maintained `drm_hwcomposer` + minigbm config, the template for `device_vendor.mk` lines | `device/google/cuttlefish/shared/graphics/` (checked) |
| GloDroid | Android on mainline-kernel SBCs with Mesa; not read in detail | [slides](https://www.slideshare.net/GlobalLogicUkraine/embedded-webinar-12-glodroid-or-boosting-true-open-source-android-stack-development) |

I found no LineageOS-on-mainline for sm6115 or sm6125. The aospm sdm845 work
is the only phone precedent, and it is stale, so assume we do the integration
ourselves against Android 17.

## 2. Facts about our Android 17 tree (checked)

`~/android/doha-24.0` contains:

- `external/drm_hwcomposer` with both `hwc/` and `hwc3/` (the AIDL
  composer3 service) and `external/minigbm` with `msm.c` (UBWC combinations
  included), `dma_heap.c`, and a `gralloc.minigbm_msm` target in
  `Android.bp`.
- `external/mesa3d` at **26.1.0-devel**. Its `freedreno_devices.py` lists
  `GPUId(610)` with the `a6xx_gen1_low` props (same entry as 605/608/612,
  with the comment "TODO: Test it, based only on libwrapfake dumps"). But its
  Soong files (`Android.bp`, all `Android.bp` under the tree) have **no
  freedreno or turnip module**: AOSP's Soong Mesa only builds a few drivers
  (the gfxstream/virtgpu family and software ones). So Mesa for A610 has to
  come from an out-of-tree meson build, as Linaro does for db845c.
- AIDL versions in `hardware/interfaces` (latest frozen): graphics composer3
  v5, allocator aidl v5, health aidl v5, power aidl v7, sensors aidl v3.
  The HIDL graphics composer 2.1-2.4, mapper 2.0-4.0 and allocator 2.0-4.0
  directories are still present, as are HIDL keymaster 3.0-4.1.
- `device/motorola/amogus` (BoardConfig, `device.mk`): AVB on, EROFS vendor,
  dynamic partitions in `mot_dynamic_partitions` for the other amogus
  devices but **not for doha** (`amogus_doha/device.mk` sets
  `TARGET_USES_DYNAMIC_PARTITIONS := false`; doha's GPT has physical
  `system_a/b` and `vendor_a/b` and no `super`, see section 12), `androidboot.boot_devices=soc/4744000.sdhci`,
  `include device/lineage/sepolicy/libion/sepolicy.mk`, and a soong config
  `libui,legacy_gralloc` so the framework uses the vendor's gralloc 2/3
  mapper (comment at `device.mk:86-90`). Power is
  `PRODUCT_USES_PIXEL_POWER_HAL`. Kernel prebuilt in `device/motorola/amogus-kernel`.

So the graphics frameworks are in the tree. The gap is Mesa for Adreno, the
device config, and a kernel.

## 3. Strategy decisions

1. **Not GKI.** Mainline here is `v7.4` (STATUS and #87), with doha
   patches. Android 17 requires GKI only for devices launching with it; a
   community port on a 2019 device is outside that, and the vendor-module and
   KMI machinery would add cost for no gain (**guess**: no CTS/GMS
   certification is a goal). Do build the kernel with Android's
   required config fragments so that Android's init, binder, SELinux,
   f2fs/erofs, incremental-fs, `fs-verity`, zram, eBPF (netd needs it, Android
   17 requires the BPF programs to load) work. Start from
   `arch/arm64/configs/gki_defconfig` of android-mainline as the checklist,
   plus `kernel/configs/<ver>/android-base.config` and
   `android-recommended.config` from `kernel/configs` (**guess**: path; check
   in `~/android/doha-24.0/kernel/configs`).
2. **Plain boot, not generic ramdisk.** ABL boots a Motorola `boot.img`
   (header version per FIRST-BOOT.md; the dtbo overlay "sink" must stay).
   Keep the existing A/B layout, `boot` + `dtbo` + `vbmeta` and the
   dynamic-partition `super`. Put the Android ramdisk (first-stage init with
   `/lib/modules` loaded in first stage) in `boot` or `vendor_boot`
   (**guess**: ABL accepts header v3/v4 since the stock Android 10-11 image
   is v2; check FIRST-BOOT.md and the stock `boot` header before choosing;
   header v2 with the ramdisk inside boot is the known-good path, used by
   today's builds).
3. **Modules vs built-in.** First milestones: build everything that matters
   for first-stage mount in (eMMC, PM6125 regulators, USB gadget), the rest
   as modules in `vendor_ramdisk`/`vendor`, loaded by `modules.load`
   (BOARD_VENDOR_KERNEL_MODULES). Same mechanism as today's 4.14 build,
   so the existing `rootdir` module lists can be reused as a template.
4. **Keep the stable build unchanged.** The mainline config is a new product
   (`amogus_doha_mainline`). The plan was to share `device/motorola/amogus_doha`
   makefiles through an `inherit-product`; M0 does not, since everything
   in those makefiles is for the 4.14 kernel and the vendor blobs
   (section 12).
   Do not touch the 4.14 product in `doha-lineage`; keep the mainline
   manifest on its own branch (e.g. `lineage-24.0-mainline`) and its own
   source tree copy per the reflink layout (`~/android/doha-24.0-mainline`).

## 4. Graphics

### Stack

```
SurfaceFlinger (HWC3 AIDL client)
  -> android.hardware.composer.hwc3-service.drm   (external/drm_hwcomposer/hwc3)
       -> libdrm / KMS atomic on /dev/dri/card0   (msm_dpu, DPU 5.4 + DSI)
  -> gralloc: minigbm_msm, allocator+mapper AIDL (external/minigbm)
  -> Vulkan/GLES: Mesa freedreno (GLES, EGL) + turnip (Vulkan) on /dev/dri/renderD128
```

### Kernel requirements (STATUS)

- Display: DPU/DSI are upstream; both panel drivers are done (PR #136
  generated them). A framebuffer is acceptable for the first Android boots.
- GPU: `a6xx_catalog.c` has a610 with `a610_zap.mdt`; **missing**: `gpu`
  node, adreno SMMU, OPP, and sm6125 interconnect (STATUS). Without
  interconnect the GPU may run if the bootloader left the buses up, but
  this is a **guess**; expect to need item 3 of the hand-off.
- `a610_zap.mdt` is a Motorola-signed ZAP shader from the vendor partition.
  It is closed firmware and a non-redistributable blob in the same sense as
  the other vendor blobs, installed to `/vendor/firmware/` (**guess**: path
  depends on how `msm` looks it up, `qcom/` via `firmware-name` in DT).
  Without it the A610 cannot leave secure mode on a locked-down TZ; this is the
  single biggest GPU dependency. A610 has no GMU (Mesa MR 20966 text
  and the kernel patches say it is "cut-down"), which simplifies the kernel side.

### drm_hwcomposer

- Use the **hwc3** build (AIDL `IComposer` v5 in this tree), as Cuttlefish
  does: package `com.android.hardware.graphics.composer.drm_hwcomposer`
  (checked in `cuttlefish/shared/graphics/device_vendor.mk:53`), plus the
  properties `vendor.hwc.drm.device=/dev/dri/card0` and, if fences misbehave,
  `ro.vendor.hwc.drm.present_fence_not_reliable=true`.
- Known risk: drm_hwcomposer is sensitive to the DPU's plane and
  color-pipeline properties. A db845c issue shows a HEAD that stopped
  booting to display on v6.4 ([drm-hwcomposer #76](https://gitlab.freedesktop.org/drm-hwcomposer/drm-hwcomposer/-/issues/76)).
  DPU 5.4 has few planes (SSPP: **guess** 4-5 on SM6125; check `dpu_5_4_sm6125.h`),
  so most layers will be client-composited by SurfaceFlinger on the GPU;
  fine.
- Android 17 needs only HWC3 (AIDL). No HWC2 HIDL shim is needed.
  The current 4.14 build uses `legacy_gralloc`; the mainline product removes
  that soong config so the stock AIDL path is used.

### Gralloc: minigbm_msm

- Use `gralloc.minigbm_msm` with the AIDL allocator v2+ and AIDL mapper
  (`stable-c`) as db845c did. minigbm's `msm.c` allocates through GBM/DRM
  dumb/`DRM_IOCTL_MSM_GEM_NEW`, so it runs with the msm DRM driver.
- Buffers come from the msm GEM or from **dma-heaps** (`dma_heap.c` is in
  minigbm); see section 8. Qualcomm UBWC layout is supported by `msm.c`
  but A610 has `has_8bpp_ubwc = False` in Mesa's table only for newer gens;
  start with linear to avoid a UBWC mismatch between DPU and GPU, enable
  UBWC later (**guess**: DPU 5.4 UBWC version 2.0, highest bank bit 13 from
  Mesa `highest_bank_bit = 13`; needs matching `ubwc_swizzle`).
- Alternatives: `gbm_mesa` (Mesa's GBM gralloc, GloDroid style) gives the
  same buffers with less AOSP-specific code but is not in this tree.
  Decision: minigbm because it is in the tree and used by Cuttlefish.

### Mesa freedreno / turnip for A610

- Status of "a6xx gen1": Mesa carries `a6xx_gen1_low` for 605/608/610/612.
  The GLES/EGL side (freedreno gallium a6xx) works on A610 in postmarketOS
  class projects; I have **no verified report** of a current Mesa passing
  tests on A610. Turnip on A610 was reported working but at a low Vulkan
  version: an Android 12 phone with A610 and Mesa 23.3 showed Vulkan 1.0.255
  ([mesa #9453](https://gitlab.freedesktop.org/mesa/mesa/-/issues/9453));
  Android 17's CDD wants Vulkan 1.1 for a certified device, but a community
  build only needs it for apps that demand it. Plan for **GLES first**, and treat
  Vulkan as optional. HWUI's default renderer on 17 is Skia GL or SkiaVK
  depending on the product: HWUI picks SkiaVK only when
  `ro.hwui.use_vulkan` is true (checked, `Properties.cpp`), and the build
  sets that property from `TARGET_USES_VULKAN` (`sysprop_config.mk`); the
  product sets it false (M5, section 16).
- Build (done in M5, section 16): Soong has no freedreno recipes
  (checked again: the generated `Android.bp` files in `external/mesa3d`
  only cover gfxstream and lavapipe), so Mesa is built with its own
  Android flow, meson + the NDK, by `mainline/android/mesa/build-mesa.sh`
  from the tree's `external/mesa3d` (26.1.0-devel), and imported as
  `cc_prebuilt_library_shared` by `build.sh sync`. Nothing is checked in;
  the script rebuilds it in under a minute.
- Install names: `/vendor/lib64/egl/libEGL_mesa.so`, `libGLESv2_mesa.so`,
  `libGLESv1_CM_mesa.so` and their `libgallium_dri.so`,
  `/vendor/lib64/hw/vulkan.freedreno.so`; `ro.hardware.egl=mesa`,
  `ro.hardware.vulkan=freedreno`. 64-bit only: M0 dropped the 32-bit ABI
  (section 12), so one build.
- Fallback if A610 GLES fails: `llvmpipe`/`softpipe` or SwiftShader
  (`ro.hardware.egl=angle` + `swiftshader`) gives a booting UI so the rest of
  bring-up is not blocked. Cuttlefish already uses this path, and so did
  this product until M5 (section 12).

## 5. Generic HALs

| Area | Mainline-friendly choice | What it needs from the kernel | Effort | Notes |
|---|---|---|---|---|
| **Audio** | AOSP `audio.primary` replaced by the **AIDL audio HAL** (`hardware/interfaces/audio/aidl`, `android.hardware.audio.service-aidl.example` or the "default"/`primary` module with tinyalsa) | ASoC sound card; needs ADSP (APR) + a Cirrus cs48l32/cs35l41 machine driver (STATUS: both **done**: ADSP/APR #155, Cirrus machine driver #189) | high | Mixer paths come from a hand-written `audio_policy_configuration.xml` plus a small mixer-path XML, since there is no UCM in AOSP; Android audio HAL has no UCM support (**guess**; upstream tinyalsa + hand-rolled configuration is what db845c uses). First test: speaker playback via tinyplay. Call audio needs a path mainline lacks (STATUS), so voice calls via mainline are the last item |
| **Sensors** | Generic AIDL sensors HAL on top of the **IIO** subsystem (`hardware/interfaces/sensors/aidl` exists; AOSP's `iio-sensors-hal`-like HAL is not in tree, **guess**) | Accel/gyro/proximity/light via IIO drivers | medium | Which sensors doha has: SX933x SAR and VL53L0X (STATUS); the main accel/gyro/ALS are on the ADSP SLPI/sensor hub or I2C? not verified here. If they are ADSP-only, the sensor hub (fastrpc/SSC) is closed and the plan changes. Verify in the downstream DT |
| **Wi-Fi** | `android.hardware.wifi` AIDL (`hardware/interfaces/wifi`) with the generic wifi legacy HAL on **ath10k snoc** (WCN3990) + wpa_supplicant/hostapd from AOSP, via `nl80211` | ath10k_snoc node, `board-2.bin`, `wlan_msa_mem`; **needs modem remoteproc running** (STATUS) | medium once the modem boots | The `wifi.vendor.*` Qualcomm vendor HAL is dropped; ath10k's `cfg80211` is stock. Firmware `wlanmdsp`-style files come from the vendor partition |
| **Bluetooth** | `android.hardware.bluetooth` AIDL default HAL using the HCI user channel (`/dev/hci0`) with the kernel `hci_qca` + serdev | serdev UART node with 4 supplies (done, `BLUETOOTH.md`) | low | WCN3950 firmware `cmnv12.bin`, `cmbtfw12.tlv` in `/vendor/firmware/qca`; the BD address has to be set from `ro.boot.btmacaddr` before use (unconfigured controller). The Qualcomm `btproperty`/`bt_adv` userspace is not needed |
| **Power / thermal** | The regular build's libperfmgr HAL with the paths re-pointed (section 38; until #1093 the images had AOSP's example HAL, which does nothing). Thermal: `android.hardware.thermal` AIDL default HAL with `thermal_info_config` mapping mainline `thermal_zone*` | tsens + thermal zones (STATUS: ours, 15 zones read on hardware), cpufreq (STATUS: ours, scales; #232) | low-medium | Power HAL `power.stats` can start empty |
| **Health / battery** | **Default health AIDL** (`android.hardware.health-service.example` style) reading `/sys/class/power_supply` | A `power_supply` for the battery. The PMI632 driver (#153) is built into the Android kernel since #302, report only, with a capacity estimated from the voltage. **No QG (fuel gauge) driver**, so no current, charge counter or cycle count (`PMI632-CHARGER.md`) | medium (see the Charger and fuel gauge row in SM6125-STATUS.md; charging: open) | aospm used exactly this over the SMB2 driver. For early milestones set `ro.charger.disable_init_blank`, report a static battery via a `dummy` power_supply (kernel `test_power`), then replace |
| **Camera** | None (as the task says). Provide only `android.hardware.camera.provider` absent; remove camera features from the manifest and `PRODUCT_COPY_FILES` feature XML | none | trivial | Apps that need a camera will see none. STATUS puts CAMSS far away |
| **Codecs** | Software `c2.android.*` only at first. Later Codec2 V4L2 (`android.hardware.media.c2` with `libcodec2_v4l2`, in `external/v4l2_codec2` if present, **guess**) on the **Venus** driver | Venus on SM6125: **missing** (STATUS) | low now, high later | Not needed for first usable phone; video playback runs in software |
| **Vibrator** | AIDL vibrator HAL using forcefeedback input (like aospm's `vibrator-ff`) | AW8695 driver is in our kernel and probes; the motor has vibrated, but no person has felt it yet (see SM6125-STATUS.md; `aw86927` is a different chip) | medium | Or `qcom,qpnp-vibrator-ldo` on PMI632 if the on-board LRA path is used instead |
| **Lights** | AIDL lights HAL writing `/sys/class/backlight` and `leds` (aospm lights HAL as example) | Backlight is panel/DSI based; check panel drivers expose `backlight` | low | |
| **USB** | `android.hardware.usb` + `usb.gadget` AIDL default (ConfigFS). Mainline gadget needs `usb_gadget` configfs functions `ffs.adb`, `mtp`, `ptp`, `rndis`, `midi` | dwc3 peripheral, PMI632 typec (STATUS) | low | This is how adb works at M0 |
| **NFC** | Keep AOSP NFC stack with the NXP HAL (NQ-NCI): closed `nfc_nci.nqx` vs mainline `nxp-nci` ioctl-less driver | Kernel `nxp-nci` powers up and answers NCI (p235a, p1222c); the Android NFC HAL is not built yet (see SM6125-STATUS.md) | low-medium (later) | |
| **Gatekeeper / Keymint** | See section 6 | | | |

## 6. What stays closed, and how it plugs in

### Modem, RIL, IMS

**Status (#222):** the clean-room radio service (qcom-open-daemons `radio-hal-open`, pinned in `mainline/userspace/pins.txt`) runs in the product and the modem goes online (SMEM item 134, kernel patch 0072; `MODEM.md`, "Bringing the modem online (#222)"). Tested without SIM: emergency-only service state. **SIM session 2026-12-16 (image p1216d):** SIM, registration, outgoing and incoming call, SMS send and the hearing side of call audio work; the far side did not hear us then (microphone bias missing), but does since image p1219c (`AUDIO.md` section 5); answering, rejecting, receiving SMS, data (#229) and SIM re-insert are untested. Details: `MODEM.md`, "SIM session of 2026-12-16".

**No "Emergency calls only" text while emergency calls are blocked (#295).** The radio service's emergency call guard refuses emergency calls, so Android must not offer them. Overlay `config_dohaNoEmergencyCallsOnlyText=true` (`mainline/android/device/motorola/amogus_doha_mainline/overlay/.../config.xml`) makes the carrier text say "No service" (the `lockscreen_carrier_default` string, so it is translated) instead of `emergency_calls_only`, in the status bar, lock screen and quick settings. Patches: `patches/frameworks/opt/telephony/0001` (ServiceStateTracker and CarrierDisplayNameResolver, which build the carrier name) and `patches/frameworks/base/0002` (the config bool, and SystemUI's `CarrierTextManager`, which also appends the string itself). Only the text changes: service state (`STATE_EMERGENCY_ONLY`), the emergency dialer button, number lists and call logic are untouched. Settings' "Service state" already says "Out of service". Not covered: the Phone app's hidden RadioInfo screens (`radioInfo_service_emergency`). **Switch off** when emergency calls work: remove the bool from the overlay (the patches then change nothing). Needs a build (patches are applied by `build.sh sync`); untested on the phone.

- **Mainline path.** Remoteproc `qcom_q6v5_pas` boots MPSS from firmware in the
  vendor partition; `qrtr` and glink/smd connect it to Linux; IPA needs its
  own node (STATUS). No Qualcomm kernel service stack from 4.14 (msm
  ipc_router, `diag`, `rmnet` data driver, `ipa` Qualcomm fork) is carried over.
- **Userspace (Android side).** The vendor RIL `libril-qc-hal-qmi` and the
  `qcrild` family depend on QMI over the *old* `/dev/socket/qmux_radio` and
  Qualcomm's `libqmi_cci` + `qmuxd`/`netmgrd` and, for IMS, on proprietary
  `ims` and `imsrtp`; these assume the downstream `ipc_router` socket
  family AF_MSM_IPC (27) and `/dev/rmnet_ctl`. On mainline the router is
  `AF_QIPCRTR` (42). The vendor binaries use the msm-ipc socket and **will not
  work unmodified** (**guess**, but consistent with the aospm experience that
  they wrote their own `qrild`).
- **Options, ranked.**
  1. **Our clean-room code** (`~/qcom-open-daemons`: `crates/qmi`,
     `crates/qrtr`, `daemons/netmgrd`, `libs/mdmdetect`). It already speaks QRTR
     and QMI and has a `netmgrd` for data. Extend it to a small Android
     RIL: implement `android.hardware.radio.*` AIDL (modem, sim, data,
     network, messaging, voice) over QMI (NAS, WDS, DMS, UIM, WMS, VOICE).
     This is what aospm's `qrild`/`libqril` does, so use it as design reference
     (licence permitting, read it before copying; unknown here).
     Effort: **very high** for full telephony, **medium** for SIM +
     registration + SMS + data.
  2. **Shim the vendor RIL** by providing a compatibility layer that maps
     `AF_MSM_IPC` calls to `AF_QIPCRTR` via LD_PRELOAD or a patched
     `libqmi_cci`. Fastest to try, fragile, and the vendor stack carries
     its own dependency chain (`qmuxd`, `time_daemon`, `cnd`, `dpmd`,
     `qti` services) (**guess**).
  3. oFono/ModemManager are not Android-integrated; skip.
- **IMS/VoLTE, VoWiFi.** Closed Qualcomm `ims` runs on top of the vendor
  QMI; IMS registration needs the IMS data-channel `rmnet`, the MBN
  carrier configs (`mbn_fallback` in our device tree) and carrier
  provisioning. On mainline this is the highest-risk item: no known
  open path. **Current plan (owner, 2026-12-15, #240): calls are level A,
  CS calls over 2G** (3G is off in NL; one operator's 2G runs until 2027-12-01). The
  modem-side voice path works (#266, #268). **VoLTE/IMS is parked.** Turning
  it on would mean selecting a carrier MBN through PDC, which writes the
  modem's persistent config, and that needs the owner's explicit OK first.
  Nothing in our images or tools turns IMS on or writes EFS/NV.
  **Outdated since 2026-12-24:** IMS is on, and since 2026-12-30 `mbn_fallback`
  selects a carrier MBN for operator B's SIMs (VOLTE-PLAN.md section 11).
- **Data path.** `netmgrd`'s clean-room version needs `rmnet`
  (mainline `rmnet` + IPA in the kernel, **not** downstream `rmnet_data`).
  The IPA node probes and the modem handshake is done (#197); no data session tested yet (see SM6125-STATUS.md).
- **Voice audio** needs the modem-to-ADSP path mainline lacks (STATUS).

### Fingerprint (#130, Route A)

- Chosen route: our Rust `qseecom` crate loads `fpctzapp` through the legacy
  QSEECOM SCM interface (works on 4.14; the mainline dma-heap allocator
  backend is untested; `docs/clean-room/fingerprint-fpc.md:12,173`).
- **Mainline has no `/dev/qseecom`.** Route A needs an out-of-tree character
  device that implements the SCM calls for app load / send command; the
  kernel side is a doha patch (`qseecom` driver, GPL, derived from our 4.14
  tree) plus a **dma-heap** instead of ION for the shared buffers
  (`MAINLINE-ANALYSIS.md`, per fingerprint doc). The alternative
  `drivers/tee/qcomtee` needs SHM bridge, unknown for this TZ (#130).
- Android side: a **fingerprint AIDL HAL** (`android.hardware.biometrics.fingerprint`)
  wrapping our `fpctzapp` client, a small `fpc1020` driver for power,
  reset and the finger IRQ (TrustZone owns the SPI bus; Linux never talks
  to the sensor, `fingerprint-fpc.md` section B), and
  `keymaster64` load (Class 3 requires it, see `fingerprint-keymaster.md`).
  A weak/convenience unlock on software KeyMint is no fallback: enrolment
  needs a token signed in TrustZone (`fingerprint-mainline.md`,
  "Authentication tokens", 2026-12-26).
- TA protocol traced with a finger on 2026-12-05 (owner session):
  authenticate, enroll, remove, `setActiveGroup`, cancel, template file
  and TA status are in `fingerprint-fpc.md` section D and "Owner session
  2026-12-05". `fpctzapp` used **no `qseecomd` listener** in the traced
  commands (its start-up is still untraced); keymaster64 (command 0x10b)
  and gatekeeper (RPMB) did.

- **The system side as built** (2026-12-31). Enrol and unlock work on the
  test unit (FPC). Not tested: a touch during suspend, the lockout, after a
  reboot, removing a finger, Egis units. Results and the way back:
  `fingerprint-mainline.md`, "Status". The bullets above are the plan from
  before.
  - Drivers, TrustZone's listeners (`tz-listenerd`, two processes) and the HAL
    start one after the other from `rootdir/fingerprint/doha-fingerprint.rc`,
    only with `ro.vendor.hw.fps_id=fpc`. The HAL is declared and the feature is
    there only for `ro.boot.product.hardware.sku=fpc`. Both properties are set
    at `on init`, which waits for `doha_fps_id.sh` (5 s at most): before
    servicemanager reads the manifest. The SKU stays empty on other phones.
    Off: `androidboot.doha.fingerprint=0` on the kernel command line.
  - The trustlets come from each phone's own modem partition, mounted read only
    at `/vendor/firmware_mnt` (`fstab.doha`, #1091); the image has none.
  - Gatekeeper is AOSP's software one, compiled unchanged into a service of our
    own (`gatekeeper/`), on every doha. After a PIN check that succeeded for a
    challenge (adding a finger, or an app's PIN prompt with a keystore key), it
    tells a child process, which keeps the secret in locked memory for up to 10
    minutes. When the fingerprint HAL asks for that challenge over
    `/dev/socket/tz_gk_token`, the child gets a token from TrustZone's
    Gatekeeper (qcom-open-daemons, `daemons/gatekeeper-tz`). A process and not
    a thread, because the HMAC key that keystore shares with the HAL is lost
    with the HAL's process until the next boot. A third process starts the
    child again after a crash, three times at most.
  - Check: `mainline/android/fingerprint-check.sh`.

### Keymaster / KeyMint, Gatekeeper

- Today: vendor keymaster (`keymaster64` TA via QSEECOM; our notes in
  `device.mk:86` mention keymaster/gatekeeper abort without ION).
- On mainline there are three choices:
  1. **Software KeyMint** (`android.hardware.security.keymint` AIDL `default`
     with `libkmsoftkeymint`; keys not hardware-bound, **no StrongBox/TEE
     attestation** so Play Integrity stays at best "basic"); gatekeeper
     software. This is the **M1-M3 default**, zero kernel dependence.
  2. A KeyMint HAL that talks to the real `keymaster64` TA via the same Route A
     crate. Needs the TA to run keymaster4 API (`hardware/interfaces/keymaster/4.x`
     exists in tree) and a KeyMint-over-Keymaster4 shim
     (`KeyMintAidlShim` exists in AOSP; **guess**). Medium-high, and shares
     work with fingerprint Class 3.
  3. **Trusty** is not available on this SoC.
- With `AVB` on and test keys, rollback-protected keys require RPMB; software
  KeyMint stores a fake rollback counter (**fine** for a community build).
- **Feature files (#293)**: the image ships
  `android.hardware.hardware_keystore` (version 500, from the AOSP
  `prebuilt_etc` module `android.hardware.hardware_keystore.xml`, which tracks
  the latest KeyMint; the Rust nonsecure service declares KeyMint V5 in its
  VINTF fragment; Cuttlefish does the same) so `FEATURE_HARDWARE_KEYSTORE`
  is true. **Checked against the Android 17 tree (2026-12-22)**: value 500
  is correct. `PackageManager.java:4795-4823` defines 500 as "hardware ML-DSA
  signature generation" (400 module hash, 300 second IMEI, 200 Curve 25519,
  100 ECDH/attest keys), the feature file
  `hardware/interfaces/security/keymint/aidl/default/android.hardware.hardware_keystore.xml`
  says `version="500"`, the nonsecure service's fragment
  (`.../default/android.hardware.security.keymint-service.xml`) declares
  `IKeyMintDevice` version 5, `compatibility_matrix.202704.xml` accepts
  keymint `1-5`, and the Rust HAL builds with `hal_v5` plus
  `system/keymint/boringssl/src/mldsa.rs`. Our manifest's target-level is
  202604 (`manifest.xml:7`), whose matrix also accepts the service. The
  feature version is a claim about the software KeyMint, so 500 holds as
  long as the tree ships KeyMint V5 with ML-DSA. It must **not** ship `android.hardware.strongbox_keystore` (no
  secure element). `android.hardware.keystore.app_attest_key` is left out
  on purpose: it promises hardware-backed attest keys, and our
  attestation chain is signed by a public AOSP test key with all-zero root
  keys, so apps would trust something that proves nothing (Cuttlefish
  declares it for testing only). Seen on the phone (checked
  2026-12-23 from existing logs): `check.sh` step 12b
  (`pm has-feature android.hardware.hardware_keystore 500`) prints
  `PASS hardware_keystore: android.hardware.hardware_keystore >= 500
  present` in `~/doha/mainline/logs/p1223d-1/check.tsv` (first image with
  that check) and in every later run (p1223f-1, p1223i-1, p1223m-1, ...);
  `p1223f-1/logcat-r1.txt:4195` shows `SystemConfig` reading
  `/vendor/etc/permissions/android.hardware.hardware_keystore.xml`. Still
  not shown by any log: that `strongbox_keystore` is absent. The keystore2
  lines `No StrongBox Keymint available` (`p1223d-1/logcat.txt:1252`) and
  `failed for StrongBox as it is not available` (`:1438`, also in p1223f-1
  and p1223b) suggest StrongBox is absent, but that is not proof.
  `check.sh` prints it from the next image: item `strongbox_keystore`
  (`pm has-feature android.hardware.strongbox_keystore`), PASS when false
  (expected), WARN (not FAIL) when true or unreadable. P1222E-PLAN.md step 5
  still says to check `pm list features | grep -i keystore` by hand.

#### KeyMint VTS on p1220c: the 27 failures classified (#230)

Run 2026-12-17 on image p1220c (software KeyMint, unlocked bootloader), log
`~/doha/mainline/logs/p1220c-kmusb/km-vts.txt`: 270 passed, 27 failed, 34
skipped (StrongBox and RKP tests among them, as there is no secure element).
Test sources are in `hardware/interfaces/security/keymint/aidl/vts/functional/`
(`KeyMintAidlTestBase.cpp` = base, `KeyMintTest.cpp`, ...). Result: **26
expected, 1 unexpected**.

Why 22 of them fail the same way: `verify_root_of_trust()`
(`KeyMintAidlTestBase.cpp:2171-2232`) compares the attested root of trust
with the boot properties. The phone has `ro.boot.vbmeta.device_state=locked`
and `ro.boot.verifiedbootstate=green` (`getprop.txt`) but no
`ro.boot.vbmeta.digest`, and software KeyMint attests an all-zero verified
boot key and hash (there is no bootloader to hand it a root of trust). So the
check at :2173-2175 (digest property empty, wanted 64 hex characters equal to
the attested hash) and :2225 (green wants a non-zero key) both fail. Every
test that builds an attestation certificate runs it, hence one cause for many
tests. The other five (three `BootloaderStateTest`, `DeviceIdAttestationDisabled`,
`AidlVersionInFeature`) fail on their own assertions.

| Class | Test | Failing assertion |
|---|---|---|
| Attestation / verified boot (RoT zero, props green+locked) | `SecureElementProvisioningTest.TeeOnly` | :2173-2175, :2225 via the RoT check on `getRootOfTrust()` (called in `SecureElementProvisioningTest.cpp:183`) |
| same | `AttestKeyTest.AllRsaSizes` | :2173-2175 digest property "" vs 64 hex; :2225 key all zero but state green (`AttestKeyTest.cpp`) |
| same | `AttestKeyTest.RsaAttestedAttestKeys` | same four |
| same | `AttestKeyTest.RsaAttestKeyChaining` | same four |
| same | `AttestKeyTest.EcAttestKeyChaining` | same four |
| same | `AttestKeyTest.AlternateAttestKeyChaining` | same four |
| same | `AttestKeyTest.AllEcCurves` | same four |
| same | `AttestKeyTest.EcdsaAttestationID` | same four (serial tag set; the ID itself was accepted) |
| same | `NewKeyGenerationTest.RsaWithAttestation` | same four (`KeyMintTest.cpp:1049`) |
| same | `NewKeyGenerationTest.RsaEncryptionWithAttestation` | same four |
| same | `NewKeyGenerationTest.LimitedUsageRsaWithAttestation` | same four |
| same | `NewKeyGenerationTest.EcdsaAttestation` | same four |
| same | `NewKeyGenerationTest.EcdsaAttestationCurve25519` | same four |
| same | `NewKeyGenerationTest.EcdsaAttestationTags` | same four |
| Device-ID attestation (plus RoT) | `NewKeyGenerationTest.EcdsaAttestationIdTags` | same four (`KeyMintTest.cpp:1982`, tag `ATTESTATION_ID_SERIAL`) |
| Device-ID attestation (plus RoT) | `NewKeyGenerationTest.EcdsaAttestationIdAllTags` | same four |
| Attestation / verified boot | `NewKeyGenerationTest.EcdsaAttestationUniqueIdLargeDates` | same four |
| same | `NewKeyGenerationTest.EcdsaAttestationUniqueId` | same four |
| same | `NewKeyGenerationTest.EcdsaAttestationTagNoApplicationId` | same four |
| same | `NewKeyGenerationTest.AttestationApplicationIDLengthProperlyEncoded` | same four (`KeyMintTest.cpp:2444`) |
| same | `MlDsaTest.GenerateWithAttestation` | same four (`MlDsaTest.cpp:382`) |
| same | `MlDsaTest.AttestToEcdsaKey` | same four (`MlDsaTest.cpp:740`) |
| Bootloader unlocked | `BootloaderStateTest.BootloaderIsUnlocked` | `BootloaderStateTest.cpp:81`: attested bootloader locked is `true`, wanted `false` (software KeyMint defaults to locked) |
| Verified-boot state | `BootloaderStateTest.VbStateIsUnverified` | :88: attested state `VERIFIED` (0), wanted `UNVERIFIED` (2); the next line also wants `ro.boot.verifiedbootstate=orange`, we have `green` |
| Verified-boot state | `BootloaderStateTest.VbmetaDigest` | :159: attested digest is 32 zero bytes, wanted the SHA-256/512 of the vbmeta partitions (the log shows the host-side digest, vbmeta_b has `VERIFICATION_DISABLED` set) |
| Device-ID attestation, software KeyMint | `NewKeyGenerationTest.DeviceIdAttestationDisabled` | `KeyMintTest.cpp:2143`: with `android.hardware.device_id_attestation` not declared the HAL must return `CANNOT_ATTEST_IDS`, but software KeyMint returned OK for every ID tag tried (BRAND, DEVICE, PRODUCT, ...); it reads the IDs from props and never looks at the feature flag |
| **Unexpected** | `InstanceTest.AidlVersionInFeature` | `KeyMintTest.cpp:9206`: `tee_feature_version.has_value()` is false |

Classes: 26 expected = 22 attestation/verified-boot (the RoT check; two of
them also set a device-ID tag), 3 bootloader-state, 1 device-ID. 1
unexpected. No RKP or StrongBox test failed: they are skipped (no TEE
`IRemotelyProvisionedComponent` test target, no StrongBox instance).

Unexpected, with a suggested cause:

- `InstanceTest.AidlVersionInFeature`: the test reads the
  `android.hardware.hardware_keystore` feature version from the package
  manager (`keymint_feature_value()`, `KeyMintAidlTestBase.cpp:2763`) and wants
  it to equal the HAL's AIDL version x 100. p1220c shipped no such feature
  file, so there is no value. The feature file added for #293 (version 500)
  should fix it. Re-run after the next build, and check the version matches
  the HAL's (V5 -> 500).

Could the attestation failures go away rather than be waived? with honest properties (`ro.boot.verifiedbootstate=orange`,
`ro.boot.vbmeta.device_state=unlocked`, `ro.boot.vbmeta.digest` real) the
zero key would pass the orange branch (`:2230-2233`), but software KeyMint
still attests `locked` and `VERIFIED` unless it is given a root of trust, so
the three `BootloaderStateTest` tests and the digest comparison would keep
failing. Where `green`/`locked` come from on a phone with an unlocked
bootloader is not checked here; it is worth a look, because userspace is
told the device is verified when it is not.

### GNSS

- The GNSS is in the modem (QMI LOC) or GPS in the WCN3990. Closed `gnss`/
  `loc_api` userspace depends on the old IPC router. Options: stub
  `android.hardware.gnss` default (no fix), or extend our clean-room QMI
  crate with the LOC service plus an AIDL GNSS HAL (high, low priority).
  First ship without GNSS.

### Other closed pieces

- **Firmware blobs** for ADSP/MPSS/CDSP/ZAP/Wi-Fi/BT (`/vendor/firmware`, from
  the stock `modem`/`persist`/`vendor` partitions): these are not
  redistributable and are the same blobs we use today; keep them in the
  existing `proprietary-files.txt` mechanism, extracted by `extract-files.sh`.
- **cs35l41 `.wmfw`/`.bin`** tuning (STATUS) is vendor firmware too.

## 7. SELinux, init, fstab, ueventd, boot image

- **SELinux.** Keep enforcing (`BOARD_USE_ENFORCING_SELINUX := true`). The
  vendor sepolicy (`device/motorola/amogus/sepolicy`) is full of Qualcomm
  domains (`hal_*_default`, `qseecomd`, `adsprpcd`, `cnd`, `rild`, `ims`,
  `time_daemon`). Make a new `sepolicy/mainline/` dir, start from
  `device/google/cuttlefish` + `external/minigbm/cros_gralloc/sepolicy`
  (checked in `cuttlefish/shared/graphics/BoardConfig.mk:19`) and add only
  needed domains. **Bring-up rule:** use `androidboot.selinux=permissive`
  until M4, then fix denials with `audit2allow`, then flip to enforcing
  (needs the Mesa `/dev/dri` and `/dev/dma_heap/*` labels via `file_contexts`).
  Drop `libion/sepolicy.mk` once ION is gone.
- **init rc.** New `init.mainline.rc` replacing `init.qcom.rc` pieces:
  drop `msm_irqbalance`, `cnss-daemon`, `qseecomd`, `pd-mapper` (needed? on
  mainline `pd-mapper` is a userspace daemon for ADSP/modem protection
  domains: **Linux's `qcom_pd_mapper` is in-kernel since 6.x**, so check),
  `rmt_storage`/`tftp_server`/`irsc_util` (Qualcomm userspace for modem
  file systems; these are **required for the modem on mainline too**, the
  `rmtfs` and `tqftpserv` open-source equivalents from
  [linux-msm](https://github.com/linux-msm) cover them: add as Android
  services, built from source in `external/` or `vendor/`).
- **Qualcomm helper daemons to rebuild.** `rmtfs`, `tqftpserv`, `qrtr-ns`
  (the QRTR name service, needed for all QMI), `pd-mapper` if not in-kernel.
  All are small C programs (BSD-3) from the linux-msm GitHub org.
- **fstab.** `fstab.qcom` -> `fstab.doha`; first-stage mount of `/system`,
  `/vendor`, `/product` from `super` (dynamic partitions, needs
  `dm-linear` + the `logical partitions` DT `firmware/android` node
  or `androidboot.boot_devices`, already used). `boot_devices` is the same
  eMMC (`soc/4744000.sdhci`) so the path keeps working if the DT keeps that
  unit address. `/data` f2fs/ext4 with `fileencryption`: FBE via inline
  encryption on eMMC needs the ICE (`qcom,sm6125-ice`, **missing**
  in STATUS; **guess**) so start with `fileencryption=aes-256-xts` without
  `inlinecrypt` (software crypto; slower). Dropped after p1261: `/data` isn't
  encrypted, as in the regular build (#1093, LINEAGE-PARITY.md).
- **ueventd.** Replace `ueventd.qcom.rc` device nodes: add `/dev/dri/*`,
  `/dev/dma_heap/*`, `/dev/qseecom` (Route A), `/dev/hci*`, `/dev/rpmsg*`,
  `/dev/qrtr*`; remove `/dev/ion`, `/dev/kgsl-3d0`, `/dev/msm_*`, `/dev/ipa`
  old names.
- **Boot image.** Same `boot` + `dtbo`. Keep DTB concatenation as in
  `FIRST-BOOT.md`, kernel `Image.gz`, ramdisk with `init`. `androidboot.hardware=qcom`
  can stay as a name; ABL cmdline `androidboot.*` (slot, serial,
  `androidboot.bootloader`) is kept because Motorola ABL appends it.
  AVB: `vbmeta` with `--flags 2` (disabled verification) at first, same flow
  as `doha-flash`; the anti-rollback warning is expected (CLAUDE.md).
- **Module signing / `vendor_dlkm`.** Skip for now; a plain `/vendor/lib/modules`
  with `modules.load` is enough.

## 8. ION vs dma-heap

- Mainline removed ION (staging, gone since 5.11). Android uses **dma-buf
  heaps** (`/dev/dma_heap/system`, `system-uncached`, `linux,cma`).
- minigbm has `dma_heap.c`; AIDL allocator uses it; Mesa uses the msm GEM or
  GBM. So gralloc is fine. What breaks: any vendor blob that opens
  `/dev/ion` (vendor `keymaster`, `gatekeeper`, `libqdutils`, the camera HAL
  per `device.mk:86`). On mainline we remove those, so the blobs matter only
  for the Route A pieces, which our Rust crate already gives a dma-heap
  allocator (untested, #130).
- Kernel config: `CONFIG_DMABUF_HEAPS=y`, `CONFIG_DMABUF_HEAPS_SYSTEM=y`,
  `CONFIG_DMABUF_HEAPS_CMA=y` (+ a `linux,cma` reserved region in DT),
  `CONFIG_DRM_MSM=y/m`, `CONFIG_DRM_PANEL_*` (generated drivers).
- The Android-specific `libion` compat in AOSP maps ION calls onto dma-heaps,
  so any leftover ION client keeps working at first (**guess**: `libion` in 17
  still tries `/dev/ion` then falls back to heaps; check `system/memory/libion`).

## 9. Milestones

Kernel dependencies refer to the "Suggested order" in STATUS. Effort: S <= 2
days, M ~ 1 week, L several weeks, XL months. Risk is for the step itself.

| # | Milestone | What | Needs from kernel | Effort | Risk |
|---|---|---|---|---|---|
| M0 | Product skeleton (**built**, #158, section 12) | New `amogus_doha_mainline` product, `BoardConfig`, `fstab`, empty `sepolicy`, build `boot.img` + `super` with AOSP generic HALs only (no vendor blobs), `PRODUCT_USES_... ` software EGL (SwiftShader/llvmpipe). Decide 64-bit-only. Builds on `~/android/doha-24.0-mainline` copy | none (build only) | M | low |
| M1 | **Boot to a shell and adb** | `fastboot boot` the mainline image; first-stage init mounts `super`; `adbd` over USB gadget (ConfigFS `ffs.adb`); `androidboot.selinux=permissive`; serial/`pstore` for logs | Boot 1 (FIRST-BOOT.md), eMMC, PM6125 regulators, USB peripheral (STATUS step 1) | M | **high** (first boot of the kernel itself is not done; ABL, TZ-protected GPIOs, framebuffer format are the guesses) |
| M2 | Android userspace up, no display (**reached**, #172, section 14: stable system_server, boot_completed) | `zygote`, `system_server` up, `adb logcat` clean-ish, software keymint, no health, fake battery | M1 + `CONFIG_*` Android base (binder, eBPF, f2fs/erofs, zram, memcg) | M | medium (kernel config mismatches surface here) |
| M3 | **SurfaceFlinger on drm_hwcomposer** | MDSS/DPU/DSI + panel driver, hwc3 drm service, minigbm, software GLES; boot animation on the panel | Display (STATUS step 2), both panel drivers | L | **high** (DPU property handling, vsync/present fences, UBWC off) |
| M4 | Input: touch + buttons (**reached**, #176, section 15: owner tapped, swiped, pressed the keys on 2026-12-05) | FocalTech then Himax SPI drivers, gpio keys, pwrkey; enforce SELinux begins | Touch drivers (STATUS step 3; hand-off item 1) | M | medium |
| M5 | GPU: Mesa freedreno GLES (**reached**, #180, section 16: SurfaceFlinger and HWUI on the A610) | Mesa meson build for Android, prebuilts, `ro.hardware.egl=mesa`; Vulkan optional | GPU node, SMMU, ZAP firmware, interconnect (STATUS step 4; hand-off items 2-3) | L | **high** (A610 renders under Mesa, see the GPU row in SM6125-STATUS.md) |
| M6 | Charging and battery | Health HAL on a real battery | PMI632 driver reports the battery since #302 (cable-in passed on p302w; see SM6125-STATUS.md); charging from Android is off and untested; QG fuel gauge driver missing (STATUS step 7; item 4) | L-XL (kernel) | high |
| M7 | Connectivity: Bluetooth, Wi-Fi | hci_qca BT, ath10k Wi-Fi, wpa_supplicant, `rmtfs`/`tqftpserv`/`qrtr-ns`, modem firmware | Modem remoteproc, smp2p/glink (STATUS step 5; item 2) | L | high (Wi-Fi depends on modem boot) |
| M8 | Audio (M8a **reached**, #189, section 20: framework playback to the speaker amp, framework capture path; mics, earpiece, headset in M8b) | AIDL audio HAL with tinyalsa, speaker, headset, then mic | ADSP + q6 + cs48l32/cs35l41 machine driver (STATUS step 6) | XL | **very high** (no machine driver; Motorola DSP firmware) |
| M9 | Mobile data and SMS | Clean-room RIL (QMI NAS/WDS/UIM/WMS) from `~/qcom-open-daemons`, IPA/rmnet, `radio` AIDL | IPA, modem (M7) | XL | very high |
| M10 | Fingerprint (Route A) and hardware KeyMint | Out-of-tree `qseecom` driver + dma-heap, fingerprint AIDL HAL, keymaster64 over Route A | `qseecom` patch, SPI fpc node, TZ app-load (#130) | L | high (enrolment needs the TrustZone Gatekeeper and its RPMB writes; no weak-unlock fallback) |
| M11 | Calls, IMS, GNSS, polish | Voice/IMS, LOC/GNSS HAL, NFC, vibrator, lights, cpufreq/thermal, suspend | voice audio path, tsens, cpufreq, idle states | XL | very high (2G CS calls work, #266/#268; VoLTE/IMS parked, no known open route) |
| M12 | Camera, video codecs | Out of scope for now | CAMSS, Venus (STATUS "Later") | XL | n/a |

Ordering notes:

- M0-M2 are independent of most kernel work and can start now, in parallel
  with hand-off items 1-3. M3 is the first real kernel dependency.
- M5 could have been skipped for a long time (software rendering gives a
  usable-but-slow UI); it was done on 2026-12-05 anyway (section 16).
- A phone without M6 is hard to live with; a phone without M8/M9 is not a phone.
  Realistically the first demonstrable result is "Android 17 UI with touch
  and Wi-Fi", i.e. M0-M5 + M7.

## 10. Biggest risks

1. **Mainline kernel boots** (7.4 final, p74a; see SM6125-STATUS.md). The ABL and
   TZ-protected GPIO ranges were guesses at boot 1, so recheck them on a new kernel base.
2. **Modem/IMS/voice**: Qualcomm userspace assumes `AF_MSM_IPC`; our own RIL is
   a large piece of work; Dutch carriers will need VoLTE once 2G ends (one operator:
   2027-12-01), but VoLTE/IMS is parked (owner, 2026-12-15, #240); no verified open IMS.
3. **Audio**: no machine driver for cs48l32 + cs35l41 + ADSP APR, no call
   audio path in mainline.
4. **A610 graphics**: SurfaceFlinger and HWUI run on the A610 under Mesa freedreno (M5,
   section 16; open items in SM6125-STATUS.md). The Mesa build is out-of-tree
   (`mainline/android/mesa/`), so it is one more thing to maintain.
5. **Battery**: level from the voltage only (#302), no QG driver. Mainline
   doesn't charge, also with the cable in: the battery only goes down
   (`PMI632-CHARGER.md`, "State after #302").
6. **Hardware variants** (CLAUDE.md: the ROM must work for every G8 Plus): two
   touch panels, two fingerprint sensors, SIM variants; each milestone needs a
   statement about what was tested on which variant.
7. **Maintenance cost**: a mainline product tracks `v7.4` plus out-of-tree
   Mesa and RIL; Android 17 monthly merges of AOSP/LineageOS interact with the
   hand-built vendor pieces. Keep it a separate manifest branch; never mix
   with the shipping 4.14 build.

## 11. Open questions to resolve before M0

- Where are the accel/gyro/ALS sensors (I2C or ADSP sensor hub)? Check the
  downstream DT and `#132` notes on sensor HAL registry.
  - **Answered (2026-12-22, desk, from docs):** the ADSP sensor hub. The
    SSC lists the physical sensors on mainline through `hexagonrpcd`,
    the lsm6dso among them; samples are streamed in #225 (S2).
    See SENSORS.md section 0 (#156) and "ssc-stream and the S2 test (#225)".
- Does ABL accept boot header v3/v4 + `vendor_boot` (see FIRST-BOOT.md)?
  - **Partly answered (2026-12-22, desk):** ABL boots header v2 with the
    ramdisk in `boot` and the dtb section filled (FIRST-BOOT.md, "Boot
    image"); every booted image so far is v2, and no image used
    `vendor_boot`. Nothing in docs/mainline tests v3/v4 or `vendor_boot`,
    so that part is **still open**.
- 64-bit only or keep the 32-bit second arch? **Decided in M0: 64-bit
  only** (section 12).
- Does `~/android/doha-24.0/kernel/configs` hold the Android 17 requirements
  fragments for a non-GKI kernel?
  - **Answered (2026-12-22, desk, from docs):** yes for the 6.6 set. The
    24.0 tree has `kernel/configs/v/android-6.6/android-base.config`, the
    newest non-empty one (the 6.12/6.18 files are empty there). Section 12
    "What M1 needs next", item 1, checks it against the mainline `.config`
    (147 lines not set). Whether Android 17 wants more than that file is
    not checked here.
- Is the `qrild`/`libqril` licence compatible with reuse, or do we only read it?
  - **Answered (2026-12-22, desk): Apache-2.0 (Linaro), per-file
    headers.** A shallow clone of `github.com/aospm/qrild` (28a46d8,
    2022-10-06) and `github.com/aospm/libqril` (74b00df, 2022-10-06) has no
    top-level LICENSE file, but the source files carry
    "Copyright (C) 2022, Linaro Ltd. / Licensed under the Apache License,
    Version 2.0" headers (21 files). Exceptions in libqril: `q_log.c` and
    `lib/q_log.h` are "Copyright (c) 2020 rxi" (rxi's log.c, MIT upstream;
    check the header text before reuse), `timespec.c`/`timespec.h` carry a
    public-domain (Unlicense-style) notice, and ten headers plus
    `qmi_tlv.c` have no licence line at all (treat those as unlicensed:
    design reference only). So reuse of the Apache-2.0 files is possible
    with attribution and the NOTICE rules of Apache-2.0; nothing has been
    copied so far. (An earlier check of the GitHub page listings missed
    the per-file headers.)
- Do we ship software rendering if A610 Mesa is not ready?
  - **Answered (2026-12-22, desk, from docs):** no. Mesa freedreno on the
    A610 reached the M5 gate on 2026-12-05 (section 16, "Verified
    (unattended, m5-180b)"). Software EGL (SwiftShader, llvmpipe) was only
    the fallback if A610 GLES failed (section 4, Mesa freedreno / turnip for
    A610) and the M0-M2 stand-in. GPU-ISP.md is about the camera software
    ISP, not rendering, so it does not answer this question.

## 12. M0: the product skeleton (#158)

Built 2026-12-04, not booted (M0 needs no hardware). Result: `boot.img`
with the mainline kernel and the retrofit super images build from the
new product with AOSP generic HALs only.

### Where things live

- **Device tree:** `mainline/android/device/motorola/amogus_doha_mainline/`
  in this repo, not in doha-lineage. It is not a release product, it
  changes together with the mainline kernel and its docs, and doha-lineage's
  `build.sh` patches and pins are for the 4.14 product. Files:
  `AndroidProducts.mk`, `lineage_amogus_doha_mainline.mk`, `device.mk`,
  `BoardConfig.mk`, `manifest.xml`, `rootdir/{fstab.doha,init.doha.rc,ueventd.doha.rc}`,
  `sepolicy/vendor/` (empty).
- **Source tree:** `~/android/doha-24.0-mainline`, a `cp -a --reflink=always`
  copy of `~/android/doha-24.0` (the doha-lineage `lineage-24.0` pins, with
  its patches applied) including its `out/`, so Soong and ninja reuse
  what the 4.14 build already compiled. No manifest of its own yet: the
  product only adds files, so a separate manifest branch can wait until a
  milestone needs a changed or extra project (Mesa prebuilts in M5,
  `rmtfs`/`tqftpserv` in M7).
- **Build:** `mainline/android/build.sh [tree|sync|build|all]`.
  **Guards (#87, `mainline/android/build-guards.sh`):** `tree`, `sync` and
  `build` refuse (exit 2, nothing started or killed) when `docker ps` fails
  (daemon down), any `*-build` container runs, or a host `soong_ui`, `repo sync` or `ninja` process exists.
  `build` and `tree` also refuse
  below `DOHA_MIN_FREE_GB` (default 30) free on the filesystem of `OUTDIR`
  and `TREE` (a finished image dir is ~1.4G; the build's `out/` growth is
  what needs the room). Images are written to `$OUTDIR/.$NAME.partial` and
  renamed to `$NAME` only after the build and `SHA256SUMS` succeeded; a
  failed or Ctrl-C'd run removes its own `.partial`, a `kill -9` leaves it
  and the next run of that NAME refuses until it is removed by hand. Selftest
  with fake docker, pgrep and df: `mainline/android/container-build-selftest.sh`.
  `sync` copies the device tree into the source tree with `rsync --delete`
  and writes `device/motorola/amogus_doha_mainline-kernel/`: `Image.gz-dtb`
  and `dtbs/sm6125-motorola-doha.dtb` from `$KOUT` (the output of
  `mainline/build.sh config kernel`; since M1 with `ANDROID=1`, default `~/android/doha-mainline-kernel-out-m1`), and `kernel.mk` with the command line
  from `mainline/cmdline-doha.txt` (without `ADB_KEY` changed so that no kernel
  text shows on the display, section 37) plus `CMDLINE_EXTRA`, the kernel release
  and the `Image.gz` hash. It also runs the Rust unit tests of
  `qcom-open-daemons` at its pinned commit (#358), with cargo and the
  `libc` crate of the source tree, and stops if one fails (log
  `$LOGDIR/$NAME-cargo-test.log`). `build` runs `breakfast amogus_doha_mainline
  userdebug; m bootimage target-files-package` in the container
  `doha-mainline-build` (same image as `test-build.sh`, ccache shared with
  the 4.14 build in `~/android/ccache/doha`, whose size setting it leaves
  alone), checks that every HAL `device.mk` lists was installed
  (`ALLOW_MISSING_DEPENDENCIES` would hide a dropped one), then
  `build_super_image.py` on the target files. Images land in
  `~/doha/mainline/android/$NAME/` with `SHA256SUMS`, `misc_info.txt`,
  `dynamic_partitions_info.txt` and `system-build.prop`. `ADB_KEY=...`
  (for `sync` and `build`) adds a trusted adb key through `vendor/extra`,
  as doha-lineage does (#64): `$NAME` gets `-adbkey`, the build number
  starts with `adbkey.`, and the script checks the key is in a keyed
  build and absent from an unkeyed one. Such a build is for testing only.
- **Build rule:** CLAUDE.md says builds come from doha-lineage only.
  That rule is about the LineageOS and /e/ releases; this is a bring-up
  build that, like `mainline/build.sh` for the kernel, lives with the
  mainline work. Moving the product to a doha-lineage branch
  (`lineage-24.0-mainline`) is the natural step once it is meant to be
  released; owner's call.

### Decisions

- **64-bit only.** `core_64_bit_only.mk`, no `TARGET_2ND_ARCH`, zygote64
  only. Reasons: nothing on the vendor side needs 32-bit any more (the
  32-bit vendor blobs were the reason for it on 4.14); Mesa (M5) then
  needs one meson build instead of two; no zygote32 preload saves RAM on
  a 4 GB phone and space in `system`; Google Play has required 64-bit
  code in apps since 2019 and Android itself ships 64-bit-only devices
  (Pixel 7 and later). Cost: apps with 32-bit-only native code won't
  install (rare, mostly old games). The CPUs (Kryo 260, semi-custom Cortex-A73/A53: Qualcomm's SDM665 page and WikiChip, see CAMERA.md section 6)
  can still run AArch32, so going back is a BoardConfig change plus a
  32-bit Mesa build, not a dead end.
- **Retrofit dynamic partitions, no new partition table.** doha has no
  `super`: the GPT has `system_a/b` (3238002688 bytes) and `vendor_a/b`
  (620756992). `PRODUCT_RETROFIT_DYNAMIC_PARTITIONS` makes each slot's
  `system_<slot>` + `vendor_<slot>` one 3858759680-byte super (LP metadata
  at the start of `system_<slot>`, `androidboot.super_partition=system`
  on the command line, added by the build), holding `system`,
  `system_ext`, `product` and `vendor` (EROFS; after p1261 only
  `vendor`, the others ext4, GAPPS.md) in group
  `doha_dynamic_partitions` (super minus 4 MiB). No GPT change, and the
  other slot's `boot`/`system`/`vendor` keep the 4.14 LineageOS (not
  `/data` and `/metadata`, which both slots share: see "What M1 needs
  next"). The build refuses
  retrofit with `PRODUCT_SHIPPING_API_LEVEL` >= 29, so the product sets
  28, which is doha's real launch level (Android 9); the 4.14 product
  says 29. The output is a pair of split images, `super_system.img` (for
  `system_<slot>`) and `super_vendor.img` (for `vendor_<slot>`), not one
  `super.img`.
- **Kernel and boot image** exactly as `mainline/build.sh` packs the
  images that booted on hardware (BOOT6.md): header v2, page 4096, base
  0, offsets kernel 0x8000 / ramdisk 0x1000000 / tags 0x100 / dtb
  0x1f00000, `Image.gz` with the DTB appended plus the DTB in the dtb
  section. The ramdisk is Android's first-stage ramdisk instead of our
  test init. No recovery (since #1080 there is one: `RECOVERY.md`), no `dtbo` (the
  bootloader keeps applying the dtbo partition's overlay, as in all
  mainline test boots), no kernel modules.
- **Command line** adds `androidboot.hardware=doha` (the bootloader
  sends no `androidboot.hardware`; init finds `fstab.doha` and
  `init.doha.rc` by it), `androidboot.boot_devices=soc@0/4744000.mmc`
  (the eMMC's mainline device path; 4.14 used `soc/4744000.sdhci`) and
  `androidboot.selinux=permissive`. The bootloader also appends
  `skip_initramfs root=PARTUUID=... init=/init` (seen in the boot 11
  logs); mainline Linux ignores `skip_initramfs`, so the ramdisk still
  runs.
- **HALs**, all built from source: boot control
  `android.hardware.boot-service.qti` (hardware/qcom-caf/bootctrl:
  Motorola's bootloader keeps slot state in GPT attributes, which AOSP's
  default boot HAL doesn't write), health, power, USB and USB gadget
  "example" services, non-secure (software) KeyMint and Gatekeeper,
  drm_hwcomposer (HWC3 APEX) and minigbm (AIDL allocator + stable-C
  mapper, `msm` backend). Graphics rendering is software: ANGLE
  (`ro.hardware.egl=angle`) on SwiftShader Vulkan (`vulkan.pastel`), as
  Cuttlefish does (replaced by Mesa freedreno in M5, section 16). No audio, sensors, Wi-Fi, Bluetooth, RIL, camera,
  lights or vibrator HAL yet.
- **VINTF** target level 202604 (Android 17's FCM): every HAL above is
  current AIDL, so no older level is needed.
- **SELinux:** permissive by command line; the policy is in section 24.
- **AVB off** (`BOARD_AVB_ENABLE := false`, no `avb` flags in the
  fstab): no vbmeta image, no dm-verity during bring-up.
- **fstab.doha:** the four logical partitions with `first_stage_mount`;
  `/metadata` ext4; `/data` f2fs with software FBE
  (`aes-256-xts:aes-256-cts:v2`, no `inlinecrypt`, no metadata
  encryption, which needs Android's `dm-default-key`), no encryption at all
  after p1261 (#1093); zram swap; SD
  card on `soc@0/4784000.mmc`.
- **init.doha.rc:** `mount_all --early/--late`, `swapon_all`, and a
  ConfigFS USB gadget (UDC `4e00000.usb`): `ffs.adb` for M1's adb, plus
  the USB modes of section 23 (#254): `ffs.mtp`, `ffs.ptp`, `ncm.gs6`.
  No `mtp.gs0`/`ptp.gs1`: those gadget functions exist only in Android's
  kernel; MTP on mainline is FunctionFS.
- **drm_hwcomposer** gets no `vendor.hwc.drm.device`: with
  `msm.separate_gpu_kms=1` the GPU and the display are two DRM devices
  and probe order decides which one is `card0`, so it is left to pick
  the card with KMS resources (check `/sys/class/drm` in M3).

### Build result

Build `m0-158c` (`~/doha/mainline/android/m0-158c/`, with `SHA256SUMS`),
kernel `7.4.0-rc5-doha+` from `~/android/doha-mainline-kernel-out`
(`Image.gz` sha256 `7ffca502...`). First build 28 min (Soong analysis
plus everything the 4.14 `out/` didn't have), a rebuild after a
`device.mk` change 5 min, the review-fix rebuild 2 min. Builds `m0-158a` (no Gatekeeper) and `m0-158b` were superseded and deleted.

| Image | Size |
|---|---|
| `boot.img` | 15695872 bytes (15.0 MiB, 23% of the 64 MiB `boot_<slot>`) |
| `super_system.img` (sparse) | 1243120000 bytes; holds all four logical partitions |
| `super_vendor.img` (sparse) | 40 bytes: LP leaves `vendor_<slot>` empty, since everything fits in `system_<slot>` |
| logical `system` (EROFS) | 602648576 bytes (574.7 MiB) |
| logical `system_ext` | 259575808 (247.6 MiB) |
| logical `product` | 343207936 (327.3 MiB) |
| logical `vendor` | 37421056 (35.7 MiB) |

Together 1185 MiB of the 3676 MiB group, so there is room for GApps
(MindTheGapps) and Mesa later.

Checked in the output:
- `unpack_bootimg`: header v2, page 4096, the offsets above; the kernel
  is byte-identical to `Image.gz-dtb` and the dtb section to
  `sm6125-motorola-doha.dtb`; command line `<cmdline-doha.txt>
  msm.separate_gpu_kms=1 androidboot.hardware=doha
  androidboot.boot_devices=soc@0/4744000.mmc androidboot.selinux=permissive
  androidboot.super_partition=system`. The ramdisk has first-stage
  `/init` and `/fstab.doha`.
- `lpdump` of `super_system.img`: metadata for 2 slots, partitions
  `system_a`, `system_ext_a`, `product_a`, `vendor_a` in group
  `doha_dynamic_partitions_a`, all extents on block device `system_a`.
  The metadata is written with `--auto-slot-suffixing` (retrofit A/B):
  `lpdump --slot=1` shows the same layout as `system_b`, `vendor_b`
  etc., so the two split images can be flashed to either slot's
  `system`/`vendor`.
- `system/build.prop`: `ro.system.product.cpu.abilist=arm64-v8a`,
  empty `abilist32`, `ro.zygote=zygote64`, no `system/lib`;
  `ro.product.first_api_level=28`, `ro.build.type=userdebug`,
  `ro.hardware.egl=angle`, `ro.hardware.vulkan=pastel`.
- `/vendor/bin/hw`: boot (qti), allocator (minigbm), health, power,
  KeyMint (non-secure), USB, USB gadget; `/vendor/apex`: drm_hwcomposer,
  Gatekeeper (non-secure); `/vendor/lib64/hw`: `mapper.minigbm.so`,
  `vulkan.pastel.so`. The first build missed Gatekeeper:
  `android.hardware.gatekeeper-service.nonsecure` is `installable:
  false` and only ships in its APEX, and with
  `ALLOW_MISSING_DEPENDENCIES` nothing warns about it.
- `rild` and `android.hardware.cas@1.2-service` come along from
  `aosp_base_telephony.mk`; `rild` has no vendor RIL library to load and
  will restart in a loop until M9. Harmless for M1-M2.

Disk: the reflink copy itself took 2 minutes and ~5 GB; after three
builds `btrfs filesystem du` shows ~29 GiB exclusive for
`~/android/doha-24.0-mainline` (the rest, ~324 GiB, is shared with
`~/android/doha-24.0`), and the filesystem went from 196 to 159 GB
free.

### What M1 needs next

M1 is "boot to a shell and adb" with `fastboot boot` (RAM) plus the two
super images written to one slot's `system` and `vendor`, which is a
flash: ask the owner first, and use the slot that doesn't hold the
working LineageOS.

1. **Kernel config.** `mainline/config-doha.fragment` has none of
   Android's requirements yet. Of the 245 `=y` lines in
   `kernel/configs/v/android-6.6/android-base.config` (the newest
   non-empty one in the 24.0 tree; the 6.12/6.18 files are empty there),
   147 aren't set in the current mainline `.config`, among them
   `ANDROID_BINDER_IPC`/`ANDROID_BINDERFS`, `SECURITY_SELINUX`,
   `FS_ENCRYPTION`, `FS_VERITY`, `FUSE_FS`, `PSI`, `DM_VERITY`,
   `DM_SNAPSHOT`, and most netfilter/xt matches that netd needs. Add as
   well what this product's fstab needs: `EROFS_FS=y`, `F2FS_FS=y`
   (+ `F2FS_FS_SECURITY`, quota), `BLK_DEV_DM=y` (it is `m` now; first
   stage needs dm-linear built in), `ZRAM`, `USB_CONFIGFS_F_FS`,
   `USERFAULTFD`. Some base options are Android-kernel-only and don't
   exist upstream (`ASHMEM`, `DM_DEFAULT_KEY`, `CPU_FREQ_TIMES`,
   `UID_SYS_STATS`, `NETFILTER_XT_MATCH_QUOTA2`); Android 17 copes
   without them (memfd instead of ashmem) or degrades (**guess**: check
   netd's quota2 fallback).
2. **`/data` and `/metadata` are shared with the 4.14 slot.** The 4.14
   build encrypts `/data` with `v2+inlinecrypt_optimized` and keys from
   the hardware Keymaster; this product uses plain `v2` and software
   KeyMint, so it can't use that `/data`. vold's `init_user0` would fail
   and init would try to reboot into a recovery this product doesn't
   have. For M1: format `userdata` and `metadata` before the first
   mainline boot (the test unit's data has no value, CLAUDE.md; going
   back to 4.14 then needs a wipe too), or boot M1 with `/data` left out
   of the fstab (or a tmpfs) until the rest works.
3. **Flashing the split super images.** Writing `super_system.img` to
   `system_<slot>` and `super_vendor.img` to `vendor_<slot>` with the
   bootloader's `fastboot flash` should work (Android sparse images, LP
   metadata included), but is untested; Motorola's fastboot may limit
   the sparse chunk size or refuse names. Check with the `doha-flash` skill before trying.
4. **First-stage mount.** Watch for the by-name links
   (`androidboot.boot_devices`), dm-linear and the LP metadata on
   `system_<slot>`.
5. **adb:** build with `ADB_KEY`, check the ConfigFS gadget in
   `init.doha.rc` against the UDC name the running kernel shows
   (`/sys/class/udc`). Until adbd runs, the test init's ACM console is
   gone, so pstore/ramoops (`console-ramoops-0` from LineageOS after the
   reset) is the log path.
6. **Not done here:** no `/data` format test, no boot of `init` second
   stage, no SELinux policy.

## 13. M1: boot to a shell and adb (#170)

**Reached on 2026-12-05** with build `m1-170e`: `adb shell` on the test
unit <test-unit>, Android 17 init on kernel `7.4.0-rc5-doha+`
(`ro.build.fingerprint` `motorola/lineage_amogus_doha_mainline/amogus_doha_mainline:17/.../userdebug/test-keys`,
`ro.boot.slot_suffix=_b`, SELinux permissive, `apexd.status=ready`,
`bpf.progs_loaded=1`, adbd up 68 s after `fastboot boot`). Saved in
`~/doha/mainline/logs/m1-170e-run1/`: `uname.txt`, `getprop.txt`,
`dmesg.txt`, `logcat.txt`, `ps.txt`, `misc.txt` (`/sys/class/drm`,
`/dev/dma_heap`, binderfs, UDC, `/proc/cmdline`).

### Kernel

- `mainline/config-android.fragment` (Android's base requirements,
  merged after `config-doha.fragment`); binder is Rust-only in 7.4
  (`ANDROID_BINDER_IPC_RUST`, needs `CONFIG_RUST=y`), so
  `mainline/build.sh` passes rustc 1.91.1 and bindgen from the AOSP
  prebuilts; `MODVERSIONS=n` (RUST needs it off without GENDWARFKSYMS).
  The full build takes ~3 min, no warnings in our files. The fragment
  is only merged with `ANDROID=1` (the test-init kernel of boots 1-7
  stays as it was), into its own output
  `KOUT=~/android/doha-mainline-kernel-out-m1` (kernel tree branch
  `doha`, patches 0001-0044); `config` stops if the Rust binder didn't
  make it into `.config` (missing rustc/bindgen), and
  `mainline/android/build.sh sync` refuses a `KOUT` without it. Symbols that don't exist
  upstream (ASHMEM, DM_DEFAULT_KEY, CPU_FREQ_TIMES, UID_SYS_STATS,
  xt_quota2) and what Android does without them: research note for #159.
- Found on hardware: `CPUSETS_V1=y` (cgroups.json mounts cpuset as
  cgroup v1; since 6.12 that is its own option and android-base.config
  doesn't list it, GKI's defconfig does); `UCLAMP_TASK(_GROUP)` as GKI.
- From the M2 research, built into `m1-170e`: `DMABUF_HEAPS_SYSTEM=y`
  and `DMABUF_HEAPS_CMA=y` (=m in arm64 defconfig; `/dev/dma_heap/system`
  now exists), `FTRACE`/`TRACING`/`EVENT_TRACING`/`BPF_EVENTS`.

### Product changes the boot needed

- `sys.use_memfd=true` as a system property (`PRODUCT_SYSTEM_PROPERTIES`):
  no ashmem upstream, and libcutils otherwise only uses memfd at vendor
  API level >= 202604, ours is 28. Set from `init.doha.rc` up to
  `m1-170e`; moved because vendor_init may not set this
  `system_restricted_prop` once SELinux enforces.
- `init.doha.rc` bring-up timer `doha_timeout`: with
  `androidboot.doha.timeout=<s>` on the command line it reboots after
  that long (verified: "Reboot start, reason: reboot,doha-timeout" at
  613 s, then LineageOS). `adb shell setprop debug.doha.timeout_stop 1`
  stops it (`stop doha_timeout` would need root).
  Since #212 the timer is `/vendor/bin/doha_timeout.sh`: the old
  `sleep` used CLOCK_MONOTONIC and never fired once the phone sat in
  s2idle (#195: hung suspended, USB dead). The script takes its
  deadline from `/proc/uptime` (CLOCK_BOOTTIME, counts suspend), arms
  the PM6125 RTC alarm (`/sys/class/rtc/rtc0/wakealarm`, `+<remaining>`;
  relative to rtc0's own counter, so the offset-based time of #201
  doesn't matter) and blocks in a read of `/dev/rtc0`, which returns
  from the alarm interrupt. It then takes a kernel wakelock
  (`/sys/power/wake_lock`) before Android can suspend again and
  reboots. A polling `sleep` would not do: its monotonic time doesn't
  pass while suspended, so after the wake it would still be sleeping
  when Android suspends again. Without a usable RTC alarm it falls back
  to polling every 5 s (only an awake phone then reboots in time). The
  stop property makes init disarm the alarm and stop the service. Runs
  as root in `u:r:su:s0` (permissive product, no
  sepolicy added). **Verified 2026-12-13** (image `t212a`, kernel
  build `doha-mainline-kernel-out-201`, `androidboot.doha.timeout=300`,
  log `~/doha/mainline/logs/t212a-run1`): after boot `wakealarm` held
  the deadline (~313 s) and `dd` waited on `/dev/rtc0`; with the
  `doha_bringup` wakelock released and the screen off, Android entered
  s2idle at 164 s (USB dropped, #195), the alarm woke it at 314 s and
  init logged "Reboot start, reason: reboot,doha-timeout" at 314.8 s;
  LineageOS came up and pstore held the run's console. Second boot of
  the same image: `setprop debug.doha.timeout_stop 1` at 58 s left
  `wakealarm` empty and the service stopped, and the phone was still
  in the mainline product at 358 s (kept awake).
- `/vendor/etc/cgroups.json` marks `schedtune` Optional: first API level
  28 makes libprocessgroup load `cgroups_28.json`, whose schedtune
  controller is required and only exists in Android's 4.x kernels.
- `OVERRIDE_PRODUCT_COMPRESSED_APEX := false`: Android 17's apexd mounts
  every APEX in its bootstrap step when init uses a single mount
  namespace (`ro.init.mnt_ns.count=1`, "mount_before_data"), before
  `/data` exists to decompress `.capex` files into. 28 compressed APEXes
  (tethering, adbd, art, ...) stayed inactive, the platform's
  `/system/bin/false` bpfloader ran and init rebooted with
  `netbpfload-missing`. The 4.14 product turns compression off as well.

### Runs

| Build | Result | Cause / fix |
|---|---|---|
| `m1-170b` | first-stage mount of `system_b`'s retrofit super OK, second stage starts, reboot after 18 s | `SetupCgroups`: no cpuset v1 -> every service fails, `apexd-bootstrap` has `reboot_on_failure` -> `CPUSETS_V1` |
| `m1-170c` | same place | schedtune from `cgroups_28.json` -> vendor `cgroups.json` |
| `m1-170d` | `/data` formatted (f2fs, software FBE v2), vold, keystore2, KeyMint up; reboot at 30 s | `netbpfload-missing` (compressed APEXes) -> uncompressed |
| `m1-170e` | **adb shell** | - |
| `m1-170f` | **adb shell** after 72 s (review fixes: `sys.use_memfd` as a system property, timer stop by `debug.doha.timeout_stop`) | - |

Each run's logs: `~/doha/mainline/logs/m1-170*` (console-ramoops from
LineageOS for the failed ones). Everything before the reboot is in
`console-ramoops-0`; the 256 KiB ring holds the whole boot to ~35 s with
`ignore_loglevel`.

### How the test boot works (verified)

- Slot A holds LineageOS 24.0 (`24-20261201`, adbkey build, active,
  successful). The split super images are flashed to `system_b`
  (`super_system.img`, sparse, fastboot sends it in two chunks, 34 s) and
  `vendor_b` (`super_vendor.img`, empty); `boot_b` is untouched (still
  the old 4.14 boot), so **slot B doesn't boot by itself any more**; it
  is never made active.
- The mainline boot.img is only `fastboot boot`ed, with
  `androidboot.slot_suffix=_b` in its own command line. init and fs_mgr
  take the first value (ours comes before the bootloader's
  `androidboot.slot_suffix=_a`: "Init cannot set 'ro.boot.slot_suffix'
  to '_a'" in the log), so first-stage mount uses `system_b`. The active
  slot stays A: every plain reset (init's fatal reboots, the timer, a
  panic) lands in LineageOS (since #176 a reboot with reason
  `bootloader` or `recovery` goes to fastboot or LineageOS recovery
  instead, section 15), where `/sys/fs/pstore/console-ramoops-0` and
  `pmsg-ramoops-0` (logcat) keep the mainline boot. The 4.14 shell can
  read both without root.
- `/data`: `fastboot erase userdata` before each mainline boot; the
  product formats it (formattable, f2fs, software FBE). LineageOS can't
  use that `/data` (hardware Keymaster, inlinecrypt), so erase it again
  before going back. **`/metadata` can't be erased or flashed from
  fastboot** on this bootloader ("Permission denied"); it kept the
  4.14's ext4 and both systems mounted it without trouble.
- Commands, all unattended. Kernel: `ANDROID=1
  KOUT=~/android/doha-mainline-kernel-out-m1 mainline/build.sh config`,
  then the same with `kernel`. Android: `ADB_KEY=~/.android/adbkey.pub
  CMDLINE_EXTRA="msm.separate_gpu_kms=1 androidboot.slot_suffix=_b
  androidboot.doha.timeout=600" NAME=m1-170f mainline/android/build.sh sync`,
  then the same with `build` (one action per call; `KOUT` defaults to the
  `-m1` output). Boot: `mainline/android/test-boot.sh run
  ~/doha/mainline/android/<name>-adbkey <run> [super]` (erases userdata,
  flashes slot B with `super`, `fastboot boot`s, then saves adb output
  if the mainline product answers, or pstore from LineageOS if not;
  then it exits 5, so a failed mainline boot never counts as passed).
  Before touching the phone `run`, `restart` and `boot-fresh` refuse a
  boot.img without `androidboot.slot_suffix=_b` (or with another
  slot_suffix), a missing super image, a run name outside
  `[A-Za-z0-9._-]+`, and an image without the bring-up timer
  `androidboot.doha.timeout=` unless `--attended` is given (only when
  the owner watches the phone, #232). After the erase, a failure or
  Ctrl-C prints "PHONE WIPED" with the recovery step;
  back to LineageOS: `mainline/android/test-boot.sh back`, then the
  CLAUDE.md mobile-data steps.
  **Data encryption policy after a return**: once a run went back to
  LineageOS (`back`, or `doha_return.sh`, which wipes userdata), LineageOS
  boots and sets its own `/data` encryption policy, and a later `fastboot
  boot` of the mainline image on that `/data` lands in recovery. Do
  `fastboot erase userdata` first: `test-boot.sh boot-fresh <imagedir>`
  does that and then boots. `test-boot.sh restart <imagedir>` keeps `/data`
  and is only for restarts inside one mainline run (not after a return). `adb reboot bootloader` from the mainline product
  ended in LineageOS before #176 (no reboot mode without the qcom-pon
  module), so the script went through LineageOS to reach fastboot; since
  #176 it reaches fastboot directly (section 15).

### State of the running system (m1-170e, for M2/M3)

- `/sys/class/drm`: `card0` (GPU), `card1` with `card1-DSI-1` and
  `card1-Writeback-1` (display), `renderD128`. UDC `4e00000.usb`, the
  ConfigFS gadget in `init.doha.rc` works as written.
- **surfaceflinger aborts** ("Failed to create a valid texture ... format:1"
  after "surfaceflinger: Mapping failed": gralloc/minigbm buffer mapping),
  drm_hwcomposer logs "Failed to get display bounds for d=0"; zygote
  restarts with it, so `sys.boot_completed` never comes. audioserver
  segfaults in `AudioFlinger::onFirstRef()` (no audio HAL). Both are
  M2/M3 work, not M1.
- `adb root` is refused: LineageOS's `adbroot_service` is off on a fresh
  `/data` ("ADB Root access is disabled by system setting";
  `persist.sys.root_access=3` doesn't change that). Not needed for M1;
  later milestones may want it enabled in the product.
- No RTC time: `date` said 1970 at boot (the PM6125 RTC is read-only
  and counts from PMIC power-on). Fixed by #201, see "Wall clock across
  reboots (#201)" below.

### Wall clock across reboots (#201)

The PM6125 RTC is read-only for Linux, so it counts from PMIC power-on
and the clock reads 1970 at boot. No PMIC/SDAM writes (owner decision);
`rootdir/doha_rtc.sh` keeps `offset = wall - rtc0/since_epoch` in
`/data/vendor/doha/rtc_offset` (`offset rtc wall`). `restore` runs at
`post-fs-data` (DE storage, before unlock) and sets the clock to
RTC + offset; the `doha_rtc` service saves every 30 s when the offset
moved by more than 2 s (NITZ, NTP, user), and `on shutdown` saves once.
Guards: nothing earlier than `ro.vendor.build.date.utc` is saved or restored; if
the RTC count went backwards (PMIC lost power) the saved wall time is
used instead of the offset. Mainline product only. Untested on hardware
until the r201b run (needs a plain `fastboot boot`, which keeps /data).

### Plain `timeout N` without `-k` in `mainline/android/*.sh` (#256, backlog 940)

Toybox `timeout` supports `-k DURATION` (KILL if the child still runs that
long after the first signal; `external/toybox/toys/other/timeout.c`, read
2026-12-24, no phone used), so `timeout -k 2 N cmd` works on the phone and
the host alike. Plain `timeout N cmd` sends only TERM: a child that ignores
it (adb has been seen to) keeps the script blocked. Classification of the
calls left on origin/master (2026-12-24; p1223e-check.sh 316/1067 are PR 905):

| Where | Side | Wraps | TERM-ignoring child can hang it? | Verdict |
|---|---|---|---|---|
| p1223e-check.sh 358-367, 434, 435, 455, 456, 484, 488, 504; sleep-check.sh 875, 879, 957, 958, 984, 1009, 1019, 1025, 1033, 1035, 1036 | host | `adb` client (shell, pull, connect, tcpip, wait-for-device) | yes, a hung adb ignoring TERM blocks the run | `-k 2` added (21 calls) |
| p1223e-check.sh 340 | host | `ping -c1` | no, ping dies on TERM and has `-W3` | left |
| emergency-check.sh 171, discharge-run.sh 368, test-boot.sh 857, test/simswap-251.sh 109/216, tests/doha-usb-bind-selftest.sh 52, tests/doha-wifi-hal-selftest.sh 41, wifi-selftest.sh 103/286/336/364/405/407/412/471 | host | a script under selftest with fake adb, in a temp dir | only if the script under test traps TERM; none does except wifi-selftest 286, which traps INT and HUP only | left |
| rootdir/test/doha_return.sh 412 | phone | `sh "$0"`, a log copy of 5 s | a child stuck in D state survives KILL as well, so `-k` gains nothing | left |
| thermal-load-check.sh 82 | phone | `taskset ... sh -c 'while :; do :; done'` | no, a busy loop dies on TERM | left |

Counts: 21 adb calls (changed), 1 ping, 14 host selftest wrappers, 2 phone
side (left). The other grep hits (`gnss-fix-check.sh` 440, `--timeout`
options, echo and comment text) are not `timeout(1)` calls.

### Shell arithmetic on the phone is 32-bit (#256)

Checked 2026-12-24 on the test unit (LineageOS, read-only adb):
`/system/bin/sh` and `/vendor/bin/sh` (mksh) do 32-bit signed
arithmetic. `echo $((3155760000))` prints -1139207296,
`$((1766000000+3155760000))` prints 626792704, and `[ 3000000000 -gt 1 ]`
is false (`test -gt` is 32-bit too). String compare `[ a \> b ]` works.
Host dash, bash and busybox ash are 64-bit, so a host selftest passes
while the phone wraps (found in review of PR 823).

Rules for phone-side scripts: keep every operand and intermediate within
+-2147483647. Milliseconds since boot wrap after ~24.8 days,
microseconds after ~35 min, epoch plus an offset after 2038. Before any
arithmetic or `test -gt/-lt`, validate the digit count and string-compare
10-digit values against `2147483647` (pattern: `isnum` in
`rootdir/doha_rtc.sh`). A selftest can add a static check that no literal
exceeds 2147483647 (`doha-rtc-selftest.sh`).

More phone facts, measured 2026-12-24 (read-only): `$((0xffffffffffffffff))`
is -1, `$((0x80000000))` is -2147483648, and wide hex keeps only the low 32
bits, so a 16-digit hex word such as `SigIgn` is wrong in `$(( ))` (compare it
as a string). A number with a leading zero is read as octal (`08` is an
arithmetic error): refuse `0?*`. The standard bound for a number that comes
from an argument, env or the phone: 1 to 8 digits (1..99999999), no leading
zero. The init timer rule is stricter: `androidboot.doha.timeout` is taken only
as 60..99999999 without a leading zero, else 1800 s, and a script that checks
the timer must apply the same rule.

Lint (PR 840, `mainline/tests/android-syntax.sh`, run by `run-host-tests.sh`):
in phone-side scripts (shebang `/system/bin/sh`, `/vendor/bin/sh`, `/bin/sh`
or none) it flags, inside `$(( ))` or on a `test` line, a decimal literal over
2147483647, `0x` with more than 8 significant digits, a `*1000` product, and
`date +%s%N` anywhere. A line with `# mksh32-ok: reason` is skipped; give the
reason. Bash files are host-side and not scanned, except the quoted heredocs
that become phone scripts: PR 845 lists them in `PHONE_HEREDOCS`
(`file:DELIM:N`, the N-th `<<'DELIM'` of the file) and lints their bodies with
the same rules. A listed heredoc that no longer exists fails the lint, so the
list cannot rot; add every new phone heredoc to it. Phone scripts built any
other way (`bts_phone_script`, `printf`) are not scanned.

Scripts fixed for this rule (selftests gained boundary cases):
- PR 823 `doha_rtc.sh`: `isnum` (at most 10 digits, 10-digit values string-compared with 2147483647) before any arithmetic; saved numbers bounded.
- PR 827 `doha_battery.sh` (`isint32` on every RTC operand), `doha_spk_prot.sh` (CAL_* readback compared as hex strings).
- PR 835 `doha-adbwifi.sh`: IPv6 groups 1-4 hex digits, `DOHA_ADBWIFI_IDLE` over 5 digits or text falls back to 60.
- PR 836 `audio-check.sh`, `audio-init-check.sh`: gain and volume through `isnum`.
- PR 837 `doha_cycles.sh`, `doha_timeout.sh`, `doha_return.sh`: numbers bounded to 8 digits, MIN/DEFAULT overrides fall back, counter dirs bounded.
- PR 838 `discharge-phone.sh`: init's timer rule; 10+ digit sensor values stop the run.
- PR 839 `bt-s2idle-check.sh` phone half, `c620`: arguments 1..8 digits, init's timer rule.
- PR 840 `wifi-key-check.sh` `ms()`: counts from script start, not from boot.
- PR 842 `thermal-throttle-check.sh`, `wifi-check.sh`, `doha-sensors-run`: 10+ digit values fail closed.
- PR 843 `usb-unbind-check.sh`, `usb-host-check.sh`, `simswap-251.sh`: 1..99999999 (hold 0 allowed), no leading zero.
- PR 846 `wifi-key-check.sh`: cycles 1..999, else rc 2 before any Wi-Fi toggle.
- PR 847 `sleep-check.sh` phone script: minutes at most 6 digits, timer by init's rule.
- PR 850 `doze-check.sh`, `pwrkey-wake-check.sh`, `thermal-load-check.sh`: `DZ_*` seconds 1..99999, timer by init's rule, `THL_*` at most 8 digits.
- PR 860 `thermal-load-check.sh`, `doze-check.sh`: `THL_CPU` 0..30 and the phone-side watchdog fails closed (thermal-load-check.sh); `DZ_LEAD`, `DZ_GRACE`, `DZ_UNPLUG`, `DZ_CI_WAIT` refuse 0 (doze-check.sh).
- PR 864 `bt-profile-check.sh` (`RESTT`), `camera-phone.sh` (capture 1..99), `call-audio.sh` (`TMO`): bounded or default.
- PR 866 `ssr-check.sh` (`SSR_GUARD_S` greater than `SSR_TIMEOUT`, at most 3600), `call-audio.sh` `start` 1..3600, at most 8 digits.

### Regression check (#362)

After every new image, run one command on the booted product to see
whether anything that worked has stopped working, and compare it with
the last good run:

```
mainline/android/test-boot.sh check <run>          # on the running mainline image
mainline/android/test-boot.sh compare <run-a> <run-b> [-v]
```

`check` (script `mainline/android/check.sh`) prints `PASS|FAIL|SKIP item:
detail` per item and saves `check.txt` and `check.tsv` (item, result,
detail) to `~/doha/mainline/logs/<run>/`; exit status 1 on any FAIL. It refuses
to overwrite an existing run (`check.sh run <run> -f` to force; `compare`
refuses a missing or empty file). It runs `adb root`, which restarts adbd
(a few seconds; the script waits and stops with an error if adbd doesn't
return). Every adb call has a timeout. `system_server` counts only
logcat lines since the check started, `avc_denials` reports dmesg and
logcat counts separately, `no_mobile_data` checks `ni{MOBILE ... CONNECTED}`
and addresses on `rmnet_data*`, and the Bluetooth cycle is undone on
INT/TERM/failure (back to the state it started in).
`check` waits up to 180 s for `sys.boot_completed=1` (FAIL only if it never comes); `test-boot.sh run` waits the same before printing "up" (follow-up to #362).
Items: `boot_completed`, `dmesg_clean` (no oops/BUG/panic/GPU hang),
`display`, `touch`, `gles` (freedreno), `wifi` (SKIP without a configured
network), `bluetooth_toggle`, `modem_fw`, `modem_sim` (SKIP without a SIM),
`no_mobile_data`, `audio_card`, `sensors`, `cameras` (1, or 2 when `persist.vendor.doha.camera.rear` is 1), `selinux_mode`,
`avc_denials` (fails only while enforcing), `system_server` (same pid
after 30 s, no restart in logcat; takes about a minute in all). It only
reads, apart from one Bluetooth off/on: no reboot, screen input, sound,
mobile data or RTC alarm, so it is safe on a timer image. `compare` lists
the items whose result changed (`-v` adds changed details, e.g. counts).
First phone run (`p236e-check`): all PASS or SKIP except two script
bugs, fixed afterwards: `cameras` expected 2, but the rear camera is
only exposed with `persist.vendor.doha.camera.rear=1` (default off,
#347), so the image showed 1 (front); the script now expects 1 + rear.
And the `boot_completed` uptime used `cut` options the toybox `cut`
rejects; it is now parsed with shell `read`. The `wifi` and `modem_sim`
SKIPs depend on the unit having no network/SIM.

Showing a deliberate FAIL without changing the phone: set
`CHECK_EXPECT_CAMERAS=3` (any count the phone doesn't have), e.g.
`CHECK_EXPECT_CAMERAS=3 mainline/android/test-boot.sh check <run>`:
`cameras` reports `FAIL ... expected 3`, the exit status is 1, and
`compare <good-run> <run>` lists `cameras PASS -> FAIL`.

## 14. M2: userspace up without display (#172)

**Reached on 2026-12-05** with build `m2-172e`: on kernel
`7.4.0-rc5-doha+`, system_server kept pid 664 from 75 s to 703 s uptime
(10+ minutes, sampled every 30 s by `test-boot.sh watch`), no zygote
restart, `bpf.progs_loaded=1`, and **`sys.boot_completed=1` at ~200 s**.
SurfaceFlinger, audioserver, keystore2, vold and netd ran the whole time;
277 services in `service list`; the only crash loop left is
`com.android.bluetooth` (no Bluetooth HAL). Logs:
`~/doha/mainline/logs/m2-172e-run1/` (`pids.txt`, `getprop.txt`,
`ps.txt`, `dmesg.txt`, `logcat.txt`, `logcat-crash.txt`, `misc.txt`).
Despite the milestone's name the display isn't missing: msm DRM gives a
real connector, so the route was drm_hwcomposer + minigbm on it, not vkms
or the ranchu noop composer.

### What blocked system_server, in order

| Run | Symptom | Cause | Fix |
|---|---|---|---|
| M1 `m1-170f` | surfaceflinger aborts in RenderEngine ("Mapping failed", "Failed to create a valid texture ... format:1"), zygote restarts with it | minigbm's msm backend gives GPU-usage buffers the UBWC modifier, and `msm_bo_map` refuses to CPU-map any buffer with a modifier; SwiftShader needs that mapping | `vendor.minigbm.debug=nocompression` (`device.mk`): every buffer linear |
| `m2-172a` | SF, zygote, system_server up; watchdog kills system_server every ~2 min in `AudioSystem.isMicrophoneMuted` / `setLowRamDevice` | no audio HAL at all (M1: audioserver segfaulted in `AudioFlinger::onFirstRef()`); then with AOSP's example AIDL HAL (`com.android.hardware.audio`) it registered only `IConfig`: it builds its modules from `/vendor/etc/audio_policy_configuration.xml` | ship a 7.0 policy (`rootdir/audio/audio_policy_configuration.xml`) and stub streams (`androidboot.audio.tinyalsa.ignore_output=1 simulate_input=1`, as Cuttlefish) |
| `m2-172b` | policy "invalid", still no `IModule` | the included volume/r_submix XMLs were missing: frameworks/av's `prebuilt_etc` modules are in a Soong namespace and `ALLOW_MISSING_DEPENDENCIES` dropped them silently | `PRODUCT_COPY_FILES` from `frameworks/av/services/audiopolicy/config` |
| `m2-172b` (live) | audioserver waits for `IModule/bluetooth` | the HAL's VINTF fragment declares `default`, `r_submix` and `bluetooth`; audioserver waits for every declared module | include `bluetooth_audio_policy_configuration_7_0.xml` |
| `m2-172b` (live) | `sys.boot_completed=1` at ~300 s, then system_server and SystemUI die of `OutOfMemoryError` (growth limit 16777216) | no `dalvik.vm.heap*`: ART's 16 MB default | `phone-xhdpi-4096-dalvik-heap.mk` (same values as the 4.14 build) |
| `m2-172b` | adb gone 60 s after boot_completed, phone silent until the bring-up timer | screen timeout -> Android suspends, dwc3 doesn't survive it (below) | kernel wakelock in `init.doha.rc` |
| `m2-172e` | **stable**: one system_server pid for 10+ minutes, boot_completed | - | - |

The two "live" fixes were tried on the running `m2-172b` before building
them: as root, `/vendor/etc` copied to `/data/local/tmp/vetc`, the
missing XMLs added, `mount --bind` over `/vendor/etc`, the audio HAL and
audioserver restarted; then the six `dalvik.vm.heap*` values set with
`setprop` and `stop; start`. Logs: `~/doha/mainline/logs/m2-172a-run1`,
`m2-172b-run1`, `m2-172b-live` (boot_completed), `m2-172b-live2`
(pids after the heap fix, until the phone dropped off).

Also in this ticket:
- `TARGET_REQUIRES_HIDL_CAS_HAL := false`: base_vendor.mk adds the HIDL
  CAS service for shipping API <= 33; without hwservicemanager it aborted
  every 5 s.
- Userdata wipe before the return to LineageOS (#215): LineageOS hangs
  on its boot animation over mainline's `/data` (f2fs with
  `fileencryption` v2 and `checkpoint=fs`), so the timer used to need
  the owner for `fastboot erase userdata`. `/vendor/bin/doha_return.sh
  [reason]` now zeroes the first 64 MiB of `/dev/block/by-name/userdata`
  (both f2fs superblocks, checkpoints, start of the metadata), syncs and
  does a normal reboot (pstore survives); `formattable` in LineageOS'
  fstab then formats it, as after `fastboot erase userdata`. `/metadata`
  is not touched (fastboot doesn't either; no `metadata_encryption` in
  either fstab). The timer calls it; test scripts run as root call it at
  the end, or a shell sets `debug.doha.return=1` (service `doha_return`).
  SELinux: the services use `seclabel u:r:su:s0` like `doha_timeout`
  and the image is permissive, so no policy was added (since #231 they
  are in `rootdir/test/`, installed in keyed builds only, section 24). Not covered: a
  hang so hard the timer can't run. Untested on hardware until t215a.
  Calling it from a plain `adb shell` (uid 2000) fails (p1215c, #254):
  no wake lock, no write to /dev/kmsg, no read of the block device.
  **Since #232 `test-boot.sh return <run>` is the end of a run when the
  host is attached:** it runs `doha_return.sh <run> -tobootloader` (needs
  root; `adb root` is done first; on another image it refuses at once
  with exit 4, adb not answering is exit 5), waits for fastboot (5 min,
  else "stuck, owner needed", exit 3; also when `doha_return.sh` ended
  and the phone is still in Android a minute later), checks that slot A
  is active, then the HOST does `fastboot erase userdata` and
  `fastboot reboot`, waits for LineageOS adb and prints data_verdict plus
  the mobile-data reminder (selftest `tests/return-host-selftest.sh`).
  Reason: the 7.4 kernel writes f2fs superblocks back during a plain
  reboot, so the wipe inside `doha_return.sh` does not survive it
  (#232, p1223j/k). **The unattended return (timer, plain
  `doha_return.sh`, `debug.doha.return=1`) goes through LineageOS
  recovery since #232 option A** (owner, comment 16632; PR
  `return-bcb-232`, **untested on the phone**): see "Return through
  recovery (misc BCB, #232 A)" below. Without a host, use `adb shell setprop debug.doha.return
  1` (init starts the root service; works unrooted), or `adb root`
  first and then `adb shell /vendor/bin/doha_return.sh reason`.
  **p1223i-1 "return hang" was not a hang in `doha_return` (verdict
  2026-12-22, backlog 557, #87/#232):** most likely a finished wipe plus
  reset into LineageOS stuck on its boot animation, as in p1223g-1 (see
  SLEEP.md "Recovery after a lost phone", "p1223i-1 verdict"). Evidence:
  the host saw `USB disconnect` 9 s after the start of the return (19:25:21
  to 19:25:30), the time a normal reboot takes, and no re-enumeration
  until the owner forced fastboot at 19:40:35 (host dmesg, not ~19:50); a
  mainline kernel hung in `sync()` keeps its USB gadget up. After
  `fastboot erase userdata` (0.2 s) LineageOS came up on USB at 19:41:12.
  Not proven: pstore was gone and nobody saw the screen.
  **Slow return in p1223f-1 (2026-12-22, #87):** the return took ~5
  minutes instead of ~1. The wipe and its readback were fine (no
  "did not stick" line), but init's `sync() before umount` (315.65 s)
  never returned; the 300 s reboot monitor ran Emergency Sync every 30 s
  and then forced a crash-reset at 613 s (pstore `p1223f-1/pstore-end.txt`;
  no stack, llkd sets `khungtask.enable=0`). Every earlier return
  (p1221l-fix, p1222c, p1223b) did the same sync in 24-63 ms; p1223f-1 was
  the first with the buffered readback of 84f69a7, which does `echo 3 >
  drop_caches` twice after the wipe. `umount /data` fails on every run
  (apps, vold's bind mounts, test loggers under `/data/local/tmp`), so
  f2fs was still live: dropping the caches evicted its clean NAT/SIT
  pages, and the writes of the 146 services init kills before its sync
  then needed them back from the zeroed first 64 MiB, where writeback
  got stuck. Fix: when the umount fails, `f2fs_io shutdown 2 /data`
  (F2FS_IOC_SHUTDOWN, nosync; `f2fs_io` is now in device-test.mk) before
  the wipe. A shut-down f2fs writes nothing more, so the sync has no
  `/data` work and no checkpoint can bring a superblock back. If
  `f2fs_io` is missing or the ioctl fails, the page cache is left alone
  (only the O_DIRECT readback, whose failure now logs "wipe not
  verified" instead of "did not stick") and the script resets with
  sysrq `b` right after the wipe, with no sync (everything else was
  synced before; pstore survives as after the timer's sysrq reset). The
  timer's 180 s sysrq fallback is unchanged. Check on the next return:
  pstore shows "shut /data down (f2fs nosync)", then `sync() before
  umount took` a few ms, and LineageOS boots about a minute after the
  return starts.
  **Whole-area check, superblocks last (backlog 556, 2026-12-22):**
  p1223g-1's `/data` came back with a valid superblock over zeroed
  checkpoint packs, which LineageOS won't format (`partition_wiped()`
  only looks at block 0) and the old blocks 0-1 readback can't see
  (SLEEP.md, "Recovery after a lost phone"). Now the script waits 1 s
  and syncs after the f2fs shutdown (its stop-reason superblock write
  comes from a workqueue), zeroes blocks 2-16383 and then blocks 0-1,
  each with `conv=fsync`, and reads every block back. Look in pstore
  for `doha_return: verify: non-zero bytes left in blocks 0-1,
  2-16383: 0 0`; anything else is followed by `WIPE MISMATCH`, one more
  wipe and a `verify after retry` line, and by a `-nowipe` reason in the log and
  a reboot to the bootloader (`fastboot erase userdata`) if it still isn't zero. Each check reads the 64 MiB twice (data and
  length), about 1-2 s on the eMMC by estimate.
  **Read-only lock (p1223j-1, #232):** that was not enough: the
  shutdown's superblock write landed during the reboot, after the final
  check. Now the script runs `blockdev --setro` on userdata right after
  the wipe (f2fs then can't write a superblock or checkpoint), waits 1 s
  and reads back; look for `doha_return: locked: set read-only
  (BLKROSET) ...`. Without it (`lock: ...`) the script zeroes blocks 0-1
  again and resets through sysrq. SLEEP.md, "p1223j-1".
- **Return through recovery (misc BCB, #232 A).** Default of
  `doha_return.sh [reason]` and so of the timer and `debug.doha.return=1`.
  After the slot-B check and the log copy to `/metadata/doha`, the script
  checks misc (`/dev/block/by-name/misc`, else the bootdevice link; a block
  device of exactly 1 MiB whose sysfs `PARTNAME` is `misc`; doha's GPT has
  misc = mmcblk0p57, 1048576 bytes, backup 2026-11-10), reads its first
  2 KiB from disk (`iflag=direct`; if that fails, `drop_caches` and a
  buffered read, and a failed `drop_caches` write counts as a failed read),
  logs them to kmsg (`bcb: misc
  before: ...`, `od` with zero runs folded) and copies them to
  `/metadata/doha/misc-before.bin`, then writes bytes 0-831 of AOSP's
  `bootloader_message`: `command` = `boot-recovery`, `status` = zero,
  `recovery` = `recovery\n--wipe_data\n--reason=<reason>\n` (reason limited
  to `[A-Za-z0-9_.,-]`, 64 chars; recovery only prints it), each padded
  with zeroes, as one aligned 2048-byte write (the new 832 bytes plus the
  old bytes 832-2047, rewritten unchanged). It reads 2 KiB back from disk and compares bytes 0-831 with
  what it wrote and 832-2047 with the old copy (`bcb: wrote ... read back
  ok`), then `reboot,recovery`. No wipe in this mode: the 7.4 kernel writes
  the superblocks back during the reboot (comment 16146), and the old wipe's
  sysrq resets would lose the `recovery` reason. LineageOS recovery
  (recovery.cpp `--wipe_data` -> `WipeData`, no prompt) formats `/data` and
  `/metadata` (both `formattable` in its recovery.fstab), clears the BCB and
  reboots into LineageOS. AOSP's virtual A/B area is at 32 KiB of misc: never touched.
  Refusals (no misc, wrong size or name, failed write, read-back differs):
  the old 2 KiB are written back and read back, then the old wipe runs and the phone
  ends in the bootloader with reason `<reason>-nobcb` (fastboot is a safe
  state; a plain reboot after the wipe hangs LineageOS). If the restore
  itself can't be verified, kmsg says `doha_return: MISC RESTORE FAILED,
  misc may hold a partial BCB`; the script then does no further write (no
  wipe) and reboots to the bootloader: clear misc by hand (below).
  Other modes: `-tobootloader` (option B, `test-boot.sh return`) is
  unchanged and never touches misc. `-nobcb`, or `setprop
  debug.doha.return_mode wipe` (also for the timer), forces the old wipe
  plus plain reboot, for debugging only (it hangs LineageOS, p1223g-l).
  SELinux: the services run in `su`, permissive on userdebug; misc is
  labelled `misc_block_device` in `sepolicy/vendor/file_contexts`, so no rule
  was needed (comment in `doha_helpers.te`). Selftest:
  `tests/doha-return-selftest.sh` (BCB bytes at 0/32/64, nothing from byte
  832 on changed, refusals, restore, `-tobootloader` and `-nobcb`).
  **Unproven, for the first attended test:** that 7.4's `reboot,recovery`
  (qcom-pon reboot mode, #176) reaches Motorola's bootloader as recovery
  (and, after a sysrq reset, that the bootloader reads the BCB as Qualcomm's
  abl does); that LineageOS recovery wipes from the BCB with no prompt on
  this unit. Lost under A: the mainline boot's pstore (recovery boots
  in between) and the `/metadata/doha` log copies (recovery formats
  `/metadata`); pull logs before the return, or use `test-boot.sh return`.
  **Attended test (host attached, image built from `return-bcb-232`):**
  1. `test-boot.sh run <imagedir> <run> super` as usual (timer armed); then
     `adb root`, and `adb shell dmesg -w > <logs>/<run>/dmesg-return.txt &`.
  2. Trigger A: `adb shell /vendor/bin/doha_return.sh <run>-a` (or wait for
     the timer). The kmsg must show `mode bcb`, `misc before`, `read back
     ok`, `rebooting to recovery`.
  3. Watch the host: `adb devices` should show the phone in `recovery`
     (LineageOS recovery, our key on test builds), then disappear and come
     back as `device` on LineageOS 24.0, slot A. While in recovery, `adb
     shell cat /tmp/recovery.log > <logs>/<run>/recovery.log` if it is
     quick enough; it must show `Boot command: boot-recovery`, `reason is
     [<run>-a]`, `-- Wiping data` and `Data wipe complete.`
  4. On LineageOS (`sys.boot_completed=1`, setup wizard = a fresh `/data`):
     the mobile-data check `test-boot.sh return` ends with (CLAUDE.md
     steps: `settings put global device_provisioning_mobile_data 0; svc data
     disable`, no `MOBILE ... CONNECTED` in `dumpsys connectivity`, no
     non-link-local address on `rmnet_data*`); record it as `data_verdict
     OK` (or FAIL) in the run's notes. Then `adb shell dd if=/dev/block/by-name/misc
     bs=2048 count=1 | od -A x -t x1` (as root) must show zeroes in 0-831
     (recovery cleared the BCB).
  Fallbacks: phone in fastboot (`-nobcb` or the bootloader ignored the
  reason) -> `fastboot erase userdata && fastboot reboot`; LineageOS stuck
  on its boot animation -> owner's power key + volume down to fastboot, then
  the same; for a run that can't risk it, `test-boot.sh return <run>` (B).
  **Clearing a BCB by hand** (fastboot can't: `fastboot erase misc` would
  also drop AOSP's virtual A/B area at 32 KiB, so don't). From recovery's adb root
  shell or LineageOS with root:
  `dd if=/dev/zero of=/dev/block/by-name/misc bs=2048 count=1
  conv=notrunc,fsync` (or put back the saved copy:
  `dd if=/metadata/doha/misc-before.bin of=/dev/block/by-name/misc bs=2048
  count=1 conv=notrunc,fsync`). Any completed action in recovery's menu
  also clears it. Two stale-BCB cases:
  - Recovery dies before it clears the BCB (crash, power loss during the
    wipe, or `/metadata` unusable): every boot of slot A goes to recovery
    and wipes `/data` again. Get into recovery's adb (its root shell), run
    the `dd` above, `adb reboot`.
  - The bootloader ignores the BCB (the phone stops in fastboot or boots
    LineageOS normally after `reboot,recovery`): the `--wipe_data` stays in
    misc and fires on the next manual recovery entry (volume keys, `adb
    reboot recovery`), wiping a `/data` that may hold something. Clear it
    right away with the same `dd` (read it first: `dd
    if=/dev/block/by-name/misc bs=2048 count=1 | od -A x -t x1`, bytes 0-31
    reading `boot-recovery` means it is still armed).
- Test builds (`ADB_KEY`) write `/data/adbroot/enabled` on post-fs-data,
  so `adb root` works on the erased `/data` (verified: uid 0, `su`).
- `mainline/android/test-boot.sh watch <run> [minutes]` samples the pids
  of system_server, zygote64 and surfaceflinger every 30 s into
  `pids.txt`, then saves getprop, ps, dmesg, logcat. `to_fastboot` no
  longer waits for `ro.product.device=amogus_doha`: LineageOS doesn't
  finish booting on the mainline `/data` and reports `doha`.
- Bring-up timer for M2 builds: `androidboot.doha.timeout=1800` (first
  boot with dexopt on SwiftShader reaches boot_completed after 3-5 minutes).

### State of the running system (m2-172b, for M3)

- `bpf.progs_loaded=1`, SELinux permissive, `adb root` works.
- SurfaceFlinger: `Display 0`, Internal, 1080x2280 @ 60 Hz from
  drm_hwcomposer on card1 (DSI-1), device composition. drm_hwcomposer
  logs "Failed to get display bounds" (no physical size from the panel,
  `dpi=320` default) and "Failed to create a LibdisplayInfo parser" (no
  EDID); neither stops it. Whether the panel shows anything is M3's
  question (no eyes on the screen in this ticket).
- Still crashing, not blocking: `com.android.bluetooth` aborts in
  `HciBackend::CreateHidl` (no Bluetooth HAL, M7); rild/telephony noise.
- No RTC time: the PM6125 RTC registers as rtc0 but holds 1970-02-01
  (Qualcomm RTCs are read-only for Linux; the 4.14 build keeps an offset
  in userspace). Android corrected the clock later from the build date.

### USB lost after the screen timeout (run m2-172b)

At 835 s uptime of `m2-172b` the phone left USB and stayed silent for 17
minutes, then came back in LineageOS with 98% battery. pstore
(`m2-172b-live2/console-ramoops-0.txt`) showed why: the mainline kernel
kept running until the 1800 s bring-up timer, but after boot_completed
the screen timed out (60 s) and Android suspended (s2idle); dwc3 fails
there ("failed to enable ep0out", `platform_pm_suspend returns -11`) and
the gadget never came back. `init.doha.rc` then held a kernel wakelock (removed by #195, see below)
(`/sys/power/wake_lock doha_bringup`) on boot, so system_suspend never
suspends; `m2-172e` stayed on USB for the whole watch. Remove it once USB
(and the rest) survive suspend (M11). Note also: thermal zones (tsens) and cpufreq exist in the kernel (patches
0006-0009, read on hardware since boot 6), but there is no Android thermal
HAL, no CPU idle states and no throttling tuned yet (#232), and the
PMI632 driver only reports the battery (#302): mainline doesn't charge, also
not with the cable in (`PMI632-CHARGER.md`, "State after #302"), so
keep runs to the bring-up timer and charge in LineageOS between them.

#### WIP (#195, 2026-12-13): first debug run, phone lost

- Kernel branch `usb-195` (= `wifi-206` + debug patches), exported to
  `mainline/patches-wip-195/` (not applied by any build): 0001 dumps
  DSTS, DCTL, DEVTEN, GSTS, DALEPENA, GEVNTCOUNT, GUSB2PHYCFG,
  GUSB3PIPECTL, ep0state and started endpoints at a run/stop halt
  timeout, and logs the returns of `__dwc3_gadget_start()` / ep0 enable
  in soft_connect; 0002 adds runtime switches
  `/sys/module/dwc3/parameters/doha_halt_continue` (go on with the
  suspend after a halt timeout, as before 2025's "Abort suspend on soft
  disconnect failure") and `doha_check_start` (soft_connect checks and
  retries `__dwc3_gadget_start()`); 0003 is the fix candidate below.
  Kernel out dir `~/android/doha-mainline-kernel-out-195` (out-201 +
  `PM_DEBUG`, `PM_SLEEP_DEBUG`). Images (w188c ramdisk repacked, slot B
  super of w188c): `~/doha/mainline/android/u195a-dbg-adbkey` (0001+0002)
  and `u195b-dbg-adbkey` (+0003, untested).
- Run `u195a-run1`: booted fine, `adb root`, `svc power stayon true`,
  `doha_bringup` wakelock released, then a detached script
  (`setsid nohup`) ran one cycle with `pm_test=devices`. USB dropped at
  once (expected); the host then saw a dead device ("device not
  accepting address", 10:16-10:17). **Mistake:** the script set
  `pm_test` back to `none` at its end without re-taking the wakelock, so
  Android's own autosuspend could then enter real s2idle with no wake
  source. Around 10:30:50 the host saw the phone pull up again (a wake?)
  with the same dead ep0, then nothing; no adb, fastboot or lsusb entry
  since. The register dump is in the phone's pstore, not read yet (needs
  a power-key reset by the owner, then LineageOS
  `/sys/fs/pstore/console-ramoops-0`).
- **The bring-up timer doesn't fire while suspended:** `doha_timeout` is
  `sleep N` in init (CLOCK_MONOTONIC), which stops in suspend, and
  nothing wakes s2idle. Future suspend tests need a wake source before
  every cycle (RTC alarm: `echo +30 > /sys/class/rtc/rtc0/wakealarm` or
  `rtcwake`; whether the PM6125 RTC alarm works on mainline is untested),
  must re-take the wakelock when done, and the timer should check
  `/proc/uptime` (boottime, counts suspend) in a loop instead of one
  `sleep`.
- **Leading hypothesis (from code reading, unconfirmed):**
  `dwc3_suspend_common()` sets SUSPHY before the gadget soft disconnect
  when it wasn't set (the 2024 TI AM62 fix). The DT has
  `snps,dis_u2_susphy_quirk` but not `snps,dis_u3_susphy_quirk`, so
  `dwc3_enable_susphy()` sets `GUSB3PIPECTL.SUSPHY` on a core whose USB3
  pipe has no PHY (HS only, `qcom,select-utmi-as-pipe-clk`), and
  `dwc3_gadget_run_stop()` only clears the USB2 bits. Qualcomm's 2025
  series "Add snps,dis_u3_susphy_quirk for some QC targets" describes
  register writes (GEVNTADR) failing with the U3 PHY suspended; failed
  DEPCMDs fit "failed to enable ep0out", a missing halt fits the
  timeout. Fix candidate 0003 adds `snps,dis_u3_susphy_quirk` to
  `sm6125.dtsi`'s dwc3 node. To confirm: GUSB3PIPECTL bit 17 (0x20000)
  in the pstore dump, then a `u195b` run with an RTC wake per cycle.
- **Runs `u195a-run2` / `u195b-run1` (2026-12-13), with the #212 timer**
  (super of `t212a` on slot B; the u195 boot images carry the same
  ramdisk, `androidboot.doha.timeout=900`). Phone-side cycle script
  `mainline/android/tools/u195-cycles.sh` (RETIRED, backlog 646: refuses to run; use `doha_cycles.sh`): arms
  `wakealarm +N`, releases the wakelocks, busy-waits with shell
  builtins for `suspend_stats/success` to rise, re-takes its wakelock,
  logs, optional reboot at the end. The PM6125 RTC alarm wakes s2idle
  on mainline (entry 91 s, exit 119 s with `+30`).
  - `u195a-run2` (pstore in `~/doha/mainline/logs/u195a-run2`): the
    dump shows `GUSB3PIPECTL 030e0002`, so bit 17 (SUSPHY) **was set**,
    `GUSB2PHYCFG 00002400` (USB2 SUSPHY clear), DSTS `00120001`
    (DEVCTRLHLT clear), DCTL `00f00000`, DEVTEN 0, GEVNTCOUNT 0.
  - `u195b-run1` (fix candidate 0003, `snps,dis_u3_susphy_quirk` in the
    DT): `GUSB3PIPECTL` read `030c0002` after boot (bit 17 clear) and
    stayed so in every dump, **but USB failed the same way**: adb never
    came back after the first suspend, the timer rebooted the phone at
    ~900 s. **0003 does not fix #195; the U3 SUSPHY hypothesis is
    wrong** (or at least not sufficient).
  - What both runs show: the **first** suspend's soft disconnect works
    (no halt timeout, only dwc3-qcom-legacy's "port-1 HS-PHY not in
    L2"); the failure is at **resume**: `failed to enable ep0out (-110)`
    and `__dwc3_gadget_start -110` in soft_connect, i.e. DEPCMDs time
    out on a core that came back from s2idle. From then on every
    run_stop(0) times out (the controller never halts: DEVTEN 0,
    GEVNTCOUNT 0, evbuf flags 0) and every later suspend aborts with
    -EAGAIN. The halt timeout in the ticket is a consequence, not the
    cause. Next lead: what dwc3-qcom-legacy and the QUSB2 PHY do to the
    core's clocks/GDSC/PHY across s2idle, and whether
    `dwc3_resume_common()` re-initializes the core (event buffers,
    PHY) before soft_connect; compare with downstream 4.14's
    dwc3-msm handling.
- **Hypothesis 2 (2026-12-13, code reading): the USB GDSC collapses in
  s2idle and the glue never restores QSCRATCH.**
  - `dwc3_resume_common()` does re-initialise the core in device mode
    (`dwc3_core_init_for_resume()`: PHY init, core soft reset, event
    buffers), and the dump shows the core registers readable after
    resume, so the dwc3 core itself is not the missing part.
  - `gcc-sm6125.c`'s `usb30_prim_gdsc` is `PWRSTS_OFF_ON`, and the usb3
    node has no `wakeup-source`, so genpd switches the GDSC off in
    suspend_noirq (`pd_ignore_unused` only covers boot). sc7180, sm6375,
    sm8250, sm8650, sc8180x use `PWRSTS_RET_ON` upstream for exactly
    this ("The USB subsystem does not expect to lose its state on
    suspend", Val Packett's 2026 sc8180x patch); sm6125/sm6115/qcm2290
    were never changed.
  - What a power-off loses and nobody writes back: `dwc3-qcom-legacy.c`
    sets QSCRATCH `GENERAL_CFG` `PIPE_UTMI_CLK_SEL | PIPE3_PHYSTATUS_SW`
    (`dwc3_qcom_select_utmi_clk()`, for `qcom,select-utmi-as-pipe-clk`:
    SM6125 has no SS PHY) and the VBUS override in `HS_PHY_CTRL` /
    `SS_PHY_CTRL` **only in probe**; `dwc3_qcom_resume()` only turns
    clocks and interconnects back on. Without a pipe clock an HS-only
    core's endpoint commands time out, which fits `failed to enable
    ep0out (-110)` with readable registers. Downstream 4.14 `dwc3-msm.c`
    redoes the UTMI-as-pipe sequence on every
    `DWC3_CONTROLLER_POST_RESET_EVENT` (line ~2020) and runs
    `dwc3_msm_power_collapse_por()` after a GDSC power collapse; the
    2026 SA8255P dwc3-qcom series on the list restores QSCRATCH (UTMI
    clock select, VBUS_VALID) on system resume for the same reason.
  - Patches (kernel branches `usb-195` + `usb-195c` / `usb-195d`, on
    top of 0001-0003): **0004** logs `GENERAL_CFG`, `HS_PHY_CTRL`,
    `SS_PHY_CTRL` in the glue's suspend and resume (lines
    `doha195: suspend:` / `doha195: resume:`, before any restore);
    **0005** (candidate A) `usb30_prim_gdsc` `.pwrsts = PWRSTS_RET_ON`
    (upstream style: the GDSC stays on, genpd marks it always-on);
    **0006** (candidate B) the glue saves `HS/SS_PHY_CTRL` at suspend
    and at resume redoes `dwc3_qcom_select_utmi_clk()` if
    `PIPE_UTMI_CLK_SEL` is gone (logs `doha195: QSCRATCH lost,
    restoring`) and writes the PHY_CTRL values back.
  - Images (u195b's boot.img repacked: same ramdisk and command line,
    `androidboot.doha.timeout=900`; kernel out dir `-out-195`):
    `~/doha/mainline/android/u195c-adbkey` (0001-0005) and
    `u195d-adbkey` (0001-0004 + 0006).
  - Reading the result: if the `resume:` line shows `GENERAL_CFG` with
    bit 0 clear (and the `suspend:` line had it set), the GDSC did
    collapse and the hypothesis holds; u195c should then show equal
    values and adb back after every cycle, u195d the restore message.
    If `GENERAL_CFG` keeps bit 0 across suspend, the cause is
    elsewhere (next: QUSB2 PHY init at resume, `PWR_EVNT` L2 state).
- **Runs `u195c-run1` / `u195d-run1` (2026-12-13)**, 10 RTC-wake cycles
  each (then run with the since-retired `u195-cycles.sh 10 30 reboot`; use `doha_cycles.sh` now), logs in
  `~/doha/mainline/logs/u195c-run1` and `u195d-run1`.
  - `u195c` (GDSC retention): **adb survived 10/10 cycles**, `fail 0`,
    the script finished and rebooted to LineageOS. `GENERAL_CFG`
    `0000000d` (bit 0 set), `HS_PHY_CTRL 10100000`, `SS_PHY_CTRL
    01000000` are identical in all 10 `suspend:` and `resume:` lines.
    Each cycle also logs `port-1 HS-PHY not in L2` at suspend and
    `request ... was not queued to ep0out` at resume; UDC state after
    resume flapped (`not attached`/`attached`/`addressed`) but adb came
    back each time. Verdict: retention keeps USB alive. The registers
    were intact with this image, so the "QSCRATCH lost" reading is not
    confirmed by these values (no u195a/b-style resume line from a
    failing image was compared).
  - `u195d` (QSCRATCH restore): **adb died on the first suspend** (last
    adb contact at cycle 0, 70.78 s uptime, only the start line in the
    log, no `doha195` line captured). No adb or fastboot for ~20 min;
    the phone was then found in fastboot (timer reboot), slot a. The
    pstore was lost (not readable: LineageOS after the wipe has no adb
    root), so there are no resume register values for u195d.
- **Fix (2026-12-13): `mainline/patches/0061-clk-qcom-gcc-sm6125-Use-retention-for-the-USB-power-.patch`**
  (candidate 0005: `usb30_prim_gdsc` `PWRSTS_RET_ON`, as sc7180, sm6375,
  sm8250, sm8650 and sc8180x do; commit message in the patch). The
  `wake_lock doha_bringup` workaround (`on boot` in `init.doha.rc`,
  M2 #172) is removed, so Android suspends normally again; the bring-up
  timer (#212) still wakes the phone with the RTC alarm. The debug and
  WIP patches (`mainline/patches-wip-195/`) are gone from the repo; the
  kernel branches `usb-195*` stay in the kernel tree. Test image
  `u195e-adbkey` (kernel `-out-195`, super rebuilt: the rc is in
  vendor, so super must be reflashed). Hardware result (2026-12-13,
  run `u195e-run1`, logs `~/doha/mainline/logs/u195e-run1/`): booted,
  `/sys/power/wake_lock` empty, suspend_stats/success 0. RTC alarm +60 s
  and KEYCODE_SLEEP: **adb never came back** (gone > 25 min; host saw
  `-71` / "not responding to setup address" enumeration errors, one brief
  enumeration at +6 min, none after the 1200 s timer). So patch 0061
  passes the 10/10 forced-cycle test (u195c, with the wakelock) but USB
  still dies in natural Android suspend without the wakelock. Tests B
  and C not run (phone unreachable).
- **Final cause and the two fixes (2026-12-13, #195).**
  - Cause: two separate problems. (1) The USB power domain
    (`usb30_prim_gdsc`) was switched off in suspend and the controller
    lost its state; patch 0061 keeps it in retention. (2) With (1) fixed
    the controller survives suspend, but a device-mode link does not:
    dwc3 soft-disconnects at suspend and the host must enumerate again
    after resume. Android suspends as soon as nothing holds a wakelock,
    so the phone went back to sleep 0.1-6 s after each resume, often
    while the PC was still enumerating (`-71`, "device not accepting
    address"). The downstream `dwc3-msm` avoids this by holding a wakeup
    source while a host is using the link; mainline holds nothing.
  - Fix 1: patch 0061 (GDSC retention). Fix 2: patch 0065
    (`usb: dwc3: keep the system awake while a host uses the device
    link`): a `dwc3-link` wakeup source held from bus reset until
    disconnect, bus suspend or a role change, plus a 5 s enumeration
    grace after role switch, resume and pullup change. A charger without
    data lines never resets the bus, so it does not keep the phone awake.
    Only active when the platform has a role switch.
  - Results so far: `u195c` 10/10 forced cycles with 0061 (wakelock
    taken by the script). `u195e-run2` (0061 only, natural suspend):
    the kernel side was fine (dwc3 suspend returned 0, no -110); the
    phone suspended 5 times and re-suspended right after each resume,
    which is the diagnosis above. `u195f` phase 1 (0061 + 0065, screen
    off, cable in a PC, no `doha_bringup` wakelock): PASS, USB adb up
    for all 10 one-minute samples (134-659 s), UDC `configured`,
    `dwc3-link` active throughout, no dwc3 errors.
  - Phase 2, the release path, PASSED on 2026-12-13 (#195 comment
    9938, `u195f-run2`): unplugging releases `dwc3-link`, the phone
    enters s2idle, the power key wakes it and USB is back in 2.3 s.
    Plugging the cable in does not wake the phone yet: tracked in #244.
    Not tested on other hardware variants (the
    fix is in the USB path, not panel- or sensor-specific).
  - Plug-in wake (#244, branch/PR `plug-244`): plugging a cable into
    the suspended phone did not wake it, because nothing armed the
    PMI632 Type-C interrupts as wake sources. Patches 0078-0080: the
    `qcom,pmic-typec` binding allows `wakeup-source`, `qcom_pmic_typec`
    marks its IRQs as wake IRQs and calls `pm_wakeup_event()` on cable
    events, and doha's `&pmi632_typec` sets `wakeup-source;`. Round 2
    of the hardware test still failed (#244 comment 10092): the host
    addressed the gadget before the role switch reported the device
    role, so `dwc3-link` was never taken and the phone went back to
    sleep. Patch 0065 now also takes the dwc3 link at SetAddress
    (`link_host_seen`) when the role switch arrives later (comment
    10101). Hardware result so far: round 1 pass, round 2 fail before
    that fix; with the fix the owner's test passed 5 of 5 rounds on
    2026-12-14 (combo-1214d, #244 comment 10210): woke on plug-in, adb
    back within ~2 s, stayed awake.

### Next (M3 and later)

- Check what the panel shows (owner's eyes): SF composes 1080x2280 frames
  through drm_hwcomposer onto DSI-1 already; buffers are allocated on
  the GPU node (card0/renderD128) and scanned out on card1.
- Bluetooth app crash loop until M7; RTC offset; suspend; SELinux
  enforcing (M4) with the avc denials in the M2 logs.

## 15. M4: input, touch and keys (#176)

**Reached on 2026-12-05** with builds `m4-176a` and `m4-176b` (kernel
`7.4.0-rc5-doha+` with `POWER_RESET_QCOM_PON=y`; `b` adds the init fatal
reboot target), test unit <test-unit> (Tianma FT8719): the touch firmware
loads, the controller restarts after every panel power cycle, Android
sees a touchscreen mapped to display 0 and the power and volume keys as
keyboards, and the owner's taps, swipe and key presses worked (owner
check below). Logs: `~/doha/mainline/logs/m4-176a-run1/` (`dmesg.txt`
from boot, `input.txt` from `test-boot.sh input`, `dmesg-late.txt`,
`logcat-late.txt`, `reboot-console-ramoops-0.txt`) and `m4-176b-run1/`
(`input.txt`, `getevent-owner.txt`, `logcat-owner.txt`,
`dmesg-owner.txt`, `fatal-console-ramoops-0.txt`).

### What was missing (owner check of M2, #159 comment 8972)

- **Touch firmware.** The FT8719 and HX83112A controllers are zero flash
  (`TOUCH.md`): the driver writes the firmware into the controller's RAM
  at every panel power-up. The M2 product had the blob nowhere, so every
  attempt failed with -2: at 2 s (first panel power-up, before init), at
  50 s (drm_hwcomposer's first modeset re-inits the panel) and on each
  wake. Touch never started, not even at first boot. Fix (`device.mk`):
  both variants' blobs from the vendor tree go into the first-stage
  ramdisk at `/lib/firmware/qcom/sm6125/motorola/doha/` (since #1091
  `/lib/firmware/` and `/vendor/firmware/` themselves; the built-in
  driver's load at ~2 s comes before init and finds them there, as with
  boot 6's initramfs) and into `/vendor/firmware/qcom/sm6125/motorola/doha/`,
  with `firmware_class.path=/vendor/firmware` (`BoardConfig.mk`) for a load
  after first-stage init has freed the ramdisk. The driver keeps the blob
  in RAM after the first load, so later power cycles don't need either
  copy. The Himax blob ships too (DS units; untested, no such unit for
  flashing).
- **Power key and volume down.** `pm8941_pwrkey` (KEY_POWER) and
  `pm8941_resin` (KEY_VOLUMEDOWN, `&pon_resin` in our DT) are children of
  PM6125's PON node and only get created by the `qcom-pon` driver, which
  arm64 defconfig builds as a module; nothing loads modules here.
  `CONFIG_POWER_RESET_QCOM_PON=y` in `config-doha.fragment` (the test-init
  kernels get it too).
- **Nothing else.** Android's `Generic.kl` maps 114/115/116 to
  VOLUME_DOWN/VOLUME_UP/POWER, and `dumpsys input` shows it used for
  `gpio-keys`, `pm8941_pwrkey` and `pm8941_resin`; the 4.14 build has no
  keylayout of its own for these either. The touchscreen needs no IDC:
  the driver sets `INPUT_PROP_DIRECT` (`INPUT_MT_DIRECT`), so InputReader
  makes it `TOUCH_SCREEN` on the internal display (SPI bus counts as
  internal). AOSP's `ueventd.rc` already gives `/dev/input/*` to
  `root:input`. SELinux stays permissive; no input-related denials in the
  logs except `system_suspend` reading the pwrkey's wakeup `name` in sysfs
  (for when SELinux enforces).

### Verified (unattended)

| Check | Result |
|---|---|
| Input devices | `pm8941_pwrkey` (event0, KEY 0x74), `pm8941_resin` (event1, KEY 0x72), `FocalTech FT8719 Touchscreen` (event2, `INPUT_PROP_DIRECT`, ABS_MT X 0-1079 / Y 0-2279, BTN_TOUCH), `gpio-keys` (event3, KEY 0x73) |
| Firmware at first boot | no `Direct firmware load` / `failed to load` for the touch blob (it is the only failure path that logs at 2 s); loaded from the ramdisk at 2.37 s, before first-stage init switches root at 4.96 s |
| Controller start | none of the driver's start errors (`firmware download failed`, `firmware did not start`, `failed to load`) in the kernel log from boot to ~420 s (`dmesg.txt`, `dmesg-late.txt`, `logcat -b kernel`); every failure path logs at error level |
| Blank/unblank | `input keyevent KEYCODE_SLEEP`, 10 s (Dozing, then Asleep), `KEYCODE_WAKEUP`; three cycles on `m4-176a` (one by hand, two by `test-boot.sh input`), two more on `m4-176b`: the LCDB regulators were `disabled` in every asleep snapshot but one (`m4-176b` cycle 1, taken ~30 s late with the screen already OFF, still `enabled`: not explained) and `enabled` after every wake (panel unprepare/prepare, #154), and each wake adds SPI controller interrupts (78-692: the firmware download and status polls) and 1-2 touch INT pulses (the controller signals its firmware start), with no error. A 4 s sleep only reaches Dozing and leaves the panel on |
| Android | `dumpsys input`: touchscreen `Sources: TOUCHSCREEN`, `DeviceType: TOUCH_SCREEN`, `Viewport INTERNAL: displayId=0 ... physicalFrame=[0, 0, 1080, 2280]`; the three key devices `Sources: KEYBOARD` with `Generic.kl` |
| Pstore after reboot | the pwrkey driver now sets the PS_HOLD reset type to hard reset on every reboot (`reboot=warm` would make it warm). After `adb reboot` from the mainline product, LineageOS's `console-ramoops-0` still had the whole mainline log up to `reboot: Restarting system with command 'shell'`, so the hard reset keeps the ramoops region |
| Reboot modes | `adb reboot bootloader` from the mainline product now reaches fastboot (12 s): PM6125's `mode-bootloader = <0x2>` matches what Motorola's bootloader reads. `test-boot.sh` uses that now and only goes through LineageOS for older images |

A synthetic touch (`input tap`) would only test InputDispatcher, not the
controller, so it isn't used as proof.

### init's fatal reboots

With reboot modes working, Android init's fatal reboots (init crash, a
critical service dying 4 times, first-stage failures), whose default
target is `bootloader`, would now go to fastboot, and a trip through
fastboot clears ramoops, the only log of a failed boot (BOOT6.md). The
product sets `androidboot.init_fatal_reboot_target=doha-init-fatal`
(matches no reboot mode, so a plain restart into the active slot,
LineageOS, as before #176). Other userspace reboots with reason
`bootloader` or `recovery` (vold, fs_mgr, apexd, RescueParty, a manual
`reboot bootloader`) now really go there: `test-boot.sh run` stops with
a message when a boot ends in fastboot (no log) and reboots one that
ends in LineageOS recovery into LineageOS to collect pstore. Verified on `m4-176b`: `kill -SEGV 1` as
root logged `init: InitFatalReboot: signal 11` and the phone came back
in LineageOS 36 s later with the whole log in `console-ramoops-0`
(`fatal-console-ramoops-0.txt`). The kernel saw the command
`reboot_target=doha-init-fatal`, not `doha-init-fatal`: AOSP's
`SetFatalRebootTarget()` skips `sizeof(std::string) - 1` (23) characters
of the command line instead of the length of
`androidboot.init_fatal_reboot_target=`. So any value set this way
arrives mangled (even `bootloader` wouldn't match the reboot mode); it
only matters that the parameter is there.

### Owner check (2026-12-05, passed)

Image `m4-176b`, setup wizard on the panel, `adb shell getevent -lt`
recording (`m4-176b-run1/getevent-owner.txt`). The owner's report, and
what the capture and logcat show:

| Step | Owner saw | Capture / logcat |
|---|---|---|
| 1. Tap 3-4 times, swipe once | the wizard reacted to the taps and the swipe | 14 `BTN_TOUCH DOWN/UP` pairs on event2 with `ABS_MT_POSITION_X/Y` across the whole panel (x 89-986, y 148-2137) |
| 2. Volume up, volume down | the volume panel showed | `KEY_VOLUMEUP` on event3 (`gpio-keys`), `KEY_VOLUMEDOWN` on event1 (`pm8941_resin`); `VolumeDialog` window, `volume_changed` |
| 3. Power, ~7 s, power, tap | screen off and back on, touch still worked | `KEY_POWER DOWN/UP` twice on event0 (`pm8941_pwrkey`); `Going to sleep due to power_button`, `DisplayPowerController ... state=OFF`, `screen_toggled: 0`, then `Waking up from Asleep (reason=WAKE_REASON_POWER_BUTTON)`, `screen_toggled: 1`; 3 touches after the wake, and the wizard moved on (`START ... WizardManager ... com.android.wizard.NEXT`, `LocaleActivity` displayed) |

To repeat it on a later image: `mainline/android/test-boot.sh run
<imagedir> <run> super`, wait for `sys.boot_completed=1` (~3-4 minutes),
`adb shell getevent -lt > getevent.txt`, then the three steps above. If
touch is dead only after step 3, the controller didn't restart after the
panel power cycle; if dead from the start, look for `focaltech` lines in
`dmesg`.

### Not done / next

- The Himax HX83112A path is in the product (blob, driver, variant
  selector) but untested: the only DS unit is a borrowed daily-use phone,
  which may only be used for `fastboot boot` with a go-ahead.
- SELinux enforcing: still permissive (the milestone table had "enforce
  SELinux begins" for M4; not needed for input and left for its own
  ticket).
- Touch noise while charging (the dropped charger-mode register,
  `TOUCH.md`), gesture wake: later if wanted.
- Other blobs Android asks for and doesn't find yet: ~~`qcom/a630_sqe.fw`
  (GPU, M5)~~ (in `/vendor/firmware` since M5, section 16), ADSP/CDSP `.mdt` (audio, sensors), `qca/cmbtfw12.tlv`
  (Bluetooth, M7), `regulatory.db` (Wi-Fi). `/vendor/firmware` with
  `firmware_class.path` is where they can go.

## 16. M5: Mesa freedreno on the Adreno 610 (#180)

**Reached on 2026-12-05** with build `m5-180b` (same kernel as M4,
`7.4.0-rc5-doha+`, `Image.gz` sha256 `f2f0ebde...`), test unit
<test-unit>, unattended: SurfaceFlinger's RenderEngine and HWUI render
with Mesa freedreno on the A610, `sys.boot_completed=1` at about 120 s
(M2 on SwiftShader: ~200 s), system_server, zygote64 and SurfaceFlinger
kept their pids from 129 s to 621 s, and the kernel log from boot to
832 s has no GPU fault, hang or recovery. Logs:
`~/doha/mainline/logs/m5-180b-run1/` (`dmesg-boot.txt` from 0 s,
`dmesg-follow.txt` 44-832 s from `dmesg -w`, `pids.txt`, `gpu.txt`,
`gfxinfo-settings-scroll.txt`, `screencap-settings.png`, logcat).

### What the product does now

- **Mesa** is built outside Soong by `mainline/android/mesa/build-mesa.sh`:
  meson + NDK r29 (API 35, the NDK's newest; `~/android/ndk/android-ndk-r29`,
  zip sha256 `4abbbcdc...`), in a small Debian container
  (`doha-mesa-build:2`: meson, mako, bison/flex, glslang for turnip),
  from the tree's `external/mesa3d` (26.1.0-devel, `875160ed32cc`)
  copied to `~/android/doha-mesa-out/src` plus `mesa/patches/`. Options:
  `-Dplatforms=android -Dandroid-stub=true -Dgallium-drivers=freedreno
  -Dvulkan-drivers=freedreno -Dfreedreno-kmds=msm -Degl-lib-suffix=_mesa
  -Dgles-lib-suffix=_mesa -Dopengl=false`, libdrm from Mesa's pinned wrap
  linked in statically, LLVM, xmlconfig, zstd off. A full build takes
  under a minute. Why not the alternatives: Soong has no freedreno
  recipes (the generated `Android.bp` files are gfxstream and lavapipe
  only), generating them with meson2hermetic is a project of its own,
  and Linaro's db845c prebuilts are years older than 26.1. Nothing is
  checked in: `build.sh sync` copies the libraries and
  `mesa/Android.bp` (`cc_prebuilt_library_shared`, `check_elf_files:
  false`) into `device/motorola/amogus_doha_mainline-mesa/`.
- **Installed:** `/vendor/lib64/egl/libEGL_mesa.so`,
  `libGLESv1_CM_mesa.so`, `libGLESv2_mesa.so`, `libgallium_dri.so`
  (21.6 MB, the whole driver; `egl/` is in the sphal linker namespace's
  search path and labelled `same_process_hal_file`), and turnip as
  `/vendor/lib64/hw/vulkan.freedreno.so`. 64-bit only (M0). Their
  runtime dependencies are the android_stub sonames: liblog, libsync,
  libnativewindow (LLNDK), libcutils, libhardware, libz.
- **Properties:** `ro.hardware.egl=mesa`, `ro.hardware.vulkan=freedreno`,
  `ro.opengles.version=196610` (GLES 3.2; without it apps are told
  `reqGlEsVersion` 0 and those that require GLES 2/3 refuse to run),
  `debug.renderengine.backend=skiaglthreaded`, and `TARGET_USES_VULKAN
  := false` (`ro.hwui.use_vulkan=false`): RenderEngine and HWUI stay on
  GLES whatever the Vulkan driver claims. `angle_default.mk` is gone: its
  `persist.graphics.egl=angle` would win over `ro.hardware.egl`.
- **Gralloc for Mesa:** `gralloc.minigbm` with `ro.hardware.gralloc=minigbm`.
  Mesa's Android EGL asks a gralloc0 module for each buffer's layout
  (`perform(CROS_GRALLOC_DRM_GET_BUFFER_INFO)`, "Using gralloc0 CrOS
  API" in logcat). It has to be `gralloc.minigbm` and not
  `gralloc.minigbm_msm`: `perform` only knows buffers that its own
  minigbm driver instance has imported, and the buffers are imported by
  `mapper.minigbm`, which links `libminigbm_gralloc.so` (the msm backend
  comes from the soong config); `gralloc.minigbm` links the same
  library, `gralloc.minigbm_msm` a second copy.
- **GPU firmware** in `/vendor/firmware` (`firmware_class.path`): the
  SQE microcode `qcom/a630_sqe.fw` (vendor tree) and the zap shader
  `qcom/sm6125/motorola/doha/a610_zap.mdt` + `.b00`-`.b02`, staged by
  `mainline/firmware/stage-firmware.sh` (no DSP/modem/BT files) from the
  modem image, by default the test unit's backup. msm loads both when the
  render node is first opened (45 s: `loaded qcom/a630_sqe.fw from new
  location`; no zap error, and the GPU runs, which it can't without the
  zap shader taking it out of secure mode), so the ramdisk needs no
  copy. Until M5 nothing shipped them and the GPU never started (M4 logs:
  `failed to load a630_sqe.fw` at every open). **Variant note:** every
  phone gets the test unit's zap image. It is Motorola-signed, so it
  should load on any doha's TZ (**guess**, untested on other units); once M7 mounts the modem partition, the files can come from
  each phone's own `/image` instead. (Done in #1091, `FIRMWARE.md`.)
- **Don't publish these images:** since M5 `super_system.img` carries
  Qualcomm/Motorola firmware (SQE, and the zap shader from the test
  unit's modem backup), which `stage-firmware.sh` says must never be
  published. Fine for test boots; a release would need the files from
  each phone's own partitions at runtime. (#1091 does that for all but the small
  files of the vendor tree, `FIRMWARE.md`.)
- `vendor.minigbm.debug=nocompression` stays: buffers are linear. UBWC
  needs the DPU and the GPU to agree on the layout; untested.

### What failed first (run m5-180a)

Freedreno came up at once (`GLES: freedreno, FD610, OpenGL ES 3.2`), but
RenderEngine aborted in `primeShaderCache` on every start ("Failed to
create a valid texture ... [384,384] format:1"; skia: "Could not create
EGL image"), so SurfaceFlinger restarted every ~10 s. Found without a
rebuild: as root, `mount -o bind` of test files over `/vendor` files on
the running phone (a non-ELF file over `gralloc.minigbm_msm.so` to force
Mesa's fallback gralloc; a debug `libgallium_dri.so` with
`debug.mesa.fd.mesa.debug=layout`, i.e. `FD_MESA_DEBUG`):

1. With `gralloc.minigbm_msm`: "Invalid reference (resource_info() called
   on unregistered handle)", the second driver instance above.
2. With the fallback gralloc: "layout failed" for every import. The
   handle has no modifier, so freedreno asks the kernel for the BO's
   metadata; minigbm never sets any, `MSM_INFO_GET_METADATA` then
   succeeds with 0 bytes, and Mesa 26.1 used the uninitialised stack
   struct as the modifier (`ef732bbc2908` and the like) and refused the
   buffer. Upstream main already checks the returned length
   (`msm_common_get_metadata()`); `mesa/patches/0001` backports that.

With both fixed (`m5-180b`), Mesa gets `DRM_FORMAT_MOD_LINEAR` from
minigbm and the metadata query is not needed for gralloc buffers.

### Verified (unattended, m5-180b)

| Check | Result |
|---|---|
| SurfaceFlinger | `GLES: freedreno, FD610, OpenGL ES 3.2 Mesa 26.1.0-devel`, Skia GL RenderEngine (threaded), 97 shaders primed |
| HWUI | `dumpsys gfxinfo`: `Pipeline=Skia (OpenGL)`; Mesa EGL initialised ("Using gralloc0 CrOS API") in system_server, SystemUI, Launcher3, Settings, the setup wizard, gpuservice |
| Rendering | `screencap` of Settings (rendered by RenderEngine on the GPU) is correct: text, icons, cards |
| Frame times | Settings, 10 scroll swipes, screen on (`gfxinfo-settings-scroll.txt`): 384 frames, 4.7% janky, frame time 50th/90th/99th percentile 24/34/46 ms, GPU 15/18 ms (median/90th). Not 60 fps; no cpufreq tuning or UBWC yet |
| GPU clock | devfreq `simple_ondemand` moved between 320 and 950 MHz under the UI work (`trans_stat` in `gpu.txt`) |
| Stability | one pid each for system_server, zygote64, SurfaceFlinger from 129 s to 621 s (`pids.txt`); the only crash loop is `com.android.bluetooth` (no BT HAL, as in M2) |
| Kernel | no `gpu fault`, `hangcheck`, recovery or msm `*ERROR*` from 0 to 832 s; the one SMMU context fault (1.7 s, SID 0x400) is the display's splash mapping before the GPU starts (BOOT6.md, #149) |
| Turnip | `cmd gpu vkjson`: "Turnip Adreno (TM) 610", instance 1.4, **device API 1.0.346**: a6xx gen1 exposes Vulkan 1.0 only (as in Mesa #9453). Installed, but no `android.hardware.vulkan.*` feature is declared on purpose, so apps that check the feature (Chrome/WebView, most engines) stay on GLES; nothing in the system UI uses it |

The setup wizard blocks the notification shade and swipes did nothing
while the screen was off (the display had timed out: `svc power stayon
true` and `KEYCODE_WAKEUP` first). For the frame-time numbers the
wizard was skipped (`device_provisioned=1`, `user_setup_complete=1`,
`pm disable-user org.lineageos.setupwizard`).

An output dir built before the markers existed (e.g. the old
`~/android/doha-mesa-out`) is adopted once, without a rebuild:
`mainline/android/mesa/build-mesa.sh adopt` (checks `lib64/SHA256SUMS`,
then writes `.doha-mesa-out` and `lib64/.complete` with `adopted=1`;
`build.sh` accepts it and notes the libs were not built from the pin).

How to repeat: `mainline/android/mesa/build-mesa.sh`, then `build.sh
sync` and `build` as before (sync now needs `$MESA_OUT` and the modem
image for the zap shader), `test-boot.sh run <imagedir> <run> super`,
`test-boot.sh watch <run> 8`, then `test-boot.sh gpu <run>` (properties,
SurfaceFlinger GLES line, firmware, devfreq, UI work, gfxinfo, vkjson,
kernel GPU lines, Mesa logcat). The kernel ring buffer only holds a few
minutes (SELinux avc lines), so for a fault check over a whole run keep
`adb shell dmesg -w` running from the start, as for `m5-180b-run1`.

`m5-180c` (review fixes: `ro.opengles.version`, zap path variable)
booted the same way (`m5-180c-run1`): `sys.boot_completed=1` by 129 s,
`ro.opengles.version=196610`, `GLES: freedreno, FD610`, SQE loaded at
43 s, no GPU fault or hang, no crash except Bluetooth's.

After the runs the phone went back to LineageOS on slot A
(`test-boot.sh back`); `system_b`/`vendor_b` hold `m5-180c`'s super
images, `boot_b` is untouched.

### Why Turnip is Vulkan 1.0 on the A610 (backlog 1047, desk only)

**It is a Mesa gate on one hardware feature (multiview), not a missing
flag we could set, and not a general hardware limit.** Read in the
tree's `external/mesa3d` (26.1.0-devel, `875160ed32c`):

- `freedreno_devices.py`: the A610/605/608/612 entry uses `a6xx_gen1_low`,
  which sets `has_hw_multiview = False` (`a6xx_base` has it `True`; the
  A615+ templates inherit that). Same template also lacks
  `has_gmem_fast_clear`, `has_sampler_minmax` and `has_astc_hdr`.
- `tu_device.cc:146-155`: `tu_has_multiview()` is
  `has_hw_multiview || TU_DEBUG(NOCONFORM)`, and `tu_is_vk_1_1()` is just
  that. `apiVersion` (line 1230) is 1.3 when multiview is on and
  **1.0 when it is off**, so turnip also drops `KHR_multiview`,
  `multiViewport` and `shader_viewport_index_layer` on A610. The only other
  chip hit is the A702 (comment: "generally VK 1.1 except A702").
- History: Mesa commit `9ed32b386aa` made multiview per-generation. Mesa MR
  !20991 ("turnip: Add debug option to allow non-conforming features",
  [commit mail](https://www.mail-archive.com/mesa-commit@lists.freedesktop.org/msg152337.html))
  says the A610 "has everything required except multiview", and adds
  `TU_DEBUG=noconform` to advertise it anyway. Khronos lists an Adreno 610
  Turnip submission (CTS 1.4.6.1, Android 16;
  [conformant products](https://www.khronos.org/conformance/adopters/conformant-products/vulkan));
  I could not read which Vulkan version it covers, so 1.0 for A610 in
  conformance terms is unverified. Collabora says Turnip is Vulkan 1.3 on
  the A6xx family ([blog](https://www.collabora.com/news-and-blog/news-and-events/mesa-on-android-how-we-brought-turnip,-skiavk,-and-cuttlefish-to-ci.html)),
  and Mesa #9453 is the Android A610 Vulkan 1.0.255 report quoted in
  section 4.
- So: without HW multiview the driver stays at 1.0; `noconform` would
  report 1.3 on the A610 but with multiview rendering that the driver does
  not do correctly in hardware (untested here). Not a feature we can enable
  with a build flag short of a Mesa change, which is out of scope.

**Does anything on Android 17 need Vulkan 1.1?** Not on this image.
SurfaceFlinger RenderEngine (`skiaglthreaded`) and HWUI
(`ro.hwui.use_vulkan=false`) use GL; EGL is Mesa, not ANGLE
(`ro.hardware.egl=mesa`), so ANGLE-over-Vulkan is not in play. The CDD
asks handheld devices that include Vulkan for 1.1 or higher
([Android 17 CDD](https://source.android.com/docs/compatibility/17/android-17-cdd?hl=en),
[Implement Vulkan](https://source.android.com/docs/core/graphics/implement-vulkan)),
and AOSP's `android.hardware.vulkan.version-1_1.xml` etc. are the feature
files declaring it. The product declares no `android.hardware.vulkan.*`
feature (`device.mk`), so there is no claim to break; CTS/VTS Vulkan
modules apply only when the feature is declared. Apps that need Vulkan 1.1
see the 1.0 driver and no feature flag and stay on GL or refuse to run.

**What to change later, only if wanted:** nothing now. If an app or SkiaVK
ever matters: try `TU_DEBUG=noconform` (`debug.vulkan` is not a Mesa
switch; set it in the environment of the app via a wrapper or a Mesa
patch making it the default for `a610`), run `dEQP-VK.multiview.*` and
`vkcube` on the phone, and only then declare
`android.hardware.vulkan.version-1_1.xml` and flip `TARGET_USES_VULKAN`.
Non-conformant 1.1 would fail CTS, which a community build does not run.

### Not done / next

- **Owner check:** how smooth the UI looks on the panel (taps, scrolling,
  the shade) compared with M4's SwiftShader build; nothing above looks
  at the panel itself.
- SELinux: permissive; labels and rules since #231 (section 24).
- UBWC (drop `nocompression`): faster, needs DPU/GPU layout agreement.
- HWUI logs "Device claims wide gamut support, cannot find matching
  config": no 10-bit EGL config; harmless, a property may silence it.
- 32-bit apps: none (64-bit only product); a 32-bit Mesa build would be
  needed if the product ever gets a 32-bit ABI back.

## 17. M7a: Bluetooth (#182)

**Reached on 2026-12-05** with builds `m7a-182a` and `m7a-182b` (review
fixes; kernel unchanged from
M5, `Image.gz` sha256 `f2f0ebde...`), test unit <test-unit>, unattended:
the `com.android.bluetooth` crash loop of M1-M5 is gone, Bluetooth comes
on at boot, `cmd bluetooth_manager enable`/`disable` work, the adapter
has the phone's own address and discovery finds LE devices. Details,
numbers and the reasons for each choice: `BLUETOOTH.md`, "Android
(M7a, #182)".

What the product adds:
- `android.hardware.bluetooth-service.default` (AOSP's generic
  `HCI_CHANNEL_USER` HAL) and `doha_btaddr` (`btaddr/`: sets the BD
  address from `ro.boot.btmacaddr` through the mgmt socket, so `hci0`
  is configured and the HAL can find it).
- The WCN3950 firmware `qca/cm*` in the ramdisk and `/vendor/firmware`
  (`build.sh sync` stages it with `FW_BT=1`; like the GPU firmware, it
  makes these images unpublishable).
- `/dev/rfkill` for the `bluetooth` user, the `bluetooth_le` feature.
- `container-build.sh` checks the HAL, the helper and both firmware
  copies are in the build.

How to repeat: `build.sh sync` and `build` as in section 16, then
`test-boot.sh run <imagedir> <run> super`, wait for
`sys.boot_completed`, then `test-boot.sh bt <run>`: logs of the helper,
the HAL and the kernel, two off/on cycles, the address check (prints
only whether it matches) and a 40 s discovery through Settings' pairing
page with an HCI snoop log, reduced to counts by
`mainline/android/btsnoop-count.py` (the log is deleted: it holds other
people's addresses).

After the runs the phone went back to LineageOS on slot A
(`test-boot.sh back`); `system_b`/`vendor_b` hold `m7a-182b`'s super
images, `boot_b` is untouched.

Profiles (#199, build `m7a-199c`, unattended check passed 2026-12-10, owner checks open): HID host,
A2DP source, AVRCP target, HFP AG (signalling only, no call audio),
OPP, PAN and BAS are on through `bluetooth.profile.*`
properties in `device.mk`; A2DP is software-encoded through the example
audio HAL's Bluetooth provider (already there since M8a). Unattended
check `bt-profile-check.sh` and the owner's checks: `BLUETOOTH.md`,
"Profiles (#199)".

Not done: the hardware run and owner checks of #199, Bluetooth call
audio, SELinux for `doha_btaddr`. See `BLUETOOTH.md`.

## 18. M7b: the modem under Android init (#184)

**Reached on 2026-12-05** with builds `m7b-184a` and `m7b-184b` (review
fixes; kernel unchanged from M5), test unit <test-unit>, unattended: rmtfs and tqftpserv run as init
services, the modem remoteproc is `running` 2 s after rmtfs starts
(~52 s after boot), the modem's ~40 QMI services (WLFW among them) are
on QRTR, and ath10k_snoc registers `wlan0`. Details, numbers and the
EFS safety argument: `MODEM.md`, "Android (M7b, #184)".

What the product adds:
- `rmtfs`, `tqftpserv`, `qrtr-lookup` (linux-msm at the pins in
  `mainline/userspace/pins.txt`), built by Soong from
  `mainline/android/modem/Android.bp`; `build.sh sync` puts that
  directory and the pinned sources into
  `device/motorola/amogus_doha_mainline-modem/` (Soong namespace, in
  `PRODUCT_SOONG_NAMESPACES`). Their stdout/stderr go to logcat (tags
  `rmtfs`, `tqftpserv`).
- `doha-modem.rc`: at `post-fs-data` tqftpserv and `doha-rmtfs-prep`
  (kernel read-only flag on the EFS partitions, boot slot), then
  `rmtfs -r -P -o /dev/block/by-name -S <slot> -s -v`, which starts the
  modem. **No EFS in the image**: rmtfs reads each phone's partitions,
  read only.
- Modem firmware (`modem.mdt`/`.bNN`, mcfg, `wlanmdsp.mbn`) and the
  ath10k files in `/vendor/firmware`, staged by `build.sh sync`
  (`FW_MODEM=1 FW_EFS=0 FW_WIFI=1`); `container-build.sh` checks they
  are there and that no EFS-like file is. `super_system.img` grew from
  1.36 GB (`m7a-182b`) to 1.40 GB (sparse; the modem firmware is 61 MB
  unpacked).

How to repeat: `build.sh sync` and `build` as in section 16, then
`test-boot.sh run <imagedir> <run> super` and right away
`test-boot.sh modem <run>` (logcat's buffer drops the boot's rmtfs lines
after 2-3 minutes).

After the run the phone went back to LineageOS on slot A
(`test-boot.sh back`); `system_b`/`vendor_b` hold `m7b-184b`'s super
images, `boot_b` is untouched.

Not done: the Wi-Fi HAL and supplicant (M7c, done in section 19), SELinux domains for the
three services (they run as root in `init`'s domain now: avc lines for
`qipcrtr_socket`, `/dev/qcom_rmtfs_mem1`, the remoteproc `state`), the
modem firmware from each phone's own `modem_<slot>` partition, and
anything that talks to the modem's QMI services (RIL, M9).

## 19. M7c: Wi-Fi (#186)

**Reached on 2026-12-05** with builds `m7c-186b` and `m7c-186c` (review
fixes; kernel unchanged from M5), test unit <test-unit>, unattended:
Wi-Fi comes on at boot and with `cmd wifi set-wifi-enabled enabled`
(~1.5 s), `dumpsys wifi` says
"Wi-Fi is enabled" on `wlan0`, framework scans list the same 3 BSSes
as LineageOS on this spot (2.4 GHz and a 5 GHz DFS channel), four
off/on cycles without a crash. Details, numbers and the reasons for
each choice: `WIFI.md`, "Android (M7c, #186)".

What the product adds:
- `android.hardware.wifi-service` (AOSP's AIDL HAL) with goldfish's
  nl80211 legacy HAL (`BOARD_WLAN_DEVICE := emulator`), started through
  `doha-wifi-hal` (`rootdir/wifi/`: waits for `wlan0`, the service is
  redefined with `override` in `doha-wifi.rc`), `wpa_supplicant`
  and `hostapd` on NL80211 (stub driver libraries; the supplicant's rc
  needs `WIFI_HIDL_UNIFIED_SUPPLICANT_SERVICE_RC_ENTRY := true`), AOSP's
  supplicant template plus `rootdir/wifi/wpa_supplicant_overlay.conf`,
  `/data/vendor/wifi/wpa` in `init.doha.rc`, the `android.hardware.wifi`
  feature (no Direct, no Passpoint).
- `regulatory.db(.p7s)` from upstream wireless-regdb
  (`mainline/firmware/fetch-regdb.sh`, pinned version and sha256, open
  data) in the ramdisk and `/vendor/firmware`.
- `container-build.sh` checks the HAL (with the goldfish code in
  `libwifi-hal.so`), supplicant, hostapd, their rc files, configs and
  regulatory.db.

How to repeat: `build.sh sync` and `build` as in section 16, then
`test-boot.sh run <imagedir> <run> super`, wait for
`sys.boot_completed`, then `test-boot.sh wifi <run> [cycles]`
(`wifi-check.sh` on the phone: counts and verdicts only, no SSIDs,
BSSIDs or MACs). `test-boot.sh` now drops the platform's
`PasspointManager: ANQP` lines from saved logcats: they name
neighbours' access points.

After the runs the phone went back to LineageOS on slot A
(`test-boot.sh back`); `system_b`/`vendor_b` hold `m7c-186c`'s super
images, `boot_b` is untouched.

Connecting works since patch 0058 (#190, 2026-12-11: the firmware
wants the BSS peer before the station vdev start; `WIFI.md`,
"Connecting (#190)"). The phone's own MAC address (#188, 2026-12-13):
patch 0059 makes ath10k take it from the bootloader's
`androidboot.wifimacaddr`, so the wiphy, wlan0 and the framework's
factory MAC equal it (`WIFI.md`, "MAC address"). Not done: hotspot,
Wi-Fi Direct, Passpoint, SELinux.

## 20. M8a: audio through the example HAL (#189)

**Reached on 2026-12-05** with build `m8a-189b` (kernel unchanged
from master), test unit <test-unit>, unattended: a tone played through
the framework (AAudio, AudioFlinger, AOSP's example AIDL HAL) reaches
the speaker amp, proven by the amp's own current and voltage monitors
(IMON/VMON) read back over MI2S TX: 94% of the energy at 1 kHz and the
exact beep pattern, amp and boost on, no error flags. A framework
recording of that readback returns the tone too (90% at 1 kHz), with
~85 ms dropouts every ~0.6 s from the example HAL's one-buffer capture
pipe (left for M8b). No audioserver or HAL restart; system_server,
zygote and SurfaceFlinger kept their pids from boot to 232 s. Not yet
heard by the owner. Details, numbers, the listening check and the
reasons for each choice: `AUDIO.md` section 9.

What the product adds:
- The example HAL's primary module on the real card ("Motorola-doha",
  #155): own `rootdir/audio/primary_audio_policy_configuration.xml`
  (Speaker on card 0 device 1 = MultiMedia2, Built-In Mic on device 0 =
  MultiMedia1, 48 kHz 16-bit stereo only); the stub-stream boot
  arguments from M2 (section 14) are gone. Two front ends because
  mainline q6routing keeps one back end per front end: with both
  directions on MultiMedia1, playback failed in the ADSP (`m8a-189a`).
- `patches/system/media/0001-alsa_utils-fixed-period-size-property.patch`:
  `ro.hardware.audio.tinyalsa.period_size` in libalsautils, set to 960
  frames (x 4) in `device.mk`, because q6asm only takes periods of a
  multiple of 480 frames. `build.sh sync` now applies
  `patches/<project>/*.patch` to the Android tree (skips ones already in;
  fails on one that applies neither way).
- `doha-audio-init` (`rootdir/audio/`, started on `post-fs`): starts the
  ADSP (its probe-time boot comes before `/vendor` is mounted), waits
  for the card (by name since #194), sets the speaker gain cap and reads
  it back, and only then the speaker route (#194; left off if the cap
  fails), plus the capture route. The amp's protection firmware isn't
  loaded, hence the cap. Since #194 it stays running and sets the mixer
  again when the card comes back after an ADSP restart. The ADSP image
  now comes from the modem partition image (`FW_DSP=1 FW_SENSORS=0`)
  into `/vendor/firmware`. The kernel command line keeps USB audio cards
  off card 0 (`snd_usb_audio.index=-2,...`), which the policy and the HAL
  need.
- `tinymix`, `tinyplay`, `tinycap`; `doha_audiotest` (userdebug only):
  tone and recording through AAudio from the shell.
- `container-build.sh` checks the policy, init script and rc, ADSP
  firmware, tinyalsa tools, `doha_audiotest`, the period property and a
  libalsautils built with the patch.
- `test-boot.sh audioinit <run>` (#194): runs `audio-init-check.sh`, silent
  checks of `doha-audio-init` (cap before route, forced cap failure,
  ADSP stop/start). Not yet run on the phone; sequence in `AUDIO.md`
  section 9, "#194".
- `test-boot.sh audio <run>`: runs `audio-check.sh` on the phone (card,
  mixer, policy, playback with AudioFlinger state, DAPM and amp
  registers, IMON/VMON loopback, framework recordings, crash check; sets
  the music volume to its maximum) and `audio-level.py` on the pulled
  WAV files.

How to repeat: `build.sh sync` and `build` as in section 16, then
`test-boot.sh run <imagedir> <run> super`, wait for
`sys.boot_completed`, then `test-boot.sh audio <run>`.

Owner listening check (not done yet; with `m8a-194b` or later, after
its `audioinit` checks pass, #194): after `test-boot.sh run <img>
<run> super` and boot, `adb shell cmd audio set-volume 3 15` (music
volume at its maximum) and `adb shell doha_audiotest play`: 3 quiet
1 kHz beeps, 0.8 s each, 0.4 s apart, from the bottom speaker. Then
music at a moderate volume (`cmd audio set-volume 3 8`, a pushed MP3 in
Twelve): it should play without breaks, quiet and thin. Steps in
`AUDIO.md` section 9.

`test-boot.sh run ... super` flashed `m8a-189b`'s super images to
`system_b`/`vendor_b`; `boot_b` is untouched (the kernel is
`fastboot boot`ed).

Not done (M8b, #87): built-in mics (they are recorded by the WCD937x
over SoundWire, only biased by the Cirrus codec: `AUDIO.md` 2.2),
earpiece, headset and jack detect, the amp protection firmware, a
forked HAL with per-device mixer paths and without the capture
dropouts, SELinux for audio. Call audio is M11.

## 21. WebView pages stay black: libcutils memfd check (#207)

**Symptom** (found 2026-12-11 with image `w190f`, test unit <test-unit>):
in Jelly (WebView), a page loads as far as the TLS lock but the page
area stays black. Reproduced without network by serving a local page
from the host through `adb reverse tcp:8207 tcp:8207` (Jelly refuses
`data:` URLs); logs `~/doha/mainline/logs/wv207-run1/`.

**Cause:** the mainline kernel has no ashmem, so the product sets
`sys.use_memfd=true` and Chromium's shared memory is memfd. libcutils'
`is_memfd_fd()` (24.0, with the size-seal check) recognises a memfd by
`readlink()` of `/proc/self/fd/N`. The renderer
(`com.android.webview:sandboxed_process0`, `isolated_app`, seccomp
filter) gets EPERM for `readlinkat`, so every memfd looked like an
ashmem fd and failed in the `ASHMEM_GET_SIZE` ioctl: ~16k pairs of
`E ashmem: readlink(/proc/self/fd/N) failed: Operation not permitted` /
`Unable to stat ashmem device`. No shared memory, no frame. Not GPU, not
network, not SELinux.

**Fix:** `patches/system/core/0001-libcutils-memfd-check-without-readlink.patch`
(applied by `build.sh sync`): when the readlink fails with EPERM/EACCES,
fall through to the existing seal check. Only a memfd created with
`MFD_ALLOW_SEALING` can carry `F_SEAL_GROW|F_SEAL_SHRINK`, so the size
guarantee is unchanged.

**Only the renderer showed it** in the logs that survive: the
`w190f` run kept only `verify.txt`, so the check used `wv207-run1`
(same product, pre-fix): all 16121 ashmem/readlink lines come from the
one sandboxed renderer (pid 2722, tid 2749). No other process logged
them (the other `ashmem` lines are the unrelated HIDL allocator
notice); `webview_zygote` never started in that run and no other
isolated process (media extractor etc.) appears.

**Verified** (2026-12-13) on a full image, `wv207b` (kernel build
`doha-mainline-kernel-out-201`, ADB_KEY, `CMDLINE_EXTRA="msm.separate_gpu_kms=1
androidboot.slot_suffix=_b androidboot.doha.timeout=900"`; the default
`CMDLINE_EXTRA` lacks the slot suffix, which `test-boot.sh` rejects),
`build.sh sync build` then `test-boot.sh run <img> wv207-fix super`. The
same local page as above (red background, "HELLO 207") through
`adb reverse`: Jelly's page area is red (92.6% of the screencap within
20% of the page colour, centre pixel 175,0,0; the page's own #f00
is dimmed by the panel), not black; `jelly-fixed.png`. Logcat of the
whole boot plus the page load: 0 `ashmem` readlink / "Unable to stat
ashmem device" lines (before: 16121). `build.sh sync` left the tree
as this branch's patch plus the doha-lineage patches already in the
base tree (fastboot `GetDeviceLockStatus`, init `SetSafetyNetProps`),
and the libcutils diff equals the patch. Logs
`~/doha/mainline/logs/wv207-fix/`. Not checked: `https://example.com`
over Wi-Fi (Wi-Fi connecting is broken without the fix of #205, which
isn't merged); the fix doesn't touch networking.

## 22. Navigation bar (#245)

AOSP's `config_showNavigationBar` defaults to false, so the mainline image
showed no navigation bar (the LineageOS build gets `true` from
`device/qcom/common`, which the mainline product doesn't inherit). The
device tree now has a static overlay, `overlay/frameworks/base/core/res/res/values/config.xml`,
wired in by `DEVICE_PACKAGE_OVERLAYS` in `device.mk`. Verified in image
`m9a-222b` (see #245).

## 23. USB modes: MTP, PTP, tethering, charging only (#254)

**Written, not built, not run when it was written (2026-12-14).** Everything
below comes from reading AOSP and the kernel Kconfig. Since then it has been
built and run: MTP, PTP and NCM switching passed on `p1215e-adbkey` and, with
SELinux enforcing, on `p1221a-*` (see `USB.md` for the table and the
sections "p1215e results" and "Phone runs of p1221a" below). Still not run:
NCM tethering with a host (#254, `USB.md`). Dated 2026-12-23 (#87).

Why the USB notification did nothing: the framework's `UsbDeviceManager`
calls the gadget HAL's `setCurrentUsbFunctions(bitmask)` and does not set
`sys.usb.config` itself. Our `android.hardware.usb.gadget-service.example`
only logged, so adb (set up by `init.doha.rc` and AOSP's
`init.usb.configfs.rc`) was the only thing that ever worked.

What the change does:

- **Kernel** (`config-android.fragment`): `USB_CONFIGFS_RNDIS`, `_NCM`,
  `_ECM` (all `depends on USB_CONFIGFS && NET`, select `USB_U_ETHER` and
  their `USB_F_*`; checked in `drivers/usb/gadget/Kconfig` of the kernel
  tree). Mainline has no f_mtp/f_ptp.
- **HAL** (`patches/hardware/interfaces/0001-usb-gadget-...patch`, applied
  by `build.sh`'s `apply_patches`): `UsbGadget.cpp` maps the bitmask to a
  mode name and sets the vendor property `vendor.usb.config`: `none`,
  `adb`, `ffsmtp`, `ffsptp`, `rndis`, `ncm`, `midi`, each optionally with
  `,adb`. `tearDownGadget()` sets `none` first. It also stops returning a
  service-specific error on success (the stub did). Accessory and audio
  source answer `CONFIGURATION_NOT_SUPPORTED`. Names avoid AOSP's `mtp`
  and `ptp`, whose triggers link `mtp.gs0`/`ptp.gs1`.
- **init** (`init.doha.rc`): `ffs.mtp`, `ffs.ptp`, `ncm.gs6` function dirs
  and functionfs mounts at `/dev/usb-ffs/{mtp,ptp}` (uid/gid 1024) next to
  adb's. `vendor.usb.config` is copied to `sys.usb.config` with a distinct
  `idProduct` per mode (so hosts re-enumerate). Triggers for `ffsmtp`,
  `ffsptp`, `ncm`, each with an `,adb` form that starts adbd and waits for
  `sys.usb.ffs.ready` like AOSP's. `rndis`, `midi`, `adb`, `none` use
  AOSP's own triggers. adb stays in every mode while the framework
  asks for it (the framework adds ADB to the bitmask when adb is on).
- **Binding the UDC for MTP/PTP**: `doha_usb_bind.sh` (oneshot, started
  by the triggers) waits up to 5 s for `/dev/usb-ffs/<mtp|ptp>/ep3`,
  which MtpServer creates by writing the descriptors, then writes the UDC.
  On timeout it falls back to adb alone in every mode (starts adbd if
  needed, links ffs.adb, binds, sets `sys.usb.config` back to `adb`) and
  logs; p1215a left adb off for ~25 min before this. The HAL
  does not wait for it: MtpServer starts after the HAL call returns.
- **UsbService** (p1215a: `Can't find service: usb`, so MtpServer never
  ran): SystemServer starts it only if the package manager has
  FEATURE_USB_HOST or FEATURE_USB_ACCESSORY. device.mk now ships
  `android.hardware.usb.accessory.xml`. Host is not claimed: dwc3 has a
  role switch (#153) but host mode is untested; add
  `android.hardware.usb.host.xml` after testing an OTG cable. MtpService
  comes from handheld_system.mk.
- **sepolicy**: the property context file must be `property_contexts`
  (p1215a named it `vendor_property_contexts`, so
  `vendor.usb.config` stayed `vendor_default_prop` and the HAL's set was
  denied). `vendor.usb.config` property type and context, HAL
  `set_prop`. `/dev/usb-ffs/mtp` needs no label of our own in theory
  (functionfs files carry the `functionfs` genfs label, which
  `mediaprovider` may use); marked as a guess in `file_contexts`. The
  bring-up image is permissive anyway, so collect denials first.

Known gaps and guesses:

- A `persist.sys.usb.config` of `mtp,adb` from an old boot would hit
  AOSP's broken `mtp,adb` trigger (links `mtp.gs0`); the framework
  re-applies its mode through the HAL right after boot, so this should
  only show as a short glitch. Untested.
- The HAL answers `SUCCESS` as soon as the property is set; for `ffs*`
  modes the bind happens later. If the framework times the call out,
  look at `UsbDeviceManager` logs.
- NCM tethering (#254): `DohaTetheringOverlay` (RRO of the Tethering
  module, `overlay-tethering/`) sets `config_tether_ncm_regexs` to
  `ncm\d`, and init.doha.rc names the gadget's ncm function `ncm%d` (first netdev `ncm0`; plain `ncm0` is EINVAL, see p1222d)
  (default `usb0` would match `usb\d` in `config_tether_usb_regexs` first
  and be typed as plain USB). Ran on p1222e (#254 c13611, PR 433, `P1222E-PLAN.md`): `ncm0`,
  tethered with 10.17.76.24/24, host DHCP lease 10.17.76.2, 5/5 pings 0% loss
  (`~/doha/mainline/logs/p1222e-usb1/`, `p1222e-run/tether/`); p1223m2-2 saw `ncm%d` as the
  template with nothing tethered (c16591, PR 656, `p1223m2-2-usb/`).
- `-Werror` C++ build of the patched HAL and the sepolicy build were not
  run. The patch applies cleanly to the 24.0 base (`git apply --check`).
- Unchecked: that `no_disable_ep` is not needed (left out on purpose),
  and whether MtpServer opens `/dev/usb-ffs/mtp` as `mediaprovider`.

### Test plan (phone plugged into a host; pick the mode in the notification or Settings > Connected devices > USB)

0. `adb shell dumpsys usb`, `ls /config/usb_gadget/g1/functions
   /config/usb_gadget/g1/configs/b.1`, `cat /config/usb_gadget/g1/UDC`
   before and after each switch, `adb logcat -s UsbDeviceManager
   UsbGadget doha_usb_bind MtpService`, `getprop vendor.usb.config
   sys.usb.config sys.usb.state`, avc denials in `dmesg`/logcat.
1. MTP (File transfer): `lsusb -v -d 18d1:4ee2` shows interface class
   0x06; `mtp-detect` or `gio mount -l` lists the phone and its storage;
   copy a file both ways and compare sha256. `adb devices` still lists
   the phone (mtp,adb composite).
2. PTP: same with `gphoto2 --auto-detect` or `gio`, id `18d1:4ee6`.
3. Tethering: select USB tethering (RNDIS). The host gets a new
   `usb0`/`enx...` interface (`rndis_host`), gets 192.168.42.x from the
   phone, and pings the phone and, with Wi-Fi as uplink, an internet host.
   No mobile data with a SIM where data costs money. Back to charging only: the
   interface disappears.
4. Charging only: `lsusb` shows only adb (or nothing with adb off) and
   `dumpsys battery` shows charging.
5. NCM by hand: `adb shell setprop vendor.usb.config ncm,adb`, host sees
   `cdc_ncm`.
6. Regression: reboot, adb still comes up; suspend/resume with the cable
   (#195, patch 0065) keeps USB in each mode.
Risk: bind before the descriptors (the reason for `doha_usb_bind.sh`),
and suspend with MTP active (untested).

### Host-side tethering test (`mainline/android/usb-tether/run-tether.sh`, #254)

`run-tether.sh selftest` (no phone needed) checks the host tools (docker, ip),
the image or its Dockerfile, the helper's syntax, argument parsing and the
NetworkManager refusal on a fake iface name; exit 0/1, touches no real
interface. Run it before the first `up`.

Written and checked on the host only (script syntax, image build, `wait`
timing out cleanly, the address-only udhcpc script on a dummy interface,
host routes unchanged); since run against the phone on p1222e (`up`, `test`: lease 10.17.76.2, 5/5 pings,
`~/doha/mainline/logs/p1222e-run/tether/{up,test}.txt`). It needs no sudo:
the tools run in a `--net=host` container with NET_ADMIN (same pattern as
`wifi-ap/run-ap.sh`), so the host interface `enx...` is visible to it.

Phone side (adb on):
1. `adb shell svc usb setFunctions rndis` (host ids `18d1:4ee4`, adb
   stays) or `ncm` (`18d1:4eeb`). Both are in the gadget HAL's mapping
   (`GadgetFunction::RNDIS` -> `rndis`, `NCM` -> `ncm`). `svc usb
   setFunctions` takes UsbManager's names (`rndis`, `ncm`, `mtp`, `ptp`,
   `midi`, `none`). `adb` is not a settable function: a list containing it
   (`svc usb setFunctions mtp,adb`) makes `svc` crash itself
   (IllegalArgumentException in `UsbService.setCurrentFunctions`; the
   app_process crash handler then SIGKILLs the process, rc 137; #254
   comment 20696). Pass a single function, or none/blank for the default:
   the framework adds adb itself.
2. The tethering stack must then serve the interface. There is no shell
   command for it: Connectivity has no `cmd tethering`/`cmd connectivity
   tether` in the 24.0 tree (only Thread has a ShellCommand). Turn it on in
   Settings > Network > Hotspot & tethering > USB tethering
   (`adb shell am start -a android.settings.TETHER_SETTINGS`); that makes
   UsbManager set RNDIS by itself. `config_tether_usb_regexs` matches
   `usb\d`/`rndis\d` (RNDIS); `DohaTetheringOverlay` makes
   `config_tether_ncm_regexs` `ncm\d` and the ncm function is `ncm0`, so
   the stack serves NCM too (local-only after `svc usb setFunctions ncm`;
   ran on p1222e, see the NCM tethering note above). Check with `dumpsys connectivity | grep -i tether`
   and `adb shell ip addr` (the stack uses 192.168.42.129/24 on `usb0`
   normally, but p1215e saw `10.120.188.142/24`: read the real address).
3. Only for RNDIS/NCM with no tethering stack (raw gadget test, or a build
   without `DohaTetheringOverlay`): set the phone side by hand, `adb shell ip
   addr add 192.168.42.129/24 dev ncm0; ip link set ncm0 up` (`usb0` for
   RNDIS; check with `ip link`), and use `STATIC=` below. With the overlay,
   NCM gets the framework's DHCP, so plain `$R up` should do.
4. Back to adb: tethering off in Settings, then `adb shell svc usb
   setFunctions none` (`adb` alone is a no-op while rndis is active, p1215e);
   host id returns to `18d1:4ee7`. Turn mobile data off again if it was on
   (the data-plan SIM only, never the other one).

Host side, with the phone plugged in:
```
R=mainline/android/usb-tether/run-tether.sh
$R wait          # prints the interface (matched by sysfs USB ancestry:
                 # vendor 18d1, USB_SERIAL=<serial> optional), exit 1 on timeout
$R up            # container, link up, DHCP lease (address only)
$R test          # ping the gateway, tcpdump to /tmp/doha-tether/tether.pcap
STATIC=192.168.42.10/24 GW=192.168.42.129 $R up   # instead of DHCP
IPERF_SERVER=<ip> $R test    # optional iperf3; UPSTREAM=1 also pings 1.1.1.1
$R down          # release, flush, link down, remove container
```
The interface is found through `/sys/class/net/*/device` up to the USB
device's `idVendor`/`serial`, so the host's own NICs and other USB NICs are
never touched (adb's interface is not a network device). udhcpc runs
`udhcpc-addr-only.sh`, which only sets the address: no default route, no
`resolv.conf`; the shared namespace keeps the host's own connection.

### p1222d USB tethering: diagnosis and fix (#254, desk analysis 2026-12-22)

Logs: `~/doha/mainline/logs/p1222d/` (`tether.txt`, `tether2.txt`, `logcat-a-full2.txt`).

1. **`ifname ncm0` was rejected.** logcat: `write .../ncm.gs6/ifname ncm0 ...
   failed: Invalid argument` (init.doha.rc:92 on that image). Kernel v7.4
   `gether_set_ifname()` (u_ether.c) requires a valid name with exactly one
   `%d` ("so binding will not fail with EEXIST"); `ncm0` has none, so EINVAL.
   (EBUSY would only come after the function is bound: `ifname_store` needs
   `opts->refcnt == 0`; at `on init` that holds.) The function therefore kept
   the default `usb%d`, hence `usb0`. Fix: write `ncm%d`; the first netdev is
   then `ncm0`.
2. **`usb0` does not tell which function ran.** RNDIS (`f_rndis`) also names
   its netdev `usb%d`, and the stack's own USB tethering (Settings toggle)
   picks RNDIS: `config_tether_usb_functions` defaults to 0 (RNDIS) and
   `DohaTetheringOverlay` leaves it. `config_tether_ncm_regexs` only matters
   for local-only NCM (`TETHERING_NCM`), or when `config_tether_usb_functions`
   is 1. RNDIS on `usb0` is served by the stock `usb\d` regex (p1215e).
3. **Why no DHCP and no ping.** The p1222d tether logs have no phone-side
   capture (logcat ends 08:23, the tether runs are 08:44-08:45), so this is
   an inference: the function was set by hand (`svc usb setFunctions
   rndis|ncm`) without the tethering stack serving it. Then the phone's
   `usb0` is down with no address and no DHCP server, and the host's
   udhcpc gets nothing; the static test used `192.168.42.129`, a guess (the
   stack gave `10.120.188.142` in p1215e), so even a running phone would not
   answer on that address. The host side was fine (`enx...` UP, 192.168.42.1/24).
   `run-tether.sh` must be given the phone's real address.

Test plan for the next image (phone plugged in, adb on, no SIM needed):
1. `adb shell cat /config/usb_gadget/g1/functions/ncm.gs6/ifname` must print
   `ncm%d` (`(unnamed net_device)` means the write was rejected); `adb logcat -d -b all | grep
   "ifname"` has no init failure.
2. RNDIS via the stack (stock path): `adb shell am start -a
   android.settings.TETHER_SETTINGS`, toggle USB tethering on. Then
   `adb shell ip -br addr` (read the address on `usb0`), `adb shell dumpsys
   connectivity | grep -i tether`, host `run-tether.sh wait; up; test` (DHCP,
   no STATIC). Save as `tether-rndis.txt`. Toggle off, `svc usb setFunctions none`.
3. NCM: `adb shell svc usb setFunctions ncm`, then `adb shell ip -br link`
   must list `ncm0` (not `usb0`). The stack serves it local-only: `dumpsys
   connectivity | grep -i tetherableNcm` shows `ncm\d`, the DHCP server runs
   on `ncm0`. Host: `run-tether.sh wait; up; test`. If `ncm0` stays down
   with no address, the stack is not serving it: capture `logcat -d | grep
   -i "Tethering\|IpServer"` and `dumpsys connectivity` (tether section).
4. If DHCP fails, set the phone side by hand and use the real address on
   both sides: `adb shell ip addr add 192.168.42.129/24 dev ncm0; ip link set
   ncm0 up`, `STATIC=192.168.42.10/24 GW=192.168.42.129 run-tether.sh up`.
   Record `adb shell ip -br addr` next to every host-side result; a ping with
   no phone-side address proves nothing.
5. Back: tethering off, `svc usb setFunctions none`.

### p1215b: host port wedged after boot (desk analysis 2026-12-15)

**What helps (2026-12-31, p1256b):** rebind the PC's USB host controller
(`mainline/host/doha83-usb-port controller BUS PORT`, as root). The port wedged after an update, and again after a
power-off for a SIM swap; then ports 1-2 and 1-3 both failed with error -71,
and moving the cable between them, a port reset and `off`/`on` didn't help.
Rebinding the controller did, within 5 s, without touching the phone, so the
fault is on the PC's side. Every other device on that controller drops out for a
moment. Cause not known; the phone had started with the cable in
each time.

Full analysis: `~/doha/mainline/m5-orchestration/research/usb-254-p1215b.md`.
Likely trigger (already in p1215a, which survived it once): init binds
the UDC for adb at about 64 s, usbd asks the gadget HAL for the same
`adb` 300 ms later, and the HAL tore the gadget down and rebound it while
the host was enumerating. Changes made for it:

1. Gadget HAL: a request for the mode that is already `sys.usb.config`
   does nothing (no `none` step, no UDC yank).
2. Keyed test builds (`ro.vendor.doha.adbkey_build=1`) run `svc power
   stayon usb` at `sys.boot_completed=1` (`rootdir/test/doha-test.rc` since
   #231, formerly `doha-usb-boot.rc`); never in release images. Since #1043
   only with the bring-up timer: the kernel itself stays awake while a
   computer uses USB (patches 0065 and 0290, USB.md "Awake while a computer
   uses USB").
3. `doha-usb-dmesg.sh` (keyed builds only since #231) copies at most 60 early dwc3/udc/gadget/ffs/
   configfs lines to kmsg at `sys.boot_completed=1` (prefix `early-usb:`),
   so the bring-up window survives in pstore.
4. `doha_usb_bind.sh`: the adb fallback only sets `vendor.usb.config=adb`
   (one owner of the UDC).

Left for later (fix 3 of the analysis): a clean unbind. AOSP's `write UDC
"none"` fails with EBUSY on mainline (only an empty string unbinds,
`configfs.c`); try `write /config/usb_gadget/g1/UDC "\n"`, or unbind in
the HAL's `tearDownGadget` (needs a sepolicy rule). Untested: checked 2026-12-23, master's
`hal_usb_gadget_default.te` has no such rule and the HAL patch has no unbind; the doha_usb_bind.sh route below is what exists.
The rc trigger that calls `doha_usb_bind.sh unbind` came with PR 729 (below); `tearDownGadget` doesn't unbind.

Backlog 729 (desk, branch `udc-unbind-trigger-254`, PR not merged, in no
image): where the automatic unbind goes. Every mode switch is the HAL's
`tearDownGadget` (`UsbGadget.cpp:204`, called at `:305`), which only sets
`vendor.usb.config=none`; init.doha.rc copies it to `sys.usb.config=none`,
which fires AOSP's action (`system/core/rootdir/init.usb.configfs.rc:1`:
`write UDC "none"` (EBUSY while bound, so a no-op), `stop adbd`, remove
the links). Candidates:

| | Trigger | Verdict |
|---|---|---|
| (a) | rc action on `vendor.usb.config=none` (init.doha.rc), or on `sys.usb.config=none` | Chosen: the first. Needs no HAL or sepolicy change. A separate `sys.usb.config=none` action would also run before AOSP's (init.rc imports the vendor rc at line 10, init.usb.configfs.rc at line 11), but that is import order; inside the `vendor.usb.config=none` action the order is the sequence |
| (b) | HAL writes the UDC itself in `tearDownGadget` | Needs a `hal_usb_gadget_default` rule for configfs (none today) and a second UDC writer next to init: the thing p1215b removed |
| (c) | nothing, unbind by hand | Fallback; `adb shell doha_usb_bind.sh unbind` before the step-1 and step-4 checks |

Drafted stanza (reworked in backlog 729b after review c18755): `stop
doha_usb_bind`, `start doha_usb_unbind`. The first draft ran `exec ...
doha_usb_bind.sh unbind` here, but init's `exec` stops the whole action queue
(every property trigger) until the child is reaped, with no timeout
(`do_exec`, builtins.cpp:244; init.cpp:1304), so a UDC write stuck in the
kernel would also have kept PR 777's doha_usb_wd restore from ever running.
`doha_usb_unbind` is a oneshot, disabled service running `doha_usb_bind.sh
unbind-bounded` (same script, so same label `doha_usb_bind_exec` and domain
`doha_usb_bind`, same user root and groups shell mtp). The script forks the
unbind into a background subshell and polls it with `kill -0` every 100 ms
for at most 5 s (`DOHA_USB_UNBIND_TENTHS`, default 50). Why 5 s: the HAL
waits only 1 s for `sys.usb.state=none` (`setUsbConfig`, 50 x 20 ms), so
anything slower already fails that HAL call; the bound only separates a slow
unbind that still finishes from a hung one. Then:
- finished (unbound or FAILED, as the exec draft): the script sets
  `vendor.doha.usb.unbind` to "" and then `done`, and init.doha.rc's `on
  property:vendor.doha.usb.unbind=done` runs the rest of the old action:
  `write idProduct 0x4ee7`, `setprop sys.usb.config none`. So the order
  unbind, then AOSP's `write UDC none` is unchanged. Skipped (logged) when
  `vendor.usb.config` is no longer `none` by then (a later mode came first,
  e.g. a doha_usb_wd restore): tearing that one down would strand it.
- still running after 5 s: **not** followed by `sys.usb.config none`, a
  deviation from c18755's "always". In the 7.4 kernel the write is stuck in
  `gadget_dev_desc_UDC_store` (drivers/usb/gadget/configfs.c:287) with
  `gi->lock` held, and AOSP's none action writes the UDC and removes the
  config links (`config_usb_cfg_unlink`, configfs.c:483), both of which take
  that mutex: init's main thread would sleep in D state for good, a worse
  state than the exec draft's (no ctl.start, no shutdown). `write idProduct`
  takes no lock, but it is only meaningful with the teardown. The script
  logs the timeout to logcat and kmsg and sets `vendor.doha.usb.unbind=hung`;
  init keeps running, USB stays as it is. The stuck subshell is left behind.
Sepolicy: no new rule. `vendor.doha.usb.unbind` is labeled
`vendor_doha_usb_prop` (property_contexts, exact string), which the domain
already sets; `vendor.usb.config` is readable through its existing
`set_prop`; fork and `kill -0` (signull) on itself come from the platform's
domain.te. Init fires a property trigger on every set, an unchanged value
included (property_service.cpp:427 calls NotifyPropertyChange
unconditionally); the script clears the property first anyway, like
`vendor.doha.usb.bound`. The unbind pulls the gadget while adbd still holds
its ffs endpoints (the p1215 wedge scenario): **test step 4 PASS on p1231, 2026-12-24 (#254, PR 729 comment 21152).**
- Ordering vs the binds: `stop` kills a polling bind loop (it would
  otherwise exit only at its next config check, and could write the UDC after
  the unbind). Every binder (AOSP's adb/rndis/midi actions, the ffs
  `start doha_usb_bind`, the ncm actions) runs on the following
  `sys.usb.config=<mode>`, so a later config change always rebinds.
- `sys.usb.controller` is set once at boot (init.doha.rc, same block that
  makes g1) and unbind does not read it. A `none` before g1 exists finds no
  UDC file: the script logs "UDC unbind FAILED", exit 1, harmless.
- adb: unbinding drops USB for the host (adb offline, then back at the
  next bind, a second or two). It is the real disconnect that AOSP's no-op
  `write UDC none` never did, so this is the first time the mode-switch
  teardown pulls the gadget (the p1215 wedge happened on a bind/unbind close
  after bind, the HAL's same-mode skip keeps the boot path clear of it).
  Adb is stranded only if the config stays `none` (`svc usb setFunctions`
  with adb off, or the next mode failing in the HAL): keyed test builds
  have adb on, so the framework always asks for `<mode>,adb` or `adb`. If
  it still wedges: the 25-min doha_return timer, then `fastboot`/replug.
- Selftest: `doha-usb-bind-selftest.sh` checks the rc wiring (rc_none_order:
  stop doha_usb_bind, start doha_usb_unbind; no exec of the unbind; the done
  action is write then setprop and the only `setprop sys.usb.config none`;
  the service is oneshot, disabled; the property label) and unbind-bounded
  (finished, FAILED still continues, config moved on, hung with a FIFO as
  UDC: "hung", never "done", kmsg line; default bound 50 x 100 ms): 56
  passed. `rc-lint.py`: 0 failing.
- Exercise it in the image for test step 4 (only after steps 1-3 pass),
  `adb shell svc usb setFunctions mtp`, then check `logcat -s
  doha_usb_bind` shows "unbound" and "unbind done (rc 0) after N x 100 ms,
  none step continues" once, host sees 18d1:4ee2 and adb returns.
  Expected on a hung unbind (c18528's case, the doha_usb_wd restore while
  the unbind hangs): kmsg shows "UDC unbind still running after 50 x 100
  ms", `getprop vendor.doha.usb.unbind` is `hung`, `sys.usb.config` keeps
  the old mode, and init keeps running property triggers (the exec draft
  stopped them all). doha_usb_wd then runs and sets `vendor.usb.config`,
  but its restore cannot bring adb back: the mode's action (AOSP's adb
  action) writes the UDC, which blocks init on the same `gi->lock`. Over
  adb nothing more can be seen; the phone comes back only through the
  doha_return timer (25 min, sysrq fallback) or a replug and `fastboot`.
  Follow-up for PR 777 (not done here): doha_usb_wd could read
  `vendor.doha.usb.unbind=hung` and leave the restore to the timer instead
  of blocking init.
  A hung unbind was never seen on the phone and can't be provoked there: this path is untested.
Backlog 710: the unbind is `doha_usb_bind.sh unbind` (writes a
bare newline, reads the UDC back, logs "unbound" or "UDC unbind FAILED",
exit 0/1; `configfs.c` verified: an empty name unregisters, "none" is taken
as a controller name and gives EBUSY while bound). Host selftest cases
added; `init.doha.rc` calls it since PR 729: PASS on p1231, 2026-12-24 (#254, PR 729 comment 21152).

Test order (each step one image, the 25-min doha_return timer is the net;
if the host port wedges: `doha83-usb-port reset` or replug, read pstore
after the return to LineageOS):

1. Image with fixes 1-3. Expect one UDC bind at about 64 s, no
   `vendor.usb.config=none` at boot, adb up. Check `service check usb`,
   `dumpsys usb`, `getprop | grep usb`, `ls /dev/usb-ffs/mtp`. If it still
   wedges with no teardown at boot, the cause is in the kernel (dwc3):
   rebuild a387c74 with the same fixes to compare.
2. MTP over adb: `svc usb setFunctions mtp` (keeps adb); host sees
   18d1:4ee2, `mtp-detect` works, adb comes back.
3. PTP the same way, then `svc usb setFunctions` (empty) back to adb.
4. Only then the clean-unbind fix, and anything else, each in its own image.
The host-side wedge on a deliberate UDC unbind about 100 ms after bind
may be a dwc3 bug: separate kernel ticket.

## 24. SELinux policy for enforcing (#231)

The image boots enforcing by default; `SELINUX=permissive` builds one with
`androidboot.selinux=permissive` (opt-out, honoured on the userdebug variant
only), see "Building an enforcing image" below. The policy in `sepolicy/vendor` and `sepolicy/system_ext/private` was written
from the denials of image p1217a and checked without the phone: it
compiles with the tree's tools, passes the platform's neverallows (user
variant) and `sepolicy_tests`, and allows the recorded denials except
harmless ones. **No image had booted enforcing yet when this was written;** image p1219c did on 2026-12-16 (modem, Wi-Fi, hotspot, sensors, video: 0 denials of ours), with the bring-up helpers still in `su`.

First image with it: `p1218a-adbkey` (2026-12-16, branch combo-1218), still
permissive. The build's neverallow check passed and only `su` and Lineage's
`backuptool` are permissive domains. It booted permissive and then ran with
`setenforce 1`. What that found is fixed in the policy, compiled and replayed
offline. Fixed in the policy by 2026-12-16 commits and in image `p1219c`
(first enforcing boot, 2026-12-16; modem, Wi-Fi, hotspot, hardware video up, 0
denials of ours: #231 comment 10963, `~/doha/mainline/logs/p1219c/`); later
images ran enforcing with 0 domain denials (#231 c15008 p1223f, c16573
p1223m2). Rules by commit:

- An enforcing boot would have had no modem and no Wi-Fi: `doha-partition-ro`
  and `doha-rmtfs-prep` may not use the read-only ioctls (BLKROSET,
  BLKROGET), and `rmtfs` may not bind QRTR port 14, which needs
  CAP_NET_ADMIN. `setenforce` after boot can't show either. (`aeace1b`)
- The hardware decoder may not map the message queues of apps (memfd), so
  video stalled. The platform has that rule for its software codecs only.
  (`af59513`)
- `iw` may not look up `wlan0`, so there would be no `wlan1` (hotspot). (`9cb9469`)
- Smaller: KeyMint reads the serial number, the USB HAL looks for a power
  supply, SurfaceFlinger reads `vendor.display.vds_allow_hwc`, installd asks (the `vds_allow_hwc` property label: `b737a80`)
  fsg for quotas (silenced).
- Found by reading, never seen: the radio HAL may not open the rtnetlink
  socket that makes the `rmnet_data*` links of mobile data. (`1e32788`)

The boot log has every audit number from the first on, so it holds all
denials of that boot (which formatted and checked `/data`), except a few lost
around 70 s after boot and in states it didn't reach.

- Labels do most of the work: `/dev/dri`, the block devices by name, the
  sysfs paths of this DT, Mesa and minigbm as same-process libraries,
  firmware, properties. AOSP's own rules then apply.
- `policy_capabilities` declares `memfd_class`, as Cuttlefish does. The
  kernel supports it; without it every memfd counts as a `tmpfs` file and
  the HALs' message queues (audio, sensors, power, codecs) are denied.
- init refuses to start a service without a domain once enforcing, so
  each of our services has one. The platform forbids vendor services to
  mount or to override file modes, so the rc files mount persist and
  fsg, and the scripts run as the files' owner. The owners in `/data`
  changed: **wipe `/data`** when coming from an older image.
- The bring-up helpers are split, see "Test-only helpers" below.

Order of tests: (1) boot this build permissive with the timer, check
`ps -AZ` (nothing of ours in `u:r:init:s0`), `ls -Z` and the avc lines;
(2) `setenforce 1` at runtime, timer running, and use everything (undo:
`setenforce 0` from root adb, or the timer); restart HALs one at a time;
(3) only then `fastboot boot` an image built with `SELINUX=enforcing`. (2)
doesn't cover what happens early in boot: labels of userdata, misc and
metadata, the boot HAL, KeyMint, the allocator, SurfaceFlinger.

### Enforcing is the default (#231)

`build.sh` builds enforcing unless `SELINUX=permissive` is given (for sync
and build alike; the name then ends in `-permissive`). That is the opt-out
for debugging: denials are only logged. `check.sh` item 13 reports the mode
and counts the avc denials in dmesg and logcat; any denial fails it while
enforcing. The enforcing build still needs `ADB_KEY` and the timer (below);
a build without them stops with `SELINUX_NO_RETURN=1` as the escape.

Open before #231 can close (each run enforcing, `check.sh` clean after it):

- [ ] Suspend with the cable out: `sleep-check.sh --wifi <run>` (needs the
  owner to unplug the cable when asked; `collect` prints the mode and the
  denial count).
- [ ] Call wake lock during a real call: `prox-screenoff-test.sh b` (branch
  `prox-test-268`; needs the owner in a call, never dials, never 112).
- [ ] GNSS fix (needs sky view, so the owner takes the phone outside):
  `mainline/android/gnss-fix-check.sh run --app <gps-app-package>` (or `start`,
  walk, `collect`). It enables location, launches the app (Android 17's
  `cmd location` can't request updates and the image has no app that does),
  polls the HAL log (`first fix N ms after start`, satellite count) and
  `dumpsys location` (accuracy and age only, never a coordinate), counts
  GNSS-domain denials and prints PASS/FAIL (needs Enforcing). Never touches
  mobile data. `gnss-fix-check.sh selftest` checks the parsers on synthetic
  output. Written at the desk, not yet run on the phone.

Already covered while enforcing: p1221a (owner's round: SIM, calls, texts,
mobile data) and p1221c (unattended, 0 denials outside the shell).

### Building an enforcing image

`SELINUX=enforcing mainline/android/build.sh sync`, then `build` with the
same variables (enforcing is the default, so the variable can be left out). `sync` writes the mode to `kernel.mk`, `BoardConfig.mk` puts it
on the kernel command line, and the output name gets `-enforcing`. `build`
refuses a tree that was synced in the other mode, and `container-build.sh`
checks the command line in `boot.img`.

An enforcing boot that hangs has one automatic way back: the bring-up timer.
The hardware watchdog doesn't help, since `watchdogd` goes on feeding it while
Android is stuck. (A crash of init or a kernel panic does reset the phone by
itself.) So `SELINUX=enforcing` stops unless `ADB_KEY` is given and
`CMDLINE_EXTRA` has both `androidboot.doha.timeout=<s>` and
`androidboot.slot_suffix=_b` (elsewhere than on slot B `doha_return.sh`
refuses to wipe). `SELINUX_NO_RETURN=1` skips this, for a release: **such an
image can hang until someone holds the power key; never boot it
unattended.**

Why the timer works while enforcing:

- It runs in `su`. We build the `userdebug` variant, whose policy has `su` as a
  permissive domain (with `ro.debuggable=0`, which is something else).
  `container-build.sh` reads the built policy: a keyed build must have a
  permissive `su`, and no domain but `su` and Lineage's `backuptool` may be
  permissive in any build. A `user` build has neither.
- init itself is not permissive. The policy lets it start `su` services
  and lets the vendor rc files read `ro.boot.doha.timeout` and
  `debug.doha.*`, or init would drop those triggers. On p1219c, enforcing,
  the timer ran and waited for its alarm.
- The wipe and the reboot ran while enforcing on p1221a. Both go out
  from `su`; the reboot is then init's work. If the phone is still up 180 s
  after the deadline, `doha_timeout.sh` now resets it through
  `/proc/sysrq-trigger`, without init.

What is left: init not getting as far as `early-init`, without crashing.
Then there is no timer and no watchdog either.

### Phone runs of p1221a, enforcing (2026-12-17)

Test unit (FocalTech), runs `p1221a-t600`, `p1221a-full` and `p1221a-full2`
in `~/doha/mainline/logs/`.

- **The way back works while enforcing.** Left alone, the timer wiped
  userdata and rebooted to LineageOS through `doha_return.sh` (600 s and
  1800 s). The sysrq fallback was never needed, so it is untested.
- The first boot formatted `/data`; adb after 79 s. No crashes.
- Passed: MTP, PTP and NCM and back, Wi-Fi scan, Bluetooth off and on, a
  tone, vibration, sensors, the GNSS HAL starting, brightness, screen off
  and on, `test-boot.sh restart` with `/data` kept.
- One denial of ours: `doha_usb_bind` `write` on the gadget directory, once
  per MTP or PTP switch. The bind worked: the shell opens `UDC` with
  O_CREAT, and the kernel falls back to a plain open. Now a `dontaudit`,
  built after p1221a.
- Switch modes with `svc usb setFunctions`. Setting `vendor.usb.config` by
  hand fails, and `none` stops adbd.
- Not tested: suspend, SIM, calls, mobile data, a GNSS fix, OTA, camera (the
  image has no camera device), and other hardware variants.

### Desk audit (2026-12-17, branch enforcing-231)

Our services, scripts and HALs, and the HALs we patch, were compared with the
compiled policy by reading their source: files, devices, properties, sockets,
capabilities and the user they run as. For AOSP's unpatched HALs the evidence
is the recorded denials, replayed against the policy. Nothing ran on the
phone.

- **`doha_usb_bind` would have failed while enforcing, but not for the
  reasons expected.** It may read `sys.usb.config` and run `/vendor/bin/sh`
  (the platform allows both to every vendor domain). But it ran as root with
  only group root, and the gadget's directories are 0770 shell, the ffs mounts
  0770 mtp. Root passes those modes only with CAP_DAC_OVERRIDE, which its
  domain doesn't have: no MTP, PTP or USB network (NCM). It now has the
  groups `shell` and `mtp`, so the capability isn't needed.
- `doha_rtc.sh` could read `ro.build.date.utc` as well; it now uses
  `ro.vendor.build.date.utc`.
- The USB gadget HAL looks for a power supply after each mode switch:
  allowed, it finds nothing.
- The radio HAL has what mobile data needs (the rtnetlink socket, its
  message types, NET_ADMIN), and the audio HAL what calls need.
- All denials in the logs of p1218a to p1220c that aren't from `shell` are now
  allowed or silenced on purpose. Older logs leave only labels that have
  changed since.
- `dontaudit` rules that cover our domains hide nothing they need, so a clean
  permissive run is good evidence for the paths it took.

The policy passes the neverallows for `user` and `userdebug` and the
`sepolicy_tests`; `host_init_verifier` accepts both rc files.

Not covered by any run in the domains of today: the USB modes other than
adb, setting the clock from a saved offset (p1220b only saved one), and,
while enforcing, the first boot that formats `/data`, suspend, SIM, calls,
mobile data, GNSS and an OTA update.

### Denials left after p1222e (2026-12-22, backlog 233)

All `p1222e*` runs (enforcing, image with e390cdc), run through
`avc-triage.py`; counts are per run on the run that shows the most (the NTFS
microSD card tests p1222e-p302 / -long2 / -nfc-tag). Commits `f69f702` and
`d68efa9` already cover `system_suspend -> sysfs:file read` (195 lines over
all runs, 10 on a plain boot; the image still had the old `inputN` labels).
Not fixed, by design: `shell` denials (the test harness under userdebug:
`syslog_read`, `/vendor/bin/*` execution probes, `net_data_file`) and the
triage selftest fixtures (`hal_foo`, `untrusted_app -> kmsg_device`).

| Source | Target:class | Perms | Count | Fix (storage.te unless noted) | neverallow check by hand |
|---|---|---|---|---|---|
| mediaprovider_app | fuseblk:lnk_file | getattr | 492 (p302) | `allow mediaprovider_app fuseblk:lnk_file getattr` in `sepolicy/system_ext/private/mediaprovider_app.te` (private type; the vendor policy can't name it). ntfs-3g shows junctions as symlinks | None: `isolated_app_all` bars `sdcard_type lnk_file` for isolated apps only; `app_neverallows` has nothing on fuseblk. AOSP itself gives this domain fuseblk dir/file. |
| fsck_untrusted | fuse_device:chr_file | getattr | 8 | `dontaudit` (fsck.ntfs stats /dev/fuse; the mount works without) | dontaudit is outside neverallow. |
| fsck_untrusted | vold_device:blk_file | ioctl (0x40081271 BLKBSZSET) | 2 | `allowxperm fsck_untrusted vold_device:blk_file ioctl { BLKBSZSET }` | `fsck_untrusted.te` neverallow lists only boot, frp, metadata, recovery, root, swap, system, userdata, cache, dm devices; vold_device isn't one. `neverallowxperm` in domain.te only bars `ioctl { 0 }`. AOSP already has BLKPBSZGET here. |
| vold | vold_device:blk_file | ioctl (0x125e BLKROGET, 0x40081271 BLKBSZSET) | 2 | `allowxperm vold vold_device:blk_file ioctl { BLKROGET BLKBSZSET }` | vold.te's neverallowxperm rules cover FS encryption ioctls on dirs only; AOSP already grants BLKDISCARD BLKGETSIZE on vold_device. |
| vold | modem_efs_block_device:blk_file | getattr | 1 | `dontaudit` (mount.ntfs stats mmcblk0p45 probing; never grant vold modem EFS) | dontaudit is outside neverallow; doha_modem.te's own neverallow (write on efs) is untouched. |
| system_suspend | sysfs:file | read | 10 plain boot | covered by f69f702 | n/a |

Counts: 5 groups fixed here (4 allow/dontaudit lines in vendor, 1 in
system_ext), 1 group already fixed on master, 0 deferred; the `shell` and
fixture lines (about 120 lines over all runs) are left as harness noise.
**Untested**: nothing was compiled here (no secilc on the host) and no image
has these lines; the next image must show none of the five groups, and the NTFS
card must still mount and scan. The ioctl numbers are from the logs
(`BLKBSZSET` is `0x40081271` in `ioctl_defines`).

### Test-only helpers

Some helpers exist only to run tests on the phone. They are in a test
package that only keyed builds (`ADB_KEY` given to `build.sh`, the output
name ends in `-adbkey`) contain:

- `doha_timeout`: the bring-up timer. With `androidboot.doha.timeout=<s>` on
  the kernel command line it wipes userdata and reboots after that long.
- `doha_return` (`debug.doha.return=1`, or `/vendor/bin/doha_return.sh`): the
  wipe and reboot back to LineageOS on slot A.
  Since p1221w it stops zygote, tries `umount /data`, wipes, then re-reads
  the area and logs `-nowipe` and reboots to the bootloader if it is not zero (since backlog 556
  all 64 MiB, with the superblocks written last).
- `doha_adbwifi`: adb over Wi-Fi that wakes the phone.
- `doha_stayon`: with the bring-up timer, keeps the screen on while a cable is
  plugged in; without it, undoes that setting once (#1043, USB.md).
- `doha_usb_dmesg`: copies the early USB log lines to the kernel log.
- `doha_bootlog`: once per boot, copies the previous boot's pstore console and
  dmesg to `/data/local/tmp/bootlogs/<start>-<reason>/` (newest 10) and posts a
  notification saying whether the phone restarted by itself (#87, #998). Runs
  as uid shell, not root: notifications from root are dropped without an error.

Why they are not in every image: `debug.doha.return` lets any shell user
wipe the phone, and all of them run as `u:r:su:s0`, a domain that only
userdebug policy has (and permissive). A `user` variant build has no `su`,
so these could not start there at all. Our builds are the `userdebug`
variant (`breakfast ... userdebug`), keyed or not. `getprop ro.build.type`
still says `user` and `ro.debuggable` is 0, because LineageOS's init
overrides those properties at boot: don't judge the variant by them, use
`ro.build.flavor`. They have no domain of their own on purpose:
they are test aids, not part of the product.

The files are `rootdir/test/*` and `rootdir/test/doha-test.rc` (installed as
`/vendor/etc/init/doha-test.rc`), listed in `device-test.mk`. `build.sh`
adds `device-test.mk` to the product exactly when `ADB_KEY` is given, in the
same generated file that installs the adb key and sets
`ro.vendor.doha.adbkey_build=1`. `build.sh sync` also deletes the old
copies of these files from `out/`, which a plain build would keep.
`container-build.sh` then checks the image: the helper files must exist in a
keyed build and be absent in an unkeyed one, and an unkeyed build must have
no `debug.doha.return`, `doha_timeout` or `u:r:su:s0` in `/vendor/etc/init`.

How to tell which kind an image is: `getprop ro.vendor.doha.adbkey_build`
prints 1 and the build number starts with `adbkey.`; `ls
/vendor/etc/init/doha-test.rc` exists; `-adbkey` is in the image folder's
name. Never publish or hand out a keyed image.

The helpers a release does need have their own domains
(`sepolicy/vendor/doha_helpers.te`):

- `doha_rtc` (`doha_rtc.sh`): the wall clock across reboots (#201). It may
  set the time (CAP_SYS_TIME), read the RTC's sysfs files and use its own
  directory `/data/vendor/doha` (label `doha_rtc_data_file`), nothing else.
- `doha_battery` (`doha_battery.sh`): the battery level across reboots
  (#302, `PMI632-CHARGER.md`). It may read and write the charger's `cc_saved`
  (label `sysfs_doha_cc`), read the battery and RTC sysfs files and use its
  own directory `/data/vendor/doha_battery`, nothing else.
- `doha_usb_bind` (`doha_usb_bind.sh`): binds the USB gadget for MTP and PTP
  (#254). It may use the gadget's configfs and the FunctionFS endpoints.
  Only init may set `sys.usb.state` (platform neverallow), so the script
  now sets `vendor.doha.usb.bound` and `init.doha.rc` copies it.

Both scripts start with `#!/vendor/bin/sh` and the services have no
`seclabel`: init puts them in their domain because of the script's file
label (`file_contexts`). `host_init_verifier` accepts both rc files.

The bring-up timer's chain in a keyed build (it armed on p1220b, permissive;
`debug.doha.return` wiped and returned there too): `androidboot.doha.timeout=N` on the command line,
which the kernel exports as `ro.boot.doha.timeout`; `/vendor` is mounted in
first stage, so init has read `doha-test.rc` before `early-init`; `on
early-init && property:ro.boot.doha.timeout=*` starts service `doha_timeout`
(`u:r:su:s0`), which runs `/vendor/bin/doha_timeout.sh N`; the script arms
`/sys/class/rtc/rtc0/wakealarm`, waits on `/dev/rtc0`, and at the deadline
runs `/vendor/bin/doha_return.sh doha-timeout`, which refuses on slot A,
zeroes the first 64 MiB of userdata and sets `sys.powerctl`
`reboot,doha-timeout`. If that doesn't take the phone down in 180 s, the timer
resets it with sysrq. An unkeyed build has none of these files, so the
command-line property does nothing there.

## 25. Battery level (#302)

The health HAL (`android.hardware.health-service.example`) needs no setup: it
takes the first supply of type Battery, `pmi632-battery`. What it reports,
what the driver may and may not write, and how to switch charging on:
`PMI632-CHARGER.md`, "State after #302". Built 2026-12-17; run on battery as p302u (2026-12-21, no jump at unplug or re-plug, #302 comment 12469), later runs in `PMI632-CHARGER.md`.

- SELinux: `genfs_contexts` labels the charger's `power_supply` folder
  `sysfs_batteryinfo` and the wakeup sources of both supplies `sysfs_wakeup`.
- The HAL wakes the phone every 10 minutes on battery and every minute with a
  cable in, which it didn't do without a battery. Compare drain runs (#232)
  only with runs that have the driver too.
- Expected in Settings and `dumpsys battery`: plugged in, status "not
  charging" (4), a level that drops under load, no current.
- TEMPORARY: keyed test builds don't shut down at 0 %
  (`overlay-temp-302-no-battery-shutdown`). `container-build.sh` fails a build
  without `ADB_KEY` that has it.

## 26. Mobile data: the switch in Settings (#229)

Mobile data works (p1221a, 2026-12-17, IPv4 on LTE). **Owner's decision,
2026-12-18: mobile data simply follows Android's switch, as on stock Android
and LineageOS. The product asks for no consent per SIM**: no ROM does, and
every attempt (the "on, off, on with this SIM in" rule of #229, the approval
properties and the dialog of #306) cost more complexity than it was worth.
That code is removed: the radio service no longer stores or publishes anything
about the SIM (`persist.vendor.radio.open.data_sim`,
`vendor.radio.open.approve_sim` / `approval_needed` and the `setup_finished`
copy are gone; sepolicy, `property_contexts` and the .rc went with them). The
#306 dialog branch (`sim-dialog-306`) is dropped, not merged. Written at the
desk; **not run on the phone yet**.

What decides now (qcom-open-daemons `daemons/radio-hal`, README "Mobile
data"): the radio service makes a data call only if

1. `persist.vendor.radio.open.data` is `1` (`device.mk`): the kill switch.
   `adb root`, `setprop persist.vendor.radio.open.data 0` keeps data off, also
   across reboots. Unset or unreadable is off.
2. Android reported its switch as on (`setUserDataEnabled`).
3. A SIM is in and its ICCID is read, and the modem confirmed card events
   (these two checks stay from the SIM-swap work; any SIM is fine, nothing
   is remembered about it). Calls end on any SIM change (card removed, or
   another ICCID seen, also without a removal; host test
   `swap_without_a_removal_seen_closes_the_gate`), whatever the gate says:
   Android sets one up again if its switch is on. Still to check on the
   phone.

With the switch off the service still refuses every request, also those
Android lets through (IMS, MMS, emergency APNs), see the README; IMS (VoLTE)
would need an exception.

Defaults in the image (`device.mk`, checked in the built image by
`container-build.sh`): `ro.com.android.mobiledata=false` (the switch is off
until someone turns it on, also after a wipe) and
`ro.com.android.prov_mobiledata=false` (no data before setup is finished).
LineageOS' setup wizard doesn't touch data. A new SIM inherits "on" from the
switch (one slot, one switch for all SIMs; `GlobalSettingsHelper`): that is
Android's behaviour on every ROM.

**Test unit only (not in any image):** `mainline/android/test-boot.sh`
runs `sim_guard` after every boot that brings Android up (`run`, `restart`,
`boot-fresh`) and before `watch`, the EFS check and the Wi-Fi check. It waits
up to 60 s for the SIM to load, runs `svc data disable`, and returns success
only when no costly data can happen:

- no SIM (every slot `ABSENT`): fine;
- `getprop gsm.sim.operator.alpha` is `DataSIM` (this copy's placeholder: put your operator's name in the scripts): fine, nothing is written;
- any other SIM (another operator, unknown name): it sets
  `persist.vendor.radio.open.data 0` over adb root and reads it back.

If adb is not root (it tries `adb root` first) and the SIM is not confirmed
the data-plan SIM or absent, or the SIM never loads, or the property can't be set, the
guard fails and the subcommand stops (`watch`, `modem`, `wifi`, `restart`,
`boot-fresh`: exit 1; `run`: exit 6 after saving its logs). Its output always
prints the current `persist.vendor.radio.open.data`.

It never writes `1`. The property is persistent, so after one boot with another SIM
it stays `0`: a data test sets it to `1` explicitly
(`adb root; adb shell setprop persist.vendor.radio.open.data 1`, then check
the SIM is the data-plan one first, CLAUDE.md) and sets it back to `0` afterwards, with
`svc data disable`. Anyone who turns data on by hand (`svc data enable`)
does the same check first.

The guard runs once per boot. **After a SIM swap while the phone is up, the
operator must re-run it**: `mainline/android/test-boot.sh sim-guard` (it sets
`device_provisioning_mobile_data 0`, runs `svc data disable`, the guard and
the data check), and only then switch anything on. By hand the same is:
`adb root; adb shell 'settings put global device_provisioning_mobile_data 0;
svc data disable'; adb shell getprop gsm.sim.operator.alpha`, and if that
isn't the data-plan SIM's, `adb shell setprop persist.vendor.radio.open.data 0`.

Phone checks for the next image, first without a SIM, on wiped userdata:

1. `getprop` (as root): `ro.com.android.mobiledata` and
   `ro.com.android.prov_mobiledata` `false`, `persist.vendor.radio.open.data`
   `1`; none of the removed properties exist. `settings get global
   mobile_data` is 0.
2. Radio log: `mobile data switch: off`, no denial for `hal_radio_open`.
3. With the data-plan SIM, switch off, Wi-Fi off, five minutes: no
   `rmnet_data*` address. Switch on **once**: address and ping within
   seconds (no off, on needed). Off: gone within 5 s. On, reboot: it comes
   back. `setprop persist.vendor.radio.open.data 0`: gone within 5 s, `1`:
   back within about 15 s. Before this, `setprop
   persist.vendor.radio.open.data 1` (it may be `0` from an earlier
   boot with another SIM, see above); back to `0` after.
4. With a SIM where data costs money in, `device_provisioned=0` (right
   after a wipe) and Android's switch off: no `rmnet_data*` address (`adb shell
   ip addr`, IPv6 too: the internet PDN can be IPv6-only) and no
   `ni{MOBILE` ... `CONNECTED` in `dumpsys connectivity`, after the boot and
   after a SIM swap with `test-boot.sh sim-guard`. `device_provisioning_mobile_data 0`
   stays set (the guard's callers do it).

## 27. DRM: ClearKey only (#368)

Shipped: `android.hardware.drm-service.clearkey` (AOSP, Apache-2.0) in
`device.mk`. It is a vendor binary in `/vendor/bin/hw/` that serves the
AIDL `IDrmFactory/clearkey` and `ICryptoFactory/clearkey`; the module
brings its own `.rc` and VINTF fragment, and AOSP's sepolicy already
covers it (`hal_drm_clearkey`), so `manifest.xml` and `sepolicy/` are
unchanged. Cuttlefish uses the APEX alias
`android.hardware.drm@latest-service.clearkey`; the plain binary avoids a
vendor APEX. A lazy variant (`...drm-service-lazy.clearkey`) exists but
nothing needs it. ClearKey decrypts in software, so it needs no secure
decoder.

Not shipped: Widevine. It is closed source from Google, only for
licensed OEMs, and L1 needs Qualcomm's TrustZone, which the mainline
image doesn't have. Apps that need Widevine (Netflix, Disney+, Prime)
will not play; DRM-free and ClearKey content does.

Phone test (passed in combined image p1222c, ticket comment 12866):
1. `adb shell service list | grep -i drm` shows
   `android.hardware.drm.IDrmFactory/clearkey` and `ICryptoFactory/clearkey`;
   `adb shell ps -A | grep clearkey` shows the process (user `media`).
2. `adb shell dumpsys media.drm` lists the ClearKey plugin
   (`e2719d58-a985-b3c9-781a-b030af78d30e`). Record whether it also lists the
   legacy in-process plugin from `base_vendor.mk` and whether that
   conflicts.
3. `adb shell logcat -d | grep -i 'avc.*clearkey'` shows no denials.
4. Playback: a ClearKey DASH sample in the ExoPlayer demo app (needs an
   APK; no `cmd media.drm` tool exists in AOSP). The Widevine UUID
   `edef8ba9-79d6-4ace-a3c8-27dcd51d21ed` must report unsupported.
5. Optional: `VtsHalDrmTargetTest` if tradefed is available.

## 28. Who sets verifiedbootstate=green and device_state=locked (#230, desk only)

The phone's bootloader is unlocked, and ABL says so: the kernel command line of every mainline boot
carries `androidboot.verifiedbootstate=orange` (and `androidboot.bl_state=2`;
`logs/hw/boot6-157a-console-ramoops.txt:73`, and the `doha5: cmdline:` lines there). The `green` and
`locked` values do not come from ABL, from our boot header or from `mainline/`: a grep of
`mainline/` and this doc for `verifiedbootstate`, `vbmeta.device_state` finds no setter. The setter is
LineageOS's own patch to Android init, `SetSafetyNetProps()` in
`system/core/init/property_service.cpp:1409-1426` (24.0 tree; the mainline tree `doha-24.0-mainline` has the same
file): it runs in `PropertyInit()` (line
1447, any non-recovery boot) before `ProcessKernelCmdline()`, and sets `ro.boot.flash.locked=1`,
`ro.boot.verifiedbootstate=green`, `ro.boot.vbmeta.device_state=locked`, `ro.boot.veritymode=enforcing`
and the `vendor.boot.*` twins. `ro.*` properties are write-once, so the cmdline's `orange` loses:
`init: Init cannot set 'ro.boot.verifiedbootstate' to 'orange': Read-only property was already set`
(`logs/hw/pre-boot1-console.txt:124`). First-stage AVB is not involved (our boot is not AVB-verified; there is
nothing to set it from). `init.cpp:676` derives `ro.boot.flash.locked` from the (already green) state.
So the lie is in the image's init, identical on LineageOS builds, and no cmdline word can override it.
For KeyMint (#230): our software KeyMint takes its whole root of trust from these `ro.boot.*`
properties (section 28a), so it reports green/locked too, a false but "strong" claim. An honest
`orange`/unlocked needs a change to `SetSafetyNetProps()` (init patch, not vbmeta, not the boot
header); 28a lists which VTS tests would then pass. Not changed here: owner decides.

Confirmed on the phone (p1223b, #230 c14076, `logs/p1223b/getprop.txt:294,312,313` and the cmdline in
`logs/p1223b/pstore-recovery-reboot.txt:76-77`, orange at :76, bl_state at :77): props `flash.locked=1`, `vbmeta.device_state=locked`,
`verifiedbootstate=green`, while the cmdline has `androidboot.verifiedbootstate=orange` and
`androidboot.bl_state=2`. Tests affected (table in "KeyMint VTS on p1220c", rows `BootloaderIsUnlocked`
and `VbStateIsUnverified`): both fail because the HAL attests what the properties say, not what ABL
passed. Source line check of 2026-12-23 (24.0 tree `system/core/init`): `SetSafetyNetProps()`
`property_service.cpp:1409`, its call at `:1447` (before `ProcessKernelCmdline()` at `:1454`),
`export_oem_lock_status()` `init.cpp:671`. Nothing under `mainline/android` sets these properties.

Duplicated `androidboot.slot_suffix`: the cmdline has two, `_b` (first, `pstore-recovery-reboot.txt:76`, the
one our boot test images carry) and `_a` (later, `:77`). Init takes the first: `ro.boot.slot_suffix` is `_b` (`getprop.txt:309`) and the
second is refused with `init: Init cannot set 'ro.boot.slot_suffix' to '_a': Read-only property was already
set` (`pstore-recovery-reboot.txt:531`).

Decided 2026-12-24 (orchestrator, engineering choice; the "owner" label on these two questions was the
orchestrator's own): (1) the regular mainline image keeps reporting green/locked. That matches the LineageOS
builds, and the property is only a claim: KeyMint attests whatever the HAL reads at service start. Play
Integrity needs a green verified boot state, and users report that spoofing orange to green is what lets
custom ROMs pass Device Integrity (web search 2026-12-25, XDA "Play Integrity Fix" thread, e.g.
https://xdaforums.com/t/module-play-integrity-fix.4607985/page-471; forum posts, not Google documentation;
the same posts say orange/yellow cannot pass STRONG_INTEGRITY and that the TEE can still reveal the real
state, which does not apply to our nonsecure KeyMint). (2) `BootloaderIsUnlocked` and `VbStateIsUnverified`
stay expected failures
(`mainline/android/tests/fixtures/km-vts-expect/expected-p1220c.txt:27-28`). A truthful mainline-only variant
(section 28a) stays a future item for when somebody wants attestation without Play Integrity spoofing.

### 28a. Where the nonsecure KeyMint takes its root of trust (#230, backlog 253, desk only)

Section 28 left open whether the KeyMint TA reads `green`/`locked`. It does: ours is the software
KeyMint (`hardware/interfaces/security/keymint/aidl/default`, service `vendor.keymint-default`), and
its root of trust is **only** system properties read by the HAL service wrapper, never a bootloader
value (24.0 tree). `main.rs:61` calls `send_boot_info_and_attestation_id_info()` once at service
start (before the binder services are registered), which sends `get_boot_info()`
(`default/hal/lib.rs:127-187`, its own comment: "only suitable for ... an emulator") to the in-process
TA (`SetBootInfo`). The TA accepts it once and only while `in_early_boot` (`system/keymint/ta/src/lib.rs:596-615`),
so a later change of a property does not reach it before the next service start. `early_boot_ended`
(`system/keymint/hal/src/lib.rs:365`) is not called by the wrapper; keystore2 forwards
`earlyBootEnded` to the HAL after boot, and that only closes the `SetBootInfo` window
(`ta/src/lib.rs:1053`).

| Field | Source (file:line) | Value now on mainline (p1220c `getprop.txt`) | Value if `SetSafetyNetProps()` were removed |
|---|---|---|---|
| verifiedBootState | `ro.boot.verifiedbootstate`: green 0, yellow 1, orange 2, red 3, anything else 2 (`default/hal/lib.rs:156-169`) | `green` (:407) -> 0 VERIFIED | cmdline `orange` (ABL) -> 2 UNVERIFIED |
| deviceLocked | `ro.boot.vbmeta.device_state`: `locked` true, anything else (also absent) false (`lib.rs:133-143`) | `locked` (:406) -> true | property absent: init sets it only from first-stage AVB, our boot has none, and the cmdline has no `vbmeta.device_state` -> logged as unknown, false (unlocked) |
| verifiedBootKey | `ro.boot.vbmeta.public_key_digest` hex, but only if locked; else 32 zero bytes (`lib.rs:144-155`) | property not set -> 32 zero bytes (locked path, decode of the all-zero default) | 32 zero bytes (unlocked path) |
| verifiedBootHash | `ro.boot.vbmeta.digest` hex, default 32 zero bytes (`lib.rs:128-132`) | property not set -> 32 zero bytes | 32 zero bytes (same, nothing sets it) |
| boot patch level | `ro.vendor.boot_security_patch`, fallback `ro.build.version.security_patch`, fallback 1970-09-19 (`lib.rs:172-178`) | `2026-11-01` (:716) | same |
| OS version, OS patch level | `ro.build.version.release`, `ro.build.version.security_patch` (`system/keymint/hal/src/env.rs:21,26,118-120`), via `send_hal_info` (`main.rs:64`) | from the build | same |
| vendor patch level | `ro.vendor.build.security_patch` (`env.rs:27,122`) | `2026-11-01` (:722) | same |

Not zeros by design: only key and hash are, because nothing on this boot path (ABL, no AVB
verification of boot) supplies a digest or key. `ro.debuggable` is 0 (:575); the VTS only looks at it
inside the AVB branch described next.

Effect on the 22 attestation failures of PR #450 (table in "KeyMint VTS on p1220c"). Two facts decide:
`verify_root_of_trust()` runs its whole AVB block (digest at :2173-2175, device_state, `ro.debuggable`)
only if `ro.boot.vbmeta.device_state` is non-empty (`avb_verification_enabled()`,
`KeyMintAidlTestBase.cpp:179`); and the state branch at :2215-2231 wants, for `orange`, state
UNVERIFIED and an all-zero key.
- **All 22 would pass.** Without `SetSafetyNetProps()` the property is absent, so the digest check
  (:2173-2175) is skipped, and `orange` + UNVERIFIED + zero key (:2227-2229) match what the HAL
  attests. The two causes named in #450 (digest property empty vs 64 hex, green with a zero key) both
  disappear. Setting only `device_state=unlocked` plus `orange` but leaving the digest absent would
  instead fail :2173 again, so the properties must be removed, not "fixed".
- **Two of the three `BootloaderStateTest` rows would also pass**: `BootloaderIsUnlocked` (attested
  locked false) and `VbStateIsUnverified` (attested UNVERIFIED, and its property check wants `orange`).
  This corrects #450's remark that software KeyMint "defaults to locked": it follows the property.
- **Unchanged**: `BootloaderStateTest.VbmetaDigest` (attested hash is zeros, the test wants the vbmeta
  digest; needs a real `ro.boot.vbmeta.digest`, which nothing on our boot produces),
  `NewKeyGenerationTest.DeviceIdAttestationDisabled` and `InstanceTest.AidlVersionInFeature`.
- Not run: this is read from the source and the p1220c logs, not from a boot without the patch.
  Whether the tests really pass needs a build with `SetSafetyNetProps()` disabled (a LineageOS init
  patch, so it changes the regular ROM's behaviour; decided 2026-12-24 not to, see section 28). Side effect to
  expect: `ro.boot.flash.locked` becomes 0 (`init.cpp:676`) and Play Integrity / SafetyNet
  spoofing is lost; a mainline-only init variant avoids touching the LineageOS build.

## 29. prng_seeder hangs on every boot: no hwrng (#87, desk only)

Seen in every p1223f boot (`logs/p1223f-1/dmesg-b1.txt`, also r1-r3):
`prng_seeder: Hanging forever because setup failed: Timed out initializing
conditioner ... HWRNG read failed ... No such device (os error 19)`, ~0.1 s
after the service starts (~9.44 s uptime).

**Cause.** AOSP's `prng_seeder` (`system/security/prng_seeder/src/main.rs`)
reads `/dev/hw_random` (`--source`, default) and retries until its
`timeout_ms`. The node exists (misc device from the always-built hwrng core)
but has no current source, so read fails with ENODEV. The Qualcomm driver is
the only candidate: the DT node `rng@1b53000` (`qcom,prng-ee`, clock
`GCC_PRNG_AHB_CLK`) matches `qcom-rng.c`'s of_match table, so the compatible
is right. But `CONFIG_HW_RANDOM_QCOM=m` (defconfig; `config-doha.fragment`
doesn't touch it) and our init loads no modules (see the `=y` notes in the
fragment for RMTFS and FastRPC), so `qcom-rng.ko` is never built into the
image or loaded: the node never probes. Matching evidence: the p1223f
`.config` has `HW_RANDOM_QCOM=m`, no `qcom-rng.ko` is in any module list,
and dmesg shows `gcc-sm6125 ...: sync_state() pending due to 1b53000.rng`
(the clock controller waits for a consumer that never binds). The other
hwrngs in the config (`ARM_SMCCC_TRNG`, `OPTEE`, `ATMEL`, `VIRTIO`) are =y but
have no device on this phone.

**CRNG.** The kernel CRNG is not affected: logcat has `random: crng init
done` at ~5.3 s uptime, before prng_seeder starts (9.4 s), so it was seeded
without the hwrng (CPU jitter entropy; a guess, no `random:` line says which
source). `/dev/urandom` consumers are fine.

**Consequence.** Only BoringSSL's Android `passive.cc` uses the socket
`/dev/socket/prng_seeder`, and only from `RAND_need_entropy` (the FIPS module
asking for extra seed). It falls back to `CRYPTO_sysrand` (the kernel CRNG)
if the connect or read fails. Caveat: init creates and listens on the socket,
so a client's connect succeeds even though the daemon is parked and never
accepts, and its read then blocks (no timeout). So a FIPS-module entropy
request would hang instead of falling back. Nothing in the p1223f logcat
shows a stuck process, so this has not been seen to bite, and a non-FIPS
libcrypto never calls it. keystore2 does not use the daemon. No software
fallback in prng_seeder: never weaken the RNG.

**Proposed fix (kernel config, not applied: no kernel build, no phone).**
Build the driver in, like RMTFS and FastRPC:

```
--- a/mainline/config-doha.fragment
+++ b/mainline/config-doha.fragment
@@ Modem (#150) ... CONFIG_QCOM_FASTRPC=y
+# hwrng for Android's prng_seeder (#87 section 29 of ANDROID-USERSPACE.md):
+# =m in defconfig and the init loads no modules, so /dev/hw_random had no source.
+CONFIG_HW_RANDOM_QCOM=y
```

Then `/dev/hw_random` has a current source, `prng_seeder` initialises and the
daemon's `sync_state` hold on `gcc-sm6125` clears. Check after a boot:
`cat /sys/class/misc/hw_random/rng_current` is `qcom_hwrng`, dmesg has no
"Hanging forever", `1b53000.rng` is gone from the sync_state line.
Risk to check on the phone: the PRNG block is read directly (`prng-ee`, no
SCM). If TrustZone protects it, the first read faults, and as a built-in
driver that would be an oops at boot rather than a failed module load; the
upstream SM6115/SM8250 DTs use the same compatible, which is the reason to
expect it works. If it faults, fall back to disabling the service on
mainline (`.rc` override with `disabled`), which is only acceptable because
the CRNG is seeded without it and nothing else needs the daemon.

Candidate change on branch hwrng-qcom-87 (PR #558), untested on the phone.

**p1223i-1 result (PR #558 alone was not enough).** p1223i had
`CONFIG_HW_RANDOM_QCOM=y` (its `.config`, `qcom_rng_probe` in `System.map`)
and dmesg no longer lists `1b53000.rng` in a `gcc-sm6125` sync_state line,
so the driver bound. Still `rng_current` = `none`, `/dev/hw_random` read
ENODEV, prng_seeder "Hanging forever" at 9.99 s. Cause: v7.4's
`drivers/char/hw_random/qcom-rng.c` (the crypto_rng interface is gone)
registers a hwrng only for `qcom,trng`. For `qcom,prng-ee` the match data has
`hwrng_support = false`, so probe prints "TRNG support not detected" and
returns 0 with nothing registered. No avc for prng_seeder: open succeeded,
read failed with ENODEV from the empty hwrng core.

**Fix (branch hwrng-fix-558, needs an image test).** Patch 0236 sets
`hwrng_support = true` for `qcom,prng-ee`. The hwrng path only enables
`GCC_PRNG_AHB_CLK` and reads `PRNG_STATUS`/`PRNG_DATA_OUT`; it never writes
the config registers TrustZone owns. The vendor msm-4.14 kernel does the same
on this phone (`trinket.dtsi` `qrng@1b53000`, `qcom,msm-rng`,
`qcom,no-qrng-config`, msm_rng `hwrng_register`), so the block is readable
from Linux. Upstream only vouches for the newer `qcom,trng` entropy source,
so `cmdline-doha.txt` adds `rng_core.default_quality=0`: the kernel mixes the
PRNG output into its pool but credits no entropy for it (no faked entropy;
the CRNG is still seeded as before). Check: `rng_current` = `qcom_hwrng`,
`rng_quality` = `0`, no "Hanging forever", `head -c 64 /dev/hw_random | xxd`
from adb root gives data, no SError/oops near `1b53000`.

## 30. cgroup EACCES and the missing schedtune (#87, p1223f, desk only)

p1223f boot logs: 246 `libprocessgroup: AddTidToCgroup failed ... path=
foreground|background|""; process: Permission denied` from system_server
(pid 954, one thread), plus in init/dmesg `failed to open
/dev/stune/{foreground,background,top-app}/cgroup.procs`, `Failed to apply
HighPerformance/MaxPerformance process profile`, `failed to set task
profiles` x12 and `Failed to mount optional controller schedtune`. 0 avc.

- **schedtune** (stune): first API level 28 makes libprocessgroup load
  `task_profiles_28.json`, whose HighEnergySaving ... MaxPerformance
  profiles join `schedtune` groups. The 7.x kernel has no schedtune (Android
  4.x only), the vendor `cgroups.json` makes it Optional (section above), so
  `/dev/stune` is an empty tmpfs dir and those joins fail with ENOENT.
  Harmless noise: the same names map to cpu/cpuset groups in the newer
  profile files, and with schedtune gone nothing is lost but the legacy
  boost. Wrong: nothing joined a `cpu` group at all. Fixed with a vendor
  `task_profiles.json` (section 38).
- **EACCES** is the kernel's v1 attach check, not DAC or SELinux: the
  `cpu` (/dev/cpuctl) and `cpuset` (/dev/cpuset) hierarchies are cgroup v1,
  and `__cgroup1_procs_write()` in this tree allows only root or a writer
  whose euid/suid equals the task's uid. system_server (uid 1000) moving an
  app (uid 10xxx) fails, after `open()` succeeded (the file is system
  0664 from init.rc). Android's kernels also accept CAP_SYS_NICE. The
  freezer and memory run on the v2 tree (`/sys/fs/cgroup`) and are not
  affected; no errors are logged for them.
- **Consequence**: apps never leave the root cpu/cpuset group, so
  background apps get no reduced cpu.shares/uclamp or little-core cpuset and
  top-app gets no boost: worse responsiveness under load and more battery
  use from background work. Nothing crashes. Init-side writes (uid 0)
  work, so system daemons are placed correctly.
- **Fix**: kernel patch 0227 adds `file_ns_capable(..., CAP_SYS_NICE)` to
  that check (no config option or product file can change it). Needs an
  image test: expect no `AddTidToCgroup` errors and apps' pids in
  `/dev/cpuctl/background/cgroup.procs` after leaving the foreground.
  The other init errors (`/dev/blkio/blkio.weight`,
  `cpu.uclamp.latency_sensitive`) are legacy files this kernel lacks.

## 31. Three BPF programs fail to load: no kernel BTF, no fuse-bpf (#87, p1223f, desk only)

Every p1223f boot (`logs/p1223f-1/dmesg-b1.txt` line 1240-1242, 25.08 s; same on r1-r3) has three
`BpfLoader-rs` errors. The tethering `netbpfload` and the other bpfloader files load fine (`btf:1` on
their maps), so BPF itself works; these three need more.

| Program | Error | Cause | Fixable by config? |
|---|---|---|---|
| `cputimeinstate/timeInState.bpf` | `No such process (os error 3)` | ESRCH is libbpf's "not found in kernel BTF" (`libbpf.c:8113`, plus CO-RE relocation). The program uses `bpf_core_read.h`, so it needs `/sys/kernel/btf/vmlinux`. Our `.config` has no `CONFIG_DEBUG_INFO_BTF`. The `tracepoint/sched/sched_switch`, `power/cpu_frequency` and `raw_tp/sched_process_free` hooks themselves exist (`TRACEPOINTS`, `BPF_EVENTS`, `PERF_EVENTS` are on). | Yes (BTF) |
| `dmabuf/dmabufIter.bpf` | `No such process (os error 3)` | `iter/dmabuf` is a BPF iterator. The kernel has it (`kernel/bpf/dmabuf_iter.c`, upstream since 6.16, built with `BPF_SYSCALL`), but attaching to the iterator target resolves `bpf_iter__dmabuf` through vmlinux BTF: same ESRCH. | Yes (BTF) |
| `fuseMedia.bpf` | `Failed to read fuse prog type: No such file or directory` | `bpfloader.rs:419` reads `/sys/fs/fuse/bpf_prog_type_fuse`. That file and `BPF_PROG_TYPE_FUSE` exist only in the Android common kernel's fuse-bpf patches (the source says "Remove this code when fuse-bpf is upstreamed"). `git grep bpf_prog_type_fuse p1223f` finds nothing. `FUSE_PASSTHROUGH=y` is upstream's different mechanism. | No: not in mainline (porting the ACK fuse-bpf series to 7.4 is a large out-of-tree job) |

Consequences (none visible at boot):
- timeInState: no per-UID CPU time-in-state / concurrent-time data (`/proc/uid_time_in_state` replacement
  used by `KernelCpuUidBpfMapReader`): batterystats' per-app CPU power attribution falls back to zero or
  the proc files, which this kernel lacks. Battery stats per app are wrong or empty; nothing breaks.
- dmabufIter: `dumpsys meminfo` / `dmabuf_dump` cannot list dma-buf owners by iterating the kernel
  (they fall back to `/sys/kernel/dmabuf/buffers` when `CONFIG_DMABUF_SYSFS_STATS` is on). Debug only.
- fuseMedia: MediaProvider's FUSE fast path (the BPF that lets the kernel answer lookups/getattr for
  `/storage/emulated` without a trip to userspace) is off. The FUSE daemon still works, only slower.
  Without it nothing fails; LineageOS on the 4.14 kernel does not have it either.

Fix for the first two: `CONFIG_DEBUG_INFO_BTF=y`. Its Kconfig needs `!DEBUG_INFO_REDUCED`
(set to `y` in the p1223f `.config`, `.config` line 10182), `!DEBUG_INFO_SPLIT`, `BPF_SYSCALL` (on)
and `PAHOLE_VERSION >= 122`. The host has `/usr/bin/pahole` v1.31 and the `.config` already has
`CONFIG_PAHOLE_VERSION=131`, so Kconfig sees it. Added to `config-android.fragment`:

```
CONFIG_DEBUG_INFO_REDUCED=n
CONFIG_DEBUG_INFO_BTF=y
```

Costs: DWARF is no longer "reduced", so the vmlinux (already 507 MB) and the link/pahole step grow
(minutes of build time; with LTO the pahole pass runs on the final vmlinux). The BTF blob (about
4-6 MB for an arm64 defconfig-sized kernel, guess) is embedded in vmlinux and so in `Image` (48 MB now);
the boot cost is a bigger image to decompress and read, no runtime cost. `MODVERSIONS=n` is already
set here, so there is no clash with `GENDWARFKSYMS`. **Needs an image test:** build, boot, check
`/sys/kernel/btf/vmlinux` exists, that the `BpfLoader-rs` errors for timeInState and dmabufIter are gone,
and that `/sys/fs/bpf/prog_timeInState_*` appear. Not built or booted on the phone. Rust
(`CONFIG_RUST=y`) and BTF together may need `RUST_DEBUG_INFO`-related care if pahole chokes on the
rust DWARF: if the build fails there, the BTF pass is the first suspect.

## 32. Logcat error census of p1223f-1, non-cgroup tags (#87, desk only)

Census of the `E` lines of `logs/p1223f-1/logcat-b1.txt` (first boot after a
wipe, 2798 `E` lines) and `logcat-r1.txt` (restart of the same userspace).
Line types are grouped with pids and numbers stripped. Baseline for "also on
stock": `logs/boot24-live-0654/logcat.txt`, a plain boot of LineageOS 24 on this
phone (slot A, downstream kernel). The cgroup tags (`libprocessgroup`, `init:
failed to set task profiles`: 497+12 in b1, 373+12 in r1) are covered by PR 560
and left out. Classes: (1) AOSP/LineageOS noise, also in the baseline;
(2) mainline-specific but harmless; (3) a defect worth a ticket (all minor).
Desk work: no phone was used. Baseline counts are from one log, so "base 0"
means "not seen there", not "impossible".

| tag | type | b1 / r1 | class | note |
|---|---|---|---|---|
| SystemServiceRegistry | `No service published for: jobscheduler` (+ `dropbox`, `ethernet`, `fingerprint`, `face`, `personal_context`), 21 stack traces + `Manager wrapper not available` | 431 / 584 | 1 | see "jobscheduler" below. Baseline has 397 lines of the same kind |
| ActivityThread | `Failed to find provider info for com.google.android.setupwizard.partner` | 420 / 418 | 1 | one process (`org.lineageos.setupwizard`, pid 2368), 419 times in under 2 minutes: the setupcompat `PartnerConfigHelper` queries a Google partner provider on every layout and logs when it is absent. Baseline 1-3 only because that phone's wizard was finished. Not a defect on LineageOS without GMS |
| SupplicantStaIfaceHalAidlBase | one `ISupplicant is null` before the HAL is up (also in baseline), then `ISupplicantStaIface.setBtCoexistenceScanModeEnabled` 5, `setSuspendModeEnabled` 4, `stopRxFilter` 2, `setCountryCode` 1, `getMacAddress` 1 `failed with service specific exception (code 1)`, rest are stack lines | 275 / 275 | 2 | 13 real failures x ~20 stack lines. Baseline: none. These calls end in wpa_supplicant driver-private commands that the mainline Wi-Fi stack rejects. Wi-Fi works (`wifi-check.txt`: wlan0 up, HAL, regulatory domain NL). Effect: no Wi-Fi suspend-mode or RX-filter tuning (some standby battery cost); worth a low-priority look, not a ticket yet |
| FileLog | launcher3 `Error writing logs to file`: `/data/user/0/com.android.launcher3/files/log-0` ENOENT | 114 / 76 | 2 | 6 events x ~19 lines (4 in r1). Launcher writes before its `files/` dir exists, right after the wipe. Only a debug log |
| SmsApplication | `com.android.messaging lost android:receive_wap_push (fixing)` 54 and `read_cell_broadcasts (fixing)` 54, plus 3 `does not have OP_WRITE_SMS (fixing)` | 108 / 16 | 1 | see "wap_push" below |
| ConnectivitySettingsManager | `IllegalStateException: Carrier config loader is not available` / `Failed to get config from carrier config` | 71 / 71 | 1 | SystemUI/Settings ask for carrier config before the phone process has it. Baseline 90 |
| NxpTml | `NFCC - Error in Read` (after `Read Timeout`) 64, `Write errno : 6` (ENXIO) with `Error in Write - Retry` 24/18 | 68 / 62 | 3 (low) | baseline 0. NFC is on and `nfc-check` passes (service up, IRQ quiet, no nq-nci dmesg errors), so it is not broken, but the HAL's first writes fail and its reader times out repeatedly with no tag. Needs a tag read to say whether it matters: part of the NFC card/tag test, no separate ticket |
| system_server | `No package ID f found for resource ID 0x..f..` 28, `Failed to query component interface for required system resources` 6 | 46 / 24 | 1 | same lines in baseline (15 and 9) |
| init | `Could not find 'aidl/activity' for ctl.interface_start` 8 / 7; fs_mgr `Could not set up logical partition` 2 and the first-boot format of `/data` ("wiped and formattable. Format it") in b1; `Init cannot set ro.boot.verifiedbootstate / slot_suffix`, `Failed to read vbmeta partitions`, `Failed to copy /avb into /metadata/gsi/dsu` in r1 | 40 (28 non-cgroup) / 31 (19) | 2 | our boot has no vbmeta, one slot's super partition entries and no stock DSU data, so these are expected (see sections 28 and 29). `aidl/activity` is servicemanager asking init to start a lazy interface that no `.rc` provides; baseline 0, no visible effect (activity is registered by system_server) |
| AppWidgetManager | `User 0 must be unlocked for widgets to be available` | 35 / 42 | 1 | baseline 3 per event (it prints a stack); user unlock comes seconds later |
| NfcEventLog | `Failed to create directory for /data/nfc/event_log.binpb.new` | 32 / 32 | 2 | `/data/nfc` does not exist and nothing creates it (stock: baseline 0, creator not identified). Only the NFC event log is lost. Candidate for a one-line `mkdir` in our init rc, with the NFC work |
| UsbDeviceManager | `/sys/class/android_usb/android0/state` ENOENT, `could not open /dev/usb_accessory` | 25 / 25 | 2 | legacy gadget paths of the downstream kernel; mainline uses configfs. ADB and MTP work (`usb.out`). Accessory (AOA) mode is not available: an app-visible loss, already implied by the USB gadget notes |
| IptablesRestoreController | `Extension quota2 is not supported, missing kernel module?` | 24 / 24 | 2 | 6 events x 4 lines; needs `xt_quota2` (an Android-only module). netd falls back, see the quota2 notes above (line 753, #159). Baseline 0 |
| DisplayManager.PersistentDataStore | `/data/system/display-manager-state.xml` ENOENT | 24 / 0 | 1 | first boot after a wipe only; the file does not exist yet |
| SatelliteController | `mSatelliteSessionController is not initialized yet`, `mSatellitePhone is null` | 22 / 20 | 1 | baseline 48; Telephony starts before its satellite session |
| APM_AudioPolicyManager | `invalid volume index range in the curve` + dump table | 0 / 33 | 1 | baseline 12; printed by the dump after a restart |
| KernelCpuThreadReader | `/proc/self/time_in_state` missing, `Failed to initialize KernelCpuThreadReader` | 0 (1 line) / 22 | 2 | downstream-only procfs file; the reader is a stats collector (no app effect). Baseline 0 |
| JniUtils | `libjni_latinimegoogle.so not found` | 0 / 21 | 1 | LatinIME without the Google library, identical in baseline |

Class counts (lines, the tags above only, cgroup tags excluded): b1 class 1 =
1157, class 2 = 466, class 3 = 100; r1 class 1 = 1229, class 2 = 441, class 3 =
94. The other ~600 `E` lines of b1 are a long tail of 1-20 line tags.

**jobscheduler.** Not a failed service. The first `No service published for:
jobscheduler` (b1 line 4849, 17:34:42.476) comes from `SettingsProvider.
scheduleWriteFallbackFilesJob` (called from its settings write handler, thread
1161 in system_server) while `SystemServer` has not reached `StartJobScheduler`
(17:34:42.726; `Starting com.android.server.job.JobSchedulerService`, then boot
phases 480, 500, 520 all run). Three earlier occurrences (b1 lines 3830-3848,
before the clock was set) are the same race, plus the `dropbox` ones before
`StartDropBoxManager`. Stock LineageOS 24 shows the identical error (baseline:
`No service published for: jobscheduler` x9, one `Starting ...JobSchedulerService`). The
cost is that the Settings fallback-file job is not scheduled that one time; it
is scheduled again on the next settings write. No background work is lost. After
the service is up no further `jobscheduler` error appears in b1 or r1.

**wap_push.** Not a permission loop that needs a fix. `SmsApplication.
updateIfNeeded` runs on every `getDefaultSmsApplication` call from the phone
process (pid 1730) and rewrites `receive_wap_push` / `read_cell_broadcasts` when
the app-op mode is not `allowed`. The baseline log prints the same pair 7 times
on a plain boot, so the "fix" not sticking in the log is AOSP behaviour (the mode
read back stays the default one). b1 has 54 because that boot also runs the
setup wizard and the first Telephony start (28 events in the first
17:34 minute, 22 in 17:35, 4 in 17:36); r1 has 8, the same as stock. No
messaging functionality was tested on p1223f-1; SMS itself is covered by the
telephony tickets.

**Outcome.** No class 3 defect that blocks anything. Two small follow-ups, both
folded into existing work and not filed: create `/data/nfc` (NfcEventLog) and
check Wi-Fi suspend-mode / RX-filter commands (Supplicant) once battery
standby is measured. NxpTml needs a tag read to rate.

## Sources

- [Linaro: Dragonboard 845c in AOSP](https://old.linaro.org/blog/dragonboard-845c-in-aosp)
- [device/linaro/dragonboard](https://android.googlesource.com/device/linaro/dragonboard/)
- [Linaro: AOSP on Pixel3/PocoF1](https://old.linaro.org/blog/aosp-on-pixel3-pocof1-running-aosp-with-mainline-kernel-on-form-factor-devices)
- [Linaro: Mesa prebuilts README](https://source.devboardsforandroid.linaro.org/plugins/gitiles/linaro-vendor-package/+/fbe06e33f4c4081ed91d6b54e796c1a0872aacd1/src/db845c/mesa_prebuilt/README_UpdateMesaPrebuilts)
- [drm-hwcomposer issue 76 (db845c, v6.4)](https://gitlab.freedesktop.org/drm-hwcomposer/drm-hwcomposer/-/issues/76)
- [aospm on GitHub](https://github.com/aospm)
- [Collabora: Mesa on Android CI](https://www.collabora.com/news-and-blog/news-and-events/mesa-on-android-how-we-brought-turnip,-skiavk,-and-cuttlefish-to-ci.html)
- [Collabora: Android, enabling mainline graphics](https://collabora.com/news-and-blog/blog/2017/03/29/android-enabling-mainline-graphics)
- [Mesa issue 9453: turnip on Adreno 610](https://gitlab.freedesktop.org/mesa/mesa/-/issues/9453)
- [Mesa MR 20966: freedreno A610 support](https://gitlab.freedesktop.org/mesa/mesa/-/merge_requests/20966)
- [Mesa freedreno docs](https://docs.mesa3d.org/drivers/freedreno.html)
- [linux-msm (rmtfs, tqftpserv, qrtr, pd-mapper)](https://github.com/linux-msm)
- Local: `~/android/doha-24.0/{external/drm_hwcomposer,external/minigbm,external/mesa3d,hardware/interfaces,device/google/cuttlefish,device/motorola/amogus}`, `~/qcom-open-daemons`

### USB: why UsbDeviceManager was missing (p1215c, #254)

`dumpsys usb` showed only alsa_manager and settings_manager and `svc usb
setFunctions` threw at UsbService.setCurrentFunctions
(`Preconditions.checkState(mDeviceManager != null)`). Cause, from
UsbService's constructor: `mDeviceManager` is created only if
`/sys/class/android_usb` exists. That directory comes from the
Android-common kernel's gadget glue; the mainline kernel has only
`/sys/class/udc` (ConfigFS). The feature flag, the gadget HAL
(`android.hardware.usb.gadget.IUsbGadget/default`, found in the VINTF
manifest by usbd and the HAL in the p1215c logcat) and the properties
were all fine, and UsbPortManager is created only when a host or device
manager exists. Fix: `patches/frameworks/base/0001-usb-service-create-
UsbDeviceManager-with-a-udc.patch` also accepts `/sys/class/udc`, and the
overlay sets `config_enableUdcSysfsUsbStateUpdate=true` so connect/
configure state comes from the udc subsystem (the android_usb uevents
never arrive here). Untested on hardware: check `dumpsys usb` lists
"USB Device Manager", `svc usb getFunctions` answers, and the "USB state"
broadcasts follow the cable. The early-usb kmsg copy now drops `audit:`/
`avc:` lines (they filled its 60-line cap) and also runs at
`sys.usb.configfs=1`, not only at boot_completed.

### Follow-ups (usb-254-followup)

Written from the PR #271 review, not built or tested yet:
- Gadget HAL: for non-ffs modes (rndis, ncm, midi, adb) `setUsbConfig`
  now returns false when `sys.usb.state` has not reached the config after
  1 s, and the callback gets FUNCTIONS_NOT_APPLIED instead of SUCCESS. The
  ffs modes are still not waited for (doha_usb_bind binds them later).
  The teardown ("none") stays lenient.
- The "already in that mode" shortcut needs `sys.usb.state` to equal the
  request as well as `sys.usb.config`.
- `doha_usb_bind.sh` reads `g1/UDC` back after writing it and logs a
  failure to logcat and kmsg (and no longer sets `sys.usb.state` then);
  the two ncm actions in init.doha.rc call the script in `verify` mode
  for the same check (init's `write` reports nothing).
- Re-setting `vendor.usb.config` to the same value: only a comment in
  init.doha.rc, no change. Still open: seclabels `u:r:su:s0` and the
  hal_usb_gadget_default sysfs reads (later ticket).

#### p1215e results (2026-12-15, #254, commit bc9058c)

Image `p1215e-adbkey`, logs `~/doha/mainline/logs/p1215e/`. Boot: adb up,
`sys.usb.config/state/vendor.usb.config` all `adb`, dumpsys usb has device_manager.
`svc usb setFunctions mtp|ptp|rndis`: each applied (HAL "setCurrentUsbFunctions
0x5 -> ffsmtp,adb" etc., "called successfully", teardown completed every time,
`sys.usb.state` = the config, host ids 4ee2 / 4ee6 / 4ee4, adb stayed up). No
FUNCTIONS_NOT_APPLIED seen. Plain `setFunctions adb` is a no-op (stays rndis);
`setFunctions none` returns to 4ee7 (adb only). MTP: with keyguard dismissed,
mtp-detect lists "Internal shared storage"; mtp-getfile of a 1 MB file matches
sha256 (0199d4e0...). mtp-sendfile fails ("Invalid Object Handle", root or
Download/ as parent; not analysed). After every MTP session ends the gadget
falls back to adb-only (4ee7), so each libmtp tool needs its own
`setFunctions mtp`; once adb vanished from the host for ~70 s after a failed
send (4ee2 still enumerated), then came back. RNDIS: host gets
enx<mac> (DOWN), phone usb0 UP with 10.120.188.142/24; the host side
needs root (not available), so no ping.

#### p1215e MTP upload (2026-12-15, #254)

Image `p1215e-adbkey`, run `p1215e-2`, logs `~/doha/mainline/logs/p1215e-2/`.
The earlier "Invalid Object Handle" on `mtp-sendfile` was a libmtp client
problem, not the gadget or MtpServer: with the real parent id it works.
`mtp-sendfile up.bin 9` (9 = Download from `mtp-folders`) and
`mtp-sendfile up3.bin /Download` both uploaded 1 MB; on the phone both files
in /sdcard/Download match the host sha256 (715f5616...). `mtp-sendfile
up2.bin 4294967295` never reached the phone: libmtp looks the parent up in
its own folder list and prints "Parent folder could not be found" (root
needs a different libmtp invocation, not worth more time). MtpServer logged
"handle: 30, parent: 9". Fallback to adb-only after each session: the host
closes the session, `MtpServer: request read returned -1, errno: 108`
(ESHUTDOWN), UsbDeviceManager goes CONNECTED, DISCONNECTED, and 3 s later
"Setting USB config to (empty)", i.e. stock AOSP resets to the default
function after a disconnect; not a bug. A tool run straight after
`adb root` once saw 4ee1 (MTP without adb) and failed to open a session;
waiting for 4ee2 after `setFunctions mtp` avoids it.

### p1215f: bind race and ncm state (review follow-ups of #272)

1. **doha_usb_bind race**: init ignores `start` of a running oneshot
   service. A quick `ffsmtp` -> `ffsptp` switch while the first instance
   polled ep3 made it drop the stale bind and exit, and the second
   `start` was a no-op, so the UDC stayed unbound. The script is now a
   loop: after each wait it re-reads `sys.usb.config`, follows a change
   (up to 10 rounds), exits when the config is no longer an ffs mode,
   and checks once more after binding for a switch that arrived late.
2. **ncm state on a failed bind**: the ncm actions in `init.doha.rc` set
   `sys.usb.state` after the verify exec whatever it found. The verify
   mode now sets the state itself, only when the UDC reads back as the
   controller. A failed bind leaves the state alone, so the HAL's 1 s
   wait fails and the framework gets `FUNCTIONS_NOT_APPLIED`.
3. **Not changed, documented**: ffs modes still answer SUCCESS before the
   bind (MtpServer only starts after the HAL call returns, so the HAL
   can't wait; the framework never sees the 5 s fallback to adb, it only
   sees the phone stay reachable on adb). Fixing it needs the bind result
   reported back asynchronously, not a small change.
4. **Not changed, documented**: the "already in that mode" check reads
   `sys.usb.config` and `sys.usb.state` separately. A switch between the
   two reads can make it skip a teardown it needed. The window is
   microseconds and the HAL calls come from one framework thread; a
   proper fix needs a single property that carries both.

#### km-vts-expect.py (usage)

`mainline/android/km-vts-expect.py`: compares a saved KeyMint VTS (gtest)
log with a list of expected failures and prints NEW FAIL / FIXED / EXPECTED
per test plus a summary. Exit 0 if there is no NEW FAIL, 1 otherwise, 2 on
usage errors. Host-only: reads the log, changes nothing on the phone. The
default expected list is `tests/fixtures/km-vts-expect/expected-p1220c.txt`
(under `mainline/android/`).
Command: `python3 -I mainline/android/km-vts-expect.py [--expected FILE] LOG`
Selftest: `python3 -I mainline/android/km-vts-expect.py --selftest`

## 33. USB configfs init failures on every boot: AOSP noise, harmless (#87, #254, desk only)

Source: `~/doha/mainline/logs/p1223f-1/dmesg-b1.txt` (p1223f-1), no phone.
Every boot logs `symlink ... ffs.adb ... f1 failed: File exists` (x5),
`write .../UDC ${sys.usb.controller} ... Device or resource busy` (x4) and
`write .../UDC none ... Device or resource busy` (x1), from AOSP's
`init.usb.configfs.rc` lines 22, 23 and 2. **None is our rc or
`doha_usb_bind.sh`**: for `sys.usb.config=adb` alone AOSP's own actions
own the symlink and the UDC write; `doha_usb_bind` runs only for
ffsmtp/ffsptp (its `verify` mode only for ncm), and it never started
during boot (first `doha_usb_bind` start is the later mode switch).

Time order (dmesg seconds):

1. 26.3 gadget HAL up; 27.02 `sys.usb.config=adb` (persist/default), AOSP
   starts adbd (27.09, pid 740).
2. 32.43 `ffs.ready=1 && config=adb` action runs once and **succeeds**
   (f1 linked, UDC bound; init logs only failures). `usbd` (32.25) had
   called `ctl.start adbd` ("already running").
3. 32.46 to 32.60 the same action runs three more times (init queues a
   property trigger again for each property change it matches, while
   adbd and the HAL churn related properties). f1 exists and the UDC is
   bound, so symlink says EEXIST and the UDC write EBUSY: the first two
   of the x5/x4 pairs plus one more. They change nothing.
4. 32.62 the HAL (system_server/usbd side) writes `vendor.usb.config=none`;
   init.doha.rc copies it to `sys.usb.config=none`. 33.08 AOSP's `none`
   action: `UDC none` fails EBUSY (dwc3 logs "request ... not queued to
   ep0out": adbd still has ep0 open), then `stop adbd` (77 ms) and the
   `rm f1` succeed (`rm f2`/`f3`/`rmdir rndis.gs4` ENOENT is normal).
5. 33.42 `vendor.usb.config=adb`, adbd restarts (33.51, pid 1125), its
   ffs.ready action at 33.58 runs **without any failure**: UDC was free,
   so the bind took. adb works from here (usb-host.txt).
6. 57.05 adbd reopens ffs (host connect / adb reconnect): the action
   fires again, symlink EEXIST only (the UDC write did not fail).

Harmful? No function is left unbound and no mode switch is half done:
the failures are repeats of work already done, or an unbind that
completes through `stop adbd` right after. The later mtp/ptp(,adb)
switches in `logcat-b1b.txt` bind cleanly ("bound ffsmtp,adb after 0 x
100 ms", "bound ffsptp,adb"). rndis/ncm INCONCLUSIVE in `usb-host.txt`
is unrelated: lsusb saw 18d1:4ee4 / 18d1:4eeb (the gadget enumerated);
the check only found no host-side IPv4 address because nothing on the
desk host configures the new `enx*` interface.

Decision: no product change. Silencing them would mean overriding
AOSP's `init.usb.configfs.rc` actions in our rc, a change to the one
path that keeps adb alive, for log cosmetics. If ever wanted, the
smallest safe change would be nothing in `init.doha.rc`; the doubled
runs and the first-boot `none` are AOSP's, so filter them out in
`census`/`logcat-census` as known noise (`init.usb.configfs.rc:2`,
`:22`, `:23`) instead. Not tested on other doha variants (USB path is
SoC side, not panel/SIM dependent).

## 34. Boot-time init, vold and servicemanager failures in dmesg (#87, desk only)

Census of the `init:`, `vold:`, `servicemanager:` and related failure lines of
`logs/p1223f-1/dmesg-b1.txt` (first boot after a wipe, 2428 lines) that
sections 29-33 and `SLOT-SWITCH-252.md` do not cover. Left out: prng_seeder
(29), the cgroup attach EACCES, the schedtune/stune `failed to set task
profiles` lines and `cgroup.kill` (30, PR 560), BPF, the logcat census (32),
USB configfs (33), and the `bootcontrolhal` / `DM_DEV_STATUS` /
`IsSlotMarkedSuccessful` lines (`SLOT-SWITCH-252.md`). Baseline:
`logs/boot24-live-0654/logcat.txt` (stock LineageOS 24 on this phone, downstream
kernel; its kernel log is in the logcat, so init lines can be compared, but one
boot only: "base 0" means "not seen"). Classes as in section 32: (1) AOSP noise,
also on stock; (2) mainline-specific but harmless; (3) defect. Kernel claims
checked against `git show p1223f:...` of `~/android/doha-mainline-kernel` and the
p1223f `.config`.

| line (dmesg-b1) | n | t (s) | class | cause (evidence) | effect |
|---|---|---|---|---|---|
| `copy /proc/bootconfig /dev/urandom` (364, init.rc:121) | 1 | 9.9 | 1 | `CONFIG_BOOT_CONFIG` not set. Same line on stock (base logcat 1047) | none; it only feeds the entropy pool |
| `write /dev/cpuctl/nnapi-hal/cpu.uclamp.latency_sensitive 1` (365) | 1 | 9.9 | 1 | file is Android-only and the downstream 4.14 lacks it too (base 1049); mainline `cpu` cgroup has `uclamp.min/max` only (`kernel/sched/core.c:10336`) | none for apps; NNAPI group lacks the latency hint, no NNAPI HAL here |
| `write /dev/blkio/blkio.weight 1000`, `.../background/blkio.weight 200`, `blkio.group_idle` x2, `background/blkio.prio.class restrict-to-be` (366-370, init.rc:267-272) | 5 | 10.0 | 2 | **not the section 30 cause.** Those are attach EACCES from the v1 procs check; these are root's `open()` of a file that does not exist. init's `write` opens with `O_WRONLY\|O_CREAT` (`system/core/init/util.cpp:209`), and cgroupfs refuses to create a file with EACCES, so "Permission denied" means "no such file" (no avc). Mainline BFQ/blk-cgroup has no v1 `blkio.weight` or `group_idle` (the v1 name is `bfq.weight`, `CFTYPE_NOT_ON_ROOT`; `blkcg_legacy_files` holds only `reset_stats`), and `blkio.prio.class` needs `CONFIG_BLK_CGROUP_IOPRIO`, which is not set. The sixth write, `background/blkio.bfq.weight 10`, succeeds. Stock has none of these 5 (CFQ-era names exist on the downstream kernel) | background I/O still gets BFQ weight 10 vs the default 100 (if the BFQ scheduler is the active one) but no idle class. Candidate (needs image test): `CONFIG_BLK_CGROUP_IOPRIO=y` for the `prio.class` write, the other four lines stay harmless noise |
| `chown system cache /cache`, `chmod 0770 /cache` (476, 478; init.rc:620-621) | 2 | 11.2 | 1 | `fstab.doha` has no `/cache` entry (A/B device, none needed), so `/cache` is a directory on the read-only system root and the write fails with EROFS. Any A/B AOSP build without a cache partition logs this; the stock phone's log does not show it only because its fstab mounts one (base 0) | none; nothing in our product uses `/cache` (OTA staging goes to `/data`). Candidate: none, keep |
| `chmod 0444 /sys/fs/selinux/policy` EPERM (480, init.rc:655) | 1 | 11.2 | 1 | selinuxfs policy file mode is fixed by the kernel; harmless AOSP line | none |
| `Thread Pool max thread count is 0. Cannot cache binder` (7: vold x6, IBootControl) | 7 | 11-22 | 1 | libbinder warning for a client that never started a thread pool (vold, `vdc`); 20+ per boot on stock (base 1095-16237) | none |
| libfs_mgr `Failed to open /sys/fs/f2fs/features/linear_lookup` (647) | 1 | 13.8 | 2 | `F2FS_FEATURE_RO_ATTR(linear_lookup)` is under `#ifdef CONFIG_UNICODE` (`fs/f2fs/sysfs.c:1424`); `CONFIG_UNICODE` is not set, so f2fs has no casefold. The userdata superblock features (499: encrypt, extra_attr, project_quota, quota, verity) have no casefold, so the file is not needed. fsck's "Casefold: linear_lookup [enable]" is a mkfs default message, not an on-disk feature | none. Only matters if Android ever formats `/data` with `-O casefold` (not in our fstab) |
| vold `Keystore generateKey returned service specific error: -67` + `Failed to generate rollback-resistant key ... expected if keystore doesn't support rollback resistance` (692-693, 938-939) | 2+2 | 14.4, 19.1 | 2 | -67 is KeyMint `ROLLBACK_RESISTANCE_UNAVAILABLE`. The product uses software KeyMint (`libkmsoftkeymint`, section 6), which cannot give rollback resistance; vold's message says the fallback is a normal key and then continues (userdata unlocks, both times). Stock phone uses the TEE KeyMint (base 0) | FBE keys are not rollback-resistant: an attacker with the flash can replay old key blobs. Inherent to software KeyMint, nothing to fix here |
| `copy /data/system/entropy.dat /dev/urandom` (699, init.rc:727) | 1 | 14.5 | 1 | first boot after a wipe; the file is written by system_server's entropy mixer later | none (second boot: file exists) |
| `enter_default_mount_ns` EINVAL (710, init.rc:740) | 1 | 14.6 | 1 | init is already in the default namespace when it runs; AOSP line on devices without a pre-setup bootstrap namespace | none |
| `incfs: IncFs_Features: failed to open features dir` (716) | 1 | 14.7 | 1 | `/sys/fs/incremental-fs` does not exist: no incremental-fs in the mainline kernel (the option is Android-only). Stock logs the same (base 2 lines) | none; no Play Install streaming |
| `Could not load single persistent property file, trying legacy directory` (722) | 1 | 14.8 | 1 | first boot after a wipe | none |
| `logd: FrameworkListener: read() failed (Connection reset by peer)` (731) | 1 | 14.9 | 1 | `logd-reinit` closing its socket; AOSP | none |
| `copy /data/misc/recovery/ro.build.fingerprint ...` and `.../proc/version ...` (739, 740) | 2 | 14.9 | 1 | rollback-recovery files, first boot has none | none |
| `rm /data/misc/perfetto-traces/.guardraildata` (1014) | 1 | 22.5 | 1 | file absent after a wipe | none |
| `init_dev_config` not started: `ro.vendor.init_dev_config.path` missing (84, init.rc:83) | 1 | 6.9 | 2 | `init.rc:1321` says `ro.vendor.init_dev_config.path` is to be set at build time by `PRODUCT_VENDOR_PROPERTIES` and point to an `init_dev_config_exec` binary; our product sets none. Optional hook, not in the base log (not compared) | none (no vendor device config to apply) |
| `Unable to read config file '/odm/etc/init'`, `/odm/etc/ueventd.rc` (70, 101) | 2 | 6.7-6.9 | 1 | no odm partition in our product (`NFC.md` notes the same) | none |
| `write /dev/cpu_variant:${ro.bionic.2nd_arch}` and `chmod ...` (371, 372; init.rc:489-490) | 2 | 10.0 | 2 | product is 64-bit only (`BoardConfig.mk:11`, no `TARGET_2ND_ARCH`), so the property is never set; the init.rc lines are for 32+64 products | none (no 32-bit apps) |
| `start vendor.audio-hal`, `vendor.audio-hal-4-0-msd`, `audio_proxy_service` "service not found" (1508, 1514, 1516; audioserver.rc:44-48) | 3 | 27.4 | 1 | audioserver.rc starts every historical audio HAL name; ours is only `vendor.audio-hal-aidl` (already running per line 1509) | none |
| `start zygote_secondary` "service not found" (1283, init.rc:1139) | 1 | 25.8 | 2 | 64-bit only product, see above | none |
| `Tried to start aidl service activity / sensor_privacy as a lazy service` + `Could not find 'aidl/...' for ctl.interface_start` (1939-1941 and 8 more) | 9 | 25-35 | 1 | servicemanager asks init for a lazy AIDL service that has no `.rc`: `activity` (section 32) and `sensor_privacy`, which `SensorPrivacyService` in system_server registers itself later | none |
| `healthd: Failed to lookup glob /sys/devices/platform/*gcdd/system_dev_stat` (1336) | 1 | 26.2 | 2 | stock charger path; `PMI632-CHARGER.md` | none (battery comes from power_supply) |
| `cutils-trace: Error opening trace file` (466) | 1 | 11.0 | 1 | tracefs not yet mounted for that process (base 1092 same) | none |
| `failed to announce new service` / `failed while handling packet from 0:-2` (1646-1647) | 2 | 28.7 | 2 | not userspace: kernel QMI/modem remoteproc output when the modem comes up (`MODEM.md`) | none; modem works |
| `capability: warning: wpa_supplicant uses 32-bit capabilities` (2023) | 1 | 43.2 | 1 | legacy cap v1 call; AOSP (base 1) | none |
| `init: Unable to set property 'ro.crypto.state' ... Read-only property was already set` (1843) | 1 | 32.7 | 1 | `mount_all fstab.postinstall` sets it a second time | none |
| `umount_all /system/etc/fstab.postinstall` (1875) | 1 | 33.1 | 2 | follows the `DM_DEV_STATUS` lines in `SLOT-SWITCH-252.md` | none |
| `umount /mnt/vendor/persist-spk` EINVAL (1697, 1711; `doha_spk_prot.rc:30,32`) | 2 | 31.6-31.7 | 2 | by design: the rc unmounts three times with a `postcheck` after each, the first succeeds, the next two find nothing mounted (EINVAL = not a mount point) | none |
| `write /sys/kernel/tracing/instances/wifi/events/net/filter` (2214, wifi.rc:54) | 1 | 52.4 | 2 | the `wifi` tracefs instance does not exist yet or has no `net` events (`CONFIG_TRACING=y`; cause not traced further, `wlan0` is up) | none; Wi-Fi tracing is a debug feature |
| `copy /system/etc/ftrace_synthetic_events.conf .../synthetic_events` x2 (447, 448; atrace.rc:290-291) | 2 | 10.8 | 2 | `# CONFIG_SYNTH_EVENTS is not set` | none; atrace/perfetto lose the synthetic events (e.g. `rss_stat`-derived metrics). Candidate (needs image test): `CONFIG_SYNTH_EVENTS=y` if perfetto traces are wanted |
| avc `syslog_read` (dmesg as shell) and `search` net_data_file for `ip` as shell (2251, 2333) | 2 | 53-54 | 2 | our own test commands (`dmesg`, `ip` run via adb shell); already in `SELINUX-ENFORCING.md` | none |
| `Bluetooth: hci0: Frame reassembly failed (-84)` (2408) | 1 | 151 | 2 | first HCI frames of the WCN3990 firmware download; covered in `BLUETOOTH.md` | none; Bluetooth comes up |

**Counts** (lines, from the n column, vold -67 counted 4): class 1 = 37, class 2 = 46, class 3 = 0. No defect in the
sense of a failing feature; three rows have a "candidate" config change, none
made here: `CONFIG_BLK_CGROUP_IOPRIO=y` (blkio.prio.class), `CONFIG_SYNTH_EVENTS=y`
(perfetto); `/cache` needs nothing. All need an image test; the first two
change only background I/O priority and tracing, so they are low priority.

**Same cause as section 30?** No. Section 30 (EACCES from `AddTidToCgroup`,
PR 560, kernel patch 0227) is the v1 attach permission check. The blkio and
`uclamp.latency_sensitive` EACCES are init creating files that this kernel does
not have. Patch 0227 does not touch them and they cannot be fixed by it.

## 35. Logcat warning census of p1223f-1 (#87, desk only)

Same method as section 32, for the `W` lines (field 5 of
`logs/p1223f-1/logcat-b1.txt` = first boot after a wipe, 2456 `W` lines, and
`logcat-r1.txt` = restart of the same userspace, 2320). The baseline is again
`logs/boot24-live-0654/logcat.txt` (stock LineageOS 24 on this phone, 2463 `W`
lines). Messages are grouped with pids and numbers stripped; stack-trace lines
(`at ...`) are left out of the type column, so line counts are 10-20 times the
event counts. Topics already covered are not repeated: the cgroup lines
(section 30, PR 560), the USB configfs failures and the early-usb kmsg copy's
content (section 33), the init, vold and servicemanager lines (section 34).
Classes: (1) AOSP/LineageOS noise or first boot after a wipe, (2) mainline-
specific but harmless, (3) a defect worth a ticket. Desk work, no phone. "Base"
is one log, so base 0 means "not seen there".

The 15 biggest tags make up 1480 of b1's `W` lines (60%) and 1331 of r1's
(57%). The rest is a long tail.

| tag | type | b1 / r1 / base | class | note |
|---|---|---|---|---|
| ContextImpl | `Calling a method in the system process without a qualified user` (TelephonyRegistry.broadcast); `Failed to ensure /data/user/0/<pkg>/cache` (+ `files`, `shared_prefs`) with `mkdir failed: ENOENT` (b1) or `errno 126 (Required key not available)` (r1) | 381 / 245 / 58 | 1 (r1 ENOKEY: 2) | the first is system_server noise, base 57 of the 58. The mkdir lines: in b1 the app's data dir does not exist yet right after the wipe (launcher3, 8 events, same cause as the FileLog lines in section 32). In r1, 5 events (smspush, launcher3 x3, carrierconfig) at 17:52:02-03 are direct-boot apps that ask for a credential-encrypted dir while user 0 is still locked: `Unlocking user 0` is at 17:52:08, 5 s later, and `Failed to find provider info ... (user not unlocked)` shows the same window. Apps retry after the unlock; the launcher came up. The baseline's apps start after unlock, so it has none |
| FileUtils | `Failed to chmod(...)` ENOENT: `/data/system/packages.list`, `game_mode_intervention.list`, `/data/misc_ce/0/apexdata/com.android.wifi/WifiConfigStore*.xml` and `/data/misc/apexdata/com.android.wifi/WifiConfigStore.xml` | 133 / 0 / 0 | 1 | 22 events x 6 lines, first boot after a wipe only (the files are created later; none in r1). Base is not a fresh `/data` |
| PackageManager | `Skipping preparing app data for com.android.<apex pkg>` (wifi, virt, uwb, webapp, ...); base also `Failed to parse /vendor/overlay/XTN-NRegulatoryOverlay.apk` 12 | 132 / 139 / 143 | 1 | the Skipping lines are the same set in the baseline. The base's 12 parse failures (`XTN-NRegulatoryOverlay.apk` target mismatch) are missing in b1/r1 because that stock vendor overlay is not on our image |
| ActivityManager | `Slow operation: Nms so far, now at startProcess: ...` (x6 steps per slow start); r1: `Skipping manifest association check for null package` 10 | 117 / 71 / 117 | 1 | 13 slow `startProcess` calls in b1 (17 in base): zygote forks during the first-boot dex2oat load |
| UserManager | `The System (uid N) is fetching a copy of UserProperties on behalf of callingUid N` + stack | 108 / 31 / 31 | 1 | b1 is higher by the AppWidget lines (section 32: `User 0 must be unlocked for widgets`), r1 equals the baseline |
| early-usb | empty message | 94 / 56 / 0 | 2 | our own kmsg copy (init rc, section 23/33), logged at `W` with an empty text; the content is in dmesg. Counts equal the number of lines it copies. Cosmetic: the logcat copy is useless, but harmless. Section 33 owns the content |
| Binder | `Caught a RuntimeException from the binder stub implementation` with `SecurityException: Need REGISTER_STATS_PULL_ATOM permission` (2 in base too); `Outgoing transactions from this process must be FLAG_ONEWAY` | 72 / 54 / 18 | 1 | the stats-pull permission is the same one-off error as stock. The FLAG_ONEWAY line (3 events b1, 2 r1, base 0) is printed by the Java binder proxy of a framework process; not analysed further, no HAL involved in the stack |
| UserSystemPackageInstaller | `<pkg> is allowlisted but not present` | 66 / 66 / 65 | 1 | identical to stock |
| MagnificationConnectionManager | `requestConnection duplicated request: connect=false, mConnectionState=DISCONNECTED` | 62 / 9 / 4 | 1 | b1 only: SystemUI/accessibility asks to disconnect on every user or settings change during setup wizard (setup runs in b1 only, as with the setup-wizard lines in section 32). r1 is within 2x of stock |
| MediaProvider | `isAppCloneUserPair for user 0: false` 16 (+16 `V` lines); `Failed to update quota type for /storage/emulated/0[/Android[/media]]` IOException, 3 events | 61 / 0 / 0 | 1 (quota: 2) | first boot only: the provider's first scan. The quota calls go through `StorageManager.updateExternalStorageFileQuotaType` to vold's project-quota ioctl on a path whose f2fs data was just formatted (`make_f2fs: Enable Project quota`). Not seen in r1, so it is a first-boot race. The quota type only decides whether media files count as "media" in quota stats |
| bluetooth | `gd/os/handler.cc Post: Posting to a handler which has been cleared` 46 (x2 boots); `btif_bqr` BQR disabled 3; `gatt_init: error initializing gatt offload` 2; `Unhandled vendor specific event ... VseSubeventCode` 2; `bt_config.conf` missing (b1, new config) 1; `Can not get valid LeAdvFilterCompleteView` 2; `btm_clr_inq_result_flt` 2 | 60 / 59 / 0 | 2 | base has 0 `W` lines from this tag (39 other-level `bluetooth` lines). The handler lines come from the BT module's shutdown/restart (46 posts to a stopped `gd_stack_thread`), the gatt offload and APCF lines suggest the controller reports no filter/offload feature (cause not checked on the phone). BT pairing and audio are checked in `bt.out`; no functional effect expected, but advertising filters (APCF) are absent, so background LE scanning is not offloaded. Not a ticket |
| PartnerConfigHelper | `isGlifExpressiveEnabled status is unknown; return as true` 24; `Method isSuwUseModalDialogEnabled is unknown` 6; `isSuwUseFocusRingEnabled ...` 4 | 53 / 53 / 0 | 1 | the same setup-wizard process that causes the 420 `setupwizard.partner` lines in section 32 (no Google partner provider). In r1 the wizard still runs because the wipe's `device_provisioned` is 0. Base 0 because that wizard was finished |
| ModernMediaScanner | `Failed to visit /system/media`, `/oem/media`, ... `NoSuchFileException`; `SQLiteConstraintException: UNIQUE constraint failed: files._data` | 50 / 50 / 0 | 1 | the scanner visits every standard media dir and warns for the missing partition dirs; the base boot did not run a scan in its capture. The same lines are on any freshly wiped LineageOS |
| dex2oat64 | `Mismatch between dex2oat instruction set features to use (a53,crc,-lse,-fp16,-dotprod,-sve) and those from CPP defines (-a53,-crc,...)` 23 events x 2 | 46 / 0 / 0 | 1 | first boot compiles the APEX priv-apps (HealthConnect, WifiDialog, OsuLogin, ...) because `/data/dalvik-cache` is empty; the warning is AOSP's check of `dalvik.vm.isa.arm64.variant` (`cortex-a53`) against the build-time defines and fires on every device that sets a variant. Base 0 only because its cache was already filled. Compile succeeds (the `I dex2oat64` lines follow) |
| apexd-bootstrap | `Fallback to buffered I/O for /system/apex/*.apex` 38, `/vendor/apex` 4, `/system_ext/apex` 1; `/odm/apex does not exist`, `/product/apex does not exist` | 45 / 45 / 0 | 2 | apexd asks the loop device for direct I/O on each APEX file and falls back to buffered I/O when the backing file system refuses. Mainline `/system` is erofs (dmesg: `erofs ... mounted`); the stock log mounts it as ext4 and has no such warning. Cost: each loop-mounted APEX is cached twice in RAM, a little memory, no failure. Not worth changing: an ext4 system image would only drop 45 lines |
| Zygote (r1) | `Class not found for preloading: android.window.DesktopExperienceFlags$$ExternalSyntheticLambda*`, `PerfettoTrackEventExtra$$...`, `DesktopModeFlags$$...` | 3 / 192 / 155 | 1 | zygote preloads a class list that names R8-renamed lambdas of the AOSP build; base has the same kind (155). b1 has only 3 Zygote `W` lines, so b1's preload ran without these. Not mainline |
| PackageSettings (r1) | `Missing permission state for shared user: android.uid.*` / `for package ... on user 0`; base: `Couldn't write -1 to /config/sdcardfs/<pkg>/appid` | 0 / 121 / 213 | 1 | r1 re-reads `packages.xml` written by b1's boot and finds pkgs without runtime-permission state (APEX packages; same as stock). The base's 213 are mostly sdcardfs writes: the downstream kernel has `/config/sdcardfs`, mainline does not, so mainline has none (an improvement, not a loss: sdcardfs is gone in Android 12+) |
| mediaswcodec / mediaextractor (r1) | `libminijail: compile_file: <fd>: previous definition here` 24 and 23; `AIBinder_linkToDeath is being called with a non-null cookie` 18 (mediaswcodec) | 18 and 0 / 74 and 54 / 56 and 59 | 1 | the seccomp policy has the same duplicate syscall definitions as stock (base 24 and 26). `AIBinder_linkToDeath` is a libbinder-ndk warning in the codec2 service (b1 18, r1 18, base 0): AOSP libbinder-ndk code in the codec2 service, nothing in the stack is ours |
| libbinder.BackendUnifiedServiceManager | `Thread Pool max thread count is 0. Cannot cache binder as linkToDeath cannot be implemented. serviceName: vold` (also idmap, batterystats, appops, IBootControl) | 9 / 52 / 35 | 1 | AOSP, same names as stock |
| keystore2 (p1223k-1 01:58:35) | `E keystore2: [SQLITE3] 17: statement aborts at 28: database schema has changed; [CREATE TABLE IF NOT EXISTS persistent.version ...]` | 1 (every boot log: p1222e, p1222e-a, p1223f-1, p1223k-1) | 1 | not new. `keystore2_main.rs:60-70` installs a SQLite log callback that logs every SQLite diagnostic at `error!`, so the SQLITE_SCHEMA (17) warning surfaces as `E`. It is SQLite's automatic re-prepare: keystore2 opens an in-memory connection, `ATTACH`es `persistent` (`database.rs:1189`) and then runs the version `CREATE TABLE IF NOT EXISTS persistent.version` (`database/versioning.rs:21`); the ATTACH changed the schema after the statement was prepared, so `sqlite3_step` re-prepares and succeeds. Next lines are `globals.rs:82` and `cleanup_leftovers`, no error | none; no keystore failure follows. Same line on a stock AOSP/LineageOS boot is expected (the callback is AOSP's) |
| StorageManager / MediaProvider (p1223k-1 21:44:05) | `E StorageManager: Failed to set extended attributes for /storage/emulated/0 to set project id.: Operation not permitted` (+ `W MediaProvider: Failed to update quota type`) | 1 (p1223f-1 b1b 3, p1223i-1 3, p1222e-a 1) | 2 | not new; the same event as the MediaProvider quota row above. `android_os_storage_StorageManager.cpp:63-66` logs it when `ioctl(FS_IOC_FSSETXATTR)` fails on `/storage/emulated/0`; the caller is `StorageManager.updateExternalStorageFileQuotaType` (`StorageManager.java:2586`, from `MediaProvider.java:1117`). Project quota is not the cause: mkfs enables it (`make_f2fs: Info: Enable Project quota` in dmesg, and the superblock features list `project_quota`), `fstab.doha:17` has `quota`. The path is MediaProvider's FUSE mount; its daemon has no `.ioctl` handler (`FuseDaemon.cpp:2490` is inside a commented-out block, `ops` at 2528). Which layer returns EPERM (FUSE kernel vs. root dir ownership) is not proven from source, no on-device test | only the quota *type* tag (media vs. other) of files under /storage/emulated/0 is not set, so storage stats may count media as app data; no data loss, no boot effect. No fstab or mkfs change needed. If we want to rule it out: on a stock/downstream LineageOS boot grep for the same line, and run `adb shell` `lsattr -p /data/media/0` (read only)|

Class counts (lines, the 15 biggest tags per boot): b1 class 1 = 1281, class
2 = 199 (early-usb 94, bluetooth 60, apexd-bootstrap 45), class 3 = 0. r1 class
1 = 1171, class 2 = 160 (bluetooth 59, early-usb 56, apexd-bootstrap 45), class
3 = 0. Inside the class 1 tags, the r1 `ContextImpl` ENOKEY lines (5 events) and
the MediaProvider quota lines (3 events, b1) are class 2.

**Outcome.** No defect. Everything mainline-specific among the 15 biggest tags
is harmless and needs no ticket: the early-usb copy is empty at `W` level, the
Bluetooth module warns about missing offload (no filter offload), apexd falls
back to buffered I/O on erofs, and direct-boot apps ask for CE directories
before the first unlock after a restart. Tail pass over the tags with hardware words in them (HAL, sensor, camera,
audio, keymint), b1 / r1 / base: `WiredAccessoryManager` 11/11/6 (`msm-ext-disp
does not have DP audio support`, no wired headset or usb audio in the kernel
switch interface: AOSP, base has them too); `doha-camera` 9/9/0 and
`doha-audio-init` 5/5/0 (our own scripts logging progress at `W`, no fault);
`keymint-hal-nonsecure` 8/2/0 (`DeviceGenerateKey ... RollbackResistanceUnavailable`:
the software KeyMint refuses rollback-resistant keys, apps that ask fall back;
same as any device on the insecure HAL); `radio-hal-open` 5/3/0 (`WMS Set
Broadcast Config` and `NAS Get Signal Info` QMI errors, ignored by our radio
HAL: cell broadcast config is rejected by the modem, see the SMS notes);
`tqftpserv` 5/13/0 (`unable to open /readonly/firmware/image/modem_pr/.../mbn_sw.dig`
and `/readwrite/mcfg.tmp`: the modem asks for its MCFG carrier-config files
and the daemon has none; calls and LTE work regardless, cause of the missing
carrier profile files not investigated, a candidate for the telephony notes);
`SensorService` 4/10/8 (AOSP); `libcamera` 2/2/0 (IPA public key and
`colourGains`: manual colour temperature in the tuning file is not parsed, see
the camera notes). All class 2, nothing blocking. Tags with fewer than 40
lines were otherwise not read. Reproduce with `awk '$5=="W"{print $6}' logcat-b1.txt | sort |
uniq -c | sort -rn`.

## 36. Why netmgrd is in no image, and whether data needs it (#87, #281, desk only)

Desk reading, nothing built or run. Soong tree `~/android/doha-24.0-mainline`
(`build/soong/rust/`), qcom-open-daemons at the pinned `fc1f283` (`mainline/userspace/pins.txt`).

**Why it is missing.** `mainline/android/build.sh` (the "Clean-room radio HAL"
block, `rm -rf "$od/daemons/netmgrd"`) deletes `daemons/netmgrd` from the
checkout before Soong sees it, so `netmgrd-open` (and the UL aggregation code
of qod PR 28) is in no image. No process, service or log line of it can exist.

**The unknown property: `compile_data`**, on the `rust_test_host` module
`netmgrd-open_test` in `daemons/netmgrd/Android.bp`
(`compile_data: ["netmgrd-open.conf"]`, with the comment "config.rs tests that
the shipped config parses"). In this Soong, `compile_data` only appears in a
comment in `build/soong/rust/compiler.go` (in the `Crate_root` doc: it only exists when `crate_root` is set); there is no `Compile_data`
field in any properties struct in `build/soong/rust/`. Soong rejects an
unknown property in any module of the tree, even one the product never builds,
so the whole `Android.bp` fails the analysis, hence the `rm -rf` (inferred from the comment in `build.sh`; not reproduced in a build here). The binary
module (`rust_binary` with `vendor: true`, `liblog`) and the other rust
dependencies (`libqmi_rust`, `libqrtr_rust`, both defined under
`vendor/open/qcom-daemons/crates/`) are fine.

**Fix that would make it build (not built).** Drop `compile_data` from
`netmgrd-open_test`, or replace it with the field this Soong has:
`data: ["netmgrd-open.conf"]` (`Data []string` in `build/soong/rust/test.go:47`;
not tried, the test would have to find the file in its data dir). Simplest: the test is a host test that
build.sh's `test_qcom_daemons` already covers with `cargo test` on the
checkout, so deleting the `compile_data` line (or the whole `rust_test_host`
module) loses nothing in the image. Then `netmgrd-open`, `netmgrd-open.rc` and
`netmgrd-open.conf` build and install only if the product lists them in
`PRODUCT_PACKAGES`; the `.rc` service is `disabled` and its comment says it
needs the stock netmgrd's `/dev/socket/netmgr`, so it would not start by
itself either. Needs its own SELinux domain too (the `.rc` header names
`vendor_netmgrd_exec`, a stock label).

**What does the link setup instead: `radio-hal-open`.** Its `data.rs`
(header comment, `DEFAULT_DEV = "rmnet_ipa0"`) does, per modem start, DPM
Open Port and WDA Set Data Format (raw IP, QMAPv4 both ways, `data_format()`),
then per call WDS Bind Mux Data Port, Set IP Family and Start Network; its
`rmnet.rs` creates the `rmnet_dataN` link over rtnetlink (`RTM_NEWLINK`, kind
`rmnet`, `IFLA_RMNET_MUX_ID`, `RMNET_FLAGS` MAPv4 checksum offload) on the IPA
modem netdev and puts the addresses and MTU on it. `radio-hal-open.rc` gives
the service `capabilities NET_ADMIN` for exactly that. The init side has no
other rmnet or IPA link setup: the mainline kernel brings `rmnet_ipa0` up with
the IPA driver itself.

**Verdict: netmgrd's absence does not matter for mobile data on the mainline
kernel.** `netmgrd-open`'s own README says a mainline modem netdev needs
only `IFF_UP`, the egress format and mux channels are done by the IPA driver
and rmnet, and the DPM and WDA steps it does are the ones `radio-hal-open`
already does (`data.rs`, `dpm`/`wda` imports). What it adds over the radio HAL
is a pool of 20 pre-made links and the Linux 4.14 backend (private
`rmnet_ipa` ioctls, `ADD_MUX_CHANNEL`), neither used on mainline. The modem
accepted the data setup without it (`data.rs` says it accepted DPM, WDA and WDS on mainline in the
p1219c test; no end-to-end data session is shown there). **UL aggregation is the one thing lost:** the netmgrd
README's backend table lists it for mainline as "TODO: ethtool coalesce
(skipped when off)", and for 4.14 as `IFLA_RMNET_UL_AGG_PARAMS`, which is a
downstream-only attribute. The radio HAL's own data format sets QMAPv4 UL
aggregation as a *format flag* only and the modem allows one UL datagram
(`data.rs`, comment in the constants block near the top), so on mainline there is nothing to
aggregate. So qod PR 28 is dead code on this kernel either way.

## 37. Charging while switched off: the picture, and no log text (#1051, 2026-12-30, desk, not run yet)

On p1249-install the screen showed the scrolling kernel log instead of the
battery. The phone was in charger mode and charged, but `vendor.charger`
(`android.hardware.health-service.example --charger`) got a SIGSEGV about
0.25 s after its start, and init started it again every 5 s
(`~/doha/mainline/logs/p1249-charger/pstore.txt`). It never lived long enough
to switch the screen off, or to switch the phone off 10 s after the cable is
pulled.

### Cause

minui picks its buffer format from `ro.minui.pixel_format`. The mainline device
tree didn't set it, and minui then allocates an RGB565 buffer (16 bits per
pixel), while all its drawing code writes 32 bits. `gr_init` only prints "Only
4-byte pixel formats supported" (to stdout, so not in our log) and reports
success. The first `gr_clear()` writes about 9.9 MB into a buffer of 5 MB. The
regular build gets `RGBX_8888` from `device/motorola/common`.

The log has no backtrace, so this is shown by a host test, not read from the
phone: minui and `healthd_draw.cpp` from our source tree, unchanged, on a fake
1080x2280 display with msm's line length rule and the pictures of the image.

| `ro.minui.pixel_format` | result |
|---|---|
| not set | the same `No system font` line, then SIGSEGV in `gr_clear()`, called by the first `redraw_screen()` |
| `RGBX_8888` | battery ring with "85%"; blank, unblank and drawing again work |

On the phone the crash also comes right after the step before the first drawing
(`device unplugged` at 4504.443, crash_dump at 4504.510).

### Fix

- `TARGET_RECOVERY_PIXEL_FORMAT := RGBX_8888` in `BoardConfig.mk`. The build
  writes it to `/vendor/build.prop`; AOSP's policy already lets the charger read
  it. The display driver offers this format (XBGR8888) on every plane, whatever
  the panel. No AOSP patch.
- An image **without** `ADB_KEY` gets `console=null vt.global_cursor_default=0`
  instead of `fbcon=font:TER16x32` (`image_cmdline` in `build-guards.sh`): no
  kernel text and no cursor on the display, at boot or while charging. fbcon
  still starts and shows an empty screen, so the order in which the display
  comes up is the same. The line gets 20 bytes longer: 493 of 511 for the
  arguments of p1249-install. Test images keep the text until the picture comes.
- `container-build.sh` refuses an image with the wrong one of the two, without
  `ignore_loglevel`, or without the pixel format.

ramoops keeps the complete log: pstore's console is enabled whatever `console=`
says. Checked with the p1250k kernel in QEMU, with a restart in between: both
command lines gave 293 lines in `console-ramoops-0`, from "Booting Linux" to a
debug-level line written last. The text screen (`/dev/vcs1`) had 847 characters
with `console=tty0` and none with `console=null`.

With `console=null`, `/dev/console` can't be opened. Android's init expects that
(`SetStdioToDevNull`), and its `console` shell only starts with `ro.debuggable=1`.

### Phone test

About 5 minutes, someone at the phone, normal 500 mA PC port. Battery between
20 and 95 %. Once with a test image, once with an image without `ADB_KEY`.

1. Switch the phone off with the cable out. Wait 10 s, plug the cable in, touch
   nothing for 30 s.
2. Press the power button shortly (under 1 s). Wait until the screen is off.
3. Pull the cable. After 15 s plug it in again and wait for the picture.
4. Hold the power button for 3-4 s, and let go when the picture disappears.
5. When Android is up, on the test image:
   `adb root; adb shell cat /sys/fs/pstore/console-ramoops-0 > charger.txt`, then
   `grep -cE "charger.*SIGSEGV" charger.txt` and `grep 'charger: .*rebooting' charger.txt`.

| | PASS | FAIL |
|---|---|---|
| Picture (1) | ring with the right percentage in the middle of the screen, teal, not orange or brown | log text, black for 30 s, wrong colours, or a skewed picture |
| Screen off (1) | dark, backlight off, about 7 s after the picture came | stays on longer than 15 s |
| Short press (2) | the picture again, off again after about 7 s | nothing, or log text |
| Cable out (3) | the picture for a few seconds, the phone off after about 10 s; plugging in brings the picture back | the picture stays, or the phone is still on after 20 s |
| Long press (4) | Android starts | the picture comes back, or nothing |
| Log (5) | 0 crashes, one `rebooting` line | a crash; no `rebooting` line means the PMIC reset the phone, not the charger |
| Image without `ADB_KEY` | no text or cursor at all, from the Motorola logo to the boot animation and in steps 1-4 | any text or a blinking cursor |

Both panels need it. The Himax phone is in daily use, so there only when the
owner asks for it.

### Sources

- LineageOS `bootable/recovery` commit `6c0ade30` ("minui: drm: Add support for
  DRM_FORMAT_XRGB8888"), which says that RGB565 doesn't work with minui. No
  report of this crash on a mainline kernel was found.
- AOSP `build/soong/scripts/gen_build_prop.py`: the `TARGET_RECOVERY_*` values
  "are also needed under charger mode (via libminui)".
- Kernel v7.4: `kernel/printk/printk.c` (`console_setup`, `register_console`),
  `fs/pstore/platform.c`, `drivers/gpu/drm/msm/disp/dpu1/dpu_hw_catalog.c`.

## 38. Power HAL (#1093)

Until 2027-01-01 the product had AOSP's `android.hardware.power-service.example`.
It accepts every hint and does nothing, so a touch or an app start only raised
the clocks once the load was there, and the phone felt sluggish. The regular
build has `android.hardware.power-service.moto-common` (Google's libperfmgr HAL,
`device/motorola/common/power-libperfmgr`) with `powerhint.json` from
`device/motorola/amogus`. The mainline product now uses the same HAL, and
`rootdir/power/powerhint.json` is the same file on mainline's nodes.

| Regular node | Mainline |
|---|---|
| cpufreq min and max of both clusters | the same paths and values |
| kgsl devfreq `min_freq`, `max_freq` | `/sys/devices/platform/soc@0/5900000.gpu/devfreq/5900000.gpu/`, the same values. Without a hint the maximum is 950 MHz; the regular file forgets that (LINEAGE-PARITY.md, "Regular build has a bug here") |
| kgsl `max_pwrlevel` 1 and 0, `min_pwrlevel` 0 | `max_freq` 900 and 950 MHz, `min_freq` 950 MHz |
| kgsl `idle_timer` 80 / 2000 ms, `force_rail_on`, `force_clk_on` | the GPU's `power/autosuspend_delay_ms`, 66 (the driver's own) / 2000 ms |
| schedtune boost 10, 40 on a touch, and `prefer_high_cap` 1 on a touch or an app start | `/dev/cpuctl/top-app/cpu.uclamp.min` 10, and 60 on a touch or an app start. Not the same unit: uclamp is a floor in percent of a big core. A little core has 56 (573 of 1024), so 60 keeps the app on the big cores, as `prefer_high_cap` does; 40 leaves it on the little ones |
| `sched_boost` | none: this kernel has no such switch |
| CPU to DDR bandwidth (`cpu-cpu-ddr-bw`, `cpu*-cpu-ddr-lat`) | none needed: each CPU and GPU clock has its own DDR vote (INTERCONNECT.md, #310). The touch floor (1804.8 and 1536 MHz) votes 12.4 GB/s, above the regular build's 10.3. An app start asks for 13.8 GB/s there and gets 8.1 from the CPU floor here, 14.4 while the GPU is on |
| F2FS `gc_urgent` by block device name | through init's link `/dev/sys/fs/by-name/userdata`: mmcN isn't fixed on mainline |
| `/dev/cpu_dma_latency` | the same |
| double tap to wake | left out, the touch driver has none (#999) |
| `EXPENSIVE_RENDERING` (GPU at 820 MHz, CPU floors) | left out: it made scrolling worse, see below |

How long a touch boost lasts: the HAL rounds each hint up to 1.4 s (5.65 s at
most). On 4.14 it also watches the display's `idle_state` file and stops when
nothing is drawn: 0.27 s per hint on average in a bug report of 2026-11-15 (522
hints, 139 s). Mainline's display driver has no such file, so here a boost runs
its full 1.4 s. The HAL logs "Unable to open fb idle state path" once for it.

The HAL writes the no-hint values when it starts, so one that died during a hint
leaves no minimum behind. The thermal limits win from it: when the maximum is
below the minimum, cpufreq lowers the minimum.

The boost of the app on screen needs that app in the `top-app` group, and it
wasn't: because of first API level 28, libprocessgroup's profiles join
schedtune groups, which this kernel lacks (section 30), so on p1263 all 1749
threads were in the root `cpu` group and the top-app group was empty.
`rootdir/task_profiles.json` (`/vendor/etc/task_profiles.json`, read last) puts
AOSP's own profiles back, which join the `cpu` groups.

Measured on the test unit (2027-01-01, p1263-alpha, scripted swipes, the arms in
mixed order, mean over the rounds). "Late" is gfxinfo's share of janky frames;
the launcher part is the app drawer, SystemUI the notification shade.

| Arm, rounds | Late: launcher | Settings | SystemUI | SurfaceFlinger missed | Cold / warm app start |
|---|---|---|---|---|---|
| Before, 4 | 47 % | 6.8 % | 32 % | 19 % | 794 / 133 ms |
| CPU floors only, 4 | 22 % | 5.0 % | 20 % | 9 % | 744 / 120 ms |
| uclamp 40 only, 4 | 45 % | 6.4 % | 31 % | 19 % | 779 / 136 ms |
| CPU floors, GPU 600 MHz, uclamp 40, 4 | 25 % | 4.2 % | 19 % | 9 % | 738 / 113 ms |
| With `task_profiles.json`: no boost, 4 | 45 % | 7.4 % | 23 % | 15 % | 680 / 140 ms |
| uclamp 40 only, 4 | 34 % | 4.9 % | 20 % | 11 % | 683 / 147 ms |
| CPU floors only, 4 | 26 % | 4.5 % | 15 % | 8 % | 660 / 124 ms |
| CPU floors, uclamp 60, 4 | 24 % | 5.8 % | 13 % | 7 % | 650 / 112 ms |
| The HAL without hints, 2 | 45 % | 7.4 % | 32 % | 18 % | 669 / 137 ms |
| The HAL with all regular hints, 6 | 32 % | 5.3 % | 24 % | 13 % | 605 / 109 ms |
| **The HAL as it is now (no `EXPENSIVE_RENDERING`), 2** | 21 % | 5.9 % | 15 % | 8 % | 604 / 94 ms |
| The same with uclamp 40, 2 | 25 % | 5.0 % | 21 % | 9 % | 605 / 111 ms |

Compare only inside a block (the framework was restarted between them). The
CPU floor is what helps; each CPU clock brings its DDR vote along. The GPU floor
adds nothing.

`EXPENSIVE_RENDERING`: SurfaceFlinger sends it on and off for single frames, when
it has to draw a blur or layers of another colour space itself. Each time that moved
both CPU limits and the GPU to 820 MHz and back. Why that costs frames wasn't
looked into.

Power while scrolling is the same in every arm (about 2.1 W with the
screen on, +-0.1 W). On a still screen the floors made no difference that stands
out from the noise: three pairs of 20 s, without and with them, 1.12/0.99,
0.79/0.96 and 0.84/0.86 W. Use over a whole day wasn't measured.

Checked on the phone with the HAL started by hand under the new policy,
enforcing: floors up within 50 ms of a touch and gone about 2 s after the finger
lifts, also when the screen goes off in between; app start floors end with the
start; the HAL didn't crash. Its only denials came from running it by hand (its
output file, and a property that had no label yet). Labelling the GPU's whole
`devfreq` directory for the HAL stopped every app from opening the GPU, so only
the two limit files have the label.

From an image (p1264, 2027-01-01): the HAL starts from its rc file and stays up over
two restarts, with its labels, properties and VINTF entry right and no denials;
the apps are in the cpu groups (`system-background` stays empty there, so its
`cpu.shares` does nothing). Android didn't restart itself in 15 minutes. As
shipped, 4 rounds: late frames in the launcher 26.7 % (45 to 47 % without the
boost), Settings 5.8 %, SystemUI 20.8 %, SurfaceFlinger missed 12.1 % (18 to 19 %),
cold app start 654 ms (669 to 794 ms). Not tested: other doha variants, battery over a day.

system_server waits for this HAL: with it dead for a minute the watchdog
restarts Android (seen when the test stopped it).

`init` logs four failed `chown`/`chmod` lines on `/sys/class/sensors/dt-gesture`:
they are in the HAL's own rc file, for the double tap.

Tests: `mainline/android/tests/test_powerhint.py`, and `container-build.sh` checks
that the HAL and its file are in the product.

**Background work** (`init.doha.rc`, `on boot`): the regular build's cpusets
(system-background on 0-1), but background on the little cores 0-3 instead of
CPU 0 (next paragraph), plus lower `cpu.shares` for
background, dex2oat and system-background. The regular build needs no shares,
because schedtune groups don't divide CPU time; cpu groups do, and at the default
weight dexopt would get as much of a CPU as the app on the screen. SurfaceFlinger's
threads are in system-background, as in the regular build. Measured without
background load (4 rounds each): late frames and app starts the same with and
without the cpusets (launcher 27.5 against 25.2 %, SurfaceFlinger missed 11.1 against
10.2 %). 
p1264 had the regular build's background cpuset, CPU 0 only. There a force-stopped
app took 3.4 s to go with one busy background thread and more than 36 s with eight
(0.2 s idle), and it can't start again before that. On CPUs 0-3 it
took 0.2 s with one busy thread, 3.2 s with four and 6.3 s with eight (at nice 10, as most
background threads have: 0.2, 0.5 and 0.9 s). The regular build
wasn't tested for this. Under that same load p1264's limits did keep the
notification shade smooth (18 against 39 % late frames) and the phone cool (52
against 81 degrees). Real dexopt doesn't run in the background cpuset; `cpu.shares`
is what holds it back (launcher 47 against 57 % late, three noisy rounds).
Numbers: `~/doha/mainline/logs/p1264-first/RESULTS.md`, `die2.txt`.
