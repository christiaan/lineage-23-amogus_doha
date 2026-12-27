# Sensors on a mainline-kernel doha

Tickets #87 (research, sections 1-7) and #156 (bring-up, section 0).

## 0. Result (#156, 2026-12-04): the SSC lists doha's sensors on mainline

Tested on `<test-unit>` (XT2019-1, Tianma/FocalTech, FPC, no SIM),
`fastboot boot` only: `boot11-156a` and `boot11-156b` built with
`FW_MODEM=0` (no modem, no EFS in them), and `boot11-156c` after the
review fixes with the default build (modem, Wi-Fi and Bluetooth too).
Logs in `~/doha/mainline/logs/hw/` (`boot11-156*-acm.txt`,
`boot11-156*-console-ramoops.txt`). All three runs took their 180 s and
rebooted into LineageOS, which still listed its 47 sensors and its
baseband afterwards. In 156c the modem, the Wi-Fi scan (2 BSSes) and
Bluetooth ran after the sensors as before, with 5.3 KB of the report
budget left.

```
doha5: sensors: adsp running, /dev/fastrpc-adsp present, /dev/fastrpc-adsp-secure missing, tree present
doha5: sensors: soc0 shim: hw_platform=IDP platform_subtype=Unknown platform_subtype_id=0 platform_version=65536 soc_id=394 revision=1.0
doha5: sensors: mainline debugfs qcom_socinfo: hardware_platform=34 hardware_platform_subtype=0 platform_version=65536
doha5: sensors: ssc-list before hexagonrpcd:
doha5: ssc-list: lookups (data type:SUIDs): (all):7 accel:0 gyro:0 mag:0 ambient_light:0 proximity:0
doha5: sensors: hexagonrpcd -f /dev/fastrpc-adsp -d adsp -s -R /usr/share/qcom/sm6125/Motorola/doha: pid 182
doha5: sensors: ssc-list 7 s after hexagonrpcd:
doha5: ssc-list: lookups (data type:SUIDs): (all):57 accel:1 gyro:1 mag:1 ambient_light:1 proximity:1
doha5: ssc: ambient_light      tsl2540 (ams AG) physical hw_id 0
doha5: ssc: mag                mmc5603x (memsic) physical hw_id 0
doha5: ssc: proximity          ltr2568 (Lite-On) physical hw_id 0
doha5: ssc: sensor_temperature lsm6dso (STMicro) physical hw_id 0
doha5: ssc: motion_detect      lsm6dso (STMicro) physical hw_id 0
doha5: ssc: gyro               lsm6dso (STMicro) physical hw_id 0
doha5: ssc: accel              lsm6dso (STMicro) physical hw_id 0
doha5: ssc: other: suid tilt_to_wake tilt threshold multishake sig_motion rotv ... (3 lines, 50 SUIDs)
doha5: sensors: sensor list received after 10 s
```

- **Before hexagonrpcd** the SSC (service 400, node 5 port 14) is
  already up but lists only 7 framework sensors (`suid`, `threshold`,
  `resampler`, `ext_svc`, `da_test`, `device_mode`, `llcm`).
- **After it** (the sensors PD attaches through
  `FASTRPC_IOCTL_INIT_ATTACH_SNS` on the non-secure `/dev/fastrpc-adsp`
  and reads `sns_reg_config`, the six soc0 files and the 206 registry
  files) it lists **57 SUIDs**: the same parts as on 4.14 (LSM6DSO accel,
  gyro, temperature and motion detect; MMC5603x mag; TSL2540 light;
  LTR2568 proximity), the Qualcomm algorithms (gravity, rotation vectors,
  pedometer, sig_motion, tilt, cmc, ...) and the Motorola `mot_*`
  gestures. That matches section D of
  [`../clean-room/sensors.md`](../clean-room/sensors.md).
- No ADSP crash, no fastrpc or SMMU fault from the compute banks (the
  only context fault is the known display one, SID 0x400); the ADSP is
  still `running` at the reboot.
- The DSP also asks for `file1`, `file2`, `hw_radio` and
  `registry/../sns_reg_version` (and tries to write the last one ten
  times). hexagonrpcd doesn't serve those (it maps only the `registry`
  directory, read only); the sensors come up anyway.
- `/dev/fastrpc-adsp-secure` isn't created: with
  `qcom,non-secure-domain` this kernel makes only the plain node for the
  ADSP. The attach works on it, so the 4.14 detail that `adsprpcd`
  opens the secure node doesn't matter here.

Streaming samples: done in #225 S2 (below, "S2 result"). Not done: an
Android or iio-sensor-proxy consumer, and the registry writes (the
tree is read only, so runtime calibration isn't saved).

### The soc0 keys: solved in userspace, no kernel patch

`sns_reg_config` makes the DSP read six `/sys/devices/soc0` files;
mainline's socinfo has only `soc_id` and `revision` there (the rest are
numbers in debugfs). A kernel patch adding them to sysfs wouldn't reach
the DSP: hexagonrpcd answers the DSP's `/sys/devices/soc0/*` from its
tree's `socinfo/` directory and never reads the kernel's
(`hexagonrpcd/rpcd_builder.c`, `hfs_map_or_empty("soc0", socinfo)`).
So `make-hexagonrpcd-tree.sh` writes all six with the values read on
4.14 (`hw_platform` IDP, `platform_subtype` Unknown,
`platform_subtype_id` 0, `platform_version` 65536, `soc_id` 394,
`revision` 1.0).
The init prints mainline's debugfs numbers next to the shim:
`hardware_platform` 34 (`HW_PLATFORM_IDP` in the 4.14
`drivers/soc/qcom/socinfo.c`), subtype 0 and
`platform_version` 65536 agree with the 4.14 strings, so the shim says
what the hardware says. An upstream sysfs patch would also go against
mainline keeping these in debugfs only.

### How it runs

- Kernel: `CONFIG_QCOM_FASTRPC=y` (`config-doha.fragment`); the
  fastrpc node with `qcom,non-secure-domain` and compute banks 3 and 4
  (SIDs 0x43, 0x44) has been in patch 0010 since boot 2. No new patch.
- `mainline/userspace/build-userspace.sh`: static `hexagonrpcd`
  (linux-msm/hexagonrpc `da7a374`, built with `HEXAGONRPC_VERBOSE`, so
  every file the DSP opens is in the log) and `ssc-list`.
- `mainline/sensors/ssc-list.c` (ours): looks up SUIDs over QRTR (QMI
  message 0x20 with a protobuf request to the all-`0xAB` lookup SUID,
  data type "" for all sensors plus accel, gyro, mag, ambient_light,
  proximity), then reads each SUID's attributes. One QRTR socket per
  request. It prints one line per physical sensor and packs the rest
  (algorithms, helpers) into `ssc: other:` lines of data types. Read
  only: it never enables a stream. Exit 0 when a physical
  sensor is listed, 3 when the SSC answers without one, 1 when it
  doesn't answer.
- `mainline/sensors/make-hexagonrpcd-tree.sh`, called by
  `stage-firmware.sh` (`FW_SENSORS=1`, default with `FW_DSP=1`): the tree
  in the initramfs at `/usr/share/qcom/sm6125/Motorola/doha`, with
  `sns_reg.conf` from the vendor tree, the soc0 shim, an **empty**
  `sensors/config` (as on the 4.14 build, where the `config-doha` bind
  mount is missing and sensors work from the registry alone, #132;
  `SNS_CONFIG=doha` serves the 79 JSON files instead, not tested) and the
  registry read with `debugfs` from the test unit's persist backup
  (`~/doha/backup-20261110-<test-unit>/partitions/persist.img.zst`, not
  mounted, never written).
- `init.c` `sensors_up()`, before the modem: reports the ADSP state, the
  fastrpc nodes, whose registry is in the image, the soc0 shim and
  debugfs values; runs `ssc-list`, starts `hexagonrpcd -f
  /dev/fastrpc-adsp -d adsp -s -R <tree>` (the `-secure` node only if
  that fails), runs `ssc-list` again 5 s later and then every 10 s until
  a physical sensor shows up (40 s budget), and prints the kernel log
  lines about fastrpc, the SMMU and the ADSP. `doha.nosensors` skips it.
  hexagonrpcd's routine lines (reads, closes, registry stats and opens)
  are only counted.

**Never publish a `boot11-156*` image:** the ramdisk holds the test
unit's sensor registry (its factory calibration), and `boot11-156c`
also its EFS (IMEI), like every default build with the modem.

### ssc-stream and the S2 test (#225)

`mainline/sensors/ssc-stream.c` (ours, same build and initramfs `/bin`
as `ssc-list`; the shared protobuf/QRTR/QMI code is in `ssc-common.h`)
is the first tool that *enables* sensors: per data type it looks up the
SUID, reads name and STREAM_TYPE (attr 16), enables on a fresh QRTR
socket (msg 513 `sample_rate` for streaming sensors, msg 514 for
on-change ones), prints one line per sample and sends msg 10 (disable)
on exit or SIGINT. Usage: `ssc-stream [-t MS] [-r HZ] [-n COUNT] [-d S]
[-b BATCH_US] [-a] [-V] TYPE...` (`-a`: also physical config events and
all unknown events as hex; `-V`: SSC version, QMI 0x24). Output lines:
`accel ticks=.. t=.. data=x,y,z status=3`, `ambient_light ... lux=..
raw=..`, `proximity ... near=0|1 raw=.. status=.. msg=769|1031`, and a
summary per sensor (events, mean accel magnitude, arrival Hz, ticks/s).
Exit 0 = every type had a sample with status != 0, 3 = only UNRELIABLE
ones, 1 = a type without event or no SSC, 2 = usage. Protocol details:
the S1 spec (`~/doha/mainline/m5-orchestration/research/ssc-proto-225.md`).
Checked on the phone in S2 (2026-12-14, below): the event ids, the
19.2 MHz timestamp unit and the decoders hold on doha's ADSP.

S2 test procedure (phone: `fastboot boot` of the mainline initramfs
image on <test-unit>, owner's go-ahead first; `sensors_up()` in `init.c`
runs the steps below itself, `ssc_stream_test()` after the sensor list,
each under a 40 s SIGALRM guard; build with `FW_MODEM=0` and
`CMDLINE_EXTRA="msm.separate_gpu_kms=1 doha.noaudio doha.nomodem"`):

1. `ssc-stream -V`: record the SSC version.
2. `ssc-stream -n 20 accel gyro mag`: pass = 20 lines per sensor,
   accel magnitude about 9.8 m/s^2 at rest (phone flat: z about +9.8),
   arrival rate about 50 Hz, ticks/s about 19.2e6 (QTimer guess).
3. `ssc-stream -d 6 ambient_light proximity`: lux > 0; cover the sensor
   with a hand and run again: lower lux. Proximity prints at least its
   initial event; owner covers it for a second run: `near=1`.
4. `ssc-stream -a -n 5 accel proximity`: capture the 768 config event
   (real ODR) and every unknown msg id as hex (proximity may use 769,
   1031 or 1025 on this ADSP).
5. Afterwards `ssc-list` must still list 57 SUIDs (no stuck stream) and
   the ADSP must still be `running`. On error event 130 or no events:
   keep the `-a` capture and fall back to one capture on the 4.14 build
   (see `~/doha/mainline/m5-orchestration/research/sensors-225.md`).

### S2 result (#225, 2026-12-14)

<test-unit>, no SIM, lying flat on the desk; `fastboot boot` of
`s225-ssc{,-b,-c}` (kernel Image from `doha-mainline-kernel-out-224`,
initramfs from this branch, `FW_MODEM=0`, `doha.noaudio doha.nomodem`).
Three runs, each rebooted to LineageOS slot A by the init's 180 s
hold; `/data` untouched. Logs: `~/doha/mainline/logs/s225-run1/`
(`s225*-acm.txt`, `ssc-stream-lines*.txt`, pstore copies).

```
accel ticks=1278090769 t=48.380535 data=0.0096,-0.0575,9.8685 status=0
gyro ticks=1281431289 t=48.479204 data=0.0232,-0.0037,-0.0012 status=3
mag ticks=1280778066 t=48.427531 data=-97.8650,-168.3943,-403.0233 status=3
proximity ticks=1313475989 t=50.110867 near=0 raw=1010 status=3 msg=769
ambient_light ticks=1315313477 t=50.214832 lux=1.10 raw=13 status=3
accel config ticks=1441176466 rate=52 water_mark=1 resolution=0.488 mode=HIGH_PERF current_uA=240 sync=0 range=-16,16
proximity config ticks=1446278242 rate=5 mode=NORMAL current_uA=110 sync=0 dri=1 range=0,5
accel cal ticks=1109154139 status=3 bias=0,0,0 matrix=1,0,0,0,1,0,0,0,1
mag cal ticks=1279966842 status=1 bias=0,0,0 matrix=0.9997,0.0235,0.0064,0.02,1.039,0.0162,0.0058,0.0171,1.081
accel 50 events (47 reliable), mean 9.74 magnitude, 100.9 Hz (arrival), ticks/s 1.921e+07, 100.9 Hz (timestamps)
```

- All five physical sensors stream: accel (|a| 9.86 m/s^2, z +9.86 flat),
  gyro (about 0 rad/s), mag (magnitude about 447, uT if the SSC's
  usual unit, so mostly the phone's own hard-iron offset: bias 0 in the
  cal event, i.e. not calibrated yet), ambient light (1.1 lux on the desk), proximity (far, raw ~1015).
  Light and proximity are on-change: one initial event in 6 s, nobody
  covered them.
- Rates: 50 Hz asked gives LSM6DSO ODR 52 (768 event), 47-50 Hz from
  the timestamps; 100 Hz gives 100.9 Hz. The first 2-6 accel/gyro
  samples after enable have status 0 (UNRELIABLE), then 3. Arrival
  rates are inflated by the FIFO burst after enable; the timestamp rate
  is the real one.
- Timestamps are 19.2 MHz QTimer ticks (ticks/s 1.921e7 at 100 Hz).
- SSC version (QMI 0x24): only the result TLV, `01 00 39 00` = QMI
  failure, error 0x39, no 0x10 version TLV: this ADSP refuses the
  version request (harmless).
- Unknown ids: only **1022** (`sns_cal_event` {1 bias, 3 comp_matrix,
  4 status}), sent once after each accel/gyro enable and repeatedly for
  mag (soft-iron matrix from the registry). Now decoded, as is 768 with
  `-a`. No 130 error events, no 1031.
- Run 1/2 bug, fixed in run 3: a sensor that reached `-n` was no
  longer read, its socket filled and the disable response got lost.
  Done sensors are now drained without printing; every disable is
  answered.
- `ssc-list` afterwards still lists 57 SUIDs; the ADSP stays up.

### Variant safety

One unit tested. Other G8 Plus units may carry other sensor parts: the
registry already has entries for ICM-4x6xx, TMD2750/2725, TSL2540 and
others, and the SSC probes by `hw_id`, so the mechanism is not tied to
our parts. But the image serves *this unit's* registry; another phone
gets the test unit's calibration (no harm: nothing is written, and the
init says "this phone is another one"). A general setup has to serve
each phone's own `/mnt/vendor/persist/sensors/registry/registry`; the
soc0 values come from SMEM (same SoC and bootloader on every doha), so
the shim should hold for all units (**guess**, checked on one).

### Android: hexagonrpcd as a service (#225 S3, 2026-12-14, desk work; built and run since p1215e, see "S6 results")

Android's image had no hexagonrpcd (the earlier Android products only
staged the ADSP firmware with `FW_SENSORS=0`). What S3 adds, all under
`mainline/android/`:

- **Build:** `sensors/Android.bp`. `build.sh sync` copies it, plus
  `ssc-list.c`, `ssc-stream.c` and `ssc-common.h` from `mainline/sensors/`,
  into `device/motorola/amogus_doha_mainline-sensors/` and extracts
  linux-msm/hexagonrpc at its `userspace/pins.txt` commit (`da7a374`, same
  pin as the initramfs) into `hexagonrpc/`, minus its own stale
  Android.bp files. Same source list as `build-userspace.sh`, built by
  Soong as vendor binaries in the namespace that imports the modem one
  (stdout and stderr to logcat). Not built with `HEXAGONRPC_VERBOSE`
  (it logs every file the DSP opens); add the cflag to debug.
  `device.mk` installs `hexagonrpcd`, `ssc-list`, `ssc-stream` (in
  `/vendor/bin`, for `adb shell`) and the two scripts.
- **Tree:** `doha-sensors-prep` (init `exec` at `post-fs-data`, as
  `system`)
  builds `/data/vendor/sensors/tree` afresh every boot: `sns_reg.conf`
  (Motorola's `sns_reg_config`, copied into the image as
  `/vendor/etc/hexagonrpcd/sensors/sns_reg.conf` from the vendor tree,
  as the touch firmware is), empty `sensors/config`, the six `socinfo/`
  values written by the script, and **the registry copied from the
  phone's own persist**: `doha-sensors.rc` sets the read-only flag
  (`doha-partition-ro`, MODEM.md) and mounts it `ext4
  ro,noload,nosuid,nodev,noexec` at a private 0700 mountpoint, the
  script copies `sensors/registry/registry/`, init unmounts. persist is never written and no
  registry is in any image, so every unit serves its own calibration
  (this also settles "Variant safety" above for the Android image).
  If the copy fails the tree is built with an empty registry and the
  service still starts; property `vendor.doha.sensors.registry` is
  `persist` or `none`. The registry in the tree is served read only, so calibration the DSP writes is
  dropped, as in the initramfs.
- **Service:** `doha-sensors.rc`, `vendor.hexagonrpcd`, user and group
  `system` (it needs only the fastrpc node, now `0660 system system`
  in `ueventd.doha.rc`), `class core`. It runs `doha-sensors-run`, which
  waits for the ADSP remoteproc to be `running`, runs `hexagonrpcd -f
  /dev/fastrpc-adsp -d adsp -s -R <tree>` (the `-secure` node only if
  the plain one is missing) and runs it again after an exit.
- **Sharing the ADSP start with audio:** `doha-audio-init` (post-fs)
  starts the ADSP when it is `offline` and stays as it is. The sensors
  wrapper never races it: it waits for `running`, and only after 20 s of
  `offline` starts the ADSP itself (so sensors don't depend on the audio
  service). A start on a running ADSP fails with EBUSY, harmless. An
  ADSP restart (crash, stop/start) takes the fastrpc node's session
  down: the loop waits for `running` again and restarts hexagonrpcd.
  **Guess:** that hexagonrpcd exits on its own when that happens; if it
  hangs instead, the wrapper needs a state watcher like the audio
  script's.
- **SELinux:** `sepolicy/vendor/doha_sensors.te` and `file_contexts`:
  domains `doha_hexagonrpcd` and `doha_sensors_prep`, label
  `fastrpc_device` for the nodes, `doha_sensors_data_file` for
  `/data/vendor/sensors`. No longer `permissive` domains since #231
  (ANDROID-USERSPACE.md section 24). `ssc-list` and `ssc-stream` have no
  domain; they run from a root shell (`su`).

Needs the phone (not done): a build (`build.sh sync` then the image
build) and a boot of it; then `adb shell ssc-list` should show the 57
SUIDs a few seconds after boot, with `logcat -s doha-sensors
doha-sensors-prep`, `getprop vendor.doha.sensors.registry` = persist and
`init.svc.vendor.hexagonrpcd` = running. Also on the phone: whether the
non-secure node works as `system` under Android, the ADSP restart
behaviour (`echo stop`/`start` on its remoteproc), and denials.
Untested on other variants like everything here.

### HAL: our AIDL sensors HAL over the SSC (#225 S4/S5, 2026-12-14, desk work; built and run since p1215e, see "S6 results")

Route C of the #225 research: our own `ISensors` (AIDL V3, the current
frozen version in the LineageOS 24 tree) instead of Qualcomm's
`sensors.ssc` stack. Same shape as AOSP's
`hardware/interfaces/sensors/aidl/default` (event FMQ, wake-lock FMQ
with its reader thread, flush meta events), written anew around the
SSC client code of S2. Files in `mainline/android/sensors/`, copied by
`build.sh sync` with the S3 files (no build.sh change needed):

| File | What |
|---|---|
| `ssc_core.{h,cpp}` | Android-free: SSC requests (lookup, attributes, enable 513/514, flush 2, disable 10, with `ssc-common.h`'s framing), indication/attribute/event decoders, rate mapping, ticks to boottime, axis remap |
| `ssc_core_test.cpp` | host test of the above (71 checks, plain g++, see below) |
| `SscSensors.{h,cpp}` | the `ISensors` implementation and its reader thread |
| `sensors-service.cpp` | `main`: waits for the SSC, then registers `ISensors/default` |
| `android.hardware.sensors-service.doha.{rc,xml}` | init service `vendor.sensors-doha` (class hal, user system, `BLOCK_SUSPEND`), VINTF fragment |
| `Android.bp` | `cc_binary android.hardware.sensors-service.doha` in the `-sensors` namespace |

`ssc-common.h` changed only so it also compiles as C++ (`struct
sockaddr *` casts) and gained `build_msg_full()` with a delivery flag:
the tools still send WAKEUP, byte for byte as before.

**Sensors and handles** (only those the SSC lists; sensor parts are not
hard-coded, names and vendor come from the attributes):

| Handle | Android type | SSC data type | Mode |
|---|---|---|---|
| 1 | ACCELEROMETER | `accel` | continuous |
| 2 | GYROSCOPE | `gyro` minus the `gyro_cal` bias | continuous |
| 3 | GYROSCOPE_UNCALIBRATED | `gyro` + `gyro_cal` bias | continuous |
| 4 | MAGNETIC_FIELD | `mag` minus the `mag_cal` bias | continuous |
| 5 | MAGNETIC_FIELD_UNCALIBRATED | `mag` + `mag_cal` bias | continuous |
| 6 | LIGHT | `ambient_light` data[0] (lux) | on-change |
| 7 | PROXIMITY | `proximity` 769/1031 (1025 tolerated) | on-change, **wake-up** |

- **Calibration.** The physical sensors' own 1022 events are the
  factory calibration the SSC already applies (S2: bias 0), so they are
  ignored. The runtime bias comes from the `gyro_cal` and `mag_cal`
  algorithm sensors (on-change, 1022 `sns_cal_event`, bias in rad/s or
  uT; sensinghub's `sns_mag_cal.proto`), streamed whenever a gyro or mag
  sensor is on. Mag accuracy is `cal status` once a bias came, else
  UNRELIABLE: S2's |B| of about 447 uT is the phone's own hard-iron
  offset, so an uncalibrated compass must say so. With the registry
  served read only, `mag_cal` restarts from nothing at each boot (figure
  eight). Derived sensors (gravity, rotation vectors, ...) come from the
  framework's fusion for now; the SSC's `rotv`, `gravity`, `sig_motion`
  etc. are possible later additions.
- **Discovery and late SSC.** The HAL keeps a QRTR name-service lookup
  for service 400 open. On NEW_SERVER it looks up each data type (msg
  512, `default_only`) and reads its attributes (msg 1; name, vendor,
  STREAM_TYPE, rates, ranges, resolutions, FIFO size, current), retrying
  every second until the five physical types are listed (the SSC lists
  only 7 framework sensors until hexagonrpcd has attached). `main` waits
  up to `ro.vendor.doha.sensors.wait_s` (default 30 s) for that, then
  registers the service; the list is fixed from then on (a type found
  later needs a HAL restart). **Guess:** 30 s is enough on Android
  (hexagonrpcd starts at post-fs-data; 10 s from its start in the
  initramfs) and system_server waits that long without a watchdog hit.
- **ADSP restart.** DEL_SERVER for 400: all stream sockets are closed
  (their QMI clients died with the ADSP). NEW_SERVER: the lookups run
  again until every type seen before is back, then every stream an
  enabled sensor needs is opened again with its rate. SUIDs may change.
- **Streams.** One QRTR socket (= one QMI client) per SSC data type,
  shared by the Android sensors that use it (gyro and gyro uncal):
  the fastest rate and the shortest latency of the enabled ones. A rate
  change closes the stream and opens a new one (msg 10 then close), as
  whether a second 513 replaces the first on this ADSP is unverified;
  that costs a gap of a few samples. Streaming types send 513
  {sample_rate}; on-change ones (STREAM_TYPE 1, or light/proximity if the
  attribute is missing) 514. Everything but proximity asks for
  NO_WAKEUP delivery, so the SSC buffers instead of waking the AP.
- **Rates.** `samplingPeriodNs` is clamped to [minDelay, maxDelay]
  (from attr 6: minDelay = 1/fastest, maxDelay = 1/slowest, at most 1 s),
  turned into Hz and rounded up to the next rate in attr 6 (LSM6DSO: 50
  Hz asked = 52, as the S2 768 event showed). `maxReportLatencyNs` above
  the period becomes `batching.batch_period` (us) if the sensor
  advertises a FIFO (`fifoMaxEventCount` = attr 8, at most 10000); the
  framework sends latency 0 for FIFO-less sensors.
- **Timestamps.** Event ticks are the SoC's global counter (QTimer,
  19.2 MHz; S2 measured 1.921e7 ticks/s), which the AP reads as
  `CNTVCT_EL0` (frequency from `CNTFRQ_EL0`). At each indication the
  HAL reads boottime, the counter and boottime again and takes
  `offset = boottime(midpoint) - ticks_to_ns(counter)`; an event's time
  is `ticks_to_ns(ticks) + offset`, never later than that boottime, and
  strictly increasing per sensor. The counter keeps running in suspend
  and boottime counts suspend, so batched events keep their real time.
  **Guess:** CNTVOFF is 0 (virtual = physical count). If an unbatched
  event comes out over 1 s off its arrival, that stream falls back to
  arrival stamps and logs it; `setprop vendor.doha.sensors.timestamps
  arrival` forces that.
- **Axes and units.** The SSC drivers already apply the registry's
  `.orient` (doha's persist: `lsm6dso_0_platform.orient` +x,+y,+z,
  `mmc5603x_0_platform.orient` -x,+y,-z) and report Android's frame and
  units (m/s^2, rad/s, uT, lux; proximity near/far: near = 0 cm, far =
  maxRange from attr 11/24, 5 cm on the LTR2568). S2 agrees for accel
  (flat: z +9.87). So the HAL maps axes 1:1; `setprop
  vendor.doha.sensors.axes.<type> -y,+x,+z` (accel, gyro, mag; read at
  each enable) remaps without a rebuild if S6/S7 shows otherwise.
- **Wake-up proximity.** SSC delivery WAKEUP; its socket is in epoll
  with `EPOLLWAKEUP` (the kernel holds a wakeup source from the moment
  the event is queued until the HAL's next `epoll_wait`, needs
  `CAP_BLOCK_SUSPEND`), then AOSP's scheme: a `SensorsHAL_WAKEUP` wake
  lock until the framework acknowledges through the wake-lock FMQ, at
  most 1 s. **Guess:** the glink/SMP2P interrupt that delivers the
  ADSP's message is a wakeup source on the mainline kernel; check that
  covering the sensor wakes the phone from suspend.
- **Flush.** Unbatched or off: a FLUSH_COMPLETE right away (nothing is
  buffered). Batched: msg 2 to the stream, FLUSH_COMPLETE on its 129
  event, or after 1 s without one.
- **Not done:** direct channels (unsupported, as AOSP's default), data
  injection, dynamic sensors, the SSC's own fusion sensors.
- `dumpsys android.hardware.sensors.ISensors/default` prints the SSC
  session, the counter offset, each stream (rate asked, rate the SSC
  chose from the 768 event, events, bias, timestamp mode) and sensor.

**S5 packaging:** `device.mk` installs the HAL and the feature XMLs
(accelerometer, gyroscope, compass, light, proximity). No other
sensors HAL is in the product (the 4.14 build's multihal is not).
SELinux: `sepolicy/vendor/hal_sensors_doha.te` (`hal_server_domain(..,
hal_sensors)`, `qipcrtr_socket`, `wakelock_use`,
`block_suspend`; reading `vendor_default_prop` for the `vendor.doha.sensors.*`
properties is a guess) and the binary's label in `file_contexts`.

**Host test** (no Android): `ONLY='^ssc-core' bash mainline/tests/run-host-tests.sh` runs it (since PR 880, with ASan and UBSan, `-Wall -Wextra -Werror`). By hand, in a scratch directory,
`g++ -std=c++17 -Wall -I<repo>/mainline/android/sensors
-I<repo>/mainline/sensors <repo>/mainline/android/sensors/ssc_core.cpp
<repo>/mainline/android/sensors/ssc_core_test.cpp -o ssc_core_test &&
./ssc_core_test`: 71 checks, including the S1 spec's 56-byte enable
message byte for byte, packed and unpacked float events, attributes
with nested range pairs, proximity/cal/config events, a QMI response
and a jumbo indication through a socketpair, rate rounding and clamping,
ticks to ns (no overflow), the clock offset, and axis maps. The HAL
itself was only syntax-checked (the tree's clang, `-fsyntax-only`
against the generated AIDL NDK headers), never compiled by Soong.

**Needs the phone** (S6, then S7 with the owner): build and boot; `adb
shell dumpsys sensorservice` lists the seven sensors with SSC names;
`dumpsys android.hardware.sensors.ISensors/default` shows the five
types found and `ts ticks` (not `arrival`). S6: flat on the desk accel
about (0, 0, +9.8) m/s^2, gyro about 0 rad/s, mag uT values and that a
`mag_cal` bias arrives after a figure eight; event timestamps within a
few ms of arrival (offset method, CNTVOFF guess); light in lux; proximity
far = 5. S7 (owner): auto-rotate in all four directions (axes), compass
direction, proximity covered in a call turns the screen off and wakes
the phone from suspend, light follows a hand over the sensor. Also an
ADSP restart (`echo stop` / `start` on its remoteproc) with a sensor
on, and `avc: denied` lines for `hal_sensors_doha`.
Untested on other variants; nothing in the HAL depends on our parts.

## Research (#87, 2026-12-01)

Research only; nothing was built or run, and the phone was not
touched. Labels: **sourced** (file:line or link), **observed** (seen on the
test phone by the #129 documenter, see
[`../clean-room/sensors.md`](../clean-room/sensors.md)), **guess**.
Mainline means `~/android/doha-mainline-kernel` (read only) and public
torvalds/linux as of 2026-12-01.

## 1. Short answer

- Accelerometer, gyroscope, magnetometer, ambient light and proximity are
  **behind the ADSP sensor core (SSC)**. The AP kernel has no node and no
  driver for any of them. They cannot be driven with mainline IIO drivers
  from the AP.
- The only sensors the AP sees directly are the **SX933x capacitive SAR
  sensor** and the **ToF ranger** (both on `qupv3_se3_i2c`), plus the
  touch panel's double-tap gesture node.
- Mainline route for the SSC ones: boot the ADSP (remoteproc + glink +
  fastrpc, all missing for SM6125, see
  [sm6125-adsp.md](sm6125-adsp.md)), run `hexagonrpcd` to feed the sensors
  PD, then use the same QRTR/QMI service 400 we use today. Android keeps
  its `sensors.ssc.so`, so no IIO HAL is needed for the main sensors.
- This answers the open question in
  [ANDROID-USERSPACE.md](ANDROID-USERSPACE.md) (line 195 and 419): the plan
  "IIO sensors" is wrong for accel/gyro/ALS/prox. It stays right for ToF
  and SAR.

## 2. What doha has and where each sensor is wired

| Sensor | Part | Wired to | Evidence |
|---|---|---|---|
| Accelerometer, gyro (+ die temperature) | STMicro LSM6DSO | **ADSP SSC** | observed in SUID/attribute answers, `clean-room/sensors.md:258-260`. Vendor registry file `config-doha/lsm6dso_0.json` (`hw_id`, `is_dri` = data-ready interrupt on the DSP side). |
| Magnetometer | MEMSIC MMC5603x | ADSP SSC | `clean-room/sensors.md:261`; `config-doha/mmc5603x_0.json` |
| Ambient light | ams TSL2540 | ADSP SSC | `clean-room/sensors.md:262`; `config-doha/tsl2540.json` |
| Proximity | Lite-On LTR2568 (name from dumpsys) | ADSP SSC | `clean-room/sensors.md:263`; `config-doha/ltr2568_0.json` |
| Fusion, pedometer, tilt, Motorola `mot_*` gestures | software in SSC | ADSP SSC | `clean-room/sensors.md:265-268` (47 HAL sensors) |
| SAR / capsense | Semtech SX933x, I2C `0x28` on `qupv3_se3_i2c`, IRQ gpio43 | **AP**, Linux driver | `~/android/doha-kernel/arch/arm64/boot/dts/qcom/trinket-doha-sensor-overlay.dtsi:42-54`; driver `drivers/misc/sx933x/sx933x_sar.c` (compatible `Semtech,sx933x` at `:1277`, registers `Moto CapSense ChN` through `sensors_classdev_register` at `:1075`) |
| ToF ranger | ST VL53L0 per DT, VL53L1 per blobs | **AP** I2C `0x29` on `qupv3_se3_i2c`, gpios 57 (XSHUTDOWN), 70 (VANA), 58 (INT) | `trinket-doha-camera-overlay.dtsi:64-80`; no driver binds on 4.14 (`clean-room/sensors.md:362-372`, #132 item 3) |
| Double tap (dt-gesture) | touch controller | AP, touch driver | `drivers/input/touchscreen/focaltech_0flash_mmi_doha/focaltech_gesture.c:118`, exposed as `/sys/class/sensors/dt-gesture` |
| Hall | none found | no DT node (`grep -i hall` in `trinket-doha*` and `trinket-moto-common-overlay-base.dtsi` finds only `gpio_keys` for volume up, gpio `pm6125_gpios 5`/`9`); SSC `hall` lookup got no answer (`clean-room/sensors.md:271`) | doha probably has no hall sensor (**guess**; the registry has a Rohm `bu52053nvx` file but it is a generic Motorola list that also covers other phones) |
| Barometer, humidity, heart rate | none | SSC lookups unanswered | `clean-room/sensors.md:271-274` |

Why the SSC chips are not AP-visible: doha's DTS has no `lsm6dso`,
`mmc5603x`, `tsl2540` or `ltr2568` node anywhere (grep over
`trinket-doha*.dts*`), while `trinket.dtsi:2421` only has an empty
`qcom,msm-ssc-sensors` stub. The chips sit on a QUP serial engine owned by
the ADSP/SSC, and Qualcomm's SSC drivers for them are inside the ADSP
firmware (`clean-room/sensors.md:385`). This is the normal Qualcomm layout
(libssc's README says the same, as quoted at `clean-room/sensors.md:428`).
Which QUP engine the ADSP owns was not checked (**guess**: one of the
engines the AP DT leaves unused).

What exists today on 4.14 that matters for #132: `/vendor/etc/sensors/config`
is empty and sensors only work from the unit's old persist registry (206
files with per-unit factory calibration, `clean-room/sensors.md:326-340`).
`sensors.moto.so` (SAR, double tap through Android) is not installed.

## 3. SSC sensors on mainline

### 3.1 What is needed in the kernel (all #87 work, not sensor work)

Nothing sensor-specific; it is the ADSP bring-up in
[sm6125-adsp.md](sm6125-adsp.md): `qcom,sm6125-adsp-pas` in
`qcom_q6v5_pas.c` (sm6115 data fits, section 2 there), smp2p and glink
nodes, and a `qcom,fastrpc` node with the non-secure domain. QRTR comes
with the glink edge (the SSC is reachable at node 5 port 14 today,
`clean-room/sensors.md:184-197`).

### 3.2 hexagonrpcd, libssc, iio-sensor-proxy: status

- **hexagonrpc / hexagonrpcd** (linux-msm, GPL-3.0,
  <https://github.com/linux-msm/hexagonrpc>): userspace FastRPC listener.
  Sensors mode attaches to the sensors PD and serves a file tree given with
  `-R` (default `/usr/share/qcom`): `sensors/config`, `sensors/registry`,
  `sensors/sns_reg.conf`, `socinfo`, plus `acdb`/`dsp`. The README says to
  populate these from the device's Android firmware. It names no SoC list
  and does not mention SM6125 (fetched 2026-12-01).
- **libssc** (Dylan Van Assche) + **iio-sensor-proxy** libssc backend
  (merged 2026-02-08,
  <https://gitlab.freedesktop.org/hadess/iio-sensor-proxy/-/merge_requests/381>).
  postmarketOS ships it for sdm845
  (<https://gitlab.com/postmarketOS/pmaports/-/merge_requests/4050>), and a
  Fairphone 4 (SM7225) setup starts `hexagonrpcd-adsp-sensorspd`. I found no
  report of it on any SM6125 phone and no mainline ADSP for SM6125, so
  **unproven here**; the SSC protocol is the same service we already talk
  to on 4.14, so it should work once the ADSP boots (**guess**, rated
  likely).
- **No kernel driver.** There is no mainline "SSC over QMI" IIO driver;
  userspace does it over `AF_QIPCRTR`. (Linaro/Konrad work I know of
  concerns the remoteproc/fastrpc side, not an SSC driver; not re-verified.)
- Honest unknown: whether the sensors PD on SM6125 loads under mainline's
  non-secure fastrpc domain. 4.14 opens `/dev/adsprpc-smd-secure`
  (`clean-room/sensors.md:174`, `sm6125-adsp.md:187-194`). **Answered
  (#156): it does, on `/dev/fastrpc-adsp`; section 0.**

### 3.3 Files needed

From the doha firmware/vendor image (all already in
`~/android/doha-24.0/vendor/motorola/`):
- `sns_reg_config` -> hexagonrpcd's `sensors/sns_reg.conf`. It reads
  `/sys/devices/soc0` attributes `hw_platform`, `platform_subtype(_id)`,
  `platform_version`, `soc_id`, `revision`; mainline `socinfo` lacks
  several (`clean-room/sensors.md:421-423`), so the tree needs a shim or a
  patched conf (**risk**: wrong platform means the registry picks a wrong
  config).
- `config-doha/*.json` (79 files) -> `sensors/config`. This is what
  `init.amogus.sh` should bind-mount and does not (#132 item 1).
- The persist registry (`/mnt/vendor/persist/sensors/registry/registry`):
  keep the unit's own; it holds factory calibration. A backup of the test
  unit's is in `~/doha/backup-20261110-<test-unit>/`.
- The ADSP firmware (`adsp.mdt/.bNN`) itself.

### 3.4 Android side

Option A (recommended): keep the existing HIDL 2.0 multi-HAL with
`sensors.ssc.so` (Qualcomm sub-HAL over libssc/libsnsapi). Its run-time
needs are QRTR sockets, persist files and binder
(`clean-room/sensors.md:163-176`), so it should run unchanged on a mainline
kernel. Replace `adsprpcd sensorspd` with a hexagonrpcd built for Android
(small C, GPL; meson or a simple Android.bp port, **guess** a day or two).
Drop `sensors.qti`. Caveat: HIDL sensors 2.0 vs the AIDL v3 mentioned at
`ANDROID-USERSPACE.md:48`; the 24.0 tree still ships the 2.0 multi-HAL and
the ISensors 2.0 manifest, so this works as today.

Option B: a libssc-based HAL (new AIDL sensors HAL on libssc). Open source,
but libssc only knows accel, gyro, mag, light, proximity and rotation vector
and has no Motorola `mot_*` or Qualcomm algorithm messages
(`clean-room/sensors.md:422`). Large effort, loses sensors; only worth it
if the closed `sensors.ssc.so` ever stops working. I am not aware of an
existing Android libssc HAL (**guess**: none).

Option C (IIO HAL, the old plan): only useful for AP-side sensors, see 4.
AOSP has the generic AIDL sensors HAL and a multi-HAL framework
(`hardware/interfaces/sensors/`); whether it ships an IIO sub-HAL in the
24.0 tree was not checked (**guess**: no). It would be a second sub-HAL in
`hals.conf`, next to `sensors.ssc.so`.

## 4. AP-side sensors on mainline

| Sensor | Mainline driver | DT node needed | Verdict |
|---|---|---|---|
| ToF | `drivers/iio/proximity/vl53l0x-i2c.c` (`st,vl53l0x`) or `vl53l1x-i2c.c` (`st,vl53l1x`) | `compatible`, `reg = <0x29>`, `reset-gpios` (xshut, gpio57), `vdd-supply` (gpio70 is VANA; model as a GPIO regulator), `interrupts` gpio58 | Works with DT only once the part is known. Chip ID read over I2C (`i2c-1`, `0x29`) settles VL53L0 vs VL53L1 (#132 item 3). Both drivers exist in the mainline tree here. `vl53l0x-i2c` does support the interrupt (`vl53l0x_configure_irq()`, `vl53l0x_threaded_irq()`, `vdd_supply`, `reset_gpio`). Drafted as `mainline/patches-draft/0248` (`proximity@29` in `&i2c3`, XSHUT 57, INT 58, VANA 70 as a `regulator-fixed`); it validates against `st,vl53l0x.yaml`. The I2C chip-id read (VL53L0 vs L1, step 1 of the table above) is the only phone step left. |
| SX933x SAR | none. Mainline has `sx9310`, `sx9324`, `sx9360`, `sx9500` (`drivers/iio/proximity/sx_common.*`). The SX933x family uses 32-bit registers at `0x4xxx`/`0x8xxx` (see the init table at `trinket-doha-sensor-overlay.dtsi:57-120`), which is a different map | new `semtech,sx933x` node (downstream: `Semtech,sx933x`) | **Not on `sx_common` as it is** (checked 2026-12-24, #226): `struct sx_common_reg_default` is `u8 reg; u8 def;` (`sx_common.h:27-28`) and `sx_common_probe()` takes the front end's regmap as is, which is 8-bit register / 8-bit value in `sx9310`, `sx9324` and `sx9360`. The SX933x has 16-bit register addresses (`0x4000`, `0x4004`, `0x4054`, `0x8020`, ... in `include/linux/input/sx933x.h`) and 32-bit big-endian values, so it needs either a standalone IIO driver or a reviewed change to `sx_common` (wider register defaults and regmap config) that would touch four other drivers. Drafted as a standalone driver: `mainline/patches-draft/0251`. Port of `sx933x_sar.c` (**guess**: ~1 week; large vendor init table in DT, tuned per phone). Needed only for SAR backoff in the modem (`vendor.ril.radio.sar_sensor_distance`, `clean-room/sensors.md:448`). Low priority. **Web check, 2026-12-24 (backlog 977): no upstream or posted-for-review SX933x IIO driver found.** Searched lore.kernel.org / patchwork (lore's search page returned 403 to the fetch tool, so via web search only), "sx933x", "sx9330", "sx9335": only the sx_common series for SX9324/SX9360 ([v10, Jan 2022](https://lore.kernel.org/all/20220101203817.290512-1-gwendal@chromium.org/T/)) and an unmerged 2018 sx932x patch ([spinics msg41206](https://www.spinics.net/lists/linux-iio/msg41206.html), SX9320/21/24, Enrico Granata, one reply from Jonathan Cameron). Only a downstream port exists: `sx9330.c` in a Samsung S10 kernel fork ([omnipha PR 254](https://github.com/omnipha/linux-samsung-s10-exynos9820/pull/254), merged 2026-12-05, 16/32-bit big-endian regmap, PH0/PH1 channels, threshold events; no upstream submission mentioned), which could serve as a reference for the register map ([SX9330 datasheet Rev 8](https://www.mouser.com/pdfDocs/SX9330_Final_DS_Rev8_0810211.pdf)). So a port would be a new standalone `sx933x.c` plus binding (not a `sx_common` front end, see above): the downstream `sx933x_sar.c` is 1428 lines, of which the init table in `trinket-doha-sensor-overlay.dtsi:57-140` is 83 register/value pairs (`Semtech,reg-num = <83>`; an earlier version of this row said about 64); estimate stays ~1 week. Android side: the `sar` sensor type is consumed only for SAR power back-off (section 2, row "SAR / capsense"), so nothing user-visible needs it. |
| Double tap | touch controller driver (FocalTech/Himax/Novatek variants) | in the touch DT | Belongs to the touch port (`TOUCH-*`), not here; LineageOS uses `/sys/class/sensors/dt-gesture/enable` today (`clean-room/sensors.md:355`). |
| SSC chips if the SSC were skipped | `st_lsm6dsx` (LSM6DSO), `mmc5633.c` (MMC5603-family), `ltr501`/`tsl2772`/`tsl2591` for similar light parts; none matches LTR2568 or TSL2540 exactly (**guess**, not checked per ID) | would need DT nodes | Not possible anyway: the bus belongs to the ADSP. |

## 5. Plan, effort, risk

| Step | Work | Effort | Risk | Testable without the phone / later |
|---|---|---|---|---|
| 1 | Settle ToF part (I2C chip-id read) and fix 4.14 side (#132 item 3) | small | low (read-only I2C) | needs phone; later |
| 2 | Fix #132 items 1 and 2 on 4.14 (bind mount, `sensors.moto.so`), because the mainline file tree reuses the same config | small-medium | low | 4.14 test build |
| 3 | Assemble the hexagonrpcd file tree (`sns_reg.conf`, `config/`, registry) in a script from the vendor tree and a persist copy; check `sns_reg_config` against mainline `soc0` attributes | small | low | **host only**: build hexagonrpcd, run it against nothing, review tree layout against the man page |
| 4 | Build hexagonrpcd and libssc for aarch64 (and Android); unit-test libssc message parsing with recorded traffic | small | low | host/emulation; recorded QMI traces would need one phone session (**guess**) |
| 5 | ADSP bring-up in the kernel (sm6125-adsp.md) | large | medium: wrong smp2p/memory = ADSP crash, no hard brick since it is `fastboot boot` from RAM | first on `fastboot boot` of a mainline image |
| 6 | Start hexagonrpcd, check `qrtr-lookup` shows service 400, run `libssc`/`iio-sensor-proxy` | medium | low | postmarketOS-style console first |
| 7 | Android: multi-HAL + `sensors.ssc.so` + Android hexagonrpcd, check `dumpsys sensorservice` shows the same 47 sensors with the same handles | medium | medium (handles must match across HAL restarts) | after step 6 |
| 8 | ToF driver node, then SX933x driver | small / medium | low | after I2C bus works |

Biggest risks: (a) the sensors PD may refuse the mainline fastrpc domain or
the soc0 attributes, so the registry is not loaded; (b) calibration lives in
persist, so a unit without a valid registry may show no sensors (already a
4.14 risk, #132); (c) nobody has published SM6125 ADSP bring-up (checked in
sm6125-adsp.md), so the first SM6125 ADSP boot is ours.

Testable later without risk: host-side steps 3 and 4; `fastboot boot` of
mainline images (RAM only, nothing flashed, per CLAUDE.md the only
permitted test on the borrowed Himax unit).

## 6. First concrete step

Write a host script (`tools/`, no phone needed) that builds the hexagonrpcd
file tree from `~/android/doha-24.0/vendor/motorola/amogus_doha/proprietary/vendor/etc/sensors/`
(`sns_reg_config` -> `sensors/sns_reg.conf`, `config-doha/` ->
`sensors/config/`) plus the persist backup's registry, and diff the
`sns_reg.conf` soc0 keys against what mainline `socinfo` exposes. That
settles the file-format questions with no kernel and no phone.

**Status (2026-12-01):** the script exists:
`mainline/sensors/make-hexagonrpcd-tree.sh` (see `mainline/sensors/README.md`).
It builds the tree (290 files) and shows mainline `socinfo` lacks
`hw_platform`, `platform_subtype(_id)` and `platform_version` in sysfs.

**Status (2026-12-04, #156):** steps 3-6 of section 5 are done (section
0); the SSC lists its sensors on mainline. Next: a consumer (libssc /
iio-sensor-proxy on Linux, or `sensors.ssc.so` with an Android
hexagonrpcd, section 3.4), and serving each phone's own persist
registry read-write.

## 7. Sources

- doha 4.14 DTS: `trinket-doha-sensor-overlay.dtsi`, `trinket-doha-camera-overlay.dtsi`,
  `trinket-moto-common-overlay-base.dtsi`, `trinket.dtsi:2421` (all under
  `~/android/doha-kernel/arch/arm64/boot/dts/qcom/`); `drivers/misc/sx933x/`.
- Vendor config: `vendor/motorola/amogus_doha/proprietary/vendor/etc/sensors/config-doha/`,
  `vendor/motorola/amogus/proprietary/vendor/etc/sensors/{hals.conf,sns_reg_config}`.
- [`../clean-room/sensors.md`](../clean-room/sensors.md), [`sm6125-adsp.md`](sm6125-adsp.md),
  [`SM6125-STATUS.md`](SM6125-STATUS.md) (lines 40, 84), issue #132.
- hexagonrpc: <https://github.com/linux-msm/hexagonrpc>
- iio-sensor-proxy libssc: <https://gitlab.freedesktop.org/hadess/iio-sensor-proxy/-/merge_requests/381>
- postmarketOS SDM845 SSC: <https://gitlab.com/postmarketOS/pmaports/-/merge_requests/4050>
- Mainline IIO: `~/android/doha-mainline-kernel/drivers/iio/{proximity,light,imu/st_lsm6dsx,magnetometer}`

### S6 results (p1215e, 2026-12-15, phone on desk flat, no SIM)

Image p1215e (master with the sensors HAL), `test-boot.sh run ... s6-225 super`, adb root, logs in `~/doha/mainline/logs/s6-225/`. Checks that need no human; the figure-eight and S7 stay open.

- **1. sensorservice:** `Total 7 h/w sensors, 7 running`: lsm6dso accel / gyro / gyro uncalibrated (STMicro, 26 to 416 Hz, FIFO 208), mmc5603x mag / mag uncalibrated (memsic, 5 to 100 Hz, no batching), tsl2540 light (ams AG, on-change), ltr2568 proximity (Lite-On, on-change, wake-up). Plus the AOSP fusion sensors. As expected.
- **2. HAL dump** (`android.hardware.sensors.ISensors/default`): `SSC up node 5 port 14, session 1, counter 19200000 Hz`, all 7 streams `found 1` (accel, gyro, mag, ambient_light, proximity, gyro_cal, mag_cal), per-sensor `ts ticks`.
- **3. Values flat on the desk.** HAL level (accel, through auto-rotate's listener, the only client the image has): about (0.06, -0.06, 9.82) m/s2, event `ts` within about 40 ms of arrival (compared with `/proc/uptime` and the dump's wall clock; coarse). One outlier z=7.50 right at screen wake. SSC level with `ssc-stream` (own client, 100 events each): accel mean (0.052, -0.038, 9.863), gyro mean (0.027, -0.005, -0.003) rad/s, light 6.9 lux (dim room), proximity `near=0 raw=1019` (far), mag mean magnitude 445 uT (uncalibrated; far above Earth's field, so a magnet or steel nearby, or an uncalibrated bias; not judged without the figure eight). The SSC tick counter runs 58.7 s ahead of CLOCK_BOOTTIME, and the HAL's offset (-58741427098 ns) absorbs that.
  **Not checked:** the HAL's proximity far value (5) and light/gyro/mag through the HAL: no client turns them on (no sensor test app, `cmd sensorservice` can't stream, adaptive brightness did not register the light sensor). Needs a test app or S7.
- **4. ADSP stop/start with accel active:** `echo stop > remoteproc1/state` returned at once, state `offline`; the HAL logged `SSC gone (ADSP restart?): closing streams`, hexagonrpcd logged `Broken pipe` and exited (0), the wrapper logged `waiting for the ADSP again`. `echo start` brought it to `running`, a new hexagonrpcd (pid 3044) started, the HAL found the SUIDs again about 13 s later (new session 2 and offset), re-enabled accel on its own (`accel: on, rate 26.0 Hz`) and events flowed (ts advancing). No hang, no wedge. The guess in the S3 notes (hexagonrpcd exits by itself) holds.
  Side findings: after the restart hexagonrpcd warns it cannot open `registry/file2`, `hw_radio` and `sns_reg_version` for writing (persist registry is read-only and not complete; harmless so far). `doha_hexagonrpcd` is denied `execute_no_trans` on `vendor_toolbox_exec` (the wrapper script runs toybox applets).
- **5. avc denials** (`hal_sensors|hexagonrpcd|sensors`), one unique line in the whole run (35 denials in total in the log, all others from other domains): `scontext=u:r:doha_hexagonrpcd:s0 tcontext=u:object_r:vendor_toolbox_exec:s0 tclass=file perm=execute_no_trans` (permissive). Nothing for `hal_sensors_doha` or `doha_sensors_prep`.
- **Return:** `debug.doha.return 1`, back on LineageOS slot A; userdata was already erased by the run (`device_provisioned=0`), so `device_provisioning_mobile_data 0` and `svc data disable` were set; no SIM, no `ni{MOBILE ... CONNECTED`, no rmnet address.

Left: mag figure-eight and `mag_cal` bias (human), HAL-level light/proximity/gyro/mag values (needs a client), S7 (rotation, compass, proximity wake from suspend, light), sepolicy rule for toybox exec before enforcing.

### Proximity (#225, #224, #268; image p1219c, 2026-12-16)

What the sources show, and what they do not.

- **The sensor and the HAL.** The LTR2568 (Lite-On) is listed by
  `dumpsys sensorservice` as an on-change, wake-up sensor. The HAL logs
  `proximity: on, on-change 0.0 Hz, batch 0 us, wakeup` each time a client
  turns it on. Logs: `~/doha/mainline/logs/p1219c/s1`, `s4`, `s6`.
- **Who uses it.** After the first screen-on, SystemUI
  (`ThresholdSensorImpl`) is registered for it. It is the first client the
  image has had, so these are the first proximity events that came through
  the HAL and not only through `ssc-stream`.
- **Values at the HAL are always 0.00.** Every proximity event in those
  dumps is `0.00, 0.00, 0.00` (1 event in `s1`, 5 in `s4`, 3 in `s6`),
  at the moments the screen turned on, and the first one arrives within
  5 ms of the HAL enabling the sensor. The HAL reports near as 0 and far
  as 5 (cm). So the HAL reported "near" each time. But on the desk, with
  nothing over the sensor, `ssc-stream` read far (`near=0 raw=1019`,
  S6 of #225). The logs do not say whether the sensor was covered at those
  moments, and the far value of 5 has not been seen at the HAL yet.
  **Open:** whether the HAL maps the SSC's near flag correctly (mind that
  the SSC's field is called `near` and holds 0 for far), or the sensor was
  really covered. `ssc-stream` and the HAL's output for the same moment,
  with the phone in the open air, settle it.
- **During a call: nothing recorded.** The call logs of p1219c
  (`call-watch.txt`, `call3.txt`, `earpiece-watch.txt`) have no proximity
  line, and no test with the sensor covered in a call is recorded. Whether the screen goes
  off at the ear and wakes up again has not been seen.
- **What to expect.** From the dialer's code (comment on #224): it turns
  the screen off through a proximity wake lock, and only on the earpiece
  route. With the earpiece the default (branch `callux-224`, HAL patch
  0006) that should apply to every call. Not run.
- **Test without a call:** `adb shell cmd power set-prox acquire`, cover
  and uncover the sensor, then `cmd power set-prox release`. The screen
  should go off when covered. Then a real call at the ear, which also
  needs the wake-up path: the sensor's socket holds a wakeup source
  (`EPOLLWAKEUP`) so a covered or uncovered sensor wakes the phone from
  suspend; that has not been tested either.

### ADSP crash at every suspend (#256, 2026-12-17)

With hexagonrpcd running, every suspend attempt crashed the audio DSP:

```
PDM: service 'sensor_process' crash: 'EX:sensor_process:0x1:frpc_dsp:0xd2:PC=0xb2035ff4'
```

- **Cause.** hexagonrpcd always has one FastRPC call waiting in the DSP. The
  freezer interrupts it, and the driver then sent the call a second time. The
  same crash is in p1215b's log, at all four suspends; nobody noticed.
- **Without suspend:** `kill -STOP $(pidof hexagonrpcd); sleep 1; kill -CONT
  $(pidof hexagonrpcd)` crashed it 5 of 5 times on p1221c.
- **Fix.** Kernel patches 0129-0135 (0129-0134 are upstream in v7.4 and drop on the move, KERNEL-74-MOVE.md; 0135 stays): the fix merged upstream as
  `28b1f55cba43` with its follow-up `d2aa638ce218`, their prerequisites, and
  one patch of ours (0135) for a known regression: upstream frees buffers the
  DSP may still use when it restarts. Ours leaks them instead, once per DSP
  restart; drop it when upstream has its own fix.
- **Result.** p1221d: ten times STOP/CONT without a crash, with USB in.
- What a DSP restart does to sound, and how that froze the phone: AUDIO.md,
  "After an ADSP restart".

## 8. Adaptive brightness (#225, 2026-12-26; desk work, not built or run)

**What the regular build uses.** Its `dumpsys display` (bug report of
2026-11-15) shows `SimpleMappingStrategy` with lux 0, 10, 30, 60, 100,
150, 210, 255 and brightness 10, 20, 40, 70, 110, 160, 200, 255 (of
255). Those are `device/qcom/common`'s arrays
(`FrameworksResCommon_Sys`, a product overlay, which wins over the vendor
ones). Motorola's 19 lux levels and 20 nits values
(`device/motorola/amogus`, also `DEVICE_PACKAGE_OVERLAYS`) are not used,
so the mainline overlay copies the two arrays only.

**Backlight mapping**, brightness `f` = (setting - 1) / 254, panel level
of 4095:

- LineageOS: the composer writes `int(f * 254 + 1)` to a 0..255 sysfs
  node (`display_builtin.cpp`), the 4.14 driver scales it by 4095/255
  (`sde_connector.c`; `bl-min-level` 1, `bl-max-level` 4095).
- Mainline: drm_hwcomposer writes `41 + 4054 * f`.

| Setting | 2 | 10 (0 lux) | 20 | 40 | 70 | 110 | 160 | 200 | 255 |
|---|---|---|---|---|---|---|---|---|---|
| LineageOS | 32 (or 16, float rounding) | 160 | 321 | 642 | 1124 | 1766 | 2569 | 3211 | 4095 |
| Mainline | 57 | 185 | 344 | 663 | 1142 | 1781 | 2579 | 3217 | 4095 |

So the same curve gives the same light, at most 25 levels more. The
measured light matched too (#285). The dimmed state is
`config_screenBrightnessDimFloat` 0.05 on both builds (LineageOS's
integer `Dim=3` is not used): level 244 on mainline. Setting 2 and 3 are
level 57 and 73, above LineageOS's own minimum, and 41 (brightness 0) was
not black (0.4 lux on paper, #285). Himax panel: not measured.

**Lux.** Same TSL2540, same ADSP code and the phone's own persist
registry (per-unit calibration, read only); our HAL passes `data[0]`
(lux) through unchanged. Not compared side by side with the regular
build. The sensor is on-change: the framework keeps using the last value,
and switches the sensor off with the screen (the HAL then disables the SSC
stream). How often the SSC reports changes is not measured;
`mainline/android/brightness-check.sh` checks that it follows a hand.
