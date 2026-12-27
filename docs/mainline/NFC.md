# NFC: NXP PN553 (#235)

## Hardware

From the downstream `trinket-doha-nfc-overlay.dtsi` (`qcom,nq-nci`) and
the vendor `libnfc-nxp.conf` (loads `libpn553_fw.so`):

| what | downstream | mainline |
|---|---|---|
| bus, address | `qupv3_se1_i2c`, 0x28, 1 MHz | `&i2c1`, 0x28, 400 kHz (shared with the AW8695 at 0x5a) |
| IRQ | tlmm 85, level high, pull-up | tlmm 85, `IRQ_TYPE_LEVEL_HIGH`, **pull-down** |
| VEN | tlmm 83 | `enable-gpios` |
| firmware download | tlmm 71 | `firmware-gpios` |
| clock request | tlmm 95 (input; no `qcom,clk-src`) | pin state only, no clock |

Drivers, one per image (Kconfig keeps them apart, both would bind the node):
- plain Linux images (`config-doha.fragment`): upstream `drivers/nfc/nxp-nci`
  (matches the node's `nxp,nxp-nci-i2c`), built in. No character device:
  only the kernel NCI core, `/sys/class/nfc/nfc0` and the `nfc`
  generic-netlink family.
- Android images (`config-android.fragment`): `drivers/nfc/nq-nci.c`
  (patch 0214, matches `nxp,pn553`), the `/dev/nq-nci` that Android's
  NXP HAL wants. See the section below.

Patches: 0210 (DT node and pin states), 0211 (nxp-nci IRQ handling),
0214 (`/dev/nq-nci`).

## IRQ storm (#235, #232)

Images with the first NFC node (branch `nfc-235-step1` and the branches
built on it, e.g. m224j) took **45-50k interrupts a second** on cpu0 from
boot on, plus as many IPIs (AUDIO.md, #224 run14). Master's images
(p302y) had no NFC node and no storm.

Cause: nxp-nci requests its interrupt at probe and leaves it enabled,
but the controller stays off (VEN low) until the NCI core opens it, and
then doesn't drive its IRQ line. The first node copied downstream's
pull-up, so the line read high and the level-high interrupt fired
without end; the handler saw cold mode, logged `Read failed with error
-121` once and returned `IRQ_HANDLED`. Downstream's nq-nci never hit
this: it keeps the IRQ disabled until the device is opened.

Fix, each half enough on its own:
- 0210: `bias-pull-down` on gpio85, so an unpowered or missing
  controller leaves the line low (it reads low with VEN low and the
  reset pull-down on p302y too).
- 0211: request the IRQ with `IRQF_NO_AUTOEN`, enable it in
  `set_mode()` after VEN goes high, disable it (nosync: callers hold
  `info_lock`, which the IRQ thread takes) when going back to cold.
  This also covers a doha built without NFC: the node binds on every
  unit, but nothing enables the interrupt unless userspace powers the
  controller up.

Measured on the test unit (FocalTech/Tianma, XT2019-1, no SIM), 10 s
deltas of `/proc/interrupts`, screen on, logs in
`~/doha/mainline/logs/p235a/nfc-meas.txt` and `p302y-nfc/`:

| image | state | NFC IRQ/s | all IRQ/s |
|---|---|---|---|
| m224j (old node, pull-up) | chip off | 45-50k | ~95k |
| p302y (master, no node) | - | - | 7.2k |
| p235a (0210 + 0211) | chip off after boot | 0 | 5.2k |
| p235a | after `nfc-nl up` (VEN high, NCI up) | 0 (3 IRQs during the up) | 5.4k |
| p235a | after `nfc-nl down` | 0 (1 IRQ during the down) | 5.1k |

`nfc-nl up 0` returned success: the PN553 answered the NCI
CORE_RESET/CORE_INIT exchange, so the chip, bus, address, VEN and IRQ
lines are right on this unit. No `-121` read errors in that boot.
check.sh on p235a: all pass except `cameras` (camera modules aren't in
kernel-only images). Not tested on a doha without NFC or on other
variants; the driver change is what makes those safe.

Image `~/doha/mainline/android/p235a-adbkey`: p302y-adbkey's `boot.img`
repacked with the kernel from branch `nfc-235` (qg-risk-302 + 0210 +
0211, out dir `~/android/doha-mainline-kernel-out-235`), timer 1800 s,
p302y's super images.

## Tool: `mainline/android/nfc-nl.c`

Static aarch64 tool without libc (the image has no nfctool or neard):
`nfc-nl up|down [index]` sends `NFC_CMD_DEV_UP`/`NFC_CMD_DEV_DOWN` over
generic netlink and prints the kernel's answer. Run as root. Build:
`clang --target=aarch64-linux-gnu -O2 -static -nostdlib -ffreestanding
-fno-stack-protector -fuse-ld=lld -o nfc-nl nfc-nl.c` (AOSP's
`prebuilts/clang/host/linux-x86/clang-r596125`).

## Android: `/dev/nq-nci` and the NXP HAL (#235 step 3)

Status 2026-12-22: written, not built, not run. Review fixes (#235
comment 12795) done the same day, also not built.

**Why a kernel shim.** Desk research
(`~/doha/mainline/m5-orchestration/research/nfc-hal-235.md`): Android's
NFC stack needs a HAL that passes raw NCI, and the kernel NCI core can't
give it that. The NFC raw socket only carries data to an activated tag,
not NCI control packets, and there is no upstream character device for
I2C NCI chips. AOSP 17 has no default NFC HAL. LineageOS already builds
NXP's open AIDL HAL (`hardware/nxp/nfc/snxxx`,
`android.hardware.nfc-service.nxp`, the one the 4.14 build ships); it
only needs `/dev/nq-nci`. So patch 0214 adds that device (~440 lines,
`drivers/nfc/nq-nci.c`, `CONFIG_NFC_NQ_NCI`) and the HAL stays unchanged.
Not for upstream.

**Driver** (interface from the HAL's `NfccI2cTransport.{h,cc}` and
`phTmlNfc.cc`):
- `read`: blocks (or `-EAGAIN` with `O_NONBLOCK`, used by the HAL's flush)
  until the IRQ is pending, then one I2C read of the size asked. The HAL
  reads the 3-byte header, then the payload; the line stays high until
  the frame is read, so the re-enabled level interrupt fires again at
  once for the payload. `poll` reports readable while the IRQ is pending
  (the HAL `select()`s with a 2 s timeout before each read).
  Power-off (`NFC_SET_PWR` 0 or the last close) after a power-on wakes a
  blocked reader, which gets `-EIO`, and `poll` then reports
  `EPOLLIN|EPOLLHUP`, so a poll/select reader wakes too: the HAL's
  shutdown joins its reader thread after power-off, so a reader left
  asleep would hang NFC-off. The `-EIO` state exists only between a
  power-off that follows a power-on and the last close. Before the first
  `NFC_SET_PWR` ON a read waits (`-EAGAIN` with `O_NONBLOCK`) and `poll`
  reports nothing: the HAL (`phTmlNfc_Init`) opens the device and starts
  its reader thread before it powers the chip, and `NfccI2cTransport::Read`
  turns any read error into a retry with a growing delay (30..150 ms),
  so `-EIO` there would only spin. Not tested on hardware yet. A VEN reset or a
  download-mode pulse drops a pending frame and wakes the reader too; the
  chip is still powered, so it goes back to waiting. `read(fd, buf, 0)`
  returns 0 without touching the bus.
- `write`: one I2C write, retried once after 110 ms on a NACK (standby
  wake-up, as nxp-nci does). Up to 1024 bytes (largest HAL write: 554).
- ioctls, magic 0xE9: `NFC_SET_PWR` (1) with 0 off, 1 on, 2 download mode
  through a VEN pulse with the firmware line high, 4 firmware line high,
  5 VEN reset, 6 firmware line low; 3 (`ISO_RST`, SN1xx with eSE) is
  `-EINVAL`. `NFC_SET_RESET_READ_PENDING` (4) is a no-op returning 0
  (it orders reads against an eSE; doha has none).
  `NFC_GET_GPIO_STATUS` (5): VEN and firmware line levels, IRQ "unknown".
  `ESE_SET_PWR`/`ESE_GET_PWR` (2, 3): `-ENOTTY`.
- IRQ: requested with `IRQF_NO_AUTOEN`, enabled only while VEN is high,
  masked in the handler until the frame is read (level high). The last
  close powers the chip off (VEN low) and disables the IRQ, so a crashed
  HAL leaves nothing running. While powered the IRQ is a wakeup source
  (`device_init_wakeup()` at probe, `enable_irq_wake()` on power-on,
  `disable_irq_wake()` on power-off, balanced), so a field or an HCE
  reader wakes the phone from s2idle, as with downstream nq-nci.
- Probe: VEN high, `CORE_RESET_CMD`, VEN low. No ACK at 0x28 (a doha
  without NFC) means no `/dev/nq-nci` and one `no NFC controller answers`
  line in dmesg. Probe runs asynchronously (up to ~150 ms with the retry).
  So on Android images the kernel does talk to the chip at probe: the
  comment in patch 0210's DT node ("the driver doesn't talk to the chip
  at probe") holds for nxp-nci on plain Linux images only. 0210 is merged
  and left as is.

**Product** (`device/motorola/amogus_doha_mainline`):
- `android.hardware.nfc-service.nxp` (AIDL INfc V1 + `vendor.nxp.nxpnfc_aidl`),
  `Tag` (shows NDEF tags). The NFC stack (`com.android.nfcservices`)
  is in `base_system.mk` already.
- `libnfc-nci.conf`, `libnfc-nxp.conf`: Motorola's from the 4.14 vendor
  tree (`NXP_NFC_DEV_NODE="/dev/nq-nci"`, RF and clock settings), copied
  at build time, never committed.
- `android.hardware.nfc.xml`, `android.hardware.nfc.hce.xml` in
  `/vendor/etc/permissions/sku_nfc`, read only on a doha with the chip
  (Variants, below). Not the UICC one yet.
- `framework_compatibility_matrix.xml` (new, `DEVICE_FRAMEWORK_COMPATIBILITY_MATRIX_FILE`):
  lists `vendor.nxp.nxpnfc_aidl`, which the HAL's VINTF fragment declares;
  with target level 202604 check_vintf fails otherwise.
- ueventd: `/dev/nq-nci 0660 nfc nfc`; init: `/data/vendor/nfc 0770 nfc nfc`.
- sepolicy: `/dev/nq-nci` is `nfc_device` (hal_nfc may already use it),
  the HAL binary `hal_nfc_default_exec`, `/data/vendor/nfc`
  `nfc_vendor_data_file`, `vendor.nxp.nxpnfc_aidl.INxpNfc/default`
  `hal_nxpnfc_service` (the HAL's `main()` aborts if it can't register it).
- Kernel: `config-android.fragment` turns nxp-nci off and `NFC_NQ_NCI` on.

**Firmware download risk (owner must approve).** The NXP HAL can rewrite
the PN553's flash from an NXP firmware library when versions differ; a
failed or interrupted write can leave the NFC controller in download mode
or dead (NFC only, not the phone). Guards in this product:
- No firmware library is installed (the 4.14 build ships
  `libpn553_fw.so`; we don't copy it). The download step then fails to
  load an image and writes nothing.
- On reading `snxxx` (`Nxp_Features.h`, `CONFIGURE_FEATURELIST_NFCC`), it
  sets no firmware path for `pn553` at all, and it never reads
  `NXP_FW_NAME` (only the old pn8x HAL does), so removing that line from
  the conf would change nothing.
- `NXP_NFCC_RECOVERY_SUPPORT` is not set in Motorola's conf (default 0),
  and the HAL's built-in recovery firmware is for SN100 only.
Never add a `lib*_fw.so` or set `NXP_FW_TYPE`/`persist.vendor.nfc.fw_file_name`
without the owner's go-ahead.
The driver enforces this too: module parameter `nq_nci.allow_fw_dl`
(bool, default 0, read-only at runtime, so set it on the kernel command
line). While it is 0, `NFC_SET_PWR` 2 and 4 (firmware line high) return
`-EPERM` and log once (`firmware download refused`). **Setting it to 1
needs the owner's go-ahead.** Effect on the HAL (read in `snxxx`,
`phNxpNciHal.cc`): the only callers on a healthy chip's boot path are the
FW-version check, which stops earlier because there is no firmware
library ("Image information extraction Failed"), so mode 2 is not
reached; the chip-info read in download mode (`getChipInfoInFwDnldMode`,
used only when the chip answers no version or NCI fails) logs "Enable
Download mode failed" and the open carries on or fails as it would
anyway with a chip that does not answer NCI. So `-EPERM` is not fatal at
boot; not tested on hardware.

**Variants.** Not every doha has the PN553. Feature files in
`/vendor/etc/permissions` are read on every unit, so they can't be
installed there. The 4.14 build picks them by SKU: Motorola's
`init.oem.hw.sh` reads the bootloader's hardware tags and sets
`ro.boot.product.hardware.sku` to `n` or `d`, and the NFC XMLs sit in
`/odm/etc/permissions/sku_n`. SystemConfig (24.0 tree) reads
`<partition>/etc/permissions/sku_<value>` for three properties
(`frameworks/base/services/core/java/com/android/server/SystemConfig.java`,
`VENDOR_SKU_PROPERTY = "ro.boot.product.vendor.sku"` at line 111, read at
lines 750-761 with `Environment.getVendorDirectory()` /etc/permissions):
`ro.boot.product.vendor.sku` (vendor), `ro.boot.product.hardware.sku`
(odm) and `ro.boot.hardware.sku` (product). This product has no odm
partition and no hardware tags on mainline, so:
- the XMLs go to `/vendor/etc/permissions/sku_nfc`;
- `doha_nfc_sku.sh` (own domain `doha_nfc_sku`: a stat of `nfc_device`,
  one vendor property) runs from `init.doha.rc` at `on init` and sets
  `vendor.doha.nfc` to `present` if `/dev/nq-nci` exists, else `absent`.
  The node is the test because 0214 creates it only when the chip ACKs
  `CORE_RESET` at probe. If the probe is deferred (the I2C or GPIO
  controller binds late) the node is not there yet, so the script polls
  for it for up to 2 s (every 0.1 s) before it reports `absent`;
- `on property:vendor.doha.nfc=present` sets
  `ro.boot.product.vendor.sku nfc` (only init and vendor_init may set it,
  `exported_default_prop`).
Timing: 0214 and its I2C, GPIO and pinctrl drivers are built in, so the
probe is over before userspace (async probes are synced before init runs)
and ueventd's coldboot made the node before `on init`. A property action
queued during `on init` runs right after late-init's own actions, before
`post-fs-data` and `zygote-start`, so the SKU is set long before
system_server reads SystemConfig. Without the feature the framework
doesn't start the NFC service; the HAL starts, finds no device and idles.
If a bootloader ever passed `androidboot.product.vendor.sku`, the setprop
fails (read-only) and NFC is hidden: check `getprop
ro.boot.product.vendor.sku` first if NFC is missing. Only the test unit
(XT2019-1, PN553) can be tested; an NFC-less unit is untested.

**Test steps** (next agent; build and phone):
1. Build the kernel with `ANDROID=1`: `do_config` must report nothing for
   the NFC lines (`NFC_NQ_NCI=y`, nxp-nci absent). Build the image;
   check_vintf and sepolicy must pass.
2. Boot: `dmesg | grep -i nq-nci` (no "no NFC controller answers"),
   `ls -lZ /dev/nq-nci` (`nfc nfc`, `nfc_device`), `/proc/interrupts`
   line for the IRQ at 0 with NFC off. `getprop vendor.doha.nfc`
   (`present`), `getprop ro.boot.product.vendor.sku` (`nfc`),
   `pm list features | grep nfc` (`android.hardware.nfc`, `.hce`). To
   check the no-NFC path on the test unit: `fastboot boot` a kernel with
   the PN553 node disabled; the property must read `absent` and
   `pm list features` show no NFC.
3. `ps -A | grep nfc` (HAL and `com.android.nfc`),
   `logcat -b all | grep -iE 'NxpNci|NxpTml|NxpHal|NfcService|avc'`:
   `CORE_RESET`/`CORE_INIT` responses, the chip's firmware version
   (`FW version from device`), and that no download starts
   (`phDnldNfc_LoadFW` "unable to load the library" is the expected
   line if it tries). Stop and ask the owner if a download starts.
4. `cmd nfc enable` (or Settings), `dumpsys nfc`: state on, discovery on.
   IRQ count: rises while polling, back to 0 after `cmd nfc disable`;
   no storm after screen off. `cmd nfc disable` must return promptly
   (reader released with `-EIO`). With NFC on and the screen off, after
   s2idle (`/sys/power/suspend_stats`), a tag or reader at the back must
   wake the phone; `cat /sys/kernel/irq/<n>/wakeup` is `enabled` only
   while NFC is on.
   **What the scripts cover of step 4** (checked 2026-12-23 against
   `nfc-check.sh` and `nfc-tag-check.sh` on master; selftests: `nfc-check.sh
   selftest: 104 passed, 0 failed` (after the #235 review fixes: INCONCLUSIVE rc 3
   for adb loss or an unreadable dmesg, dmesg baseline, restore verified, rc 4 if
   NFC could not be restored), `nfc-tag-check.sh selftest: 45 passed, 0
   failed`; neither script has run the screen-off part on the phone):

   | sub-check | nfc-check.sh | nfc-tag-check.sh | nobody |
   |---|---|---|---|
   | NFC on, `dumpsys nfc` state | reads `mState`, toggles with `svc nfc` (restored on exit) | needs `mState=on`, never toggles | |
   | IRQ count steady with NFC off, and with NFC on (screen on, no tag) | yes, rise <= `NFC_IRQ_MAX` (50) per `NFC_WAIT` (10 s) | no | |
   | no IRQ storm after screen off | no | reads the IRQ before and after the screen-off tag window, prints a rise as "informational", never FAIL | a pass/fail limit on the screen-off IRQ |
   | `cmd nfc disable` returns promptly | `svc nfc disable`, then waits up to 20 s for `mState=off` (`nfc_set`); FAIL "state did not become off" on timeout. Times the state change, not the command's own return | no | a limit on the command's return time |
   | screen-off state is as NfcService expects | no | `mWakefulness=Asleep` and `mScreenState` `OFF_*` | |
   | no tag discovery in ON_LOCKED and screen off | no | yes (logcat `notifyTagDiscovered`), FAIL if seen | |
   | tag discovery in ON_UNLOCKED (log and IRQ rise) | no | yes (needs the owner's tag) | |
   | tag wakes the phone after s2idle | no | partly: after the screen-off window it prints `pm_wakeup_irq` (the last wake IRQ) and whether it is the NFC IRQ, informational; it never suspends (only `KEYCODE_SLEEP`/`WAKEUP` key events) | a real s2idle wake by a reader |
   | `suspend_stats` shows s2idle was entered | no | prints `/sys/power/suspend_stats/{success,fail}` and the debugfs `wakeup_sources` NFC line, informational, no before/after delta | a delta check around a suspend |
   | `irq/<n>/wakeup` is `enabled` only while NFC is on | no | reads it once (NFC on, after the screen-off window) and prints `enabled`/`disabled`/`absent`, informational. With `NFC_TOGGLE=1` (opt-in, backlog 981, desk only, not run on the phone) it then does `svc nfc disable`, waits for `mState=off`, reads it again and `svc nfc enable`s; PASS only for `enabled` then `disabled`, INCONCLUSIVE when the file is absent or `mState` never goes off, FAIL otherwise. NFC is re-enabled on every exit path (EXIT/INT/TERM/HUP trap) | a run on the phone |

   Wakeup reads added by backlog 704 (desk only, not run on the phone):
   they are informational and never FAIL (the `NFC_TOGGLE=1` NFC-off comparison is the one pass/fail part, still unrun on the phone). Still open: a pass/fail on a real s2idle wake. Note also that `nfc-tag-check.sh` expects *no*
   discovery with the screen off (NfcService does not poll then), so a
   tag-wakes-the-phone test needs a card-emulation reader, not a tag; the
   step-4 wording should not be read as promising tag wake.

5. Owner holds a tag to the back: Tag app opens, or `dumpsys nfc` /
   logcat show the tag.
6. Then HCE, power draw, 1 MHz bus.

## The ENXIO retries (#235, backlog 482)

Desk analysis 2026-12-22 of `logs/p1223f-1/logcat-b1.txt`, patch 0214
(`nq-nci.c`) and the HAL in `hardware/nxp/nfc/snxxx/halimpl`. No phone,
nothing built.

**What the log shows.** The HAL opens `/dev/nq-nci` at 45.943 s and writes
at 45.944. Then `NxpTml: Write errno : 6` (ENXIO) comes four times per HAL
write (46.083, .217, .347, .475: each about 130 ms apart, the HAL's
`Retry 0x1..0x3` plus the final failure), then `write_unlocked failed -
NFCC Maybe in Standby Mode - Retry`, six rounds, 24 NACKs in all, until
49.058 s. Then the HAL gives up on the write and runs `NfccReset` (VEN
1, 0, 1, with 100 ms between): the next write at 49.563 succeeds and
`CORE_RESET_RSP`, `CORE_INIT_RSP` and `FW Version: 11.41.1d` follow. So
the chip is unreachable for 3.1 s, not for one write.

**Cause: the HAL writes while VEN is low.** It is not the standby wake-up
NACK. Order in `phNxpNciHal_MinOpen` (first open after boot only,
`gsIsFirstHalMinOpen`): `phTmlNfc_Read` (reader thread), then
`phNxpNciHal_CheckAndHandleFwTearDown()`, whose
`phNxpNciHal_getChipInfoInFwDnldMode()` writes the download-mode
`DL_GET_VERSION` frame (`00 04 F1 ...`). `phTmlNfc_e_EnableVen` (the
only `NFC_SET_PWR` ON) comes after that, and only does anything for
`chipType < sn100u`. The driver leaves VEN low: `nq_nci_detect()` ends
with it low, `nq_nci_open()` does not raise it, and only
`NFC_SET_PWR` raises it. With VEN low the PN553 is off and never ACKs
0x28, so each `i2c_master_send` fails with ENXIO. The driver's single
110-120 ms retry (`nq_nci_write`) cannot help; it only makes each HAL
attempt 130 ms instead of a few ms. The HAL's own retry loop is capped
(6 rounds x (3 retries + 1), 10 ms between rounds, patched for doha), then
its reset path powers the chip. The HAL calls this "Standby Mode", but a
standby wake-up NACK lasts a few ms and is answered by the next write; this
one never is.

**Normal?** Not for PN5xx with a power-holding driver, and the stock log
(`logs/lineage-modem-ref/logcat-boot.txt`) has none of it, because the
downstream `nqx` driver has VEN high from probe: the same first get-chip-info
frame is accepted (the NCI-mode chip does not answer a download-mode frame:
`Timer Expired`, `Get Chip Info Failed`), and then the same `NfccReset`
runs. The one NACK stock does show is `Write errno : 5` (EIO, not ENXIO) on
the first write after that VEN pulse, and the HAL's 10 ms retry takes
it (26.317 to 26.330 s). So the stock driver does not hide a NACK; the
sequence differs because VEN is already up.

**Harmful?** Not for function: after the reset the chip answers and the
HAL initialises (p1223f-1). It costs about 3 s of HAL start (first boot
open only; later `MinOpen`s skip the tear-down check), keeps the HAL's
writer thread busy, and logs 62-68 `NxpTml` error lines. The `abort()`
in `write_unlocked`'s give-up path (doha HAL patch) is only taken with
`p_rx_data` set and a stack callback registered; not reached here, but
a retry loop that ends is not a design to rely on.

**Fix 1 is now patch 0228** (`NFC: nq-nci: fail writes at once while VEN
is low`, Refs #235; compiles with W=1 without warnings; **needs an image
test**, not run). It reads VEN with `gpiod_get_value_cansleep(nq->gpiod_en)`
under `write_lock` and returns `-ENXIO` with a `dev_dbg`; with VEN high the
retry is unchanged. Expected on the image: the first successful write moves
from about 3 s to well under 1 s after the open (check as below).

**Candidate fix (as analysed; 1 is 0228, 2 not applied).** Both
are in `nq_nci_write()`/`nq_nci_open()` of 0214:
1. In `nq_nci_write()`, if VEN is low (`!nq->powered`), return `-ENXIO`
   at once without the 110 ms sleep and second send. A powered chip
   still gets the retry for the real standby wake-up. The HAL then
   burns its 24 attempts in about 0.3 s instead of 3.1 s. Smallest
   change; the get-chip-info and reset path stays as it is.
2. Or match the downstream driver: raise VEN (FW low) in
   `nq_nci_open()` on the first open and drop it on the last close
   (already the case). Then the first frame is accepted and times out as
   on stock; the HAL reset follows. Not clearly faster (stock waits for
   the response timer) and it changes what `powered`, the IRQ and
   `stopped` mean before the first `NFC_SET_PWR`, so 1 is preferred.
Check on the image: `grep -c 'Write errno : 6'` in a boot logcat drops
from 24 to at most a few, the first successful write is under 1 s after
the open, and a tag read still works (section 32 table).

## Left

- Step 3 above: build, boot, tag read.
- PN553 firmware: the chip runs what's in its flash; neither nxp-nci's nor
  the HAL's download path was tried (and the HAL's is blocked, above).
- The SKU path for dohas without NFC is written but untested.
- The bus runs at 400 kHz, downstream at 1 MHz.
