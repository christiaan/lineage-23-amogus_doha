# Kernel CFI and shadow call stack on doha mainline (#364)

Desk work, 2026-12-22 (the permissive image has since booted twice, see
"Boot status" below). Research:
`~/doha/mainline/m5-orchestration/research/cfi-scs-364.md` (private).
The default build is unchanged; both variants are opt-in through
`EXTRA_FRAGMENTS` in `mainline/build.sh`.

## Variants
| EXTRA_FRAGMENTS | Fragment | Symbols |
|---|---|---|
| `scs` | `config-scs.fragment` | `SHADOW_CALL_STACK=y` |
| `cfi-permissive` | `config-cfi-permissive.fragment` | `CFI=y`, `CFI_PERMISSIVE=y` |
| `scs cfi-permissive` | both | all of the above |

Symbol names checked on `rebase-74-trial` (arch/Kconfig, arch/arm64/Kconfig):
`CFI` (kCFI; `CFI_CLANG` is only a transitional stub, no LTO needed),
`CFI_PERMISSIVE` (depends on CFI), `SHADOW_CALL_STACK` (needs
`ARCH_SUPPORTS_SHADOW_CALL_STACK`, selected on arm64 when
`CC_HAVE_SHADOW_CALL_STACK`; clang 22 has it; needs MMU and
`DYNAMIC_FTRACE_WITH_*` or no `FUNCTION_GRAPH_TRACER`, and we don't set
the latter). `CFI_ICALL_NORMALIZE_INTEGERS` is selected by `RUST` when
`CFI=y` (and `RUST` needs `HAVE_CFI_ICALL_NORMALIZE_INTEGERS_RUSTC`, met by
rustc 1.91.1), so C and Rust binder share CFI tags. `build.sh`'s
"wanted X, got Y" report after olddefconfig shows if a symbol was dropped.

## Rust and SCS (answer)
arch/arm64/Makefile (7.4) has, under `ifeq ($(CONFIG_SHADOW_CALL_STACK), y)`:
`KBUILD_CFLAGS += -ffixed-x18` and `KBUILD_RUSTFLAGS += -Zfixed-x18`. So
Rust code reserves x18 and is safe to mix with SCS C code, but rustc is not
asked to instrument (no `-Zsanitizer=shadow-call-stack`): Rust frames
(binder) push no return address on the shadow stack, so they are unprotected,
not broken. C callers into Rust and back keep their own shadow entries.
rust/Makefile has no SCS handling. The root Makefile's `CC_FLAGS_SCS` is C
only (and absent with `DYNAMIC_SCS`). For CFI, Rust is instrumented
(`-Zsanitizer=kcfi -Zsanitizer-cfi-normalize-integers`).

## Procedure
Use one KOUT and NAME per variant, with `ANDROID=1`, e.g.:
```
ANDROID=1 EXTRA_FRAGMENTS="scs" KOUT=~/android/doha-mainline-kernel-out-m1-scs \
  NAME=boot-android-scs mainline/build.sh
ANDROID=1 EXTRA_FRAGMENTS="scs cfi-permissive" KOUT=~/android/doha-mainline-kernel-out-m1-cfi \
  NAME=boot-android-cfi mainline/build.sh
```
(Order: SCS alone first, then SCS + permissive CFI. A baseline build or
the current 302r numbers is the third column.)
1. Build; record wall time (`time`), and `Image` / `Image.gz` size in
   `$KOUT/arch/arm64/boot/` versus the baseline (`ls -l`; expected SCS about
   +2 %, kCFI +3-6 %). Check `grep -E 'SHADOW_CALL|CONFIG_CFI' $KOUT/.config`.
2. Boot (`test-boot.sh`), then `mainline/android/check.sh run <name>` and
   `check.sh compare <baseline> <name>`; any FAIL is a regression to look at.
3. Beyond check.sh, exercise each path at least twice (CFI reports only
   executed paths): camera, a call, suspend/resume several times, Bluetooth
   off/on, Wi-Fi incl. WoW and SoftAP/P2P, audio DSP restart, fastrpc
   (sensors), charger plug/unplug, vibrator, NFC.
4. Collect: `adb shell dmesg | grep -i -E 'CFI failure|cfi'` and
   `adb shell 'dmesg | grep -i -E "BUG|Oops|panic"'`; after a SCS-only
   boot expect none of either. Each CFI line names the call site and the
   expected type: file it per driver.
5. Fix with the prototype, never a cast; look for an upstream fix first.
   Enforcing (drop `CFI_PERMISSIVE`) only after a clean run of step 3.
Likely mismatches: q6voice, apr callbacks, ath10k WoW, camss ops, fastrpc.

## Result p1229-cfi and the new default (2026-12-24, #364 comment 20740)
`EXTRA_FRAGMENTS="scs cfi"` (enforcing kCFI + SCS) booted and ran ~1340 s
with no CFI failure across audio-DSP, fastrpc and modem restarts, suspend,
Wi-Fi and BT toggles, camera preview and the vibrator. That meets step 3
for the rows run, so enforcing is now the default:

- `ANDROID=1 mainline/build.sh` (and so the kernel that
  `mainline/android/build.sh` packs) merges `scs cfi` when `EXTRA_FRAGMENTS`
  is unset. Opt out with `NO_CFI=1`, or `EXTRA_FRAGMENTS=` (empty); any other
  value replaces the default (e.g. `EXTRA_FRAGMENTS="scs cfi-permissive"`).
  Non-Android builds are unchanged (no extras).
- The fragment hash is in the KOUT stamp, so an existing Android KOUT goes
  stale: rerun `ANDROID=1 mainline/build.sh config kernel`.
- Rows never run under CFI: WoW, SoftAP, P2P, charger plug/unplug, a call,
  bt-s2idle, doze. CFI reports only executed paths, so a panic may still
  come from one of them. It shows as a timer return (the phone reboots)
  with `CFI verdict: CFI FAILURE` from `test-boot.sh` (PR 934). Rebuild with
  `NO_CFI=1` to confirm whether CFI is the cause, then fix the prototype.

## kCFI desk review of our kernel patches (2026-12-22)
Scope: `git diff v7.4..rebase-74-all` in `~/android/doha-mainline-kernel`
(162 files, +23951 lines: every patch on master plus the open branches).
Method: grep of the added lines for function-pointer casts (`(void (*)`,
`(int (*)`, `(irq_handler_t)`, `(work_func_t)`, `.cb = (...)`), then a prototype
check of every callback registration in added code. Desk only, nothing built.

**Result: no kCFI risk spot found in code we add.** No fn-pointer cast, no
`__nocfi`, no `(void *)` callback anywhere (the only `(void *)` hits are data
pointers: ath10k `wmi-tlv.c` skb/tlv, `motorola-doha-variant.c` `pc->value`).
Checked and matching (file:line on `rebase-74-all`):

| Kind | Where | Prototype |
|---|---|---|
| `devm_add_action*` | aw8695.c:412, focaltech_ft8719.c:692, himax_hx83112a.c:747, qcom_pmi632_charger.c:2093, soundwire/qcom.c:1650, lpass-macro-common.c:123, q6voice.c:229 | all `void fn(void *)`, no typed-pointer callee |
| `INIT_WORK` / delayed work | aw8695_work:174, fts_*_work:555/563, hx_*_work:595/603, pmi632_monitor:838 | `(struct work_struct *)` |
| IRQ | fts_irq:615, hx_irq:659, nq_nci_irq:81 | `irqreturn_t (int, void *)` |
| notifier_block | qcom_swrm_lpass_block/notify, lpass_macro_restart_notify, wcd937x_lpass_notify | `(nb, unsigned long, void *)` |
| APR | q6cvp/q6cvs/q6mvm `.callback = q6voice_common_callback` (q6voice-common.c:199) | matches `apr_driver.callback` (apr.h:163) |
| ops tables | camss vfe `.subscribe_event`, `.update_status` wcd937x-sdw, q6voice-dai `.read/.write/.open`, qcom-wdt ops, ath10k `gen_wow_set_action_wakeup` (wmi-tlv.c:3782 vs wmi-ops.h:182), `module_param_cb` `doha_camss_set` | same as the ops struct |
| kthread | doha_ta_test.c:214 `int ta_thread(void *)` | `threadfn_t` |

Rust binder: our patches touch no `rust/` or `drivers/android/` file, so the
Rust-C indirect calls are upstream's. With `CFI=y` `RUST` selects
`CFI_ICALL_NORMALIZE_INTEGERS` (init/Kconfig:2069-2070), so they share tags.

Remaining risk is in upstream code we reach, not in our diff: `q6voice`
(ported, but prototypes above match), ath10k WoW/snoc, camss vfe ops, fastrpc,
`hci_qca`, dwc3. Only the permissive run in the Procedure above finds those.
When a CFI line names one, fix the prototype or look for a lore fix first.

Symbols confirmed on `rebase-74-all` (Kconfig line): `SHADOW_CALL_STACK`
(arch/Kconfig:763; depends `ARCH_SUPPORTS_SHADOW_CALL_STACK` :756,
`DYNAMIC_FTRACE_WITH_ARGS||_REGS||!FUNCTION_GRAPH_TRACER`, `MMU`;
`CC_HAVE_SHADOW_CALL_STACK` arch/arm64/Kconfig:1749), `CFI` (:946; depends
`ARCH_SUPPORTS_CFI` :927 and `-fsanitize=kcfi`), `CFI_PERMISSIVE` (:998,
depends `CFI`), `CFI_ICALL_NORMALIZE_INTEGERS` (:968),
`HAVE_CFI_ICALL_NORMALIZE_INTEGERS(_RUSTC)` (:984/:990); `CFI_CLANG` (:962)
is the transitional stub. The fragment names are right.

## olddefconfig check (2026-12-22)
Config only, nothing compiled. Tree `rebase-74-all`, ARCH=arm64 LLVM=1 with
the toolchain `build.sh` uses (AOSP clang-r596125 = clang 22.0.2, rustc
1.91.1, AOSP bindgen), run on the host in a throwaway O= dir because
`build.sh` is a host script (the `doha-mainline-build` container is the
LineageOS one). Fragments: doha + android + the variant, merged as
`build.sh` does, then `olddefconfig`.

| Variant | Result in .config |
|---|---|
| `scs` | `SHADOW_CALL_STACK=y`, `CFI` not set; all else as expected |
| `scs cfi-permissive` | `SHADOW_CALL_STACK=y`, `CFI=y`, `CFI_PERMISSIVE=y`, `CFI_ICALL_NORMALIZE_INTEGERS=y` |
| `cfi-permissive` | `CFI=y`, `CFI_PERMISSIVE=y`, `CFI_ICALL_NORMALIZE_INTEGERS=y`, SCS off |

Every requested symbol survives. Compiler capability symbols all met:
`CC_HAVE_SHADOW_CALL_STACK=y`, `ARCH_SUPPORTS_SHADOW_CALL_STACK=y`,
`ARCH_SUPPORTS_CFI=y`, `HAVE_CFI_ICALL_NORMALIZE_INTEGERS=y` and `_RUSTC=y`,
`RUST=y`, `ANDROID_BINDER_IPC_RUST=y` (binder check in `build.sh` passes).
No `LTO_CLANG` and no `CC_HAS_KCFI` symbol exists or is needed in 7.4 (kCFI
is plain `-fsanitize=kcfi`); `FUNCTION_GRAPH_TRACER` and `DYNAMIC_SCS` are
unset, so SCS has no extra dependency. Nothing the toolchain lacks.
Compiles (scs + cfi-permissive on p1223b, 2026-12-22, see the compile-only section below). Booted since: p1223d-cfi-1 and p1223f-cfi-1 both PASS in permissive mode (see "Boot status" below).

## Boot status (2026-12-23)
Both permissive images (`scs cfi-permissive`) booted on the test unit, `fastboot boot` only:

| run | kernel | result | evidence |
|---|---|---|---|
| p1223d-cfi-1 | p1223d | PASS, CFI failures 0, tainted 0 | `~/doha/mainline/logs/p1223d-cfi-1/`, #364 c14773 |
| p1223f-cfi-1 | p1223f | PASS, CFI failures 0, SCS corruption 0, `hardening-check.sh dmesg` PASS (before the boot-marker rule; INCONCLUSIVE now, see below), 4 Wi-Fi/camera/BT/idle cycles | `~/doha/mainline/logs/p1223f-cfi-1/` (dmesg-final.txt and logcat.txt: 0 `CFI failure`), #364 c15156 |

Since #364 review 812 (c18859), `hardening-check.sh` in phone mode returns INCONCLUSIVE (exit 3), never PASS, when dmesg is empty or unreadable (dmesg_restrict), has no boot marker (`Linux version` / `Booting Linux`: the ring buffer wrapped and an early CFI report may be gone), or the `tainted` file is empty. The p1223f-cfi-1 PASS predates these rules: checked 2026-12-24, its `dmesg-final.txt` (2324 lines) starts at 10.36 s with no boot marker, so a phone-mode run on that log would now be INCONCLUSIVE. The 0 `CFI failure` there is a grep of what the ring buffer still held, not proof about the first 10 s; `hardening-check.sh dmesg <file>` applies the same rules since #364 (file mode: no boot marker, empty or unreadable text is INCONCLUSIVE, exit 3), so it prints INCONCLUSIVE on that file too.

Not covered by either run (so the "each path twice" rule of "What the
permissive boot must show" is not met): a call (needs a SIM), suspend/resume
cycles, Wi-Fi WoW and SoftAP/P2P, audio DSP restart, fastrpc restarts,
charger plug/unplug, vibrator. The p1223f-cfi-1 cycles ran Wi-Fi off/on and
scan, camera, Bluetooth off/on and idle only (c15156).

Tally of the Procedure step 3 paths per run (backlog 692, 2026-12-23).
No later permissive run exists (`ls ~/doha/mainline/logs | grep cfi`: only
p1223d and p1223f). Cells: logged = a file in the run's log dir shows the
path; activity only = the run section or ticket comment says it was driven,
but no log file records the result; not run = neither.

| path | p1223d-cfi-1 | p1223f-cfi-1 |
|---|---|---|
| camera | activity only (one camera opened with bind-mounted modules, "Result: p1223d-cfi-1"; `check.sh` cameras FAIL, 0 devices) | logged (`check.txt` PASS cameras 1; `cycles.txt` `cameras=1` in 4 cycles) |
| call | not run | not run |
| suspend/resume | not run | not run |
| Bluetooth off/on | logged (`activity.txt`, 7 cycles of `disable`/`enable: Success`) | activity only (cycles named in c15156; `cycles.txt` records CFI and tainted counts only) |
| Wi-Fi off/on, scan | partly logged (`activity.txt`: 7 cycles, each with an unlabeled scan-result count, 4 in cycles 1-6 and 2 in cycle 7, matching #364; the Wi-Fi off/on commands themselves are not in the file) | activity only (same; `check.txt` wifi SKIP, no network) |
| Wi-Fi WoW, SoftAP/P2P | not run | not run |
| audio DSP restart | not run | not run |
| fastrpc restart | not run | not run |
| charger plug/unplug | not run | not run |
| vibrator | not run | not run |
| NFC | logged (`p1223d-cfi-1-nfc/summary.txt`: 8 passed; `p1223d-cfi-1/nfc.txt` is only a usage error) | logged (`p1223f-cfi-1-nfc/summary.txt`: 8 passed) |

Paths with two logged passes: NFC (1 of 12 counted paths, WoW and
SoftAP/P2P counted separately). Paths still short of two passes: camera
(one logged), Bluetooth (one logged), Wi-Fi off/on and scan (only the per-cycle scan counts of p1223d-cfi-1 logged),
call, suspend/resume, Wi-Fi WoW, SoftAP/P2P, audio DSP restart, fastrpc,
charger, vibrator (none run).

Next step to enforcing: first run the uncovered paths above on a permissive
image with 0 `CFI failure` lines. Then build with
`EXTRA_FRAGMENTS="scs cfi"`: `mainline/config-cfi.fragment` exists since
#364 (`CONFIG_CFI=y`, `# CONFIG_CFI_PERMISSIVE is not set`; in v7.4
`arch/Kconfig` `CFI` is the kCFI symbol and `CFI_CLANG` only a transitional
alias, so no `CONFIG_CFI_CLANG`), and `build.sh` exits 2 on `cfi` together
with `cfi-permissive` (selftest covers it). Use a separate KOUT and NAME,
and boot it with `oops=panic` considered (see "Switches to flip" and "Failure modes").
Needs its own image and the owner's call (BACKLOG item 642 and refill 29).

## Run plan for the paths that never ran under CFI (desk, 2026-12-24, #364)

Why: a permissive kCFI image reports only the indirect calls that actually
execute, so the table above leaves eight phone paths with no logged pass at
all (call, suspend/resume, WoW, SoftAP/P2P, audio DSP restart, fastrpc
restart, charger plug/unplug, vibrator). This is the scripted plan any image
session can run as one "cfi-permissive pass" without asking what to do. The
run itself is a separate backlog item and needs a permissive image
(`EXTRA_FRAGMENTS="scs cfi-permissive"`). PR 920 added
`mainline/config-cfi.fragment` (`CONFIG_CFI=y`, CFI_PERMISSIVE not set) for
the later enforcing build; `build.sh` refuses `cfi` together with
`cfi-permissive`, so this pass uses `cfi-permissive` only. Every script named
below was checked with `git ls-files` on master (paths relative to
`mainline/android/`). "Unattended" means a session can run it alone on the
test unit `<test-unit>`; "needs a hand" is a physical action only the owner
can do.

Order: `hardening-check.sh phone cfi-permissive` first (baseline: 0 CFI
lines, tainted 0), then each row, and the same check after every row. The
check reads the whole ring buffer, so a report from an earlier row shows
again: note the count before each row and compare. Run every row twice, except the vibrator row (once per GO token) (the
"each path twice" rule). A row passes when its own script passes AND the
check afterwards adds no CFI line. Save the whole `dmesg` before any reboot:
pstore holds only a crash, and a permissive report is not one.

| path | script and trigger | owner |
|---|---|---|
| suspend/resume | `sleep-check.sh` (natural sleep, silent DeskClock alarm, usage in its header), then `bt-s2idle-check.sh` (forced s2idle racing Bluetooth) and `doze-check.sh` (deep Doze plus an alarm wake) | unattended |
| Wi-Fi WoW | `device/motorola/amogus_doha_mainline/rootdir/test/doha-adbwifi.sh` arms WoWLAN once wlan0 has an address (WIFI.md "adb over Wi-Fi from suspend"); trigger: a packet from the host to the phone's address while it sits in s2idle; `wifi-ap/wow-packet-decode.py` decodes the wake. Needs a Wi-Fi network the phone already joined (`wifi-ap/run-ap.sh` makes one on the host) | unattended once a network exists |
| SoftAP | `softap-check.sh run <name>` | unattended (it refuses while mobile data is up) |
| P2P | `wifi-ap/run-p2p.sh` on the host (spare Wi-Fi card, container), then the phone joins the group (WIFI.md "Wi-Fi Direct") | unattended if the host card exists |
| audio DSP restart | no dedicated script. Find the ADSP remoteproc by name (`cat /sys/class/remoteproc/remoteproc*/name`), `echo stop > .../state`, wait for `offline`, `echo start` (if `state` is not `running` after the start, reboot), then `test-boot.sh audio <name>` (runs `audio-check.sh`: card back, mixer set again). Same sequence as AUDIO.md "#194" | unattended |
| fastrpc restart | no dedicated script. The same ADSP stop/start (if `state` is not `running` after the start, reboot) with `hexagonrpcd` and the sensor HAL up (SENSORS.md item 4: the HAL logs `SSC gone`, hexagonrpcd restarts), then `dumpsys sensorservice` still lists the sensors | unattended |
| charger plug/unplug | `charge-check.sh run <name> [duration_s]` (read-only) while the cable is pulled and pushed in | **needs a hand** |
| call | `callaudio/call-audio.sh start` on the phone around a call (it dials nothing); `emergency-check.sh run` only reads the radio state, it is no call | **needs a hand** (SIM, someone calls) |
| vibrator | `vib-vts-check.sh run <name>` (VTS, each vibration 1 s or less, see HAPTICS.md; runs once per GO token, which is consumed before the push; the HAL's own timeout is the real guard, the script's exit trap only sends a best-effort `cmd vibrator_manager cancel`) | **needs the owner's GO** (vibration is felt) |
| modem restart (extra: same SSR code) | `ssr-check.sh check`, then `go` | the owner's one-shot `ssr-go-token` |

What a CFI violation looks like in `dmesg` (7.4 `kernel/cfi.c`, "What the
kernel prints" below, fixture `tests/hardening-fixtures/cfi.txt`):
`CFI failure at <caller+off/size> (target: <callee+off/size>; expected type:
0x<hash>)`, or `CFI failure at <sym> (no target information)`, with a
warning backtrace, and `/proc/sys/kernel/tainted` gains bit 9 (512, `W`).
Permissive mode never stops the phone, so a violation shows only in dmesg and
the taint value. `hardening-check.sh` counts the `CFI failure at` lines,
prints each site/target pair, and fails on any of them, on an
`Oops - CFI` line (permissive was not applied) and on any other taint bit.

Paths this plan leaves to their own scripts, still at one logged pass:
camera (`camera-video-check.sh`), Bluetooth off/on and Wi-Fi off/on plus
scan (`test-boot.sh bt|wifi <name>`). Add them to the same pass when the
table above should read two for every path.

## First-boot pass/fail table (desk, 2026-12-22)
Written from the 7.4 sources (`rebase-74-all`: kernel/cfi.c, arm64
kernel/traps.c, kernel/scs.c, include/linux/scs.h); nothing built or booted at the time of writing (see "Boot status").
Baseline column is the p1222c run (`~/doha/mainline/logs/p1222c`,
`boot_completed` at uptime 72 s). Use the same SIM, same wipe state and the
same `check.sh` as p1222c; a boot right after a wipe is slower, so compare
a like with a like.

### What the kernel prints
- CFI, permissive (`report_cfi_failure`, kernel/cfi.c): one `pr_err` line,
  `CFI failure at <func+off/size> (target: <func+off/size>; expected type:
  0x<hash>)`, or `CFI failure at <sym> (no target information)`. Then
  `__warn()`: a `WARNING:` banner with the call trace and `---[ end trace`,
  and the kernel is tainted (`W`, `/proc/sys/kernel/tainted` bit 9).
  The brk handler skips the faulting instruction, so the call goes on to the
  target and the phone keeps running. With `CFI_PERMISSIVE` unset the same
  line is followed by `Internal error: Oops - CFI` (`cfi_brk_handler`,
  arch/arm64/kernel/traps.c: `die()`): that is the enforcing failure, and
  must not show in this pass.
  `cfi_warn` is `__ro_after_init`: permissive is a build-time choice only.
- SCS (kernel/scs.c): the compiler pushes return addresses, there is no
  per-call check. Each shadow stack is one page (`SCS_ORDER 0`, its own
  `__vmalloc_node_range` area, `SCS_SIZE` = `PAGE_SIZE`; no `SHADOW_CALL_STACK_VMAP` option and no
  `DYNAMIC_SCS`, which is only for PAC patching). There is no overflow
  message: an overflow runs past the page into the gap vmalloc leaves between
  areas (no explicit guard page) or the next area, and shows as a data abort or Oops (backtrace in a function that only
  pushes/pops x18). The one explicit check is at task free: `WARN`
  `corrupted shadow stack detected when freeing task` (end magic
  overwritten) or, from kernel/sched/core.c, `corrupted shadow stack
  detected inside scheduler`. `highest shadow stack usage` lines print only with
  `DEBUG_STACK_USAGE`, which we do not set; do not expect them.
  Mismatch of x18 shows as a crash on first return, usually early in boot
  or on the first interrupt/idle entry, so the failure is loud.

### Checks (both boots)
Run after boot, with `S=<test-unit>`:
```
adb -s $S shell 'zcat /proc/config.gz' | grep -E '^CONFIG_(SHADOW_CALL_STACK|CFI|CFI_PERMISSIVE|CFI_ICALL_NORMALIZE_INTEGERS|DYNAMIC_SCS|RUST|ANDROID_BINDER_IPC_RUST)='
adb -s $S shell dmesg | grep -c 'CFI failure'
adb -s $S shell dmesg | grep -E 'CFI failure|corrupted shadow stack|Oops|BUG:|Kernel panic|WARNING:'
adb -s $S shell cat /proc/sys/kernel/tainted
```
`/proc/config.gz` exists (`IKCONFIG_PROC=y` in the combo1222 `.config`).

| Item | SCS boot (`EXTRA_FRAGMENTS=scs`) | CFI-permissive boot (`scs cfi-permissive`) |
|---|---|---|
| config.gz | `SHADOW_CALL_STACK=y`, `CFI` unset, `DYNAMIC_SCS` unset | plus `CFI=y`, `CFI_PERMISSIVE=y`, `CFI_ICALL_NORMALIZE_INTEGERS=y`; `RUST=y`, `ANDROID_BINDER_IPC_RUST=y` still |
| Reaches adb and `sys.boot_completed=1` | PASS; FAIL if hang or timer return | same |
| `check.sh run` vs p1222c (`check.sh compare p1222c <name>`) | no new FAIL | no new FAIL |
| `grep -c 'CFI failure'` | PASS 0 (the option is off) | see below |
| `corrupted shadow stack`, `Oops`, `BUG:`, `panic` | FAIL on any | FAIL on any, except a `WARNING` that comes from a CFI report |
| tainted | 0 | 512 (`W`) only if a CFI report exists, else 0; any other bit set (e.g. 128 `D`, 1 `P`) is a FAIL unless p1222c has it too |
| Build and image | builds without new compiler errors/warnings from x18 or kcfi | same; Rust binder compiles |

CFI-permissive verdict by report count after the full exercise list (step 3
of the Procedure, each path at least twice):
- 0 reports: PASS, candidate for enforcing.
- Reports only at call sites outside our patches (known upstream): PASS for
  this step, one table row per site in the ticket, and each needs an upstream
  look or a prototype fix before enforcing. Not a blocker for the permissive
  pass.
- Any report whose call site or target is in a file we add (list below):
  FAIL for enforcing; fix the prototype first. Our-code test: the
  `target:` or `at` symbol is in a function of a file listed by
  `git diff --name-only v7.4..rebase-74-all` in the kernel tree. Desk review
  expects none (see the review above), so one is a surprise.
- A report that repeats thousands of times (log flood slows the phone): FAIL
  for perf, note the site.
- Real boot/oops/hang: FAIL. The kernel in permissive mode should not oops
  because of CFI, so an oops is a different bug: check it against p1222c.

Telling ours from upstream: the pass-1 desk review found none of ours, so any
line is first assumed upstream. Confirm with
`git -C ~/android/doha-mainline-kernel log --oneline v7.4..rebase-74-all -- <file of the call site>`:
empty output = upstream file, upstream bug (look at lore / the stable tree
for `kcfi`/`CFI` fixes of that function); non-empty = our patch touches it,
read the diff for the prototype. Unique sites only: dedupe with
`sort | uniq -c` on `at ... (target: ...)`.

### Collecting each report's call site
Save the log, then resolve against the build's own `vmlinux`:
```
adb -s $S shell dmesg > cfi-dmesg.txt
grep -o 'CFI failure at [^ ]* (target: [^;]*; expected type: 0x[0-9a-f]*)' cfi-dmesg.txt | sort | uniq -c | sort -rn
```
The `%pS` text gives `function+0xoff/0xsize`. For built-in code, get the
line: `nm $KOUT/vmlinux | grep ' <function>$'` gives the address; add the
offset and run
`llvm-addr2line -f -i -e $KOUT/vmlinux 0x<addr+off>` (use the AOSP clang
`llvm-addr2line`; or `scripts/faddr2line $KOUT/vmlinux <function>+0xoff/0xsize`
from the kernel tree, which does the same). For a module, the line ends in
`[name]`: use the `.ko` from `$KOUT` with `faddr2line $KOUT/<path>/name.ko
<function>+0xoff/0xsize`. The line printed is the indirect call (the caller);
the `target:` function is the callee whose type hash differs. Compare the
callee's prototype with the function-pointer member type at the call site
(`expected type` is the hash of the member's type). The `WARNING:` trace right
after the line gives the caller chain. Keep a table per run: site, target,
count, file, ours or upstream.

### Size and speed
- Size: `ls -l $KOUT/arch/arm64/boot/Image{,.gz}` and the built `boot.img`
  (`ls -l $OUTDIR/$NAME/boot*.img`) for baseline (same fragments without
  the variant), scs, and scs+cfi. Expected: SCS about +2 %, kCFI +3-6 %
  on Image. FAIL if a boot.img grows past the slot's partition size
  (`slot-fallback.sh` checks `image <= size`); WARN if growth is above
  10 % over baseline since that means something unexpected (e.g. LTO).
  The same-day baseline build is the reference, not an older image.
- Boot time: `check.sh` records `sys.boot_completed uptime` in its first
  line (`p1222c`: 72 s). WARN if more than 10 % slower, FAIL if more than
  30 % slower (after the same wipe state; repeat a boot once to see noise).
  `getprop sys.system_server.start_uptime` is a second reading.
- CPU benchmark: fixed work on the idle phone, three runs each, take the
  median, screen on, charger state and temperature the same
  (`/sys/class/thermal`, wait if above ~40 C):
  `adb -s $S shell 'time sh -c "dd if=/dev/zero bs=1M count=256 2>/dev/null | sha256sum"'`
  (toybox `sha256sum`; if the image lacks it use `md5sum` or `gzip -c`
  in the same form). `real` is the metric: dominated by user code, so
  kernel hardening shows mostly in the `sys` figure and in the pipe/syscall
  cost; also run `... 'time sh -c "i=0; while [ \$i -lt 20000 ]; do cat /proc/version >/dev/null; i=\$((i+1)); done"'`
  (syscall/fork heavy; this is where SCS/kCFI cost shows). Acceptable:
  within 5 % of the baseline median (WARN 5-10 %, FAIL above 10 %). This is
  a smoke measure, not a benchmark.

### Revert
Nothing persistent: build again without the fragment
(`EXTRA_FRAGMENTS=` empty, the default) into a fresh `NAME`/`KOUT` (the
config stamp guard rebuilds when the fragment set changes) and flash that
boot image. A hung boot returns to LineageOS by itself: the bring-up timer
(`androidboot.doha.timeout=<s>` in the cmdline, checked by `build.sh` and
`slot-fallback.sh`) reboots the phone to slot A. So no recovery action is
needed for a hang; a crash loop of the panic kind returns the same way once
the timer or the bootloader slot fallback fires. Do not add the fragment to
`config-android.fragment` until the permissive run and enforcing run are
both clean.

## Kconfig gate check against v7.4 and patch grep (backlog 264, 2026-12-22)
Desk work on the pristine `v7.4` tag (`git show v7.4:arch/Kconfig`,
`arch/arm64/Kconfig`, `init/Kconfig`), toolchain AOSP clang r596125
(clang 22.0.2) and the rustc from `mainline/build.sh` (1.91.1). Nothing
built. Complements the olddefconfig result above, which ran on
`rebase-74-all`.

| Symbol | Kconfig condition (v7.4) | Met |
|---|---|---|
| `CFI` | arch/Kconfig:946: `ARCH_SUPPORTS_CFI` and `cc-option -fsanitize=kcfi` | y (arm64 selects `ARCH_SUPPORTS_CFI`, arm64/Kconfig:78; clang 22 has kcfi) |
| `CFI_CLANG` | arch/Kconfig:962: transitional stub, `CFI` is the real symbol | not used, n/a |
| `CFI_PERMISSIVE` | arch/Kconfig:998: `depends on CFI` | y |
| `CFI_ICALL_NORMALIZE_INTEGERS` | :968: `CFI` and `HAVE_CFI_ICALL_NORMALIZE_INTEGERS` | y (clang flag exists; clang 22 >= 19.1.3 so the GCOV/KASAN clause holds even if those were set) |
| `HAVE_CFI_ICALL_NORMALIZE_INTEGERS_RUSTC` | :990: the above, `ARM64 \|\| X86_64`, `RUSTC_LLVM_VERSION >= 190103` or no GCOV/KASAN | y (rustc 1.91.1 is on LLVM 21; no GCOV/KASAN set anyway) |
| `RUST` with CFI | init/Kconfig:2069: `depends on !CFI \|\| HAVE_CFI_ICALL_NORMALIZE_INTEGERS_RUSTC`; :2070 selects `CFI_ICALL_NORMALIZE_INTEGERS if CFI` | y, so Rust binder stays on with CFI |
| `ARCH_SUPPORTS_SHADOW_CALL_STACK` | arm64/Kconfig:75: selected `if CC_HAVE_SHADOW_CALL_STACK` | y |
| `CC_HAVE_SHADOW_CALL_STACK` | arm64/Kconfig:1749: `cc-option -fsanitize=shadow-call-stack -ffixed-x18` | y (clang 22) |
| `SHADOW_CALL_STACK` | arch/Kconfig:763: arch support, `DYNAMIC_FTRACE_WITH_ARGS \|\| _REGS \|\| !FUNCTION_GRAPH_TRACER`, `MMU` | y (`FUNCTION_GRAPH_TRACER` unset, MMU on) |
| `DYNAMIC_SCS` | arm64/Kconfig:2542, only via `UNWIND_PATCH_PAC_INTO_SCS` (needs PAC kernel config) | not set, not needed |
| `CALL_PADDING` / `FINEIBT` | x86 only: no arm64 gate; arm64 kCFI uses the type hash before the function (`ARCH_USES_CFI_TRAPS`) | n/a |
| Rust + SCS | arch/arm64/Makefile:121-122: `-ffixed-x18`, `-Zfixed-x18` | y, no Kconfig gate |

Result: all gates satisfied, none blocked by the toolchain. One more
interaction: arm64/Kconfig:193 and :228 only make `DYNAMIC_FTRACE_WITH_ARGS`
conditional on `!CFI` and add `HAVE_STATIC_CALL if CFI`; we don't use ftrace.

### Patch grep (mainline/patches/*.patch, 2026-12-22)
Added lines searched for: `x18`/`w18`, `asm`/`__asm__`, `SYM_FUNC`/`SYM_CODE`,
`__nocfi`, fn-pointer casts (`(void (*)`, `(int (*)`, `(irq_handler_t)`,
`(work_func_t)`), and any patch that touches a `.S` file.
- No `.S` file is touched and no inline asm is added, so no x18 use and no
  assembly entry point reached by an indirect C call (those would need
  `SYM_TYPED_FUNC_START`).
- No `__nocfi` need and no fn-pointer cast in added code (the only `x18`
  hits are `q6asm` device-tree text).
- Conflicts: none. This agrees with the kCFI review above, which covers
  the prototypes of callbacks.

## Compile check, scs + cfi-permissive (2026-12-22)
Compile only, no image, nothing booted. Tree `~/android/doha-mainline-kernel`
on `p1223b` (the branch of the p1223b image), fresh out dir configured with
`build.sh config` on that branch (kernel-config pitfall), then `build.sh kernel`
(Image, modules, camera modules):
`ANDROID=1 EXTRA_FRAGMENTS="scs cfi-permissive" mainline/build.sh {config,kernel}`.
- Result: builds clean. No `warning:` lines in the kernel log and no doha or
  camera module warnings (p1223b's build also reported none; its full kernel
  log was not kept, so there is no exact warning count to diff).
- `.config`: `SHADOW_CALL_STACK=y`, `CFI=y`, `CFI_PERMISSIVE=y`,
  `CFI_ICALL_NORMALIZE_INTEGERS=y`, `RUST=y`, `ANDROID_BINDER_IPC_RUST=y`. No
  symbol was dropped. `CFI_CLANG` does not exist in 7.4 (kCFI is `CONFIG_CFI`).
- Size: `Image` 49895936 vs p1223b 48417280 bytes (+1478656, +3.05%);
  `Image.gz` 18358912 vs 17938321 (+2.34%).
- Wall time 3m17s on a fresh out dir with a warm ccache (39m user), so not a
  clean build-time comparison.
Still open: boot test and the "CFI failure" collection above.

## CFI/SCS: from permissive to enforcing (2026-12-22)
Desk text, written for backlog 344 (the permissive boot). Nothing here was
run on the phone; items marked "not verified" were not checked on this tree.

### What the permissive boot must show
Image: a `p1223d-cfi` boot.img built with
`EXTRA_FRAGMENTS="scs cfi-permissive"` (out dir
`~/android/doha-mainline-kernel-out-cfi364`; its `.config` has
`SHADOW_CALL_STACK=y`, `CFI=y`, `CFI_PERMISSIVE=y`,
`CFI_ICALL_NORMALIZE_INTEGERS=y`, and no `CFI_CLANG`). Run it with
`fastboot boot` only: it runs from RAM and nothing is written.
Go to enforcing only if all of these hold:
1. `sys.boot_completed=1` and adb up, like the p1222c baseline.
2. `dmesg | grep -c 'CFI failure'` is 0 over the whole boot and over the
   checks below. One line, from any site, means not yet (a line from a file
   we patch is the worse case; see "Telling ours from upstream" above).
3. No `corrupted shadow stack` (covers `... when freeing task` and
   `... inside scheduler`), `Oops`, `BUG:`, `Kernel panic`;
   `/proc/sys/kernel/tainted` is 0 (a CFI report would show as 512).
4. The checks, each path twice (CFI reports only executed paths): the
   "Checks (both boots)" commands, `check.sh run` and `compare p1222c`,
   `hardening-check.sh`, and the Procedure step 3 list: camera, a call,
   suspend/resume several times, Bluetooth off/on, Wi-Fi incl. WoW and
   SoftAP/P2P, audio DSP restart, fastrpc (sensors), charger plug/unplug,
   vibrator, NFC.
Zero lines means "no mismatch on the paths we ran", not "none exist": rarely
used paths can still fail once enforcing. Say so in the ticket when closing
the pass.

### Result: p1223d-cfi-1 (permissive, 2026-12-22)
First permissive boot of the `scs cfi-permissive` image (fastboot boot only,
one boot, logs in `~/doha/mainline/logs/p1223d-cfi-1/`):
- `CFI failure` lines: 0 in the whole boot (`dmesg-final.txt`, up to uptime
  ~1466 s) and 0 in logcat. Oops, BUG, panic and `corrupted shadow stack`: 0;
  `tainted` 0.
- `check.sh`: all PASS except cameras. Its FAIL is "camera devices=0, expected
  1": the camera modules were built for another kernel. With this build's
  modules bind-mounted, one camera opened and closed with 0 CFI lines.
  NFC 8/8.
- `sys.boot_completed=1` at 52.0 s, against 56.2 s on p1223d (one sample
  each, so no timing conclusion).
- Coverage: the ~25 min activity run, plus check.sh and NFC. Each path of
  the Procedure step 3 list was not itemized, so the "each path twice" rule
  in "What the permissive boot must show" is not yet met.
- Verdict: clean on this run, not enough for enforcing. Next: the
  `p1223f-cfi` kernel-only image (built, see "p1223f-cfi run" below), then
  enforcing per the "from permissive to enforcing" plan above.

### p1223f-cfi run (procedure, built 2026-12-22; booted 2026-12-22, PASS, `logs/p1223f-cfi-1`, #364 c15156)
Same test as p1223d-cfi-1 above, on the p1223f kernel. Phone: the test unit
`<test-unit>` only (`S=<test-unit>`), no SIM needed, mobile data stays off.
- Image dir `~/doha/mainline/android/p1223f-cfi`: kernel branch `p1223f`
  (`57af6fe5b`) built with `ANDROID=1 EXTRA_FRAGMENTS="scs cfi-permissive"`
  (out dir `~/android/doha-mainline-kernel-out-p1223f-cfi`, vmlinux for
  faddr2line). boot.img sha256
  `a22a59a991b064b10e24a6ebded4857b9eeab94a8c52e32e0cf2e2b5eaa0bf11`
  (check with `sha256sum` before booting). Ramdisk and cmdline are
  `p1223f-enforcing-adbkey`'s (`androidboot.slot_suffix=_b`,
  `androidboot.doha.timeout=1800`, `androidboot.selinux=enforcing`); the
  super images are symlinks to `p1223f-enforcing-adbkey`. Ticket: #364
  comment 14828.
- Booted with `fastboot boot`: nothing is written except what `run` does
  (erases userdata; with `super`, writes slot B's system/vendor).

1. Boot (from LineageOS or fastboot):
   ```
   mainline/android/test-boot.sh run ~/doha/mainline/android/p1223f-cfi p1223f-cfi-1 super
   ```
   `super` flashes this build's `super_system.img`/`super_vendor.img` to slot B.
   The p1223d-cfi run left it out because slot B already held its matching
   super; if slot B still holds another build's super, use `super`. Logs go
   to `~/doha/mainline/logs/p1223f-cfi-1/`.
2. Config and dmesg checks, plus the baseline (commands under "Checks (both
   boots)" above):
   ```
   mainline/android/hardening-check.sh phone cfi-permissive
   mainline/android/test-boot.sh check p1223f-cfi-1
   mainline/android/test-boot.sh compare p1222c p1223f-cfi-1
   ```
   Expect `cameras` to FAIL here (step 3 fixes it); everything else PASS.
3. Camera modules. The product's camera modules in super carry the old
   kernel build ID, and `doha-camera` refuses a module with another build id
   (`doha-camera.sh` on the phone; `mainline/camera/camera-host.sh` lines 31-40 only check it before a host-side push), so `cameras` shows 0 devices. Bind-mount
   this build's modules as root (build id `0480306b0d2e...`), in the
   namespace `vendor.doha_camera` is started from (a mount made in an `adb
   shell` namespace may not be seen by an init service: verify with the
   `start` below and the `check.sh` result, and if the service does not see
   it, mount from init's namespace; untested: `nsenter -t 1 -m`). On an
   enforcing image the pushed files must be labelled first (CAMERA.md,
   "A test image with another kernel"), or the provider is denied:
   ```
   adb -s $S push ~/doha/mainline/android/p1223f-cfi/doha-camera-modules /data/local/tmp/doha-camera-modules
   adb -s $S root
   adb -s $S shell chcon -R u:object_r:vendor_camera_module_file:s0 /data/local/tmp/doha-camera-modules
   adb -s $S shell 'mount --bind /data/local/tmp/doha-camera-modules /vendor/lib/modules/doha-camera && start vendor.doha_camera'
   mainline/android/test-boot.sh check p1223f-cfi-1 -f
   ```
   (`-f` overwrites step 2's `check.txt`/`check.tsv` in that run dir; without
   it `check` refuses an existing run.)
   Then `cameras` must report 1 device. (The p1223d-cfi run did this the
   same way; its ticket comment 14773 does not mention a namespace problem,
   so the plain mount worked there.)
4. Activity, as in p1223d-cfi-1: about 20 minutes of cycles (Wi-Fi off/on and
   scan, camera app via the STILL_IMAGE_CAMERA intent for 8 s then
   KEYCODE_BACK, `cmd bluetooth_manager disable/enable`, idle gaps), then
   `mainline/android/nfc-check.sh run p1223f-cfi-1-nfc` (a new run name:
   without `-f` it refuses an existing log dir). The image's bring-up
   timer is 1800 s: the boot, the checks and these ~20 minutes must fit in
   it, or the timer returns the phone to LineageOS mid-run. After each cycle and at the end:
   ```
   adb -s $S shell dmesg | grep -c 'CFI failure'
   adb -s $S shell dmesg > dmesg-final.txt
   mainline/android/hardening-check.sh dmesg dmesg-final.txt ~/android/doha-mainline-kernel-out-p1223f-cfi/vmlinux
   adb -s $S shell cat /proc/sys/kernel/tainted
   ```
5. End: `adb -s $S root`, then `adb -s $S shell /vendor/bin/doha_return.sh
   p1223f-cfi-done` (or `adb -s $S shell setprop debug.doha.return 1`; check
   pstore for the `doha_return` line afterwards) (back on LineageOS
   slot A; the first 64 MiB of userdata are wiped). Check no SIM/mobile data
   state changed.

Expected:
- config.gz: `SHADOW_CALL_STACK=y`, `CFI=y`, `CFI_PERMISSIVE=y`,
  `CFI_ICALL_NORMALIZE_INTEGERS=y`, `RUST=y`, `ANDROID_BINDER_IPC_RUST=y`;
  `CFI_CLANG` absent.
- `sys.boot_completed=1` and adb up (p1223d-cfi: 52.0 s kernel uptime).
- `grep -c 'CFI failure'` is 0 at every point; `hardening-check.sh dmesg`
  ends `VERDICT: PASS (CFI failures 0, SCS corruption 0, Oops - CFI 0)`.
- 0 of `corrupted shadow stack`, `Oops`, `BUG:`, `Kernel panic`;
  `tainted` 0; SELinux enforcing with 0 AVC denials.
- `check.sh`: all PASS (cameras only after step 3), `nfc-check.sh` 8 passed.

Pass: all of the above. Fail: any CFI failure line (dedupe and read it back
with "Reading a failure line back to the source"; a site in a file we patch
is the worst case), any SCS message, Oops/BUG/panic, tainted other than 0, a
hang or timer return, or a new `check.sh` FAIL against p1222c. A pass is
"clean on the paths run", and the camera modules must be rebuilt into the
super of the enforcing image first (they are not in the current super).

Not covered by this procedure as run for p1223d-cfi (do them to meet the
"each path twice" rule before going enforcing): a call (needs a SIM, and
data stays off), suspend/resume cycles, Wi-Fi WoW and
SoftAP/P2P, audio DSP restart, fastrpc restarts (sensors), charger
plug/unplug, vibrator.

### Reading a failure line back to the source
Line format (kernel/cfi.c, `pr_err`; checked in `rebase-74-all`):
`CFI failure at <caller+off/size> (target: <callee+off/size>; expected type: 0x<hash>)`.
1. `at` is the indirect call site, `target` the function that was called.
   The hash is the kCFI type id of the function-pointer type used at the
   call site; the callee carries a different hash in the 4 bytes before its
   entry. Dedupe first, see "Collecting each report's call site".
2. Caller line: `scripts/faddr2line $KOUT/vmlinux caller+0xoff/0xsize`
   (module: the `.ko` instead of vmlinux), with
   `KOUT=~/android/doha-mainline-kernel-out-cfi364`. Use the vmlinux of the
   same build as the booted image; another build gives wrong lines.
3. Callee: compare its prototype with the function-pointer member type at
   that line. To see its hash:
   `llvm-objdump -d --disassemble-symbols=<callee> vmlinux` shows the
   preamble word before the entry (not verified on this tree).
   `scripts/faddr2line` takes `func+0xoff/0xsize`, as printed (verified).
4. Typical causes: a function-pointer cast between prototypes (return or
   argument type differs, e.g. `void *` vs a struct pointer); a callback
   with a different argument list than the ops member; assembly functions
   used as callbacks without `SYM_TYPED_FUNC_START` (no hash is emitted, so
   the check fails). `CFI_ICALL_NORMALIZE_INTEGERS=y`: per its Kconfig help
   (arch/Kconfig), integer type tags then depend only on size and
   signedness, so C and Rust integer types of equal size and signedness
   match (verified in the help text, not tested here).
5. Fix the prototype, not the cast; for assembly use
   `SYM_TYPED_FUNC_START` (include/linux/cfi_types.h; arm64 overrides it in
   arch/arm64/include/asm/linkage.h and adds `bti c`; verified). Look for an upstream fix first.

### Switches to flip
- Enforcing: `CONFIG_CFI=y` with `CONFIG_CFI_PERMISSIVE` not set. There is
  no fragment for that yet: `mainline/config-cfi-permissive.fragment` is the
  only one with `CFI`. `build.sh` maps each name in `EXTRA_FRAGMENTS` to
  `mainline/config-<name>.fragment` (a path also works), merged last, last
  wins. So enforcing needs a new `mainline/config-cfi.fragment` with
  `CONFIG_CFI=y` and `# CONFIG_CFI_PERMISSIVE is not set` (which `build.sh`
  reads as n), then `EXTRA_FRAGMENTS="scs cfi"`. Do not combine it with
  `cfi-permissive`.
- Use a fresh KOUT and NAME; the config stamp guard refuses an out dir
  configured with other fragments (or `FORCE=1`). Read the "wanted X, got
  Y" report after olddefconfig.
- Permissive is a build-time choice only (`cfi_warn` is `__ro_after_init`):
  no runtime switch.
- Move the symbols into `config-android.fragment` only after an enforcing
  boot is clean too (see Revert).

### Failure modes
- Enforcing CFI: the same `CFI failure at ...` line (or `CFI failure at
  %pS (no target information)`), then `Internal error: Oops - CFI` from
  `cfi_brk_handler`, which only calls `die()`. That panics only in
  interrupt context, in init, or with `panic_on_oops` (`PANIC_ON_OOPS`
  defaults n; mainline/ sets neither it nor `oops=`). Otherwise the
  offending task is killed and the kernel keeps running, possibly
  unstable (locks held, half-done state), so a mismatch on a rare path may
  show as a killed process or a later hang rather than a clean reboot.
  Proposal, not decided: add `oops=panic` to the CFI-enforcing test
  cmdline so any failure reboots through the watchdog/pstore path. Not
  verified on this phone.
- SCS: one page of shadow stack per task (`SCS_ORDER 0`). No overflow
  message: it shows as a data abort or Oops in a function that pushes or
  pops x18, or as `corrupted shadow stack detected when freeing task` /
  `... inside scheduler`. A
  wrong x18 crashes on the first return, usually early in boot. Rust binder
  frames are not on the shadow stack (see "Rust and SCS"). Not verified on
  this phone.

### Rollback
The image is never flashed: `fastboot boot` runs it from RAM, so the next
reboot is back on the flashed build (LineageOS, slot A). A crash-looping or
hung boot returns by the `androidboot.doha.timeout` timer (see Revert), but
for a non-panicking CFI oops (kernel still running) only if the timer path
still runs; consider `oops=panic` on the test cmdline (see Failure modes). To retry, rebuild into a fresh out dir; nothing on the phone needs
undoing.
