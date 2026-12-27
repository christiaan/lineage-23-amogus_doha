# doha-mainline

Work in progress: a **mainline Linux kernel** with **Android 17 (LineageOS 24.0)
and open HALs** on the Motorola Moto G8 Plus (codename `doha`, SM6125 /
"trinket", XT2019-1/-2).

This is a snapshot of the `mainline/` and `docs/mainline/` folders of
the development repo. The development repo and its issue tracker are not
public, so ticket numbers like `#225` in the docs refer to issues you can't
open; the docs themselves carry what was found. Serial numbers in the docs
are replaced by `<test-unit>` (XT2019-1, Tianma FT8719 panel with FocalTech
touch, FPC fingerprint) and `<himax-unit>` (Dongshan HX83112A panel with Himax
touch). In the scripts the same two are `TESTUNIT01` and `HIMAXUNIT1`, because
most scripts refuse any other serial: put your own test phone's serial there
(start with `DOHA_TEST_SERIAL` in `mainline/android/lib/doha-test.sh`). The
SIMs and their networks are placeholders too (`DataSIM`, `othersim`,
`20499`, ...).

## Where things stand (2026-12-27)

The newest image that ran on a phone is our p1247-install. It is installed on
slot B of the Tianma/FocalTech unit, without the bring-up timer of the test
images, next to LineageOS 24.0 on slot A, and is in normal use since today.
This copy is the code that image was built from, with three exceptions:

- the camera sensor drivers are missing (see the cameras below);
- names, serials and network codes are placeholders;
- the image's kernel also has two unfinished drivers that aren't here, for the
  fingerprint sensor's power and interrupt and for the SAR sensor. Nothing uses
  them yet.

We didn't build an image from this copy itself.

Reached on that unit (the image name says where it was seen):

- **Kernel:** Linux 7.4 with 265 patches (262 of them in this copy, in
  `mainline/patches/`; 0158, 0196 and 0204 are private, see the cameras
  below): interconnect, DSI panels, SPI touch (FocalTech and Himax), PMI632
  charger, remoteprocs (ADSP, CDSP, modem), Wi-Fi fixes, CPU idle and deep
  sleep, microphones, call audio (the q6voice series by its upstream
  authors), and more.
- **Installed for good:** boot, system and vendor on slot B with their own
  userdata, 5 of 5 reboots clean, and the way back to LineageOS on slot A
  tested (p1237-install, `SLOT-SWITCH-252.md`). Newer images go over it with
  the data kept.
- **Android** boots to the home screen with SELinux enforcing: SurfaceFlinger
  on drm_hwcomposer, Mesa freedreno on the Adreno 610, touch and keys,
  Bluetooth audio, Wi-Fi, speaker, microphones, USB adb.
- **A night on battery: 1.1 %/h** (p1245-install, 2026-12-27): 10 h 35 min
  unplugged with Wi-Fi on and mobile data on for most of it, deep sleep on, asleep
  97.8 % of the time, no restart. One night, one unit.
- **Calls:** outgoing calls over VoLTE, with both sides heard on the earpiece
  and the call on LTE throughout; incoming calls ring and can be answered, but
  so far only seen over 2G (p1235-install). The modem's own IMS client does
  the work (`VOLTE-PLAN.md`). It only works with a SIM the modem firmware has
  a carrier profile for (one of our two). The screen goes off at the ear.
- **SMS** both ways and **mobile data** (p1235-install).
- **Sensors** over the ADSP: rotation (p1232) and proximity (p1235-install)
  work with SELinux enforcing.
- **Front camera** (Aperture, images p1221o to p1221z): preview at 30 fps,
  photos at 2872x2160, 720p and 1080p video at 30 fps.
- **Rear main camera** (Samsung S5KGM1, 12 MP), on by default in our images
  since p1243: photos, and 1080p video at 19 to 20 fps, because the software
  ISP on the CPU is the limit (p1245-install). Fixed focus. The flashlight
  tile works (p253k).
  Colours of both cameras aren't calibrated (`CAMERA.md`).
  **This copy can't build the two sensor drivers.** Their register settings
  are the vendor's tuning and aren't published (patches 0158 for the front,
  0196 and 0204 for the rear camera). So this copy sets
  `persist.vendor.doha.camera=0` and leaves `s5k2x5.ko` and `s5kgm1.ko` out
  of the config, the module list and the build check. Patch 0205 is here
  without its change to the private header; 0205 and 0206 (the 1080p60
  sensor mode) are of no use without it. The scripts in `mainline/camera/`
  need those drivers too.
- **Video:** H.264 encoding and H.264, VP9 and HEVC decoding through Venus
  (p1221u, p1230, p1231a, `VIDEO.md`). The HEVC picture itself wasn't compared
  on Android.
- **GNSS:** first fix 39 s after the start, at a window (combo-1214d). Not
  tested outdoors with SELinux enforcing.
- **Speaker protection:** the amplifier's protection firmware is in the sound
  path and runs without errors while a sound plays, also after sleep
  (p1246-install). Only tried with very soft tones.
- **HX83112A (Himax) panel and touch** work on the `<himax-unit>` in the
  kernel-only test boot from RAM (2026-12-27, `HIMAX-TEST-PLAN.md`): 50 touches
  over the whole screen, one finger. Not tried there: several fingers, screen
  off and on, sleep, brightness, and Android.
- **Hotspot** comes up on 2.4 and 5 GHz (p1245-install); no client has joined
  it yet.
- Notification LED (p74a), Bluetooth through suspend (p331g), recovery from a
  crash of the audio DSP (40 forced crashes on p1221j).

In the tree, but not or only partly tested on a phone (the docs say which):
incoming VoLTE calls, the headphone jack (built in, no headset plugged in
yet), charging at 1.5 A from a wall charger (off by default; only the detection
of one charger was tried), adaptive brightness (available, not tried), the
vibration motor (it runs, heard by the microphone, but no person has felt it
yet), NFC (the chip answers; we have no result for reading a tag), the
charging picture with the phone switched off, SIM swaps while running,
microSD, and "Wake screen for notifications", which is on by default now.

**Know before you use it:**

- **Installing on slot B can hard-brick the phone if slot B's firmware is
  missing, broken or incompatible.** The active slot also selects the
  bootloader and the rest of the boot firmware (`xbl`, `tz`, `rpm`, `abl`,
  `hyp`, ...), not only Android. If the early bootloader in slot B doesn't
  start, there is no fastboot either, and we know of no reliable way to
  recover this phone from that (EDL mode needs files we don't have). It hasn't
  happened to us, but our phone had identical firmware in both slots; yours
  may not. **Never run `fastboot set_active b` by hand**: it skips the checks
  in `mainline/android/install-slotb.sh`. Those compare the firmware hashes
  you give it for both slots, so make that list from your own phone. If
  fastboot ever prints "There is risk of bricking HW", stop and don't repeat
  the command. For now we advise against installing on slot B on any phone but
  ours. The kernel-only boot (section 4 of "How you can help") doesn't switch
  slots or flash anything. Details: `SLOT-SWITCH-252.md`.
- **You can't call emergency services (112, 911) with this. Never rely on it
  as your only phone.** A guard in the radio service refuses emergency numbers
  and every number of up to 6 digits, on purpose, so that a test can't reach
  the emergency services by accident. The code behind it that dials an
  emergency call never ran on a phone (`MODEM.md`, "Emergency calls"). With
  the guard off it would really call them: never test that. The guard only
  covers calls made through the radio service, not SIM toolkit calls, eCall or
  other programs that talk to the modem.
- **Don't test calls with an older snapshot** (p1219c,
  `qcom-open-daemons` `78eb00b` or older): it has no such guard, so dialling
  112 or 911 there can really reach the emergency services. Leave the guard
  on (`allow-real-emergency-calls` in `crates/qmi` switches it off).
- **You will lose data.** A test run and the installation on slot B erase
  userdata, and so does going back to the ROM on slot A. Both systems use the
  same userdata partition and can't read each other's. There is no recovery,
  no update mechanism and no backup. Once slot B is marked as booted
  successfully, the phone no longer falls back to slot A by itself when mainline
  doesn't boot; you need fastboot and a PC.
- **It charges the battery by itself now, with our own driver**, on by default
  (`CONFIG_CHARGER_QCOM_PMI632_CONTROL_DEFAULT=y`): up to 4.2 V (about 87 %
  of a full battery) at 500 mA, with limits for temperature, voltage and
  current in the driver. Seen charging and stopping at 4.2 V (p1234), but no
  complete charge from low to full was watched yet, and only on one unit. A
  mistake in a charger driver can damage a battery or worse: don't leave it
  charging unattended, and leave `wall_charge` (1.5 A) off.
  `qcom_pmi632_charger.allow_control=0` on the kernel command line turns
  charging off (`PMI632-CHARGER.md`). The battery level is a software estimate.
- **Be careful with the loudspeaker.** Its protection firmware runs now, but
  we only checked that with very soft tones on one unit, not at normal or high
  volume. Without a valid calibration for the amplifier the sound plays with
  no protection, only a cap on the gain. Don't raise the gains: that can
  destroy the speaker (`AUDIO.md`).
- **Mobile data can cost money.** It is off after a wipe and then simply
  follows the switch in Settings, for any SIM you put in, with roaming on once
  the switch is on. `setprop persist.vendor.radio.open.data 0` as root blocks
  it (`ANDROID-USERSPACE.md`, section 26). The scripts' check on the SIM only
  knows our placeholder name `DataSIM`.
- **VoLTE needs your own network codes.** The radio service opens the IMS
  connection only on networks listed in `persist.vendor.radio.open.ims_plmn`,
  and `device.mk` has the placeholder `20499` there in this copy.
- **It can hang.** Two reboots of p1236 hung for good (fixed since,
  `WATCHDOG.md`), and the cause of a later hang isn't known. A hang in deep
  sleep wasn't seen, but nothing would catch it: the two safety nets for that
  are off by default (`SLEEP.md`). A long press on power restarts the phone.
- Builds made with `ADB_KEY` (test builds) have a debug hook: `setprop
  debug.doha.return 1` from any adb shell **erases userdata** and reboots to
  the other slot. Their bring-up timer does the same by itself when the kernel
  command line has `androidboot.doha.timeout=<seconds>` and that time is up.
  They also don't shut down at 0 % battery. Builds without `ADB_KEY` have none
  of this.
- Android reports a locked bootloader and a verified boot, also when that
  isn't so, as LineageOS does (`ANDROID-USERSPACE.md`, section 28). Keys and
  storage encryption are done in software, without TrustZone.
- The kernel command line has `ssbd=force-off`: the big cores run without
  Spectre v4 protection (the 4.14 kernel had none either).
- Most hum measurements in `AUDIO.md` (runs 8-25) were made while the
  microphones had no bias voltage; read the correction at the top of that
  doc first.

Open (rough order of the work):

- One watched charge from about 40 % to full, faster charging, a real battery
  gauge driver
- Incoming VoLTE, VoLTE on SIMs without a carrier profile, emergency calls
- What a user still misses compared with the regular LineageOS build:
  `LINEAGE-PARITY.md` lists it row by row
- Speaker protection at normal volume, headphone jack with a real headset,
  haptics, NFC
- Rear camera: autofocus, colours, more than 20 fps; the other rear cameras
  (desk study in `REAR-CAMERAS.md`)
- Vulkan, second SIM, Bluetooth headset calls
- Fingerprint and hardware KeyMint (needs the TrustZone path)
- **Android on a unit with the HX83112A (Himax) panel: never tested**, because
  our only Himax phone is a borrowed daily-use phone
- Packaging and updates (plan in `PACKAGING.md`)

The newest phone results are in the list above; some docs still say "not run
yet" about the same work.

Start with:

- `docs/mainline/ANDROID-USERSPACE.md`: the Android side, milestone by
  milestone (section 9 has the milestone table, sections 12 onward the
  results)
- `docs/mainline/README.md`: an index of all docs with a line on each
- `docs/mainline/LINEAGE-PARITY.md`: what differs for a user from the regular
  LineageOS build
- `docs/mainline/SM6125-STATUS.md`: kernel subsystem status
- `docs/mainline/FIRST-BOOT.md`: how the kernel and boot image are built
- `docs/clean-room/`: interface documents for the closed Qualcomm/Motorola
  daemons (radio, GNSS, sensors, netmgrd, fingerprint, ...), written so
  open replacements can be built without reading the binaries. Read its
  README for the clean-room rules before you write code from it.
- one doc per subsystem: `TOUCH.md`, `PANEL-SELECT.md`, `AUDIO.md`,
  `MODEM.md`, `WIFI.md`, `SENSORS.md`, `PMI632-CHARGER.md`, ...

## How you can help

### 1. Tell us which variant you have

doha shipped with different panels, touch controllers and fingerprint
sensors. On your phone's current ROM, with adb:

```
adb shell getprop ro.boot.hardware.sku
adb shell getprop ro.boot.radio
adb shell cat /proc/cmdline | tr ' ' '\n' | grep -i -E 'panel|mdss'
adb shell getevent -p | grep -A1 -i name
adb shell ls /dev | grep -i -E 'fpc|goodix|fingerprint'
```

Or from fastboot: `fastboot getvar all 2>&1 | grep -i -E 'sku|hw|carrier'`.

A Himax (HX83112A, "dsi_hx83112a_ds_video") unit is the most valuable,
because that path has never run on Android.

### 2. Review and research

Useful without touching the phone:

- read the patches in `mainline/patches/` against upstream Linux and point
  out bugs or upstream work we missed
- the open items above: find existing upstream or postmarketOS work for
  SM6125/SM6115 (PMI632 QG gauge, WCD937x headset jack, DW9767 focus motor)

### 3. Test on the phone

There are no prebuilt test images, and there won't be while the images
carry Qualcomm/Motorola firmware: that firmware isn't ours to share. Phone
tests have to wait until the image loads the firmware from the phone's own
partitions (as stock Android does), or until you build it yourself with
`mainline/firmware/extract.sh` on your own phone. For reference, there are two
ways to run the full image, and both **erase userdata**:

- a test run (`mainline/android/test-boot.sh run`) flashes the B slot's system
  and vendor, then `fastboot boot`s the mainline kernel; the active slot stays
  A, so a plain reboot returns to your installed ROM (whose data is gone);
- the installation (`mainline/android/install-slotb.sh`) also flashes
  `boot_b` and makes slot B active. **This can hard-brick the phone** if slot
  B's firmware isn't good; we advise against it for now. See "Know before you
  use it" above and `SLOT-SWITCH-252.md`.

Only do this on a phone whose data you don't need. The build makes enforcing
images by default and then insists on a bring-up timer (`SELINUX`,
`SELINUX_NO_RETURN` in `mainline/android/build.sh`).

### 4. Testing with your own firmware (kernel-only boot)

The full Android image is heavy to build (a LineageOS 24.0 tree, ~100 GB
of memory plus swap). The light route is the **kernel-only test boot**:
a mainline kernel with a small initramfs that probes the hardware and
writes a report to the kernel log. You start it with `fastboot boot`: it
runs from RAM, writes nothing to the phone, and the next reboot is back on
your installed ROM. This is how our first boots were tested
(`docs/mainline/FIRST-BOOT.md`, `BOOT2.md` ... `BOOT6.md`), and it's
enough to check e.g. the Himax panel and touch.

**Your firmware stays with you.** The partitions and everything extracted
from them, and any boot image built with them, contain Qualcomm/Motorola
firmware (and your phone's own data): never share, upload or attach them,
not in an issue either. Send logs only.

1. **Copy three partitions off the phone.** Boot LineageOS recovery, turn
   on ADB there (Advanced > Enable ADB), and check the active slot
   (`adb shell getprop ro.boot.slot_suffix`, e.g. `_a`). Then, for that
   slot:

   ```
   adb exec-out "dd if=/dev/block/by-name/modem_a bs=1M 2>/dev/null" > modem_a.img
   adb exec-out "dd if=/dev/block/by-name/bluetooth_a bs=1M 2>/dev/null" > bluetooth_a.img
   adb exec-out "dd if=/dev/block/by-name/vendor_a bs=1M 2>/dev/null" > vendor_a.img
   ```

   This only reads. If `/dev/block/by-name` is missing, look under
   `ls /dev/block/platform/*/by-name/`. Compare `sha256sum` on the phone
   and on the PC to be sure the copy is complete.

2. **Extract the firmware** (`docs/mainline/FIRMWARE.md`):

   ```
   mainline/firmware/extract.sh --out ~/fw-stage \
       --vendor vendor_a.img --modem modem_a.img --bt bluetooth_a.img
   ```

3. **Build the kernel and boot image** (`docs/mainline/FIRST-BOOT.md`,
   "Build from scratch"): clone torvalds/linux, check out `v7.4`
   (`87b69755cfd3`, the series is against it), `git am
   mainline/patches/*.patch`, then

   ```
   KSRC=~/linux FW_STAGE=~/fw-stage FW_EFS=0 FW_SENSORS=0 \
       mainline/build.sh all
   ```

   `FW_STAGE` reuses step 2's output; `FW_EFS=0 FW_SENSORS=0` leave out
   the per-phone files (IMEI copies, sensor calibration) that would
   otherwise be read from the partition images. `build.sh` expects our
   AOSP tree for clang and `mkbootimg` (`~/android/doha-24.0`): point it at
   your own LLVM/clang and an `mkbootimg.py`, and adjust paths; patches
   for that are welcome.

4. **Boot it** from fastboot (power + volume down):
   `fastboot boot ~/doha/mainline/boot-mainline-7.img` (`OUTDIR` changes
   that folder). Don't use `fastboot
   flash`. The init runs its checks and reboots after a while; a long
   press on power also brings you back.

5. **Collect the report.** Back on your ROM, the kernel log of the
   mainline boot is in ramoops: with root adb (LineageOS: Developer
   options > Rooted debugging, then `adb root`),
   `adb pull /sys/fs/pstore/` right after the first boot back, before
   another reboot clears it. Attach those files to an issue, plus which
   variant you have and what you saw on the screen.

### Using an AI assistant (Gemini etc.)

The docs are plain markdown and were written to be self-contained: upload
`docs/mainline/ANDROID-USERSPACE.md` plus the subsystem doc for the area you
look at, and the relevant patches. Statements marked **guess** were not
verified; everything else was checked on hardware or in source. Please say
in a report what was tested on the phone and what came from the assistant.

## Reporting back

Open an issue in this repo with: your variant (step 1), what you did, and the
logs as attachments (`dmesg`, `adb logcat -b all -d`, `/sys/fs/pstore/*`
after a failed boot).

## Layout

- `mainline/patches/`: kernel patches, applied on top of Linux (see
  `mainline/build.sh`)
- `mainline/config-*.fragment`, `cmdline-doha.txt`: kernel config and
  command line
- `mainline/initramfs/`: the small initramfs used for kernel-only test boots
- `mainline/firmware/`: scripts that extract the firmware from your own
  phone's partitions (no firmware is in this repo)
- `mainline/android/`: the Android product (`device/`), patches to AOSP
  projects, Mesa build, the modem and sensor services, and the test scripts
- `mainline/userspace/pins.txt`: pinned userspace sources;
  `qcom-open-daemons` (clean-room radio, GNSS, sensors and other
  services) is at github.com/christiaan/qcom-open-daemons, pinned commit
  `0ddbb85e2729841581f5952d97d26a1f8e9e7207` on its `main` branch
- `mainline/tests/run-host-tests.sh`: runs the host selftests of the scripts,
  without a phone. Known failures: the coverage check for `volte-probe.sh` and
  `deepsleep-check.sh` (the runner doesn't list them; they pass on their own)
  and, only in this copy, `smoke-test-serial-selftest`, which tests a script
  that isn't in this repository

Build scripts assume our build host's layout (`~/android/...`, containers);
expect to adapt paths.

## License

- Kernel patches (`mainline/patches/`), kernel config fragments and the
  initramfs (`mainline/initramfs/`): GPL-2.0, like the Linux kernel
  (`LICENSES/GPL-2.0.txt`). Individual patches keep the license stated in
  the files they touch.
- The Android product, AOSP patches, services and scripts under
  `mainline/android/`, `mainline/firmware/` and `mainline/userspace/`, and
  the other scripts: Apache-2.0, like AOSP (`LICENSES/Apache-2.0.txt`).
  Patches to AOSP or other projects keep that project's license.
- Documentation (`docs/`, this README): CC-BY-4.0
  (`LICENSES/CC-BY-4.0.txt`).

No firmware is included; it stays under its owners' terms and is extracted
from your own phone.
