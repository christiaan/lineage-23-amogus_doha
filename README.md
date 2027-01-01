# Android 17 on a mainline Linux kernel for the Moto G8 Plus (alpha)

An experimental version of our LineageOS 24.0 ROM for the **Motorola Moto G8
Plus** (`doha`, XT2019-1/-2, Snapdragon 665). It looks and works like normal
LineageOS, but underneath almost everything that came from Motorola and Qualcomm
is replaced:

- **the kernel is mainline Linux 7.4** with 291 patches for this phone, instead of
  Motorola's 4.14 kernel;
- **the drivers and services in Android are open source**: graphics (Mesa),
  cameras (libcamera), phone calls, GPS, fingerprint, sensors and more.

**Looking for a ROM for daily use? Take the regular one**, on the branch
[`lineage-24.0`](https://github.com/christiaan/lineage-23-amogus_doha/tree/lineage-24.0)
and the [releases page](https://github.com/christiaan/lineage-23-amogus_doha/releases).
Nearly everything works there, and it gets updates. This branch is for people who
want to test, help, or read how it is done.

- [Read this first](#read-this-first)
- [Download](#download)
- [What works and what doesn't](#what-works-and-what-doesnt)
- [Installing](#installing)
- [More to know before you use it](#more-to-know-before-you-use-it)
- [What is in an image that isn't ours](#what-is-in-an-image-that-isnt-ours)
- [The source](#the-source)
- [Building it yourself](#building-it-yourself)
- [Helping and reporting](#helping-and-reporting)
- [Licences](#licences)

## Read this first

1. **You can't call 112, 911 or any other emergency number.** Our phone service
   refuses them on purpose, because emergency calls were never tested. It refuses
   every other number of up to 6 digits too, such as a short voicemail number.
   **Never use this as your only phone.**
2. **Installing erases everything on the phone**, and so does going back to the
   regular ROM.
3. **It can leave you with a phone that doesn't start at all, for good.** The
   installation switches the phone to its second set of system partitions ("slot B"),
   and that set includes the phone's own startup software. If that is missing,
   damaged or a wrong version, there may be no screen and no fastboot, and we know of
   no reliable way to repair that. The installer checks for this and refuses when in
   doubt. It hasn't gone wrong so far, but that is one phone. Don't install it on
   a phone you can't afford to lose.
4. **Your data isn't encrypted.** Whoever finds the phone can read everything on
   it, also when you set a PIN. The regular ROM has the same problem.
5. **Android was tested on one single phone**: an XT2019-1 sold in Europe, with the
   Tianma screen, FocalTech touch and FPC fingerprint sensor, and Motorola's last
   firmware (ending in 4-1-7). On a second phone, with the Himax screen, we tested
   only the kernel, from memory: screen, touch, sleep and vibration worked, but sound
   didn't in that test. Android itself has never run on a Himax phone. The dual-SIM
   XT2019-2 was never tried. The installer doesn't refuse these other variants, so
   you would be the first.

## Download

**[Alpha 2 (image p1265)](https://github.com/christiaan/lineage-23-amogus_doha/releases/tag/mainline-alpha.2)**,
2027-01-01, a pre-release: `doha-mainline-alpha.2-p1265.zip`, sha256
`5a03f66062d547ba56440e7c217160c35e0b7416edb8a092da26bca609d6790f`. It is the first
public one. Read [Read this first](#read-this-first) before you download it.

Mainline packages have `mainline` in their name and are always marked as pre-release.

The Updater app of the regular ROM doesn't look at this branch or at pre-releases, so
a phone with the regular ROM is never offered this version.

## What works and what doesn't

State of 2027-01-01, second alpha, image p1265-alpha; the source here is what it was
built from. "Works" means that we saw it work on our test phone, with this image or an
earlier one. The newest images (p1263-alpha to p1265-alpha) ran without a SIM card.

| | State |
|---|---|
| Screen, touch, buttons | Works. The processor now speeds up at a touch, as in the regular ROM. **Scrolling is better but still not completely smooth**: with image p1264, about 27 % of the frames on the home screen and app list were late, against 45 to 47 % before (our own measurement, on one phone). With several apps fully busy in the background, an app that was just closed can take some seconds to start again |
| Calls | Works in both directions with good sound, over 4G (VoLTE), tested with two SIM cards (incoming over 4G with one of them). VoLTE is only switched on for the networks of those SIMs. With another provider calls need 2G or 3G; we have only seen incoming calls work that way. **Not:** emergency numbers and numbers of up to 6 digits, Wi-Fi calling, video calls |
| Text messages, mobile data | Works |
| Second SIM | Doesn't work |
| Wi-Fi | Works, 2.4 and 5 GHz |
| Bluetooth | Turns on and finds other devices, also after sleep. Music over Bluetooth is built in, but we have no test of it on record. Calls over a headset: not finished |
| Hotspot | Starts, but nothing ever connected to it in our tests |
| Front camera | Photos of 6 megapixels and 1080p video (about 27 frames per second) |
| Rear camera | The main camera works: photos of 12 megapixels with autofocus. **The preview is slow, mostly indoors**, and 1080p video has only 18 to 19 frames per second. **Not:** ultra-wide and the other rear cameras, 4K video |
| Flashlight | Works |
| Fingerprint | Unlocking works with the FPC sensor. The PIN is needed after a restart. Banking apps don't accept the fingerprint. Phones with the Egis sensor: doesn't work |
| Speaker, microphones | Work. The protection that keeps the speaker from overloading was only tested with soft sounds, so be careful with high volume |
| Headphone jack | Written, never tested |
| Vibration | The driver works in a small test image on another phone, never felt through Android (the motor of our test phone is broken) |
| Charging | Slow (500 mA), and it stops at about 87 % of a full battery. The battery percentage can be wrong by a lot with a worn battery |
| Battery life | One night of 10.5 hours with Wi-Fi and mostly mobile data on took 1.1 % per hour (image p1245). The day wasn't measured |
| GPS | Works near a window (first position after 39 s, an earlier image). Not tested outdoors with the present security settings |
| Rotation, proximity and light sensor | Work. No step counter |
| NFC | Doesn't work |
| USB, microSD | adb and file transfer to a PC work (an earlier image). USB sticks, keyboards and microSD cards: never tested |
| Google apps | Can be added (MindTheGapps); Play Store opens. Nobody has signed in with an account yet. Every update removes them |
| Netflix and other protected video | Limited or refused (no Widevine) |
| 32-bit apps | Can't be installed |
| Updates from the phone itself | None: an update is a package you install from a PC. The Updater app is there, but finds nothing |
| Stability | It can hang or restart by itself. Some causes are found and fixed; there may be others |

[`LINEAGE-PARITY.md`](docs/mainline/LINEAGE-PARITY.md) compares it with the regular
ROM in detail.

## Installing

Read [Read this first](#read-this-first) before you start. If something in these steps
looks different on your phone: stop and ask.

**You need**

- a Moto G8 Plus (XT2019) with an unlocked bootloader;
- our regular **LineageOS 24.0** on it, which has started at least once. It is your way
  back;
- Motorola's last firmware, version **QPIS30.28-Q3-28-26-4-1-7**, in both slots;
- LineageOS 24.0 in both slots. If you installed it only once, sideload it again and
  start it;
- 80 % battery, a good USB cable, and a PC with `adb` and `fastboot`;
- a copy of everything on the phone that you want to keep, somewhere else.

The package checks the model, the firmware in both slots, the battery and whether the
phone is empty before it writes anything. If it refuses, it says why. **Don't
work around a refusal**, and never switch to slot B by hand with `fastboot
set_active b`: that skips all the checks.

### Steps

1. Compare the sha256 of the package with the one on the download page.
2. Start LineageOS's recovery: hold Power and Volume down until the bootloader appears,
   then choose "Recovery mode" with the volume keys.
3. Choose "Factory reset", then "Format data/factory reset". **This erases
   everything.** Don't start Android after it.
4. Go back to the main menu. Choose "Apply update", then "Apply from ADB".
5. On the PC: `adb sideload <the package>`. This takes a few minutes. Follow the
   phone's screen, not the percentage on the PC. (Don't use `adb reboot
   sideload-auto-reboot` here: the package refuses it.)
6. Wait for "Done" on the phone.
7. Want Google apps? Do the next part first. Otherwise choose "Reboot system now".

The screen can stay black for about 20 seconds, and the first start takes about 3
minutes. After that a start takes about 45 seconds. Not started after 10 minutes? Then
go [back to the regular LineageOS](#if-something-goes-wrong).

Data roaming is on by default. If that can cost you money, turn it off before you put in
a SIM.

### Google apps

Optional, and only right after an install or update, before Android starts.

1. Download MindTheGapps for Android 17, arm64, from
   [its releases page](https://github.com/MindTheGapps/17.0.0-arm64/releases).
2. After "Done", choose "Advanced", then "Reboot to recovery".
3. "Apply update", "Apply from ADB", and on the PC
   `adb sideload <the MindTheGapps zip>`.
4. The phone says that it can't verify the package: choose Yes.
5. "Reboot system now".

### Updating

Start the recovery of this mainline version (Power and Volume down, then "Recovery
mode"; don't go back to LineageOS first) and sideload the new package in the same way,
**without "Format data"**. Your data stays. 50 % battery is enough. Google apps are
gone after every update: install them again, as above, before Android starts.

### If something goes wrong

- **The phone says "STOPPED".** Take a photo of the screen and read what it says below
  that:
  - "Nothing was changed on this phone" or "Slot A is still active": you can restart.
  - "Slot B is incomplete": stay in recovery and install the package again.
- **The message "LineageOS runs from slot B".** Sideload your regular LineageOS
  package once more (your data stays), start it once, and begin again.
- **The phone says that the active slot is "NOT certain". Do not restart it and do not
  switch it off.** Do what the screen says, then [ask for help](#helping-and-reporting).
- **Back to the regular LineageOS (erases everything again).** Hold Power and Volume
  down until the bootloader appears. Then on the PC:

  ```
  fastboot erase userdata
  fastboot set_active a
  fastboot reboot
  ```

  If fastboot prints "There is risk of bricking HW": stop, don't repeat the
  command, and ask for help.

## More to know before you use it

- **Leave the block on emergency numbers alone.** The code behind it that dials an
  emergency call has never placed one. Don't remove the block to try it: that would
  really call them (`MODEM.md`, "Emergency calls"). It only covers calls made through
  Android's phone service. Our first versions of December 2026 (image p1219c,
  `qcom-open-daemons` `78eb00b` or older) don't have the block, so a phone running
  that can really reach the emergency services: don't use it.
- **Charging runs on our own driver**, with limits for temperature, voltage and
  current. It was tested on one phone. Don't leave the phone charging unattended, and
  leave the faster mode (`wall_charge`, 1.5 A) off (`PMI632-CHARGER.md`).
- **Don't raise the speaker's volume limits** in the sound settings files: that can
  destroy the speaker (`AUDIO.md`).
- **Once Android has started well from slot B, the phone doesn't go back to slot A by
  itself** when something breaks. You need a PC with fastboot for that.
- **Security.** Keys are kept in software, not in the secure part of the processor.
  Recovery gives full access over USB to any PC once "Enable ADB" is chosen in its
  menu. One protection against a processor leak (Spectre v4) is off, as in the 4.14
  kernel. Packages are signed with Android's public test keys, like the regular ROM's.
- Android reports a locked bootloader and Motorola's build fingerprint, also though
  neither is true. The regular ROM does the same.
- The fingerprint service writes a record to a protected area of the phone's storage. A
  wipe doesn't remove it.

## What is in an image that isn't ours

This branch contains **source only, no firmware**. But an image built from it contains
**nine small files of Motorola, Qualcomm, Samsung and suppliers of chips (0.3 MB
together)**:

| Files | For |
|---|---|
| 2 | touch (FocalTech and Himax) |
| 1 | vibration motor |
| 4 | speaker amplifier |
| 1 | graphics processor |
| 1 | front camera: code by Samsung for the processor inside the sensor |

They belong to their makers, and we know of no licence for passing them on. Our
packages contain them all the same, as do those of the regular ROM, among many more (Samsung's code
as part of its camera library). The build takes them from the public vendor trees
that the regular ROM uses.

**The other closed firmware comes from your own phone.** The modem, Wi-Fi, Bluetooth,
video and sound processor start from the partitions that Motorola put there. They are
only read ([`FIRMWARE.md`](docs/mainline/FIRMWARE.md)). Two free files are in the
image too: settings for the Wi-Fi driver and the table with Wi-Fi rules per country.

**The cameras.** The kernel drivers (patches 0158, 0196 and 0204) hold lists of
register settings for the two Samsung sensors. We recorded them while the original
camera software ran. They are settings only, and for most of them we don't know what
they mean. The original software also sends the sensors pieces of Samsung's code. That
code isn't in this repository. The rear camera works without it. The front camera
doesn't, so the build makes the file `s5k2x5.bin` from the camera library in the
public vendor tree (`mainline/android/camera/s5k2x5-fw.py`).

## The source

| Path | What it is |
|---|---|
| `mainline/patches/` | 291 kernel patches, on top of Linux v7.4 |
| `mainline/config-*.fragment`, `mainline/cmdline-doha.txt` | kernel configuration and command line |
| `mainline/android/` | the Android product (`device/`), patches to Android projects, Mesa build, modem and sensor services, test scripts, the installer package (`package/`) |
| `mainline/userspace/pins.txt` | the exact versions of the other sources we use |
| `mainline/firmware/` | scripts that collect firmware for the small kernel-only test image |
| `mainline/initramfs/` | that test image's own small system |
| `docs/mainline/` | how everything works, what was tested and what was found |
| `docs/clean-room/` | descriptions of Qualcomm's and Motorola's closed services, written so that others can build open ones without reading the originals |

**The kernel patches give exactly the source of p1263-alpha's kernel** (we applied them
to v7.4 and compared), and p1265-alpha uses that kernel too. The Android side
is what p1265-alpha was built from, apart from names: serial numbers, SIM cards and
network codes are placeholders here (see below).

**The services for calls, GPS, fingerprint, temperature and vibration** are in a
repository of their own,
[qcom-open-daemons](https://github.com/christiaan/qcom-open-daemons), written in Rust
from the documents in `docs/clean-room/`. `pins.txt` names the commit.

**Relation to the regular ROM.** The branches have no files or history in common. The
regular branch (`lineage-24.0`) has a manifest, patches and a build script for the
4.14 kernel and Motorola's drivers. A mainline build starts from the same LineageOS
sources, with its own product, `amogus_doha_mainline`. Until January 2027 this work
was in a repository of its own, `christiaan/doha-mainline`; its history is the history
of this branch.

**Good places to start reading**

- [`docs/mainline/README.md`](docs/mainline/README.md): index of all documents
- [`ANDROID-USERSPACE.md`](docs/mainline/ANDROID-USERSPACE.md): the Android side, step
  by step
- [`SM6125-STATUS.md`](docs/mainline/SM6125-STATUS.md): the kernel, part by part
- [`FIRST-BOOT.md`](docs/mainline/FIRST-BOOT.md): how kernel and boot image are built
- [`SLOT-SWITCH-252.md`](docs/mainline/SLOT-SWITCH-252.md): the two slots and what can
  go wrong
- [`docs/clean-room/README.md`](docs/clean-room/README.md): read its rules before you
  write code from those documents

The documents are working notes: detailed, and sometimes older than the state above.
This branch is a copy that we update now and then. We work in a private repository, so
numbers like `#225` point to tickets that you can't open.

**Placeholders.** `<test-unit>` is our test phone and `<himax-unit>` a borrowed
phone with the Himax screen. In scripts they are `TESTUNIT01` and `HIMAXUNIT1`.
Many scripts refuse any other phone, so put your own serial number there (start with
`DOHA_TEST_SERIAL` in `mainline/android/lib/doha-test.sh`). `DataSIM` and `othersim`
are our two SIM cards, and `20499`, `20498` and `20497` stand for network codes.

## Building it yourself

**Nobody has built the Android image from this public copy yet**, and neither have we: we
build from our private one. Expect paths to adapt and steps that we forgot to write
down. Please tell us.

You need:

- a LineageOS 24.0 source tree with the phone's repositories, as pinned in
  `default.xml` on the branch
  [`lineage-24.0`](https://github.com/christiaan/lineage-23-amogus_doha/tree/lineage-24.0).
  They include the vendor trees with the nine files;
- the kernel: Linux v7.4 (`87b69755cfd3`) with our patches
  (`git am mainline/patches/*.patch`), then `ANDROID=1 mainline/build.sh config kernel`;
- Mesa (`mainline/android/mesa/`) and the sources in `pins.txt`;
- `firmware-5.bin` from linux-firmware and the database of wireless-regdb, both free;
- about 100 GB of memory including swap, and several hundred GB of disk space on btrfs or
  XFS (the script copies the source tree with `cp --reflink=always`).

Then `mainline/android/build.sh`. The comment at the top of that file has the steps and
the folders it expects (`BASE` is your source tree). For a normal image set
`SELINUX_NO_RETURN=1`. Without it the script stops, unless you give it a test key and a
timer that brings a hanging test phone back.

Things to change first:

- **VoLTE** only starts on networks listed in `persist.vendor.radio.open.ims_plmn` in
  `mainline/android/device/motorola/amogus_doha_mainline/device.mk`. Put your own
  network code there. Some SIMs also need an entry in `mbn_fallback` (`VOLTE-PLAN.md`,
  section 11).
- **The installer package** (`mainline/android/package/make-sideload-zip.sh`) needs an
  image built with `androidboot.slot_suffix=_b` in `CMDLINE_EXTRA`, and the checksums
  of a firmware that is known to work (`--fw-reference`). Make that list from a backup
  of your own phone ([`PACKAGING.md`](docs/mainline/PACKAGING.md), section 8).
- **Don't set `ADB_KEY`** for a phone with data you need. Images built with it trust your
  PC and contain test tools that can erase the phone: by a command, and by the timer
  if you set one.

`mainline/tests/run-host-tests.sh` runs the tests that need no phone (about 45
minutes). In this copy four fail, all known: `smoke-test-serial-selftest` tests a
script that isn't here, `rc-lint/product` doesn't know recovery's own SELinux names,
and two scripts (`deepsleep-check.sh`, `volte-probe.sh`) aren't on its list.

**Passing on an image you built?** It contains the nine files above, and you have to
offer the kernel source with it (GPL).

## Helping and reporting

**Report** in the [issues of this
repository](https://github.com/christiaan/lineage-23-amogus_doha/issues), with
"mainline" in the title. Please write:

- which model (XT2019-1 or -2), from which country, and the image name;
- what you did and what happened;
- the logs, if you have them: `adb shell dmesg`, `adb logcat -b all -d`, and the files in
  `/sys/fs/pstore/` after a crash. Look through them first: they can hold phone
  numbers, network names and your location.

**Never attach firmware, images or copies of partitions.** They aren't yours or ours to
publish, and some hold your phone's IMEI.

**Which variant do you have?** The G8 Plus was sold with different screens, touch
chips and fingerprint sensors. With the regular ROM and adb:

```
adb shell getprop ro.boot.hardware.sku
adb shell getprop ro.boot.radio
adb shell cat /proc/cmdline | tr ' ' '\n' | grep -i -E 'panel|mdss'
adb shell getevent -p | grep -A1 -i name
adb shell ls /dev | grep -i -E 'fpc|goodix|fingerprint'
```

A phone with the Himax screen (`dsi_hx83112a_ds_video`) is the most useful to us.

**Useful without touching your phone:** reading the kernel patches, and pointing out
mistakes or work by others that we missed, for example for the battery gauge (PMI632
QG) or the headset jack (WCD937x).

### A test that changes nothing on the phone

There is a small test image with only the kernel. `fastboot boot` runs it from
memory: it checks the hardware, writes a report and restarts. Nothing on the phone is
written, and the next start is your own ROM again. It needs no Android build.

1. **Copy three partitions from the phone.** Start LineageOS's recovery, choose
   "Advanced", "Enable ADB", and look up the active slot with
   `adb shell getprop ro.boot.slot_suffix`. For slot `_a`:

   ```
   adb root
   adb exec-out "dd if=/dev/block/by-name/modem_a bs=1M 2>/dev/null" > modem_a.img
   adb exec-out "dd if=/dev/block/by-name/bluetooth_a bs=1M 2>/dev/null" > bluetooth_a.img
   adb exec-out "dd if=/dev/block/by-name/vendor_a bs=1M 2>/dev/null" > vendor_a.img
   ```

   Compare each copy with the phone, to be sure that it is complete:
   `adb shell sha256sum /dev/block/by-name/modem_a` and `sha256sum modem_a.img`.

2. **Take the firmware out of them** (`docs/mainline/FIRMWARE.md`):

   ```
   mainline/firmware/extract.sh --out ~/fw-stage \
       --vendor vendor_a.img --modem modem_a.img --bt bluetooth_a.img
   ```

3. **Build kernel and boot image** (`docs/mainline/FIRST-BOOT.md`, "Build from
   scratch"). With Linux v7.4 and our patches in `~/linux`:

   ```
   KSRC=~/linux FW_STAGE=~/fw-stage FW_EFS=0 FW_SENSORS=0 mainline/build.sh all
   ```

   `FW_EFS=0 FW_SENSORS=0` leave out the files that are unique to your phone. The
   script expects clang and `mkbootimg` from an Android source tree
   (`~/android/doha-24.0`): point it at your own. This image contains firmware of your
   phone, so keep it to yourself.

4. **Start it** from the bootloader (Power and Volume down) with `fastboot boot
   ~/doha/mainline/boot-mainline-7.img`. Use `boot`, not `flash`. It restarts by
   itself after a while; a long press on Power does the same.

5. **Collect the report** right after the first start of your own ROM, with root adb
   (on LineageOS: Developer options, "Rooted debugging"): `adb root`, then `adb pull
   /sys/fs/pstore/`. The next restart erases it.

**Using an AI assistant?** The documents are plain text and can be read on their own.
Lines marked **guess** weren't checked. Please say in a report what you saw on the
phone and what the assistant told you.

## Licences

- Kernel patches, kernel configuration and the small test system
  (`mainline/patches/`, `mainline/initramfs/`): **GPL-2.0**, like Linux. Patches keep
  the licence named in the files they change.
- The Android product, services and scripts: **Apache-2.0**, like Android. Patches to
  other projects keep that project's licence.
- Documents, this README included: **CC-BY-4.0**.

The full texts are in [`LICENSES/`](LICENSES/). Firmware isn't included, and none of these
licences covers it.
