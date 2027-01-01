# SELinux enforcing on the mainline image: denial ledger (#231)

Every distinct `avc: denied` group in the mainline image logs
`~/doha/mainline/logs/p1220b` to `p1223b` (dmesg and logcat, deduped; 107
raw scontext/tcontext/tclass/perm groups, merged below where only the
target type differs). The image boots enforcing by default; how and why is
in [ANDROID-USERSPACE.md](ANDROID-USERSPACE.md) section 24 ("Enforcing is
the default"), the policy and its neverallow check in
[SEPOLICY.md](SEPOLICY.md), the last unattended run in
[P1222E-PLAN.md](P1222E-PLAN.md). This page is only the ledger; the
per-denial reasoning for the early groups is in section 24's table.

Policy state below is `origin/master` (it holds `e390cdc`, `f69f702`,
`d68efa9`, `d289eee`), also on `p1223b-product` and `p1223c-product`.
Image p1223b was built and booted with all four. It is the latest clean
enforcing boot: `check.sh` item 13 PASS (`PASS selinux_mode: Enforcing`,
`PASS avc_denials: dmesg 0, logcat 0, shell domain excluded`, in
`~/doha/mainline/logs/p1223b/check.txt`). p1223c was booted later the same day (8 denials, all row 30); see
the boot table below.

## Acceptance rule

#231 can close when one enforcing boot plus one `check.sh` run (item 13,
`avc_denials`) shows **zero denials whose scontext is not `shell`**, in
dmesg and logcat, counted with `avc-triage.py` (PR #408: "N denials
(deduped), 0 from shell"; `avc-triage.py census LOGS...` matches every
group against this ledger and lists the uncovered ones). Harness denials (scontext `shell`: our own
`adb shell` probes) don't count, and no policy is added for them. Mode must
read Enforcing, and the run must include the open items listed in
ANDROID-USERSPACE.md ("Open before #231 can close": suspend, call, GNSS).

## Enforcing boots so far, against the reboot criterion

#231's own stop condition (ticket body) is stricter than the acceptance
rule above: **three reboots in enforcing** with touch, display, Wi-Fi, BT,
audio and modem working and no avc denials other than documented noise,
adb still up. Table of every enforcing boot with logs (checked 2026-12-22
from `~/doha/mainline/logs/`; "domain denials" = `avc-triage.py` domain
groups' lines, shell harness excluded; all runs are 2026-12-22). A
`test-boot.sh restart` is a real reboot (a fresh `fastboot boot` of the
same image on kept `/data`), so it counts as a reboot but not as a new
image.

| Image | Log folder | Enforcing, how verified | Reboots in run | Domain denials | Notes |
|---|---|---|---|---|---|
| p1222d | `p1222d`, `p1222d-a` | `ro.boot.selinux`, `check.sh` selinux_mode PASS | 0 (1 boot) | 19 (system_suspend 10, hal_light 8, nfc 1) | check FAIL avc_denials; rows 1 to 3 |
| p1222e | `p1222e-a`, `p1222e-b`, `p1222e-run` | same | 2 boots, 6 restarts (`restart-g1..3`, `h1..3`) | 10 per checked boot (system_suspend 10) | check FAIL avc_denials; the restarts kept no avc counts; image had the old `inputN` genfscon lines |
| p1223a | `p1223a` | same | 0 (1 boot) | 0 (logcat 0; dmesg unreadable, shell not root) | clean on logcat evidence only; check.sh 13 PASS; Wi-Fi and modem not exercised there (`check.run.txt`) |
| p1223b | `p1223b` | same | 0 (1 boot) | 0 (logcat 0; dmesg unreadable, shell not root) | clean on logcat evidence only; check.sh 13 PASS; row 1 verified gone |
| p1223c | `p1223c` | `ro.boot.selinux`; every domain avc line has `permissive=0`; no `check.sh` run; `getprop.txt` saved | 0 (1 boot) | 8 (doha_spk_prot -> kmsg devices) | row 30, fixed by PR 478 afterwards |
| p1223c | `p1223c-2` (+ `-nfc`, `-chg`) | `permissive=0` on the avc lines only | 0 (fresh `/data` boot of the same image) | 8 (same group) | no `check.sh`, no `getprop.txt` saved (p1223c has one) |
| p1223d | `p1223d-1` | `ro.boot.selinux`, `check.sh` PASS, `androidboot.selinux=enforcing` in the last boot's dmesg | 3 restarts after the first boot (4 boots) | 0 on the first boot (dmesg 0, logcat 0, `avc-triage.py`: 0 domain groups); 0 in the last restart's dmesg (`dmesg-final.txt`, no logcat) | restarts 1 and 2 saved only the battery-restore dmesg, no avc data; `vendor.doha.audio.spkprot` ready, so row 30 is gone |
| p1223d (CFI kernel) | `p1223d-cfi-1` | `ro.boot.selinux`, `check.sh` PASS (avc item) | 0 (1 boot) | 0 domain denials (dmesg-final 0, logcat 0); 4 shell-domain denials (dmesg-final; 2 in logcat, one event) from our own `dmesg`, `cat` and `ip` probes, excluded as in check.sh | dmesg readable (`dmesg-final.txt`, whole boot); `dmesg.txt` is still `klogctl: Permission denied`; counted: yes (kernel is CFI permissive, SELinux is enforcing) |
| p1223f | `p1223f-1` (+ `p1223f-1b`, same boot after ~15 min of use) | `ro.boot.selinux` = enforcing, `check.sh` selinux_mode PASS on every boot, `permissive=0` on the shell avc lines | 4 restarts: `r1`, `r2`, `rq` (quick, ~25 s after boot_completed, not censused, no avc data), `r3`; 5 boots, 4 with data | 0 on every censused boot: boot 1 (dmesg 0, logcat 0, `avc-triage.py census`: 0 domain groups, before and after the use phase of Wi-Fi, BT, NFC, audio-init, USB switch, screen off 5 min), `r1`, `r2`, `r3` (dmesg + logcat each, 0 denials, `check.sh` avc item PASS) | boot 1: 2 shell-harness groups (H1 syslog_read, H5 net_data_file search, 1 each, ledger known); restarts 0. No new denial group, 0 uncovered. `check.sh` 15 PASS, 0 FAIL, 2 SKIP (wifi: no network, modem_sim: no SIM) on every boot. Comment 15000 on #231 said 5 restarts; it was 4 |
| p1223m2 | `p1223m2-2` (+ `p1223m2-2-r1`, `-rq`, `-r2` check runs) | `check.sh` selinux_mode PASS (Enforcing) on every boot | 3 restarts: `r1`, `rq` (quick, ~25 s after boot_completed, censused this time), `r2`; 4 boots | 0 domain groups on every boot (`avc-triage.py census` over root dmesg + logcat -b all: boot 1 early, boot 1 after ~15 min of use (Wi-Fi off/on, BT off/on, NFC, audio-init 17 pass, USB check, screen off 5 min), `r1`, `rq`, `r2`; `check.sh` avc_denials PASS on the restarts) | boot 1: 2 shell-harness groups (H1 syslog_read, H5 net_data_file search, 1 each), restarts 0. 0 uncovered. On master `140da4c` plus PRs 610/613/615/626/628/631 |
| p1223j | `p1223j-1` | `check.sh` selinux_mode PASS (Enforcing) | 0 (1 boot) | 0 (dmesg 0, logcat 0; `avc-triage.py census`: 0 domain groups, 0 uncovered; 1 shell group, `syslog_read`, row H1) | on `p1223j-product` (master `d3a46f7` plus the branches of PR 565 (its mkdir dropped), 613 and 615, all unmerged); rows 31 to 33 absent; no SIM, Wi-Fi not configured |
| p1223k | `p1223k-1` | `check.sh` selinux_mode PASS (Enforcing) | 0 (1 boot) | 0 (dmesg 0, logcat 0; `avc-triage.py census`: 0 domain groups, 0 uncovered; 1 shell group, `syslog_read`, row H1) | on `p1223k-product` = `p1223j-product` plus the doha_return read-only fix; same sepolicy as p1223j; no SIM, Wi-Fi not configured, mobile data off |
| p1221y | `p1221y` | `ro.boot.selinux`, selinux_mode PASS | 0 | crash-loop recovery run, see rows 19 to 28 | not clean |

(Earlier enforcing images p1221d to p1221k have logs and mostly passed
`selinux_mode`, but predate the policy work and the avc counters, so they
are left out.)

**Verdict (2026-12-22): the denial half of the criterion is met in
effect, the full reboot criterion is not.** Eight clean enforcing
boots exist on five images, with 0 domain denials and `check.sh` item 13
PASS each: six on dmesg + logcat (p1223d-1 first boot, p1223d-cfi-1, and
p1223f-1's boot 1 and restarts r1, r2, r3) and two on logcat only
(p1223a, p1223b: their `dmesg.txt` is "klogctl: Permission denied", the
shell was not root, so the dmesg half is vacuous). p1223d-1 rebooted three
times on top of its first boot, but only p1223f-1 has data on each reboot (the
quick restart `rq` is not counted: no census). What is missing:

1. **Evidence for three reboots in a row on one image: met by p1223f-1
   (2026-12-22)**: restarts r1, r2, r3 each have dmesg + logcat, 0 avc and
   `check.sh` PASS. The old gap, on p1223d-1 only
   the first boot has a full dmesg + logcat + `check.sh`, and only the last
   restart has a dmesg (0 avc); restarts 1 and 2 have none.
2. **The functional half.** Every clean run has Wi-Fi SKIP (no network
   configured) and modem SKIP (no SIM), and audio was checked only as "card
   present, audioserver up", with no sound played. The criterion lists
   Wi-Fi, audio and modem as working, so one enforcing run with a Wi-Fi
   network, a SIM (the data-plan one, see the data rule) and a played sound must be
   clean as well. That also covers the ANDROID-USERSPACE.md items "suspend,
   call, GNSS" the acceptance rule above asks for.
3. Rows 4 to 7 (NTFS card) and 9 (camera fd) stay unexercised; they need
   their feature run in enforcing, not another plain boot.

So: one enforcing run with a Wi-Fi network, a SIM and a played sound (item 2)
would meet the criterion; the three-restart half is done (p1223f-1).

Notes on reading the table:
- "seen in" is the log directory prefix (`p1221y` includes `p1221y2`).
  p1220b and p1220c were permissive images, so their rows there are
  would-be denials. All other images were enforcing.
- Fixture strings in `p1222e-run/tools/tests/` (`hal_foo`, `a`/`b`) are
  test data of `avc-triage.py`, not denials, and are left out.
- p1221y has a crash-loop recovery in `phone/` (291 denials in one logcat);
  the p1221y-only rows come from there.

## Domain denials (count against the rule)

| # | Group (scontext -> tcontext:tclass {perm}) | Seen in | Disposition | Note |
|---|---|---|---|---|
| 1 | system_suspend -> sysfs:file {read} (276) | p1222d, p1222e | fixed in `e390cdc`, reworked in `f69f702`, warning in `d68efa9`; **verified gone in p1223b** | wakeup-source dirs labelled `sysfs_wakeup` by stable parent device (pwrkey, resin, spi2, i2c1, gpio-keys). p1222e still had the old inputN lines; p1223b shows 0 denials and system_suspend started. The denials carry no path. Himax touch not covered. |
| 2 | hal_light_default -> sysfs_backlight:dir {search} (80) | p1222c (permissive), p1222d | fixed in `e390cdc` (dontaudit), **verified gone in p1222e** | HAL probes the backlight; the composer owns it |
| 3 | nfc -> nfc_vendor_data_file:dir {search} (15) | p1222d | fixed in `e390cdc` (allow), **verified gone in p1222e** | relabelling as `nfc_data_file` fails a neverallow |
| 4 | mediaprovider_app -> fuseblk:lnk_file {getattr} (1757) | p1222e | fixed in `d289eee`, in p1223b, not exercised: no NTFS card mounted; **unverified** (#367) | ntfs-3g junctions show as symlinks on NTFS microSD cards; rule is in `sepolicy/system_ext/private/mediaprovider_app.te`. No neverallow hit by hand check (ANDROID-USERSPACE.md section 24) |
| 5 | vold, fsck_untrusted -> vold_device:blk_file {ioctl} (12) | p1222e | fixed in `d289eee` (allowxperm BLKROGET, BLKBSZSET), in p1223b, not exercised: no NTFS card mounted; unverified | NTFS card |
| 6 | fsck_untrusted -> fuse_device:chr_file {getattr} (24) | p1222e | fixed in `d289eee` (dontaudit), in p1223b, not exercised: no NTFS card mounted; unverified | probe |
| 7 | vold -> modem_efs_block_device:blk_file {getattr} (3) | p1222e | fixed in `d289eee` (dontaudit), in p1223b, not exercised: no NTFS card mounted; unverified | nothing grants access to the EFS partition |
| 8 | hal_camera_default -> default_prop:file {read} (220) | p1221n, p1221w, p1221y | fixed in `66fdc7b` (dontaudit); not seen since p1221y | property with no label of its own |
| 9 | hal_camera_default -> hal_graphics_composer_default:fd {use} (28) | p1221n | **closed (#231)**: not seen in enforcing runs that exercised the camera: p1222e-cam (capture, `permissive=0`), p1223c, p1223d-1, p1223f-1 (camera provider up, capture lines, 0 `hal_camera_default` denials) | no rule: the denial went away with the camera fixes after p1221n; no function lost to evidence |
| 10 | doha_usb_bind -> configfs:dir {write, add_name}, configfs:file {create} (35) | p1220c, p1221a | fixed in `aa9648e` (dontaudit, harmless) | |
| 11 | doha_usb_bind -> self:capability {dac_override, dac_read_search} (27) | p1220c | **closed (#231)**: only in p1220c-kmusb (permissive); p1223f-1 (`androidboot.selinux=enforcing`) ran `doha_usb_bind`, `bound ffsmtp,adb`, 0 denials, no `dac_*` | access by group, not `dac_override` (`doha_helpers.te`); no rule needed |
| 12 | hal_camera_default -> shell_data_file:file {getattr} (8) | p1221x | leave: test file under `/data/local/tmp` read by a camera test | harness artifact |
| 13 | mediaprovider_app -> shell_data_file:dir {search, getattr} (63) | p1221u, p1221y | leave: MediaProvider walking a `/data/local/tmp` path our harness created | harness artifact; recheck |
| 14 | perfetto -> shell_data_file:file {write} (4) | p1221q | leave: perfetto trace started by `adb shell` | harness artifact |
| 15 | installd -> bt_firmware_file, firmware_file, vendor_fsg_file:filesystem {quotaget} (3) | p1221x | `doha_fsg_file` is silenced (`b737a80`); the three other types are **not in our policy**, so no dontaudit possible (an undefined type fails the build) | our image defines and mounts only `doha_fsg_file` (fsg, `doha-modem.rc`) and labels no `bt_firmware_file`, `firmware_file` or `vendor_fsg_file` (those are Qualcomm `device/qcom/sepolicy` names, not included in `BOARD_VENDOR_SEPOLICY_DIRS`). Those denials came from a probe boot with other labels (p1221x): recheck the denial's `tcontext` on the next enforcing boot. No neverallow covers `quotaget` for installd (AOSP's only one is `appdomain`); AOSP allows `installd labeledfs:filesystem quotaget` p1223j-1 and p1223k-1 (both carry PR 610, which adds no rule): no installd denial at all, so the recheck found nothing; row stays a recheck, not a fix. |
| 16 | platform_app -> doha_sim_approval_prop:file {read} (18); doha_simapproval -> radio_service:service_manager {find} (2) | p1221z, p1222a | obsolete: the SIM approval (#306) was dropped with the per-SIM consent (#229, PR 326), so the property and domain no longer exist | the property and domain existed only on the `int-p1221z`/`int-p1222a` branches; `8dda302` notes the app runs in `platform_app` |
| 17 | platform_app -> bluetooth_finder_prop:file {read} (6) | p1221y | leave: not our policy; recheck | AOSP property read by the Bluetooth finder UI |
| 18 | hal_fingerprint_default -> build_bootimage_prop:file {read} (2) | p1221y | fixed (dontaudit in `sepolicy/vendor/hal_fingerprint_default.te`); **unverified**, needs an image test | the FPC HAL reads `ro.bootimage.build.fingerprint` at start (2 lines per start, only in the crash-loop log; absent from p1223 runs, which predate the rule). Not needed for function (`fingerprint-fpc.md`), so no allow. `build_bootimage_prop` is AOSP's public type in `property.te`, so the dontaudit compiles; AOSP's only neverallow on it is `property_service set` |
| 19 | init -> init:capability {sys_ptrace} (190) | p1221y | leave: crash-loop recovery only; not seen in p1221y2 or later | recheck |
| 20 | init -> vold_data_file, keystore_data_file, credstore_data_file, misc_logd_file:dir,file {relabelfrom} (20) | p1221y | leave: crash-loop recovery (`restorecon` of `/data` after a failed first boot); recheck on a wipe | |
| 21 | crash_dump -> keystore:process {ptrace} (15) | p1221y | leave: AOSP behaviour while keystore crashed | recheck |
| 22 | vendor_init -> default_prop, bluetooth_prop, persist_debug_prop, radio_prop:property_service {set} (7) | p1221y | **dontaudit (#231)**: p1221y only; not an `.rc` but the vendor `build.prop` (init loads it as vendor_init): `ro.lmk.threshold_decay`, `persist.demo.hdmirotationlock`, `bluetooth.profile.{tbs,vc}.server.enabled`, `ril.subscription.types` from `device/qcom/common` and the LineageOS device tree's `props/`; `persist.debug.wfd.enable` and `ro.product.bevice` (typo upstream) from its `build_doha.prop` | LineageOS/AOSP behaviour, not our gap: AOSP keeps vendor_init off these classes. The properties stay unset and nothing needs them (no LE Audio, CDMA, Miracast, HDMI; lmkd has defaults). `dontaudit` in `vendor_init.te`, no widening. Needs an image test (build + boot, no new `vendor_init` avc) |
| 23 | vendor_moto_init_shell -> ctl_stop_prop, vendor_default_prop:property_service {set}; proc_cmdline:file {read} (10) | p1221y | leave: not our policy (stock Motorola vendor script domain) | recheck |
| 24 | vendor_location -> fwk_sensor_service:service_manager {find} (8) | p1221y | **closed (#231)**: p1221y only; `vendor_location` is the Qualcomm location domain (`device/qcom/sepolicy_vndr`), gone since the clean-room GNSS HAL (`hal_gnss_open`, #227): no `vendor_location` line in p1222e, p1223c, p1223f-1, p1223g-1 | no rule: `hal_gnss_open` talks QMI LOC over QRTR only and never asks for `sensorservice`; the GNSS fix check is still open in section 24 |
| 25 | rild -> mnt_vendor_file:dir {search} (1) | p1221y | **open**: p1221y only | same rule other modem domains already have in `doha_modem.te` |
| 26 | hal_audio_default -> hal_system_suspend_service:service_manager {find} (3) | p1221a | **open**: p1221a only (owner round) | |
| 27 | fsck -> sysfs:file {getattr} (1) | p1221y | dontaudit candidate | |
| 28 | amogus -> self:capability {sys_admin}; vendor_sensor_data_file:dir {ioctl, mounton} (3) | p1221y | **open**: p1221y only, domain name looks like a mislabelled test process | recheck |
| 29 | toolbox -> vendor_data_file:dir {read} (1) | p1223b | leave: line is from `pstore-recovery-reboot.txt` in p1223b, a recovery-time shell script | recheck |
| 30 | doha_spk_prot -> kmsg_device / kmsg_debug_device:chr_file {getattr} (27) | p1223c (permissive 0) | fixed by PR 478 (`doha_helpers.te`, merged 2026-12-22); seen: 0 denials in enforcing boots with the rule: p1223d-1 (`check.tsv` selinux_mode Enforcing; daemon ran, 34 `doha_spk_prot` lines in its `dmesg.txt` including its own `doha-spk-prot:` log lines that need the kmsg getattr; 0 `avc.*doha_spk_prot.*kmsg` lines) and p1223m2-2 (Enforcing on every boot; 33 daemon lines in `logcat.txt`, 82 in `b1b/dmesg.txt`; 0 kmsg denials); the same 0 in p1223m-1, p1223m2-1, p1223n-1, p1223o-1..7 and p1223p-aw-1 logcats (daemon lines 31-34 each) | speaker protection daemon probing the kernel log devices; p1223c's census found no other domain denials |
| 31 | vendor_init -> system_data_file:dir {read} (2, name=`nfc`) | p1223i-1 | **fix the rc, no policy** (#231): the trigger is `mkdir /data/nfc 0770 nfc nfc encryption=Require` at `init.doha.rc:43` (post-fs-data), which exists only on branch `nfc-data-dir-235` (PR 565, commit `04bef63`, in the p1223i image, not in master). Stock `init.rc` already runs the same line as `init` and logged `Encryption policy of /data/nfc set to ...` first, so the dir exists; our copy, run as `vendor_init`, reads it to re-check the policy, is denied (`Failed to open directory /data/nfc`, `Setting ... policy on /data/nfc failed!`) and the command fails. Drop the line from `init.doha.rc` (comment requested on PR 565) | Not allowed in policy: `vendor_init` only gets `system_data_file:dir getattr` plus the set-policy ioctls, and a read on system `/data` dirs is what AOSP keeps vendor rc away from. A failed `encryption=Require` mkdir makes init try `Rebooting into recovery` (it only stayed up because the bootloader message could not be written: `failed to read default fstab`), so this is not harmless noise **Verified gone in p1223j-1 and p1223k-1** (both carry `8c8c88f`, which drops the duplicate `mkdir`; census 0 vendor_init groups, rows 32 and 33 too). |
| 32 | vendor_init -> proc_cmdline:file {getattr} (2) | p1223i-1 | consequence of row 31, **no rule** | init's recovery-reboot path (`Rebooting into recovery`, libfstab `ReadDefaultFstab`) stats `/proc/cmdline` in the `vendor_init` context because the failing command is a vendor rc command. Same timestamps as row 31 (00:28:49.59 to .65), nothing else touches it. Gone with row 31's fix Gone in p1223j-1 and p1223k-1 with row 31. |
| 33 | vendor_init -> gsi_metadata_file:dir {search} (2, name=`gsi`) | p1223i-1 | consequence of row 31, **no rule** | same path: libfstab's `failed to lstat() DSU booted indicator` (`/metadata/gsi/dsu/booted`). AOSP `vendor_init.te` excludes `gsi_metadata_file_type` from every vendor_init allow on purpose, so an allow would break the build's neverallow check. Gone with row 31's fix Gone in p1223j-1 and p1223k-1 with row 31. |
| 31 | untrusted_app -> kmsg_device:chr_file {write} | p1222e | not a denial: only in the `avc-triage.py` fixture | |

Row 31 is excluded from the counts.

## Denials seen on enforcing images, classified

Census of every `avc: denied` line in the dmesg and logcat files of the
enforcing runs `p1222d*`, `p1222e*`, `p1223c`, `p1223c-2*` and `p1223d-1*`
(one boot per log folder, `avc-triage.py census`, 2026-12-22): 1681
denials (deduped), 12 distinct groups, all `permissive=0`, **0 uncovered**
by the ledger. The p1223a and p1223b runs have no readable dmesg, and
their logcats show none. Images map to folders as in the boot table.
Classes: **fixed** (product fix on master, named), **harness** (scontext
`shell`), **ignore** (harmless, reason given), **owner/kernel** (needs a
decision; none left in this set). "Could appear on p1223f" assumes p1223f
= `p1223f-product`, which contains `e390cdc`, `f69f702`, `d68efa9`,
`d289eee` and PR 478 (`0d1bbc0`).

| scontext | tcontext:tclass | perms | Images seen | Count | Class | Fix / reason | Could appear on p1223f? |
|---|---|---|---|---|---|---|---|
| mediaprovider_app | fuseblk:lnk_file | getattr | p1222e (long2, nfc-tag, p302) | 1476 | fixed | `d289eee` (PR for #231; rule in `private/mediaprovider_app.te`). #367's note: NTFS junctions show as symlinks. Verified only in the sense that the rule is in policy; no NTFS card mounted since | Only with an NTFS card in; then expected gone. Row 4 |
| system_suspend | sysfs:file | read | p1222d, p1222d-a, p1222e (a, cam, long2, nfc-tag, p302) | 117 | fixed | `e390cdc`, `f69f702`, `d68efa9` (`sysfs_wakeup` labels). 0 on p1223a, p1223b, p1223d-1 | No, unless a wakeup source on a device not labelled (Himax touch not covered). Row 1 |
| fsck_untrusted | fuse_device:chr_file | getattr | p1222e (long2, nfc-tag, p302) | 24 | fixed | `d289eee` (dontaudit, probe) | Only with an NTFS card; silenced. Row 6 |
| hal_light_default | sysfs_backlight:dir | search | p1222d, p1222d-a | 16 | fixed | `e390cdc` (dontaudit; HAL probes, composer owns the backlight). Gone on p1222e | No. Row 2 |
| doha_spk_prot | kmsg_debug_device:chr_file | getattr | p1223c, p1223c-2 | 8 (census count of the folder with the most; raw lines 6 and 5 in p1223c, 8 and 8 in p1223c-2) | fixed | PR 478 (`0d1bbc0`). Gone on p1223d-1 (`vendor.doha.audio.spkprot` ready, 0 domain denials) | No. Row 30 |
| doha_spk_prot | kmsg_device:chr_file | getattr | p1223c, p1223c-2 | 8 (census count of the folder with the most; raw lines 6 and 5 in p1223c, 8 and 8 in p1223c-2) | fixed | PR 478, as above | No. Row 30 |
| fsck_untrusted | vold_device:blk_file | ioctl | p1222e (long2, nfc-tag, p302) | 6 | fixed | `d289eee` (allowxperm BLKROGET, BLKBSZSET) | Only with an NTFS card; allowed. Row 5 |
| vold | vold_device:blk_file | ioctl | p1222e (long2, nfc-tag, p302) | 6 | fixed | `d289eee`, as above | Only with an NTFS card; allowed. Row 5 |
| nfc | nfc_vendor_data_file:dir | search | p1222d, p1222d-a | 3 | fixed | `e390cdc` (allow; relabel would break a neverallow). Gone on p1222e | No. Row 3 |
| vold | modem_efs_block_device:blk_file | getattr | p1222e (long2, nfc-tag, p302) | 3 | fixed | `d289eee` (dontaudit; nothing may touch the EFS partition) | Only with an NTFS card (vold scans block devices); silenced. Row 7 |
| shell | kernel:system | syslog_read | p1222d (+a, sleep), p1222e (+a), p1223c, p1223d-1 | 10 (deduped) | harness | `dmesg` as the shell user; the check scripts use `adb root`. No policy, never | Yes, whenever a probe runs `dmesg` unrooted. Does not count. H1 |
| shell | net_data_file:dir | search | p1222d-sleep, p1222e-a, p1223d-1 | 4 | harness | `ls /data/misc/net` from a test. No policy | Yes, if the test is rerun. Does not count. H5 |

Notes:
- Every domain group in this census is fixed on master. The two "needs
  owner/kernel" and "still needed" classes are empty here. The open
  ledger rows (9, 11, 22, 24, 25, 26, 28 and the dontaudit candidates 15,
  18, 27) were **not seen on any of these enforcing images**; they come
  from p1221a, p1221n, p1221y and earlier, so they are not classified
  from this census and stay as listed above.
- The NTFS-card groups (`mediaprovider_app`, `fsck_untrusted`, `vold`) are the only ones that can come back on p1223f,
  and only when the NTFS microSD test is run. Without the card p1223f
  showed 0 domain denials, as p1223d-1 did: confirmed on p1223f-1 (5 boots
  with the card absent; the NTFS test was not run).
- Counts per class: fixed 10 groups (1667 denials), harness
  2 groups, ignore 0, owner/kernel 0, still needed 0.

## Shell-harness denials (don't count)

scontext `shell`: our own `adb shell` probes (`getprop`, `ls -Z`,
`dumpsys`, `service list`, `dmesg`). Listed so nobody adds policy for them.

**Rule (decided 2026-12-23, #231 backlog 645): never add policy for H1
(`syslog_read`) or H5 (`net_data_file` search).** Why: in every saved
log under `~/doha/mainline/logs` (601 folders, 650 denial lines) the
scontext of both is `u:r:shell:s0`, never `su` and never a service domain.
They are our own `adb shell dmesg` and `adb shell ls /data/misc/net`
(comm `dmesg`, `ip`). Allowing them would give the `shell` domain, which
runs as the unprivileged adb user on a product build, kernel-log and
Wi-Fi/network-config access to fix a probe that works as `adb root`.
Nothing in the product reads them. If one of these targets ever shows up
with a non-shell scontext, it is a new domain group: add it to the domain
table, don't fold it into H1/H5. `avc-triage.py` already lists both as
shell-harness through this table (selftest covers H1, H5 and a `netd`
counter-case that stays UNCOVERED).

| Group | Seen in | Disposition | Note |
|---|---|---|---|
| shell -> kernel:system {syslog_read} (206; 2 more in p1223i-1) | 27 images, p1220b to p1223a, p1223i-1 | leave: `dmesg` as the shell user | userdebug harness read; the check scripts read dmesg as root |
| shell -> `*_prop`:file {open, getattr, map, read} (about 1650 each) | p1220b, p1220c (permissive); read only: p1221k, p1221q, p1221z, p1222e | leave | `getprop` with no filter reads every property file |
| shell -> `*_exec`, vendor_file, vendor_firmware_file, vendor_aconfig_storage_file, mac_perms_file, hwservice/vendor_service_contexts_file:file/dir {getattr} | p1221s, p1222e | leave | `ls -lZ /vendor/...` listings |
| shell -> `*_service`, apex_service, default_android_service:service_manager {find}; shell -> hal_*, vold, update_engine, system_suspend:binder {call} | p1221s, p1221y | leave | `service list` / `dumpsys -l` |
| shell -> net_data_file:dir {search} (35; 2 more in p1223i-1) | p1221a to p1223i-1 | leave | still seen in p1223b: `ls /data/misc/net` |
| shell -> vendor_doha_camera_switch_prop (doha_sim_approval_prop is gone since #229):property_service {set} | p1221z, p1222e | leave | `setprop` from tests |
| shell -> mnt_vendor_file, sysfs_loop, linkerconfig_file, metadata_file, mirror_data_file, vm_data_file:dir/file | p1220c (permissive) | leave | early probe set |

## Counts

- Domain groups: 33 (rows 1 to 33; 31 to 33 are one cause, PR 565's rc line, p1223i-1). Fixed in master: 1 to 8, 10 and 30 (10);
  of those, 2 and 3 verified on p1222e, 1 verified gone in p1223b, 4 to 7
  are in p1223b but not exercised (no NTFS card mounted), still unverified.
- Open (not fixed): 9, 11, 22, 24, 25, 26, 28 (7 rows needing action or a
  recheck), plus leave/candidate rows that only need a second look when
  they come back: 12 to 14, 17 to 21, 23, 29; dontaudit candidates 15, 18,
  27; owner decision 16.
- Harness groups: 7 (not counted).
- p1223j-1 and p1223k-1 (2026-12-22, `p1223j-product` and `p1223k-product`) are two more clean enforcing boots: 0 domain denials, check.sh item 13 PASS. They carry the rules of PRs 613 (row 18 dontaudit) and 615 (rows 9, 11, 22, 24 closed or dontaudit), which are not merged, so those rows below still read as in master; the silent boots are the evidence PR 613 and 615 asked for, but rows 18 and 22 only show absence of a denial that was only seen in the crash-loop run p1221y.
- Nothing outside p1221y, p1221a and p1223b has appeared since p1221z in an
  enforcing run, so rows 9, 19 to 28 are most likely transient. The next
  enforcing boot plus `check.sh` decides.

## Root services and their domains (2026-12-24)

Every `service` with `user root` in `mainline/android/**/*.rc` (checked by
a throwaway script over the rc files and the `file_contexts` under
`sepolicy/`, each row confirmed by grep, backlog 901, #231 item 890a). All 8
product services get a domain from the exec label (`init_daemon_domain`), so
none runs in `init` or `vendor_init`.

| Service | Binary | seclabel | Exec label (file_contexts) | Domain from |
|---|---|---|---|---|
| doha-audio-init | /vendor/bin/doha-audio-init | none | doha_audio_init_exec | doha_audio_init.te |
| vendor.doha_camera | /vendor/bin/doha-camera | none | doha_camera_exec | doha_camera.te |
| vendor.doha_fingerprint (#130) | /vendor/bin/doha-fingerprint | none | doha_fingerprint_exec | doha_fingerprint.te |
| vendor.doha_firmware, vendor.doha_fw_late (#1091) | /vendor/bin/doha-firmware | none | doha_firmware_exec | doha_firmware.te |
| doha_rtc | /vendor/bin/doha_rtc.sh | none | doha_rtc_exec | doha_helpers.te |
| doha_usb_bind | /vendor/bin/doha_usb_bind.sh | none | doha_usb_bind_exec | doha_helpers.te |
| vendor.doha_rmtfs_prep | /vendor/bin/doha-rmtfs-prep | none | doha_rmtfs_prep_exec | doha_modem.te |
| vendor.rmtfs | /vendor/bin/rmtfs | none | rmtfs_exec | doha_modem.te |
| watchdogd | /system/bin/watchdogd | none | watchdogd_exec (AOSP `system/sepolicy/private/file_contexts`, not in our tree) | AOSP watchdogd.te |

Seven more root services, in `rootdir/test/doha-test.rc` (`doha_timeout`,
`doha_return`, `doha_cycles`, `doha_adbwifi`, `doha_adbwifi_off`,
`doha_stayon`, `doha_usb_dmesg`), run `seclabel u:r:su:s0`. Their binaries
(`sh`, `svc`) have no entry in our `file_contexts`; they are the test
harness, not the product.

When a root service is added, give its binary an exec label in
`sepolicy/vendor/file_contexts` and a `.te` with `init_daemon_domain`, then
add a row here; if it must run without a domain, it needs a line in
rc-lint's allowlist `mainline/tests/rc-lint-allow.txt` with the reason.
