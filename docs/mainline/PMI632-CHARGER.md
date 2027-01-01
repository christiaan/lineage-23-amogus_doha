# PMI632 charger (SMB5) and fuel gauge (QG) on mainline Linux

Research for Forgejo #87 (mainline doha), 2026-12-01; the section
"State after #153" below is the implementation and what was checked on the
phone (2026-12-05). The research sections after it are kept as written,
with corrections listed in that section. Mainline tree: `~/android/doha-mainline-kernel`
(branch `doha`, base v7.4). Downstream reference: `~/android/doha-kernel`
(branch `lts`, 4.14). Paths below without a prefix are relative to the tree
named in the heading.

## Worn batteries: learning the capacity, and no restarts after Full (#302, 2026-12-30, desk, not run yet)

Kernel patches 0291-0293 (branch `gauge-302`, from `p1249k`), plus
`doha_battery.sh` and one sepolicy line. The driver object compiles with W=1
without warnings after each patch, and the logic is host-tested
(`mainline/tests/pmi632-learn-test.sh`). **Not run on the phone.** No charge
limit changes: 500 mA, 4.2 V, the temperature limits and `wall_charge` (off)
are as before.

### What was wrong

- The driver counted against a fixed 4000 mAh. The test unit's battery holds
  about 2400 mAh: 1644 mAh went in between rest at 20 % and rest at 86 %, so
  2490 mAh, and the last 14 hours asleep on battery took 497 mAh for 41 to 20 %, so
  2370 mAh. During the charge the level stopped at 59-62 % and then
  went to 86 % by the rest voltage. The fast drop below 45 % (2.3 %/h at
  36 mA) is what a battery of this size does; the level itself was right there.
- After Full the charger restarted by itself, 125 times in 21 hours. The PMIC
  does that below a recharge threshold that our driver never set. The battery
  rested at 4.186 to 4.201 V, so the threshold must be about 4.2 V.

### What changed

| Patch | Change |
|---|---|
| 0291 | Recharge only below 4.1 V (0.1 V under the float voltage), in the PMIC's own threshold register. Written only if the charger recharges by voltage and the value found is a plausible battery voltage; otherwise it is left alone and logged. |
| 0292 | Voltage corrections at rest and at Full move the level by at most one point a minute; down to 15 % or less ten times as fast, so the phone doesn't switch off while it still shows a safe level. When the gauge sleeps at Full (no current reading) the count goes on; it used to stop after 30 minutes and jump to the level for the voltage. |
| 0293 | The full capacity is learned and used instead of 4000 mAh. `charge_full` reports it; until something is learned that file gives "No data available". |

**How it learns.** The charge counted between two rest voltages, at least 40
points apart and at most 24 hours, divided by the difference in level. A rest
voltage counts only if the one before it, 5 to 60 minutes earlier, was within
5 mV, and at 15 to 45 °C. On battery the voltage is not used while the gauge
gives no current, because the phone may be under load then. Each result moves the capacity half of the
way, at most 400 mAh. Results outside 1200-5200 mAh are dropped, and the
capacity stays within 1600-4200 mAh. The level doesn't move when the capacity
changes.

**Where it is kept.** On shutdown `doha_battery.sh` reads
`/sys/class/power_supply/pmi632-charger/cc_full` (`<uAh> <battery id>`) into
`/data/vendor/doha_battery/full`, and writes it back at boot. Nothing goes to
the PMIC, `persist`, EFS or another partition. The saved level also holds the
capacity it was counted against, and is dropped if the driver counts against
another one after the boot.

- The file is only removed when `cc_full` reads `forgotten`, after somebody wrote
  `none` to it. `none` by itself can also mean that this boot never got the
  value (no battery id for one boot, a failed write), and then the file stays.

- After a crash, what was learned since the last shutdown is lost.
- After a wipe of `/data` it starts again at 4000 mAh and learns again.
- After a battery swap to the other type (SCUD or ATL) the value is refused by
  its id. The id is only the type, so a swap to the same type isn't noticed: write
  `none` to `cc_full`, or let it learn back, up to 400 mAh per charge.

**Safety.** No function that controls the charger uses the level, the count or
the capacity; the host test checks that in the source. A wrong capacity only
shows a wrong level. Android still switches off at 3.2 V, not by the count.

### The logs of 2026-12-29/30, old against new

Level in %. "By charge" is the charge that went in, as a share of the whole
charge. "Old" is what the phone showed. "New" is the same log through the new
driver, for the first charge, the third and the sixth (the same charge
again, with a simulated day of use in between).

| UTC | Status | By charge | Old | New, 1st | New, 3rd | New, 6th |
|---|---|---|---|---|---|---|
| 07:06 | Charging | 21 | 20 | 20 | 20 | 19 |
| 08:06 | Charging | 38 | 31 | 31 | 33 | 36 |
| 09:06 | Charging | 56 | 42 | 42 | 47 | 54 |
| 10:06 | Charging | 73 | 53 | 53 | 61 | 70 |
| 11:30 | first Full | 83 | 59 | 59 | 69 | 80 |
| 14:10 | Full | 86 | 62 | 65 | 75 | 86 |
| 15:11 | Full | 86 | 62 | 85 | 86 | 86 |
| 17:13 | Charging | 86 | 70 | 86 | 86 | 86 |
| 18:38 | Full | 86 | 86 | 86 | 86 | 86 |
| Largest error | | | 25 | 25 | 15 | 3 |
| Largest step in a minute | | | 7 | 1 | 1 | 1 |

Learned capacity after each charge: 3600, 3200, 2845, 2668, 2579, 2535 mAh.
The old driver through the same replay stays within 1 point of the log until
the first Full, and ends the last night at 20 %, as logged. After Full one
sample a minute doesn't show every restart, so the new correction at 14:10
could have come later with the old restarts. With 0291 it should start about 5 minutes
after the first Full.

### Simulated batteries

Ten days of use and charging. The levels are from the last two.

| Battery | Learned after 1 / 3 / 10 charges | Largest error, old | new |
|---|---|---|---|
| New 4000 mAh, SCUD or ATL, right id | 3979 / 3964 / 3958 | 2 | 2 |
| New ATL, SCUD id | 3950 / 3911 / 3898 | 2 | 2 |
| New SCUD, no or unknown id (ATL table) | 4039 / 4069 / 4078 | 3 | 3 |
| Worn, 2370 mAh | 3600 / 2800 / 2336 | 28 | 5 |
| Worn, 2370 mAh, no id | 3600 / 2800 / 2371 | 27 | 5 |
| Half worn, 3200 mAh | 3600 / 3189 / 3053 | 13 | 3 |
| Dying, 1300 mAh (held at the 1600 limit) | 3600 / 2800 / 1600 | 44 | 14 |
| Worn, charged only from 30 to 75 % | 3600 / 2800 / 2228 | 22 | 5 |
| Worn, charged only from 45 to 75 % | never learns: 4000 | 14 | 14 |
| New, charged only from 45 to 75 % | never learns: 4000 | 2 | 2 |
| New, current reading 10 % too high | 4177 / 4200 / 4200 | 6 | 3 |

The test also has the gauge without a current reading: 40 minutes at Full (57 to
85 %, one point a minute, and the capacity is learned), on battery under load
(nothing learned), and a level that is too high with 3 % left (right within 9
minutes at rest, 3 minutes after a deep sleep voltage). The first version of these
patches failed all of those.

### Not certain

- **The recharge register is untested on this phone.** Address and scale come
  from the 4.14 driver, which only uses it on other boards. If it does
  nothing, the restarts stay as they are.
- The capacity relies on the voltage table of a new battery. The low point is
  often where that curve is flat; one result can be 10 % off. TI's gauges
  don't use 3.737-3.800 V for that reason. We do, or most
  charges would teach nothing.
- The current reading was never compared with a meter. An error there changes
  `charge_full` by the same share, but hardly the level.
- A worn battery needs about 4 to 6 charges of 40 points or more. During the
  first one the level is still up to 25 points low, and then climbs to the right
  value at Full, a point a minute.
- Someone who only ever charges in small steps never gets a learned value.
- After a boot at which the saved level comes in late, that level now takes a
  minute per point instead of 10 seconds.

### Phone test

Needs an image with 0291-0293 and the new `doha_battery.sh`. Normal PC port,
500 mA. It takes a night; nobody has to watch it more than a normal charge.
`B=/sys/class/power_supply/pmi632-battery`, `C=/sys/class/power_supply/pmi632-charger`.

1. Use the battery down to 20-35 %, unplug, and leave the phone with the screen
   off for 45 minutes (that gives the low point).
2. Plug in and log once a minute until 3 hours after the first Full:
   ```
   adb root; adb shell 'grep . '$C'/regs' | grep -o 'rechg_[a-z]*=..'
   while sleep 60; do adb shell "cat $B/status $B/capacity $B/voltage_now $B/charge_counter $B/charge_full 2>&1 | tr '\n' ' '; echo"; done | tee gauge.log
   ```
3. `adb shell dmesg | grep -E 'recharge|full capacity|coulomb'`, then reboot,
   and after 2 minutes the same `dmesg`, `cat $B/charge_full` and
   `dmesg | grep avc | grep -E 'doha_batt|cc_full'`.

| | PASS | FAIL |
|---|---|---|
| Recharge threshold | `recharge below 4100000 uV (was ...)`, `rechg_hi=52 rechg_lo=48` | `left alone`, `not set` or `unreadable` |
| After Full | at most 2 times back to `Charging` in 3 hours, never below 4.09 V while `Full` | 3 or more times, or below 4.09 V without a restart |
| Voltage | never above 4.25 V | above 4.25 V: write `off` to `charge_control` and stop |
| Learning | `full capacity: N uAh counted from A to B %, now ...`, with N / (B - A) x 100 between 2200 and 2700 mAh on the test unit (3600-4400 on a new battery) | no such line 1 hour after Full, or outside that |
| Level | no step of more than 2 points between two lines (above 15 %) | a larger step |
| Reboot | `charge_full` is the same as before, `learned before this boot` in dmesg, no `avc` line | gone, different, or an `avc` line |

If only "After Full" fails, the register isn't what decides the restart: note
the `was` value and the voltage just before a restart.

### Sources

- Downstream capacity learning: `~/android/doha-kernel`,
  `drivers/power/supply/qcom/fg-alg.c` (`cap_learning_*`) and `qpnp-qg.c`
  (starts at 10-15 %, needs 50 points, +1 / -2 % per charge, 50 to 110 % of the
  design). Kept in SDAM there. Recharge threshold: `qpnp-smb5.c`, `smb5-reg.h`.
- TI, conditions for a capacity (Qmax) update: two relaxed voltages, at least
  37 % of the design capacity in between, not in the flat range
  (<https://ti.com/document-viewer/lit/html/SLUA450A/GUID-0CD7D628-28A6-4C4B-8EC3-8A4F3E30B36D>).
- Mainline drivers in the p1249k tree: `rk817_charger.c` keeps a full capacity in the PMIC
  and sets the count to 100 % at Full; `ab8500_fg.c` takes `charge_full` from user
  space; `bq27xxx` and `max17042` read what the gauge chip learned. None of these learns in
  software.
- The proposed PMI8998 gauge driver, which postmarketOS developers work on,
  has no learning either
  (<https://patchew.org/linux/20251124-pmi8998._5Ffuel._5Fgauge-v1-0-dd3791f61478@ixit.cz>).
- `charge_full` and `charge_full_design`:
  <https://docs.kernel.org/power/power_supply_class.html>.

## Faster charging: 1.5 A from a wall charger (#302, 2026-12-26, desk, not run yet)

Kernel patches 0275 (driver), 0276 (device tree) and 0278 (driver: the OCP
result, after step 0 below). Built (the driver object
and the dtb, W=1, no warnings), host-tested, **not run on the phone**. Off by
default: the module parameter `qcom_pmi632_charger.wall_charge` turns it on,
also at run time. With it off the input limit and the default battery current
are as before. Two things differ: a write to `constant_charge_current` above
500 mA is capped at 500 mA (it took up to 1 A; nothing in `mainline/` writes it),
and `constant_charge_current_max` reads 1.5 A instead of 1 A.

"Stock" below is Motorola's 4.14 kernel with doha's device tree, which the
regular LineageOS build uses. "Read" means read from a register on the test
unit; the dump is `~/doha/mainline/logs/hw/chg153d-acm.txt`.

### What limits charging today

500 mA at the input, whatever is plugged in. The driver doesn't look at the
source. At 4.7 V that is 2.4 W; the phone uses part of it, and about 0.36 A
was measured into the battery on a PC port.

The hardware does detect the source. The PMIC runs BC1.2 detection by itself
at each plug-in (`0x1362` bit 3 and `0x1358` bit 7 set, read), and `regs`
showed `apsd=01` (SDP) in all 266 samples saved before 2026-12-26, all with a
PC. The type-C block reads the current advertised on CC (`0x1506`: `08` =
default USB, `04` = 1.5 A, `02` = 3 A). The first wall charger was in step 0
of the test plan below: `apsd=02` (OCP) with 3 A on CC.

| Source | Stock input limit | Mainline today | With `wall_charge=1` |
|---|---|---|---|
| PC port (SDP) | 500 mA | 500 mA | 500 mA |
| PC charging port (CDP) | 1.5 A | 500 mA | 500 mA (rule: never more on a data port) |
| Wall charger (DCP) | 2 A | 500 mA | 1.5 A |
| Type-C 1.5 A | 1.5 A | 500 mA | 1.5 A, if it reads as float, OCP or DCP |
| Type-C 3 A | 3 A | 500 mA | 1.5 A, same condition |
| QC2 | 1.5 A | 500 mA | 1.5 A at 5 V (seen as a DCP) |
| TurboPower (QC3) | **3 A at about 5 V** | 500 mA | 1.5 A at 5 V (seen as a DCP) |
| OCP ("other": fixed voltages on D+/D-), default USB current on CC | 1 A | 500 mA | 500 mA |
| OCP with 1.5 or 3 A on CC, such as the 65 W PD charger | 1.5 or 3 A | 500 mA | 1.5 A (0278) |

The accepted readings of `regs`, everything else is 500 mA:

| `apsd` | `snk` | `cable` |
|---|---|---|
| `08`, `28`, `48` (DCP, with QC2, with QC3) | `08`, `04`, `02` | any |
| `10` (float), `02` (OCP) | `04`, `02` | bits 0 and 1 clear (no A-to-C cable) |

Stock is wider: it treats OCP as a wall charger at the default USB current too,
with 1 A (`smblib_apsd_results`, `OCP_CURRENT_UA`). We leave that at 500 mA:
OCP doesn't tell a 2.4 A charger from a 0.5 A one, and only CC says that 1.5 A
is offered.

**Can a PC or hub read as OCP with 1.5 or 3 A on CC?**

- A PC that is awake: not expected. A USB host pulls D+ and D- to ground, and
  OCP needs a voltage on them, so it reads as SDP or CDP. How exactly the PMIC
  decides on OCP isn't documented for us.
- A laptop or hub that charges while it sleeps: possible. Port controllers for
  this start with fixed voltages on D+/D- (TI TPS2546, "Divider" mode).
  1.5 A is then still no more than the port offers on CC, and CC counts whatever
  the data lines do. CC is read every 5 s and at each type-C change; back at
  default USB means 500 mA at once.
- If such a port wakes up as a USB host, it resets the bus, dwc3 reports that,
  and `usb_host` keeps 500 mA until the unplug. This check comes before all the
  others. It doesn't work when no USB gadget is active, for then the phone
  doesn't answer a host. The CC limit still holds in that case.

**Can a reading during the detection look like this?** Only a finished detection
counts (`0x1307` bit 0), and the source has to stay the same for 10 s.
In step 0's log the first sample after plugging into the PC had `apsd_st=00
apsd=00`, the next one `01`. No sample showed OCP on a PC, but at 3 s per
sample a short one could be missed. The 10 s are there for that.

Sources: `update_sw_icl_max()`, `smblib_handle_hvdcp_check_timeout()` and the
`*_CURRENT_UA` values in `smb5-lib.[ch]`; `usb-icl-ua` 3 A and
`force-hvdcp-5v` in `trinket-moto-common-overlay.dtsi`. With `force-hvdcp-5v`
stock holds a QC3 charger at 4.8-5.2 V and 15 W (`mmi_chrg_usb_vin_config()`).
So TurboPower on the regular build is a 5 V, 3 A charge, not a 9 V one.

### Protection

| Protection | Stock | Mainline | Is 1.5 A acceptable? |
|---|---|---|---|
| Battery temperature zones | software, 0/10/15/45/60 C | same limits in the driver, every 5 s (30 s in suspend) | yes, this is the condition for it |
| Temperature limits in the PMIC (JEITA) | on, reset values | on, never touched: 500 mA less from 45 C, off from 60 C (read, decoded below) | yes; holds if the driver hangs. The cold limit is -20 C, so below 0 C only the driver protects |
| Float voltage | 4.4 V (+20 mV compensation) | 4.2 V, read back every 5 s, pause at 4.3 V, fault at 4.45 V | yes, better than stock |
| Termination | 194 mA, by software | in the PMIC, at 50-100 mA (reset values, read) | yes; it stopped at 4.2 V in our runs. Stock's work-around for a charger that doesn't terminate (`CHG_TERMINATION_WA`) is missing: harmless while a 4.4 V cell is held at 4.2 V, needed before 4.4 V |
| Safety timer | 768 min in the PMIC | same (`tmr_en=03`, `tmr=02`, read) | yes |
| Watchdog | on | on, petted only after good checks | yes |
| Input voltage collapse (AICL) | on, rerun every 12 s, threshold 4.4 V | same values (`0x1380` = 54, `0x1381` = 04, read); the driver writes and reads back the enable bits | yes |
| Weak charger work-around (raises the AICL threshold on repeated undervoltage) | yes | instead: VBUS below 4.3 V or an undervoltage status means 500 mA until unplugged | yes |
| Input overvoltage | hardware, plus `USBIN_OV_WA` | hardware; above 5.6 V back to 500 mA; HVDCP off, so nothing asks for more than 5 V | yes at 5 V, not for 9 V |
| Charger temperature | 80 C | 500 mA from 60 C, pause at 80 C | yes |
| thermal-engine: battery current down to 300 mA-2 A from 49 C on the board thermistors | yes | **missing** (`chg_therm` isn't in our device tree) | yes at 1.5 A: that is already step 4 of stock's 8, and what stock allows at 49 C on `msm_therm`. Not above it |
| PMIC die temperature 95/115 C cuts the charge current | yes | **missing** | yes, the 60 C charger limit comes first |
| 100 mA until a USB host has configured us | yes | **missing**, 500 mA at once (as before) | not changed by this |

The PMIC's temperature thresholds (`0x1094`-`0x109f`: `20c4 581c 1482 67c0
0e73 6e4b`) are ADC codes. With the driver's own 100k table and full scale
`0x70e4` = 1.875 V they decode to 45.0 and -24.9 C (soft), 59.9 and -20.0 C
(hard), 70.9 C (last stop). The round values say the decoding is right, but no
one has tested them. `0x1092`/`0x1093` = 14 is 500 mA less in the soft ranges.

### The new values

- **Input 1.5 A.** The most a device may take from a BC1.2 wall charger, and the
  lower of the two type-C currents. Stock takes 2 A. A charger that can't
  give it (1 A) is held by AICL.
- **Battery at most 1.5 A** (0.375 C) from 15 to 45 C, where stock allows 3 A.
  500 mA from 0 to 15 C and from 45 to 60 C, where stock allows 1.94 A.
- **Float voltage 4.2 V**, not changed.
- The limit goes up only after the same source has been seen for 10 s, and
  down at the next check: at once on a type-C detach or a USB host, else
  within 5 s.
- A PC is recognised in two ways: the BC1.2 result, and dwc3 reporting that a
  host reset or configured the port (0276). Either one keeps 500 mA. The driver
  can't be unbound for this reason: dwc3 would keep the old supply after a rebind.
- A charger that switches off completely at 1.5 A (VBUS gone within 60 s of the
  raise) gets one more try. After the second time it stays at 500 mA until
  it has been unplugged for a minute.
- **At a reboot or power-off** the driver sets the input back to 500 mA,
  because the PMIC keeps its registers over a warm reboot. A kernel crash or a
  watchdog reset skips that: the bootloader and early boot then run with the
  1.5 A limit, until the driver switches charging on at probe. It writes 500 mA
  before it enables anything. If it refuses to switch on (battery too cold, say),
  the limit stays.

Expected time (calculated, not measured: 1.5 A at 4.7 V, 88 % efficiency,
0.4 W for the phone with the screen off, so about 1.4-1.5 A into 4000 mAh):

| | 20 to 80 % | 0 to 85 % (our full) |
|---|---|---|
| today, 0.36 A | about 6.5 h | about 9.5 h |
| 1.5 A | about 1.7 h | about 3 h with the taper |

With the screen on or under load it takes longer.

### Not certain

1. **How a plain DCP charger reads on mainline.** Step 0 showed that a wall
   charger and a PC read differently, but only with one charger. Stock puts the
   USB PHY's D+ and D- in a neutral state for the detection (`dpdm-supply`);
   mainline doesn't. A DCP connects D+ to D-, so our own pull-up on D+ could make
   it read as OCP. On an A-to-C cable it would then stay at 500 mA: safe, but not
   faster. `regs` on such a charger tells (`apsd=08` is right, `02` isn't).
2. The battery current reading: its scale was never compared with a known load
   and its sign while charging isn't confirmed. A USB power meter settles both.
3. The USB input current reading was once 2.16 A at a 500 mA limit. The test
   stops above 1.7 A, so a reading that is too high ends a run too early. One
   that is too low would hide an overcurrent: watch the meter.
4. The SCUD and ATL cell have the same limits in the device tree; only the
   test unit (SCUD) is available.

### Test plan (attended, the owner at the phone)

**On hold (owner, 2026-12-29):** the owner doesn't trust the battery of the
test unit, which was dropped hard. Don't run the steps below that charge at more
than 500 mA on it. They are to be run later on an undamaged unit with a good battery (#237).
Before that run, read which cell the driver finds there (`battery id ...` in the
kernel log): a replacement battery can have another id, and an unknown one gets the
ATL voltage table. `wall_charge` stays off by default.

**Step 0, read only, on any current image.** Which result does a wall charger
give? With the phone on the PC:

```
adb root
adb shell 'setsid sh -c "i=0; while [ \$i -lt 60 ]; do cat /sys/class/power_supply/pmi632-charger/regs /sys/class/typec/port0/power_operation_mode; sleep 3; i=\$((i+1)); done > /data/local/tmp/wall-regs.txt" > /dev/null 2>&1 < /dev/null &'
```

Plug the phone into the wall charger for a minute with the screen on (so it
doesn't suspend), then into the PC again:
`adb shell cat /data/local/tmp/wall-regs.txt | grep -oE 'apsd=..|default|1.5A|3.0A' | uniq -c`.
`apsd=08` (or 28, 48) means step 1 can work. `10` and `02` work only with 1.5A or
3.0A. Anything else needs the D+/D- fix first.

*Result (2026-12-26, p1243, the owner's 65 W USB-C PD charger):* it is
recognised as a charger, as OCP. Log `~/doha/mainline/logs/wallcheck-1226/wallcheck.log`,
90 samples, 3 s apart:

| | Samples | `apsd` | `apsd_st` | `snk` | `cable` | |
|---|---|---|---|---|---|---|
| wall charger | 69 | 02 (OCP) | 01 | 02 (3 A) | 04 | limit 500 mA, median 357 mA into the battery |
| PC | 11 | 01 (SDP) | 11 or 01 | 08 (default) | 06 | |
| PC, just plugged in | 1 | 00 | 00 | 08 | 06 | detection not finished |
| unplugged | 9 | 00 | 00 | 00 | 04 | |

With 0275 alone this charger would stay at 500 mA; 0278 adds it.

**Step 1, 20 minutes**, on a keyed image with 0275, 0276 and 0278. Battery between 20
and 70 % (at or below 4.10 V) and 17-32 C, phone out of its case on a hard
surface, the 65 W charger of step 0 with its C-to-C cable (it stays at 5 V: the
PMI632 can't ask for more over PD, and 0275 switches QC off), a USB power meter in
between if there is one.

```
mainline/android/wall-charge.sh check
mainline/android/wall-charge.sh run <name> 20
```

The script turns `wall_charge` on, watches the PC port for 40 s (it must stay
at 500 mA), then asks for the swap to the wall charger. The phone has no adb
from there: it logs by itself, and stops at these limits:

| | Stop at | The driver's own limit |
|---|---|---|
| battery temperature | above 42 C, below 10 C, or 12 C above the start | 500 mA from 45 C, off at 60 C |
| charger temperature | above 65 C | 500 mA from 60 C, off at 80 C |
| battery voltage | above 4.25 V | float 4.2 V, pause at 4.3 V |
| USB voltage | below 4.2 V or above 5.7 V (twice in a row) | 4.3-5.6 V |
| USB current, battery current | above 1.7 A (twice in a row) | 1.5 A |
| registers | more than 4.2 V or 1.5 A, or more than 500 mA on a PC | |
| a value unreadable (twice), a pause (three times), a fault | stop | |

A stop switches charging off, suspends the USB input and shows a notification.
Pull the charger yourself if the back gets hot, if it smells, or if the meter
shows more than 1.7 A. Then plug into the PC and run `wall-charge.sh pull <name>`.

Good: the PC stays at 500 mA, the limit goes to 1500 mA about 10 s after the
swap, more than 1 A goes into the battery, and the battery stays below 40 C.
After an abort charging stays off until `echo on` to `charge_control` or a
reboot.

**Never reboot straight from the wall charger onto a PC port.** Unplug the wall
charger first and let the phone run for at least 10 seconds without it. Then plug it
into the PC, or reboot. After a crash or a reset by itself on the wall charger,
let it boot fully before it goes on a PC port. Otherwise the PC port may get
the 1.5 A limit while the phone boots.

**Step 2:** the same with the TurboPower charger (must stay at 5 V) and with a
plain USB-A charger. **Step 3:** a full charge from about 20 % to Full
(`run <name> 240`), still attended. **Step 4:** a quick swap from the wall
charger to the PC and back; the limit must be 500 mA on the PC each time. Stay
more than a minute on the wall charger: two swaps sooner than that count as a
charger that drops out, and it then stays at 500 mA.
After these, `wall_charge` can become the default.

### Later steps

1. **D+/D- during the detection**, if a plain DCP charger doesn't read as `08`: the USB PHY
   must release the lines until the PMIC is done, as stock's `dpdm-supply`.
2. **2 A, then 3 A at 5 V** (stock's wall charger and TurboPower values, no
   high voltage). Needs first: step 3 passed, the current reading checked with
   a meter, `chg_therm` in the device tree with the steps of stock's thermal
   table, and QC3 detection for the 3 A (a plain DCP may not give it).
3. **Float voltage 4.4 V** (from about 85 to 100 %). Needs first: a full charge
   that ends properly at 4.2 V, stock's step logic (4.2 V until the current has
   dropped to 2.5 A, then 4.4 V; never 4.4 V from 45 C; stock also goes to 4.4 V
   at 776 mA below 10 C, which we would leave out),
   the termination work-around, a stop at 194 mA, and a limit on the gauge's
   full level. An error here damages the cell, so not before the rest works.
4. **1 A for OCP at the default USB current and 1.5 A for CDP**: small gain, not planned.
5. **9 V**: stock doesn't use it on doha. Not planned.

### Sources

- Upstream has no PMI632 charger driver. The SMB5 series for `qcom_smbx`:
  <https://patchew.org/linux/20250619-smb2-smb5-support-v1-0-ac5dec51b6e1@linaro.org>.
  It turns on the same AICL bits, and it raises the current for all sources
  alike, without a look at the source.
- Konrad Dybcio on its current limit: 1 A when nothing else is known, more only
  when the device tree asks for it
  (<https://lkml.indiana.edu/hypermail/linux/kernel/2506.2/08410.html>). Ours is
  opt-in for the same reason.
- BC1.2: a device may take up to 1.5 A from a DCP
  (<https://ti.com/document-viewer/lit/html/SLUAA94>,
  <https://docs.zephyrproject.org/4.0.0/hardware/peripherals/bc12.html>).
- Fixed voltages on D+/D- from a port that charges while the PC sleeps:
  TI TPS2546 (<https://www.ti.com/lit/ds/symlink/tps2546.pdf>).
- postmarketOS: nothing found on PMI632 charging.

## State after #302 (2026-12-17): Android gets a battery level, report only

Built, not run on the phone yet.

**Mainline doesn't charge today**, not in Android and not in the test init
unless it is told to. In every mainline boot so far the charge enable bit
(`0x1042`) was 0, at 68-70 % as well as when full, so it isn't "because the
battery was full"; what clears it isn't known. Nothing in mainline sets it.
Even if it were 1, the PMIC's charger watchdog would end the charging about 2
minutes after LineageOS's last pet. With the cable in, USB carries the system
up to 500 mA; anything above that comes out of the battery and isn't put
back. So the level only goes down, and it can run empty with the cable in
after many hours of use. It can't overcharge. Rebooting into LineageOS
charges again; that stays the routine until charging is switched on here.

**What the Android kernel does now.** `config-android.fragment` builds the
driver in (`CONFIG_CHARGER_QCOM_PMI632=y`); the test init's kernel keeps the
module, whose before/after dumps need it. Patch 0144 makes it report only:
without `qcom_pmi632_charger.allow_control=1`

- `charge_control` and the writable limits (`constant_charge_current`,
  `constant_charge_voltage`) refuse every write with "Operation not
  permitted", for root too;
- the driver has two functions that write a charger register,
  `pmi632_update()` and `pmi632_wdog_pet()`, and both refuse as well;
- the state stays `hands-off`, so the monitor never starts, and suspend
  (no hooks), shutdown and unbind have nothing to switch off.

Reading the ADC writes the ADC's own registers (0x3100), a measurement. The
type-C and VBUS drivers are separate and as before (see "Hardware check").
The probe line ends in `hands-off, report only`.

**The level** (patch 0145) is an estimate from the voltage under load, so it
reads low while the phone works hard and jumps when the load changes. Around
3.8 V, 60 mV is about 20 points. Android switches off at once at 0 % when the
battery isn't charging, so 0 is reported only after two reads below 3.2 V
(the stock cut-off), 50 s or more apart with none above it in between. A
voltage that can't be read, or is outside 2.5-4.7 V, keeps the last level, or
gives 1 % if there was none yet. If the ADC fails for good, the level
freezes; the kernel log says so. The battery current comes from the fuel
gauge's ADC since patch 0194 (next section); the cycle count needs more of
the fuel gauge (QG) than that.

**Android's level doesn't follow on battery** (#334 run p334b-bt-on,
2026-12-20: 89 % for 105 min while the kernel read 65-71 %). Two causes:

1. `sleep-check.sh` runs `dumpsys battery unplug`, which sets
   BatteryService's `mUpdatesStopped`: every health update after it is
   ignored until `dumpsys battery reset` (healthd's 08:36:08 `l=71` has no
   `battery_level` event). Its "battery at end" line is therefore the value
   at the unplug. Scripts that need the level under `unplug` must read
   `/sys/class/power_supply/pmi632-battery/capacity` (or `voltage_now`).
2. Even without that, healthd only reads the battery on a `power_supply`
   uevent. On battery its wake alarm runs at the slow 600 s interval, and
   AOSP's `HealthLoop::MainLoop` re-arms that timer (`timerfd_settime`)
   for every epoll batch before handling it, so the alarm's own `read()`
   then fails with EAGAIN and `PeriodicChores()` is skipped: the log shows
   `HealthLoop: wakealarm_event: read wakealarm fd failed` 10 times in
   105 min, and no `healthd: battery` line. Phones with a fuel gauge don't
   notice, because the gauge sends uevents; this driver sends none.
   Fix (patch 0193, tested on p302e: Android's level follows the driver, #302 comment 12221): a deferrable
   60 s delayed work in the driver reads capacity and status and calls
   `power_supply_changed()` on the battery when either changed (and on the
   charger when its online state changed), so healthd reads it on its next
   wake. Check on the phone: `healthd: battery l=` lines follow the kernel
   level on battery.

**Battery current from the QG ADC** (patch 0194, #302, read-only run on the
phone 2026-12-20, image p302q, log `~/doha/mainline/logs/p302q/`). The PMI632's QGauge at
0x4800 (same SPMI slave and regmap as the charger) samples VBAT and IBAT; it
has no hardware coulomb counter (downstream's level is computed in the
closed `hvdcp_opti`, see `~/doha/mainline/m5-orchestration/research/qg-302-plan.md`).
The driver only reads it:

| `pmi632-battery` property | source |
|---|---|
| `current_now` | `0x48c2` LAST_ADC_I, last single sample |
| `current_avg` | `0x4882` S2_NORMAL_AVG_I, average of the last FIFO period |
| `voltage_ocv` | `0x4870` S7_PON_OCV_V, taken at the last cold power-on (static per boot) |
| `charge_counter` | level x 4000 mAh, not a measurement (as downstream reports it) |

`voltage_now` stays on ADC5 `vbat`. Scaling from downstream: 194.637 uV/LSB;
152.588 uA/LSB for SUBTYPE 0x3 (5 A), 305.176 for 0x4, read at probe.
**Unverified**: the scale on doha. The sign is settled (run p302q, below):
the raw register is positive for discharge, so the driver negates it for
`current_now` and `current_avg` (negative = discharge, as the ABI wants;
downstream passes the raw sign through). The one-time probe log lines still
print the raw sign. The probe logs TYPE/SUBTYPE, STATUS1-3, the FIFO length,
accumulation count and interval (0x4851/0x4852) and the raw and scaled
values once (`QG raw:` and `QG (unverified scale):` lines).

The four properties are only listed if TYPE is 0x0D, SUBTYPE is known,
QG_OK (`0x4808` bit 7) is set and LAST_ADC_V is plausible at probe;
otherwise the battery supply has its old property list. If LAST_ADC_V and
LAST_ADC_I stay unchanged for 3 notify periods (3 min) or QG_OK clears later,
the current and OCV read `-ENODATA` ("QG samples frozen" in the log) until
they move again. Whether QG samples at all on a mainline cold boot, without
downstream's `qg_hw_init` setup, is unknown.

**Result of the first run (p302q, mainline cold boot, cable in, 15 min):**
QG samples without any setup: TYPE 0x0D, SUBTYPE 0x03, QG_OK set, the FIFO
count and the data registers move. LAST_ADC_V x 194.637 uV matches ADC5 vbat
within a few mV (20077 -> 3.908 V against 3.907 V; PON OCV 20343 -> 3.9595 V,
plausible). The current register is 0 at idle (the average decays to 0 within
a minute) and nonzero only while the CPUs are loaded: raw +3500..3780, which
at 152.588 uA/LSB is +530..580 mA (FIFO average 531..543 mA). During that
load the input is capped at 500 mA, VBAT sagged 3.91 -> 3.70 V and the supply
reported "Not charging", so the battery was discharging: **raw sign is
positive for discharge, the opposite of the power_supply ABI** (and of
LineageOS's `battery/current_now`, +483 mA while charging). The driver now
negates it (patch 0194, amended 2026-12-21; re-run, see p302r below). The scale is consistent (Lineage showed ~483 mA charging, QG ~530
mA under load) but not proven by a known load. Idle current is not measured at
all (reads 0), so the current can't serve for coulomb counting at rest
without more QG setup. Only data registers 0x09-0x0b, 0x80-0xcf changed, plus
status bits 0x4808 (c3->c1) and 0x480d (02->01), which are read-only status.
`qg-check.sh` (log tools dir `~/doha/mainline/logs/p302q/tools/`, not in the repo)'s scaled voltage prints are wrong (negative); use the raw values. Its current columns are raw too, so they stay positive for discharge even with the negating driver.

**Charging-side run (2026-12-23, p1223o-6, backlog 624, #302; logs `~/doha/mainline/logs/p1223o-6/d624d-samples.txt`, `d624b`, `d624c`, `d624d`):**
- Discharge "below 4.25 V" is not what it looks like. Battery 97 %, OCV 4.34 V, resting `voltage_now` 4.29 V with the cable in. `discharge-phone.sh` (2 little-core loops, 55 C zone stop, PR 667) writes `off` and the loaded VBAT sags to 4.06-4.14 V within 2-3 s (-650..-870 mA), so the 4.25 V (or 4.10 V) stop fires after 3 s, the capacity stays 97 % and nothing was really discharged. 7 % at several hundred mA would need ~20-40 min, more than the 1800 s timer image leaves after the boot (max 20 min fits). Zone temperatures stayed low (about 35 C).
- Writing `on` at that sag does start charging (dmesg `charging on: 24.7 C, 4058172 uV, limits 4200000 uV 500000 uA`), then `charging switched off: battery voltage above the float voltage (4317429 uV)` ~90 s later, and `charge_control` reads `off fault:` until the next `off`/`on` cycle. So `charge-check.sh` after a discharge run only sees the fault unless it samples inside that ~90 s window; use an on-phone 1 s loop started together with the discharge script.
- 1 s samples (d624d): `Charging` for ~75 s (battery voltage 4.18 -> 4.22 V, rising to 4.28 V as the taper ends, then `Full` with current_now 0, then `Not charging`). **`current_now` stayed negative while `Charging`: -130..-230 mA, then -40..-80 mA near the end; `charge_counter` fell 3864663 -> 3861795 uAh over the same minute and capacity stayed 97 %.** There are no `QG ...` dmesg lines in this driver (only the one `coulomb counter starts at 97 %` line at boot), so the QG current was read through `current_now` (the QG ADC since patch 0194).
- Verdict: the discharge sign (negative = discharge, matching the ABI) stays PASS from p302r. The **charging sign is still not verified**: a positive `current_now` was never seen with `Charging`. A net negative value is plausible (system load with the screen on, ~200 mA, above the taper charge current of a 97 % battery), but it can equally be a wrong sign or a charge path the gauge does not see. To settle it: charge a battery at <= 90 % real capacity (about 20 min of real discharge on a longer timer, e.g. `androidboot.doha.timeout=3600`), or compare with the input current (`pmi632-charger` `current_now` read 2.16 A, not the 500 mA input limit, so that node is not trusted either). The "unverified" sign remark in patches 0194/0215 therefore stays, restricted to the charging direction.

**Result of the second run (p302r, 2026-12-21, kernel 103bd4867 = patch 0194
with the negation, logs `~/doha/mainline/logs/p302r/`): sign PASS.**
- Cable in, charging off ("Not charging"): `current_now` 0, `current_avg`
  decays to 0 at idle, VBAT ~4.30 V.
- CPU load (8 busy loops), cable in but the charger not supplying:
  `current_now` -611..-842 mA, `current_avg` -661..-700 mA, VBAT 4.30 -> 3.97 V.
- Unplugged (usb online 1 -> 0, "Discharging"), screen on, 90 s
  (`unplugged-sample.txt`): `current_now` -79..-449 mA, `current_avg`
  -39..-176 mA.
- Lesson: the on-phone logger died at the unplug (cause unknown) and the phone
  went into s2idle, so Wi-Fi adb stopped answering until power was pressed.
  Before unplugging a test phone: hold a kernel wakelock
  (`echo x > /sys/power/wake_lock`) and check the logger survives a USB
  disconnect.
- Still open: the scale (no known load yet), idle current with the cable in
  (reads 0), step 2 (software coulomb counting) and a level from OCV.

### Sign of the charging current: the second observable (backlog 639, desk, 2026-12-23)

Question (c16911): `current_now` stayed -130..-230 mA with `Charging` at 97 %.
Load above the taper current, or a wrong sign while charging? Answer from the
drivers (ours, `qcom_pmi632_charger.c`, patches 0194/0215/0225, and downstream
`smb5-lib.c`/`smb5-reg.h`/`qpnp-qg`), no phone:

- **No charger register gives the battery current.** SMB5/PMI632 has
  no `IBAT` result register in CHGR/BATIF/DCDC/USBIN: downstream `smb5-lib.c`
  only enables an ADC channel (`BATIF_ADC_CHANNEL_EN_REG` 0x1282, `IBATT_CHANNEL_EN_BIT`
  = BIT(6), line 3392) and `qpnp-smb5.c:1659` answers battery `CURRENT_NOW` from the BMS
  (QG), and PMI632's dtsi says `qcom,ibat-use-qg-adc-5a`. The only IBAT
  source is the QG ADC at 0x4800, the one `current_now` already reads (patch 0194),
  so a second read of it proves nothing about the sign. The input side
  (`ICL_STATUS` 0x1107, `ICL_MAX_STATUS`) is a limit, not a measurement, and the
  charger node's `current_now` (2.16 A with a 500 mA limit) is not trusted.
- **What exists is the charger state, CHGR `STATUS_1` (0x1006), `st1` in the
  driver's `regs` line (`pmi632-charger/regs`), low 3 bits**: 0 inhibit,
  1 trickle, 2 pre, **3 full-on (constant current)**, **4 taper**,
  **5 terminate**, 6 pause, 7 disable. It is hardware state, independent of the
  gauge, and says whether the charger is sourcing current into the battery:
  3/4 yes (taper ends at the termination current, ~50 mA by `iterm`, see the
  second attended run), 5/6/7/0 no.
- **The separating test is a difference, not an absolute.** The battery current is
  charge current minus load in states 3/4 and minus load alone otherwise. Take
  the same load (screen off, no app change) and compare `current_now` in
  the two kinds of state:

  | Case | st1 | `current_now` while st1 3/4 vs st1 5/7 |
  |------|-----|----------------------------------------|
  | sign right, load above the taper current | 4 then 5 | negative in both, **higher by the taper current (about +50..+200 mA, falling to ~+50 mA at the end)** after 3/4 than after 5 |
  | sign right, load below the charge current | 3/4 | positive, and drops by the charge current when st1 goes to 5 |
  | sign inverted | 3/4 then 5 | **lower** in 3/4 than after 5 by the same amount |
  | no charger effect seen (gauge blind to the charge path) | 3/4 then 5 | no step at the 4 -> 5 change: charge current not in `current_now` at all |

  The termination at 97 % gives this step for free: c16911's run went
  taper -> terminate in ~75 s, so the step needs no discharge below 90 %. If
  st1 stays 3/4 the whole run (no termination, no step), use
  `charge_control off` (st1 7, input suspended) and `on` again in one run with
  the load held: the difference `current_now(on) - current_now(off)` is the
  charge current with its sign.
- **`charge-check.sh`** reads `regs` per sample (read-only), decodes `st1`
  and prints a `SIGN` line after the REASON line: PASS when the mean
  `current_now` in states 3/4 is more than 30 mA (`CHG_SIGN_MIN_UA`) above
  the mean in states 0/5/6/7 (or one 3/4 sample is positive), FAIL when it is
  more than 30 mA below, INCONCLUSIVE when the difference is small, only
  negative values were seen in 3/4 with nothing to compare, or `regs`/`st1`
  could not be read. It does not change the exit code: the sign is a
  question for #302, not the "Not charging below 4.2 V" verdict. Selftest
  cases `sign_*` cover each branch.
- Not yet run on the phone. Caveats: the load must not change between the
  two groups of samples (a screen-on or radio event moves it by 100 mA or
  more), the gauge's own resolution is a few mA but its average (S2) lags
  `current_now` (last ADC sample), and the 4 -> 5 step is only as large as the
  taper current at termination (~50 mA), so use 1 s samples
  (`charge-check.sh run <name> 120 1`).
- **Saved run data (backlog 734, #302)**: `charge-check.sh run` writes `verdict.txt` (REASON line, SIGN line, `VERDICT ...`) next to `charge.tsv`, and `charge.tsv` has two more columns, `st1` (CHGR STATUS_1 low 3 bits, `-` if unreadable) and `screen` (`mWakefulness` from `dumpsys power`, read once per sample). `charge-check.sh recompute <rundir>` reruns `chg_sign` over `charge.tsv` offline (honours `CHG_SIGN_MIN_N`/`CHG_SIGN_MIN_UA`). Selftest only; not yet run on the phone, and older runs (e.g. p1223q-1-chg2) have no `st1` column.


### Charging sign rule (backlog 699, desk, 2026-12-23)

Decision rule for "is `current_now` positive into the battery while charging" (#302), as `charge-check.sh run <name> 120 1` implements it (`chg_sign` and `chg_sign_core`, called from the run function and from `chg_recompute`). It does not use a cable-out baseline: the charge state `st1` (CHGR `STATUS_1`, from `regs`) splits the same run into charge samples (st1 3/4) and no-charge samples (st1 0/5/6/7), so the load stays the same. Inputs: screen off, one run, 1 s samples, `current_now` in uA per sample, `CHG_SIGN_MIN_UA` = 30000. Both groups present: delta = median(3/4) - median(0/5/6/7) (the mean is only printed, see "Median, not mean" below), and each group needs at least 10 samples (`CHG_SIGN_MIN_N`), else INCONCLUSIVE "too few no-charge samples (N)" (or "charge-state"). With only charge-state samples, PASS needs at least 10 positive ones, else INCONCLUSIVE. The verdict line ends with one parenthesis, `(baseline_ua=<no-charge mean> charge_ua=<charge mean> delta_ua=<mean delta> median_delta_ua=<median delta> asleep_only_median_delta_ua=<...>; the median decides, the rest is informational)`.
- **When the SIGN verdict is CONCLUSIVE** (backlog 790, #302; selftest cases `bias_*`, `min_*`): all of these at once. (1) Median `capacity` of the samples between 30 and 80 %. (2) At least 10 charge-state samples (st1 3/4) and at least 10 no-charge samples (st1 0/5/6/7); 9 in either group is INCONCLUSIVE whatever the currents are, and 10+10 is enough (`min_10_pass`). At 1.55 s per sample that is about 16 s of each state, so a 150 s run with a 40 s `charge_control off` window gives 70+26. (3) The medians differ by more than 30 mA (`CHG_SIGN_MIN_UA`): PASS above +30 mA, FAIL below -30 mA, INCONCLUSIVE in between. Sample count does not move the 30 mA bar: more samples only make the two medians steadier against the load noise (+-40 mA in the selftest). Bias: p1223q-2 showed a +7.6 mA mean shift (+15.6 mA median) between the two groups (a taper current at 95 %, or a load difference). Replayed through `recompute` with the same noisy load in both groups, a true charge current of +60 mA gives PASS (+67.6 mA), a true -60 mA FAIL (-52.4 mA), and a true 0 INCONCLUSIVE (+7.6 mA). So a bias of that size cannot make a verdict out of nothing; it can only tip a case whose true current lies within 7.6 mA of the bar: true +22 mA reads 29.6 mA (INCONCLUSIVE), +23 mA reads 30.6 mA (PASS); true -37 mA reads -29.4 mA (INCONCLUSIVE), -38 mA reads -30.4 mA (FAIL). Outside 22.4-37.6 mA of true current the verdict follows the true sign. A charge current that swings between +100 and -100 mA, or flips sign halfway through the run, lands near 0 and is INCONCLUSIVE.
- **State-of-charge window** (backlog 745): the rule is only read between `CHG_SIGN_SOC_MIN` and `CHG_SIGN_SOC_MAX` (default 30 and 80 %). The median `capacity` of the counted samples decides; outside it the line is `INCONCLUSIVE capacity N % outside window (taper current too small)`, before any delta is looked at. Reason: near full the charger tapers and the charge current drops under the gauge's resolution (p1223q-2, 95 %: +7.6 mA, INCONCLUSIVE for that reason, not a verdict on the sign). `recompute` applies it from the `capacity` column; an old `charge.tsv` without a readable capacity gets the note "capacity not recorded: window not checked". Recompute of `p1223q-2-chg` now prints the window INCONCLUSIVE. The next SIGN run (backlog 742) must start at 40-70 %.
- **Median, not mean** (backlog 757, 2026-12-23): the delta that decides is median(3/4) - median(0/5/6/7); the means stay in the line (`baseline_ua`, `charge_ua`, `delta_ua`) next to `median_delta_ua`, and `asleep_only_median_delta_ua` (only samples whose `screen` column is `Asleep`, informational, `-` if a group has none). Evidence, p1223q-2 (fixture `mainline/android/selftest-data/charge-p1223q-2.tsv`, 95 %): charge group 70 `Asleep` samples at mean -128.8 mA plus one `Dozing` sample at -317.5 mA, no-charge group 26 `Asleep`; mean delta +7.6 mA, median delta +15.6 mA, Asleep-only median delta +15.9 mA. (The backlog text said +16.6 mA: it took the lower middle sample of the 26; the script averages the two middle ones.) All three sit under the 30 mA threshold, so the verdict stays INCONCLUSIVE: the median does not rescue p1223q-2, it only shows the lone spike moved the mean by about 8 mA of the 16 and that the screen-off filter changes nothing (1 of 97 samples was not Asleep). A spike can also flip the sign of a mean (selftest `median_spike_pass`: 3 samples at -2 A turn a +100 mA step into a mean delta of -350 mA, FAIL by mean, PASS by median). The screen-off numbers stay informational because the old fake-battery selftests and runs without the screen column must give the same verdicts; the rule that the run is screen off remains an input. The 10-per-group rule and the 30-80 % window are unchanged; `recompute` uses the same code. The real test is still a run at 40-70 % (backlog 742): p1223q-2 at 95 % says nothing about the sign.
- **PASS**: median delta > +30 mA (or, with no no-charge sample, one 3/4 sample positive). The sign matches the ABI, patch 0194's negation is right for charging too, and the "unverified" remark in 0194/0215 can go.
- **FAIL**: median delta < -30 mA. The sign is inverted while charging (or the load changed: repeat once). The driver would need a charge-side sign fix, or the gauge sees the charge path differently.
- **INCONCLUSIVE**: |median delta| <= 30 mA (charge current under the gauge's resolution, or the load moved), only 3/4 samples that were never positive, no 3/4 sample, or `regs`/`st1` unreadable. No driver change either way; rerun until st1 reaches 5 (terminate) or switch `charge_control` off and on in one run.
- Observed: p1223o-6 predates st1 sampling, so `chg_sign` never ran on it: no st1 split recorded, sign unverified there (the run did pass through Full and Not charging, see the charging-side run above). #302 c17402 (chg2, 78 charge vs 2 no-charge samples): PASS, +74.5 mA, `current_now` itself still negative. That PASS rested on 2 samples; since backlog 712 the script would call it INCONCLUSIVE, so the next image should get a no-charge stretch of 10 or more samples before it counts as settled.
- Script check: `charge-check.sh` agrees with this rule (selftest `sign_*`, lines 402-424). Gaps closed by backlog 712: it prints the two means (`baseline_ua`, `charge_ua`) next to the delta and requires 10 samples per group, so 2 samples can no longer PASS (selftest `sign_two_nocharge_inconclusive`, `sign_nine_*`, `sign_ten_each_pass`). Backlog 699's cable-out baseline is not implemented: st1 replaces it.


**Level from OCV and software charge counting** (patch 0200, #302 step 2,
2026-12-21; kernel branch `qg-level-302` = 5f397b100 on `rear-cam-347`,
image `~/doha/mainline/android/p302s-t3600-enforcing-adbkey`, not run on the
phone yet). Own textbook code, nothing from `hvdcp_opti`:

- **Start**: QG's S7 power-on OCV (0x4870) through the driver's OCV table.
  S7 is only renewed at a cold power-on, so after a warm reboot it can be
  hours old: it is used only if it agrees within 10 points with VBAT (ADC5)
  corrected for the load, `vbat - ibat x 150 mOhm` (constant resistance, a
  guess from the ~80 mV sag at 0.5-1 A in comment 12221); otherwise that
  corrected VBAT is the start. S7 only at the first start of a boot.
- **Counting**: every 10 s (deferrable work) the S2 average current (0x4882)
  is integrated against the monotonic clock (trapezoid) and the design
  capacity, 4000 mAh (the profile's FCC is 3891-4128 mAh by temperature).
  `capacity` = count / 4000 mAh, `charge_counter` = the count in uAh.
- **Suspend** is not counted (the monotonic clock stops, and the work
  doesn't run). Two re-anchors correct it: at rest (|avg I| and |last I|
  below 20 mA for 30 polls = 5 min; since patch 0202 only on battery, no
  USB input) VBAT is the OCV and the count moves 1/8 of the way to it per poll; a
  new S3 good OCV (0x4874, taken by QG at rest after deep sleep; whether it
  ever changes on mainline is unknown) resets it, with a log line.
- **Table**: the existing 12-point table in the driver, 25 C column of the
  ATL profile `qg-batterydata-kd40-atl-4000mah.dtsi` (`pc-temp-v1-lut`;
  the SCUD profile is within ~2 mV). GPL-2.0 source, so it stays in the GPL
  driver, not in the BSD-3 dts. No temperature columns, no ESR table.
- Status Full sets 100 %. The 0 % rule (two reads below 3.2 V, 50 s apart)
  and the 1 % floor are unchanged. Without QG currents (QG_OK clear or frozen
  samples) the level went back to the plain VBAT estimate (patch 0200);
  since patch 0202 the count holds at 0 mA instead (see "Review fixes").
- Review risks from PR #345: `voltage_ocv` stays readable while the samples
  look frozen (it is a stored value), and the frozen check now runs every
  10 s (18 polls = 3 min) and also compares the FIFO count (0x480a bits 3:0).
- Still read only: no QG, hold, IRQ or SDAM write, nothing kept across
  boots. LineageOS's level after a mainline run is unaffected by this count.

**Fix and p302t result (2026-12-21, patch 0201, kernel 5f397b100 + one commit,
image `~/doha/mainline/android/p302t-t3600-enforcing-adbkey`, logs
`~/doha/mainline/logs/p302t/`):** raw 0x8000 in the S2 average V/I is "not
ready" (-EAGAIN), as are |I| > 4 A and avg V outside 2.5-4.6 V. Until a valid S2
sample exists the count does not start and the PON-vs-VBAT check does not run
(a running count skips the poll); the level is clamped to 0..100 in the
conversions, and the count was already clamped to the design capacity (and set
to it at status Full). Phone, cable in, LineageOS showed 100 % (4336 mV) before.
Probe still read avg 0x8000 at 2.4 s, then dmesg at 22.8 s: `coulomb counter
starts at 96 % (PON OCV 4338264 uV = 96 %, VBAT 4334364 uV at -11749 uA = 96 %)`
(S7 used), dumpsys level 96. Idle 5 min: 96 %, charge_counter 3839933 -> 3837449
uAh (96 % x 40000 = 3840000). CPU load 5 min (-460..-650 mA avg): 96 -> 95 %,
3837449 -> 3786749 uAh (-51 mAh, about 650 mA x 5 min = 54 mAh), VBAT fell to
4.03 V and recovered to 4.30 V with no jump of the level; 3 min rest: 95 %.
Status "Not charging" throughout, no `QG samples frozen`. Back on LineageOS:
99 %, no SIM, data off. Not tested: on battery (owner unplugs), other variants.

**Review fixes (2026-12-21, patch 0202, kernel `qg-level-302` + one commit,
image `~/doha/mainline/android/p302u-t3600-enforcing-adbkey`, not run on the
phone yet).** The points carried forward in #302 comment 12385:

1. *Frozen QG check trips on a quiet battery, level jumps to VBAT*: real.
   Unchanged samples are expected on a healthy gauge: below the S3 entry
   current QG leaves S2 and stops filling the FIFO (`qpnp-qg.txt`:
   `qcom,s3-entry-ibat-ua`, 3 FIFOs; doha downstream sets 15 mA entry,
   35 mA exit in `trinket-moto-common-overlay.dtsi`; a warm reboot from
   LineageOS keeps them). Fix: without QG currents (frozen, QG_OK clear,
   read error) the count *holds*: it goes on at 0 mA (right to within the
   35 mA exit current in S3), the level stays the count, log `coulomb
   counter holds (-61)` / `QG currents back`. Held polls count as rest, so
   on battery the rest re-anchor (point 2) pulls it gently towards VBAT if
   QG has really stopped (errs low: VBAT under load is below the OCV). The
   level falls back to plain VBAT only if the count never started.
2. *Rest re-anchor while charging*: real. Now only at rest on battery
   (status Discharging, i.e. no USB input, for the whole 5 min). With the
   cable in there is no re-anchor at all; Full still sets 100 %.
3. *Failed S3 read at start disables S3 re-anchors*: real. A later poll's
   first good S3 read becomes the reference.
4. *Gap after -EAGAIN*: real. A not-ready poll now integrates the last
   current over at most one period (10 s) and moves the time stamp. Normal
   polls are not capped: a deferrable work that runs late still integrates
   the S2 average over the real time (suspend stops the clock anyway).
5. *CURRENT_NOW/AVG -EAGAIN*: real, worse than thought. The power supply
   core leaves a property out of the uevent only for -ENODATA, -ENODEV and
   -EINVAL; any other error aborts the whole uevent
   (`power_supply_sysfs.c`, `add_prop_uevent`), so healthd missed the
   battery update. "Not ready" is now -ENODATA at the property boundary
   (still -EAGAIN inside the driver).

Phone test (p302u; steps 3-4 need the owner, hold a kernel wakelock first):
1. dmesg: one `coulomb counter starts at N %` line, N as in p302t; no
   `holds` line while the cable is in and idle, or if there is one, the
   level does not move at it and `QG currents back` follows under load.
2. Cable in, idle 5 min: `capacity` steady (no re-anchor with the cable
   in now); CPU load 5 min: falls as in p302t. `dumpsys battery` level
   follows the sysfs value at every change (uevents arrive).
3. Owner unplugs, 10-15 min screen on, then idle (screen off is fine, the
   wakelock holds): level falls with |current_avg|, no jump at unplug;
   after 5 min at |I| < 20 mA (if reached) at most a slow drift towards
   the VBAT level. Note any `holds` line and whether the level stayed.
4. Owner plugs back in: no jump at plug-in; status Charging or Not
   charging, the level only rises with the charge (if charging is off it
   stays flat).
5. Throughout: `current_now`/`current_avg` read a value or fail with "No
   data available", never "Resource temporarily unavailable".

**p302v result and start fix (2026-12-21, patch 0207, kernel `qg-level-302`
= 82dd7608a, not built yet).** p302u on battery with the owner passed (#302
comment 12469, logs `~/doha/mainline/logs/p302v/`): no jump at unplug or
re-plug, 85 -> 83 % one step at a time, uevents arrive, no EAGAIN. Two
findings:

- *After the re-plug `current_avg` stayed at -352783 uA for 70 s, then
  -44403 uA for 70 s, then 0, and the count fell 7.5 mAh*: not a bug. The
  S2 average (0x4882) is the mean of the last full FIFO (8 entries; it
  changed every ~82 s all through the run, e.g. at 177 s and 259 s) and
  only changes when the next FIFO is full. -44403 is 1/8 of -352783: the
  FIFO after the plug-in held one on-battery entry. Each average is
  integrated for about the length of its own FIFO, so the count lags the
  load by up to one FIFO period but the total is right: from 95 s to
  1031 s the count fell 75.0 mAh, the trapezoid integral of the 10 s
  `current_now` samples (LAST_ADC_I) 74.9 mAh, of `current_avg` 75.4 mAh.
  The 7.5 mAh after the plug-in was the discharge of the last ~80 s
  before it, counted late (the first ~50 s after the unplug were counted
  low the same way). Integrating 0 mA on USB, or holding while
  `current_now` and `current_avg` disagree, would drop that real charge.
  Downstream (`qpnp-qg.c`) does the same: it hands every FIFO sample to
  userspace at FIFO done, and on a USB change only rescales the SOC
  (`qg_input_status_update`), no FIFO restart. No code change; the driver
  comment now explains the lag.
- *Start took the VBAT estimate (85 %) over the PON OCV (96 %)*: a bug in
  the estimate. It paired ADC5 VBAT, one instant, with the S2 average
  current of the previous FIFO period. 23 s after boot the boot load (with
  the 500 mA input limit and charging off, the battery supplies the rest)
  pulled VBAT to 4.201 V while the S2 average said -10 mA (137 mV below
  the OCV is about 0.9 A at 150 mOhm, not 10 mA). QG read 4.339 V with no load at 2.6 s and ADC5 4.330 V
  at 95 s, so the PON OCV (4.338 V) was right. p302t passed the same check
  only because the boot load happened to be low at that instant. Fix
  (patch 0207): the estimate uses the S2 average *voltage* and current,
  which cover the same FIFO period (avg V - avg I x 150 mOhm). The start
  line now reads `coulomb counter starts at N % (PON OCV ... = P %, S2 avg
  ... uV at ... uA = E %, VBAT ... uV)`, ADC5 VBAT for comparison only.
  Downstream trusts S7 (or the shutdown SOC in SDAM) without any VBAT
  check; we keep the 10-point check because S7 is not renewed by a warm
  reboot. Still open: whether `fastboot boot` from LineageOS renews S7
  (it matched the no-load voltage in p302t and p302v, so it may be a cold
  PMIC start), and reading LineageOS's shutdown SOC from SDAM (read only)
  as a better start. 96 % against LineageOS's ~99 % is a table difference
  (25 C column, no Moto scaling), not the start rule.

Phone test (patch 0207, cable in is enough):
1. dmesg: `coulomb counter starts at N %` with N = the PON OCV's level
   (96-97 % after LineageOS at ~99-100 %); the S2 avg voltage within
   ~20 mV of the PON OCV with |avg I| small; note the VBAT value.
2. Under CPU load and after a re-plug: count as in p302v (the lag of one
   FIFO period remains by design).

**p302w result (2026-12-21, #302 comment 12644):** patch 0207 passed with
the cable in: start at the PON OCV's 97 % (S2 avg 5.8 mV from it), idle
steady, CPU load 97 -> 95 % in steps of 1, no `holds` line, no EAGAIN.

**Review-risk fixes (2026-12-22, patch 0208, kernel branch `qg-risk-302`
= 930233ed1 on `qg-level-302` merged with `s5kgm1-fixes-347`, out dir
`~/android/doha-mainline-kernel-out-302r`, no Android image built yet).**
The points of #302 comment 12650:

1. *Hold while charging*: real, but only while charging. Frozen samples
   while the charger supplies current are a fault (S3 needs a quiet
   battery); the count held flat and snapped to 100 % at Full. Now the
   count stops at once (`coulomb counter stops at N %: no QG current while
   charging, level from VBAT`) and restarts from the S2 estimate when QG
   currents come back. With the cable in and status Not charging (every
   Android build so far: charging is off) the hold stays: the input feeds
   the load, the battery is idle, and 0 mA is right. Not changed:
   `current_avg` after a re-plug. That stale average is the last
   on-battery FIFO counted late, not an error (p302v: count -75.0 mAh
   against -74.9 mAh from `current_now`); using `current_now` there would
   drop real discharge.
2. *Hold drift and hold time*: real. A hold now lasts at most 30 min of
   awake time (180 polls; suspend stops the clock). After that the count
   stops (`no QG current for 30 min`): an awake phone below the 15 mA S3
   entry current that long is unlikely, so QG has stopped. While held,
   the rest re-anchor on battery moves the count at most 5 points from
   where the hold began (an S3 reset moves that point).
3. *No start on a quiet boot*: real. If S2 has no valid sample after 60 s,
   the log says `coulomb counter start pending (-11): no valid S2 sample
   yet, level from VBAT`. After 5 min (first start of a boot only, not
   while charging) the count starts from ADC5 VBAT at 0 mA: a quiet
   battery's VBAT is its OCV. The start line then says `no S2 sample,
   VBAT ...`, with a 50 mV window for the PON OCV.
4. *PON fallback and stale S7*: real, both fixed by one rule. The PON OCV
   check was "within 10 points of the estimate". It is now a voltage
   window: 25 mV + |avg I| x 75 mOhm (half the 150 mOhm guess) around
   the estimate. At the top of the table 25 mV is about 2 points, so a
   stale S7 after a warm reboot with a few points used is rejected; under
   a burst load or high charge current the window widens, so a good S7
   isn't rejected over the resistance guess. In the flat middle of the
   table (3.80-3.86 V, about 4 mV per point) the window is still ~7
   points: a voltage can't tell more there. p302w (4.4 mV off at -10 mA,
   window 25.7 mV) would still take S7. The fallback "PON if there is no
   estimate" is not back: with point 3 there is always an estimate. A
   real warm-reboot check would need the PMIC's PON reason (another
   block, not read here).
5. *First S3 reference unchecked*: real. A reference must be 0 (no S3
   since power-on, so the next value is a real new S3) or a plausible
   voltage; anything else stays "no reference", at the start too.
6. *Trapezoid at hold entry and exit*: not fixed. At most 0.5 x I x 10 s
   per transition, 1.4 mAh (0.03 %) at 1 A.

healthd and -ENODATA (AOSP `system/core/healthd/BatteryMonitor.cpp` in
`~/android/doha-24.0-mainline`): the periodic update reads every field
with `tryGetIntField(...).value_or(0)`, so a failed read of `current_now`
or `current_avg` is 0 in `HealthInfo`. `getProperty()` (BatteryManager's
`getLongProperty`) returns NAME_NOT_FOUND, which Java shows as
`Long.MIN_VALUE` (not supported). The paths are found by `access()` at
start, so a read error at boot doesn't drop them. healthd doesn't read
`voltage_ocv`. So -ENODATA reads as "0 mA", which fits the hold.

Phone test (patch 0208; image still to build from the 302r out dir):
1. Cable in: start line as in p302w, now with `window N uV`; N at the
   PON OCV's level. Idle 5 min and CPU load 5 min as in p302w; no `stops`
   line.
2. Cable in, `dmesg | grep coulomb`: if a `start pending` line appears,
   note when the start came and from what (S2 or VBAT).
3. Warm reboot test, cable in: run a CPU load for 20-30 min on mainline
   (about 5-10 points used), then `adb reboot bootloader` and `fastboot
   boot` the same image again (a warm reset, so S7 should not be renewed;
   unverified, see "Still open" under p302v). If the PON OCV stayed the
   same, the start line should reject it (start at the S2 estimate, a few
   points below the PON level).
4. Owner unplugs, 10-15 min screen on (wakelock held), then re-plugs: as
   in p302v, no jump, no `stops` line.
5. Not testable on purpose: the charging stop (charging is off in
   Android) and the 30 min hold cap (needs a stopped QG). Check only that
   neither `stops` line appears in normal runs.

**p302x result (2026-12-22, patch 0208, cable in, no SIM; logs
`~/doha/mainline/logs/p302x/`, `p302x-check/`):** kernel-only image
`p302x-adbkey` (p302w's ramdisk, command line with timer 1800 s, 302r
`Image.gz` `3bc9a74e...` and DTB). LineageOS showed 100 % (4343 mV) before.
The unplug steps (4) were not run (need the owner).
- *Cold start (step 1), PASS:* `coulomb counter starts at 96 % (PON OCV
  4381862 uV = 100 %, S2 avg 4328532 uV at -23193 uA = 96 %, window 26739
  uV, VBAT 4334364 uV)`, 23.0 s after boot. The PON OCV is 53 mV above the
  S2 average, outside the 26.7 mV window, so it was rejected and the count
  started at the S2 estimate. Under the old 10-point rule it would have
  been 100 % vs 96 %, i.e. rejected too, so this shows the window works but
  not that it beats the old rule; p302w's good S7 was 4.4 mV off.
- *Idle 5 min and CPU load (steps 1-2), PASS:* 96 % steady for 5 min
  (`charge_counter` flat after the first 10 s). 8 busy loops (~650 mA,
  V 4.02-4.10 V): 96 -> 95 % at about 3 min, charge_counter 3837 -> 3797
  mAh, no jump, level stayed 95 % after the load. `dumpsys battery` level
  matched sysfs. No `holds`, `stops` or `start pending` line, no
  "Resource temporarily unavailable" in the cold boot's dmesg. (The load
  ran about 6 min; my own `pkill -f` also killed the on-phone logger, so
  the log ends at 22:22 and has a restart gap.)
- *check.sh (step 5), exit 1:* all PASS except `cameras` FAIL (`doha-camera:
  FAILED: the modules are for another kernel`: a kernel-only image keeps
  p302w's camera modules, built for the old kernel; not a battery issue)
  and SKIP wifi and modem_sim.
- *Warm reboot (`test-boot.sh restart`, /data kept), PASS:* the level fell
  to 92 % in the bootloader gap (load had ended, no charging). Start line:
  `start pending (-11): no valid S2 sample yet, level from VBAT` at 53.5 s,
  then `coulomb counter starts at 93 % (PON OCV 4293302 uV = 93 %, S2 avg
  4261966 uV at -81634 uA = 91 %, window 31122 uV, VBAT 4292322 uV)` at
  63.7 s. The first start thus shows the pending line works and the start
  came from S2 after about 10 s more. S7 was renewed by the reboot (PON
  OCV now 4293 mV, not the 4382 mV of the cold start), so it was no stale
  S7 to reject; the window accepted this fresh value (31 mV apart, limit
  31.1 mV: close to the edge). The stale-S7 case is still unverified.
- Not covered: unplug and re-plug, a 20-30 min load before the warm reboot
  (the load was ~6 min), charging stop, the 30 min hold cap.
- Full image `p302y-adbkey` (2026-12-22, `~/doha/mainline/android/p302y-adbkey`, timer 2400 s): built from `~/android/doha-mainline-kernel-out-302r`; boot.img kernel is that `Image.gz` (`3bc9a74e...`) plus the DTB, camera modules come from the same kernel (build.sh checks their build ID against vmlinux), so `cameras` should pass.
- Return: `doha_return.sh p302x-done` run from `adb shell` (not root) failed
  its writes (`wake_lock`, `/dev/kmsg` permission denied) and LineageOS came
  up hung on the boot animation over mainline's /data; `fastboot erase
  userdata` fixed it. LineageOS is back, no SIM, `device_provisioning_mobile_data
  0`, data off, no mobile network connected.

**p302z result (2026-12-22, patch 0208, full image `p302y-adbkey`, timer 2400 s, cable in, no SIM; logs `~/doha/mainline/logs/p302z/`):**
- *Cold start:* `coulomb counter starts at 97 % (PON OCV 4342740 uV = 97 %, S2 avg 4335928 uV at -11138 uA = 96 %, window 25835 uV, VBAT 4338060 uV)`, 22.8 s after boot. check.sh: all PASS including `cameras` (SKIP wifi, modem_sim; no SIM).
- *Load:* 8 busy loops for about 20 min (V 4.05-4.11 V, ~0.5 A), 10 s logger plus kernel wakelock, loops killed by PID. Level 97 -> 93 %, `charge_counter` 3879595 -> 3718402 uAh (161 mAh = 4 points), no `holds`, `stops` or `start pending` line before the restart. Restarted at once (`test-boot.sh restart`, /data kept), VBAT still recovering (4209 mV).
- *Restart start line:* `start pending (-11): no valid S2 sample yet` at 53.5 s, then `coulomb counter starts at 87 % (PON OCV 4228099 uV = 87 %, S2 avg 4209025 uV at -90637 uA = 87 %, window 31797 uV, VBAT 4235292 uV)` at 63.7 s. The PON OCV was accepted (S2 agrees). Level before the reboot 93 %, after 87 %: no jump up. The drop of 6 points comes from the relaxed voltage (OCV 4228 mV = 87 %) against a count that was 93 %, i.e. the count ran about 6 points high after the load (97 % start from a PON OCV taken at 4343 mV with the S2 average 7 mV lower, then 161 mAh counted).
- *Stale S7 not reproduced:* S7 was renewed by the reboot again (PON OCV 4228 mV, was 4343 mV at the cold start), so the window check had no stale value to reject. Whether a warm reset keeps S7 is still unverified.
- Return: `adb root`, `doha_return.sh p302z-done`: pstore shows the `doha_return` lines (wiped userdata), LineageOS booted, no SIM, `device_provisioning_mobile_data 0`, data off, no mobile network connected (rmnet_data0 has only a link-local address).

**Level saved across a reboot (2026-12-22, patch 0215, kernel branch
`qg-warm-302` = `qg-risk-302` + 4573022f9; Android: `doha_battery.sh`; not
built, not run).** The problem in p302z: 93 % before the restart, 87 % after.
The start took the PON OCV (4228 mV) about a minute after 20 min at ~0.5 A,
and the S2 average (4209 mV at -91 mA, estimate 4223 mV) and VBAT (4235 mV)
agreed with it. The count was probably right (161 mAh = 4 points for 97 ->
93 %; #302 comment 12701): the load's sag at its start was 246 mV within
10 s (4334 -> 4087 mV at 527 mA), but at its end only ~125 mV came back in
the first ~30 s (4100 mV loaded -> 4228 mV PON -> 4233 mV at 2.4 s), so
~60 mV of slow polarization was still in the voltage. 93 % is 4297 mV in the
table: 69 mV above the PON OCV.

Options without the owner (SDAM, option (a), is out):
- *(b) Trust the PON OCV less when the cell may be unrelaxed.* Rejected as the
  main fix: nothing the driver sees at the start shows it. The S2 current at
  the start was 91 mA (boot load, not the load before the reboot), and PON
  OCV, S2 and VBAT agreed. The PMIC's PON reason is readable read-only from
  this driver (PMI632's PON block at SID 2, 0x800: subtype 0x05, PON reason
  0xc0, warm reset reason 0xc2 on gen2, from downstream `qpnp-power-on.c`), but
  "warm" is the wrong question: a warm reset after an idle hour is relaxed,
  and a power-off and on right after a load is a cold boot. A "start pending
  until rest" would hold an unknown level for minutes to hours (an awake
  Android rarely gets below the 20 mA rest current), and an IR/relaxation
  correction has no model to stand on: the effective resistance differs
  between the start and end of the same load (~460 vs ~250 mOhm here) and
  depends on load history, and guessing up is the unsafe direction. Patch
  0215 still logs the PMI632 PON reason at probe (`PMI632 PON (log only):
  ...`), to learn whether a warm reset renews S7 (still open).
- *(c) Keep the level in user space.* Chosen. It is downstream's own method
  (shutdown SOC in SDAM, used if the phone was off < 1800 s, doha's
  `qcom,ignore-shutdown-soc-secs`, with no level check at all), with /data
  instead of SDAM. The mainline image already does this for the clock
  (`doha_rtc.sh`, #201), so the pieces exist: an `on shutdown` exec, a
  post-fs-data restore (~16 s, before the count starts at 23-64 s), and the
  PM6125 RTC count (`since_epoch`), which runs while the phone is off and so
  gives the saved level's age.

How it works:
- Kernel: new charger attribute `cc_saved`
  (`/sys/class/power_supply/pmi632-charger/cc_saved`). Read: the count in uAh
  (with any saved level still being moved to), or `none`. Write `<uAh> <age
  s>`, once per boot. Taken only if: at most 1800 s old, written within 600 s
  of boot, the count is still the boot's first one (no stop, no S3 reset),
  and the saved level's OCV is within 120 mV and 10 points of the voltage the
  start used (p302z: 69 mV, 6 points). The count then moves from the start
  value towards it by at most 1 point per 10 s poll (no jump); what was
  counted since the start stays counted. A new S3 OCV or a stop drops it.
  Log lines: `coulomb counter: saved level N % (A s old) taken|rejected|
  ignored: ...`, and `coulomb counter at stop: N %` on shutdown (in pstore).
- Android: `doha_battery.sh save` on shutdown (after `doha_rtc.sh save`)
  writes `<uAh> <RTC s>` to `/data/vendor/doha_battery/level`;
  `doha_battery.sh restore` at post-fs-data deletes the file first (one use, so
  a crash later can't bring an old level back), drops it if the RTC went
  backwards (PMIC lost power), and writes `<uAh> <age>` to `cc_saved`. Own
  SELinux domain `doha_battery`: `cc_saved` (own label `sysfs_doha_cc`), the
  battery and RTC sysfs files read-only, its own directory, `/dev/kmsg`.
- Review fixes (2026-12-22, #302; host-tested the script, kernel not built):
  the driver re-checks the boot age when it uses the level (the first start
  can come late), logs once when it drops it, parses the write with
  `kstrtoll`/`kstrtoint` (input under 48 bytes, no overflow, negatives or
  trailing junk), and counts any write, even a bad one, as the boot's one
  write. The file now holds `<uAh> <RTC s> <boot id>`; `restore` also refuses
  a file older than 1800 s or from the same boot. Charger mode and recovery
  never reach post-fs-data, so a file saved before them survives to a later
  boot: the age limits make that harmless; no charger-mode action removes it
  (init.doha.rc has none, and /data is normally not mounted there).

Tests of the saved level (2026-12-22, #302). Script side, on the host:
`sh mainline/tests/doha_battery-test.sh` (fake sysfs tree in a temp dir, the
script's `DOHA_*` path overrides; 33 checks: corrupt, empty or old-format file,
RTC backwards or missing, other/same boot id, age 0/1800/1801 s, low SOC, 0,
full, negative and huge counts, missing `cc_saved`/RTC node, the file used
once). The low/full/huge values only prove the script passes them on: the
driver judges them. Kernel side can't run on the host (needs the driver and
the phone), so these are the rules of 0215/0216 as a table to check against
the phone logs, and against the code on review. The write handler and the
check are also run on the host (backlog 150): `bash mainline/tests/run-host-tests.sh` (all host selftests: docs/mainline/README.md)
builds `mainline/tests/qg-saved-level-test.c` (the driver code copied
unchanged from kernel branch `qg-latch-302`, i.e. 0215/0216 plus 0224's
first-minute rule and 0225's latch, kernel helpers stubbed after `lib/kstrtox.c`; 33834 checks,
most of them a sweep, one or more per row below plus edge cases); it agrees
with this table on every row. It needs 0224, so it lands after PR #487.

| Input to `cc_saved` / state | Result | Log line (`coulomb counter: ...`) |
|---|---|---|
| second write in a boot (any content) | `-EBUSY` | none |
| first write, 48 bytes or more | `-EINVAL`, counts as the write | none |
| no space, `kstrtoll`/`kstrtoint` fail (`12a 5`, `1 2x`, `1 2 3`), negative uAh or age | `-EINVAL`, counts as the write | none |
| uAh above `BAT_DESIGN_UAH` | `-EINVAL` | none |
| age 1800 | accepted | decided at the start |
| age 1801 | `-ESTALE` | `ignored: older than 1800 s` |
| accepted, boot age > 600 s when used (write or first start) | dropped | `dropped: used later than 600 s after boot` |
| accepted, count already restarted or reset by S3 | ignored | `ignored: the count was restarted or reset by S3` |
| accepted, OCV differs > 120 mV or > 10 points from the start | rejected | `rejected: ...` |
| accepted, within both | taken, moves 1 point per 10 s poll | `taken: ...` |
| read, count valid / not | uAh (plus the move still to do) / `none` | none |

Limits: only an orderly shutdown or reboot saves (a crash or the hardware
watchdog falls back to the PON OCV, as now). A normal reboot also carries the
count's own error over instead of re-anchoring to the OCV (same as stock);
rest and S3 re-anchors still correct it. Charged while off (< 30 min): the
saved level is low, the safe side, and the window bounds it. Temperature
isn't checked (downstream only checks it below 0 degC).

Phone test (patch 0215; needs a kernel from `qg-warm-302` and an image with
`doha_battery.sh` and the sepolicy above; cable in, no SIM, as p302z):
1. Cold boot: `dmesg | grep -E "PMI632 PON|coulomb|doha_battery"`. Expect
   `PMI632 PON (log only): ... cold boot`, `doha_battery: no saved level` (first
   boot after a wipe), the start line as in p302z. `cat
   /sys/class/power_supply/pmi632-charger/cc_saved` = `charge_counter`.
   No `avc: denied` for `doha_battery` or `cc_saved` (`dmesg | grep doha_batt`).
2. Repeat p302z: 8 busy loops for 20 min with the 10 s logger and a kernel
   wakelock, kill the loops by PID, at once `test-boot.sh restart`. Before the
   restart note the level and `charge_counter`.
3. After the restart: pstore (`/sys/fs/pstore/console-ramoops-0`) shows
   `coulomb counter at stop: N %` and `doha_battery: saved ... uAh`. The new
   boot shows `PMI632 PON (log only): ... warm|cold boot` (note which, and
   whether the PON OCV changed from step 1), `doha_battery: gave the driver
   ... uAh, A s old` (A about the restart time), then the start line and
   `coulomb counter: saved level 93 % (... s old) taken: start 87 % ...`. Pass:
   the level climbs from the start to within 1 point of the level before the
   restart in steps of 1 per 10 s (logger), no jump of more than 1, and
   `/data/vendor/doha_battery/level` is gone.
4. Then rest the phone (screen off, wakelock held, cable in so status stays
   Not charging; or unplugged if the owner is there) 30+ min and read VBAT at 0
   mA: a relaxed VBAT near the restored level's OCV (93 % = 4297 mV, minus what
   the rest used) confirms the count was right and the PON OCV was low; one
   near 4228 mV would mean the count ran high and the window should shrink.
5. Negative checks: `echo "3000000 4000" > cc_saved` as root on a running boot
   gives `-EBUSY` (already written) or, on a boot without a saved level, the
   `ignored: older than 1800 s` line. A `none` read (count stopped) saves no
   file.

**The first minute after a restart (2026-12-22, design read, #302; nothing
built or run).** p1222e row 15 (`docs/mainline/P1222E-PLAN.md:423`) found two
gaps in the saved level: a restart before the count has started (about 64 s
after a warm restart: `start pending` at 53.5 s, start at 63.7 s in p302x and
p302z) loses the saved level, and for the first ~60 s of each boot Android
shows 89-91 % from VBAT before the count takes over at 95 %. Line numbers below
are the kernel tree `~/android/doha-mainline-kernel` at 8ab6cd544 (branch
`p1223b`, which carries 0215/0216), file
`drivers/power/supply/qcom_pmi632_charger.c`, and master's
`mainline/android/device/motorola/amogus_doha_mainline/rootdir/doha_battery.sh`.

Why the save is lost. The kernel doesn't overwrite it; user space deletes it:
1. Boot 2, post-fs-data (~16 s): `doha_battery.sh restore` deletes the file
   first (`doha_battery.sh:67`, one use) and writes `<uAh> <age>` to
   `cc_saved`. The driver keeps it in `cc_saved_nah` (`:1805`) for the first
   start (`pmi632_cc_saved_check()` from `pmi632_cc_start()`, `:1545`).
2. Restart at, say, 40 s: the count hasn't started (`cc_valid` false; the start
   waits for a valid S2 sample, `:1600`), so `cc_saved_show()` returns `none`
   (`:1764`) although a saved level is waiting.
3. `doha_battery.sh save` reads `none`, removes the file and logs `no level to
   save (none)` (`doha_battery.sh:45-50`). Boot 3 has nothing to restore and
   starts from the PON OCV/S2 estimate, the p302z case the save was made for.
A second, smaller hole: a shutdown before boot 2's post-fs-data (no restore
yet) also reads `none` and deletes a file that was still good.

Where the 89-91 % comes from. Until the first start, `pmi632_bat_capacity()`
returns the VBAT table level (`:1838`); `charge_counter` follows it (`:1906`).
VBAT under the boot load reads ~4-6 points low. The restore writes before the
health HAL starts (AOSP `init.rc:586` post-fs-data, `:598` boot, `:1263`
`class_start hal`), so the saved level is already in the driver when Android
reads its first level; it just isn't reported.

Options:
- **A. Keep a waiting saved level across the restart (fixes the loss).**
  Kernel: `cc_saved_show()` returns `pending <uAh> <age s>` while
  `cc_saved_nah >= 0` and no count has started, with age = the written age +
  `ktime_get_boottime_seconds()`. Script `save`: on `pending`, store `<uAh>
  <RTC now - age> <boot id>`, so the file keeps the level's real age and
  `restore` needs no change; on `none`, keep a file whose boot id isn't this
  boot's (restore never ran) instead of deleting it. Bounds: the age only grows
  across restarts, so the 1800 s limit (`CC_SAVED_MAX_AGE_S`, `:404`)
  still ends a chain of quick restarts, and the driver's own 600 s boot limit
  and window checks still run at the start. Risk: low; one new read format
  (the script and `doha_battery-test.sh` need cases for it); a level from a
  boot whose count never started is handed on unjudged, but the next boot's
  start judges it like any other. No PMIC write.
- **B. Report the waiting saved level as `capacity` until the count starts
  (fixes the 89-91 %).** In `pmi632_bat_capacity()` (`:1820`), when
  `!cc_valid && !cc_started && cc_saved_nah >= 0`, boot age <= 600 s, VBAT
  above `VBAT_EMPTY_UV`, and the saved level is within `CC_SAVED_TOL_PCT` (10
  points) of the VBAT level: return the saved level (and its uAh as
  `charge_counter`). The start then judges it as now (`:1458`): taken, the
  count moves to it at 1 point per poll from the start value, so the shown
  level would dip to the start value and climb back; to avoid that dip, the
  taken case applies the whole difference at once when the shown level was
  already the saved one (no visible step). Rejected or dropped: the level steps to the start
  value once, by about 10 points (up to ~20: the gate is against VBAT, not the start value), the same size of step Android sees today
  from VBAT to the count, in the other direction. Risk: the shown level is
  unjudged for up to a minute; the 10-point VBAT gate keeps a wild value out,
  and empty handling (`VBAT_EMPTY_UV`) still wins. No PMIC write.
- **C. `capacity_level` = `Unknown` until the count starts.** Rejected.
  Nothing in SystemUI shows it, and once the battery has `capacity_level`
  healthd reports it and `BatteryService.shouldShutdownLocked()`
  (`frameworks/base/.../BatteryService.java:644-646`) shuts down only on
  `Critical` and ignores level 0, so the driver would also have to own the
  empty shutdown. Gains nothing on screen, moves the shutdown decision.
- **D. Withhold `capacity` (error) until valid.** Rejected, unsafe. healthd
  keeps a last good level only for a short while and otherwise reports 0
  (`system/core/healthd/BatteryMonitor.cpp:445-468`); at boot there is none,
  so Android would show 0 %, and with `config_shutdownIfNoPower` on (release
  builds; only keyed test builds turn it off) and status Discharging it shuts
  down (`BatteryService.java:651-665`). The driver's rule "never 0 from a
  read we don't trust" (comment above `:1820`) exists for this.
- **E. IR-compensate the VBAT level.** Rejected: no current until S2 fills
  (that is why the start waits), and #302's effective resistance ranged 250 to
  460 mOhm.
- SDAM (downstream's place for the shutdown SOC) stays out: a PMIC write that
  needs the owner. A and B don't touch the PMIC.

Recommendation: A and B together, as one patch (show format, a pending
branch in `pmi632_bat_capacity()`, no gradual move when the saved level was
already shown) and
the two `doha_battery.sh` changes, with new rows in `doha_battery-test.sh` and
`qg-saved-level-test.c`. A alone fixes the loss; B alone would still lose the
level on an early restart. Phone test: as p1222e row 15, but restart at ~30 s
(before `start pending`): expect `doha_battery: saved ... uAh` in pstore from
the pending read, the next boot's `taken` line, and `dumpsys battery` at the
saved level from its first sample with no dip below it.

**A and B implemented (2026-12-22, patch 0224 on top of 0215/0216, kernel
branch `qg-firstmin-302` = `p1223b` + 0224; ran on hardware as p1223d-1, #302: saved level survives a restart inside the first minute, 97 % throughout, one 85 % sample at 42 s).** `cc_saved` reads
`pending <uAh> <age s>` while a written level waits for the first start (age
= written age + boottime since the write, so it doesn't count the boot before
post-fs-data twice). Until the start, `capacity` reports that level and
`charge_counter` its charge when within 10 points of the VBAT level and within
600 s of boot (`pmi632_cc_pending_pct()`; "within 10 points" is of the VBAT level, not of the start value (PON OCV or S2 estimate), so a rejected or dropped level steps once by up to ~20 points, not 10; low-battery warnings at 15 % and 5 % can come up to 10 points late for at most 600 s after boot; `CHARGE_COUNTER` now calls `pmi632_bat_capacity()` also when `cc_valid`, an extra VBAT read, harmless); a start that takes a level which
was shown moves the count to it at once (log `already shown, applied at
once`), otherwise one point per poll as before. `doha_battery.sh save` stores
a pending level as `<uAh> <RTC now - age> <boot id>` (dropped when older than
1800 s or older than the RTC count), and without a level (`none`, unreadable)
keeps a file whose boot id isn't this boot's. `doha_battery-test.sh`: 50
cases, 17 new. `qg-saved-level-test.c` (branch `qg-warm-302`, not on master)
has no rows for it yet. Phone test as above.

**The shown level is latched (2026-12-22, patch 0225, kernel branch `qg-latch-302` = 0224 + 1 commit; compile-checked with W=1, host-tested; ran on hardware as p1223f-1: 3 restarts, 96 % min = max over the first 120 s; #302 comment 14613).** p1223d showed 97 % -> 85 % -> 97 % in the first minute: 4.200063 V is 85 % on the table and |97 - 85| = 12 > 10, so one sag under load dropped the saved level for a read, and had that been the last read before the start the level would have stepped. `pmi632_cc_pending_pct()` now skips the 10-point test once `cc_saved_shown` is set. The first read still tests the window; the empty-VBAT branch clears the flag; the 600 s and age limits and the start's judgement against `cc_start_pct` are unchanged. No PMIC or SDAM writes. The cost: once latched, a real drop in VBAT stays hidden until the coulomb count starts or the 600 s limit runs out, so Android's 15 % and critical warnings can come that much later; the empty-VBAT branch (below 3.2 V for 50 s reports 0) is not affected.

**Hold and restart made robust (2026-12-22, patch 0216, kernel branch
`qg-warm-302` = 0215 + 27836733d; not built, not run).** The four risks the
review of 0208 left (#302 comment 12803). The `cc_saved` logic of 0215 is
unchanged.

| Change | Before | Now | Test that shows it |
|---|---|---|---|
| Hold flapping | The hold, its 30 min cap and its drift base reset on every hold/no-hold switch: a QG with a valid S2 sample now and then never hit the cap, and the drift base moved each time | The hold ends only after `CC_HOLD_CLEAR_POLLS` = 9 valid polls in a row (more than one 80 s FIFO period). Valid polls in between are counted with their own current but keep the hold's start time and drift base. `-EAGAIN` (not ready) neither starts nor ends a hold and doesn't break the run of valid polls | A, C |
| Quiet-boot VBAT start | From VBAT at 0 mA unless Charging, so also with the cable in and Not charging or Full (VBAT above the OCV, start high) | Only when Discharging; otherwise the start stays pending (level from VBAT, as before the start) | B |
| Stop/restart while charging | Each stop re-anchored to the S2 estimate on the next valid poll, and logged two lines | A count anchored (start or S3 reset) less than `CC_REANCHOR_MS` = 10 min before, by boottime (a long sleep makes it older), resumes where it stopped (`coulomb counter resumes at N %: anchored S s ago`), the gap integrated from the last current like any poll (at most 10 min of it). Older: a new start from the S2 estimate. The stop, resume, `holds` and `QG currents back` lines share one ratelimit, 6 per 10 min (the kernel then logs `pmi632_cc_update: N callbacks suppressed`) | C |
| 30 min cap | 180 polls, which drifts when the work is delayed | 30 min of the monotonic clock the count integrates with: suspend doesn't count (QG in S3 during suspend is the healthy case). Stop line now `no QG current for 30 min awake` | A |

Tests (need a kernel from `qg-warm-302` and a 0216 image; cable in, no SIM):
- **A. Hold and cap.** Status Not charging or on battery (owner unplugs),
  kernel wakelock held, screen off, so QG reaches S3 and freezes. Expect one
  `coulomb counter holds (-61)` line per hold, `QG currents back` only after
  9 valid polls in a row (logger: `current_avg` valid for 90 s), and if no
  9-poll run comes, `stops at N %: no QG current for 30 min awake` 30 min
  (dmesg time, which also skips suspend) after the `holds` line, whatever
  single valid samples came in between. While held the level moves at most 5
  points from where the hold began.
- **B. Quiet-boot start.** Boot with the cable in at Full or Not charging and
  no load: if S2 stays empty, `start pending` at about 60 s and no `starts at
  ... no S2 sample, VBAT` line while the cable is in; after an unplug (owner)
  the VBAT start comes 30 polls after boot at the earliest, on the next poll
  once Discharging. A valid S2 sample still starts it at once.
- **C. Charging flap.** Only if QG drops out while charging (never seen so
  far; grep any long charging run's dmesg): `stops at N %: no QG current while
  charging`, then `resumes at N %` within 10 min of the start or S3 reset,
  not a new `starts at` line; at most 6 of these lines per 10 min. A new
  `starts at` comes only from a stop more than 10 min after the last anchor.

**p302s result (2026-12-21, FAILED at step 1, logs `~/doha/mainline/logs/p302s/run/`):**
LineageOS showed 100 % (4343 mV) before the run. At probe (2.4 s after boot)
QG's average registers read 0x8000 (invalid, S2 not ready yet): the driver
took them as avg V 6377865 uV and avg I -5000003 uA, so the start check
"S7 within 10 points of corrected VBAT" failed (VBAT corrected by a bogus
5 A = 4 %, S7 PON OCV 4343519 uV = 97 %) and the count started at 4 %
(`coulomb counter starts at 4 %`), dumpsys level 5. Idle then drifted 5 -> 4
with charge_counter 181369 -> 178693 uAh (4 % x 40000 = consistent with the
wrong start); no `QG samples frozen`. Steps 2-3 not meaningful. Fix: treat
raw 0x8000 as invalid (do not start the count, or use ibat 0) until the S2
average is valid, and keep S7 when VBAT is only unverified. Phone back on
LineageOS: 100 %, no SIM, data off.

Phone test (p302s; the unplug steps need the owner, who pulls and puts back
the cable; hold a kernel wakelock first, see p302r):
1. dmesg: one `coulomb counter starts at N %` line with the PON OCV and VBAT
   values; N within ~5 points of LineageOS's level just before the reboot.
   Note whether it was a cold boot (S7 used) or the VBAT fallback.
2. Cable in, idle: `capacity` steady; after 5 min at rest it drifts at most
   a few points towards the VBAT table level. `charge_counter` = capacity x
   40000 uAh within 1 %.
3. CPU load 5 min (8 busy loops): `capacity` falls smoothly by about
   |current_avg| x 5 min / 4000 mAh (~1-2 points at -700 mA), no jump back
   when the load stops (the old VBAT level jumped by ~10).
4. Owner unplugs, 10-15 min screen on: same check on battery; `dumpsys
   battery` level follows (healthd uevents, patch 0193). Owner plugs back in.
5. Scale check, if a known load is found: the count's drop over a long run
   against LineageOS's level after it (coarse, LineageOS learns capacity).
6. No `QG samples frozen` line; `voltage_ocv` readable all the time.

Never written: QG hold bits (0x4841/0x4842), the state trigger 0x4840, config
0x4843-0x4868, QG IRQ enable/clear (no QG interrupt is requested) and SDAM.
16-bit values are read as one SPMI transfer without hold; two reads must agree
within 2 LSB, else a third is used. So LineageOS finds QG as it left it; its
level may jump after a long mainline run, as it can't know the charge used.

Hardware check (read only, unattended):
`~/doha/mainline/logs/p302q/tools/qg-check.sh` (not in the repo) (QG dump 0x4800-0x48ff before
and after, every 10 s for 15 min: raw and scaled QG V/I, ADC5 vbat, the
supply properties; 3 min idle, then CPU load). Pass: TYPE 0x0D, QG_OK 1,
LAST_ADC_V within 20 mV of ADC5 vbat and changing, idle -100..-600 mA on battery (with the cable in and charging off it reads 0, see p302q/p302r) and a
larger negative step under load, only data registers changed between the
dumps.

**Temporary:** keyed test builds never shut down for an empty battery
(`config_shutdownIfNoPower` false, in the device folder
`overlay-temp-302-no-battery-shutdown`, added by `device-test.mk`). Remove
both once the level has been compared with LineageOS's. Until then a test
phone that runs empty goes down hard.

**To switch charging on** (attended only; not tested in Android):

1. Build with `qcom_pmi632_charger.allow_control=1` added to `CMDLINE_EXTRA`
   (both `mainline/build.sh` and `mainline/android/build.sh` take it). The
   parameter is read-only at run time. Test init: `chg_test()` passes it when
   it loads the module, so the `doha.chgon` images work as before.
2. Battery below 4.3 V (LineageOS fills it to 4.4 V; "on" is refused above
   4.3 V), 2 to 58 C.
3. As root: `echo on > /sys/class/power_supply/pmi632-charger/charge_control`,
   then read it back. `echo off` stops it and also suspends the USB input.

`allow_control=1` is what lets the `charge_control` file take writes: without
it the driver leaves charging to the PMIC ("hands-off") and `echo on` fails
with EPERM (patch 0144; the parameter is `module_param(..., 0444)`), and it
can't be set at run time. `charge-check.sh` reports
INCONCLUSIVE (not PASS) when the battery is above 4.3 V and `charge_control`
isn't `on`: the driver refuses `on` there, so a "Not charging" at that voltage
says nothing about charging (backlog 322: the run on 2026-12-22, 93 % at
4.327 V without `allow_control=1`, had passed). To get below the limit, use
the phone unplugged for 10-15 min (screen on, a few apps) until the battery
is under 4.25 V (about 90 %), then plug in and run the check again. The
fixture `mainline/android/tests/fixtures/charge/p1223c-2-charge.tsv` is that
run; the selftest feeds it back.

`charge-check.sh` also reports FAIL "charge does not stop" when each of the last 3
samples (2 if only 2 were read; with 1, that one, and the line says so) is
status `Charging` with `charge_control` on, above 4.3 V and with
`current_now` above +50 mA. An unreadable `current_now` where the rule needs
it gives INCONCLUSIVE with a reason, not PASS. The synthetic fixtures `synthetic-*.tsv` next to
the real one (charging below the limit, Full at termination, no stop above
the limit) are hand-made, not hardware data; the selftest feeds them back.

Nothing does step 3 by itself, after a boot or after a fault. Open before it
can be left on: in suspend the monitor sleeps, so the watchdog isn't petted
and charging stops after about 2 minutes while `charge_control` still says
"on" (whether it restarts after resume is untested). Termination and recharge
at 4.2 V have never been run. The limit stays 4.2 V (owner, 2026-12-17),
about 85 % on this scale.

To leave the driver out of a boot: `initcall_blacklist=pmi632_chg_driver_init`.

## healthd's "not found" battery attributes (#302, 2026-12-22, desk research, no phone)

Source: `~/doha/mainline/logs/p1223f-1/dmesg-b1.txt` (same lines in the other
boots there). healthd (`system/core/healthd/BatteryMonitor.cpp`, android-24.0
tree) looks each file up once at start under
`/sys/class/power_supply/pmi632-battery/` and logs a warning for every
missing one. Missing files make healthd report 0 (or "unsupported") for that
field and nothing else: no crash, no retry. What `pmi632-battery` exposes
today (patches 0055, 0194 and later): `present`, `status`, `health`,
`technology`, `voltage_now`, `voltage_ocv`, `voltage_max_design`,
`current_now`, `current_avg`, `charge_counter`, `charge_full_design`
(4000 mAh), `capacity`, `temp`. Patches 0193, 0202, 0207, 0208, 0224 and 0225
add no properties; they change what `capacity` and `charge_counter` report
and when `power_supply_changed()` is sent.

| healthd name | file it reads | exposed? | class | notes |
|---|---|---|---|---|
| BatteryFullChargePath | `charge_full` | since 0293 (2026-12-30) | (a) | the driver already divides by a fixed 4000 mAh (`charge_full_design`); downstream returns the learnt or nominal capacity (`qpnp-qg.c:2129`) |
| BatteryCycleCountPath | `cycle_count` | no | (a) | downstream keeps 8 buckets in QG's SDAM (`qg_restore_cycle_count`); mainline never reads or writes SDAM, so no count survives |
| batteryCapacityLevelPath | `capacity_level` | no | (a) | derivable from `capacity` and `status` (Critical/Low/Normal/High/Full), no new data |
| batteryChargeTimeToFullNowPath | `time_to_full_now` | no | (a) | downstream gets it from QG; mainline doesn't charge today, and with no charge current there is nothing to estimate from |
| batteryVoltageMinDesignPath | `voltage_min_design` | no | (a) | 3.2 V, the stock cut-off the driver already uses for its 0 % rule; static |
| batteryStateOfHealthPath | `state_of_health` (or `health_index`) | no | (b) | needs QG's capacity learning (`qg-soc.c`, `fg-alg.c`), not ported |
| batteryHealthStatusPath | `health_status` | no | (b) | Pixel/AOSP battery-health HAL attribute; downstream doha has no such file either |
| batteryManufacturingDatePath | `manufacturing_date` | no | (b) | Pixel (Maxim fuel gauge) only; doha's cell reports no date |
| batteryFirstUsageDatePath | `first_usage_date` | no | (b) | same |
| batterySerialPath | `serial_number` | no | (b) | downstream tells the two cell suppliers (ATL, SCUD) apart by a `serialnum` string in the profile match, not through a readable serial; no source in the PMIC that we read |
| batteryManufacturerPath | `manufacturer` | no | (b) | would need that ATL/SCUD match; not ported, so unknown. Never guess one |
| batteryModelNamePath | `model_name` | no | (b) | same |
| chargingStatePath | `charging_state` | no | (c) | Pixel adaptive-charging state; optional in AOSP |
| chargingPolicyPath | `charging_policy` | no | (c) | Pixel charge-limit policy, writable by Settings if present; optional |
| `/sys/devices/platform/*gcdd/system_dev_stat` | (glob, -3 = no match) | no | (c) | Qualcomm thermal/dev-status log device that LineageOS's healthd writes the temperature to; no such device on mainline, harmless |

Counts: (a) 5, (b) 7, (c) 3 (15 lines in total).

**What the user sees.** `BatteryManager` and `dumpsys battery`/`dumpsys
batterystats` show cycle count 0, no full-charge value, no state of health
and no serial or dates; `EXTRA_LEVEL`, voltage, temperature, current and
charge counter are fine. Settings' battery pages that need a cycle count or
health value (Android's "Battery health"/"Battery information" entries)
either hide the row or show it empty; not checked on the phone. Charge time
remaining is only an estimate Android makes itself from the discharge
history. None of the (b) and (c) rows affects level, charging status or
shutdown at low battery.

**Worth adding, in order** (cheap, real data only; nothing faked, nothing
written to the PMIC; no patch yet):

1. `capacity_level` only, one small patch to `qcom_pmi632_charger.c`.
   Not `charge_full`: we don't learn the capacity, and Android derives
   battery health from `charge_full / charge_full_design`, so exporting
   the design constant as `charge_full` would show a permanent 100 %
   health, a made-up value. Export `charge_full` only once the driver has
   a learnt capacity (as downstream `qpnp-qg.c` does). `capacity_level` maps `capacity` to
   `POWER_SUPPLY_CAPACITY_LEVEL_*` with the usual thresholds (<=5 critical,
   <=15 low, 100 full when the status says so, else normal; "unknown" when
   there is no level). Add both to `pmi632_battery_props`, handle them in
   `get_property`. A change of level already triggers
   `power_supply_changed()` (0193). Check: `cat` both files, `healthd:
   battery l=` lines, and two fewer warnings in dmesg.
2. `cycle_count` from discharge, persisted the way `cc_saved` is
   (patch 0215, `doha_battery.sh save`/restore through `/data`): add up the
   coulomb count's discharged charge (the driver already integrates it)
   and report `total / 4000 mAh` rounded down, which is Android's own
   definition of a cycle (100 % of the capacity, cumulative). Needs a second
   sysfs file `cycle_discharged_nah` read on shutdown and written back at
   boot, like `cc_saved`, plus the same "off time unknown" care: a missing
   save just under-counts. It starts at 0 on a fresh install (downstream's
   SDAM buckets hold LineageOS's real count; reading them read-only at
   `QG_SDAM_CYCLE_COUNT_OFFSET` would seed it, but that offset and its
   bucket maths must be checked in `qg-sdam.h`/`fg-alg.c` first, and SDAM
   stays untouched, #302's earlier decision). Counts only the cycles run on
   mainline, so document it as such.
3. `voltage_min_design` = 3200000, one constant, only if wanted; it removes
   one more warning and changes nothing for the user. Not worth its own
   patch: fold it into item 1.

Not worth adding: `time_to_full_now` (nothing charges yet; revisit when
charging is switched on and a charge current is measured), the (b) rows
(no data) and the (c) rows (Pixel-specific, optional).

## QG scale, sign and PON OCV against the traces (#302, 2026-12-22, desk, no phone)

Backlog 591: settle the "unverified" remarks in patches 0194, 0200, 0202 and
0215 with logs already on disk (`~/doha/mainline/logs/`). The downstream driver
(`~/android/doha-kernel`, `qg-defs.h`: `V_RAW_TO_UV` 194637 nV/LSB;
`qg-util.c`: `qg_iraw_to_ua`) uses the same constants as the patch. Nothing
was changed in the patches; one printed number is off (row 5).

| # | Remark (patch) | Evidence | Verdict |
|---|---|---|---|
| 1 | Voltage scale 194.637 uV/LSB (0194 comment "not yet checked"; `QG (unverified scale)` line) | p302q: LAST_ADC_V 20077 -> 3.908 V against ADC5 3.907 V. p1223f-1 boot: last V `0x5707` -> 4336.3 mV, and 44-61 s later `voltage_now` is 4.278-4.329 V at cap 96 (r1-trace.txt, cable in, "Not charging", no load). 26 distinct boot lines in the dmesg files: `last V` 3.92-4.35 V, all in the cell range. | plausible (matches ADC5 within a few mV) |
| 2 | Current scale 152.588 uA/LSB, SUBTYPE 0x3 (0194 comment, doc "unverified: the scale on doha") | No known load exists, so only magnitudes: mainline QG +530..580 mA under CPU load with the input capped at 500 mA (p302q) and -611..-842 mA with the charger off (p302r); on LineageOS the same cable shows battery +483 mA charging from a 500 mA / 4.73 V input (p302q `lineage-before.txt`). All are in the range the input can feed or the load can draw; a wrong factor (x2 or 1/2) would give 1.1 A or 270 mA, outside the 500 mA input cap. The 10 s integral of `current_now` (74.9 mAh) and of `current_avg` (75.4 mAh) agree, but that only checks QG against itself. | plausible, not proven (needs a metered load, e.g. a USB meter or a known resistor on a charging run) |
| 3 | Sign: raw positive = discharge, driver negates (0194 comment "the sign below is the raw one") | p302q: raw +3500..3780 only under load, VBAT sagging 3.91 -> 3.70 V, status "Not charging". p302r (driver negating): load gives -611..-842 mA with VBAT 4.30 -> 3.97 V. Idle current reads 0 or the -9..-122 mA tail of the FIFO average. No mainline run with QG current while really charging, so the sign while charging is inferred from the one source above. | plausible for discharge (observed twice); charging sign unknown until a charging run logs QG current |
| 4 | PON OCV (S7, `0x4870`) is a battery voltage (0215 "#302: unverified", 0200/0202 "unverified" set-up step, `QG (unverified scale)` PON field) | Cold boots, cable in, no load: PON `0x570e` = 4337.7 mV with `voltage_now` 4.28-4.33 V and level 96 % (p1223f-1); PON 4.3382 V against S2 avg 4.3359 V = 96 % (p302z); PON 4.2281 V against S2 avg 4.2090 V at -90.6 mA = 87 % (p302z warm restart); PON 3.9595 V against ADC5 3.907 V (p302q, charging just started). PON and `last V` differ by at most 10 mV in 22 of the 26 distinct boot lines; the largest gap is 44 mV (p302x PON 4.3819 V against last 4.3379 V). | plausible (same scale as V, agrees with VBAT and the 12-point table within one level step); an OCV only if the cell has rested, as 0215 already says |
| 5 | `avg 6377865 uV -5000003 uA` and `S3` in the `QG (unverified scale)` line | Every boot line (26 distinct): S2 average and S3 good OCV raw `0x8000`, FIFO count 0 at probe. 0x8000 is the "no sample yet" marker, so 6.378 V and -5.000 A are the marker times the scale, not readings. The driver only reads S2 average later, after a FIFO period (the avg V 4.2-4.34 V, -10 to -90 mA lines in the coulomb counter start message come from then). | clearly off as a printed number; harmless (log only, nothing uses it at probe). Not changed here: print `no sample` for `0x8000` in a later patch |
| 6 | 0215: does a warm reset renew S7? | Before 0215's PON log, two warm restarts (p302x, p302z `dmesg-restart.txt`) showed S7 changed (4382 -> 4293 mV; 4343 -> 4228 mV), i.e. renewed. All 10 boots with the PON line say `PON reason 0x40, warm reset reason 0x0: cold boot`, but none was a warm reset, so the PON block decode is unchecked. | S7 renewal by a warm reset: plausible (seen twice). PON reason/warm bits: still unknown (needs one `reboot` with the 0215 kernel) |
| 7 | 0200/0202: QG "set-up step downstream does was never done" | Samples move on a cold boot with no set-up (p302q); the `qg_hw_init` step is not needed for V, I, S2 and S7. S3 good OCV stays `0x8000` in all boots (never taken). | partly settled: sampling works without it; whether S3 ever appears stays unknown |

What is left for the phone: one run with a metered current (the only
way to settle row 2), one charging run that logs QG current (row 3), and a
`reboot` with patch 0215 (row 6).

## State after #153 (2026-12-06): phase 0 and 1 done, 10 min charging run passed

Ticket #153 prepared phase 0 (type-C) and phase 1 (charger driver,
charging off by default) and a voltage-only battery estimate (phase 2,
rough). **The driver can charge, in a kernel-only test boot; mainline
Android doesn't** (see above): the third attended run (2026-12-06,
`boot-chgon-153c-ATTENDED.img`) charged for the full 10 minutes at
4.2 V / 500 mA, flat temperatures, and switched off cleanly. The first
two runs stopped after about 80 s because nothing petted the PMIC's
charger watchdog; patch 0066 fixes that. Details: "First attended run"
and "Runs 2 and 3" at the end of this section. After a review, 0066 was
reworked (2026-12-13, "Review fixes to patch 0066"): the pet now comes
only after all checks pass with charging enabled; that version still
needs an attended run (`boot-chgon-153d-ATTENDED.img`).

### What changed

Kernel patches (`mainline/patches/`):

| Patch | What |
|---|---|
| 0053 | ADC5: the `ADC5_BAT_THERM_100K_PU` channel (0x4a). Mainline's ADC5 driver didn't know it, so a DT node for it would have failed the whole ADC probe. Scaling: the existing 100k NTC table (`SCALE_HW_CALIB_THERM_100K_PULLUP`) |
| 0054 | binding `qcom,pmi632-charger.yaml` |
| 0055 | driver `drivers/power/supply/qcom_pmi632_charger.c` (`CONFIG_CHARGER_QCOM_PMI632`) |
| 0056 | `pmi632.dtsi`: the `bat_therm` ADC channel, a disabled `charger@1000` node |
| 0057 | doha DT: include `pmi632.dtsi`, type-C connector, VBUS regulator, `dr_mode = "otg"`, charger enabled |

`config-doha.fragment`: `TYPEC`, `TYPEC_TCPM`, `TYPEC_QCOM_PMIC`,
`REGULATOR_QCOM_USB_VBUS`, `QCOM_SPMI_ADC5` built in; the charger is a
module (`=m`) on purpose: the test init loads it after a register dump,
so dumps before and after prove its probe writes nothing. Nothing else
loads modules, so normal test-init runs go without the charger driver
(the charger then stays on the bootloader's setup). Mainline Android has it
built in since #302, report only (section above).

Why our own driver and not `qcom_smbx`: upstream `qcom_smbx` is SMB2
only; Casey Connolly's SMB5 series (2025-06, v1, pm8150b/pm7250b) was
never merged apart from the rename, has no PMI632 table, and its probe
reprograms the charger (`smb_init_hw`). No newer version or PMI632
follow-up was found (web search 2026-12-05; lore itself refuses
automated fetches). A later upstream attempt could fold this driver's
PMI632 table and safety layer into `qcom_smbx`.

### Corrections to the research above

- **Zone rows are upper bounds.** `mmi_find_temp_zone()`
  (`qpnp-smbcharger-mmi.c:1553`) picks zone *i* for
  `zones[i-1].temp_c <= T < zones[i].temp_c`; above the last row is
  `ZONE_HOT`, below the first row at the start of a charge is
  `ZONE_COLD`. So doha's zones are: below 0 C no charge (stock keeps
  charging down to -20 C in the first row once started); 0-10 C: 1940 mA
  up to 4.2 V, then 776 mA; 10-15 C: 1940 mA, full 4.4 V; **15-45 C: 3000
  mA up to 4.2 V, then 2500 mA to 4.4 V** (doha's own overlay, row
  `45 4200 3000 2500`; the common Moto overlay has 3600/2000); 45-60 C:
  1940 mA up to 4.2 V, then hold at 4.2 V; from 60 C no charge. The
  "Moto-specific behaviour" paragraph above (45 C zone capping at 3.6 A)
  read the rows the other way round.
- **The battery NTC is a 100k part** (beta about 4250), on the
  `BAT_THERM` input with the internal 100k pull-up
  (`ADC_BAT_THERM_PU2`, 0x4a, downstream `pmi632.dtsi:96`): the
  downstream table puts 0 C at 1475 mV and 60 C at 343 mV of 1.875 V.
  The "10 kohm, beta 3380" from the battery profile is not what the ADC
  sees. Mainline's NTCG104EF104FB table matches within about 1 C.
- Mainline `pmi632.dtsi` had no `bat_therm` channel (now patch 0056).

### The driver

- Probe and every property **only read**. It logs the bootloader's
  state: `type 0x.../0x..., bootloader state: enable E, float F uV, fast
  charge C uA, state S; hands-off`.
- Two power supplies: `pmi632-charger` (USB: online, status, charge
  type, USB input voltage and current, input limit from `ICL_MAX_STATUS`,
  programmed float voltage and fast charge current, charger temperature)
  and `pmi632-battery` (present, status, health, voltage, temperature,
  capacity estimated from the voltage with the 25 C OCV column of the ATL
  profile: wrong under load or while charging, a few percent off at
  rest).
- `charge_control` attribute on `pmi632-charger`, default `hands-off`.
  Since patch 0144 it takes writes only with `allow_control=1`.
  `echo on` switches charging on under the driver's limits, `echo off`
  switches it off (it stays off until the next `on`). Reading shows the
  mode and, if paused or switched off, why.
- "Off" (user, fault, pause, unbind, shutdown) clears the enable bit
  **and suspends the USB input** (`0x1340` bit 0), both read back: the
  charger then has no input even if the enable bit weren't in control.
  SMB5's enable source/polarity setting isn't in downstream
  `smb5-reg.h` (SMB2 had it in `CHGR_CFG2`), so the driver can't check
  it; `0x1051` read 0x2c. The phone runs from the battery until the
  next `on`, or until LineageOS unsuspends the input (it sets the input
  limit at each plug-in; to confirm after the first attended run).
- `regs` attribute: one line of the charger registers that matter (for
  logs).
- On `on`: refuses unless the battery is present, its temperature reads
  plausibly (-25..85 C) and lies in 2..58 C, and the battery voltage is
  readable and not above 4.45 V (`VBAT_OV_FAULT_UV`, patch 0241; above
  min(float, 4.2 V) + 0.1 V it is accepted and starts paused). Then it programs,
  each write read back: USB input 500 mA (USB 2.0 mode, ICL override, as
  downstream for an SDP), float voltage 4.2 V, fast charge 500 mA,
  input unsuspended, charging enabled.
- Hard caps (since patch 0275 up to 1.5 A on a wall charger, see "Faster
  charging" at the top): float voltage 4.2 V (cell rated 4.4 V; 4.4 V only after the
  stock step logic is ported and tested), fast charge 1 A, input 500 mA.
  `constant_charge_current` / `constant_charge_voltage` are writable but
  clamped to these and to the zone, and act only while `on`.
- Monitor every 5 s while `on`: zones as above (0-60 C, stricter than
  stock below 0 C and with no 4.4 V), 2 C hysteresis at the pause
  edges, pause above 80 C charger temperature (resume below 70 C;
  the charger temperature is skipped only while VBUS is clearly gone:
  plugin status 0 and USBIN read below 2.5 V; a failed read counts as
  present, and a pause for it stays until a reading below 70 C with VBUS
  back). Pause above min(float, 4.2 V) + 0.1 V battery voltage, resume
  after `VBAT_OV_RESUME_CHECKS` = 3 checks in a row at or below that float
  voltage (patch 0241). When all checks pass and charging is enabled (read
  back), the monitor pets the PMIC charger watchdog (patch 0066); since
  patch 0242 it also pets during a pause, after the disable and input
  suspend read back. Switched off or after a fault it doesn't, so the
  watchdog's bite stops charging if the driver stops running. See "Pause,
  watchdog bite and resume" below.
  **Pause reasons** (state `on`, `charge_control` reads `on paused: ...`):
  `paused: charger temperature (last read <t> C)`, `paused: battery <t> C
  outside 0..60 C`, `paused: battery <n> uV above the float voltage <m> uV`
  (0241; `<n>` the VBAT reading, `<m>` min(float, 4.2 V)).
  **Latching faults** (charging off, mode `off`, needs a new `on`):
  battery temperature unreadable or implausible, battery missing, battery
  voltage above 4.45 V (`VBAT_OV_FAULT_UV`, the cell's 4.4 V rating plus
  50 mV; before patch 0241 it was float + 0.1 V), the float voltage
  register found above 4.2 V after our write, a register write that
  doesn't read back.
- Never touched: hardware JEITA (`0x1090`), the safety timer (`0x10a0`,
  `0x10a2`), termination settings, HVDCP (patch 0275 switches its detection
  off when `wall_charge` is set). On unbind or shutdown it
  switches charging off if it had switched it on.
- Not done: the PMI632 termination work-around (`CHG_TERMINATION_WA`;
  at 4.2 V on a 4.4 V cell a charger that keeps holding 4.2 V is
  harmless), AICL tuning, input above 500 mA, parallel/PD/QC, interrupts
  (the monitor polls).

### Phase 0: type-C

- PMI632 type-C port as ginkgo: dual role, no PD, VBUS (OTG) up to 1 A,
  high-speed graph to dwc3, `dr_mode = "otg"`. dwc3 maps
  `USB_ROLE_NONE` (and its start-up role) to peripheral, so the gadget
  keeps working even without the type-C driver; the `notypec` run below
  checks exactly that.
- The init waits up to 5 s for the UDC, since a dual-role dwc3 registers
  its gadget side from a work item.
- The stock dtbo the bootloader applies still targets the
  `dtbo-sink` stubs (`pmi632_charger`, `pmi632_gpios`, `pmi632_vib`,
  `pmi632_adc_tm`, ... are in its hand-made `__symbols__`), not the new
  real nodes: checked in the built DTB.
- `pmi632.dtsi` also brings the temp alarm, SDAM, PBS (modules, not
  loaded) and the PMI632 GPIO controller (built in, read only at
  probe).
- Not tried: mainline Android's adb with the dual-role controller (same
  UDC name `4e00000.usb`, same default role, so expected to work, but
  only the test init's ACM gadget was run), OTG (source/host with an
  adapter), and another G8 Plus variant (only `<test-unit>`, XT2019-1).

### Hardware check (read only)

Three `fastboot boot` runs on `<test-unit>`, 2026-12-05, battery at
96-100 %, phone on the PC's USB port (logs in `~/doha/mainline/logs/hw/`:
`chg153{a,b-notypec,c}-acm.txt` and `-console-ramoops.txt`). Image
`boot-mainline-153` (`NO_FIRMWARE=1`, `CMDLINE_EXTRA="msm.separate_gpu_kms=1
doha.chgtest"`); `boot-mainline-153-notypec` adds
`initcall_blacklist=qcom_pmic_typec_driver_init,qcom_usb_vbus_regulator_driver_init`.
Each run took about 40 s from the kernel to its own reboot into
LineageOS. Nothing was flashed, and nothing wrote `charge_control`.

The init's `doha.chgtest` mode (`chg_test()`): dump A of
0x1000-0x13ff and 0x1500-0x15ff at `/init` (regmap debugfs of SPMI
slave 2, read only), report 1, dump A2, `finit_module` of the charger,
three rounds of all `power_supply` properties 3 s apart, dump B,
reboot.

- **USB device mode works with dual role:** ACM came up in all three
  runs (`udc 4e00000.usb: configured`, `usb_role ... device`).
- **Type-C reports sink and UFP with the PC cable:**
  `power source [sink], data host [device], opmode default, partner
  present`; the TCPM source supply shows 5 V online.
- **Fallback without the type-C driver works:** in the `notypec` run
  `/sys/class/typec` is empty, dwc3 stays in device mode, ACM works.
- **The type-C and VBUS drivers write no charger register:** dump A
  with type-C against dump A without it differs only in the type-C
  block (0x15xx), `0x1152` (DCDC `OTG_CURRENT_LIMIT_CFG`, 0x00 ->
  0x01: the regulator core applying the 500-1000 mA constraint; boost
  only), ICL/AICL status (`0x1107-0x1109`) and `0x10e3`, `0x12ea`,
  which also change by themselves between A and A2 in one boot.
  CHGR, BATIF and USBIN configuration are identical.
- **The charger driver writes nothing:** dump B (after the module load
  and all property reads) against A2 (just before) differs only in
  `0x110a` (DCDC `AICL_STATUS`) and `0x12ea`/`0x12eb`; the same
  registers change between A and A2 without the driver, and in the
  `notypec` run too. Charger state before and after: `charge_control`
  reads `hands-off`.
- **Readings agree with LineageOS:** battery thermistor 24.1 C (LineageOS
  `dumpsys battery` just before: 24.1 C), battery 4.337 V (LineageOS
  4.338 V), charger temperature 22-23 C, die 25 C, USB input 4.915 V
  and 150 mA (`usb_in_i_uv` 60.6 mV x 2.5 mA/mV), VPH 4.48 V. The
  ADC5 driver returns uV and millidegrees, as the driver assumes.
  Capacity estimate 96 % at 4.338 V (LineageOS: 99-100 %; the estimate
  is from a table, see above).
- **What LineageOS and the bootloader leave** (battery full): charging
  **disabled** (`0x1042` = 0, state 7 `DISABLE_CHARGE`), float 4.4 V (`0x1070` = 0x50), fast
  charge 2.0 A (`0x1061` = 0x28), USB 2.0 500 mA mode
  (`0x1366` = 0x02, `ICL_MAX_STATUS` 500 mA; `0x1370` = 1.5 A unused),
  input not suspended, APSD result SDP, HVDCP detection on but not
  autonomous (`0x1362` = 0x0c), hardware JEITA on (`0x1090` = 0x1b),
  safety timer on (`0x10a0` = 0x03) at 768 min (`0x10a2` = 0x02). The
  enable bit is why a mainline boot doesn't charge: mainline finds it
  that way. The later runs found it 0 at 68-70 % too, so a full battery
  isn't the reason; what clears it isn't known.
- A fourth run after the review fixes (`chg153d`) gave the same
  result: B vs A2 differs only in `0x12ea`.
- The dumps cover the charger and type-C blocks only: every ADC reading
  (the init's and the driver's) starts an ADC5 conversion, which writes
  the ADC peripheral at 0x3100. That is a measurement, not a charger
  setting.
- Driver probe line: `type 0x2/0x80, bootloader state: enable 0, float
  4400000 uV, fast charge 2000000 uA, state 7; hands-off`.

### Attended charging test (owner present)

The recipe for an attended run (used for the runs of 2026-12-06 below; the
current driver version still needs one). Only with the owner at the phone.
Test unit `<test-unit>` only, never `<himax-unit>`.

**Before**

1. In LineageOS: battery between 30 and 80 % (`adb shell dumpsys
   battery`: `level`, `temperature` below 300 = 30.0 C), room
   temperature, phone out of any case, flat on a hard surface where
   you can see it, display up. Mobile data off as usual.
2. Charger: the PC's USB port that adb uses (a USB 2.0/3.0 SDP: 5 V,
   500 mA is all the driver asks for anyway). Not a QC/PD wall charger
   for this first run. A USB power meter between PC and phone helps
   (not required).
3. Image: `~/doha/mainline/boot-chgon-153-ATTENDED.img` (sha256 in
   `boot-chgon-153-ATTENDED.sha256`), built by
   `NAME=boot-chgon-153-ATTENDED NO_FIRMWARE=1
   CMDLINE_EXTRA="msm.separate_gpu_kms=1 doha.chgon=10" mainline/build.sh
   all` (with the #153 config). `doha.chgon=N` = N minutes of charging,
   1-30; start with 10.

**Run**

```
mainline/acm-capture.sh ~/doha/mainline/logs/hw/chgon153-acm.txt 900 &
adb reboot bootloader
fastboot boot ~/doha/mainline/boot-chgon-153-ATTENDED.img
```

What the init does (`mainline/initramfs/init.c`, `chgon_test()`):
after 20 s it does the read-only part of the check below (dump A,
module load, property reads, dump B), then writes `on` to
`charge_control` and logs one line every 10 s:

```
chgon +40s: bat 24.5 C 3912000 uV ~55%, chg 31.0 C, usb 5050000 uV 410000 uA, fv 4200000 fcc 500000, Charging/Fast, on
chgon regs: chg_en=01 st1=03 ...
```

After N minutes it writes `off`, dumps the registers again (dump C,
compared with A), and reboots to LineageOS by itself.

**Limits in force**

- Driver: float 4.2 V, fast charge 500 mA, input 500 mA (USB 2.0
  mode); zones 0-60 C with pauses; latching off on any bad reading.
- The init's own stop limits (stricter than the driver's): battery at
  40 C or below 5 C, both as the driver reports it and straight from
  the ADC5 channel (and the two may not differ by more than 3 C),
  charger 70 C, battery 4.25 V, USB input 650 mA, float above 4.2 V or
  fast charge above 500 mA in the registers, any reading failing, or
  `charge_control` anything but plain `on` (a pause counts as a stop).
  Any of them: `off`, then the normal end (dump C, reboot). After
  `off` the init reads the registers back and logs either "registers
  confirm it (chg_en=00, usb_il=01)" or "DO NOT CONFIRM IT: UNPLUG THE
  CABLE".

**Watch / stop criteria for the owner**

- Expect: `st1` 1-4 (trickle/pre/full-on/taper) with the cable in,
  battery temperature rising by at most a few degrees, USB input at or
  below about 500 mA, battery voltage slowly rising or flat (the screen
  and CPUs use a good part of 500 mA).
- Stop at once if the phone gets warm to the touch on the back, the
  battery temperature in the log passes 38 C, it smells or swells, or
  the log stops for more than 30 s while the cable is in.

**Abort**

1. Pull the USB cable: charging stops immediately (no input). The init
   keeps running on battery and reboots at the end; the ACM log stops,
   the rest is in ramoops.
2. To end the run too: hold power + volume down about 10 s (PMIC
   reset), the phone boots LineageOS.
3. Nothing is flashed: any reboot ends in LineageOS, whose own charger
   driver reprograms the PMIC.

**Afterwards**

- Check that LineageOS charges again (`adb shell dumpsys battery`:
  `status: 2`, or the charging icon). If not, unplug and replug the
  cable (the driver left the USB input suspended; see "The driver").
- In LineageOS: `adb root; adb shell cat
  /sys/fs/pstore/console-ramoops-0 > ~/doha/mainline/logs/hw/chgon153-ramoops.txt`
  (the full mainline log, also when the ACM capture was cut).
- Keep: battery temperature curve, USB input current, `st1` over time,
  dumps A/B/C (C should differ from A only in the registers the driver
  writes: 0x1042, 0x1061, 0x1070, 0x1340, 0x1342, 0x1365, 0x1366,
  0x1370, plus status registers).
- Next steps if it behaves: a 30 min run; a run started at about 25 C
  ending near full (should stop at 4.2 V, FULL/TERMINATE or taper
  holding); only then input above 500 mA (HC mode) and, once the stock
  step logic is ported, 4.4 V in the 15-45 C zone.

### First attended run (2026-12-06)

Test unit `<test-unit>`, LineageOS at 68 %, 23.3 C, the PC's USB port,
image `boot-chgon-153-ATTENDED.img` (`doha.chgon=10`). Logs:
`~/doha/mainline/logs/hw/chgon153-acm.txt` (ACM, until the unplug) and
`chgon153-ramoops.txt` (whole run, from LineageOS pstore).

What happened (times after `charge_control on`):

| Time | State | USB in | Battery | `st1` | Notes |
|------|-------|--------|---------|-------|-------|
| +10..+51 s | Charging/Fast | 4.73 V, 500 mA | 4.119 to 4.128 V, 23.7-23.9 C | `03` (FULLON) | as designed; input exactly at the 500 mA limit |
| +61 s | Not charging | 5.01 V, 500 mA | 4.130 V | `46` (PAUSE) | `icl=00`, `path=13`, `usb_rt=18`: some input event |
| +71 s | Charging/Fast | 4.73 V, 500 mA | 4.132 V | `03` | resumed by itself |
| +81..+223 s | Not charging | 4.93 V, ~125 mA | 4.022 down to 4.009 V | `47` (DISABLE) | `chg_en=01` all along, `st7=00` (no JEITA flag), driver state `on`, no driver message |
| +233 s | Discharging | cable pulled | 3.96 V | | charger temperature read **377.4 C** |

- **Charging works under our limits**: float 4.2 V and 500 mA in the
  registers (`fv=3c`, `fcc=0a`), input current held at 500 mA,
  temperatures flat (+0.2 C on the battery). Nothing got warm.
- **Open: why the PMIC went to DISABLE.** `st1` low bits 7 = DISABLE_CHARGE
  in the downstream enum (`smb5-reg.h`: 0 inhibit, 1 trickle, 2 pre, 3
  full-on, 4 taper, 5 terminate, 6 pause, 7 disable), with bit 6 set from
  the first event on (not named in the 4.14 header). The enable command
  was still 1, the battery was far from 4.2 V and no temperature limit
  was flagged. Candidate: the input sagging to 4.73 V at 500 mA (PC port
  and cable) set off AICL/input collapse handling at +61 s, and the
  charger then latched off. Not confirmed. Next run should log the
  interrupt latched/real-time registers (0x1010-0x101f, 0x1310-0x131f)
  and 0x1006-0x100d on every line, and try a stronger 5 V source still
  limited to 500 mA. Downstream `qpnp-smb5`/`smb5-lib` should be read
  for what LineageOS does after such an event (e.g. toggling the enable
  command or rerunning AICL).
- **The reboot on unplug was the init's own stop, not a crash.** With
  VBUS gone the charger temperature read 377.4 C (the reading is invalid
  without input power), which tripped the init's 70 C charger limit: it
  wrote `off` ("registers confirm it (chg_en=00, usb_il=01)"), took dump
  C and rebooted to LineageOS as designed. Fix before the next run: the
  init (and the driver's 80 C pause) must ignore the charger temperature
  while USB input is absent, or treat an impossible value as "no
  reading" without counting it as a stop. The owner's abort procedure
  ("the init keeps running on battery") was wrong for this build.
- **Dump C vs A**: the driver's own registers changed as expected
  (0x1061, 0x1070, 0x1340, 0x1342, 0x1370; 0x1042 back to 0). The other
  differences are in status blocks (0x1009/0x100b, 0x10e4/0x10e6,
  0x1107-0x1110, 0x12e2-0x12ef, 0x150a, 0x15e2-0x15eb); not yet checked
  one by one.
- **Afterwards**: LineageOS charges again by itself (`dumpsys battery`
  status 2, USB powered), without replugging.

### Runs 2 and 3 (2026-12-06): the charger watchdog

**Run 2** (`boot-chgon-153b-ATTENDED.img`, log `chgon153b-acm.txt`):
the init no longer stops on the charger temperature without VBUS, and the
driver's `regs` line adds the pause command, status 3-6, the CHGR, DCDC
and USB interrupt registers, `CHGR_CFG2` and the termination thresholds.
It stopped at **+81 s again**, this time without the +61 s blip: `st1`
`03` to `47`, `chg_en=01`, `pause=00`, no interrupt latched, `cfg2=2c`.
The same delay in both runs pointed to a timer, not to the charge current.
(The termination thresholds are about -100/+50 mA, if PMI632's ADC
scale is 5 A full range: `iterm` `fd65`/`0146`, `term_cfg=0a`. They
didn't fire.)

**Cause: the charger watchdog.** Downstream `qpnp-smb5` turns on the
MISC-block watchdog (`WD_CFG` 0x1651, `SNARL_BARK_BITE_WD_CFG` 0x1653
with `BITE_WDOG_DISABLE_CHARGING_CFG_BIT`) and pets it
(`BARK_BITE_WDOG_PET` 0x1643) from its bark interrupt. On doha the
values left behind are `wd_cfg=62` (bark interrupt on, timer on at
plugin) and `wd_bb=8c` (bite disables charging, bark field 3, i.e.
128 s by downstream's `ilog2(bark/16)` formula, bite field 0, length unknown
(presumably below 8 s; downstream defines only the 8 s value,
`BITE_WDOG_TIMEOUT_8S` 0x3, `smb5-reg.h:529`); set by the bootloader, the
mainline driver only reads them). The timer runs from
LineageOS's last pet before the reboot, so the bite landed about 120 s
into the mainline kernel, about 80 s after `charge_control on`. `st1`
bit 6 is `CC_SOFT_TERMINATE_BIT` in downstream `smb-reg.h` (SMB2); with
the watchdog explained it isn't needed as a cause.

**Fix (patch 0066):** the driver pets the watchdog from its 5 s monitor
while charging is on. The watchdog stays a safety net: if the driver
stops running, the PMIC stops charging by itself within the bite time.
The driver's own 80 C charger pause now also skips the reading while
USB is unplugged. (Run 3 tested the first version, which petted at the
start of every check; see "Review fixes to patch 0066" for the current
one.)

**Run 3** (`boot-chgon-153c-ATTENDED.img`, logs `chgon153c-acm.txt`,
`chgon153c-ramoops.txt`): LineageOS at about 70 %, 25.4 C. Charging/Fast
the whole 10 minutes, `st1=03`, input 500 mA at 4.73 V, battery
4.141 to 4.181 V, battery 25.5 to 25.3 C, charger 24.0-24.2 C. No
"watchdog pet failed". At the end: "charging off (time up): write ok,
registers confirm it (chg_en=00, usb_il=01)", dump C with 27 changed
registers, reboot; LineageOS then charged again (status 2).

Battery gain was small (LineageOS 70 % before and after): with the
screen and CPUs on, most of the 500 mA goes to the system.

Next, per the plan above: a 30 min run; a run ending near full (does it
stop at 4.2 V with taper/terminate?); then input above 500 mA. The
driver should also log or handle the watchdog bark interrupt, and the
27 changed registers of dump C still need checking one by one.

### Review fixes to patch 0066 (2026-12-13)

A review of the run-3 version found two safety blockers and some
smaller points; patch 0066 was redone as one commit:

- **Pet only when charging is really on.** The first version petted at
  the top of `pmi632_check()`, before the battery, voltage and
  temperature checks, so a check that then paused or faulted had still
  reset the watchdog. Now `pmi632_wdog_pet()` runs at the end of
  `pmi632_check()`, only after every check passed and `pmi632_apply()`
  enabled charging (each write read back), and refuses (WARN) unless
  `control == CTRL_ON` and not paused. Paused, off, faulted, unbound or
  hung: no pet, and the bite stops charging.
- **Charger temperature gate on VBUS, not on "online".** The first
  version checked the 80 C pause only when `USBIN_PLUGIN_RT_STS` was
  set, so a charger that was plugged in but not reported online skipped
  it. `pmi632_vbus_maybe_present()` now skips it only when the plugin
  status reads 0 **and** USBIN reads below 2.5 V; any failed read counts
  as present. 2.5 V: a removed source reads near 0 V, while a connected
  one sagging under load stays well above it (the buck can't run below
  about 3.6 V). `chg_hot` is kept while VBUS is absent (cleared only by
  a reading below 70 C, or a new `on`).
- **No pet after a disable.** `pmi632_check()` runs from the monitor
  work and once from `on` (`pmi632_control_on()`), both with
  `chg->lock` held and `control == CTRL_ON`. "Off", faults and
  `pmi632_stop()` (unbind and shutdown) set another state under that
  lock, so a pet can't follow them; `pmi632_stop()` also does
  `cancel_delayed_work_sync()`. "Off" keeps the non-sync cancel (a
  sync cancel under the lock would deadlock with the monitor; after the
  unlock it would cancel a following `on`'s monitor), which is safe
  because of the state check.
- `regs`: the extra registers have names (`CHGR_STATUS_3`..`6`,
  `CHGR_INT_*`, `CHGR_CFG2`, `CHGR_ITERM_*`, `CHGR_TERM_CFG`,
  `DCDC_INT_*`, `USBIN_INT_LATCHED_STS`, `CHGR_CHARGING_PAUSE_CMD`); a
  `static_assert` checks the line fits in a page.
- Test init (`chgon_test()`): the 70 C charger stop is skipped only when
  the USB voltage was read and is below 2.5 V (`CHGON_VBUS_ABSENT_UV`,
  was: skipped below 4 V or when the read failed); a failed voltage
  read stops the test.

To retest on hardware (`boot-chgon-153d-ATTENDED.img`, same recipe and
run steps as above with `NAME=boot-chgon-153d-ATTENDED`): charging
holds for the full 10 minutes (the pet still lands every 5 s), no
`watchdog pet failed` and no WARN in the log, and the end of the run
switches off cleanly. Not yet covered: a pause longer than the bite
time followed by a resume (since patch 0242 the pause pets too; see
"Pause, watchdog bite and resume"), and unplug/replug during a run.

## Summary

- doha charges and measures its battery with two blocks inside the **PMI632**
  PMIC: the SMB5 charger ("schg gen3 lite", SPMI peripherals 0x10..0x16) and
  the QG fuel gauge (0x48 plus SDAM 0xb1). The PM6125 is not involved.
- There is **no ADSP battery manager** on doha. The downstream DT has no
  `pmic_glink`, `battery_charger` or battmgr node (grep over `trinket*.dtsi`
  and `sm6150*.dtsi` finds nothing), so mainline `qcom_battmgr.c` (ADSP glink,
  sc8280xp/x1e/sm8550 class) does not apply.
- Mainline today: the charger driver `drivers/power/supply/qcom_smbx.c` is
  **SMB2 only** (`pmi8998`, `pm660`, match table at lines 1100-1103). The SMB5
  patch that would add pm8150b/pm7250b is still pending upstream (see Lore).
  Nothing in mainline drives the PMI632 charger block or QG.
- Mainline does carry PMI632 for: `pmi632.dtsi` (typec, usb vbus regulator,
  temp-alarm, ADC5 plus ADC-TM5, PBS, SDAM, GPIO, LPG, vibrator), the
  `qcom,pmi632-typec` compatible in `qcom_pmic_typec.c`, and ginkgo wires them
  up. doha's DT includes none of the charger parts yet.
- Without these drivers: the phone boots mainline with no battery level and
  the charger runs on its power-on defaults (see Safety).
- The downstream QG driver is ~4.7k lines plus ~2k lines of support, built on
  Qualcomm's votable framework. A mainline-quality QG driver does not exist
  anywhere; the closest upstream work is a gen3 FG RFC for PMI8998, which is a
  different block.
- Fastest useful path: (1) add `qcom,pmi632-charger` to `qcom_smbx.c` after
  the SMB5 patch lands, using the PMI632 typec/vbus blocks that already exist;
  (2) a small "voltage-based" gauge (VBAT from QG's own ADC plus an OCV table
  from the battery profile) as a first percentage; (3) full QG later.
- Effort: charger 1-2 weeks of focused work once SMB5 support is in hand;
  voltage-only gauge a few days; full QG port 3-6 weeks.
- Motorola-specific: a 4.6k-line `qpnp-smbcharger-mmi` wrapper driver, with
  temperature zones, a charging limit and hvdcp tweaks. We do not need it for
  safe charging but we must carry its temperature-zone limits over.

## What mainline covers today

### Charger: `drivers/power/supply/qcom_smbx.c`

- 1120 lines, author Casey Connolly (Linaro), header says "switch-mode battery
  charger and boost hardware found in pmi8998 and related PMICs".
- Match table, `qcom_smbx.c:1100-1103`: `qcom,pmi8998-charger` and
  `qcom,pm660-charger` only. Binding:
  `Documentation/devicetree/bindings/power/supply/qcom,pmi8998-charger.yaml`.
- Register offsets are relative to the single `reg = <0x1000>` node, for
  example `USBIN_CMD_IL` 0x340, `USBIN_CURRENT_LIMIT_CFG` 0x370 (lines 137,
  270). The pmi8998 DT node has four interrupts and two RRADC channels
  (`arch/arm64/boot/dts/qcom/pmi8998.dtsi:12-27`).
- No typec handling inside: it reacts to USBIN plug-in and APSD only. It
  expects a separate typec/extcon provider.

### PMI632 blocks, mainline

`arch/arm64/boot/dts/qcom/pmi632.dtsi` (two PMIC slave IDs, `pmic@2`,
`pmic@3`):

| Block | Node / compatible | Status |
|---|---|---|
| usb vbus regulator | `qcom,pmi632-vbus-reg`, falls back to `qcom,pm8150b-vbus-reg` | in tree |
| typec / pdphy | `qcom,pmi632-typec` (`qcom_pmic_typec.c`, `pmi632_typec_res`) | in tree, unverified on doha |
| temp alarm | `qcom,spmi-temp-alarm` | in tree |
| VADC | `qcom,spmi-adc5`, channels incl. die_temp, usb_in_i, usb_in_v_div_16, chg_temp, bat_id (lines 84-147) | in tree |
| ADC-TM | `qcom,spmi-adc-tm5` | in tree |
| PBS, SDAM | `qcom,pmi632-pbs`, `qcom,spmi-sdam` (0xb100 etc.) | in tree |
| GPIO | `qcom,pmi632-gpio` | in tree |
| LPG, vibrator | `qcom,pmi632-lpg`, `qcom,pmi632-vib` | in tree |
| charger, QG, BCL, revid | none | **missing** |

Upstream series that added the PMI632 typec bits: Dmitry Baryshkov, January
2024, "pmi632 typec"
(<https://lore.kernel.org/20240113-pmi632-typec-v2-3-182d9aa0a5b3@linaro.org/>,
v3 at <https://patchwork.kernel.org/project/linux-usb/patch/20240130-pmi632-typec-v3-1-b05fe44f0a51@linaro.org>).

Users in mainline: `sm6125-xiaomi-ginkgo-common.dtsi:15,123-152`
(`pmi632_typec` with a `usb-c-connector`, `pmi632_vbus`, `pmi632_vib`). No
mainline board enables a PMI632 charger or gauge. doha's DT
(`sm6125-motorola-doha.dts`) has no battery node today.

### Pending upstream

- **SMB5 in qcom_smbx** (Casey Connolly, 2025-06-19), "power: supply:
  pmi8998 charger improvements and smb5 support", 11 patches. Patch 09/11 is
  "power: supply: qcom_smbx: add smb5 support"; patch 01 adds pm8150b and
  pm7250b to the binding. Per patchew only patches 03, 04 (rename to
  `qcom_smbx`), 10, 02 and 05 had been applied; 01 and 06-09, 11 had no
  applied status. Links:
  <https://patchew.org/linux/20250619-smb2-smb5-support-v1-0-ac5dec51b6e1@linaro.org>,
  <https://lkml.indiana.edu/hypermail/linux/kernel/2506.2/06610.html>.
  Luca Weiss replied on 09/11 that he plans to look at what PMI632 (Fairphone
  3, sdm632, also SMB5) needs
  (<https://lkml.indiana.edu/hypermail/linux/kernel/2506.2/07607.html>). I did
  not find a PMI632 follow-up on lore (one search round, so not proof). Our
  tree (v7.4) has the rename but not patch 09, so the SMB5 code is not in
  our base and must be taken from that series.
- **PMI8998/PM660 fuel gauge (gen 3 FG)**: David Heidelberg, RFC v1 2025-11-24,
  8 patches, `pmi8998_fg` driver
  (<https://patchew.org/linux/20251124-pmi8998._5Ffuel._5Fgauge-v1-0-dd3791f61478@ixit.cz>,
  <https://lkml.iu.edu/2511.3/01492.html>). It is a different generation (SRAM
  based, sdm835/845/660) and does not cover QG. Useful only as a model for how
  upstream wants a Qualcomm FG to look (power_supply props, battery from
  `monitored-battery`, `charge-full`, `voltage-max-design`).
- QG: I found no mainline series. Downstream trees carry binding text for
  `qcom,pmi632-qg` and `qcom,pm7250b-qg` (e.g. Fairphone kernels on
  gitlab.e.foundation), not upstream. Other QG users: Fairphone 3 (pmi632),
  Fairphone 4/5 (pm7250b/pm7325b with QG-lite), Xiaomi nabu. postmarketOS
  sm6125/sm6115/sdm632 trees: the search found nothing usable for charging;
  ginkgo (sm6125, also PMI632) has no charger or gauge upstream either.
  A repeat search on lore/postmarketOS GitLab for "qpnp-qg" and "pmi632 qg"
  before starting is worthwhile; I did not open lore pages directly.

## Downstream reference (`~/android/doha-kernel`)

### Drivers (`drivers/power/supply/qcom/`)

| File | Lines | Role |
|---|---|---|
| `qpnp-smb5.c` | 3604 | probe, DT parsing, per-PMIC params, hw init |
| `smb5-lib.c` | 7988 | all charger logic (APSD, ICL/FCC/FV votes, AICL, JEITA, typec, OTG) |
| `smb5-reg.h` | | register map (`CHGR_BASE 0x1000`, `DCDC 0x1100`, `BATIF 0x1200`, `USBIN 0x1300`, `DCIN 0x1400`, `TYPEC 0x1500`, `MISC 0x1600`, `MISC_PBS 0x7500`, lines 18-25) |
| `battery.c` | 2123 | parallel charger glue (`qcom,sec-charger-config = <0>` for doha: not used) |
| `step-chg-jeita.c` | 920 | software JEITA/step charging (no tables in doha's DT) |
| `pmic-voter.c` | 869 | the "votable" framework; the whole driver is built on it |
| `schgm-flash.c` | | PMI632 flash (camera LED) interlock |
| `qpnp-qg.c` | 4722 | QG core, power_supply, S2/S3 state machine, FIFO |
| `qg-soc.c` | 601 | SoC smoothing/scaling (`qg_scale_soc`, line 535) |
| `qg-sdam.c` | 319 | persists SoC, OCV and learnt data across reboots in SDAM |
| `qg-battery-profile.c`, `qg-profile-lib.c` | 543, 311 | profile lookup (OCV/SoC/temperature tables, FCC) |
| `qg-util.c` | 464 | VBAT/IBAT/temp helpers, `iio_read_channel_processed` |
| `fg-alg.c` | | capacity learning, cycle counter |

Config: `CONFIG_QPNP_SMB5` and `CONFIG_QPNP_QG` (`Kconfig:64`, `:22`; used in
`arch/arm64/configs/vendor/atoll*_defconfig`). Motorola wrapper:
`drivers/power/qpnp-smbcharger-mmi/qpnp-smbcharger-mmi.c`, 4620 lines.

### How SMB5 treats PMI632 (`qpnp-smb5.c`)

- `case PMI632_SUBTYPE:` at lines 306-322: work-arounds `WEAK_ADAPTER_WA |
  USBIN_OV_WA | CHG_TERMINATION_WA | USBIN_ADC_WA | SKIP_MISC_PBS_IRQ_WA`,
  `use_extcon`, **PD not supported**, **LPD disabled**, ICL cap 3 A
  (`PMI632_MAX_ICL_UA`, line 264).
- PMI632 parameter table `smb5_pmi632_params`, lines 34-: FCC 0-3 A in 50 mA
  steps (reg `CHGR_BASE+0x61`), float voltage 3.6-4.8 V in 10 mV steps
  (`CHGR_BASE+0x70`), USB ICL 0-3 A in 50 mA steps (`USBIN_BASE+0x70`),
  OTG current 0.5-1 A, JEITA CC compensation 0-1.575 A in 25 mA steps
  (`CHGR_BASE+0x92/0x93`).
- PMI632-only init: `schgm_flash_init`, `smblib_rerun_apsd_if_required`
  (line ~2480); connector type from `PMI632_TYPEC_MICRO_USB_MODE_REG` (line
  2438); iterm limit `ITERM_LIMITS_PMI632_MA` (line 2198); no DC input
  peripheral (line 2331).
- Software thermal regulation work-around `SW_THERM_REGULATION_WA` is set for
  PM6150 only, not PMI632; PMI632 relies on hardware JEITA (enabled by
  default, `JEITA_EN_CFG_REG`; `smblib_disable_hw_jeita` at `smb5-lib.c:2687`
  only runs when software JEITA tables exist, and doha provides none).

### DT downstream

- Base nodes: `arch/arm64/boot/dts/qcom/pmi632.dtsi:187-300` (charger:
  `qcom,chgr@1000`, `dcdc@1100`, `batif@1200`, IIO channels usb_in_voltage,
  usb_in_current, chg_temp, die_temp) and `:350-382` (QG: `qgauge@4800`,
  `qg-sdam@b100`, IIO channels batt-therm and batt-id, 5 interrupts).
  Also `bcl@3d00` (battery current limit, thermal sensor; `:384-`, not needed
  at first).
- ADC channels for the battery: `bat_therm`, `bat_therm_30k`, `bat_therm_400k`,
  `bat_id`, `vbat_sns` (`pmi632.dtsi:72-145`). Mainline `pmi632.dtsi`
  lists die_temp, usb_in_i/v, chg_temp and bat_id but I did not confirm a
  `bat_therm` channel; check before relying on it.
- Common Motorola overlay `trinket-moto-common-overlay.dtsi:83-155`:
  - `&pmi632_charger`: `qcom,fcc-max-ua = <3600000>`, `fv-max-uv = <4400000>`,
    `usb-icl-ua = <3000000>`, `charger-temp-max/smb-temp-max = <800>`,
    `auto-recharge-soc = <99>`, `thermal-mitigation = <3600000 2500000 2000000
    1500000 1200000 900000 600000 300000>`, `typec-legacy-rp-icl`,
    `lpd-disable`, `disable-suspend-on-collapse`, `dpdm-supply = <&qusb_phy0>`.
  - `&pmi632_qg`: `qg-iterm-ma = <250>` (doha overrides to 300,
    `trinket-doha-common-overlay.dtsi:44-47`), `vbatt-cutoff-mv = <3200>`,
    `vbatt-empty-mv = <3000>`, `rbat-conn-mohm = <10>`, `qg-use-s7-ocv`,
    `linearize-soc`, `hold-soc-while-full`, capacity learning
    (`cl-*`), S3 thresholds.
  - **Motorola only**: `pmi632_mmi` (`qcom,qpnp-smbcharger-mmi`, lines
    136-150): `qcom,mmi-temp-zones` (degC, mV, FCC mA, taper mA):
    `<0 4200 776 0> <10 4200 1940 776> <15 0 1940 1940> <45 4200 3600 2000>
    <60 4200 1940 0>`, `iterm-ma = 194`, `vfloat-comp-uv = 20000`,
    `force-hvdcp-5v`, charging limit mode (`enable-charging-limit`,
    upper 75 %, lower 60 %, a "demo mode" for retail). doha's own overlay
    has its own zones (`trinket-doha-common-overlay.dtsi:49-54`): the same
    except `<45 4200 3000 2500>`.
- Battery profile: `&mtp_batterydata` in the Moto overlay includes
  `qg-batterydata-kd40-atl-4000mah.dtsi` and
  `qg-batterydata-kd40-scud-4000mah.dtsi` (two cell suppliers, both
  `batt-id-kohm = 0`, 4.4 V max, 3.6 A fast charge, 4000 mAh,
  `battery-beta = 3380`, 10 kohm NTC). Each contains `fcc1/fcc2-temp-lut`,
  `pc-temp-v1-lut` (SoC vs. voltage per temperature, ~12 x 5 table), plus
  rbat/ESR tables. The two cells are told apart by `serialnum` strings rather
  than ID resistor; check `qg_load_battery_profile` (`qpnp-qg.c:2899`) for how
  the match works before reusing the tables. Both profiles are GPL DT data
  that a port can copy.

### What QG actually needs (from `qpnp-qg.c`)

- Registers at `0x4800` (state machine, fifo length, interval, OCV data
  regs `QG_S3_GOOD_OCV_V_DATA0`, `QG_S7_PON_OCV_V_DATA0`, lines 94-102) and an
  SDAM page (`0xb100`) for persistence: SoC, temperature, OCV, ibat, rbat,
  ESR deltas, learned capacity (`qg-sdam.h:20-34`, magic number
  `0x12345678` at `qpnp-qg.c:3312`). QG has **no SRAM** like gen3 FG; the
  "SRAM/ADC reads" are FIFO registers (voltage and current samples) plus
  IIO reads.
- IIO: battery temperature (`qg-util.c:364`) and battery ID
  (`qpnp-qg.c:2873`) from the PMI632 VADC (via `iio_channel_get`, lines
  4480-4489). VBAT and IBAT come from QG's own ADC through the FIFO.
- Interrupts: batt-missing, vbat-low, vbat-empty, fifo-done, good-ocv.
- Data model: profile tables in DT, SoC from OCV plus coulomb counting,
  Qualcomm-specific smoothing (`qg-soc.c`), capacity learning (`fg-alg.c`).
  Charger interaction: QG gets charge status and the charger reads QG's SoC
  for recharge (`auto-recharge-soc = 99`) and step-charging via
  `power_supply` properties between the two drivers.

## Port plan

### Phase 0: no new drivers, safe state (days)

1. Add to `sm6125-motorola-doha.dts`: `pmi632_typec` with `usb-c-connector`
   and `pmi632_vbus`, as ginkgo does (`sm6125-xiaomi-ginkgo-common.dtsi:123-152`).
   This gives USB device mode and OTG on mainline. It does not touch charge
   limits.
2. Do **not** add any charger node. The PMI632 SMB5 powers up with ROM/boot
   defaults (the bootloader already configured it: Motorola ABL charges the
   phone in fastboot). Charging then proceeds on hardware defaults.
3. Keep boot images that do not need the battery; run boot 1 only on a charged
   phone, and note battery state before and after.

### Phase 1: SMB5 charger via qcom_smbx (1-2 weeks)

Base: Casey's series patch 09 ("add smb5 support"). Then PMI632 additions:

- Binding: `qcom,pmi632-charger`; add to `qcom,pmi8998-charger.yaml` (the
  series' patch 01 adds pm8150b and pm7250b).
- Driver: `.compatible = "qcom,pmi632-charger"`, params from downstream
  `smb5_pmi632_params` (FCC 3 A / 50 mA, FV 3.6-4.8 V / 10 mV, ICL 3 A /
  50 mA, JEITA comp 25 mA step), and these register-level differences from the
  SMB2 code in `qcom_smbx.c`:
  - Peripheral map: SMB2 `OTG_BASE 0x1100` is `DCDC_BASE 0x1100` on SMB5,
    plus new `TYPEC_BASE 0x1500` (SMB2 typec lives elsewhere) and `MISC_PBS`
    0x7500; SMB5 has no `CHGR_FREQ_BASE 0x1900`
    (compare `smb5-reg.h:18-25` with `smb-reg.h:18-24`).
  - Same CHGR/USBIN offsets for the main knobs: `CHARGING_ENABLE_CMD` 0x42,
    `FAST_CHARGE_CURRENT_CFG` 0x61, `FLOAT_VOLTAGE_CFG` 0x70,
    `USBIN_CMD_IL` 0x340, `USBIN_CURRENT_LIMIT_CFG` 0x370. SMB5 adds
    `ICL_STATUS`, `AICL_STATUS (DCDC+0x0A)`, the JEITA registers
    (`CHGR+0x92..0x9f`) and APSD result at `USBIN+0x08`.
  - PMI632: ADC via VADC (ADC5) channels instead of pmi8998 RRADC; USB-in
    voltage/current channels are in `pmi632.dtsi` already.
  - PMI632 quirks (workaround flags above) need porting only if observed:
    `USBIN_ADC_WA` and `CHG_TERMINATION_WA` first, `WEAK_ADAPTER_WA` and
    `USBIN_OV_WA` as needed.
  - Skip: DC input, parallel charger, PD, step-charge, flash interlock
    (`schgm-flash`), LPD (disabled on doha), SW thermal work-around.
- Keep the votable concept small: a mainline version should take
  `constant-charge-current-max-microamp`, `voltage-max-design-microvolt` and
  `charge-term-current-microamp` from a `monitored-battery` node (the series
  already honours the last one).
- DT for doha: `charger@1000` node (reg 0x1000, interrupts chg-state-change,
  usbin-plugin, usbin-icl-change, bat-ov at the numbers in `pmi632.dtsi:187-`),
  io-channels from `pmi632_vadc`, `monitored-battery = <&battery>` with
  `constant-charge-current-max-microamp = <1940000>` to start (Moto's mid
  zone) and `voltage-max-design-microvolt = <4400000>` only after the
  safety review below, otherwise 4.35 V or lower.

### Phase 2: first gauge (days to a week)

Option A (recommended first): `simple-battery` plus a small new driver or an
existing generic path that reads VBAT from the PMI632 and maps OCV to a
percentage with a table taken from `pc-temp-v1-lut` (25 degC column, resting
OCV). Gives a rough percentage, wrong under load, fine for "is it charged".
Option B (full): port QG, below.

### Phase 3: QG port (3-6 weeks)

- Write `qcom_qg.c` from scratch against the downstream register docs
  (register names in `qg-reg.h`), not by copying the votable stack. Minimum:
  read PON/good OCV and the FIFO (VBAT, IBAT), compute SoC from OCV tables
  plus coulomb counting, expose `power_supply` capacity, voltage, current,
  temperature, status, health, `charge_full`, persist state in SDAM through
  `nvmem` (mainline already has `qcom,spmi-sdam` at `pmi632.dtsi`).
- Drop: capacity learning, ESR learning, S3 tuning options, debugfs, and the
  battery-profile selection by ID resistor (both doha cells report 0 kohm; the
  two profiles are chosen by what firmware/DT says, check before porting).
- DT binding YAML for `qcom,pmi632-qg`, with profile data as a child
  `qcom,battery-data` node or, preferably, standard `monitored-battery` plus
  OCV tables (`ocv-capacity-table-0`, `ocv-capacity-celsius`), which mainline
  power_supply already parses.
- Interface with the charger: through `monitored-battery` and
  `power_supply` properties, not shared votables.

### Moto-specific behaviour to decide on

- Temperature zones (mmi-temp-zones) are the real safety limits. Port them as
  a software JEITA table in the charger driver, or as a small thermal/cooling
  device. (Corrected in #153: each row's temperature is the zone's upper
  bound, so 15-45 C is the 3 A zone on doha and 45-60 C the 1.94 A one; see
  "Corrections" above.)
- Charging limit 60-75 % and demo mode: retail feature, not needed. A sysfs
  `charge_control_end_threshold` (mainline `power_supply` ABI) is the right
  replacement if wanted; patch 05/11 in Casey's series already allows
  disabling charging.
- `force-hvdcp-5v`: PMI632 hvdcp is in the APSD logic; leave HVDCP off.

## `charge_control` state machine and the `fault:` latch (#302, 2026-12-23, desk, no phone)

Source: `drivers/power/supply/qcom_pmi632_charger.c` of the patched tree
`~/android/doha-mainline-kernel` (patches 0194/0215/0225 only touch the gauge
and level-save code, not this handler; line numbers below are that file's).

**Patch 0241 changed the VBAT rule below** (the text is the state before
it): the `on` refusal (`-EBUSY`) and the latched fault are now only above
`VBAT_OV_FAULT_UV` = 4.45 V; above min(float, 4.2 V) + 0.1 V `on` is taken
and the monitor pauses (`on paused: battery <n> uV above the float voltage
<m> uV`) until 3 checks in a row read at or below the float voltage. Both
`charge-check.sh` (`on|on\ *`) and `discharge-phone.sh` (`on*`) already
read that text as state `on`. Some of `charge-check.sh`'s REASON texts
still say "refused above 4.3 V" / "faults above 4.3 V"; they describe the
pre-0241 driver.

States (`enum`, :433-435; `charge_control` reads `<state>[ <reason>]`, :925-936):
`hands-off` (never touched, bootloader state), `on`, `off`. `reason` is a
separate 96-byte string (struct field `reason`), so `fault:` is not a fourth state: it is
state `off` plus a reason that starts with `fault: `. A paused charger is state
`on` plus reason `paused: ...` (:819-823), read back as `on paused: ...`.

What writes the file (`charge_control_store`, :938-981):
- `allow_control` off (default): every write returns `-EPERM` at :945, before
  anything else, and so do the limit attributes (:1158). The parameter is
  `0444` (:446), so it can only come from the kernel command line.
- `on` (:947-951): only if `control != CTRL_ON`, runs `pmi632_control_on()`
  (:868). It returns `-ENODEV` (dying, no battery), the IIO error, `-EPERM`
  (battery outside 2..58 C, :889), **`-EBUSY` if VBAT > min(float, 4.2 V) +
  0.1 V = 4.3 V** (:898-901, the "4.3 V refusal"), or, after
  setting `control = ON` and clearing `reason` (:904-908), `-EIO` when its own
  first `pmi632_check()` faulted straight away (:910-911). On success it
  arms the 5 s monitor (:915). A refusal leaves `control` and `reason`
  untouched (the old `off fault:` text stays). `on` while already `on`
  is a no-op that returns success without re-checking.
- `off` (:952-975): always runs, any state: disable writes, `control = OFF`,
  `paused = false`, `reason` cleared (or `fault: the disable write failed
  (<err>)` with the error returned, :964), monitor cancelled. So `off` clears a
  fault and is never blocked by one.
- anything else: `-EINVAL` (:976).

What sets `fault:` (`pmi632_fault()`, :671-681: disable write, `control = OFF`,
`reason = "fault: <why> (<val>)"`, dmesg `charging switched off: ...`). It is
called only from `pmi632_check()` (:746), which runs from the monitor every
5 s while `control == ON` (:848-858, `MONITOR_PERIOD` :216) and once at `on`
(:910): battery missing (:752), temperature unreadable or implausible (:757),
VBAT unreadable (:762), float register unreadable (:772) or above the 4.2 V
cap after we applied (:778), **VBAT > min(float, 4.2 V) + 0.1 V = 4.3 V**
(:782, the same threshold as the `on` refusal), a failed disable write while
pausing (:812), a failed apply (:831). The monitor then ends itself (:858
checks `control == ON`).

What clears it: only a later `off` (:952) or a successful `on` (:908, reason
cleared before the check). Nothing clears it by itself: after a fault the
file keeps reading `off fault: ...` until the next write, a driver unbind
(`pmi632_stop()`, :2180, sets `control = OFF` but leaves the reason) or a
reboot (`hands-off`, empty reason).

Does a fault block the next `on`/`off` in the same boot? No. Both writes are
accepted from `off fault:`. `on` fails only for its own preconditions, above
all VBAT > 4.3 V (`-EBUSY`) and 2..58 C (`-EPERM`). So a fault caused by VBAT
> 4.3 V re-faults or is refused until VBAT is back at 4.3 V or less, and then
`on` works. Note the shell sees the errno only through `echo`'s exit status
or by reading the file back.

Why c16911 saw `off fault:` ~90 s after an `on`: the `on` was taken at 4.06 V
(load sag, under the 4.3 V limit), then VBAT relaxed to 4.317 V with the load
gone and the 5 s monitor latched the fault (PMI632-CHARGER.md c16911 above).
Two consequences for scripts: a read-back of `on` straight after the write
proves nothing for a battery that is still relaxing upwards, and a restore
at > 4.3 V can only be refused.

Script check (item 648):
- `discharge-phone.sh` `rest_check` (removed 2026-12-23, backlog 671, #302
  c17402): it stopped the run when VBAT after a 5 s `on` rest was <= 4.25 V,
  but this battery rests at 4.22 V at 95 %, so the first hardware run ended
  at 95 % after 15 s. There is no rest-voltage stop any more: stops are
  capacity <= 90, the instantaneous voltage floor (3.9 V then, 3.45 V since
  #302 c18226, see below), 55 C / thermal and MAX_S.
  Selftest `rest_4v22_*` (95 %, 4.22 V keeps running until capacity 90).
- `restore()`: `on` was read back at once, so a fault ~5..90 s later went
  unseen and the run ended "done" with charging off. Fixed: `restore_watch()`
  watches the file for `RESTORE_WATCH_S` (120 s) after every restore (the
  4.15 V gate it first had skipped the 4.06 V case it was written for; removed
  after #302 c18226),
  logs `fault after restore: ... '<driver text>'` and writes `on` again,
  logging `charge_control on again` or the refusal. Selftest cases
  `fault_after_restore_*` in `discharge-run.sh` (fake driver that faults
  1.5 s after the first `on`).
- `charge-check.sh`: `chg_reason()` matched `cc = on` exactly, so `on paused: ...`
  fell into the "off" branches, and an `off fault: ...` at VBAT > 4.3 V was labelled
  "refused above 4.3 V". Fixed (2026-12-23): `on|on *` is the on branch, a separate
  `REASON fault latched` covers `off fault:*`, and `chg_verdict` no longer treats
  `on paused` as off above 4.3 V. Selftest cases `reason_on_paused_*`, `reason_fault_*`.

### If the phone-side discharge leg is SIGKILLed (backlog 746, 2026-12-23, desk)

`discharge-phone.sh` restores `charge_control on` from its own trap/timeout, and
`discharge-run.sh` writes `on` on a host signal when adb is still there. A SIGKILL
of the phone-side leg (OOM killer, `kill -9`) runs no trap, and nothing else on
mainline writes `on` afterwards. The mainline driver does not undo it either: its
probe only reads `CHGR_CHARGING_ENABLE_CMD` and logs "hands-off" (patch 0055,
`pmi632_chg_probe`, lines 1031-1110 of the .patch file, the read at ~1069 and the
`dev_info` at ~1078; 0144 and 0241 only change the log text and the control paths,
not the probe), and every write goes through `pmi632_write_check`, called from
`pmi632_charge_off`/`pmi632_charge_on` and never from probe. So a disable left by a
killed leg survives until the next `on` write or the reboot. The cover is the
bring-up timer (`androidboot.doha.timeout`) returning the phone to LineageOS, whose
downstream charger driver re-initialises charging. That the phone then charged
normally on LineageOS after the SIGKILL case is **unverified**: the p1223q-1 and
p1223q-2 returns (#302 c17821, c17981) were normal returns after a clean restore (`on`
was written back, `chg_en=01` in `p1223q-1/post.log`), so no log shows a return
with the disable bit still set, and no charging was logged on LineageOS afterwards.
Also unverified: whether the PMI632 itself clears the bit across the reboot.

### Review fixes from #302 c18226 (2026-12-23, desk, no phone)

- Voltage floor 3.9 V -> 3.45 V (`FLOOR_UV`). 3.9 V would end a `--to 40..70`
  leg early: p302q read VBAT 3.91 -> 3.70 V under ~550 mA with a PON OCV of
  3.96 V (~60 %). OCV table (patch 0055): 40 % = 3.826 V, 30 % = 3.802 V,
  0 % = 3.40 V. Loaded sag seen: 170 mV (p1223q-1, 4.05 V under -511 mA at
  90 %, 4.22 V 2 s after `on`) to ~260 mV (p302q). So at the 30 % capacity
  floor the loaded VBAT is about 3.54-3.63 V; 3.45 V stays below that and
  250 mV above the stock cut-off (`vbatt-cutoff-mv = <3200>`). The 30 %
  capacity floor is the stop; the voltage floor only catches a wrong capacity.
- A restore that is not confirmed (5 `on` retries fail, or charge_control is
  not `on*` one step after the watch ends) ends with state
  `done restore-failed: <reason>; charge_control '<text>'` and rc 11.
  `discharge-run.sh run` reads charge_control back after every `done`; if it
  is not `on*`, or the state says restore-failed, it writes `on` once more and
  returns 7.
- `OFF_WRITTEN=1` is set before `off` is written; `finish` ignores INT/TERM/HUP
  so a second signal can't cut the restore and its watch short; MAX_S and the
  watch are timed from `/proc/uptime` (`CLOCK`), not `date`.
- Host: a state stuck at `running` while adb is up (phone uptime below the
  start's, or no new `discharge.tsv` row for `DISCHARGE_STALE_S` = 60 s) means
  the phone script is gone: `on` over adb, rc 8 (was rc 5 with a wrong
  message after `max + 900 s`). `DISCHARGE_REST_S` and `PHONE_DIR` are
  validated.
- Selftest cases: `floor_default_lets_3v6_run`, `watch_runs_at_4v05`,
  `fault_after_restore_rc2` (now 11) and `_state_says_failed`,
  `on_retries_fail_*`, `signal_in_watch_*`, `time_limit_ignores_wall_clock`,
  `off_flag_before_off_write`, `host_reads_cc_back`, `host_cc_off_after_done_*`,
  `host_script_gone_{reboot,stale}_*`, `host_bad_phone_dir`, `chain_to40_*`,
  `chain_bad_rest_*`.

Hard floor of 30 %: `discharge-run.sh` clears an inherited `LEG_START`/`LEG_STOP` at
start (only `chain` sets them), `run` refuses a stop level under 30 %, and
`discharge-phone.sh` preflight refuses `STOP_PCT` under `MIN_STOP_PCT` (30). Selftest
`env_leg_stop_*`, `phone_stop_below_floor_*`.

### Why the fault latched at 4.313 V with VBAT logged at 4.24-4.28 V (backlog 672, 2026-12-23, desk, no phone)

Seen in #302 c17402 (`~/doha/mainline/logs/p1223p-aw-1-dis/fault-watch.log`):
`on` read back at second 1 (VBAT 4.3126 V, Full), then from sample 2 on
`off fault: battery voltage above the float voltage (uV) (4313343)` for
120 s while VBAT read 4.24-4.28 V. A hand-written `on` then held (chg2,
VBAT 4.25-4.30 V).

What the check compares (`pmi632_check()`, before patch 0241): one ADC5
VBAT reading (the `vbat` IIO channel, the same one `voltage_now` shows, uV)
per check, every 5 s (`MONITOR_PERIOD`) and once at `on`, against
`min(fv_uv, FV_MAX_UV) + VBAT_OV_MARGIN_UV` = 4.2 + 0.1 = 4.3 V. No
debounce, no QG value, no zone value (the zones' float isn't used here), no
units mismatch: `fv_uv` and the reading are both uV. The number in the text
is the **VBAT reading that tripped**, not the float voltage.

Why it fired: the reading was real. The cell's rest voltage at 95 % is
about 4.32 V (4.324 V at 0 mA before the run, chg1b; the ATL OCV table
gives 4.26 V at 90 % and 4.38 V at 100 %), because LineageOS and the
bootloader charge it to 4.4 V. The 4.22 V "rest" of the discharge script
was 5 s after cutting the load, still relaxing upwards (as in c16911). With
`on` the USB input took the system load again, the battery went back
towards 4.32 V, and the next check read 4.313 V. The fault then disabled
charging **and suspended the USB input** (`pmi632_charge_off()`), so the
phone ran on the battery and VBAT sagged to 4.24-4.28 V: the logged values
are the fault's own consequence, not what the check saw. The hand-written
`on` later came at a moment the battery stayed under 4.3 V.

Verdict: a driver design bug, not a reading or scaling bug. The check is
meant to catch our charger overcharging, but at 4.2 V float it puts
nothing into a cell that is above 4.2 V; the cell (rated 4.4 V) is simply
above our deliberately low cap. Latching that as a fault, and refusing
`on` above 4.3 V, means `on` can't hold on a battery charged by stock to
more than about 93 %, and charging stays off when it later drains.

Patch 0241 (merged, PR 696; run once on the phone with 0242, p1223q-1, see "Result of the phone run" below): above float + 0.1 V charging
**pauses** (`on paused: battery <uV> uV above the float voltage <uV> uV`,
the same disable and input suspend as the temperature pauses) and resumes
after `VBAT_OV_RESUME_CHECKS` = 3 checks in a row (15 s) at or below the
float voltage; `on` is accepted above it and starts paused. A latched fault
(and a refused `on`) stays only above `VBAT_OV_FAULT_UV` = 4.45 V, the cell's
4.4 V rating plus 50 mV for the ADC. Safety: a charger that ignored its
float register is still stopped at float + 0.1 V plus one 5 s check (a few
mV at 1 A into 4000 mAh), now repeatedly instead of once. Side effects to
know: while paused the input is suspended, so a battery at 4.32 V drains
to 4.2 V on the phone's load before charging resumes; scripts that expected
`-EBUSY` above 4.3 V now get `on paused: ...` (`charge-check.sh` already
treats `on *` as on). To test on the phone: `on` at >= 95 %, expect `on
paused: battery ...` and no `fault:`; resume below 4.2 V; and whether
charging restarts after a pause longer than the watchdog bite (answered in
the next section: patch 0242 pets during pauses, so the bite doesn't land).

### Pause, watchdog bite and resume (backlog 678, 2026-12-23, desk, no phone)

Open question of PR 696 c17444: a VBAT pause (patch 0241) lasts until the
battery has drained from its rest voltage (about 4.32 V at 95 %) to 4.2 V on
the phone's load, tens of minutes. Before patch 0242 nothing petted the
charger watchdog during a pause. Does charging come back after the bite?
Line numbers: `drivers/power/supply/qcom_pmi632_charger.c` in
`~/android/doha-mainline-kernel` (p1223e2) with patches 0241 and 0242
applied.

**What the bite does** (hardware data, #153 runs 1-3; downstream
`qpnp-smb5.c:2568-2590`, `smb5-reg.h:500-530`):
- Config on doha is what LineageOS/the bootloader leave: `wd_cfg=62` (bark
  interrupt on, timer on at plugin), `wd_bb=8c`
  (`BITE_WDOG_DISABLE_CHARGING_CFG_BIT`, bark field 3 = 128 s, bite field 0).
  The +81 s charging stop of #153 fits a 128 s bark counted from
  LineageOS's last pet (about 40 s before the switch-on): inference, not
  measured.
  Kernel branch `p1223q`'s driver comment (`qcom_pmi632_charger.c:246-247`)
  still says 64 s bark / 8 s bite; the next kernel branch rebuilt from
  `mainline/patches` picks up the corrected comment (comment-only drift,
  no code).
  Downstream itself writes the bite-disable bit to 0 in its mask (it relies
  on petting from the bark IRQ, `smb5-lib.c:6759-6770`), so the 0x8c isn't
  downstream's runtime value; it is the one left at our boot.
- On a bite the charger goes to DISABLE: `st1` low bits 7 (0x47 in run 1),
  status "Not charging", with `chg_en=01` (the enable command stays 1),
  `pause=00`, no latched CHGR interrupt. The limits stay: run 1 read
  `fv=3c`, `fcc=0a` throughout. So no register reset to defaults is seen;
  had the float gone back to the bootloader's 4.4 V, the check's register
  read (:813-821) would latch `fault: float voltage register above the
  cap (raw)`, which is visible.
- Not flagged in an IRQ the driver reads: the driver uses no interrupts.
  MISC `INT_RT_STS` (0x1610, `misc_rt` in `regs`, :1058) has bit 0
  wdog-snarl and bit 1 wdog-bark (downstream `pmi632.dtsi:316-326`); there
  is no bite bit. The only signature is `st1` 7 with `chg_en=01`.
- Run 1 (no pets at all): it stayed in DISABLE until the reboot, though the
  enable command was 1. #302 c17402 (p1223p-aw-1): `st1=7` in hands-off a few
  minutes after boot (no other cause: smb5's shutdown doesn't disable
  charging, `qpnp-smb5.c:3568-3584`), then several `off`/`on` cycles, and
  the final charge-check (chg2) saw "Charging", `st1` 3/4 for 78 samples.
  So some sequence of enable 0 -> 1 and pets brings it back; which step
  (the pet, the enable edge, or the pet before the edge) isn't known.
- Input suspend during the pause: downstream notes "On USB suspend, WDOG
  IRQ stops triggering" (`smb5-lib.c:2949`), so the timer may not even run
  while our pause suspends the input. Not confirmed; 0242 makes it moot.

**The resume path** (before 0242 and after): the pause branch (:862-887)
runs `pmi632_charge_off()` (:699: enable 0, input suspend, both read back)
on every check while paused. The resume (`vbat_high` cleared at :835
after 3 checks at or below `fv`) falls through to `pmi632_apply()`
(:725-759): ICL, float (:747) and FCC rewritten with read-back, input
unsuspended (:753), enable written 1 (:754-757; a real 0 -> 1 write, the
SPMI regmap is uncached and `regmap_update_bits()` sees the 0), `applied`
set (not reset by a pause; it only gates the float register check), then
`pmi632_wdog_pet()` (:898) and `charging resumed at <t> C` (:900). So the
resume does the enable edge first and the pet second, a few ms apart. If
the PMIC needs the pet before the edge, the next checks don't help: the
enable is already 1, `regmap_update_bits()` doesn't write it again, and
charging would stall with `on`, `chg_en=01`, `st1` 7 (the "silent stall"
of c17444).

**Fix, patch 0242:** pet during the pause too, right after the disable
and input suspend read back (:881-883; `pmi632_wdog_pet()` no longer
refuses `paused`, :769-783). With a pet every 5 s the bite doesn't land
in a pause, and a resume is the same as charging that was never paused,
which runs 3 and later showed working. This holds for the temperature
pauses too (same branch). Safety: while paused charging is off and the
input suspended in the registers; `off`, faults and unbind still end the
pets (the monitor only runs at `CTRL_ON`, :905-923); a hung driver stops
petting and the bite still lands. An `on` that starts paused after a
bootloader-time bite (the c17402 case) gets pets during the pause and
then the edge at resume, so it works under either reading of the
hardware.

Expected log per case (dmesg; `charge_control`; `regs`):

| Case | dmesg | `charge_control` | `regs` |
|------|-------|------------------|--------|
| Pause starts | `charging paused: battery <n> uV above the float voltage 4200000 uV` (once, :885) | `on paused: battery <n> uV above the float voltage 4200000 uV` | `chg_en=00`, `usb_il=01`; `st1` 7 is normal here (disabled by us) |
| Paused, no bite (0242) | nothing new; no `watchdog pet failed`, no WARN | unchanged (the `<n>` stays the first reading) | as above, for the whole pause |
| Resume (3 checks <= 4.2 V) | `charging resumed at <t> C` (:900) | `on` | `chg_en=01`, `usb_il=00`, `fv=3c`; `st1` low bits 3/4 (or 5 at termination) within a check or two; status Charging or Full |
| Resume after a bite (0241 without 0242, or a failed pet) | `charging resumed` as above, nothing else | `on` | `chg_en=01`, `usb_il=00` but `st1` stays 7 and status "Not charging" with VBAT under 4.2 V: the stall |
| Re-pause right after resume | `charging paused: ...` again 5-30 s later | `on paused: ...` | normal: on USB the battery relaxes back above 4.3 V (c17444 point 3); converges downwards |

**What item 676's phone run must check** (host side):
- The image carries 0242 as well as 0241 (`git log` of the kernel tree or
  the patch list in the run notes); with 0241 alone the run tests the old
  behaviour and may stall.
- A pause long enough to matter: from "charging paused" to "charging
  resumed" more than 3 min (bark 128 s plus a short bite). Log that time from
  dmesg timestamps.
- Every 30 s during the pause, and every 1-2 s for 60 s after "charging
  resumed": `charge_control`, `status`, `voltage_now`, and the `regs`
  line (`chg_en`, `usb_il`, `st1`, `wd_cfg`, `wd_bb`, `misc_rt`).
- Pass: after the resume `st1` low bits leave 7 (3, 4 or 5) within 10 s
  with `chg_en=01 usb_il=00`, and no `watchdog pet failed` or WARN in
  dmesg. Fail (stall): `on`, `chg_en=01`, `st1` 7 for more than 30 s at
  VBAT below 4.2 V; then capture `regs` and dmesg, write `off` then `on`
  by hand and record whether that recovers.

**Result of the phone run (2026-12-23, items 676/673, p1223q-chg = 0239-0242,
`allow_control=1`, timer 5400 s; #302 c17821, logs `p1223q-1*`):**
- `on` at 96 % / 4.332 V gave `on paused: battery 4332612 uV above the float
  voltage 4200000 uV`; `regs` `chg_en=00 usb_il=01 st1=47 wd_cfg=62 wd_bb=8c`.
- The pause lasted 240.6 s (dmesg 196.10 -> `charging resumed` 436.71), more than the
  128 s bark plus bite, on the phone's load (VBAT 4.33 -> 4.20 V).
- First sample after the resume (13 s later; the logger ran every 30 s): `chg_en=01
  usb_il=00 fv=3c fcc=0a st1=04`, Charging, unchanged for 60 s. No stall, no re-pause, no
  `watchdog pet failed`, no WARN in dmesg. **Answer to c17444: with 0242 charging comes
  back after a pause longer than the watchdog bite (PASS).** 0241 without 0242 was not run.
- The 10 s resume bound was not resolved (30 s interval); a 1-2 s logger would pin it down.
- SIGN stays INCONCLUSIVE: the charge-check verdict was `current_now differs only -23 mA
  between charge and no-charge state` (below the 30 mA threshold), and it read -175..-230 mA
  while `st1=04` at 4.22 V (load above the taper current). The 23 mA comes from the
  charge-check output of chg2 as quoted in #302 comment 17821 (the SIGN line itself was not
  saved; `~/doha/mainline/logs/p1223q-1-chg2/charge.tsv` has 27 samples, all `Charging`,
  current_now -168..-296 mA, no `st1` column, so the group counts cannot be recomputed from it).
  Candidate for the next run (not the official verdict): the pause stretch in
  `p1223q-1/pause.log` (8 samples, `st1=47`, current_now -183..-490 mA, mean -310 mA) against
  the charging samples in the same file (6 samples, `st1=04`, -173..-229 mA, mean -201 mA)
  gives a delta of +109 mA. That would pass the delta (> +30 mA) but fails the group size
  (>= 10 samples each; 8 and 6 here, 30 s logger). The load may differ between the two groups
  (screen state was not logged), so a 1-2 s logger with the screen state fixed is needed.
- Item 673: discharge 95 -> 90 % ran 27 min, ended on `capacity 90 <= 90`, `charge_control`
  restored to `on`, charging resumed. With fv 4.2 V charging cannot cross 4.3 V again (the
  4.33 V was the bootloader's rest voltage), so a second pause could not be provoked. What
  the logs show: the last logged capacity before charging resumed is 90 % at 4.050 V
  (`p1223q-1-dis/.../discharge.tsv`, 1636 s); dmesg has `charging on` at 2265.99 s
  (4.043 V); the next logged sample, `post.log` at up=2386.2 s (about 2 min later), already
  reads `Full`, cap=100, 4.213 V, `st1=45`. No sample in between, so the 90 -> 100 % step
  is not resolved and the time it took is unknown (at most about 2 min).

**Second phone run, p1223q-2 (backlog 733, #302; same image p1223q-chg, fresh boot, battery 95 %, `allow_control=1`, timer 5400 s, logs `~/doha/mainline/logs/p1223q-2*`):**

- **Resume latency**: `resume-latency-check.sh run p1223q-2-lat 15` (2 s samples, phone awake with a wake lock, never suspended). After boot the battery read 4.287 V and `hands-off`, st1=47; `echo on > charge_control` answered `on paused: battery 4308864 uV above the float voltage 4200000 uV` (dmesg `charging paused` at 73.87 s). The pause ended after only 15 s (dmesg `charging resumed at 25.9 C` at 89.32 s), because VBAT fell under 4.2 V on the 150-500 mA load. The first sample at 89 s already had st1=3 (charging), input current and status Charging: `RESUME dmesg_at=89s st1=+0s input=+0s status=+0s PASS`. Resolution is the 2 s sample step plus whole-second clocks, so the latency is under 2 s, within the 10 s criterion. "Under 2 s" comes from this one 15.45 s pause only (89.32 - 73.87 s in dmesg). The pause was triggered by hand: `echo on > charge_control` at 4.309 V, above the 4.2 V float voltage; the driver's own pause condition (4.3 V and up, as at boot) was not met at the boot voltage of 4.287 V. This pause says nothing about the watchdog: 15 s is far below the 72 s bark+bite window (patch 0242's comment: downstream 64 s bark + 8 s bite; `pmi632-pause-test.c` uses 72 s; the "128 s" earlier in this doc is the bark register field 3 by downstream's formula, and the observed bite in #153 came at about 80 s). The watchdog evidence stays p1223q-1's 240 s pause (first sample 13 s later at a 30 s step).
- **`resume-latency-check.sh` exit codes** (fixed after review 830, #302 c19125; the p1223q-2 run above predates the fix): 0 PASS or phone never paused; 1 FAIL (wins over 3); 2 usage or guard error; 3 INCONCLUSIVE (nothing measured, no new "charging resumed" line, unreadable log, no wake lock, possible clock skew, or refused because the cable is out). Before the fix INCONCLUSIVE returned 0. `resume-latency-check.sh selftest` runs the checks (it exits 0 on master).
- **SIGN** (`charge-check.sh run p1223q-2-chg 150 1`, screen off by `KEYCODE_SLEEP` with a wake lock; the phone slept all but one sample): `charge_control` was written `off` and `on` again to make a no-charge group at the same load; the `off` samples (st1=7) span uptime 37-75 s of `charge.tsv`, `on` is back at 77 s. 97 samples over uptime 1-150 s, i.e. a real interval of about 1.55 s: 71 with st1=4 (mean current_now -131.4 mA), 26 with st1=7 (mean -139.0 mA), delta +7.6 mA, below the 30 mA threshold: **SIGN INCONCLUSIVE** (`baseline_ua=-139019 charge_ua=-131409 delta_ua=7610`), both groups above 10 samples. The load itself moved between -41 and -222 mA from sample to sample (screen off, but radios and the idle CPU), which swamps a taper current of tens of mA at 4.27 V. The sign is still open: a charge-side check needs either a lower load than the taper current or a stage with more charge current (a lower battery, constant current, st1=1/2), as with the pause.log samples (current_now -183..-490 mA, mean -310 mA, st1=47, against -175..-230 mA while charging). SIGN at 95 % is dominated by load noise because the charge current tapers; the next try is at 40-70 % battery (backlog 742).
- Verdict line, exactly as `verdict.txt` has it: `VERDICT PASS status Charging at 4266825 uV` (reason `none: status Charging`; no re-plug was done). No `watchdog pet failed` and no WARN in `dmesg-final.txt`.

## Safety concerns

- **Default charge state.** If no driver runs, the PMIC keeps whatever the
  bootloader programmed. Not necessarily JEITA-compliant for a 4.4 V
  (high-voltage chemistry) 4000 mAh cell; do not assume.
- **Float voltage 4.4 V.** The cell (`max-voltage-uv = 4400000`) is a
  high-voltage Li-ion type. Programming a standard 4.2/4.35 V value is safe;
  programming 4.4 V without the temperature steps above is not. Use 4.2 V
  until zones exist.
- **JEITA.** PMI632 has hardware JEITA (thresholds `CHGR+0x94..`, comp
  `+0x92/93`). Check its reset defaults against the Moto zones (0, 10, 15, 45,
  60 degC) and program them explicitly. A wrong battery NTC read (see
  `battery-beta 3380`, 10 kohm) means no temperature protection: read
  `bat_therm` from VADC and compare with the downstream value before enabling
  charging.
- **Thermal.** Downstream thermal-mitigation table steps FCC from 3.6 A down
  to 0.3 A and limits charger/smb temperature to 80 degC. Mainline has no
  equivalent hook for the charger; initial cap should be 1.5 A and no
  thermal-driven increase. Charger die temp is in the VADC.
- **ICL / USB.** Never program ICL above what the cable and source advertise;
  AICL (rerun every 3 s in the SMB5 series, patch 11) must be on. Type-C Rp
  detect (`typec-legacy-rp-icl`) is relevant for non-PD chargers.
- **Fuel gauge errors** show up as wrong percentage or shutdown at 20 percent.
  Not a hazard by itself, but a gauge-driven recharge threshold must never
  stop the temperature limits.
- **Termination.** `CHG_TERMINATION_WA` exists for PMI632: without it the
  charger may fail to terminate and keep trickling at full. Iterm 194-300 mA
  must be set.
- Variants: XT2019-1 and -2 and other doha units use the same PMIC; the
  battery supplier (ATL or SCUD) is the variable, both profiles share limits.
  Tested on our unit only.

## What could be tested without risk later

(None of this now; no adb or fastboot while the owner has no USB.)

1. Read-only first: with the downstream (stock-kernel) system running, dump
   the PMIC peripherals' registers (charger 0x1000-0x16ff, QG 0x4800, SDAM
   0xb100) over `adb shell` via the SPMI regmap debugfs, with the phone on
   a charger, to capture the real defaults and the JEITA values. (Careful with
   debugfs: reading `/sys/kernel/debug/gpio` rebooted the phone, #132. Use
   regmap debugfs only on named PMIC nodes, one at a time, or read
   registers through a dedicated small test module.)
2. Mainline boot 1 (already built): add typec/vbus only; check
   `/sys/class/typec`, USB gadget works; no charger driver loaded. Watch the
   battery voltage from downstream before and after with a charger plugged.
3. Charger driver with a hard cap (FCC 500 mA, FV 4.2 V, charging off by
   default), enable via sysfs and compare against the downstream readings for
   VBAT, IBAT, USB in. Only on a phone with the display off, powered, and
   within sight; battery temperature logged.
4. Gauge: log VBAT and the downstream QG's SoC (read from the stock kernel)
   against the mainline estimate over one discharge and one charge; no write
   access needed.
5. Unit tests off-device: profile table parsing and OCV-to-SoC interpolation
   as userspace code with the DT tables.

Do not test: float voltage above 4.2 V, ICL above 1.5 A, disabling hardware
JEITA, or any run without a temperature reading.

## Effort estimate

| Piece | Estimate | Depends on |
|---|---|---|
| typec/vbus in doha DT | 0.5 day | boot 1 result |
| SMB5 in qcom_smbx for PMI632 | 1-2 weeks | SMB5 patch (Casey) |
| battery profile as `simple-battery` + OCV tables | 1-2 days | profile data (available) |
| voltage-only gauge | 3-5 days | VADC VBAT |
| full QG driver | 3-6 weeks | register docs from downstream, SDAM nvmem |
| Moto temp zones as software JEITA | 3-5 days | charger driver |
| Upstreaming (binding, review iterations) | weeks to months | maintainer queue |

## Open questions

- The pause/resume with 0242 is one run, one pause (p1223q-1: `pause.log` dmesg line 5 `charging paused` at 196.10 s, line 54 `charging resumed` at 436.71 s, `st1` 47 on lines 3-45, 04 from line 51). A second pause, and one on a cooler or fuller battery, are not run: with fv 4.2 V charging cannot cross 4.3 V again, so it needs another boot at a high rest voltage.

- ~~How the downstream QG tells the ATL and SCUD cells apart when both profiles
  have `batt-id-kohm = 0`~~: answered (#302), see "Downstream cell selection"
  below.
- ~~Whether mainline `pmi632.dtsi` exposes `bat_therm`~~: it didn't; added
  in #153 (patches 0053, 0056).
- ~~Whether Luca Weiss posted PMI632 SMB5 support after June 2025~~: no
  (#302, web search 2026-12-25). Upstream `qcom_smbx` is still not
  merged for SMB5 and has no PMI632 compatible: v7.4
  (`~/android/doha-mainline-kernel`, tag v7.4) `qcom_smbx.c` matches only
  `qcom,pmi8998-charger` and `qcom,pm660-charger` (SMB2), 1120 lines, no
  `smb5`; no `pmi632` under `drivers/power` or the power-supply bindings.
  The June 2025 v1 (Casey Connolly, "power: supply: qcom_smbx: add smb5
  support", only PM8150B) is the one where Luca said he would check PMI632.
  Newest revisions found: v1 of Robin Snyders' resend (Casey's patches,
  PM8150B/PM7250B, tested on OnePlus 7T Pro) 2026-08-11; v2 the same day;
  v4 2026-08-20 (2 patches), review by David Heidelberg until 2026-12-13,
  who then asks whether v5 (second `reg` entry for the block base) is
  still coming. No merge notice, none mentions PMI632. No Luca post on
  PMI632 charging found. Differences SMB5 vs SMB2 in that series (for a
  later PMI632 comparison, not a port): power-path status at 0x100 vs 0x600;
  own charger-status enum (INHIBIT 0, PAUSE); other overvoltage and
  hot/cold bit positions; effective ICL at 0x108 vs 0x607; ranges (PM8150B
  float 3.6-4.79 V in 10 mV, 8 A fast charge and 5 A input in 50 mA; SMB2
  3.4875-4.92 V in 7.5 mV, 4.5 A, 4.8 A, 25 mA); USB current sense 5x;
  periodic hardware AICL rerun 12 s (SMB2 3 s); HVDCP modes cleared;
  Type-C and VBUS left to the TCPM and regulator drivers. Sources below.
- ~~Whether the PMIC boot defaults are safe~~: what LineageOS and the
  bootloader leave is in the #153 hardware check (charging disabled, float
  4.4 V, 2 A, 500 mA input, JEITA and safety timer on), seen with a full
  battery only.

## Sources

- <https://patchew.org/linux/20250619-smb2-smb5-support-v1-0-ac5dec51b6e1@linaro.org>
- <https://lkml.indiana.edu/hypermail/linux/kernel/2506.2/06610.html>
- <https://lkml.indiana.edu/hypermail/linux/kernel/2506.2/07607.html>
- <https://lore.kernel.org/20240113-pmi632-typec-v2-3-182d9aa0a5b3@linaro.org/>
- <https://patchwork.kernel.org/project/linux-usb/patch/20240130-pmi632-typec-v3-1-b05fe44f0a51@linaro.org>
- <https://patchew.org/linux/20251124-pmi8998._5Ffuel._5Fgauge-v1-0-dd3791f61478@ixit.cz>
- <https://lkml.iu.edu/2511.3/01492.html>
- <https://lkml.indiana.edu/hypermail/linux/kernel/2506.2/07607.html> (Luca on PMI632 being SMB5)
- <https://lwn.net/Articles/1088294/> (v1, 2026-08-11)
- <https://ratatoskr.run/lkml/2026/08/17437779/t> (v4 thread, to 2026-12-13)
- Downstream: `drivers/power/supply/qcom/`, `drivers/power/qpnp-smbcharger-mmi/`,
  `arch/arm64/boot/dts/qcom/{pmi632,trinket-moto-common-overlay,
  trinket-doha-common-overlay,qg-batterydata-kd40-*}.dtsi`

## Level fixes 0255-0258 (#302, 2026-12-25)

(2026-12-30: 0292 and 0293 change the re-anchors and the fixed 4000 mAh, see
"Worn batteries" at the top.)

Built (kernel branch `p1237k`, out dir `~/android/doha-mainline-kernel-out-p1237k`),
not run on the phone yet. Why the level was wrong: `~/doha/mainline/logs/gauge-302-analysis.md`.

- **0255**: status Full no longer sets the count to 100 %. Charging stops at
  4.2 V, so a full charge now reads about 86-89 % (the 4.4 V profile's
  scale, the same as LineageOS). The rest re-anchor also runs at Full.
- **0256**: the time in suspend is counted (boottime minus monotonic since
  the last poll), with the S2 average current of the first valid poll after
  it (0 mA in a hold). A resume after 5 min or more asleep polls at once.
- **0257**: resume OCV re-anchor on battery: polls that counted suspend time
  with |S2 avg I| < 60 mA gather it; after 5 min the count moves 1/8 towards
  the level of S2 avg V - I x R. R is the parameter
  `qcom_pmi632_charger.ocv_r_mohm` (default 150, writable in sysfs). Each
  re-anchor logs `coulomb counter: resume OCV ...`.
- **0258**: OCV tables of both cells in the profile's 2 % steps (25 C column
  of `pc-temp-v1-lut`), picked by `/chosen` `mmi,battid` as downstream does
  (SCUD `SB18C52858`, ATL `SB18C52857`, ATL if missing or unknown). The
  probe logs `battery id ...: SCUD OCV table`. In `pc-temp-v1-lut` the two
  cells differ by up to 18 mV (60-96 %), not 2 mV as the next section says.

Host check: `mainline/patches/gauge-302-model.py` replays the 2026-12-24
night (`night-1224-ds`) through the old and new math. The old math gives
100 -> 99 % and 3977 mAh, as logged. The new math gives 89 -> 79 % from the
count alone and 89 -> 72-73 % with the re-anchor (true R 100-400 mOhm). The end
OCV estimate is 72 % and LineageOS read 74 %. The model assumes the OCV fell
in a straight line between start and end, since no S2 voltages were logged
that night; the next night run should log the re-anchor lines.

## Downstream cell selection (ATL vs SCUD, #302)

Source: our msm-4.14 fork (`~/android/doha-kernel`, branch `lts`, `f5993081c2af`).

- **Not by the battery-id resistor.** QG measures it (`get_batt_id_ohm`,
  `drivers/power/supply/qcom/qpnp-qg.c:2867-2894`) and passes kohm to
  `of_batterydata_get_best_profile` (`qpnp-qg.c:2931-2932`; the multi-profile
  variant at `:2911` is only for `multi_profile_load`). Both profiles carry
  `qcom,batt-id-kohm = <0>`
  (`arch/arm64/boot/dts/qcom/qg-batterydata-kd40-atl-4000mah.dtsi:11`,
  `...-kd40-scud-4000mah.dtsi:11`), so the resistor cannot separate them.
- **By a serial string, tried first.** `of_batterydata_get_best_profile`
  (`drivers/of/of_batterydata.c:400`) calls `get_profile_by_serialnumber`
  (`:424`, defined `:345`) before any resistor match, and returns its result
  if there is one:
  1. the device serial is the string property `mmi,battid` on `/chosen`
     (`get_battery_serialnumber`, `:318-340`), i.e. set by the bootloader in
     the DT it hands over; the kernel logs it as `Battsn = ...`. Where the
     bootloader reads it from is not in the kernel source.
  2. each child profile node has a string `serialnum`
     (`qg-batterydata-kd40-atl-4000mah.dtsi:7` `SB18C52857`,
     `qg-batterydata-kd40-scud-4000mah.dtsi:7` `SB18C52858`).
  3. a profile matches when its `serialnum` is a substring of `mmi,battid`
     (`strnstr(dev_sn, sn_buf, 32)`, `of_batterydata.c:375`).
  4. if nothing matches, the container node's `df-serialnum` (default) is used
     the same way (`:363`, `:378`). Doha's overlay sets it to the ATL string
     (`trinket-doha-common-overlay.dtsi:40-42`, over the shared
     `trinket-moto-common-overlay.dtsi:83-88`, which defaults to SCUD).
     So an unknown or missing `mmi,battid` gives ATL on doha.
  Only if neither matches does the old resistor search run
  (`of_batterydata.c:431-475`, window `qcom,batt-id-range-pct = <15>`,
  `trinket-moto-common-overlay.dtsi:84`); with both ids 0 that would be a tie.
- **Mainline meaning.** The cell is not readable from the PMIC (no id
  resistor, no gauge-side serial), so a battery-id ADC channel and two
  `simple-battery` nodes selected by resistor would not work: both would read
  the same. A per-cell split needs the bootloader's `mmi,battid` (a
  `/chosen` string; whether the mainline boot path still receives it is not
  checked). Since both profiles share limits (4.4 V, 3.6 A) and the 25 C OCV
  columns differ by about 2 mV (see Table above), the pragmatic mainline
  choice is one `simple-battery` node (the ATL data, matching doha's
  default) and no per-cell split; the temperature-dependent FCC and ESR
  differences are ignored there anyway. Revisit only if `mmi,battid` is
  available and the cells' FCC/ESR differ enough to matter. Not tested on a
  SCUD unit.
