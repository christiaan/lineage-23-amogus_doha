# HX83112A panel and touch on the Himax unit: review and test plan

Ticket #237 (part of #87). Written 2026-12-22 with no phone and no build; first
run on 2026-12-27, see "First run". The next session is prepared in the section
right below.

## Session image himax-6a: suspend, five fingers, facts and sound (2026-12-30, run)

**Result on the Himax unit: everything passed except sound** (log
`~/doha/mainline/logs/himax-6a-run-2110/`; nothing written, the phone went back
to its own ROM on slot b by itself).

- Brightness steps and screen off/on 3 times: clean, seen by the owner.
- Touch: 5 fingers at once, 16 contacts, none outside the panel.
- Sleep: 3 of 3 rounds of s2idle, clock stopped for 10.0 to 10.6 s, woken by
  the RTC; each time a clean picture and touch worked.
- Hardware: apart from the panel and touch controller the same as the test unit
  (battery id SB18C52858 with about 249 kohm, front camera 0x2185, rear camera
  0x08d1, two CS35L41, CS48L32, AW8695, SX9331, PN553, hwrev 0xC000, the same
  boot loader and TrustZone). The charger driver picks the SCUD battery table.
  Touch firmware 0x510a0441.
- Fingerprint sensor: FPC. `ro.vendor.hw.fps_id` is empty on its own ROM, but its FPC
  service runs and its driver has an interrupt.
- Not covered: Android itself on this panel, the ultra-wide camera, sound.

**Sound doesn't work in this image.** The first rehearsal left `adsp.b02`
behind (fixed after 6a). With all files the DSP starts, but it refuses the
codec's clock request (`q6afe cmd = 0x100f3 returned error = 0x16`), so
`va_macro` fails to probe and there is no sound card. See the next section;
skip the step (`s`) until it has worked on the test unit.

### Why there was no sound, and himax-6d (desk work, 2026-12-30, not run yet)

**Most likely the codec asks too early.** The driver `va_macro` asks the DSP
for its clocks as soon as the DSP's audio service appears. The logs of 178
starts of the DSP, in Android and in small images, show:

| Time from "adsp is now up" to the codec's probe | Starts | Refused with 0x16 |
|---|---|---|
| 43 and 48 ms (himax-6c, himax-6b) | 2 | 2 |
| 53 ms and later | about 175 | 0 |

The session image has little else to do, so it gets there first. In Android the
same request comes a little later (78 ms in p1250), only because the phone is
busy. The driver core doesn't try a failed probe again.

**The retries of himax-6c never reached the DSP.** They wrote to the driver's
`bind` file, which doesn't exist (`suppress_bind_attrs` in the driver). The log
says `codec probe again: 0`, where 0 means that the write failed, and has no new
kernel line after it. So "the same error for 30 s" was wrong.

0x16 isn't in the kernel's list of DSP errors, nor in the stock kernel's audio
one; both end at 0x15. Another list in the stock kernel (`cpe_err.h`, for a
different Qualcomm audio core) calls it "terminated".

What it isn't: the kernel options for sound, clocks and the DSP are the same as
in the Android image. In Android the card also comes up before the modem runs
and with no CDSP start in the log, and the DSP is started by hand there too. So
no pd-mapper, qrtr service or other helper is needed, and none was added.

One other difference is left: both failed images are also the only ones without
the eMMC driver. One run tells the two apart.

**himax-6d** has the kernel and device tree of himax-6c; in the ramdisk only
`/init` changed. It asks again through `/sys/bus/platform/drivers_probe`, which
does work for this driver: 1, 2 and 3 s after the DSP start, then every 5 s
until 30 s. Built with the two steps `initramfs` and `bootimg` and
`NAME=himax-6d` (sha256 in `himax-6d.sha256`); `--inspect` ends in "image OK".
In the log of the `audio` step:

- `codec probe again, 1 s after the DSP start: ok, the first one was too early`,
  then a sound card and two beeps: the cause was the timing, sound works. The
  first 0x16 error stays in the log and is harmless.
- `refused again` every time, with a new 0x16 line each time, and
  `done ... audio FAIL no sound card, the DSP gives the codec no clocks`: not
  the timing. Look at the eMMC driver next.
- `FAIL no sound card, but the codec has its clocks`: the clocks work and
  something after them fails; the log lines above it say what.
- No `codec probe again` line at all, and two beeps: the first request was late
  enough this time. That says nothing about the cause.

Android has the same weak spot: a boot in which the request comes within about
50 ms would have no sound until the next one. Not seen in any log. A lasting fix
belongs in the kernel (wait or ask again when the DSP refuses).

Sources: a report of the same code 0x16 from q6afe on another phone, for the
command 0x100f4, with a failed `va_macro` and no cause found
(https://lkml.iu.edu/2604.2/07556.html); a "wait until the DSP is ready" check
that was added for the newer audio firmware
(https://lkml.iu.edu/hypermail/linux/kernel/2301.1/05205.html, title only read).
Nothing found for SM6125, SM6115 or QCM2290.

**When only the power key helps** (desk audit of the image): a hang inside the
sleep, a hard hang while awake, and a driver stuck in a step, because the
restart itself can then block. So the restart after 25 minutes isn't guaranteed.

For lines 6 to 9 of the checklist in #87. One RAM-only image, one session of
about 12 minutes (at most 25, then the phone restarts by itself). It works in
steps: the phone does nothing until the PC sends the next step, and the PC
sends the steps with something to see or do only after Enter.

- Image: `~/doha/mainline/himax-6a.img` (sha256 in `himax-6a.sha256`), kernel
  branch p1250k with `config-doha.fragment` + `config-himax-session.fragment`.
- On the phone: `mainline/initramfs/himax-session.c`. On the PC:
  `mainline/android/himax-check.sh --session` and `mainline/acm-session.sh`.
- Built with (own out dir):
  ```
  export KSRC=~/android/doha-mainline-kernel-p1227k KOUT=~/android/doha-mainline-kernel-out-himax6
  export EXTRA_FRAGMENTS=himax-session SESSION=1 FW_DSP=1 FW_SENSORS=0 FW_MODEM=0 FW_BT=0 NAME=himax-6a
  for s in config kernel camera headers initramfs bootimg; do mainline/build.sh $s || break; done
  ```

### Why it can't write to the phone

- `fastboot boot` runs it from RAM. The eMMC driver is switched off
  (`initcall_blacklist=sdhci_msm_driver_init`), so the image has no storage
  device at all. The `facts` step lists the block devices, and the script stops
  if one of them is storage.
- No modem, rmtfs, sensor daemons or CDSP. The ADSP (sound) is started only by
  the sound step; it has no way to the storage either.
- The charger driver is loaded report-only (`allow_control=0`): it writes no
  charger register, so charging stays as the boot loader set it.
- **The PMIC watchdog is not used, and is now refused.** It could restart a
  phone that hangs asleep, but it stays armed through that restart and the
  phone's own system never disarms it, so the phone then restarts every minute
  (test unit, 2026-12-24, #232). On a daily-use phone that's worse than a hang.

### Before the session

1. Rehearsal on the test unit passed (below).
2. Battery 40 % or more, cable in this PC, the phone unlocked once.
3. Both phones may be connected. The script calls adb and fastboot only with
   the serial of `DOHA_SERIAL`, refuses any other serial, checks that the
   phone in fastboot gives the same one, and opens only a USB port that calls
   itself `doha-himax6`.
4. Fingerprint sensor type: the image can't tell. It's only in the phone's
   `hw` partition, and the sensor's own bus belongs to TrustZone
   (`docs/clean-room/fingerprint-mainline.md`, "Variant ident"). Read it from
   the phone's own system instead, with adb and no image:
   `adb -s <serial> shell getprop ro.vendor.hw.fps_id` (`fpc` or `egis`). Not
   tried on its own ROM; it may be empty.

### Commands

```
C=~/doha_android/mainline/android/himax-check.sh
bash $C --inspect ~/doha/mainline/himax-6a.img       # must end in "image OK"
# rehearsal, test unit (TEST_SERIAL in the script)
DOHA_SERIAL=<test unit> bash $C --rehearse --session --run himax-6a-rehearsal ~/doha/mainline/himax-6a.img
# the run, borrowed phone (HIMAX_SERIAL in the script), after the owner's go
DOHA_SERIAL=<borrowed phone> bash $C --i-have-the-owners-ok --session --run himax-6a-run1 ~/doha/mainline/himax-6a.img
```

It asks its questions on the terminal: Enter = start this step, `s` = skip it,
`q` = stop and send the phone home. No answer for 5 minutes also stops it.
Results: `check.txt`, `facts.txt`, `log-once.txt` in the run's log folder. The
raw log holds the phone's serial (kernel command line): keep it on this PC.

### Steps

| Min | Step | What the owner does and sees | PASS | FAIL |
|---|---|---|---|---|
| 0-2 | start | `y` to restart into fastboot (only if the phone runs its own system), type `boot`; then TEST IMAGE RUNNING in large letters | `link`, `variant` (DS panel), `screen` yes | no link in 150 s: the phone restarts by itself 4 minutes after the boot |
| 2-3 | `facts` | nothing | values in `facts.txt`; `no_storage` PASS | a storage device is visible: the script stops |
| 3-4 | `bright` | watches 5, 25, 60, 100, 5 %, 3 s each | all writes accepted, owner saw the steps | no change seen, or flicker |
| 4-5 | `blank` | the screen goes off and on 3 times | clean picture each time | stays dark or garbled |
| 5-6 | `touch` | puts 1 to 5 fingers down, moves them, lifts them; a coloured block follows each finger | 5 at once, all inside the panel, each with its own slot and id | fewer than 5, or positions outside 1080x2280 |
| 6 | `camera` | nothing | `chip ID` 0x2185 (front) and 0x08d1 (rear) | no answer, or another id (another sensor: a finding, not a fault) |
| 7-8 | `audio` | quiet room; hears 2 soft beeps of 1 s | both played, heard; amplifier shows `no errors`; the microphone hears 1 kHz | see "Sound" |
| 8-11 | `suspend` | hands off; 3 times dark for about 20 s, then it lights up; touches it once | 3 of 3 slept, woken by the RTC, screen and touch back | a round that didn't sleep, no touch, or a hang |
| 11-13 | `bye` | the phone starts its own system; unlocks it and looks around | back on adb | see below |

`facts` reads the battery id resistor (and what the charger driver makes of
the battery's id string), battery voltage, current and temperature, the boot
loader's properties (`/chosen` and command line, serials and addresses left
out), panel, touch chip id, touch firmware version and CRC, I2C and SPI
devices with their drivers, and the firmware versions the boot loader left in
shared memory.

**Sleep.** Each round: screen off, USB off, 6 s for the cable's wake lock,
RTC alarm for 10 s, s2idle the way Android enters it (`wakeup_count`), screen
on, 15 s for a touch. Before the first round the alarm has to fire once while
the phone is awake; if it doesn't, nothing sleeps. The alarm is always the
earlier of the wake time and the automatic restart, and is never left off.
`system_sleep` stays 0, so this isn't the deepest sleep that Android uses
(#232). The log stays in RAM and comes over USB after the last round.

**Sound.** One 1 kHz beep of 1 s at 3 % of full scale (-30 dBFS), played
twice: first with the amplifier's own current and voltage recorded, then with
the main microphone. The amplifier's temperature in degrees isn't available:
only its protection firmware reports that (AUDIO.md, "Is the amp temperature
readable?"), and this image doesn't load it. The log has its over-temperature,
short-circuit and boost error bits.

### If something goes wrong

- **Dark for more than a minute in the sleep step:** press Power shortly (it
  is a wake source). Nothing: hold Power 10 to 15 s, then switch the phone on
  normally. No watchdog covers a hang inside the sleep, which is why the owner
  has to be there. A driver that hangs on the way in or out restarts the phone
  after about 50 s by itself.
- **The PC script dies or the link is gone:** wait. The phone restarts 10
  minutes after its last step, and at the latest 25 minutes after the boot
  (counting sleep).
- **Phone in fastboot:** press Power on START.
- Never: any write from fastboot, a slot change, recovery, a factory reset.

### Rehearsal on the test unit

Same image, same script, `--rehearse`. The boot loader's answer picks the
Tianma panel there, and FocalTech touch.

- It can show: the image boots and reaches the PC, the storage is gone, all
  steps and the way back work, the sleep and wake path with USB off, the
  camera ids, the DSP, sound card and microphone path.
- It can't show: anything about the Himax panel or touch (their sleep, wake
  and five fingers), the other battery's id, or how the speaker and microphone
  sound: the test unit's amplifier is broken (#366).

### Checked at the desk

`himax-check.sh --inspect` passes and its selftest too (107 checks). In QEMU,
with this kernel: the init's steps, the large letters, five fingers from a fake
touchscreen, three s2idle rounds woken by an RTC alarm, both automatic
restarts (no PC, and the deadline), and loading of all modules but
`motorola-doha-camera` (it needs the phone's device tree). Not tried anywhere
yet: the USB link with a phone, everything that needs the phone's hardware,
and a kernel without the eMMC driver on the phone.

## First run on the Himax unit (2026-12-27, image `himax-237a`)

Log: `~/doha/mainline/logs/himax-237a-1227/`. Nothing was written; the phone
went back to its own OS by itself on the same slot.

- **Panel: works.** The selector chose DS from `/chosen/mmi,panel_name
  "ds_hx83112a_fhd_vid"`, and the owner saw the console text. The script's
  `panel_probe` FAIL comes from `Failed to read power mode: -61`: the
  read-back of DCS 0x0A got an invalid response (`msm_dsi_host_cmd_rx:Invalid
  response cmd`). It doesn't stop the panel; cause not looked into.
- **Touch: no events.** The controller was found (IC ID matched) and both
  firmware CRCs matched, but the interrupts (about one every 1.5 s, without a
  finger) carried only zeros. After five of those the driver reloads the
  firmware, every 8 s: `controller stopped reporting, reloading`.
- **Second run the same day** (image `himax-237c`, log `himax-237c-1227/`),
  no finger on the screen: clearing the firmware's mode words (sorting,
  gesture, USB) changed nothing, so that patch was dropped. The controller
  reads state 0x05 (active) and the right firmware version, resolution and
  channel counts, and still sends an all-zero event every 1.52 s.
- **Cause:** the driver wrote 0 to the flash reload word `0x10007f00`.
  That is downstream's function for controllers with flash. For zero flash
  controllers `himax_ic_incell_core.c` replaces it with `hx_dis_rload_0f()`,
  which writes `0x9aa9` (don't reload). The 4.14 log of this same phone reads
  that value back (`data[0]=0xA9,data[1]=0x9A`,
  `~/doha/logs/smoke-fix22-23/dmesg.txt`). Patch 0282 writes `0x9aa9`.
- **Third run: touch works** (image `himax-237d` = 0282 plus a test-only
  logging commit, kernel branch `himax-diag-237`; log `himax-237d-1227/`).
  50 touches down and 50 up in the first two minutes, x 0-1079 and y 0-2279,
  events about every 10 ms, no all-zero event, checksum error or firmware
  reload.
- **Not tried:** more than one finger, blank/unblank and suspend, brightness
  (all four are in the session image above), and Android itself. The unit is a daily-use phone, so only RAM-only images
  run on it.

## State of the code (read from kernel branch `qg-risk-302`)

Everything for the DS/Himax variant is already in tree; nothing was missing
except a fallback for the selector:

- Panel: `panel-motorola-doha-hx83112a.c` (patch 0003, generated from the
  downstream `dsi-panel-hx83112a-ds-fhd-video.dtsi`). Reset order matches the
  downstream `qcom,mdss-dsi-reset-sequence <1 10>,<0 10>,<1 30>` (high 10 ms,
  low 10 ms, high 30 ms) on tlmm 90. Upstream `panel-himax-hx83112a.c` is a
  different module (other init sequence, 1080x2160), so it can't be used.
- Touch: `himax_hx83112a.c` (0029, 892 lines), zero-flash SPI, panel follower
  on `panel@0`; the upstream `himax_hx83112b.c` is I2C only, `himax_hx852x.c`
  is another chip (`TOUCH.md`).
- Reset: unlike the Tianma panel (`qcom,tp-reset-enabled`), the DS panel dtsi
  has **no** tp-reset sequence, so the panel driver rightly leaves tlmm 87 to
  the touch driver. No DT change needed.
- Variant choice: one DTB; `motorola-doha-variant.c` (0031) switches the panel
  compatible and the two touch statuses from `/chosen/mmi,panel_name` or
  `msm_drm.dsi_display0=` (the Himax unit's 4.14 log shows
  `dsi_hx83112a_ds_vid_display`). This is variant-safe.
- Firmware blob `ds_Himax_firmware.bin` is in `mainline/firmware/extract.sh`.

Open risk: the selector's inputs were never read on a mainline boot of the DS
unit. If both are absent it keeps Tianma: black screen, wrong touch node.

## Change: patch 0220 (numbers 0220+ chosen because remote branches already
use up to 0213; the next free one may be higher by merge time, renumber then)

`doha.panel=tianma|ds` on the kernel command line overrides the boot loader's
answer (log line `doha-variant: ... from doha.panel "ds"`). Not built or booted
(edit only).

## Test plan, `fastboot boot` only (owner lends the phone, ask each time)

Nothing is flashed or wiped; the next reboot is back on its own ROM. Say to the owner
what will run before borrowing. **The image must be the initramfs-only one
(`mainline/build.sh`), never the Android product image: see "Minute-by-minute
checklist" below, which replaces the loose steps in this list for the actual
loan.** The list is kept as the reference for what to look at:

1. `fastboot boot` the image. If the screen stays dark, check via the
   initramfs/USB log (as boots 1-6) which variant line `doha-variant` printed.
2. Read-only checks (dmesg, `/proc/cmdline`, `/sys`):
   - `/proc/cmdline` has `msm_drm.dsi_display0=dsi_hx83112a_ds_vid_display:`;
     `/proc/device-tree/chosen/mmi,panel_name` exists or not (record both).
   - `dmesg | grep doha-variant`: `DS HX83112A panel and touchscreen, from ...`
     and no "unknown panel" warning. If it says unknown: boot again with
     `doha.panel=ds` added to the image's cmdline.
   - Panel: `dmesg | grep -i -E 'hx83112a|dsi|panel'` has no "Failed to
     initialize panel"; the screen shows the console; `power mode` check line
     of the panel driver reads sane.
   - Touch: `/sys/bus/spi/devices/spi2.0` bound to `himax_hx83112a` (and the
     FocalTech node `disabled`); firmware loads (`failed to load` absent),
     `no HX83112A found`, `code CRC check failed`, `config CRC check failed`
     absent; an input device named `hx83112a` in `/proc/bus/input/devices`.
   - Events: owner taps and swipes; `getevent`/`evtest` shows
     `ABS_MT_POSITION_X/Y` within 0..1079 / 0..2279.
3. Blank/unblank once (screen off/on through the test init) to see the panel
   follower reloads the firmware; zero-event reload warnings are a finding.
4. Collect the log, write results into `TOUCH.md` and `SM6125-STATUS.md`
   (Himax rows), fix in the driver or DT as a new patch, repeat on the next
   loan. Stop condition as in #237.

## Desk review, 2026-12-22 (backlog 97, no phone)

### Panel driver against the downstream DTSI

Driver: `panel-motorola-doha-hx83112a.c` (patch 0003, changed by 0043 power
order and 0121 backlight scale). Downstream:
`dsi-panel-hx83112a-ds-fhd-video.dtsi` + the `&dsi_hx83112a_ds_video`
override in `doha-panel.dtsi` (kernel tree `~/android/doha-kernel`,
`arch/arm64/boot/dts/qcom/`). The on-command was parsed with a script, not by
eye.

**Identical (byte for byte, same order, same waits):** all 13 on-commands:
`B9 83 11 2A`; `CF 00 14 00 C0`; `BD 02`; `B4 34 92`; `BD 00`; `BD 01`; the
42-byte `E4 00 77 ... 54 55 55 55 55 55 55 55` (42 = 0x2A bytes, count
matches the DSI length byte); `BD 00`; `11 00` + 40 ms; `51 00 00` (the
driver's `set_display_brightness(0)` is `51 00 00`, two bytes as
`qcom,bklt-dcs-2bytes-enabled` says); `53 2C`; `55 01`; the 22-byte `E4 2C 01
2C 00 08 00 10 08 04 04 9A 9A 9A 9A 9A BB DB FF FF FF FF EF`; `29 00` + 60 ms.
Off: `28` + 50 ms, `10` + 100 ms. Reset `<1 10>,<0 10>,<1 30>` = driver's
logical 0,1,0 with `reset-gpios = <&tlmm 90 GPIO_ACTIVE_LOW>` (patch 0014),
i.e. high 10 ms, low 10 ms, high 30 ms. Timings: 1080x2280, hfp 20, hpw 4,
hbp 14, vfp 40, vpw 5, vbp 5, 60 Hz; the driver's clock is
`htotal*vtotal*60/1000` = 156.3 MHz, the same formula the downstream DSI
driver uses (the DTSI has no explicit clock). 4 lanes, RGB888, video mode,
sync events (no `SYNC_PULSE`, not burst) = `non_burst_sync_event`,
non-continuous clock (downstream has no force-clock-lane-hs), LP commands
for on, HS for brightness and off, EOT packets on in both.

**Differences (none is a bug in the sequence; each is a candidate if the
panel stays dark or shows noise):**

1. `qcom,mdss-dsi-panel-phy-timings` `[24 1F 08 09 05 02 04 a0 ...]` and
   `t-clk-post 0x0e`, `t-clk-pre 0x33` are not set: mainline's DSI PHY
   computes its own timings from the clock. First suspect for a dark panel
   with a clean DCS init.
2. `h-sync-skew 4` has no mainline equivalent (ignored).
3. `qcom,mdss-dsi-off-not-sleep-command` (`B9 83 11 2A`, `BD 01`, `B2 00 00
   00`, `CF FF`: deep-sleep prep when the touch stays powered) is not sent;
   only matters for suspend with the touch kept alive.
4. ESD check (`esd-check-enabled`, reads `0A`=0x9D and `09`=`80 73 04`) is
   not implemented. Useful as a free read-back: those values are what a
   healthy HX83112A answers, but the driver does not read them (the
   `power mode` check of 0043 reads DCS 0x0A bit 4 and 2 only; a healthy
   panel gives 0x9D, so the log shows no warning).
5. CABC: downstream switches `55 01`/`55 03` at runtime (cabc-ui/mv
   commands); mainline sends `55 01` once at init and never changes it.
6. Backlight `bl-min-level 1`; the driver registers 0..4095 (0 = off).
7. `lp11-init`, `bllp-power-mode`: the driver relies on
   `prepare_prev_first` for LP-11 before reset; no flag for BLLP.

Not checked (needs hardware): the LCDB `lab`/`ibb` voltages
(4.6-6.0 V in `dsi_panel_pwr_supply_doha`) against what the PMI632 LCDB
driver programs (docs/mainline/LCDB.md covers the Tianma unit, same supply
node).

### Touch, DT

SPI2 CS0, reset tlmm 87, irq tlmm 88 (falling edge), 10 MHz, size 1080x2280
(patch 0030): matches the earlier review. The input device is named
"Himax HX83112A Touchscreen", so the init's `touch_log()` (matches
"Touchscreen") logs it without a change.

### checkpatch --strict on patch 0220

`perl scripts/checkpatch.pl --strict --no-tree - < 0220-*.patch`: no code
warnings or errors. Only the repo-wide trailer findings (`Co-Authored-By:`
form, no `Signed-off-by:`), the same on every patch in `mainline/patches/`.
Review of the code: a bare `doha.panel` (NULL) is handled, an invalid value
warns and falls back to the boot loader's answer, a loader answer that
disagrees with the override is logged.

## Minute-by-minute checklist (the loan)

**WARNING, read first: the bring-up timer must NOT be used on this phone.**
`androidboot.doha.timeout` and `doha_return.sh` belong to the Android
product image. They wipe the first 64 MiB of `userdata` (destroying the
f2fs superblocks) and only run when `ro.boot.slot_suffix=_b`, which the
Android test images always have (`test-boot.sh` requires
`androidboot.slot_suffix=_b`). On the Himax unit that is somebody's daily-use /data.
So for this phone:

- Use only the **initramfs-only image** (`mainline/build.sh`, init in
  `mainline/initramfs/init.c`). It "never touches block devices or
  storage" (init.c header) and returns by itself: after `HOLD_SECONDS`
  (180 s) it syncs pseudo-filesystems and does a PSCI reboot, which boots
  the **active slot**, i.e. its own ROM. That is the timer. No wipe, nothing
  mounted, no `doha_return.sh`, no `debug.doha.return`.
- Never run `test-boot.sh` (its `run ... super` flashes slot B and erases
  userdata), never `fastboot flash|erase|format|set_active|oem`, never
  `adb reboot` to anything but `bootloader`.
- Never pass `androidboot.slot_suffix`, `androidboot.doha.timeout` or
  `doha.chgon`.

### Refusal rules for the image (enforced by `himax-check.sh --inspect`)

`mainline/android/himax-check.sh --inspect IMAGE` (selftest fixtures in
`mainline/android/tests/`) refuses an image that has any of:

- a kernel command line with `androidboot.doha.timeout`,
  `androidboot.slot_suffix`, `doha.chgon`, `debug.doha.return`,
  `androidboot.force_normal_boot` or `skip_initramfs`; or with
  `msm.modeset=0` (safe, but the panel would not run); or without
  `rdinit=/init`;
- a boot header other than v2 (v3/v4 is the Android product layout), a
  size over 64 MiB, or a ramdisk without `/init` as a regular ELF;
- Android ramdisk content (`fstab*`, `*.rc`, `system/`, `vendor/`,
  `sbin/`, `first_stage_ramdisk/`, `doha_return*`, `doha_timeout*`);
- `rmtfs`, `tqftpserv`, `hexagonrpcd`, `ssc-list`, `ssc-stream`, `adbd`
  or any disk tool (`mke2fs`, `make_f2fs`, `sgdisk`, `dd`, ...) under any
  path, or any `/bin` program outside `qrtr-lookup tinymix tinyplay
  tinycap tinypcminfo`;
- a block-device or wipe string in an ELF or script: `userdata`,
  `/dev/block`, `/dev/mmcblk`, `/dev/sd`, `/dev/nvme`, `by-name`,
  `BLKDISCARD`, `/data/`, `modemst`;
- no `ds_Himax_firmware.bin` in the ramdisk;
- since 2026-12-30: `pm8916_wdt.keep_in_suspend` or a charger control
  parameter on the command line; `/dev/watchdog` or `keep_in_suspend` in an
  ELF or script (the PMIC watchdog, see the session image); modem or WLAN
  firmware or an `efs` folder; a kernel module outside the charger, camera
  sensor and CCI modules;
- a session image (`doha.himax6=`) without the eMMC driver switched off, or
  with an automatic restart outside 300-1800 s.

No older rule was loosened. One new permission: `--rehearse` lets the script
call the test unit, and only that one, for a session image. The images of
2026-12-27 and 28 still pass.

Run it on each image before the loan; it makes no phone call.

### Before the loan (at the desk)

1. Build two images with the 0220 kernel. Mainline's images are named
   once: `NAME` must be new. Kernel build as usual, then:
   ```
   FW_DSP=0 FW_MODEM=0 NAME=himax-237a mainline/build.sh all
   FW_DSP=0 FW_MODEM=0 NAME=himax-237b \
     CMDLINE_EXTRA="msm.separate_gpu_kms=1 doha.panel=ds doha.blanktest" \
     sh -c 'mainline/build.sh initramfs && mainline/build.sh bootimg'
   ```
   (`bootimg` alone fails: each NAME has its own ramdisk.) Built 2026-12-27 from
   kernel branch p1246k in its own out dir (`KOUT=~/android/doha-mainline-kernel-out-himax237`);
   both pass `himax-check.sh --inspect`. Log: `~/doha/mainline/logs/himax237/`.
   Image a was rehearsed that day on the test unit (Tianma): the selector read
   `mmi,panel_name` (so its input exists on a mainline boot), the touch driver
   bound, and it rebooted by itself after 180 s into the active slot. Image b
   was not run there: it would send the DS init commands to the wrong panel.
   `a` has no override (tests the selector's own inputs), `b` forces DS.
   `FW_DSP=0 FW_MODEM=0` leaves out the DSP and modem firmware (not needed
   for display and touch, fewer things started on a borrowed phone);
   `doha.noaudio doha.nosensors doha.nomodem doha.nogpu` may be appended to
   both to be sure the init does not start them.
2. Check each image, no phone: 
   ```
   strings -n 6 ~/doha/mainline/himax-237a.img | grep -E 'androidboot|rdinit|doha\.'
   ```
   must show `rdinit=/init` and no `androidboot.slot_suffix`, no
   `androidboot.doha.timeout`. Size well under 64 MiB. Check the
   firmware is inside: `xz -dc <ramdisk> | cpio -t | grep -i himax` lists
   `ds_Himax_firmware.bin`.
3. Tell the owner what will run: "boots a test kernel from RAM for about 4
   minutes, the phone restarts into its own ROM by itself, nothing is written".
   Ask for the OK, a USB cable
   to the host, and which way the phone is booted to fastboot: if adb on
   Its own ROM is authorised for this host, `adb reboot bootloader` is fine (sets a
   reboot reason, writes no partition); otherwise the owner powers off and
   holds Vol-down + Power. Do not ask for Developer options changes.

### On the phone (T = minutes from the first fastboot command)

| T | Command / action | Capture | Pass | Fail / abort |
|---|---|---|---|---|
| 0:00 | Start the capture before booting: `mainline/acm-capture.sh ~/doha/mainline/logs/hw/himax237a-acm.txt 240 &` | log file | script waits for `/dev/ttyACM0` | - |
| 0:00 | Phone in fastboot: `fastboot getvar securestate; fastboot getvar current-slot` (both read-only; this loader has no `unlocked`) | record the answers | `securestate: flashing_unlocked`; note the slot (A or B), it must be the same after the test | locked: stop, return the phone, nothing was run |
| 0:30 | `fastboot boot ~/doha/mainline/himax-237a.img` | the fastboot output | `Booting OKAY` | `FAILED`: `fastboot reboot` (back on its own ROM), report. Do not retry with other options |
| 0:35-0:45 | watch the phone and the ACM log | first dmesg | ACM port appears, log starts with kernel boot, init prints `report in 20` | no ACM and a black screen after 60 s: not a failure of the plan, read pstore later |
| ~0:45 | ACM log: `grep doha-variant` | the line | `doha-variant: DS HX83112A panel and touchscreen, from /chosen/mmi,panel_name "..."` (or `msm_drm.dsi_display0`) | `unknown panel ... keeping the DT default Tianma`: **variant selector failed**. Do not wait: abort run a (below), then run b |
| ~0:45 | ACM log: `grep -E 'hx83112a\|panel\|dsi\|drm'` | lines | no `Failed to initialize panel`, no `Panel not on after init`; msm-kmsdrmfb takes over from simplefb; screen shows the init console | any of those: panel finding, keep the log; the touch checks still run |
| ~1:00 | init report (+20 s) in the ACM log: `chosen mmi,panel_name:` and `/proc/cmdline` lines | record both | note whether `msm_drm.dsi_display0=dsi_hx83112a_ds_vid_display:` and `mmi,panel_name` exist (the open risk of this ticket) | - |
| ~1:00 | `grep -E 'spi2|himax|hx83112a|firmware|CRC|IC ID|no HX83112A'` | lines | `IC ID` and `firmware` lines, no `failed to load`, `no HX83112A found`, `code CRC check failed`, `config CRC check failed`, `firmware download failed` | any of those: touch finding; keep log, continue to the screen part |
| ~1:00 | init report `input:` lines | device list | `Himax HX83112A Touchscreen` present; the FocalTech node is not bound | missing: touch not bound |
| 1:00-2:00 | **Ask the owner to tap, hold and swipe on the glass for about 10 s.** The init logs `doha6: touch down/up x=.. y=..` itself (100 lines max); no root or getevent is needed (no adb on this image) | ACM log | x within 0..1079, y within 0..2279, down/up pairs; swipe moves x/y | `doha6: touch: no touchscreen input device`, or no lines while tapping: touch fail |
| ~1:00-1:30 | for image b only, `doha.blanktest` blanks and unblanks 3 times | `blank`/`lcdb` lines, then touch reload lines | panel returns each time; touch reloads firmware (`controller stopped reporting, reloading` is a finding, one reload per unblank is fine) | panel stays black after unblank |
| 3:00 | init reaches `HOLD_SECONDS` (180 s after its start, about 3:15 on the clock), prints `rebooting`, PSCI reset | last ACM lines | phone restarts, shows its own ROM's boot, lock screen, ACM capture ends | no restart 60 s after the last log line: abort path below |
| 4:00-5:30 | its own ROM is booting; owner unlocks it | - | its own ROM boots normally, **no "encryption unsuccessful", no factory reset prompt**, apps and data present | any data or boot problem: stop, tell the owner at once (should be impossible, nothing mounted) |
| after | read pstore from its own ROM if the ACM log was short: `adb shell cat /sys/fs/pstore/console-ramoops-0 > ...` (read-only, never `rm`) | full console | same lines as above | - |
| after | `fastboot`/`adb` not needed any more; return the phone | `fastboot getvar current-slot` is not available from its own ROM: skip, the slot was never touched | - | - |

If image a's selector failed (black screen, or `keeping the DT default
Tianma`), repeat the table with `himax-237b` (forces `ds`). Do this only
while the owner still lends the phone, each boot is about 4 minutes. The
log line to expect: `doha-variant: DS HX83112A panel and touchscreen, from
doha.panel "ds"`.

### Abort paths (none writes anything)

- Any time the phone is in fastboot: `fastboot reboot` (boots the active
  slot, its own ROM).
- Kernel running, no screen, no ACM: wait for `HOLD_SECONDS` once; if
  nothing after 4 minutes, the owner holds Power about 10-15 s (hard power
  off), then powers on normally: its own ROM.
- Phone stuck in fastboot after `Booting OKAY` (the Motorola loader resets
  to fastboot when it dislikes the image, boots 1-5): `fastboot reboot`.
- Never as an abort: `fastboot erase`, `fastboot set_active`, `adb root`
  tricks, factory reset, recovery.

### What could write to the phone (audit)

(For the session image see "Why it can't write to the phone" at the top.)
Nothing in this plan. Reviewed: `fastboot boot` (RAM only), `fastboot
getvar` (read-only), `adb reboot bootloader` (Android's init writes the boot loader command to `misc`, as with any such reboot), the init
(no block device opened, no mount, writes only to /dev/kmsg, configfs,
`ttyGS0`, its own initramfs; with `FW_MODEM=0` no remoteproc is started).
Residual, not controllable from here: the Motorola boot loader's own
bookkeeping on a `fastboot boot`, and the kernel probing eMMC read-only
(it is in HS200 mode, no mount). The only things in the tree that wipe
userdata are `doha_return.sh` and `doha_timeout.sh`: they are in the Android
product image only and refuse unless the slot suffix is `_b`; this plan
never uses that image.
