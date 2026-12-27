# Owner session with the data-plan SIM: one checked list (#240, #87 lines 4-7)

Desk preflight, 2026-12-24, no phone touched. Image: `p1235-install`
(`~/doha/mainline/android/p1235-install-enforcing-adbkey/`, product
`p1235-scratch` e372629e, qcom-open-daemons pin `19df01a`). Background:
`VOLTE-PLAN.md` section 10, `ANDROID-USERSPACE.md` section 26, CLAUDE.md
data rules. All host commands run from `~/doha_android` on master, serial
`<test-unit>` only (the scripts refuse anything else).

In this public copy the SIMs and networks are neutral, as in `VOLTE-PLAN.md`: the
data-plan SIM is on operator A (codes 20499 and 20497, operator name `DataSIM`),
the other SIM on operator B (20498).

**Owner time: about 40 min hands-on** (session about 75 min with waits).

## What the image has (checked by unpacking it)

- `/vendor/bin/hw/radio-hal-open` with the IMS data server: strings for
  `persist.vendor.radio.open.ims`, `.ims_plmn`, `.ims_profile`, `.ims_apn`,
  and the log lines `IMS data service ... published`, `IMS data Start
  Connection`, `IMS PDN on ... up`. There are no init hooks: the binary
  reads the properties itself (service rc is plain). Default APN list
  `ims`; default PLMN list: none (**must be set**, else every PDN is
  refused).
- sepolicy: `persist.vendor.radio.open.` is `vendor_radio_open_prop`;
  `hal_radio_open` may read it; only `vendor_init` is allowed to set it, so
  `setprop` from `adb root` relies on the userdebug `su` domain (see Gaps).
- `/vendor/bin/qrtr-lookup` is in the image. **`qmi-probe` is not**: the
  host pushes it (`~/doha/mainline/qod-19df01a/qmi-probe`, built at the pin,
  sha256 `bef4471d7ae8c106b92076fbfee5eaeb77acbe47bfbdb5e6bee472a5b6f4586b`,
  has `ims-status`).
- `persist.vendor.radio.open.data=1` is the default (kill switch);
  Android's switch is off after a wipe (`ro.com.android.mobiledata=false`).
- The data-plan SIM: SIM numeric `20499`; its operator's other code is `20497`.
  The other SIM's is `20498`.

## Steps

| # | Who | Time | Action / exact command | Pass |
|---|---|---|---|---|
| 0 | desk | 2 | `adb devices` shows only `<test-unit>`. After the install wipe, before the SIM goes in: `adb shell 'settings put global device_provisioning_mobile_data 0; svc data disable'` | no error |
| 1 | owner | 5 | Image is installed (`install-slotb.sh`), phone booted. The data-plan SIM in the tray, finish the setup wizard, Wi-Fi on. Do not turn mobile data on. | home screen |
| 2 | host | 1 | `adb shell getprop gsm.sim.operator.alpha` must print `DataSIM`; `adb shell getprop gsm.sim.operator.numeric` `20499`. **Anything else (another SIM, empty): stop, `adb shell setprop persist.vendor.radio.open.data 0`.** Then `adb root; adb shell getprop persist.vendor.radio.open.data` (`1`). | DataSIM / 20499 |
| 3 | host | 3 | VoLTE B1 reads: `mainline/android/volte-probe.sh run p1235-volte-b1` (checks the SIM itself, never touches data) then `cat ~/doha/mainline/logs/p1235-volte-b1/summary.txt` | rc 0; 33 and 18 listed, no 770; `IMSA registration: not-registered`; `IMS enabled: voice yes`. If voice is not enabled: stop, attach the log to #240 (modem config question) |
| 4 | host | 3 | IMS on: `adb root; adb shell 'setprop persist.vendor.radio.open.ims_plmn 20499,20497; setprop persist.vendor.radio.open.ims 1'`; read back with `getprop`. Wait 10 s. `adb shell qrtr-lookup \| grep -E '^ +770 '`; `adb logcat -d -s radio-hal-open \| grep -E 'IMS (PDN\|data)'` | 770 listed; `IMS data service 770 published`; a `Start Connection: APN "ims"` line. No line within 1 min: toggle airplane mode once (`adb shell cmd connectivity airplane-mode enable`, 5 s, `disable`) |
| 5 | host | 3 | Registration: every 10 s up to 2 min: `adb push ~/doha/mainline/qod-19df01a/qmi-probe /data/local/tmp/ && adb shell chmod 755 /data/local/tmp/qmi-probe && adb shell /data/local/tmp/qmi-probe -t 8000 ims-status` | `IMSA registration: registered`, voice `available`. `IMS PDN on "ims" ... up` in the log. If `Start Network refused`: `setprop persist.vendor.radio.open.ims_profile 0`, retry |
| 6 | owner+host | 10 | **Calls (line 4).** Quiet room, call partner's phone in hand (owner's other phone). (a) Outgoing from the doha to the other phone; talk 20 s. (b) Incoming from the other phone, answer on the doha; talk 20 s. While each call is up, host: `adb shell dumpsys telephony.registry \| grep -o 'getRilVoiceRadioTechnology=[^ ]*' \| head -1`. After: `adb logcat -d -s radio-hal-open \| grep 'call status:' \| tail -8`. | Both sides hear each other on the earpiece, both directions, both calls (owner's ears). **VoLTE: technology stays `14` (LTE).** A UMTS/HSPA value = CS fallback = line 4 not met (2G/3G alone fail). No sound: `call-audio.sh` fallback is in `AUDIO.md`, report and stop |
| 7 | owner+host | 5 | **Proximity (line 7)**, in call (a) or a third short call. Before the call, host: `mainline/android/prox-screenoff-test.sh a` (no owner, writes nothing durable). In the call, host: `mainline/android/prox-screenoff-test.sh b 90`. Owner: phone flat in front of the face for 10 s, **then hold to the ear for 20 s, then away for 20 s**, repeat once. | `VERDICT PASS` / `PASS: lock held, screen went off with the sensor near and on again with it far` (rc 0). rc 1 FAIL, rc 3 INCONCLUSIVE = not a pass |
| 8 | owner+host | 5 | **SMS (line 5).** Send an SMS from the doha (Messaging app) to the other phone; send one back to the doha; one more to a non-existing short number is optional. Host: `adb logcat -d -s radio-hal-open \| grep -E 'newSms:\|MT SMS' \| tail`; | Sent mark on the doha, text arrives on the other phone (eyes); the reply shows in the doha's app and the log has `newSms:`. No script gives PASS/FAIL (see Gaps) |
| 9 | host | 1 | IMS off, before data: `adb shell setprop persist.vendor.radio.open.ims 0`; log: `IMS data service withdrawn`; 770 gone | as stated |
| 10 | owner+host | 8 | **Data (line 6).** Re-check step 2 (the data-plan SIM). Wi-Fi first: owner loads a page over Wi-Fi (browser, any site) = pass. Then mobile: `adb shell 'svc wifi disable; svc data enable'`; wait 15 s; `adb shell ip addr \| grep -A3 rmnet_data`; `adb shell ping -c 3 -w 10 9.9.9.9` (rc 0); owner loads a page in the browser. | Wi-Fi page loads; with Wi-Fi off, `rmnet_data*` has an address, ping rc 0, page loads. Check `dumpsys connectivity \| grep -E 'ni\{MOBILE.*CONNECTED'` lists the link |
| 11 | host | 2 | **Cleanup, always, also after a failure:** `adb shell 'svc data disable; svc wifi enable; setprop persist.vendor.radio.open.ims 0'`; `adb shell dumpsys connectivity \| grep -cE 'ni\{MOBILE.*CONNECTED'` is `0`; `adb shell ip addr \| grep -A3 rmnet_data` has no address; `adb shell getprop persist.vendor.radio.open.ims` is `0`; `adb shell rm -f /data/local/tmp/qmi-probe`. Attach the logs (`volte-probe` dir, the `ims-status`, `call status:` and `newSms:` lines) to #240 and tick #87 lines 4-7. | all four checks as stated. Leave `ims_plmn` set (it only narrows); `ims` `0` so a later session with the other SIM never publishes 770 |

Rules that hold throughout: never data with the other SIM; if the SIM is ever not
the data-plan one, stop and run step 11. Don't `svc data enable` before step 10.
No emergency number for any test call.

## Gaps and proposed fixes

1. **`volte-probe.sh` default qmi-probe had no `ims-status`** (the
   `~/qcom-open-daemons` build is from Dec 21; the script would refuse).
   Fixed here: built at the pin to `~/doha/mainline/qod-19df01a/qmi-probe`
   and made it the script's default (selftest 27/27).
2. **No script gives PASS/FAIL for calls, SMS or data**; only proximity does.
   Steps 6, 8, 10 use the owner's ears/eyes plus log greps. Proposed: a small
   `sim-session-check.sh` (call RAT sampler, `newSms:` counter, data check via
   `doha_data_counts`) as a follow-up ticket; not needed for tomorrow.
3. **`setprop persist.vendor.radio.open.*` from `adb root` is unverified**:
   only `vendor_init` may set the type; `su` on userdebug should. Read the
   value back after step 4. If it didn't stick, `adb shell setenforce 0` is
   the fallback (userdebug; set back to 1 after) and a sepolicy line
   (`set_prop(su, vendor_radio_open_prop)`) goes into the next image.
4. **Image default: `ims=1`; `ims_plmn=20499,20497` on p1236, `20499,20497,20498` from p1237 (owner, 2026-12-25: IMS on the other SIM allowed, internet data on it still never)**
   come from `device.mk`, so step 4 only reads them back and VoLTE comes up
   by itself after each boot. The `setprop ... ims 0` in steps 9 and 11 stores
   a `0` in `/data/property` that overrides the default until a wipe or
   `setprop ... ims 1`: skip it on p1236+ unless the session ends with the
   other SIM in (on p1236 the PLMN gate refuses its PDN; from p1237 it gets an IMS PDN, which is allowed). Older note, p1235 and earlier:
   **`ims_plmn` default was empty (every PDN refused).** The plan's `20499`
   is the SIM's code; the gate compares the *registered* network, and operator A
   also uses `20497`. The runbook sets `20499,20497` (both operator A, neither is
   operator B's `20498`, so the guard for the other SIM still holds). Confirm that the
   operator numeric printed by `gsm.operator.numeric` in step 2 is one of them.
5. **The operator may gate VoLTE on supported phones/settings**: its 4G-calling page
   names conditions but no model list. The modem selects the `CARRIER_X` profile
   by itself, but the network can still refuse IMS registration for an
   unknown IMEI/device. If step 5 never registers with a clean log, that is the
   likely cause; no desk fix. Line 4 then stays open (CS fallback only).
6. **Radio log doesn't show the call mode**; step 6 depends on the RAT check.
   Proposed: log the call mode (LTE = 4) in `call status:`.
7. **Incoming call answered, and receiving SMS, were never tested** (the
   12-16 session only rang). Steps 6b and 8 are the first runs.
8. **Android's VoLTE UI flag**: stock Android shows "VoLTE" only if the
   carrier config enables it; a missing icon is not a fail, the RAT value is.

## Sources

- The operator's own pages on 4G calling and its networks, and a public list of
  network codes (links left out in this copy).
