# Recovery in the mainline boot image (#1080)

doha has no recovery partition. As in the 4.14 build, recovery is in the
boot image: the ramdisk is recovery's, with Android's first stage in
`first_stage_ramdisk/` (`BOARD_USES_RECOVERY_AS_BOOT`).

State (2026-12-31): **installed on the test unit** (FocalTech panel) with
p1260-recovery; Android and recovery both start, see "Installed" below. Not tried
on a Himax unit. The table "What works, from RAM" is p1259's.

## How the choice is made

There is no bootconfig; everything is on the kernel command line.

| Start | The bootloader adds |
|---|---|
| Android, every `fastboot boot` included | `androidboot.mode=normal ... skip_initramfs` |
| Charger | `androidboot.mode=charger ... skip_initramfs` |
| Recovery (BCB in misc, or the bootloader menu) | `androidboot.mode=recovery`, no `skip_initramfs` (inferred) |

- The first two rows are from our logs; for recovery only the mode is, from
  LineageOS's recovery logs (`ro.boot.mode`). That `skip_initramfs` is
  missing there follows from the 4.14 kernel, which turns it into
  `androidboot.force_normal_boot=1`. A mainline kernel does nothing with it.
- AOSP's first-stage init starts recovery unless it finds
  `androidboot.force_normal_boot=1`, which this bootloader never passes.
  Unpatched, every start would be recovery.
- So `patches/system/core/0003-init-start-recovery-only-when-the-bootloader-asks-for-it.patch`
  turns it around in `ForceNormalBoot()`: only `androidboot.mode=recovery`
  starts recovery, anything else Android. `container-build.sh` refuses an
  image that names a mode on its own command line.
- Not seen yet: a start where the bootloader itself asks for recovery with
  this image. The tests put `androidboot.mode=recovery` on the command line
  of a RAM copy.
- With both `androidboot.mode=normal` and `androidboot.mode=recovery` on the
  line, recovery starts: the patch searches the whole line. That is how the RAM
  copies work.

**A recovery that never finishes.** The bootloader starts recovery as long as
misc's bootloader message (BCB, first 2 KiB) says `boot-recovery`. Recovery
clears it when its menu is up or its job is done. A hang before that, a panic,
a watchdog reset or an init that restarts the phone leaves it set. So
`doha-recovery-start.sh` runs before recovery and counts the starts of one
request, in the BCB's last reserved byte (offset 2047). After 3 starts that
didn't finish, the 4th clears the BCB and starts Android.

- It covers everything that ends in a reset. A recovery that only hangs keeps
  the watchdog fed (`watchdogd` is a process of its own), so there the owner
  holds the power key, three times at most.
- A crash of the recovery process alone: init starts it again and it repeats
  the request. The phone doesn't restart, so this isn't counted either.
- It never runs during a wipe. A wipe that was cut off starts again with the
  next start. After three cut-off starts the request is dropped: Android then
  starts, and asks for a wipe itself if it can't use `/data`.
- Recovery clearing the BCB, and a new request from Android, both reset the
  count. When clearing by hand, clear all 2 KiB, or an old count stays behind.
- Not covered: a kernel or init that dies before this script. Android has the
  same kernel and first stage, so it wouldn't start either.
- Never `fastboot erase misc`: at 32 KiB is AOSP's virtual A/B area
  (`bootloader_message_core.h`), with the kernel command line message after it.
  A factory reset in recovery also zeroes 64 bytes at 0x8040 there (the memory
  tagging message); that is normal.

**Read-only in recovery:** persist, modemst1, modemst2, fsc, fsg_a and fsg_b, as
in Android (`doha-modem.rc`), because AOSP lets recovery, fastbootd and a
sideloaded zip write every partition. Root can undo it. misc stays writable.

## What changes for Android once this is installed

- "Erase all data" in Settings and `adb reboot recovery` / `sideload` really
  go to recovery. Before, the phone just started again.
- Android can ask for it by itself. If encryption keys or the policy fail,
  recovery shows "Can't load Android system" and asks before it wipes
  (`--prompt_and_wipe_data`). It wipes without asking (`--wipe_data`) only
  when `/data` was already empty and formatting it failed (`fs_mgr.cpp`).

## What works, from RAM

| Part | Result |
|---|---|
| Android with the new boot.img on p1258's system | starts in 38 s, `/data` kept, Wi-Fi, touch and Bluetooth firmware as before |
| Recovery | adb 12 s after the start, SELinux enforcing (LineageOS makes the `recovery` domain itself permissive) |
| Picture | the frame buffer on DSI-1 shows the LineageOS menu, 1080x2280, battery level right; backlight 50 %. The owner looked at the panel: good |
| Keys | volume keys and power are present; injected volume-down/up moves the selection. The owner used the keys: good (the input log has volume down and power, no volume up) |
| Touch | FT8719 is there and recovery has it open. The owner used it: good |
| `adb shell` | root (keyed builds) |
| Sideload | the mode starts (`adb devices`: `sideload`). A file of random bytes arrives and its signature is refused; see below |
| fastbootd | `fastboot devices`: `fastbootd`; `current-slot: b`, `slot-count: 2`, `super-partition-name: system_b`, battery voltage. Nothing flashed. Its `slot-successful` answers are inverted: this AOSP source prints "no" for a marked slot (`variables.cpp`, `GetSlotSuccessful`) |
| Format tools | `make_f2fs` and `mke2fs` make a file system in a file. `/data` and `/metadata` themselves not formatted |
| Watchdog | `watchdogd` runs, `watchdog0` active |
| Start counter, modem partitions read-only | new in p1260; see "Installed" |

Sideload of random bytes: the kernel log says `footer is wrong`, `Signature
verification failed`. LineageOS then asks "Install anyway?" on the screen,
and until someone answers, the host's `adb sideload` waits and `adb reboot`
gets no answer (seen twice). The test timer ended it. A real zip wasn't tried.

### Mistakes found and fixed on the way

- Boot 2 **wrote to misc**: recovery always clears the BCB when its menu
  starts (it held `bootonce-bootloader` from `adb reboot bootloader`), and it
  mounts `/data` for a moment to copy the adb keys, with an f2fs check. The
  rest of misc didn't change. Since then the test timer (below) makes misc,
  userdata and metadata read-only before recovery starts; checked in boot 4.
- Firmware loaded at about 5 s (Bluetooth's `cmnv12.bin`) is looked up in
  `first_stage_ramdisk/`; it is in both roots now.
- `watchdogd` can't have a `priority` in recovery (no `setrlimit nice`).
- The boot HAL needs `/dev/block/bootdevice`; without it, it sees 0 slots.

### Still open

- Harmless denials: `sys_nice` for init and ueventd, reading `/bin` for
  vendor_init, the boot HAL and watchdogd.
- An unkeyed image in recovery (p1261-alpha, test unit): adb runs but says
  `unauthorized`, also for a PC that Android trusts. The code copies the keys from
  `/data/misc/adb/adb_keys`; why that gives nothing here wasn't looked into
  (`/data` is encrypted; not any more after p1261, #1093, so this may work then). So `adb reboot recovery` on such an image needs someone at
  the phone to leave it. "Enable ADB" in the menu opens it, for any PC and
  without a key. Sideload mode asks for no key.

## Test from RAM

Keyed images only. `androidboot.doha.recovery_timeout=<s>` restarts the
phone after that time and keeps misc, userdata and metadata read-only. Not
Android's `androidboot.doha.timeout`: that one wipes `/data`. The command line
must stay below 512 characters, so the copy drops two options that recovery
doesn't need.

```
export ANDROID_SERIAL=<test-unit>; L=~/doha/mainline/logs/p1259-recovery
I=~/doha/mainline/android/p1259-recovery-enforcing-adbkey
python3 $L/repack-recovery.py $I/boot.img /tmp/recovery.img androidboot.mode=recovery \
    androidboot.doha.recovery_timeout=1200 -rng_core.default_quality -snd_usb_audio.index
$L/ramboot.sh <run> /tmp/recovery.img      # checks for a call and the BCB first
adb shell 'printf s | nc -U /dev/socket/recovery'   # sideload mode; f = fastbootd
```

`adb reboot sideload|fastboot|recovery` write the BCB; the socket doesn't.

## Installed (p1260-recovery, 2026-12-31)

- `install-slotb.sh update` from running mainline: BCB idle, `/data` kept,
  Android up after 62 s, cameras ready.
- `adb reboot recovery`: the bootloader passes `androidboot.mode=recovery`, adb
  in recovery after 32 s. The start of the menu clears the BCB, now without an
  error (from RAM misc was read-only: "Failed to clear BCB message").
- persist, modemst1/2, fsc, fsg_a/b are read-only in recovery; misc and
  userdata are writable.
- `adb reboot` from recovery: Android after 60 s, same data, BCB empty.
- The start counter works: `adb reboot recovery` with an empty BCB logs
  `doha-recovery-start: 'boot-recovery', start 1 of 3`, and the menu clears the
  BCB (`~/doha/mainline/logs/p1260-counter/`). It only counts `boot-*`; after the
  installer's `adb reboot bootloader` the BCB holds `bootonce-bootloader`, and
  init writes `boot-recovery` only into an empty command field
  (`system/core/init/reboot.cpp`). The 4th start wasn't tried.
- The battery is `pmi632-battery` in recovery, not `battery`.
- `adb sideload` of a p1260 zip works and keeps `/data` (PACKAGING.md 8.4).

An update always goes through `install-slotb.sh update` with mainline running,
not from fastboot: images up to p1258 had no recovery, so an old "Erase all
data" can still wait in misc, and a recovery image would carry it out without
asking. `--clear-bcb` clears those 2 KiB.

## The unkeyed image p1261-alpha (owner at the phone, 2026-12-31)

- **Factory reset from Settings works:** recovery starts by itself, shows that it
  is erasing, asks nothing, and is done after 1 min 53 s in recovery. Then
  Android starts to the welcome screen.
- "Apply update", "Apply from ADB": the PC sees `sideload`, no key needed.
- "Enable ADB": after it any PC has a root shell; the menu item then disappears.

## Still to do on the phone

A Himax unit. The first install from LineageOS works (PACKAGING.md 8.11).

Zips made before p1261-alpha refuse every LineageOS phone (PR 1086); build a new
one with `make-sideload-zip.sh`.

Logs: `~/doha/mainline/logs/p1260-first/` (installed), `~/doha/mainline/logs/p1259-recovery/` (`boot1-android`,
`boot2-recovery`, `boot3-android`, `boot4-recovery`, `boot5-recovery`,
`boot6-fastbootd`). The pictures in them are read from the DRM frame buffer.

## Sources

- Devices with recovery in boot rely on the missing `skip_initramfs`:
  <https://mobile.nixos.org/in-depth/android/boot.html>,
  [Fairphone 3 kernel commit](https://gitlab.e.foundation/e/devices/android_kernel_fairphone_FP3/-/commit/6cf7c478bafa8be456ce431cbba9dfb3bd85a7a4),
  [sdm670 `INITRAMFS_IGNORE_SKIP_FLAG`](https://git.evolution-x.org/Evolution-X-Devices/kernel_samsung_sdm670/commit/60ea96fa568a5e7da5fec58b55bf8ede0cb454a2.patch)
- `androidboot.force_normal_boot`, `BOARD_USES_RECOVERY_AS_BOOT`:
  <https://source.android.com/docs/core/architecture/partitions/generic-boot>,
  [init commit](https://gitlab.e.foundation/e/os/android_system_core/-/commit/bbb1d1a69839328441472660e042a4d3fdacda14)
- minui on DRM:
  <https://android.googlesource.com/platform/bootable/recovery/+/android-vts-9.0_r5/minui/graphics_drm.cpp>
- Nothing found about Motorola's bootloader, or a recovery picture problem on
  other mainline devices.
