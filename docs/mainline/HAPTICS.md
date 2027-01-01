# Haptics (AW8695) and the vibrator HAL on mainline

Index page for #234. Detail lives in `SM6125-STATUS.md`; this page only
lists states and sources. Newest state:
ticket #234 (private tracker).

## Status

| Feature | State | Evidence |
|---|---|---|
| Driver probes, registers `aw8695-haptics` with force feedback, loads `aw8695_haptic_doha.bin` | Works | SM6125-STATUS.md "Haptics: AW8695 (#234)"; status table row "Haptics" |
| Chip runs its RAM sequence for the requested time, no fault latched (protection off, play order as downstream; patches 0081-0082) | Registers checked: PWMPRC `20`, PRLVL `3f`, SYSINT `0x01` (DONE only), GLB_STATE `07` during the play | #234 comment 10294 (run 2), image `h234p-adbkey`, logs `~/doha/mainline/logs/h234-diag-run2/` |
| Motor moves, felt by a person | **Yes, on a phone with a working motor** (borrowed Himax phone, test image from RAM, 2026-12-28): 1 s plays without boost and 0.3 s plays with boost were both felt, the short ones as stronger. That drives the kernel's force feedback device directly, without Android | #234 comments 23161, 23162, `~/doha/mainline/logs/himax-234a-1228-run2/` |
| Test unit `<test-unit>` | **Its motor is broken or disconnected**: resistance 76 ohm or more, against 22 ohm on the Himax phone. Nothing can be felt on it, whatever the software does. See "Motor resistance" | #234 comments 23155, 23156 |
| Clicks as the vendor plays them (boost), `setAmplitude(-1)` | Patch 0283 and qcom-open-daemons branch `vib-click-234`: the kernel half **ran on the Himax phone and is felt, but not as stronger** than 40 ms of the old loop (2026-12-28). The HAL half is only checked on the host | "Felt test of patch 0283" below |
| AIDL vibrator HAL (`vibrator-hal-open`) | Runs; uses `/dev/input/event2`; synced effect finished (317 ms, rc 0); oneshot 300 ms ok on p1215a. It only logs its startup line | #227 comment 10184 (image `combo-1214b-adbkey`, run `combo-run4`), `SM6125-STATUS.md` Haptics row (oneshot, p1215a) |
| Vibration while SELinux enforcing | Passed ("vibration") | ANDROID-USERSPACE.md "Phone runs of p1221a" |
| Vibration through Android on a phone with a working motor | Not tested. #234 stays open for this and for the strength of the clicks | #234 comment 23161 |
| Other hardware variants | Untested (the haptics part is the same on all known ones, unverified) | SM6125-STATUS.md "Haptics: AW8695 (#234)" |

## Where to read more

- SM6125-STATUS.md: [Haptics: AW8695 (#234)](SM6125-STATUS.md#haptics-aw8695-234) and the "Haptics" row of the status table.
- ANDROID-USERSPACE.md: [Phone runs of p1221a, enforcing](ANDROID-USERSPACE.md#phone-runs-of-p1221a-enforcing-2026-12-17).
- #234 comments 10294 (register table and UVLO analysis), 10303, 10310, 10358. #227 comment 10184 (vibrator HAL running).

## Test scripts

- `mainline/android/h234-diag.sh [serial] [ff|hal] [ms]` (adb root; motor
  resistance, probe check, register dumps and an `h234-ff` force-feedback
  play, at most 1000 ms). Exit code 4 means that it measured no working
  motor. Drives the test unit only (since 2026-12-28; before that it
  refused nothing). Replaces the old `tools/h234-test.sh`.
- `h234-diag.sh [serial] resist`: only the motor resistance, no play.
- `H234_WRITE_OK=aw8695-ram h234-diag.sh [serial] ramdump [bytes|all]`: reads
  the waveform RAM back and compares it with the firmware file. Until
  2026-12-28 it stopped with `mode too long` before writing anything:
  toybox `i2cset` wants the mode (`b`) as its last argument. The fixed
  version hasn't been run on a phone.
- By hand: `cmd vibrator_manager synced -f oneshot -a 1000 255` (at most 1 s).

## Motor resistance: check this first (2026-12-28)

`h234-diag.sh [serial] resist`, also the first step of `ff` and `hal`. It
follows the vendor driver's `lra_resistance` attribute: the chip measures
the motor's resistance (RLDET 0x60, 298 mOhm per step) without playing. The
four registers it changes (0x04, 0x36, 0x5e, 0x5f) are put back and read
back.

| Phone | RLDET | Resistance |
|---|---|---|
| Himax phone (motor works), before and after 18 plays | 73 to 76 | 21.8 to 22.6 ohm |
| Test unit `<test-unit>`, five readings | 255 | 76 ohm or more (top of the scale) |

The regular 4.14 build points the same way: it measures the motor's
resonance at boot and gets `f0=0` in every log of the test unit that has
the reading (since 2026-11-12), against 2009 to 2058 (0.1 Hz) on other
phones.

What this changes:
- The failed felt tests of 2026-12-14, 12-22 and 12-28 were all on the test
  unit, so they say nothing about the driver or about patch 0223.
- "Motor really moves: yes, by microphone" (comment 10358) is
  **withdrawn**. That recording was made on the test unit too, so its
  205 Hz was most likely electrical pickup of the drive signal. A
  recording only counts if it is far louder than that one (6.4; regular
  builds gave 58 to 93, #234 comment 23154).
- On the test unit, look at registers and logs only. Feeling a vibration
  needs another phone, or a repair of this one's motor or its contacts.

## Play start order vs the vendor driver (desk review, backlog 227, 2026-12-22)

Ours = `mainline/patches/0073` + `0081` + `0082` (what image p1222e ran in
#234 comment 13629). Downstream = `~/android/doha-kernel` (branch `lts`,
`f5993081c2af`) `drivers/misc/awinic/aw8695/aw8695.c`, line numbers there.
Downstream runs two paths: a play shorter than 100 ms is the "short" click
(`aw8695_vibrate` 1909, `AW8695_HAPTIC_RAM_MODE`), 100 ms or longer the
"long" vibration (`aw8695_vibrator_work_routine` 3268,
`AW8695_HAPTIC_RAM_LOOP_MODE`). Ours always loops waveform 2, which is the
downstream long play.

| Step | Downstream long (wav 2 looped) | Downstream short (wav 1 once) | Ours (0082) |
|---|---|---|---|
| Stop | GO off (held >= 2 ms after GO on, `play_go` 587), poll GLB_STATE to 0 (2 ms steps), mask UVLO, STANDBY | same | GO off at once, poll GLB_STATE to 0 (1 ms steps), STANDBY (all IRQs masked since probe) |
| Supply check | RAMINIT on, DETCTRL VBAT_GO, poll, read VBATDET 0x62, RAMINIT off (`get_vbat` 981) | none | none |
| Gain DATDBG 0x39 | `long-gain-normal` 0x80 * 4200 / vbat, cap 0xb3 (`ram_vbat_comp` 1015) | 0x80 | magnitude * 0x80 / 0xffff, max 0x80 |
| SEQ | WAVSEQ1 = 2, WAVLOOP1 seq1 = 0xf (`set_repeat_wav_seq` 698) | WAVSEQ1 = seq[0] (1), loop 0 | WAVSEQ1 = 2, WAVLOOP1 = 0xf, WAVSEQ2 = 0 |
| Play mode | SYSCTRL RAM (b3:2 = 0) | RAM | RAM (same write as the next row) |
| Boost before active | bypass (b1 = 0) | bypass | bypass |
| Leave standby | b0 = 0, read SYSINT, unmask UVLO (`haptic_active` 459) | same | b0 = 0, read SYSINT |
| Boost | **stays bypass** | on (b1 = 1) after active, then `msleep(3)` | **on after active, 3 ms** |
| GO 0x05 b0 | right after active, no delay | after the 3 ms | after the 3 ms |
| RTP mode | not used (RTP only for seq >= the RTP base) | not used | not used |

Differences, most likely first:
1. **Boost on during the loop.** Downstream never runs the looped waveform
   with the boost; it plays it from VBAT (bypass) and sets GO straight
   after leaving standby. Hypothesis 4 of the research note (boost in the
   same write as leaving standby) was already fixed by 0082 and was in the
   p1222e image the owner held, so it is ruled out; this is what is left.
2. **No battery compensation.** Downstream drives the long play with a
   gain of about 0x8a at 3.9 V (0x80 * 4200 / vbat), we with 0x80 at most,
   and much less for weaker FF magnitudes (the 800 ms test at 20000 was
   gain 0x27).
3. Short clicks: downstream plays waveform 1 (click with brake) once with
   the boost; we loop waveform 2 and cut it off. Weaker clicks, not
   silence. Not in 0223 (ff-memless gives no length to choose by); done in
   0283, see "Key and long press vibration".
4. GO held >= 2 ms before stop. Only matters for very short plays.

Patch `mainline/patches/0223-Input-aw8695-play-the-looped-waveform-as-the-vendor-.patch`
(in the images since p1223d): 1, 2 and 4. Module parameter `aw8695.boost` (default 0,
writable at `/sys/module/aw8695/parameters/boost`) switches back to the
0082 start for an A/B test in one image; it is a test aid, drop it before
upstreaming.

Risks of 0223:
- Gain above 0x80 (up to 0xb3 at 3.0 V) means more drive than any play so
  far, but in bypass, as stock does. Never combine it with the boost
  (the patch doesn't: `boost=1` uses the plain gain).
- Bypass gives a lower output swing than boost; if the motor was moving
  but too weakly to feel, `boost=0` can be weaker still. That is why the
  parameter exists.
- VBATDET scale (6100 mV / 256) and the VBAT_GO bit (DETCTRL b1) are taken
  from the vendor source, unchecked on hardware. A wrong reading is
  clamped to 3000-4500 mV, so the gain stays within 0x77..0xb3 of a full
  play. Turning RAMINIT on for the measurement is what downstream does;
  it does not touch the RAM contents.
- The vbat measurement adds up to 10 ms (poll timeout) before each play.
- Current draw: bypass draws from VBAT without the boost converter, which
  is less peak current than the boost path (BSTCFG peak 2 A unchanged).
- Untested on other hardware variants (all known doha units carry the
  same AW8695, unverified).

Felt test (2026-12-28, Himax phone): both `boost=0` (1 s, gain about
0x79) and `boost=1` (0.3 s, gain 0x80) are felt, the second as stronger.
That is one person's impression and the lengths differed too. The f0
calibration (`aw8695_haptic_f0_calibration`, trim register 0x5b) isn't
needed to explain anything any more; it stays a possible improvement, as
phones differ (2009 to 2058).

## Key and long press vibration against the regular build (2026-12-26, desk)

Android asks the HAL for an effect (click, heavy click, tick, double click)
and uses the overlay's patterns only if the HAL can't play it
(`PerformPrebakedVibratorStep`, `PrebakedFallbackAdapter`). The regular
build's Qualcomm HAL drives the LED class device and reports no effects
(`vendor/qcom/opensource/vibrator/aidl/VibratorOL`), so it plays the
patterns, and its kernel (`aw8695_vibrate`) answers every request under
100 ms with waveform 1 once, boost on, gain 0x80. Waveform 1 of
`aw8695_haptic_doha.bin` is 646 samples, 27 ms at 24 kHz; waveform 2 (the
looped one) is 234 samples with a lower peak (79 against 103).

Mainline does the same since patch 0283 and qcom-open-daemons branch
`vib-click-234` (2026-12-28; the kernel half ran on the Himax phone, the HAL
half is only checked on the host):

| Effect | Regular: pattern (motor) | Mainline: request (motor) |
|---|---|---|
| Click: key, keyboard | 40 or 60 ms (27 ms click) | 40 ms (27 ms click) |
| Heavy click: long press | 40 ms (27 ms click) | 40 ms (27 ms click) |
| Tick | 10 ms | unsupported: the same 10 ms pattern |
| Double click | 30, pause 100, 30 ms (two clicks) | 40 ms twice, 130 ms apart (two clicks) |
| Release of a key | nothing (no fallback) | nothing |

- **Kernel, patch 0283.** ff-memless passes the driver only a magnitude, so
  the driver now does its own force feedback and sees the length. Below
  100 ms: waveform 1 once, boost on after going active, 3 ms, GO, gain at
  most 0x80. From 100 ms, or without a length: waveform 2 looped from the
  battery, as before. A play keeps its kind when Android changes the
  amplitude halfway (it re-sends the effect with the time left). A click
  isn't started again for that, only its gain register is written;
  whether the chip takes that in the middle of a play is unverified.
- **HAL, click length.** 40 ms instead of 27: Android calls `off()` as soon
  as the callback comes, so 27 ms would cut off the click's end, where the
  brake is. **40 ms may still be too short**: the click was assumed to
  start about 5 ms after the request, but on the Himax phone it hadn't
  started after 10 ms (see the felt test below). Measure it through
  Android before changing the value.
- **HAL, `setAmplitude(-1)`.** Android sends -1 ("default amplitude") for the
  10 ms tick pattern. The HAL refused it, so a tick played at whatever
  amplitude was set last. It now sets full amplitude, but still answers
  ILLEGAL_ARGUMENT: the VTS requires that for -1 and Android only logs it.
- The HAL plays click and heavy click at full scale whatever the strength,
  as the regular build has only one.

The images get this once the HAL branch is merged and the
`qcom-open-daemons` pin in `mainline/userspace/pins.txt` is raised. The two
halves work apart as well: the new kernel with the old HAL plays the click
but cuts its end, the new HAL on an older kernel plays 40 ms of the loop.

Check on a phone:
- Registers (the test unit will do): `h234-diag.sh ff 40`, expect during
  the play SYSCTRL 0x04 = 0x42, WAVSEQ1 0x07 = 0x01, gain 0x39 = 0x80. The
  first sample can come too late for GO: the click lasts 27 ms.
- Feel, on a phone with a working motor, next to the regular build:
  `cmd vibrator_manager synced -f prebaked 0` (click), `5` (heavy click).

### Felt test of patch 0283 (2026-12-28, Himax phone)

Image `himax-234b.img`, run from RAM, so the kernel's force feedback device
without Android. Three rounds of A: 2 pulses of 40 ms of the old loop (no
boost), B: 4 new clicks (40 ms requests), C: a 1 s play. The owner held the
phone, **felt them, and judged all to be of the same intensity.** Log:
`~/doha/mainline/logs/himax-234b-1228-1226/acm.txt`.

- **Click:** WAVSEQ1 0x01, no loop, gain 0x80 in the click plays. SYSCTRL 0x42
  (boost on) was caught in one of 12 clicks. The other samples came before
  the boost was switched on, so they say nothing about it.
- **Start:** GO was still 0 in all 12 samples, taken from 10 ms after the
  request. The state machine was back at 0 after 59 to 90 ms. The test's own
  register reads share the bus with the driver and slow it down, so the real
  times may be shorter.
- **Long play:** WAVSEQ1 0x02, looped, bypass, gain 0x79, as before the patch.
  It stopped by itself after 1016 to 1032 ms of the 1000 ms asked,
  with an amplitude change (a second upload) after 100 ms.
- **Motor:** 22.4 to 22.6 ohm before, 22.4 to 23.5 ohm after.

So the boost makes no difference a person noticed here. A real old click was
shorter than A (the old HAL asked for 27 ms), and that comparison hasn't been
made. Patch 0283 still matches what the regular build does.

## VTS check of the vibrator HAL (desk review, no phone, 2026-12-22)

Source: Android 17 `hardware/interfaces/vibrator/aidl/vts/VtsHalVibratorTargetTest.cpp`
(read in `~/android/doha-24.0-mainline`), against `vibrator-hal-open` at the
pinned qcom-open-daemons commit `d289f73` (`daemons/vibrator-hal/src/{hal,vib}.rs`).
Nothing was run on hardware; "pass" means by reading the code and the host
tests. Capabilities reported: `ON_CALLBACK | PERFORM_CALLBACK | AMPLITUDE_CONTROL`,
interface version 4. Tests gated on a capability the HAL doesn't report
(COMPOSE_EFFECTS, ALWAYS_ON_CONTROL, EXTERNAL_CONTROL, GET_RESONANT_FREQUENCY,
GET_Q_FACTOR, FREQUENCY_CONTROL, COMPOSE_PWLE_EFFECTS, PWLE V2, vendor
effects) skip, or expect UNSUPPORTED_OPERATION. The test's `TearDown` calls
`off()`, which is OK.

| VTS check | What the HAL does | Result |
|---|---|---|
| `OnThenOffBeforeTimeout`: `on(2000)`, `off()` both OK | `on` uploads and plays the FF effect, `off` stops it | pass |
| `OnWithCallback` (cap set): `onComplete` within 250 ms + 1 s, elapsed >= 250 ms | timer thread started after the play, fires at t0 + 250 ms (host test `callback_fires_after_the_timeout`) | pass |
| `OnCallbackNotSupported` | cap is set, test does nothing | pass (skipped) |
| `ValidateEffect`: supported effects return OK and length > 0, others UNSUPPORTED, for LIGHT, MEDIUM, STRONG | CLICK 40, HEAVY_CLICK 40, DOUBLE_CLICK 170 ms (27, 27, 157 before `vib-click-234`); TICK and every other `Effect` value is UNSUPPORTED_OPERATION (since `3cd3851`) | pass |
| `ValidateEffectWithCallback`: callback within length + 1 s, elapsed >= length | DOUBLE_CLICK callback at t0 + 170 ms, the others at their length | pass |
| `ValidateEffectWithCallbackNotSupported` | cap set, skipped | pass (skipped) |
| `InvalidEffectsUnsupported`, part 1: out-of-range effect value | `effect()` returns None, UNSUPPORTED_OPERATION | pass |
| `InvalidEffectsUnsupported`, part 2: valid effect, out-of-range strength must be UNSUPPORTED_OPERATION (or unknown transaction) | answered ILLEGAL_ARGUMENT | **fail**, fixed |
| `PerformVendorEffect*` (supported, stability, empty data, invalid scale) | no cap, skipped | pass (skipped) |
| `PerformVendorEffectUnsupported`: UNSUPPORTED_OPERATION for each strength | `performVendorEffect` is unsupported | pass |
| `ChangeVibrationAmplitude`: `setAmplitude(0.1, 0.5, 1.0)` while `on(2000)` OK | maps to FF magnitude, re-uploads with the time left | pass |
| `AmplitudeOutsideRangeFails`: -1, 0, 1.1 must be ILLEGAL_ARGUMENT | `!(a > 0 && a <= 1)` gives InvalidArgument (also NaN). -1 also sets full amplitude, but still returns the error | pass |
| `AmplitudeReturnsUnsupportedMatchingCapabilities` | cap set, skipped | pass (skipped) |
| `ChangeVibrationExternalControl`, `ExternalAmplitudeControl` | no cap, skipped (the `else` branch needs no EXTERNAL_AMPLITUDE_CONTROL: not reported) | pass |
| `ExternalControlUnsupportedMatchingCapabilities`: `setExternalControl(true)` UNSUPPORTED | UNSUPPORTED_OPERATION | pass |
| `GetSupportedPrimitives`, `GetPrimitiveDuration`, `Compose*` (valid, scale, delay, size, callback, unsupported primitives) | need CAP_COMPOSE_EFFECTS, skipped. `getSupportedPrimitives` returns an empty list, `getPrimitiveDuration` and `compose` UNSUPPORTED | pass (skipped) |
| `AlwaysOn` | needs CAP_ALWAYS_ON_CONTROL, skipped; `getSupportedAlwaysOnEffects` is empty, `alwaysOnEnable` and `alwaysOnDisable` UNSUPPORTED | pass (skipped) |
| `GetResonantFrequency` | no cap: UNSUPPORTED_OPERATION | pass |
| `GetQFactor` | no cap: UNSUPPORTED_OPERATION | pass |
| `GetFrequencyResolution`, `GetFrequencyMinimum`, `GetBandwidthAmplitudeMap` (no FREQUENCY_CONTROL: unknown or unsupported) | UNSUPPORTED_OPERATION | pass |
| `GetPwlePrimitiveDurationMax`, `GetPwleCompositionSizeMax` (no cap: unsupported) | UNSUPPORTED_OPERATION | pass |
| `GetSupportedBraking` (no COMPOSE_PWLE_EFFECTS: unsupported) | returned an empty list with OK | **fail**, fixed |
| `ComposeValidPwle*`, `ComposePwle*Boundary` | need COMPOSE_PWLE_EFFECTS, skipped; `composePwle` is UNSUPPORTED | pass (skipped) |
| `FrequencyToOutputAccelerationMap*` (unsupported without FREQUENCY_CONTROL) | UNSUPPORTED_OPERATION | pass |
| PWLE V2 getters, dependency checks, `ComposeValidPwleV2*`, invalid-input tests | no CAP_COMPOSE_PWLE_EFFECTS_V2, skipped | pass (skipped) |
| `ComposePwleV2Unsupported`: UNSUPPORTED_OPERATION | UNSUPPORTED_OPERATION | pass |

Result: 2 checks would fail (both inside `InvalidEffectsUnsupported` and
`GetSupportedBraking`), everything else passes or skips. The reporting side
(VtsHalVibratorManager) isn't relevant: there is no manager HAL, the
VtsHalVibratorTargetTest runs against the unmanaged `IVibrator/default`.
Unverified on hardware: callback timing tolerances (1 s in the test) and
the `getInterfaceVersion` the build reports (the code says 4).

### Fix list

1. Done, qcom-open-daemons branch `vib-vts-234` (commit `ab765e9`, off
   `d289f73`): an unknown strength now gives UNSUPPORTED_OPERATION, through
   `vib::resolve_perform` (host test
   `unknown_effect_or_strength_is_unsupported_not_illegal`).
2. Done, same commit: `getSupportedBraking` gives UNSUPPORTED_OPERATION.
3. After the owner merges `vib-vts-234`, bump the `qcom-open-daemons` pin in
   `mainline/userspace/pins.txt` (not done here: the pin carries other
   branches' work).
4. Run the real `VtsHalVibratorTargetTest` on the phone (it plays
   vibrations up to 2 s; its checks don't need a working motor). Not run yet. The wrapper is below.

### What the table proves, what it does not (2026-12-24)

Proves: the HAL's answers match what each test asserts, as far as reading
`hardware/interfaces/vibrator/aidl/vts/VtsHalVibratorTargetTest.cpp` (the
copy in the doha-24.0-mainline tree) against `hal.rs`/`vib.rs` and the host
tests can show. It found two real mismatches (`InvalidEffectsUnsupported`
part 2 and `GetSupportedBraking`), fixed in `ab765e9`. It is a desk
walk-through, so it does not prove any of these:

- No test binary, service or phone was involved: nothing ran on hardware.
- Timing. Callback tests allow 1 s of slack; the walk-through assumed the
  timer thread and the FF play start without delay.
- `getInterfaceVersion` (the code says 4; the build's AIDL stub is
  `android.hardware.vibrator-V4-ndk`, which the test links) is unchecked.
- The test is parameterised from `findUnmanagedVibratorNames()`
  (`IVibrator/default`) and the suite is `GTEST_ALLOW_UNINSTANTIATED`: if
  the service is not registered or not in the vintf manifest, the binary
  prints "Running 0 tests" and exits 0. A green exit alone proves nothing.
- `OnThenOffBeforeTimeout` does `on(2000)`, `sleep(1)`, `off()` (the table
  row omits the sleep): 1 s of vibration. `ChangeVibrationAmplitude`
  vibrates 2 s (`sleep(1)` twice). The effect tests play every
  supported effect at three strengths (40, 40, 170 ms each), about 0.75 s
  per test, and `OnWithCallback` 250 ms.
- The kernel and SELinux side: whether the HAL domain can reach the FF device at play time is not something this table tests (it only reads the HAL code).

### VTS wrapper and build line (edit-only, not run)

Build: the test is an AOSP `cc_test` already in the tree, so it needs no
`PRODUCT_PACKAGES` line (the KeyMint and Gatekeeper VTS binaries sit in
`testcases/` the same way). In the userspace build container:
`m VtsHalVibratorTargetTest`, binary at
`out/target/product/amogus_doha_mainline/testcases/VtsHalVibratorTargetTest/arm64/VtsHalVibratorTargetTest`
(not built yet: `ls testcases | grep -i vib` is empty).

Run: `mainline/android/vib-vts-check.sh run <runname>` pushes the binary to
`/data/local/tmp`, runs it with `--gtest_filter`, saves
`~/doha/mainline/logs/<runname>/vib-vts.txt` and prints PASS, FAIL (each
failed test named) or INCONCLUSIVE ("Running 0 tests", see above).
`parse <log>` judges a saved log, `selftest` runs on fixture logs (in
`run-host-tests.sh` as `vib-vts-check`). Test unit only (`doha_guard`).

Owner rule: vibration is felt, so a run needs the owner's GO and each
vibration must be 1 s or less. A go in the chat is enough (the token file
was dropped 2026-12-27 at the owner's request). The wrapper enforces the
length: its default filter is `-*ChangeVibrationAmplitude*:*OnThenOffBeforeTimeout*`,
which leaves out the 2 s and the 1 s-plus tests. The full suite
(`VIB_FILTER='*'`) goes over that cap and needs the owner's separate OK.
These tests are NOT scheduled: the run waits for a session with the owner
at the phone (backlog item for #234).

## Register values that look odd but are normal (#234, p1223b read-only diag)

From `aw8695.c` (branch p1223b) and #234 comment 14077:

Since patch 0283 a play below 100 ms differs from the values below: during
it SYSCTRL is 0x42, WAVSEQ1 0x01 and the gain at most 0x80, and SYSCTRL is 0x43 afterwards.

- **SYSCTRL 0x04 = 0x43 at idle**: b6 (WAVDAT_MODE, not touched by the
  driver) and b1 (BST_MODE = boost) are chip reset defaults, b0 is
  STANDBY. The driver's stop only sets b0, so after a play with the
  default `boost=0` it reads 0x41 (bypass kept). During a play it is
  0x40 (active, bypass, RAM); 0x42 only with `boost=1`. The old footer
  expectation "0x01" was wrong; 0x43 was already seen in comment 10294.
- **WAVSEQ1 0x07 = 0x01 at idle**: reset default. The driver writes 2
  when it plays, so 0x01 means no play since probe (so the latch below
  was not caused by a play).
- **GAIN 0x39 = 0x7e during a play**: the default start (since patch
  0223) scales the gain by 4200 mV / vbat measured by the chip
  (`aw8695_vbat_gain`, vbat clamped 3000..4500 mV). 128 * 4200 / vbat =
  126 means vbat 4234..4266 mV, a full battery. Range 0x77..0xb3. 0x80
  is only written with `boost=1` (no compensation) and is the idle value.
- **SYSINT 0x02 = 0x30 since probe (UVLO + FF_AE)**: not a defect. UVLO
  is also the chip's live status SYSST b5, set whenever it is in standby
  and clear while it plays (comment 10294), so the latch is an edge of
  standby, not a supply dip. FF_AE (FIFO almost empty) is always true
  with an empty FIFO in RAM mode. Both are masked (SYSINTM 0xff, no
  interrupt line is used), nothing reads the latch, and the play itself
  latches DONE only, with SYSST b5 clear while playing. SYSINT is
  read-to-clear. Which standby edge latched it during probe (reset,
  offset calibration, firmware load) was not isolated; clearing SYSINT
  at the end of probe would hide it but changes nothing, so no patch.
  Only UVLO, OCD or BSTERR latched by a play is a fault.

## h234-diag-selftest.sh (usage)

`mainline/android/h234-diag-selftest.sh`: host test of `h234-diag.sh` (the
AW8695 diagnostic above). It runs the pushed phone scripts locally behind a
fake `adb`, a fake `i2cget`/`i2cset` on a register file and a RAM image.
Changes nothing on the phone (touches no phone).
Command: `mainline/android/h234-diag-selftest.sh`

