# HX83112A panel and touch on the Himax unit: review and test plan

Ticket #237 (part of #87). Written 2026-12-22 with no phone and no build; first
run on 2026-12-27, see the next section.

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
- **Not tried:** more than one finger, blank/unblank and suspend, brightness,
  and Android itself. The unit is a daily-use phone, so only RAM-only images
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

Nothing is flashed or wiped; the next reboot is back on /e/. Say to the owner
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
  the **active slot**, i.e. /e/. That is the timer. No wipe, nothing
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
- no `ds_Himax_firmware.bin` in the ramdisk.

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
   minutes, the phone restarts into /e/ by itself, nothing is written".
   Ask for the OK, a USB cable
   to the host, and which way the phone is booted to fastboot: if adb on
   /e/ is authorised for this host, `adb reboot bootloader` is fine (sets a
   reboot reason, writes no partition); otherwise the owner powers off and
   holds Vol-down + Power. Do not ask for Developer options changes.

### On the phone (T = minutes from the first fastboot command)

| T | Command / action | Capture | Pass | Fail / abort |
|---|---|---|---|---|
| 0:00 | Start the capture before booting: `mainline/acm-capture.sh ~/doha/mainline/logs/hw/himax237a-acm.txt 240 &` | log file | script waits for `/dev/ttyACM0` | - |
| 0:00 | Phone in fastboot: `fastboot getvar securestate; fastboot getvar current-slot` (both read-only; this loader has no `unlocked`) | record the answers | `securestate: flashing_unlocked`; note the slot (A or B), it must be the same after the test | locked: stop, return the phone, nothing was run |
| 0:30 | `fastboot boot ~/doha/mainline/himax-237a.img` | the fastboot output | `Booting OKAY` | `FAILED`: `fastboot reboot` (back on /e/), report. Do not retry with other options |
| 0:35-0:45 | watch the phone and the ACM log | first dmesg | ACM port appears, log starts with kernel boot, init prints `report in 20` | no ACM and a black screen after 60 s: not a failure of the plan, read pstore later |
| ~0:45 | ACM log: `grep doha-variant` | the line | `doha-variant: DS HX83112A panel and touchscreen, from /chosen/mmi,panel_name "..."` (or `msm_drm.dsi_display0`) | `unknown panel ... keeping the DT default Tianma`: **variant selector failed**. Do not wait: abort run a (below), then run b |
| ~0:45 | ACM log: `grep -E 'hx83112a\|panel\|dsi\|drm'` | lines | no `Failed to initialize panel`, no `Panel not on after init`; msm-kmsdrmfb takes over from simplefb; screen shows the init console | any of those: panel finding, keep the log; the touch checks still run |
| ~1:00 | init report (+20 s) in the ACM log: `chosen mmi,panel_name:` and `/proc/cmdline` lines | record both | note whether `msm_drm.dsi_display0=dsi_hx83112a_ds_vid_display:` and `mmi,panel_name` exist (the open risk of this ticket) | - |
| ~1:00 | `grep -E 'spi2|himax|hx83112a|firmware|CRC|IC ID|no HX83112A'` | lines | `IC ID` and `firmware` lines, no `failed to load`, `no HX83112A found`, `code CRC check failed`, `config CRC check failed`, `firmware download failed` | any of those: touch finding; keep log, continue to the screen part |
| ~1:00 | init report `input:` lines | device list | `Himax HX83112A Touchscreen` present; the FocalTech node is not bound | missing: touch not bound |
| 1:00-2:00 | **Ask the owner to tap, hold and swipe on the glass for about 10 s.** The init logs `doha6: touch down/up x=.. y=..` itself (100 lines max); no root or getevent is needed (no adb on this image) | ACM log | x within 0..1079, y within 0..2279, down/up pairs; swipe moves x/y | `doha6: touch: no touchscreen input device`, or no lines while tapping: touch fail |
| ~1:00-1:30 | for image b only, `doha.blanktest` blanks and unblanks 3 times | `blank`/`lcdb` lines, then touch reload lines | panel returns each time; touch reloads firmware (`controller stopped reporting, reloading` is a finding, one reload per unblank is fine) | panel stays black after unblank |
| 3:00 | init reaches `HOLD_SECONDS` (180 s after its start, about 3:15 on the clock), prints `rebooting`, PSCI reset | last ACM lines | phone restarts, shows the /e/ boot, lock screen, ACM capture ends | no restart 60 s after the last log line: abort path below |
| 4:00-5:30 | /e/ is booting; owner unlocks it | - | /e/ boots normally, **no "encryption unsuccessful", no factory reset prompt**, apps and data present | any data or boot problem: stop, tell the owner at once (should be impossible, nothing mounted) |
| after | read pstore from /e/ if the ACM log was short: `adb shell cat /sys/fs/pstore/console-ramoops-0 > ...` (read-only, never `rm`) | full console | same lines as above | - |
| after | `fastboot`/`adb` not needed any more; return the phone | `fastboot getvar current-slot` is not available from /e/: skip, the slot was never touched | - | - |

If image a's selector failed (black screen, or `keeping the DT default
Tianma`), repeat the table with `himax-237b` (forces `ds`). Do this only
while the owner still lends the phone, each boot is about 4 minutes. The
log line to expect: `doha-variant: DS HX83112A panel and touchscreen, from
doha.panel "ds"`.

### Abort paths (none writes anything)

- Any time the phone is in fastboot: `fastboot reboot` (boots the active
  slot, /e/).
- Kernel running, no screen, no ACM: wait for `HOLD_SECONDS` once; if
  nothing after 4 minutes, the owner holds Power about 10-15 s (hard power
  off), then powers on normally: /e/.
- Phone stuck in fastboot after `Booting OKAY` (the Motorola loader resets
  to fastboot when it dislikes the image, boots 1-5): `fastboot reboot`.
- Never as an abort: `fastboot erase`, `fastboot set_active`, `adb root`
  tricks, factory reset, recovery.

### What could write to the phone (audit)

Nothing in this plan. Reviewed: `fastboot boot` (RAM only), `fastboot
getvar` (read-only), `adb reboot bootloader` (reboot reason only), the init
(no block device opened, no mount, writes only to /dev/kmsg, configfs,
`ttyGS0`, its own initramfs; with `FW_MODEM=0` no remoteproc is started).
Residual, not controllable from here: the Motorola boot loader's own
bookkeeping on a `fastboot boot`, and the kernel probing eMMC read-only
(it is in HS200 mode, no mount). The only things in the tree that wipe
userdata are `doha_return.sh` and `doha_timeout.sh`: they are in the Android
product image only and refuse unless the slot suffix is `_b`; this plan
never uses that image.
