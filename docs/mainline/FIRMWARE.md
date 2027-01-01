# Vendor firmware for the mainline images (#259, part of #87)

The mainline kernel boots the Moto G8 Plus's DSPs, modem, GPU, touch, amps
and radios from the phone's own vendor firmware. None of it is committed to
this repo and none of it is meant to be published.

There are two routes:

- **The Android image** (`mainline/android/build.sh`) reads the large firmware at
  run time from the phone's own partitions, since #1091. A build needs no
  partition image. Next section.
- **The kernel-only test images** (`mainline/build.sh`, our own init in RAM, no
  Android) mount nothing and keep copies in their initramfs: `extract.sh` and
  `stage-firmware.sh`, further down.

## The Android image: the phone's own partitions (#1091)

**Works on the test unit** (p1262, 2027-01-01, firmware 4-1-7, no SIM): every
driver loads, modem, ADSP, Wi-Fi, Bluetooth, sensors, video, GPU and both cameras
work, and the modem came back after 3 of 3 restarts. Not tried: calls and mobile
data, another firmware version, another phone. Results and logs:
`~/doha/mainline/logs/p1262-first/RESULTS.md`.

### What was in the image, and where it comes from now

Every file in `/vendor/firmware` of p1261, compared by sha256 (2027-01-01;
`s5k2x5.bin` came later that day and is not in the counts):

| Files | Count | MB | Same as | Now |
|---|---|---|---|---|
| modem (`modem.*`, `mcfg_*`, `mbn_*`, `modem*.jsn`) | 37 | 60.8 | `modem:/image/`, same names | mounted |
| `adsp.*` | 29 | 15.2 | `modem:/image/` | mounted |
| `wlanmdsp.mbn` | 1 | 3.7 | `modem:/image/` | mounted |
| `venus.*`, `ipa_fws.*`, `a610_zap.*` | 16 | 1.0 | `modem:/image/` | mounted |
| `qca/cm*` | 6 | 0.07 | `bluetooth:/image/` | mounted |
| `board-2.bin` | 1 | 0.03 | made from `modem:/image/bdwlan_doha_ipa.bin` | mounted, as `board.bin` |
| touch (2), vibrator, speaker (4), `a630_sqe.fw` | 8 | 0.31 | the vendor trees `amogus_doha` and `amogus` | in the image |
| front camera (`s5k2x5.bin`) | 1 | 0.01 | made from the camera library in the vendor tree `amogus`, see below | in the image |
| `firmware-5.bin` | 1 | 0.00006 | linux-firmware | in the image |
| `regulatory.db`, `.p7s` | 2 | 0.007 | wireless-regdb | in the image |

So 90 of the 101 files (80.7 of 81.0 MB) leave the image, and the copies of
IPA, Venus and Bluetooth in the boot ramdisk too. Nothing came from `dsp`: it
holds libraries the DSPs load by themselves in Motorola's system. It is mounted
because the regular build does.

**What stays in the image:** the last four rows. The touch files and
`regulatory.db` are in the boot ramdisk as well, because those built-in drivers
ask at 1 to 2 s. Recovery needs nothing else: it has touch, and no modem, Wi-Fi,
Bluetooth, GPU or video.

### How it works

As the regular LineageOS build does it, as far as mainline can:

1. `/vendor/etc/fstab.doha` mounts `modem`, `bluetooth` and `dsp` of the running
   slot, read only, on `/vendor/firmware_mnt`, `/vendor/bt_firmware` and
   `/vendor/dsp`, with the regular build's options and SELinux types
   (`firmware_file`, `bt_firmware_file`, `adsprpcd_file`). `mount_all --early` in
   `on fs` does it, about 9 s after the start.
2. Three links in `/vendor/firmware` lead the drivers there:
   `qcom/sm6125/motorola/doha` to `/vendor/firmware_mnt/image`, `qca` to
   `/vendor/bt_firmware/image`, and `ath10k/WCN3990/hw1.0/board.bin` to
   `/vendor/firmware_mnt/image/bdwlan_doha_ipa.bin`. The kernel opens firmware
   from init's root, where the mounts are (`kernel_read_file_from_path_initns`),
   and follows links. ath10k takes `board.bin` when there is no `board-2.bin`.
   `tqftpserv` opens the same paths.
3. IPA, Venus and Bluetooth (`hci_uart`) ask for their files when they start.
   They are modules in the Android kernel, and `vendor.doha_firmware`
   (`/vendor/bin/doha-firmware`) loads them right after the mounts: IPA first,
   then Venus and Bluetooth in a second service, `vendor.doha_fw_late`. The
   modem waits for IPA only, so a video or Bluetooth driver that hangs can't
   take the modem along. All other drivers ask later:

   | Driver | Asks (p1261) |
   |---|---|
   | IPA, Venus, Bluetooth | 1.2, 2.6 and 3.6 s: too early, so modules now |
   | mounts | 8.8 s |
   | ADSP | 9.1 s, started by `doha-audio-init` on `post-fs` |
   | GPU | 16.0 s |
   | modem | 16.5 s, started by `rmtfs` |
   | Wi-Fi | 19.0 s, once the modem runs |

Why modules, and not one of these:

- *Let them fail and bind them again later:* a failed IPA or Venus probe leaves
  clocks on, which costs deep sleep.
- *Copies in the ramdisk, as before:* then the image keeps Motorola's files, of
  one version, next to the partition's.
- *Firmware fallback through ueventd:* holds up the boot for each built-in
  driver that asks early (60 s each), and changes what the others do.

### Differences from the regular build

| Regular build | Mainline | Why |
|---|---|---|
| `/dev/block/bootdevice/by-name/` in the fstab | `/dev/block/by-name/` | `bootdevice` is a link that doesn't last on a mainline kernel |
| drivers ask for bare names, `ueventd` and `firmware_class` look in both places | links | the mainline drivers ask for upstream's names, and the kernel has one extra search path |
| IPA started by `ipastart` after the mounts; Bluetooth and video by user space | modules | the mainline drivers ask when they start |
| touch and `regulatory.db` only in `/vendor` | also in the boot ramdisk | those drivers are built in and ask before `/vendor` is there |
| `cs35l41-dsp1-*` in `/vendor/firmware` | `cirrus/cs35l41-dsp1-spk-prot-doha-*` | the names the mainline driver asks for, and the plain ones are avoided on purpose (`AUDIO.md`) |
| no `firmware-5.bin`, `regulatory.db` | in the image | ath10k and cfg80211 need them; open data |
| `/vendor/fsg` in the fstab | `/mnt/vendor/fsg`, by `doha-modem.rc` | older choice: only after `doha-partition-ro` has made the EFS partitions read only |
| mount points from `firmware_folders` | `doha_firmware_folders` | that module needs `PRODUCT_PLATFORM_MOT`, which brings the closed drivers' makefiles |

`a630_sqe.fw`, the touch files and the vibrator's are where the regular build
has them. The touch drivers' `firmware-name` lost its directory for that (kernel
patch 0306).

### The front camera's file: `s5k2x5.bin`

The front sensor (Samsung S5K2X5) gives no picture without 10752 bytes of
Samsung's code, which the driver sends to the sensor's memory at each start
(`CAMERA.md` 3.9). The owner wants that code out of our sources (2027-01-01),
so it is a firmware file, the ninth from the vendor trees. It differs from the
other eight in one way: there is no such file in Motorola's system.

- **Where it comes from:** the regular build's camera library for this sensor,
  `vendor/motorola/amogus/proprietary/vendor/lib/libmmcamera_mot_s5k2x5sp.so`,
  which has the code inside its list of register writes. `build.sh sync` runs
  `mainline/android/camera/s5k2x5-fw.py` on it and puts the result in
  `$TREE/device/motorola/amogus_doha_mainline-firmware/camera/`; `device.mk`
  installs it as `/vendor/firmware/s5k2x5.bin`, with the same label and mode as
  the others. Nothing new is downloaded and no source was added.
- **The four blocks** are found by the writes that set their address, and each
  must have the sha256 in the script. Those are the checksums of the code that
  was seen on the phone's I2C bus, so the file holds exactly what the driver had
  in its table before. Another version of the library stops the build.
- **The third block** (1144 bytes) didn't show up in a first search, because the
  library cuts its list into arrays: 154 bytes are at the end of one, the other
  990 at the start of the next. Together they are the recorded block, bit for bit.
- **Format** (ours): `S5K2X5FW`, the size and the CRC-32 of the code (big
  endian, 4 bytes each), then the code in the order of sending. 10768 bytes.
- **The driver** asks for it at the first stream after it loads, checks size and
  checksum, and keeps it in memory. Not when it loads: a front sensor that
  doesn't probe would keep CAMSS from making its media graph, and the rear camera
  would be gone too.

The rear sensor's code (1260 bytes) isn't needed, so it has no file.

### When something is missing

`doha-firmware` checks the mounts and the files and writes one line to the
kernel log for each problem. It never stops the boot, and only what needs the
file is lost:

    adb shell dmesg | grep doha-firmware

- `FAILED: modem_b is not mounted on /vendor/firmware_mnt: ...`
- `FAILED: no video codec: venus.b03 not in /vendor/firmware_mnt/image`. IPA and
  Venus are then not loaded at all (see above).
- `WARNING: modem_b has firmware '...', this image was tested with '...'`, from the
  partition's `Ver_Info.txt`. It goes on.

Without a good `s5k2x5.bin` only the front camera is lost: starting it gives an
error, before the sensor gets power, and the next start looks for the file again.
In `dmesg`: `no s5k2x5.bin, the sensor can't stream: -2`, or `s5k2x5.bin is not
valid, ...`. Seen on the phone with an empty file (p1263, 2027-01-01): the camera app shows
a black preview and no message. A file with wrong contents was only tried on the PC.

A partition that can't be mounted is skipped by `mount_all --early`, with a line
of its own; that never asks for recovery or a wipe. The partitions stay mounted,
so the files are there after a modem restart and a suspend. The sideload package
refuses a phone whose `modem`, `bluetooth` or `dsp` is not the tested version
(`PACKAGING.md` 8.6).

### Sources

Kernel 7.4 (`drivers/base/firmware_loader/main.c`, `fs/kernel_read_file.c`, the
drivers), `system/fs/fs_mgr`, `device/motorola/amogus/rootdir/fstab.qcom`,
`device/qcom/sepolicy-legacy-um`. Web:
[kernel: firmware search paths](https://docs.kernel.org/driver-api/firmware/fw_search_path.html),
[postmarketOS: msm-firmware-loader](https://gitlab.com/postmarketOS/pmaports/-/merge_requests/2431)
(the same idea: mount the phone's partitions read only and link to them),
[IPA: no ramdisk support for its firmware](https://lore.kernel.org/netdev/20210926065529.25956-1-shawn.guo@linaro.org/),
[ath10k: WCN3990 and board.bin](https://lore.kernel.org/ath10k/20240130-wcn3990-board-fw-v1-0-738f7c19a8c8@linaro.org/)
(older kernels ignored `board.bin` on this chip; 7.4 has the sizes and takes it).
Nothing was found about Android on a mainline kernel doing this.

## Extracting it: `mainline/firmware/extract.sh`

```
mainline/firmware/extract.sh --out ~/fw-stage \
    --vendor /path/to/vendor            `# mounted /vendor, or a LineageOS proprietary/vendor tree; repeatable` \
    --modem  /path/to/firmware_mnt      `# the modem partition: dir with image/, or a raw ext4 image (.zst ok)` \
    --bt     /path/to/bt_firmware       `# the bluetooth partition, same forms`
```

`--vendor`, `--modem` and `--bt` are all needed: leaving one out counts every
file of its section as missing (exit 1) unless you pass `--skip-vendor`,
`--skip-modem` or `--skip-bt` on purpose (`--skip-modem` also drops the
linux-firmware files that belong to it).

- Reads only: directories, or raw ext4 images through `debugfs` (no mount, no
  write). Never touches a phone; get the files off it yourself (a mounted
  `/vendor`, `/vendor/firmware_mnt`, `/vendor/bt_firmware`, or partition dumps
  as in `~/doha/backup-*/`). Sparse images (magic `3aff26ed`) are detected
  and refused: run `simg2img` first. Paths must not contain a newline or a
  double quote.
- A `.zst` image is decompressed to `${TMPDIR:-/tmp}` (the modem partition
  needs about 190 MB, bluetooth under 1 MB) and removed again on exit, also on
  failure. `zstd`/`xz` are only required when a source or linux-firmware file
  is compressed; `debugfs` (e2fsprogs) only for image sources; `python3` with
  `--modem`.
- No network. Refuses to run as root (`ALLOW_ROOT=1` overrides).
- `--out` must be empty. It gets the image's `/vendor/firmware` layout plus
  `MANIFEST.tsv` (sha256, size, staged path, source path, class, use,
  licence note). Class `P` = proprietary, extract only; `LF` = proprietary on
  the phone but linux-firmware ships a same-purpose file; `O` = open.
- Exits 1 when a file is missing (`--allow-missing` stages the rest), 2 on a
  bad argument, source path or missing tool (nothing is created then). The
  linux-firmware files are decompressed to a scratch file and checked (magic
  of `firmware-5.bin`, `regulatory.db`, DER header of `.p7s`) before they are
  moved into place; an empty or wrong file counts as missing.
- Not extracted by it, because they are per phone and personal: the EFS
  copies (IMEI) and the sensor registry (factory calibration). Those stay in
  `stage-firmware.sh`, which reads them from the phone's own partition images.

Relation to `stage-firmware.sh` (the build-time consumer, which writes the
initramfs `cpio.list`): since 2026-12-15 it no longer reads the modem and
bluetooth partition images or the vendor tree itself. It runs `extract.sh`
(`--vendor $VENDOR/amogus_doha --vendor $VENDOR/amogus`, `--modem
$MODEM_IMG`, `--bt $BT_IMG`, `--linux-firmware $LINUX_FIRMWARE`) into a
scratch dir under `${TMPDIR:-/tmp}`, or reuses one you made (`FW_STAGE=DIR`,
needs the `COMPLETE` marker extract.sh writes after a finished run; the
script prints its source labels, and `MODEM_IMG`/`BT_IMG`/`VENDOR` are then
ignored), and copies the subset the images use, selected by the same
`FW_DSP`/`FW_MODEM`/`FW_BT`/`FW_WIFI`/`FW_TATEST` switches. Only the EFS
copies and the sensor registry, which are per phone, are still read from the
partition images by `stage-firmware.sh`. Checked 2026-12-15 on the test
unit's backup: three configurations (default with EFS and sensors; Android's
`FW_SENSORS=0 FW_EFS=0 REGDB_DIR=...`; `FW_DSP=0 FW_BT=0 FW_MODEM=0
FW_TATEST=1`) give file trees, directory lists and `cpio.list` identical
(sha256) to the previous direct-read script. Not copied although
`extract.sh` stages them, because no image consumer uses them:
`cs35l41-*`, `cs48l32-*` (DSP firmware loading is off), `aw8695_haptic_doha.bin`
(device.mk takes it from the vendor tree) and `regulatory.db(.p7s)` (the
images take wireless-regdb's copy through `REGDB_DIR`, not linux-firmware's).
The old `ATH10K_FW5` variable is replaced by `LINUX_FIRMWARE` (a directory).

## Files

Sources: V = `/vendor/firmware` (LineageOS `amogus_doha` / `amogus` proprietary
tree), M = modem partition `/image`, B = bluetooth partition `/image`, LF =
linux-firmware on the host. "Variants" = hardware differences between G8 Plus
units.

| File(s) | Use (ticket) | Source | Licence / redistribution | Variants |
|---|---|---|---|---|
| `focaltech-ft8719-a0-0000-doha.bin` | touch, FocalTech (TOUCH.md, #13) | V | Motorola proprietary, no | Tianma panel units only; both touch files are staged for every unit |
| `ds_Himax_firmware.bin` | touch, Himax (TOUCH.md) | V | Motorola proprietary, no | Himax panel units only |
| `aw8695_haptic_doha.bin` | haptics (#234) | V | Awinic/Motorola proprietary, no | none known |
| `cs35l41-dsp1-prot.wmfw` (32876 B, sha256 `d9e3deee...013446`) | amp DSP firmware, stock name. Loader asks for it as `cirrus/cs35l41-dsp1-spk-prot-doha-{spk,rcv}.wmfw`, then `...-doha.wmfw`, then `cirrus/cs35l41-dsp1-spk-prot.wmfw`, then `cs35l41-dsp1-spk-prot.wmfw` (#155, #366; wm_adsp naming, checked 2026-12-22 in rebase-74-all). The product installs none of them (no cs35l41 line in device.mk); `doha_spk_prot.sh` expects `/vendor/firmware/cirrus/cs35l41-dsp1-spk-prot-doha{,-spk,-rcv}.wmfw` | V | Cirrus Logic tuning for this phone, no. linux-firmware has `cirrus/cs35l41-dsp1-spk-prot-*` for other laptops, not doha's | none known |
| `cs35l41-dsp1-spk-prot.bin` (4260 B, `cef453bb...1d09a`), `cs35l41-dsp1-rcv-prot.bin` (4260 B, `a45986f8...6acd6`) | tuning, to be installed as `cirrus/cs35l41-dsp1-spk-prot-doha-{spk,rcv}.bin` (not the stock names: a suffixed wmfw takes only the suffixed bin). Not installed by the product yet | V | same, no | none known |
| `cs35l41-dsp1-diag.wmfw` (31360 B, `71dbf0c1...fee5e3`), `cs35l41-dsp1-{spk,rcv}-cali.bin` (1020 B each, `e4512064...48de`, `905a1cfc...3216`) | diagnostic and calibration firmware; the kernel never requests these names, so nothing loads them | V | same, no | none known |
| `s5k2x5.bin` (10768 B, sha256 `0b9733c2...65768c`) | front camera, code for the sensor's own processor (#87) | made by `mainline/android/camera/s5k2x5-fw.py` from `/vendor/lib/libmmcamera_mot_s5k2x5sp.so` (V's tree). Android image only: `extract.sh` doesn't make it, as the kernel-only images read the sensor's ID and never stream | Samsung, no | front sensor checked on XT2019-1 only |
| `cs48l32-dsp1-aox.wmfw` | codec always-on DSP (#155) | V | Cirrus proprietary, no | none known |
| `qcom/a630_sqe.fw` | A610 GPU command-processor microcode (#180) | V | Qualcomm. linux-firmware 20260319 (`linux-firmware-qualcomm-graphics` copyright, `qcom/*`) carries it under Redistributable-qcom (LICENSE.qcom): binary-only redistribution, only with Qualcomm chipsets, the agreement's `.txt` must travel with it, and the name and marks may not be used. Its sha256 differs from Motorola's; untested on doha. A candidate only | none |
| `qcom/sm6125/motorola/doha/a610_zap.{mdt,b00-b02}` | GPU zap shader, secure GPU start (#180) | M | Qualcomm/Motorola, signed for this phone, no. linux-firmware has zaps for other SoCs only | none known |
| `.../adsp.{mdt,b00-b27}` | ADSP: audio, sensors (#155, #156) | M | Qualcomm/Motorola, signed, no. linux-firmware's sm8250 adsp is another SoC | none known |
| `.../cdsp.{mdt,b00-b10}` | CDSP (#87) | M | same, no | none known |
| `.../modem.{mdt,b00-b29}` | modem MPSS (#150, MODEM.md) | M | same, no | firmware differs per regional ROM build (reteu here); carrier configs follow it |
| `.../ipa_fws.{mdt,b00-b04}` | IPA GSI firmware (#197) | M | same, no | none known |
| `.../venus.{mdt,b00-b04}` | video codec (#223, VIDEO.md) | M | Qualcomm, signed for this phone, no. linux-firmware's `qcom/venus-5.4` is signed for other SoCs (sc7180) and will not load here | none known |
| `.../mcfg_hw.mbn`, `mcfg_sw.mbn`, `mbn_{hw,sw}.{txt,dig}`, `modemr.jsn`, `modemuw.jsn` | modem carrier config, served by tqftpserv (#150) | M | Qualcomm/Motorola, no | follow the ROM region (SIM carrier profiles) |
| `.../wlanmdsp.mbn` | WLAN firmware running on the modem (#151) | M | Qualcomm/Motorola, signed, no. linux-firmware's wlanmdsp.mbn are other boards | must match the modem firmware |
| `ath10k/WCN3990/hw1.0/board-2.bin` | Wi-Fi calibration, built by `ath10k-board2.py` from `bdwlan_doha_ipa.bin` (#151, WIFI.md) | M | Qualcomm/Motorola factory data, no. The wrapper is our script, but the data inside is theirs | regional `bdwlan_doha_{Argentina,Brazil,India}.bin` exist; only `_ipa` is staged. Open question: which variants need which |
| `ath10k/WCN3990/hw1.0/firmware-5.bin` | ath10k interface/feature flags, no code (#151) | LF | LICENSE.QualcommAtheros_ath10k (Redistributable-QualcommAtheros_ath10k, linux-firmware 20260319 `linux-firmware-qualcomm-wireless` copyright, `ath10k/*`): "Reproduction and redistribution in binary form, without modification, for use solely in conjunction with a Qualcomm Atheros, Inc. chipset, is permitted" with the notice kept and no endorsement use. Checked against the copyright file; WHENCE not installed | none |
| `regulatory.db`, `.p7s` | cfg80211 regulatory data (#186) | LF | wireless-regdb 20260319 copyright (`/usr/share/doc/wireless-regdb`), ISC: "Permission to use, copy, modify, and/or distribute this software for any purpose with or without fee is hereby granted, provided that the above copyright notice and this permission notice appear in all copies." | none |
| `qca/cmbtfw{10,11,12}.tlv`, `cmnv{10,11,12}.bin` | WCN3950 Bluetooth patch and NVM; 12 is the one doha loads (#152, BLUETOOTH.md) | B | Qualcomm. linux-firmware 20260319 (`linux-firmware-qualcomm-wireless` copyright lists `qca/cmbtfw12.tlv`, `cmnv12.bin` under Redistributable-qcom, the same QTI agreement as `a630_sqe.fw`: binary only, Qualcomm chipsets only, agreement `.txt` kept). They differ from Motorola's (checked 2026-12-14); a candidate only, untested on doha. All `cm*` are staged so another ROM revision finds its own | other WCN3950 ROM revisions |
| `fpctzapp.*`, `cmnlib.*` (only `--tatest`) | FPC fingerprint trusted app, QSEE library, for the kernel TA load test (#130) | M | Fingerprint Cards/Qualcomm proprietary, no | FPC sensor units; other sensors use other TAs |

Counts of the 114 files from the test unit's backup (XT2019-1 reteu; all
three source flags, no `--tatest`; `--tatest` adds the FPC and cmnlib files):
104 proprietary-extract files (class `P`), 7 with a linux-firmware
counterpart that differs (`LF`: `a630_sqe.fw` and the six `cm*` files), 3
open (`O`).

## Licence position

- Everything with class `P` is Qualcomm, Motorola, Cirrus or Awinic
  proprietary, signed for this phone family, and not covered by a
  redistribution licence. This repo never contains it and a mainline image
  built with it must not be published. The only supported route for other
  owners is extraction from their own phone with `extract.sh`.
- Only `firmware-5.bin`, `regulatory.db` and the two linux-firmware-equivalent
  classes (`a630_sqe.fw`, `cm*`) could possibly be shipped; the last two are
  candidates only. The equivalents are different builds from Motorola's, so
  they would need a test on the phone first.
- The licence names above (LICENSE.qcom, LICENSE.QualcommAtheros_ath10k, ISC)
  were checked on 2026-12-22 against the Debian copyright files of
  linux-firmware 20260319 and wireless-regdb (the `Files:` stanzas for each
  path). WHENCE is not installed on this host, so the upstream WHENCE text is
  still unchecked. Recheck WHENCE in the current linux-firmware tree before
  anything is bundled.

## Decision (owner, 2026-12-15): extract only

Nothing is bundled: every firmware file, including the ones that could be
redistributed, comes out of the phone's own partitions (and the host's
linux-firmware for the open files) at build time. No firmware is committed
or published.

Since #1091 the Android image reads the modem, bluetooth and dsp files from the
phone it runs on, at run time. It still holds Motorola's small files from the vendor
tree (touch, vibrator, speaker, GPU microcode) and Samsung's code for the front
camera, so this rule and "never publish
an image" still apply. Whether such an image may be published is the owner's
decision and not part of #1091.

## Open questions (settled)

1. (Decided 2026-12-15, see above: extract only, nothing bundled.)
2. ~~Is "extract from your own phone" acceptable for the release instructions?~~ Decided 2026-12-15 together
   with item 1 (extract only, nothing bundled); the "owner" label was the orchestrator's (decided
   orchestrator, 2026-12-25, #257).
3. ~~Wi-Fi board data for non-`ipa` regional variants.~~ Answered by `WIFI.md` (`board-2.bin`): the four doha
   files (`_ipa`, `_Argentina`, `_Brazil`, `_India`) are byte-identical, so the region makes no difference
   (decided orchestrator, 2026-12-25, #257). Remaining limit: the byte-identity was read from one unit's
   modem partition; a unit of another region was never checked.
