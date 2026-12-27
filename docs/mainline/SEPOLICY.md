# Host-side SELinux policy check (Refs #231, backlog item 232)

The mainline image's sepolicy (`mainline/android/device/motorola/amogus_doha_mainline/sepolicy/`,
`vendor/` and `system_ext/private/`) is normally compiled only by an Android build (Soong).
This page records a way to compile and neverallow-check it on the host in a couple of
minutes, without a build or a container. Result dated 2026-12-22.

## 1. Host tools (built from the AOSP sources, `external/selinux`)

Read-only source: `~/android/doha-24.0/external/selinux`. Copy `libsepol`, `checkpolicy`,
`secilc` to a scratch dir and build there. `flex` and `bison` are not on the host: link them
from `prebuilts/build-tools/linux-x86/bin` onto `PATH`. AOSP's `-Werror` trips on
`cil/src/android.c` (unused function) with the host gcc, so override `CFLAGS` with `-Wno-error`.

```
S=~/android/doha-24.0/external/selinux; B=$SCRATCH/selinux-build
mkdir -p $B $SCRATCH/bin; cp -r $S/{libsepol,checkpolicy,secilc} $B/
ln -sf ~/android/doha-24.0/prebuilts/build-tools/linux-x86/bin/{flex,bison} $SCRATCH/bin/
export PATH=$SCRATCH/bin:$PATH; cd $B
make -C libsepol -j8 CFLAGS="-O2 -Wall -Wno-error"
make -C checkpolicy checkpolicy LIBSEPOLA=$B/libsepol/src/libsepol.a \
     CFLAGS="-O2 -Wno-error -fno-strict-aliasing -I$B/libsepol/include"
# secilc wants <sepol/cil/cil.h>: fake an include dir
mkdir -p inc/sepol; ln -s $B/libsepol/cil/include/cil inc/sepol/cil
make -C secilc secilc CFLAGS="-O2 -I$B/libsepol/include -I$B/inc" LDFLAGS="-L$B/libsepol/src"
```

Built: `checkpolicy` (policy version 33, reports `-V 33`), `secilc` (passes its own
`test/policy.cil`). `sepolicy-analyze` is not in `external/selinux` (it is `system/sepolicy/tools`,
needs libsepol headers plus Soong libs) and was not built.

## 2. Compile and neverallow check

`mainline/tests/sepolicy-hostcheck.sh <checkout> <outdir>` does what Soong's `se_policy_conf`
does for a monolithic policy: `m4` over the files in `policyConfOrder`
(`system/sepolicy/build/soong/policy.go`), per file type taking system/sepolicy `public`,
`private`, our `system_ext/private`, system/sepolicy `vendor`, then our `vendor/`, with the
same `-D` macros as Soong (userdebug, full treble, mls 1/1024, arm64, board API 202604), then
`checkpolicy -M -c 30` (which also checks every neverallow/neverallowxperm).

```
PATH=$B/checkpolicy:$PATH mainline/tests/sepolicy-hostcheck.sh ~/doha_android out
```

Caveats, honestly: this is the monolithic `policy.conf` form, not the split
plat/system_ext/vendor CIL that ships (`secilc` with the versioned mapping files), so Treble
public/private boundary violations (vendor using a non-public type) and the `treble_sepolicy_tests`
are **not** checked. The monolithic form is stricter for neverallows (it sees all rules at once)
and detects typos, unknown types/classes/permissions, and syntax. The `RELEASE_*` build flags
are guessed: all true except `RELEASE_TELEPHONY_MODULE` and
`RELEASE_SEPOLICY_RESTRICT_KERNEL_KEYRING_SEARCH` (all-false does not compile: private policy
references types only declared with `RELEASE_AVF_ENABLE_EARLY_VM`). `file_contexts`,
`property_contexts`, `service_contexts` are not compiled (no `checkfc`/`libselinux` built);
the types they name were checked by grep against the `type`/`attribute` declarations in
`policy.conf` (see below). Not tested on hardware.

## 3. Results (2026-12-22)

| Tree | m4 | checkpolicy -M -c 30 | neverallow failures |
|---|---|---|---|
| master `085c2ff` (includes f69f702; `4bbd3a2` gave the same) | ok | ok, `policy.bin` written | 0 |
| PR #445 branch `avc-rest-231` (`d289eee`: new `vendor/storage.te` allowxperm lines, `system_ext/private/mediaprovider_app.te`) | ok | ok | 0 |

Only message in both: `WARNING 'omitting avrule with no permission set'` for AOSP's own
`vendor/hal_vm_capabilities_default.te:10` (not ours).

Negative control: appending `allow untrusted_app self:capability sys_admin;` to the generated
`policy.conf` makes `checkpolicy` fail with `neverallow on line 600 of private/app.te ...
violated`, so neverallows are really enforced in this run.

Context files: every `u:object_r:<type>` in our `vendor/file_contexts`, `property_contexts`,
`service_contexts` and `genfs_contexts` is a declared type (no MISSING). Label regex syntax and
path coverage were not checked.

## 4. Second review batch for enforcing (2026-12-24, Refs #231, backlog 934)

23 `.te` files (the 24 of the backlog item; `hal_audio_default` and the rest all in `sepolicy/vendor`,
plus `mediaprovider_app.te` and `storaged.te` in `system_ext/private`). Evidence: the p1226 boots
(`~/doha/mainline/logs/p1226-{r1dry,r2,ssr1}`: logcat, dmesg, `avc.txt`). Their only
`avc: denied` lines are from `shell` (`dmesg` syslog_read, `ip` searching `net_data_file`): the
adb test commands, not our domains. So no rule below was missing in p1226; "no denial" does not
show that a rule is used, only that nothing is missing. "Needed" cites the comment's denial or
the code path.

| File | Verdict | Basis |
|---|---|---|
| `doha_camera.te` | needed | `modprobe`-style loader: `module_load`, `sys_module`, `kernel:key search` (module signature), sysfs/`camss` switch and the attempt marker in `doha_camera_data_file` all follow `doha-camera` (#239). The `sysfs:dir` and `device:dir` reads are broad but only for path traversal/stat; unclear if narrower labels exist for every parent, left |
| `hal_light_default.te` | needed | notification LED `sysfs_leds`; backlight probe is a `dontaudit` on purpose (72 denials in p1222d) |
| `hal_nfc_default.te` | needed | `nfc_vendor_data_file` create (init.doha.rc dir), `nfc` search (15 denials p1222d); the new service type is required, main() aborts without it |
| `doha_audio_init.te` | needed | scripts read all remoteproc names, write only `sysfs_remoteproc_adsp`; tinymix on the audio node |
| `hal_sensors_doha.te` | needed; one unclear | qrtr, wake lock, `block_suspend`, memfd from system_server are code paths of the HAL. `get_prop(vendor_default_prop)` is wide (any vendor_default prop): a `vendor_doha_sensors_prop` type would be narrower, unclear whether worth a property_contexts entry |
| `doha_wifi_hal.te` | needed | `iw` over nl80211, `SIOCGIFINDEX` already `allowxperm`-limited |
| `hal_usb_gadget_default.te` | needed | props, typec/udc reads; the `sysfs_batteryinfo:dir search` is a deliberate silent miss |
| `mediaprovider_app.te` | needed | 492 getattr denials on NTFS junctions (p1222e-p302), getattr only |
| `hal_bootctl_default.te` | needed | GPT writes; the neverallow keeps all other domains off the disk |
| `hal_radio_open.te` | needed | rtnetlink for rmnet links (#229); found by reading, `nlmsg` check on new kernels |
| `device.te` | needed | type declarations only |
| `hal_vibrator_default.te` | needed, already narrow | `allowxperm` limited to 3 ioctls; `input_device` rw is the price of no per-node label |
| `mediacodec.te` | needed | app memfd for the buffer pool (error 14 without), excludes `isolated_app`, same as AOSP mediaswcodec |
| `kernel.te` | needed | firmware_load; the `dontaudit` lines only hide kdevtmpfs noise |
| `doha_btaddr.te` | **narrowed** | `getattr setopt` removed: `doha_btaddr.c` only does socket/bind/write/read (commit in this PR). Checked against the source and checkpolicy only: the p1226 runs still had the old rule. Confirm on the next image: `doha_btaddr` exits 0 in logcat and no `avc.*doha_btaddr` in dmesg |
| `hal_fingerprint_default.te` | kept (noise only) | dontaudit of the `build_bootimage_prop` read (2 per start, HAL works without) |
| `hal_gnss_open.te` | needed | qrtr socket, plus the binder and service access that `hal_server_domain(hal_gnss_open, hal_gnss)` grants |
| `hal_usb_default.te` | unclear | `r_dir_file(sysfs_batteryinfo)` also lets the HAL read battery files; it only needs to look for `power_supply/usb/usb_type`, which doesn't exist here. `allow dir r_dir_perms` alone would do on this kernel, but the HAL would then fail on a supply that does exist: not changed without a test on a phone with a `usb` supply |
| `hal_audio_default.te` | needed | wake lock denied on p1221a during a call |
| `storaged.te` | needed | eMMC counters in `sysfs_devices_block`; read only |
| `hal_wifi_default.te` | needed | libwifi_hal rtnetlink `nlmsg_read`, version prop |
| `hal_keymint_default.te` | needed | `serialno_prop` read for the attestation device ID |
| `hal_bluetooth_default.te` | needed | `rfkill_device` rw to unblock hci0 (#182) |

No web search was needed: nothing behaved unexpectedly. Not checked: the split CIL build (Treble
public/private boundary), see section 2. `ONLY=sepolicy bash mainline/tests/run-host-tests.sh`
passes (checkpolicy built in `~/android/doha-selinux-host`).
