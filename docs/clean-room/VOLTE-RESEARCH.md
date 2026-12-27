# Calls (VoLTE) on a mainline doha: research

> **Status 2026-12-24:** VoLTE is required again (#87 line 4); the current plan is `docs/mainline/VOLTE-PLAN.md`.
>
> **Status 2026-12-22:** history. The owner chose 2G CS calls (level A, #240, 2026-12-15) and parked VoLTE/IMS; selecting a carrier MBN via PDC writes modem config and needs his explicit OK. The "calls need VoLTE" premise below is why the research was done, not the current plan.

Labels: *(observed)* = seen on our phone today (2026-12-01, test unit, no SIM, read-only); *(spec)* = vendor documentation; *(report)* = third-party claim, link given. Reports are not verified by us.

## Question

Can a Moto G8 Plus (doha, SM6125/trinket, internal MPSS modem) make calls on a mainline kernel? Dutch operators have dropped 3G and are phasing out 2G, so calls need VoLTE (IMS).

## Summary answer

- Nobody has publicly shown VoLTE on a mainline Qualcomm phone yet. The only funded effort (OpenIMSd, NLnet, since June 2024) has no "it works" announcement that I could find. So VoLTE on mainline is **not proven anywhere**; we would be among the first. *(report)* [NLnet](https://nlnet.nl/project/VoLTE-Qualcom/), [pmaports #1878](https://gitlab.com/postmarketOS/pmaports/-/issues/1878)
- Qualcomm's Android IMS blobs are not a known-good path on mainline. I found no case of them running on a mainline-based Android or Halium/Sailfish system. Every Qualcomm Android-IMS-on-Linux example I found (Sailfish on Xperia 10 II, Ubuntu Touch/Halium) uses the downstream Android kernel. They do not need exotic kernel interfaces *(observed)*, so Path A is plausible but untested.
- The modem firmware appears to do the heavy IMS work itself (SIP, RTP, call state) with the application processor only driving it over QMI. This is one forum poster's finding on a Quectel modem, not Qualcomm documentation. *(report)* [Particle forum](https://community.particle.io/t/mt-sms-incoming-sms-and-volte-work-on-android-14-but-not-ubuntu-rild-does-not-register-ims/71939). If it holds for doha's MPSS, Path B needs only QMI client code (IMS data PDN, IMSA/IMSS settings, voice-call TLVs) plus voice audio.
- Voice audio is the second big gap: q6voice for call audio exists only as out-of-tree patches for MSM8916, SDM845, SDM670, MSM8953 trees; not for SM6125, not upstream. *(report)* [q6voice project post](https://postmarketos.org/blog/2026/05/08/q6voice-project/) (this URL redirects to nura.eco; postmarketOS appears to have been renamed or moved).
- Verdict: **feasible with significant new work and real risk; not blocked in principle**. Ranking: B (modem-side IMS driven from open userspace) more promising long term, A (blobs on mainline) most likely quickest to try but only if netmgrd/rmnet is replaced, C (no VoLTE soon) is the realistic fallback if audio on SM6125 cannot be solved. Call audio, not IMS signalling, is probably the harder part.

## Path A: run Qualcomm's IMS blobs on mainline

Needed by the daemons *(observed, from layer-1 pages and the strace the caller reported)*: AF_QIPCRTR QMI sockets, unix sockets, binder, `/dev/diag`. All of those exist on mainline except `/dev/diag` (see below). `imsdatadaemon` links `libdsi_netctrl`, `libcneapiclient`, `libqmi_cci/csi`, `libdiag`, `libwpa_client` *(observed, `docs/clean-room/interfaces/imsdatadaemon.md`)*, i.e. it goes through the data stack (netmgrd/dsi_netctrl) to bring up the IMS PDN.

What would break or need replacing:
1. **Data path.** netmgrd uses downstream rmnet_ipa ioctls *(caller's observation, interface page `netmgrd.md`)*. Mainline has `drivers/net/ipa` and rmnet configured via rtnetlink. Someone must either replace netmgrd/`libdsi_netctrl` behaviour (the IMS PDN comes up as a QMI WDS `START_NETWORK_INTERFACE` on rmnet_data1 per the Particle thread *(report)*) or have ModemManager-like code do the data setup and give imsdatadaemon what it expects. A real blocker reported by a user: on a downstream rmnet/IPA image, ModemManager could not set the QMI data format, which is the same class of gap in reverse. *(report)* [Particle forum](https://community.particle.io/t/mt-sms-incoming-sms-and-volte-work-on-android-14-but-not-ubuntu-rild-does-not-register-ims/71939)
2. **`/dev/diag`.** Mainline has no diag char device driver for Qualcomm (the daemons open it for logging). Stubbing it is likely fine but unproven. *(observed that they open it; mainline absence is my knowledge, not sourced)*
3. **Whole Android userspace on mainline.** I found no Linaro db845c, sm8250, Sony Open Devices or LineageOS-GSI-on-mainline report with working telephony. Closest: an Android oFono-based RIL on mainline with out-of-tree QMI voice patches *(report)* [pmaports MR 1314](https://gitlab.com/postmarketOS/pmbootstrap/-/merge_requests/1314), which is not Qualcomm's IMS stack. Halium discussions say you must keep the Android kernel version of the port. *(report)* [UBports forum](https://forums.ubports.com/topic/8748/status-of-volte-voice-over-lte-4g-implementation?page=2)
4. **Audio** is the same unsolved problem as in Path B; the IMS stack hands RTP to the modem/DSP through Android audio HAL pieces we would also have to keep alive.

Evidence the blobs work with Linux userland at all: Sailfish OS on Xperia 10 II (SM6125, same SoC as doha) uses Qualcomm's vendor RIL/IMS via binder and libhybris, on the downstream kernel; VoLTE works but is flaky (vendor RIL crashes on some callers). *(report)* [Sailfish forum](https://forum.sailfishos.org/t/volte-call-is-not-working-on-sony-experia-10-ii-caller-specific-reproducible/28984). Jolla's Qualcomm radio plugin is closed source. That is **not** a mainline data point.

Also relevant: the clean-room plan's goal is replacing closed daemons, so Path A contradicts the goal except as a bridge.

## Path B: modem-side IMS driven from open userspace

What is known:
- QMI services involved (all IDs from one forum post, *(report)* [Particle forum](https://community.particle.io/t/mt-sms-incoming-sms-and-volte-work-on-android-14-but-not-ubuntu-rild-does-not-register-ims/71939)): IMSA 0x21 (registration status, indication), IMSS 0x12, WDS 0x01 for the IMS PDN (`START_NETWORK_INTERFACE`, `GET_RUNTIME_SETTINGS` for P-CSCF addresses), Voice 0x09 `DIAL_CALL` with an IP call type. libqmi has no IMSA or IMSS service and its voice plugin lacks the IMS TLVs.
- Qualcomm's public telephony API confirms the modem exposes IMS settings (VoIMS on/off, SMS over IMS, SIP user agent, VoNR toggle) as a configuration surface. *(spec)* [Qualcomm IMS settings API](https://docs.qualcomm.com/bundle/publicresource/80-PF458-8/topics/ims_settings.md). It does not say where the SIP stack runs.
- A forum poster found SIP, RTP (EVS/AMR), P-CSCF discovery and the MMTEL state machine inside a Quectel modem's firmware and the only gate on Android was `carrier_volte_available_bool` (our phone already has `persist.dbg.volte_avail_ovr=1`, *(observed)*). Not verified for MPSS on SM6125.
- Existing open code: `81voltd` implements the IMS **Data** QMI service server side (answers the modem's request to bring up the IMS bearer, via ModemManager D-Bus). It is packaged in Debian. *(report)* [Debian man page](https://manpages.debian.org/trixie/81voltd/81voltd.1.en.html). OpenIMSd (NLnet) plans a daemon beside ModemManager that configures the baseband over QMI and brings up what is needed for calls. *(report)* [NLnet](https://nlnet.nl/project/VoLTE-Qualcom/). Dylan Van Assche's `imsd` is a reverse-engineered FOSS IMS attempt, last visible activity dated 2024. *(report)* [codeberg imsd](https://codeberg.org/DylanVanAssche/imsd)
- Carrier configuration: modem profiles (MCFG/MBN, PDC) must be loaded and activated per carrier, possible with `qmicli --pdc-*`; wrong profiles cause trouble. *(report)* [pmaports #1878](https://gitlab.com/postmarketOS/pmaports/-/issues/1878)
- Tooling for reverse engineering QMI exists (Frida tracer for QMI → GSMTAP). *(report)* [OpenIMSd blog, June 2025](https://postmarketos.org/blog/2025/06/17/volte-project-qmi-sniffing-with-frida/) (redirects to nura.eco)

Which phones: **none confirmed**. Fairphone 4 (SM7225) postmarketOS wiki lists Calls "Partial", SMS and data "Works" *(report)* [pmOS wiki FP4](https://wiki.postmarketos.org/wiki/Fairphone_4_(fairphone-fp4)). OnePlus 6: VoLTE not working, "don't expect anything soon" *(report)* [pmaports #1878](https://gitlab.com/postmarketOS/pmaports/-/issues/1878); call audio missing on enchilada *(report)* [pmaports #1338](https://gitlab.com/postmarketOS/pmaports/-/issues/1338). ModemManager maintainers said in Feb 2025 that QMI IMS/VoLTE is not supported yet. *(report)* [modemmanager-devel](https://lists.freedesktop.org/archives/modemmanager-devel/2025-February/010004.html). No SM6125 / Redmi Note 8 / Xperia 10 II mainline report found; my searches returned nothing for those.

What Path B would involve for us: Rust QMI client crates (already in the clean-room plan), IMS data (WDS) service server like 81voltd, IMSA/IMSS/IMSP clients, voice-call IMS TLVs, MCFG/PDC profile selection, rmnet/IPA data via mainline `drivers/net/ipa`, and the audio path below. Reverse engineering the QMI messages can be done on our own phone (we have the downstream stack running, see *What to test next*).

## Audio

- Modem voice audio on Qualcomm is routed by the ADSP, not by the modem alone. On SDM845 a "VoiceMMode1" front-end PCM and a VSID-keyed ADSP voice session are used. *(report)* [Particle forum](https://community.particle.io/t/mt-sms-incoming-sms-and-volte-work-on-android-14-but-not-ubuntu-rild-does-not-register-ims/71939)
- The kernel part is **q6voice** (originally Minecrell) plus the user-space `q6voiced` (listens to oFono D-Bus and opens/closes the PCM). Patches live in msm8916-mainline, sdm845-mainline and sdm670-mainline kernels; the project says they cannot be upstreamed as is, and a rewrite with "codec2codec" support is planned, funded by postmarketOS with Minecrell (now Linaro) and Nikita Travkin; SoCs from SM8350 onward use AudioReach and cannot use q6voice. *(report)* [q6voice project post](https://postmarketos.org/blog/2026/05/08/q6voice-project/)
- SM6125 sits between: Q6/APR-style ADSP like SDM845 (so q6voice-like code is plausible) but I found **no mainline or fork report of q6voice or any call audio on SM6125**. Whether SM6125 mainline even has its sound card working I did not verify. *(gap)*
- On SDM845 call audio is still fragile (UCM tweaks, regressions workaround). *(report)* [pmaports MR 6032](https://gitlab.postmarketos.org/postmarketOS/pmaports/-/merge_requests/6032)

## Evidence from our phone (read-only, `adb`, no SIM)

- IMS daemons are running under Android init: `vendor.ims_rtp_daemon`, `vendor.imsdatadaemon`, `vendor.imsqmidaemon`, `vendor.imsrcsservice` running; `vendor.ims.QMI_DAEMON_STATUS=1`. *(observed)*
- `persist.dbg.volte_avail_ovr=1`, `persist.dbg.wfc_avail_ovr=1`, `persist.vendor.radio.mcfg_version=EMEA_APAC_SUPER`, `persist.vendor.radio.mcfg_ver_num=0x08010809`, `persist.vendor.radio.vdp_on_ims_cap=1`, `vendor.ims.modem.multisub.cap=2`. *(observed)*
- `qrtr-lookup` (`/vendor/bin/qrtr-lookup`) shows modem node 0 with: NAS (3), WDS (1), WDA-like and others, Voice (9, v2), UIM (11), DMS (2), WMS (5), PDC "Persistent device configuration service" (36), CSVT (29), QoS (4), CAT (10), PBM (12), DSD (42), wireless data admin (26), IPA control (49), rmt_fs (21/14), and unnamed services including 227, 228, 47, 48, 50, 55, 57, 58, 68, 74, 75, 77. **No IMSA (33/0x21), IMSS (0x12=18) service and no service named IMS appears on the modem node or on the application-processor node** in this idle, SIM-less state. So the check that would show modem-side IMS service availability is **inconclusive**: IMS QMI services may only appear once a SIM and a profile are active, or are served by `imsqmidaemon` (Qualcomm's IMS QMI daemon, which would then be the thing implementing IMSA/IMSS toward the Android framework). Must be rechecked with a SIM. *(observed)*
- PDC service (36) is present on the modem, so MBN/profile management over QMI (`qmicli --pdc-*`) is possible in principle. *(observed)*
- Carrier MBNs: `/vendor/firmware_mnt/image/mcfg_sw.mbn` and `mcfg_hw.mbn` (42660 and 22888 bytes; stub-like files), and listings `mbn_sw.txt` (131 entries) / `mbn_hw.txt` (45 entries) naming the profile sets. Netherlands entries: `eu/dt/commerci/nl` (Deutsche Telekom brand, T-Mobile NL, i.e. Odido), `eu/tele2/commerci/nl`, `eu/vodafone/volte/netherla` (Vodafone NL, a VoLTE profile). **No KPN entry**. Also `eu/dt/volte/commerci`. The actual per-carrier MBN files were not found by `find` on `/vendor`, `/mnt/vendor`, `/data/vendor`, so the profile contents live in the modem's own storage; the listing names are all I could get. *(observed)*
- `ro.boot.carrier=reteu`; no `ro.carrier`. *(observed)*

## What to test next

1. **With a SIM in (data stays off; calls and IMS registration are allowed):** on the downstream build run `qrtr-lookup` again after IMS registration, and look for IMSA/IMSS/IMSP/IMS settings services and which node offers them. This tells whether the modem or `imsqmidaemon` serves them. Also `dumpsys telephony.registry` / `dumpsys ims` for the IMS registration state on the carrier.
2. **Capture the QMI traffic** between the IMS stack and modem during registration and a call (use the existing strace, or `/dev/diag`-based QMI logging, or a Frida tracer as the OpenIMSd project does) to learn the message set for Path B. That also tells us what `imsqmidaemon` really does versus the modem.
3. **Test the modem-side hypothesis on the phone while Android runs:** stop (later, with owner's go-ahead; not done now) the Qualcomm IMS daemons and check whether a VoLTE registration still happens. Equivalent experiment: on a Linux/postmarketOS-style boot of the downstream kernel, use ModemManager plus 81voltd and see whether the modem registers to IMS. If the modem registers with only the IMS data service running, Path B is real.
4. **Audio side:** check whether SM6125 mainline sound card works at all (speaker/mic on the ADSP via q6asm/q6adm). Then check whether the downstream kernel's voice path (`q6voice`/`msm-pcm-voice`) can be ported. Ask the postmarketOS q6voice team whether SM6125 is on their list.
5. Confirm which carrier profile the phone selects on a Dutch SIM (`mcfg` active config via `qmicli --pdc-get-selected-config` once PDC is reachable) and that VoLTE is on for Vodafone NL and Odido; KPN has no profile in this MBN set (needs checking: modem may fall back to generic).

## Dutch 2G/3G situation (fallback)

*(report, dates vary by source; confirm before relying)*
- Odido: 2G off since June 2023; 3G still running per an older source (Odido business blog). [Odido blog](https://www.odido.nl/business-blog/connectiviteit/2g-3g-iot-verdwijnen/)
- KPN: 2G date moved from 1 December 2025 to 1 December 2027. [KPN news](https://www.kpn.com/overons/nieuws/kpn-geeft-meer-tijd-voor-overstap-naar-nieuwe-mobiele-technologieen/), [Totaltele](https://totaltele.com/kpn-confirms-2g-sunset-by-end-of-2025/)
- VodafoneZiggo: no firm date found; "end 2026" to 2030. [ID.nl](https://id.nl/huis-en-entertainment/mobiel/smartphone-en-tablet/ook-vodafoneziggo-stopt-met-aanbieden-van-2g-netwerk), [ACM](https://www.acm.nl/nl/publicaties/gevolgen-van-de-afschakeling-van-2g-en-3g)
- The caller states 3G is already off in NL; this conflicts with the Odido source above, so check each operator's own page.

## Sources

- https://nlnet.nl/project/VoLTE-Qualcom/
- https://gitlab.com/postmarketOS/pmaports/-/issues/1878
- https://gitlab.com/postmarketOS/pmaports/-/issues/1338
- https://gitlab.com/postmarketOS/pmaports/-/merge_requests/6032 (gitlab.postmarketos.org mirror)
- https://gitlab.com/postmarketOS/pmbootstrap/-/merge_requests/1314
- https://postmarketos.org/blog/2025/06/17/volte-project-qmi-sniffing-with-frida/
- https://postmarketos.org/blog/2026/05/08/q6voice-project/
- https://community.particle.io/t/mt-sms-incoming-sms-and-volte-work-on-android-14-but-not-ubuntu-rild-does-not-register-ims/71939
- https://manpages.debian.org/trixie/81voltd/81voltd.1.en.html
- https://codeberg.org/DylanVanAssche/imsd (search snippet only; page fetch aborted)
- https://lists.freedesktop.org/archives/modemmanager-devel/2025-February/010004.html (search snippet only)
- https://wiki.postmarketos.org/wiki/Fairphone_4_(fairphone-fp4) (search snippet only)
- https://forum.sailfishos.org/t/volte-call-is-not-working-on-sony-experia-10-ii-caller-specific-reproducible/28984
- https://forums.ubports.com/topic/8748/status-of-volte-voice-over-lte-4g-implementation?page=2 (search snippet only)
- https://docs.qualcomm.com/bundle/publicresource/80-PF458-8/topics/ims_settings.md
- Dutch 2G: odido.nl, kpn.com, totaltele.com, id.nl, acm.nl links above
- Our phone: `getprop`, `/vendor/bin/qrtr-lookup`, `/vendor/firmware_mnt/image/mbn_sw.txt`, `docs/clean-room/interfaces/imsdatadaemon.md`

Caveats: pages for postmarketos.org blog redirect to nura.eco (fetched; treated as data). The Particle forum thread is a single user's reverse engineering, not authoritative. Several citations come from search-result snippets only, marked above.
