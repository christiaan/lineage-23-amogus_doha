# doha on mainline Linux: Wi-Fi (WCN3950, ath10k snoc)

Ticket #151, part of #87. In the Android product the modem and with
it `wlan0` come up since M7b (#184, `MODEM.md` "Android"); Wi-Fi in
Android (HAL, supplicant, scans) since M7c (#186, section "Android"
below). Needs the modem (#150, `MODEM.md`): on
SM6125 the WLAN firmware runs in the modem as a protection domain and
talks to the host over QMI (WLFW, QRTR service 69); the WLAN core's
copy engines sit at 0xc800000 and are driven by `ath10k_snoc`.

## Result

Tested 2026-12-04 on `<test-unit>` (XT2019-1, no SIM), `fastboot boot`
only; every run took its 180 s and rebooted into LineageOS by itself.
Logs in `~/doha/mainline/logs/hw/` (`boot10-151a` ... `boot10-151f`):

| image | change | result |
|---|---|---|
| `151a` | first try | modem XPU violation once ath10k sent the board data, ~160 modem crash/recovery loops |
| `151b` | patch 0039 (MSA hyp-assigned) | `wlan0` registers; the WLAN firmware crashes at interface up |
| `151c` | 151b with `ATH10K_DEBUG` and the WMI debug mask (diagnostic only) | last command before the crash: `WMI_PDEV_SET_QUIET_MODE` |
| `151d` | patch 0040 (no quiet mode) | interface up, passive scan: 2 BSSes |
| `151e` | active scan (wildcard SSID) | interface up, scan done in 3 s, 2 BSSes |
| `151f` | after the review fixes (log filter, time budget, counts, cooling states) | scan done in 3 s, 3 BSSes (2412 MHz: 2, 2437 MHz: 1), strongest -81 dBm |

```
ath10k_snoc c800000.wifi: qmi chip_id 0x120 chip_family 0x4007 board_id 0xff soc_id 0x40670000
ath10k_snoc c800000.wifi: qmi fw_version 0x302e01d3 fw_build_timestamp 2021-07-28 22:56 fw_build_id QC_IMAGE_VERSION_STRING=WLAN.HL.3.0.2-00467-...
ath10k_snoc c800000.wifi: firmware ver  api 5 features wowlan,mgmt-tx-by-reference,non-bmi crc32 b3d4b790
ath10k_snoc c800000.wifi: htt-ver 3.79 wmi-op 4 htt-op 3 cal file max-sta 32 raw 0 hwcrypto 1
doha5: wifi: wlan0 up (SIOCSIFFLAGS IFF_UP), errno 0
doha5: wifi: scan 1: done (0) after 3 s
doha5: wifi: scan results: 2 BSS(es): 2 at 2.4 GHz, 0 at 5 GHz, 0 at 6 GHz; 0 hidden; strongest -80 dBm
doha5: wifi: channels (MHz:BSSes) 2412:2
```

- `wlan0` exists about 4.5 s after the modem start (ath10k probes
  the firmware once at registration), so it's there when the init
  looks, 10 s after the start.
- **The scan matches LineageOS.** Right after the run, LineageOS on the
  same spot listed 3 BSSes: 2 on 2412 MHz too (-76/-77 dBm) and
  one on 5520 MHz. Mainline doesn't scan 5520 MHz: with no regulatory
  database and `ath` mapping the empty EEPROM regdomain to US without
  DFS, only 5180-5320 and 5745-5845 MHz are enabled.
- No modem crash, no `PDM:` line, no XPU fault in 151d-151f; after
  each run LineageOS reports the baseband as before.
- The MAC address is random at every boot (`invalid MAC address;
  choosing random`): on Android, cnss-daemon asks the modem (DMS) for
  it, and that failed on LineageOS too. Fine for a scan.
- `chan info: invalid frequency 0 (idx 41 out of bounds)` twice per
  scan: the firmware sends a channel info event without a frequency;
  only survey data is affected.
- `cfg80211: failed to load regulatory.db`: none in the initramfs.

Not done: association (needs wpa_supplicant and credentials, kept out
of these images on purpose), a stable MAC address, DFS channels,
regulatory.db.

## Which chip and which files

- **The chip is a WCN3950** (as for Bluetooth, `BLUETOOTH.md`): WLFW
  reports `chip_id 0x120 chip_family 0x4007 board_id 0xff soc_id
  0x40670000`; the same values are in the downstream driver's
  `/sys/kernel/debug/icnss/stats` on LineageOS. ath10k has no separate
  WCN3950 entry: `qcom,wcn3990-wifi` covers the family, as on the
  QRB2210 RB1 (also a WCN3950).
- **WLAN firmware**: Motorola's `wlanmdsp.mbn` from the modem
  partition (`WLAN.HL.3.0.2-00467`), served to the modem by tqftpserv
  since #150. It must match the modem firmware, so linux-firmware's
  `wlanmdsp.mbn` (HL.2.0 for SDM845, HL.3.3.7 for QCM2290) isn't used.
- **`firmware-5.bin`**: for this family it holds no code, only the
  WMI/HTT interface versions and feature flags. linux-firmware's
  generic `ath10k/WCN3990/hw1.0/firmware-5.bin` (WMI TLV, HTT TLV,
  features WOWLAN, MGMT_TX_BY_REF, NON_BMI), as the SM6115 boards use.
  The `qcm2290/` variant adds SINGLE_CHAN_INFO_PER_CHANNEL, which only
  changes how channel survey events are paired; not needed for a scan.
  Staged from the host's `/lib/firmware` (`LINUX_FIRMWARE`).
- **`board-2.bin`**: ath10k downloads the board data itself (QMI BDF
  download), as Motorola's `cnss-daemon_moto` does on Android. The
  daemon picks `bdwlan_<ro.boot.device>_<...>.bin` from the modem
  partition; its table maps `doha` to `ipa` (internal PA), so
  `bdwlan_doha_ipa.bin`. The four doha files (`_ipa`, `_Argentina`,
  `_Brazil`, `_India`) are byte-identical, so the region of a unit
  makes no difference. `stage-firmware.sh` wraps it with
  `ath10k-board2.py` under the name ath10k looks for first:
  `bus=snoc,qmi-board-id=ff,qmi-chip-id=120,variant=Motorola_doha`
  (`qcom,calibration-variant` in the doha DT). The partition also
  holds the board files of other trinket phones (`rav`, `sofia*`,
  `bdwlan.<board id>`), which aren't used.
  Since #1091 the Android image has no `board-2.bin`: `board.bin` is a link to
  `bdwlan_doha_ipa.bin` on the phone's own modem partition. ath10k takes that
  when there is no `board-2.bin`, and sends the same bytes (`FIRMWARE.md`).

## Changes

- **Patch 0039** (`sm6125.dtsi`): drop `qcom,msa-fixed-perm` from the
  Wi-Fi node. With it, ath10k leaves the 2 MiB MSA region
  (`wlan_msa_mem`, 0x53300000) with HLOS; on doha the boot firmware
  doesn't hand it to the modem (it does on SM6115), so the modem died
  with `EX:kernel:0x0:modem_sec_xpu_I:0x19c` (an XPU violation) right
  after ath10k sent the board data, and again on each of ~160
  recoveries until the reboot (`boot10-151a`). The downstream trinket
  node has no `qcom,hyp_disabled`, i.e. icnss hyp-assigns the region
  to MSS_MSA, WLAN and WLAN_CE itself; without the property ath10k
  does the same.
- `config-doha.fragment`: `CFG80211`, `MAC80211`, `ATH10K`,
  `ATH10K_SNOC` built in (`=m` in defconfig; the init loads no
  modules).
- `stage-firmware.sh` (`FW_WIFI=1`, default with `FW_MODEM=1`):
  `ath10k/WCN3990/hw1.0/firmware-5.bin` and `board-2.bin`, above.
  Like all staged firmware, never in git.
- `init.c`, `wifi_up()` after the modem start: waits up to 30 s for
  `wlan0`, sets it up with `SIOCSIFFLAGS` (that starts the WLAN
  firmware), runs one nl80211 scan (`TRIGGER_SCAN`, waits for
  `NEW_SCAN_RESULTS` on the `scan` group, then `GET_SCAN`) and takes
  the interface down again. It reports counts only: BSSes per band,
  hidden SSIDs, the strongest signal and BSSes per channel; never an
  SSID or BSSID (the neighbours'). It configures no network and the
  image holds no credentials, so it can't associate. No `iw`: the
  init speaks nl80211 itself, so there's no libnl to build. The scan
  carries one wildcard SSID, so it's active (probe requests on the
  channels that allow it), like `iw scan`; without it nl80211 scans
  passively (151d).
- **Patch 0040** (`ath10k/thermal.c`): `ath10k_thermal_set_throttling()`
  returns early on WCN3990-family chips. At every interface up
  `ath10k_start()` sends `WMI_PDEV_SET_QUIET_MODE` (period 100,
  duration 0, disabled), and this firmware died 12 ms later with
  `EX:wlan_process:0x1:WLAN RT:0x208f:PC=0xb0006480`; the modem
  restarted the WLAN PD and the vdev create failed with -108. A
  OnePlus 7T (SM8150, WCN3990, WLAN.HL.3.2.0.c2) shows the same crash
  on quiet mode ("ath10k: skip quiet mode for WCN3990 to prevent
  firmware crash", ath10k list, April 2026). Its cooling device now
  offers no throttle states (max 0), so the thermal core doesn't count
  on throttling that can't happen. This covers every WCN3990-family
  chip; firmware that handles quiet mode can't be told apart.

## Variant safety

Tested on one unit (`<test-unit>`, XT2019-1). The modem, and with it
Wi-Fi, only starts on the phone whose EFS is in the image (serial
check, `MODEM.md`), so other units haven't run any of this. The board name depends
on the chip id the firmware reports: a G8 Plus with another WCN39xx
revision would find no board data and ath10k would stop there (no
Wi-Fi, nothing worse). The board file itself is the same for every
doha region (above). The MSA fix is SoC-level (downstream trinket.dtsi).

In the Android product (M7c) nothing Wi-Fi-specific is per unit: the
HAL, supplicant and regulatory database are generic, the modem reads
each phone's own EFS (`MODEM.md` "Android"), and the board data is the
same for every region. Untested on other units.

**Never publish a `boot10-151*` image:** like `boot9-150*`, the
ramdisk holds the test unit's EFS (IMEI, calibration).

## Android (M7c, #186)

Wi-Fi in the mainline Android product (`mainline/android/`,
ANDROID-USERSPACE.md section 19), on top of the modem under Android
init (M7b, `MODEM.md` "Android").

Tested 2026-12-05 on `<test-unit>` (XT2019-1, no SIM), builds
`m7c-186b` and `m7c-186c` (review fixes: the HAL waits for `wlan0`;
kernel unchanged from M5, `Image.gz` `f2f0ebde...`), unattended:
`test-boot.sh run ... super`, then after `sys.boot_completed`
`test-boot.sh wifi <run>` (runs `m7c-186b-run1..3`, `m7c-186c-run1`;
2, 1, 1 and 2 off/on cycles). Logs in
`~/doha/mainline/logs/m7c-186*/wifi.txt`. From `m7c-186c-run1`:

```
55.5 s  ath10k_snoc c800000.wifi: htt-ver 3.79 ...    (wlan0 registered)
56.1 s  doha-wifi-hal: wlan0 present (waited 11 s), starting the Wi-Fi HAL
        android.hardware.wifi-service: Wifi HAL started, Adding interface handle for wlan0
96   s  sys.boot_completed=1, "Wi-Fi is enabled"
set-wifi-enabled disabled: reached after 670 ms
set-wifi-enabled enabled: reached after 1429 ms
scan results: 3 BSS(es): 2 at 2.4 GHz, 1 at 5 GHz, 0 at 6 GHz; 3 fresh (age < 15 s); strongest -71 dBm
channels (MHz:BSSes) 5520:1 2412:2
kernel's own BSS list (iw scan dump): 3
```

- **Wi-Fi comes on at boot** (LineageOS's `def_wifi_on`, through the
  setup wizard) and with `cmd wifi set-wifi-enabled enabled` in
  1.3-1.7 s; off (state `disabled`, not just `disabling`) in 0.4-0.7 s.
  `cmd wifi status` can't tell `disabling` from `disabled`, so
  `wifi-check.sh` reads the state from `dumpsys wifi`; the first
  `m7c-186b` runs went by `cmd wifi status` and measured ~0.25 s, the
  start of `disabling`. `dumpsys wifi`: "Wi-Fi is enabled", client
  mode on `wlan0`, supplicant feature set (WPA3-SAE, OWE, DPP, ...).
- **Scans work through the framework**: `cmd wifi start-scan` then
  `list-scan-results` gave 3 BSSes (once 5, two more on 2437 MHz, one
  hidden), all fresh (age < 15 s), the same 3 the 4.14
  LineageOS sees on this spot (WIFI.md "Result"), **including the
  5520 MHz DFS channel** that the test init couldn't scan without a
  regulatory database. `iw reg get`: `country US: DFS-FCC` for the
  global domain and phy0, i.e. regulatory.db loaded and ath10k's hint
  (empty EEPROM regdomain mapped to US) applied; no "failed to load
  regulatory.db" line any more. The framework has no country code
  (`get-country-code` null: no SIM, no location source), so US stays.
- **Stable**: eight off/on cycles over the four runs, each with a
  fresh scan; the HAL kept its pid from boot to the end (~5 min), wpa_supplicant is
  a oneshot that exits with status 0 at each off and restarts at each
  on, as on any Android. No crash-buffer entry, no tombstone, no
  service killed by a signal, no WLAN firmware or modem crash.
- **MAC address** (#188, fixed by patch 0059): without it ath10k picks
  a random address at each boot (`invalid MAC address; choosing random`)
  and the framework stores that as the factory MAC
  (`wifi_sta_factory_mac_address`, read from the wiphy). Motorola's
  bootloader puts the phone's own addresses on the command line
  (`androidboot.wifimacaddr=<wlan0>,<second>`, ro.boot.wifimacaddr) and
  doesn't touch the DT, so patch 0059 parses the first one from
  `/chosen/bootargs` in `ath10k_core_probe_fw()` when
  `device_get_mac_address()` found none (a DT `local-mac-address` or NVMEM
  cell still wins). Every phone gets its own address from its own
  bootloader, nothing is hard-coded, and a missing or malformed argument
  falls back to the random one. Tried first and dropped: `ip link set
  wlan0 address` in `doha-wifi-hal` works for wlan0 but not for the
  wiphy's permanent address, which is what the framework stores as the
  factory MAC (stayed random). Checked on the test unit (build `w188c`,
  after a `/data` wipe): kernel log "using the MAC address from the
  bootloader's command line", wiphy and wlan0 `==` the bootloader's
  first address (`addr_assign_type` 0, permanent), the framework's
  factory MAC `==` the wiphy's, scans find networks and three Wi-Fi
  off/on cycles each scan again. Not tested on other units; the second
  address of the property is unused (no second interface). Android
  randomizes the MAC of each connection anyway (`MacRandomizationSetting
  = 2`). `wifi-check.sh` prints the verdicts only.
- **No neighbour data in the logs**: `wifi-check.sh` looks for every
  scanned BSSID and SSID in logcat and dmesg. Only the platform's
  `PasspointManager` debug line ("ANQP entry not found for:
  <BSSID>:...", 5-11 lines per run) holds one; `test-boot.sh` now drops
  it from every logcat it saves (and masks every MAC address there), and
  the saved `logcat.txt` files of these runs (taken at ~60 s, before the
  first scan) had none. The check runs at the end over the patterns of
  every scan of the run, and also over its own report (lines that would
  match are left out of it). The boot's own supplicant start (`-dd`
  until the framework lowers its level) was still in the buffer when
  the checks ran at ~100 s and showed no match.
- Noise, harmless: `setSuspendModeEnabled failed` from the supplicant
  at each screen change (a Qualcomm/Broadcom private driver command;
  our stub driver library has none), `Failed to get chip capabilities
  from legacy HAL: NOT_SUPPORTED` and `Failed to set DFS flag` from the
  goldfish legacy HAL, and ath10k's `chan info: invalid frequency 0`
  twice per scan (see "Result").

First build `m7c-186a` had the HAL but no wpa_supplicant rc: the
supplicant's init rc is only installed with
`WIFI_HIDL_UNIFIED_SUPPLICANT_SERVICE_RC_ENTRY := true` (the 4.14
product gets it from `device/motorola/common`). Without it
system_server's Wi-Fi thread waited forever for `ISupplicant/default`
and `cmd wifi` refused every command ("boot is not complete").

Not done (owner checks and follow-ups):
- **Connecting to a network**: failed at first (every station vdev
  start refused); fixed by patch 0058, see "Connecting (#190)" below.
- Hotspot and Wi-Fi Direct were done later (#255, see "Wi-Fi Direct
  (#255)" below; data inside a group and a second phone on the hotspot
  are still untested); Passpoint (feature not declared), suspend with Wi-Fi on (the
  product still holds a wake lock), SELinux (permissive).
- SELinux: policy written in #231 (ANDROID-USERSPACE.md section 24), not
  tested enforcing.

Owner check (connect): on the phone, Settings > Network & internet >
Internet, pick a network and type its password on the phone (never
over adb, and not into any file); check that it connects and a web
page loads; then "Forget" the network if it shouldn't stay. Tell the
agent only whether it connected, the band (2.4/5 GHz) and roughly how
fast pages load, not the network name.


### How it works

- **Wi-Fi HAL**: AOSP's AIDL `android.hardware.wifi-service`
  (`/vendor/bin/hw`, service `vendor.wifi_hal_legacy`, class hal),
  the same package the 4.14 product ships. Its vendor part, the
  "legacy HAL" `libwifi-hal.so`, is picked by `BOARD_WLAN_DEVICE`:
  unset it is `libwifi-hal-fallback`, whose init returns
  NOT_SUPPORTED, so `IWifi.start()` would always fail; Qualcomm's
  `qcwcn` speaks qcacld's `cld80211` vendor commands, which ath10k
  doesn't have. `BOARD_WLAN_DEVICE := emulator` links goldfish's
  `libwifi-hal-emu` (`device/generic/goldfish/wifi/wifi_hal`, ~1300
  lines), as Cuttlefish does: it lists `wlan0` (and `wlan1`) if
  `/sys/class/net/<name>` exists when Wi-Fi is started, reads link
  stats over rtnetlink and answers the rest with stubs (feature set 0,
  country code accepted and ignored, valid channels 2.4 GHz only for
  soft AP, packet filter (APF) kept in memory only). Nothing in it is
  specific to mac80211_hwsim. Scans and connections don't go through
  it: wificond (system) scans over nl80211, wpa_supplicant connects.
  `container-build.sh` checks that `libwifi-hal.so` carries the goldfish
  code (a stale Soong config would link the fallback silently).
- **The HAL waits for `wlan0`**: goldfish's legacy HAL lists the
  interfaces that exist when Wi-Fi is started and never looks again,
  and `wlan0` only appears once the modem's WLAN firmware is up. On a
  phone whose modem came up later than the framework's boot-time
  enable, Wi-Fi would fail until toggled. `rootdir/wifi/doha-wifi.rc`
  (`/vendor/etc/init/doha-wifi.rc`, parsed after the HAL's own rc in the
  same directory) redefines `vendor.wifi_hal_legacy` with `override`,
  `disabled`, and starts it when `doha-wifi-hal` is done: that waits up
  to 90 s for `/sys/class/net/wlan0` and logs one line to the kernel log.
  (Until #231 the script `exec`ed the HAL; the platform's SELinux rules
  let only init start one.) Meanwhile the framework waits for `IWifi`. Without
  `wlan0` after 90 s (no modem) the HAL starts anyway.
- **wpa_supplicant** and **hostapd** from `external/wpa_supplicant_8`
  (`/vendor/bin/hw`, started on demand through their AIDL `interface`
  lines), driver NL80211, no private driver library (stub;
  `BOARD_WPA_SUPPLICANT_DRIVER`, `BOARD_HOSTAPD_DRIVER`,
  `WPA_SUPPLICANT_VERSION` in BoardConfig.mk). Config: AOSP's template
  as `/vendor/etc/wifi/wpa_supplicant.conf` (copied to
  `/data/vendor/wifi/wpa/` on first start) and our
  `wpa_supplicant_overlay.conf` (`disable_scan_offload=1`; `p2p_disabled=1`
  was removed for #255). `init.doha.rc` makes
  `/data/vendor/wifi/wpa{,/sockets}`; hostapd's rc makes its own.
- **Features**: `android.hardware.wifi` only. Without it SystemServer
  doesn't start the Wi-Fi service at all. `wifi.direct` since #255 (see
  "Wi-Fi Direct (#255)" below; discovery and group formation with a peer
  tested in p255d) and no
  `wifi.passpoint` (needs a Passpoint network to test). The HAL's
  default interface combinations (STA + P2P, or AP) are left as they are.
- **Regulatory database**: `regulatory.db` and `regulatory.db.p7s` from
  upstream wireless-regdb, fetched by `mainline/firmware/fetch-regdb.sh`
  at `build.sh sync` time (release `2026.09.03` from
  `mirrors.edge.kernel.org/pub/software/network/wireless-regdb/`,
  sha256 pinned from that directory's signed `sha256sums.asc`, cached
  in `~/android/wireless-regdb`). Open data (ISC licence), not from the
  phone. The kernel has `CFG80211_REQUIRE_SIGNED_REGDB` with its
  built-in keys; this release is signed by wens, whose certificate is
  in `net/wireless/certs/` (checked with `openssl smime -verify` against
  the tarball's `wens.x509.pem` too). cfg80211 asks for the file once,
  at its `late_initcall` (~1 s), and if that fails it keeps the world
  domain until `iw reg reload`; so it goes into the ramdisk's
  `/lib/firmware` (like the Bluetooth firmware) and, for a reload, into
  `/vendor/firmware`. `stage-firmware.sh` takes it with `REGDB_DIR`.
- **Test**: `test-boot.sh wifi <run> [cycles]` pushes
  `mainline/android/wifi-check.sh` and runs it on the phone as root
  (output `wifi.txt`). It prints counts and yes/no verdicts only: no
  SSID, no BSSID and none of the phone's MAC addresses (those are
  compared on the phone), and it checks that no scanned BSSID or SSID
  appears in logcat or dmesg. It configures no network.

### Wi-Fi test scripts: bounds and exit codes (#255, #254, 2026-12-24)

- PR 833/834: every `cmd wifi`, `dumpsys wifi` and `settings` call in
  `wifi-guard.sh`, `wifi-check.sh`, `wifi-connect-check.sh` and
  `wifi-key-check.sh` runs under `timeout -k 2` (`DOHA_WG_TMO`, 10 s). A hang
  prints INCONCLUSIVE (rc 3), later calls are skipped, and it is never a pass.
  The Wi-Fi restore is read back; a failed one prints NOT RESTORED and exits 4.
- Exit code precedence is 4 > 1 > 3 > 0 (`wifi-guard.sh`,
  `wifi-connect-check.sh`, `wifi-key-check.sh`). In the last two (`bad()`), a
  FAIL recorded before a hang stays rc 1 and a FAIL recorded after a hang counts
  as 3, because it can be the hang's own consequence. `test-boot.sh wifi` passes the script's rc through and maps
  its outer timeout (124/137) to rc 4 when NOT RESTORED was printed.
- An unreadable or hung `settings get global adb_wifi_enabled` is unknown:
  the TCP-adb refusal answers INCONCLUSIVE instead of treating it as off.
- PR 830: `wifi-ap/iface-guard.sh` is shared by `run-ap.sh` and `run-p2p.sh`
  (wireless interface, plain name, no LAN route); `p2p-action.sh` flushes only
  `$1` or `p2p-$1-*`, so it refuses a foreign interface.
- PR 816/835: `doha-adbwifi.sh` counts only sessions on wlan0's own address and
  drops port 5555 elsewhere; `DOHA_ADBWIFI_IDLE` that is text or over 5 digits
  falls back to 60 s, and IPv6 groups must be 1-4 hex digits.

## Connecting (#190)

**Fixed on 2026-12-11** by patch 0058 (`ath10k`: start WCN3990 station
vdevs after the BSS peer), kernel branch `wifi-190-fix`, test unit
<test-unit>. Until then Wi-Fi scanned but never connected (owner check
2026-12-05): wpa_supplicant logged "SME: Authentication request to
the driver failed" and the kernel "vdev-start-response reports status
error: -1 (unknown)" and "failed to start vdev 0 ... -22".

### What was wrong

- **Only station vdevs fail.** On the same firmware a monitor vdev
  (`iw ... type monitor`, 2412 and 5180 MHz) and an AP vdev (`cmd wifi
  start-softap`, 2437 MHz 11ng-ht20) start without error. A station
  vdev fails in every phymode mac80211 tries: VHT80, HT40, HT20 and
  plain 11g on 2437 MHz (desktop test AP), VHT80 down to 11a on 5280 MHz
  (a home network). ath10k's warnings are rate-limited, so a log
  can look as if the last, legacy attempt worked: it didn't.
- **The order.** mac80211 assigns a station's channel context (ath10k
  starts the vdev there) before it adds the AP as a station (ath10k
  creates the peer there). qcacld, the vendor driver for this firmware,
  does it the other way round: `lim_process_mlm_post_join_suspend_link()`
  creates the BSS peer with `wma_add_bss_peer_sta()`, and only its
  callback switches the channel, i.e. sends the vdev start. This
  firmware (`WLAN.HL.3.0.2-00467`) refuses a station vdev start without
  that peer. ath11k has the same rule for its HL-family chips
  (`hw_params.vdev_start_delay`).
- **The fix**: `hw_params.start_sta_vdev_after_peer` (set for WCN3990):
  assigning a station's channel context only marks the start as
  pending, and `ath10k_sta_state()` starts the vdev right after it has
  created the BSS peer (not for TDLS peers). A context removed while the
  start is pending has nothing to stop.
- Other WCN3990-family firmware connects with ath10k's normal order
  (SDM845's HL.2.0 for years; SM8150's HL.3.2 per the ath10k list,
  March 2026). qcacld uses the peer-first order with all of them, so
  the flag covers the family; only doha's firmware has run it.
  Kernel bugzilla 217748 (Qualcomm RB1, QRB2210) shows the same chip
  (`chip_id 0x120 chip_family 0x4007 board_id 0xff soc_id 0x40670000`)
  working with ath10k's normal order on WLAN.HL.3.3.7, so the rule
  comes with the older HL.3.0.2 firmware, not with the WCN3950 itself.
  That bug's one complaint is our "chan info: invalid frequency 0 (idx
  41 out of bounds)" line; linux-firmware's `qcm2290/` firmware-5.bin
  answers it with SINGLE_CHAN_INFO_PER_CHANNEL (untested here; branch
  `wifi-190` can try it with `ath10k_core.fw_features_set=0x100000`).

Ruled out on the way (kernel branch `wifi-190`, test-only switches
under `/sys/module/ath10k_core/parameters/`, none made a difference):
the random MAC address (with the boot loader's address, #188, it
fails the same), the regulatory domain sent to the firmware
(`eeprom_rd`, `skip_pdev_regdomain`), the per-band tx/rx streams
qcacld sends at vdev create (`txrx_streams`), preferred streams in the
vdev start (`start_streams`), and the beacon interval and DTIM, which
ath10k sends as 0 for a station (`sta_bcn_fallback`; qcacld sends the
AP's). The fix itself was first tried as `sta_peer_first` there.

### Result (image `w190f`, kernel `Image.gz` sha256 `3e564849...`)

`wifi-connect-check.sh`, run `w190f-run1` (`~/doha/mainline/logs/`):

| check | result |
|---|---|
| home network after boot | connected, 5280 MHz VHT80 NSS 1, rx 130 Mbit/s (VHT-MCS 3), validated by Android's connectivity check |
| Wi-Fi off/on, 3 cycles | reconnected after 6, 6 and 8 s, VHT80 each time |
| desktop test AP (open, 2437 MHz HT20) | DHCP address after 12 s, ping to the host 5/5, rx MCS 3 |
| soft AP (`cmd wifi start-softap`) | still starts and stops |
| vdev start errors | 0 |

`https://example.com` in the browser got as far as the TLS lock in the
address bar, but the page area stayed black: a WebView drawing
problem, not Wi-Fi (Android's own HTTP check passed, and so did a
ping to 1.1.1.1).

Left over:
- ~~Each disconnect takes 3 s longer~~ ("failed to install key for
  vdev 0 peer ...: -110"): fixed by patch 0060, see "Disconnect delay
  (#206)" below.
- Only tested on this unit and one firmware version; patch 0058 changes
  nothing outside the WCN3990 family.

### How to test without anyone's password

- **Test AP on the build host**: `mainline/android/wifi-ap/run-ap.sh
  start` runs hostapd and dnsmasq in a `--net=host` container with
  `NET_ADMIN` (no sudo) on the host's otherwise unused Wi-Fi card
  (`IFACE`, default `wlp11s0`, a RTL8852BE): open network
  `doha190test`, 2437 MHz HT20, DHCP 192.168.190.10-50, host
  192.168.190.1. `run-ap.sh stop` removes it and puts the card back in
  managed mode (and does the same if the AP doesn't come up or on
  Ctrl-C). It refuses, for start and stop, an `IFACE` that isn't a plain
  wireless interface name or carries the host's default route (IPv4 or
  IPv6), and `stop` pulls no image. On the phone: `cmd wifi connect-network doha190test
  open`; ping the host with `ping -I wlan0` (Android doesn't route to a
  network without internet by default). A phone can't use its own soft
  AP for this: its station never hears its own beacons.
- **A saved network survives test kernels** if they are booted with
  plain `fastboot boot` (no `test-boot.sh run`, which erases
  userdata). The owner typed the password once on the phone; every
  later kernel reconnected by itself. Keep the screen on (`svc power
  stayon true`): with it off, Android barely scans and didn't rejoin
  within 2 minutes.
- **Kernel-only images**: to test a kernel against an existing
  product build, unpack its `boot.img` (`system/tools/mkbootimg/
  unpack_bootimg.py --format mkbootimg`) and repack it with the new
  `Image.gz` and DTB and the same arguments; `w190*` were c203a's
  ramdisk and command line with this kernel. The super images on slot
  B stay as they are.
- `mainline/android/wifi-connect-check.sh` (push it with `wifi-guard.sh`,
  which it sources, and run as root):
  auto-connect, off/on cycles, the test AP, a soft AP start and the
  kernel log, printing timings and link rates only (no SSID or
  address).
- The debug kernel (`ATH10K_DEBUG`, `ath10k_core.debug_mask=0x602832
  log_buf_len=8M`) logs every WMI command; its logs contain the owner's
  network name and the AP's address: keep them local
  (`~/doha/mainline/logs/w190d-*`).
- PR 568's country and MAC path on the host test AP (p1223m2-2,
  2026-12-23, enforcing image, no saved network): WPA2 AP
  (`run-ap.sh start wpa2.conf`) joined and `wifi-key-check.sh 3` (pushed with `wifi-guard.sh` and `wpa2.conf`) ran 3
  off/on cycles (link gone in <0.4 s, ping 3/3 each time, 0 "failed to
  install key", 0 "failed to remove key"); the framework did not
  rejoin the no-internet network by itself in 20 s, `connect-network`
  did (script's fallback; a second run on a saved network just waits).
  Open AP (`doha190test`): connected on 2437 MHz, ping 5/5, soft AP
  started and stopped. Logcat: 18 `CTRL-EVENT-REGDOM-CHANGE` lines, all
  `alpha2=NL` (`init=COUNTRY_IE` from the AP, plus `init=USER`), 0
  failures; `iw reg get` after connecting: `country NL: DFS-ETSI`.
  wpa_supplicant logs no `MACADDR` or "driver command" lines at this
  log level (0 of each), so the MAC path is shown only by the
  connects working, not by a log line. ath10k warn/fail lines 0,
  `WARNING:` 0, vdev-start errors 0. Logs `logs/p1223m2-2/wifi-*`.

## Disconnect delay (#206)

**Fixed on 2026-12-13** by patch 0060 (`ath10k`: complete pairwise key
removal on the WMI TLV event), kernel branch `wifi-206` (= `wifi-188`
+ 0060), test unit <test-unit>. Until then every disconnect stalled for
3 s and logged "failed to install key for vdev 0 peer <mac>: -110" and
mac80211's "failed to remove key (0, <mac>) from hardware (-110)". The
same message is reported for QCA6174 and QCA9379 on the ath10k list
(thread "ath10k 'failed to install key for vdev 0 peer <mac>: -110'",
2024-2025), where a shorter timeout or no wait at all were proposed and
a root cause was asked for.

### Cause

- **The order is fine.** With the WMI and HTT debug mask (`0x1a`, run
  `w206a-run1`) a disconnect goes: deauth, then mac80211 removes the
  station's keys while the peer and the vdev are still up. Only one
  removal reaches the firmware, the pairwise key (index 0); the peer
  delete, vdev down and vdev stop come only after the 3 s timeout.
- **The firmware answers, ath10k doesn't listen.**
  `WMI_VDEV_INSTALL_KEY_COMPLETE_EVENTID` for the removal (vdev 0,
  index 0, status 0) arrives ~10 ms after the command. ath10k only
  logged that event: `ath10k_install_key()` waits for
  `install_key_done`, which only the HTT security indication
  (`HTT_T2H_MSG_TYPE_SEC_IND`) completes. The firmware sends that when
  it sets a peer's security type, i.e. for each key install (seen for
  the pairwise and the group key at connect, each followed by the WMI
  event), but not for a pairwise removal, which ath10k sends as cipher
  NONE.
- **qcacld never removes keys.** In the 4.14 vendor driver
  (`~/android/doha-kernel/drivers/staging/qcacld-3.0`)
  `__wlan_hdd_cfg80211_del_key()` just returns 0, the crypto component
  registers no `delkey` tx op (`target_if_crypto.c` sets only
  `set_key`), and the peer delete drops the keys. For its installs it
  takes `WMI_VDEV_INSTALL_KEY_COMPLETE_EVENTID` as the answer
  (`target_if_crypto_install_key_comp_evt_handler()`), not the HTT
  indication. So the WMI event is the firmware's real acknowledgement,
  and a removal is a path the vendor driver never exercises.

### Fix

ath10k records the pairwise removal it is waiting for (vdev, key
index, peer address, under `data_lock`), and a new TLV handler for
the install key completion event completes `install_key_done` when the
event matches it. Key installs still wait for the HTT indication;
non-TLV firmware is unchanged (its event handler still only logs). The
group key removal is a re-install with random key bytes, which gets
its HTT indication as before. Not just a shorter timeout: the wait now
ends on the firmware's answer, ~10 ms after the command.

### Verification

WPA2 test AP on the host (`mainline/android/wifi-ap/run-ap.sh start
wpa2.conf`, network `doha206test`, 2437 MHz; an open network installs
no keys and can't show the bug) and `mainline/android/wifi-key-check.sh
<cycles>` on the phone (push it with `wifi-guard.sh` and `wifi-ap/wpa2.conf`;
the script deletes the pushed `wpa2.conf` from the phone at its end, so push
it again for each run). Kernel-only images: w188c's `boot.img`
repacked with the new `Image.gz` and DTB, super images of w188c on slot
B. Logs in `~/doha/mainline/logs/w206*-run1/` (MACs masked).

| run | kernel | cycles | key timeouts | link gone after off | wlan0 down |
|---|---|---|---|---|---|
| `w206base-run1` | w188c (master, no 0060) | 2 | 2 | 3.47, 3.37 s | 3.74, 3.59 s |
| `w206d-run1` | 0060 + `ATH10K_DEBUG` | 3 | 0 | 0.61, 0.64, 0.97 s | 0.80, 0.73, 1.22 s |
| `w206e-run1` | 0060 (Image.gz `c59819a8...`) | 4 | 0 | 0.36, 0.26, 0.42, 0.32 s | 0.58, 0.41, 0.61, 0.51 s |

In the debug run the kernel's deauth-to-vdev-stop time fell from 3.52 s
(`w206a-run1`) to 0.42-0.44 s. Each cycle reconnected (WPA2 4-way
handshake, DHCP, ping to the host 3/3); no ath10k warning, no kernel
`WARNING:`. Android doesn't rejoin the test network by itself after
Wi-Fi on (no internet there), with or without the patch, so the script
reconnects with `cmd wifi connect-network` after 20 s; the owner's
network (with internet) rejoins by itself (#190). Not tested: other
WCN3990-family firmware and QCA6174/QCA9379, which use the same TLV
event path.

## No auto-reconnect after a modem restart on the test AP (#328)

p1230's `ssr-check.sh go --wifi-race` proved 0243's wait path, but its
Wi-Fi check FAILed: no reconnect within 60 s, while a manual connect worked
at once. Not a Wi-Fi HAL fault: the saved test AP (`doha206test`, no
internet) failed validation after the earlier `cmd wifi connect-network`
(`WifiClientModeImpl: NETWORK_STATUS_UNWANTED_DISABLE_AUTOJOIN`, logcat
13:34:43), so its autojoin was off. After `svc wifi enable` the scan list
held the AP at -36 dBm and wpa_supplicant ran, but Android never selected
the network. Same cause as the `w206` note above. `ssr-check.sh` now waits
`SSR_JOIN_S` s (20) and then joins from `/data/local/tmp/wpa2.conf` like
`wifi-key-check.sh`. Not product behaviour: a network with internet rejoins
by itself (#190).

## adb over Wi-Fi from suspend (#220)

Goal: `adb connect <phone>:5555` works while the phone is suspended, so a
test phone needs no USB cable. Mainline ath10k has WoWLAN pattern wake
(`iw phy phyN wowlan`), but nothing in Android arms it. The pieces are
kernel patches 0075-0077 and the vendor helper `doha-adbwifi.sh` / `.rc`
(`mainline/android/device/motorola/amogus_doha_mainline/rootdir/test/`;
test builds only since #231, see ANDROID-USERSPACE.md section 24).

### Enable

As root: `setprop persist.vendor.doha.adbwifi 1` (kept across boots) and
`adb tcpip 5555` (adbd must listen on 5555). `setprop persist.vendor.doha.adbwifi 0`
disarms: init stops the helper and runs `doha-adbwifi.sh off`. The helper
only runs when the property is 1. It runs in the permissive `su` domain,
like `doha_timeout`, until it gets its own sepolicy.

### What the helper arms

Once wlan0 has an IPv4 address (re-armed when it changes), WoWLAN wakes on
(offsets are 802.3 frame offsets, ath10k converts them; full explanation in
the script header):

- disconnect (deauth/disassoc), so a missed group rekey doesn't strand the phone;
- `36+15:b3`: TCP destination port 5555 in IPv4 without options (SYNs and data);
- `12+08:06:-x6:00:01:-x16:<ip>`: ARP request for our address (no ARP offload);
- `12+88:8e`: EAPOL, the AP's group key handshake (no GTK rekey offload).

While `/proc/net/tcp*` shows an established socket on port 5555 **whose
local address is wlan0's current IPv4 or IPv6 address** (the IPv4-mapped form
in tcp6 included) it holds wakelock `adbwifi`, and releases it 60 s after the
last one is gone. A session over rmnet, USB or lo doesn't count (#254).

adbd listens on every interface, rmnet_data* (mobile data) included. While
the helper runs it therefore also installs chain `doha_adb` in filter INPUT
(iptables and ip6tables) that drops TCP port 5555 from every interface except
wlan0 and lo, re-checked every 10 s in case netd rebuilds the table, removed by
`... adbwifi 0`. No sepolicy was needed: the helper already runs in the
permissive `su` domain of the test product (never the release product). The
limit: it needs an `iptables`/`ip6tables` binary on the phone (netd's) and was
only tested on the host with stubs; without one the helper only logs
`no iptables` and the host-side no-mobile-data checks stay the guard. Adb over
a USB network function (ncm/rndis) on 5555 is dropped too.

### Kernel patches

- 0075: handle the HTC suspend NACK and the wakeup control messages (fast
  fail instead of a timeout);
- 0076: log the WoW wake reason at info level;
- 0077: keep the system awake 2 s after a WoW wake, long enough for the
  helper's 1 s poll to see the new connection and take the wakelock.

### Results (runs 5-7, #220 comments 10120-10147)

Early runs showed a wake storm. Cause: the host's adb server reconnecting
over and over, not the phone. Run 7: connect from sleep took 0.19 s, the
session was held, and the wakelock was released 60 s after disconnect.

### Limits

- No ARP/NS offload and no GTK rekey offload in mainline ath10k: ARP and
  EAPOL wakes are patterns, and every such frame wakes the phone.
- Since patch 0295 ath10k also wakes for any unicast to the phone, with or
  without this helper; see "Wi-Fi while the phone sleeps".
- The ARP and EAPOL patterns are armed but have not fired on hardware yet
  (run 7 skipped the ARP phase); only the adb port pattern is tested.
- The adb pattern is IPv4 only (IPv6 would be `56+15:b3`, not armed).
- Pending: the 10-minute idle check (suspend current and wake count over 10
  minutes with the helper armed and no host connected).
- Only tested on the XT2019-1 test unit (WCN3950 firmware).

### Wi-Fi after a modem restart (patch 0175, #328)

After a modem restart taken with Wi-Fi off, turning Wi-Fi on used to fail
with `failed to connect htt (-110)`: the firmware-ready event in state OFF
left the SNOC recovery and crash-flush flags set, so `hif_start()` never
re-enabled the copy-engine interrupts. Patch 0175 clears them, and on the
test unit Wi-Fi now comes up cleanly after such a restart (run H3b). This
does not fix the underlying problem in #328: the SoC resets when the modem
stops and starts, and only the first modem restart after a cold boot does
it. #328 is parked by the owner (2026-12-19) and stays open; the unproven
second ath10k patch (keeping the MSA assigned across a restart) is left on
the kernel branch `ssr-328` and not included here.

### WoW like the vendor driver (patches 0176-0177, #256, run C passed)

With doha-adbwifi armed on a home network, the WLAN firmware asserted
8 s into a suspend (`wlan_ps_sta_health_monitor_timeout`, image p1222a)
after three wakes for received action frames (WoW reason 38). Hypothesis
H1 (`~/doha/mainline/m5-orchestration/research/256-wowlan-assert.md`): the
firmware runs WoW in a configuration qcacld never gives it. Two patches
bring ath10k closer, for `ATH10K_HW_WCN3990` (our WCN3950 included) only:

- 0176: set `WMI_WOW_FLAG_SYSTEM_SUSPEND_WOW` (0x20) in `WOW_ENABLE`, as
  qcacld does for every system suspend;
- 0177: send `WMI_WOW_SET_ACTION_WAKE_UP_CMDID` (0x13011) for each
  connected STA at suspend with qcacld's system-suspend bitmap (spectrum,
  QoS, public, SA query, protected dual public, WNM, WMM, FST and VHT may
  wake; RRM, block ack and the rest are left to the firmware), and reset
  it at resume.

Both are checked against the 4.14 fw-api and qcacld sources (file:line in
the commit messages); the 0176 commit message still says "Untested on hardware
yet" (patch header line 30, checked 2026-12-23; the text is a patch edit, a
separate item), but run C below passed on the phone. Image
`p1219w-t7800-enforcing-adbkey` (kernel branch `wow-256`, p1222b's
ramdisk) is for the WoW sleep runs on a home network.

**Proposed header fix for 0176 and 0177 (not applied, desk 2026-12-23,
backlog 700).** Both patch files end their message body with the same line
(`0176...patch:30`, `0177...patch:51`): `Untested on hardware yet:
hypothesis H1 of #256.` Run C below passed with both patches
(`~/doha/mainline/logs/p1219w-c-sleep/`, 2026-12-19). Replace that line, in
each patch, with:

```
Tested on hardware: #256 run C (2026-12-19, 105 min unplugged on Wi-Fi,
34 suspends, no firmware assert); the same network asserted after
about 520 s of sleep without 0176/0177.
```

Nothing hashes the patch files: `grep -rn 0176 mainline/*.sh
mainline/kernel/*.sh mainline/tests/*.sh` finds no match, and
`mainline/kernel/patch-header-check.sh` checks headers, not the body. Places
to change with it: the two patch files; the commit messages of the same
patches on the kernel branch `wow-256` (a reword there rewrites its
hashes, so only do it with the next rebase of that branch); and the
`UPSTREAM-READINESS.md` rows for 0176 and 0177 only if their test column
should cite run C (the 0176 row cites #220 today). No pin file lists these
patches. The 0177 line is also "untested" only because it was written
together with 0176; run C covers both, so the same text applies.

#### Run C result (2026-12-19): PASS

Image `p1219w-t86400-enforcing-adbkey` (wow-256 patches 0176/0177 plus a
24 h timer), run `p1219w-c-sleep`: WoW on, Bluetooth off, a home
Wi-Fi, phone only (cable unplugged), `sleep-check.sh` from `sleep-256`
(3c6dd43). Logs: `~/doha/mainline/logs/p1219w-c-sleep/`.

- 19:36:35 to 21:22:01 (105 min): 34 suspends, 0 failed. Boottime advanced
  6695 s, monotonic 461 s (357 s at the start), so the phone was awake only
  about 104 s of the 105 min. Battery 85% at start and end.
- No `firmware crashed`, no `wlan_ps_sta_health_monitor_timeout`, no modem
  SSR in either dmesg. Wi-Fi was still connected with a DHCP address at
  the end. The same network on p1222a (no patch) asserted after about 520 s
  of sleep, so 0176/0177 fix the assert (H1 holds).
- Wake reasons over the run (dmesg-now.txt, 47 wakes): 36
  `WOW_REASON_UNSPECIFIED (-1)`, 8 reason 38 (action frames), 3
  `PATTERN_MATCH_FOUND (9)`. No ath10k warnings or errors.
- `WOW_REASON_UNSPECIFIED` is **not a wake cause** (desk study 2026-12-22,
  `research/wow-unspecified-256.md`): it is the firmware's ack to our own
  `WMI_WOW_HOSTWAKEUP_FROM_SLEEP` at every resume. All 36 coincided with
  the RTC alarm (33), the charger (1) or an aborted suspend (1, no IRQ at
  all); every IRQ 86 (Wi-Fi) wake carried a real reason. Patch 0212 logs
  it only with `ath10k_dbg(WOW)`.
- The only Wi-Fi wakes are the 11 (reason 38 and pattern match). Patch
  0213 (debug only) prints the wake packet at info level, ratelimited:
  `wow wake packet (N bytes, first M): <hex>`. If the firmware sends no
  packet TLV it prints `wow wake packet: none in event (reason .. data_len
  .. flag ..)` instead (not known which until the run). How to read it in
  the next unplugged run on a home network: `dmesg | grep 'wow wake
  packet'`. Hex is the 802.11 frame for reason 38 (frame control `d0 00`
  is an action frame; byte 24 is the category, 25 the action code:
  0 spectrum, 1 QoS, 4 public, 8 SA query, 10 WNM, 17 WMM, 21 VHT) and
  for reason 9 an 802.11 data frame with LLC (after the 24-byte header
  and `aa aa 03 00 00 00`: ethertype `08 06` ARP, `08 00` IPv4, `86 dd`
  IPv6). The category narrows 0177's action bitmap.
- Not tested: other networks or APs, other doha variants, a run longer
  than 105 min.
- Decoding the dump (host script, no phone needed):
  `python3 -I mainline/android/wifi-ap/wow-packet-decode.py dmesg.txt`
  (dmesg or logcat text, several files or `-` for stdin; `--eth` if a
  packet is 802.3 instead of 802.11). Per wake it prints the time, the WoW
  reason, the 802.11 frame type (action category and code) or the
  ethertype (802.11 data with LLC, or 802.3), IP protocol, src/dst and
  ports, then a summary table of reason x category (ARP, IPv6 ND/RA, mDNS,
  DHCP, TCP to port N, IPv4/IPv6 broadcast and multicast, action frame
  category). `UNSPECIFIED` acks and "none in event" lines are counted too.
  Limit: patch 0213 dumps the first 128 bytes (`ATH10K_WOW_DUMP_MAX`, hex
  encoded by hand since `%*ph` stops at 64), enough for the IPv6 destination,
  ports and ICMPv6 type on 802.11 frames. Logs from before that change
  (64 bytes) still decode: the script then falls back to the multicast MAC
  and says "dump cut". Tests with synthetic frames (documentation
  addresses only): `python3 -I mainline/android/wifi-ap/tests/test-wow-packet-decode.py`.

### Wake patterns on the test AP: ARP and EAPOL (#87, backlog 1046)

Host side: `mainline/android/wifi-ap/wow-trigger.sh arp|eapol|tcp PHONE_IP`
(selftest: `... wow-trigger.sh selftest`, in `run-host-tests.sh`). It sends one
frame per call into the running test AP's container: `arp` an ARP who-has for
the phone (busybox `arping`; the host has no `arping`), `eapol` a GTK rekey
(`hostapd_cli rekey_gtk`, an EAPOL-Key frame, WPA2 config only), `tcp` a SYN to
port 5555 as control (that pattern has fired). Host tools here: `wpa_cli`,
`tcpdump`, `python3`; no `arping`, `hostapd_cli` or scapy outside the AP
image. `REKEY_GTK` is a hostapd testing command
([hostap list, 2017](https://lists.infradead.org/pipermail/hostap/2017-October/038043.html)),
so the image's hostapd may refuse it: the script then exits 3. Fallback
without a rebuild: `wpa_group_rekey=60` in a copy of `wpa2.conf`.
`REKEY_PTK <sta mac>` exists too
([commit](https://gitea.auro.re/jeltz/hostap/commit/04283cf36b427005cd8cadf1d79c21d0ad440ea2)).
Neither the command's acceptance by the image nor the phone's reaction to
ARP/EAPOL has been tested.

Phone steps (timer image, hardware rules in the orchestrator skill):
1. Start the AP (`wifi-ap/run-ap.sh start wpa2.conf`), connect the phone, read
   its IP from `dumpsys connectivity`, `adb tcpip 5555`, `adb connect`, check
   `doha-adbwifi.sh` armed WoWLAN (`iw phy phyN wowlan show` lists the three
   patterns).
2. Take a wakelock over TCP before unplugging; release it after the unplug
   and check `/sys/power/wake_lock` holds none of ours.
3. Suspend with the wake alarm: arm `/sys/class/rtc/rtc0/wakealarm` to
   min(window end, timer deadline - boottime), as `doha_cycles.sh` does,
   never leave it at 0, re-arm the timer deadline on exit (the alarm is
   shared with the bring-up timer).
4. When the phone is in s2idle (suspend counter up, Wi-Fi adb silent), from
   the host: `wow-trigger.sh tcp IP` first (control, must wake), then after a
   re-suspend `wow-trigger.sh arp IP`, then `wow-trigger.sh eapol IP`.
5. Check the wake reason after each: dmesg shows `wow wakeup host reason
   PATTERN_MATCH_FOUND (9)` and `wow wake packet (...)`; decode with
   `wow-packet-decode.py`: ethertype ARP (0806), EAPOL (888e), TCP port 5555.
   A wake by the RTC alarm instead means the pattern did not match.

## Wi-Fi while the phone sleeps (#1031, #1041, desk, 2026-12-30)

Desk work: kernel patches 0295 to 0297, two config changes and one overlay.
Compiled, and the pattern code checked on the host against made-up frames.
**Not run on a phone yet**; the test is at the end of this section.

### What was wrong

| | Regular build (qcacld-3.0) | Mainline before this |
|---|---|---|
| Unicast to the phone | wakes (a pattern on its MAC address, set by the driver) | doesn't wake |
| ARP and neighbour solicitations | answered by the WLAN firmware | lost: once a neighbour entry has expired, nobody reaches the phone |
| Group rekey | answered by the firmware | not answered; the AP then drops the phone |
| Connection lost | wakes | doesn't wake |
| Looking for a network, screen off | scheduled scan in firmware (PNO) | not at all |
| Awake during a scan or a connect | the driver holds a wake lock | nothing does |
| Router advertisements | wake at most once per 600 s, or APF | don't wake |

**Android sets up no wake triggers.** wificond and the framework have no
WoWLAN code; they expect the driver to do it, as qcacld does. The only thing
is `wowlan_triggers=magic_pkt` in AOSP's wpa_supplicant template, and
wpa_supplicant has no trigger for packet patterns. APF, Android's own filter,
only decides what may *not* wake the phone, and has to run in the WLAN
firmware; our HAL keeps the program in memory and does nothing with it.

**"PNO is not available"** (#1031) is two settings, not the kernel check:
`WifiScanningServiceImpl` uses scheduled scans if
`config_wifi_background_scan_support` is true, otherwise "software PNO" if
`config_wifiSwPnoEnabled` *and* the DeviceConfig flag
`wifi/software_pno_enabled` are true. All three are false by default and we set
none. The first one can't just be turned on: ath10k has no `sched_scan_start`.
It fills in `max # sched scan SSIDs: 16` for net detect (a WoWLAN trigger), so
the `iw phy` line promises something `NL80211_CMD_START_SCHED_SCAN` can't do.

### What was changed

- **0295**: at each suspend ath10k adds patterns for every connected WCN3990
  station: its own MAC address as destination (IPv4, IPv6 and the EAPOL frames
  of a rekey), ARP requests for its IPv4 addresses, and the solicited-node
  groups of its IPv6 addresses. mDNS, SSDP, router advertisements and ARP for
  others don't wake. It reads the addresses at suspend, so there's no daemon,
  no polling and no sepolicy, and it follows address changes, random MAC
  addresses and reconnects. Patterns set with `iw` (`doha-adbwifi`) stay and
  come first. Off switch, for comparing: `echo 0 >
  /sys/module/ath10k_core/parameters/wow_station_wake` (until reboot).
- **0296**: stay awake 10 s from the start of a scan, when connecting to an AP,
  after the 4-way handshake (DHCP), and after a wake because the connection was
  lost. A scan takes about 6 s here and mac80211 cancels it at suspend; the
  framework holds no wake lock for it. qcacld takes one for 5 s, and its
  comment gives the same reason: "eg if PNO is implemented in framework".
- **0297**: when the AP goes silent during sleep, the firmware wakes the host with
  `AP_ASSOC_LOST`. The beacon miss is inside that event (qcacld takes it from
  there), but ath10k only logged the reason. So mac80211 kept a connection that
  was gone. Now it's handled like the roam event, once the system has resumed.
- `wpa_supplicant_overlay.conf`: `wowlan_triggers=disconnect magic_pkt`.
  Without effect up to p1252 (seen on the phone 2026-12-30: only the magic
  packet was set): the P2P Device interface starts second, doesn't read the
  overlay and replaced the triggers with the template's. Fixed by
  `patches/external/wpa_supplicant_8/0002`; compiled, not on a phone yet. On an
  older image: `iw phy phy0 wowlan enable disconnect magic-packet`, until
  Wi-Fi is switched off or the phone restarts.
- `overlay-wifi` and `overlay/packages/apps/SimpleDeviceConfig`: software PNO
  on. After a disconnect it scans at once, after 20 s and 40 s more, every 5
  minutes for an hour, then every 20 to 30 minutes for as long as it takes
  (AOSP stops after about 5 hours).

### Not done, and why

- **ARP/NS offload in ath10k**: about 150 lines after ath11k
  (`ath11k_wmi_arp_ns_offload()`; ath10k knows the command and service IDs).
  It would save the ARP wakes, about 2 per hour in the logs below. Not worth
  untested firmware commands now.
- **GTK rekey offload**: more than that: `set_rekey_data`, the offload command,
  and reading the replay counter back at resume. It saves one wake per rekey.
- **Scheduled scan in ath10k**: new ops, the NLO events, and mac80211 cancels
  scheduled scans at suspend unless the `any` trigger is set, which ath10k
  doesn't have. ath11k and ath12k have none either.
- **Router advertisements** don't wake, as said above. If the router's lifetime
  is short (180 s on one home network), the IPv6 default route may expire
  after enough short wakes that all missed one (the kernel's timers stand still
  in suspend, so asleep time doesn't count). Android can then drop the
  connection. Step 6 of the test looks at this.
- An AP that turns multicast into unicast sends it to our MAC address, and then
  it does wake the phone.

### What it costs (estimate)

No log has unicast wakes, since that was never armed. What the logs do say:

- With ARP for our address, EAPOL, TCP 5555 and disconnect armed on a
  home network: 3 pattern wakes in 105 min (`p1219w-c-sleep`). Other runs:
  5 in 116 min asleep (`night-1224-sleep`), and 4 in 87 min of which 3 in the
  first two minutes (`p1232-drain-sleep2`). So about 2 per hour.
- Without Wi-Fi wakes the phone wakes about 14 times per hour anyway (25 in
  6374 s, SLEEP.md).
- 36 mA asleep (#1043), 65 mA awake with the screen off and nothing to do
  (#302).

New are messages, server keepalives and connections that a server closes. My
guess, without a measurement: 5 to 20 per hour on a phone in use. At about 5 s
per wake, 20 per hour is 100 s awake per hour, or 0.8 mA on average at 65 mA and
4.5 mA if a wake draws 200 mA. While disconnected, software PNO costs at most
12 scans of about 13 s per hour.

### Phone test

Image with 0295 to 0297; for step 1's message also Google services or a
messenger app. Mobile data off, or messages take that way. `doha-adbwifi` off
(`persist.vendor.doha.adbwifi 0`; on an image older than this change also Wi-Fi
off and on, because its `off` removed every wake trigger) and `adb disconnect` on the host, or its own
patterns and the host's adb server do the waking. Cable out: with it in, the
phone stays awake (USB.md). So read the results over USB afterwards, from
`logcat -b kernel,main,system` with a large enough buffer (`logcat -G 16M`).

**0. Settings** (cable in):

```
cat /sys/module/ath10k_core/parameters/wow_station_wake   # Y
iw phy phy0 wowlan show                                   # disconnect, magic packet
device_config get wifi software_pno_enabled               # true
```

FAIL if one differs. The last one is set at boot by SimpleDeviceConfig.

**1. Reachable while asleep.** Screen off, wait 10 minutes. From another
machine on the network, 10 times with 3 minutes in between, half of them with
IPv6: `sudo ip neigh flush dev <if>; ping -c 5 <phone>`. Then send one message.
- PASS: an answer within 5 s each time, and in the kernel log a `PM: suspend
  exit` followed by `PATTERN_MATCH_FOUND (9)` for at least 8 of 10 (the phone
  can be awake by chance). The message shows up within 10 s.
- FAIL: a ping without an answer, or a message that waits for another wake.
- Control: the same with `wow_station_wake` 0 for 3 pings. They should fail. If
  they don't, the phone wasn't asleep and the test says nothing.

**2. Group rekey.** Test AP with `wpa_group_rekey=60`
(`wifi-ap/run-ap.sh`, a copy of `wpa2.conf`), 30 minutes asleep.
- PASS: hostapd logs `group key handshake completed` for every rekey and no
  deauthentication; afterwards one ping as in step 1 is answered (its ARP
  request is a broadcast, so it needs the new key).
- FAIL: a failed handshake, a disconnect, or no answer to that ping.

**3. Router off and on, screen off.** Stop the test AP for 5 minutes, start it
again, don't touch the phone. Once with a clean stop (the AP sends a
deauthentication) and once with `docker kill` (it just goes silent).
- PASS: hostapd sees the phone again within 6 minutes of the start, and the
  screen was never on. The log has `Starting Software PNO`.
- FAIL: it comes back only after the screen goes on, `PNO is not available` is
  still logged, or scans end in a failure because of a suspend.
- After the silent stop also check that the phone noticed: a wake with
  `WOW_REASON_AP_ASSOC_LOST` and then, within about 5 s, a disconnect (0297). If the firmware doesn't
  report beacon loss in WoW, it's only noticed at the next wake; write down how
  long that took.

**4. Cost.** On a normal home network, twice at least 6 hours
unplugged, same apps, first with `wow_station_wake` 0 and then 1 (set it again
after a reboot). Compare the number of `wow wakeup host reason` lines per hour,
the share of time asleep (`sleep-check.sh`) and the sleep current (as for the 36
mA in #302). Step 0's `disconnect` trigger is on in both.
- PASS: at most 30 Wi-Fi wakes per hour, at least 90 % asleep, and at most 3 mA
  more than with 0.
- FAIL: above one of those. To see which frames do it, build the kernel with
  `CONFIG_ATH10K_DEBUG=y` (off in our config, so patch 0213's packet dump prints
  nothing), set `debug_mask` to `0x00800000` and use `wow-packet-decode.py`.

**5. No regression.** During all of this no `firmware crashed` and no
`failed to add pattern` in the kernel log. Either is a FAIL.

**6. IPv6.** After step 4: `ip -6 route show table all | grep default` still
has wlan0, and the log has no Wi-Fi disconnect without a reason from outside.
If it does, router advertisements need a wake now and then, as in qcacld.

### Sources

Code read: `packages/modules/Wifi`, `system/connectivity/wificond` and
`external/wpa_supplicant_8` in the LineageOS 24 tree; ath10k, ath11k and
mac80211 in the 7.4 kernel; qcacld-3.0 in the public 4.14 kernel
(`wlan_pmo_static_config.c`, `wlan_pmo_wow.c`, `wlan_cfg80211_scan.h`) with the
regular build's `WCNSS_qcom_cfg.ini`.

Read on the web: [Wi-Fi PNO scans](https://source.android.com/docs/core/connect/wifi-scan),
[Android Packet Filter](https://source.android.com/docs/core/connect/android-packet-filter).

Only seen as search results (the pages refused the request or weren't opened):
- [ath11k WoW series](https://lore.kernel.org/all/87r18brzkq.fsf@kernel.org/T/):
  patterns first, then ARP/NS and GTK offload, the order followed here.
- Old Android trees did add [GTK](https://gitlab.e.foundation/e/devices/android_kernel_sony_msm8998/-/commit/92cc976b3e97897274d2a7e13822263ff369265a)
  offload to ath10k for WCN3990. Useful if we ever want it.
- [ChromeOS shill](https://cos.googlesource.com/third_party/platform2/+/refs/heads/release-R113/shill/doc/wifi.md)
  arms WoWLAN from its connection manager, and lists it as not supported in
  that release.
- [WoWLAN in the kernel docs](https://wireless.docs.kernel.org/en/latest/en/users/documentation/wowlan.html).
  For postmarketOS I found nothing about ath10k.

## Wi-Fi Direct (#255)

Hotspot (AP only and STA+AP) is covered above and in #255. Wi-Fi Direct was
off. First attempt (image `p255a-t2400-adbkey`; the `p2p0` part below was
**dropped in p255c**, see "fix and rerun": the final code makes no `p2p0`,
and `wifi.direct.interface=p2p-dev-wlan0` in device.mk points the HAL at
wpa_supplicant's own P2P-device wdev):

- `device.mk`: `android.hardware.wifi.direct.xml` in `/vendor/etc/permissions`
  (starts the framework's P2P service).
- `wpa_supplicant_overlay.conf`: `p2p_disabled=1` removed.
- `doha-wifi-hal.sh`: makes `p2p0` (`iw phy phyN interface add p2p0 type
  managed`) next to `wlan1`, because the framework asks the HAL for
  `wifi.direct.interface` (default `p2p0`), the goldfish HAL accepts any
  name, and wpa_supplicant needs the netdev. Vdev budget: wlan0, wlan1,
  p2p0 and the P2P device = 4, the firmware's limit; if the P2P device
  vdev fails, see dmesg. Failure to create `p2p0` is logged and harmless.

Phone test steps (Wi-Fi on, `adb root`; updated for the final p255c code):
1. `iw dev`: `wlan0`, `wlan1` and the P2P-device wdev `p2p-dev-wlan0`
   (no `p2p0`).
2. `pm list features | grep wifi.direct`; `dumpsys wifip2p | head -40`.
3. Discovery: `cmd wifi` has no P2P commands, so use the Settings app
   (Wi-Fi > Wi-Fi Direct) or `dumpsys wifip2p` after opening it; `iw dev`
   should list `p2p-dev-wlan0` or `-p2p0` (P2P_DEVICE wdev). Watch
   `logcat -s WifiP2pService,wpa_supplicant` and dmesg for ath10k errors.
4. Peer: the host has `wlp11s0`: run `wpa_supplicant` with `p2p_disabled=0`
   in a `--net=host` container, as in #255's client test (note only; not
   run), then `wpa_cli p2p_find` / `p2p_peers`. A second phone also works.
5. Hotspot regression: `cmd wifi start-softap t1 wpa2 <pass> -b 2` still
   starts, `iw dev` shows `type AP`; STA+AP with `wlan0` connected.
Pass: the P2P device exists, the P2P service starts, peers show up in
both directions. Mobile data stays off.

### Wi-Fi Direct (#255) phone run, 2026-12-21 (image p255a, test unit <test-unit>)

Logs: `~/doha/mainline/logs/p255a/`. **Result: partly working; P2P does not
start yet.** No peer device was available, so discovery with a peer is untested.

- `pm list features`: `android.hardware.wifi.direct` present; `WifiP2pService`
  started. `doha-wifi-hal` logged "created p2p0 on phy0". `iw dev` after Wi-Fi
  on: `wlan0` (managed), `wlan1` (AP), `p2p0` (managed) and a P2P-device wdev
  (`p2p-dev-wlan0`, created by wpa_supplicant). No ath10k errors in dmesg (only
  the usual "chan info: invalid frequency 0"), no avc denials.
- **Failure**: opening Wi-Fi Direct settings (by intent, no taps) makes
  `WifiP2pService` try to bring P2P up: `ISupplicantP2pIface.addIface failed
  (code 1)`, "Failed to setup P2p iface in supplicant", and the state machine
  stays in `P2pDisabledState` (DISCOVER_PEERS is rejected). wpa_supplicant's
  line: `Could not set interface p2p0 flags (UP): Name not unique on network`,
  then `p2p0: Failed to initialize driver interface`.
- **Cause (probable)**: `ip link` shows `wlan0`, `wlan1` and `p2p0` all with the
  same MAC (`<mac>`, the bootloader's address). mac80211 refuses
  to set a second interface up on an address another one already uses
  (EEXIST, "Name not unique"). `wlan1` as AP works anyway because the
  softap path gives it a random address (`macRandomization`).
  Next step: give `p2p0` (and `wlan1`) their own locally administered address
  in `doha-wifi-hal.sh` (`ip link set dev p2p0 address ...` or
  `iw phy ... interface add ... ` with a derived address), then rerun.
- **Hotspot regression: passes.** `cmd wifi start-softap doha255 wpa2 <pass>`:
  SAP enabled on `wlan1`, 2427 MHz, `iw dev` shows `type AP`; `stop-softap`
  worked. (After stop, `iw dev` still lists `wlan1` as AP type, as before.)
- Mobile data: no SIM in the unit, `svc data disable`, no `ni{MOBILE`
  connected, `rmnet_data*` only link-local.

### Wi-Fi Direct (#255) fix and rerun, 2026-12-21 (images p255b, p255c; test unit)

Logs: `~/doha/mainline/logs/p255b/` (p255b run and the p255c checks; the p255c
boot log is in `p255c/`). Kernel for both: `doha-mainline-kernel-out-302l`.
**Result: P2P service starts and discovery runs; no peer tested.**

- p255b (MAC fix only): `doha-wifi-hal.sh` gave `wlan1` and `p2p0` their own
  locally administered addresses (`iw ... interface add ... addr`). `ip link`
  MACs were then unique (`fa:..`, `fe:..`), and "Name not unique" was gone.
  But `addIface("p2p0")` still failed (code 1).
- **Real cause**: wpa_supplicant makes the P2P-device wdev `p2p-dev-wlan0` for
  wlan0 and that becomes `global->p2p_init_wpa_s`. A separate `p2p0` netdev
  is then registered as a plain STA interface (`isP2pIface()` is false), so
  `addP2pInterface` cannot find a P2P object and returns an error; the
  framework's retry then hits "ctrl_iface exists". Two P2P management
  interfaces conflict.
- **Fix (p255c)**: no `p2p0` netdev. `wifi.direct.interface=p2p-dev-wlan0`
  (device.mk, as goldfish and cuttlefish do) points the HAL and framework at
  the wdev. `wlan1` keeps its own derived MAC. One vdev less (wlan0, wlan1,
  P2P device).
- p255c on the phone: `dumpsys wifip2p` after opening the Wi-Fi Direct
  screen (`am start -n com.android.settings/.SubSettings -e
  :settings:show_fragment com.android.settings.wifi.p2p.WifiP2pSettings`;
  the `WIFI_P2P_SETTINGS` action has no activity): P2pDisabledState ->
  InactiveState -> P2pEnabledState, DISCOVER_PEERS handled,
  `mDiscoveryStarted true`. Only wpa_supplicant error: "multicast RX
  registrations are not supported" (harmless). dmesg: only the usual
  `chan info: invalid frequency 0`, no other ath10k errors. No avc.
- Hotspot regression passes: `cmd wifi start-softap` -> wlan1 AP, channel 5,
  TetheredState; `stop-softap` ok. (After the hotspot the P2P state was
  `P2pDisabledState` again: the framework turns P2P off while the AP runs or
  the settings screen was left; not looked into.)
- Not done: a peer (host `wlp11s0` or a second phone), group formation,
  P2P with wlan0 connected. Phone back on LineageOS (`doha_return.sh`), no
  SIM, mobile data off.

### Wi-Fi Direct (#255) peer test, 2026-12-22 (image p255c, run p255d; test unit)

Logs: `~/doha/mainline/logs/p255d/` (host wpa_supplicant debug log, phone
logcat, dmesg, `dumpsys wifip2p`, `iw dev`). **Result: PASS for discovery in
both directions and for group formation; data path not tested.**

- Peer: the host's `wlp11s0` (RTL8852BE) under `wpa_supplicant 2.12.2` with
  P2P (Alpine, image `doha-wifi-p2p:1` = `doha-wifi-ap:1` plus the
  `wpa_supplicant` package, `--net=host`, `NET_ADMIN`, no sudo), device name
  `hostp2p`. Command line: `wpa_supplicant -Dnl80211 -i wlp11s0 -c p2p.conf`
  (`p2p.conf`: `ctrl_interface`, `device_name`, `config_methods=virtual_push_button
  push_button`, `country=NL`).
- Discovery: with the phone's Wi-Fi Direct screen open (intent, no taps) and
  host `p2p_find`, the host's `p2p_peers` listed the phone (`<mac>`,
  `Android_iPiF`, level -70) within 10 s, and the phone's wpa_supplicant logged
  `P2P-DEVICE-FOUND <host mac> ... name='hostp2p'`; the phone's settings
  list showed `hostp2p` "Available".
- Group: host `p2p_connect <mac> pbc`. The phone went to
  `UserAuthorizingNegotiationRequestState` and showed the "hostp2p wants to
  connect to your device" dialog; one tap on Connect (button located on a
  40% screencap). Then host: `P2P-GO-NEG-SUCCESS role=GO freq=5200`,
  `P2P-GROUP-FORMATION-SUCCESS`, `P2P-GROUP-STARTED ... GO`, and the phone:
  `GroupCreatedState`, `iw dev` `p2p-wlan0-0` type P2P-client, interface up
  with a link-local address. No avc denials; dmesg has only the usual
  `invalid frequency 0` ath10k lines.
- Not tested: traffic in the group (the host GO runs no DHCP server, and the
  phone's `ping6 -I p2p-wlan0-0` to the GO's link-local address said "Network
  is unreachable": Android's policy routing, not looked into), P2P while
  `wlan0` is connected, the phone as GO, a 2.4 GHz group.
- Cleanup: group removed, container stopped, `wlp11s0` back to managed;
  `doha_return.sh p255d-done`; phone on LineageOS, data disabled, no routable
  `rmnet` address (no SIM).

### Wi-Fi Direct data path: host peer script and phone steps (#255)

`mainline/android/wifi-ap/run-p2p.sh` (same pattern as `run-ap.sh`; image
`doha-wifi-p2p:2` built from `Dockerfile.p2p` = `doha-wifi-ap:1` plus
`wpa_supplicant` and `iperf3`) runs wpa_supplicant with P2P on `IFACE`
(default `wlp11s0`) in a `--net=host`, `NET_ADMIN` container, no sudo. A
`wpa_cli -a` action script reacts to group events: as GO the host gets
`192.168.49.1/24` (what Android's GO uses) on the group interface
`p2p-wlp11s0-0` and a dnsmasq (DHCP 192.168.49.10-50); with `MODE=client`
the host runs `udhcpc` on the group interface when it is a client.

- `run-p2p.sh start | group [MHz] | connect <mac> | cli <wpa_cli args> |
  status | stop | selftest`. `selftest` needs no phone or Wi-Fi card: host
  tools (docker, iw, ip), image or Dockerfiles, helper syntax, argument
  parsing and the refusal checks (default-route iface, NetworkManager) on a
  fake iface name; exit 0/1, touches no real interface. `group` = autonomous GO (`p2p_group_add freq=2412`).
  `stop` removes the group and container and puts the card back to
  managed, no address.
- Host-only test (2026-12-22, no phone): start, `cli p2p_find` OK,
  `group 2412` gave `p2p-wlp11s0-0` type P2P-GO with 192.168.49.1/24 and
  dnsmasq bound to UDP 67 on that interface only; `stop` left `iw dev` and
  `ip route` identical to before (default route via eno1 untouched; the
  script only touches `IFACE`). Not tested: a client getting a lease, the
  host-as-client `udhcpc` path (`MODE=client`), 5 GHz GO.

Phone steps (data path; mobile data stays off, test unit, `adb root`):
1. `run-p2p.sh start`, then `run-p2p.sh cli p2p_find`.
2. Phone: Settings > Wi-Fi > Wi-Fi Direct (open the screen, `uiautomator`
   is not needed: `screencap`, shrink it with `magick -resize 40%`, locate
   the `hostp2p` entry and tap it; mind the scale factor back to phone pixels).
   Host: `run-p2p.sh connect <phone p2p mac>` (pbc), tap Connect on the
   phone's dialog (locate it on a screencap too). The host becomes GO
   (negotiation) and gets 192.168.49.1; or, for a fixed GO from the start,
   run `run-p2p.sh group 2412` first and then tap `hostp2p` on the phone
   (it joins the running group via a join request, tap Connect/Accept as
   shown).
3. Lease: `adb shell ip addr show p2p-wlan0-0` should show 192.168.49.x;
   `docker exec doha-p2p cat /tmp/dnsmasq.log` shows DHCPACK. If the phone
   has no address, `dumpsys wifip2p` and `logcat -s WifiP2pService` (the
   p255d note says a link-local ping failed with "Network is unreachable":
   try `ping -I p2p-wlan0-0 192.168.49.1`).
4. Ping both ways: `adb shell ping -c 3 -I p2p-wlan0-0 192.168.49.1`, and on
   the host `docker exec doha-p2p ping -c 3 192.168.49.<phone>`.
5. iperf3: `docker exec -d doha-p2p iperf3 -s`, phone needs an iperf3
   binary (push one, or use `nc` for a rough rate); then host as client
   against the phone in the other direction if available. Record Mbit/s and
   ath10k errors in dmesg.
6. `run-p2p.sh stop`; check `iw dev`, `ip route`; phone `p2p-wlan0-*` gone.
Still untested after this: phone as GO (host `cli p2p_connect <mac> pbc
join`-style / `MODE=client` host), P2P while `wlan0` is connected.

## Private driver commands that fail (#232, #87; desk study 2026-12-22)

Seen in `logs/p1223f-1/logcat-b1.txt`: the framework's calls
`setSuspendModeEnabled`, `setBtCoexistenceScanModeEnabled`,
`stopRxFilter`, `setCountryCode` and `getMacAddress` on the supplicant's
AIDL STA interface fail with "service specific exception (code 1)".
Cause: `external/wpa_supplicant_8/wpa_supplicant/aidl/sta_iface.cpp`
turns each into a string (`SETSUSPENDMODE 0|1`, `RXFILTER-START|STOP|
ADD|REMOVE`, `BTCOEXSCAN-START|STOP`, `COUNTRY xx`, `MACADDR`) and sends
it with `wpa_drv_driver_cmd()`. Stock `driver_nl80211` has no
`driver_cmd` op (it comes from `BOARD_WPA_SUPPLICANT_PRIVATE_LIB`, unset
here), so every one returns -1.

What Qualcomm's lib (`hardware/qcom-caf/wlan/qcwcn/wpa_supplicant_8_lib`,
`driver_cmd_nl80211.c`) does: only `MACADDR` is host-side (reads the
interface MAC with `SIOCGIFHWADDR`). Everything else, `COUNTRY`
included, is passed as the raw string in an `ioctl(SIOCDEVPRIVATE + 1)`
to qcacld's `wlan_hdd_driver_command`; after `COUNTRY` it raises
`EVENT_CHANNEL_LIST_CHANGED`. ath10k has no `SIOCDEVPRIVATE` handler, so
**that library would fail the same way on our driver**. A private lib
buys nothing; the mapping has to be written new.

| Command | Qualcomm lib | ath10k_snoc (p1223f) equivalent | If it stays failing | Safe to no-op? |
|---|---|---|---|---|
| `MACADDR` (getMacAddress) | `SIOCGIFHWADDR` on the interface | Same ioctl works (generic netdev) | Framework logs an error and falls back to reading sysfs/netlink; random-MAC code paths use `wlan0`'s address anyway | No: should return the real MAC (trivial to implement); never fake it |
| `COUNTRY xx` (setCountryCode) | qcacld private ioctl (driver sets its regdomain, notifies supplicant) | Yes, upstream path exists: `driver_nl80211`'s `set_country` op (`wpa_driver_nl80211_set_country`, driver_nl80211.c ~2091) sends `NL80211_CMD_REQ_SET_REG`, same as `iw reg set xx`; cfg80211 then applies regulatory.db and ath10k's channel flags, and emits the reg-change event | Regdomain stays at ath10k's hint (US, DFS-FCC; `iw reg get`). 5 GHz/DFS channels and power limits follow US rules wherever the phone is; the framework only has a country code with SIM or location, so mostly unchanged for the test unit, wrong abroad (legality, not function) | **No.** Must be real: a fake OK would let the framework believe the country is set. Map to `wpa_drv_set_country()` |
| `SETSUSPENDMODE 0/1` | qcacld: sets the driver's suspend-mode power policy (DTIM skipping, wake-up filtering) at screen off/on | No single knob. Closest: WoWLAN (cfg80211 wowlan config), plus 802.11 power save (`NL80211_CMD_SET_POWER_SAVE`, on by default in mac80211). ath10k registers `.suspend/.resume/.set_wakeup` and WoWLAN (`wow.c`: disconnect, magic packet, patterns up to `max_num_patterns`, net-detect if `WMI_SERVICE_NLO`) only if the firmware file advertises `ATH10K_FW_FEATURE_WOWLAN_SUPPORT`; WoWLAN is armed in practice (AOSP's `wowlan_triggers=magic_pkt`, `SLEEP.md:103-120`); the exact trigger list from `iw phy phy0 wowlan show` is not recorded yet (#256 `wow-dbg-256`) | Power in suspend depends on WoWLAN being armed and on the AP's DTIM; `SETSUSPENDMODE` itself has no upstream analogue, so nothing is lost by failing, but the supplicant already arms WoWLAN (see below) | Yes for the string itself, once WoWLAN is handled elsewhere |
| `RXFILTER-START/STOP/ADD/REMOVE` | qcacld: multicast/broadcast RX filter (drops mDNS, SSDP, IPv6 RA noise while screen is off) | Closest: WoWLAN packet patterns (`NL80211_WOWLAN_TRIG_PKT_PATTERN`, `wowlan_support.n_patterns`), but patterns are wake triggers, not drop filters, and ath10k WoW in suspend only wakes on what is armed; with no pattern armed multicast does not wake the host. Awake with screen off, no upstream filter (APF/`NL80211_CMD_SET_COALESCE` unsupported by ath10k) | While screen is off but the SoC awake, multicast frames reach the host; in real suspend they don't wake it if WoWLAN is armed with only disconnect/magic | Yes (log at debug) for `STOP`/`START`/`ADD`/`REMOVE`: they are optimisations. Returning OK hides a missing power saving, so write it in this table instead |
| `BTCOEXSCAN-START/STOP` | qcacld: lets the driver tell firmware to prioritise Wi-Fi scans over BT (A2DP) | None. WCN3990 coexistence (WLAN/BT arbitration) is done in firmware; ath10k has no host knob, mainline has no vendor equivalent | Scans during A2DP streaming may be a little slower or stutter audio; not testable without BT audio + scan | Yes: nothing the host can do |

### Consequences and options

- #232 deep sleep / doze (#256): corrected 2026-12-24 (backlog 980).
  AOSP's `wpa_supplicant_template.conf` sets `wowlan_triggers=magic_pkt`,
  so the supplicant arms WoWLAN itself and the mainline image needs no
  extra init step for the basic case. Run p1222c-sleep (2026-12-19) kept
  Wi-Fi associated through 25 suspends, adb reachable at every alarm
  (wake IRQ 104), no firmware assert: `SLEEP.md:103-120`. `doha-adbwifi`
  only swaps that trigger for `disconnect` plus 3 patterns. Still open:
  the output of `iw phy phy0 wowlan show` (which triggers the WCN3990
  firmware offers) is not recorded in any doc (backlog 489 is the phone
  item), so `net-detect` support is unknown.
- Country code matters only for legality and 5 GHz/DFS channel sets; it
  does not affect power.
- (A) Do nothing: harmless for function, log noise. Loses the country
  code, and leaves suspend behaviour to whatever WoWLAN does by default.
- (B) A private `driver_cmd` library for doha: rejected as a shape. It
  would be a new module in `BOARD_WPA_SUPPLICANT_PRIVATE_LIB` that
  implements only `MACADDR` (ioctl), `COUNTRY` (nl80211 `REQ_SET_REG`)
  and returns -1 for the rest, since most commands have no mainline
  meaning. Returning 0 for unsupported commands would mask real
  failures (a framework that thinks RX filters are on); only the
  BT-coex scan commands may be a deliberate no-op.
- (C) **Recommended**: no private library. (1) Patch `sta_iface.cpp`
  (a small `external/wpa_supplicant_8` patch in the build) so
  `setCountryCode` calls `wpa_drv_set_country()` (nl80211, already
  compiled in) and `getMacAddress` reads the interface address with the
  generic ioctl; keep `p2p_set_country`. (2) Leave `SETSUSPENDMODE`,
  `RXFILTER-*` and `BTCOEXSCAN-*` failing (log noise only), and treat
  suspend power as a WoWLAN task under #256 after `iw phy phy0 wowlan
  show` is read on the phone. (3) Cross-check `iw reg get` after the
  patch with `cmd wifi force-country-code enabled NL` (should change
  from US to NL and drop the DFS-FCC flag).
Not tested on hardware; WoWLAN support of WCN3990's firmware is
unconfirmed.

Status (2026-12-22): recommendation (1) is written as
`mainline/android/patches/external/wpa_supplicant_8/0001-*.patch`
(applied by `build.sh`'s `apply_patches`). Only when the driver has no
`driver_cmd`: `setCountryCode` calls `wpa_drv_set_country()` and returns
success only if it succeeded; `getMacAddress` returns `wpa_s->own_addr`.
Not compiled and not tested on the phone: the next image build must
compile it, then step (3) above checks it.

### Hotspot flags (#255, desk, 2026-12-26)

The regular build's Wi-Fi overlay (`device/qcom/common`) against what is
known about WCN3990 with ath10k. Only what is shown to be true is set.

| Flag | Regular | Mainline | Why |
|---|---|---|---|
| `config_wifi5ghzSupport` | true | **true** since 2026-12-26 | The phone connects at 5280 MHz VHT80. Android uses the flag for the hotspot's band choice; the default stays 2.4 GHz |
| `config_wifi_softap_ieee80211ac_supported` | true | false | Without automatic channel selection hostapd gets a random 5 GHz channel plus a fixed `ht_capab=[HT40+]` (`hostapd/aidl/hostapd.cpp`), which its own check refuses on channels 40 and 48 (`allowed_ht40_channel_pair()`), so the hotspot would sometimes not start. On false it is 20 MHz 802.11n |
| `config_wifi_softap_acs_supported`, `config_wifiSoftapAcsIncludeDfs` | true | false | hostapd has it, but it needs ath10k's channel survey, not tried on WCN3990. Android picks a channel itself |
| `config_wifi_softap_sae_supported`, OWE | true | false | WPA3 needs protected management frames. `firmware-5.bin` doesn't have ath10k's "mfp" feature bit, and an access point with it hasn't been tried. On true, a new hotspot is WPA2/WPA3 by default, so a failure would hit everybody |
| `config_wifiSoftap6ghzSupported` | true | false | No 6 GHz radio; the regular value is wrong, but needs `config_wifi6ghzSupport` too, so has no effect |
| `config_wifiHardwareSoftapMaxClientCount` | 32 | 16 (default) | Not compared with the firmware's limit |

First phone test: `softap-check.sh run`, which now also does its 5 GHz step.

### SoftAP check beyond open 2.4 GHz (#255, backlog 738)

`mainline/android/softap-check.sh run <runname>` (host script, test unit only,
`adb root`): refuses unless no mobile data is up; logs
`cmd wifi get-softap-supported-features` (5 GHz AP, WPA3-SAE); starts a WPA2
softap on `-b 2` and `-b 5` (5 GHz is SKIP when not reported) with a
passphrase generated per run and a test SSID, checks `iw dev` `type AP`, the
tethering address, `dumpsys wifi` softap state ENABLED, then `stop-softap` and
Wi-Fi back as at the start (Wi-Fi state is read first, also when it was off). SSID and passphrase are masked in the log; a trap always
runs `stop-softap` and the Wi-Fi restore, and says "NOT restored" on stderr when
either fails. An unreadable Wi-Fi state or feature list is INCONCLUSIVE (rc 3),
a failed stop-softap or mobile data up after the run is a FAIL;
`SOFTAP_WAIT`/`DOHA_POLL` must be whole numbers. Selftest: the softap cases in `wifi-selftest.sh`. Not run
on the phone yet; the `dumpsys wifi` softap line and the features output
format are assumed, check them on the first run. Manual part: a second device
joins the AP and `ip neigh` on the phone lists it.
