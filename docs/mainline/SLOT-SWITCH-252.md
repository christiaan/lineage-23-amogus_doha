# Booting mainline from slot B without a PC (#252): design

Status 2026-12-22: **design only, nothing written to the phone.** Every step
marked **Owner** below needs the owner's explicit go-ahead for that step,
even after this plan is approved (CLAUDE.md: GPT, vbmeta/AVB and
anti-rollback changes are flagged each time).

Today mainline starts only by `fastboot boot` (RAM boot) with slot A active,
from a PC (`test-boot.sh run` / `restart`, done for #252's first part). This
doc is the plan for the next part: mainline's boot image lives in `boot_b`,
slot B is the active slot, and the bootloader falls back to slot A
(LineageOS) by itself when mainline fails.

Sources: the desk research of 2026-12-16/17
(`~/doha/mainline/m5-orchestration/research/slotb-252.md` and `boot-252.md`,
which hold the full command lists), the qcom boot HAL in
`~/android/doha-24.0/hardware/qcom-caf/bootctrl/`, and a disassembly of
`abl_a` from `~/doha/backup-20261110-<test-unit>/partitions/abl_a.img.zst`
(version `MBM-3.0-doha_retail-f9b10e522bd-210929`, what the phone runs).
Labels: **[C]** read in code (source or our disassembly), **[P]** seen on the
phone, in its backup or logs, **[W]** web, **[G]** guess or inference,
**[C ref]** read in Qualcomm's reference code (Motorola's changes to it unchecked).

## 1. How the bootloader picks a slot

### Where the state lives

Each A/B partition's GPT entry carries the slot state in byte 6 of its
64-bit attribute field (bits 48-55) [C, `gpt-utils/gpt-utils.h:61-78`]:

| Bits of byte 6 | Meaning |
|---|---|
| 0-1 | priority (0-3) |
| 2 | active (`AB_PARTITION_ATTR_SLOT_ACTIVE`) |
| 3-5 | retry count (0-7) |
| 6 | successful (`AB_PARTITION_ATTR_BOOT_SUCCESSFUL`) |
| 7 | unbootable (`AB_PARTITION_ATTR_UNBOOTABLE`) |

`set_active` writes `0x3F` into the target slot's byte (priority 3, active,
retry 7, not successful, not unbootable) and clears only the active bit
of the other slot [C, `boot_control.cpp:58-66` (`UPDATE_SLOT`), `AB_SLOT_ACTIVE_VAL` = 0x3F in `gpt-utils.h:75`]. It
also swaps the partition **type GUIDs** of the A and B entries of the whole
firmware list (`PTN_SWAP_LIST`: xbl, tz, rpm, abl, hyp, ..., plus boot,
system, vendor, modem, bluetooth) [C, `gpt-utils.h:169`]. So the active slot
picks the whole firmware chain, not only `boot`. Both GPT copies are written,
the primary in full before the backup [C, `gpt-utils.cpp` ~1491]. Fastboot's
`set_active` in abl is Motorola's own code; we assume it writes the same bits
[G, consistent with every getvar reading so far].

### What abl does with it (disassembly, [C])

Read from `abl_a` of the 2026-11-10 backup (`abl_b` is byte-identical), and
for the slot choice from the `AbDxe` module in `xbl_a` (`xbl_b` identical),
backlog 965. Behaviour only: no addresses, code or vendor text here; the
unpacked images stay in `~/doha/mainline/research/abl-252/` (local, never
committed or shared).

- A slot **not marked successful** loses one retry per **normal** boot
  ("Decrement %s retry count to %d"), before the kernel starts. When a boot
  finds the count already at 0, the slot is marked unbootable and the other
  slot is tried. So `set_active` (7 tries) gives 7 starts; the 8th power-on
  falls back.
- A slot **marked successful never loses tries, so never falls back**, even
  if it crashes for ever: abl checks "successful" first and boots it.
- Recovery, charger and factory modes don't touch the count: "Ignoring A/B
  retry/fallback for %a mode".
- An image that fails to load marks the slot unsuccessful and reboots to
  retry ("Slot %s is not looking good"), so a damaged `boot_b` also ends on
  slot A, and even a successful slot then starts counting.
- On fallback the other slot gets priority 3, active, 7 tries and **loses
  its successful mark** ("A/B SLOT ROLLBACK", then a reboot). After a
  fallback, LineageOS on A also has only 7 starts until Android marks it
  successful again.
- Both slots unbootable: "No bootable A/B slot", fastboot. Nothing is lost,
  but a PC is needed (details below).
- `set_active` validates the target slot's firmware first; if it isn't valid
  it prints "There is risk of bricking HW" and wants the command a second
  time. **If that warning ever appears: stop, never repeat.**

### How abl ranks the slots (backlog 965, [C])

The choice is split in two. `AbDxe`, a Motorola driver in xbl's UEFI
volume, picks the slot once per boot and on request; abl's own
`FindBootableSlotMot` asks it for "the slot", applies the retry rule above
to that slot, and asks again after it marked a slot unbootable. The rule in
`AbDxe`:

1. A slot is a candidate if it is **active, not unbootable and has a
   priority above 0**. The priority value is not compared, and **retry count
   and successful are not looked at**. Slots are checked A then B, so if both
   are candidates **B wins**.
2. **Exactly one slot unbootable**: the other slot is chosen, whatever its
   active, priority, retry or successful bits say.
3. **Both unbootable**: no slot ("NO ACTIVE SLOT FOUND"), and abl prints
   "No bootable A/B slot".
4. **None unbootable and no candidate** (no slot active with a priority):
   A is chosen and `AbDxe` gives A priority 3, active and 7 tries,
   leaving its successful bit as it is.

Before abl reboots into the other slot (fallback) it checks that slot's
bootloader images and vbmeta. If they fail ("Invalid bootloader or vbmeta in
slot %s") it marks that slot unbootable and unsuccessful too and stops in
fastboot with "No bootable A/B slot". An "A/B auto recovery" exists (it
compares the slots' bootloader validity, vbmeta rollback index and XBL build
date, else tries A), but it runs only when the Motorola utag
`ab_auto_recovery` is set, and it deletes that utag when it reads it. We
never set it, so for us both-unbootable means fastboot.

Answers to the three cases:

| State | What boots |
|---|---|
| A active but unbootable, B not unbootable | **B** (rule 2), even if B is not active. If B is successful it boots with no count; if not, its count goes down by one per boot, and at 0 both are unbootable: fastboot |
| B active, unsuccessful, tries used up (the lease of section 2) | 8th power-on: B marked unbootable (priority and active cleared), A's firmware and vbmeta checked, A gets priority 3, active, 7 tries, successful cleared, reboot, **A** boots. A's earlier successful bit is not required |
| Both unbootable | **Fastboot**, "No bootable A/B slot". Way out: `fastboot set_active a` from a PC |

**Comparison with Qualcomm's reference** (CodeLinaro `abl/tianocore/edk2`,
tag `LA.UM.8.11.1.c1`, `QcomModulePkg/Library/BootLib/PartitionTableUpdate.c`)
[W]: the reference has `GetActiveSlot` (highest priority among active
slots), `FindBootableSlot` (same retry rule) and
`HandleActiveSlotUnbootable`, which falls back **only to a slot that is
marked successful** and otherwise stops. Doha's abl is not that code: none of
the reference's messages ("GetActiveSlot: ...", "Alternate Slot %s is
bootable", "trying alternate slot", "A/B retry count NOT decremented") is in
the image, the slot choice lives in a separate driver, and the fallback
target needs no successful bit, only valid bootloader images and vbmeta.
What is the same: the GPT attribute bits, the retry decrement, and that a
successful slot never counts.

**Web** [W]: no public description of Motorola's slot ranking was found.
"No bootable A/B slot" on Motorola phones shows up only in user reports and
generic fix guides (a Moto G6 Plus thread on Android Central; droidwin.com),
all with `fastboot set_active` as the way out. Evidence that the fallback
works on this bootloader family: two crashing builds fell back to the other
slot by themselves (2026-09-18 init loop, LINEAGE23.2-PORT.md; 2026-10-24
kernel panic, KERNEL-LTS-MERGE.md) [P, old unit]. postmarketOS describes the
same 7-try scheme on other Qualcomm phones [W, pmaports MR 3190].

**Confidence**: the rule is read from the code of the bootloader the phone
runs [C], high. Not seen on the test unit [P]: the fallback itself, the
"A active but unbootable" case, and the both-unbootable stop.

**What it means for the slot helper** (section 8; its implementation is
8.9 in PR 916):

- The switch to A (`bootctl set-active-boot-slot 0`) is enough **only
  because it clears B's active bit**: if both slots stayed active, B would
  win (rule 1). The helper's post-write check "A the only active slot" is
  therefore load-bearing, not cosmetic. A switch that left neither slot
  active still ends on A (rule 4).
- A does not need its successful bit for abl's own fallback to reach it;
  A only must not be unbootable and its firmware and vbmeta must pass abl's
  check. Since slot A is only ever written by LineageOS itself, that holds
  as long as nobody flashes A's firmware.
- The helper must never mark A unbootable or touch the unbootable bits:
  with A unbootable, B is chosen whatever B's state (rule 2), and a B that
  then runs out ends in fastboot.
- abl's count is reliable as the backstop the design assumes: it is taken
  before the kernel, once per normal start, never in charger or recovery
  mode, and the switch happens at the start after the 7th. For option (d)
  of 8.8, the count the helper would derive from the GPT (`7 - retry`)
  matches abl's starts exactly.
- Both unbootable cannot recover without a PC (auto recovery is off), so
  a fallback that fails abl's firmware/vbmeta check of A stops in fastboot.
  Phase 0's check that A's firmware is intact stays a precondition.

Readings so far: both slots `successful=yes`, `unbootable=no`, `retry=6`
(2026-11-11 and 2026-12-04/05) [P]. None since; B's state today is unknown
(probably successful=no after the `set_active b` of 2026-12-14).

## 2. Fallback design: let the tries run out

**Never mark slot B successful while it holds a test image.** Then abl itself
is the safety net: each boot of B costs a try; a hang, panic or watchdog
reset reboots into B again until the 7 tries are used up, then slot A
(LineageOS) starts. No code of ours has to work for the fallback to happen.

Consequences:

| Event with B active | Result |
|---|---|
| Panic, watchdog reset, power-key reset | mainline again, one try used, `/data` kept |
| Crash loop | LineageOS after 7 starts, hands-free. LineageOS then hangs on mainline's `/data` (#215): factory reset from recovery |
| Bring-up timer / `doha_return.sh` today | wipes `/data` and reboots **into B again** (they assume A is active): not a safety net with B active until phase 2 |
| Android asks for recovery (factory reset, RescueParty) | images with recovery in boot.img (#1080, [RECOVERY.md](RECOVERY.md)): mainline recovery starts and does what is asked, a factory reset included. Older images (up to p1258) have none and just boot again [G] |
| Phone off, cable plugged in | abl starts `boot_b` in charger mode; tries untouched, so **no fallback**. Mainline doesn't charge yet (#302) |

The last row is the most likely way to get stuck, not a brick: with B active
an empty battery can't be revived without a PC (`fastboot set_active a`).
Rule until #302 charges: start at 80 % or more, stop at 40 %, end every
session on slot A.

## 3. Marking success (and switching back) from mainline

Who writes the slot bits today:

- **LineageOS**: the qti boot HAL (`mark_boot_successful`, `boot_control.cpp:347`),
  called by vold's checkpoint commit (`vold/Checkpoint.cpp:272`) or
  update_verifier. Works [P].
- **Mainline: nobody.** The HAL opens `/dev/block/bootdevice/by-name`
  (`boot_control.cpp:52`). The 4.14 product makes that link in
  `init.target.rc`; the mainline product doesn't, so the HAL logs "Failed to
  open bootdev dir" (970+ times), skips every partition and still returns
  success; vold then logs "Marked slot as booted successfully" without
  anything having been written [P, logs + source]. That silent no-op is
  exactly what we want in phase 1.

Phase 2 needs mainline to write the GPT on purpose, in two directions:

1. **Select slot A** before the timer or `doha_return.sh` reboots (so they
   become a real way back), and on low battery.

The helper never switches *to* B: `set_active b` is the owner's manual step
(8.3, 8.7). There is no "refresh B" write.

Design: add `bootctl` to the product and a root helper
`/vendor/bin/doha_slot.sh a|b` that creates the
`/dev/block/bootdevice -> /dev/block/platform/soc@0/4744000.mmc` link,
runs `bootctl set-active-boot-slot 0|1`, and removes the link again. The
link must exist only for that moment: a permanent link lets vold mark B
successful on every boot, and the automatic fallback is gone. (That is
what the persistent install now wants: 10.6 links it during each boot of
an image without the timer.) A from-scratch
tool that pokes byte 6 itself is not proposed: the HAL already handles both
GPT copies, CRCs and the GUID swap, and it has run on this phone many times
(under 4.14). **Running it under the mainline kernel is new, and it is a GPT
write: risky** (phase 2, step 9).

## 4. What slot B must contain

| Partition | Content | Why |
|---|---|---|
| `boot_b` | mainline's `boot.img` (cmdline already has `androidboot.slot_suffix=_b`) | today it holds v2.0.3's LineageOS boot image (sha256 `4aac6b43...`, 2026-11-26), which can't mount mainline's `system_b`, so B ends in fastboot (2026-12-14) [P] |
| `system_b`, `vendor_b` | mainline's retrofit super (written by `test-boot.sh run ... super`) | already so [P] |
| `dtbo_b` | unchanged, v2.0.3's (`c3f88f0e...`, same as the file in `~/doha/zips`) | mainline's DTB uses LineageOS's dtbo; RAM boots used `dtbo_a`, same file [P] |
| `vbmeta_b` | unchanged, v2.0.3's: flags 2 (verification disabled), rollback index 0 | unlocked bootloader (`flashing_unlocked`, orange state) [P]; with that flag libavb loads boot and dtbo without checking hashes [C, `avb_slot_verify.c:976-984`] |
| B's firmware (xbl, tz, rpm, abl, hyp, modem, dsp, ...) | must equal A's | identical on 2026-11-10 [P]; LineageOS ran from B until 2026-12-01; our updates never write firmware. Re-check before step 4a |

**No vbmeta, AVB flag, rollback index or fuse change is part of this plan.**
Open point: mainline's `boot.img` has **no AVB footer**. A flashed boot image
with another kernel but with a footer booted from `boot_b` on 2026-10-25
(KERNEL-CLOSE-RANGE.md) [P]; footer-less is untested [G]. Step 4b proves it.
If abl refuses, stop: adding a footer (`avbtool add_hash_footer`) is a build
change, changing vbmeta flags is a separate owner decision.

## 5. Brick risk per write, and recovery

| Write | Risk | Mitigation | Recovery |
|---|---|---|---|
| `fastboot flash boot_b` | none for the bootloader: `boot` is not in the firmware chain | check slot is still `a` before and after | flash v2.0.3's boot back to `boot_b` |
| `fastboot set_active b` (abl writes both GPT copies) | low: abl has done this here many times | firmware hashes A = B first; stop on the "risk of bricking HW" warning; battery 80 %+, PC attached | `fastboot set_active a` |
| Mainline boot of B | none lasting: at worst fastboot or a crash loop | tries run out to A | keys (vol-down + power) to fastboot, `erase userdata`, `set_active a`, `reboot` |
| `doha_slot.sh` under mainline (HAL writes raw GPT) | **the only realistic brick path**: a wrong write to both GPT copies | first run from a RAM boot with A active; dump both GPT copies before, compare after, before any reboot | while still running: write the saved dump back with `dd` (own approval). After a reboot, if fastboot starts: `set_active a` |
| `/data` wipes | none for the phone (test unit data has no value) | - | - |

**Is fastboot reachable?** Fastboot is part of abl, which is chosen by the
active slot. Equal firmware in both slots means abl_b is the same abl, so
vol-down + power reaches fastboot whatever `boot_b` holds. Only a broken GPT
or broken firmware in the active slot loses fastboot.

**EDL (9008) is not a reliable net.** What we have since 2026-12-31, never
tried on a phone:
- Three Motorola blank-flash archives for doha (QPI30.28-Q3-28-26, PPI29.22,
  PPI29.65-37), from a third party's website, so untrusted. Only the QPI30 one was
  unpacked, nothing was run. It is for SM_NICOBAR with eMMC and has a
  bootloader of 2020-08 (`MBM-3.0-doha_retail-*-200807`); the test unit runs
  2021-09 (`*-210929`). Whether the phone accepts the older one is unknown.
- It contains a `programmer.elf` with firehose commands (built 2020-01).
  If the phone accepts it, our own backup
  (all partitions except userdata,
  plus the GPT) could be written back in 9008 mode, at the phone's own version.
  The backup holds this unit's modem data: never use it on another phone.
- Forum reports are mixed (one doha saved, one dead afterwards; only seen
  in search summaries, XDA blocks automated reading). A dead phone may need
  its test points to reach 9008.

Use it only on a phone that is already dead. Never try abl's "blank flash
mode" command.

Not touched by any step: partition layout, vbmeta, dtbo, anti-rollback,
fuses, utags/`off_mode_charge`, persistent partitions (EFS, persist), any
content of slot A.

## 6. Test plan

`P=<test-unit>`, `I=` an image dir whose `boot.img` and `super_*.img` belong
together. PC and cable attached, battery 80 %+. `test-boot.sh run` and `back`
refuse while B is active, so these steps use plain fastboot/adb. Exact
command lines: `boot-252.md` (research folder above).

### Phase 0: read-only checks (no go-ahead needed beyond root adb)

1. Look for the QPI30 blank-flash file; record source and hash, don't run it.
2. From LineageOS with root adb: sha256 of every firmware partition `_a`
   vs `_b`, plus `boot_b`, `dtbo_b`, `vbmeta_b` (expect the hashes in
   section 4). **Any firmware difference: stop.**
3. Dump both GPT copies (`dd` of sectors 0-33 and the last 33 of
   `mmcblk0`) to `~/doha/gpt-<date>/`; decode byte 6 of A and B.
4. Desk: check `vendor.charger` and the helper's SELinux rules in the image.

### Phase 1: no new build (abl's counter is the only fallback)

`mainline/android/slot-fallback.sh <image-dir>` covers steps 3a-4b: default mode only prints the
commands (with partition, slot, image path and sha256), `--probe` adds read-only getvars,
`--go --battery-pct N --fw-hashes FILE` writes only after the checks (any failure or unknown
refuses): current slot a; `boot.img` fits `boot_b`, has the `_b` suffix and the bring-up timer in
its cmdline; battery percent given by the owner (read on the screen) 80 or more and fastboot
`battery-voltage` 3900 mV or more; firmware hashes A = B in the phase 0 step 2 dump (boot, dtbo,
vbmeta excluded; at least 5 pairs). It needs a real terminal (no variable relaxes that) and a
typed confirmation per write (`flash boot_b`, `set_active b`, `reboot`). It refuses every serial
but `<test-unit>`, and in `--probe` and `--go` first checks that this unit is listed by
`fastboot devices` before any getvar or write (the default dry run makes no fastboot call).
`slot-fallback.sh selftest` checks on the host, with a fake fastboot, that no write runs
without `--go` and that each refusal above stops before a write. Not run against the phone yet.
**This script and `install-slotb.sh --go` (section 10) are the only places that run `set_active b`**
(4a); both flash `boot_b` first in the same run, so `boot_b` never holds the old LineageOS image when B becomes active. The rule
"never `set_active b`" (section 2, ANDROID-USERSPACE.md) applies to every other path: by hand,
the installer, the phase 2 helper. The script never runs `fastboot erase misc` or any erase.

| # | Step | Writes | Go-ahead |
|---|---|---|---|
| 2 | `test-boot.sh run $I boot252-ram super` (RAM boot, A active) | userdata, `system_b`, `vendor_b` | routine |
| 3a | `reboot bootloader`, `getvar all`: current-slot a, A successful | nothing | - |
| 3b | `fastboot flash boot_b $I/boot.img`; getvar again: still slot a | `boot_b` | **Owner** |
| 4a | `fastboot set_active b`: OKAY first time, no warning; getvar: slot b, retry 7, not successful | GPT slot bits, both copies | **Owner, present** |
| 4b | `fastboot reboot`: mainline from flash, adb in ~100 s. In fastboot instead: read `getvar reason`, go back to A, stop | one try | **Owner, present** |
| 5 | `getprop ro.boot.slot_suffix; uname -r; cat /proc/cmdline` | nothing | - |
| 6 | `adb reboot` three times: mainline each time, data kept | one try each | covered by 4a |
| 7 | `adb reboot` until LineageOS comes up (at most 5 more); then recovery, factory reset | B unbootable, A active; userdata | **Owner, present** |
| 8 | getvar: slot a, B unbootable; boot LineageOS, redo CLAUDE.md's mobile-data steps | nothing | - |

If the session stops after 4a: `fastboot erase userdata`, `fastboot
set_active a`, `fastboot reboot`. Don't leave B active unattended before
#302 charges.

### Phase 2: one build (`bootctl` + `doha_slot.sh`, timer/return select A)

| # | Step | Writes | Go-ahead |
|---|---|---|---|
| 9 | RAM boot of the new image with A active; dump GPT; `doha_slot.sh a`; dump and compare **before any reboot**: only A's byte 6 and the CRCs may differ, both copies equal | both GPT copies, first time from the mainline kernel | **Owner, present: riskiest step** |
| 10 | 3b, 4a, 4b with the new image, then `setprop debug.doha.return 1`: ends in LineageOS on A with a clean `/data` | `boot_b`, slot bits, userdata | **Owner** |
| 11 | In B: `doha_slot.sh b` (refresh), getvar, then `echo c > /proc/sysrq-trigger`: mainline returns by itself, B still not successful | slot bits, one try | **Owner, present** |
| 12 | In B at 60 %+: power off with the cable in, press power: see what charger mode does | nothing lasting | **Owner, present** |

Permanent use of B (refresh on) only after 9-12 pass **and** charging works
(#302), with the low-battery switch to A and an answer for factory reset.

## 7. Limits and open questions

- LineageOS and mainline can't share `/data`: every switch wipes it.
- A LineageOS update from A writes `boot`, `dtbo`, `system`, `vendor`,
  `vbmeta` of **B** and makes B active (`ro.product.ab_ota_partitions`):
  don't update LineageOS while mainline is in B.
- The image's command line hard-codes `_b`: it fits slot B only.
- Open: footer-less boot image from flash (step 4b); actual content of
  `boot_b`/`dtbo_b`/B firmware today (phase 0); charger mode under mainline
  (step 12); the HAL's GPT write under mainline (step 9); a working
  blank-flash file. (How abl ranks slots: answered in section 1,
  backlog 965.)
- Until step 10 passes, the rule "never `set_active b`" in ANDROID-USERSPACE.md
  and the orchestrator skill stays.

## 8. Phase 2 in detail: the slot helper (design backlog 262; built 8.9, backlog 956)

**Design only: nothing here is built or run. Every implementation step needs
the owner's approval; every write below is marked `OWNER`.** Read together with
sections 2, 3 and 5 and PACKAGING.md section 7 (#257). The owner decided
(2026-12-22, #257 comment 13432, decisions 3 and 6): B is a **lease**,
falling back to A after 7 starts; `set_active b` stays manual, and the
installer (PR 461) never calls it: it refuses `--allow-set-active` and prints
`fastboot -s <serial> set_active b` to run by hand only after phase 1 passes
(phase 1's `slot-fallback.sh --go` is the only script that runs it, after flashing `boot_b`).
B is a test slot, LineageOS on A is home. **This design owns the lease logic**
(#252 comment 14366); the installer keeps none.

**Applies only after a full set install** (pack-257b, #257): the helper lives
in B's `vendor_b`. PR 461 alone writes only `boot_b`, so B's old `vendor_b`
has no helper and B lands in fastboot (SKILL rule); then only abl's 7 tries
and the manual `slot-fallback.sh` (phase 1) apply. The installer cannot add
the helper.

### 8.1 What the helper is for, given that abl already counts

abl already takes one of 7 tries per normal start of an unsuccessful slot
(section 1), so a crash, panic or hang that never reaches init falls back
without any code of ours. The helper adds only what abl cannot see:

- starts that reach init but never become usable (no adb, no display, a
  service loop that does not reset the SoC);
- a **fast, controlled** way back: the timer, `doha_return.sh` and the low
  battery case switch to A *before* rebooting, instead of rebooting into B
  again (section 2, row 3);
- one place that decides "give up on B".

It must therefore never replace abl's counter and never mark B successful.

### 8.2 Counting starts: N = 7, kept in /metadata

**The lease is one count of 7 starts since the owner's manual `set_active b`.**
Nothing resets it during a lease, not even a healthy boot.

- **Where**: a one-line file `/metadata/doha/slotb_starts`. `/metadata` is
  mounted by first-stage init and `doha_return.sh` already leaves it
  alone; a `/data` wipe doesn't reset the count, a factory reset isn't needed to
  reach it, and nothing partition-level is written. (Open: confirm the
  mainline fstab mounts `/metadata` early enough, i.e. before the helper's
  service starts.) A counter in `/data` is rejected: a boot that fails
  *because of* `/data` could never count. A counter in `misc` is rejected
  (8.3).
- **When**: a vendor init service on `late-fs` (designed as `early-init`;
  moved in 8.9 because `/dev/block/mmcblk0` and the boot HAL don't exist
  yet at early-init), only with `ro.boot.slot_suffix=_b`. It increments the
  file (write to a temp file and `rename`, then `sync`), then, if the value is **above N**, runs the
  switch to A (8.3) instead of continuing.
- **N = 7**, the same as abl's retry count (`set_active` sets 7): no
  separate number to explain, and since the count is never reset in a lease,
  the helper's 8th-start trigger meets abl's own exhaustion on the same
  boot, so the two never disagree about which slot is home. A lower N (3-5)
  would give up after a few deliberate reboots (adb reboot tests, step 6);
  the lease allows 7. No #257 decision names N, so this is a proposal.
- **No reset on a healthy boot.** Health (adb connected **or**
  `debug.doha.healthy=1`, after 120 s) is only logged to `/dev/kmsg` and
  logcat, as "start n/7, healthy". A reset would give unlimited healthy boots
  while abl's count ran out anyway. The helper never calls
  `mark_boot_successful` and never touches GPT bits (section 2).
- **Who clears `slotb_starts`, and when.** The helper clears it right after
  `doha_slot.sh a` succeeds, on every switch to A it makes (start 8, timer,
  `doha_return.sh`, low battery), before the reboot. Nobody else does: the
  installer (PR 461) writes no `/metadata`, and LineageOS never touches
  `/metadata/doha`. **Open (owner):** when a lease ends without the helper
  (abl's 7 tries ran out first, or `fastboot set_active a` by hand) the file
  stays stale, and the next lease is shorter than 7. That is safe (it fails
  toward A). Options: accept it, or let the full set install (pack-257b)
  create the file as `0` (a `/metadata` write, needs the owner's go-ahead).
  Section 8.8 works through this question and compares the options.
  **Decided: option (a), 2026-12-24, orchestrator (backlog 956).**
- A start with the **bring-up timer** armed counts like any other. A
  timer that fires reboots through 8.4, not directly.

### 8.3 What it may write, and the mechanism

| # | Write | Mechanism | Risk | Go-ahead |
|---|---|---|---|---|
| W1 | `/metadata/doha/slotb_starts` (count) | plain file in the helper | none (a file on `/metadata`) | `OWNER`: approve the implementation; the write is routine at run time |
| W2 | slot A made active, B demoted: byte 6 of the A and B entries of both GPT copies, plus the type-GUID swap of the firmware list (section 1) | **the boot HAL**: `doha_slot.sh a` runs `bootctl set-active-boot-slot 0` with the temporary `bootdevice` link (section 3) | **RISKY (CLAUDE.md: partition table / attribute write)**: a wrong write to both GPT copies is the one realistic brick path (section 5) | `OWNER`, present, step 9 first |
| W4 | `misc`/BCB (`bootloader_message`: `command`, `recovery`, slot-suffix area) | **not used** | - | - |
| W5 | `mark_boot_successful` / `markBootSuccessful` | **never called** by our code; the link exists only during W2 | would end abl's fallback | forbidden |

**Chosen mechanism: the AOSP/qti boot HAL through `bootctl` (W2), not a direct
GPT writer and not misc.** Reasons, read in the 24.0 tree
(`hardware/interfaces/boot/`, `system/extras/bootctl/bootctl.cpp`,
`hardware/qcom-caf/bootctrl/`):

- The AIDL/HIDL `IBootControl` interface only offers `setActiveBootSlot`,
  `setSlotAsUnbootable`, `markBootSuccessful`, `getCurrentSlot`,
  `isSlotBootable`, `isSlotMarkedSuccessful` and the suffix getters. There
  is no "set retry count" call and no read of the retry count; the qti
  implementation does that through the GPT bits itself, including both
  copies, CRCs and the GUID swap (`gpt-utils`). Our code would copy all of
  it, untested, for no gain.
- A direct byte-6 writer would be the first code of ours that edits a
  partition table. Rejected unless the HAL is shown to fail under the
  mainline kernel at step 9, and then only after a separate design and
  approval.
- BCB/misc was considered and rejected as the **switch**: abl does not choose
  the slot from `misc` (it reads the GPT bits), so a misc write could
  not make A active. As a **counter** it would put our bytes into a partition
  that recovery and update_engine share with LineageOS (Virtual A/B
  message, `bootloader_message_ab`), where a corrupted or misplaced write
  can send LineageOS into recovery. `/metadata` gives the same
  persistence without that risk.
- `setSlotAsUnbootable(1)` on B instead of `setActiveBootSlot(0)`: also
  a GPT write and abl would then have to pick A by itself: less direct,
  same risk. Not chosen. `setActiveBootSlot(0)` is the call that
  `fastboot set_active a` is known to be equivalent to [G].

Guards inside `doha_slot.sh a`, before the HAL is called: refuse unless
`ro.boot.slot_suffix` is `_b`; refuse unless the build carries the test
rc (the userdebug/ADB_KEY switch); dump both GPT copies (sector 0-33 and
the last 33) to `/metadata/doha/gpt-<time>.bin`; call `bootctl`; dump again
and compare: only the A/B entries' byte 6 (and the type GUIDs and CRCs that
follow from it) may differ, both copies equal. On any difference: do **not**
reboot, write the dump back only with the owner's approval (own `OWNER`
write), and leave the phone running.

### 8.4 Interaction with the timer, `doha_return.sh` and slot A

| Component | Today | With the helper |
|---|---|---|
| `doha_timeout.sh` (`androidboot.doha.timeout`) | reboots to the active slot | on B: call `doha_slot.sh a` first, then reboot. The timer stays an *every-boot* fuse; it doesn't count itself (the helper's start counter already does). `debug.doha.timeout_stop` unchanged. |
| `doha_return.sh` | wipes `userdata`, plain reboot; refuses unless slot `_b` | wipe, then `doha_slot.sh a`, then reboot: LineageOS on A with clean `/data`. If `doha_slot.sh` fails: **do not wipe**, log, keep running (a wiped B that reboots into B again is the loop we're avoiding). Order: slot switch first, wipe second, reboot last, so a failure never leaves a wiped phone in B. |
| Helper at start 8 | - | `doha_slot.sh a`, clear `slotb_starts`, reboot. `/data` is left as is; LineageOS then needs the factory reset (#215), so run the same wipe as `doha_return.sh` (shared function, not a copy). |
| LineageOS on A | after fallback it has only 7 starts until Android marks it successful (section 1) | unchanged. The helper only runs with `_b`, so LineageOS never reads or writes `/metadata/doha`. |
| abl fallback | independent | still works if the helper is dead: it is the second net. |

### 8.5 Failure modes and mitigations

| Failure | Result | Mitigation |
|---|---|---|
| **Both slots unbootable** (A used its 7 starts or lost its firmware; B too) | "No bootable A/B slot": fastboot, no OS; PC needed | before every B session: A marked successful (phase 1 step 3a), firmware A = B (section 4); after a fallback boot LineageOS **at once** to a normal boot so Android marks A successful; `fastboot set_active a` is the repair; the helper never marks A unbootable and never touches A's firmware |
| **Stale count** (lease ended by abl or a manual `set_active a`; file not cleared) | next lease is shorter than 7: annoying, safe | see 8.2 for who clears; log "start n/7" to `/dev/kmsg` (pstore) and logcat |
| **Count not written** (read-only `/metadata`, full fs) | the lease would be unlimited; abl's 7 tries still end it | fail **toward A**: if the file can't be written, switch to A on that start. abl is the backstop |
| **Counter corrupt / not a number** | | treat as N (give up), not 0 |
| **`/metadata` unmounted at that time** | no count | helper waits for the mount (bounded, 20 s), then fails toward A as above |
| **Misc corruption** | not applicable: our code never writes misc. Other writers (recovery, update_engine on LineageOS) could corrupt it; abl then reads a bad BCB command and may boot recovery/fastboot once | no mitigation of ours needed; documented so a bad misc isn't blamed on the helper. Check with a read-only `dd` of misc in phase 0 |
| **GPT write goes wrong** (W2) | worst case: no valid GPT, no fastboot, EDL only and no blank-flash file known (section 5) | RAM boot first (step 9, A active), dump compare before any reboot, `OWNER` present, battery 80 %+, USB attached, never an unattended first run; find the QPI30 blank-flash file first |
| **Helper interrupted between HAL steps** (power loss in `setActiveBootSlot`) | HAL writes the primary GPT fully before the backup: abl recovers from the backup copy [G] | no retry loop in the helper; battery guard (refuse W2 below 30 % unless it is the way to A) |
| **Switch to A succeeds, LineageOS then hangs on mainline `/data`** | #215 | the `/data` wipe before reboot (8.4) |
| **Low battery in B** (no charging, #302) | abl charger mode: no tries used, no fallback | helper reads capacity at start: below 25 % and not charging -> switch to A with the rest of 8.4, so B is left before the phone dies |
| **A LineageOS update from A** | writes B's partitions and makes B active (section 7) | unchanged: don't update while mainline is in B |

### 8.6 Host selftest plan (no phone)

A script `mainline/android/slot-helper.sh selftest` (shell, no root) with a
fake `bootctl`, fake `getprop` and a temp dir for `/metadata`:

1. fresh start on `_b`: count 0 -> 1, no switch;
2. starts 1-7: no switch; start 8: `bootctl set-active-boot-slot 0` called
   exactly once, counter cleared, reboot called after;
3. healthy: after 120 s (fake clock) the counter is **unchanged** (no reset)
   and `bootctl` was **not** called with `mark`/`successful` anywhere (assert on the call log);
4. non-numeric, empty or negative counter -> switch to A;
5. unwritable `/metadata`, full disk (fake `printf` failure): switch to A;
6. slot `_a`: the helper exits 0 and writes nothing (assert: no file, no
   `bootctl` call);
7. `doha_slot.sh a`: refuses on `_a`, refuses without the test rc; GPT dump
   compare with canned dumps: unchanged -> ok, extra bytes differ -> exit 1
   and **no reboot**;
8. `doha_return.sh` order: `doha_slot.sh` fails -> userdata untouched, no
   reboot;
9. timer path: switch first, then reboot.

Also `bash -n`/shellcheck on all four scripts, and a grep-based check that
no script contains `mark_boot_successful`, `markBootSuccessful`, a write to
`misc`, `dd of=.*mmcblk0` or `sgdisk`. The first real run is phase 2 step 9
and needs the owner.

### 8.7 Approval needed before any implementation

`OWNER` decisions: (1) lease vs permanent B (PACKAGING.md section 7); (2)
N = 7 and `/metadata` as counter; (3) W2 through `bootctl` under the mainline
kernel, step 9, present; (4) who clears `slotb_starts` when a lease ends without the helper (8.2; options in the table of 8.8, open). Decided, not open: `set_active b`
is manual only; the helper never sets B active. Until phase 1 passes the
rule "never `set_active b`" stays.

### 8.8 Stale `slotb_starts` after a lease that ends without the helper

The question (open, owner): `slotb_starts` is cleared only by the helper, right
after it switched to A. If the lease ends some other way the file keeps its
value, the next lease starts from it, and it is shorter than 7.

**The helper cannot see these endings.** It runs only with `_b`, and LineageOS
on A must not read or write `/metadata/doha` (8.4). Nothing on the phone
notices that a lease ended, or that a new one began with the owner's manual
`set_active b`.

**Case 1: abl's 7 tries run out first.** abl takes one try per normal start of
B. The helper takes one count per start that reaches late-fs (8.9). A start that
dies before that (bootloader load, kernel panic, hang in the kernel or early init)
costs abl a try but adds no count. So when abl gives up, the file holds some
`k` from 0 to 7, usually below 7 after early crashes, and 7 if every start
got as far as init. abl then switches to A with 7 tries, and the helper never
runs again on that lease.

**Case 2: manual `set_active a`** (or `fastboot set_active a`, `slot-fallback.sh`)
in the middle of a lease. The file holds the number of starts so far, `k`.

**What the next lease looks like.** The owner does `set_active b`: abl has 7
fresh tries, the helper starts from `k` and gives up at start `7 - k + 1`,
earlier than abl. Worst case `k = 7`: the first start counts 8, the helper
switches to A at once and, per 8.4, wipes `/data` first. The owner sees B
"fail" on its first boot, for no reason on B's side. Slot A is not at risk:
the error is always toward A, never toward a B that cannot leave.

**What the lease-of-7 design already covers.** Each point below is a side effect
of this question that needs no further work:
- No unsafe direction: stale values only shorten the lease. A missing or
  smaller count is covered by abl as backstop (8.5, "Count not written").
- Within a lease the two counters agree, because the helper never resets on a
  healthy boot (8.2), so the only disagreement is the carry-over between
  leases, not inside one.
- A corrupt file is read as N (give up), so garbage never lengthens a lease.
- The helper never marks B successful, so abl's count is never frozen by us.
- A fallback to A by abl gives A its own 7 starts (section 1); that is a
  separate counter and not affected by the file.
Not covered: a lease that starts with a leftover count, and the `/data` wipe
that comes with an early give-up.

**Options.**

| Option | Needs a build | Needs the owner | Risk to LineageOS slot A | Effort |
|---|---|---|---|---|
| (a) Accept a shorter next lease; log "start n/7" so it is visible, and tell the owner in the runbook | no (nothing beyond the planned helper) | decision only: accept the rule | none; fails toward A. Worst case is the `k = 7` early give-up with a `/data` wipe | none |
| (b) The installer (pack-257b, `install-set.sh` of PR 461) writes `slotb_starts = 0` on every install | yes for the file write path: `/metadata` is not reachable from fastboot, so it needs `adb root` on A (`rm`/write) or a helper-side stamp (see (f)); changes PR 461's "writes no `/metadata`" rule | yes: go-ahead for the first `/metadata` write by the installer and for changing 461's rule | low: one small file written from A; no partition, GPT or misc write. Covers only leases that follow an install; a second `set_active b` without a reinstall stays stale | small to medium: new step, new failure case when A has no root adb |
| (c) The helper resets when it sees the slot was switched, by comparing a saved boot id or slot-switch marker | yes | yes (approve the design) | none, if read-only | not workable as stated: a boot id changes at every boot, so it cannot tell a new lease from a restart inside one, and a marker would have to be written by the side that switched (abl, or A), which we may not change. Only the variant (d) below gives the helper a signal it can read |
| (d) The helper reads abl's retry count (GPT attribute bits, section 1) read-only and derives its count as `7 - retry`; no `slotb_starts` file for the lease at all | yes: a read-only GPT parser in the helper, host-testable against the phase 0 dumps | yes: approve replacing the `/metadata` counter (decision 2 of 8.7) and N tied to abl | none for A: read-only access, the helper writes nothing for this. Risk is in the parser (a wrong offset reads a wrong count; fail toward A as for a corrupt file) | medium: parser, selftest, a phase 0 readout to confirm the layout on a phone |
| (e) Manual step: before `set_active b` the owner deletes the file from A (`adb root; adb shell rm -f /metadata/doha/slotb_starts`), written into the runbook; `slot-fallback.sh` does not print it today, so adding the line to its plan output would be a script change (not in this doc's scope) | no | yes: the owner has to remember it | very low: one `rm` of a file the helper owns, from a LineageOS test build that has root adb; release builds have no root adb, so the owner uses (a) there | tiny, but depends on the owner |
| (f) Install stamp: the file holds the count and the build id of the set that created it (for example the `ro.build.fingerprint` or a hash of `vendor_b`); the helper resets the count when the stamp differs from the running image | yes | yes (approve the format) | none: B-side only, the helper writes its own file | small. Equivalent of (b) for every new install without any write from the installer. Same limit: no reset for a second lease with the same image |

**Decided 2026-12-24 (orchestrator, backlog 956): option (a).** Recommendation was: start with (a) for the first helper build: it adds
nothing, and the worst case is a lease that ends early toward A. Add (f) if
installs are frequent (every new set image starts with a clean count at no
cost to the installer or to A). Treat (d) as the proper fix if the owner wants
leases to be exactly 7, since it removes the second counter instead of
reconciling two; it is the only option that also covers a second lease on an
unchanged image. (e) is a fallback for the owner's own test builds. Do not
pick (c) as written, and do not make PR 461 write `/metadata` (b) unless the
owner wants that rule changed.

### 8.9 Implemented (backlog 956, edit-only, never run on the phone)

Decision: **option A of 8.8**, 2026-12-24, orchestrator (the table is the
orchestrator's own; `boot_b` writes are routine). Code, all in test builds only
(`device-test.mk`, so a release image has none; `build.sh` and
`container-build.sh` check that):

- `rootdir/test/doha_slot.sh`: `--active` (read-only GPT readout), `a`
  (dry run, exit 3), `a --write-gpt`, `a --auto`. **The only partition-table
  write in the helper (W2), RISKY per CLAUDE.md**: it refuses without
  `--write-gpt`, and `--auto` (used by the counter and `doha_return.sh`)
  refuses (exit 4) without the marker `/metadata/doha/slot_switch_enabled`,
  which the owner creates by hand only after the first run was approved.
  **The first real run needs the owner flagged first** (step 9: RAM boot,
  slot A active, owner present, battery 80 %+, GPT dumped in phase 0).
  Guards: slot `_b`, test build, the GPT itself says B is active (a RAM boot
  has the `_b` cmdline but A active: `set-active-boot-slot` on an active A
  would clear A's successful bit, so that case writes nothing), no
  `/dev/block/bootdevice` link beforehand. Mechanism as in 8.3: the link
  exists only around one `bootctl set-active-boot-slot 0`; dumps before and
  after (`/metadata/doha/gpt-{pre,post}-*.bin`); only entry type GUIDs,
  attribute byte 6 and the two CRCs may differ, both entry arrays equal, A the
  only active slot; otherwise exit 5, "do NOT reboot", restore needs the owner.
  **Post-write check (PR 916 review)**: both headers are read first
  (signature, entry size 128 and the entry count from bytes 80-87, entries
  at LBA 2 and at the last 33 sectors) and both pre entry arrays must be
  equal, else nothing is written. After `bootctl` every entry is compared
  with what `boot_ctl_set_active_slot_for_partitions(…, 0)` does [C,
  `hardware/qcom-caf/bootctrl/boot_control.cpp` 400-570, `UPDATE_SLOT`
  58-66]: for each `_a`/`_b` pair whose name is in `AB_PTN_LIST`
  (`gpt-utils.h:169`, mirrored in the script) A gets the type GUID of the
  entry that was active before (B's, so a swap) and byte 6 = 0x3F, B gets
  A's old GUID and its old byte 6 with only 0x04 cleared, all other bytes
  unchanged; pairs outside the list and every other entry unchanged; outside
  the entries only the header CRCs. A name only matches with its UTF-16 NUL
  after it. Exit 5 (bootctl failed or timed out after 30 s, or any
  mismatch) leaves `/metadata/doha/slot_switch_failed`: later runs refuse,
  so the "pre" dumps are never overwritten. The `bootdevice` link is removed
  on every exit (trap, also when a caller's timeout kills the helper).
  `--active` dumps to `/dev/doha_slot` (tmpfs), not `/metadata`.
  It never writes `misc` (AOSP's virtual A/B area sits at 32 KiB), never marks B
  successful, never switches to B.
- `rootdir/test/doha_slot_count.sh` (init service `doha_slot_count`, `late-fs`
  with `_b`; **moved from early-init after the second PR 916 review**: init
  queues `wait_for_coldboot_done` only after early-init
  (`system/core/init/init.cpp:1239-1243`), so `/dev/block/mmcblk0` may not
  exist yet there (first-stage init creates only the partitions it mounts),
  and `bootctl` needs servicemanager (`init.rc:513`, `on init`) and the qti
  boot HAL `vendor.boot-qti`, class `early_hal`, started by `class_start
  early_hal` on late-fs (`init.rc:691`); `/metadata` is a first-stage mount.
  It still waits up to 20 s each for the disk and for
  `init.svc.vendor.boot-qti=running`, and writes nothing without them): counts in `/metadata/doha/slotb_starts` as 8.2, N = 7, counts only
  when the GPT says B is active, corrupt or unwritable counter and battery
  under 25 % not charging give up. Without the marker file it only logs
  "would switch": abl's 7 tries stay the sole fallback. Nothing resets the file
  (option A): delete it by hand before `set_active b` for a full lease. On
  give-up, after a successful switch, it only sets `debug.doha.slot_giveup=1`;
  `doha-test.rc` starts `doha_return.sh doha-slot-lease` (service
  `doha_return_lease`) once `sys.boot_completed=1` too, because running
  `doha_return` (misc BCB, keep logs, `sys.powerctl`) from late-fs was never
  tested. Both helper calls are bounded (`timeout -k 5`: 20 s for `--active`,
  120 s for `a --auto`). `a --auto` refused (rc 1/3/4, nothing written): log,
  stay on B. rc 5 or a timeout (write tried, unchecked): `sys.powerctl
  reboot,bootloader` at once, the helper's "do NOT reboot into an OS". A B boot that never completes still meets A active at its next
  reboot (timer or abl).
- `doha_return.sh` (**changed after the PR 916 review**: the first version ran
  `a --auto` on every run, which exits 4 without the marker, so on today's RAM
  boots it stopped before the BCB). It asks the read-only `doha_slot.sh
  --active` first (bounded by `timeout -k 5 20`, output through a file in
  `/dev`). `a`: exactly the old path (BCB, `reboot,recovery`). `unknown`, no
  helper, an error or a timeout: since #1080 no BCB and no wipe, it stops in the
  bootloader, because with B active mainline's own recovery would now wipe
  mainline's `/data`. Only `b` runs `a --auto` (bounded, 120 s):
  0 carries on to the BCB; refused (no marker, guards: rc 1/4) means B stays
  active, so no BCB and no wipe but a plain `reboot,<reason>-slotb` (recovery
  would be B's kernel, see below; abl's tries lead back to A); rc 5 or a
  timeout (write tried, unchecked) stops in the bootloader with no further
  write, as a failed misc restore does. If `/metadata/doha/slot_switch_failed`
  is already there (an earlier switch failed its check) it goes to the
  bootloader the same way without even querying. The wake lock is taken
  before the query, as the old code took it right after the slot-suffix
  check. The `-tobootloader`/wipe modes run as before. **Difference from 8.4**: since #232 `doha_return.sh`
  reboots into recovery through a BCB in `misc` (bytes 0-831 only) instead of
  wiping `/data` itself. Recovery follows the active slot: in Qualcomm's
  reference abl a recovery boot on an A/B device loads `boot` plus the suffix
  of `FindBootableSlot()`, i.e. the active (bootable) slot (`recovery<suffix>`
  only with dynamic-partition support; doha has no recovery partition, its
  recovery is in `boot`) [C ref, LA.UM.8.11.1.c1
  `QcomModulePkg/Library/avb/VerifiedBoot.c` ~1373-1404,
  <https://git.codelinaro.org/clo/la/abl/tianocore/edk2>; Motorola's abl
  changes unchecked]. AOSP says the same for A/B devices
  ([source.android.com recovery
  images](https://source.android.com/devices/bootloader/recovery-images),
  [A/B implementation](https://source.android.com/docs/core/ota/ab/ab_implement)).
  So the switch to A must come first, else B's mainline kernel would be
  started as "recovery".
  `doha_timeout.sh` already calls `doha_return.sh`, so it needs no change.
- The helper does **not** replace the rule "never `set_active b`": B stays
  manual, `slot-fallback.sh --go` and `install-slotb.sh --go` (section 10;
  both flash `boot_b` first) are the only scripts that run it. `boot_b` still holds the old LineageOS image until then.
- Selftest `tests/doha-slot-selftest.sh` (in `run-host-tests.sh`): fake GPT
  disk, fake `bootctl`; checks refusals, that a RAM boot writes nothing, the
  compare catches stray changes, and no code path can reach slot A's
  partitions other than through the one `bootctl` call; the fake `bootctl`
  mirrors the qcom-caf code and nine faults of it must each give exit 5.
  `tests/doha-return-selftest.sh` covers `doha_return.sh` with a fake helper
  (missing, `a`, `unknown`, query error, query hang, `b` + switch ok /
  refused / failed / hung) and with the real helper on a fake GPT (A active
  with and without the marker: BCB and `reboot,recovery`), and runs the
  slot-A cases side by side with the default branch's `doha_return.sh`
  (`git show origin/master:…`): same reboot, misc bytes, device writes, logs
  and wake lock.
- **Stopping in the bootloader needs the host to notice.** Every "GPT state
  unknown" path (rc 5, a timed-out switch, a leftover `slot_switch_failed`)
  ends in fastboot mode, where nothing on the phone retries and the screen
  is the only sign. An unattended run therefore needs the host to look
  (`fastboot devices` lists the test unit) when the phone doesn't come back
  in adb, and the owner then restores from the dumps in `/metadata/doha`.
  These paths are only reachable after a write was tried, i.e. only with the
  owner's marker `slot_switch_enabled` in place.
Not verified on a phone: `bootctl` and `/dev/block/mmcblk0` access under the
mainline kernel and its SELinux domain `su`, `/metadata` and
`/dev/block/mmcblk0` present and `vendor.boot-qti` running at late-fs, the partition-table readout offsets on the real GPT (phone dump in
phase 0 step 3 should be fed to the selftest's parser first), and the
`reboot,recovery` behaviour of abl with A active, `awk` (one-true-awk,
`system/core/shell_and_utilities`) and toybox `od -w`/`timeout -k` as the helper
uses them, and the `debug.doha.slot_giveup` + `sys.boot_completed` trigger.

## 9. The A/B errors in every mainline boot's log (desk analysis, 2026-12-22)

Seen in `~/doha/mainline/logs/p1223f-1/dmesg-b1.txt` (mainline from slot B via
`fastboot boot`, slot A = LineageOS stays active). Nothing here was run on
the phone; labels as in the header, **[L]** = line in that log.

**Safety first.** Slot B's `boot_b` holds an old LineageOS boot image, so
`set_active b` is forbidden (section 2: the timer and watchdog would no
longer fall back to LineageOS). The boot HAL failing to open the slot
metadata is therefore **protective** today: nothing on the mainline image
can change the active slot or any slot flag. Any change that lets bootctl
write (markBootSuccessful, setActiveBootSlot, update_engine) is an owner
decision, like every GPT/slot-flag change; this section only proposes.

| Message | Cause | Harm? |
|---|---|---|
| `bootcontrolhal: get_number_slots: Failed to open bootdev dir (No such file or directory)` x6 [L 582, 584, 1803-1811] | The product uses `android.hardware.boot-service.qti` (`device.mk`). `get_number_slots()` does `opendir("/dev/block/bootdevice/by-name")` and counts entries named `boot*` [C, `boot_control.cpp:52,269-296`]. Mainline has no `/dev/block/bootdevice` link: the 4.14 product made it in `init.target.rc`, the mainline `init.doha.rc` doesn't (the by-name links exist under `/dev/block/platform/soc@0/4744000.mmc/by-name`, which is the `androidboot.boot_devices` path). The HAL returns 0 slots. | No. It's only logged; a HAL with 0 slots keeps running. |
| `bootcontrolhal: Invalid slot number` / `is_slot_marked_successful: Argument check failed` / `vold: IsSlotMarkedSuccessful(0) failed ... Invalid slot 0` [L 586-588] | vold's `NeedsCheckpoint()` calls `IsSlotMarkedSuccessful(GetCurrentSlot())` [C, `vold/Checkpoint.cpp:241`]. With `num_slots <= 1` `get_current_slot()` returns 0 **before** it reads `ro.boot.slot_suffix`, so vold asks about slot 0 although the suffix is `_b` [C, `boot_control.cpp:298-315`]. The sanity check (`slot > num_slots - 1`) then rejects slot 0. | No. The code says "In case of INVALID slot ... we do not perform checkpoint": `value_or(true)` means no checkpoint, which is what we want (no `/data` rollback logic on a test image). |
| `init: DM_DEV_STATUS failed for system_a: No such device or address` x3 + `[libfs_mgr] Could not set up logical partition, skipping!` [L 1832-1873] | Not first-stage init. Right after the slot A/B lines, system_server's `DexOptHelper.requestCopyPreoptedFiles()` sets `sys.cppreopt=requested` (needs `ro.cp_system_other_odex=1`), and `system/etc/init/cppreopts.rc:26` runs `mount_all /system/etc/fstab.postinstall` [C]. That fstab lists `system` with `slotselect_other`: the **other** slot, `system_a` while we run from `_b`. Our retrofit super has no active dm device `system_a`, so fs_mgr skips the logical entries; its last entry (`/dev/block/by-name/system`, no `logical`) mounts the physical `system_a` partition read-only, which shows as `EXT4-fs (mmcblk0p78)` [L 1873]. | No. Read-only mount of LineageOS's `system_a` for a few ms, then `umount_all`. It only tries to copy pre-optimised dex files; with an empty result the property goes to `finished`. Not seen to cost boot time [G: ~1.2 s between 32.6 and 33.0 in this log]. |

What the HAL does **without** the link when something asks it to write
[C]: `update_slot_attribute()` `stat`s `<dir>/<ptn>_a` for each A/B partition,
gets "missing", `continue`s, and returns success. So `markBootSuccessful`
(vold's checkpoint commit) is a silent no-op, and `set_active_boot_slot`
likewise skips every partition [C, `boot_control.cpp:152-200`]. A hazard to
remember: with 0 slots `get_current_slot()` returns 0 = **`_a`**, so if the
link ever appeared for the HAL's `mark_boot_successful` but the slot-count
shortcut stayed (it can't: both read the same directory), it would mark A.
In practice they move together.

Does anything user-visible depend on it? **No** [C/G]: no checkpoint
(`NeedsCheckpoint` false), no boot-complete marking (that is what we want
until phase 2), OTA and `update_engine` aren't used on mainline (the
`update_engine.rc` trigger on `ro.boot.slot_suffix=*` [L 1561] only starts a
service nobody calls), and `update_verifier` hasn't been seen running. Not
verified on the phone: whether `update_verifier` is even in the image's boot
path (it only matters with `ro.virtual_ab`/A/B OTA flags).

### Options

- **A. Leave as is (recommended for now).** Zero risk, nothing writes the GPT;
  six lines of noise per boot. Cost: dmesg noise that may hide real errors
  when reading logs. Document it (this section) and filter it in
  `census`/log greps.
- **B. Provide `/dev/block/bootdevice` permanently so the HAL works.** The
  qti HAL has **no read-only mode**: the same directory serves reads and
  writes, so vold's `markBootSuccessful` at boot would write `boot_b`'s
  "successful" bit and reset its tries: B would then never fall back to A.
  That is the exact failure section 2 warns about. **Rejected** for the
  lease; for the persistent install the owner chose a gated, boot-window
  form of it (10.6). (Section 3's
  design, a link that exists only while `doha_slot.sh` runs, is the safe
  variant of this, owner go-ahead needed per step.)
- **C. A tiny stub boot HAL in `mainline/` (own service, same AIDL
  interface):** `getNumberSlots` = 2, `getCurrentSlot` from
  `ro.boot.slot_suffix`, `isSlotMarkedSuccessful` = false, `isSlotBootable`
  = true, every setter returns OK without writing. Removes all three log
  groups except the `cppreopt` one, and makes "mainline can't touch the slot
  flags" a property of the code rather than of a missing symlink. Risk: low
  (no storage access; a few dozen lines), but a stub that says "not
  successful" changes vold's behaviour: `NeedsCheckpoint` would become true
  and start the checkpoint logic, so return "successful = true" instead,
  which hides that nothing was marked. Needs a build and a boot to check.
  Proposed, not implemented; the owner decides whether the noise is worth it.
- **D. AOSP default boot HAL (`boot-service.default`)**: writes slot state to
  `misc`, which Motorola's abl ignores, but it also writes the misc
  partition that LineageOS recovery reads. Not recommended: a different
  write target without removing the confusion.
- **For the `cppreopt` line only:** set `ro.cp_system_other_odex=0` in the
  product (it is a build property, no storage involved) so the postinstall
  mount isn't tried at all. Safe and tiny, but untested; do it together with
  C if C is ever built.

Recommended: **A** now. If the log noise starts to matter, **C** (plus
`ro.cp_system_other_odex=0`); the real phase-2 slot writes stay with
`doha_slot.sh` (section 3), step by step with the owner.

## 10. Persistent install on slot B (#87 line 3, desk work 2026-12-24)

**Owner's decision (2026-12-24, chat):** mainline lives on slot B **without
the bring-up timer**, LineageOS stays on slot A, and going back is `fastboot
set_active a` plus a userdata wipe. #87 line 3: "boot_b and super written
once, no bring-up timer, its own userdata, survives 5 reboots; how to get
back to LineageOS is written down and tested once". Line 8 then has the owner
carry the phone on mainline for 3 days. This differs from the lease of
sections 2 and 8: B is home for the stay, A is the way back. Nothing below has
run on the phone yet.

### 10.1 What marks slot B successful today: nothing

**Superseded for images built after PR "slotb-successful-252" (10.6):**
those mark B at every boot without the timer. What follows describes the
images up to p1237 and every image with the timer.

- abl decrements B's retry count on every normal start until B is marked
  successful (section 1). `set_active b` gives 7; the **8th power-on falls
  back to A** (A gets 7 tries, its successful bit cleared), where LineageOS
  hangs on mainline's `/data` (#215).
- Android's path is vold, not update_verifier: the mainline fstab has
  `checkpoint=fs` on `/data`, so update_verifier defers
  (`update_verifier.cpp:370-395`, `supportsCheckpoint`), and
  `ActivityManagerService` calls `commitChanges` at boot completion
  (`ActivityManagerService.java:5954-5959`) -> vold `cp_commitChanges` ->
  `IBootControl::markBootSuccessful` (`vold/Checkpoint.cpp:258-276`) [C].
- The product has the qti HAL (`android.hardware.boot-service.qti`,
  `device.mk`) and `bootctl` (`device-test.mk`), but the HAL works on
  `/dev/block/bootdevice/by-name`, which the mainline image doesn't create
  (section 9): `get_number_slots` is 0, `update_slot_attribute` skips every
  partition and returns success, so vold logs "Marked slot as booted
  successfully" and **nothing is written** [C + P].
- `doha_slot.sh` never marks B (8.3 W5, forbidden), and abl's fastboot has no
  "mark successful": its `set_active` writes 0x3F (retry 7, **not**
  successful).

What a mark would write [C, `hardware/qcom-caf/bootctrl/boot_control.cpp`
152-264, 298-361]: `mark_boot_successful` takes the slot from
`ro.boot.slot_suffix` (**not** from the GPT's active bit; with 0 slots it
returns slot 0 = A), and ORs 0x40 into byte 6 of the `<ptn>_b` entry of
every `AB_PTN_LIST` partition, in the primary and the backup GPT, then
rewrites the CRCs and commits the whole GPT (once per partition). Nothing of
A's entries changes. postmarketOS needs the same on Qualcomm A/B phones: its
`qbootctl -m` (a Linux port of this HAL) runs as a boot service, "otherwise
the bootloader will switch to the inactive slot after 7 reboots" [W].

### 10.2 Decision for the owner: marking B (a GPT write, flagged)

Any mark is a write to both GPT copies from the mainline kernel, which has
never written the GPT (CLAUDE.md: flag it). The options:

| | What | Line 3 | Line 8 (3 days) | Risk to slot A | Cost |
|---|---|---|---|---|---|
| A | **No mark** (today): a 7-start lease. Refresh by hand with `fastboot set_active b` from the bootloader (abl's own write, resets to 7) | passes: install boot + 5 reboots = 6 starts | a crash, watchdog or extra reboot or two in 3 days reaches the 8th start: LineageOS on mainline's `/data`, PC needed (`return`) | none | none |
| B | **Helper marks B** (recommended for line 8): `doha_slot.sh b-ok`, a one-shot service after `sys.boot_completed=1` plus 120 s healthy, only with no timer in the cmdline, GPT says B active, `bootctl get-current-slot` = 1 with the link, B not yet successful. Same temporary `bootdevice` link, dumps and compare as W2 (8.9): only bit 0x40 of byte 6 of B's listed entries and the two CRCs may change, else exit 5, no reboot | passes | passes: B never falls back | the compare refuses any change to A's entries; the brick path is a bad whole-GPT write by `gpt-utils` (both copies, no known EDL loader, section 5). Smaller change than W2 (no GUID swap, no active bit) | a build, a selftest case, one attended first run |
| C | Permanent `/dev/block/bootdevice` link (one init line): vold marks at boot completion | passes | passes | the HAL marks the **cmdline's** slot, so every `fastboot boot` of a `_b` image with A active (test-boot.sh) also writes B's bit unless gated; checkpointing on B's first boots; `update_engine` and `bootctl` writes go live; no dump/compare | tiny code, broad effect |
| D | postmarketOS `qbootctl -m` as the service | as B | as B | as B (same GPT code), plus an unpinned extra source | more than B for no gain |

**Decided 2026-12-25 (owner): mark B at each boot through the stock HAL
path**, a gated form of C (10.6): the link exists only from post-fs-data
to boot completion, only on `_b` and only without the timer. That removes
C's RAM-boot and timer-image cases and the always-live bootctl/update_engine
writes, and keeps Qualcomm's code as the only GPT writer; B's dump/compare
was dropped for it (the HAL has done the same write on this phone at every
LineageOS boot). The recommendation below was the one before that decision.

**Recommendation (2026-12-24):** install now with **A** (line 3 needs no new GPT writer),
and decide **B** before line 8: first run attended (owner present, battery
80 %+, PC attached, phase 0 GPT dump on the host), dumps compared before any
reboot, then 5 more reboots to see the retry count stop. With B in place a
crash loop no longer falls back by itself: vol-down + power to fastboot, then
`install-slotb.sh return --go`. `doha_slot_count` must then skip a successful
B (or the image ships without the marker `slot_switch_enabled`, see 10.3).

### 10.3 Procedure

Script: `mainline/android/install-slotb.sh` (dry run by default; `selftest` in
`run-host-tests.sh`). It sources `slot-fallback.sh` for the same checks and
uses the same super commands as `test-boot.sh run ... super`.

1. Image dir with `boot.img`, `super_system.img`, `super_vendor.img` whose
   cmdline has `androidboot.slot_suffix=_b` and **no**
   `androidboot.doha.timeout` (the script refuses a timer image in every
   mode). No repack tool removes the token today: build with `CMDLINE_EXTRA`
   without it and `SELINUX_NO_RETURN=1` (`build.sh`), `ADB_KEY` kept.
2. Phase 0 step 2's firmware hash dump (A = B), battery 80 %+.
3. Phone in fastboot on slot A: `install-slotb.sh <dir>` (prints the plan,
   no fastboot call), then `install-slotb.sh --go --battery-pct N
   --fw-hashes FILE <dir>`: erase userdata, flash `system_b`, `vendor_b`,
   `boot_b`, check slot a, `set_active b` (typed), check slot b, reboot.
   Refuses: another serial, unit not in fastboot, slot not a (reinstall:
   `fastboot set_active a` first), image too big, no terminal, battery or
   firmware checks; stops on abl's "risk of bricking HW".
4. If a test image ever had `/metadata/doha/slot_switch_enabled` created,
   remove it (`adb root; adb shell rm -f /metadata/doha/slot_switch_enabled
   /metadata/doha/slotb_starts`): with it, `doha_slot_count` ends the install
   at start 8 with a wipe (8.9). Without it it only logs.
5. Line 3 check: a file in `/data/local/tmp`, then 5 x `adb reboot`; each time
   `ro.boot.slot_suffix` = `_b`, the file still there. That is 6 of B's 7
   starts: end with step 6 (or mark B first, 10.2).

`install-slotb.sh` also has a path for a borrowed daily-use phone with the Himax
panel, which starts from slot b and never calls `set_active` (see the comment at
the top of the script). It hasn't been used on a phone.

### 10.3a Updating an install, `/data` kept (first run 2026-12-26: PASS)

`install-slotb.sh update <dir>` (dry run) / `update --go [--yes]
--battery-pct N --fw-hashes FILE <dir>`, with mainline **running** from slot B
and root over adb (since #1080; before that, in fastboot). It first reads the
bootloader message in misc: with recovery in the image (`RECOVERY.md`), an old
"Erase all data" request left there would wipe `/data` at the first start. A
request or an unreadable message refuses; `--clear-bcb` clears those 2 KiB. Then
it goes to fastboot by itself and flashes `system_b`, `vendor_b`, `boot_b` and reboots. No erase,
no `set_active`, battery 50 % or more, so apps and settings stay (added 2026-12-26: every image
during the 3-day trial would otherwise wipe the owner's phone). Refuses when
slot A is active, because `/data` is then LineageOS's. If the new image
doesn't boot, flash the previous image dir from fastboot with
`--no-bcb-check` (asks for a typed word: nobody knows then what is in misc) or
use `return`; slot B is marked successful, so abl doesn't fall back by itself.

First run, p1239-install to p1240-install at 73 %: booted in 61 s, a file in
`/data/local/tmp`, the installed app, the Wi-Fi network and `android_id` all
unchanged. abl clears B's successful bit when it flashes `boot_b`
(`slot-successful:b: no`, retry 7); the first completed boot sets it again
(`vendor.doha.slotb_mark=done`). Log: `~/doha/mainline/logs/install-1226/`.

### 10.4 The way back (tested once for line 3)

`install-slotb.sh return` (dry run) / `return --go`, phone in fastboot (from
mainline `adb reboot bootloader`, or vol-down + power): erase userdata,
`set_active a` (typed confirmation, or `--yes` since 2026-12-26 so Claude
can run it on the owner's request; stops on the bricking warning), check slot
a, reboot; then it waits for LineageOS's adb (a test build carries our key)
and runs CLAUDE.md's steps after a wipe: `settings put global
device_provisioning_mobile_data 0`, `svc data disable`, prints the SIM
operator and any `rmnet_data*` address. LineageOS has 7 tries on A and marks
A successful itself at boot completion. Never erases `misc`.

### 10.5 The 7-start fallback, unmarked B

Applies to images up to p1237, to timer images, and to the first boot after
each `set_active b` until it completes (10.6 has the marked case).

| Event | Result |
|---|---|
| Starts 1-7 (install boot, reboots, crashes, watchdog) | mainline, `/data` kept |
| 8th normal power-on | abl: B unbootable, A active with 7 tries: LineageOS hangs on mainline's `/data` (#215): `return --go` |
| Charger mode (off, cable in) | no try used, no fallback (section 2) |
| `fastboot set_active b` again | 7 tries again, `/data` kept (refresh, option A) |
| A LineageOS OTA from A | writes B: don't update LineageOS while mainline is in B (section 7) |

### 10.6 Slot B marked at each boot (owner, 2026-12-25; built, not yet run)

For #87 line 8 (3 days on mainline) the 7-start lease is too short, and the
owner accepts that a marked B no longer falls back to A by itself.

**How.** Android's own path does the mark, with the HAL already in the
image. At boot completion `ActivityManagerService.finishBooting` calls
vold's `commitChanges` (`ActivityManagerService.java:5959`, before
`sys.boot_completed=1` at :5991), which calls `IBootControl::markBootSuccessful`
first (`vold/Checkpoint.cpp:258-276`, also when no checkpoint runs). The qti
HAL fails only for lack of `/dev/block/bootdevice`, so `init.doha.rc`
provides it, to the directory that holds `by-name/`
(`/dev/block/platform/soc@0/4744000.mmc`, the `androidboot.boot_devices`
path of `BoardConfig.mk`, as in `doha_slot.sh`). Gates:

| Gate | Why |
|---|---|
| `ro.boot.slot_suffix=_b` | the HAL marks the slot of this property, not the GPT's active one |
| no `androidboot.doha.timeout` | a timer image is a lease test (sections 2 and 8) and relies on abl's count; `test-boot.sh` requires the timer unless `--attended` |
| link made at `post-fs-data` | vold decides at `/data`'s mount (`mount_all --late`, `fs_mgr` -> `vdc checkpoint needsCheckpoint`, cached for the boot) whether to checkpoint. With the link, an unmarked B would get f2fs `checkpoint=disable` (`checkpoint=fs` in `fstab.doha`), never tried on the mainline kernel; without it the HAL reports no slot and vold skips it |
| link removed at `sys.boot_completed=1` | the mark is done by then; afterwards bootctl, update_engine and `doha_slot.sh` see the old no-op HAL again (`doha_slot.sh` refuses while a link exists) |

`vendor.doha.slotb_mark` shows the state: `armed` (early-init, gates
passed), `linked` (post-fs-data), `done` (boot completed); a number is a
timer image's seconds (no link); unset on `_a`. `doha_slot_count.sh` stops
counting while it is `armed`/`linked`/`done`: abl doesn't count a marked B.

Why not the alternatives: option B of 10.2 (helper with dumps) and
postmarketOS's `qbootctl -m` both run the same gpt-utils write and need new
code or a new source; a byte-poking helper would be new GPT-writing code.
The stock path is the one LineageOS runs at every boot on this phone.

**What is written** [C, `hardware/qcom-caf/bootctrl` in
`~/android/doha-24.0-mainline`; the AIDL service builds
`1.1/libboot_control_qti/libboot_control_qti.cpp`, not the top-level
`boot_control.cpp` quoted in 9 and 10.1, same logic]:
`mark_boot_successful` (:555-592) takes the slot from `get_current_slot`
(:524, `ro.boot.slot_suffix`, 0 if fewer than 2 `boot_*` entries) and calls
`update_slot_attribute("_b", ATTR_BOOT_SUCCESSFUL)` (:156-270). For each name
of `AB_PTN_LIST` (`gpt-utils.h:169`) whose `_a` and `_b` links both `stat`
(:192, :206; a failed stat is skipped silently), it reads both GPT headers
and entry arrays from `/dev/block/mmcblk0` (`BLK_DEV_FILE`,
`gpt-utils.cpp:65`; eMMC because `ro.boot.bootdevice` doesn't end in
`.ufshc`), ORs 0x40 into byte 6 of the `<ptn>_b` attribute in the primary
and the backup array (:243-245), recomputes both entry-array CRCs and both
header CRCs (`gpt_disk_update_crc`, `gpt-utils.cpp:1454`) and writes primary
header block, primary array, backup header block, backup array with
`O_DSYNC` (`gpt_disk_commit`, :1491). One read-modify-write per pair: 26
pairs on doha (xbl xbl_config multiimgoem multiimgqti rpm tz abl hyp
keymaster cmnlib cmnlib64 devcfg dsp qupfw vbmeta dtbo uefisecapp fsg prov
logo oem boot system vendor modem bluetooth, from the 2026-11-10 GPT
backup). Nothing in A's entries, no GUID, active, retry or unbootable bit,
no misc, no other partition. Once B is marked the same bytes are written
again each boot (as on LineageOS). Unchanged by this: the service's start-up
`InitMiscVirtualAbMessageIfNeeded` (misc, already run every boot today).

**SELinux.** `hal_bootctl_default` already had rw on `gpt_block_device`
(`/dev/block/mmcblk0`) and getattr on the partition labels; `fsg_[ab]`
(`modem_efs_block_device`) was missing, which would have left fsg_b unmarked
(and made `doha_slot.sh`'s set-active check fail): added. `BLKSSZGET` is
allowed to every domain. vendor_init creates links in `/dev` (AOSP) and got
`block_device:lnk_file unlink` for the removal; the property has its own
type.

**Failure modes.**
- The HAL write fails (open, read or write of mmcblk0): `markBootSuccessful`
  returns an error, `commitChanges` fails and ActivityManagerService reboots
  ("Checkpoint commit failed") at every boot completion. B stays unmarked, so
  abl falls back to A at the 8th start, as before. Way out: fastboot,
  `install-slotb.sh return --go`.
- Power lost during a commit: the same exposure as every LineageOS boot; the
  primary copy is written before the backup.
- A crash loop on a marked B: no fallback. Fastboot (Power + Vol-down),
  `install-slotb.sh return --go`.
- An attended RAM boot of a `_b` image without timer while A is active marks
  B too. Harmless for the slot choice (AbDxe rule 1: B is not active, so A
  boots); it only means B wouldn't count down if A ever became unbootable.
- `fastboot set_active b` (and `install-slotb.sh --go`) writes 0x3F: B is
  unmarked again until its next boot completes.

**Test plan (next image, owner present):**
1. Before flashing, in fastboot: `fastboot getvar slot-successful:b` and
   `slot-retry-count:b` (`install-slotb.sh` prints both): expect `no`.
2. Boot the installed image; after boot: `adb shell getprop
   vendor.doha.slotb_mark` = `done`, `ls /dev/block/bootdevice` gone.
3. Proof in the log: vold's `Marked slot as booted successfully.` with **no**
   `bootcontrolhal: get_number_slots: Failed to open bootdev dir`, `Unable to
   stat block device`, `Failed to ... for` or `Checkpoint commit failed`
   lines and no `avc` for `hal_bootctl_default` (`logcat -d -b all | grep -E
   'bootcontrolhal|Marked slot|Checkpoint|hal_bootctl'`). vold's line alone
   proves nothing: it was logged before too.
4. `adb reboot bootloader`: `slot-successful:b` = `yes`, `slot-retry-count:b`
   unchanged by later boots, `slot-successful:a` and `slot-retry-count:a` as
   in step 1.
5. Two more reboots: the retry count of B stays put. A timer image (RAM boot)
   shows `vendor.doha.slotb_mark` = its seconds and no link.

Sources: [W] [qbootctl](https://github.com/linux-msm/qbootctl) and its
[gpt-utils.h](https://raw.githubusercontent.com/linux-msm/qbootctl/main/gpt-utils.h)
(byte 6 bits: active 0x04, successful 0x40, unbootable 0x80;
`/dev/disk/by-partlabel`), postmarketOS
[pmaports MR 3190](https://gitlab.com/postmarketOS/pmaports/-/merge_requests/3190)
(service marking boots successful on OnePlus 6 / SHIFT6mq), Debian's
[qbootctl.service](https://sources.debian.org/src/qbootctl/0.2.2-1/debian/qbootctl.service)
(oneshot `qbootctl -m` after boot), AOSP
[A/B implementation](https://source.android.com/docs/core/ota/ab/ab_implement).
[C] `~/android/doha-24.0`: `hardware/qcom-caf/bootctrl/boot_control.cpp`,
`system/vold/Checkpoint.cpp`, `bootable/recovery/update_verifier/update_verifier.cpp`,
`system/extras/bootctl/bootctl.cpp:239` (`mark-boot-successful`); for 10.6
also `~/android/doha-24.0-mainline`:
`hardware/qcom-caf/bootctrl/1.1/libboot_control_qti/libboot_control_qti.cpp`,
`hardware/qcom-caf/bootctrl/gpt-utils/gpt-utils.cpp`,
`system/fs/fs_mgr/fs_mgr.cpp:1232`, `system/vold/Checkpoint.cpp:229-345`,
`frameworks/base/services/core/java/com/android/server/am/ActivityManagerService.java:5954-5991`,
`device/motorola/common/rootdir/vendor/etc/init/hw/init.target.rc:66` in
`~/android/doha-24.0` (the 4.14 link).
