# FPC fingerprint HAL and `fpc_ident`: layer-2 interface description (#130)

Clean-room layer 2 for `/vendor/bin/hw/android.hardware.biometrics.fingerprint@2.1-service-fpc`
(init service `vendor.fps_hal`) and `/vendor/bin/hw/fpc_ident`, written by
the documenter for implementers of a **mainline** replacement (see
[PLAN.md](PLAN.md)). Layer 1 (generated) is
[`interfaces/android.hardware.biometrics.fingerprint@2.1-service-fpc.md`](interfaces/android.hardware.biometrics.fingerprint@2.1-service-fpc.md)
and [`interfaces/fpc_ident.md`](interfaces/fpc_ident.md). Same headings and
labels as [netmgrd.md](netmgrd.md). Whether this can work on mainline at
all, and what the kernel needs, is in
[MAINLINE-ANALYSIS.md](MAINLINE-ANALYSIS.md) ("ion and qseecom"): yes,
with work, through the legacy QSEECOM SCM interface ("Route A").

**Labels.** Every claim carries one:
- *(observed)*: seen on the test phone (`<test-unit>`, FPC sensor,
  LineageOS 24.0-20261201 test build, kernel 4.14.357) with `strace`,
  uprobes on `libQSEEComAPI.so` and libc `ioctl`, `logcat`, `dmesg`,
  `/proc`, `lshal`. Until 2026-12-05 with **no fingerprint enrolled** and
  nobody touching the sensor; claims marked *(observed 2026-12-05)* or in
  section D, "Status" and "Template storage" come from the owner session
  with a finger (see "What the observation covers").
- *(spec)*: from a public source, linked.
- *(binary, unverified)*: from the layer-1 pages (symbol tables and path
  strings) only.
- *(inferred)*: our interpretation of observed facts. Treat it as a
  hypothesis.

**What the observation covers.** The idle HAL, five restarts with
`setprop ctl.restart vendor.fps_hal` (start-up sequence, TA load, init
commands, navigation set-up), one failed start (see Lifecycle). Then, on
2026-12-05, an **owner session with a finger** (same phone, test build
with `adb root`, one fingerprint enrolled at the start): HAL restart with
the template loaded, authenticate (accept and reject), remove, enroll
(12 touches), `setActiveGroup` after enroll, cancel, remove again. Those
results are in section D and the
[owner session](#owner-session-2026-12-05) notes; claims from it are
*(observed)* too. **Still not observed:** navigation gestures, cancel
during an enroll, the TA answer to a failed capture, and `qseecomd`
during the TA start-up.

**2026-12-31, two additions.** (1) *(observed, mainline)*: the first
enrolment with our own test tool on the mainline kernel (`p130k-4`): 12
accepted touches, a template id, one match, then the first TA error status
seen. (2) *(binary)*: the parts the traces left open (template transfer,
error codes, `enumerate`, when an identify is accepted) were read from
the stock HAL and from the TA image in the `modem` partition. Where both
sides were read and agree the label is *(binary, HAL and TA)*. Our code
has not sent the transfer blocks, `0x0B/5`, `0x0B/8` or `0x0B/9` yet, so
those stay unverified until a run on the phone. The [trace recipe](#trace-recipe-for-the-owner-session)
at the end is what was run.

Public sources used throughout:
- **AOSP** `hardware/interfaces/biometrics/fingerprint/2.1`
  (`IBiometricsFingerprint.hal`, `IBiometricsFingerprintClientCallback.hal`,
  `types.hal`) and the AIDL `android.hardware.biometrics.fingerprint`
  (a replacement implements the AIDL version, see PLAN.md).
- **QSEECom client API**: `QSEEComAPI.h` as published in AOSP
  <https://android.googlesource.com/platform/hardware/qcom/keymaster/+/android-6.0.1_r26/QSEEComAPI.h>.
- **Sony Open Devices fingerprint HAL** (Apache-2.0), commit `9dfd6e62`:
  <https://github.com/sonyxperiadev/vendor-sony-oss-fingerprint>. An open
  HAL that drives FPC and Egis TAs through QSEECom, including Egis on
  SM6125 (`seine`). Its command format matches what we observe here (see
  section C), its command numbering only partly.
- **Our kernel** (`msm-4.14`, GPL): `include/uapi/linux/qseecom.h`,
  `include/soc/qcom/qseecomi.h`, `drivers/misc/qseecom.c`,
  `drivers/input/fingerprint/fpc_fps_mmi/fpc1020_tee.c`,
  `arch/arm64/boot/dts/qcom/trinket-doha-fps-overlay.dtsi`,
  `trinket-ion.dtsi`, `drivers/misc/utag/utags.c`.

## Purpose

Serves Android's fingerprint HAL for the FPC sensor variant of doha. The
sensor's SPI bus is owned by TrustZone, so all sensor access, image
capture, enrollment, matching and template encryption happen in a
Qualcomm Secure Execution Environment app (TA), `fpctzapp`. The HAL is a
relay: it loads the TA, forwards each HIDL call as one or more TA
commands in shared memory, waits for finger interrupts from the kernel
driver, reports results to the framework, stores the TA's encrypted
template blob on `/data`, and injects navigation key events through
`uinput` *(observed for load, commands, IRQ wait and uinput; inferred for
the rest)*.

`fpc_ident` is a small tool that loads the same TA once to tell FPC from
Egis and writes the answer to `vendor.hw.fps.ident` *(binary,
unverified)*. **It is not run on this build** *(observed: no init service
starts it, the property is unset)*: the variant is picked by
`/vendor/bin/init.oem.fingerprint2.sh` from `/proc/hw/fps_id/ascii`
(value `fpc` here), which the downstream `utags` driver fills from the
`hw` partition *(observed; spec: `utags.c`)*.

## Lifecycle

**Start.** `vendor.fps_hal` is `disabled`, class `late_start`, user
`system`, groups `system input uhid` *(observed, `.rc`)*. It is started
by the root one-shot `vendor.hal-fps-sh` (`init.oem.fingerprint2.sh`,
from `init.mmi.rc` on `post-fs-data`), which for `fps_id` = `fpc`:
`rmmod`s all fingerprint modules, stops all fingerprint HAL services,
loads `fpc1020_mmi.ko` (and tries `fpc_mtk_tee.ko`, absent), `chown
system:system /sys/class/fingerprint/fpc1020/irq`, then `start
vendor.fps_hal` *(observed)*. `init.mmi.rc` also creates
`/data/vendor/fpc` (0700 system) and `/data/vendor/.fps` (0770
system:5015) *(observed)*.

**Start-up timeline** (restart, times from `exec`) *(observed)*:

| t (ms) | step |
|---|---|
| 0-160 | linking; opens `/dev/hwbinder` |
| 157 | finds the sensor: opens `/sys/class/fingerprint`, reads `fpc1020/modalias` (`fpc1020`), opens the `fpc1020/` directory |
| 158 | opens `/dev/qseecom`; `GET_QSEOS_VERSION`; `APP_LOADED_QUERY` for `fpctzapp` (not loaded) |
| 159-163 | opens `fpctzapp.mdt` and `.b00`-`.b07` in `/vendor/firmware_mnt/image` |
| 163-172 | allocates one 2,224,128-byte buffer from ion (heap `qsecom`), copies the image in, `DMA_BUF_IOCTL_SYNC` |
| 176-237 | `LOAD_APP` (61 ms); TZ assigns an app ID (5, 6, 7 on successive restarts) |
| 238 | allocates the 4 KiB shared buffer, `SET_MEM_PARAM`; allocates the 8 KiB command buffer |
| 239-563 | TA commands `0x0C/1`, `0x0A/0` (302 ms), `0x0A/5`, `0x0B/0` (section C) |
| 564-633 | creates the `uinput-fpc` device |
| 635-641 | keymaster round trip: second `/dev/qseecom` handle on `keymaster64` (already loaded, `EEXIST`), one command, handle closed |
| 642-654 | TA command `0x03/5` with the key from keymaster |
| 660-706 | navigation thread (runs in parallel with the next rows): TA commands `0x08/1`, `0x08/5`, `0x08/3`, then waits on the IRQ |
| 677 | sets `vendor.hw.fingerprint.status` = `ok`; registers `IBiometricsFingerprint/default` |
| 680 | tries to register the extension services; all are refused (not in the VINTF manifest) |

**Readiness.** `lshal` lists `android.hardware.biometrics.fingerprint@2.1::IBiometricsFingerprint/default`
about 0.7 s after start; `vendor.hw.fingerprint.status` = `ok` just before
*(observed)*. No other signal.

**Steady state (idle).** Three threads: main (binder), one binder thread,
and the navigation thread blocked in `ppoll` on the `irq` sysfs file
(`POLLPRI|POLLERR`) and the read end of a pipe (used to wake it for
cancel) *(observed)*. Open fds: `/dev/hwbinder`, `/dev/qseecom`,
`/dev/ion` (2), two dma-bufs (4 KiB shared buffer, 8 KiB command buffer,
both exported by the `qsecom` heap), `/sys/devices/virtual/fingerprint/fpc1020`
(3 directory fds), its `irq`, `/dev/uinput`, two pipes,
`/sys/kernel/tracing/trace_marker`, the logd socket *(observed)*.
Credentials: uid/gid 1000, groups 1004 (input) and 3011 (uhid), no
capabilities, SELinux `hal_fingerprint_default` *(observed)*.

**Shutdown.** `ctl.restart` kills the process; the HAL does no cleanup.
The kernel unloads the TA when the last `/dev/qseecom` fd closes
(`dmesg`: app unloaded, then the new instance loads it again with a new
app ID) *(observed)*. The framework noticed the first restart only
("Fingerprint HAL died", scheduler reset) and reconnects lazily on its
next operation; later restarts went unnoticed until then *(observed)*.

**Failure mode.** On the fourth restart in about six minutes, the TA
answered `0x0B/0` (bio init) with `0xe8928345` (`FPC_ERROR_MEMORY`). The
HAL then shut the app down and **stayed alive without registering any
HIDL service** (one thread, waiting in binder), so the framework had no
fingerprint until the next restart, which worked *(observed)*. That run
had extra uprobes active on libc `ioctl`; the cause is unknown *(OPEN)*.
A replacement should exit on a failed init so that init restarts it, and
retry the TA load.

## Interfaces it provides

1. **`android.hardware.biometrics.fingerprint@2.1::IBiometricsFingerprint/default`**
   over hwbinder, the only one registered and the only one in
   `/vendor/etc/vintf/manifest.xml` *(observed)*. Public interface
   *(spec: AOSP)*. A mainline replacement implements the AIDL
   `IFingerprint` instead (PLAN.md).
2. **Extensions, not registered on this build.** The HAL tries
   `com.fingerprints.extension@1.0::IFingerprintNavigation/default` and
   `com.motorola.hardware.biometric.fingerprint@1.0::IMotoFingerPrintSensorTest/default`;
   hwservicemanager refuses both because the manifest doesn't declare
   them *(observed, logcat)*. The library also names
   `IFingerprintEngineering`, `IFingerprintSenseTouch`,
   `IFingerprintSensorTest`, `IFingerprintCalibration`,
   `IFingerprintRecalibration`, `IFingerprintAuthenticator` *(binary,
   unverified)*. `vendor.qti.hardware.fingerprint@1.0` does not appear in
   this HAL or in the manifest *(observed)*. Nothing on the system side
   can use the extensions today, so a replacement can leave them out.
3. **`uinput-fpc` input device** (navigation gestures), created at
   start *(observed)*:
   - `struct uinput_user_dev`: name `uinput-fpc`, bustype 6
     (`BUS_VIRTUAL`), vendor 0x1f, product 0, version 0, `absmax[ABS_Z]`
     = 255.
   - `EV_KEY` with codes 0x26a-0x26e (618-622), `EV_ABS` with `ABS_Z`.
   - `/vendor/usr/keylayout/uinput-fpc.kl` maps 618 to
     `SYSTEM_NAVIGATION_DOWN` and 619 to `SYSTEM_NAVIGATION_UP`;
     `uinput-fpc.idc` sets `keyboard.builtIn = 1`,
     `keyboard.orientationAware = 1`.
   - Which gesture emits which code, and what `ABS_Z` carries: **OPEN**.
4. **Property `vendor.hw.fingerprint.status`** = `ok` after a good start
   *(observed)*.

## Interfaces it uses

| Interface | What for | Mainline |
|---|---|---|
| `/sys/class/fingerprint/fpc1020/` (`modalias`, `irq`) | find the sensor; wait for finger IRQs | needs a new driver (section B) |
| `/dev/qseecom` | load and talk to `fpctzapp` and `keymaster64` | Route A char device (MAINLINE-ANALYSIS.md) |
| `/dev/ion` (`ION_IOC_ALLOC`, heap `qsecom`) + `DMA_BUF_IOCTL_SYNC` | physically contiguous buffers shared with TZ | dma-heap on the `qseecom_mem` region |
| `/dev/uinput` | navigation keys | standard |
| hwbinder, hwservicemanager | HIDL service | AIDL service on binder |
| property service | `vendor.hw.fingerprint.status` | standard |
| `/sys/kernel/tracing/trace_marker` | trace markers | standard |

Named in the binary, not seen used: `/data/fpc/calibration_sense_touch.dat`,
`/data/fpc/diag_logs`, `/data/fpc/test.db`, `/data/fpc_tpl/`,
`/proc/%d/stat`, `/sys/devices/system/cpu/cpu%d/cpufreq/scaling_cur_freq`
*(binary, unverified)*.

## Messages and sequences

### A. `/dev/qseecom` ioctls

Magic `0x97`, structures in `include/uapi/linux/qseecom.h` *(spec)*. Seen
in use, with the sizes `strace` decoded *(observed)*:

| nr | name | size | when |
|---|---|---|---|
| 10 | `GET_QSEOS_VERSION_REQ` | 4 | first call on each new fd |
| 15 | `APP_LOADED_QUERY_REQ` | 0x48 | before loading; `EEXIST` = already loaded (keymaster) |
| 7 | `LOAD_APP_REQ` | 0x54 | `fpctzapp` not loaded yet |
| 8 | `SET_MEM_PARAM_REQ` | 0x18 | registers the 4 KiB shared buffer for this handle |
| 4 | `SEND_MODFD_CMD_REQ` | 0x40 | every `fpctzapp` command |
| 3 | `SEND_CMD_REQ` | 0x20 | the keymaster command |
| 9 | `UNLOAD_APP_REQ` | 0 | closing the keymaster handle |

The HAL reaches these through `libQSEEComAPI.so`
(`QSEECom_start_app`, `QSEECom_send_cmd`, `QSEECom_send_modified_cmd`,
`QSEECom_shutdown_app`; public prototypes in `QSEEComAPI.h`) *(spec;
observed with uprobes)*.

**App load.** `QSEECom_start_app(handle, "/vendor/firmware_mnt/image",
"fpctzapp", 0x80)` *(observed)*. The library reads `fpctzapp.mdt`
(7,260 bytes, a 32-bit ELF header and program headers) and the eight
segment files `fpctzapp.b00`-`.b07` *(observed)*, places them one after
the other in a single `qsecom` ion buffer and passes it with
`qseecom_load_img_req` (`mdt_len`, `img_len`, the buffer fd, `img_name`
"fpctzapp", `app_arch` = 1, i.e. 32-bit) *(observed: sizes, fds, log
"app_arch = 1, total_files = 9"; inferred: field values beyond the name)*.
The kernel then issues the TZ app-start call (downstream
`TZ_OS_APP_START_ID`) *(spec: `qseecom.c`)*. `LOAD_APP_REQ` carried
`mdt_len` = 0x1c5c (the `.mdt`, 7,260 bytes) and `img_len` = 0x21e06d,
which is exactly the `.mdt` plus all eight `.bNN` files; the ion buffer
holding them is that size rounded up to 4 KiB (0x21f000) *(observed
2026-12-05)*.

**Shared buffer.** The library allocates one 4 KiB ion buffer and
registers it with `SET_MEM_PARAM_REQ` with `sb_len` = **0x100** for
`fpctzapp` (`QSEECom_start_app` was given 0x80) and 0x480 for
`keymaster64` (given 0x400): requested size + 0x80 *(observed
2026-12-05; the "+ 0x80" rule is inferred from two cases)*.

**Ion allocations** (`ION_IOC_ALLOC`, `struct ion_allocation_data` of
our 4.14 kernel: `len`, `heap_id_mask`, `flags`) *(observed 2026-12-05)*:

| buffer | len | heap_id_mask | flags |
|---|---|---|---|
| TA image (`fpctzapp.mdt` + `.bNN`) | 0x21f000 | 0x80000 (bit 19) | 0x1 (`ION_FLAG_CACHED`) |
| shared buffer, 8 KiB command buffer, 4 KiB buffers, template buffer | 0x1000 / 0x2000 / 0x1000 / 0x20000 | 0x8000000 (bit 27, the `qsecom` heap) | 0 (uncached) |

Heap ids 19 and 27 are `ION_QSECOM_TA_HEAP_ID` and `ION_QSECOM_HEAP_ID`
in our kernel's `drivers/staging/android/uapi/msm_ion.h` *(spec)*. The image buffer is cached and synced with
`DMA_BUF_IOCTL_SYNC` before `LOAD_APP`; all buffers TZ reads or writes
while a command runs are uncached.

**Command transport (`SEND_MODFD_CMD`).** Every `fpctzapp` command is a
`QSEECom_send_modified_cmd` call with *(observed)*:
- send buffer: the first 64 bytes of the 4 KiB shared buffer;
  response buffer: the next 64 bytes (shared buffer + 0x40), length 0x40;
- one `ion_fd_info` entry: the fd of the **command buffer** and
  `cmd_buf_offset` = 4.

The 64-byte send buffer holds only two meaningful words: word 0 = length
of the command buffer (0x2000 for the 8 KiB buffer, 0x1000 for 4 KiB
buffers), word 1 = 0, overwritten by the kernel with the command buffer's
physical address (that's what `cmd_buf_offset` = 4 asks for) *(observed;
spec: Sony HAL `fpc_send_mod_cmd_t`)*. The actual TA command is at the
start of the command buffer (section C). The TA writes its results
into the command buffer (words 2 and up) and a result code into word 0
of the 64-byte response (section C, "Status") *(observed 2026-12-05)*.

Command buffers *(observed)*: one long-lived 8 KiB buffer for most
commands; short-lived 4 KiB buffers allocated, used for one command and
freed (build info, key hand-over, the auth token going into the TA
before enroll and coming out after a match); and a template buffer of
the template database's size rounded up to 4 KiB (0x1000 empty, 0x20000
with one finger) for loading and storing the database (section D).

**Keymaster round trip** *(observed)*: `QSEECom_start_app(...,
"keymaster64", 0x400)` (already loaded by the keymaster HAL, so the
kernel only looks it up), then `QSEECom_send_cmd` with a 64-byte request
whose word 0 = 0x205 and word 1 = 2, response length 0x3c0 (in the same
shared buffer at +0x40), then `QSEECom_shutdown_app`. This matches the
Sony HAL's request for the auth-token key, which it hands to the FPC TA
*(spec)*. The response carries key material and was deliberately not
recorded.

### B. Sensor driver (`fpc1020`) and IRQ

From `fpc1020_tee.c` and the DT overlay *(spec)*, checked on the phone
*(observed)*:
- Platform device `soc:fpc_fpc1020`, compatible `fpc,fpc1020`, DT
  properties `irq` = GPIO 92, `rst` = GPIO 93. Pinctrl "default" drives
  GPIO 128 (1.8 V LDO enable) and GPIO 127 (3.3 V LDO enable) high with
  pull-up, GPIO 92 as input, GPIO 93 low; "suspend" keeps the LDOs on and
  reset high. No SPI node: Linux never talks to the sensor.
- Probe: reset pulled high after 5 ms, IRQ on GPIO 92, rising edge,
  threaded, oneshot, wake-up enabled (`enable_irq_wake`); the device is a
  wakeup source (dmesg shows `soc:fpc_fpc1020` among pending wakeup
  sources at start).
- Class device `/sys/class/fingerprint/fpc1020` (virtual), attributes:
  - `irq` (0440, chowned to system by the init script): current level of
    GPIO 92 as `0`/`1`. On each interrupt the driver calls
    `sysfs_notify` on it, so `poll()` with `POLLPRI` wakes up.
  - `irq_cnt` (0400 root): number of interrupts since boot (60 when checked, nobody touching the sensor).
  - `hw_reset` (0200 root): writing anything does high 100 µs, low 5 ms,
    high 5 ms on GPIO 93.
  - `dev_enable` (0220 root): forwards `1`/`0` to Motorola's FPS notifier
    chain (`FPS_notify(0xbeef, state)`), which the touch driver listens to.
  - `vendor` (`fpc`), `modalias` (`fpc1020`).
- `/proc/interrupts`: `msmgpio 92 Edge soc:fpc_fpc1020`.

What the HAL does with it *(observed)*: reads `modalias` to find the
sensor (three times during start), opens `irq` non-blocking, reads one
byte (`0`), then `ppoll`s it for `POLLPRI|POLLERR` together with its
cancel pipe. It never writes `hw_reset` or `dev_enable` (both are
root-only, the HAL runs as system). Reset and power sequencing of the
sensor are therefore done only by the kernel at probe, and everything
else by the TA *(inferred)*.

A mainline driver needs the same user-visible contract for option (a)
(shim, closed HAL): class `fingerprint`, device `fpc1020`, `modalias`
and a pollable `irq`. For an open HAL a simpler interface would do (an
input or uevent per IRQ), as long as it is a wakeup source.

### C. HAL ↔ `fpctzapp` command protocol

Each command buffer starts with 32-bit little-endian words: word 0 =
**group**, word 1 = **command**, then command-specific fields *(observed)*.
Sony's HAL uses the same layout and names groups and commands; its names
are given where the numbers match *(spec)*. Names in quotes come from the
HAL's log line printed next to the command *(observed)*.

Start-up sequence, every successful restart *(observed)*:

| # | buffer | words sent | answer | meaning |
|---|---|---|---|---|
| 1 | 4 KiB, new | `0x0C, 1, 0, 0, 0, 0x400` | `0x0C, 1, 6, 0, 5, 0x288` | "get build info". Word 5 is the space offered for the build-info text; the answer fills word 2 = supported features (6), word 3 = log-to-file buffer size (0), word 4 = max templates (5), word 5 = text length (0x288), matching the values the HAL logs. The text follows in the buffer (component versions; not recorded here) |
| 2 | 8 KiB | `0x0A, 0` | unchanged | sensor group; 302 ms, the slowest command (sensor wake/initialisation) |
| 3 | 8 KiB | `0x0A, 5` | unchanged | sensor group, 11 ms |
| 4 | 8 KiB | `0x0B, 0` | unchanged | "bio init" (the failed start returned `FPC_ERROR_MEMORY` here) |
| 5 | keymaster | see A | | auth-token key from `keymaster64` |
| 6 | 4 KiB, new | `0x03, 5, 0x98, <key>` | not recorded | group 3 / command 5 = `FPC_GROUP_FPCDATA` / `FPC_SET_KEY_DATA` in Sony's HAL: hands the key blob from keymaster to the TA. Word 2 is the blob length (152 bytes) |
| 7 | 8 KiB | `0x08, 1` | unchanged | navigation group (Sony `FPC_GROUP_NAVIGATION`); 1 = `FPC_NAVIGATION_ENTER` in Sony's HAL |
| 8 | 8 KiB | `0x08, 5` | words 2-7 = `25, 35, 250, 10, 30, 2` | navigation, 5: the TA returns six navigation parameters *(observed 2026-12-05)* |
| 9 | 8 KiB | `0x08, 3, 25, 35, 250, 10, 30, 2` | words 2-5 = `0, 0xffffffff, 0, 1` | navigation, 3 with the six parameters from 8; also sent again from the navigation loop. Meaning of the parameters and answer **OPEN** |

After 9 the navigation thread waits for the IRQ (log: "nav_loop … wait
IRQ high"). Commands 7-9 run on the navigation thread, the others on the
main thread *(observed)*. On failure the HAL sent `0x0A, 5` once more
and shut the app down *(observed)*, so `0x0A/5` is probably the sensor's
sleep/power-down command *(inferred)*.

**Status.** The TA returns a result code in **word 0 of the 64-byte
response** (shared buffer + 0x40); the other 15 response words stayed
zero in every `fpctzapp` command of the 2026-12-05 session *(observed)*.
Values seen *(observed)*:
- 0 for almost every command, including the last enroll step (enroll
  complete), identify with and without a match, remove and the database
  commands.
- 1 from `0x0A/1` in 21 of 22 calls, fast (13-18 ms) or slow (~70 ms);
  0 once (a fast call): 1 = the finger is off the sensor, 0 = still on it
  (section D, "Capture loop").
- 6 from `0x0B/2` (enroll step) when the sample was accepted and more
  are needed; 7 once, for the sample the HAL reported as
  `onAcquired(PARTIAL)` without counting it *(observed)*.

Response word 0 is a **signed status**: 0 = done, positive =
command-specific progress, negative = error.

**Error format** *(binary; one value observed)*. A negative status is
either a plain small number (-1 to -29) or a packed value. It is packed
when bits 26-30 are neither all 0 nor all 1; the error code is then
**minus the value of bits 20-25**. The other bits say where in the TA it
was raised and are of no use to a caller. The codes that matter here, by
the HAL's names (the numbers differ from Sony's list):

| code | name | seen or expected |
|---|---|---|
| -1 | NOT_FOUND | identify, or remove of an id, that isn't in the database; also **identify while the database is empty** *(binary)* |
| -6 | IO | also what the HAL uses when the transport itself fails |
| -7 | CANCELLED | the HAL's cancel |
| -9 | MEMORY | the failed start in Lifecycle |
| -10 | PARAMETER | a wrong word, length or null id |
| -13 | SENSOR | |
| -17 | **STATE** | the command doesn't fit the TA's present state |
| -18 | PN | from a database load: the database was made with another sensor type *(inferred from what is compared)*. The HAL then deletes the file and starts empty |
| -20 | TEMPLATE_CORRUPTED | |

Positive statuses: 1 = wait or try again (what it means per command is
in section D), 4 = image quality too low, 6 = enrol step accepted, 7 =
enrol step with too little coverage, 8-10 = enrol step rejected as too
similar, low quality, or finger not moved enough *(binary; 6 and 7
observed)*.

**`0xf11fc064` (-249577372)**, the answer to our second `0x0B/4` on
2026-12-31, is packed: code **-17, STATE**. It is not about the image or
the finger. The cause is in section D, "One identify, one update". Command *results* (ids, counts, sizes) come
back in the command buffer from word 2 on (section D). Words 0 and 1
(group and command) are never changed by the TA *(observed)*.

**Numbering differs from Sony's TA**: Sony's `0x0B` is the template group
with 0 = begin-enroll; here `0x0B/0` is bio init at start-up. Sony's TA
also reads and writes the database file itself, from a path; this one
only hands an encrypted blob to the HAL. Don't take numbers or layouts
from Sony's tables.

**Every buffer starts with group and command**, the template buffer too
*(binary, HAL and TA)*. An earlier version of section D called the
template buffer "the file's bytes"; that was wrong. The whole template
group and database group:

| command | words in | words out | meaning |
|---|---|---|---|
| `0x04/0x06` | | 2 = size | size of the database as it would be stored |
| `0x04/0x0E` | 3 = direction, 4 = size | | open a transfer |
| `0x04/0x0F` | | | close it; the TA wipes its transfer buffer. Never fails |
| `0x04/0x10` | 2 = block length | data from byte 12 | one block **out of** the TA |
| `0x04/0x11` | 2 = block length, data from byte 12 | | one block **into** the TA |
| `0x0B/0x04` | | 2-7 | identify |
| `0x0B/0x05` | | 2 = changed | close the identify, update the template |
| `0x0B/0x07` | | | start with an empty database; stock sends it when there is no file |
| `0x0B/0x08` | 2 = room, in ids | 2 = count, ids from word 3 | list the template ids |
| `0x0B/0x09` | 2 = id | | remove one; id 0 is refused |
| `0x0B/0x0A` | 2 = group id | | set the group |
| `0x0B/0x0B` | | 4-5 | 64-bit database id |

### D. HIDL calls → TA commands

From the owner session on 2026-12-05 (uprobes on the HAL's
`QSEECom_*` calls and libc `ioctl`, `strace`, `logcat`) *(observed
unless marked)*. "8 KiB" means the long-lived command buffer; "4 KiB
buffer" and "template buffer" are separate `SEND_MODFD` calls whose
`ion_fd_info` points at that buffer instead (section A). Their contents
(auth tokens, the encrypted template database) are not decoded or
copied into this document.
Words are 32-bit little-endian, word 0 = group, word 1 = command;
"answer" = what the TA wrote into words 2 and up. The HAL does **not**
clear the 8 KiB buffer between commands, so words a command doesn't use
keep values from earlier commands; only the words named below are
meaningful.

**Threads.** HIDL calls arrive on the main thread, which hands
authenticate, enroll, remove and enumerate to a worker thread; the
navigation thread runs the `0x08` commands. All three send TA commands
on the same handle.

**Navigation pause and resume.** Before a worker task the HAL pauses
navigation with `0x08/2` (log `fpc_navigation_pause`); afterwards it
resumes with `0x08/1`, `0x08/5`, then `0x08/3` once the navigation loop
waits again.

**Capture loop** (authenticate and enroll, one pass per touch):

| command | answer / timing | meaning |
|---|---|---|
| `0x0A/2` | ~13 ms | arm the finger-lost wait; the HAL then waits for the `irq` line *(binary; observed: 8-250 ms until the next command)* |
| `0x0A/1` | ~70 ms on the first pass, ~14 ms later; response word 0 = 1 in 21 of 22 calls | is the finger off? 1 = yes, go on; 0 = no: the HAL repeats `0x0A/2` and `0x0A/1` until it is *(binary; observed once)* |
| `0x0A/3` | ~12 ms | arm the finger-down wait; the HAL then `ppoll`s the `irq` file *(inferred)* |
| (IRQ) | | HAL logs "finger down" |
| `0x0A/4` | ~62 ms | capture the image. Status 0 = good; 1 = take another without lifting; any other positive = unusable (3: the finger left too fast), the HAL skips the identify and waits for the next touch *(binary)* |
| `0x0A/5` | ~11 ms | end of capture; also sent once at start-up after `0x0A/0`, and when a cancel ends an armed capture |

A failed capture (the HAL logs `capture_status: 3` and loops back
without `fpc_tee_identify`, seen twice in step 1) was not caught by the
uprobes (the worker thread was outside the filter then). The logged value
is the status of `0x0A/4` *(binary)*.

Our tool went on after a 0 from `0x0A/1` and still enrolled 12 of 12
touches *(observed, mainline)*, so the repeat isn't needed for the TA; it
only makes sure that each touch is a new one.

**`setActiveGroup(gid, path)`** (at start and right after each enroll):
the main thread reads `/data/vendor_de/0/fpdata/user.db` and loads it:
1. a database **load** (below), or `0x0B/7` if there is no file or it is
   empty *(binary)*;
2. `0x0B/0xA`, then `0x0B/0xB` with answer words 4-5 = a 64-bit value.
   It changed after the enroll, and the HAL calls `getAuthenticatorId`
   right after, so it is most likely the authenticator id *(inferred)*.

`getAuthenticatorId` itself sends no TA command.

**Template transfer**, the same three steps both ways *(order and sizes
observed; words of the block binary, HAL and TA)*:

1. `0x04/0xE` on the 8 KiB buffer: word 3 = direction (1 = load, into the
   TA; 0 = store, out of it), word 4 = size of the database.
   For a load the size is the file's. For a store it is the answer of
   `0x04/6`, asked just before; the TA works out the size itself and
   encrypts the database here (8-13 ms).
2. The blocks, in a buffer of their own, a separate `SEND_MODFD` each:

   | word | load | store |
   |---|---|---|
   | 0 | `0x04` | `0x04` |
   | 1 | `0x11` | `0x10` |
   | 2 | bytes in this block | bytes wanted in this block |
   | from byte 12 | the bytes of the file | the TA puts the bytes here |

   One block takes at most `0xFFF90` bytes, so databases up to five
   fingers fit in one and stock was only seen to send one. The buffer is
   the block plus `0x70` bytes, rounded up to 4 KiB, and the request's
   length word has the **rounded** size (`0x20000` for 129,958 bytes,
   `0x1000` for 97) *(observed)*. The TA refuses a buffer under `0x70`
   bytes, and a word 2 of 0 or one that doesn't fit the buffer.

   **The status is the number of bytes still to come**: 0 after the last
   block, negative for an error. The HAL gives up if it isn't the number
   it expects itself.
3. `0x04/0xF`, always, also after a failed block.

The file is exactly the data bytes, without the 12-byte header.

What happens when something is wrong *(binary)*: a block in the wrong
direction, without an open transfer or with a bad length gets an error and
changes nothing. The TA touches its own database only after the last
block of a load has arrived **and** decrypted correctly; so a damaged file
leaves the database as it was. A failed open closes itself. Opens are
limited to 1.5 MiB.

After every enroll stock stores and then loads the same file back in the
same session (`setActiveGroup` again) *(observed)*. A load straight after a
store is therefore normal use, and a check of the stored file that needs
no finger: `0x0B/8` has to list the same ids before and after, and `0x0B/0xB`
gave the same value both times *(observed)*.

**`authenticate(operationId, gid)`**: pause navigation; `0x03/1` (log
`fpc_tee_set_auth_challenge`, operation id 0 from the keyguard); capture
loop; then:
- `0x0B/4` identify. Answer words 2-7: template id (0 = no match),
  coverage %, quality, an unknown value (0x777, 0xfff, 0xf72, 0xff6),
  1 on a match / 0 on a reject, another unknown value. Coverage and
  quality equal what the HAL logs ("coverage: 100, quality: 37").
- On a match only: one `SEND_MODFD` with a fresh 4 KiB buffer: `0x03/4`
  with word 2 = 69, the token from byte 12 *(binary)*. The auth token goes
  out to the HAL, then `onAuthenticated(fid, gid)` with the HAT.
- `0x0B/5` (log `fpc_tee_update_template`), sent after rejects too.
  After a match word 2 becomes 1 and a **database store** follows;
  after a reject it stays 0 and nothing is written.
- Database store: `0x04/6` (answer word 2 = database size), then the
  transfer above with direction 0. The HAL writes the data bytes to
  `user.db.bak` (`O_TRUNC`, `fsync`) and renames it over `user.db`. If
  that fails it keeps the old file and goes on *(binary)*.
- Reject: `onAuthenticated(0, gid)` and the capture loop starts again.
  Three rejects in a row produced no lockout; lockout after five is the
  framework's counter.

**One identify, one update.** After `0x0B/4` with **status 0**, match or
not, the TA keeps the attempt open until `0x0B/5`. A new `0x0B/4` before
that fails with -17 STATE, without looking at the image; so does a
`0x0B/1` *(binary, TA; the first observed on mainline 2026-12-31: identify
9.8 ms with a match, no `0x0B/5`, next identify 2.8 ms with -17)*. After an
`0x0B/4` with an error or with status 4 the TA closes the attempt itself
and stock sends no `0x0B/5` *(binary)*. `0x0B/5` doesn't depend on
`0x03/4`: a program that doesn't need the auth token can leave that one
out *(binary, TA; stock always sends both)*.

What stock sends between two touches *(observed)*:

| from | to the next touch |
|---|---|
| match | `0x03/4`, `0x0B/5` (word 2 = 1), database store; this `authenticate` is over. The next one starts with `0x03/1`, then the capture loop. In between only navigation (`0x08/*`), which the sensor commands don't need *(observed, mainline: enrol and match work without)* |
| no match | `0x0B/5` (word 2 = 0), capture loop. **No** new `0x03/1` |
| unusable image | capture loop, nothing else *(binary)* |

There is no set group, no database load and no `0x0B/0xB` between two
attempts. So for match then match, match then another finger, and no
match then match, a replacement has to do the same thing: `0x0B/5` after
each identify with status 0, a store if word 2 is 1, and `0x03/1` once
at the start and again after a match.

**With an empty database** `0x0B/4` doesn't answer "no match" but fails
with -1 NOT_FOUND *(binary, TA)*. Stock never gets there, as the framework
doesn't authenticate without an enrolled finger.

**`preEnroll()`**: `0x03/2`; answer words 2-3 = the 64-bit challenge
(low word first), equal to the value the HAL logs.

**`enroll(hat, gid, timeout)`**: pause navigation; one `SEND_MODFD` with
a 4 KiB buffer (the HAT goes into the TA with `0x03/3`, word 2 = 69, the
bytes from byte 12 *(observed, mainline)*); `0x0B/1` begin enroll; then for each touch the capture loop and
`0x0B/2`, whose answer word 2 = samples remaining and response word 0 =
6 (accepted, more needed), 7 (rejected as partial: `onAcquired(PARTIAL)`,
remaining unchanged) or 0 (complete). The test enroll needed **12
accepted touches** (word 2: 11 → 0) plus one partial. Then `0x0B/3`
(answer word 2 = the new 32-bit template id, the `fid` the HAL reports;
log `fpc_tee_get_template_db_id`), a database store, `0x0B/0xB` on
the worker (answer words 4-5 = the new authenticator id, before
`onEnrollResult(fid, gid, 0)`), then navigation resumes. The framework
follows with `setActiveGroup` (database load, `0x0B/0xA`, `0x0B/0xB`
again with the same value). `postEnroll`
sent no distinct command.

**`remove(gid, fid)`**: the running authenticate is cancelled first;
`0x0B/9` with word 2 = `fid`; a database store (97 bytes once the last
finger is gone, the size of an empty database); `onRemoved(fid, gid, 0)`.

**`cancel()`**: no TA command from the main thread. The HAL sets its
cancel flag and wakes the worker through the pipe the worker `ppoll`s
next to the `irq` file; the worker ends the armed capture with
`0x0A/5`, reports `onError(CANCELED)` (5), then navigation resumes *(observed: pipe reads/writes and no `/dev/qseecom`
ioctl on the main thread at that point; inferred: the flag)*. Cancel
during an enroll was **not** observed: backing out of "Add fingerprint"
before the touch screen sends only `preEnroll`.

**`enumerate()`**: runs on the worker and is one `SEND_MODFD` on the 8 KiB
buffer: `0x0B/8`, word 2 = how many ids there is room for (at most the
build info's max templates, 5). The answer has the count in word 2 and the
32-bit ids from word 3; more ids than room is an error *(binary, HAL and
TA)*.

**Navigation gestures** (and `uinput-fpc` events): not traced, **OPEN**.

## Files and partitions it reads or writes, and when

- **Reads at start:** `/vendor/firmware_mnt/image/fpctzapp.{mdt,b00..b07}`
  (`firmware` partition, mounted read-only; 9 files, 2.2 MB) *(observed)*.
  Egis's `egtzappf.*` sits next to it.
- **No file under `/data` or `/mnt/vendor/persist` was touched during
  start or idle with no finger enrolled** *(observed)*. With a finger,
  see "Template storage" below.
- **Directories that exist and are empty** (no fingerprint enrolled):
  `/data/vendor_de/0/fpdata` (0700 system, `fingerprint_vendor_data_file`),
  `/data/vendor/fpc` (0700 system), `/data/vendor/.fps`
  (0770 system:5015), `/data/vendor/tzstorage` (0770 system,
  `vendor_data_tzstorage_file`), `/mnt/vendor/persist/fps`
  (`vendor_persist_fingerprint_file`) *(observed)*.
- **Template storage** *(observed 2026-12-05)*: one file,
  `/data/vendor_de/0/fpdata/user.db` (0600 system), the TA's template
  database as an opaque blob. The HAL reads it in `setActiveGroup` (at
  start and after each enroll) and writes it after every successful
  enroll, every remove and every accepted authenticate (the TA updates
  the template on a match). Each write goes to `user.db.bak`
  (`O_WRONLY|O_CREAT|O_TRUNC`, one `write`, `fsync`), then `rename` over
  `user.db`. The HAL creates the directory if needed (`mkdir` 0700).
  Sizes: **97 bytes** with no finger, **129,958 bytes** with one finger
  (unchanged across template updates). Format boundary: the first
  32-bit little-endian word is a length, the file size minus 52 (0x2d
  empty, 0x1fb72 with one finger); the rest differs on every write and
  looks encrypted, so treat it as opaque. Contents are not copied into
this document.
- **Nothing else.** No file under `/mnt/vendor/persist`,
  `/data/vendor/fpc`, `/data/vendor/.fps` or `/data/vendor/tzstorage` was
  opened by the HAL, and no `qseecomd` listener served `fpctzapp` in the
  commands traced after the HAL restart (open question 4; the TA
  start-up is not covered) *(observed)*. Never write to `persist` in tests.

## Properties read and set

- Set: `vendor.hw.fingerprint.status` = `ok` *(observed)*.
- Read (named in the binary): `persist.vendor.fpc.st.authmode`,
  `persist.vendor.fpc.st.timeout`, `vendor.fpc.kpi.enable`,
  `vendor.false_touch_quality`, `vendor.hw.fingerprint.hwid`,
  `ro.board.platform`, `ro.boot.hardware`, `ro.boot.serialno`,
  `ro.build.type`, `ro.bootimage.build.fingerprint` *(binary,
  unverified)*. None of the vendor ones is set on this build *(observed)*.
  Reading `ro.bootimage.build.fingerprint` is denied by SELinux and logged
  twice per start; harmless *(observed)*.
- Variant selection (by the init script, not the HAL):
  `ro.vendor.hw.fps_id` = `fpc`, `ro.vendor.hw.fps` = `true`;
  `vendor.hw.fps.ident` (written only by `fpc_ident`/`egis_ident`) is
  unset *(observed)*.

## Permissions it needs

- uid/gid `system`, supplementary `input` and `uhid` (for `/dev/uinput`,
  `uhid:uhid 0660`), no capabilities *(observed)*.
- `/dev/qseecom` is `system:drmrpc 0660`, label `tee_device`; `/dev/ion`
  `system:system 0664`, `ion_device` *(observed)*.
- `irq` sysfs file must be readable by the HAL (the init script chowns it
  to system) *(observed)*.
- SELinux domain `hal_fingerprint_default`; vendor policy lets it use
  `tee_device`, `uhid_device`, `vendor_sysfs_fingerprint`,
  `vendor_persist_fingerprint_file`, `vendor_data_tzstorage_file`,
  hwbinder and the property socket *(observed, `vendor_sepolicy.cil`)*.

## `fpc_ident`

Imports `QSEECom_start_app`, `QSEECom_send_modified_cmd`,
`QSEECom_shutdown_app`, ion allocation, `property_set`; names
`/sys/class/fingerprint`, `/vendor/firmware_mnt/image` and
`vendor.hw.fps.ident` *(binary, unverified)*. So it most likely loads
`fpctzapp`, sends one identification command through the same transport
as section A and writes the result to the property *(inferred)*. Not run
here: no init service, and running it while the HAL holds the TA could
disturb it. On mainline the variant can come from the `hw` partition
(what `/proc/hw/fps_id` shows today) or from the HAL itself trying the
FPC TA, so `fpc_ident` needs no separate replacement.

## Open questions

Status after the owner session of 2026-12-05:

1. HIDL → TA sequences: **answered** for authenticate, enroll,
   preEnroll, remove, `setActiveGroup`, `getAuthenticatorId` and cancel
   (section D), and since 2026-12-31 for `enumerate` and the template
   transfer *(binary)*. Still **OPEN**: cancel during an enroll,
   navigation.
2. TA status: **answered** (section C, "Status"), error codes included.
3. Template storage: **answered** ("Files and partitions"): one opaque
   blob in `/data/vendor_de/0/fpdata/user.db`, written by the HAL via
   `user.db.bak` + `rename`.
4. `qseecomd` listener: **for `fpctzapp`, none after start-up; start-up
   still OPEN.** `qseecomd` was traced with `strace` from just after the
   HAL restart to the end, so authenticate, enroll, remove and the
   database load after the enroll are covered, but the TA start-up
   (`0x0A/0` sensor init, `0x0B/0` bio init, `0x03/5` key hand-over, the
   first database load) is not. Its listener threads woke only during *other* TAs'
   commands: the RPMB listener (`0xb3` MMC ioctls) during gatekeeper
   command 0x1002 (PIN check), and a second listener (fd 14, 0x4e48-byte
   buffer) during `keymaster64` command 0x10b from the keymaster HAL
   *(observed; matched by time)*. So a mainline `fpctzapp` driver needs
   no listener support for the steady-state commands; to settle
   start-up, restart the HAL once with `strace` already attached to
   `qseecomd`. Keymaster and gatekeeper do; see
   [fingerprint-keymaster.md](fingerprint-keymaster.md).
5. Cause of the `FPC_ERROR_MEMORY` start failure: still **OPEN** (did
   not recur; one restart in this session).
6. Navigation: `0x08/5` returns the six parameters that `0x08/3` then
   sends (section C). Their meaning and the `uinput-fpc` event mapping
   are still **OPEN** (no gestures traced).
7. Whether the auth-token key path can work without the QSEE keymaster TA
   on mainline (it can't with a software KeyMint, *inferred*). **With** the
   TA it works on mainline: the enrolment of 2026-12-31 used its key and a
   Gatekeeper token.
8. Whether a database stored on mainline loads after a restart, and whether
   stock's file loads on mainline. Expected, as it is the same TA and stock's
   file survives restarts, but **not tried**.

## Owner session 2026-12-05

Run with the recipe below on `<test-unit>` (LineageOS 24.0 test build,
`adb root`). The owner did, with their PIN: unlock with the enrolled
finger, three wrong-finger rejects and an unlock, twice; delete that
fingerprint; enroll a new one (12 accepted touches plus one partial);
unlock with it, one wrong-finger reject, unlock; open "Add fingerprint"
and back out before the touch screen; delete the fingerprint. Nothing is
enrolled afterwards (`user.db` is the 97-byte empty database).
`irq_cnt` went from 680 to 1568 over the session. Raw traces stay on the
host under `~/doha/mainline/logs/130-fpc-trace/` and are **not** in git:
they contain auth tokens, key material and template bytes (the
`strace` dumps of the template writes were redacted on the host; the
uprobe words were not), so never share that directory.

**Answers to the Route A implementer's questions** (#130, 2026-12-01):
1. Ion flags: shared buffer, command buffers and template buffer are
   **uncached** (flags 0) from the `qsecom` heap (mask bit 27); only the
   TA image buffer is cached (flag 1, heap bit 19). See section A.
2. `SET_MEM_PARAM` `sb_len` = **0x100** for `fpctzapp`, on a 0x1000 ion
   buffer (the HAL asked `QSEECom_start_app` for 0x80).
3. TA status: word 0 of the 64-byte response (section C, "Status").
4. `img_len` = **the `.mdt` plus all `.bNN` files**, 0x21e06d here;
   `mdt_len` = 0x1c5c.

**What went wrong, for the next run.**
- `set_event_pid` filters by **thread** id. The prepared restart script
  narrowed it to the HAL's main pid, so the worker thread
  (authenticate, enumerate) was outside the filter for the first step;
  the uprobe words of that step are missing (`strace` and `logcat`
  have it). Fix: write every id under `/proc/<pid>/task/` of the HAL,
  keymaster and gatekeeper.
- The keymaster HAL on this build is
  `android.hardware.keymaster@4.1-service-qti`, not `@4.0`.
- The 4.14 event filter rejects `(cmd & 0xff00) == 0x9700`; it only
  accepts `field & mask` as a non-zero test. `cmd != 0xc0306201` (drop
  binder `BINDER_WRITE_READ`) kept the volume low enough.
- Return-probe words at `x19`/`x20` are only meaningful for the
  `ioctl` inside `QSEECom_send_modified_cmd` (`x19` = 0x40); pair each
  `fpcq_smoda` with the next `fpcq_iora` in the same thread.

## Trace recipe for the owner session

Run on 2026-12-05; results above and in section D, corrections in
"What went wrong, for the next run". Goal: answer open questions 1-4 and
6 in one sitting of about 20 minutes. The owner handles the phone; the agent runs the commands. Test
unit `<test-unit>` (FPC), test build with `adb root`. Nothing here writes
to `persist`; fingerprints enrolled in the session are removed at the end.

**Tools.** `strace` on the phone; uprobes through tracefs. Offsets are
computed from the dynamic symbol table, nothing else from the binary:

```
# host: symbol offsets in the closed client library and libc
adb pull /vendor/lib64/libQSEEComAPI.so /tmp/fpc/
adb pull /apex/com.android.runtime/lib64/bionic/libc.so /tmp/fpc/
llvm-readelf --dyn-syms /tmp/fpc/libQSEEComAPI.so | grep -E ' QSEECom_(start_app|send_cmd|send_modified_cmd|shutdown_app)$'
llvm-readelf --dyn-syms /tmp/fpc/libc.so | grep -E ' ioctl@'
```

Use the values readelf prints as the uprobe offsets (in these libraries
segment offsets equal addresses).

**Reading the command buffers.** The ion mappings can't be read through
`/proc/<pid>/mem` (I/O error) and the dma-buf fds can't be reopened from
`/proc/<pid>/fd`, but a uprobe in the HAL's own context can fetch them
relative to a register *(observed)*. At entry of
`QSEECom_send_modified_cmd`, `x1` is the shared buffer; the 8 KiB command
buffer was mapped 0x11b6000 bytes below it and the 4 KiB ones 0x11b7000
below, the same on all five restarts. At return from libc `ioctl` inside
that call, `x19` = 0x40 and `x20` = shared buffer + 0x40. Check the
offsets first against `/proc/$P/maps` (`dmabuf` lines) and adjust.

1. **Set up** (agent, phone idle, screen on and unlocked):
   ```
   adb shell 'locksettings set-pin 1234'          # enrolling needs a secure lock screen
   P=$(adb shell pidof android.hardware.biometrics.fingerprint@2.1-service-fpc)
   adb shell "grep dmabuf /proc/$P/maps"          # verify the 0x11b6000 / 0x11b7000 gaps
   ```
   Define in `/sys/kernel/tracing/uprobe_events` (append with `>>`, never
   truncate; other agents may use tracefs) and enable only in a private
   instance `instances/fpc`. `set_event_pid` filters by **thread** id:
   write every id under `/proc/<pid>/task/` of the HAL, of
   `android.hardware.keymaster@4.1-service-qti` and of
   `android.hardware.gatekeeper@1.0-service-qti`. Filter `fpcq_ioe` with
   `cmd != 0xc0306201` (the 4.14 filter can't do `(cmd & mask) == x`):
   - `p:fpcq_start …:<offset of QSEECom_start_app>` with `path=+0(%x1):string name=+0(%x2):string sb=%x3:x32`;
   - `p:fpcq_send …:<offset of QSEECom_send_cmd>` with `slen=%x2:x32 rlen=%x4:x32` and the first
     two request words (`s0=+0(%x1):x32 s1=+4(%x1):x32`);
   - `p:fpcq_smoda …:<offset of QSEECom_send_modified_cmd>` with `fd0=+0(%x5):s32 len=+0(%x1):x32`,
     24 words `aK=-(0x11b6000-K)(%x1):x32` (K = 0, 4, …, 92) and 16 words
     `bK=-(0x11b7000-K)(%x1):x32`;
   - `p:fpcq_shut …:<offset of QSEECom_shutdown_app>`;
   - `r:fpcq_iora libc.so:<offset of ioctl>` with `ret=$retval n=%x19:x32`,
     24 words `aK=-(0x11b6040-K)(%x20):x32` and the 64-byte response
     `rK=+K(%x20):x32` (K = 0 … 28); `r:fpcq_iorb` the same with
     0x11b7040 for the 4 KiB buffers. Keep each definition under about
     40 arguments; a longer one was refused.
   Buffer size 8 MB (`buffer_size_kb`), `tracing_on` 1. Then in the
   background, all to files in `/data/local/tmp/fpc/`:
   ```
   strace -f -tt -T -v -s 256 -o hal.txt -p $P &
   strace -f -tt -T -e trace=ioctl,openat,read,write -o qseecomd.txt -p $(pidof qseecomd) &
   logcat -b all -v monotonic > logcat.txt &
   getevent -lt > getevent.txt &                    # includes uinput-fpc
   cat /sys/class/fingerprint/fpc1020/irq_cnt > irq_cnt.start
   ```
   Before each step the agent writes a marker to both logcat and the trace:
   `log -t FPCTRACE "<step>"; echo "<step>" > /sys/kernel/tracing/instances/fpc/trace_marker`.
2. **Framework reconnect, enumerate (empty)**: owner opens Settings →
   Security → Fingerprint and enters PIN 1234; stops at the "touch the
   sensor" screen for 5 s. (Expect `setNotify`, `setActiveGroup`,
   `getAuthenticatorId`, `preEnroll`, `enumerate`.)
3. **Enroll** one finger (say right index): owner touches and lifts as
   the screen asks until it says "Fingerprint added", no other contact
   with the sensor. Agent notes the number of touches.
4. **Authenticate, accept**: agent `input keyevent 26` (screen off),
   waits 3 s, `input keyevent 224` (wake). Owner touches the enrolled
   finger once; the phone unlocks.
5. **Authenticate, reject**: lock again as in 4; owner touches with a
   **different** finger twice (two rejects, well below the lockout at
   five), then unlocks with the enrolled finger.
6. **Navigation**: with the phone unlocked, if Settings → System →
   Gestures offers "Swipe fingerprint for notifications", enable it; owner
   swipes down and up on the sensor twice each.
7. **Template load at start**: agent restarts the HAL
   (`setprop ctl.restart vendor.fps_hal`, then waits 30 s and checks
   `lshal | grep fingerprint`), re-attaches `strace` to the new pid and
   adds **all** its thread ids to `set_event_pid`; owner opens Settings → Fingerprint again (PIN)
   so the framework reconnects and calls `setActiveGroup` with an
   existing template.
8. **Remove**: owner deletes the fingerprint in Settings.
9. **Cancel**: owner starts "Add fingerprint" and backs out at the first
   touch screen without touching.
10. **Stop and clean up** (agent): stop the background jobs, disable and
    remove the `fpcq_*` probes (`-:name`), `rmdir instances/fpc`, read
    `irq_cnt` again, pull `/data/local/tmp/fpc/`, check `dumpsys
    fingerprint` shows no prints and `lshal` lists the HAL, then
    `locksettings clear --old 1234`. **Redact before saving**: the
    payload of TA command `0x03/5` and the keymaster 0x205 response are
    key material; replace their bytes before anything leaves the tmp dir.
    Note which steps produced `/data` writes (`hal.txt`: `openat`,
    `write`, `rename`, `unlink` under `/data/vendor_de/0/fpdata` or
    elsewhere).

Restart the HAL at most once per 30 s and check it registered (see
Lifecycle, failure mode).
