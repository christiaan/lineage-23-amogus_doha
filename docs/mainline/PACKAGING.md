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
| `boot.img` | `boot_b` (planned, #252); today only `fastboot boot` | header v2, kernel `Image.gz-dtb` + DTB, ramdisk with first-stage init, 64 MiB partition. **The ramdisk carries firmware** (qca, regulatory.db, IPA, Venus) [D: BoardConfig comment, FIRMWARE.md] |
| `super_system.img` | `system_b` | retrofit dynamic partitions: LP metadata at the start of `system_<slot>`; holds system, system_ext, product, vendor as EROFS (3854565376 B group in a 3858759680 B super). About 1.4 GB (sparse) |
| `super_vendor.img` | `vendor_b` | 40 bytes: the empty second block device of the retrofit super [C, file size; why it is flashed at all is [?], test-boot.sh does it] |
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
(packaging-257.md O6) [?]. Whichever is chosen, a zip as in (b) and (c)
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
