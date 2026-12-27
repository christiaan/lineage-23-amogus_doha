# Fingerprint on mainline: the auth-token key and the keymaster TA

Forgejo #130. Companion to [fingerprint-fpc.md](fingerprint-fpc.md) and the
"ion and qseecom" bullet in [MAINLINE-ANALYSIS.md](MAINLINE-ANALYSIS.md).
Sources are public only. Labels: *(spec)* = public documentation or code,
*(observed)* = from our own earlier layer-2 work, *(inferred)* = our
reasoning, not confirmed.

**Update 2026-12-26:** option C below (software KeyMint, weak unlock)
fails at enrolment, going by reports from a Pixel 5a: the TA makes no
template without a token signed in TrustZone. See "Authentication tokens"
in [fingerprint-mainline.md](fingerprint-mainline.md).

## Question

At start-up the FPC TrustZone app `fpctzapp` gets its auth-token (HMAC)
key from Qualcomm's QSEE keymaster TA (`keymaster64`, command 0x205) via
the HAL. On a mainline doha, how can the fingerprint TA get that key, and
does the system then still need Qualcomm's closed keymaster TA and HAL?

## Findings

1. **What Sony's HAL does** *(spec: sonyxperiadev/vendor-sony-oss-fingerprint,
   `QSEEKeymasterTrustlet.cpp/.h`, master)*. The HAL opens the QSEE app
   `keymaster64` (0x2400-byte shared buffer) and sends an 8-byte request
   `{cmd_id = 0x205, auth_type = 0x02}`. The reply is a 12-byte header
   `{status, offset, length}`; the key blob is `length` bytes at `offset`
   in the same shared buffer. The blob size is at most 0x98 (152) bytes,
   named `QSEE_KEYMASTER64_MASTER_KEY_SIZE`. A nonzero status aborts the
   HAL. The HAL then hands the blob unchanged to the FPC TA (our
   fingerprint-fpc.md: group 3 / command 5, "set key data", length 152).
   This matches what we saw on doha *(observed)*. The HAL never interprets
   the blob. Whether it is the raw HMAC key or a blob wrapped for the
   fingerprint TA is not visible from the HAL *(open, see below)*.

2. **How Android ties fingerprints to KeyMint** *(spec:
   <https://source.android.com/docs/security/features/authentication>)*.
   After a match the fingerprint TA signs a `HardwareAuthToken` (format in
   `HardwareAuthToken.aidl`) with an HMAC key. The token goes through the
   fingerprint HAL to keystore2 and on to KeyMint, whose TA verifies it.
   The key is generated fresh at every boot and shared by Gatekeeper,
   KeyMint and the biometric TAs. The page names two ways to share it:
   the `ISharedSecret` multi-way agreement run by keystore2 at start-up
   (needs a common pre-shared secret), or direct sharing between TAs in
   the same secure environment through a platform-specific mechanism. On
   Trusty "the HMAC key is kept solely in KeyMint"; Fingerprint and
   Gatekeeper ask KeyMint for it on each use. Qualcomm's 0x205 command is
   exactly that "ask KeyMint" step, in the QSEE flavour.

3. **A software KeyMint cannot share a key with a QSEE TA** *(inferred,
   consistent with spec)*. `ISharedSecret` only runs between KeyMint/
   Keymaster and Gatekeeper implementations that speak the AIDL/HIDL
   interface and share a pre-shared secret. The fingerprint TA does not
   implement it; it takes its key through the vendor command above. A
   software KeyMint in Android userspace would generate its own key, which
   the TA cannot read, and the TA's key lives in TrustZone, which Linux
   cannot read. So the two cannot be made to agree by negotiation. The
   only agreement paths are: (a) the TA is given the software side's key
   (needs a TA command that accepts a plain key, which the closed TA may
   not have; command 3/5 takes a 152-byte blob of unknown format), or
   (b) the software KeyMint adopts the TA's key (it cannot read it, same
   problem). Neither is available from public information.

4. **Keymaster on mainline** *(spec, partial)*. Searches of postmarketOS
   and Qualcomm material found no mainline support for Qualcomm's
   keymaster TA. Mainline has the legacy QSEECOM SCM calls (app lookup and
   send, see MAINLINE-ANALYSIS.md) and the `qseecom` driver used for
   `uefisecapp` only. Waydroid-style Android on mainline phones runs
   without hardware keymaster. The AOSP tree has the old Qualcomm
   keymaster HAL (`platform/hardware/qcom/keymaster`, `keymaster_qcom.cpp`)
   that talks to the TA with the same QSEECom start-app / send-command
   calls *(spec)*. So a Qualcomm keymaster path needs the same Route A
   kernel interface as the fingerprint path, nothing more exotic.

5. **Android requirements** *(spec:
   <https://source.android.com/docs/security/biometric>)*. The CDD defines
   Class 3 (strong), Class 2 (weak) and Class 1 (convenience). Class 3
   and 2 need acquisition, enrollment and matching inside the secure
   environment, which the FPC TA satisfies. Keystore support differs:
   only Class 3 supports per-operation auth-bound keys, Class 2 supports
   time-bound keys only, Class 1 integrates with the lock screen only.
   Both Class 3 and 2 rely on the auth token reaching KeyMint, so they
   both want a working HMAC key. The exact CDD 7.3.10 wording and the
   HAL field that selects the class were not retrieved *(open)*.

6. **Does the fingerprint still unlock the screen without a valid token?**
   *(inferred)* Keyguard needs only the HAL's success callback; the token
   matters to keystore2/KeyMint and Gatekeeper-bound features (auth-bound
   keys, Class 3 certification). If the TA had no key, it would either
   refuse to match or sign with a wrong key; which one is unknown. Not
   verified; do not rely on it without a test.

7. **Loading `keymaster64` on mainline** *(inferred)*. On doha the keymaster
   HAL loads the TA from `/vendor/firmware` through the same `/dev/qseecom`
   load request as the fingerprint TA; we only ever saw `EEXIST` for it
   because it was already loaded *(observed)*. So loading it needs nothing
   beyond Route A's load request. What it may need beyond that is
   listeners: keymaster TAs commonly use secure storage or RPMB served by
   userspace `qseecomd`, for key-blob storage and rollback counters. This
   is the same open question 4 as for `fpctzapp`: does the TA block on a
   listener. A trace of `qseecomd` during 0x205 answers it. The
   2026-12-05 session saw a listener serve `keymaster64` command 0x10b
   (from the keymaster HAL), so the TA does use one *(observed)*; 0x205
   was not covered (open question 2). The Qualcomm
   KeyMint stack on this device also needs the keymaster HAL and a boot
   state / verified-boot handoff (`androidboot.*`, vbmeta digest), which
   a mainline boot flow would have to provide *(inferred)*.

## Options for mainline

- **A. Keep QSEE keymaster: Route A plus the stock keymaster HAL (or a
  small clone).** Provide the legacy QSEECOM char device with app load and
  listeners as needed, run Qualcomm's keymaster HAL, and have our own
  fingerprint HAL fetch 0x205 and pass it to `fpctzapp`, as Sony's does.
  Pros: reproduces the stock behaviour exactly, so Class 3 and auth-bound
  keys keep working; one kernel interface serves both TAs. Cons: still
  depends on Qualcomm's closed TA and the vendor HAL (already true for the
  fingerprint TA, so no new category of dependency); may need listener
  support; needs a KeyMint-facing shim since Android 17 expects KeyMint
  AIDL, not the old keymaster HIDL (Android has a keymaster-to-KeyMint
  wrapper, whose availability on 17 must be checked).

- **B. Software KeyMint plus a Qualcomm key shim.** Not workable as such
  (finding 3): the TA's key is unreachable. Only possible if the TA
  accepts an externally supplied plain key, unknown.

- **C. Software KeyMint, fingerprint as weak/convenience unlock.** Run
  fingerprint with no valid HMAC agreement and register it as Class 2 or
  1. Pros: no dependence on the keymaster TA. Cons: Class 2/1 cannot do
  auth-bound per-operation keys; whether the TA refuses to match with no
  key is unknown (finding 6); and a software KeyMint is itself weaker than
  a TEE one, so key security drops for everything, not only fingerprint.
  Android does not make the user-facing lock screen dependent on class,
  but app features (BiometricPrompt Strong) disappear.

- **D. No fingerprint.** Fallback if neither A nor C works. PIN only.

## Verdict

Option A is the realistic route: the fingerprint TA cannot be fed by a
software KeyMint, and the keymaster TA needs nothing from the kernel that
Route A does not already provide, except possibly listeners. So on a
mainline doha the system still needs Qualcomm's closed keymaster TA (and a
HAL to talk to it) if fingerprint is to produce valid auth tokens. Option
C is the fallback, with the caveat that it is untested.

## Open questions

1. Is the 152-byte blob from 0x205 the raw HMAC key, or wrapped for the
   fingerprint TA? Decides whether any outside key could ever be fed to
   command 3/5. (Blob contents deliberately not recorded.)
2. Does `keymaster64` command 0x205 block on a `qseecomd` listener
   (RPMB, secure storage)? Trace `qseecomd` during one 0x205 call.
   Partly answered 2026-12-05 (`fingerprint-fpc.md`, open question 4):
   a `qseecomd` listener (fd 14, 0x4e48-byte buffer) woke during
   `keymaster64` command 0x10b sent by the keymaster HAL, and the RPMB
   listener during gatekeeper command 0x1002. 0x205 itself runs at the
   fingerprint HAL's start-up, which that `qseecomd` trace did not cover,
   so it is still open. Update 2026-12-26: the
   fd 14 listener is `qseecomd`'s time service, and each correct PIN
   writes RPMB twice; see "Four answers" in
   [fingerprint-mainline.md](fingerprint-mainline.md).
3. What does `fpctzapp` do with no key set: refuse match, or sign
   unverifiable tokens? Test by skipping 0x205 on stock (test unit only).
4. Is a keymaster-HIDL to KeyMint-AIDL wrapper still shipped on Android
   17, and does Qualcomm's keymaster HAL on doha already use one?
5. CDD 7.3.10 wording and the HAL field that selects the biometric class.
6. Whether keymaster64 also needs boot-state parameters from the
   bootloader that a mainline boot flow would not set.
