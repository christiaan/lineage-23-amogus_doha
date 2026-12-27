# Mainline Android against the regular LineageOS 24.0 build

What behaves differently for a user of a Moto G8 Plus between our regular
LineageOS 24.0 and the mainline product (#87). The goal (owner,
2026-12-26): the phone behaves like the regular build, on the mainline
kernel with open HALs, without copying the regular build's bugs.

Compared on the desk on 2026-12-26, nothing built or run on the phone:

- Regular: the images inside
  `lineage-24.0-20261201-UNOFFICIAL-amogus_doha-adbkey.zip`, tree
  `~/android/doha-24.0`.
- Mainline: `super_system.img` of `p1241-install-enforcing-adbkey`, tree
  `~/android/doha-24.0-mainline`, `docs/mainline/` on master.

Evidence column: **image** = read from the built images; **source** = from
source or docs; **guess** = an inference that needs a check.

Paths: `reg:` is a file in the regular images, `ml:` one in the mainline
images, `dev/` is `mainline/android/device/motorola/amogus_doha_mainline/`.

## Fixed by configuration

First group, in the images since p1242 (#87, "p1242-install is on the
phone", lists what was checked there).

| What the user notices | Regular | Mainline before | Change | Risk | Evidence | Ticket |
|---|---|---|---|---|---|---|
| Screen doesn't wake when a charger or cable is plugged in or removed | `config_unplugTurnsOnScreen=true` (`reg:product/overlay/FrameworksResCommon_Sys.apk`, from `device/qcom/common`); `PowerManagerService` uses it as the default of LineageOS's `wake_when_plugged_or_unplugged` | false (AOSP) | `dev/overlay` | Low. Plug-in wake of the kernel passed in #244 | image + source | #87 |
| "LTE" instead of "4G" (and "4G+") | `show_4g_for_lte_data_icon_bool=true`, `hide_lte_plus_data_icon_bool=false` (`reg:product/overlay/CarrierConfigResCommon_Sys.apk`, `res/xml/vendor.xml`); "LTE" kept on three German networks | AOSP defaults | `dev/overlay/packages/apps/CarrierConfig` (also hides the IMS APN, as regular) | Low. "4G+" needs the radio service to report carrier aggregation | image | |
| Car kit or head unit gets no contacts, call history or messages | `bluetooth.profile.pbap.server`, `map.server` = true (`reg:vendor/build.prop`) | unset, so off | `dev/device.mk` | Low. Stack only; not tried with a car | image | |
| Phone can't be used as a Bluetooth keyboard or remote by apps | `bluetooth.profile.hid.device.enabled=true` | unset | `dev/device.mk` | Low | image | |
| Wi-Fi uses the factory MAC address on every network | `config_wifi_connected_mac_randomization_supported=true` (`reg:product/overlay/WifiResCommonMainline_Sys.apk`) | false (module default; `dumpsys wifi` in the p1216a-ap1 log) | `dev/overlay-wifi` (RRO) | Low to medium. The phone gets a new address on each network, so router reservations and MAC filters see a new device, again after every wipe | image + log | |
| Battery usage and estimates computed for the wrong battery | `power_profile.xml` (see "bugs" below) | AOSP placeholder, 1000 mAh | doha's profile (4000 mAh) in `dev/overlay` | Low, statistics only | image | |
| No "Adaptive battery" setting | `config_smart_battery_available=true` | false | `dev/overlay` | Low | image | |
| Quick settings header and portrait status bar size don't match the notch | `quick_qs_offset_height=122px`, `status_bar_height_portrait=80px` (`reg:vendor/overlay/dohaFrameworkOverlay`) | 48dp; 28dp, because `vendor/lineage`'s overlay wins over the mainline product's `DEVICE_PACKAGE_OVERLAYS` entry | `dev/overlay`, `dev/overlay-framework` (RRO) | Low, cosmetic | image | |
| Some games and apps not offered or refusing multi-finger use; built-in IKEv2 VPN and MIDI missing | features `touchscreen.multitouch.jazzhand`, `ipsec_tunnels`, `midi` (`reg:vendor/etc/permissions`) | not declared | `dev/device.mk`; kernel has `XFRM_INTERFACE` | Low | image | |
| MMS may be refused by a carrier | user agent `Android-Mms/2.0` and a profile URL | empty | `dev/overlay` | Low | image | |

Second group, 2026-12-26, for p1245. Checked on the desk only (aapt2,
secilc with the neverallow rules, a config run in an empty out dir):

| What the user notices | Regular | Mainline before | Change | Why the hardware supports it, and risk | Evidence |
|---|---|---|---|---|---|
| New option "Wake screen for notifications" (ambient display), on by default since 2026-12-27 (it came in p1245 as off) | `config_dozeComponent` = SystemUI's DozeService; the option is **on** (AOSP's `config_dozeEnabled`, not overridden) | component empty, no option | `config_dozeComponent` set, `config_dozeEnabled=true` in `dev/overlay` | A pulse needs only the normal "on" state: with `doze_display_state_supported` false (AOSP's default, kept) SystemUI turns DOZE into ON (`DozeScreenStatePreventingAdapter`). Same for every panel. Turned off by the user, `getDozeComponent()` returns null and screen off and sleep don't change. Turned on, the effect on sleep and battery is untested: the night with it off was 1.1 %/h (#232), the first night with it on is the comparison | source |
| Hotspot settings offer 5 GHz | `config_wifi5ghzSupport=true` | false (module default); `SupportedChannelListIn5g[]` in the p1216a-ap1 log | true in `dev/overlay-wifi` | WCN3990 connects at 5280 MHz VHT80 on mainline (`WIFI.md`, #190). The hotspot stays on 2.4 GHz until the user picks 5 GHz. An access point on 5 GHz hasn't run on mainline yet: it can fail to start, 2.4 GHz still works | source + log |
| Charging picture when switched off and plugged in | off-mode charger | the same HAL and pictures are in the image (`vendor.charger`, `--charger`), but SELinux kept it out of `/dev/dri`, which has our own label, so it couldn't draw | one rule in `sepolicy/vendor/graphics.te` | DRM panel driver, both panels. The rule only matters in charger mode. That the boot loader reports charger mode to our kernel, and that the picture appears, is a guess until tried | source |
| Nothing yet: key and long press vibration values | `[0,40,0,0]` for both (`device/motorola/common`) | `[0,20]` and `[0,30]` | same values in `dev/overlay` | See "Haptic feedback" below: Android doesn't use them while our HAL plays the effects itself | source |

Not visible to a user, but needed to stay equal:

- **Two doha-lineage fixes that were in the mainline images by accident**
  (modified files in the reflinked tree) are now patches:
  `mainline/android/patches/system/core/0002` (init's verified boot
  properties, what Play Integrity sees) and `hardware/nxp/nfc/0001` (10 ms
  wait before an I2C write is tried again; an earlier version of this file
  called it a teardown fix, but that one is upstream). `apply_patches` run
  on copies of the touched files: a tree that already has the edits reports
  "already in", a clean one gets them, a second run changes nothing. A `git
  status` over all 1264 projects shows no other doha-lineage change that
  mainline needs: the rest is for the 4.14 kernel, Qualcomm's HALs or their
  sepolicy.
- **`CONFIG_SX933X` and `CONFIG_FPC1020_TEE`** are in
  `config-doha.fragment`. A config made in an empty out dir from kernel
  branch p1244k is now identical to p1244k's own.

## Still different

Sorted by how much a user notices; within a group, config-only first.

### Noticed every day, or a main function is missing

| What the user notices | Regular | Mainline | Fix | Risk | Evidence | Ticket |
|---|---|---|---|---|---|---|
| No "Adaptive brightness" | `config_automatic_brightness_available=true`, curve from `FrameworksResCommon_Sys.apk` | false, empty arrays before p1243 | Set in `dev/overlay` (`SENSORS.md` section 8), in p1243; available on the phone, not tried with the sensor covered: `mainline/android/brightness-check.sh` | A bad reading gives a dim screen, not below level 185 | source + regular `dumpsys display` | #225 |
| No fingerprint unlock | HIDL FPC/Egis HALs, `android.hardware.fingerprint` | no HAL, no feature; enrolment needs TrustZone's Gatekeeper, which writes RPMB: owner decides (`fingerprint-mainline.md`, "Authentication tokens") | Real work | High | image | #130 |
| No VoLTE on SIMs the modem has no carrier profile for, no VoWiFi or video calls; Android shows no VoLTE setting | Qualcomm IMS (`ims.apk`, `IWlanService.apk`), `config_device_volte_available` and friends true | VoLTE through the modem works with one of our two SIMs (outgoing calls stay on LTE, #240); the other needs another modem profile; flags false | The other SIM: small, test plan in #240. The rest: real work | High | image + phone test | #240 |
| Emergency calls don't work | work | blocked | Real work | Safety | source | #295 |
| Headphone jack and headset mic don't work | work | written, not tested yet (`AUDIO.md`, "Headphone jack and headset microphone"); level 20 dB below stock at first | Owner's test with a headset (`mainline/android/jack-check.sh`), then the final level | Medium | source | #224 |
| Charging is slow (500 mA, no TurboPower) | Motorola's charger stack; TurboPower is 5 V, 3 A here | `qcom_pmi632_charger`, 4.2 V and 500 mA caps (patches 0055, 0254). 1.5 A from a wall charger is written (0275, 0276, 0278), off until the attended runs (PMI632-CHARGER.md, "Faster charging") | Real work, kernel | High (battery) | source | #302 |
| Battery percentage is inaccurate | fuel gauge | software estimate | Real work | Medium | source | #302 |
| Rear camera: flat colours, no 4K video, no autofocus, lower photo quality | 4K profile, autofocus, Qualcomm ISP | `media_profiles_V1_0.xml` ends at 1080p; software ISP | Real work | Medium | image + source | #347, #239 |
| Only one rear camera: no ultra-wide | OV16885, working since #55 | no driver | Real work: sensor driver and the shared MIPI switch | Medium | owner + source | #1004 |
| No double tap to wake | `config_supportDoubleTapWake=true`, kernel gesture | none | Kernel work | Low | image | #999 (on hold) |
| Netflix and other protected video limited or refused | Widevine (`drm@1.4-service.widevine`) | ClearKey only | Real work (blob and TrustZone) | High | image | none |
| 32-bit-only apps don't install | `zygote64_32`, `arm64-v8a,armeabi-v7a,armeabi` | `zygote64`, 64-bit only | Board config and 32-bit HAL/Mesa libraries, a full rebuild | Medium | image | none |
| Phone hangs; modem restart can reset it | - | seen | Debugging | High | source | #998, #328 |
| No system updates, no factory reset from Settings, no flashing GApps or zips | recovery, Updater feed (`lineage.updater.uri`) | no recovery (`TARGET_NO_RECOVERY`), no feed. That a Settings reset does nothing useful is inferred | Real work | High | source | #257 |
| Alarms and standby: wake and drain not yet at regular's level | Qualcomm sleep | open items; about 1.2-1.5 %/h seen | Real work | Medium | source | #256, #232 |

### Noticed in particular situations

| What the user notices | Regular | Mainline | Fix | Risk | Evidence | Ticket |
|---|---|---|---|---|---|---|
| Minimum brightness is higher | `config_screenBrightnessSettingMinimum=2` (level 32 of 4095) | 10 (level 185) | Set to 2 in `dev/overlay` (level 57). Dimmed screen: no difference, both use 0.05 (`SENSORS.md` section 8) | Low; not looked at yet | source + regular `dumpsys display` | #225 |
| Haptic feedback feels different | 40 ms for a key and a long press: the HAL plays no effects (LED class), so Android uses the overlay's patterns. The keyboard value `[60]` is no longer in Android 17: a key on the keyboard is also 40 ms | our HAL plays the effects itself: click 12 ms, long press 20 ms, tick 8 ms | Not config only: the open vibrator HAL has to stop offering effects (`HAPTICS.md`, "Key and long press vibration"). The patterns are already in `dev/overlay` | Low | source | #234 |
| Volume steps sound different (media, ring, call) | QCOM curves (`reg:vendor/etc/audio/sku_doha/*volume*`) | AOSP's curves | Left alone on 2026-12-26. Media would get louder at the lowest steps (up to 2 dB on the loudspeaker, 7 dB on a headset, 10 dB on the earpiece), a call on a headset up to 6 dB. Ring, alarm and notification on the loudspeaker would only get quieter (up to 10 dB), but our amplifier gain is already about 13 dB below stock (analog 10.5 against 17.5 dB, digital -6 against 0 dB), so an alarm would get further away from the regular build. First the gain (#366), then the curves | Too loud or quiet | source | #982 (earpiece) |
| Bluetooth hearing aids (ASHA) don't connect | `bluetooth.profile.asha.central.enabled=true` | unset | One property, but the audio path needs a hearing aid to test | Unknown | image | none |
| Bluetooth headset call audio incomplete | works | software SCO | Real work | Medium | source | #233 |
| Bluetooth after deep sleep | works | open items | Real work | Medium | source | #334 |
| Car kit can't use the SIM (SAP profile) | `sap.server` true, `ISap` HAL | no `ISap` | HAL work | Low use | image | none |
| Hotspot, Wi-Fi Direct | work (5 GHz, WPA3, automatic channel) | 2.4 GHz with WPA2 works, 5 GHz can be chosen (above). WPA3, 802.11ac and automatic channel selection are off (`WIFI.md`, "Hotspot flags") | Phone test per flag, then overlay | Medium | image + source | #255 |
| NFC: no payments or tags | works | bring-up | Real work | Medium | source | #235 |
| Second SIM does nothing | dual SIM | slot 1 only | Real work | Medium | source | #281 |
| SIM swap asks for a restart or isn't picked up | works | never run on the phone | Test | Low | source | #251 |
| File transfer and USB tethering | MTP, tethering (RNDIS/NCM) | open items; tethering is NCM only, which older Windows lacks (guess) | Real work | Medium | source | #254 |
| USB OTG sticks and keyboards | `usb.host` | never tried, feature not declared | Test, then declare | Power path | source | none |
| microSD card | works | never tried on a phone | Test | Low | source | #367 |
| No FM radio | `FM2` app, `vendor.qti.hardware.fm` | none | Real work (driver and HAL) | High | image | none |
| No Moto gestures menu (flip to mute, pick up to check, chop for torch, twist for camera) | `MotoActions.apk` | not installed | Add the app, then sensor work: chop, twist and lift use Motorola sensor types mainline doesn't offer (nor may regular, see #132). Proximity and accelerometer gestures could work | Medium | image + source | none |
| No always-on display; the screen doesn't light for notifications unless turned on | AOD available (off), notifications on | AOD not offered, notifications on since 2026-12-27 (above) | Notifications: compare the first night with it on against 1.1 %/h; back to false if it costs clearly more. AOD: the composer has no doze mode (`SupportsDoze()` is false), so the panel would be fully on and keep the phone awake | Drain | source | #256 |
| No colour modes (Natural/Boosted/...) | `config_availableColorModes` | none | Composer and kernel colour support | Medium | image | none |
| GPS fix slower, weak indoors; no network location without Google apps | Qualcomm location with XTRA/SUPL (`com.qualcomm.location`) | standalone GNSS only | Real work; privacy choice (#227) | Medium | image + source | #227 |
| Games wanting Vulkan or GLES AEP are filtered out | `vulkan.*`, `opengles.aep` | turnip is Vulkan 1.0 on A610; not declared | AEP: check Mesa against the AEP list, then declare. Vulkan: real work | Crashes if declared wrongly | image + source | none |
| No step counter | `sensor.stepcounter`, `stepdetector` | not offered by the sensors HAL | HAL work | Low | image | #225 |
| HEVC video recording | HEVC encoder | H.264 only | Real work | Low | image | #238 |
| Touch on Himax-panel phones | works | never booted | Test on the Himax unit | Whole phone unusable there | source | #237 |
| Keys and encryption not hardware backed | TrustZone KeyMint, inline encryption | software | Real work | Security | source | #293, #230 |

The other patches in doha-lineage `lineage-24.0` are for the 4.14 kernel,
the Qualcomm HALs or their sepolicy and don't apply. Its MBN loader (VoLTE
on Dutch SIMs) is part of #240, its touch fix of #999.

## Regular build has a bug here: not copied

| Bug in the regular build | What mainline does | Evidence | Ticket |
|---|---|---|---|
| `device/qcom/common`'s trinket overlay (priority 500) overrides doha's (10): battery stats assume 2850 mAh, not 4000. Its common overlay (800) likewise overrides doha's `config_virtualKeyVibePattern` | ships doha's power profile (above) | image; overlay order by priority, not checked with `dumpsys` | none yet |
| Sensor config bind mount missing and `sensors.moto.so` not installed | n/a | ticket | #132 |
| The ToF sensor has no driver | not offered | ticket | #135 |
| Wi-Fi may stay off after a WLAN firmware crash | not inherited (other driver) | ticket | #88 |

## Compared and found equal

App set apart from the Qualcomm, Motorola and NFC apps above (same launcher,
keyboard, camera app, dialer, messaging, browser, recorder, music,
LineageParts); base resources of all common apps, including SettingsProvider,
LineageSettingsProvider and the Lineage SDK (so the same settings defaults);
APN list; fonts; default ringtone, notification and alarm; display density
(380), cutout and status bar height; navigation bar; notification LED;
mobile data and roaming defaults; adb security.

Left out as not noticeable: ART/dex2oat, LMKD and SurfaceFlinger tuning,
TCP buffers, national SMS shift tables, Hong Kong dual signal bars, legacy
framework tethering and Wi-Fi values, burn-in protection, sustained
performance mode, audio offload and vendor audio properties, low-latency
audio features, ANT+, LE Audio server roles, TTY/RTT settings, the Nearby
services the regular build disables for Google apps.

## How to repeat

Unpack the regular zip's `payload.bin` with `ota_extractor`, the mainline
`super_system.img` with `simg2img` and `lpunpack`, the partitions with
`debugfs rdump` or `fsck.erofs --extract` (tools in the mainline tree's
`out/host`). Compare `build.prop` files, `etc/permissions`, VINTF manifests
and app lists, and for every overlay APK the values from `aapt2 dump
resources` (and `dump xmltree` for `res/xml`), applied in partition and
priority order over the target app.
