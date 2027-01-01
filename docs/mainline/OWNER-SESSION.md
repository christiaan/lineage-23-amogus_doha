# Owner-assisted session checklist (#87, backlog 155)

One sitting at the desk, in an order that needs **one flash and one boot** of the
mainline image. Written 2026-12-22 from the docs and the scripts on the branches
named below; **nothing here was run**. Claude drives the phone, the owner does
the physical steps and answers "done" in the session.

Image: `~/doha/mainline/android/p1222d-t5400-enforcing-adbkey` (test unit
`<test-unit>` only; never the Himax phone `<himax-unit>`, never its `/data`, no
test of any kind on it without the owner's OK). Fixed rules for the whole
session (CLAUDE.md): mobile data stays **off** (check `getprop
gsm.sim.operator.alpha`; only the data-plan SIM may ever have data, and none is
needed here), no loud sounds (media volume 0 or the lowest step), vibration at
most 1 s, GNSS only outdoors (not part of this session). No SIM is needed for
any task below.

Scripts live on branches that are not all merged. Before the session Claude
runs the host commands from a checkout where each script exists
(`git show origin/<branch>:<path>`, or a plain `git checkout` of that branch
in `~/doha_android`, nothing built there):

| script | branch | needs |
|---|---|---|
| `mainline/android/test-boot.sh`, `video-long-238.sh`, `wifi-ap/run-p2p.sh`, `lib/doha-test.sh` | `p1222d-product` (lib: `test-lib-87`) | |
| `mainline/android/sd-check.sh` | `test-lib-87` | `lib/doha-test.sh`, `sleep-check.sh` beside it |
| `mainline/android/camera-video-check.sh` | `camera-modeb-347` and `test-lib-87` | |
| `mainline/android/btsnoop-sco-check.py`, `bt-profile-check.sh` | `bt-sco-233` | |
| `docs/mainline/PMI632-CHARGER.md` (p302 steps 3-4) | `qg-warm-302` | |

## Before the owner arrives (Claude, ~15 min, no owner)

1. `mainline/android/test-boot.sh run ~/doha/mainline/android/p1222d-t5400-enforcing-adbkey s155`
   waits for the p1222d run to end first; this is the only flash.
2. `adb shell getprop gsm.sim.operator.alpha` and `svc data disable`, confirm
   no `rmnet_data*` address (`adb shell ip addr`).
3. `adb shell settings put system volume_music_speaker 0` and
   `cmd media_session volume --set 0`.
4. Ask the owner to have ready, in this order of need: a microSD card
   (contents irrelevant, a card that may be written to; **not formatted by us**),
   a Bluetooth headset with HFP (microphone), an NFC tag, a second phone
   (not the Himax one), the usual USB cable.

**The card goes in before step 1's boot** (card in before power-on covers the
"detect at boot" step; no extra reboot). If it was not, insert it after the boot
and the boot-detect line is reported as not covered.

## Task order

Total about 80 min of owner time. Each task: owner does / Claude runs / seconds /
pass / result goes.

### 1. microSD (#367), p1222d image, ~7 min

- Owner: card in the slot (tray) **before** the boot, phone off; after the
  checks, on request, eject and re-insert it once (hot-plug, 10 s).
- Claude: `mainline/android/sd-check.sh run s155-sd` (no `--suspend` here).
  Later, if the owner has time: `sd-check.sh run s155-sd2 --suspend` with
  `SD_SUSPEND_MIN=10`.
- Seconds: about 120 s (writes and reads back a 256 MB pattern, removes it);
  the suspend variant 10 min more.
- Pass: no FAIL lines; PASS for controller, card present, speed line
  (SDR104/DDR50), mounted public volume, integrity sha256. SKIP (no card) is
  not a pass. Hot-plug: dmesg `mmc1: card ... removed` then a new `new ...
  card`, volume mounted again, no vold error.
- Result: `~/doha/mainline/logs/s155-sd/`; verdicts into `docs/mainline/SDCARD.md`
  (Test section) and a comment on #367.
- Never formats; if the card is unformatted the script SKIPs the integrity
  check and says so. Don't format it without asking.

### 2. Haptics feel (#234), p1222d image, ~4 min

**Don't run this on the test unit** (2026-12-28): its motor is broken or
disconnected, so nothing can be felt. The kernel driver was felt on the
Himax phone instead. Still open: the clicks through Android, on a phone
with a working motor (`HAPTICS.md`).

- Owner: holds the phone and says what is felt: nothing / weak / clear, and
  whether each pulse stops by itself.
- Claude: `mainline/android/h234-diag.sh <serial> ff 700` (adb root;
  probes, register dumps, finds the `aw8695-haptics` input node, plays one
  effect with `h234-ff`; the play is capped at 1000 ms and bounded by
  `timeout`). Run it up to three times, 1 s apart.
- Seconds: about 30 s of play in total; each pulse at most 1 s.
- Pass: dmesg shows the aw8695 probe and a playback with no error; the owner
  felt it (this is the open item: "has not yet been felt by a person").
  The Android vibrator HAL does not exist yet, so `cmd vibrator_manager` does
  not count and is not part of this test.
- Result: comment on #234 and the Haptics section of
  `docs/mainline/SM6125-STATUS.md` ("felt: yes/no, strength").

### 3. Rear camera video with a moving scene (#347 / #238), p1222d image, ~10 min

- Owner: aims the rear camera at something that moves (a person walking, a
  fan, a view from the window) and keeps it there until told; 4 min in
  daylight or a lit room. Does not touch the screen.
- Claude: `test-boot.sh restart ~/doha/mainline/android/p1222d-t5400-enforcing-adbkey`
  is **not** needed (the camera provider already runs after the boot); then
  1. `mainline/android/camera-video-check.sh s155-cam 20` (HAL log line,
     dumpsys ranges, Aperture records 20 s at the 60 fps option),
  2. `mainline/android/video-long-238.sh s155-long 185` (185 s recording, decode
     of a clip in split-screen at the same time, media volume 0; waits 15 s
     first, Ctrl-C aborts).
- Seconds: 20 + 185, plus about 90 s of setup.
- Pass: both scripts end with no FAIL; the file's frame timing and size verdicts
  PASS; no `camera provider` restart in logcat; the clip is not truncated.
  Controls are found by label in `uiautomator dump`: a "not found" line plus a
  screencap in the log folder means the Aperture UI changed, not a failure of
  the camera; report it and stop (no blind taps).
- Result: `~/doha/mainline/logs/s155-cam/video/` and `s155-long/video-long/`;
  numbers into `docs/mainline/CAMERA.md` ("C4", "Long recording with playback
  (#238)") and comments on #347 and #238.

### 4. Bluetooth headset, SCO without a SIM (#233), p1222d image **if it carries the #233 product changes**, ~15 min

A call is not needed for the link. #233 says the stack opens SCO itself when
audio is routed to the headset in communication mode; there are no modem calls
on mainline yet, so the trigger has to be an app: `AudioManager.setCommunicationDevice`
on the BT SCO device plus an `AudioTrack` with `USAGE_VOICE_COMMUNICATION`
(AUDIO.md "BT SCO (#233)", step 1; a VoIP app would do too). **No such test app
is in the repo**; if Claude cannot make one in 10 minutes, this task is
skipped and the gap is written to #233 (do not spend the sitting on it).
`bt-sco-233` edits were "not built" when written: first check the image has them,
else skip the task (LineageOS cannot answer the question, it uses the modem's
own path):
`adb shell dumpsys media.audio_policy | grep -c 'BT SCO'` must be above 0 and
`adb shell getprop bluetooth.sco.managed_by_audio` must be `true`
(`bt-profile-check.sh` prints both).

- Owner: puts the headset in pairing mode, confirms the pairing on the phone if
  asked, then wears it at low volume. Says what they hear: only a quiet test
  tone (see below), nothing loud, and speaks once to see if the phone's mic
  signal arrives (Claude checks level on the phone's side, the owner does not
  need to hear it).
- Claude:
  1. `adb shell setprop persist.bluetooth.btsnooplogmode full`, toggle
     Bluetooth off and on (`cmd bluetooth_manager disable` / `enable`);
  2. `adb shell sh /data/local/tmp/bt-profile-check.sh` (pushed first;
     profiles up, no crash);
  3. pair and connect HFP (Settings, or `cmd bluetooth_manager`), start the SCO
     trigger app with a tone at 440 Hz and **volume at the lowest step**, 20 s,
     then stop;
  4. `adb pull /data/misc/bluetooth/logs/btsnoop_hci.log` (or `.log.last`) and
     `python3 -I mainline/android/btsnoop-sco-check.py --expect-hci-path btsnoop_hci.log`.
- Seconds: about 60 s of link, 5 min of pairing and tooling.
- Pass: `btsnoop-sco-check.py` exit 0: Setup Synchronous Connection 0x043D (or
  0x0428; 0x043E/0x0429 for an incoming call) with data path 0 (HCI), Synchronous Connection Complete status 0,
  type 3 packets in at least the transmit direction (both is better); the
  owner hears the tone in the headset. Open risk from the doc: the WCN3950
  may refuse the HCI data path; a FAIL with status != 0 is a real finding,
  not an error of the session.
- Result: `~/doha/mainline/logs/s155-bt/` (snoop log: keep it off GitHub; it
  has MAC addresses), codec from `AT+BCS` into `docs/mainline/AUDIO.md`
  "BT SCO (#233)", comment on #233. Turn the snoop log mode back off.

### 5. NFC tag, read only (#235), p1222d image **if the image has the NFC HAL**, ~6 min

NFC.md says "written, not built, not run" for part of this; check first:
`adb shell ls /vendor/bin/hw | grep -i nfc` and `ls /dev/nq-nci`. Not there: skip
and note it on #235.

- Owner: holds the tag to the back of the phone (next to the camera, 3 s), on
  request, with the screen on, then again with the screen off after the phone
  has slept. Any tag with NDEF text or a URL; an access card or a bank card is
  **not** to be used.
- Claude: `mainline/android/nfc-check.sh run <runname>` (NFC.md steps
  3-5; it checks the `/dev/nq-nci` node, i2c/gpio/IRQ and `dumpsys nfc`;
  `nfc-tag-check.sh` for the tag held to the phone; patch 0214 is the driver
  interface). Read only: no writes to the tag, and no firmware download. If
  logcat shows `phDnldNfc_LoadFW` doing more than "unable to load the library",
  or the firmware GPIO is driven high, **stop and ask the owner**
  (`cmd nfc disable`).
- Seconds: about 60 s (polling plus three taps).
- Pass: `dumpsys nfc` state on and discovery on; the tag shows in logcat or in
  the Tag app; IRQ count rises while polling and is back to 0 after
  `cmd nfc disable`, no storm with the screen off; `cmd nfc disable` returns
  promptly.
- Result: `docs/mainline/NFC.md` (Test, "Left") and a comment on #235.

### 6. Second phone: Wi-Fi Direct and hotspot (#255), p1222d image, ~12 min

Only if there is a second phone that is not the Himax one. It joins the
mainline phone's networks; nothing on the second phone is changed except its
Wi-Fi connections (the owner does that by hand, and forgets the networks
afterwards). The mainline phone uses no mobile data (no SIM data anyway).

- Owner: on the second phone, Settings > Wi-Fi: joins the hotspot named `t1`
  with the password Claude gives (a throwaway), opens a web page or
  `192.168.x.1` to check traffic (Wi-Fi only), then forgets the network; then
  Settings > Wi-Fi > Wi-Fi Direct (or the hidden "Wi-Fi Direct" in the
  Wi-Fi menu), picks the mainline phone and accepts.
- Claude: `adb shell cmd wifi start-softap t1 wpa2 <throwaway-pass> -b 2` (hotspot
  regression, WIFI.md step 5; then `cmd wifi stop-softap`). For P2P with the
  second phone as the peer: `adb shell wpa_cli -i p2p-dev-wlan0 p2p_find`,
  `p2p_peers` (WIFI.md "Wi-Fi Direct (#255)" step 4 "A second phone also
  works"), `p2p_connect <mac> pbc`, ping inside the group, then `p2p_group_remove`.
  The host card route is `mainline/android/wifi-ap/run-p2p.sh` (selftest, then
  `start`/`group`; needs the spare card `wlp11s0` free); it is the fallback
  if there is no second phone and is not owner-assisted.
- Seconds: hotspot about 120 s, P2P about 180 s.
- Pass: second phone gets a DHCP lease on the hotspot and reaches the mainline
  phone (`ping` from `adb shell`, ok both ways); P2P discovery lists the peer,
  group forms, a lease and a ping inside the group work, group removed cleanly.
- Result: `docs/mainline/WIFI.md` ("Wi-Fi Direct (#255)": "data inside a group
  and a second phone on the hotspot" is the open item), comment on #255.

### 7. #302 unplug and re-plug (battery level on battery), p1222d image, ~30 min, **last**

Last because it ends with adb over Wi-Fi and a cable out; the other tasks need
USB. This is p302 steps 3 and 4 of `docs/mainline/PMI632-CHARGER.md` (on
`qg-warm-302`); the p302v run already passed with the owner (#302 comment 12469),
so this is a repeat on the p1222d image, and also the first run of the warm
start code (patches 0215/0216, `doha_battery.sh`).

- Before the unplug (Claude, no owner): use the test
  image's `doha-adbwifi` (Wi-Fi adb on the owner's network, armed in
  the image; WIFI.md), confirm `adb -s <ip:5555> shell true`; then hold a kernel
  wakelock: `adb shell 'echo x > /sys/power/wake_lock'` (lesson from p302r: the
  logger died and the phone went into s2idle at the unplug); start the logger
  (`mainline/android/tools/plug-log.sh`) and check it survives
  `dumpsys battery unplug`-free: it must log from the Wi-Fi adb session.
  Cable in, idle 5 min first (step 2): level steady.
- Owner: **unplugs** the cable (Claude says when). Screen on, leave it 10-15 min,
  then screen off for 5 min; then **plugs back in** and leaves it 5 min. Says
  when each is done.
- Claude: every 10 s `cat /sys/class/power_supply/battery/{capacity,current_now,
  current_avg,status,charge_counter}` plus `dumpsys battery | grep level` to
  `~/doha/mainline/logs/s155-p302/`; at the end `dmesg | grep -E 'coulomb
  counter|QG currents|holds'`.
- Optional (a further 2 min): warm start with a count in progress: with the
  cable in, `test-boot.sh restart <imagedir>` the image (/data kept) and
  compare the first `coulomb counter starts at N %` with the level before
  (this is the open #302 item, comment on "cc_saved").
- Seconds: 600-900 s unplugged, 300 s screen off, 300 s plugged.
- Pass: level falls with |current_avg|, no jump at unplug or re-plug (one step
  at a time), `dumpsys battery` follows sysfs, no "Resource temporarily
  unavailable", status Charging or Not charging after the re-plug and the level
  only rises with charge; a `holds` line is noted but not a fail unless the
  level moves at it. The `current_avg` staying at the old value for up to 160 s
  after the plug is the known FIFO lag, not a bug (p302v).
- Result: `docs/mainline/PMI632-CHARGER.md` (p302 result section) and a comment
  on #302.

## What needs which OS

| task | image | why |
|---|---|---|
| 1 SD | p1222d | the card driver and `vold` path are mainline's own |
| 2 haptics | p1222d | the AW8695 driver is ours (LineageOS uses the downstream one) |
| 3 camera video | p1222d | libcamera HAL and the S5K camera path are mainline only |
| 4 BT SCO | p1222d with #233 | the question is the HCI software datapath; LineageOS carries SCO over slimbus, which is not what we test |
| 5 NFC | p1222d with the NFC HAL | else skip |
| 6 Wi-Fi Direct / hotspot | p1222d | the ath10k and P2P work is ours; LineageOS is the control only if a regression is suspected |
| 7 #302 | p1222d | our QGauge level code |

LineageOS is only the way back: `test-boot.sh back` (or a plain reset: the
active slot stays on LineageOS, WIFI/test-boot notes) at the end. No task here
needs LineageOS.

## After the session

1. `test-boot.sh back`, `svc data disable` on LineageOS, snoop log mode off.
2. Remove test traces from the SD card (the script removes its own file) and give
   the card back; delete pairing entries for the headset on the phone.
3. Comment each ticket (#367, #234, #347, #238, #233, #235, #255, #302) with
   the verdict lines and the log folder; keep logs private (MACs, the owner's
   Wi-Fi name, the camera scene).
