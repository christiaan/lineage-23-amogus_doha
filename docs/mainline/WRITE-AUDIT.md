# Write-verb audit of the mainline scripts (#257, backlog 132)

**Note (2026-12-23):** the `package/install.sh` and `return-to-lineage.sh` rows below audit pack-257b's installer, which is NOT on master (the installer is PR 461); only `make-set.sh` and `check-no-firmware.sh` landed from that branch.

Date 2026-12-22. Scope: every script under `mainline/` on
`origin/p1222d-product` (ff6aca8), `origin/test-lib-87` (1656084) and
`origin/pack-257b` (badca84, the `package/` scripts), searched for:
`fastboot flash|erase|format|set_active|oem|flashing|update`, `dd of=`,
`sgdisk|parted|gdisk`, `avbtool`, `setprop persist.*`, `echo > /sys/...`
(PMIC, SDAM, nvmem), writes to `/dev/block/`. Also `mkfs`, `blkdiscard`,
`wipefs`, `i2cset`, `/dev/mem`, remounts. Outside `mainline/` (`flash/`,
`brick_recovery/`) is not covered here.

Result: **no unguarded risky write found.** No script in `mainline/` touches
vbmeta, dtbo, the GPT (no `sgdisk`, `parted`, `gdisk`, `flashing`, `oem`),
`avbtool`, PMIC/SDAM/nvmem, or writes to modem, fsg, fsc, modemst1/2,
persist, frp, devinfo or keymaster. test-lib-87 and p1222d-product have the
same write verbs (test-lib-87 only adds `lib/doha-test.sh`, whose fastboot
use is a PATH shim in its own selftest). pack-257b has no `test-boot.sh`,
`slot-fallback.sh`, `doha_return.sh`.

Line numbers: p1222d-product (pack-257b for `package/`). "Default off" means
the script does not do the write in its default invocation.

| Script | Line | Verb | Target | Guard | Default off | Verdict |
|---|---|---|---|---|---|---|
| `android/package/install.sh` | 91, 92, 93 | `fastboot flash` | system_b, vendor_b, boot_b | allow-list `boot_b system_b vendor_b`; MANIFEST must have exactly these 3 lines with fixed file names; sha256 and size checked; boot.img must carry `slot_suffix=_b`; phone must be unlocked, 2 slots, current-slot a, not fastbootd; typed `ERASE` unless `--yes` | no (this is what the script is for; `--dry-run` makes no fastboot call) | OK |
| `android/package/install.sh` | 95 | `fastboot erase` | userdata | runs only after all 3 flashes succeeded; same typed `ERASE`/`--yes` | no | OK |
| `android/package/install.sh` | 97 | `fastboot set_active b` | GPT slot attributes | `--allow-set-active` (owner decision 3) plus typed `ACTIVATE` even with `--yes`; refused with `--ram-boot`; `--activate/--set-active/--set_active` are refused outright | yes | OK |
| `android/package/install.sh` | 98 | `fastboot reboot` | none | only after set_active | n/a | OK |
| `android/package/install.sh` | 100 | `fastboot boot` | RAM only | `--ram-boot` | yes | OK (no write) |
| `android/package/return-to-lineage.sh` | 25 | `fastboot erase` | userdata | refuses unless current-slot is a (no set_active here); typed `ERASE` unless `--yes` | no (purpose of the script) | OK |
| `android/package/return-to-lineage.sh` | 26 | `fastboot reboot` | none | after the erase | n/a | OK |
| `android/package/make-set.sh` | all | none | files in the out dir | never calls fastboot | n/a | OK |
| `android/package/sideload-update-binary.sh` | `write_part` | `dd of=` (in LineageOS recovery, from a sideloaded zip) | system_b, vendor_b, boot_b | names outside this list stop it; all checks of PACKAGING.md 8.6 first; every piece hashed before and read back after | runs only when sideloaded | OK; ran on the test unit (PACKAGING.md 8.4 and 8.11, 2026-12-31 and 2027-01-01) |
| `android/package/sideload-update-binary.sh` | step 3 | `dd if=/dev/zero` 8 MiB | userdata | only when `/data` was empty at the start; not in update mode | same | OK, same |
| `android/package/sideload-update-binary.sh` | step 4 | `bootctl set-active-boot-slot 1` | GPT slot attributes, type GUIDs, CRCs (both copies) | last step; A and B firmware identical and one known version, slot A marked successful, battery 80 %, both GPT copies valid and equal before and after; after it nothing is written, the result is read from both copies | same | RISKY; first run done with the owner, 2027-01-01 (PACKAGING.md 8.11) |
| `android/slot-fallback.sh` | 305 | `fastboot flash` | boot_b | `--go` only; fixed serial `<test-unit>` (any other refused); needs a tty; battery >= 80 and >= 3900 mV; current slot a; image no larger than boot_b, carries `slot_suffix=_b` and the bring-up timer; firmware hashes A = B; typed confirmation per step | yes (default is a dry run that prints, `--probe` reads only) | OK |
| `android/slot-fallback.sh` | 309 | `fastboot set_active b` | GPT slot attributes | same `--go` checks, flashes boot_b first in the same run and re-reads current-slot; its own typed confirmation; stops if abl says "risk of bricking" | yes | OK. This is the one script that sets slot B active. Never run without the owner present (design 4a). boot_b is flashed in the same run just before, so it never holds an old image |
| `android/slot-fallback.sh` | 314 | `fastboot reboot` | none | typed confirmation | yes | OK |
| `android/slot-fallback.sh` | 146, 152, 155 | (printed by `show`) | none | `show` only echoes | n/a | OK (no call) |
| `android/test-boot.sh` | 171, 535 | `fastboot erase` | userdata | fixed serial `<test-unit>`; `to_fastboot` dies unless current-slot is a | no (the test run wipes by design; test phone, CLAUDE.md allows) | OK |
| `android/test-boot.sh` | 173, 174 | `fastboot flash` | system_b, vendor_b | only with the `super` argument; slot B names are hard-coded; boot.img must carry `slot_suffix=_b`; slot a check as above | yes | OK |
| `android/test-boot.sh` | 177, 527 | `fastboot boot` | RAM only | none needed | n/a | OK (no write) |
| `android/test-boot.sh` | 536 | `fastboot reboot` | none | after erase | n/a | OK |
| `android/test-boot.sh` | 366, 379 | `adb shell setprop persist.bluetooth.btsnooplogmode` | property store in `/data` | test image only | n/a | OK (not a partition write) |
| `android/test-boot.sh` | 230, 415, 473 | `settings put global device_provisioning_mobile_data 0` | settings | keeps mobile data off | n/a | OK |
| `android/test-boot.sh` | 413 | read: `sha256sum` and `blockdev --getro` of modemst1/2, fsc, fsg_a/b | EFS | read-only check that the kernel flag is set | n/a | OK (read only; proves EFS unchanged) |
| `android/sleep-check.sh` | 352 | `adb shell setprop persist.vendor.doha.adbwifi 1` | property store in `/data` | test image only (arms adb over Wi-Fi) | `WOW=0` skips | OK |
| `device/.../rootdir/test/doha_return.sh` | 56, 63 | `dd if=/dev/zero of=$UD bs=1M count=64` | first 64 MiB of userdata | refuses unless `ro.boot.slot_suffix` is `_b` (LineageOS on A never runs it); userdata only; part of the test build (`doha-test.rc`, `debug.doha.return=1`), not in a release image | yes (started by property) | OK |
| `device/.../rootdir/test/doha_timeout.sh` | 60 | `dd if=$DEV of=/dev/null` | none | read | n/a | OK (read) |
| `android/modem/doha-partition-ro.sh` | 17 | `blockdev --setro` | persist, modemst1/2, fsc, fsg_a/b | this is a protection: kernel then refuses writes | n/a (always on) | OK |
| `android/modem/doha-rmtfs-prep.sh` | 26 | `blockdev --getro` check, symlinks in RAM | EFS | exits (rmtfs and modem stay off) unless every EFS partition reports read-only | n/a | OK |
| `android/modem/doha-modem.rc` | 60, 64 | `mount ... ro noload` | persist, fsg | read-only, no journal replay; mounted only after `doha-partition-ro` set the flag | n/a | OK |
| `android/sensors/doha-sensors.rc` | 30 | `mount ... ro noload` | persist | same | n/a | OK |
| `device/.../rootdir/doha_spk_prot.rc` | 23 | `mount ... ro noload` | persist | same | n/a | OK |
| `device/.../rootdir/fstab.doha` | 16-18 | fstab (`formattable` on metadata and userdata; `misc` as emmc) | metadata, userdata, misc | normal Android first-stage behaviour; userdata/metadata are test-phone data; `misc` holds the bootloader control block and is written only by a `reboot <reason>` | n/a | OK (note: `reboot bootloader/recovery` writes `misc`; no script writes it directly) |
| `device/.../rootdir/camera/doha-camera.sh`, `camera/camera-phone.sh` | 120, 83 | `echo 1 > /sys/module/motorola_doha_camera/parameters/camss` | module parameter of our own camera module | not PMIC/SDAM/nvmem; enables CAMSS probing | no (property-gated) | OK |
| `android/sleep-check.sh`, `doha_return.sh`, `doha_timeout.sh` | various | `echo ... > /sys/power/wake_lock`, `pm_debug_messages`, `cgroup.procs` | power sysfs | none | n/a | OK |

Not found anywhere in `mainline/`: `fastboot format|oem|flashing|update|flashall`,
`--set-active`, `sgdisk|parted|gdisk`, `avbtool`, writes to vbmeta, dtbo,
modem, fsg, fsc, modemst1/2, persist, frp, devinfo, keymaster, any
`echo > /sys/...` or `i2cset` toward PMIC, SDAM or nvmem. (`rmtfs` itself
writes the EFS through the symlinks `doha-rmtfs-prep` makes; the kernel's
read-only flag makes those writes fail with EPERM, and the modem stays off
if the flag is missing.)

## Selftest

`mainline/android/package/selftest.sh` (pack-257b): a fake `fastboot` first
in PATH logs every call. With the real `make-set.sh`, `install.sh` and
`return-to-lineage.sh` it checks that:

- the default install and `--ram-boot` flash only boot_b, system_b and
  vendor_b, erase only userdata, and never call set_active;
- `--dry-run` (both scripts) and `make-set.sh` make no fastboot call;
- `--activate`, `--set-active`, `--set_active` are refused before any call;
- `--allow-set-active` writes nothing unless the answer is exactly
  `ACTIVATE` (tested with empty, `yes`, `activate`, `ERASE`), is refused
  with `--ram-boot`, and with `ACTIVATE` makes exactly one `set_active b`,
  after the flashes;
- a tampered MANIFEST that replaces or adds a flash line for vbmeta,
  vbmeta_system, vbmeta_vendor, gpt, partition, modem, fsg, fsc, modemst1,
  modemst2, persist, frp, devinfo, keymaster, dtbo, misc, metadata, abl,
  xbl, userdata, system, vendor, boot or super (slots a, b and none) is
  refused with no write call;
- `return-to-lineage.sh` erases userdata only, and refuses when slot b is
  active (no `set_active a`); `install.sh` refuses when slot b is active;
- no `oem|flashing|format|update|sgdisk|parted|gdisk|avbtool|dd of=|/dev/block`
  text appears in the three package scripts.

No script change was needed: every case passed. Mutation check: dropping
`vbmeta_b` into install.sh's allow-list alone is still caught by the
fixed file-name check (two independent guards); removing both makes the
selftest fail on the vbmeta_b cases. `slot-fallback.sh` has its own
selftest (`slot-fallback.sh selftest`, also with a fastboot shim).
