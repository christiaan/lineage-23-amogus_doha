# Google apps on mainline

Two ways:

1. **Sideload MindTheGapps from mainline's recovery**, as on the regular build
   (#1093). Needs an image made after p1261. Works on the test unit
   (p1262, 2027-01-01): Play services and the Play Store run, 452 MB stays free on
   product. No Google account was added.
2. A private image with the Google apps built in (`GAPPS=1`, #1041), below.

## Sideloading MindTheGapps (#1093)

**For the user**, with the package for Android 17, arm64
([release](https://github.com/MindTheGapps/17.0.0-arm64/releases)):

1. Sideload the mainline zip. When it is done, **don't start Android**.
2. In recovery: "Advanced", "Reboot to recovery". Needed every time: before it, recovery
   still has the old layout of the slot, or is LineageOS's recovery of
   slot A, and the Google apps would end up in the wrong place.
3. "Apply update", "Apply from ADB", `adb sideload MindTheGapps-17.0.0-arm64-*.zip`.
   Recovery can't verify its signature: answer Yes, as on the regular build.
4. "Reboot system now".

**Google apps must be there at the first start.** Added to an Android that has
already run without them, they don't get their permissions: that needs
"Format data" (**erases everything**).

**An update removes the Google apps: do steps 1 to 4 again after every update,
before Android starts.** Otherwise Android starts without
them on a `/data` that expects them: crashes, and apps that lose permissions or
their account. If that happened: recovery, sideload the Google apps after all; if it
doesn't recover, "Format data". `install-slotb.sh update` restarts straight
into Android, so don't use it on a phone with sideloaded Google apps. It can't
see that they are there.

### Why an update removes them, and what would prevent it

Our zip writes the whole super. The regular build's updates are A/B: after writing the
other slot, `backuptool_ab.sh` runs the scripts in `/system/addon.d`, and
MindTheGapps' own script copies its files to the new slot. Our update runs in
recovery and overwrites the slot it came from, so it would have to:

- copy about 735 MB from `product` and `system_ext` to memory first (the phone has
  3.6 GB) and keep it there through the whole write; lost power then means no
  Google apps;
- after the write, map the partitions again from the new layout. Recovery
  has no command for that (`dmctl` isn't in it);
- copy everything back with owners, modes and SELinux labels.

That isn't small or safe, so it isn't done. A real A/B package
("Later" in #1093) gets it from LineageOS for free.

### What the installer needs, and where it comes from

Read from its source
([vendor_gapps](https://github.com/MindTheGapps/vendor_gapps) `68db0aa2`,
`build/meta/com/google/android/update-binary`); [source], not run:

| The installer | Mainline |
|---|---|
| mounts system, product, system_ext read-write | **was the problem: erofs.** Now ext4 |
| free space (below), removes its own optional apps when short | reserved in `BoardConfig.mk`, checked by `container-build.sh` |
| lines with `system`, `product`, `system_ext` in column 1 of `/etc/recovery.fstab` | our `fstab.doha`; it takes the last line of each, which is fine |
| `ro.boot.dynamic_partitions=true`, then `/dev/block/mapper/<name><slot>` | set; recovery maps the slot before a package like this runs |
| `ro.boot.slot_suffix` | `_b` from the command line |
| `blockdev --setrw` on the mapped partitions | works only because LineageOS's recovery maps them writable, which it does in `userdebug` builds (`fs_mgr_dm_linear.cpp`). **A `user` build would break this** |
| arm64, SDK 37 in `system/build.prop`, about 1.1 GB in `/tmp` | yes |
| `chcon` to `system_file` | the `recovery` domain is permissive |
| no deduplicated blocks | `BOARD_EXT4_SHARE_DUP_BLOCKS` isn't set; checked by the build |
| no dm-verity | AVB is off, `vbmeta_b` is LineageOS's with verification off |

`system` stays read-only while Android runs. After the Google apps are in, the
partitions no longer equal our images; only `boot_b` and a fresh install can be
compared by hash.

### Space

Reserves from LineageOS's own file (`BoardConfigReservedSize.mk`), with the smaller value for
`product`. Estimated from the files in p1261; the next build prints the real
numbers (`check_space`):

| | content | reserve | MindTheGapps 17.0.0 needs |
|---|---|---|---|
| product | 496 MB | 1188 MB | 725 MB |
| system_ext | 456 MB | 94 MB | 31 MB |
| system | 1136 MB | 94 MB | 11 MB |
| vendor (erofs) | 160 MB | - | - |

(The needs include the installer's 10.5 MB margin per partition, and leave out the
large Google app that it only installs on a Pixel Tablet.) With file system
overhead that is about 3.69 GB of the 3.85 GB group, so about
0.17 GB is left. If a later image doesn't fit, the build fails; then lower the
reserve of `product`.

### Why it was erofs

No recorded reason. The first skeleton (`e0a75142`, #158) set all
four partitions to erofs, AOSP's usual choice, and no document explains it. The
price of ext4: no compression, so 2.1 GB of files instead of 1.3 GB,
and an install that also writes the free space (about 3.7 GB instead of 1.4 GB).
Whether apps start slower or faster was not measured.

# A private image with Google apps built in (#1041)

Many messenger apps need Google's push service (FCM, part of Play services) to deliver
messages while the phone sleeps. This was made when mainline had no
recovery; `GAPPS=1` builds MindTheGapps into the images.

**Never publish such an image**, or pass it on: Google's apps may not be
redistributed. The output directory ends in `-gapps` and holds
`DO-NOT-PUBLISH.txt`; the image has `ro.vendor.doha.gapps=1`. No Google file
goes into git.

**Fallback only** (owner, 2026-12-30): messages are tested without Google apps first.
Use this if they come too late that way.

Status (2026-12-30): desk work only. Nothing here has been built or booted.

## Package

MindTheGapps 17.0.0 arm64, the package the
[LineageOS wiki](https://wiki.lineageos.org/gapps/) links for LineageOS 24:

- Release [MindTheGapps-17.0.0-arm64-20261127_104311](https://github.com/MindTheGapps/17.0.0-arm64/releases/tag/MindTheGapps-17.0.0-arm64-20261127_104311),
  zip sha256 `3e4cbb79d9b5caf74ebbbfaacf2097a59c48ad9432eaeff4c879842fda3bbd75`
  (matches the published `.sha256sum`).
- Built from [vendor_gapps](https://github.com/MindTheGapps/vendor_gapps)
  commit `68db0aa20f6f5304f1c0689f447a9f76842f9f5d`, pinned in
  `mainline/userspace/pins.txt`. The build uses that repository's makefiles.
  Checked once: its 40 prebuilt blobs (split files included) equal the files in
  the release zip. The four overlay APKs are built from source.

To move to a newer release, change the pin to the commit its release notes
name.

Play services is an APEX (`com.google.android.gmssystem`) in Android 17. The
kernel has what it and its updates need (erofs, loop, dm-verity, fs-verity).
The privapp permission lists come with the package
(`ro.control_privapp_permissions=enforce`, so a missing one stops the boot). No
sepolicy is added: the platform policy already has the domains for Play
services, and SELinux stays enforcing. Look for `avc:` lines in the test.

Size: about 0.75 GB of files are added to 2.25 GB of images, in a 3.85 GB
dynamic partition group, so there is room. Such an image gets no reserve: that
wouldn't fit, and the Google apps are already in.

## Build

Add `GAPPS=1` to the usual `build.sh` command, for `sync` and for `build`:

    ANDROID=1 mainline/build.sh config kernel   # as always
    GAPPS=1 ADB_KEY=$HOME/.android/adbkey.pub SELINUX_NO_RETURN=1 \
      CMDLINE_EXTRA='msm.separate_gpu_kms=1 androidboot.slot_suffix=_b' \
      mainline/android/build.sh all

`CMDLINE_EXTRA` and `SELINUX_NO_RETURN=1` are what a persistent install needs
(`SLOT-SWITCH-252.md`); keep whatever else your install build uses. The first
`sync` fetches the pinned commit (all architectures, about 1 GB) into
`~/android/mindthegapps-src.git`. A gapps build, and the first build after one,
runs `installclean`, so that no Google file stays behind in a later image; the
build fails if one does, or if a privileged app, permission list, the
Play services package or the overlay is missing.

## Phone test (test unit)

Install with `mainline/android/install-slotb.sh --go` (the full install, which
erases userdata: Google apps added over an existing `/data` don't get their
permissions). `update` refuses a `-gapps` image unless `GAPPS_INSTALLED=1` says
that slot B already runs one. Right after the boot, check the SIM before anything
else (CLAUDE.md: `settings put global device_provisioning_mobile_data 0`,
`settings put global mobile_data 0` with a paid SIM; `svc data disable` does
nothing while no SIM is in).

| Step | PASS | FAIL |
|---|---|---|
| 1. Boot; `getenforce`; `pidof com.google.android.gms.persistent`; `dmesg` and `logcat` for `avc:` with `gms`/`gsf`/`vending` | boots to setup, `Enforcing`, Play services has a PID and keeps it for 5 min, no crash dialogs | boot loop (look for `privapp` in logcat), no PID or restarts, denials |
| 2. Account sign-in (**the owner does this**) | signed in, Play Store opens | sign-in refused |
| 3. Install a messenger app, set it up (owner), Wi-Fi on; `dumpsys activity service com.google.android.gms/.gcm.GcmService` | shows a connected FCM server | no connection |
| 4. Unplug USB and charger, screen off, wait 30 min, send a message from another phone, don't touch the phone; time it | notification within 1 minute of sending | later, or only after waking the phone |
| 5. Same after 60 min, and with mobile data (the data-plan SIM only) | within 1 minute | later |

If step 2 says the device isn't Play Protect certified: a custom ROM's user can
register the phone's GSF ID at <https://www.google.com/android/uncertified/>
([LineageOS on this](https://lineageos.org/Google-Play-Certification/)). That
needs the account, so it is the owner's step. A factory reset gives a new ID.

For steps 4 and 5 also record whether the phone was suspended
(`/sys/power/suspend_stats/success` before and after) and what woke it.

## Open risks

- **Push may not wake a sleeping phone, with or without Google apps.** On
  Wi-Fi the only wake pattern of an image is AOSP's `wowlan_triggers=magic_pkt`
  (the extra patterns are `doha-adbwifi`'s, test builds only; SLEEP.md), so an
  incoming TCP packet is not expected to wake the phone from s2idle. On mobile
  data, waking on incoming data is untested. If step 4 fails, this comes first.
  A test with `doha-adbwifi` armed doesn't count: it changes the triggers.
- Google's setup wizard replaces the plain first-boot flow and hasn't run on
  this hardware.
- Play services updates itself from the Play Store, so its version on the phone
  moves away from the pinned one.
- No report of push problems specific to LineageOS 24 was found (one
  web search; that is no proof).
