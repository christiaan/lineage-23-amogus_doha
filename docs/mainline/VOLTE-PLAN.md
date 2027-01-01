# VoLTE on the mainline image: plan (#240, #87 line 4)

Desk research, 2026-12-24. No phone, no builds. Labels: *(observed)* = in
our logs, docs or source trees; *(report)* = a third-party source, linked
in "Sources"; *(guess)* = mine, to be checked. Builds on
`docs/clean-room/VOLTE-RESEARCH.md` (2026-12-01),
`~/doha/mainline/m5-orchestration/research/calls-240.md` and `pdc-240.md`
(2026-12-14/22), and #61 (VoLTE on the LineageOS build).

In this public copy the SIMs and networks are neutral: "the data-plan SIM" is on
operator A (network codes written as 20499 and 20497), "the other SIM" on
operator B (20498), and `CARRIER_X` is operator A's carrier profile (MBN).

Why now: the owner made VoLTE a requirement of the daily-drivable
milestone on 2026-12-24 (#87 line 4: "2G/3G calls alone do not meet this
line"). CS calls already work on mainline (2026-12-16/19, #266/#268).

## 1. Summary

- **Recommended route: B, modem-side IMS driven from our open radio
  service.** On this phone the IMS client (SIP, registration, MMTEL,
  voice media) runs inside the modem. The application processor (AP) has
  to give the modem three things. First, a carrier profile with IMS on.
  The modem picks one by itself for the data-plan SIM. Second, an IMS PDN when the
  modem asks for one, through the AP-side "IMS data" QMI service
  (770 = 0x302), which nothing serves on mainline today. Third, call
  control over QMI Voice, which we already have. Call audio uses the same
  VoiceMMode1/q6voice path as the CS calls that work now.
- The one missing piece is an **IMS data service server** (the job of
  Qualcomm's `imsdatadaemon`, and of `81voltd` on postmarketOS). It
  answers the modem's "start connection" request (0x20) by starting a WDS
  data call on the IMS APN. Expected size: S-M in `radio-hal-open`. Then
  come checks of what Android sees (calls, SMS over IMS).
- **No step of route B needs a persistent write to the modem**, as far as
  can be seen from the desk. The data-plan SIM matches
  `CARRIER_X`, which has IMS on and is auto-selected by the modem. On top of
  that, the mainline image serves the modem's EFS **read-only**
  (`rmtfs -r`, partitions set read-only in the kernel, persist mounted
  `ro`). Any EFS/NV/PDC write the modem makes stays in a RAM buffer and is
  gone at the next boot. LineageOS on slot A never sees it.
- **First phone step:** read-only, with the data-plan SIM in, on the
  mainline image. Run `qrtr-lookup`, `qmi-probe pdc-list` (on qcom-open-daemons
  `main`, never run yet) and a new read-only `qmi-probe ims-status` (IMSA
  registration and services status, IMS settings "services enabled").
  This needs the SIM in the tray and no data session. No modem write and
  no owner go-ahead beyond that.

## 2. What we know

| Fact | Source |
|---|---|
| The modem (QRTR node 0) itself serves **IMSA (33)**, **IMS settings (18)** and IMS QMI Priv (77) on mainline, even without a SIM. | *(observed)* `~/doha/mainline/logs/p1222e-a/qrtr-lookup.txt`, p1222d-a, p281-d0 |
| On LineageOS the AP serves **IMS data service 770** (node 1, `imsdatadaemon`): the modem is the client and asks the AP for the IMS PDN. Nothing serves 770 on mainline. | *(observed)* `logs/m9a-222g-trace1/lineage-qrtr-lookup.txt`; `docs/clean-room/interfaces/imsdatadaemon.md` |
| The vendor IMS blobs hold no SIP/voice stack on the AP: `lib-siputility`, `lib-rtpcore`, `lib-imsvt*`, `lib-imsrcs*` are for RCS and video. `imsqmidaemon` is an IMSS client of the modem plus DMS/DSD/NAS/Voice/WDS. | *(observed)* `device/motorola/amogus/proprietary-files.txt` in `~/android/doha-24.0`; `docs/clean-room/interfaces/imsqmidaemon.md` |
| LineageOS 24.0 makes VoLTE calls on the test unit: the other SIM with `CARRIER_B`, incoming call `call_type=LTE`, AMR-WB, audio both ways. The audio HAL used the **`voicemmode1-call`** use case, the same front end our mainline q6voice port drives. | *(observed)* #61 comment 7503 (2026-11-26) |
| The data-plan SIM on LineageOS 24.0: the modem auto-selected **`CARRIER_X`**, IMS registered over LTE. There was no call test (the owner skipped it). | *(observed)* #61 comment 7491 (2026-11-25) |
| **The data-plan SIM is on operator A's network.** The mainline CS calls fall back LTE to UMTS (seen 2026-12-16). Operator A gives no 3G end date. So CS calls on the data-plan SIM end with that 3G. | *(observed)* `gsm.sim.operator.numeric` in the mainline logs; `docs/mainline/MODEM.md` "SIM session of 2026-12-16"; *(report)* the operator's 3G page |
| The modem picks the carrier MBN itself, from the IIN/PLMN lists in each MBN's trailer. A SIM no MBN lists (operator B: the other SIM) gets `EMEA_APAC_SUPER`, which has `IMS_enable = 0`. Our LineageOS release fixes that with `mbn_fallback` (PDC Set Selected + Activate of `carrier_b.mbn`, doha-lineage PR #30, merged), so released LineageOS builds already do PDC writes on users' phones. | *(observed)* `device/motorola/amogus_doha/mbn_fallback/mbn_fallback.c`; #61 comments 7082, 7491, 7503 |
| The 94 carrier MBNs were loaded into the test unit's EFS by LineageOS (QCRIL's MBN_OTA, 2026-11-14). Mainline serves the same `modemst1/2` and `fsg` (read-only), and tqftpserv serves `/readonly/vendor/fsg`, so the mainline modem should see the same PDC store and the last selection LineageOS made. Which one that is: unknown, and `pdc-list` answers it. | *(observed)* #61 c7081; `mainline/android/modem/doha-modem.rc`; *(guess)* that nothing differs |
| On mainline, Android shows `VopsSupport = 1` on operator A's LTE: the network offers IMS voice over PS. | *(observed)* logcat `VopsSupportInfo` lines |
| Mainline EFS safety: `rmtfs -r -P -o /mnt/vendor/rmtfs -s -v`. `-r` writes to a malloc'd shadow buffer, `storage_sync()` is a no-op. `doha-partition-ro` sets `persist modemst1 modemst2 fsc fsg_a fsg_b` read-only before rmtfs starts, persist and fsg are mounted `ro,noload`. The modem's `/readwrite` (tqftpserv) lives in `/data/vendor/tmp/tqftpserv`, the mainline userdata. | *(observed)* `mainline/android/modem/doha-modem.rc`, `docs/mainline/MODEM.md` "EFS safety" |

Not known yet: whether the mainline modem registers IMS once it gets a
PDN. Also not known: whether it wants anything else from the AP (the
IMSA/IMSS "Bind", an IMS settings push, something on service 77), and
whether `Dial Call` with call type VOICE (0) gets VoLTE or forces CS.

## 3. What VoLTE needs on SM6125 (MPSS), by side

**Modem side**
- A software MBN with IMS on, selected for the SIM. For the data-plan SIM that's
  `CARRIER_X`, chosen by the modem's own auto-selection. For operator B's
  SIMs a fallback is needed, as on LineageOS. That is a PDC write,
  but on mainline it doesn't persist (section 6).
- IMS enabled in the modem's IMS settings (the MBN's `/nv/item_files/ims/*`).
  Readable through IMS settings (service 18) "Get IMS Services Enabled
  Setting" (0x90). The "Set" counterpart (0x8F) writes NV. Not planned.
- The IMS client runs in the modem: SIP, IMS-AKA against the USIM/ISIM,
  IPsec, P-CSCF from the PDN's PCO, MMTEL. The AP does not see the SIP
  traffic *(report: Particle forum, imsd README "IMS usually runs in modem
  firmware"; observed: no AP SIP stack in the vendor blobs)*.

**Data path (AP side)**
- An **IMS data service server** on QRTR service 770 (0x302). The modem
  sends request 0x20 "start connection" with a WDS spec (APN string,
  profile indices, IP family). The AP starts that PDN, answers, and sends a
  "connection changed" indication with the address. 0x21 is "stop
  connection". Other requests can be answered as no-ops
  *(report: 81voltd README and `imsd.qmi`, GPL-2.0-or-later: we take only
  the protocol facts, not code; confirm the TLVs on our modem before
  coding)*.
- The PDN itself goes through QMI WDS, which the radio service already
  uses for mobile data (#229): Start Network Interface with the APN TLV
  from the modem's request. **No WDS Create/Modify Profile** (those write
  NV). Whether the AP needs a netdev/route for the IMS PDN, or the modem
  uses it internally only, is open. On LineageOS Android shows
  `rmnet_data1` with caps `IMS&MMTEL` (#61 c7503), so bringing up the
  netdev as for a data call is the safe default *(guess)*.

**Call control (AP side)**
- QMI Voice as today: Dial Call, Answer, End, All Call Status
  indications. VoLTE calls show call mode LTE (4) in the call info.
  Android needs no ImsService: it dials through `IRadioVoice` as for CS,
  and the modem picks the domain *(guess, to test: `Dial Call` call type
  VOICE (0) may still go CS. Then the type would be VOICE_IP (2), which
  the emergency guard refuses today. That's a reviewed code change in
  `qmi::guard`, not a guard switch-off, but #295 is the owner's area:
  mention it in the PR)*.
- SMS: WMS already decodes "message came over IMS" (TLV 0x16). MT SMS over
  IMS may need a different ack path. Check it after registration works.

**Audio**
- The same ADSP voice session as CS: VoiceMMode1 (VSID 0x11C05000), the
  front end our q6voice port opens (#266/#268). The modem and ADSP pick
  the codec (AMR-WB etc.). The FE stays 8 kHz mono, and our back ends stay
  at 48 kHz (`AUDIO.md` section 5) *(observed on LineageOS: `voicemmode1-call`
  for VoLTE; report: Particle forum capture, the same VSID and FE)*. So no
  new audio work is expected, apart from checking that the call-audio hook
  starts on a call with mode LTE too.

## 4. Routes, ranked

### B. Modem-side IMS, driven by `radio-hal-open` (recommended)

Effort: S-M for the IMS data server and status reads, plus phone
iterations. Risk: medium. Nobody has shown it on Android-on-mainline.
81voltd + ModemManager gives VoLTE on some SDM845 phones and carriers
(one tester: Optus yes, Telstra no) *(report)*. Fits the clean-room goal,
and the modem does the work, so the AP can suspend (good for #87 line 2).

| Step | Where | Writes to the modem? | Needs |
|---|---|---|---|
| B0. Read-only `qmi::imsa` + `qmi::ims_settings` and `qmi-probe ims-status`: IMSA Get IMS Registration Status (0x20), Get IMS Services Status (0x21), IMS settings Get IMS Services Enabled Setting (0x90). Encoders and decoders from libqmi's `qmi-service-imsa.json`/`qmi-service-ims.json` (ids in section 8). A send allow-list of those ids only, with host tests like `pdc-list`'s. | desk | no | nothing |
| B1. Phone, read-only: `qrtr-lookup`, `qmi-probe pdc-list`, `qmi-probe ims-status`, `getprop gsm.sim.operator.numeric`. Expected: CARRIER_X (or CARRIER_B) active, VoLTE enabled, IMS not registered. | phone | no | the data-plan SIM in the test unit; mainline image |
| B2. Desk: IMS data service server (service 770, version 1, instance 0) in `radio-hal-open` behind a property (`persist.vendor.radio.open.ims`, off by default). First mode "log only": publish the service, log the modem's 0x20 request (APN, IP family, profile) and answer with an error, without starting a PDN. | desk | no | nothing |
| B3. Phone: B2's log-only mode. Shows that the modem asks and what it wants. | phone | no (we only answer) | the data-plan SIM |
| B4. Desk + phone: answer 0x20 by starting WDS on the requested APN (no profile write), send the connection indication, and stop on 0x21. Watch IMSA registration (indication 0x23). | phone | no persistent write. The modem's own EFS writes go to RAM | the data-plan SIM. The IMS PDN is a mobile network: that SIM only, per CLAUDE.md; check `dumpsys connectivity` that no INTERNET network came up |
| B5. Calls: outgoing and incoming with the owner's second phone, call mode LTE in the call info, audio both ways on the earpiece, proximity. If VOICE (0) goes CS, add VOICE_IP to the guard (reviewed). | phone | no | owner + call partner (#87 line 4) |
| B6. SMS send/receive while IMS is registered. Emergency stays guarded. | phone | no | owner |
| B7. Only for operator B's SIMs: the `mbn_fallback` logic (CARRIER_B when the modem picks the super MBN) in the radio service. **PDC Set Selected + Activate: a modem write**, volatile on mainline. Not needed for the data-plan SIM. **Built on 2026-12-30 as a service of its own, see section 11** (#240 c23391). | phone | yes (volatile) | owner's go |

What can run without a SIM: B0, B2 and the host tests. B1 without a SIM
shows only the PDC store and IMS settings, not the auto-selection. All
registration steps need the data-plan SIM.

### C. Open AP-side IMS client (fallback if the modem's IMS can't be driven)

`imsd` by Catcrafts (C++, GPL-3.0, v1.2.7 of 2026-12-04) runs the whole
IMS client on the AP: SIP over the IMS PDN, IPsec with `ip xfrm`, AKA
through the USIM/ISIM, AMR-WB/AMR/G.711 on the AP, audio through
PipeWire. It makes VoLTE calls on the Fairphone 6 with postmarketOS, on
a few carriers *(report)*. wwand-ims (OpenWrt, GPL-2.0,
2026-11) does the same with a Quectel module *(report)*.
- For us: port it to Android (it uses ModemManager, PipeWire, systemd,
  D-Bus). An ImsService (MmTelFeature) or call bridge into Telecom. AP
  audio with echo cancellation instead of the ADSP voice path. Kernel ESP
  and xfrm config. UIM APDU access for AKA. The AP stays awake for SIP
  keep-alives (the drain target of #87 line 2 is at risk).
- Effort XL, risk high. No modem write. Needs the data-plan SIM from the
  first registration test. Worth keeping as the plan if B3/B4 show that
  the modem refuses to register.

### A. Qualcomm's IMS blobs on mainline (not recommended)

`ims.apk` talks to QCRIL's `IImsRadio`. So route A means running QCRIL
instead of our radio service, plus `imsqmidaemon` and `imsdatadaemon`,
which brings up the PDN through `libdsi_netctrl` and netmgrd. netmgrd uses
the downstream rmnet_ipa ioctls that mainline IPA doesn't have
(`docs/clean-room/netmgrd.md`, VOLTE-RESEARCH.md path A). Plus `/dev/diag`
and the vendor HIDL stack. Effort L-XL, risk high. It also throws away the
open radio service and contradicts the clean-room goal. No step is
cheaper than route B's: B needs only the one piece of
`imsdatadaemon`'s job that we can't skip.

## 5. Modem writes, all routes

| Write | Route | Needed for the data-plan SIM? | Persistent on mainline? |
|---|---|---|---|
| PDC Set Selected (0x23) + Activate (0x27) | B7 | no (auto-selection) | no: EFS is a RAM shadow (`rmtfs -r`) |
| IMS settings Set Services Enabled (0x8F) | B, only if B1 shows VoLTE off | probably no (CARRIER_X has IMS on) | no, same reason |
| WDS Create/Modify Profile | none | never: use the APN TLV | would be RAM-only too, but not used |
| Our IMS data server's answers, WDS Start Network Interface | B4 | yes | not a config write: a session |

Each one is still flagged before it runs (CLAUDE.md). PDC stays read-only
in our tools until the owner says otherwise.

## 6. Why the PDC route was parked, and what has changed

- #240 comment 10395 (2026-12-14) and comment 15173 (2026-12-22) record
  "owner decisions": VoLTE parked, PDC Set Selected/Activate (branch
  `pdc-go-240`, 91230f3) parked, "ask the owner again only if there is no
  other way". **Both comments were written by `claude` (the
  orchestrator).** No comment from the owner's own account
  is on #240. They probably relay what the owner said in a session, but
  they are not his words. The reason given (c10395): selecting an MBN
  "writes modem persistent config".
- What has changed since: (1) VoLTE is now required (#87, 2026-12-24).
  (2) For the data-plan SIM no selection is needed at all: the modem picks
  `CARRIER_X` (#61 c7491). (3) On the mainline image a PDC write is not
  persistent: EFS is served read-only from a RAM shadow. A reboot
  undoes it, and LineageOS on slot A keeps its own state. (4) Our
  LineageOS release already ships PDC writes (`mbn_fallback`).
- So route B doesn't need the parked code, and the plan doesn't ask to
  unpark it. If an operator B SIM must have VoLTE on mainline later (B7),
  ask the owner then, with fact (3).

## 7. First phone step (next owner session) and the desk work before it

Desk, before the session:
1. B0: `qmi::imsa`, `qmi::ims_settings` (read ids only, a send allow-list,
   host tests with byte-exact requests, truncated/garbage replies) and
   `qmi-probe ims-status`. Output scrubbed like `pdc-list` (no 6+ digit
   runs: IMSI/MSISDN can appear in IMS error text).
2. A `volte-probe.sh` host script that pushes `qmi-probe` and runs the B1
   reads with `timeout -k 2` each. It checks the SIM first
   (`gsm.sim.operator.numeric` = 20499, else stop), touches no data
   setting, and writes `~/doha/mainline/logs/<image>-volte-b1/`.
3. Optional, same session if the time is there: B2's log-only IMS data
   server (behind its property, off by default), so B3 can run straight
   after B1.

On the phone (B1), read only:
- Needs the data-plan SIM in the test unit (the owner's hands), the
  installed mainline image (slot B) and adb. No data session, no modem
  write, no call. Not during the overnight battery run.
- Reads: `qrtr-lookup` (33/18/77 there, 770 absent), `pdc-list` (active and
  pending config, the 94 entries), `ims-status` (registration status and
  error code/text, VoLTE/SMS service status, services-enabled flags).
- Stop condition: the output is attached to #240 and answers (a) which MBN
  is active with that SIM and (b) whether VoLTE is enabled in the modem.
  Then B2-B4.

## 8. Message ids (from libqmi 1.38 data files, to confirm on the modem)

- IMSA (service 0x21 = 33): Get IMS Registration Status 0x20 (out 0x11
  error code u16, 0x12 status u32, 0x13 error text, 0x14 technology u32);
  Get IMS Services Status 0x21 (0x10 SMS, 0x11 voice, 0x12 VT status u32;
  0x13-0x15 their technology); Register Indications 0x22 (0x10/0x11 u8);
  indications 0x23 registration changed and 0x24 services changed; Bind
  0x33 (0x10 u32).
- IMS settings (service 0x12 = 18): Get IMS Services Enabled Setting 0x90
  (0x11 voice, 0x12 VT, 0x15 VoWiFi, 0x18 registration, 0x19 UT, 0x1A SMS,
  0x1C USSD, all u8); Set 0x8F (**writes**, not used); indication 0x91; Bind
  0x98.
- IMS data (service 0x302 = 770, AP is the server): 0x20 start connection
  (TLV 0x01 WDS spec: APN, profile indices, IP family), its response and
  the connection-changed indication; 0x21 stop connection; a no-op
  request.
- Voice (0x09): call type VOICE 0x00, VOICE_IP 0x02, EMERGENCY 0x09; call
  mode LTE 0x04 (`qmi-enums-voice.h`).
- PDC (0x24): as in `pdc-240.md`.

## 9. Risks and open questions

- The modem may not register with only the IMS data server (B4). Then the
  next suspects are IMSA/IMSS Bind, an IMS settings push the stock stack
  makes at boot (LineageOS logs `REQUEST_SET_IMS_CONFIG error: 2`, #61),
  and service 77. A QMI trace of the stock stack on LineageOS (slot A)
  would settle it, but booting LineageOS writes the real EFS, so that's an
  owner decision.
- The IMS PDN's IP family: operator A's `ims` APN may be IPv6-only. Check the
  radio service's IPv6 data path (#229) first.
- Domain selection for MO calls (VOICE vs VOICE_IP), and SRVCC/handover
  to 3G during a call: the modem's job, but our call-state code must
  follow a call whose mode changes.
- Emergency calls over IMS: out of scope, stay guarded (#295).
- VoLTE calls with the data-plan SIM were never tested on LineageOS either (registration
  only). If B5 fails on audio, a LineageOS call test with that SIM tells the
  network from our image.
- Operator A's 3G end date (the data-plan SIM's CS fallback) is not announced.

## 10. Phone test of the IMS data server (B3-B5)

Desk part done on 2026-12-24: qcom-open-daemons PR #37 (branch
`ims-dcm-240`) adds the IMS data server to `radio-hal-open`
(`daemons/radio-hal/src/ims_dcm.rs`, protocol in
`crates/qmi/src/ims_data.rs`, from 81voltd's README and `imsd.qmi`). It
needs an image built with that branch (and qod PR #36 for `qmi-probe
ims-status`). Nothing below has run yet.

**Switches** (all `persist.vendor.radio.open.*`, off when unset). Since
the p1236 image (#240) `device.mk` sets `ims=1` and `ims_plmn=20499,20497` (`20499,20497,20498` from p1237, see below)
as vendor defaults (a value stored by `setprop` in `/data/property` wins);
`ims_profile` stays unset:

| Property | Test value | Effect |
|---|---|---|
| `ims` | `1` | publishes QRTR service 770 (v1, instance 0) and serves it. Unset or anything else: not published, as on images without it |
| `ims_plmn` | `20499,20497,20498` | the registered network must be in this comma-separated list (operator A, and operator B for the other SIM since p1237). **Must be set**: unset or empty refuses every PDN. Image default since p1236 (in this copy all three are placeholders: put your own network codes in `device.mk`) |
| `ims_profile` | unset | `0` leaves the modem's 3GPP profile index out of Start Network (APN and IP family only); try it if Start Network is refused |

What the server does on the modem's Start Connection: it answers at
once, then WDS Bind Mux Data Port (a mux id from the data calls' pool),
Set IP Family, Start Network (the modem's APN and IP family, and its
profile index as a reference: no profile is written) and Get Current
Settings. Then a Connection Changed indication, up with the address or
down. Nothing writes a profile, NV, EFS or PDC.

**Update 2026-12-25 (owner decision, #240).** IMS (VoLTE) is now allowed on
the other SIM too: the image sets `persist.vendor.radio.open.ims_plmn` to
`20499,20497,20498` (operators A and B), so the gate no longer refuses the
other SIM's IMS PDN, and the "held three ways" text below is
outdated for the PLMN gate. **Internet data on the other SIM stays forbidden**: that
rule is unchanged and is now held by the owner's procedure (data switch off,
checks after every boot), not by this gate. The image also sets
`ro.telephony.default_network=9` (LTE/GSM/WCDMA), because a fresh /data
otherwise allowed GSM/UMTS only. `ims` itself is still off until set.

**The mobile-data rule (CLAUDE.md: data on the other SIM costs money).** The IMS PDN is not internet
data: Android doesn't see it, it isn't in `dumpsys connectivity`, and no
`rmnet_data*` link is made for it. It is still a PDN on the mobile network,
so the rule still applies: **with the other SIM in, no PDN at all**. That
is held three ways (**outdated since 2026-12-25**: the owner allowed IMS on the other SIM, so the image lists 20498 and the first two points below no longer apply; what still keeps internet data off on that SIM is Android's mobile-data switch, off by default, plus the procedure checks in the last point):
- `ims_plmn=20499` (operator A). The other SIM registers on operator B
  (20498), so the gate refuses its Start Connection before any WDS
  request ("IMS data: Start Connection refused: network 20498 is not in
  persist.vendor.radio.open.ims_plmn"). The gate is checked again every
  second while a PDN is up, so a SIM swap or a move to another network
  ends the PDN.
- Since p1236 the image defaults `ims` to `1`, so service 770 is published
  at every boot, also with the other SIM in; the PLMN gate above is what keeps it
  from getting a PDN, which is why `ims_plmn` is a default too and must never
  contain `20498`. `ims` is persistent. Set it to `0` at the end of each test session, so a
  later session with the other SIM starts with the service not even published.
- The checks CLAUDE.md lists for internet data (`dumpsys connectivity`,
  `ip addr` on `rmnet_data*`) **don't show an IMS PDN**. With the other SIM in,
  check the radio service's log instead: there must be no `IMS PDN ... up`
  line (`adb logcat -d -s radio-hal-open | grep -E 'IMS (PDN|data)'`).

The Android mobile data switch and `persist.vendor.radio.open.data`
don't affect the IMS PDN. The IMS switch doesn't affect them either.
Turning mobile data off with `svc data disable` leaves IMS registered,
as on stock.

**Steps** (the data-plan SIM in the test unit, mainline image with PR #37, adb
root, `qmi-probe` from qod `main` in `/data/local/tmp`):

1. Before: `getprop gsm.sim.operator.numeric` must be `20499`, else stop.
   `qrtr-lookup | grep -E '^ +(33|18|770) '`: 33 and 18 on node 0, no 770.
   `/data/local/tmp/qmi-probe ims-status`: expected `IMSA  registration:
   not-registered`, with `IMS   enabled: voice yes ...`. If voice is not
   enabled, stop: that is a modem configuration question (section 5).
2. Switch on:
   `setprop persist.vendor.radio.open.ims_plmn 20499; setprop persist.vendor.radio.open.ims 1`.
   The thread looks at the switch every 5 s. Expected in
   `logcat -s radio-hal-open`: `IMS data service 770 published`, and 770
   on node 1 in `qrtr-lookup`.
3. The modem's request (this is B3, and it confirms the protocol): `IMS
   data Start Connection: APN "ims", IP family 1, profiles ..., connection
   ..., subscription ...`. Note the APN, the IP family (0 IPv4, 1 IPv6) and
   the profile indices: those are the facts the 81voltd layout predicts.
   If no request comes within a minute, toggle airplane mode once (the
   modem may ask only at attach). If the line shows `can't decode`, keep
   the log: the TLV layout differs from 81voltd's, and a hex dump is the
   next step.
4. The PDN (B4): `IMS PDN on "ims" (IPv6) up`. If the line is instead
   `Start Network refused: QMI error ..., CallEnd {...}`, retry with
   `setprop persist.vendor.radio.open.ims_profile 0`. The modem asks again
   by itself, or after an airplane-mode toggle.
5. Registration: run `qmi-probe ims-status` every few seconds for up to
   2 minutes. Expected: `IMSA  registration: registered` (technology wwan),
   then voice `available`. Android may also show the VoLTE icon. Attach
   the radio log and the `ims-status` output to #240.
6. VoLTE call (B5, the owner plus a call partner): an outgoing and an
   incoming call. VoLTE or CS fallback: CS fallback moves the phone to 3G
   for the call. During the call, `dumpsys telephony.registry | grep -o
   'getRilVoiceRadioTechnology=[^ ]*' | head -1` stays `14` (LTE) for
   VoLTE and changes to a UMTS/HSPA value for a fallback. The radio log's
   `call status:` lines show only id and state, not the call mode
   (LTE = 4); logging it is a small follow-up if the RAT check is
   unclear. Check audio both ways on the earpiece. If an outgoing call
   goes CS while IMS is registered, the next step is the VOICE_IP call type
   (section 3, guard change, the owner's area #295).
7. End: `setprop persist.vendor.radio.open.ims 0`. Expected: `IMS data:
   the service stops; ending the IMS PDNs`, `IMS data service withdrawn`,
   and 770 gone from `qrtr-lookup`. Leave `ims_plmn` set: it only narrows.

Stop conditions: registration reached and a call made (attach the logs
and close the B4/B5 rows), or a refusal whose cause is clear from the log
(stop and report it with the log). If the modem never sends Start
Connection with 770 published, the next suspects are in section 9 (IMSA
Bind, the IMS settings push, service 77).

## 11. `mbn_fallback`: VoLTE with the other SIM (operator B)

Written on 2026-12-30. **Works on the phone with the other SIM (2026-12-31,
p1256b, results at the end of this section).** Cause: the modem has no profile (MBN) for operator B, falls back
to `EMEA_APAC_SUPER`, and that one has IMS off (#240 c22342). This is step B7,
as a service in the image instead of code in the radio service.

**What it does.** `mbn_fallback` (`mainline/android/device/motorola/amogus_doha_mainline/mbn_fallback/`)
is started by init each time Android has read a SIM. After 15 s it looks at
the SIM in slot 1. If that is in its table (now only operator B's code; in this copy
the placeholder `20498`, see the top: put your own operator's code there and in
`ims_plmn`, or the service does nothing)
and the active profile is `emea_apac_super.mbn`, it selects and activates
`carrier_b.mbn` over QMI PDC. In all other cases it changes nothing:

- Another SIM (operator A's too): it doesn't even ask the modem.
- Another profile active, `carrier_b.mbn` included: nothing.
- **At most one switch per boot.** `vendor.doha.mbn_fallback` is set before
  the write (`20498:carrier_b.mbn`), and no write happens when it is set already.
- The radio service must serve IMS data (service 770). The service waits
  up to 30 s for it. Without it the modem can't get its IMS connection, so
  a switch would gain nothing.
- No call: it waits until the modem has none (at most an hour), then 30 s
  more. It also stops if the calls can't be read.
- `setprop persist.vendor.doha.mbn_fallback 0` turns it off (default 1).

It uses no unit's own data: the target is the file `carrier_b.mbn` in the directory
of the active profile, which the modem itself reports, so another region's
directory works too. If the modem doesn't know that file, it refuses and the
service logs that.

**Why not the LineageOS source unchanged.** Its QRTR and QMI code works
as is: it needs only `AF_QIPCRTR`, and the read-only `qmi-probe pdc-list` got
the same answers from PDC over QRTR on mainline (2026-12-25), with `carrier_b.mbn`
in the list. But it allows one switch per SIM and target instead of one per
boot, switches back for a foreign SIM, matches a whole country's networks except four,
and doesn't look at calls. Its second trigger
(`persist.vendor.radio.mcfg_version`) is set by QCRIL, which mainline doesn't have.

**What a switch does to the modem.** The older docs say the modem restarts.
Our LineageOS logs don't show that: in both switches (2026-11-14 13:15 and
2026-11-26 10:38) the modem read the new file at once, the kernel logged no
modem restart, and on 2026-11-14 the phone was still on LTE when IMS
registered 5.6 s later. (On 2026-11-26 it was in airplane mode.) So service 770
should stay published, and the modem should find it when it starts its IMS
client. With the generic profile there is no IMS connection to lose. What a
switch does to a running call was never tested, hence the wait.

**Modem restart.** Android reads the SIM again, so the service runs again. The
new profile should still be there: rmtfs keeps its copy of the modem's
storage while it runs (`storage_open()` hands out the open buffer again; the
restart logs show the same handles and no close). If the profile is lost
anyway, the service logs it and leaves it until the reboot. A reboot always
starts from the phone's own, unchanged storage, so the switch happens again at each boot.

**Limits.**
- Slot 1 only. PDC's subscription field for Activate isn't known, so a
  second SIM is left alone (as in LineageOS).
- A phone whose modem has no profiles loaded gets no VoLTE this way.
  Stock and our LineageOS load them, mainline doesn't.
- After a switch, a foreign SIM put in without a reboot may keep `CARRIER_B`
  until the reboot.
- If the phone suspends during the 15 s, the rest runs at the next wake-up.

### Phone test with the other SIM (10 minutes)

**Needs the owner's go first:** on an image with this service, the first boot
with the other SIM in changes the modem's profile by itself (in memory only, see
section 6). Mobile data stays **off** throughout. IMS is not visible to
Android, so the data check must print **0 and 0** every time, also while VoLTE works.
If it doesn't: `adb -s $S shell cmd connectivity airplane-mode enable`, and stop.

**0. Before the swap** (test unit, image with the service, any SIM in):
```
cd ~/doha_android; . mainline/android/lib/doha-test.sh; doha_guard && doha_root; S=$DOHA_S
Q=/data/local/tmp/qmi-probe
adb -s $S push ~/doha/mainline/qod-bind-ims/qmi-probe $Q
adb -s $S shell "chmod 755 $Q; svc data disable; settings put global device_provisioning_mobile_data 0"
adb -s $S shell 'getenforce; getprop persist.vendor.doha.mbn_fallback; getprop persist.vendor.radio.open.ims'
doha_data_check
adb -s $S shell reboot -p
```
PASS: `Enforcing`, `1`, `1`, and `entries=0, rmnet addresses=0`. The owner
puts the other SIM in while the phone is off, and starts it.

**1. Data check, as soon as adb is back:**
```
doha_guard && doha_root; doha_data_check
adb -s $S shell getprop gsm.sim.operator.numeric
```
PASS: 0 and 0, and `20498`.

**2. The service, two minutes after the boot:**
```
adb -s $S shell 'logcat -d -s mbn_fallback; getprop vendor.doha.mbn_fallback; dmesg | grep "avc.*mbn_fallback"'
adb -s $S shell "$Q -t 8000 pdc-list | grep active"
doha_data_check
```
PASS: `SIM 20498, MBN emea_apac_super.mbn: selecting .../carrier_b.mbn` once,
then `MBN carrier_b.mbn is active, IMS can register now`; the property is
`20498:carrier_b.mbn`; `carrier_b.mbn` is active in `pdc-list`; no `avc` line; 0 and 0.
- `MBN carrier_b.mbn: nothing to do` also passes: it was active already.
- `MBN carrier_x.mbn: nothing to do`: the generic profile isn't the cause here.
  Go on with step 3, and save the log.
- An error line, or no line at all: FAIL. Save the log and stop.

**3. IMS registration:**
```
adb -s $S shell "$Q -t 8000 ims-status; logcat -d -s radio-hal-open | grep -E 'Start Connection|IMS PDN|registration voice' | tail -6"
doha_data_check
```
PASS: `registered(2)`, `IMS PDN on "ims" (...) up`, `RegHome/Lte`, 0 and 0. If
there is no `Start Connection`, publish service 770 again and repeat the
step (note it in the ticket: then the order needs work):
`adb -s $S shell 'setprop persist.vendor.radio.open.ims 0; sleep 6; setprop persist.vendor.radio.open.ims 1; sleep 40'`.

**4. Incoming call** from another phone. Answer it, and while it runs:
```
adb -s $S shell 'dumpsys telephony.registry | grep -oE "mCallState=[0-9]|getRilVoiceRadioTechnology=[^ ]*" | head -2'
```
PASS: `mCallState=2` and `14(LTE)`, and both sides hear each other. `2(EDGE)`
or a 3G value is a FAIL: the call fell back.

**5. Back to the data-plan SIM:** `doha_data_check` (0 and 0), then `adb -s $S shell reboot -p`,
swap the SIM, start the phone, wait two minutes, and repeat steps 2 and 3.
PASS: `SIM 20499: not in the table, nothing to do`, the property empty,
`carrier_x.mbn` active, `registered(2)`.

The whole test passes if all steps pass. If step 2 passes and 3 or 4
fails, the profile works but the IMS connection on operator B doesn't: that is
work for the radio service.

### Result with the other SIM (2026-12-31, p1256b)

Steps 0 to 4 pass.

- The service switched once, by itself, with airplane mode on:
  `SIM 20498, MBN emea_apac_super.mbn: selecting .../carrier_b.mbn`, active 5.3 s
  later.
- Airplane mode off: on LTE after 1.7 s, IMS connection up after 4.3 s,
  `registered(2)`, voice available, SMS over IMS not.
- Incoming call: answered, 25 s, LTE throughout. Outgoing call: alerting after
  0.4 s, LTE throughout, hung up 0.8 s after the answer. The owner: both
  worked, good sound both ways, quick.
- Mobile data 0 and 0 in all samples, about 7 minutes including both calls.
- Not done: step 5 (back to the data-plan SIM), and an outgoing call of more than a second
  after the answer.

## 12. Sources

- PDC, Set Selected and Activate Config: libqmi, https://www.freedesktop.org/software/libqmi/libqmi-glib/1.18.0/libqmi-glib-PDC-Activate-Config.html .
  Qualcomm's public modem configuration docs say that activating a software (carrier)
  profile updates the running settings, and mention no restart or fallback rule:
  https://docs.qualcomm.com/bundle/publicresource/80-PF458-2/topics/modem_configuration.md .
  No public source found (2026-12-30) on what it does to a call or registration.

- 81voltd: Debian man page https://manpages.debian.org/trixie/81voltd/81voltd.1.en.html ;
  source and README https://sources.debian.org/src/81voltd/1.2.0-2/ (`imsd.qmi`:
  messages 0x20/0x21; "The critical QMI request is IMSD 0x20"); homepage
  https://gitlab.postmarketos.org/modem/81voltd
- imsd (AP-side IMS): https://forgejo.catcrafts.net/Catcrafts/imsd ; Fairphone 6
  report https://lemmy.world/post/49775530
- wwand-ims: https://forum.openwrt.org/t/wwand-ims-volte-for-a-sip-phone-or-pbx-on-the-lan-with-the-router-as-its-own-ims-ue/255515 ,
  https://github.com/ddimension/wwand/blob/main/docs/plugin-wwand-ims.md
- OpenIMSd (NLnet): https://nlnet.nl/project/VoLTE-Qualcom/ ; Dylan Van Assche's imsd:
  https://codeberg.org/DylanVanAssche/imsd (bot wall, search snippets only)
- Particle forum (QMI ids, IMS in modem firmware, VoiceMMode1 capture):
  https://community.particle.io/t/mt-sms-incoming-sms-and-volte-work-on-android-14-but-not-ubuntu-rild-does-not-register-ims/71939
- ModemManager, QMI IMS not supported (Feb 2025):
  https://lists.freedesktop.org/archives/modemmanager-devel/2025-February/010004.html
- libqmi data files 1.38: https://sources.debian.org/src/libqmi/1.38.0-1/data/
  (`qmi-service-imsa.json`, `qmi-service-ims.json`), `qmi-enums-voice.h`; IMSA added in 1.34-1.36:
  https://gitlab.freedesktop.org/mobile-broadband/libqmi/-/merge_requests/347
- Qualcomm IMS settings API: https://docs.qualcomm.com/bundle/publicresource/80-PF458-8/topics/ims_settings.md
- q6voice project: https://postmarketos.org/blog/2026/05/08/q6voice-project/
- The operator's own 3G and 4G-calling pages (links left out in this copy)
- Ours: #61 (comments 7080-7503), `~/android/doha-24.0/device/motorola/amogus_doha/mbn_fallback/`,
  `docs/clean-room/VOLTE-RESEARCH.md`, `docs/clean-room/interfaces/ims*.md`,
  `docs/mainline/MODEM.md`, `docs/mainline/AUDIO.md` section 5,
  `mainline/android/modem/doha-modem.rc`, `~/doha/mainline/logs/p1222e-a/qrtr-lookup.txt`,
  `~/doha/mainline/logs/m9a-222g-trace1/lineage-qrtr-lookup.txt`,
  `~/doha/mainline/m5-orchestration/research/{calls-240,pdc-240,modem-files-lineage}.md`.
