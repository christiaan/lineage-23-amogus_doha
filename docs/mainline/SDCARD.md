# microSD slot on mainline (doha_android#367, part of #87)

Status: **untested on hardware** (the test unit has no card; needs one from the
owner, contents irrelevant). This page records what was checked in the sources
and the test to run.

## Source review (kernel branch `qg-risk-302`, product on `master`)

| Item | State |
|---|---|
| `sdhc_2` node (`sm6125.dtsi`) | `qcom,sm6125-sdhci`, clocks, SMMU 0x180, OPP/interconnect (0020), `qcom,dll-config`/`ddr-config`, `bus-width = <4>` |
| doha DT | `status = "okay"`, `no-sdio`, `no-mmc`, `cd-gpios = <&tlmm 98 GPIO_ACTIVE_HIGH>` (downstream `cd-gpios = <&tlmm 98 0x0>`, flag 0 is active high: card in = 1), `vmmc` = l22 (2.944-2.95 V), `vqmmc` = l5 (1.648-2.95 V, for 1.8 V UHS signalling); both match the stock `trinket-moto-common-overlay-base.dtsi` (BOOT6.md, patch 0002) |
| pinctrl | `sdc2_on_state`/`sdc2_off_state` plus a `gpio98` pull-up in on, bias-disable in sleep |
| Kernel config | `MMC_SDHCI_MSM=y` (doha fragment), `MMC`/`MMC_BLOCK` and `VFAT_FS=y` from the arm64 defconfig. **Missing**: `NLS_UTF8` (vold's vfat mount uses `iocharset=utf8`) and `EXFAT_FS`: added to `config-android.fragment` |
| Android | `fstab.doha` has `/devices/platform/soc@0/4784000.mmc/mmc_host*  auto auto defaults wait,voldmanaged=sdcard1:auto` (path matches the node; FUSE is built in). **Missing**: a sysfs label for the card, so `genfscon .../4784000.mmc/mmc_host/mmc1` was added (like the eMMC's line) |

No kernel patch was needed, so no patch number was taken (free numbers on all
remote branches start at 0225 if one is needed after the test).

## Test (card in a running phone, `adb root` on a test build)

Do not run it with mobile data on; the SD test needs no data.

Automated: `mainline/android/sd-check.sh run <run> [--suspend]` covers steps 1, 3, 4
and 6 (controller and speed lines in dmesg, mounted public volume, 256 MB write
with sha256 read-back, optional `sleep-check.sh` cycle); no card is SKIP. Logs in
`~/doha/mainline/logs/<run>/`. Write-protect, hot-plug and the host-side `adb pull`
comparison stay manual.

1. **Detect at boot** (card in before power on): `dmesg | grep -i -E 'mmc1|sdhci|4784000|l5|l22'`.
   Expect `mmc1: new ultra high speed SDR104 SDXC card` (or DDR50/SDR50 for
   an older card) and `mmcblk1: ... p1`, no `-110` timeouts, no `unsupportable
   voltage`. Note the speed mode: `cat /sys/kernel/debug/mmc1/ios` after
   `mount -t debugfs debugfs /sys/kernel/debug`.
2. **Write protect**: `blockdev --getro /dev/block/mmcblk1` must be 0. If it
   is 1 with a normal card, the host reads a floating WP pin: add
   `disable-wp` to `&sdhc_2`.
3. **Android sees it**: `adb shell sm list-disks` shows `disk:179,64` (or
   similar), `sm list-volumes` a `public:179,65` volume that is `mounted`;
   `logcat -s vold` has no `Failed to mount`. If the card is unformatted or
   uses another file system: `sm partition disk:179,64 public`.
4. **Speed and integrity** (the volume is `/mnt/media_rw/<uuid>`, FUSE view
   `/storage/<uuid>`):
   ```
   dd if=/dev/zero of=/mnt/media_rw/<uuid>/t.bin bs=1M count=512 conv=fsync
   echo 3 > /proc/sys/vm/drop_caches
   dd if=/mnt/media_rw/<uuid>/t.bin of=/dev/null bs=1M
   ```
   Then `sha256sum` a large random file on the phone, copy it to the card
   (`cp`), drop caches, compare; also `adb pull` it from `/storage/<uuid>`
   and compare on the host. Record MB/s against the card's rating.
5. **Hot-plug**: eject the card while running (`dmesg`: `mmc1: card ... removed`,
   `sm list-volumes` no longer lists it, no oops), put it back, check
   steps 3-4 again. Repeat 3 times, once with the screen off.
6. **Suspend**: with the card mounted, suspend and wake (power key, or the
   #256 doze path), then read and write the card; do a remove/insert after
   wake. Check suspend still reaches `deepsleep`/`s2idle` as without a card
   (`/sys/power/suspend_stats`, battery drain over 10 min).
7. File each failure as its own ticket.

## Second card run (a spare FAT32 or exFAT card, #367)

The first card on the test unit (2026-12-22, p1222e) was NTFS. vold mounts NTFS
through ntfs-3g as `fuseblk`, read-only, so `sd-check.sh` correctly SKIPped the
write check and nothing was written to it. Write integrity and the suspend
cycle still need a card the phone can write: **FAT32 or exFAT**
(`CONFIG_VFAT_FS=y` and `CONFIG_EXFAT_FS=y` are in the image; vold mounts these
read-write). Contents don't matter, but the script writes only one file of its
own and never formats or repartitions: **format the card on the host**
(`mkfs.vfat -F 32 -n DOHASCRATCH /dev/sdX1`, or `mkfs.exfat -L DOHASCRATCH`),
not on the phone (`sm partition` is not used anywhere). The label
`DOHASCRATCH` is what `--scratch-write` demands, so a data card is never
written by mistake (another label: `--scratch-label NAME`).

Card in, phone booted on a test build with `adb root`:

```
mainline/android/sd-check.sh run sd2                     # controller, speed, volume, 256 MB write + sha256 read-back
mainline/android/sd-check.sh run sd2-scr --scratch-write # same, but a 16 MB file, only on a labelled vfat/exfat rw card
mainline/android/sd-check.sh run sd2-susp --suspend      # cycle with the card in, then read back
```

Use `--scratch-write` (also with `--suspend`) on any card you are not sure of;
without it the 256 MB check runs on whatever public volume is mounted rw and
SKIPs when it is mounted ro. Expected:

```
INFO fs=vfat rw            (or fs=exfat rw)
PASS controller: sdhc_2 (mmc1) present, no -110 / voltage errors in dmesg
PASS card: present (mmc1:* node)
PASS speed: new ultra high speed SDR104 SDXC card ...
PASS volume: public volume <uuid> mounted
PASS integrity: 256 MB written and read back, sha256 <12 hex>
```

`--suspend` adds `PASS suspend: sleep-check cycle finished`, `PASS suspend: volume
<uuid> still mounted after wake` and the integrity (or scratch) PASS again. On
an image with the bring-up timer, the script arms the RTC wakealarm itself to
the earlier of the cycle end plus 2 minutes and the timer deadline, refuses
(SKIP) when the deadline is under cycle plus 5 minutes away, and puts the
timer's deadline back on every exit path (EXIT/INT/TERM/HUP). Nobody has to press
the power key. `SD_SUSPEND_MIN` (default 10) sets the cycle length.

The first line `INFO fs=<type> rw|ro` is what vold actually mounted
(from `/proc/mounts`): `fuseblk ro` is the NTFS read-only case above, and the
write check is then a SKIP, not a FAIL. Making ntfs-3g mounts usable (and the
`mediaprovider_app` getattr denial on `fuseblk` symlinks) belongs to the
SELinux enforcing work, see `SELINUX-ENFORCING.md`.
