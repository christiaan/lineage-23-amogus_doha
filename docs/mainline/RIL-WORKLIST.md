# RIL worklist: which radio HAL methods Android calls, and what is stubbed

Desk study (backlog 160, 2026-12-22) for #360 and #281. No phone, no code
change. It crosses two things:

- **The radio HAL** (`daemons/radio-hal` of qcom-open-daemons) at the commit
  pinned in `mainline/userspace/pins.txt` (`d289f73`, the #360 merge, when this study was written; `fc1f283` on master
  since, and qcom-open-daemons main is `8f45f29`, PR 570 moves the pin). Its
  `src/hal/generated.rs` implements all 203 methods of the seven AIDL
  interfaces (version 5) and every one answers at once, so nothing waits for a
  timeout. Which ones are real is decided by the tables in `gen/gen_hal.py`
  (`HANDWRITTEN`, `SUCCEED`; everything else answers `REQUEST_NOT_SUPPORTED`).
- **The Android 17 telephony stack** in `~/android/doha-24.0-mainline`
  (`frameworks/opt/telephony/.../internal/telephony`: `RIL.java`, `Radio*Proxy`,
  `GsmCdmaPhone`, `ServiceStateTracker`, `UiccController`, `data/*`,
  `emergency/EmergencyStateTracker`, `DeviceStateMonitor`, ...). "Called when" is
  read from the call sites, not seen on the phone: a method marked "boot" has
  not been checked in a logcat of the mainline image. A row here is a lead
  for a test, not a measured result.

**Status update 2026-12-22 (backlog 218, #360).** Rows below were written
against the pinned `d289f73`. Methods since implemented on qcom-open-daemons
branches say "real on <branch> <commit>, host-tested", and since the pin bump
(checked 2026-12-23, #281) "in pin 06661aab" plus what is known on a modem:
`radio-1222` 3809ab1 (ecall-295, nettypes-360, boot-answers-360, cellinfo-360,
indfilter-360, ussd-decode-360, review fixes), `hold-360` 210b513 (on top of
ed7da73) and `ss-read-360` b1d7648. The branches are not merged into each
other: `hold-360` and `ss-read-360` branch from 550fb94 and lack the
`radio-1222` methods. Handlers checked in `daemons/radio-hal/src/hal/handwritten.rs`
of each branch. **Update 2026-12-23:** `radio-1222` 3809ab1, `hold-360`
210b513 and `ss-read-360` b1d7648 are all ancestors of the pin `06661aab`
in `mainline/userspace/pins.txt` (`git merge-base --is-ancestor`), so the
branch notes above are stale on that point. Pinned is not tested: no log
under `~/doha/mainline/logs/` or ticket comment (#222, #224, #225, #226,
#227, #360, #281) shows any of these methods answered by a modem. The
p1223k-1 and p1223o-6 logcats show SIM state ABSENT. These 10 methods are all
in the pin: `getDeviceIdentity`, `getAllowedNetworkTypesBitmap`,
`setAllowedNetworkTypesBitmap`, `setIndicationFilter`, `getCellInfoList`,
`getLastCallFailCause`, `switchWaitingOrHoldingAndActive` (`hold-360`), and
`getClir`, `getClip`, `getCallWaiting` (`ss-read-360`). The branch list above (`ecall-295`, `nettypes`,
`boot-answers`, `ussd-decode`) covers more than these 10. None of the 10 is
proven on a modem. Android did call two of them on the phone: `getCellInfoList`
(see its line) and `setIndicationFilter` (see its line), both with no SIM.

**Status update 2026-12-22 (backlog 236, #360, #281).** The pin on master is
still `d289f73`. Four more branches of qcom-open-daemons (all branch from
`a5b7f1d`, the tip of `radio-1222`; none is on the pin), each host-tested, none
run on a modem:
- `netsel-360` e56892f: `getNetworkSelectionMode` reads NAS 0x0034 TLV 0x16
  (was hard-coded automatic).
- `smsack-360` 87c9096: `acknowledgeIncomingGsmSmsWithPdu` as a degraded ack
  (WMS SEND_ACK 0x0037; no PDU TLV, so the RP-User-Data is dropped); reviewed,
  no blockers.
- `scan-decode-360` aea93d0: NAS network scan 0x0021/0x0085 decode and encode
  only. No HAL wiring and no allow-list: the first send needs the owner.
- `dsds-config-281` 6992b44: a `SlotLayout` answers `getPhoneCapability`,
  `getNumOfLiveModems`, `getSimSlotsStatus`, `getModemStackStatus`; the default
  is 1 slot, so nothing changes for single SIM.
- `radio-1223` fc1f283: integration branch with `radio-1222`, `hold-360`,
  `ss-read-360`, `netsel-360` (e56892f), `smsack-360`, `dsds-config-281` plus
  a `logicalModemIds` fix (`Vec<u8>`). Not `scan-decode-360`. Pinned by the
  open branch `radio-1223-pin` (not on master), built into image p1223a.
The roaming guard (`begin_setup_data_call`, 9 tests) is already in `radio-1222`.
Where this update and a section below disagree, this update is newer.

**Status update 2026-12-22 (backlog 499, #360, #281).** qcom-open-daemons PRs
17-24 are merged into `main` (head `8f45f29`): every branch named in the two
updates above (`radio-1222`, `hold-360`, `ss-read-360`, `netsel-360`,
`smsack-360`, `dsds-config-281`, `radio-1223`) is on main now, and so is the D1b
bind code (PR 23: `bind.rs` `bind` and `connect_bound`, `qmi-probe dsds-bind`).
`pins.txt` on master says `fc1f283` until doha_android PR 570 (needs image
test) moves it to `8f45f29`. Below, "branch X, not on the pin yet" reads "on
main (`8f45f29`), not yet on master's pin". The owner allowed NAS Bind 0x45
through the #295 emergency guard (comment 15159; Voice stays fully guarded).
`scan-decode-360` is still decode only; PDC send stays parked (#240).

Status words: **real** = hand-written, talks QMI. **stub OK** = answers `NONE`
with empty or default values, nothing sent to the modem. **N/S** =
`REQUEST_NOT_SUPPORTED`. Where a real method is only partly real it says so.

## 1. What the HAL implements (every method)

### IRadioConfig (12)
- real: `getSimSlotsStatus` (from UIM card status), `setResponseFunctions`.
  On dsds-config-281 6992b44 / radio-1223: answered from a `SlotLayout`
  (default 1 slot), not on the pin yet.
- real: (fixed answer, no QMI) `getHalDeviceCapabilities` (false, full set).
  On the pin `getNumOfLiveModems` (1) and `getPhoneCapability` (one modem,
  one active voice/data) are fixed answers too; on dsds-config-281 they
  come from the same `SlotLayout`.
- stub OK: `setNumOfLiveModems`, `setPreferredDataModem`.
- N/S: `setSimSlotsMapping`, `getSimultaneousCallingSupport`, `getSimTypeInfo`,
  `setSimType`, `rebootModem`.

### IRadioModem (18)
- real: `getBasebandVersion`, `getImei`, `setRadioPower` (the two
  emergency-call flags are ignored), `requestShutdown` (= radio power off),
  `setResponseFunctions` (also sends `rilConnected` and `radioStateChanged`).
- real: (fixed answer, no QMI) `getRadioCapability` (the constant `RAF`: GSM family,
  UMTS family, TD-SCDMA, LTE; no NR, no CDMA), `getModemStackStatus` (true; from the `SlotLayout` on
  dsds-config-281, not on the pin yet).
- stub OK: `enableModem`, `getHardwareConfig` (empty), `sendDeviceState`.
- real, in pin 06661aab (radio-1222 3809ab1), host-tested, still not on a modem (no run): `getDeviceIdentity` (IMEI/SVN from DMS Get IDs, ESN/MEID empty unless sent). Android never sent it in the p1223c-2 / p1223k-1 logcats (#360 c13853, c14293); the old "not supported on service MODEM > 2.2" lines in `m9a-222*` are from before this code.
- N/S: `getModemActivityInfo`, `nvReadItem`, `nvWriteItem`,
  `nvResetConfig`, `nvWriteCdmaPrl`, `setRadioCapability`.
- `responseAcknowledgement` returns Ok.

### IRadioSim (37)
- real: `getIccCardStatus`, `getImsiForApp`, `supplyIccPin[2]ForApp`,
  `supplyIccPuk[2]ForApp`, `changeIccPin[2]ForApp`, `iccOpenLogicalChannel`,
  `iccCloseLogicalChannel[WithSessionInfo]`, `iccTransmitApdu{Basic,Logical}Channel`
  (follows `61 xx` with GET RESPONSE).
- real: (part of the input only) `iccIoForApp` answers READ BINARY, READ
  RECORD in absolute mode (P2 = 4, record not 0) and GET RESPONSE; UPDATE
  BINARY / UPDATE RECORD (writes), STATUS and READ RECORD next/previous
  answer `REQUEST_NOT_SUPPORTED`. `getFacilityLockForApp` /
  `setFacilityLockForApp` handle facility "SC" (SIM PIN lock) only, from the
  card status / UIM Set PIN Protection; any other facility (FD, AO, OI, ...)
  is `REQUEST_NOT_SUPPORTED`; "SC" with no card is `INVALID_SIM_STATE`.
- real: (fixed answer, no QMI) `areUiccApplicationsEnabled` (always true; hand-written,
  not "stub OK" in the generator).
- stub OK: `enableUiccApplications` (nothing is sent, so a SIM can't be
  disabled), `reportStkServiceIsRunning`.
- N/S: `getAllowedCarriers`, `setAllowedCarriers`, `getCdmaSubscription`,
  `getCdmaSubscriptionSource`, `setCdmaSubscriptionSource`,
  `getSimPhonebookCapacity`, `getSimPhonebookRecords`,
  `updateSimPhonebookRecords`, `requestIccSimAuthentication`, `sendEnvelope`,
  `sendEnvelopeWithStatus`, `sendTerminalResponseToSim`,
  `setCarrierInfoForImsiEncryption`, `setSimCardPower`, `setUiccSubscription`,
  `supplySimDepersonalization`.

### IRadioNetwork (55)
- real: (answered from the state the HAL tracks, NAS indications and polls,
  not by a fresh QMI query per call) `getVoiceRegistrationState`,
  `getDataRegistrationState`, `getOperator`, `getSignalStrength`,
  `getVoiceRadioTechnology`.
- real: (talks QMI) `setSignalStrengthReportingCriteria` (NAS Config Signal
  Info; the thresholds are kept), `get/setUsageSetting` (`getUsageSetting`
  answers `INTERNAL_ERR`, not N/S, if the modem reports none).
- real on netsel-360 e56892f / radio-1223, host-tested, not on the pin yet:
  `getNetworkSelectionMode` reads NAS 0x0034 TLV 0x16. On the pin it is
  still a fixed answer, always automatic.
- real: (fixed answer, no QMI, as pinned) `getAllowedNetworkTypesBitmap`
  was the constant `RAF`; see the next item.
- real, in pin 06661aab (radio-1222 3809ab1), host-tested:
  `getAllowedNetworkTypesBitmap` / `setAllowedNetworkTypesBitmap` (the modem's
  mode preference, request masked with `RAF`) and `setIndicationFilter` (NAS
  Register Indications): still not shown on a modem. Android did call
  `setIndicationFilter` on the phone with no SIM (`SET_UNSOLICITED_RESPONSE_FILTER
  -1 [PHONE0]`, answered with an empty success reply: `logs/p1223k-1/logcat.txt`
  ~L12674, 6 times in `p1223o-6`), but the radio was off, so nothing shows the
  filter reaching the modem. `getCellInfoList` (the registered cell only, empty list with no
  service): Android called it on the phone with no SIM and got `[]`
  (`logs/p1223k-1/logcat.txt`, `GET_CELL_INFO_LIST [] [PHONE0]`, SIM state
  ABSENT). That is the no-service answer, so the registered-cell path has
  not run on a modem.
- stub OK, **but nothing is done**: `setNetworkSelectionModeAutomatic`,
  `setLocationUpdates`, `setCellInfoListRate` (accepted, no-op: no unsolicited
  `cellInfoList` is ever sent, Android polls `getCellInfoList`).
- N/S: `getAvailableNetworks`, `startNetworkScan`, `stopNetworkScan`,
  `setNetworkSelectionModeManual`, `getAvailableBandModes`, `setBandMode`,
  `getBarringInfo`, `setBarringPassword`, `getImsRegistrationState`,
  `setLinkCapacityReportingCriteria`, `setSuppServiceNotifications`,
  `get/setSystemSelectionChannels`, `get/setCdmaRoamingPreference`,
  `isNrDualConnectivityEnabled`, `setNrDualConnectivityState`,
  `isN1ModeEnabled`, `setN1ModeEnabled`, `supplyNetworkDepersonalization`,
  `setEmergencyMode`, `triggerEmergencyNetworkScan`,
  `cancelEmergencyNetworkScan`, `exitEmergencyMode`,
  `set/isNullCipherAndIntegrityEnabled`,
  `set/isCellularIdentifierTransparencyEnabled`,
  `set/isSecurityAlgorithmsUpdatedEnabled`, `setSatellitePlmn`,
  `setSatelliteEnabledForCarrier`, `isSatelliteEnabledForCarrier`,
  `setSatelliteNetworkInfo`, `enable/disablePrioritizedNetworkScan`,
  `getSupportedNetworkAlertCategories`.

### IRadioData (19)
- real: `setupDataCall` (behind the data safety gate), `deactivateDataCall`,
  `getDataCallList`, `setResponseFunctions`. `setUserDataEnabled` only sets
  the gate's switch (nothing is sent to the modem; see the HAL README).
- kept but not sent to the modem: `setDataProfile`, `setInitialAttachApn`,
  `setDataAllowed` (answer `NONE`; hand-written, not "stub OK" in the generator).
- N/S: `setUserDataRoamingEnabled`, `setDataThrottling`, `startKeepalive`,
  `stopKeepalive`, `allocatePduSessionId`, `releasePduSessionId`,
  `startHandover`, `cancelHandover`, `getSlicingConfig`, `notifyImsDataNetwork`.

### IRadioMessaging (23)
- real: `sendSms`, `sendSmsExpectMore`, `acknowledgeLastIncomingGsmSms`,
  `get/setSmscAddress`, `get/setGsmBroadcastConfig`,
  `setGsmBroadcastActivation`.
- stub OK: `reportSmsMemoryStatus` (the ack cause carries it).
- degraded on smsack-360 87c9096 / radio-1223, host-tested, not on the pin yet:
  `acknowledgeIncomingGsmSmsWithPdu` (WMS SEND_ACK 0x0037; the PDU is not
  sent, RP-User-Data dropped; N/S on the pin).
- N/S: `sendImsSms`, `sendCdmaSms[ExpectMore]`, `acknowledgeLastIncomingCdmaSms`,
  `writeSmsToSim`, `writeSmsToRuim`,
  `deleteSmsOnSim`, `deleteSmsOnRuim`, `get/setCdmaBroadcastConfig`,
  `setCdmaBroadcastActivation`.

### IRadioVoice (39)
- real (CS calls, host-tested against a mock modem only): `dial`,
  `emergencyDial` (behind the guard), `acceptCall`, `rejectCall`, `hangup`,
  `hangupWaitingOrBackground`, `hangupForegroundResumeBackground`,
  `getCurrentCalls` (Voice Get All Call Info; with no SIM or no call it
  answers `NONE` and an empty list, seen in the p1222d logcat; it is never
  N/S, errors are real radio errors), `sendDtmf`, `startDtmf`, `stopDtmf`,
  `sendBurstDtmf` (the on/off durations are ignored).
- real, in pin 06661aab (radio-1222 3809ab1), host-tested, still not on a
  modem (no run; no call was ever placed on a pinned image):
  `getLastCallFailCause` (cause and reason of the last ended call).
- real, in pin 06661aab (hold-360 210b513, ed7da73 + 210b513), host-tested,
  still not on a modem (no run): `switchWaitingOrHoldingAndActive` (Voice Manage Calls); an active
  emergency call is never held, it answers `INVALID_STATE`.
- real, in pin 06661aab (ss-read-360 b1d7648), host-tested, still not on a
  modem (no run; read only):
  `getClir`, `getClip`, `getCallWaiting`.
- stub OK: none.
- N/S on purpose or not yet done: `conference`, `separateConnection`,
  `explicitCallTransfer`, `setMute`, `getMute`,
  `setClir`, `setCallWaiting`,
  `getCallForwardStatus`, `setCallForward` (the SS SETs and forwarding),
  `sendUssd`, `cancelPendingUssd` (the USSD indication decoder exists on
  radio-1222, `crates/qmi/src/ussd.rs`; sending needs the owner's OK),
  `get/setTtyMode`, `get/setPreferredVoicePrivacy`, `isVoNrEnabled`,
  `setVoNrEnabled`, `handleStkCallSetupRequestFromSim`, `exitEmergencyCallbackMode`,
  `sendCdmaFeatureCode`.

## 2. What the framework calls, and when

Each list is the methods that matter for the HAL, in the order Android reaches
them. Source for each: the class named.

**Boot, no SIM** (radio service up, card absent)
- `RIL` connects: `rilConnected` indication; `DeviceStateMonitor` then sends
  `sendDeviceState` and `setIndicationFilter` (`DeviceStateMonitor` 342-742,
  again on every screen, charging and power-save change); `SignalStrengthController`
  `setSignalStrengthReportingCriteria`.
- `GsmCdmaPhone.handleRadioAvailable` (2735): `getBasebandVersion`, `getImei`,
  `getDeviceIdentity`, `getRadioCapability`, `areUiccApplicationsEnabled`,
  `setNullCipherAndIntegrityEnabled` (the DeviceConfig default is on).
- `UiccController` (`EVENT_RADIO_ON`, `ICC_STATUS_CHANGED`): `getIccCardStatus`;
  `RadioConfig`: `getSimSlotsStatus`, `getPhoneCapability`,
  `getHalDeviceCapabilities`, `getNumOfLiveModems`; `PhoneConfigurationManager`:
  `getModemStackStatus`, `enableModem`.
- Radio on: `ServiceStateTracker` `setRadioPower`, then each poll
  `getVoiceRegistrationState`, `getDataRegistrationState`, `getOperator`,
  `getNetworkSelectionMode`, `getCellInfoList`, `getSignalStrength`;
  `GsmCdmaPhone.handleRadioOn`: `getVoiceRadioTechnology`.
- `DataNetworkController` with no SIM: no `setupDataCall` (no subscription); an
  emergency PDN is not requested until a call.

**Boot, with a SIM** (all of the above, plus)
- `getIccCardStatus` -> `SIMRecords`: `iccIoForApp` reads (EF ICCID, IMSI via
  `getImsiForApp`, MSISDN, SPN, MBDN, CFIS, ...), PIN calls if locked.
- `Phone.sendSubscriptionSettings`: `setAllowedNetworkTypesBitmap`,
  `setNetworkSelectionModeAutomatic` (or manual restore), `getUsageSetting` /
  `setUsageSetting`, `isN1ModeEnabled` / `setN1ModeEnabled`,
  `isNrDualConnectivityEnabled` (5G carrier config), `setCarrierInfoForImsiEncryption`
  (carriers with IMSI keys), `setLinkCapacityReportingCriteria`,
  `setCellInfoListRate`.
- `CellBroadcastConfigTracker`: `setGsmBroadcastConfig`, `setGsmBroadcastActivation`.
  `SmsStorageMonitor`: `reportSmsMemoryStatus` (on radio on, on SMS-full changes).
  `getSmscAddress` when the SMSC is read.
- `CatService` (SIM toolkit): `reportStkServiceIsRunning`, then `sendEnvelope[WithStatus]`
  and `sendTerminalResponseToSim` for each proactive command.
- Data: `DataProfileManager`: `setDataProfile`, `setInitialAttachApn`;
  `DataSettingsManager`: `setUserDataEnabled`; `PhoneSwitcher`: `setDataAllowed`;
  `DataNetwork`: `setupDataCall` (`deactivateDataCall` when it goes away),
  `getDataCallList` after a radio restart, `notifyImsDataNetwork`
  (`DataNetwork` 1595, on each connected network).
- UICC auth: `requestIccSimAuthentication` (Wi-Fi EAP-SIM/AKA, IMS), only when
  something asks.

**Airplane-mode toggle**
- On: `ServiceStateTracker.powerOffRadioSafely` (4321) waits for data calls to go
  (`deactivateDataCall`), `setRadioPower(false)`; `requestShutdown` when the
  carrier config asks for modem power-off (2581). In a call: radio off ends it
  (`hangupForegroundResumeBackground`).
- The HAL's `radioStateChanged`/`simStatusChanged`/`networkStateChanged` follow.
- Off: `setRadioPower(true)` then the radio-on queries above, `getIccCardStatus`,
  and everything in "Boot, with a SIM" again (settings are re-sent).
- Emergency call from airplane mode: `setRadioPower(true, forEmergencyCall,
  isSelectedPhoneForEmergencyCall)` as soon as the call starts, then `dial` /
  `emergencyDial` without waiting for a cell (see #295).

**Voice call**
- Every emergency call: `EmergencyStateTracker` -> `setEmergencyMode(WWAN)`
  (`EmergencyStateTracker` 423, 436, 696), later `exitEmergencyMode`; with no
  usable subscription it may also call `triggerEmergencyNetworkScan`.
- Outgoing: `dial` / `emergencyDial`, then `getCurrentCalls` after every
  `callStateChanged` (`GsmCdmaCallTracker.pollCallsWhenSafe`, 678); `sendDtmf` /
  `startDtmf` / `stopDtmf`; `hangup`.
- Incoming: `getCurrentCalls`, `acceptCall`; rejection is
  `hangupWaitingOrBackground`.
- Every call end that Android sees as a drop: `getLastCallFailCause` (963); the
  mute state is re-sent with `setMute` (1068).
- Second call and in-call UI: `switchWaitingOrHoldingAndActive` (hold, swap,
  answer a waiting call), `conference` (merge), `separateConnection`,
  `explicitCallTransfer`.
- Dial codes and the Settings app: `getClir`/`setClir`, `getCallForwardStatus`/
  `setCallForward`, `getCallWaiting`/`setCallWaiting` (also
  `CallWaitingController`), `getClip`, `sendUssd`/`cancelPendingUssd`,
  `setBarringPassword`.
- TTY on/off (Telecom): `setTtyMode`/`getTtyMode`.

**SMS**
- Send: `sendSms` / `sendSmsExpectMore` (`GsmSMSDispatcher`); IMS SMS only if IMS
  registered (`getImsRegistrationState` is asked by `SmsDispatchersController` and
  `ServiceStateTracker`).
- Receive: `newSms` indication -> `acknowledgeLastIncomingGsmSms`; SIM data
  download (SIM-OTA, class 2 PID 0x7F) goes through `UsimDataDownloadHandler`:
  `sendEnvelopeWithStatus` and `acknowledgeIncomingGsmSmsWithPdu`.
- SIM storage: `writeSmsToSim` / `deleteSmsOnSim` from
  `IccSmsInterfaceManager` (copy to SIM, delete from SIM in a messaging app).
- `getSmscAddress` / `setSmscAddress` from the messaging app settings.

## 3. The crossed table (stubbed methods only)

Real methods are covered in section 1. "Consequence" is what the framework code
does with the error or the empty answer; it has not been seen in a mainline
logcat. Owners: **#360** radio HAL tests and robustness, **#281** DSDS,
**#295** emergency calls, **#240** voice audio and IMS decision, **#268**
voice audio routing, **#251** SIM hot-swap, **#266** is closed (q6voice audio),
so call features and 2G have **no open owner**: "none" below means that, and
each is a candidate for a new ticket.

| Method | Called when | Status | Consequence if stubbed | Owner |
|---|---|---|---|---|
| `IRadioNetwork.setEmergencyMode` | every emergency call, before dialling | N/S | `MSG_SET_EMERGENCY_MODE_DONE` gets an exception, `mLastEmergencyRegistrationResult` stays null; the call goes on unless the phone has no valid subscription and `needToSwitchPhone` holds (single phone: should not). No emergency registration result, no emergency scan, so no 112 without service | #295 |
| `IRadioNetwork.triggerEmergencyNetworkScan`, `cancel...`, `exitEmergencyMode` | emergency call with no service, call end | N/S | no limited-service scan; `exitEmergencyMode` error only logged. 112 without a SIM and out of coverage on the home network cannot find a cell | #295 |
| `IRadioVoice.getCurrentCalls` | after every `dial`, call-state indication and `acceptCall`; once at radio-on (`CallTracker` poll) | real | with no SIM or no call: `NONE` and `{}` (p1222d logcat 09:07:35, not N/S). The earlier worklist had no row, so `ril-error-grep.py` listed it as "absent"; that was a missing row, not an error. Errors only when the voice service is gone or the modem refuses with no tracked list | #266 (calls), none |
| `IRadioVoice.emergencyDial` (real, partial) | emergency call | real, behind the guard | guard on: `OPERATION_NOT_ALLOWED`; no wait for service after radio-on from airplane mode; no EF_ECC list; no real 112 ever placed | #295 |
| `IRadioVoice.getLastCallFailCause` | every call that ends | real on radio-1222 3809ab1, host-tested, not yet on a modem | (was N/S) before: cause is taken as normal clearing: busy, unreachable, network error and "SIM not allowed" all show as a normal end, no failure reason, no redial logic by cause | none (calls) |
| `IRadioVoice.switchWaitingOrHoldingAndActive` | hold, swap, answer a 2nd call keeping the first | real on hold-360 210b513, host-tested, not yet on a modem; an active emergency call is refused with `INVALID_STATE` | (was N/S) before: hold button and "hold and answer" fail; a waiting call can only be answered by ending the active one (`hangupForegroundResumeBackground` is real but a held call isn't resumed) | none |
| `IRadioVoice.conference`, `separateConnection`, `explicitCallTransfer` | merge, split, transfer in the call UI | N/S | feature missing, the action is refused | none |
| `IRadioVoice.setMute` / `getMute` | start of each call and when the mute state changes | N/S | result ignored; mute is the audio HAL's, so no logspam beyond one error | #268 |
| `IRadioVoice.getClir/getClip/getCallWaiting` | dial codes (`*#31#`, `*#21#`...), Settings -> Calls, `CallWaitingController` | real on ss-read-360 b1d7648, host-tested, not yet on a modem (read only) | reads answer from the modem | none |
| `IRadioVoice.setClir`, `setCallWaiting`, `get/setCallForward` | dial codes (`*31#`...), Settings -> Calls -> supplementary services | N/S (SS SETs and forwarding not done) | settings screens show an error and no state; with call waiting off at the network the 2nd-call path above never runs. | none |
| `IRadioVoice.sendUssd` / `cancelPendingUssd` | `*#06#`-style codes, balance codes | N/S; the indication decoder is real on radio-1222 3809ab1 (host-tested), sending needs the owner's OK (section 7) | USSD does not work ("connection problem or invalid MMI code"); the guard also refuses Voice messages not on its allow-list | none |
| `IRadioVoice.get/setTtyMode`, `get/setPreferredVoicePrivacy` | TTY change in accessibility | N/S | TTY unavailable; one logged error per change | none |
| `IRadioVoice.set/isVoNrEnabled` | 5G carrier config only | N/S | none on a 4G modem | none |
| `IRadioNetwork.get/setAllowedNetworkTypesBitmap` | at SIM load (`sendSubscriptionSettings`), when the user changes the preferred network type or the 2G toggle | real on radio-1222 3809ab1, host-tested, not yet on a modem | (was stub OK, not applied) before: the call "succeeds", the modem keeps its own mode: the "2G allowed" setting, LTE-only, and carrier network-type overrides do nothing and show a value the modem is not using | #360 (radio), 2G: none |
| `IRadioNetwork.setNetworkSelectionModeAutomatic` | SIM load, user chooses automatic | stub OK, no QMI | harmless while the modem is automatic; `getNetworkSelectionMode` reads the modem on netsel-360 e56892f (not on the pin yet), so a manual choice made elsewhere would now show | #360 |
| `IRadioNetwork.getNetworkSelectionMode` | boot (twice on p1223c-2, after radio-on), Settings -> Network | real: asks the modem (NAS 0x0034 TLV 0x16) on the pin fc1f283 (`radio-1223`); answered `{0}` (automatic) on p1223c-2 with no SIM | seen on p1223c-2, no error; an error would leave the mode unknown and Settings would show automatic | #360 |
| `IRadioNetwork.setNetworkSelectionModeManual`, `startNetworkScan`, `stopNetworkScan`, `getAvailableNetworks` | Settings -> Network -> operators | N/S; NAS scan 0x0021/0x0085 decode only on scan-decode-360 aea93d0, not wired, not on the pin yet | the operator list never loads, manual choice fails (the UI says so, no loop) | none |
| `IRadioNetwork.setIndicationFilter` | boot, every screen on/off, charging, power save (`DeviceStateMonitor`) | real on radio-1222 3809ab1 (was branch `indfilter-360`), host-tested, not yet on a modem: Register Indications with Signal Info per SIGNAL_STRENGTH, Network Reject per REGISTRATION_FAILURE, Serving System always on; kept across SSR; unchanged filter sends nothing. Called on the phone with no SIM and answered empty (p1223k-1, p1223o-6), not shown to reach the modem | the modem is never told to hold back signal-strength and registration indications while the screen is off: more wakeups and battery use in suspend, no failure. Matters for #232/#256 numbers | #360 |
| `IRadioNetwork.getCellInfoList`, `setCellInfoListRate` | SST polls, `TelephonyManager.getAllCellInfo`, location | real on radio-1222 3809ab1, host-tested, not yet on a modem (registered cell only); `setCellInfoListRate` accepted, no-op | before: no cell info for apps and the location stack; E911 geo needs cells; no crash | #360 |
| `IRadioNetwork.setLinkCapacityReportingCriteria` | at data setup (`GsmCdmaPhone` 3783) | N/S | bandwidth estimate stays the default from carrier config; one logged error | none |
| `IRadioNetwork.getBarringInfo` | `DeviceStateMonitor` (667) on registration changes | N/S | no barring info; `BarringInfo` stays empty; one error per call | none |
| `IRadioNetwork.getImsRegistrationState` | `ServiceStateTracker` / `SmsDispatchersController` on IMS state change | N/S | IMS stays unregistered, SMS goes over CS; fine while IMS is parked (#266, #240) | #240 |
| `IRadioNetwork.is/setN1ModeEnabled`, `is/setNrDualConnectivity...`, `get/setSystemSelectionChannels` | 5G carrier config, Settings, carrier apps | N/S | none on the LTE-only modem; errors logged | none |
| `IRadioNetwork.setNullCipherAndIntegrityEnabled` | radio available, every boot (`GsmCdmaPhone` 4415, default on) | N/S | one error per boot; the "2G null cipher" protection toggle (Settings -> Security) does nothing | none |
| `IRadioNetwork.setCellularIdentifierTransparencyEnabled` (RILJ: `SET_CELLULAR_IDENTIFIER_DISCLOSED_ENABLED`), `isCellularIdentifierTransparencyEnabled`, `setSecurityAlgorithmsUpdatedEnabled`, `isSecurityAlgorithmsUpdatedEnabled` | `GsmCdmaPhone` sets the cellular-identifier flag at radio available (p1222d logcat: `enable=false`, one error per boot), the others only if the user turns the notification on | N/S | one error per boot; the notification setting is accepted by Android but the modem never reports | none |
| `IRadioNetwork.setSatellite*`, `*PrioritizedNetworkScan`, `getSupportedNetworkAlertCategories` | satellite and carrier scan features | N/S | not used on this phone | none |
| `IRadioModem.getDeviceIdentity` | radio available, every boot (`GsmCdmaPhone` 2738) | real on radio-1222 3809ab1, host-tested, not yet on a modem | (was N/S) before: MEID and ESN null (GSM-only, fine); one error per boot | none |
| `IRadioModem.getModemActivityInfo` | BatteryStats, `TelephonyManager.requestModemActivityInfo` | N/S | no modem activity time in battery stats; an error on each poll | #232 |
| `IRadioModem.setRadioCapability`, `nv*` | DSDS switching, factory reset (`nvResetConfig`) | N/S | none single-SIM; `setRadioCapability` is needed for DSDS | #281 |
| `IRadioModem.enableModem`, `sendDeviceState`, `getHardwareConfig` | boot, device-state changes | stub OK | harmless | none |
| `IRadioSim.setCarrierInfoForImsiEncryption` | SIM load on carriers with IMSI-encryption keys, Wi-Fi calling | N/S | EAP-SIM over Wi-Fi with a protected identity unavailable; one error | none |
| `IRadioSim.requestIccSimAuthentication` | `IccRecords` on EAP-SIM/AKA, IMS AKA, carrier apps | N/S | no SIM-based Wi-Fi login or Wi-Fi calling; the SIM auth API returns null | #240 (IMS) |
| `IRadioSim.sendEnvelope[WithStatus]`, `sendTerminalResponseToSim`, `reportStkServiceIsRunning` | SIM toolkit proactive commands (carrier menu, SIM OTA, SIM-data download) | stub OK / N/S | `CatService` sends nothing back: no "SIM Toolkit" menu, carrier OTA and PIN-protected updates stall; a proactive command left unanswered may keep the SIM busy | none |
| `IRadioSim.iccIoForApp` writes (UPDATE BINARY/RECORD), STATUS, relative READ RECORD | MBDN voicemail number, ADN/FDN edit, SMS on SIM, MSISDN set | real for absolute reads and GET RESPONSE, the rest N/S | voicemail number and phonebook edits fail; reads (ICCID, IMSI, SPN, ...) are fine | none |
| `IRadioSim.setFacilityLockForApp` other than "SC", `getFacilityLockForApp` other | FDN, PIN2, "call barring" screens | real for "SC", other facilities N/S | only the SIM PIN lock is readable and switchable; FDN and barring screens fail | none |
| `IRadioSim.enableUiccApplications`, `setSimCardPower`, `setUiccSubscription`, `getAllowedCarriers` / `setAllowedCarriers` | SIM enable/disable in Settings, SIM power cycling, carrier lock | stub OK / N/S | "turn off SIM" in Settings does nothing for the modem (the preference flips only in Android); no carrier lock | #251 (SIM state), #281 (DSDS) |
| `IRadioSim.getSimPhonebook*` / `updateSimPhonebookRecords` | contacts app SIM contacts | N/S | SIM contacts unavailable | none |
| `IRadioSim.supplySimDepersonalization`, `get/setCdmaSubscription*` | network-locked SIM, CDMA | N/S | locked (SIM-lock) cards cannot be unlocked; CDMA n/a | none |
| `IRadioConfig.getSimSlotsStatus` / `getPhoneCapability` / `getNumOfLiveModems` (real) | boot | `SlotLayout` on dsds-config-281 6992b44, default 1 slot, not on the pin yet | none while the layout is 1 slot | #281 |
| `IRadioConfig.setSimSlotsMapping`, `getSimTypeInfo`, `setSimType`, `getSimultaneousCallingSupport` | eSIM/slot Settings, DSDS | N/S | one slot reported; the DSDS and eSIM UI stay off, `getSimultaneousCallingSupport` error logged once (`RadioConfigResponseAidl` 131) | #281 |
| `IRadioConfig.rebootModem` | `TelephonyManager.rebootModem`, modem-crash recovery via `Phone.rebootModem` | N/S | the user and Android's recovery cannot restart the modem; SSR handling stays in the HAL's detach/attach | #328, #360 |
| `IRadioConfig.setPreferredDataModem`, `setNumOfLiveModems` | DDS change, DSDS | stub OK | accepted, no effect, fine for one modem | #281 |
| `IRadioData.setUserDataRoamingEnabled` | data-roaming toggle, via `CellularDataService` | N/S | error logged; the HAL has no roaming guard yet (#360 title). Android blocks roaming data itself, so only the modem side is missing | #360 |
| `IRadioData.setDataProfile`, `setInitialAttachApn`, `setDataAllowed` | `DataProfileManager` at SIM load, APN edits, DDS change | kept, not sent | the modem attaches with its own default profile; carrier attach APN is never written, so a carrier that needs it for attach (IMS APN, home-routed PDN) fails to register for data | #360 |
| `IRadioData.setDataThrottling`, `startHandover`, `cancelHandover`, `allocate/releasePduSessionId`, `getSlicingConfig`, `notifyImsDataNetwork` | IWLAN handover, 5G slicing, IMS network start (`DataNetwork` 1595) | N/S | not needed with no IMS or IWLAN; `notifyImsDataNetwork` is a notice, error logged | #240 |
| `IRadioData.startKeepalive` / `stopKeepalive` | `KeepaliveTracker` for IPsec NAT-T over mobile data (VPN, Wi-Fi calling on cellular) | N/S | the app gets `ERROR_UNSUPPORTED`; long-lived VPN over LTE drops after NAT timeout | none |
| `IRadioMessaging.acknowledgeIncomingGsmSmsWithPdu` | SIM data download results (`UsimDataDownloadHandler`) | N/S on the pin; degraded ack on smsack-360 87c9096 (host-tested, reviewed, not on the pin yet) | the SIM-OTA SMS is never acked with the SIM's response; the carrier retries | none |
| `IRadioMessaging.writeSmsToSim`, `deleteSmsOnSim` | "copy to SIM", delete SIM messages, class-2 handling | N/S | SIM messages unmanageable; stored class-2 messages stay | #360 (SMS errors) |
| `IRadioMessaging.sendImsSms` and the CDMA methods | only with IMS or CDMA | N/S | n/a while IMS is parked | #240 |

### Real methods worth a robustness test (#360)

These are implemented but their error paths are the ones Android's retry logic
reacts to, so they belong in the #360 test list:

- `setupDataCall` refusals answer `NONE` + a cause; Android's retry follows the
  cause (see the HAL README).
- `sendSms` failures: `SMS_SEND_FAIL_RETRY` makes `GsmSMSDispatcher` resend; any
  other error ends the message.
- `getIccCardStatus` right after `radioStateChanged`: Android calls it for each
  of `EVENT_RADIO_ON`, `RADIO_AVAILABLE` and `ICC_STATUS_CHANGED`.
- `setRadioPower` returning `DEVICE_NOT_READY` (retried with backoff in the HAL).

### Boot-time stubs: error or empty answer (backlog 173, #360)

Read from the Android 17 tree (`frameworks/opt/telephony`, `frameworks/base`,
`packages/services/Telephony`). Rule: an answer is only given when it is true.

| Method | With `REQUEST_NOT_SUPPORTED` | With an empty/default answer | Choice |
|---|---|---|---|
| `getDeviceIdentity` | `GsmCdmaPhone` `EVENT_GET_DEVICE_IDENTITY_DONE` returns on an exception: ESN/MEID stay null, IMEI comes from `getImei`. One logged error per boot | strings are taken as is; MEID all zeros is turned into null (l.2799) | **Implemented** (qcom-open-daemons `boot-answers-360`): IMEI/SVN from the DMS Get IDs `getImei` already reads, ESN/MEID empty unless the modem sends them; error from DMS passes through |
| `setNullCipherAndIntegrityEnabled` | `EVENT_SET_NULL_CIPHER_AND_INTEGRITY_DONE` sets `mIsNullCipherAndIntegritySupported = false` (`doesResultIndicateModemSupport`: any exception means unsupported), so the toggle is shown as unavailable | `NONE` would make Settings show a "2G/null cipher blocked" protection that the modem does not enforce | **Stays NOT_SUPPORTED**: the only honest answer |
| `getBarringInfo` | pulled by `DeviceStateMonitor` (l.667) with a null message; `NetworkResponse.getBarringInfoResponse` notifies registrants only on `NONE`, so error = nothing happens | `NONE` with an empty list builds a `BarringInfo` from a default `CellIdentity` and notifies `mBarringInfoChangedRegistrants`: it tells the framework "nothing barred", which is unknown without QMI NAS barring data | **Stays NOT_SUPPORTED** until a real NAS source exists |
| `setLinkCapacityReportingCriteria` | called for 4-5 RATs from `DeviceStateMonitor` with a null message; `responseVoid` only logs the error, no retry | `NONE` says the thresholds are active, but the HAL never sends `currentLinkCapacityEstimate` indications; the framework uses `LinkBandwidthEstimator` and carrier config either way | **Stays NOT_SUPPORTED** (no behaviour gain, and accepting would claim reporting that is not there) |
| `getModemActivityInfo` | `ModemResponse.getModemActivityInfoResponse` turns any error into an all-zero `ModemActivityInfo` (current timestamp, one zero tech entry) and `NONE`, so `TelephonyManager.requestModemActivityInfo`, `MobileRadioPowerStatsCollector`, `BatteryExternalStatsWorker`, `StatsPullAtomService` and `LinkBandwidthEstimator` already see zeros | an all-zero answer is `isEmpty()`, so not `isValid()`: `PhoneInterfaceManager` (l.1455) logs "invalid response" and returns its last merged info, also zeros | **Stays NOT_SUPPORTED**: the framework's outcome is the same either way, so zero-filling adds no benefit and would claim "no modem activity" as a measurement. Real data needs QMI power/activity stats (power tickets) |

Only `getDeviceIdentity` changed; the other four need no code. Not tested on
a phone (desk and host tests only).

### The nine REQUEST_NOT_SUPPORTED answers on p1223c-2 (#360, #295)

p1223c-2 (no SIM, 7 minutes): 18 error lines for 9 requests, all
`REQUEST_NOT_SUPPORTED`, 26 requests answered without error. Read from the
Android 17 tree (`frameworks/opt/telephony`); none of the 9 has a caller that
retries, and none sits on the 112 path. `getDeviceIdentity` was **never sent**
in that log (0 lines), so its row above stays "real, not yet seen on a modem".
`QUERY_NETWORK_SELECTION_MODE` was sent twice and answered; it was missing
from this file and has a row in section 3 now. The HAL (`radio-1223` pin
fc1f283) has no handwritten method for any of the 9; they fall to the default
`REQUEST_NOT_SUPPORTED`.

| Request | What Android does on `REQUEST_NOT_SUPPORTED` | Verdict |
|---|---|---|
| `SET_USER_DATA_ROAMING_ENABLED` | `DataSettingsManager` calls `notifyDataServiceUserDataRoamingEnabled` at init, after SIM load and on every toggle, with no message; `CellularDataService.toResultCode` turns it into `RESULT_ERROR_UNSUPPORTED` and nothing reads it. Android enforces roaming itself (`DataNetworkController` `roamingDisabled`, `DataNetwork` `getDataRoamingEnabled`): it will not set up or keeps no roaming data network when the user toggle is off. No retry | **Implement before roaming work.** Not needed for the Android side, but the modem is never told, so its own roaming data policy stays whatever the profile says; a real-SIM test abroad or on a roaming network relies on Android alone. Pair it with the roaming guard in the #360 title |
| `SET_TTY_MODE` | `GsmCdmaPhone.updateTtyMode` runs on the Telecom TTY broadcasts (at boot on p1223c-2: the one error, `ttyMode = 0`) with a null message; result ignored, no retry, call setup not blocked (also not emergency calls) | **Harmless to leave unsupported** for 112 and normal calls. A TTY user's calls would not carry TTY coding, so a TTY-aware modem setting is a feature ticket, not a 112 blocker |
| `SET_LINK_CAPACITY_REPORTING_CRITERIA` | `DeviceStateMonitor` sends it per RAT (10 on p1223c-2) with a null message, `responseVoid` only logs; bandwidth falls back to `LinkBandwidthEstimator` and carrier config | **Harmless** (see the boot-stub table above) |
| `GET_BARRING_INFO` | registrants are notified only on `NONE`; an error leaves `BarringInfo` empty | **Harmless** until a NAS barring source exists (boot-stub table) |
| `GET_SIM_TYPE_INFO` | `UiccController.onGetSimTypeInfo` logs the exception (l.728) and goes on with the slot data from `getSimSlotsStatus`; no retry | **Harmless**; eSIM/slot-type UI stays off, tied to #281 |
| `IS_SATELLITE_ENABLED_FOR_CARRIER` | `SatelliteController` (l.2436): the error is not `SATELLITE_RESULT_SUCCESS`, so the satellite-attach flag stays unset, nothing else | **Harmless**; no satellite on this phone |
| `SET_CELLULAR_IDENTIFIER_DISCLOSED_ENABLED` | `GsmCdmaPhone` (l.4437) logs the error; the notification setting is kept by Android only | **Harmless**; no identifier-disclosure notices (privacy feature, not a call path) |
| `SET_NULL_CIPHER_AND_INTEGRITY_ENABLED` | `mIsNullCipherAndIntegritySupported = false`, toggle shown unavailable | **Harmless**; stays unsupported (boot-stub table) |
| `SET_SECURITY_ALGORITHMS_UPDATED_ENABLED` | `GsmCdmaPhone` (l.4453) logs the error; the "security algorithm" notification never appears | **Harmless** |

Count: 8 harmless to leave unsupported, 1 to implement before roaming work
(`SET_USER_DATA_ROAMING_ENABLED`), none to implement before 112. Desk reading
only; not tested on a phone.

## 4. Order of work

Status 2026-12-22 (backlog 236): `netsel-360`, `smsack-360`, `dsds-config-281`
are in `radio-1223` (p1223a); `scan-decode-360` is decode only. Item 4 below
(merging the branches) is done: on main (`8f45f29`) since the PRs 17-24
(2026-12-22, backlog 499); master's pin is `fc1f283` until PR 570 moves it.
The p1223a modem test (then the next gate) has been done since; the D1b run is
the open gate for #281.

**Next three methods (host-testable, by how often Android calls them).** Counts
are RILJ errors in one boot of the p1222e-p302 logcat
(`ril-error-grep.py`; only errors are logged, so real methods have no count):
1. `setLinkCapacityReportingCriteria` (10 per boot, N/S): keep the thresholds
   as `setSignalStrengthReportingCriteria` does. Section 3's boot-stub table
   decided N/S is honest because the HAL never sends link-capacity
   indications; the host test is for that decision either way.
2. `getBarringInfo` (2 per boot, pulled again on registration changes): answer
   `NONE` with an empty list, or N/S as now; needs a decision, host-testable.
3. `setUserDataRoamingEnabled` (1 per boot, and on each toggle): store the
   flag in the roaming guard already in `radio-1222`; host-testable with the
   guard's 9 tests.
Next after these: `setTtyMode` (1), `getSimTypeInfo` (1, from the
`SlotLayout`, #281).

Status 2026-12-22 (backlog 218): the methods in the status update at the top
are real on branches, host-tested, not yet on a modem; the first job for each
is a phone test once the branches are merged and built. Still open:

1. **Emergency path (#295):** `setEmergencyMode` and the emergency scan are
   N/S, `emergencyDial` is behind the guard, no EF_ECC list beyond the SIM's
   numbers. (The wait for service is in radio-1222 `ecall-295`, host-tested.)
2. **In-call features:** `conference`, `separateConnection`,
   `explicitCallTransfer` are N/S on purpose (not done). Hold/swap is on
   `hold-360` only; it is not merged with `radio-1222`.
3. **Supplementary services SETs and USSD sending:** `setClir`,
   `setCallWaiting`, `get/setCallForward` N/S; `sendUssd` / `cancelPendingUssd`
   N/S (decoder only; sending needs the owner's OK and a guard decision).
4. **Merging the three branches** (`radio-1222`, `hold-360`, `ss-read-360`) and
   one modem test of everything above.
5. **Stays N/S on purpose:** `setNullCipherAndIntegrityEnabled`,
   `getBarringInfo`, `setLinkCapacityReportingCriteria`, `getModemActivityInfo`
   (section 3, boot-time stubs). `getModemActivityInfo` fits the power tickets
   (#232, #256) when real data exists.

Then SIM toolkit and SIM writes (`sendEnvelope`, `iccIoForApp` writes), manual
operator selection and scans, `requestIccSimAuthentication`, keepalive, and the
DSDS and eSIM methods of `IRadioConfig` (#281).

## 5. How this was made, and what it does not cover

- The method list comes from `generated.rs` at the pin, parsed by whether each
  method calls `self.h_*`, answers `error::NONE`, or `REQUEST_NOT_SUPPORTED`.
  `handwritten.rs` and the `radio.rs` / `iccio.rs` code behind it were
  re-read method by method at the pin `d289f73` (backlog 177, 2026-12-22),
  and the "real", "fixed answer" and "partly real" notes in section 1 follow
  that code, not the HAL README. The pin is the one the p1222d image was
  built from (`mainline/userspace/pins.txt` on `p1222d-product`).
- Call sites are from a grep of `mCi.<method>(` outside `RIL.java`, then the
  start-up code of the classes named. Methods only reachable from Settings,
  carrier apps or carrier config are marked as such; which of those fire on a
  given SIM depends on carrier config.
- Not covered: `IRadioIms`, `ISap`, `IRadioConfig` HIDL paths, and what the
  vendor Qualcomm-extension services (`qtielephony`) would add on LineageOS.
- A logcat of one mainline boot with a SIM, grepped for `Error` lines from
  `RILJ` and `*Response`, would confirm or correct the "Called when" column in
  one pass.

## 6. Checking a logcat against this list (backlog 176, #360)

`mainline/android/ril-error-grep.py [--worklist FILE] LOGCAT...` (Python 3
stdlib; `--selftest` runs it on a handmade fixture in
`mainline/android/tests/fixtures/ril-error-grep/`). It reads the `RILJ`,
`Radio*Proxy` and `*Response` lines `[0003]< SET_TTY_MODE error 6`, counts per
request and error, and joins each request with its row here (status N/S, stub
or real, owner; the section 3 and boot-stub tables, then the section 1
lists). It also prints requests seen in the log but missing from this file,
rows whose "called when" says boot that never appear, and rows whose status
disagrees with the log (N/S answered without error, stub or real answered with
one). RILJ request names are matched to methods by lower-casing and dropping
`_`, plus a small alias table in the script (`GET_SIM_STATUS` is
`getIccCardStatus`); an unmatched name can be a missing alias, not a missing
row. Run it on a boot with a SIM, then fix the "Called when" column from the
result.

**Capture first, then grep (#360):** a log with 0 RILJ lines is not a clean
boot. On p1223b a late `logcat -d` (the 5-minute capture, `logcat5.txt`) had
lost most of the phone process's lines to logd pruning, which looked like a
missing PHONE0 though the HAL had gone online. The script now prints "LOG
INCOMPLETE" and exits 3 when radio-hal-open went online with 0 RILJ lines.
Capture with `adb shell logcat -G 16M` before the boot or test
(`test-boot.sh` sets it once adb is up), or stream
`adb logcat -b all -v threadtime > logcat5.txt` from `adb wait-for-device`, and
record the command in `run.out`. Exit codes: 0 ok, 2 usage, 3 log incomplete.

## 7. What enabling sendUssd would need (backlog 175, #360)

Today `sendUssd` and `cancelPendingUssd` answer `REQUEST_NOT_SUPPORTED` and
nothing can send a USSD message. The desk work so far is decode only:
`crates/qmi/src/ussd.rs` in qcom-open-daemons (branch `ussd-decode-360`)
parses the USSD indication (0x003E) and Release USSD (0x003D) into an AIDL
`UssdModeType` (user action 1/2 = NOTIFY/REQUEST, release = NW_RELEASE) and
text (GSM 7-bit packed with the escape table and the CR pad rule, ASCII,
8-bit, UCS2 including odd length). The enum values (user action, coding
scheme) are recalled, not in libqmi's JSON: unverified against a modem.

Turning the send path on would need:

1. **Guard entries for exactly three Voice messages**: Orig USSD (0x003A),
   Answer USSD (0x003B), Cancel USSD (0x003C), each with a test that
   everything else (Dial, Manage Calls, Set SUPS Service) stays refused. The
   guard's rule for dial strings (digits only, no `*`/`#`) must not be
   loosened for Dial Call: USSD goes through its own messages only.
2. **Request builders** for those three, and the indication registration for
   0x003E/0x003D, in the same module as the decoder.
3. **The HAL glue**: `sendUssd` -> Orig USSD, answer to a REQUEST-mode
   indication -> Answer USSD, `cancelPendingUssd` -> Cancel USSD, and
   `onUssd` for the indications (the AIDL `UssdModeType` mapping above).
4. **The owner's OK, not just a green build.** A USSD string is not only a
   balance query: codes can set or clear call forwarding, change the
   voicemail or the SIM's services, or buy a top-up or bundle that costs
   money. So the first on-phone test needs the owner's go-ahead for the exact
   code, and the data-plan SIM rule applies (the other SIM must be out: a code
   can start a data or billing action there). Safe first codes are read-only
   and chosen by the owner (e.g. a balance query), never `*#`/`**` codes
   from this document or from a test script. Never dial or send USSD from an
   unattended or desk job.
5. **Emergency-call guard stays first**: a USSD message must never carry an
   emergency number, so Orig USSD's string is refused if it matches the
   emergency list, like Dial.

## 8. DSDS plan (backlog 178, #281, #360)

Desk research, 2026-12-22; nothing run on a phone. Sources: AOSP
`hardware/interfaces/radio/aidl` and `frameworks/opt/telephony` in
`~/android/doha-24.0-mainline`, the HAL at qcom-open-daemons `origin/radio-1222`,
the Lineage device tree in `~/android/doha-24.0`, probe results D0/D1a in
`MODEM.md`. QMI verb ids marked (L) are in libqmi, (3p) only in third-party
code (see `research/d1b-qmi-ids-281.md`), (?) unknown.

### 8.1 How Android 17 decides single vs dual

- `TelephonyManager.getActiveModemCount()` reads `persist.radio.multisim.config`
  (`ss`/empty = 1, `dsds` = 2, `tsts` = 3). `getSupportedModemCount()` reads
  `telephony.active_modems.max_count`, else the active count.
  `ro.telephony.sim_slots.count` overrides the number of physical slots in
  `UiccController`.
- `PhoneConfigurationManager` asks `IRadioConfig.getPhoneCapability`
  (`logicalModemIds`, `maxActiveData`, `maxActiveVoice`) to learn what the
  modem can do and switches with `setNumOfLiveModems`; on success it rewrites
  `persist.radio.multisim.config` (reboot or live switch).
- Telephony creates one `Phone` per active modem, and each Phone opens its own
  per-slot HAL instances (`IRadioModem/slot1`, `slot2`, and so on, for sim,
  network, data, messaging, voice). `IRadioConfig/default` is a single instance.
- **Variant detection on doha** (LineageOS device tree, vendor `vhw.xml`):
  the bootloader passes `androidboot.dualsim=true|false` (and `androidboot.radio`,
  SKU in `ro.vendor.product.hardware.sku.variant`). `init.amogus.rc` and
  `init.mmi.rc` turn `ro.boot.dualsim=true` into
  `persist.radio.multisim.config=dsds` (and the `persist.vendor.` copy,
  `ro.vendor.hw.dualsim=true`), and `false` into an empty value. So LineageOS
  picks the variant purely from the bootloader flag, not from the model name.
  Note D0: our test unit is an XT2019-1 and has `ro.boot.dualsim=true`, so
  XT2019-1/-2 does not map to single/dual: always read the flag.
- **Runtime detection for our HAL and the mainline product:** `ro.boot.dualsim`
  (already used by `doha-rmtfs-prep.sh` to pick the `dsds_` modem image). A
  second check that needs no property: UIM Get Slot Status 0x47 reports two
  slot entries on the dsds modem (D1a), and NAS 0x5C Get Dual Standby
  Preference answers success. Single-SIM units have not been probed (we have no
  such unit): do not assume they answer the same.

### 8.2 Current state of the HAL (`origin/radio-1222`)

- One slot, hard-wired: `radio-hal-open.xml` serves `IRadioConfig/default` and
  `IRadioModem|Sim|Network|Data|Messaging|Voice/slot1` only. `radio.rs` is "one
  SIM slot" and every UIM call uses `config().slot` (indexes `cards[slot]`).
- `handwritten.rs`: `getPhoneCapability` is `logicalModemIds=[0]`,
  `maxActiveData=1`, `maxActiveVoice=1`; `getNumOfLiveModems` = 1;
  `getSimSlotsStatus` returns one slot; `getModemStackStatus` returns true
  unconditionally.
- The mainline product sets neither `persist.radio.multisim.config` nor
  `ro.telephony.sim_slots.count` yet (D0), so Android stays single-SIM even on
  a dual-SIM unit. That is correct for the minimal step below.

### 8.3 Method table

| Method | Needed for DSDS? | QMI verbs | Status |
|---|---|---|---|
| `IRadioConfig.getPhoneCapability` | yes: `logicalModemIds` decides the Phone count | none (static) | `[0]`, max 1/1. DSDS: `[0,1]`, `maxActiveData=1`, `maxActiveVoice=1` (DSDS = one voice at a time) |
| `IRadioConfig.getNumOfLiveModems` | yes | none (HAL state) | fixed 1 |
| `IRadioConfig.setNumOfLiveModems` | only for switching ss <-> dsds in Settings; not for boot | NAS Set Dual Standby Pref (id (?), unchecked; Get is 0x5C) | stub, accepted, no effect |
| `IRadioConfig.getSimSlotsStatus` | yes: UiccController builds one `UiccSlot` per entry, ports per slot | UIM Get Slot Status 0x47 (L), UIM Get Card Status 0x2F (L) | one slot; D1a: modem returns two entries, decoding unverified |
| `IRadioConfig.setSimSlotsMapping` | no for fixed slot i -> modem i (one physical slot per modem); needed only for eSIM/swap | UIM Switch Slot 0x46 (L) | N/S; return success for the identity mapping, error otherwise |
| `IRadioConfig.getSimultaneousCallingSupport` | optional (error is tolerated, logged once, `RadioConfigResponseAidl` 131) | none | N/S; DSDS answer is an empty list |
| `IRadioConfig.setPreferredDataModem` | yes once two modems exist (default data sub) | WDS/DSD: which subscription owns the data call; NAS Bind (3p) per client | accepted, no effect; fine while the single data client stays on sub 0 |
| `IRadioModem.enableModem` | yes: Telephony turns a Phone's modem off/on when its SIM is disabled or on DSDS switch | NAS: Set System Selection/operating mode per subscription (after bind), DMS Set Operating Mode 0x2E (L) is modem-wide: not usable for one sub | present for the single modem as radio power; per-sub off needs bind |
| `IRadioModem.getModemStackStatus` | yes | none (HAL state per slot) | returns true; make it per-slot |
| `IRadioModem.setRadioCapability` / `getRadioCapability` | no (DSDS on one modem has no capability switching) | none | stub, report one fixed capability per slot |
| `IRadioSim` per slot (`getIccCardStatus`, `iccIo*`, PIN, channels, `setSimCardPower`) | yes, per Phone | UIM with the slot's session: card session type `primary` for slot 1, `secondary_gw_prov` for slot 2 (L enum), slot fields in 0x2F | code is parametrised on `slot`, but written for index 0 and only run on it; no second instance |
| `IRadioNetwork` per slot (registration, operator, signal, `setRadioPower`) | yes | NAS requests on a client bound to the subscription: Bind 0x45 (3p), Get Serving System 0x24 (L), Get System Info 0x4D (L) | slot1 only; D1b would show if bind scopes per client |
| `IRadioMessaging` per slot (SMS) | yes | WMS Bind 0x4C and readback 0x58 (3p), then the existing send/receive | slot1 only |
| `IRadioVoice` per slot (dial, hangup) | yes | Voice client bound to a subscription ("bind subscription", (?) id, not in libqmi); the emergency-call guard refuses unlisted Voice messages, so adding it needs the guard updated | slot1 only; D1b leaves it out on purpose |
| `IRadioData` per slot (setup data call, DDS) | yes for the data sub; the other Phone needs it answered, not used | WDS bind subscription (id (?)) + DSD/QMAP per sub | slot1 only; rmnet/netmgrd has one data path |

### 8.4 QMI model: second modem = same service, second binding

D0 and D1a: DMS, NAS, WMS, Voice, UIM, WDS, DSD, IMS and CAT are single
records, instance 0. So there are no second service instances to connect to. A
second Phone is a second set of QMI clients (sockets) on the same services,
each told with a "bind subscription" request which subscription its later
requests mean (per client, dies with the socket). NAS 0x5C and WMS 0x58 answer
success, which says the firmware has dual-standby and binding. UIM is the
exception: it is not bound, the slot/session is a field in each request.
DMS is modem-wide (one IMEI is returned by 0x25 in D1a: the second IMEI must be
read with a bound client or from another message, (?)).

The layouts for NAS 0x45 and WMS 0x4C are from third-party code only. D1b is
the test of this model (and of whether the bind is scoped per client rather
than modem-wide). Until it has run, everything in 8.3 marked "bind" is a
hypothesis.

### 8.5 Minimal viable subset, in order

1. **Step 0 (no HAL change): XT2019-2 identical to XT2019-1.** Keep
   `persist.radio.multisim.config` unset in the mainline product, even when
   `ro.boot.dualsim=true`, and keep one slot/one Phone. Result: a dual-SIM unit
   behaves as single-SIM on slot 1; SIM 2 unused. This is what the test unit
   (dual-SIM flag, one SIM) already does. It must never be broken by the
   LineageOS-style init rule above: **do not import `init.mmi.rc`'s dualsim
   rule into the mainline product** until step 2 works, or Android will create a
   second Phone and wait for `IRadioModem/slot2`, which does not exist.
2. **Step 1: second slot visible, still one active modem.**
   `getSimSlotsStatus` returns two slots (UIM 0x47 decoded with a SIM in slot 2;
   needs the owner to put a SIM in); the Phone count stays 1. This shows SIM 2
   in Settings as present, no function. Optional.
3. **Step 2: dual standby.** HAL serves `slot2` instances backed by a second
   set of QMI clients bound to subscription 1 (NAS, WMS, Voice, WDS, UIM
   session 2); `getPhoneCapability` becomes `[0,1]`, DSDS = 1 voice, 1 data;
   `getNumOfLiveModems` 2; `setPreferredDataModem` honoured; set the dsds
   property from `ro.boot.dualsim` in the product. SMS and registration first,
   then voice, last data (the DDS switch). Full design, gates and owner
   decisions: **8.7** (D2). There, Voice and data on slot 2 wait for owner
   decisions (Voice Bind is not allowed), so D2 itself is registration and
   SMS on slot 2.
4. Later: `setNumOfLiveModems` (ss <-> dsds toggle), `setSimSlotsMapping`,
   eSIM (`getSimTypeInfo`, `setSimType`; doha has no eSIM, keep off).

The split into steps 0..2 means the single-SIM behaviour is never traded for
DSDS: a failure in step 2 is a property away from step 0.

### 8.6 Risks and unknowns

- **Bind layouts unverified (D1b: code merged on main, guard allows NAS 0x45; waits on the owner's go-ahead for the run and on the probe binary).** If the modem rejects
  the sourced layout (TLV 0x01, one byte), there is no documented fallback, and
  step 2 stops until a layout is found (e.g. from the stock radio's QMI traffic).
- **Binding may be modem-wide rather than per client.** Then two Phones
  cannot hold different bindings at once, and the design must serialise or use
  one client with a bind before every request. D1b's "A again" check tests it.
- **Single-SIM XT2019-1 variants are unprobed.** On those the dual-standby
  messages may return not-supported. The HAL must treat `ro.boot.dualsim` as
  the gate and fall back to one slot if UIM 0x47 or NAS 0x5C fail. We cannot
  test it; note it in the release docs.
- **Voice bind and the emergency guard**: 112 must work from either slot or with
  no SIM. A second voice client needs the guard (and tests) first.
- **Modem image differs**: the dsds modem uses `dsds_<radio>` FSG images
  (`doha-rmtfs-prep.sh`); a dual-SIM unit booted with the wrong image would not
  report two slots. Already handled by `ro.boot.dualsim`.
- **Data: one rmnet path.** `netmgrd` and the HAL's data code assume one
  subscription; DDS switching (data on SIM 2) needs the WDS/DSD bind and a
  netmgrd change. Mobile data is only tested with the data-plan SIM (project rule).
- **Dual-standby limits**: in DSDS only one SIM can be in a call, and the other
  loses data/registration on some networks during it (modem behaviour, not
  testable here).
- **Slot decoding** of UIM 0x47/0x2F (which byte is "card present") needs a SIM
  in slot 2; one probe run with a SIM in each slot is the cheapest next
  evidence after D1b.

### 8.7 D2 design: the second HAL instance (backlog 498, #281)

Desk design, 2026-12-22; no code, nothing run on a phone. Read against
qcom-open-daemons `main` at `8f45f29` (`daemons/radio-hal`, `crates/qmi/src/bind.rs`,
`crates/qmi/src/guard.rs`). **D1b has not run** (MODEM.md, "D1b go-ahead
checklist"), so every claim below about binds is an assumption, marked **(A)**,
with the D1b line that confirms or denies it. Step 0 (8.5) stays the default
throughout: nothing here changes a single-SIM unit or a dual-SIM unit without
the opt-in.

**Status 2026-12-22 (backlog 519).** On qcom-open-daemons `main`: PR 25 (the
D2 host tests that run today) and PR 26 (`SlotLayout::from_props` and
`resolve` as library code in `layout.rs`, host-tested). `hal::main` still
reads `SlotLayout::from_env()`, on purpose: the device init files set
`persist.radio.multisim.config=dsds` on dual-SIM units, so wiring the
property gate into `hal::main` now would turn slot 2 on. That wiring waits
for D2 step 2, when slot 2's IRadio exists. Per-test status is in 8.7.7.

#### 8.7.1 Assumptions and the D1b line that decides each

| # | Assumption | Confirmed by (D1b step 4 output) | If denied |
|---|---|---|---|
| A1 | NAS Bind 0x45, TLV 0x01 u8, is accepted | `NAS bind 0x0045 U8Tlv01 sub 1: success` | D2 stops at step 1 (8.5); a layout must be found first (new go-ahead) |
| A2 | The bind is per client (socket), not modem-wide | `A after B bound` equals A's first answers, no `D1B  FAIL: A's answers changed` | modem-wide design (8.7.8), or park D2 |
| A3 | WMS Bind 0x4C is accepted and per client | both WMS binds `success`, `readback: A Some(0) ... B Some(1)` | slot 2 has no SMS; registration only |
| A4 | The bind ends with the socket | A2 abort check: a second run prints the same lines | reboot after any HAL crash; reconnect must rebind (it does anyway, `connect_bound`) |
| A5 | An **unbound** client means subscription 0 (primary) | not tested by D1b (it binds A to 0 explicitly). Indirect: today's unbound HAL serves slot 1 | slot 1 also binds 0 in the Two layout (planned anyway, 8.7.3) |
| A6 | MT SMS and NAS indications of subscription 1 arrive on clients bound to 1 only | not tested by D1b (no indications registered, no SIM) | needs the optional D1b run with a SIM in slot 2 and an SMS to it |
| A7 | UIM needs no bind: slot 2 is a field (card index 1, session types `SECONDARY_GW_PROVISIONING`, `CARD_SLOT_2`, `NONPROVISIONING_SLOT_2`) | D1a (two slot entries in 0x47); not tested with a SIM in slot 2 | none expected; decoding needs a SIM in slot 2 |
| A8 | Single-SIM units (`ro.boot.dualsim=false`) behave as today | nothing: we have no such unit | the gate (8.7.2) keeps them on the One layout without sending a bind |

#### 8.7.2 Property gate

Today `SlotLayout::from_env()` (`layout.rs`) reads `RADIO_HAL_SLOTS` (default
1) in `hal::main`. D2 step 1 adds properties (`from_props`, on main since
PR 26 as library code, not yet called by `hal::main`), read once at start-up
with the existing `property()` helper in `hal/mod.rs`:

- `SlotLayout::from_props(multisim: Option<&str>, dualsim: Option<&str>) ->
  SlotLayout`: **Two only if**
  `persist.radio.multisim.config == "dsds"` **and** `ro.boot.dualsim == "true"`.
  Every other combination is One. `RADIO_HAL_SLOTS` stays as a host-test and
  bring-up override only (documented as such, never set by the image).
- Why the framework property and not a private one: the HAL must serve `slot2`
  exactly when Telephony creates a second Phone (8.1), or Telephony waits for a
  service that never comes. Reading the same property keeps the two in step.
- Mismatch case `dsds` set but `ro.boot.dualsim=false` (should not happen:
  only a manual setprop does it): the HAL still **registers** the slot 2
  services, so Telephony does not hang, but they answer `RADIO_NOT_AVAILABLE`
  and report an absent card, and no slot 2 QMI client is made. Logged once.
- The product does **not** set `persist.radio.multisim.config` (step 0). D2 is
  switched on by hand on the test unit (`setprop persist.radio.multisim.config
  dsds`, reboot) and back off by clearing it (`setprop
  persist.radio.multisim.config ""`, reboot; or `doha_return.sh`, which wipes
  `/data`). Only after gate G4 (8.7.7) does the product get the init rule
  `on property:ro.boot.dualsim=true` -> `setprop persist.radio.multisim.config
  dsds` (the LineageOS `init.mmi.rc` rule; 8.5 warns not to import it before
  this point). Also then: `ro.telephony.sim_slots.count=2` only on dual-SIM
  (from the same rule), `telephony.active_modems.max_count` left unset.
- VINTF: `radio-hal-open.xml` gains `IRadioModem|Sim|Network|Data|Messaging|Voice/slot2`
  for every unit. Declared but unregistered instances are only looked up by
  Telephony for Phones it created (`waitForDeclaredService` per phone id),
  so a single-SIM unit never asks for them **(A, desk: check in
  `frameworks/opt/telephony` `RIL.java` before G1; the fallback is a
  per-SKU manifest fragment)**. VTS would flag declared-but-missing instances;
  we don't run VTS.

#### 8.7.3 Process model: one process, two slot instances

Chosen: **one `radio-hal-open` process with two slot instances**, not two
processes. Reasons: `IRadioConfig/default` is one instance and must answer for
both slots (capability, slot status); the modem-wide DMS operating mode (radio
power) must be decided from both slots' wishes (8.7.5); the emergency
fallback (8.7.6) needs slot 1's Voice client; one rc service, one guard, one
set of logs. Two processes would buy fault isolation, but would need IPC for
the shared parts, and if A2 fails (modem-wide bind) they would race on the
same binding with no lock between them.

Structure (names are the existing ones; new ones in italics in prose):

- `hal::main` builds **one `Radio` and one `Shared` per slot** (`Vec<Arc<Slot>>`,
  length `layout.slots()`), each with its own `"modem"` thread running
  `Shared::run` (rename the thread `modem-1`/`modem-2`). A modem restart
  detaches and reattaches each slot on its own.
- `ril_core::Config.slot` (`crates/ril-core/src/state.rs:117`, already
  there) is 0 or 1 per `Radio`. The UIM code already indexes `cards[slot]`
  through `config().slot`; the hard-coded `PRIMARY_GW_PROVISIONING`
  (`ril-core/src/pin.rs:236`, `ril-core/src/sim.rs:679-686`,
  `radio.rs:1419` Change Provisioning Session 0x38) becomes a function of
  `slot` (`SECONDARY_GW_PROVISIONING` / `SECONDARY_1X_PROVISIONING` for
  slot 1). `session_type::card()` and `nonprovisioning()` are already
  slot-aware.
- `service::connect()` becomes `connect(slot: u8, layout)`:
  - layout One: exactly today's code (no bind sent; single-SIM units send the
    same QMI traffic as before).
  - layout Two: every NAS and WMS client is made with `bind::connect_bound`
    (`crates/qmi/src/bind.rs:317`) for subscription `slot`, slot 1 included
    (so A5 doesn't matter): `nas`, `nas_cell`, `wms`, `wms_tx`. DMS and UIM
    stay unbound. Voice: slot 1 as today (unbound, see A5); slot 2 **none**
    (`voice: None`, `voice_ss: None`), and `wait_for_voice` is not started
    for slot 2. A bind failure on slot 2 leaves slot 2 detached
    (`RADIO_NOT_AVAILABLE`), logs the `BindError`, retries at the next modem
    restart only, and never touches slot 1.
  - `connect_bound` returns a `Client`; `nas::Nas` / `wms::Wms` need a
    `from_client` constructor (small `crates/qmi` change).
- `Indications` (`hal/mod.rs`) is split: per slot it keeps the six
  per-interface callbacks (each Phone calls `setResponseFunctions` on its own
  instances); the `IRadioConfigIndication` and the slot list move to a shared
  `ConfigState` that holds the latest `SlotStatus` of each slot, so
  `simSlotsStatusChanged` carries both slots.
- `layout.rs`: `slots_status` takes both slots' status instead of inventing an
  empty slot 2 (`SlotView` for slot 2 from UIM 0x2F `cards[1]`, D1a showed two
  card entries). `phone_capability` and `num_live_modems` are unchanged
  (`[0,1]`, 1 voice, 1 data).
- Registration: the `register` calls in `hal::main` loop over slots with
  `format!("{d}/slot{}", i + 1)`; `IRadioConfig/default` once, holding all
  slots.
- `Radio::set_data_platform`: slot 1 gets `SysData` as today; slot 2 gets a
  *`NoData`* platform that refuses every call without sending anything (8.7.5).

#### 8.7.4 Services to bind

| Service | Slot 1 (Two layout) | Slot 2 | New QMI message? |
|---|---|---|---|
| NAS (`nas`, `nas_cell`) | `connect_bound(NAS, 0)` | `connect_bound(NAS, 1)` | Bind 0x45: **already allowed** (owner, #295 c15159) |
| WMS (`wms`, `wms_tx`) | `connect_bound(WMS, 0)` | `connect_bound(WMS, 1)` | Bind 0x4C: approved for the D1b probe only. WMS is not behind the guard, but using it in the HAL is a **new owner decision** (O1) |
| UIM | unbound, `cards[0]`, primary sessions | unbound, `cards[1]`, secondary sessions | no new message; 0x38 Change Provisioning Session with the secondary session is a new *value* of a message already sent: listed as O2 |
| DMS | unbound, shared answers | unbound; IMEI see 8.7.5 | none for D2; a second IMEI may need a DMS bind (id unknown): O4 |
| Voice | unbound, as today | **none** | Voice Bind (0x44 in the Gobi enum, unverified): **not allowed** (owner 2026-12-22); O3 |
| WDS / DSD | today's data path | **none** | WDS bind subscription (id unknown) and DSD: O5 |

#### 8.7.5 What each AIDL interface does on slot 2

- **IRadioConfig/default** (shared): `getPhoneCapability` `[0,1]`/1/1;
  `getNumOfLiveModems` 2; `getSimSlotsStatus` both slots from UIM;
  `setPreferredDataModem(0)` success, `(1)` **error `REQUEST_NOT_SUPPORTED`**
  until O5 (Telephony's `PhoneSwitcher` then keeps DDS on slot 1; **(A)** it
  doesn't retry in a loop: check in logcat at G3); `setNumOfLiveModems`,
  `setSimSlotsMapping` as in 8.3.
- **IRadioModem/slot2**: `getModemStackStatus` true while slot 2 is attached;
  `getBasebandVersion` shared (DMS); `getImei`/`getDeviceIdentity`: DMS 0x25 on
  an unbound client returns one IMEI (D1a). Slot 2 answers with an empty IMEI
  and logs it until O4 is decided (never slot 1's IMEI twice: Telephony and
  carriers key on it). `setRadioPower`: today it sets the DMS operating mode,
  which is **modem-wide**. In the Two layout both slots record a wish and
  a shared *`PowerVote`* sets ONLINE if any slot wants on and LOW_POWER only
  when both want off (airplane mode sends off to both). Per-subscription
  power (NAS on a bound client) is not designed here. `enableModem(false)` on
  slot 2: HAL state only (slot 2 reports radio off), no message.
- **IRadioSim/slot2**: all methods as slot 1 with `config().slot = 1`
  (card status, `iccIo*`, IMSI, PIN/PUK, channels with `NONPROVISIONING_SLOT_2`).
  `setSimCardPower` stays as today (8.3).
- **IRadioNetwork/slot2**: registration, operator, signal, cell info from the
  slot 2 NAS clients (bound to 1). `setAllowedNetworkTypesBitmap` /
  `setUsageSetting` send NAS 0x33 on the bound client, within the existing
  guard rules (TLVs 0x11/0x21, change duration 0). **(A)** 0x33 on a bound
  client applies only to that subscription; check at G3 that slot 1's mode
  does not change.
- **IRadioMessaging/slot2**: send, ack, SMSC over the slot 2 WMS clients
  (needs O1 and A3/A6). Without O1: every method answers
  `REQUEST_NOT_SUPPORTED`, nothing sent.
- **IRadioVoice/slot2**: no Voice client. `dial`, `acceptCall`, `hangup` and
  the other call methods answer `REQUEST_NOT_SUPPORTED` and send nothing;
  `getCurrentCalls` answers an empty list; `getCallWaiting`/`CLIP`/`CLIR`
  `REQUEST_NOT_SUPPORTED`. `emergencyDial`: 8.7.6.
- **IRadioData/slot2**: `NoData`: `setupDataCall` answers an error
  (`REQUEST_NOT_SUPPORTED`), `getDataCallList` empty, `setDataAllowed` /
  `setUserDataEnabled` / `setInitialAttachApn` / `setDataProfile` accepted
  with no effect. No WDS, WDA, DPM or rmnet traffic from slot 2.

**Mobile data and the data-plan SIM rule.** Data stays on the slot 1 path only (the
existing WDS/rmnet code, the `persist.vendor.radio.open.data` switch). With
two SIMs in, Settings lets the user pick the data SIM and Android 14+ may
auto-switch data to the other SIM ("auto data switch") or use the non-DDS
SIM during a call. While slot 2 has `NoData` none of that can bring data up
on slot 2, but the slot 1 rule stays: data tests only when the data-plan SIM is
in slot 1. Put the other SIM in slot 2 (never slot 1) for dual-SIM tests,
check `ip addr` on `rmnet_data*` after each boot as now, and keep
`device_provisioning_mobile_data 0` after wipes. Once O5 exists, data on
slot 2 is allowed only with the data-plan SIM in slot 2.

#### 8.7.6 Emergency-call guard consequences

The guard (`guard.rs`) is unchanged by D2: `ALLOWED` (Voice) and
`NAS_ALLOWED` stay as on `main`; slot 2 has no Voice client, so it cannot send
any Voice message at all. Consequence: an emergency call that Telephony places
on the slot 2 Phone (it prefers a Phone in service or with a SIM, so this
happens when only slot 2 holds a SIM) cannot go out on slot 2. Two options,
neither needs a new QMI message:

- **E1 (first): refuse** `emergencyDial` on slot 2 with an error, and rely on
  Telephony's emergency redial on the other Phone (`TelephonyConnectionService`
  retries on the next phone for some failure causes). **(A)**: which error code
  makes it redial must be read in `frameworks/opt/telephony` and confirmed at
  G5.
- **E2 (if E1 doesn't redial): forward** slot 2's `emergencyDial` to slot 1's
  `Shared::emergency_dial` (unbound Voice client, subscription 0; an emergency
  call needs no SIM). Cost: call state indications arrive on slot 1's
  Indications while Telephony tracks the call on slot 2's Phone; slot 2's
  `getCurrentCalls` must then mirror slot 1's emergency call. More code, more
  to test.

G5 tests this with the guard **on** (test builds): the guard refuses the
send and logs it, so the test shows which slot received `emergencyDial` and
whether a redial reached slot 1, without calling 112. A release build has the
guard off; no release ships DSDS before G5 passes. The real fix (slot 2
places its own calls) is O3, a Voice bind, which needs the guard's
allow-list and tests extended first.

#### 8.7.7 Steps and test gates

Host tests first (in `daemons/radio-hal` and `crates/qmi`, all on the mock
transport). Status on `main` (`8f45f29` plus PRs 25 and 26, 2026-12-22):
test 1 exists as `layout::parse_truth_table` (the parsing, One is `Default`)
plus the `from_props` truth table (PR 26); test 2 exists as a source lock
(a test over the source, not a transport capture, because `connect_bound`
is not wired in yet); test 13's refusal of 0x0044 on Voice exists (PR 25);
tests 3-12 need code that is not written yet (`connect_bound` wiring, the
slot 2 services: 8.7.3, D2 step 2), so they do not run today. The `dsds`
with `ro.boot.dualsim=false` case of 8.7.2 is part of test 1 and is covered
by the `from_props` table; its slot 2 `RADIO_NOT_AVAILABLE` behaviour needs
the slot 2 services (D2 step 2).

1. `layout::from_props` truth table: Two only for (`dsds`, `true`); unset,
   `ss`, empty, `true`/`false` mixes give One; One is `Default`.
2. `connect(0, One)` sends exactly today's datagrams: no 0x45 or 0x4C on
   any client (regression lock for single-SIM units).
3. `connect(1, Two)`: NAS and WMS clients each send their bind with sub 1
   first and nothing before it; no Voice client is made; DMS/UIM get no bind.
4. `connect(0, Two)` binds sub 0.
5. Reconnect after detach rebinds (bind seen again on the new sockets).
6. Slot 2 bind failure (`INVALID_QMI_CMD`, `MALFORMED`): slot 2 detached,
   slot 1 attached and unaffected.
7. Slot 2 `Radio` with `config.slot = 1`: card status from `cards[1]`; file,
   PIN and channel requests carry `SECONDARY_GW_PROVISIONING` / `CARD_SLOT_2`
   / `NONPROVISIONING_SLOT_2`; 0x38 with the secondary session.
8. Slot 2 Voice: `dial`, `hangup`, supplementary queries answer
   `REQUEST_NOT_SUPPORTED` and the transport sees zero datagrams;
   `emergencyDial` per E1 (error, nothing sent).
9. Slot 2 `NoData`: `setupDataCall` errors, no WDS/WDA/DPM client is opened.
10. `PowerVote`: off on one slot keeps ONLINE; off on both gives LOW_POWER;
    the One layout behaves as today.
11. `getSimSlotsStatus` / `simSlotsStatusChanged` with two card entries;
    an indication from slot 2's UIM reaches slot 2's Indications only.
12. `setPreferredDataModem(1)` errors, `(0)` succeeds.
13. Guard: `ALLOWED` and `NAS_ALLOWED` unchanged (existing tests; add one that
    0x0044 is refused on Voice).

Phone gates, test unit only, each needs the owner's go-ahead and a step back
to the previous gate if it fails:

| Gate | What | Pass |
|---|---|---|
| G0 | D1b run (MODEM.md checklist) | A1-A3 confirmed. A2 denied: 8.7.8. A1 denied: stop at 8.5 step 1 |
| G1 | D2 image, **no** dsds property (step 0) | same logs as before (`slot layout: 1 slot(s)`), no bind in the log, slot 1 SMS, call (non-emergency), registration and data (data-plan SIM) as on the previous image |
| G2 | `persist.radio.multisim.config=dsds`, reboot, one SIM in slot 1 | two Phones, slot 2 services registered, slot 2 binds logged `success`, slot 2 card absent; slot 1 SMS/registration/data as G1; airplane mode on/off works |
| G3 | SIM in slot 2 (the other SIM in slot 2, the data-plan SIM in slot 1; data on slot 1 only) | slot 2 registers, shows operator and signal; slot 1 mode unchanged after slot 2's 0x33; `PhoneSwitcher` keeps DDS on slot 1 without a retry loop; no `rmnet_data*` address while data is off |
| G4 | SMS on slot 2 (needs O1) | MO and MT SMS on slot 2, slot 1 unaffected (A6) |
| G5 | Emergency routing with the guard on | logcat shows which slot got `emergencyDial`; with only slot 2 holding a SIM, the call reaches slot 1's guard (E1, else implement E2 and repeat) |
| G6 | Back to step 0 | clear the property, reboot: one Phone, behaviour as G1 |

After G4 and G5 the product may get the dsds init rule (8.7.2). Calls on
slot 2 (O3) and data on slot 2 (O5) are later steps with their own gates.

#### 8.7.8 If D1b shows the bind is modem-wide (A2 denied)

Then one subscription is bound for the whole NAS (or WMS) service at a time,
and two client sets would overwrite each other's binding. Design for that
case: still one process, but **one** NAS and one WMS client set shared by both
slots behind one lock, with a bind to the asking slot before each request
when the current binding differs (a *`BindMux`* in `crates/qmi`), every
request serialised. Indications are the problem: unsolicited registration,
signal and MT SMS would arrive only for the currently bound subscription, so
slot 2 would see none while slot 1 is bound. Slot 2 could only be polled, and
MT SMS on slot 2 would be lost. That is below what a user expects of dual
SIM, so the recommendation in that case is to **stop at 8.5 step 1** (slot 2
visible, one Phone) and park D2 until a per-client mechanism is known
(e.g. from the stock radio's QMI traffic). Two processes would not help:
they would share the same modem-wide binding.

#### 8.7.9 Owner decisions this design needs

- **O1** WMS Bind 0x4C (and readback 0x58) in the radio service, for slot 2
  SMS. Approved for the probe only so far. Not behind the guard, but a new
  message in the shipping HAL.
- **O2** UIM Change Provisioning Session 0x38 with the secondary session
  (slot 2's SIM application). The message is already sent for slot 1; this is
  a new value. Probably harmless (it is what the modem's own RIL does), listed
  because it changes modem state for the second card.
- **O3** Voice Bind (0x44 per the Gobi enum, id and layout unverified) for
  calls on slot 2. **Not allowed** (owner 2026-12-22). D2 ships without it:
  slot 2 cannot place or receive calls. Needs the guard updated and tested
  first if ever allowed.
- **O4** Second IMEI: which DMS message (a DMS bind, id unknown, or another
  read). Until decided, slot 2 reports no IMEI.
- **O5** Data on slot 2: WDS bind subscription and DSD (ids unknown),
  `netmgrd`/rmnet for a second subscription. Parked; under the data-plan SIM rule
  only with that SIM in slot 2.
- (PDC send stays parked; D2 needs no PDC message.)

#### 8.7.10 Risks

- Everything bind-related rests on D1b (A1-A4) and on A6, which D1b doesn't
  test. A6 failing (MT SMS of sub 1 arrives on an unbound or sub-0 client)
  would show at G4 as slot 2 SMS arriving on slot 1.
- Telephony behaviour with a slot that refuses calls (E1) and data
  (`setPreferredDataModem(1)`) is read from code, not seen; G3 and G5 are the
  checks.
- Single-SIM units are not testable (A8): the One layout keeps their QMI
  traffic identical (host test 2), and the dsds init rule only fires on
  `ro.boot.dualsim=true`.
- A persistent `persist.radio.multisim.config=dsds` left on `/data` while
  the image lacks slot 2 support (e.g. after flashing an older mainline image)
  makes Telephony wait for `slot2`: clear it before downgrading (G6), or wipe.
- `PowerVote` changes when the modem goes to low power: a mistake there
  could leave the modem off for slot 1. Host test 10 plus the airplane check
  at G2.

## 9. sendSms error mapping (backlog 207, #360)

Code: `crates/ril-core/src/sms.rs` `send_result` in qcom-open-daemons
(branch `sms-errors-360`). WMS Raw Send answers QMI error 54
(`WMS_CAUSE_CODE`) with TLV 0x12 (RP cause u16, TP cause u8) and TLV 0x13
(failure type u8, 0 temporary, 1 permanent); layout checked against
libqmi `qmi-service-wms.json`. `SendSmsResult.errorCode` is the RP cause,
else the TP cause, else -1.

What Android does (`SMSDispatcher.handleSendComplete`): only
`SMS_SEND_FAIL_RETRY` (RadioError 10) retries, at most 3 times, 2 s apart.
Every other error fails the message at once with a `RESULT_RIL_*` code (or
`RESULT_ERROR_GENERIC_FAILURE` for the codes in the compat list, e.g.
`NO_SMS_TO_ACK`, `SIM_FULL`, `NO_NETWORK_FOUND`). If the phone is not in
service the dispatcher fails before it looks at the RadioError. The
IMS-to-CS switch is decided by the IMS dispatcher, not by RIL errors.

| QMI result / TLVs | RadioError (before) | RadioError (now) | Android then |
|---|---|---|---|
| success | NONE | NONE | sent |
| 54, type 0 (temporary) | SMS_SEND_FAIL_RETRY | same | retry x3, then fail |
| 54, no type TLV, RP 17/22/38/41/42/47 or TP 0xC0/0xC2 | GENERIC_FAILURE | SMS_SEND_FAIL_RETRY | retry x3 |
| 54, type 1 (permanent) with a cause | GENERIC_FAILURE | NETWORK_REJECT | fail, `RESULT_RIL_NETWORK_REJECT` |
| 54, no type TLV, other cause | GENERIC_FAILURE | NETWORK_REJECT | fail |
| 54, no cause at all | GENERIC_FAILURE | GENERIC_FAILURE | fail |
| 13 NO_NETWORK_FOUND, 53 NETWORK_NOT_READY, 93 NO_RADIO, 52 DEVICE_NOT_READY | SMS_SEND_FAIL_RETRY | same | retry x3 |
| 48 INVALID_ARGUMENT, 58 ENCODING, 17 MISSING_ARGUMENT, bad PDU hex | INVALID_SMS_FORMAT | same | fail |
| 16 NOT_PROVISIONED | NOT_PROVISIONED | same | fail |
| 96 CARD_CALL_CONTROL_FAILED | FDN_CHECK_FAILURE | same | fail, `RESULT_ERROR_FDN_CHECK_FAILURE` |
| 2 NO_MEMORY | GENERIC_FAILURE | NO_MEMORY | fail |
| any other (3 INTERNAL, 82 ACCESS_DENIED, 60, ...) | GENERIC_FAILURE | same | fail |
| request timeout | GENERIC_FAILURE | same (message may have left: no retry) | fail |
| service gone / IO | RADIO_NOT_AVAILABLE | same | fail |
| no SIM / bad SMSC / no modem (before sending) | SIM / INVALID_SMSC_ADDRESS / RADIO_NOT_AVAILABLE | same | fail |

Findings: nothing mapped to a retry wrongly (a permanent reject was never
SMS_SEND_FAIL_RETRY, and the retry is bounded, not forever). Two gaps: a
temporary cause without TLV 0x13 was dropped, and permanent rejects were
a generic error. `SIM_FULL` and `NO_SMS_TO_ACK` do not come from Raw Send
(SIM storage and MT ack paths). Host tests cover every row. Not tested on
air (no SMS sent).
