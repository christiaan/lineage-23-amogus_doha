# Lights HAL and notification LED (#236)

**Current state (2026-12-22): one white LED, `white:status`.** The owner
measured one white LED on LPG channel 1 (see "Owner result and p236d"). Patch
0203 added three plain LEDs (red/green/blue:status); patch 0209 replaces that
with a single `led@1` (`LED_COLOR_ID_WHITE`, `LED_FUNCTION_STATUS`). Where the
sections below still say red/green/blue (the first tests of p236a/p236b),
read them as history. 0203 is kept as is (it is what p236b ran);
0209 depends only on 0203. The light HAL, ueventd (`*:status`) and sepolicy
need no change for the name; only their comments said TRILED/RGB and were fixed.
Channels 2 and 3 are not described: they drive nothing visible on the tested unit.
Not tested on other variants (the downstream DT is the same for every doha board id).

Milestone M11 of #159. State 2026-12-21: image `p236a-t2400-enforcing-adbkey`
built, tested 2026-12-21: **no LED device appeared** (see "First phone test").

## What is there

- Hardware: the PMI632 TRILED, three sinks on LPG channels 1/2/3 (EN_CTL
  0xd046 bits 7/6/5). Motorola's 4.14 DT deletes the green and blue sinks and
  names the red one "charging"; the owner has seen the LED white and in other
  colours; the first mainline test (multi-color node, #236 comment 10214) showed
  only white whatever `multi_intensity` was. Research:
  `~/doha/mainline/m5-orchestration/research/led-236-white.md`.
- Kernel (branch `lights-236` off `qg-level-302`): `&pmi632_lpg` in
  `sm6125-motorola-doha.dts` with **three plain LEDs** `red:status`,
  `green:status`, `blue:status` (led@1/2/3, one per channel) instead of the
  earlier `multi-led`. Why: LineageOS's lights HAL looks for exactly those
  names, and a multicolor LED applies a new `multi_intensity` only on the next
  `brightness` write, which made the first test ambiguous. Plain LEDs also let
  each sink be tested alone. Config (`config-doha.fragment`):
  `LEDS_QCOM_LPG=y`, `QCOM_PBS=y` (a built-in LPG needs it built in),
  `LEDS_TRIGGER_PATTERN=y`; `LEDS_TRIGGER_TIMER=y` was already set.
- Userspace: `android.hardware.light-service.lineage`
  (`hardware/lineage/interfaces/light`, AIDL ILights V2, in the LineageOS tree,
  no new code) in `device.mk`. It reports notification, battery and attention
  lights on the RGB LED (any colour per sink, `trigger=timer` + `delay_on/off`
  for blinking) and a backlight only if `/sys/class/backlight/` has one of its
  known names. The panel's class device is `5e94000.dsi.0`, so the HAL
  **does not touch the backlight**: the slider keeps working through the
  composer HAL (#285). Not done: a clean-room HAL (the ticket's plan) is not
  needed, the LineageOS one is Apache-2.0 and already part of this product's tree.
- ueventd (`ueventd.doha.rc`): `brightness`, `trigger`, `delay_on`,
  `delay_off` of `/sys/class/leds/*:status` are `system:system 0660`
  (delay_* appear with the timer trigger; ueventd fixes them on its change
  uevent). sepolicy: `genfs_contexts` labels the LPG's `leds` dir `sysfs_leds`;
  `hal_light_default.te` lets the HAL read dirs/symlinks and write files of
  that type. Overlay: `config_intrusiveNotificationLed=true` (else the
  notification LED setting is off).

## Phone test (root shell; LED order: one sink at a time, `multi_intensity`
does not exist any more)

1. `ls /sys/class/leds`: expect `red:status green:status blue:status`
   (plus `white:flash`). `cat max_brightness` of each: 255.
2. One sink at a time, owner reports the colour, 3 s each, off in between:
   `cd /sys/class/leds; for l in red green blue; do echo 255 > $l:status/brightness; sleep 3; echo 0 > $l:status/brightness; sleep 1; done`.
   Optional: `cat /sys/kernel/debug/regmap/*/registers` is not needed; EN_CTL
   0xd046 should read 0x80/0x40/0x20. If only red lights, the LED is a single
   sink: then change the DT to one led@1 (colour as measured) and the HAL's
   name list needs that name (`charging`, `white:status` are in it).
3. Blink: `echo timer > red:status/trigger; echo 255 > red:status/brightness;
   echo 200 > red:status/delay_on; echo 800 > red:status/delay_off`; then
   `echo none > red:status/trigger`.
4. HAL: `ps -A | grep light` (running as system), `dumpsys android.hardware.light.ILights/default`
   (or `lshal`-style `service list | grep light`), `logcat -d | grep -i "Devices\|RgbLed"`
   shows "Found notification RGB LED device: red:status, green:status, blue:status".
5. Notification LED: screen off, then
   `cmd notification post -S bigtext -t test tag1 "hello"` (a notification with
   the setting "Pulse notification light" on, Settings > Notifications; it
   follows `config_intrusiveNotificationLed`). The LED should blink. Dismiss it
   (`cmd notification cancel`... or swipe) and it stops.
6. Battery LED: plug the charger in with the screen off: the LED lights
   (low level red, charging amber, full green, per the framework's
   `config_notificationsBattery*ARGB`; on a single-colour LED it is that
   colour). Unplug: off.
7. Backlight slider: Settings > Display > Brightness: the panel follows (as in
   #285); `logcat -d | grep -i "Found backlight"` shows none from the light HAL.

Expected wrong results to report: AVC denials for `hal_light_default` or
`init` on `sysfs_leds` (`dmesg | grep avc`), "Permission denied" writing
`delay_on` (ueventd fixup did not run), HAL not started (VINTF).

Variants: only the test unit's unit (XT2019-1) is known; LED presence on other
variants is untested (the downstream DT is the same for every doha board id).

## First phone test (2026-12-21, p236a, logs `~/doha/mainline/logs/p236a/`)

- `/sys/class/leds` has only `mmc0::`, `mmc1::`, `white:flash`: no
  `red/green/blue:status`. The LED sequence was therefore not run (the owner
  was waiting to say go; nothing lit). owner saw: <pending>
- Cause: `qcom-spmi-lpg` defers forever: `Failed to get LPG chan SDAM device`
  (`devices_deferred`). `pmi632_sdam_7` (`nvram@b600`, pmic@2) has no driver
  because `CONFIG_NVMEM_SPMI_SDAM=m` in the kernel config and the module is not
  loaded. Fix to try: `CONFIG_NVMEM_SPMI_SDAM=y` in `config-doha.fragment`
  (like QCOM_PBS), rebuild (done in p236b; see the SDAM section below).
- Light HAL: `android.hardware.light-service.lineage` runs as system. Its
  backlight probing is denied by sepolicy: `avc: denied { search } name="backlight"
  scontext=hal_light_default tcontext=sysfs_backlight` (8 lines in dmesg):
  harmless as the HAL skips the backlight, but add `search` on `sysfs_backlight`
  dirs (or dontaudit) to keep the log clean.
- Backlight slider: `screen_brightness 30` gave `5e94000.dsi.0/brightness` 504,
  `200` gave 3217: the slider works through the composer HAL.
- Notification and battery LED not testable without the LED nodes.

## SDAM writes of qcom-spmi-lpg and the HAL path (2026-12-21, p236b)

Owner rule: writing PMIC SDAM needs the owner's OK. Reading
`drivers/leds/rgb/leds-qcom-lpg.c` (branch lights-236) says exactly when the
driver writes to the SDAM nvmem (`pmi632_sdam_7`, `nvram@b600`, SID 2). It is
the only SDAM in our DT (the QG fuel gauge SDAM at 0xb100 is not described, the
fuel gauge driver is not ported, #204 docs), and the LPG's `nvmem-names` names
it `lpg_chan_sdam`; there is no second (`lut_sdam`) SDAM, so patterns go to
LPG-SDAM offset 0x80 and the PBS is triggered through `qcom,pbs`.

Writes (all 1-byte `nvmem_device_write`, via SPMI regmap):

| When | What | Offsets |
|---|---|---|
| **Probe** (`lpg_init_sdam`), once per boot, for each of the 3 LED channels (`sdam_offset` 0x48, 0x56, 0x64) | value 0 to PBS scratch LUT counter, LUT_EN, and PBS_SEQ_EN (`lpg_clear_pbs_trigger`, as `pbs_en_bitmap` is 0) | 0x4e/0x5c/0x6a, 0x48/0x56/0x64, 0x42 (x3) |
| `brightness` set to non-zero while a pattern is loaded (`lpg_brightness_set`, ramp) | LUT_EN=1, then PBS_SEQ_EN=1, PBS SW trigger event | 0x48/0x56/0x64, 0x42; PBS peripheral 0x7400 |
| Ramp channel apply (`lpg_sdam_apply_lut_control`, only if `ramp_enabled` and lo != hi idx) | scratch counter, pattern config, end/start index, ramp step, (pause multipliers: only with a `lut_sdam`) | chan+0x6, +0x1, +0x3, +0x4, 0x47 |
| `hw_pattern` write (`lpg_pattern_set` -> `lpg_lut_store_sdam`) | the pattern brightness bytes | 0x80 + index (LUT size 64) |
| `pattern` trigger removed / pattern cleared (`lpg_pattern_clear`) | LUT_EN=0, PBS_SEQ_EN=0 | 0x48/0x56/0x64, 0x42 |

No write for: plain `brightness` (static colour, `multi_intensity`), the
`timer` trigger (`delay_on` / `delay_off` -> `lpg_blink_set`, a PWM blink with
`ramp_enabled = false`: `lpg_apply()` calls `lpg_sdam_apply_lut_control()` but
it returns at once), and brightness 0 without a pattern. The SDAM driver
(`qcom-spmi-sdam.c`) itself only registers the nvmem device, no write at probe.

So with `NVMEM_SPMI_SDAM=y`, **every boot does 9 one-byte writes of 0 at LPG
probe** (the three channels' scratch/LUT_EN registers and PBS_SEQ_EN),
whatever userspace does. Nothing else writes unless a hardware pattern is used.
Not shared with anything persistent we know of: PMI632's persistent store is
the QG SDAM (0xb100), a different peripheral; `pmi632_sdam_7` is the LPG/PBS
scratch (offsets 0x40-0x7f config, 0x80+ pattern LUT). We did not check the PBS
ROM's own use of 0x42..0x6f beyond Qualcomm's downstream LPG driver; zeros are
what it writes too at init. **Owner decision**: the probe writes happen on the
first boot of any image with the LPG built in, before we can choose. The
alternative is to keep `NVMEM_SPMI_SDAM=m` and never load it (no LED), or patch
the probe to skip the clearing.

### Light HAL path (LineageOS 24.0 `hardware/lineage/interfaces/light`)

`LedDevice::setState`: FIXED -> `brightness` only. A notification blink is
`Effect::TIMED` -> tries, in order: TIMED_QCOM (needs `blink`, `start_idx`,
`duty_pcts`, `pause_lo`, `pause_hi`, `ramp_step_ms` nodes: those are the
downstream QPNP LPG's, **absent** on `qcom-spmi-lpg`, so skipped), then
TIMED_UPSTREAM (needs `timer` in `trigger`: written `timer`, then `delay_off`,
`delay_on`): a PWM blink, **no SDAM write**. `Effect::HARDWARE` -> BREATH needs a
`breath`/`blink` node: absent, falls back to STATIC. The HAL never writes
`pattern` / `hw_pattern`. So the HAL would not program hardware patterns; only
the probe-time zero writes above happen.

### Test plan for p236b (needs the owner's OK for the probe writes)

1. Boot p236b: dmesg `qcom-spmi-lpg`: no "Failed to get LPG chan SDAM"; `ls
   /sys/class/leds` shows `red:status`, `green:status`, `blue:status` (or
   `rgb:status`).
2. Static: write `brightness` (and `multi_intensity` first if multicolour).
3. Blink: `echo timer > trigger; echo 500 > delay_on; echo 500 > delay_off`.
4. Do NOT touch `hw_pattern`, `trigger=pattern`, `pattern`. Then the HAL
   steps 5-7 above (notification, battery) use only brightness and timer.

Image: `~/doha/mainline/android/p236b-t2400-enforcing-adbkey` (kernel out
`doha-mainline-kernel-out-236`, `.config` checked: NVMEM_SPMI_SDAM=y,
LEDS_QCOM_LPG=y). Not flashed: waits for the owner's OK on the probe writes.

## Second phone test (2026-12-21, p236b, logs `~/doha/mainline/logs/p236b/`)

Unattended part only (owner approved the probe-time SDAM writes in #236, not
watching the LED). owner saw: <pending>

- Probe: `qcom-spmi-lpg` and `qcom,spmi-sdam` (`spmi_sdam0`) bound, no defer,
  no PBS/SDAM/LPG error in dmesg. The 9 zero-writes at probe happened without
  visible effect.
- `/sys/class/leds`: `red:status`, `green:status`, `blue:status` (max_brightness
  255 each; nodes `brightness`, `trigger`, no `multi_intensity`), plus mmc0::,
  mmc1::, white:flash.
- sysfs (brightness 64, <= 2 s each): read-back 64 for red, green, blue, 0
  after. Timer trigger on red: `delay_on` 500 reads back 497 (PWM period
  rounding), `delay_off` 500; trigger none + 0 restored. No `pattern` /
  `hw_pattern` written.
- HAL: `Found notification RGB LED device: red:status, green:status,
  blue:status`; `ILights/default` registered. Still 8 `hal_light_default`
  `search` denials on `sysfs_backlight` (harmless, "No backlight devices
  found"). No avc on `sysfs_leds`.
- Notification path: `cmd notification post` uses channel `shell_cmd` with
  `mLights=false`, so the LED correctly stayed off (all three br=0, trigger
  none, no delay nodes) with the screen off, 5 s after posting and after
  removal. `cmd notification` has no cancel/light option: this does not
  test the HAL blink; needs a channel with lights enabled (an app, or a test
  app with `setLights`). Not covered yet.
- Charging: cable in, but the battery reports "Not charging" at 96 %, and
  there is no battery-light setting, so LEDs stayed 0. Not covered yet.
- Return: `doha_return.sh p236b-done` back on LineageOS; no SIM, data off, only
  a link-local address on `rmnet_data0`.

## Owner result and p236d (2026-12-21): one white LED

- Owner's measurement (#236 comment): the LED is ONE white LED on PMI632 LPG
  channel 1. `red:status` lit it white; the green and blue sinks lit nothing.
  The "three plain LEDs" DT above is therefore replaced.
- Kernel (branch `lights-236`, patch `mainline/patches/0209`, on top of 0203):
  `&pmi632_lpg` has a single `led@1` (reg 1, `LED_COLOR_ID_WHITE`,
  `LED_FUNCTION_STATUS`), class device `white:status`; led@2/3 are gone. The
  LineageOS light HAL's single-LED name list has `white:status`
  (`hardware/lineage/interfaces/light/Devices.cpp`, checked in the 24.0 tree).
  ueventd (`/sys/class/leds/*:status`) and sepolicy do not name colours, so
  they are unchanged (only comments in genfs_contexts and hal_light_default.te
  still say red/green/blue).
- Image `~/doha/mainline/android/p236d-adbkey` (kernel out
  `doha-mainline-kernel-out-236`, SDAM/LPG/PBS built in as in p236b). **Not run
  yet.**
- Test plan p236d: (1) `ls /sys/class/leds` shows `white:status` and no
  red/green/blue:status; (2) `logcat -d | grep -i "Found"` from the light HAL
  names `white:status` (or the single-LED equivalent message); (3) notification
  blink: post a notification on an app channel that has lights enabled (screen
  off), the LED blinks, stops on dismiss; (4) charging LED: plug the charger in
  with the screen off, the LED lights, off on unplug; (5) backlight slider
  still works. Probe writes to the SDAM need the owner's OK as for p236b.

## Checks for the next image (p236d or later), white LED only

- sysfs: `/sys/class/leds/white:status/{brightness,trigger,max_brightness}`
  (max 255); no `red:status`, `green:status` or `blue:status`.
  `echo 255 > brightness` lights it white, `echo 0` turns it off.
- HAL: `logcat -d | grep -i "Found"` names `white:status`; `cmd lights`-style
  check is not available (no shell command), so use
  `service list | grep light` (`ILights/default`) and `ps -A | grep light`.
- Notification blink: post from an app channel with lights enabled, screen off;
  watch `cat /sys/class/leds/white:status/trigger` show `[timer]` and
  `delay_on`/`delay_off` exist while it blinks. `cmd notification post` is not
  enough (its channel has lights off).
- Charging LED: charger in, screen off, `white:status` brightness non-zero.
- No avc on `sysfs_leds` (`dmesg | grep avc`).

## Owner test of the single white LED (2026-12-22, p1222e image)

Driven by hand from sysfs with the owner watching `white:status` (the only
status LED, single colour, max_brightness 255): brightness 255 was visibly on,
brightness 20 was visibly dimmer but still on, and the timer trigger with
delay_on/delay_off 500/500 ms was visibly blinking. PASS for all three.
Not covered: the HAL path from a notification, and the charging LED.
Other variants untested.
