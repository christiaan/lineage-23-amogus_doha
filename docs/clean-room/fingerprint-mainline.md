# Fingerprint on mainline: can it work at all? (#130 step 1)

## Status 2026-12-31: unlock works on the test unit

Enrol and unlock by finger work on mainline, on the test unit (FPC sensor).
This is option A below (TrustZone's Gatekeeper makes the enrolment token).
The sections after "Results" are the research that led here, in the order it
was done. Where they say something is missing or blocked, this section is
newer.

### Design

- **Kernel:** 0252 (`fpc1020-tee.ko`: the sensor's power, reset and IRQ) and
  0302-0304 (`qcom_qseecom_app.ko`, `/dev/qseecom_app`: load and send for the
  fingerprint and keymaster TAs, TrustZone's listeners). Both are modules,
  loaded only with `ro.vendor.hw.fps_id=fpc`.
- **Userspace** (qcom-open-daemons): `tz-listenerd` (RPMB and time
  listeners), `daemons/fingerprint-hal` (AIDL, over `fpctzapp`),
  `daemons/gatekeeper-tz` (the TrustZone half of the Gatekeeper HAL).
- **Start:** `rootdir/fingerprint/doha-fingerprint.rc`: mount the phone's
  modem partition read only (it has `fpctzapp` and `cmnlib`; the image has
  none), check the kernel build ID, load the modules, start the listeners, then
  the HAL. The HAL is declared and the feature is there only with the hardware
  SKU `fpc`, set at `on init`, which waits for `doha_fps_id.sh` (5 s at
  most). On Egis or an unreadable `fps_id` none of it starts, except the
  Gatekeeper HAL.
- **Gatekeeper:** AOSP's software one, compiled unchanged into our own service,
  with `verify` wrapped. After a PIN check that succeeded for a challenge
  (adding a finger, or an app's PIN prompt with a keystore key) a child process
  keeps the secret in locked memory for at most 10 minutes. TrustZone is asked
  for a token only when the fingerprint HAL asks for that challenge over
  `/dev/socket/tz_gk_token`.
- **TrustZone's record:** user 941000 + Android user id, in the RPMB. Its
  handle is in `/data/vendor/gatekeeper`. At most one new record per Android
  user and boot, noted on disk before the command goes out; no command is
  repeated. `deleteUser` and `deleteAllUsers` are never passed to TrustZone.
- **By design:** the sensor is WEAK and sends Android no auth token, so
  banking apps don't accept it, and the PIN is needed after a reboot. 5 wrong
  fingers lock for 30 s, 20 until the PIN. If the fingerprint HAL crashes,
  fingerprint may stay off until a reboot; the PIN isn't affected.
- **SELinux:** `sepolicy/vendor/doha_fingerprint.te`, with neverallows on
  `/dev/qseecom_app`, the RPMB device, the token socket, the handle and
  module loading.

### How the PIN is protected

1. Same software Gatekeeper sources, so the handles the old service made
   still verify (checked on the phone, see "Results").
2. Android's answer to a PIN check is complete before TrustZone is thought of,
   and nothing later can change it. The hand-over to the child is one
   non-blocking send.
3. A hang, crash or missing part of the TrustZone side stays in the child. It
   is a separate process because the HMAC key that keystore agrees on with the
   HAL would be lost with the HAL's process until the next boot.
4. The build refuses an image with both Gatekeepers or with none.

### Way back

- Install the previous image over it, no wipe: the handles are the same
  software handles. Left behind: `/data/vendor/gatekeeper` and the RPMB
  record 941000 (it can't be removed safely).
- Only fingerprint off: `androidboot.doha.fingerprint=0` on the kernel
  command line.
- PIN refused after an update: that is the Gatekeeper HAL. Don't try again and
  again; install the previous image, don't wipe, keep the logs.

### Results (test unit, 2026-12-31)

Image `p1256b-install` (enforcing, keyed), kernel `p130k-qseecom` `a94301105`,
qcom-open-daemons `21a9417`. Installed over p1255 without a wipe; the PIN set
on p1255 unlocks `/data` and still verifies with the same handle. The first
image, p1256, lacked `allow init hal_gatekeeper_doha:unix_stream_socket
listen`, so the Gatekeeper HAL had no token socket and no child.

- `fingerprint-check.sh`: 30 PASS, 0 FAIL, 2 INCONCLUSIVE (the child process
  check: adb failed; the RPMB counter was no longer in the log). By hand the
  child runs as user system and is not dumpable. Log:
  `~/doha/mainline/logs/p1256b-1`.
- init waited 0.30 s for `doha_fps_id` (11.12 s to 11.42 s after the kernel
  start), the SKU was `fpc` in time and Android saw one declared HAL.
- Settings, add fingerprint: the TrustZone record for 941000 was made in
  50 ms over the existing one and the token handed out. Cancelling and trying
  again works and reuses the record.
- With the owner's finger: enrolled in about 10 s; unlock with the screen on 2
  of 2; two touches refused in the wrong-finger step; unlock from a dark screen
  9 s after screen off (cable in, so the phone was not suspended). No HAL
  death.

### Asleep, and the lockout (2026-12-31, p1256b, cable out)

- Two minutes with the screen off and the cable out, then one touch: unlocked
  and the screen came on, "almost instant" (owner). The suspend count went
  from 44 to 50 during these tests, so the phone did sleep.
- Five wrong touches on the sleeping phone: it woke with "too many attempts".
  After the PIN the finger worked again.
- After a reboot: Android didn't ask for a finger before the PIN; after it, the
  finger enrolled before the reboot unlocked at the first touch.
- **SystemUI loop during the lockout.** Keyguard asked for the sensor about 150
  times a second (3576 errors in 23 s, until the PIN):
  `KeyguardUpdateMonitor.isUnlockingWithBiometricAllowed` ends with
  `!isFaceLockedOut || !isFingerprintLockedOut`, which is always true without
  face unlock, and only a class 3 sensor is excluded before that. Ours is
  WEAK. The framework refused each request, so nothing got to the HAL and
  nobody got in, but it costs battery. Fixed by
  `mainline/android/patches/frameworks/base/0003-*`: keyguard doesn't listen
  while such a sensor is locked out.
- **The lockout lasts until the PIN, not 30 s.** The HAL ends it after 30 s,
  but `AuthSessionCoordinator.resetLockoutFor` ignores resets by a sensor that
  isn't STRONG; only the PIN's general reset counts. After the 30 s keyguard
  asks once more, is refused and then waits for the PIN.

### Not tested, what is left

- Patch 0003 for SystemUI (below): not in an image yet.
- Removing the finger in Settings.
- Egis units, and FPC units other than ours.

## Step 1 (2026-12-04): research

Date 2026-12-04. Research only, no phone used. I could not read
lore.kernel.org or git.kernel.org sources, so claims marked **[unverified]**
come from search snippets or reasoning, not from reading the code.

## Verdict

- **Through `qcomtee`: ruled out for doha, on indirect evidence.** Its
  transport probably needs the SHM bridge, and doha's TZ has no working
  one for PAS calls (below). Its object-invoke calls probably also don't
  exist in this older TZ. Both points are **[unverified]**; the optional
  6.18 boot in the hardware test would confirm it.
- **Through the legacy QSEECOM SCM calls ("Route A"): possible in
  principle, unverified on mainline.** It already works on our 4.14 kernel.
  On mainline it needs an out-of-tree piece (below) and one hardware test.
- Step 2 (layer-2 doc) is not blocked by this verdict, but the mainline
  part of it waits on the test. Ticket #130 stays open.

## What the evidence says

### SHM bridge on SM6125

`docs/mainline/BOOT6.md` ("With DSP firmware", #148): with
`CONFIG_QCOM_TZMEM_MODE_SHMBRIDGE=y` this TZ accepts the bridge create call
but then rejects the PAS calls (`error -22` at `init_image` for ADSP, CDSP
and the GPU zap), the same as sdm670. Patch 0036 puts SM6125 on
`qcom_tzmem`'s list of machines without a working SHM bridge, and then
ADSP, CDSP and GPU zap boot. So on doha the bridge has to stay off for PAS. Whether the QSEECOM app
calls also fail with the bridge on was never tested; the hardware test
should try both settings.

I found no evidence either way for SM6115, SDM660, SM7125 or SM6150. The
sdm670 precedent points the same way (old TZ, no working bridge).

### qcomtee

- Mainline since 6.18 (`drivers/tee/qcomtee`, docs at
  https://docs.kernel.org/6.18/tee/qtee.html). Series:
  https://lists.freedesktop.org/archives/dri-devel/2025-July/514225.html
  (later versions: https://lists.openwall.net/linux-kernel/2025/09/10/15).
- It is the object-invoke (Mink/smcinvoke) interface:
  `QCOM_SCM_SMCINVOKE_INVOKE` and callback responses over shared buffers.
  Userspace is `libqcomtee` (https://github.com/quic/quic-teec), a callback
  server `qtee_supplicant`, and the test client `smcinvoke_client` in
  https://github.com/qualcomm/minkipc.
- Platforms named in the series: sm8650 (mtp/qrd/hdk) and sm8550-qrd. The
  test TA is Qualcomm's sample `tzecotestapp`. This is the SM8550-era
  interface, not the legacy QSEECOM one doha's TZ speaks.
- **[unverified]** The series exports SHM bridge create/delete from tzmem
  for qcomtee's use, so it depends on the bridge. I did not read the code.
- I found no mainline device running a closed fingerprint, Widevine or
  keymaster TA through qcomtee or any other upstream path. The only
  upstream QSEECOM user is `uefisecapp` (in-kernel, machine allow-list):
  https://lkml.indiana.edu/hypermail/linux/kernel/2303.0/04049.html.

### Route A: legacy QSEECOM

- On 4.14 it works today: the clean-room Rust `qseecom` crate and
  `fpc-probe` (qcom-open-daemons PR #9) loaded `fpctzapp` (app id 5, QSEE
  version 0x14) and got the expected build-info reply (#130, comment 8196).
- Mainline `drivers/firmware/qcom/qcom_scm.c` already has
  `qcom_scm_qseecom_get_version`, `_app_get_id` and `_app_send`, using
  `qcom_tzmem` buffers (should work with the bridge off after patch 0036
  **[unverified]**: I did not read mainline, and these helpers sit behind
  the machine allow-list used for `uefisecapp`, so SM6125 may not be on
  it and the in-tree calls may not be initialised there).
- Missing in mainline: app load and unload, listeners, modfd/whitelist
  commands, and a character device. The device would be an out-of-tree GPL
  module derived from our 4.14 `qseecom.c`, plus dma-heap buffers in place
  of ion. Upstream would not take it.
- A Class 3 fingerprint also needs `keymaster64` loaded the same way
  (`fingerprint-keymaster.md`, PR #134).
- See also "ion and qseecom" in `MAINLINE-ANALYSIS.md` and
  `docs/mainline/ANDROID-USERSPACE.md`.

### What others do

Nothing shipped. I found no postmarketOS device with working TZ-based
fingerprint.

**Outdated since 2026-12-26:** several phones now unlock with a TZ
fingerprint app on a mainline kernel; see "Authentication tokens" below.

- "Fingerprint sensors on tuxified Android phones: Impossible?" (2021):
  https://emainline.gitlab.io/2021/12/12/fingerprint_P1.html. It says
  mainline lacks a QSEECOM driver and that a kernel driver plus a userspace
  replacement for the HAL daemon would be needed. That is Route A.
- sdm845-mainline issue 30, a question with no answer:
  https://gitlab.com/sdm845-mainline/linux/-/issues/30.
- postmarketOS SM7150 page says the fingerprint/NFC GPIOs are TZ-secured:
  https://wiki.postmarketos.org/wiki/SM7150_Mainlining.
- Sony's Apache-2.0 HAL drives an Egis TA over QSEECom on SM6125 `seine`
  (cited in `MAINLINE-ANALYSIS.md`). I found no mainline-targeted QSEECOM
  character-device patch from anyone.

## Proposed hardware test

Goal: show that a TA loads and answers on mainline with the SHM bridge off.
No modem, no `persist` writes.

0. Check whether SM6125 is on the QSEECOM allow-list; if not, use the
   out-of-tree module in step 1.
1. Boot the BOOT6 mainline kernel (DSP firmware, SHM bridge off). From the
   initramfs, either call the in-tree `qcom_scm_qseecom_app_get_id("fpctzapp")`
   path, or use a small out-of-tree module that issues the app-start call
   (`TZ_OS_APP_START_ID`) with the `.mdt`/`.bNN` image in a `qcom_tzmem` or
   CMA buffer, following the Rust probe's sequence. Then send one
   `app_send` with the 64-byte build-info command.
2. Pass: an app id comes back and the build-info reply matches the 4.14
   probe (reference bytes: take them from a fresh `fpc-probe` run on 4.14,
   qcom-open-daemons PR #9 / #130 comment 8196, and record them with the
   result). Repeat once with the bridge on to see whether the app calls
   depend on it. That settles that TA loading works on mainline with the bridge off.
3. Optional, to close the qcomtee question for the record: boot 6.18 or
   later with `CONFIG_QCOM_TEE=y` and read the dmesg of the qcomtee probe.
   Expect an SCM error or `-EOPNOTSUPP` on this TZ **[unverified]**.

What it needs to build: the `fpctzapp` firmware files in the initramfs, a
mainline kernel config with qseecom SCM support, and the small out-of-tree
module (app start with an image buffer, then `app_send`) if the in-tree
calls alone can't load an app. The fingerprint HAL must stay stopped
(Android isn't running in this test anyway).

What a pass does not cover: `keymaster64` and the auth-token path
(`fingerprint-keymaster.md`) are not exercised, and neither are the other
variants (an Egis unit, or the 32-bit app arch). Those need their own
checks before "fingerprint works on mainline" can be claimed.

## Hardware test, 2026-12-05 (Route A on mainline)

### How it runs

- Kernel: patches 0051 (qcom_scm: app start/shutdown, services image load
  for `cmnlib`, sends with physical buffers, the whitelist send) and 0052
  (`drivers/firmware/qcom/doha_ta_test.c`, built in, inert unless
  `doha.tatest=1`). SHM bridge off, as on every doha mainline boot (patch
  0034). The test runs in a kthread from a late initcall: lookup (expect
  not loaded), load `cmnlib` (`TZ_OS_LOAD_SERVICES_IMAGE_ID`; a 32-bit TA
  needs it, `cmnlib64` comes from the boot loader), load `fpctzapp`
  (`TZ_OS_APP_START_ID`), lookup cross-check (by file name and, since
  run 2, by the metadata name `fingerprint`), build-info (group 0x0C,
  command 1) with the whitelist send (`TZ_APPS/0/6`, buffer table entry
  `{BIT(31) | 4, 0x1000}`, as 4.14 does: its dmesg says
  `whitelist_support = 1`), the same command with the plain send
  (`TZ_APPS/0/1`), shutdown, lookup again. Images and buffers are in the
  `qseecom_mem` carveout (0x5e400000, write-combined): `cmnlib` at +0,
  `fpctzapp` at +4 MiB, the shared page at +16 MiB, command buffer
  +16 MiB+4 KiB, buffer table +16 MiB+8 KiB.
- Image: `NAME=boot-tatest-130 CMDLINE_EXTRA="msm.separate_gpu_kms=1
  doha.tatest=1" FW_DSP=0 FW_MODEM=0 FW_BT=0 FW_TATEST=1
  mainline/build.sh all`. `FW_TATEST=1` stages `cmnlib.*` and
  `fpctzapp.*` from the modem partition backup into the initramfs at
  build time (never committed). With `doha.tatest=1` the init reboots
  30 s after its first report, skipping GPU, audio and radios.
- Run: `fastboot boot boot-tatest-130.img`, then read the `TATEST:` lines
  from `/sys/fs/pstore/console-ramoops-0` on LineageOS.
- Never called: any other FPC command, listener registration,
  `keymaster64`/`gatekeeper`, key provisioning, RPMB, partition hash or
  fuse calls, the app region notification, `cmnlib` unload.

### 4.14 reference (`fpc-probe`, LineageOS 24.0-20261201, same day)

`fpc-probe` from qcom-open-daemons (built with the AOSP Rust toolchain
and the tree's bionic crt objects), `vendor.fps_hal` stopped, root:

```
qseos version: 0x14
image: fpctzapp, Elf32, mdt 7260 bytes, total 2220141 bytes
loaded: app id 5
response (64 bytes): all 0x0
build info: group 0xc cmd 1 features 0x6 log buffer 0 max templates 5 text length 0x288
build info text: {"buildid_md5":"41a30ed4c9ab4a9298305bff7b83e55d", ... "host":"andy-VirtualBox","date":"2019-09-04T11:01:39+0800","FPC_BUILD_TYPE":"release", ...}
unloaded
```

The HAL came back afterwards. 4.14 dmesg: `qsee_version = 0x1401000`,
"qseecom clocks handled by other subsystem" (so no crypto-engine clock
vote is needed from Linux), "Unable to register bus client",
`whitelist_support = 1`. Full output: `~/doha/mainline/logs/130-fpc-probe-4.14.txt`.

Note for later sessions: `adb root` needs "Rooted debugging" on in
Developer options; on 2026-12-05 it was off and the setup wizard was
open, so the session set `device_provisioned`/`user_setup_complete` to 1
and turned the toggle on through the UI (`uiautomator dump` + `input tap`).

### Result

**Pass** (2026-12-05, test unit <test-unit>, three `fastboot boot` runs;
both came back to LineageOS by themselves about a minute later, the
fingerprint HAL running again). Against the pass criteria in the test
plan:

1. `qcom_scm: qseecom: found qseecom with version 0x1401000`, SHM
   bridge "not supported" (off): yes.
2. `cmnlib` services image load (`TZ_OS_LOAD_SERVICES_IMAGE_ID`): ret 0,
   about 57 ms.
3. `fpctzapp` app start: ret 0, **app id 4** (5 on 4.14, where
   `keymaster64` and others are loaded first), about 110 ms. Lookup
   cross-check: QSEE registers the app under the name in its metadata
   segment, `fingerprint` (`n=fingerprint` in `fpctzapp.b03`), not the
   file name. Run 1 looked up only `fpctzapp` and got `-ENOENT` right
   after the load. Run 2 (image `boot-tatest-130b`, lookup by both
   names): `"fpctzapp"` -ENOENT, `"fingerprint"` ret 0 app id 4, match.
4. Build-info (group 0x0C, command 1): the whitelist send (`TZ_APPS/0/6`)
   and the plain send (`TZ_APPS/0/1`) both return 0 with the 64-byte
   response all zeros and the command buffer holding group 0xc, cmd 1,
   features 0x6, log buffer 0, max templates 5, text length 0x288. The
   647-byte JSON text is identical to the 4.14 `fpc-probe` reference for
   both sends (`buildid_md5` 41a30ed4..., host `andy-VirtualBox`,
   2019-09-04). No `INCOMPLETE`/`BLOCKED_ON_LISTENER`, no `-EBUSY`.
5. App shutdown: ret 0; lookups by both names then say -ENOENT.

What it implies:

- Route A works on this TZ with the mainline SCM convention: app load,
  the services image, both send variants with a modfd-style second
  buffer (32-bit physical address patched in at offset 4) and unload.
- Not needed, at least for these calls: the SHM bridge (off), a
  crypto-engine clock or bus vote from Linux (none was made), listeners,
  the app region notification. The plain send is enough for build-info;
  whether other FPC commands need the whitelist send is open (the real
  driver can keep using it, as 4.14 does).
- A Route-A driver must look the TA up by its metadata name
  (`fingerprint`), or keep its own name-to-id table as downstream
  `qseecom.c` does; the HAL's file name `fpctzapp` is not the QSEE name.
- Still untested (step 2 onward of #130, needs the owner's finger):
  sensor init, capture, enrolment and the template commands, which go
  through the TA's secure file system and may need a listener
  (`qseecomd`: RPMB/persist), plus the userspace interface and the
  `fpc1020` IRQ/reset driver.

Run 3 (image `boot-tatest-130c`, after the PR review's fixes: listener
replies now `-EPROTO`, an unexpected app-start `resp_type` only warns,
stricter pre-load guard and image slots) gave the same lines, app id 4
and the identical build-info text.

Logs: `~/doha/mainline/logs/130-tatest-run1/`, `130-tatest-run2/` and
`130-tatest-run3/` (`console-ramoops-0`, `grep -a TATEST`). Images:
`~/doha/mainline/boot-tatest-130.img` (run 1, sha256 c2d840bf...),
`boot-tatest-130b.img` (run 2, bba2f6d0...), `boot-tatest-130c.img`
(run 3, 05ee7e9d...), not published (they hold the stock TA blobs).

Note: on the run day `adb root` was refused again ("disabled by system
setting"): `/data` had been wiped since the morning, so the setup
wizard was back. Same fix as above: provisioning settings (plus
`device_provisioning_mobile_data 0`, `svc data disable`) and the
Rooted debugging toggle through the UI.

## Authentication tokens: why enrolment stops here (2026-12-26)

Desk work, no phone. Question: with a software KeyMint and Gatekeeper on
mainline, can a finger be enrolled, and can it unlock? **Enrolment
almost certainly can't work this way (seen on a Pixel 5a, not yet tried on
doha); matching and unlocking could.** So no driver and no HAL were
written. Labels as in `fingerprint-fpc.md`; *(third party)* = other
people's reports about the same TA family on another phone, not checked by
us.

### Two different tokens

Android uses a signed token (`HardwareAuthToken`) in two places.

1. **Enrolment: PIN proof into the TA.** The user enters the PIN,
   Gatekeeper signs a token holding the TA's challenge, and the HAL hands
   it to the TA (`fingerprint-fpc.md` section D, `preEnroll` and
   `enroll`).
   - Sony's open HAL calls this TA command "authorize enrol" (group 3,
     command 3) and gives up when it fails *(spec)*. Its names for group
     3, commands 1, 2 and 5 match what doha's TA does *(observed)*, so 3
     is probably the same here *(inferred; doha's words are not in our
     documents)*.
   - Pixel 5a, FPC TA of the same family, mainline kernel *(third party,
     linux-perpetua PR 73 and phonewave PR 27)*: sensor init, capture and
     all samples worked without a token, then "end enrol" returned -1 and
     no template was made. With a token from the real TrustZone Gatekeeper
     the same phone enrolled, survived a reboot and unlocked
     (linux-perpetua PR 87).
   - The key can't come from us. The TA takes it as a 152-byte blob from
     `keymaster64` (command 0x205). On an SM8450 phone that blob was found
     to be encrypted from one TA to the other; Linux never sees the key
     *(third party, omnipha issue 56)*. That answers open question 1 of
     `fingerprint-keymaster.md` as far as public sources can.
   - So our HAL *can* check the software Gatekeeper's token (next point),
     but it has nothing to give the TA that the TA would accept.
2. **Unlock: the "yes" to Android.** After a match the TA's answer has the
   template id, readable without any token. As a STRONG sensor the HAL must
   add a token KeyMint accepts; a WEAK or CONVENIENCE sensor must send
   none (`ISession.aidl`). A token signed by the TA is useless here:
   the software KeyMint doesn't know its key.
   - Our HAL could sign one itself by joining the `ISharedSecret`
     agreement: the software KeyMint and Gatekeeper both use an all-zero
     pre-shared key (`keymint/aidl/default/ta/soft.rs`,
     `gatekeeper/aidl/software/SharedSecret.cpp`), and keystore2 includes
     every declared instance.
   - Better not to. As a non-strong sensor the lock screen still opens,
     and Android asks for the PIN after 24 hours, or 4 hours idle
     (`LockSettingsStrongAuth.java`), and apps that want a strong
     biometric (banking) don't get one.

### What that would mean for security

The finger image, the template and the comparison stay inside TrustZone.
But the message "it matched" would come from our own Linux process, with
no proof from TrustZone that Android can check. Anyone who controls that
process, or root, could say "yes" without a finger. The PIN has the same
weakness on mainline today: it is checked by an ordinary Linux process, and
the key Gatekeeper and KeyMint use to trust each other is publicly known.
So for an attacker with root a fingerprint opens nothing new, but it isn't
the regular build's level.

### Why not use TrustZone's own Gatekeeper

That is what the working phones do, and the only known way to enrol. On
doha it breaks this ticket's limits: the Gatekeeper TA used the RPMB
listener during a PIN check *(observed)*, and on the Pixel 5a a refused PIN
causes an **RPMB write** *(third party)*. RPMB is one store for the whole
phone, shared with LineageOS on slot A. A mistake there could break the
PIN and keys of the other slot, and it can't be restored from our
partition backup.

Two ways round it were considered:
- Enrol on LineageOS, then use that `user.db` on mainline. It seems to need
  no token. Mainline can't read LineageOS's encrypted `/data`, but a copy
  in `/metadata` would survive the switch without leaving the phone. The
  price is a wipe of `/data` in each direction, for every new finger, and
  it helps nobody without a LineageOS slot. See "Four answers", 3 and 4.
- Any trick to make the TA accept a forged token: not looked into, and it
  won't be.

### Options for the owner

| | what you get | what it costs |
|---|---|---|
| A. TrustZone Gatekeeper on mainline | enrol and unlock like the regular build, and the PIN checked in TrustZone again; the base for hardware KeyMint (#293) | RPMB writes on the test unit; a listener service that refuses to set the RPMB key; reopens #293, now deferred |
| B. No fingerprint on mainline for now | nothing changes, no risk | a gap in line 9 of #87 |

Encouraging for A: the Moto G42 (SM6225, QSEE 0x1402000; doha has
0x1401000) checks the PIN in `keymaster64` and unlocks with a finger on a
mainline kernel *(third party, linux-perpetua PR 287; its sensor is a
Chipone, not FPC)*.

### Missing in the kernel (for A)

**2026-12-31: built and working, see "Status" at the top.** Patches 0302-0304
fill the open rows
below (`cmnlib`, memory, device node, listeners, suspend), and 0252 is a module
now (in `mainline/patches/`; see `mainline/patches-draft/README.md`,
"0302-0304"). The table is the state before that.

| part | state |
|---|---|
| Reset, interrupt, supplies, DT node | **done**: 0252, in the p1231 kernel and later, checked on the phone 2026-12-24 (#130). Still filed as a draft. It is built in (`=y`), so it also binds on Egis units; before a release it must be a module, as designed above |
| SCM calls: load, unload, send | done: 0051 |
| `cmnlib` loaded before the TA | only in the test driver 0052 |
| Memory TrustZone can use | region `qseecom_mem` is reserved, but only 0052 maps it. A driver that owns it needs no dma-heap |
| Device node for the HAL | missing. It should load only named apps from the firmware path and check command buffers itself, not take raw physical addresses; its own SELinux type and the HAL's user only |
| Listeners | missing: 0051 treats a listener request as an error, and QSEE then stays blocked, probably until a reboot *(inferred)*. Gatekeeper needs RPMB (0x2000 on the Pixel 5a); the FPC TA there also used 0xa and 0x7000 for its template file, where doha's HAL passes the file itself |
| Suspend | missing: no TA command may start while the phone goes to sleep (linux-perpetua PR 304 has a hang from this) |

### Commands left out

Not to be sent until their effect on stored state is known:
- `keymaster64`: everything, including 0x205 and the 0x200/0x207 version
  handshake the Pixel 5a needed first.
- Gatekeeper: enrol, verify (writes on a wrong PIN), delete user, delete
  all.
- Anything that sets the RPMB key.
- `fpctzapp`: every command not in `fingerprint-fpc.md`, such as the
  one-time-programmable (OTP) query in Sony's table.
- `0x0A/0` (sensor init) and `0x0B/0` (bio init) are sent at every start
  of the regular build. Whether they use a listener is still open; on
  mainline they need the listener question answered first, since an
  unanswered request blocks QSEE.

### Test plan

Before choosing A, from the traces already on the host (a documenter
session; they hold secrets, so not for an implementer):
1. The first words of the enrolment token command and of the "get auth
   result" command. **Done for the first**, see "Four answers", 1.
2. From the `qseecomd` trace: did Gatekeeper's PIN check only read RPMB,
   or also write? **Done: it writes**, see "Four answers", 2.

On the phone, regular build, fingerprint HAL stopped, own probe:
3. **The deciding test, no finger.** Load the TA, init, ask for a
   challenge, hand it a token with an all-zero signature. Expected: an
   error. If the TA says 0, continue with 4.
4. With the owner: 12 touches without a valid token, then "end enrol".
   Expected: an error and no template. Store nothing. If this succeeds,
   the software route is open after all and this section is wrong.
5. Restart the stock HAL with `strace` already on `qseecomd`: does the TA's
   start use a listener?

Then, only with A chosen and built, on mainline:
6. Without a finger: chip found, sensor init 0, interrupt count steady for
   60 s, no listener request left unanswered, boot time unchanged, and
   with `fps_id` forced to `none` or `egis` no HAL and no feature.
7. With the owner: enrol, unlock, a wrong finger, five wrong fingers
   (lockout), after suspend, after a reboot, remove, and unlock refused
   after the removal.
8. Back on LineageOS slot A: its PIN still works.

### Four answers from the 5 December traces and the HAL binary (2026-12-26)

Desk work, no phone. This answers items 1 and 2 of the test plan above.
Read offline: the traces in `~/doha/mainline/logs/130-fpc-trace/` (they
hold secrets), the stock HAL binary and the TA image. *(binary)* = seen in
the HAL's code or in names inside the TA image; what a name suggests is
marked *(inferred)*.

**1. The command that hands the PIN proof to the TA**
- Group 3, command 3, "authorize enrol" *(binary; spec: Sony's HAL has the
  same numbers)*. It goes in its own 4 KiB buffer *(observed)*.
- Layout: word 0 = 3, word 1 = 3, word 2 = 69, then from byte 12 the 69-byte
  `hw_auth_token_t`, unchanged *(binary)*. The trace doesn't show these
  words: this buffer was mapped at another address than the probes read.
- Answer: the usual status in word 0 of the 64-byte response, 0 with the
  valid token of that day *(observed)*.
- A refusal would show there first: on any other status the HAL stops
  before "begin enrol" and before the first capture *(binary)*. The TA
  could also accept this step and refuse at "end enrol", as on the Pixel
  5a. No refusal has been seen on doha.

**2. The PIN check and RPMB**
- **A correct PIN writes RPMB twice, every time** *(observed)*: the 8
  traced checks gave 16 writes of two blocks each, in both the log and the
  `qseecomd` trace. One PIN entry in Settings causes several checks (4
  here). Gap: for a PIN set and checked 92 s after boot, before the trace
  ran, the log has no write lines; why is unknown.
- A wrong PIN was not in the traces. AOSP's Gatekeeper raises the failure
  counter before it compares and clears it after a match, so a wrong PIN
  should write once *(spec: `system/gatekeeper/gatekeeper.cpp`)*. A new PIN
  also clears the counter *(spec)*. The two writes above fit that order.
- No RPMB write was logged while templates were loaded, matched or stored,
  or while the TA started *(observed)*. The log shows writes only; a
  read during the TA's start would have been missed.
- LineageOS in slot A makes these same writes in daily use. New from
  mainline would be:
  - our own, new code passes the requests on. If it answers wrongly or
    stops half-way, the counter may stay raised or the TA may stay blocked
    *(inferred)*. One write is a single authenticated, reliable eMMC
    write, so a half-written block is unlikely;
  - the failure counter may be shared with LineageOS, so wrong PINs on one
    system could delay the other *(inferred)*;
  - the store probably also holds keymaster data, and our backup doesn't
    contain it *(inferred)*. The TA decides what is written, not Linux.
    The program must refuse any request to set the RPMB key.
- Listeners: only the RPMB one was active during the PIN check
  *(observed)*. The second one in the trace (fd 14) is `qseecomd`'s **time**
  service, going by its thread's log lines *(observed)*, not secure
  storage. Which others Gatekeeper needs at its first start is open.
- Open code exists: the Pixel 5a project serves RPMB with its own program,
  `qseecom-secure-storage`, and the file listeners with `fpc-files`
  *(third party)*. Qualcomm's BSD-3 `minkipc` has a `listeners` directory,
  but it is made for the newer `qcomtee` interface. None of it was read or
  tried on doha, and the first project's license wasn't checked.

**3. Enrol on LineageOS, use the template on mainline: plausible**

What speaks for it:
- Loading and matching took no PIN proof *(observed)*. The HAL had
  handed over the keymaster key at its start, though; whether the TA also
  matches without that key was never tried.
- At load the HAL gives the TA the file's bytes and a group number (0), and
  at match a challenge of 0. **It never passes the PIN's secure user id**
  *(observed)*. So nothing seen could tell the TA that the PIN has changed.
- The TA doesn't get the file name *(binary)*.
- Both slots have identical TrustZone, keymaster and modem images (the TA is
  in the modem image) in the backup of 2026-11-10 *(observed)*.
- No sign of a rollback counter: no RPMB write when a template is stored
  *(observed)*. So an older copy should load *(inferred)*.
- The Pixel 5a unlocked with a stored template after a reboot on a mainline
  kernel *(third party)*.

What is unknown:
- Which key encrypts the file. It looks encrypted, and names in the TA
  suggest TrustZone's own file encryption, so a key of this phone and this
  TA *(inferred)*. Whether boot state goes into that key is unknown.
- Names in the TA show that the template stores a secure user id
  *(binary)*. Whether it is ever checked at load or match is open.

**4. The test**

*Correction (2026-12-26): the first version of this answer said to
`fastboot boot` mainline and read the file from LineageOS's `/data`. That
can't work.* LineageOS encrypts `/data` per file (`fileencryption` in
`fstab_dynamic.qcom`; no metadata encryption). `vendor_de` needs a key that
vold wraps with the hardware keymaster. Mainline has a software KeyMint, so
it can't unwrap it; it would fail on that `/data`
(`docs/mainline/ANDROID-USERSPACE.md`). Root doesn't help. The phone also
runs mainline from slot B now, with the owner's data on `/data`, and
LineageOS can't start on that without a wipe.

**Where the file can be kept: `/metadata`.** 16 MiB ext4, not encrypted,
mounted read-write by both systems. The file is 130 KB.
- LineageOS reads `user.db` as root while it runs and copies the bytes the
  TA made. They stay encrypted by the TA; only Android's layer is gone.
- `/metadata` survives `fastboot erase userdata`, which is what
  `install-slotb.sh` uses in both directions.
- It does **not** survive a factory reset or `doha_return.sh`'s default way
  through recovery: those format `/metadata`.
- Use an own folder, `/metadata/fp130` (root, 0700, file 0600), not
  `/metadata/doha`, which is pulled with the logs. No `adb pull`, no hash or
  hex dump in a log, and no partition backup while the file is there.
- Not `persist` or `prodpersist` (factory data), and not an SD card.

**Stage 1, on LineageOS alone.** This is where the open question of answer
3 is tested; no mainline kernel work is needed for it. It needs an extended
`fpc-probe` (not written): start the sensor, load a file, set the group,
capture, identify, and nothing else. It must never store or update a
template.
1. `install-slotb.sh return`: **erases `/data`**, starts LineageOS (test
   build with root adb). Mobile-data steps of `CLAUDE.md`.
2. The owner sets a PIN and enrols one finger. This writes `/data` and, as
   always on LineageOS, RPMB.
3. Root copies `user.db` to `/metadata/fp130/`.
4. Stop the fingerprint HAL. With `strace` on `qseecomd`, run the probe on
   the copy, without the keymaster key. The owner touches with the enrolled
   finger, then with another one. If it doesn't match, repeat with the key,
   as the HAL does. This is the control: same PIN, same system.
5. Start the HAL. Remove the PIN, which also deletes the finger in Android,
   and set a new one. That gives a **new secure user id** *(spec:
   `LockSettingsService.java`)*.
6. Stop the HAL, restart the probe and use the old copy again, with the
   same two fingers.
   - Match: the PIN's id isn't checked. Go on to stage 2.
   - Refused, while step 4 worked: it is checked, the route is dead.
     Delete the copy.
7. `install-slotb.sh` for mainline: **erases `/data` again** (only the test
   data of this session), keeps `/metadata`.

**Stage 2, on mainline, later.** Only after a match in step 6, and only
once the kernel part exists: a way for the probe to reach the TA (today
there is only the test driver 0052) and an answer to every listener that
step 4 shows. Then: install the image with `install-slotb.sh update` (no
wipe), run the probe on `/metadata/fp130`, touch with the enrolled finger
and another one, delete the copy. It writes no RPMB if step 4 showed none.

**Cost for the owner** (minutes are estimates)

| | wiped | time | what the owner does |
|---|---|---|---|
| Stage 1 | **everything on the phone now**: apps, accounts, photos, messages stored on it, settings. No backup that can be put back has been tested | about 45 minutes, half of it at the phone, then setting up mainline again | types a PIN a few times, about 12 touches to enrol, about 6 test touches |
| Stage 2 | nothing | about 10 minutes | 2 to 4 touches |

**Risk.** For the hardware low: no partition table change beyond the usual
slot switch, no new kind of RPMB write. For the owner's data **high**: the
loss in stage 1 is certain, not a chance. Leftover: until it is deleted, an
encrypted template sits in `/metadata`, readable by root only.

**What a pass is worth.** It proves that unlocking works on mainline. It
isn't a feature yet: adding or replacing a finger would again cost two
wipes, and a factory reset deletes the copy.

**Recommendation.** Don't wipe the phone for this. Choose B for now. If the
phone goes back to LineageOS for another reason, do stage 1 then: the wipe
is paid for anyway. For fingerprint as a normal feature, only option A
allows adding a finger on mainline itself.

### Not proven

- That **doha's** TA refuses to enrol without a valid token: no refusal has
  been seen. Tests 3 and 4 settle it.
- That doha's `keymaster64` and Gatekeeper run on mainline at all.
- That a template made under another PIN still loads and matches (stage 1),
  and that it does so on mainline (stage 2).
- What an Egis unit's TA needs.

### Sources

- Pixel 5a: https://github.com/denialwm/linux-perpetua/pull/73,
  https://github.com/denialwm/linux-perpetua/pull/87,
  https://github.com/denialwm/phonewave/pull/27,
  https://github.com/denialwm/phonewave/pull/44
- Moto G42: https://github.com/denialwm/linux-perpetua/pull/287; suspend:
  https://github.com/denialwm/linux-perpetua/pull/304
- SM8450, wrapped key:
  https://github.com/omnipha/linux-qualcomm-sm8450/issues/56
- Sony HAL, commit `9dfd6e62`:
  https://github.com/sonyxperiadev/vendor-sony-oss-fingerprint
- Ubuntu Touch's biometryd says enrolment won't work without the
  Gatekeeper HAL (`fingerprint_hal.cpp`):
  https://gitlab.com/ubports/development/core/biometryd
- Fingerprint TAs check the enrolment token's signature:
  https://www.darknavy.org/blog/the_biometric_authtoken_heist/
- AOSP: https://source.android.com/docs/security/features/authentication
  and `ISession.aidl`, `SensorStrength.aidl` in the 24.0 tree.
- AOSP, 24.0 tree: `system/gatekeeper/gatekeeper.cpp`,
  `system/vold/FsCrypt.cpp`, `system/vold/KeyStorage.cpp`,
  `LockSettingsService.java`, `SyntheticPasswordManager.java`.
- Both fstabs: `device/motorola/amogus/rootdir/fstab_dynamic.qcom` and
  `mainline/android/device/motorola/amogus_doha_mainline/rootdir/fstab.doha`.
- Qualcomm's listeners for `qcomtee`: https://github.com/qualcomm/minkipc

Only the text of these pull requests and issues was read, not their code.

## Variant ident: FPC or Egis (backlog 1023)

Date 2026-12-24. Desk work, no phone used. doha ships with an FPC1020 or
an Egis ET516 sensor; the ROM has to run on both (`CLAUDE.md`). Our test
unit has FPC. Which sensor the borrowed Himax unit has is not written
down anywhere I found.

### What stock does

`init.oem.fingerprint2.sh` reads `/proc/hw/fps_id/ascii` (`fpc` on the
test unit) and loads the matching kernel module and HAL
(`fingerprint-fpc.md`, "Purpose" and "Lifecycle"). `/proc/hw` is
Motorola's `utags` driver (`drivers/misc/utag/utags.c` in our 4.14 fork,
GPL-2.0), instance `hw`, which parses the `hw` partition
(`mmi,main-utags = "/dev/block/bootdevice/by-name/hw"` in
`trinket-moto-common-overlay.dtsi`). `fpc_ident`/`egis_ident`, which
ask the TA, are not started on doha. Mainline has none of this: `git grep
'utags\|fps_id' mainline/` finds nothing.

The partition format, from `utags.c` *(spec)*: a chain of tags, each a
32-byte NUL-padded name, then three big-endian 32-bit words (payload
size, flags, util), then the payload padded to 4 bytes. The chain starts
with `__UTAG_HEAD__` and ends with `__UTAG_TAIL__` (size 0). A name
`tag/.attr` is an attribute of `tag`.

What the test unit's `hw` partition holds *(observed, 2026-12-24, read
offline from the 2026-11-10 partition backup, no phone)*: 68 tags.
`fps_id` = `fpc` with `.range` = `none,egis,fpc`, `.auto` =
`default=none` and `.system` = `ro.vendor.hw.`; `fps_id2` is the same
again (`fpc`). `fps` = `true` with `.chosen` = `mmi,`. Attributes say how
each value leaves the partition: `.chosen` tags are passed by the boot
loader as `/chosen/mmi,<tag>`, `.cmdline` tags as `androidboot.<tag>=`
(the `radio` and `dualsim` tags carry `.cmdline`, and
`androidboot.radio=ROWN` and `androidboot.dualsim=true` are on the real
command line), and `.system` tags become the Android property
`ro.vendor.hw.<tag>` (`fingerprint-fpc.md` saw `ro.vendor.hw.fps_id` =
`fpc` on 4.14) *(inferred from the tags and the logs)*.

### Options

1. **Boot loader `/chosen` or command line: ruled out.** The real command
   line in `~/doha/mainline/logs` has no fingerprint value (about 30
   distinct `androidboot.*` keys checked). `/chosen` has `mmi,fps`, but that is the
   `fps` tag (`true`: a sensor is fitted), not the vendor. `fps_id` has
   no `.chosen` or `.cmdline` attribute, so the boot loader never passes
   it. The panel selector (patch 0031) can use `/chosen` only because
   the boot loader passes `mmi,panel_name`.
2. **Probe the sensor's hardware ID over SPI: ruled out.** The SPI bus
   belongs to TrustZone; Linux never talks to the sensor (no SPI node in
   the vendor DT, `fingerprint-fpc.md` section B; postmarketOS notes the
   same for SM7150, see "What others do"). The only way to the ID is the
   TA, which is what `fpc_ident` does: load `fpctzapp`, ask it, unload.
   It needs Route A, the TA image, a second TA for Egis, and loading a
   TA for a sensor that isn't there is not known to be harmless. Kept as
   a fallback only (below).
3. **GPIO strap: none known.** Both vendor nodes use the same lines (IRQ
   tlmm 92, reset 93, LDO enables 127 and 128) and neither has an ID GPIO
   (`trinket-doha-fps-overlay.dtsi`). Sony's Nile phones, which also
   ship with either sensor, get a hardware type from their kernel driver
   (`ET51X_IOCRHWTYPE` in `egistec/EgisFpDevice.cpp` of
   https://github.com/sonyxperiadev/vendor-sony-oss-fingerprint, read by
   `service.cpp` to pick the FPC or Egis HAL); doha's DT gives no
   such line. Reading the IRQ line's idle level after a reset is not an ID
   either: nothing says the two sensors differ there.
4. **Read the `hw` partition's `fps_id` tag.** The same data stock uses,
   written at the factory for every unit. Two ways:
   - a. in the kernel, a read-only `utags`-like node;
   - b. in userspace, a small read-only tool run by init.

### Decision: 4b, userspace reads `fps_id` from the `hw` partition

Reasons:

- Only userspace needs the answer: which kernel module to load and which
  HAL to start. The kernel side can stay variant-free: the FPC node
  (draft patch 0252) is in the DT on every unit, as both nodes are on
  stock, and its driver is a module that init loads only on FPC units.
  The panel is different: its choice has to be made at `arch_initcall`,
  before the DSI and SPI children exist, so 0031 is kernel code.
- A kernel driver would have to open a block device by path after the
  eMMC has probed, which upstream keeps to a few special cases (root,
  resume, `pstore/blk`); nothing upstream would take it, and a kernel
  node gains nothing over a tool.
- Downstream `utags.c` writes: when the chain doesn't parse, its
  `load_utags()` erases the `hw` partition and writes an empty chain
  (`init_empty()`). The reader must never open the partition for
  writing; a tool that does `open(O_RDONLY)` and the SELinux policy below
  make that easy to check.
- It keeps stock's names: set `ro.vendor.hw.fps_id`, as the tag's
  `.system` attribute and stock do.

How it should work (the design; as written, see "The reader" below):

- A small vendor tool, e.g. `doha-hwtag fps_id`, run as a oneshot early in
  init (after `/dev/block/by-name` exists, before `post-fs-data`): open
  `/dev/block/by-name/hw` read-only, walk the chain from
  `__UTAG_HEAD__` with every length checked against the partition size
  (8 MiB here, the chain itself about 4 KiB), print the payload of the exact
  name `fps_id` (not `fps_id/.…`). init sets `ro.vendor.hw.fps_id` from it.
- `fpc`: `insmod` the FPC IRQ/reset module (0252), then start the FPC
  HAL. `egis`: the Egis module and HAL, when they exist. Anything else
  (`none`, missing tag, a chain that doesn't parse): start no fingerprint
  HAL and log the raw value. **Never default to a vendor**: LineageOS 23.2
  did that (Egis default, Forgejo #3,
  `docs/upstream-bugs/lineage23.2-fingerprint-wrong-hal-egistec-fallback.md`)
  and FPC units had no fingerprint and a log flood.
- `fps_id2` holds the same value here; its purpose is unknown. Read
  `fps_id`, log a mismatch with `fps_id2`.
- SELinux: label the `hw` partition with its own block-device type,
  give the tool's domain `r_file_perms` on it and nothing else; a
  `neverallow` on write keeps it read-only.
- Fallback, only if an Egis unit turns out to have no usable `fps_id`:
  option 2, a TA-based ident in the open HAL, as `fpc_ident` does.

### The reader (written 2026-12-24, backlog 1037; host-tested only)

`mainline/android/device/motorola/amogus_doha_mainline/rootdir/doha_fps_id.sh`,
a mksh script on the vendor partition (`/vendor/bin/doha_fps_id.sh`,
`device.mk`), not a compiled tool: the walk needs only `od` and `tr`,
which `toybox_vendor` builds (`CFG_OD`, `CFG_TR` in its generated
config, checked in the 24.0 tree; not yet seen on a mainline image).

- `init.doha.rc`, `on post-fs`: `exec - root root --` the script. Its
  file label puts it in its own domain `doha_fps_id`.
- It walks the chain with one `od -j OFFSET -N 44` per tag (header
  only; the shell never holds a NUL), checks the first tag is
  `__UTAG_HEAD__`, every size (first hex digit 0-7, then at most 64 KiB, so
  mksh's 32-bit `$(( ))` cannot wrap) and stops at `__UTAG_TAIL__` or 64 KiB. Only
  the exact names `fps_id` and `fps_id2` count (`fps_id/.range` and the
  like are other tags). The payload is compared as hex against
  the whitelist `fpc` and `egis` (each with or without its one NUL);
  `FPC`, `fpcx`, `none` or anything else is not accepted.
- Result in `vendor.doha.fps_id` = `fpc`, `egis` or `none` (unreadable,
  short read, bad head, bad size, no tail, no tag, unknown value), with a
  kmsg line giving the reason and the raw hex. A difference from `fps_id2`
  is logged. `on property:vendor.doha.fps_id=*` sets
  `ro.vendor.hw.fps_id` from it (init may set `ro.*`; the script's domain
  may not).
- The partition is only opened by `od` for reading. SELinux:
  `hw_block_device` (`/dev/block/by-name/hw`), `r_file_perms` for
  `doha_fps_id` and `neverallow ... blk_file { append write }` for
  everyone but `su` on test builds; the sepolicy host check passes.
- Since 2026-12-31 init runs the script at `on init` and the chain in
  `doha-fingerprint.rc` loads the module and starts the HAL (see "Status").
  The two items below are the state of 2026-12-24.
- Module and HAL triggers (`on property:ro.vendor.hw.fps_id=fpc`:
  `insmod` the 0252 module, `start vendor.fps_hal`; the same for `egis`)
  are **commented out** in `init.doha.rc`: the image has no FPC module
  (0252 is a draft) and no fingerprint HAL yet. With `none`, nothing is
  ever started.
- Test: `doha_fps_id.sh` section of `mainline/android/tests/
  doha-init-helpers-selftest.sh` (in `run-host-tests.sh`): synthetic
  chains made on the fly (fpc, egis, none, wrong case, garbled value, attribute
  tag only, no tag, fps_id2 mismatch, bad head, size with the high bit,
  size past the limit, truncated chain, empty, zeros, missing device, image
  unchanged afterwards), and, when the private backup is on the host, the
  test unit's real `hw` image (copied to a tmp dir, not committed): `fpc`.
- Not done: a phone run. Open: `od` and `tr` present in `/vendor/bin`, SELinux
  denials on the first boot, `ls -l /dev/block/by-name/hw` showing the label, and
  an Egis unit's tag (spelling `egis` is taken from `.range`).

### What it needs from the phone (a later session, all read-only)

- Test unit: nothing new for the tag (the backup above has it). On the
  next mainline boot: `ls -l /dev/block/by-name/hw` and `dd
  if=/dev/block/by-name/hw bs=4096 count=1 | sha256sum`, compared with
  the first 4 KiB of the backup's `hw.img`, to show the tool will read
  the same bytes; and `xxd /proc/device-tree/chosen/mmi,fps` to confirm
  the `true` read above.
- **An Egis unit's `fps_id`** is the real gap: we don't have one. On the
  borrowed Himax unit (read-only adb only, its OS is not touched),
  `cat /proc/hw/fps_id/ascii /proc/hw/fps_id2/ascii` tells which sensor it
  has; if Egis, also `getprop ro.vendor.hw.fps_id`. An outside Egis owner
  could send the same two lines.

### Others

- No LineageOS or other Motorola tree that I found decides itself: they
  ship stock's `init.oem.fingerprint2.sh` and the `utags` kernel driver
  (for example the Evolution X `rhodep` tree,
  https://git.evolution-x.org/Evolution-X-Devices/device_motorola_rhodep/commit/53b297734ed84b86746abebbc7efa1509461c5da,
  search snippet only: it installs the script, whose changelog mentions
  `fps_id` in persist).
- Mainline FPC1020 work: Yassine Oudjana's msm8996-mainline tree has a
  WIP UIO driver `drivers/uio/uio_fpc1020.c` (2021, reset GPIO, three
  regulators, IRQ through UIO, runtime PM),
  https://gitlab.com/msm8996-mainline/linux/-/blob/060c6534f2e6859a99be6cf8ce1c600f9fed09ed/drivers/uio/Makefile.
  It isn't upstream and doesn't tell variants apart (that phone has one
  sensor). I found no linux-arm-msm posting of an fpc1020 driver.
