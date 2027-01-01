# Packaging and updates for the mainline image (#257)

Design note, desk work (2026-12-18): nothing was run, built or flashed.
Part of #87. Sources: `mainline/android/build.sh`, `container-build.sh`,
`test-boot.sh`, `device/motorola/amogus_doha_mainline/` (BoardConfig.mk,
device.mk, lineage_amogus_doha_mainline.mk), a finished image folder's
`misc_info.txt` (`~/doha/mainline/android/p1221k-enforcing-adbkey`),
`docs/OTA-UPDATES.md`, `docs/mainline/FIRMWARE.md`, and the plan for starting
mainline from slot B (#252, research note `boot-252.md`). An earlier draft,
`packaging-257.md` in the research folder, is superseded by this note where
they differ (it says `ro.build.ab_update` is off; the build has
`ab_update=true`, see below).

**Section 8 (2026-12-31)** adds a fourth route that does work on paper and on
the PC: a sideload package with its own installer script instead of an A/B
payload. It replaces the expectations of section 3(b).

Labels: **[C]** read in code or build output, **[D]** read in a doc or
ticket, **[?]** unknown, needs a test. Anything touching vbmeta flags, the
GPT or anti-rollback is marked **RISKY (owner decision)**.

## 1. What an image consists of today

`mainline/android/build.sh build` runs `container-build.sh` in container
`doha-mainline-build`: `breakfast amogus_doha_mainline userdebug`, then
`m bootimage target-files-package` [C]. Product `lineage_amogus_doha_mainline`,
`PRODUCT_DEVICE := amogus_doha_mainline` (not `amogus_doha`) [C]. The
target-files zip ends up in
`out/target/product/amogus_doha_mainline/obj/PACKAGING/target_files_intermediates/lineage_amogus_doha_mainline-target_files*.zip`;
the script runs `build_super_image.py` on it and copies to
`~/doha/mainline/android/<name>/`: [C]

| File | Written to | Notes |
|---|---|---|
| `boot.img` | `boot_b` (planned, #252); today only `fastboot boot` | header v2, kernel `Image.gz-dtb` + DTB, ramdisk with first-stage init, 64 MiB partition. **The ramdisk carries firmware** (touch, regulatory.db; until p1261 also qca, IPA, Venus) [D: FIRMWARE.md] |
| `super_system.img` | `system_b` | retrofit dynamic partitions: LP metadata at the start of `system_<slot>`; holds system, system_ext, product (ext4 with free space since #1093, EROFS up to p1261) and vendor (EROFS) (3854565376 B group in a 3858759680 B super). Up to p1261 about 1.4 GB (sparse) |
| `super_vendor.img` | `vendor_b` | the second block device of the retrofit super. Up to p1261 40 bytes (empty); since #1093 the partitions don't fit in `system_b` alone, so it holds data and must be flashed |
| `SHA256SUMS`, `misc_info.txt`, `dynamic_partitions_info.txt`, `system-build.prop` | not flashed | |

Not produced: `dtbo`, `vbmeta`, recovery (`TARGET_NO_RECOVERY`), an OTA zip.
`BOARD_AVB_ENABLE := false`: the images carry no vbmeta and no dm-verity [C].
`misc_info.txt` already says `ab_update=true`, `dynamic_partition_retrofit=true`,
`build_retrofit_dynamic_partitions_ota_package=true` and `device.mk` sets
`AB_OTA_UPDATER` with `AB_OTA_PARTITIONS := boot system system_ext product vendor`,
and ships `update_engine`, `update_engine_sideload`, `update_verifier` and the
qti boot HAL [C]. So the product is already an A/B product on paper; no
payload has ever been built from it [?].

Test flow today (`test-boot.sh run`): `fastboot erase userdata`, `flash
system_b super_system.img`, `flash vendor_b super_vendor.img`, `fastboot boot
boot.img` (RAM, slot A stays active, cmdline `androidboot.slot_suffix=_b`);
`restart` repeats the RAM boot keeping `/data`; `back` erases userdata and
returns to A [C, D #252].

## 2. What a user needs to install it

**Preconditions (not ours to automate):** unlocked bootloader; LineageOS
(or stock) on slot A as the way back; a PC with fastboot; battery 80 % or
more; all firmware partitions of A and B equal (LineageOS warns that a
mismatch can hard-brick on slot switch [D, boot-252.md]; the installer must
compare and refuse). Variants: one package for all panels, fingerprint
sensors, XT2019-1/-2 is plausible (boot-252.md: the mechanism is stock), but
only the FocalTech/FPC/XT2019-1 unit is tested; the Himax panel path is
unproven (#237).

**Partition set, all slot B:** `boot_b`, `system_b` (super + LP metadata),
`vendor_b`, then userdata erased. Nothing in slot A, no GPT layout change, no
`vbmeta`, `dtbo`, firmware or EFS partitions written [D, boot-252.md "Not in
this plan"]. `dtbo_b` and `vbmeta_b` stay what LineageOS 24.0 wrote there
(identical files, `dtbo` c3f88f0e..., `vbmeta_b` with verification disabled)
[D, to be rechecked on the phone, boot-252 step 1].

**Which slot / coexistence (#252 plan):** mainline lives in B, LineageOS in A.
They cannot share `/data` (FBE/checkpoint state mainline leaves behind makes
LineageOS hang), so every switch either way wipes userdata. Mainline is
started by `boot_b` + `set_active b`, with B never marked successful: the
bootloader gives B 7 starts, then falls back to A [C, abl disassembly in
boot-252.md]. Until the in-image slot helper exists (#252 phase 2) mainline
cannot mark or switch slots, so a plain install is a "lease": it falls back
to LineageOS after 7 starts. A permanent mainline slot also needs charging
(#302) first. A LineageOS update from slot A overwrites B and makes B
active, so mainline is gone after one [D].

**Boot chain:**
1. Motorola abl (unlocked) loads `boot_b` for the active slot. Whether it
   starts a flashed boot image with no AVB footer is **[?] the main
   unknown of the whole plan** (#252 step 4b). Analysis says libavb skips
   hash checks when `vbmeta_b` has verification disabled, which is the
   LineageOS state [D]. No test yet.
2. Verified boot: unlocked, orange state; test keys stay (CLAUDE.md).
   Our images have no vbmeta. If step 1 shows the bootloader insists on a
   footer or a matching vbmeta, the fix is **RISKY (owner decision)**:
   flashing `vbmeta_b` with `--disable-verity --disable-verification`
   (vbmeta flag change) or adding an AVB footer to `boot.img` (cheaper:
   `avbtool add_hash_footer` with the test key, no flag change). Prefer the
   footer, and ask before any vbmeta write.
3. Anti-rollback: no step writes a rollback index; keep 0 in any footer.
   Any `vbmeta` with a higher index than the phone holds would be a fuse
   operation: **RISKY**, don't.
4. `set_active b` rewrites slot attributes and type GUIDs in both GPT
   copies: **RISKY (owner decision, owner present)**, already flagged in
   #252. The script must never use the second, forcing `set_active` when
   fastboot warns "There is risk of bricking HW" [D].

## 3. The options

### (a) fastboot image set plus a host flash script

*What build.sh must produce:* already `boot.img`, `super_system.img`,
`super_vendor.img`, `SHA256SUMS`. Missing: a manifest with the product
name, kernel version and which partitions to write; a release-flavour build
(no timer, no `debug.doha.*`, no root helpers, `user`, SELinux enforcing,
no `ADB_KEY`, #231) [D, packaging-257.md section 4]; and an image set
without firmware (below). `install.sh` is new, host side: checks the serial,
unlocked state, `current-slot` = a, `slot-count` = 2, A/B firmware hashes
equal (needs root adb or recovery dumps; or only warn), `max-download-size`
(`-S` if small), sha256 of every file, a typed confirmation (userdata is
wiped), `flash boot_b system_b vendor_b`, `erase userdata`, then `set_active b`
only on a second confirmation. Plus `return-to-lineage.sh` (erase userdata,
`set_active a`, reboot). `set_active a` also rewrites the slot attributes in
both GPT copies, so it is RISKY like `set_active b` and only needed after
`install.sh` made B active; today's `test-boot.sh back` never changes the
active slot (A stays active throughout).
*Effort:* small once the first boot from flash is proven (#252 phase 1 is
the same commands). `install.sh`: one session; release flavour: 1-2 sessions.
*Risks:* writes only B, so a bad image leaves A intact; the bootloader
fallback is the net. R: the unknown in section 2 step 1. No recovery for
mainline: a broken B is fixed only by fastboot from a PC.

### (b) recovery-flashable OTA zip from the target files

(2026-12-31: for the first install from LineageOS recovery, section 8 avoids
every obstacle listed here by not using a payload.)

*What build.sh must produce:* `m otapackage` (LineageOS: `bacon`) for
product `lineage_amogus_doha_mainline`, or `ota_from_target_files` from the
`otatools` on the target-files zip above (`m otatools-package` first; the
container already builds target-files). Modern AOSP has no updater-script
for A/B products: the zip holds `payload.bin`, `payload_properties.txt`
and `META-INF/com/android/metadata`. It is installed by `update_engine`
(Updater app "local update") or, from recovery, `update_engine_sideload`
(`adb sideload`), onto the *other* slot, then that slot becomes active [C,
how the LineageOS releases install, docs/OTA-UPDATES.md]. Slot A's recovery
is `recovery-as-boot` of the 4.14 LineageOS build.
*Effort:* medium, and a research item first, since nothing here was ever
run [?]. Known obstacles, all untested:
- **Device assert**: the zip's `pre-device` is `amogus_doha_mainline`; the
  running LineageOS and its recovery are `amogus_doha`, so the install
  is refused unless the zip is built with an override of the device name
  (a build option exists, name and effect [?]) or the check is skipped.
- **Dynamic partitions**: the payload declares retrofit dynamic partitions
  (`build_retrofit_dynamic_partitions_ota_package=true`). LineageOS's own
  slot A uses physical `system`/`vendor` [D, boot-252.md: A/B list is
  boot, dtbo, system, vendor, vbmeta]. Whether the 4.14 build's
  update_engine accepts a payload with dynamic-partition metadata on a
  device that does not use them is [?], and plausibly a hard refusal.
- **Signature**: recovery and the Updater verify the zip against keys they
  trust; the 4.14 build trusts `extra_recovery_keys=lineage` and test keys
  [?]; our test-key signing needs checking.
- **Wrong direction after install**: once mainline runs from B, an A/B
  update inside mainline writes to A, which is LineageOS: it would destroy
  the way back. Mainline-to-mainline updating by this route only makes
  sense when A is also mainline or when the target slot is forced to B
  (not what update_engine does).
- `boot_b` only gets what the payload says; it does not touch `dtbo` or
  `vbmeta` (not in `AB_OTA_PARTITIONS`), which suits us, but also means a
  `vbmeta_b` problem (section 2) can't be fixed by the zip.
- Firmware: the zip is built from images that carry Qualcomm/Motorola
  firmware, so it can't be published as built (section 4).
*Risks:* same slot-B write as (a) but with less control over order (the
payload ends by marking B active and bootable, which for #252's lease plan
is wrong: B must not be marked successful; postinstall/`update_verifier`
behaviour on this bootloader is [?]); fixing a failure needs fastboot anyway.

### (c) Updater app plus JSON feed (as the LineageOS releases)

*What build.sh must produce:* everything in (b), plus `lineage.updater.uri`
in the product (`PRODUCT_SYSTEM_EXT_PROPERTIES`, as doha-lineage's
`amogus_doha.patch` does), `ro.lineage.releasetype`, `ro.build.date.utc`
that grows, and a feed written like doha-lineage's `ota-json.py` (zip
size, sha256, `ota-property-files`, `os_patch_level`, `os_sdk_level`)
[D, OTA-UPDATES.md]. Needs the Updater app in the mainline product (it is a
LineageOS package, not in `device.mk` now [?]) and a host for feed and zip
(GitHub `ota` branch + release asset in the LineageOS case).
*Effort:* large: (b) must work first; then the Updater on the mainline
image, a feed, and a test (2026-11-16 took a day for LineageOS). Mainline
has no working wake from deep idle/alarms yet (#256) and the Updater needs
network and a stable base.
*Risks:* all of (b), plus it publishes images. The mainline image carries
Qualcomm/Motorola firmware: CLAUDE.md says never share firmware or images
with the outside helper, and GitHub releases are owner decisions; a feed
means the zip is public. So (c) is blocked until firmware is split out of
the images (#259: `extract.sh` exists, the split into a firmware-free
image plus a host merge step does not).

## 4. Firmware and what may be published

All three options ship images with firmware in `/vendor/firmware` (inside
the EROFS in `super_system.img`) and in the boot ramdisk [D]. Firmware is
extract-only (owner, 2026-12-15, FIRMWARE.md): public artefacts need a
firmware-free build, and the user's own phone supplies the rest. Mechanism
is open: repack ramdisk and vendor image on the host with `extract.sh`
output, or have the kernel read the phone's `modem`/`bluetooth` partitions
(packaging-257.md O6): #1091 does the latter for the large files, and
Motorola's small ones (touch, vibrator, speaker, GPU microcode) are still in the
image. Whichever is chosen, a zip as in (b) and (c)
can only be firmware-free if the first-boot merge happens on the phone,
which would be a new init step. Until then **nothing built here is
published**, and (a) is the only form that can be handed over privately
without publishing.

## 5. Recommendation

1. **Now: (a), fastboot image set plus `install.sh`**, for the owner's test
   unit and later for a small, named group of testers, built from the
   existing outputs. It has the fewest unknowns, writes only slot B, keeps A
   as the way back, and is the same command sequence as #252 phase 1.
2. **Later, separate ticket: (b)** as an install route from LineageOS
   recovery, only after a research step answers the device-assert,
   dynamic-partition and signature questions. Mainline self-updates stay
   out of scope while A is LineageOS.
3. **(c) not planned** until the firmware split, a stable mainline base
   and a decision to publish exist.

A/B OTA with `update_engine` inside mainline (so slots swap between two
mainline versions) is only meaningful when LineageOS leaves the phone
(#252 "mainline in both slots"). Don't enable more of it now; it is already
compiled in.

## 6. Steps, with stop conditions

Host-only packaging scripts (#257, `mainline/android/package/`, selftest in
`run-host-tests.sh`): `make-set.sh` builds the image set and MANIFEST from a
built image dir (labels for build type and variants; copies and reads files
only), and `check-no-firmware.sh` refuses a folder or archive that holds an
image or firmware (the set itself is private by design and fails it). Neither
calls fastboot or adb. Both fail closed (#259 review c18969): the check
refuses anything it cannot read (mode-000 files, unreadable dirs or archive
members), an empty input, image and container magic under any name (ext4,
erofs, sparse, LP/super, boot, vendor_boot, lz4, gzip, xz, zstd, cpio, tar,
zip; nested ones are refused, not unpacked), `firmware*`/`image` dirs, and
any binary that is not text (pictures and PDFs included: firmware can hide behind their header) unless its sha256 is in
`package/ALLOWED-BLOBS.sha256` (empty; one line per blob with a reason, only
for files we wrote). `make-set.sh` needs SHA256SUMS to list every file it
copies, refuses an outdir inside a git work tree or under `~/doha_android`,
and writes `PRIVATE-CONTAINS-FIRMWARE` before any image. The installer is `mainline/flash/install-set.sh` (merged as
PR 461 on 2026-12-24, selftest `install-set-selftest.sh`), and `docs/mainline/WRITE-AUDIT.md` lists every write verb in the mainline
scripts.
Limit: the check catches firmware as it ships (binary, images, archives,
known hashes), not deliberately disguised copies; a base64 or Intel HEX dump
saved as .txt passes as text. Review what goes into a set.

Each step is one session. Stop and report when its condition holds or when
the named unknown comes out badly.

1. **Proof of a flashed boot** (= #252 phase 1, steps 1-8). Needs the owner
   present, charging first (#302). Stop: mainline starts from `boot_b` three
   times, falls back to A after 7 starts, return to LineageOS works. If the
   bootloader refuses an image without a footer: stop, try an AVB hash
   footer on `boot.img` (no vbmeta flag change); only if that fails ask the
   owner about vbmeta flags (RISKY).
2. **Release flavour of the product**, build container needed, no phone:
   `ADB_KEY` unset, `user` or the owner's choice of build type, SELinux
   enforcing (#231 proven first), timer and `debug.doha.*` removed,
   `container-build.sh` checks changed for the smaller package list. Stop:
   a build whose checks pass and `adb`/root are off.
3. **`install.sh` and `return-to-lineage.sh`** (host scripts, `shellcheck`,
   dry-run mode, refuse on any unexpected `getvar`). Stop: dry run on the
   test unit prints exactly the section 2 command list; then one real
   install on a wiped test phone starting from clean LineageOS that boots
   (#257's stop condition). Owner present for `set_active b`.
4. **Firmware split** (#259): firmware-free `boot.img` and super, plus a
   merge step. Stop: a build with no class P file passes a scan, and a
   merged image boots on the test unit. Owner decision first: publish
   firmware-free images at all, or only recipe plus scripts.
5. **Research for (b)**, desk plus a build container, no phone: run
   `m otatools-package` and `ota_from_target_files` on the existing
   target-files zip; read `META-INF/com/android/metadata` and the
   payload's partition and dynamic-partition sections; read the 4.14
   update_engine's refusal conditions. Stop: a written answer to the three
   obstacles in section 3(b), or a decision that (b) is not feasible.
6. **Test (b) on the test unit** only if step 5 says yes: sideload into B
   from LineageOS recovery with the bootloader net in place. Owner present.
7. Open (c) only if the owner asks.

## 7. Decisions for the owner

- Who the first package is for: the test unit only, a few testers, or a
  public preview (also decides the release flavour and wording; calls and
  SMS are not finished).
  Decided 2026-12-22 for `flash/install-set.sh`: any Moto G8 Plus (product
  `doha`, typed confirmation of the serial before anything is written; no
  serial pin).
  Release flavour and wording: decided (orchestrator, 2026-12-25, #257).
  Reason: calls and SMS are unfinished (`SM6125-STATUS.md` rows "Modem
  (MPSS)": SIM registration unchecked, SMS and data not done; "Call audio":
  incoming calls, VoLTE not started), firmware may not be shared
  (`FIRMWARE.md`: extract only, nothing bundled), and the owner publishes no
  mainline images. Flavour: **developer preview, recipe plus scripts, no
  firmware, no images.** Fixed text for the README and for a banner printed
  before `flash/install-set.sh`'s typed-confirmation prompt (not added to the
  script yet; a script change needs its own selftest):

      Moto G8 Plus mainline Linux: DEVELOPER PREVIEW, not a daily-driver OS.
      Works: display, touch (FocalTech panels), Wi-Fi, Bluetooth, speaker
      audio, GPU, H.264 video, USB, a front camera.
      Not finished: calls and SMS (2G test calls only, no incoming calls, no
      VoLTE, SMS and mobile data not done), fingerprint, Himax-panel units
      untested, battery charging off by default, haptics not yet felt.
      This writes boot_b. Back up your phone first; a wipe or brick is
      possible. No firmware is included: you extract it from your own phone.
      No support is promised.

  Publishing any such package, or a release of it, stays the owner's call;
  nothing is published by this decision.
- Publish firmware-free images, or only the recipe and scripts; whether
  owners pull firmware from their own phone with root adb or from a ROM
  zip (FIRMWARE.md question 2).
- Whether the installer may write `boot_b` and `set_active b` on other
  people's phones (RISKY, GPT slot attributes), or stays at `fastboot boot`
  only (needs a PC at every start, so not a phone).
- Build type of the release: `user`, or `userdebug` with test keys as the
  LineageOS releases.
- If the bootloader rejects the unsigned flashed image: AVB footer on
  `boot.img` (preferred) versus any `vbmeta_b` flag change (RISKY).
- Whether mainline may keep slot B for good (needs charging, a slot helper
  and an answer for factory reset first) or stays a lease with fallback.
- Which variants a first package claims: FocalTech/FPC/XT2019-1 only, or
  all, with the Himax panel untested.

Nothing is published or pushed to GitHub without the owner's go-ahead.

## 8. Sideload from LineageOS recovery (#257, 2026-12-31)

The owner wants testers to install the alpha like the regular ROM: `adb
sideload` of one zip from LineageOS recovery. **It can work**, not with an A/B
payload but the way GApps packages install. **It works on the
test unit** (2027-01-01), as the first install from LineageOS recovery (8.11) and as
an update from mainline's own recovery (8.4). The zip isn't offered or published: it contains firmware (section 4).

Labels as above, plus **[P]** seen on a phone, **[T]** tested on the PC,
**[W]** web.

### 8.1 How recovery installs it

| Question | Answer | Evidence |
|---|---|---|
| Non-A/B package on an A/B phone | yes: a zip whose metadata doesn't say `ota-type=AB` skips the payload path; recovery runs `META-INF/com/google/android/update-binary <api> <fd> <zip>` from `/tmp` | [C] 24.0 `bootable/recovery/install/install.cpp`: `ab_device_supports_nonab = true`, `SetUpNonAbUpdateCommands`; [P] MindTheGapps' shell script installs on our 24.0 this way (#50); [W] LineageOS Changelog 19: add-ons go to the *running* slot |
| Device assert, downgrade check, dynamic partitions | don't apply: `CheckPackageMetadata` and `ViolatesSPLDowngrade` need A/B metadata; the script does its own checks | [C] same file, `spl_check.cpp` |
| Signature | accepted without a question when signed with the AOSP test key: recovery's `otacerts.zip` holds the LineageOS key and the test key | [C] unpacked from our boot.img of 2026-12-01; [T] recovery's own `verifier.cpp`, compiled for the PC, says "verified against RSA key 1" for the full zip, and refuses a small signed zip with three changed bytes and an unsigned one |
| Size and where it is read from | `/sideload/package.zip`, a FUSE file served by the PC; sizes are 64-bit. Every read goes over USB again; one pass of a 1.0 GB zip took 44 to 68 s | [C] `minadbd_services.cpp`; [P] recovery logs |
| Root and SELinux | root, domain `recovery`, which is permissive in our (userdebug) builds; block device writes are allowed by rule as well | [C] `sepolicy-analyze` on the ramdisk's policy |
| Tools | mksh (32-bit arithmetic), toybox (`dd`, `od`, `sha256sum`, `blockdev`, `timeout`, no `awk`), `unzip` (ziptool: holds one entry in memory). No `simg2img`, no `bootctl` | [C] ramdisk; [T] script runs with exactly these |
| Memory | `/tmp` is a tmpfs on 3.6 GB of RAM; the script needs 64 MB at a time | [C] zip has 64 MB pieces |

### 8.2 The package

`mainline/android/package/make-sideload-zip.sh <imagedir>` writes
`doha-mainline-<name>-PRIVATE.zip` in the output folder:
the installer (`sideload-update-binary.sh`), the images as plain pieces with
offset, length and sha256 in `mainline/manifest` (the maker unpacks the sparse
images; holes are left alone, as fastboot does), the firmware hashes it accepts,
and `bootctl` from the 24.0 build. Up to p1261
`super_vendor.img` was one hole, so nothing was written to `vendor_b`; since #1093 it
has data. The pieces are deflated, because more than 1 GB of the
ext4 images is zeros.

Order on the phone: all checks, hash of the whole package, `system_b`, read
back, `boot_b`, read back, zeros over the first 8 MB of the (already empty)
userdata, slot switch. Slot A, `dtbo`, `vbmeta`, firmware and EFS are never
written.

**An interrupted install** leaves slot A active in every case before the last
step, so LineageOS starts (with empty data). Install again to finish. When the
PC goes away the script says that the connection was lost; damaged packages and
flash memory that doesn't hold the data have their own messages.

**Rule for the checks** (review of PR #1081): a command that fails, or prints
nothing or too little, must stop the install. So reads are counted in bytes
(`sha256sum` and `od` take a read error for the end of the file), a hash must
have 64 digits, and the number of pieces written and read back must equal the
manifest's before the slot switch.

### 8.3 Which slot (question 1)

**Slot B only, installed from LineageOS in slot A.** On a phone whose LineageOS
runs from B the script stops and says: sideload the LineageOS zip once more. It
goes to slot A [C, A/B updates always write the other slot], data stays, and
afterwards LineageOS is the way back in A. That serves every user without a new
image.

An image for both slots is a small later change: the super already works in
either slot [T, `lpdump`: metadata slot 0 names `system_a`, slot 1 `system_b`;
the cmdline has `androidboot.super_partition=system`, to which init adds the
suffix], so what is left is `androidboot.slot_suffix` in `boot.img`'s command
line (same length, the installer could change it) and the `_b` condition for
marking the slot successful in `init.doha.rc` (needs a build).

### 8.4 Going back and updating (question 2)

Mainline has its own recovery since p1260 (`RECOVERY.md`), for updates.
**Going back to LineageOS needs a PC with fastboot**: slot A's recovery only
starts when A is the active slot.

- **Back to LineageOS:** Power + Volume down until the bootloader, then
  `fastboot erase userdata`, `fastboot set_active a`, `fastboot reboot`. If
  fastboot says "risk of bricking HW": stop, don't repeat it.
- **Update, data kept:** fastboot (`install-slotb.sh update`, or the same three
  `fastboot flash` commands).
- **Update through slot A's recovery:** first back to LineageOS as above, let
  it start once, then recovery, Format data, and sideload the new zip. This is
  a new install: **everything is erased**. (The start in between is needed:
  `set_active a` clears slot A's "successful" mark, and the script wants proof
  that the way back works. Without the erase LineageOS hangs on mainline's
  data, #215.)

**Update from mainline's own recovery, data kept:** the same zip, `adb
sideload`. With `ro.boot.hardware=doha` and slot `_b` the script skips the data
check, the userdata step and the slot switch, wants 50 % battery instead of
80 %, and writes only `system_b`, `vendor_b` and `boot_b` [T, selftest].
**Works on the test unit** (2026-12-31, p1260 over p1260): 5 min 13 s, of which
about 3 min is recovery's own signature check; `boot_b` equals the image, `/data`
kept, slot B, both cameras. Log: `~/doha/mainline/logs/p1260-sideload-update/`.
Test steps below. If the update is interrupted, the old `boot_b`
with its recovery is still there, but Android doesn't start until the
installation is repeated.

**Not over an encrypted `/data`** (#1093): images after p1261 don't encrypt it, older ones
do (LINEAGE-PARITY.md). The zip knows what its image needs (`data` in the
manifest, read from the fstab in `boot.img`). The script mounts `/data` read-only,
looks for `/data/unencrypted/key`, where vold keeps the key, and stops before
the first write when the two don't match, or when it can't tell. Then: save
what you want to keep, in recovery "Factory reset", "Format data" (**erases
everything**), and sideload again without starting Android in between, because the old
version would encrypt the new `/data` again. A `/data` that was just formatted or
erased passes. `install-slotb.sh update` compares `ro.crypto.state` of the
running mainline, and has `--erase-data`. `--no-bcb-check` can't compare
and says so. [T, selftests. On the test unit p1262, without encryption, installs over
an empty `/data` and updates itself with data kept; the refusal over p1261's encrypted
`/data` was not tried on a phone]

What the script needs there, from p1260's recovery on the test unit [P,
`~/doha/mainline/logs/p1260-counter/`] and from its ramdisk [C]:

- **Battery:** the level is in `/sys/class/power_supply/pmi632-battery/capacity`;
  there is no `battery` or `bms`. The script reads all three names.
- **Logical partitions: nothing to do.** Before a non-A/B package recovery maps
  them (dm-linear on `system_b`) and never unmaps them [C, `install.cpp`,
  `map_logical_partitions()`]. Super is found: the command line has
  `androidboot.super_partition=system`, fs_mgr adds the slot suffix. The result
  isn't checked, so a failed mapping, for example of a half-written super, doesn't stop
  the install. The raw partition stays usable [C, kernel 7.4 `block/bdev.c`,
  `drivers/md/dm.c`]: device-mapper only keeps out others that ask for exclusive
  access (`dd` doesn't), our kernel has `CONFIG_BLK_DEV_WRITE_MOUNTED=y`, and
  read-only is set on the `dm-` device, not on `system_b`. Mapping doesn't mount
  anything. The read-back is real: `system_b` has a page cache of its own, which
  fsync and `blockdev --flushbufs` write out and drop. The old mapping stays until the
  restart; nothing uses it (recovery runs from its ramdisk).
- **Signature:** `otacerts.zip` holds the AOSP test key the zip is signed with.
- **Tools:** `sh`, `toybox` and `ziptool` are the same files as in LineageOS
  24.0's recovery, so the tests of 8.10 hold. The zip's `bootctl` answers 2
  slots, slot 1 current and active.
- **Read-only partitions:** persist, modemst1/2, fsc, fsg_a/b. The script only
  reads `fsg_b`.
- `adb reboot sideload-auto-reboot` is refused, as in 8.6.

An image with an adb key is packaged like any other; its name, and so the zip's,
ends in `-adbkey`. For our own tests only.

**Phone test of the update** (test unit `<test-unit>`, p1260 or later running from
slot B, battery 50 % or more). It reinstalls p1260, so root stays:

    export ANDROID_SERIAL=<test-unit>; cd <folder with the zip>
    Z=<the zip you built>; sha256sum -c $Z.sha256sum
    adb root; adb shell 'echo kept > /data/local/tmp/update-test; getprop ro.boot.slot_suffix'
    adb shell 'dd if=/dev/block/by-name/misc bs=2048 count=1 2>/dev/null | tr -d "\0" | wc -c'   # must be 0, see below
    adb reboot sideload          # not sideload-auto-reboot
    adb wait-for-sideload; adb sideload $Z

If misc isn't 0, an old request is still there and init won't write the new one
(`RECOVERY.md`): restart once with `adb reboot recovery`, choose "Reboot system
now" in its menu, which clears it, and check again.

1. Expected on the screen: no signature question, "Checking the firmware",
   "Checking the package", "Installing to slot B", "Done". No question about an
   additional zip: recovery only asks that after an A/B package. The menu and
   `adb shell` come back by themselves.
2. Before the restart, with the menu back:

       adb pull /tmp/recovery.log
       adb shell 'ls -l /dev/block/mapper; grep dm- /proc/mounts; blockdev --getro /dev/block/by-name/system_b'

   Expected: the mapped partitions or none, no mount, `0`.
3. "Reboot system now". Android starts with the same data:

       adb root; adb shell 'cat /data/local/tmp/update-test; getprop ro.boot.slot_suffix'     # kept, _b
       adb shell 'dd if=/dev/block/by-name/boot_b bs=1M iflag=count_bytes count=39292928 2>/dev/null | sha256sum'
       grep boot.img ~/doha/mainline/android/p1260-recovery-enforcing-adbkey/SHA256SUMS      # the same hash

4. Connection cut while it writes (2026-12-31, USB data switched off from the PC
   for 45 s): 6 s after "Installing to slot B" (p1261-alpha) and 3 s before the end
   (p1260). **Both installs finished by themselves**, `boot_b` equals the image,
   Android starts, `/data` kept; only the PC reports an error (`adb: failed to
   read command`). Probable reason: recovery has read the whole zip for the
   signature check, and the phone still has it in memory. So look at the
   screen, not at the PC. Not tried: a cut during the signature check (nothing is
   written yet then), and the script's own message for a lost connection, which needs a
   phone that is short of memory. Logs: `~/doha/mainline/logs/p1260-sideload-cut/`,
   `p1261-sideload-cut/`.

A refusal says "Nothing was changed on this phone": restart, Android is as before.
If the phone restarts with slot B incomplete, start recovery from the bootloader
menu (Power + Volume down) and sideload again, or flash with fastboot as above.

### 8.5 Wiping data (question 3)

**The user does it, first**: "Factory reset", "Format data" in LineageOS
recovery, which asks for confirmation. That wipes `/data` and `/metadata` [C,
`wipe_data.cpp`]. The script refuses while the phone holds data, so nobody
loses data by sideloading a zip, and nobody boots mainline on LineageOS's
data. It recognises an empty `/data` from the raw partition: zeros, or an f2fs
with at most 8 files in both checkpoints (a new one has 4) [T, on a filesystem
made by the tree's `make_f2fs` with recovery's options]. Then it writes zeros over the
start of that empty filesystem, so that mainline makes its own, the same state
as after `fastboot erase userdata`, which every install so far used [P].
`/metadata` is checked the same way: zeros, or an ext4 with at most 16 inodes in
use (a new one has 12 [T, the tree's `mke2fs`]; LineageOS's `init.rc` makes more
than 14 folders there at each start [C]). When either can't be read, the script
stops.

### 8.6 Checks before the first write (question 4)

Any failure or unreadable value stops with "Nothing was changed on this phone":

- recovery of LineageOS 24, device `doha` (build and bootloader), model
  `XT2019-*`, bootloader unlocked (`androidboot.verifiedbootstate=orange` on the
  kernel command line; with LineageOS's vbmeta (verification off, flag 2) the
  bootloader leaves out `vbmeta.device_state` [C, libavb `avb_slot_verify.c`], so the
  first version of the zip refused every phone), running and active slot A;
- exact sizes of `boot_b`, `system_b`, `vendor_b`, not read-only;
- battery 80 % (the rule for GPT writes in `SLOT-SWITCH-252.md`);
- slot A bootable and marked successful, so the way back is known to work;
- `/data` and `/metadata` empty;
- recovery not started with `adb reboot sideload-auto-reboot` (its argument is
  in `misc`): that restarts the phone after an error too [C, `recovery.cpp`],
  also after the one error where it must stay on;
- firmware: 19 partitions (xbl ... fsg) identical in A and B. For 15 of them, the
  12 of the boot chain and TrustZone and, since #1091, `modem`, `bluetooth` and
  `dsp`, the version must also be known: today only the test unit's, Motorola's
  QPIS30.28-Q3-28-26-4-1-7. Others: `--fw-reference` with `--fw-name`.
  All 15 must be of the same version, a mix is refused. An update from mainline's
  own recovery checks the same 15 in slot B. The hash is over the whole
  partition. That is stable: `modem`, `bluetooth` and `dsp` are ext4, but are only ever
  mounted read only (mount count 0), and the test unit's slots A and B (backup of
  2026-11-10 and the phone on 2027-01-01) and Motorola's package have the same
  hashes [P]. LineageOS's zip has no
  firmware, so a phone that never got it in both slots is refused. `logo` and
  `oem` also switch but aren't compared: a picture, and Motorola's settings that
  mainline doesn't use (`oem` differs on our working test unit);
- `vbmeta_b` has verification off and rollback index 0 (LineageOS's), `dtbo_b`
  equals `dtbo_a`. A phone that got LineageOS only once still has Motorola's
  files in slot B: the message says to sideload LineageOS twice;
- both copies of the partition table are valid (signature, own and other
  position, CRC of the header and of the entries), hold the same entries and
  name slot A as active;
- `bootctl` answers with slot 0 of 2;
- sha256 of every piece in the zip (recovery's signature check doesn't cover
  someone who picks "install anyway").

### 8.7 The slot switch (question 5)

**The risky step: it writes both copies of the partition table (GPT).**
LineageOS recovery has no `bootctl` program but does have the boot HAL
(`android.hardware.boot@1.0-impl-1.2-qti.so`), which its own updater calls at
the end of every LineageOS sideload. The zip brings `bootctl` from the same
source tree, which makes the same call, `setActiveBootSlot(1)`.

Written [T: this `bootctl` with the libraries and HAL of our recovery, under
qemu, on a loop device with a copy of the test unit's GPT, compared before and
after]:

- for all 26 A/B pairs, xbl to system, in both copies: attribute byte 6 of the
  `_b` entry becomes `3f` (priority 3, active, 7 tries, not successful, not
  unbootable); in the `_a` entry only the active bit is cleared (`7f` to `7b`); the type
  GUIDs of the pair are swapped;
- the CRCs of both headers and entry lists. Nothing else: no other entry, no
  MBR. `misc` was unchanged.

This is what `SLOT-SWITCH-252.md` section 1 describes for `set_active b`, and
`getvar` after fastboot's `set_active` shows the same state (7 tries, not
successful) [P]. Differences: abl's `set_active` first checks that slot's
firmware, here the A = B comparison of 8.6 does that; that abl writes the same
bytes is still an assumption, it was never dumped. Slot A stays marked
successful with this route.

Before the first write the script saves both copies in
`/tmp/doha-mainline-gpt` (`primary.bin`, `backup.bin`; a table saved by an
earlier run stays, the new one goes to `...-gpt-2`). Before the install both
copies must be equal and name slot A as active; the HAL's answer alone isn't
enough, because it says "slot 0" also when it can't read anything [C,
`boot_control.cpp`].

**After the switch the script writes nothing more.** It flushes the kernel's
copy, reads both partition tables, checks header and entry CRCs, and looks at
the active bit of `boot_a` and `boot_b` (byte 54 of the entry, `0x04`) in both:

| Both copies valid and ... | What the script says |
|---|---|
| B active in both, A not | "Done", also when `bootctl` reported an error (it mentions it) |
| A active in both, B not | the switch didn't happen, safe to restart or try again |
| anything else, or not readable | "NOT certain", "Do NOT restart the phone or turn it off" |

It doesn't try to go back to slot A: the HAL doesn't check CRCs when it reads
and makes new ones when it writes [C, `gpt-utils.cpp`], so a second switch could
turn a damaged copy into one that looks valid.

In the last case, save the old table first: in recovery "Advanced", "Enable
ADB", then `adb pull /tmp/doha-mainline-gpt`, dump the present one as in 8.11
step 2, and ask for help. Writing the old one back is the last resort and
**RISKY (owner decision)**, so the script never does it:

       adb shell 'dd if=/tmp/doha-mainline-gpt/primary.bin of=/dev/block/mmcblk0 bs=512 conv=notrunc,fsync'
       adb shell 'dd if=/tmp/doha-mainline-gpt/backup.bin of=/dev/block/mmcblk0 bs=512 seek=$(($(cat /sys/class/block/mmcblk0/size) - 33)) conv=notrunc,fsync'

The backup copy is in the last 33 sectors, and **where that is depends on the size of
the phone's storage**: never copy a fixed number from another phone.

### 8.8 A zip without firmware (question 6)

**Half done.** Since #1091 the image has no file of the `modem`, `bluetooth` and
`dsp` partitions any more: Android mounts the phone's own (`FIRMWARE.md`, which
also lists what is left). Left from Motorola: 8 files, 0.3 MB, from LineageOS's
`vendor` (touch, vibrator, amplifier, GPU microcode), the touch files also in
the boot ramdisk. The phone has those in LineageOS's `vendor_a` (EROFS), which
can be mounted in recovery (it is in its fstab). The design below was made for
all 101 files before that, and still fits these 8.

Smallest design:
(Written before #1093. Step 1 no longer fits: with the free space for Google apps the
super needs `vendor_b` too.)

1. `vendor_b` becomes a normal partition: the super shrinks to `system_b` alone
   (3.24 GB for 1.4 GB of content). The installer formats it as ext4
   (recovery has `mke2fs`), copies the files, checks them against hashes in the
   zip, and mainline's fstab mounts it on `/vendor/firmware` in the first stage.
2. Boot ramdisk: the maker reserves about 2 MB of zeros behind the ramdisk's
   archive, inside its size. The installer makes a small `cpio` (toybox has it)
   and writes it there; the kernel unpacks archives that follow each other. No
   header changes.
3. (`board-2.bin` is gone since #1091.) The sensor registry from the vendor tree
   (`sns_reg_config`) and the NFC configuration need the same copy step.

Work: one image build (partition layout, fstab, SELinux label of the mount), about 100 lines
of installer, an extension of `check-no-firmware.sh`, one phone test: two to
three sessions. Unknown: other regions' modem firmware (hashes differ, so the
check would need a list), and whether an early driver asks before
the mount. The updater of a phone keeps the files from the first install.

### 8.9 GApps (question 7)

**Yes, since #1093, from mainline's own recovery** [works on the test unit, p1262, 2027-01-01]. It installs
into the slot recovery runs from, so right after the first install (from
LineageOS's recovery in slot A) restart into recovery first. Every update
removes them: sideload them again before Android starts. The script says both
at the end. Steps, space and why: `GAPPS.md`.

### 8.10 Tests on the PC

- `mainline/android/package/selftest-sideload.sh` (in `run-host-tests.sh`,
  cases side by side, 20 s to 2.5 minutes, 186 checks): good installs (written data equals the images,
  only the expected partitions changed, order), 57 refusals before a write,
  a kill while writing, a pulled cable, failed writes, wrong read-back, a
  slot switch that fails, stops halfway, leaves a torn copy or reports the
  wrong result, with slot B at `3b` and at `7b`, a dead HAL, a table saved
  earlier, and the update mode (only `system_b`, `vendor_b` and `boot_b` change, 18 refusals,
  wrong read-back).
- In the same script a **sweep**: one call of one command fails (no output;
  half the output; or success without output). A run may only end in a complete
  install, with the old partition table, or with "NOT certain", and a phone with data may never be written.
  The same calls also fail once during an update: it may only say "Done" with the whole
  image written, and never write outside slot B's three partitions.
  By default a sample; `SWEEP=all` takes every call (1908
  before the second review, 9 minutes); the last 14 calls of each command,
  where the switch is judged: 531 failures. None ended wrongly.
- The selftest with **recovery's own shell, toybox and unzip** (ramdisk of
  our 24.0 boot.img): PASS, 129 checks. The kill test, the sweep and the signature test
  are skipped there. `SH=` is a wrapper around `chroot <ramdisk> /system/bin/sh`,
  in a privileged container where `qemu-aarch64` is registered with
  `binfmt_misc` inside a user namespace (so the PC's own table isn't touched).
- The full zip in that environment with real-size partitions, the test unit's
  firmware dumps and partition table, a real f2fs and a real ext4: exit 0, `system_b` and `boot_b` equal the
  images, no other partition changed except userdata's header and the
  partition table. 102 s, of which nothing is USB. `bootctl`, `getprop` and
  `blockdev` were fakes in this run.
- The signature with recovery's verifier (8.1), the slot switch with recovery's
  HAL (8.7).

Not covered: USB, the real block devices, `bootctl` together with recovery's
real service manager and property service (both were stubs in 8.7), whether the
battery level is readable in recovery, and abl starting the result.

### 8.11 Phone test plan

Test unit `<test-unit>` only. Owner present for step 5 (GPT write). Its data is lost.
Follow CLAUDE.md for the SIM: no SIM in, or the data-plan SIM, and mobile data off after
the first start.

1. **LineageOS in slot A.** From mainline: `adb reboot bootloader`, then
   `fastboot getvar current-slot`, `fastboot erase userdata`,
   `fastboot set_active a` (stop at "risk of bricking"), `fastboot reboot`.
   LineageOS 24.0 must start. Charge to 80 % or more.
2. **Read-only look in recovery.** `adb reboot recovery`, enable ADB in
   "Advanced" if needed, then:

       adb root
       adb shell 'getprop ro.boot.hardware; getprop ro.boot.slot_suffix; getprop ro.product.device; getprop ro.boot.device; getprop ro.lineage.version; getprop ro.boot.hardware.sku'
       adb shell "tr ' ' '\n' < /proc/cmdline | grep verifiedbootstate"
       adb shell 'cat /sys/class/power_supply/battery/capacity /sys/class/power_supply/bms/capacity'
       unzip -p ZIP mainline/bootctl > /tmp/bootctl; adb push /tmp/bootctl /tmp/; adb shell chmod 755 /tmp/bootctl
       adb shell '/tmp/bootctl get-number-slots; /tmp/bootctl get-current-slot; /tmp/bootctl get-active-boot-slot; /tmp/bootctl is-slot-bootable 0; /tmp/bootctl is-slot-marked-successful 0'
       adb shell 'dd if=/dev/block/mmcblk0 bs=512 count=34 2>/dev/null' > gpt-primary-before.bin
       adb shell 'dd if=/dev/block/mmcblk0 bs=512 skip=$(($(cat /sys/class/block/mmcblk0/size) - 33)) count=33 2>/dev/null' > gpt-backup-before.bin

   Expected: `qcom _a doha doha 24.0-... XT2019-1`, `androidboot.verifiedbootstate=orange`,
   a level (only `bms` exists there), `2 0 0 1 1`, and
   dumps of 17408 and 16896 bytes. If `bootctl` or the battery level fails: stop,
   the package would refuse as well.
3. **Refusal with data.** "Apply update", "Apply from ADB" (or `adb reboot
   sideload`; **not** `sideload-auto-reboot`), then `adb sideload ZIP`.
   Expected: no signature question, "this phone still has data", "Nothing was
   changed". LineageOS still starts.
   **Steps 1 to 3 pass** (2026-12-31, p1261-alpha zip): refused as expected, both copies
   of the partition table unchanged. The installer's other checks, run by hand in
   recovery, are met too: firmware the same in A and B and known, dtbo the same,
   vbmeta_b LineageOS's. Logs: `~/doha/mainline/logs/p1261-first-install/`.
4. **Interrupted install.** (With 3.6 GB of RAM a cut after the signature check
   probably doesn't stop it, see 8.4: then it goes on to the slot switch.) "Factory reset", "Format data"; sideload again and
   pull the USB cable at "Installing to slot B". Expected: STOPPED, "the
   connection to the PC was lost", "Slot A is still active"; after a restart LineageOS starts with empty data. How long recovery
   waits for the PC before a read fails is unknown [?]; give it 5 minutes.
5. **Good install.** Recovery, "Format data", sideload. Takes about 5 to 10 minutes
   (three passes over USB plus the writes). At "Done": don't restart yet; "Enable
   ADB", dump both GPT copies again as in step 2 and compare with 8.7. Then
   "Reboot system now".
6. **Check mainline.** Starts within a few minutes to setup;
   `adb shell getprop ro.boot.slot_suffix` = `_b`;
   `vendor.doha.slotb_mark` = `done`; `/data` on f2fs; two reboots keep the data.
7. **Way back.** Bootloader (Power + Volume down): `fastboot erase userdata`,
   `fastboot set_active a`, `fastboot reboot`. LineageOS starts to setup. Then
   `settings put global device_provisioning_mobile_data 0`, `svc data disable`.

**Steps 5 to 7 pass** (2027-01-01, p1261-alpha zip; the owner did
"Format data"; the sideload was started from the PC, which a tester does by hand
in the menu):

- Install in 1 min 53 s, "Done", `boot_b` equals the image.
- Partition table: both copies valid and equal; the 26 pairs changed exactly as in
  8.7, nothing else. After the first start slot B also has its "successful" bit.
- Mainline starts to the welcome screen and the home screen. Enforcing, `/data` encrypted on
  f2fs, both cameras found, Wi-Fi connected, no crash, no SELinux denial from the
  system. Two restarts keep the data.
- The way back (step 7) was done the evening before, from p1261-alpha: no
  warning from the bootloader, LineageOS starts.
- Afterwards recovery still showed the "Factory reset" menu, only because the PC
  started the sideload from there. A tester chooses "Apply update" in the main menu
  and comes back to it, with "Reboot system now" [C, `recovery.cpp`, `PromptAndWait`].
- Step 4, a cut connection, wasn't done here (see 8.4).

Logs: `~/doha/mainline/logs/p1261-first-install/`, with the partition table before
and after.

**If mainline doesn't start:** wait 5 minutes, then Power + Volume down to the
bootloader and step 7. If the phone restarts by itself 7 times it returns to slot
A, where LineageOS hangs on mainline's data: also step 7. If the bootloader
doesn't appear either, stop and write down what the screen shows; only a damaged GPT
could do that, and there is no EDL loader we have tried or trust (`SLOT-SWITCH-252.md`
section 5). Keep the dumps of step 2: while recovery still runs they can be
written back (8.7).

### 8.12 Sources

LineageOS 24.0 tree (`bootable/recovery`, `hardware/qcom-caf/bootctrl`,
`system/extras/bootctl`, `system/libziparchive`), our boot.img of 2026-12-01,
recovery logs of 2026-11-14. Web:
[LineageOS Changelog 19](https://lineageos.org/Changelog-19) (add-ons and slots),
[AOSP: A/B and bootctl](https://source.android.com/docs/core/ota/ab/ab_implement),
[AOSP: non-A/B packages](https://source.android.com/docs/core/ota/nonab),
[recovery: detect non-A/B packages](https://gitlab.e.foundation/e/os/android_bootable_recovery/-/commit/2a4afd29a15522ccf3d8ca902214e68445bcac81).
Nothing was found about a shell package that switches slots with `bootctl` in
recovery.
