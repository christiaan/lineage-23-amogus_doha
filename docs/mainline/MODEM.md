# doha on mainline Linux: the modem (rmtfs, tqftpserv, QRTR)

Ticket #150, part of #87. Done 2026-12-04: the modem boots and its
services, WLFW included, come up. Wi-Fi itself is #151.

## Result so far

Tested 2026-12-04 on `<test-unit>` (XT2019-1, no SIM, LineageOS in
airplane mode), `fastboot boot` only, four runs (logs in
`~/doha/mainline/logs/hw/`: `boot9-150a-*` first image,
`boot9-150-*` with the tuned log filters, `boot9-150b-*` with the
fixed rmtfs line filter, below, and `boot9-150c-*` after the review
fixes: carveout in the board DT, serial check passed). All ran the
whole 180 s and rebooted into LineageOS by themselves.

```
modem: rmtfs region phys 0x00000000f4201000 size 0x0000000000200000
remoteproc remoteproc0: powering up modem
remoteproc remoteproc0: Booting fw image qcom/sm6125/motorola/doha/modem.mdt, size 9100
remoteproc remoteproc0: remote processor modem is now up
modem: echo start > /sys/class/remoteproc/remoteproc0/state: ok (errno 0) after 3 s
rmtfs: [RMTFS] open /boot/modem_fs1 => 0 (0:0)
rmtfs: [RMTFS] open /boot/modem_fs2 => 1 (0:0)
rmtfs: [RMTFS] open /boot/modem_fsg => 2 (0:0)
rmtfs: [RMTFS] alloc 0, 2097152 => 0xf4201000 (0:0)
```

- **The modem boots** (0.8 s from "powering up" to "is now up") and
  stays `running` until the reboot: no crash, no SSR, no TZ/XPU reset.
- It opens its EFS through rmtfs (read-only copies, below) and asks
  tqftpserv for files: `wlanmdsp.mbn` (the WLAN PD image, served),
  `/readwrite/...` files (server_check.txt, mcfg.tmp, hob/dhob
  reports; created in RAM) and some it doesn't get:
  `/readonly/firmware/image/modem_pr/mcfg/configs/mcfg_{hw,sw}/mbn_{hw,sw}.dig`
  (the modem partition has these flat in `/image/`, not in a
  `modem_pr/` tree), `/readwrite/datablock/{id,slid}_00`,
  `mot_rfs/imei_sv`, `ota_firewall/ruleset`, `ticf.bin`. None stopped
  the boot.
- **QRTR services:** before the start only the in-kernel ones (node 1:
  service registry locator 64), the ADSP (node 5) and CDSP (node 10).
  10 s after the start the modem (node 0) announces about 45 services,
  among them NAS (3), WDS (1), DMS (2), UIM (11), Voice (9), WMS (5),
  IMS QMI priv (77), PDC (36), IPA control (49), Location (16), the
  modem EFS service (21), Time (22), Coexistence (34) and **WLFW (69,
  "ATH10k WLAN firmware service")**, i.e. the WLAN PD came up from the
  served `wlanmdsp.mbn`: the precondition for Wi-Fi (#151) is there.
  Full lists in the logs (`qrtr:` lines, 138 in `boot9-150-acm.txt`).
- After each run LineageOS still reports the baseband
  (`M6125_43.45.03.48R`) and the IMEI is readable: the real EFS
  partitions were not touched.
- New in the log: `Bluetooth: hci0: Frame reassembly failed (-84)`
  once, at the second BT power-on; hci0 still comes up and the address
  is right. Not looked into (garbage byte at chip power-on?).

## How it works

- **rmtfs region (patch 0038).** The stock DT has no address: the
  downstream `qcom,sharedmem-uio` node (`qcom,rmtfs_sharedmem@0`,
  `reg = <0 0x200000>`, `qcom,guard-memory`, `qcom,vm-nav-path`) makes
  `msm_sharedmem` allocate the buffer with `dma_alloc_coherent` plus a
  4 KiB guard page each side and hyp-assign it to HLOS, MSS_MSA (0xF)
  and NAV (0x2B). Read on the running LineageOS (read only, `adb root`):
  `/sys/class/uio/uio0` `rmtfs`, map0 `0xf4201000` size `0x200000`.
  Mainline needs a fixed carveout: `memory@f4200000`, `0x202000`,
  `qcom,use-guard-pages` (usable 0xf4201000/2 MiB, exactly the stock
  buffer), `qcom,vmid = <MSS_MSA NAV>`. Cross-checked: that range is
  System RAM in the stock `/proc/iomem` and no `sm6125.dtsi`/doha
  reserved region overlaps it (nearest: `adsp_mem` ends 0xf3c00000).
  The modem uses whatever address rmtfs hands it, so the exact place
  only has to be free RAM below 4 GiB. The node is in the doha board
  DT, not `sm6125.dtsi`: the address is doha's (a 2 GiB SM6125 board
  has no RAM there).
- `CONFIG_QCOM_RMTFS_MEM=y` (the init loads no modules).
- **Userspace** (`mainline/userspace/build-userspace.sh`, called by
  `build.sh initramfs`): static arm64 `rmtfs` (linux-msm b30a3eb, built
  `-DANDROID` for the sysfs path without libudev), `tqftpserv`
  (eb4b9a0, v1.1.1, no xz/zstd) and `qrtr-lookup` (qrtr 29e36ae), with
  Debian 12's aarch64 cross gcc and static glibc in a container (the
  host has no arm64 emulation). ~0.7 MB each. QRTR name server and PD
  mapper are in the kernel (`CONFIG_QRTR`, `CONFIG_QCOM_PD_MAPPER`).
- **Firmware** (`stage-firmware.sh`, `FW_MODEM=1`, default):
  `modem.mdt` + `.b00-.b29` (60.7 MB), `mcfg_hw/sw.mbn`, `mbn_*`,
  `modemr/modemuw.jsn`, `wlanmdsp.mbn` from the `modem_a` backup, and
  EFS copies `/efs/modem_fs1`, `modem_fs2`, `modem_fsc`, `modem_fsg`
  from `modemst1`, `modemst2`, `fsc`, `fsg_a` (`~/doha/backup-20261110-<test-unit>`).
  Ramdisk 44.9 MB xz (118 MB unpacked), `boot9-150.img` 58.2 MB; ABL
  accepted it.
- **EFS safety.** rmtfs runs `-r -v -o /efs`. Checked in the source:
  with `-r`, `storage.c` `fd_open()` only calls
  `storage_populate_shadow_buf()`, which opens the file `O_RDONLY` into
  a malloc'd buffer; `storage_pwrite()` writes into that buffer and
  `storage_sync()` is a no-op. Without `-P` the path is `<-o dir>/<name>`,
  never `/dev/disk/by-partlabel`. The files themselves are in the
  initramfs (RAM). The init mounts no storage.
- **init.c** (after report 2, before Bluetooth): checks the rproc,
  `/dev/qcom_rmtfs_mem1` and `modem.mdt`, lists QRTR services, starts
  tqftpserv and rmtfs (output to the report through a pipe; rmtfs'
  per-sector, per-packet and del_client lines only counted), writes
  `start` to the modem's remoteproc `state`, waits for `running`, lists
  the services 10 s later and again before the reboot.
  `doha.nomodem` on the command line skips all of it. So does any
  phone other than the one whose EFS is in the image:
  `stage-firmware.sh` writes that phone's serial (`EFS_SERIAL`, default
  from the `backup-<date>-<serial>` folder) to `/efs/serial`, and the
  init starts the modem only if the bootloader's `androidboot.serialno`
  matches. Otherwise a `fastboot boot` test on another G8 Plus (the
  Himax unit, say) would put the test unit's IMEI on the network.

**Never publish a `boot9-150*` image or the staged firmware
directory:** the ramdisk holds the test unit's EFS (IMEI, calibration).

## Notes

- Run 2 lost some rmtfs lines (`open modem_fs2`, the `alloc` line):
  `log_lines()` in `init.c` matched its "quiet" filters against the
  whole read buffer, so a sector line later in the same `read()` hid
  the current line. Fixed (match one line only); `boot9-150b` shows all
  three opens and the alloc at the carveout's address.
- WLFW (service 69, version 1, instance 0) is on node 0, port 103 in
  `boot9-150b`. ath10k snoc's QMI client looks for exactly that
  service, so for #151 the remaining pieces are on the host side. The
  `wifi@c800000` node with `wlan_msa_mem` and `qcom,msa-fixed-perm` is
  in patch 0011 already, enabled in the doha DT (0014). Done in #151
  (`WIFI.md`): firmware files, ath10k built in, and two fixes
  (`qcom,msa-fixed-perm` dropped, no quiet mode).
- The rest of the modem's wishes (missing mcfg `.dig` files,
  `datablock`, `imei_sv`, firewall ruleset) are listed above; none
  stops the boot. Mobile data needs IPA (done in #197, below), calls and SMS QMI
  userspace: not part of #150.

## IPA (mobile data path, #197)

Mobile data on SM6125 goes through the IPA (IP Accelerator, v4.2),
which sits between the modem and the `rmnet` network devices. Patches
0062 (binding), 0063 (SoC node) and 0064 (enable it on doha). The mainline
driver is reused through the `qcom,sc7180-ipa` compatible; the SM6125
compatible comes first in the list.

Node `ipa@5840000` (`sm6125.dtsi`), where the values come from:

- Registers, from the downstream DT: IPA register block at 0x5840000,
  shared RAM at 0x5847000 (size 0x2000), GSI at 0x5804000.
- Interrupts: IPA 257 and GSI 259 (downstream numbers), the trigger
  types are copied from SC7180 (edge rising for the IPA, level high for
  the GSI), because downstream sets none.
- SMMU stream ids 0xe0 (AP) and 0xe2 (microcontroller), the clock
  `RPM_SMD_IPA_CLK`, interconnect paths (EBI, OCIMEM, config) and the
  SMP2P entries: all from the downstream DT.
- Memory region `ipa_fw_mem`. `qcom,gsi-loader = "self"`: the AP loads
  the firmware, as downstream's `ipa_fws` PIL node did (PAS id 0xf).
- The modem's tables sit in IMEM at 0xc123000, size 0x2000 (the
  downstream IPA SMMU mapping), described as a partial `sm6125-imem`
  node because the start of IMEM is not known.

Values that were guesses before the hardware test and are now
confirmed (m9c-197a, 2026-12-13, `<test-unit>`, logs in
`~/doha/mainline/logs/m9c-197a/`): both interrupts fire (they are in
`/proc/interrupts` and the probe runs), the firmware authenticates, and
the IMEM table address works, because the modem completed the IPA
handshake (`received modem starting event`, then `modem running event`,
then `remoteproc0: modem is now up`). QRTR lists service 49 (IPA control).
`rmnet_ipa0` appears and is DOWN. No modem crash or restart.

Not tested: an actual data session. That needs a SIM with a data plan and an
explicit go-ahead (mobile data rules in `CLAUDE.md`), plus the userspace
side (QMI WDS, rmnet setup).

Firmware: `ipa_fws.mdt` and `.b00`-`.b04` come from the stock modem
partition's `/image`, like the modem's own files. `stage-firmware.sh`
stages them (with `FW_MODEM=1`) into
`lib/firmware/qcom/sm6125/motorola/doha/`. They are Qualcomm/Motorola
firmware and are never committed. Config: `CONFIG_QCOM_IPA=y` and
`CONFIG_RMNET=y` in `config-doha.fragment` (the arm64 defconfig has them
as modules, and the initramfs does not load modules).

### IPA power across modem restarts (#328, patch 0222)

#328: the first modem restart after a cold boot resets the whole SoC.
Desk analysis (`~/doha/mainline/m5-orchestration/research/ssr-328-compare.md`)
found that mainline IPA keeps itself powered for a booting modem only on
the *first* boot, checked in `drivers/net/ipa` at `qg-risk-302` (no doha
patch touched that driver before 0222):

- `ipa_uc_power()` (ipa_uc.c) takes a runtime-PM reference at
  `QCOM_SSR_BEFORE_POWERUP`, guarded by `static bool already`. It is
  dropped by the microcontroller's INIT_COMPLETED response, which only
  comes once: after that the modem gets `skip_uc_load = 1` and the uC
  stays loaded.
- At the same event `ipa_smp2p_notify_reset()` drops the reference that
  `ipa_smp2p_notify()` took for the previous modem session.
- The booting modem asks "is the IPA clock on?" over SMP2P; the answer is
  `pm_runtime_get_if_active()`, so "off" (and no reference) if the IPA
  already autosuspended (500 ms).

So on a restart nothing holds the IPA while the modem boots (0.44-0.67 s
from BEFORE_POWERUP to "running" in the p328 logs). Downstream
`rmnet_ipa.c` calls `ipa3_proxy_clk_vote()` at every
`SUBSYS_BEFORE_POWERUP` and drops it in `ipa3_q6_handshake_complete()`
after an SSR boot.

Patch 0222 does the same: `ipa_modem_proxy_get()` takes a reference at
every BEFORE_POWERUP (before the old session's reference is dropped), and
`ipa_modem_proxy_put()` drops it once `ipa_qmi_ready()` has started the
modem, or at AFTER_SHUTDOWN if the modem went down before that, or at
deconfig. An atomic flag keeps it to one get and one put per boot, so
repeated restarts do not leak. The first-boot uC reference is unchanged.

Debug: `ipa.ssr_debug=1` (cmdline) or
`echo 1 > /sys/module/ipa/parameters/ssr_debug` logs `ssr-dbg <step>:
runtime <status> usage <n> ...` at each SSR event, at the modem's clock
query (`clock query: on/off`) and around the proxy drop. Test plan T1
in the research note uses it: on an image without 0222 it shows whether
the IPA was `suspended` at the clock query of the first restart; with
0222 the query should say `on`.

Status: compile-checked only (`drivers/net/ipa/` with W=1, clean); not
built into an image, not run on the phone.

**Result on the phone (2026-12-24, p1226-ssr1)**: image p1226 (kernel
p1223q, with 0222), test unit without SIM, Wi-Fi turned off by
`ssr-check.sh go` before the trigger. Logs:
`~/doha/mainline/logs/p1226-ssr1/` (`ssr-go.txt`, `dmesg-post.txt`,
`logcat.txt`, `wifi-after.txt`); #328 comment 19901.

- No SoC reset: uptime 85 s before, 88 s after the trigger.
- The modem restarted: "stopped remote processor modem" at 87.73 s,
  "remote processor modem is now up" at 88.38 s.
- 0222 worked as designed: `ssr-dbg powerup voted: runtime active usage
  1 ... modem_proxy 1` at 87.77 s (before the modem boots), `proxy
  dropped: ... usage 0 ... modem_proxy 0` at 88.92 s, after `modem
  started`. Counters back to 0/0.
- No crash marker, no IPA/modem/remoteproc error line in dmesg.

Open points: (1) Wi-Fi turned back on failed twice with `failed to send
qmi config: -22`, see "Wi-Fi after modem restart" below (the third try
by Android's Wi-Fi recovery worked). (2) `ssr-check.sh` reported FAIL
only for "no rmnet_data interface after 60s", which is a false FAIL with
no SIM (rmnet_data was never up before the trigger); fixed in
`ssr-check.sh` by item 929a (`fc54d6eb`, requires rmnet_data back only
if it was up). (3) Not tried yet: a restart with Wi-Fi on (the case that
crashed before 0222) and repeated restarts (backlog 943).

Why the later restarts in p328h3 survived without 0222 (desk check
2026-12-22, backlog 534; lines are in `dmesg-live.txt` of
`~/doha/mainline/logs/p328h*`). **The logs cannot show it, and they do not
support "IPA already resumed by traffic".** Facts:

- The three runs are the same image (`uname` #4, 08:18) without 0222, so
  they contain no `ssr-dbg` and no `clock query` line: IPA runtime state
  at the modem's clock query was never logged. The only IPA lines are the
  `received modem stopping/offline/starting/running event` ones.
- The resets: p328h ends at 103.366 (line 2893) and p328h2 at 94.121
  (line 2878), both on the `failed to announce new service` line right
  after `modem is now up` (p328h 2892, p328h2 2876), i.e. the first
  restart after cold boot on the stop+start path. The gap before the
  start does not decide it: p328h waits 5 s (stopped 97.64, line 2885;
  powering up 102.67, 2887), p328h2 only 5 ms (stopped 93.516, line 2871;
  powering up 93.521, 2872), and both reset.
- p328h3 never ran that plain path first. Its first restart (H3a, line
  2876) is the crash path, Wi-Fi off, 28 ms between `offline` (96.847,
  2887) and `starting` (96.875, 2889), and survived (the same line 2893
  `failed to announce new service` at 97.466 is followed by normal log
  to 561 s). This is the "crash path with Wi-Fi off survives" row noted
  under the trigger sequence.
- Every later p328h3 restart ran with a diagnostic parameter from
  `diagnostic-params.diff`, so none repeats p328h's sequence: H3c (168.3,
  line 2922) and H3d (236.0, 2958) set `skip_shutdown` and `skip_stop`
  (`graceful shutdown skipped` + `smp2p stop request skipped`, 2925-2926
  and 2961-2962); H3f/H3g (3007, 3032) acked via ssctl but held the proxy
  votes (`proxy votes held for shutdown`, 3011 and 3036); H3h (3050,
  3061) crashed with the held votes. H3d is H1 with a 5 s gap
  (`stopped` 236.253, line 2965; `powering up` 241.275, 2966) and Wi-Fi
  on, and survived; the visible difference from H1 is the missing smp2p
  stop bit, and it is also a later restart. Those two are not separable
  in these logs.

So the first-vs-later split is confounded with path (crash vs stop) and
with the diagnostic parameters, and an IPA-suspend explanation cannot be
checked without the state it depends on. What the next run needs: the
`ssr-check.sh` run on an image with 0222's `ssr_debug` code but with the
`ipa_modem_proxy_get()` call disabled (or any no-0222 build plus
`ipa.ssr_debug=1`), plain stop path first, no diagnostic parameters. Then
the line `ssr-dbg ... clock query: on|off` with `runtime <status>` at the
first restart says whether the IPA was `suspended` (the 0222 hypothesis)
and, on a second restart in the same boot, whether that differs. Without
it a "survived" cell says nothing about 0222.

How 0222 relates to the `ssr-328` patches (desk check 2026-12-22, #328).
Branch `ssr-328` carries two ath10k patches numbered 0175/0176 that
predate master's numbering. Its 0176 ("recover cleanly when FW comes back
with Wi-Fi off") is the same patch as master's 0175 (identical patch-id)
and is already in kernel branch `p1223b`. Its 0175 ("keep MSA assigned
across a modem restart") is the old unproven MSA patch that was dropped
on purpose (comment 11659; MSA is mostly ruled out as the cause). 0222
touches only `drivers/net/ipa/`, the others only ath10k `snoc.c/.h`, so
they are independent: 0222 does not replace them and does not need them.
Apply checks on `p1223b` (8ab6cd544): the ssr-328 0175 applies, its 0176
fails because it is already there, and 0222 from `ipa-ssr-328` fails
(alone too) because `p1223b` already has the earlier version of 0222
(kernel commit ad1d0a3b6, master's patch). That branch's 0222 is the
reviewed refresh (mutex, `resume_and_get`, checkpatch comment) and
applies on the parent of ad1d0a3b6, so it must be merged as a replacement
of master's 0222, not stacked. `ssr-328`'s patches need no merge.

### Wi-Fi after modem restart (#328, p1226-ssr1, desk 2026-12-24)

**Summary: Wi-Fi did come back. Android turned it on too early: the
WLAN firmware (which runs on the modem) refused the config until about
4 s after the modem was up. The third try worked.** `wlan0` showing
`NO-CARRIER ... DORMANT` afterwards is expected: the test unit has no
saved network (`CTRL-EVENT-CONNECTED` appears nowhere in that boot's
logcat, before or after the restart).

Timeline (`dmesg-post.txt`/`dmesg-final.txt`; logcat 08:59:36 = dmesg
89.5 s):

| dmesg | event |
|---|---|
| 87.03 | trigger; Wi-Fi already off (`svc wifi disable` at 08:59:33) |
| 87.73 / 88.38 | modem stopped / modem up |
| 88.38, 88.40 | qrtr ns: `failed to announce new service`, `failed while handling packet from 0:-2` (announcing local servers to the restarted node; harmless here, see below) |
| 89.5 | `svc wifi enable` (`ssr-check.sh` restores Wi-Fi) |
| 89.77 | `config request rejected: 90`, `failed to send qmi config: -22`, `failed to enable wcn3990`, `Could not init hif: -22`; HAL `Failed to start legacy HAL` |
| 91.95 | same again (WifiController self-recovery, 2 s later) |
| 92.24 | `firmware ready, device off: recovery not needed` (patch 0175 path) |
| 94.61 | third start: `wpa_supplicant` started |
| 95.56 | `chan info: invalid frequency 0`: a WMI scan event, so the firmware is up and scanning |

Where the -22 comes from (kernel `~/android/doha-mainline-kernel` at
`78728333c`, v7.4 + our patches):

- `ath10k_snoc_hif_power_up()` (snoc.c:1103) -> `ath10k_snoc_wlan_enable()`
  -> `ath10k_qmi_wlan_enable()` (qmi.c:515) ->
  `ath10k_qmi_cfg_send_sync_msg()`. The firmware answers the
  `QMI_WLFW_WLAN_CFG_REQ_V01` (the CE/shadow-register config, sent before
  the `WLAN_MODE` request) with result failure, error 90 =
  `QMI_ERR_INCOMPATIBLE_STATE_V01` (include/linux/soc/qcom/qmi.h:92);
  qmi.c:501 logs "config request rejected: 90" and returns `-EINVAL`.
  So it is not a malformed field: the firmware is in the wrong state.
- So the WLFW service *was* back on qrtr (it answered); the qrtr ns
  errors at 88.4 s did not stop it. After a restart
  `ath10k_qmi_new_server()` -> `ath10k_qmi_event_server_arrive()`
  (qmi.c:808) runs with `fw_ready = false` (cleared in `del_server`,
  qmi.c:1015) and does the full handshake again: indication register,
  host cap, MSA info, MSA ready, cap; then MSA_READY_IND -> BDF download
  and cal report (qmi.c:918). The firmware sends `FW_READY_IND` when it
  has finished (92.24 s, ~3.9 s after "modem is now up").
- Nothing in ath10k waits for that. `hif_power_up` only needs the QMI
  handle; `ATH10K_SNOC_FLAG_RECOVERY` (set by `FW_DOWN_IND`, snoc.c:1433)
  is not checked there. Wi-Fi on between server-arrive and FW_READY
  therefore sends WLAN_CFG to a firmware that is still initialising.
- Downstream msm-4.14 has the same guard but never hits it:
  `icnss_wlan_enable()` (`~/android/doha-kernel`
  drivers/soc/qcom/icnss.c:2417) returns `-EINVAL` "FW down, ignoring
  wlan_enable" unless `ICNSS_FW_READY` is set, and icnss only calls
  qcacld's reinit/probe from the FW_READY event, so the host driver is
  never powered up before the firmware is ready.
- Upstream: no fix for this in v7.4 (the tree is v7.4); a web search
  (2026-12-24) found nothing newer about it. Related upstream work is
  only the modem-stop vs crash split (`ATH10K_SNOC_FLAG_MODEM_STOPPED`,
  2021), which is in our tree.

Impact: the same window exists after a modem *crash*. Android's
WifiController retries (2 s recovery delay) and won here on the third
try, but its self-recovery is rate-limited, so a slower firmware or a
user toggling Wi-Fi at the wrong moment can leave Wi-Fi off. With Wi-Fi
*on* during the restart the path is different (FW_READY with the device
on queues `ath10k_core_start_recovery()`), not covered by this run.

Candidate fix: patch **0243** (`mainline/patches/0243-wifi-ath10k-snoc-wait-for-FW_READY-before-power-up-a.patch`,
compile-tested (clang, W=1), not run). New flag `ATH10K_SNOC_FLAG_FW_DOWN`,
set at `FW_DOWN_IND`, cleared at `FW_READY_IND`; `hif_power_up()` waits on
a wait queue (10 s timeout, then `-ETIMEDOUT`) while it is set, as icnss
gates on `ICNSS_FW_READY`. If the modem was stopped on purpose
(`MODEM_STOPPED`, no restart pending) it fails at once with `-ENODEV`
instead, and a stop during the wait wakes it. Unregister wakes it too.

Review (PR 902) found a race in the first version, which used a
`FW_WAIT` flag: `ath10k_start()` sets state ON under `conf_mutex` before
`hif_power_up()`, so a FW_READY handler that tested the flag before the
power-up set it, or after it was cleared, took the 0175 path, waited for
the mutex, saw ON and restarted the just-started device. Now a
generation count: the handler bumps `fw_ready_gen`, then clears FW_DOWN
(`smp_mb__before_atomic()` between); a power-up that sees FW_DOWN clear
reads the generation after `smp_rmb()` and stores it in `fw_up_gen` on
success. The 0175 path, under `conf_mutex`, skips the recovery when the
state is ON and `fw_up_gen` equals its generation: the device was
started against this firmware instance. A device started before the
crash has an older generation and is recovered as before.

Costs and limits: `ath10k_start()` holds `conf_mutex`, the wiphy lock
and rtnl for up to ~4 s after a restart. A crashed modem that
remoteproc doesn't restart costs the full 10 s per Wi-Fi on. On timeout
Wi-Fi on fails (state OFF; in the recovery path mac80211's restart fails
and the interfaces go down); the late FW_READY then finds the device OFF,
clears the crash flags, and the next Wi-Fi on works.

Next test: on an image with 0243, `ssr-check.sh go` with Wi-Fi off as in
p1226-ssr1, and Wi-Fi turned on right after the modem restart: dmesg
must show "waiting for firmware ready after modem restart", then
"firmware ready, device started after it: recovery not needed" (or
"device off" if Wi-Fi was turned on after FW_READY), and no
`config request rejected`; Wi-Fi up on the first try. Without 0243, the
cheap check is `svc wifi enable` only after `firmware ready` appears in
dmesg (should work first time). The Wi-Fi-on restart (backlog 943) also
needs a run on 0243 to see the recovery path is unchanged. Both runs
were done on p1229; neither reached the wait (next section).

### Which 0243 path ran on p1229 (#328, backlog 1013, desk 2026-12-24)

Run p1229-1, kernel p1229k (has 0243), dmesg in
`~/doha/mainline/logs/p1229-1/dmesg-after-ssr.txt`, verdicts in #254
comment 20641. **Neither run went through the wait** in
`ath10k_snoc_wait_fw_ready()`. Its line "waiting for firmware ready after
modem restart" is `ath10k_info`, the same level as the "device off" line
that did print, so it was not filtered: the wait never ran. Nor did
"firmware ready, device started after it".

**Wi-Fi on** (`ssr-go2-wifi-on.log`, variant without `svc wifi disable`):

```
[  294.700565] ssr-check: trigger 02752ab8d64b
[  295.621700] remoteproc remoteproc0: remote processor modem is now up
[  299.544672] ieee80211 phy0: Hardware restart was requested
[  300.084977] ath10k_snoc c800000.wifi: device successfully recovered
```

FW_DOWN_IND set FW_DOWN, but nothing powers up a device that is ON: the
restart only starts from FW_READY. FW_READY came about 3.9 s after "modem
is now up" (as in p1226-ssr1: 92.235 - 88.380 = 3.86 s), cleared FW_DOWN
and took the 0175 branch: state ON, `fw_up_gen` still the boot
generation, so neither "device off" nor "device started after it" (the
recovery branch prints nothing of its own), and
`ath10k_core_start_recovery()`. mac80211's restart then called
`hif_power_up()` with FW_DOWN already clear, so the wait returned at
once. This is upstream's design: since the WCN3990 crash recovery commit
(0e622f67e041, [lore](https://lore.kernel.org/linux-wireless/20181105100653.853B5607F7@smtp.codeaurora.org/T/))
a FW_READY after the first queues the restart work. **With Wi-Fi on the
race cannot happen**: the power-up is caused by FW_READY. What the run
does prove is that 0243's generation check does not suppress the
recovery of a device started before the crash (the older-generation
case).

**Wi-Fi off** (`ssr-go1.log`; Wi-Fi was on, so ssr-check disabled it
before the trigger and ran `svc wifi enable` at the end of its
post-check, which passed within seconds of "modem is now up"):

```
[  233.480271] servicemanager: ... IWifi/default ...   <- svc wifi disable
[  233.526348] ssr-check: trigger 2e268f0ffbfd
[  234.596944] remoteproc remoteproc0: remote processor modem is now up
[  265.190245] ath10k_snoc c800000.wifi: firmware ready, device off: recovery not needed
[  265.236786] init: Service 'wpa_supplicant' (pid 1669) exited with status 0 ...
[  265.997292] init: starting service 'wpa_supplicant'...
[  266.942885] ath10k_snoc c800000.wifi: chan info: invalid frequency 0 ...
```

The device was OFF at FW_READY, and Wi-Fi came up only after it
(supplicant at 265.997 s, first scan event at 266.94 s), so the power-up
found FW_DOWN clear. In p1226-ssr1 the same sequence (disable 86.985 s,
trigger 87.029 s) had the old supplicant gone at 87.28 s and Android
starting Wi-Fi at 89.5 s, 1.1 s after the modem was up and inside the
window: that was error 90. On p1229 the window held a Wi-Fi on request
too, but it never reached the driver before FW_READY.

The odd part: the 0175 line came 30.6 s after "modem is now up", not
~3.9 s, and the old supplicant exited 46 ms after it. The line is printed
after the handler takes `conf_mutex`, so it marks when the handler got
the mutex, not when FW_READY arrived. Likely, not proven: the disable,
46 ms before the trigger, reached `ath10k_stop()` (holds `conf_mutex`)
and its `hif_power_down()` sent WLAN_MODE OFF before FW_DOWN_IND had set
CRASH_FLUSH and RECOVERY (`ath10k_snoc_wlan_disable()` skips the message
only when both are set). The dying firmware never answered, and
`qmi_txn_wait()` ran into `ATH10K_QMI_TIMEOUT` (30 s), which
`ath10k_qmi_mode_send_sync_msg()` does not log. That held the FW_READY
handler (and with it the ordered QMI event queue) and Android's Wi-Fi
state machine until ~265 s. Either way it pushed the Wi-Fi on past
FW_READY.

**Verdict: the p1229 PASS does not prove 0243.** It shows the race did
not occur in either run, and that 0243 leaves the 0175 device-off path
and the Wi-Fi-on recovery working. The wait and the "started after it"
branch have not run on hardware.

**Test that would prove it:** a power-up while FW_DOWN is set. Start
with Wi-Fi off and settled (`svc wifi disable`, then wait until
`wpa_supplicant` has exited, at least 5 s, so no `ath10k_stop()` overlaps
the trigger). Trigger the restart, and run `svc wifi enable` as soon as
dmesg shows "remote processor modem is now up" (FW_READY follows ~3.9 s
later). PASS: "waiting for firmware ready after modem restart" before
FW_READY, then "firmware ready, device started after it: recovery not
needed", no `config request rejected`, no "Hardware restart was
requested", and Wi-Fi up on the first try. The gap between the two lines
is the wait (expect about 3 s). Without 0243 the same sequence gives
error 90, as in p1226-ssr1. Use `ssr-check.sh go --wifi-race` (backlog
1015), which does exactly this: Wi-Fi off, polls `pidof wpa_supplicant`
until it is gone for at least 5 s (refused, nothing stopped, if it is
still there after `SSR_WPA_T`, default 30 s), triggers, polls dmesg every
0.1 s for "remote processor ... is now up" and sends `svc wifi enable` at
once. Like `--wifi-on` it is refused unless Wi-Fi is on and connected
before. PASS needs the two 0243 lines in that order after the run's marker,
no `config request rejected`, and Wi-Fi connected again within
`SSR_TIMEOUT`. No "waiting for firmware ready" line is INCONCLUSIVE
("race not hit", exit 3: Wi-Fi came up after FW_READY), not a FAIL: run
again. Same modem-restore guard as `go`.
dyndbg is no substitute: `ath10k_dbg()` depends on the `debug_mask`
module parameter, and this kernel has `CONFIG_ATH10K_DEBUG` off
("kconfig debug 0" at boot), so the two `ath10k_info` lines are the
measurement. Searching the web turned up nothing about error 90 on
WLAN_CFG or a FW_READY wait in upstream ath10k (2026-12-24). The closest
match is the modem-stop patch that 0243's `MODEM_STOPPED` builds on
([lore](https://lore.kernel.org/all/20210922233341.182624-1-swboyd@chromium.org/T/)).

For the Wi-Fi-on run use `ssr-check.sh go --wifi-on` (backlog 1010): it
does not run `svc wifi disable` and leaves Wi-Fi alone at the end. It
refuses (exit 2, nothing stopped) unless Wi-Fi is on and connected
before the trigger, and the verdict also needs Wi-Fi connected again
within `SSR_TIMEOUT` s of the restart (`ni{WIFI ... CONNECTED` in
`dumpsys connectivity`). Look in dmesg for "Hardware restart was
requested" and "device successfully recovered" (p1229-1, 0243's recovery
path). Plain `go` stays the Wi-Fi-off case.

### SSR with a SIM present: expected sequence (#328, backlog 1049, desk 2026-12-24)

Written from source, NOT run: every modem restart so far (p1226 and
later) was without a SIM. The first SIM run is the owner's SIM session
(#328), with the free-data SIM in and never the paid-data one (CLAUDE.md:
mobile data costs money there; `ssr-check.sh` refuses that SIM, and any
unnamed SIM when the SIM operator name is empty). Sources read: rmtfs
`b30a3eb` (`rmtfs.c`), tqftpserv `eb4b9a0` (`tqftpserv.c`), the daemons in
qcom-open-daemons at the pinned commit (`radio-hal` `service.rs`,
`data.rs`, README "Mobile data"; `ril-core` `state.rs`; `netmgrd`
`daemon.rs`), `doha-modem.rc`.

**Who re-registers, and how**

| Piece | What happens when MPSS stops and starts again |
|---|---|
| kernel QRTR name server (`CONFIG_QRTR`, in-kernel `ns.c`) | The modem's QRTR endpoint goes away with the remoteproc stop: the name server drops every service of that node (`DEL_SERVER` to every lookup, then `BYE`). The new MPSS boots and publishes its services again (`NEW_SERVER`: DMS, NAS, UIM, WMS, Voice, WDS, DPM, WDA, LOC, ...). Nothing in userspace restarts this. |
| rmtfs (`-s`, in `doha-modem.rc`) | It does **not** exit: `run_rmtfs()` publishes its service once and loops; `BYE` and `DEL_CLIENT` from the dead node only log (`rmtfs_bye`, `rmtfs_del_client`, no state to drop). The new MPSS looks the RMTFS service up, finds the same socket, and opens its EFS files again. It gets the same buffers back, so the modem's EFS writes of the old session are **kept** in memory (corrected 2026-12-30: `storage_open()` returns a handle that is still open, and the restart logs show no close and the same handles); only a restart of rmtfs or the phone loses them. It exits only on `-ENETRESET` (its QRTR socket was reset); init then restarts it and its `-s` start of the remoteproc finds it busy, harmless. |
| tqftpserv | Same: one QRTR service, `BYE` and `DEL_CLIENT` close that node's open transfers (`client_close_and_free`) and the loop goes on. The new MPSS asks again for its MCFG/PDC files (see "tqftpserv misses in the logcat: MCFG digests"). |
| pd-mapper (`CONFIG_QCOM_PD_MAPPER`, in the kernel) | Stays registered; the booting MPSS asks it for its protection-domain list again (service 66). Nothing to do in userspace. |
| IPA (0222, "IPA power across modem restarts") | Handles the modem's clock query and handshake; with 0222 no SoC reset (the open #328 question). |
| `radio-hal-open` | `service.rs` `run()`: `DEL_SERVER` ends `serve()`, then `detach()` (Android sees the radio `UNAVAILABLE`, `ril-core` `Event::ModemGone` forgets card status and NAS data and the pending ICCID read), log `modem services gone; waiting for them to come back`. `connect()` waits for DMS, NAS, UIM, WMS (Voice up to 0.5 s, else a thread adds it later), then `attach()`: log `attached to the modem's DMS, NAS, UIM and WMS services`, and the start-up queries are replayed. Data calls are all dropped (`dataCallListChanged` with none left); DPM Open Port and WDA Set Data Format are done again on the next call (`generation` counter, `port_open`/`format_set` reset). |
| `netmgrd-open` | Not installed or started by default (`disabled`); if it is run, a `DEL_SERVER` for DPM, WDA or WDS ends it and init restarts it. |
| Android telephony (RIL client in `phone`) | Radio state goes `UNAVAILABLE`, then the HAL's `radioStateChanged`; Android re-reads the SIM (`gsm.sim.state` can go through `NOT_READY` or `ABSENT` for a few seconds), re-registers (`mVoiceRegState`), and asks for the data call list. |

**Expected order with a SIM in** (times are what the mainline desk logs and
the HAL's retry rules suggest; none measured with a SIM):

1. `echo stop`, `echo start` to the modem remoteproc: dmesg `stopped remote
   processor ... ` then `remote processor ... is now up` (0.4-0.7 s apart).
2. logcat: `modem services gone; waiting for them to come back`.
3. A few seconds later the modem's services reappear: `attached to the
   modem's DMS, NAS, UIM and WMS services`. rmtfs shows new `open`/`alloc`
   lines in its `-v` log, tqftpserv new MCFG requests.
4. UIM: card status indication, then the ICCID read (the HAL reads it at
   every card status; retries 1, 2, 4, 8, 16, then every 30 s). `gsm.sim.state`
   returns to the value from before the run (`READY`, or `LOADED` per slot
   on Android 17), `gsm.sim.operator.alpha` is the same operator.
5. NAS: registration; `mVoiceRegState=0` again (the check `service state
   as before`). IMS/VoLTE is not provided by the open HAL (README: IMS
   exception not added), so there is nothing IMS to re-attach on mainline.
6. Data: nothing happens. `ril-core`/`data.rs` forgot "the switch was seen"
   at the restart (`forget_choice`), so Android has to report its switch
   again; with the switch off (the run's precondition) there is no
   `setupDataCall`, no `rmnet_data` link and no `MOBILE ... CONNECTED`.

**Mobile data must stay as before.** The run starts with data off (the
preflight refuses otherwise). Four independent things keep it off after the
restart: Android's switch (off), the kill switch
`persist.vendor.radio.open.data` (read at every `setupDataCall`; `0` keeps
data off whatever Android says, also over a reboot), the HAL's per-SIM
approval (`data_sim`: the switch must have been turned on with this very
SIM in), and the wizard state. The paid-data SIM never goes in; if data
came up with it anyway, turn it off by hand (`svc data disable`) and set
`setprop persist.vendor.radio.open.data 0` as root. Do not trust
`settings get global mobile_data` (stayed `0` while data was on on 24.0):
use `dumpsys connectivity` (`ni{MOBILE ... CONNECTED`) and
`ip addr` (any `rmnet_data*` address, IPv6 too).

**Pass markers** (SIM in, free-data SIM only):
- `gsm.sim.state` is back to the pre-run value within the run's timeout
  (script INFO `SIM state back as before`), operator unchanged.
- logcat has `modem services gone` once, then `attached to the modem` once
  more than before; `radio-hal-open` is the same pid (it does not crash).
- `mVoiceRegState` as before; no `rmnet_data` address and no `MOBILE
  CONNECTED` (the existing `mobile data still off after the restart`).
- No `setupDataCall refused` line is a failure: a refusal is the gate
  working (`DATA_SETTINGS_DISABLED`); it only shows Android asked.

**The radio stayed off after every restart until #1029** (seen
2026-12-27, image p1247, `~/doha/mainline/logs/modem-crash-noservice-2026-12-27/`).
The WLAN firmware asserted during s2idle (`wal_css_handle_sleep_failure`)
and took the modem down. An hour later the owner put the data-plan SIM in: SIM
`LOADED`, but no reception and no operator name.
- The restarted modem reports operating mode shutting-down (5) and stays
  there. At a cold boot it also starts in that mode, but goes to low power by
  itself 8 to 18 s after the HAL attaches (10 logs).
- `radio-hal-open` reported `UNAVAILABLE` for it, and Android sends no
  `setRadioPower` in that state, so nobody told the modem to go online.
  p1226-ssr1, p1229-1 and p1230-1 ended the same way; those runs had no SIM
  and `ssr-check.sh` didn't look.
- By hand: `qmi-probe radio on` as root. The modem accepts it from
  shutting-down and was registered on LTE about 1 s later.
- Fix (qcom-open-daemons branch `ssr-radio-1029`): shutting-down counts as
  radio off, at once after a modem restart and after 30 s at a cold boot.
  Android then turns the radio on, unless airplane mode is on.
- **Why at once:** the first version waited 10 s after a restart
  (`~/doha/mainline/logs/ssr-radio-1029/`, 2026-12-27, data-plan SIM in,
  `ssr-check.sh go --wifi-on`). Home LTE came back 12 s after the services
  went away and the script passed, but mobile data could not be turned on
  any more (`svc data enable` did nothing). The SIM had loaded while the
  radio was unavailable; Android's `MultiSimSettingController` then clears
  its state ("Radio unavailable on phone 0, clearing sub info initialized
  flag") and leaves `defaultDataSubId=-1` (`dumpsys isub`; voice and SMS
  too) until the next SIM load. Restarting the HAL repaired it.
- **Second version, checked on the phone** the same day
  (`~/doha/mainline/logs/ssr-radio-1029-v2/`): attached 20:25:20.99, going
  online refused once (error 52, still starting) and accepted 0.5 s later,
  home LTE at 22.5, 1.5 s after attach. The default data SIM stayed set and
  mobile data came up when turned on. The script's only FAIL was Wi-Fi: the
  screen was off, and then Android doesn't look for known networks on this
  driver ("PNO is not available", #1031); it rejoined 5 s after the screen
  went on. So keep the screen on for `--wifi-on`. Not tried: a real firmware
  crash, a cold boot and airplane mode with this version.
- To try a rebuilt HAL without flashing: copy it to a tmpfs mounted from
  init's namespace (`nsenter -t 1 -m`; `/data` is nosuid, so init can't
  start it from there), `chcon` it to the original's label and bind-mount it
  over `/vendor/bin/hw/`. Do the same with `libril_core_rust.dylib.so`: the HAL
  links it dynamically, and an old one with a new HAL crash-loops.
- `ssr-check.sh` now fails if Android's `mRadioPowerState` (`dumpsys
  telephony.registry`: 0 off, 1 on, 2 unavailable) isn't back to its value
  from before the restart. That works without a SIM. It also
  compares `defaultDataSubId`.

**Failure signs**
- `gsm.sim.state` stays `ABSENT`/`NOT_READY`: UIM service never came back
  or the card status/ICCID read failed; read logcat for the HAL's
  retry lines and dmesg for modem errors; try a second `check`.
- `radio-hal-open` gone, or logcat shows `modem services gone` with no later
  `attached`: the modem never published its services (rmtfs/tqftpserv
  not served: look for their `-v` output and `qrtr-lookup`).
- `modem services gone` twice in a row without `attached`: a crash loop of
  the modem; stop the run, read pstore (`ro.boot.powerup_reason`).
- Data up (`MOBILE CONNECTED` or an `rmnet_data` address) without the owner
  turning it on: FAIL; turn it off and record the HAL's gate log lines.
- The IPA/SoC reset of #328 itself: see the checks above.

**What `ssr-check.sh` prints for this** (INFO only, after the modem is back,
and only if a SIM was in before the trigger; the verdicts stay with the
existing PASS/FAIL lines): SIM state before/after, the last
`radio-hal-open` lifecycle lines from logcat, the data policy (kill switch,
Android's switch, operator, `MOBILE` entries and `rmnet_data` addresses) and,
if data is up, whether the SIM is the free-data one. Selftest cases:
`siminfo_*`.

**Other stacks on the same hardware** (not used here): ModemManager treats
a vanished QRTR modem as removed and probes it as a new device when the
services return, with a fresh SIM read, rather than resuming the old state.
Mainline kernel patches describe the same name-server behaviour: rmtfs
publishing once and the modem being restarted by the remoteproc
(`q6v5-mss` `new_server`/`del_server` RFC), and clients that see
`ENETRESET` closing and reopening their socket.

Sources: [RFC q6v5-mss sync with RMTFS QMI service](https://spinics.net/lists/linux-soc/msg06289.html),
[qrtr ENETRESET / duplicate NEW_SERVER thread](https://lists.openwall.net/netdev/2023/09/03/6),
[ath10k reboot regression, rmtfs SIGTERM del_server](https://lore.kernel.org/all/20200430053934.GA9449@Mani-XPS-13-9360/T/),
[ModemManager QRTR support issue](https://gitlab.freedesktop.org/mobile-broadband/ModemManager/-/issues/386).
Not found online: a write-up of ModemManager or oFono re-probing after a
mainline SSR on sdm845/sm6125; that line is from reading the QRTR
mechanism, not from a report.

### ssr-check.sh: running the first modem SSR (#328)

`mainline/android/ssr-check.sh` (PR 497) runs the modem restart that #328
needs, on a phone with 0222, and checks the result. It is a host script
that talks to the phone with adb. Modes:

- `check` (default): read-only preflight. Changes nothing on the phone.
  Exit 0 if all preflight checks pass ("preflight OK"), 1 otherwise.
- `go`: preflight, then one modem restart and the post-check. Exit 0 when
  all post-checks pass, 1 when the post-check fails, 2 when it refuses
  (failed preflight).
- `selftest`: runs the script against a fake adb on the host. Touches no
  phone.
- Any other argument: usage, exit 64.

Env: `ADB` (default `adb`), `ANDROID_SERIAL`, `SSR_TIMEOUT` (post-check wait, default 60 s), `SSR_POLL` (poll
interval, default 2 s), `SSR_RADIO_S` (time between two equal reads of the
radio state, default 3 s), `SSR_GUARD_S` (length of the phone-side guard, see
below).

The phone's shell is 32-bit (ANDROID-USERSPACE.md, "Shell arithmetic on the phone is 32-bit"), so
the numbers are bounded before any modem action; each refusal exits 2:
- `SSR_TIMEOUT`: at most 8 digits, no leading zero (`REFUSED  SSR_TIMEOUT=...`).
  A non-number falls back to 60.
- `SSR_GUARD_S`: digits only, at most 8, no leading zero, and it must be
  greater than `SSR_TIMEOUT` and at most 3600. Default `SSR_TIMEOUT`+45.
  The refusal reads `REFUSED  SSR_GUARD_S='<n>': must be greater than
  SSR_TIMEOUT (<t>) and at most 3600`. Without the bound, 0 ended the guard
  at once and 99999999 meant it never fired (PR 866, #328).

**Preflight** (`check`, and again in `go`). All must pass:

- 0222 present: `/sys/module/ipa/parameters/ssr_debug` exists (only 0222
  adds it).
- IPA `runtime_status` is readable (`5840000.ipa`).
- The modem remoteproc is found by name (`modem`, `mpss` or `4080000`)
  and its state is `running`.
- No call: every `mCallState` in `telephony.registry` is 0.
- Mobile data off: no `ni{MOBILE ... CONNECTED/CONNECTING` in
  `dumpsys connectivity`, and no non-fe80 address on `rmnet_data*`. An
  unreadable state counts as "on".
- The SIM operator is printed (`gsm.sim.operator.alpha`). In `go`, a SIM where
  data costs money refuses the run.

The script never turns mobile data on. If it is on, the preflight says to
run `svc data disable` by hand.

**What `go` needs before it runs:**

- The owner's go, in the chat. (Until 2026-12-27 this was a token file the
  owner had to create for each run. Dropped at the owner's request: with
  0222 the restart no longer resets the phone.)
- The preflight passes twice: once before `adb root`, and again after
  `adb root` and `wait-for-device`, right before the trigger.
- No SIM where data costs money in the phone.
- No active call.
- Mobile data off.

**What `go` changes, and how it is put back:**

- `svc wifi disable` (Wi-Fi off for the run; not with `go --wifi-on`).
- `echo 1 > /sys/module/ipa/parameters/ssr_debug`.
- A marker line `ssr-check: trigger` is written to `/dev/kmsg`, so the
  post-check can find the dmesg lines after the trigger.

A trap on EXIT, INT and TERM restores them: `ssr_debug` goes back to 0,
and Wi-Fi is turned on again only if `settings get global wifi_on` was 1
before the run. If adb is unreachable at that point, the script prints a
WARN and does not restore; then restore by hand.

**The trigger.** As root, the modem remoteproc is stopped and started:
`echo stop > /sys/class/remoteproc/<modem>/state`, then
`echo start > ...`. On an unfixed kernel this can reset the whole SoC
(the #328 bug).

**Post-check** (polls for up to `SSR_TIMEOUT` seconds for the modem to be
`running`, then up to `SSR_TIMEOUT` more for the radio, the default data SIM
and the service state together; the rest is checked once):

- Reset: adb gone for the whole timeout means the SoC reset (FAIL). Uptime
  lower than before means the phone rebooted (FAIL).
- Modem remoteproc `running` again.
- At least one `rmnet_data*` interface back.
- `radio-hal-open` running.
- Android's radio power state and default data SIM as before (#1029). `go`
  refuses when the radio is already unavailable, or a loaded SIM has no
  default data SIM, before the trigger: a failed run leaves that behind, and
  a rerun would take it for normal. Reboot first.
- Voice registration state (`mVoiceRegState`) as before the trigger.
  A change is a FAIL that says it may need more time: re-run `check`.
- The dmesg lines after the trigger marker that match ipa, modem, rproc,
  remoteproc or ssr are printed (last 40).
- No crash marker after the trigger: `kernel panic`, `watchdog bite`,
  `fatal error`, `crash`, or `clock query: off` (the IPA was off at the
  modem's clock query, the case 0222 is meant to prevent).
- No IPA/modem/rproc line with `error`, `fail`, `timeout` or `timed out`.

**Reading the output.** Each check prints `PASS` or `FAIL`. `INFO` and
`WARN` lines are not verdicts. `INCONCLUSIVE` (exit 3) means that something
couldn't be read, or that `--wifi-race` missed the race. A run whose only failures are "may need more time" or "not running within
...", with adb still reachable, is the one to repeat with `check` before
drawing a conclusion. Exit 0 means every check passed. For a reset (adb
gone, or uptime went back), read the pstore before anything else:
`adb shell cat /sys/fs/pstore/console-ramoops-0` and
`ro.boot.powerup_reason`, as the script's messages say.

**Logs.** The script writes no log file. Everything goes to stdout and
stderr (stderr of adb is dropped). Capture a run with
`ssr-check.sh go 2>&1 | tee <file>` and keep the file with the #328 notes.

## Android (M7b, #184)

The modem under Android init in the mainline product
(`mainline/android/`, ANDROID-USERSPACE.md section 18), the same
services as the test init above, with one difference that matters: **no
EFS in the image**. rmtfs reads each phone's own EFS partitions.

Tested 2026-12-05 on `<test-unit>` (XT2019-1, no SIM), build
`m7b-184a` (kernel unchanged), unattended: `test-boot.sh run ... super`,
then `test-boot.sh modem m7b-184a-run1` at 71 s (logs in
`~/doha/mainline/logs/m7b-184a-run1/`: `modem.txt`,
`qrtr-lookup.txt`, `logcat.txt`, `dmesg.txt`).

```
36.0 s  init: processing action (post-fs-data) from (/vendor/etc/init/doha-modem.rc:35)
38.5 s  doha-rmtfs-prep: EFS partitions read-only, slot b
49.2 s  init: starting service 'vendor.rmtfs'...
49.8 s  remoteproc remoteproc0: powering up modem
51.7 s  remoteproc remoteproc0: remote processor modem is now up
        rmtfs: [RMTFS] open /boot/modem_fs1 => 0 (0:0)
        rmtfs: [RMTFS] open /boot/modem_fs2 => 1 (0:0)
        rmtfs: [storage] failed to open '/dev/block/by-name/fsg' ... (then fsg_b:)
        rmtfs: [RMTFS] open /boot/modem_fsg => 2 (0:0)
        rmtfs: [RMTFS] alloc 0, 2097152 => 0xf4201000 (0:0)
54.1 s  ath10k_snoc c800000.wifi: qmi chip_id 0x120 chip_family 0x4007 board_id 0xff soc_id 0x40670000
57.0 s  ath10k_snoc c800000.wifi: htt-ver 3.79 wmi-op 4 htt-op 3 cal file max-sta 32 raw 0 hwcrypto 1
```

- **The modem runs under Android init**: remoteproc0 `running` with
  `qcom/sm6125/motorola/doha/modem.mdt` from `/vendor/firmware`, still
  `running` a minute later and at 267 s; no crash, SSR or `PDM:` line.
  rmtfs and tqftpserv kept their pids. ADSP and CDSP stay offline (no
  firmware in the product; their own tickets).
- **rmtfs served the EFS from the phone's partitions**: the three opens
  and the allocation at the carveout, as with the test init; rmtfs ran
  as `rmtfs -r -P -o /dev/block/by-name -S b -s -v`. `fsg` resolved to
  `fsg_b` (the boot slot; identical to `fsg_a`).
- **EFS untouched**: `blockdev --getro` is 1 for modemst1, modemst2,
  fsc, fsg_a and fsg_b, and their sha256 didn't change over the test
  minute (compared on the phone, not printed). No write requests reached
  rmtfs in that time.
- **tqftpserv served** `wlanmdsp.mbn` (asked as
  `/readonly/vendor/firmware_mnt/image/wlanmdsp.mbn`, 3 times) and the
  `/readwrite` files (`dhob_report.txt`, `mcfg.tmp`; created under
  `/data/vendor/tmp/tqftpserv`). It doesn't have what it didn't have
  for #150 either (the `modem_pr/mcfg/...dig` paths, `datablock/*`,
  `mot_rfs/imei_sv`, `ota_firewall/ruleset`, `ticf.bin`, the first
  read of each `/readwrite` file); none stopped the boot.
- **QRTR**: `qrtr-lookup` lists 43 services, 40 on node 0 (the modem):
  NAS, WDS, DMS, UIM, Voice, WMS, IMS QMI priv, PDC, IPA control,
  Location, the modem EFS service, Time, Coexistence and **WLFW (69, port
  103)**, plus the kernel's own (service registry locator on node 1).
- **wlan0 appears** from ath10k_snoc 2.3 s after the modem is up
  (`/sys/class/net/wlan0`, device `c800000.wifi`, down: nothing brings
  it up yet, no Wi-Fi HAL; M7c). Same firmware and board data lines as
  WIFI.md; random MAC as there.
- No mobile data: no RIL talks to the modem, no `rmnet` interface, no
  address except `dummy0`'s link-local, `dumpsys connectivity` lists no
  mobile network.
- `sys.boot_completed=1` by 151 s, as in M5/M7a.
- `m7b-184b` (review fixes: `stdio_logcat.c` drains its pipes at exit,
  stricter EFS check in `container-build.sh`), run `m7b-184b-run1`:
  the same, modem up at ~50 s, rmtfs' three opens and the alloc, EFS
  ro=1 and unchanged, 40 modem services with WLFW, `wlan0`, no crash.
  An early-exit test (`rmtfs -Z`, `tqftpserv -Z` with stdio on
  `/dev/null`) put their error lines in logcat.

Timing note: init ran the `efs_ro && tqftpserv=running` trigger 10 s
after both were true (probably queued behind the rest of
`post-fs-data`; not looked into); the modem is still up long before
anything needs it.

**Variant safety and publishing.** The EFS comes from each phone, so
the image holds no IMEI or calibration and has no serial check: on
another doha it serves that phone's own EFS, read only. Untested on
other units. The modem firmware in `/vendor` is the test unit's
(`modem_a` backup); every doha should run the same Motorola firmware
with its own EFS, but a unit on a different modem firmware release would
pair its EFS with this firmware (untested; with `-r` nothing it does is
written back). Since #1091 each phone's own `modem_<slot>` is mounted instead, like
the 4.14 build's `/vendor/firmware_mnt`, which removes that and the modem's
firmware from the image (`FIRMWARE.md`). The images still carry small files of
Motorola (touch, vibrator, speaker, GPU microcode): don't publish them.

### How it works

- **Binaries** (`mainline/android/modem/Android.bp`): rmtfs, tqftpserv
  and qrtr-lookup from linux-msm, built by Soong as vendor binaries at
  the commits in `mainline/userspace/pins.txt` (the same pins as the
  test init's static builds; `build-userspace.sh` reads that file too).
  Note: `pins.txt` points `qcom-open-daemons` at the LAN Forgejo URL
  (`<private-forgejo>/...`), so it only resolves on the build host.
  `build.sh sync` puts `modem/` and the sources (`git archive` of the
  pinned commits, from `~/android/doha-userspace-src`, cloned if
  missing) into `device/motorola/amogus_doha_mainline-modem/` of the
  tree, without upstream's `Android.bp` files: ours links libqrtr
  statically (`libqrtr_doha`, so no generic `libqrtr.so` name in
  `/vendor/lib64`), sets `-DANDROID` (rmtfs takes the sysfs path to
  `/dev/qcom_rmtfs_mem1`; tqftpserv serves `/vendor/firmware` and keeps
  `/readwrite` in `/data/vendor/tmp/tqftpserv`) and adds
  `stdio_logcat.c`: a constructor that, only when stdout is `/dev/null`
  (i.e. under init), sends stdout and stderr to logcat line by line,
  tagged `rmtfs` / `tqftpserv`; at exit it waits for the pipes to drain,
  so a daemon's last error isn't lost. A Soong namespace keeps the names local.
  qrtr-ns and pd-mapper aren't needed: both are in the kernel.
- **Init** (`modem/doha-modem.rc`), at `post-fs-data` (tqftpserv needs
  `/data`): `mkdir /data/vendor/tmp`, start `vendor.tqftpserv` and the
  oneshot `vendor.doha_rmtfs_prep`; once tqftpserv runs and the prep
  has set `vendor.doha.efs_ro=1`, start `vendor.rmtfs`:
  `rmtfs -r -P -o /dev/block/by-name -S <slot> -s -v`. With `-s` rmtfs
  finds the MPSS remoteproc itself (modalias `-mpss-pas`), writes
  `start` once it serves, and `stop` when it exits on SIGTERM/SIGINT.
  init's `stop` and a crash kill it with SIGKILL: the modem then keeps
  running without an EFS server until init restarts rmtfs, whose
  `start` fails harmlessly (already running). All three run as
  root, as Qualcomm's `rmt_storage` and `tftp_server` do on stock;
  SELinux domains come with enforcing.
- **EFS safety, two layers.**
  1. `-r`: as checked for #150, `fd_open()` then only calls
     `storage_populate_shadow_buf()`, which opens the partition
     `O_RDONLY`, reads it whole into a `calloc`'d buffer and closes it;
     `storage_pwrite()` writes into that buffer, `storage_sync()` is a
     no-op. With `-P -o /dev/block/by-name` the path is
     `/dev/block/by-name/<partlabel>` (modemst1, modemst2, fsc, fsg; fsg
     is tried as `fsg`, then `fsg_<slot>`). Nothing else in rmtfs opens
     a block device.
  2. `doha-partition-ro` (`modem/doha-partition-ro.sh`, at
     `post-fs`) sets the kernel's read-only flag (`blockdev
     --setro`) on persist, modemst1, modemst2, fsc, fsg_a and fsg_b, and
     `vendor.doha.ro.<name>=1` for each that took it. init mounts persist
     and fsg only then: on a writable device even a `ro,noload` ext4
     mount writes when there are orphan inodes.
     `doha-rmtfs-prep` checks it with `--getro`; only then does it set
     `vendor.doha.efs_ro=1`, so if any partition isn't read-only
     rmtfs and the modem stay off. With the flag the block layer refuses
     writes (`EPERM`), should rmtfs ever run without `-r`. The flag
     lasts until the next reboot. It also passes the slot to `-S`
     (`ro.boot.slot_suffix` without the underscore).
  `fsg_a` and `fsg_b` are identical on the test unit (backup hashes),
  as are `modem_a` and `modem_b`.
- **Firmware** (until p1261; since #1091 `qcom/sm6125/motorola/doha` is a link to
  the mounted modem partition, `FIRMWARE.md`), staged by `build.sh sync` like the zap shader
  (`stage-firmware.sh` with `FW_MODEM=1 FW_EFS=0 FW_WIFI=1`; the new
  `FW_EFS=0` leaves out the EFS copies and the serial, and `sync` stops
  if an `efs/` directory shows up anyway): `modem.mdt` + `.bNN`, the
  files tqftpserv serves (`mcfg_*.mbn`, `mbn_*`, `modemr/modemuw.jsn`,
  `wlanmdsp.mbn`) in `/vendor/firmware/qcom/sm6125/motorola/doha/`
  (the DT's `firmware-name` directory; tqftpserv looks in modem.mdt's
  directory under `firmware_class.path`), and ath10k's `firmware-5.bin`
  and `board-2.bin` in `/vendor/firmware/ath10k/WCN3990/hw1.0/`.
  `container-build.sh` checks they are in the build, and that no file
  named like an EFS image (`modem_fs*`, `modemst1`, `fsg_*`, `efs`) is.
- **Kernel:** unchanged (M5's `Image.gz` `f2f0ebde...`): rmtfs memory,
  QRTR, PD mapper and ath10k_snoc were built in since #150/#151.

### Bringing the modem online (#222)

Problem: the modem booted and published its QMI services, but reported
operating mode "offline" (3) right after start-up, refused Set Operating
Mode to online (QMI error 52) and so `mRadioPowerState` stayed 0.

**Cause: SMEM item 134.** Motorola's modem firmware reads a "unit info"
structure from SMEM vendor item 134 (device and radio name, carrier,
baseband, hardware revision, power-up reason, serial number). Motorola's
downstream kernel allocates and fills it before the modem starts; mainline
leaves it missing. Kernel patch 0072 (`CONFIG_QCOM_MMI_UNIT_INFO=y`, ported
from Motorola's `mmi_unit_info.c`, GPL-2.0) allocates 1024 bytes for item
134 and fills version 3 from `/chosen` and the command line, at
late_initcall (before the userspace start of the modem). The serial number
and barcode are never logged. With it the modem goes online; image
m9a-222i is the first one built from the clean series, tested without SIM.

What else is in place (each is needed on its own merits, none was the
cause):
- **persist rfs copy** (`doha-modem-rfs`): the modem asks tqftpserv for
  `/readwrite/` files, which on stock and LineageOS are persist's
  `rfs/msm/mpss/`. `doha-modem-rfs` (run from `doha-modem.rc` before
  `start vendor.tqftpserv`, as uid 2903, the files' owner) copies that directory from the phone's own
  persist into tqftpserv's directory, only when it is empty (first boot
  after a wipe). Upstream precedent: linux-msm/tqftpserv #41/#55,
  postmarketOS `moto-modem-rfs-setup`.
- **FSG image via rmtfs**: `fsg_a`/`fsg_b` are ext4 filesystems holding
  gzipped images `<device>[_dsds]_<radio>.img.gz`; stock's rmt_storage
  serves the gunzipped image as `/boot/modem_fsg`, while rmtfs served the
  raw ext4. `doha-modem.rc` mounts `fsg_<slot>` at `/mnt/vendor/fsg`;
  `doha-rmtfs-prep` picks the image from `ro.boot.device`, `ro.boot.dualsim` (adds `dsds_`)
  and `ro.boot.radio` (lower-cased; `ro.boot.fsg-id` variant first) and
  puts the unpacked image (a RAM copy, ~110 KB) in `/mnt/vendor/rmtfs`
  next to symlinks for `modemst1`, `modemst2`, `fsc`; rmtfs runs
  `-r -P -o /mnt/vendor/rmtfs -s -v`. Unknown radio or no match is logged
  and the raw partition stays; no other region's image is guessed.
  `modem/tqftpserv-fsg.patch` (applied by build.sh to the pinned tqftpserv)
  makes `/readonly/vendor/fsg/<x>` open `/mnt/vendor/fsg/<x>` read-only,
  after the usual `..` check, for the customer MBNs the modem asks for.

Tried and dropped:
- **MBN digests, then the whole mcfg tree under `modem_pr/`** (m9a-222d,
  -222e). The modem asks for `modem_pr/mcfg/configs/mcfg_{hw,sw}/` digests
  and lists, then every MBN the lists name. The partition holds them flat
  (`mcfg_hw.mbn`, `mcfg_sw.mbn`, no per-carrier MBNs), so
  `stage-firmware.sh` copied the one generic MBN to about 400 list paths.
  The modem opened them all and stayed offline: it was a guess and did not
  address the cause. Removed once item 134 brought the modem online
  without it. If a SIM run shows the modem needs carrier configurations
  it will ask for them again (tqftpserv logs the misses); a variant's
  carrier files would then be served from its own partition.
- **Mounting NON-HLOS** at `/vendor/firmware_mnt`: the pinned tqftpserv
  only reads the remoteproc firmware directory, so it would serve
  nothing without a patch. (Since #1091 that directory is a link to the mount, so
  no patch is needed.)
- `ota_firewall/ruleset`, `ticf.bin`, `datablock/slid_00` are not on the
  modem partition nor in persist's top level (names only checked); the
  misses are expected and harmless.

Safety (persist holds per-device calibration and IDs, EFS the IMEI):
- `blockdev --setro` on persist, modemst1, modemst2, fsc, fsg_a, fsg_b,
  each checked with `--getro` before use; if one can't be made read-only,
  `vendor.doha.efs_ro` stays unset and rmtfs and the modem stay off. The
  flag lasts until reboot; the block layer refuses writes (EPERM).
- init mounts persist `ext4 ro,noload,nosuid,nodev,noexec` (`noload`:
  no journal replay, which would write) at `/mnt/vendor/persist-ro`
  (0700), `doha-modem-rfs` copies, init unmounts. fsg is mounted
  `ro,noload`. Since #231 only init mounts: the platform's SELinux rules
  forbid it to vendor services, as they do `CAP_DAC_OVERRIDE`.
- SELinux (#231): a neverallow in `sepolicy/vendor/doha_modem.te` stops
  the build if any domain (except `su` on test builds) may write persist
  or the EFS partitions.
- rmtfs always runs with `-r`: it reads the EFS partitions into RAM and
  its writes never reach storage.
- `doha-modem-rfs` logs only the entry count, never names or contents.

Variants: each phone reads its own persist and fsg, so XT2019-1/-2,
single/dual SIM and ROW/ROWN/LATAM pick their own files; the unit-info
fields come from the boot loader's own `/chosen` and command line. Only
the test unit (XT2019-1, ROWN, dual SIM) is tested.

SIM provisioning (#222, qcom-open-daemons `radio-hal-222e`): once the modem
is online, radio-hal-open activates the USIM application itself through a
UIM provisioning session (logical channels and PIN lock included), because
nothing else on mainline does it; without it the modem reports no SIM.

## SIM session of 2026-12-16 (#222, #228, #251, #267, #268)

Image p1216d, test unit, with the owner and a SIM in. Logs:
`~/doha/mainline/logs/sim-session-2026-12-16/` (`results.txt`). Mobile data
stayed off throughout. The session script (`sim-session/`) reported its own
brightness check as FAIL because it read the wrong level; that check was
redone by hand (see `LCDB.md`). The table is what was seen; the owner's
ear and eye were the instrument for the call and SMS lines.

**Update, later on 2026-12-16 (image p1219c):** calls have sound both ways,
on the loudspeaker and on the earpiece, and hanging up on this phone works.
The table below stays as the record of p1216d; for call audio, go by
`AUDIO.md`, "Call audio on Android".

| Area | Result | Note |
|---|---|---|
| Registration (#222) | **works** | Home LTE about 2 s after the USIM became active; still registered minutes later. The modem reports data-centric usage after Android pushes the overlay value `config_default_cellular_usage_setting=2` (it was voice-centric before). |
| Outgoing call (#267) | **works** | The other phone rang, the call connected, and it ended here within half a second after the other side hung up. |
| Incoming call (#267) | **rings** | Rings, stops when the caller hangs up. Not answered. |
| Network during a call | as expected | Falls back from LTE to UMTS/HSPA for the call and returns to LTE. |
| Hearing the other side (#268) | **works** | On the loudspeaker. |
| The other side hearing us (#268) | **failed, twice** | Confirmed in a second call. Cause found afterwards: no microphone bias (`AUDIO.md` section 11). **Works since p1219c**, see the update above. |
| SMS send (#228) | **works** | Sent from the Messaging app, arrived on the owner's phone, marked as sent. |
| SIM inserted while running (#251) | **works** | No "restart device" dialog; card state error, absent, present; LOADED with the SIM's name about 20 s later. |
| SIM removed while running (#251) | **works, with a flaw** | No dialog, card absent at once, name cleared, no crash. 13 s later the modem reports card state error code 3 with no applications and Android shows `CARD_IO_ERROR` instead of `ABSENT`. The same happens when the phone starts without a SIM. Code 3 is probably "no ATR received" in libqmi (to check). Proposed: report that combination as absent; downside, a dead SIM would also show as absent. |
| Network name | **flaw** | `gsm.operator.alpha` has garbage bytes, probably a text-encoding fault in the radio service. The SIM's own name is fine. |

**Not tested in this session** (a list, not a failure):

- answering an incoming call, rejecting one;
- receiving an SMS, and sending to a non-existing number;
- alarm and keys (#256). Mobile data works since p1221a (#229); when it is
  allowed: ANDROID-USERSPACE.md, section 26;
- putting the SIM back after removing it (#251);
- registration with another SIM (the earlier LTE drop after about 16 s),
  and after 15 minutes or airplane mode on and off;
- the card-state-to-absent fix.

Done since, on p1219c: the far side hearing us, hanging up on this phone,
the earpiece and the speakerphone button.

Only the test unit (XT2019-1, dual SIM) and one SIM were used.

## SIM hot-swap run for the owner (#251, desk, 2026-12-23)

One page for the owner's swap run. Needs `mainline/android/test/simswap-251.sh`,
which is on master (#389), so every step below exists on master. The script has never run on the phone (only its selftest). The phone
must be the test unit `<test-unit>` on a mainline image with the modem up, USB
adb connected; any other serial is refused (exit 2).

**Mobile-data rules (CLAUDE.md).** Only the data-plan SIM goes in. Never the other one,
not even briefly: data on it costs money. Nobody runs `svc data enable`:
the script never does (its selftest fails if it ever does). The script keeps
data off by itself (`svc data disable`, `settings put global
device_provisioning_mobile_data 0`); after a wipe, run those two by hand
before anything else (the setup wizard stays unfinished, so Android keeps data
on for provisioning).

| # | Who | Action | What the script checks |
|---|-----|--------|------------------------|
| 1 | owner | Put the data-plan SIM in the tray, the other SIM stays out of the phone. | Not yet running. |
| 2 | desk | Pre-check: `adb shell getprop gsm.sim.operator.alpha` must print the data-plan SIM's name (`DataSIM` in the script; not another one, not empty). The script allows only that operator name (per SIM slot; another, unknown, empty or `,` keep data off and abort), but check by hand anyway. | Same check as the script's start, `check_sim`: any operator other than `DataSIM`, or a name that stays empty, aborts with exit 3 after a verified `svc data disable`; a phone-side guard keeps data off while the script waits for Enter. |
| 3 | desk | `bash mainline/android/test/simswap-251.sh [outdir]` (default `simswap-251-<date>-<time>`). | At start: serial guard, phone reachable, `svc data disable`, `settings put global device_provisioning_mobile_data 0`, logcat cleared, `boot_id` stored. |
| 4 | owner | Prompt `1-removed`: pull the tray, take the SIM out, put the empty tray back, press Enter. | Waits 16 s (the modem flips late), then up to 60 s for `gsm.sim.state` = `ABSENT`. |
| 5 | owner | Prompt `2-inserted`: put the data-plan SIM in, push the tray in, press Enter. | Up to 90 s for `READY` or `LOADED`; then the operator name is printed. |
| 6 | owner | Prompt `3-removed-again`: take the SIM out once more, Enter. | Same as 4. |
| 7 | owner | Prompt `4-reinserted`: put the SIM back, Enter. | Same as 5; ends with `svc data disable`. |
| 8 | desk | Read the last line: `ALL PASS (logs in <outdir>)` or `SOME STEPS FAILED`. | Exit 0 = pass, 1 = a step failed, 2 = no phone or wrong serial, 3 = another SIM in the phone or unreadable operator. |

After each of steps 4 to 7 the script prints `PASS:` or `FAIL:` per step, and
fails the step on any of: no matching SIM state in time; a restart prompt in
the logcat; `CARD_IO_ERROR`; `boot_id` changed (the phone rebooted);
no `android.hardware.radio` service in `service list`; mobile data up.
"Data up" means a `MOBILE ... CONNECTED` or `CONNECTING` entry in `dumpsys
connectivity`, or any address (IPv4, IPv6, not link-local) on an `rmnet_data*`
interface; an unreadable state counts as up. Per-step logs: `<outdir>/<step>.txt`
and `<step>-logcat.txt`.

**What stops the run.** At every prompt and while waiting, the script re-reads
`gsm.sim.operator.alpha`. If it reads another name, the script turns data off, prints
`ABORT ... Use the DataSIM only. Mobile data was turned off.` and exits 3: take
that SIM out and start over. If adb drops it prints `ABORT ... phone not
reachable` and exits 2: data state is unknown, check by hand with
`adb shell dumpsys connectivity | grep MOBILE` and `adb shell ip addr` (look for
`rmnet_data*` with `inet` or `inet6`, an operator's PDN can be IPv6-only, so `ip -4`
misses it), and run `adb shell svc data disable`.

Dry run without a phone: `bash mainline/android/test/simswap-251.sh selftest`;
last line on 2026-12-23: `selftest: ALL PASS`. Reboot and radio-HAL checks are
covered by its `reboot-happened` and `radio-gone` cases. Not covered: a real
modem; the host test `sim_hot_swap_follows_card_indications` (radio-hal-open,
per #251) only covers the HAL logic.

## Emergency calls (#295)

**Cause of "112 doesn't work".** Android sends every emergency number
(112 with or without a SIM, 911, and the SIM's own) through
`IRadioVoice.emergencyDial`, never through `dial`. Up to qcom-open-daemons
`1d33776` (the pin of images up to p1221f) that request was a generated
stub answering `REQUEST_NOT_SUPPORTED` (`daemons/radio-hal/src/hal/generated.rs`
line 547 there). `GsmCdmaCallTracker` only polls the call list after a dial
error, so the call simply looks ended; there is no retry and no fallback to
`dial`. The modem itself does camp without a SIM (`NotRegMtSearchingOpEm`
in `logs/p1219c`, `m224-run25`), which is why Android offered the
emergency dialer. Design: `~/doha/mainline/m5-orchestration/research/emergency-267.md`.

**Fix, on qcom-open-daemons branch `ecall-295`** (`3463793`, `c9456e1`;
pinned since p1221w): `emergencyDial` sends QMI Voice Dial Call with
the bare number (no `*31#`) and call type TLV 0x10 = 9 (libqmi
`QMI_VOICE_CALL_TYPE_EMERGENCY`). A test call from Android's emergency
number test mode (`isTesting`) is always a normal call, and refused for
emergency or short numbers. If the modem refuses the request format it
dials once more without the type; after a timeout the call list decides.
`dial` no longer puts a CLIR prefix in front of 112 or 911. Details:
`daemons/radio-hal/README.md` there, "Emergency calls".

**Still a no-go in test images.** The emergency call guard (`qmi::guard`)
stays on, so there `emergencyDial` still answers `OPERATION_NOT_ALLOWED`
and sends nothing; only a test-mode call to an ordinary number goes out.
112 can work only in a build with the guard off, which is the owner's
decision. Keep `config_dohaNoEmergencyCallsOnlyText` until then.

**Verified on the host only:** host tests of `qmi`, `ril-core` and
`radio-hal-open` (the plan table, the bytes `01 03 00 "112" 10 01 00 09`,
the fallback and timeout paths against a scripted dialer, and on the
simulated modem with the guard on: no emergency call and no emergency
number reach it); the Android type check (`gen/typecheck-android.sh`) passes.

**Desk-written phone check (not yet run on the phone).**
`mainline/android/emergency-check.sh run` (host-side, read-only, test unit
only; `selftest` uses a fake adb, 11 cases). It never dials, never starts a
call, never touches mobile data and never uses the emergency number test mode.
It reads `getprop`, `service list`, `dumpsys phone` (only the effective list after
the header `Emergency Number List for Phone(<id>)`, up to the next `=====` line;
the earlier LocalLog sections are ignored, and entries with `src=tst`, test mode
only, are dropped) and `grep -c` on `/vendor/bin/hw/radio-hal-open`. PASS needs 112
and 911 in Android's list (it says whether it ran with or without a SIM), an
`android.hardware.radio` service, and the daemon's "emergency call guard ON"
string. The dump format was taken from the AOSP 24.0 source
(`EmergencyNumberTracker.dump()`, `EmergencyNumber.toString()`), not from a phone
dump yet: if the first real run prints no entries, compare with the real dump. Run it once without and once with the SIM (the data-plan one only). It cannot
show that a real 112 call connects.

**Open:**
- Waiting for service after the radio is switched on. From airplane mode
  Android dials as soon as the radio is on (`TelephonyConnectionService`
  `isOkToCall` leaves this to `emergencyDial` on radio HAL 1.4 and later),
  so the first dial may meet a modem without a cell.
- A Voice client of its own for emergencies: today the service waits for
  DMS, NAS, UIM and WMS before Voice attaches, and one lock serialises all
  requests (5 s each).
- `getLastCallFailCause`, so a failed 112 shows as failed.
- The SIM's EF_ECC numbers (none are sent; Android then uses 112/911 and
  its country database).
- No 112 where only LTE is in reach. That stays so: VoLTE/IMS is parked
  (owner, 2026-12-15, #240), and enabling it would write modem config via
  PDC, which needs the owner's explicit OK.

**Phone test of image p1221w (2026-12-18, no SIM; logs
`logs/p1221w/phone/D-guard.txt`, `E/`):** pin `22201e6` (`1d33776` plus
`sim-approve-306` and `ecall-295`; 106 radio-hal tests). The guard message
`emergency call guard ON` is in the log, but only after a restart of the
radio service. At boot it is logged before logd is up, so a grep of the boot
log can miss it; step 1 of the test plan below must restart the service
(or look at its behaviour) instead of relying on the boot log. The
emergency dialer opens, nothing was dialled, and nothing went to the modem.
The owner-approved test plan with a SIM (steps 1 to 3) is still pending.

**Can't be shown safely:** that this modem accepts call type 9, that a
network takes the call (with or without a SIM), and that the emergency
centre hears the caller. Never dial an emergency number as a test, and
never run the radio VTS (it dials 911).

**Test plan (needs the owner's approval, guard on, any SIM,
no mobile data needed):**
1. Image with the new pin; check that the log has `emergency call guard ON`.
   Stop if it is missing.
2. `adb shell cmd phone emergency-number-test-mode -a <owner's own full
   number>` (a full number of the owner, at least 7 digits, never a short
   code), then dial it from the dialer. Expect the log line
   `emergency dial: plan normal, ... testing true` and the owner's phone
   ringing; the modem's call list must show call type 0. Any other plan or
   type: hang up and stop. Repeat from the lock screen's emergency dialer.
3. Hang up, then `cmd phone emergency-number-test-mode -c` and check with
   `-p` that the list is empty.
4. Without a SIM: dial nothing; only check that the registration is
   `..Em` and the emergency dialer opens.
A real 112 call (guard off) is not part of this plan; only the owner can
decide on it.

## Dual-SIM probe without a SIM (#281 step D0, 2026-12-20)

Read-only probe on the test unit (dual-SIM XT2019-1, no SIM in), image
`p1222f-enforcing-adbkey`, logs `~/doha/mainline/logs/p281-d0/d0.txt`. Tool:
`qmi-probe list|info` (aarch64 build of qcom-open-daemons, pushed to
`/data/local/tmp` for the run; it is not in the image). Nothing written.

- `ro.boot.dualsim=true`, `ro.boot.radio=ROWN`; `persist.radio.multisim.config`
  and `ro.telephony.sim_slots.count` are unset (the product sets neither yet).
- QRTR: every QMI service the radio needs (DMS 2, NAS 3, WMS 5, Voice 9, UIM 11,
  CAT 10, WDS 1, QOS 4, DSD 42, IMS 77) is a **single record, instance 0**.
  So the dsds modem does not publish one instance per subscription: a second
  subscription is likely addressed by a client-side bind (the NAS/WMS bind
  messages were not probed), not by connecting to a second instance.
- UIM Get Card Status returns two card entries, both in error state (no SIM);
  a populated SIM is needed to confirm they are the two slots.
- DMS returned one IMEI (with imei-sv, esn, meid), operating mode low-power;
  NAS: not registered, signal query errors (QMI error 74).
- Not probed: NAS Dual Standby Preference / bind-subscription messages (no
  typed client; qmi-probe has no such command), so the NAS/WMS bind message
  ids stay unknown.

### D1a: read-only `raw` queries, no SIM (#281, 2026-12-21)

Same image (`p1222f-enforcing-adbkey`, `test-boot.sh run ... super`, 1800 s
bring-up timer), `radio-hal-open` running, `qmi-probe` from qcom-open-daemons
branch `dsds-281-raw` (43e32af) pushed to `/data/local/tmp`. Only the five
no-TLV reads of `dsds-281-d1.md` section 5, no `--bind`, nothing written. Log
(IMEI/ESN redacted): `~/doha/mainline/logs/d1a-281/d1a.txt`; raw hex in
`dsds-281-d1.md` section 6. No SIM (`gsm.sim.state` ABSENT). All five returned
result success on the first try, no retries.

Decoding below is from the raw hex only. Meanings marked "assumed" come from
libqmi / QMI message layouts and were not checked against this modem.

- NAS 0x5C Get Dual Standby Preference: success, so the firmware speaks the
  dual-standby messages (not "unsupported"). TLVs 0x10=01, 0x11..0x14=00,
  0x15=`0100000000000000`. Assumed: 0x10=01 is "dual standby". The meanings of
  0x11..0x15 are unknown.
- WMS 0x58 Get Subscription Binding: success, TLV 0x10 = 00. Assumed: 00 is
  "primary".
- UIM 0x47 Get Slot Status: success. TLV 0x10 is one 21-byte TLV: a count byte
  `02`, then two 10-byte entries (`01000000010000000100` and
  `01000000010000000200`, they differ only in the ninth byte). TLVs 0x12
  (`020000`) and 0x13 (`0202030203`) are also present. Slot-field decoding
  (e.g. "no card") is unverified; with a SIM in the entries can be compared.
- UIM 0x2F Get Card Status: success, TLV 0x10 = four `ffff` slot indices, count
  `02`, two 6-byte card records (`020000000300` each), first byte 2. Assumed from
  libqmi's record layout: state 2 is "error". D0's `qmi-probe info` decoded the same two cards
  as `error(2) (error 3)`, so the result matches D0 (both come from the same
  message with no SIM).
- DMS 0x25 Get IDs: success. Per libqmi: TLV 0x10 ESN (len 8 here), 0x11 IMEI
  (len 15), 0x12 MEID (len 14), 0x13 IMEI SV (len 1, `30`). Earlier text had
  these labels shifted by one. Only one IMEI is returned by this message.

Facts above not in the decoded reads: the 1800 s bring-up timer is
`ro.boot.doha.timeout` in `logs/p281-d1a-boot/getprop.txt`;
commit 43e32af is from `dsds-281-d1.md`. `gsm.sim.state` ABSENT is in the
`d1a.txt` header line.


### D1b go-ahead checklist (#281, written 2026-12-22, NOT run yet)

For the owner: what you approve when you say "go" for D1b. Code:
qcom-open-daemons `main` at `8f45f29` (PR 23, merged; the branch
`dsds-d1b-281` was `267409a`). `pins.txt` still says `fc1f283` on master until
doha_android PR 570 (needs image test) moves it to `8f45f29`; the image is not
needed for the probe. Updated 2026-12-22: the owner allowed NAS Bind 0x45
through the emergency-call guard (#295 comment 15159); `bb18553` added it to
the allow-list, and nothing else in the guard changed (Voice stays fully
guarded). Desk-research background: `dsds-281-d1.md`,
`d1b-qmi-ids-281.md` (in `~/doha/mainline/m5-orchestration/research/`).

**What it sends.** `qmi-probe dsds-bind` opens fresh QRTR sockets (one QMI
client each) and sends only these requests. A bind is state of one client
(socket) and is expected to end when the socket closes or the modem restarts;
nothing is expected to go to NV or any persistent setting. **Unverified:** that
the bind ends with the socket is an assumption, not confirmed by any source.
Step A2 (under "Abort and rollback") is its test.

| Step | Service, message | Write? | Request |
|---|---|---|---|
| 1 | NAS client A, Bind Subscription 0x0045 | **WRITE** (per-client state) | TLV 0x01, u8 = 0 |
| 2 | A: Get Serving System 0x0024, Get System Info 0x004D | read | no TLVs |
| 3 | NAS client B, Bind Subscription 0x0045 | **WRITE** (per-client state) | TLV 0x01, u8 = 1 |
| 4 | B: the same two reads | read | no TLVs |
| 5 | A: the same two reads again | read | no TLVs |
| 6 | WMS client A, Bind 0x004C, bind 0 | **WRITE** (per-client state) | TLV 0x01, u8 = 0 |
| 7 | WMS client B, Bind 0x004C, bind 1 | **WRITE** (per-client state) | TLV 0x01, u8 = 1 |
| 8 | A and B: WMS Get Binding 0x0058 | read | no TLVs |

Four binds in total, each sent once, with no retry on another layout (a
MALFORMED_MESSAGE or INVALID_QMI_CMD answer stops the run). No Set
message, no Voice bind (the emergency-call guard refuses unlisted Voice
messages), no UIM, no data (WDS/DSD), no SMS send, no operating-mode change.
libqmi's data does **not** list the bind message ids (NAS 0x45, WMS 0x4C,
WMS 0x58); they come from the Gobi enum header and two third-party sources.
Only 0x24 and 0x4D (the two NAS reads) are confirmed in libqmi. The bind
layout (TLV 0x01, u8) also comes from two third-party sources only; no
Qualcomm header confirms it. The output holds result codes and TLV
types/lengths, no values (no IMEI, no cell ids).

**Prerequisites.**

1. Image: the current mainline test image (`p1223b-product` or newer) on
   slot B with the radio stack up (`radio-hal-open` running), as in D1a. The
   bring-up timer (`ro.boot.doha.timeout`) is the safety net: choose a
   generous one (D1a used 1800 s).
2. Binary: aarch64 `qmi-probe` built from `main` (`8f45f29` or newer), pushed to
   `/data/local/tmp`, removed after the run. It is not in the image; the image
   is not changed. Build (from `tools/qmi-probe/README.md`; `<aosp>` is an AOSP tree with the Rust toolchain, `<ndk>`
   is Android NDK r29):
   ```
   git -C ~/qcom-open-daemons worktree add /tmp/qod-d1b origin/main
   cd /tmp/qod-d1b && git log -1 --format=%h    # must print 8f45f29 (or newer)
   cargo test --offline -p qmi -p qmi-probe      # host tests
   R=<aosp>/prebuilts/rust-toolchain/linux-x86/1.93.1/bin
   NDK=<ndk>
   PATH=$R:$PATH CARGO_PROFILE_RELEASE_PANIC=abort \
   CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android30-clang \
     cargo build --offline --release -p qmi-probe --target aarch64-linux-android
   ```
   Output: `/tmp/qod-d1b/target/aarch64-linux-android/release/qmi-probe`
   (~0.9 MB). Remove the worktree afterwards (`git -C ~/qcom-open-daemons
   worktree remove --force /tmp/qod-d1b`).
   **Already built (2026-12-22, item 497):** qcom-open-daemons `8f45f29`,
   `cargo test --offline -p qmi` green (146 tests, incl. the 10 `bind::tests`),
   binary `~/doha/mainline/qod-d1b/qmi-probe` (outside any repo, 960120 bytes,
   aarch64 PIE, `/system/bin/linker64`, Android 30, NDK r29), sha256
   `42c1b83d44c38d13544061e3e7c22e53e1c95ed1881d705cbd3d3ee4e9b76677`.
   Built with the AOSP rust 1.93.1 cargo and the NDK r29 linker (no AOSP `out`
   tree needed: qmi-probe has no binder dependency). Not pushed to any phone.
   Step 2 can push that file; check its sha256 first.
3. SIM: none needed, and the run reads nothing from a SIM. Slot 2 differences
   only show with a SIM in slot 2, so a second run with a SIM is optional.
   Whichever SIM is in, check first: `adb shell getprop
   gsm.sim.operator.alpha` (and `gsm.sim.state`). With a SIM where data costs money in, mobile
   data must stay off. With the data-plan SIM in, data is still left off: D1b
   never needs it. The probe has no data step; just confirm before and after
   that `adb shell ip addr` shows no address on any `rmnet_data*` interface
   (an operator's PDN can be IPv6-only, so don't use `ip -4`).
4. `RADIO_HAL_SLOTS` is **not** part of D1b. The probe talks to the modem on
   its own sockets and does not use the radio service's slot layout, so the
   service stays on its default of 1 slot. (That variable belongs to
   `dsds-config-281`, see below; the image does not set it, and the service
   rc has no `setenv` for it.)
5. Test unit only (`<test-unit>`), never the borrowed Himax phone.

**Steps** (steps 2 and 5-9 use the planned `--send` commit and `debug.qmi_probe.pdc_send` switch, which don't exist yet). (`adb root` works on the keyed test builds; the mainline image is
the same adb-key setup as D1a.)

| # | Command | Pass if | Stop if |
|---|---|---|---|
| 1 | `adb shell 'getprop gsm.sim.operator.alpha; getprop gsm.sim.state; pidof radio-hal-open; ip addr'`; **write down the `pidof` number** | SIM state as expected (ABSENT, or the data-plan SIM); `radio-hal-open` has a pid; no `rmnet_data*` address | another SIM in and any rmnet address (then mobile data is on: `svc data disable`, find out why before anything else) |
| 2 | `adb push /tmp/qod-d1b/target/aarch64-linux-android/release/qmi-probe /data/local/tmp/ && adb shell chmod 755 /data/local/tmp/qmi-probe` | file on the phone | push fails |
| 3 | `adb shell '/data/local/tmp/qmi-probe dsds-bind; echo exit=$?'` (switch still off) | prints `DSDS  off: set debug.qmi_probe.dsds_bind to 1 first`, `exit=1` | it prints anything else, or sends a bind |
| 4 | `adb shell setprop debug.qmi_probe.dsds_bind 1; adb shell '/data/local/tmp/qmi-probe dsds-bind; echo exit=$?' \| tee d1b.txt` (the exit status is echoed on the phone, so `tee` can't hide it) | last two lines `D1B  all checks passed` and `exit=0` | `D1B  stopped` (see below), a hang over about a minute, or the modem/radio service restarting |
| 5 | `adb shell setprop debug.qmi_probe.dsds_bind 0; adb shell rm /data/local/tmp/qmi-probe`; repeat step 1 | switch off, binary gone, data checks as before; `radio-hal-open` still running with the same pid as the number written down in step 1 | the radio service restarted or a rmnet address appeared |

**Expected log lines** (step 4, in order):

```
NAS bind 0x0045 U8Tlv01 sub 0: success
NAS bind 0x0045 U8Tlv01 sub 1: success
NAS  read 0x0024: A success [..] | B success [..] | A after B bound success [..]
NAS  read 0x004d: A success [..] | B success [..] | A after B bound success [..]
WMS bind 0x004c U8Tlv01 sub 0: success
WMS bind 0x004c U8Tlv01 sub 1: success
WMS  readback: A Some(0) (want Some(0)), B Some(1) (want Some(1))
D1B  all checks passed
```

Without a SIM the NAS reads may return a QMI error (D0 saw 74 on the signal
query); that is not a failure as long as A's three answers are equal. A line
`D1B  note: A and B answer alike` is normal without a SIM in slot 2 and means
only that no difference between the subscriptions was visible.

**Reading a stop.**

- `QMI error 71` (INVALID_QMI_CMD) or NOT_SUPPORTED on a bind: the modem does
  not know the message id (wrong id, or no bind for that service). Nothing
  was bound; stop and write it up. Not a fault of the phone.
- `every request layout answered MALFORMED_MESSAGE`: the id is known but the
  TLV layout (0x01, u8) is wrong. Stop. Do not add layouts on the phone
  without a new go-ahead.
- `D1B  FAIL: A's answers changed after B was bound`: the bind is
  modem-wide, not per client. That decides D2 (the radio service could not
  serve two slots from one process); stop and write it up.
- `D1B  FAIL: WMS readback differs`: the bind was accepted but is not scoped
  as assumed. Same.
- Any other QMI error or a timeout: stop, keep `d1b.txt`, check `logcat -s
  radio-hal-open` and `dmesg` for modem restarts before a second try.

**Abort and rollback.**

- A2 (test of the unverified "bind ends with the socket"): after step 4,
  run step 4 once more. The probe has no read before its first bind, so this
  is a weak test: the second run's lines should equal the first run's (same
  results, A's three NAS answers equal). A difference (e.g. a bind error the
  first run didn't have) suggests state outlived the sockets: stop, reboot
  the unit and write it up. Equal output doesn't prove the claim.
- Nothing needs undoing for the binds: closing the probe's sockets (exit,
  Ctrl-C, killing it) drops them. `setprop debug.qmi_probe.dsds_bind 0` and
  delete the binary.
- If the modem or radio service misbehaves afterwards, the unit is
  restarted. Back to one slot / LineageOS: **pull the logs first**, then
  `adb shell /vendor/bin/doha_return.sh d1b-abort` (wipes `/data`, reboots
  into slot A; refuses on slot A). The bring-up timer does the same by
  itself. `/data` has no value on this unit.
- The radio service's own layout stays 1 slot throughout (default of
  `RADIO_HAL_SLOTS`), so there is no HAL setting to roll back.

**Relation to `dsds-config-281` (6992b44; merged, on main with the pin since
`fc1f283`).** Same ticket, but a different
layer: dsds-config changes the radio service's *answers* (`SlotLayout` from
`RADIO_HAL_SLOTS`, default 1: getPhoneCapability, getNumOfLiveModems,
getSimSlotsStatus, getModemStackStatus). D1b changes `crates/qmi` (new
`bind.rs`) and `tools/qmi-probe` only and does not touch any slot answer; the
service calls none of the bind code. Both are merged into main now (they
touched `crates/qmi/src/lib.rs` in common; the trial merge of `267409a` with
`radio-1223` was clean, and so was the real one). So nothing must merge first
for the run; only the probe binary needs building from main. Order for later:
D1b's result decides how a slot-2 client is made (`connect_bound`), then D2
(second HAL instance) must read `SlotLayout` and bind its clients; that is
where the two meet. Until then `RADIO_HAL_SLOTS=2` must not be set on the
image: the service would answer "2 slots" with no slot-2 instance behind it.


## tqftpserv misses in the logcat: MCFG digests (#240, desk, 2026-12-22)

The `tqftpserv` warnings of p1223f-1 (5 lines in `logcat-b1.txt`, 13 in
the r1 restart log; ANDROID-USERSPACE.md section 35) are the modem's
probes for optional files, and stock misses the same ones.

- **Requested paths** (modem side, `/readonly` = firmware, `/readwrite` =
  scratch): `/readonly/firmware/image/modem_pr/mcfg/configs/mcfg_hw/mbn_hw.dig`
  and `.../mcfg_sw/mbn_sw.dig` (once each per modem start), plus
  first reads of `/readwrite/mcfg.tmp` (b1), and `datablock/slid_00`,
  `ota_firewall/ruleset`, `ticf.bin` (r1, twice for the first two). Each
  `/readwrite` file is then written by the modem and read back
  fine: those misses only mean "not there yet".
- **How tqftpserv maps them** (`translate.c` of our pin): `/readonly/firmware/image/<x>`
  is looked up under `<firmware_class.path>/<dir of modem.mdt>/<x>` and
  `/vendor/firmware/updates/<dir>/<x>`; `/readwrite/<x>` is
  `/data/vendor/tmp/tqftpserv/<x>`. The staged modem directory holds the
  generic `mcfg_hw.mbn`/`mcfg_sw.mbn` and `mbn_*` flat, with no
  `modem_pr/` tree (see "Tried and dropped" under #222), so the two
  `.dig` opens return ENOENT.
- **Stock** (`~/doha/logs/boot24-live-0654/logcat.txt`, Motorola
  `tftp_server`): the same two `.dig` paths are looked up under
  `/vendor/rfs/msm/mpss/readonly/firmware/...`, and 12 opens fail with
  ENOENT (the two digests, `datablock/{id,slid}_0x`, `mot_rfs/imei_sv`,
  `ota_firewall/ruleset`, `ticf.bin`, the first `mcfg.tmp` etc.), answered
  with TFTP error 1. The stock symlink layout (`device/motorola/common/hardware/tftp/Android.mk`)
  points `rfs/msm/mpss/readonly/firmware` at `/vendor/firmware_mnt` and
  `readonly/vendor/fsg` at `/vendor/fsg`, `shared`/`hlos` at persist's
  `rfs/`: so stock has no `modem_pr/` tree either. Parity.
- **VoLTE (#240)**: no evidence these files matter. The carrier
  profile (MCFG/MBN) the modem runs comes from its own EFS and `fsg`,
  read through rmtfs, and is chosen through the PDC service (the
  parked select/activate, decision 2026-12-22). The digests are a
  consistency check for an optional `modem_pr` carrier tree that neither
  stock nor our image has.
- **Fix proposal**: none. A symlink or bind of the flat MBNs into a
  `modem_pr/mcfg/configs/` tree is what #222 tried (m9a-222d/e) and
  dropped: it only moved the modem's reads and kept it offline, and it
  would hand the modem digests for MBNs it could then try to activate,
  close to the parked PDC work. Revisit only if a SIM run shows IMS
  failing with a tqftpserv miss right before it. Not tested on any
  image.

## PDC select: go-ahead checklist (#240, written 2026-12-22, NOT run yet)

For the owner: what you approve when you say "go" for selecting and
activating a modem carrier profile (PDC, QMI service 0x24). Desk research
only so far; nothing has been sent. Code: qcom-open-daemons branch
`pdc-select-240` (head `9e9dff2`, encode-only dry run, Forgejo, no PR) and,
for the allow-list change below, branch `pdc-go-240` (commit `eede346`,
**not merged, not in `pins.txt`**, Forgejo only).

**No send path exists today.** `pins.txt` pins qcom-open-daemons at
`fc1f283`. At that commit there is no PDC module: `service.rs` only names
service 0x24 for display, and no file in `crates/qmi` or `tools/qmi-probe`
builds a PDC request (the other 0x23 hits in `dms`, `wds`, `wms`, `loc`,
`guard` and `ril-core` are other services' ids). `pdc-list-240` (read
only) and `pdc-select-240` (dry run that prints bytes) are not in the pin.
Even on `pdc-select-240` the client sends only List Configs 0x24, Get
Config Info 0x28 and Get Selected Config 0x22; `select.rs` has no
transport, and a test (`code_path_has_no_send`) fails the build if one is
added.

**What it would send** (two WRITE messages, both change what the modem
stores; a wrong profile can cost mobile data or calls until it is
re-selected):

| Step | Message | Write? | Request |
|---|---|---|---|
| 1 | Get Selected Config 0x22 | read | TLV 0x01 type u32, TLV 0x10 token |
| 2 | Set Selected Config 0x23 | **WRITE** (marks the config pending) | TLV 0x01 type u32 + u8-prefixed id, TLV 0x10 token |
| 3 | Activate Config 0x27 | **WRITE** (modem applies it, resets) | TLV 0x01 type u32 only, TLV 0x10 token |
| 4 | Get Selected Config 0x22 | read | as step 1 |

Each answer comes in two parts: a response, then an indication with the
same message id, the token (0x10) and a result (0x01, u16, 0 = success).
Layouts and ids are from libqmi's PDC data (not a Qualcomm header). Dry
run for `pdc-select software ims.mb` (token 1):
`010b000100000006696d732e6d6210040001000000` (0x23) and
`0104000100000010040001000000` (0x27). Set Selected alone only marks the
config pending, so the flow needs Activate too.

**1. The allow-list change** (`pdc-go-240`, `eede346`, on top of
`pdc-select-240`; the diff is all that is added, shown here so you can see
what "go" opens). Delete 0x25, Load 0x26 and Deactivate 0x2b stay
unsendable and the tests still say so.

```diff
diff --git a/crates/qmi/src/pdc.rs b/crates/qmi/src/pdc.rs
index 16e4752..ab6f45e 100644
--- a/crates/qmi/src/pdc.rs
+++ b/crates/qmi/src/pdc.rs
@@ -3,8 +3,9 @@
 //! QMI PDC (Persistent Device Configuration, 0x24): the modem's
 //! per-carrier configuration profiles (MCFG/MBN files from the `fsg`
 //! partition). **Read-only on purpose**: only List Configs, Get Config
-//! Info and Get Selected Config can be sent. Set Selected Config (0x23)
-//! and Activate Config (0x27) exist only as pure request encoders
+//! Info and Get Selected Config can be sent. (Branch pdc-go-240 only: Set
+//! Selected Config (0x23) and Activate Config (0x27) also, via [`SENDABLE`].)
+//! Set Selected Config (0x23) and Activate Config (0x27) exist only as pure request encoders
 //! ([`set_selected_request`], [`activate_request`]) for the `qmi-probe
 //! pdc-select` dry run; nothing here sends them. Deactivate (0x2b), Load
 //! (0x26) and Delete (0x25) are not implemented. All of them change
@@ -178,8 +179,19 @@ pub fn parse_selected(m: &Message) -> Result<Selected, DecodeError> {
     })
 }
 
+/// The only message ids this client sends: the three reads and, with the
+/// owner's go-ahead for doha_android#240, Set Selected Config and Activate
+/// Config. Delete (0x25), Load (0x26) and Deactivate (0x2b) stay out.
+pub const SENDABLE: [u16; 5] = [
+    msg::GET_SELECTED_CONFIG,
+    msg::SET_SELECTED_CONFIG,
+    msg::LIST_CONFIGS,
+    msg::ACTIVATE_CONFIG,
+    msg::GET_CONFIG_INFO,
+];
+
 typed_client!(
-    /// PDC client (read-only).
+    /// PDC client (reads, plus Set Selected and Activate).
     Pdc,
     crate::service::PDC
 );
@@ -194,6 +206,12 @@ impl<T: Transport> Pdc<T> {
         token: u32,
         timeout: Duration,
     ) -> Result<Message, Error> {
+        if !SENDABLE.contains(&msg_id) {
+            return Err(Error::Io(std::io::Error::new(
+                std::io::ErrorKind::InvalidInput,
+                format!("PDC message 0x{msg_id:04x} is not allowed"),
+            )));
+        }
         let deadline = Instant::now() + timeout;
         let mut ind = self
             .client
@@ -230,6 +248,32 @@ impl<T: Transport> Pdc<T> {
         Ok(parse_info(&m)?)
     }
 
+    /// WRITE: marks `c` as the pending config of its type. `Ok(Err(code))`
+    /// is the modem refusing in its indication.
+    pub fn set_selected(
+        &mut self,
+        c: &ConfigRef,
+        timeout: Duration,
+    ) -> Result<Result<(), u16>, Error> {
+        let token = next_token();
+        let req = set_selected_request(c, token);
+        let m = self.ask(msg::SET_SELECTED_CONFIG, &req, token, timeout)?;
+        Ok(check_indication(&m)?)
+    }
+
+    /// WRITE: activates the pending config of `config_type`; the modem is
+    /// expected to reset.
+    pub fn activate(
+        &mut self,
+        config_type: u32,
+        timeout: Duration,
+    ) -> Result<Result<(), u16>, Error> {
+        let token = next_token();
+        let req = activate_request(config_type, token);
+        let m = self.ask(msg::ACTIVATE_CONFIG, &req, token, timeout)?;
+        Ok(check_indication(&m)?)
+    }
+
     /// The active and pending config of one type.
     pub fn selected(&mut self, config_type: u32, timeout: Duration) -> Result<Selected, Error> {
         let token = next_token();
@@ -314,13 +358,8 @@ mod tests {
     #[test]
     fn only_read_messages() {
         // The writing ids must never be sent from this module.
-        for w in [0x23u16, 0x25, 0x26, 0x27, 0x2b] {
-            assert!(![
-                msg::GET_SELECTED_CONFIG,
-                msg::LIST_CONFIGS,
-                msg::GET_CONFIG_INFO
-            ]
-            .contains(&w));
+        for w in [0x25u16, 0x26, 0x2b] {
+            assert!(!SENDABLE.contains(&w));
         }
     }
 
@@ -664,7 +703,7 @@ mod tests {
             msg::LIST_CONFIGS,
             msg::GET_CONFIG_INFO,
         ];
-        const WRITE: [u16; 5] = [0x23, 0x25, 0x26, 0x27, 0x2b];
+        const WRITE: [u16; 3] = [0x25, 0x26, 0x2b];
         let mut rng = Rng(0x0bad_cafe_f00d_0001);
         let t = Duration::from_millis(2);
         for case in 0..600 {
```

There is no CLI flag in that diff. The `--send` flag (point 2) is added
only after the go-ahead.

**2. The `--send` opt-in (to be implemented after the go-ahead; not in any code yet).** `qmi-probe pdc-select TYPE ID` stays a dry run.
Only `pdc-select --send TYPE ID` sends, and only when
`debug.qmi_probe.pdc_send` is `1` (the same switch pattern planned for D1b's
`debug.qmi_probe.dsds_bind`, which is on the unmerged D1b branch, not in `fc1f283` or `eede346`), and only with an `ID` that appears in the
`pdc-list` output of that phone (the probe checks). It sends nothing else:
no Deactivate, Load or Delete, no retry on another layout.

**3. Get Selected Config before and after.** The probe reads it (software
type) before Set Selected and prints active and pending ids; it refuses to
send if the read fails. After Activate it reads again once the modem is
back. The "before" id is the rollback target: write it down.

**4. SIM and data.** Test unit only (`<test-unit>`), never the borrowed
Himax phone. Check first: `adb shell getprop gsm.sim.operator.alpha;
getprop gsm.sim.state`. Either SIM is fine for the select itself, but
mobile data stays **off** throughout: with a SIM where data costs money, data must not come on
(a reset can re-attach; check `ip addr` for any `rmnet_data*` address,
IPv6 included); with the data-plan SIM in, data stays off too unless you
want a data check afterwards (`svc data enable`, then disable again).
Pick the config id from `pdc-list` on this phone with the SIM that is in.

**5. Expected modem reset after Activate.** (2026-12-30: our LineageOS logs show no
restart after an Activate, see VOLTE-PLAN.md section 11.) The modem restarts (subsystem
restart): the QMI sockets and `radio-hal-open` lose the service for tens
of seconds, the SIM and registration come back by themselves, and the
Activate indication may never arrive. The probe treats a timeout after
Activate as "reset in progress" and waits, up to 120 s, for service 0x24 to
return before the second read.

**Steps.**

| # | Command | Pass if | Stop if |
|---|---|---|---|
| 1 | `adb shell 'getprop gsm.sim.operator.alpha; getprop gsm.sim.state; pidof radio-hal-open; ip addr'` | SIM as expected; no `rmnet_data*` address | another SIM in and any rmnet address (`svc data disable`, find out why first) |
| 2 | push the probe built from `pdc-go-240` + the planned `--send` commit (not written yet) to `/data/local/tmp` | file on the phone | push fails |
| 3 | `qmi-probe pdc-list` | the id you picked is listed | it is not listed, or the list read fails |
| 4 | `qmi-probe pdc-select software ID` (dry run, switch off) | prints `DRY RUN, nothing is sent` | anything is sent or the switch is ignored |
| 5 | `qmi-probe pdc-select --send software ID` with the switch off | refuses, `exit` non-zero | it sends |
| 6 | `setprop debug.qmi_probe.pdc_send 1`; run step 5's command again | "before" read prints active and pending; Set Selected indication result 0 | before-read fails, or Set Selected result is not 0 (pending stays as is; go to rollback) |
| 7 | (same run) Activate, then wait for service 0x24 | modem reset seen in `logcat -s radio-hal-open` and `dmesg`; service returns within 120 s | no service after 120 s (pull logs, rollback below) |
| 8 | (same run) "after" read | active == the id sent, pending empty or equal | active is still the old id, or an unexpected one |
| 9 | `setprop debug.qmi_probe.pdc_send 0`; remove the binary; repeat step 1 | SIM registers again, switch off, no rmnet address | no registration after 5 minutes, or a rmnet address |

**Rollback.** Re-select the id written down in step 6's before-read with
the same command (`--send`, old id), then Activate, and read back. If the
modem does not come back or the old id is not selectable: pull the logs,
then `adb shell /vendor/bin/doha_return.sh pdc-abort` (wipes `/data`,
reboots into slot A). A wrong profile lives in the modem's persistent
config, not in `/data`, so re-selecting is the real undo; the
unit's `fsg` backup is in `~/doha/backup-20261110-<test-unit>/`.
Stop after one select and one rollback; a second profile needs a new
go-ahead.

**Not settled.** Whether Activate's indication arrives before the reset;
whether Set Selected needs a different TLV set on this modem (v2 layout
from libqmi, untested on hardware); `doha_return.sh pdc-abort` argument is
by analogy with `d1b-abort`.

### First run with 0222: decision tree (#328, desk, 2026-12-22)

Not run: the ticket is parked, so this run needs the owner's go-ahead.
Written so that whoever unparks #328 can run it without re-deriving the
plan. Background: research note `ssr-328-compare.md` (T0-T5) and the
section above.

**Setup**

- Image: current master kernel plus 0222, cmdline `ipa.ssr_debug=1`
  (the kernel logs only the `ssr-dbg` lines when it is on). Keyed test
  build, one cold boot per attempt (only the first restart counts), Wi-Fi
  off (`svc wifi disable` once boot settles), no SIM, data off.
- Bring-up timer: `androidboot.doha.timeout=<s>` on the cmdline, 600 s,
  as in earlier p328 runs. It is the net if the phone hangs.
- Log lines to look for (kernel log, device `5840000.ipa`, so prefixed
  `ipa 5840000.ipa:`):
  `ssr-dbg <step>: runtime <active|resuming|suspended|suspending|blocked> usage <n> uc_powered <0|1> uc_loaded <0|1> modem_proxy <0|1>`
  with `<step>` one of `before powerup`, `powerup voted`, `after powerup`,
  `before shutdown`, `after shutdown`, `modem started`, `proxy dropped`;
  and `ssr-dbg clock query: on` / `clock query: off` (same fields) at the
  modem's SMP2P clock query. A failed get prints `error <n> getting modem
  proxy power`. Proxy get is the `powerup voted` line with `modem_proxy 1`;
  proxy put is the `proxy dropped` line (`modem_proxy 0`) or `after
  shutdown` with `modem_proxy 0`. There is no separate get/put line.
- Beacon and USB logging on the host and the `ssr328.sh` helper of the
  research note (it logs `ipa <runtime_status>` every 100 ms to
  `/dev/kmsg`), as in its section 5. Run it as root (`adb root`).
- Before the trigger: `cat /proc/cmdline | grep ssr_debug`, `cat
  /sys/module/ipa/parameters/ssr_debug` = Y, one `ssr-dbg` set from the
  cold boot visible in `dmesg` (steps `before powerup` ... `modem
  started`, `proxy dropped`). If the cold boot set is missing the
  parameter is not on: fix that first.

**Trigger sequence**

1. Run 1 (the decisive one): Wi-Fi off, `ssr328.sh A stop` (`echo stop`,
   5 s, `echo start`). This is the path that reset in every p328 run, and
   it adds no WLFW request on master. Watch the kmsg for 30 s, then
   `getprop sys.boot_completed` and the beacon.
2. If it survives: wait 20 s, repeat the same `stop`/`start` twice more in
   the same boot (3 cycles), checking `proxy dropped` and `modem_proxy`
   return to 0 each time (leak check). Then one cold boot, Wi-Fi on, crash
   trigger (`echo 2 > /sys/kernel/debug/remoteproc/remoteproc0/crash`,
   p1222b's reset case): 1 cycle, then 2 more.
3. Do not start with the crash path with Wi-Fi off: it survived even
   without 0222 (p328-1, c, h3), so it cannot show the fix works.
4. To count as "fixed" the stop path must survive on 2 separate cold
   boots (n is 1-2 per cell so far), and the Wi-Fi-on crash path on 1.

**Reset or the timer's own reboot?** After a reset the phone comes back in
LineageOS slot A (the retry count may need `--set-active=a`). Read
`/sys/fs/pstore/console-ramoops-0`.
- Timer: the last lines show `doha_return: unmounted /data` /
  `wiped the first 64 MiB of ...` and a reboot with reason
  `doha-timeout` (`getprop ro.boot.bootreason` is not reliable on
  LineageOS: prefer the pstore text), at the time the timer was set
  (600 s of uptime). A live system, ssr-dbg lines complete, nothing wrong.
- Reset: the console ends abruptly with no `doha_return` line and no
  shutdown messages, at roughly 0.5-20 s after the trigger. Host: the beacon
  stops at the same time and `usb.txt` drops. `getprop
  ro.boot.powerup_reason` 0x00008000 means AP watchdog (bus hang, gap of
  about 20 s between last line and reset), 0x80000000 modem reset, 0x4000
  software/TZ. Record it for every reset (T0).
- Neither (no pstore at all): the reset lost the ring. Rerun once before
  drawing a conclusion.

**Outcomes**

| # | Observation | Diagnosis | Next |
|---|---|---|---|
| 1 | No reset; the `clock query` says `on`; get at `powerup voted` (`modem_proxy 1`), put at `proxy dropped`, every cycle back to `modem_proxy 0`, usage count back to the baseline | The IPA suspend race was the #328 cause and 0222 closes it | Cycles 2 and 3, then Wi-Fi-on crash, then a second cold boot (n=2). Take 0222 into the image set, and mention the open question (why the p328h3 later restarts survived anyway). Prepare the upstream series (get at every BEFORE_POWERUP, `dev_dbg` instead of the module parameter). Close out #328 only after the owner confirms |
| 2 | Reset; last pstore line is `ssr-dbg before powerup` or earlier (before `powerup voted`) | Reset before the IPA is touched by 0222: not the IPA race, and the earlier steps in the research note apply | Run T1 of the research note without 0222's get (ssr_debug only) to see if the suspended state ever shows; then hypothesis 2 (Wi-Fi-off stop without WLFW request is this run, so go to T5: tqftpserv `/readwrite` diff), and `initcall_blacklist=ipa_driver_init` (T4) to put IPA out of the chain |
| 3 | `powerup voted` with `modem_proxy 1` but no `proxy dropped` / `modem started` afterwards, phone alive (adb works, timer fires later) | The QMI ready never comes: `ipa_qmi_ready()` is not reached after a restart, so the proxy is held and the modem never gets its handshake. Without 0222 this would also be the leaked reference | Look for the uC and QMI lines after `after powerup` (`ipa_qmi` init-modem request, `ipa_modem_start`). Check `modem_proxy` stays 1 until `after shutdown` of the next stop, which drops it (this is the designed fallback). Next patch: log in `ipa_qmi_ready()` and the INIT_MODEM response; compare with downstream `ipa3_q6_handshake_complete()` |
| 4 | Reset, `clock query: off` with `runtime suspended` in the line (or the `ipa suspended` kmsg lines from `ssr328.sh` before the query) in the same boot, even though `powerup voted` said `modem_proxy 1` | The proxy reference does not hold: PM state suspended while usage is non-zero means a different device is being queried, or the `get_if_active` path ran before the vote. Reference timing is wrong | Read the order of `before powerup`, `powerup voted` and `clock query`; if the query is before the vote, move the get earlier (the `before powerup` event runs after `ipa_smp2p_notify_reset`; check the ssr notifier priority and take the get in the `QCOM_SSR_BEFORE_SHUTDOWN` of the stopping session, or in `ipa_smp2p_notify_reset` itself). Then rerun |
| 5 | Reset, the last line is `clock query: on`, `runtime active` | The IPA has power at the query and the phone still dies: the race is not the cause (or not the only one) | Go to outcome 7 |
| 6 | No reset, but the uC never reports INIT_COMPLETED (no `uc_loaded 1`, no `modem started`) and `uc_powered` stays 1 | First-boot uC logic unchanged by 0222: this is the cold boot's own state, not the restart | Check the cold-boot `ssr-dbg` set before the trigger (step `after powerup` should have `uc_loaded 1`). If the cold boot itself never gets INIT_COMPLETED, #328 may be hiding behind a failed IPA bring-up: take the uC logs (`ipa_uc.c` response events) and compare with the 151a (no-IPA) behaviour. If only after the restart, the modem got `skip_uc_load 1` while the uC has stopped: patch to reload the uC (`uc_loaded` reset at AFTER_SHUTDOWN) |
| 7 | Reset even with the proxy held (`modem_proxy 1`, `runtime active`, `usage` >= 1 through the modem boot), and the pstore ends in the first second after `after powerup`/`running` | IPA power is excluded for good, so IPA is not the chain. Hypothesis 1 is out | Wi-Fi-off stop without WLFW request is now the baseline: run T2 variant `echo on > .../5840000.ipa/power/control` anyway only if cheap; otherwise T4 (`initcall_blacklist=ipa_driver_init`): survives means IPA's presence matters in some other way (SMP2P bits, `ipa_modem_crashed`), resets means T5 (tqftpserv `/readwrite` and MCFG state), and `powerup_reason` 0x80000000 points to the modem requesting the reset itself |
| 8 | Reset with no `ssr-dbg` lines at all after the trigger | The parameter was off, or the kernel log was not flushed before the reset | Check `/sys/module/ipa/parameters/ssr_debug` and add the 100 ms `ssr328.sh` lines; rerun once |
| 9 | Phone hangs (adb dead, no reset, then the 600 s timer or the watchdog) | Bus hang with the watchdog not biting | Same as outcome 7 for the diagnosis, and note it in WATCHDOG.md: the beacon shows how long |

Stop rules: after any reset save pstore, `powerup_reason` and the beacon
before another boot, and post the table row that matched on #328. One
clear row is enough; do not run the second cold boot of a path that
already reset. Risk: as the p328 runs (silent resets into slot A, check
the retry count); no partition, AVB or GPT writes.

### Compile and locking review (backlog 133, desk, 2026-12-22)

Patch 0222 applied on `rebase-74-all` (scratch checkout, no phone).
- **Build**: `make W=1 drivers/net/ipa/` (AOSP clang r596125, LLVM=1,
  arm64, the doha `.config` plus `olddefconfig`, `CONFIG_PM=y`,
  `CONFIG_QCOM_IPA=m`): all 45 objects, no warnings. `CONFIG_PM=n` was
  not built; by reading, the debug log has a `#ifdef CONFIG_PM` branch
  and the get/put calls use the stub inline functions.
- **checkpatch --strict**: only the repo's own conventions remain (no
  Signed-off-by, `Co-Authored-By` form). One real CHECK (mutex without a
  comment) fixed in the patch.
- **Context**: the SSR notifier chain is an SRCU (blocking) chain
  (`srcu_notifier_call_chain` in `qcom_common.c`), so the notifier runs in
  process context and may sleep: the mutex and
  `pm_runtime_resume_and_get()` are fine there. `ipa_qmi_ready()` runs
  from the QMI handle callbacks and the `init_driver_work` worker: also
  process context. The proxy mutex is not taken in
  `ipa_smp2p_notify()` (threaded IRQ), which only logs.
- **Lock order**: the mutex is held across a runtime resume, but nothing
  in the IPA resume path takes it or waits for QMI, so no cycle. get and
  put are serialised, the flag is set only after a successful get, put
  clears it before the put: no double put, no leak on a failed get.
- **Early returns in `ipa_qmi_ready()`**: the put is reached only once the
  modem is started (or `ipa_modem_start()` failed); while not ready the
  proxy is held until `AFTER_SHUTDOWN` or deconfig drops it, as designed.
- **Use after remove**: `qcom_unregister_ssr_notifier()` is
  `srcu_notifier_chain_unregister()`, which waits for running notifier
  calls, so no get or put from the notifier can follow
  `ipa_modem_deconfig()`; the final put there happens while
  `ipa_remove()` still holds its own `pm_runtime_get_sync()`, so the
  device cannot autosuspend into freed state, and the count balances
  (remove's `put_noidle` follows). QMI is torn down in `ipa_teardown()`
  before `ipa_deconfig()` (when setup is complete; without setup there is
  no QMI handle to call `ipa_qmi_ready()`). The mutex is initialised in
  probe before the notifier is registered. Not covered: the "Failed to
  stop modem, leaking resources" path in `ipa_remove()`, which leaks the
  proxy reference with everything else (pre-existing policy).
- **`ipa.ssr_debug`**: the 0644 bool is read without locking (benign: a
  toggle mid-sequence prints a partial set); `usage_count`/`runtime_status`
  are read unlocked (debug only); the status table matches `enum
  rpm_status` (-1 invalid, 0 active, 1 resuming, 2 suspended, 3
  suspending, 4 blocked).
- **Result**: no functional bug found. Only change: the comment on
  `modem_proxy_mutex` (checkpatch). Patch 0222 re-exported, same number.
