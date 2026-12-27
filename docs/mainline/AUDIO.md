# Audio on a mainline kernel for doha (#87)

Sections 1-8: research, 2026-12-01 (#87), not tested on the phone then.
Section 0 has what #155 built and tested, section 9 the Android side
(M8a, #189). Downstream
paths are relative to `~/android/doha-kernel` (branch `lts`, 4.14); mainline
paths are relative to `~/android/doha-mainline-kernel` (v7.4 snapshot,
read only). Claims I could not verify are marked "guess".

> **Correction, 2026-12-16 (#268, #224): the microphones had no bias
> voltage on mainline until kernel patch 0122.** The codec makes the
> microphone supply with a charge pump that needs a 32 kHz clock on its
> MCLK1 input. Our device tree gave it no such clock, so every mainline
> recording before image p1217c came from an unpowered input. Statements
> below that say the codec has no MCLK, or that retail boards have none,
> were wrong, and conclusions about microphone level, gain, noise and the
> 60 Hz hum drawn from those recordings are **to be measured again**. The
> old numbers stay in this file as they were measured, labelled "no
> bias". Details, the before and after table and what is still unknown:
> section 11.

## 0. Status (#155)

Ticket #155 (2026-12-05), tested with `fastboot boot` on `<test-unit>`
(XT2019-1 reteu, Tianma panel) only. **Not tested on other variants**:
the DT hardcodes the retail/DVT2 GPIOs (stock dtbo entry 0, which both
of our units select; a unit whose bootloader picks an EVT entry would
need tlmm 123/97 instead), and nobody has tried an XT2019-2 or the Himax
unit `<himax-unit>`. A unit with a real CS48L32 should work too (the
driver's own ID), but none has been seen. Research notes: `~/doha/mainline/m5-orchestration/research/155-audio*.md`.

Speaker playback confirmed by ear by the owner on 2026-12-05
(`boot-audio-155g.img`, `<test-unit>`).

**Phase 1, the chips probe: done.** Patches 0045 (cs48l32 accepts the
CS48L31 ID) and 0046 (doha DT: regulators, i2c3 amplifiers, spi8 codec).
Run `audio155b` (log `~/doha/mainline/logs/hw/audio155b-acm.txt`):

```
cs35l41 0-0040: Subsystem ID: doha
cs35l41 0-0040: Cirrus Logic CS35L41 (35a40), Revision: B0
cs35l41 0-0041: Subsystem ID: doha
cs35l41 0-0041: Cirrus Logic CS35L41 (35a40), Revision: B0
cs48l32 spi1.0: CS48L31 revision A0 OTP4
```

No audio errors in the log. (i2c3 is the first I2C adapter in this DT, so
the amps are `0-0040`/`0-0041`; spi8 is `spi1`.)

- **The codec is a CS48L31**, not a CS48L32: the first run
  (`audio155a`) stopped at `Unknown device ID: 0x48a31`. Cirrus'
  downstream tacna MFD driver (`drivers/mfd/tacna-core.c:796`) treats
  the CS48L31 ID exactly like the CS48L32 (same patch, same child
  devices), so patch 0045 adds the ID to the mainline driver.
- Power: tlmm 125 ("1.2 V enable") and PM6125 GPIO6 ("BOB enable") are
  fixed regulators (`codec_1p2` behind S6 for VDD_A/VDD_D, `codec_bob`
  always on). S6 is fixed at 1.2 V in the DT, because the mainline codec
  driver sets no voltage and S6's default is 936 mV.
- The mainline cs48l32 driver always selects MCLK1 as the 32 kHz clock
  source (`cs48l32_configure_clk32k`); downstream used SYSCLK
  (`cirrus,clk32k-src = <3>`). Not needed to probe; see phase 2. (Later
  found: the microphone bias needs this clock, so MCLK1 must be fed. Patch
  0122 does it from PM6125 GPIO5; section 11.)
- Kernel config (`config-doha.fragment`): `SOUND`, `SND`, `SND_SOC`,
  `SND_SOC_CS35L41_I2C`, `SND_SOC_CS48L32` and `I2C_QCOM_GENI` built in
  (the test initramfs has no modules).
- The test init's report 1 has an `audio log:` section (kernel lines
  about the codec, amps, APR and ASoC) and lists the bound devices and
  `/proc/asound/cards`.

**Phase 2, speaker playback from the test init: done** (run `audio155f`,
log `~/doha/mainline/logs/hw/audio155f-acm.txt`, 2026-12-05; repeated
after the review fixes as `audio155g`, same results, no ASoC errors,
and the MI2S bit clock now stops and restarts between the two streams).
Patches:

| Patch | What |
|---|---|
| 0047 | `sm6125.dtsi`: the ADSP's `apr` node (q6core, q6afe + DAIs + clocks, q6asm MM1-3, q6adm routing), copied from `sm6115.dtsi`; q6asm SID 0x41 (downstream `msm_audio_ion` on trinket) |
| 0048 | binding: `motorola,doha-sndcard` in `qcom,sm8250.yaml` |
| 0049 | machine driver `sound/soc/qcom/motorola-doha.c` (`SND_SOC_MOTOROLA_DOHA`) |
| 0050 | doha DT: sound card (MM1, MM2, primary MI2S RX on SD0 and TX on SD1 to the codec's ASP1, codec-to-codec link ASP2 to the speaker amp), MI2S pins gpio113-116 |

The ADSP firmware answers APR: services 3 (core), 4 (AFE), 7 (ASM) and
8 (ADM) register a few seconds after `remoteproc adsp is now up`, and the
card `Motorola-doha` appears (`MultiMedia1`, `MultiMedia2`). No q6afe/q6asm
patch was needed.

How the machine driver clocks it (values from the downstream
`sm6150.c`): the AFE port is the MI2S clock provider, 48 kHz 2 x 16 bit
(1.536 MHz BCLK). The codec gets no MCLK for its main clock (the 32 kHz
clock on MCLK1 is a separate input, missing until patch 0122, section 11),
so a supply widget on `ASP1
Playback`/`ASP1 Capture` (`FLL1 from ASP1`, subsequence -1, i.e. before
SYSCLK) starts FLL1 from ASP1 BCLK at 49.152 MHz once the AFE port runs
(`.prepare` comes before the DAPM stream event) and stops it after;
SYSCLK is 98.304 MHz from FLL1. ASP2 to the amp is a codec-to-codec link
(`c2c_params` 48 kHz 2 x 16 bit, I2S, codec is clock provider); the amp's
PLL takes the 1.536 MHz SCLK; the speaker amp plays the right slot as on
stock (`cirrus,right-channel-amp`).

What the hardware reported during the test (no one listening):

- Mixer: `PRI_MI2S_RX Audio Mixer MultiMedia1` = 1, `ASP2TX1 Input 1` =
  ASP1RX1, `ASP2TX2 Input 1` = ASP1RX2, `SPK PCM Source` = ASP, `SPK
  Digital PCM Volume` 817 (0 dB), `SPK Analog PCM Volume` 10 (10.5 dB).
  Tone: 3 x 0.8 s of 1 kHz at -20 dBFS (`mainline/userspace/tone.py`),
  so (estimate, assuming about 1 V peak full scale at 0 dB amp gain)
  some 0.3 V peak at the speaker: quiet, well below its limits. The
  amp's protection firmware isn't loaded (see "Not done yet"), hence the
  low level.
- DAPM while playing, the whole chain on: `MM_DL1`, `MultiMedia1
  Playback`, `PRI_MI2S_RX Audio Mixer`, `PRI_MI2S_RX`, `Primary MI2S
  Playback`, `FLL1 from ASP1`, `SYSCLK`, `ASP1 Playback`, `ASP1RX1/2`,
  `ASP2TX1/2 Input 1`, `ASP2TX1/2 Mixer`, `ASP2TX1/2`, `ASP2 Capture`,
  `SPK AMP Playback`, `SPK ASPRX1`, `SPK PCM Source`, `SPK CLASS H`, `SPK
  Main AMP`, `SPK SPK`.
- No FLL lock timeout from the codec, no ASoC/q6 error. tinyplay:
  `Played 691200 bytes. Remains 0 bytes.`, exit 0.
- Speaker amp registers (read over I2C while playing): PWR_CTRL1 =
  0x1 (global enable), PWR_CTRL2 = 0x21 (amp on, boost on), SP_ENABLES
  = 0x10000 (ASPRX1), IRQ1_STATUS3 bit 1 = PLL locked, IRQ1_STATUS1 has
  none of the error bits (amp short, over-temperature error/warning,
  boost short/UVP/OVP). Back to 0 after the stream.
- **The amp's own monitors carry the tone.** Its current (IMON) and
  voltage (VMON) sense ADCs, routed back (amp ASP TX1/TX2 -> codec ASP2
  RX -> ASP1 TX -> MI2S TX -> MultiMedia2, recorded with tinycap while
  the tone plays), give per 100 ms: IMON rms
  `428 515 515 515 515 515 515 515 108 5 5 6 428 515 ...`, VMON
  `648 779 ... 165 10 10 10 ...`: 0.8 s on, 0.4 s off, exactly the beep
  pattern, and 72% of the energy at 1 kHz (a gated tone puts about its
  duty cycle in that one bin: 0.8 s of every 1.2 s is 67%, and the 3 s
  capture window happens to hold 22 of 30 "on" blocks, 73%; noise would
  give ~0%). So current at 1 kHz
  really flows through the speaker. Raw counts, not calibrated to amps
  or volts.

**What the owner should hear**, to confirm by ear: `fastboot boot` of a
test image built by `mainline/build.sh` (e.g. `NAME=boot-audio-155f
FW_MODEM=0 mainline/build.sh all`), then about 45-50 s after the
`fastboot boot` command (35 s of kernel uptime) three short quiet 1 kHz
beeps from the bottom loudspeaker, and 5 s later the same three beeps
again (the loopback run). Nothing from the earpiece (its amp isn't in the
card yet). `doha.noaudio` on the command line skips the test.

Test-init support (`mainline/initramfs/init.c`, step 3b): waits for
`/dev/snd/pcmC0D0p`, sets the mixer with tinymix, plays with tinyplay,
lists the DAPM widgets that are on (`/sys/kernel/debug/asoc/Motorola-doha/*/dapm`),
reads the speaker amp's registers with `I2C_RDWR` on `/dev/i2c-0`
(`CONFIG_I2C_CHARDEV`; doesn't disturb the bound driver), then does the
IMON/VMON loopback and analyses it (rms per 100 ms, Goertzel at 1 kHz).
tinyalsa (pinned `a7cd26a`, built static without plugins) comes from
`mainline/userspace/build-userspace.sh`. q6asm wants periods of a
multiple of 480 frames (`snd_pcm_hw_constraint_step`): tinycap's default
1024 fails with `cannot set hw params: Invalid argument`, so it runs with
`-p 960 -n 4`.

Not done yet (ticket steps 2b and 3):

- Earpiece: add `<&cs35l41_rcv 0>` to the codec-to-codec link (it plays
  the left slot) with a pin switch or mixer so it isn't always on with
  the speaker.
- Amp protection firmware: the stock `cs35l41-dsp1-prot.wmfw` and the
  `-spk-prot.bin`/`-rcv-prot.bin` tunings would be installed as
  `cirrus/cs35l41-dsp1-spk-prot-doha.wmfw` and
  `cirrus/cs35l41-dsp1-spk-prot-doha-{spk,rcv}.bin` (section 2.1 names,
  `wm_adsp` naming in the research notes) and selected with `SPK PCM
  Source` = DSP. Untried; until it runs, keep volumes low. Desk
  research and phone test plan: section "Amp protection firmware
  (#366)" at the end of this file.
- 32 kHz clock: the mainline cs48l32 driver selects MCLK1 as the 32k
  source; downstream used SYSCLK. **Corrected 2026-12-16:** MCLK1 was not
  fed on our DT, and the microphone supply needs it (patch 0122, section
  11). Playback doesn't need it; jack detect and DSP timers might.
- Microphones: their signal goes to the WCD937x, not to the CS48L31
  (section 2.2, corrected in #189), so they need the WCD937x on
  SoundWire and the LPASS macros, like the headset; call audio
  (section 5).
- Android: done for the speaker in #189 (section 9): the example HAL
  plays and records on this card. The Android kernel gets the same
  drivers built in through `config-doha.fragment`.

## 1. Summary

- doha has a split audio design: the SoC ADSP (APR, q6afe) feeds the
  **primary MI2S** port to a Cirrus **CS48L32** DSP codec (SPI). The CS48L32
  feeds two **CS35L41** smart amps (I2C 0x40 = receiver/earpiece, 0x41 =
  speaker) over its ASP2 port. Headphones and the headset mic go through the
  Qualcomm internal path: LPASS `rx_macro`/`tx_macro` plus a **WCD937x
  ("rouleur") on SoundWire**.
- Mainline has almost every driver: q6afe/q6asm/q6adm (APR kind, already
  used by `sm6115.dtsi`), `lpass-rx/tx/va-macro` (with `sm6115` compatibles),
  `wcd937x`, `cs35l41`, `cs48l32`, and a generic card driver `sm8250.c`.
- Missing: the ADSP boot (see `sm6125-adsp.md`), the SM6125 audio DT, a
  machine driver (or a generic-card extension) for the **codec-to-codec**
  CS48L32 to CS35L41 chain, and anything for voice calls.
- Speaker and earpiece playback is the realistic first goal. Voice call
  audio has no upstream support (section 5).

## 2. Hardware, from the downstream kernel

### 2.1 Chips and buses

All in `arch/arm64/boot/dts/qcom/trinket-doha-audio-overlay.dtsi`:

| Chip | Bus | Pins and supplies | Line |
|---|---|---|---|
| cs35l41 "rcv" (earpiece) | `qupv3_se3_i2c`, addr 0x40 | reset tlmm 123 (EVT; **tlmm 67 on retail**, see below), irq tlmm 100, VA/VP = pm6125_l9 | :236-289 |
| cs35l41 "spk" (loudspeaker, `cirrus,right-channel-amp`) | same bus, addr 0x41 | reset tlmm 119, irq tlmm 101 | :290-339 |
| cs48l32 (really a CS48L31, see section 0) | `qupv3_se8_spi` chip select 0, 20 MHz | reset tlmm 117, irq tlmm 97 on EVT boards, **tlmm 123 on DVT2 and retail** (`trinket-doha-dvt2-overlay.dts:51`), BOB enable pm6125 gpio6, 1.2 V enable tlmm 125, MCLK from pm6125 gpio5 (`tacna_mclk`, EVT1 only: retail has no MCLK), supplies pm6125_s6 / l9 | :341-433 |

`qupv3_se3_i2c` is also used by the sensor and NFC overlays, so the i2c bus
is shared. Mainline `sm6125.dtsi` already has `i2c3` (`:965`) and `spi8`
(`:1143`) (guess: same QUP engines as downstream se3 and se8).

Reset lines differ per board revision: DVT2 moves the rcv reset to tlmm 67 and
the cs48l32 irq to tlmm 123 (`trinket-doha-dvt2-overlay.dts:51-57`). Retail
units use these DVT2 values: the stock `dtbo.img` has three entries (0 = DVT2,
1 = EVT1, 2 = EVT2) and every boot log of both our units has
`androidboot.dtbo_idx=0` (`androidboot.hwrev=0xC000`). So tlmm 123 is the
codec IRQ on retail phones, not an old-board value (the first version of
this table had it backwards). ~~The PM6125 clock divider (MCLK) is disabled in
entry 0; only EVT1 uses it.~~ **Wrong, corrected 2026-12-16:** retail
boards do have a 32 kHz clock: stock switches PM6125 GPIO5 to it, and with
that pin set up on mainline (patch 0122, same pin settings as stock) the
microphones get their bias. Why the old note said "disabled" is not
known (assumption: it was read from the dtbo entry's divider node, not from
the pin). Section 11.

Firmware names the DT asks for (all exist in a build, `vendor/firmware/`,
sizes in bytes): `cs35l41-dsp1-prot.wmfw` (32876), `cs35l41-dsp1-diag.wmfw`
(31360), `cs35l41-dsp1-{spk,rcv}-prot.bin` (4260 each),
`cs35l41-dsp1-{spk,rcv}-cali.bin` (1020 each), `cs48l32-dsp1-aox.wmfw`
(154532; "always on" DSP, used for voice trigger and mic processing). The
copies are in `~/android/doha-24.0/out/target/product/amogus_doha/vendor/firmware/`
and come from the stock vendor image (guess). The fast-switch text files
(`spk_fast_switch1.txt`, ...) are downstream-only Cirrus features.

### 2.2 Audio paths

Primary MI2S carries one RX data line and two TX lines (`dai_mi2s0`,
`trinket-doha-audio-overlay.dtsi:446-450`, pins gpio113-116 as
`pri_mi2s` at :113-181). Downstream dai links
(`techpack/audio/asoc/sm6150.c`):

- `msm_tacna_be_dai_links` (`:8339-8403`): `PRI_MI2S_RX`/`TX` from
  `msm-dai-q6-mi2s.0` to `cs48l32-asp1`; the codec-to-codec links
  `CODEC-AMP-RCV` and `CODEC-AMP-SPK` from `cs48l32-asp2` to each
  `cs35l41-pcm`, I2S, CBS_CFS (the CS48L32 is the clock master towards the
  amps).
- Selected when `cirrus,tacna-dev > 0` and `cirrus,prince-max-devs == 2`
  (`:8861-8866`); doha sets both (`trinket-doha-audio-overlay.dtsi:640-645`).
  A second layout, `msm_2prince_be_dai_links` (`:8416-8450`), wires the two
  amps straight to the MI2S port: used by boards without a CS48L32.
- Clocking: the CS48L32 FLL is fed from ASP1 BCLK while playing
  (`msm_mclk_event`, `:4015-4050`), otherwise from MCLK1 (the 32 kHz
  clock on PM6125 GPIO5, section 11). The BCLK is
  1.536 MHz (`Q6AFE_LPASS_IBIT_CLK_1_P536_MHZ`, `:6139-6192`), i.e. 48 kHz,
  2 slots x 16 bit.
- Mixer paths (`etc/audio/sku_doha/mixer_paths.xml` in the vendor image):
  speaker sets `ASP2TX1/2 Input 1 = ASP1RX1/2` and `SPK PCM Source = DSP`
  (`:967-985`); handset (earpiece) sets `RCV PCM Source = ASP`,
  `ASP2TX1 Input 1 = ASP1RX1` (`:998-1003`). So speaker and earpiece are
  the amps, routed by the CS48L32 matrix.
- Headphones: `RX_MACRO RX0/RX1 MUX = AIF1_PB`, `RX_CDC_DMA_RX_0`,
  `HPHL_RDAC` (`:1010-1024`): the Qualcomm macro + WCD937x path
  (`trinket-audio-overlay.dtsi:150-165` has `wcd937x_codec` with rx/tx SWR
  slaves, included through `trinket-moto-common-overlay-base.dtsi:18`).
  `amic2` (headset mic) uses the WCD ADC2 (`:940`).
- Mics (corrected 2026-12-05, #189; the first version of this bullet
  put them on the CS48L32 inputs and MI2S TX, which is wrong): the
  built-in mics are **biased by the Cirrus codec but recorded by the
  WCD937x**. Stock `mixer_paths.xml:931-957`: `amic1` (`handset-mic`,
  the main/bottom mic by name) turns on `Tacana BIAS1A` and records
  through the WCD's ADC1 (`TX SMIC MUX0` = ADC0, `ADC1_MIXER Switch`,
  `TX_AIF1_CAP Mixer DEC0`, `TX_CDC_DMA_TX_3 Channels` = One);
  `amic3` (`speaker-mic`, the second mic) turns on `Tacana BIAS1B` and
  records on WCD ADC2 (`ADC2 MUX` = INP3); `amic2` (headset mic) is WCD
  ADC2 INP2 with the WCD's own MIC BIAS2. The `IN1LP_1`/`IN1RP_1`
  routes in the doha overlay (`:629-640`) only tie the Cirrus
  MICBIAS1A/1B outputs to those pin names; no stock path records from
  the CS48L31's inputs (guess: on doha the CS48L31 only biases the two
  built-in mics). So the built-in mics reach the ADSP over SoundWire and
  `TX_CODEC_DMA_TX_3`, never over MI2S TX, and need a DAPM link from the
  WCD's AMIC1/AMIC3 to the Cirrus MICBIAS1A/1B. Which mic is physically
  bottom or top is by the stock names only. Research notes:
  `~/doha/mainline/m5-orchestration/research/m8b-wcd937x.md`.
- Unused on doha: WSA macro and SWR, DMIC GPIOs, slimbus, all other MI2S.
  `qcom,wcn-btfm` is set (Bluetooth audio over a q6afe port; separate topic).
- `msm-cirrus-playback` (`:649-656`, AFE port 0x1000) is a Cirrus
  downstream kernel module that pushes tuning through the ADSP; no mainline
  equivalent is needed for plain playback.

### 2.3 Downstream driver stack

- Machine driver: a Motorola fork inside Qualcomm's `sm6150.c`
  (`techpack/audio/asoc/sm6150.c`, 10092 lines), compatible
  `qcom,sm6150-moto-asoc-snd` (`:8792`). Model name
  `trinket-moto-doha-card`.
- CS48L32 is driven by Cirrus's old out-of-tree "tacna" stack
  (`drivers/mfd/tacna-*.c`, `sound/soc/codecs/tacna.c`, `cs48l32.c`,
  `CONFIG_MFD_TACNA`, `amogus_doha_defconfig:2857`). Mainline's cs48l32 is a
  rewrite with a different DT binding; downstream DT cannot be reused.
- ADSP side: Qualcomm techpack (`techpack/audio/dsp`, `q6afe.c`, `q6asm.c`,
  `q6core.c`, plus `q6voice`-style `msm-pcm-voice`), APR over `q6core-audio`.

## 3. Mainline status

| Piece | Status | Notes |
|---|---|---|
| APR + q6core/q6afe/q6asm/q6adm | Present | `drivers/soc/qcom/apr.c`, `sound/soc/qcom/qdsp6/`. `sm6115.dtsi:2799-2870` already has `apr { compatible = "qcom,apr-v2"; qcom,glink-channels = "apr_audio_svc"; }` with q6core, q6afe (+dais, clocks), q6asm (+dais), q6adm (+routing). SM6125 firmware is the same older APR generation as downstream (`qcom,q6core-audio`, `trinket-audio.dtsi:34`), so the SM6115 nodes are the template (guess, because the ADSP firmware is untested). q6apm/AudioReach (GPR) is for newer SoCs; do not use it here. |
| LPASS macros | Present | `lpass-rx-macro.c:3941`, `lpass-tx-macro.c:2491` (`lpass_ver_10_sm6115`), `lpass-va-macro.c:1773` have `qcom,sm6115-lpass-*` compatibles. SM6125 downstream macro addresses: rx 0x0a440000, tx 0x0a460000 (`trinket-audio-overlay.dtsi`), wsa 0x0a480000 (unused). `sm6115.dtsi` has only `lpass_tlmm` (0x0a7c0000) so far; the macro and SWR nodes are not in mainline for any 6115/6125 board (guess, I did not check every sm6115 DTS). SM6115's LPASS is "version 1.0", the same family as trinket (guess). |
| WCD937x | Present | `wcd937x.c`, `wcd937x-sdw.c`. Needs reset gpio, `vdd-*` supplies (pm6125_l9 downstream via `cdc-vdd-ldo-rxtx`), and SoundWire master nodes under the macros. |
| cs35l41 | Present | `cs35l41.c`, `-i2c.c`, `-spi.c`, `cs35l41-lib.c`. DT binding `cirrus,cs35l41.yaml`: boost values, `cirrus,asp-sdout-hiz`, gpio config, `reset-gpios`, `VA/VP-supply`. The downstream `cirrus,fast-switch`, `cirrus,full-name`, `adsps {}` firmware nodes do not exist; DSP firmware is loaded by name from `/lib/firmware/cirrus/` through the ALSA control path (`cs_dsp` / `wm_adsp`), guess for the exact file naming (`cs35l41-dsp1-spk-prot.wmfw` style, plus a `.bin` per speaker with `cirrus,subsystem-id`). Without firmware the amp plays as a plain class-D amp (no speaker protection, so keep the volume low; risk of damaging the speaker at high level). |
| cs48l32 | Present | `sound/soc/codecs/cs48l32.c` (4067: `cirrus,cs48l32`). Posted by Richard Fitzgerald as v1-v4 in April 2025 ([v4 cover](https://lkml.iu.edu/hypermail/linux/kernel/2504.1/11997.html), [patchwork v3](https://patchwork.kernel.org/project/alsa-devel/cover/20250414085035.12469-1-rf@opensource.cirrus.com)), applied by Mark Brown as [e2bcbf99d045](https://code.amethyst.name/public-mirrors/linux/commit/e2bcbf99d045) (driver) and ac03495d7359 (binding). Merge window release: guess 6.16 (not verified). SPI only, depends on `SND_SOC_WM_ADSP`. DAIs: `cs48l32-asp1`, `cs48l32-asp2`, trace, voicectrl (`:3332-3411`). Binding `cirrus,cs48l32.yaml`: `reset-gpios`, interrupts, `vdd-a/d/io/cp`, clocks, `cirrus,in-type`, `cirrus,pdm-sup`. It declares IN1/IN2 analog and PDM inputs, no headphone output; it also exposes no SPI-visible board-specific regulator names that match downstream (`micvdd`, `MICBIAS1A` overlay nodes become binding properties). Mainline merged the codec **without** the older MFD/pinctrl series from Nov 2022 ([MFD v1](https://lkml.rescloud.iu.edu/2211.2/01060.html)); the ASP pin function config is therefore handled inside the codec, not by `tacna-pinctrl` (guess, check the binding before writing DT). |
| Generic qcom card | Present | `sound/soc/qcom/sm8250.c`: uses `qcom_snd_parse_of()` (`common.c`) to build dai links from DT `*-dai-link` nodes with `cpu`, `codec` and `platform` sub-nodes, and has compatibles for `qrb4210-rb2-sndcard` (SM4250, `data = "sm4250"`, `:230`), `qrb2210-sndcard`, `sdm660-sndcard`, `fairphone,fp4-sndcard` and `motorola,dubai-sndcard` (`:226-233`). RB2 DT (`qrb4210-rb2.dts:109-151`) is the in-tree example of a q6afe-based SM6115-family card (`SECONDARY_MI2S_RX` to the lt9611 HDMI bridge, `qcom,sd-lines` in `&q6afedai`). `sm8250_snd_startup` (`:30-85`) sets MI2S BCLK 1.536 MHz and codec CBC_CFC format for `PRIMARY_MI2S_RX`, which matches doha's primary MI2S settings except that the codec is the CS48L32, not a final amp. |
| Voice call | **Absent** upstream; ours out of tree | q6voice series as patches 0094-0120, 0150; works in 2G calls. See section 5. |

Not found in mainline: any machine driver that links a q6afe MI2S port to a
CS48L32, and any board using CS48L32 at all (`grep cs48l32 arch/arm64/boot/dts`
returns nothing outside our own doha DTS, guess for "outside").

## 4. Plan

Steps in order. Effort: S = hours, M = a day or two, L = week or more.
Risk: how likely it is to stall.

1. **Get the ADSP running** (`sm6125-adsp.md`; M, medium). Everything
   below depends on `remoteproc_adsp` booting `adsp.mbn` from the stock
   firmware, `apr` over glink, and PDR (`msm/adsp/audio_pd`). Check
   `qcom,protection-domain` in the sm6115 q6afe nodes: it needs the pd-mapper
   service in userspace (`pd-mapper` or in-kernel `qcom_pd_mapper`).
2. **Add the q6 audio nodes to `sm6125.dtsi`**: copy the `apr` subnode from
   `sm6115.dtsi:2799-2870` into the SM6125 `remoteproc_adsp` `glink-edge`.
   Add `&q6afedai` `dai@16` (`PRIMARY_MI2S_RX`) and `PRIMARY_MI2S_TX` with
   `qcom,sd-lines` (RX 1 line, TX 2 lines: downstream
   `qcom,msm-mi2s-rx-lines = <1>`, `tx-lines = <2>`, bitmask style, guess
   which numbering `qcom,sd-lines` uses: RB2 uses `<0>` for one line, so
   RX line 0, TX lines 0 and 1 = `<0 1>`) (S, low).
3. **Pin config**: the four MI2S pins (gpio113-116) as `pri_mi2s`
   functions in `sm6125.dtsi` or the doha DTS. Also tlmm 125 (CS48L32 1.2 V
   enable), pm6125 gpio5 (MCLK, `func1`; **left out of the first DT and
   added only in patch 0122, which is why the microphones were dead**, section
   11) and gpio6 (BOB enable), reset and
   irq gpios (S, low). The mainline CS48L32 driver takes `reset-gpios` and
   one regulator per supply; model the 1.2 V enable and BOB enable as
   `regulator-fixed` nodes feeding `vdd-d`/`vdd-cp` (guess).
4. **CS48L32 + CS35L41 DT nodes on spi8/i2c3** (S, low). Test with just
   `i2cdetect`-style probing: both amps answer at 0x40/0x41, the CS48L32
   reads its device id. Needs the chips powered (steps 3) and the reset
   lines right per board revision. Fully testable from an initramfs
   without the ADSP (probe only, `dmesg`, `/sys/kernel/debug/regmap`).
5. **Machine driver** (L, medium-high). Options:
   - (a) **Extend `sm8250.c` with a new compatible** (`motorola,doha-sndcard`)
     and use DT dai-links. The codec-to-codec links (`cs48l32-asp2` to
     `cs35l41-pcm`) are ordinary dai-links with no CPU in the ADSP, which
     `qcom_snd_parse_of()` builds as long as the `cpu` node is a plain
     codec dai phandle and `link->no_pcm` is not set. `sm8250_add_be_ops()`
     (`:136-148`) would force the qcom BE ops onto every `no_pcm` link, so
     the codec-to-codec links need no_pcm unset or a small patch that skips
     links without a q6 cpu dai (guess; read `common.c` first). Extra code
     needed: (1) CBP_CFP format on the CS48L32 ASP2 side towards the amps
     (DT `dai-format = "i2s"`, `bitclock-master`/`frame-master`
     properties are supported by simple-card helpers; check
     `qcom_snd_parse_of`); (2) the FLL/sysclk set-up from the downstream
     `msm_mclk_event`: BCLK in, `FLL1` locked to ASP1 BCLK (the codec needs
     `snd_soc_dai_set_sysclk`/`set_pll` calls that no DT can express).
   - (b) **New small driver** `sound/soc/qcom/sm6125-doha.c`
     (about 300 lines): copy `sm8250.c`, hardcode three links
     (PRIMARY_MI2S_RX/TX to cs48l32-asp1; cs48l32-asp2 to each amp; macro
     CDC_DMA links later), do the FLL set-up in `hw_params`. Easiest to
     get right; harder to upstream (Linaro reviewers prefer a compatible
     in `sm8250.c`, see dubai and fp4 precedents).
   - Recommendation: (b) as the first working version in our tree, then
     decide whether to fold it into `sm8250.c`.
6. **Playback test** (M, medium). `tinyplay`/`aplay` a 48 kHz stereo wav
   through `MultiMedia1` to `PRI_MI2S_RX` with mixer settings equal to the
   downstream `speaker` path (`ASP2TX1 Input 1 = ASP1RX1` etc.). First
   without DSP firmware on the amps; then load the Cirrus protection
   `.wmfw`/`.bin` from the phone (copy to `/lib/firmware/cirrus/`, guess for
   the path). Keep volume low until the protection firmware runs. This is
   the first sound, and the main sign the clocks are right.
7. **Earpiece** (S after 6): same card, `RCV` amp, mixer path `handset`.
8. **Headphones and headset mic via WCD937x** (L, high). Written, not
   tested yet: see "Headphone jack and headset microphone (#224)". The
   plan as it was: needs
   `rx_macro`, `tx_macro`, `va_macro` (maybe unused), two SoundWire masters
   under the macros, the `wcd937x` node with reset gpio and `vdd-*` supplies
   (`cdc-vdd-ldo-rxtx`: pm6125 L9 per downstream, but L9 also feeds the
   CS35L41 and CS48L32 I/O: shared rail, check), the clock framework for
   LPASS macro core clocks (`clock_audio_tx_1`/`rx_1` downstream; mainline
   uses `q6afecc` `LPASS_CLK_ID_*` and `lpass-macro-common`), MBHC jack
   detect (the WCD937x driver supports it, plus `qcom,msm-mbhc-hphl-swh`
   style properties in DT) and `RX_CODEC_DMA_RX_0` / `TX_CODEC_DMA_TX_3`
   links in the card (`sm8250.c` already knows `RX_CODEC_DMA_RX_0`,
   `:42`). Unknown: no mainline SM6115/SM6125 board has done this, so
   macro-address/clock/IRQ values come from the downstream DT only
   (`trinket-audio-overlay.dtsi:12-110`, guess about whether SM6115's
   values differ).
9. **Microphones** (M, high; corrected in #189, see section 2.2): the
   built-in mics are recorded by the WCD937x (ADC1 for amic1, ADC2 INP3
   for amic3) and reach the ADSP over SoundWire, the TX macro and
   `TX_CODEC_DMA_TX_3`; their bias comes from the CS48L31's MICBIAS1A/1B.
   So they need step 8's WCD937x, TX macro and SoundWire TX master plus
   a DAPM link to the Cirrus bias, not `PRI_MI2S_TX` (that port only
   carries what the CS48L31's ASP1 sends, e.g. the amps' IMON/VMON).
   Planned for M8b (`research/m8b-wcd937x.md` in the orchestration notes).
10. **Voice call audio**: section 5.
11. **Bluetooth SCO/A2DP audio** (separate; WCN3680 via q6afe
    `SLIMBUS`/`PCM` BT ports downstream `qcom,wcn-btfm`): out of scope here.

### DT nodes needed, in short

- `sm6125.dtsi`: `apr` under ADSP `glink-edge` (q6core, q6afe+dais+clocks,
  q6asm+dais, q6adm+routing), SM6125 LPASS macros and SWR masters (later),
  MI2S pinctrl states, `lpass_tlmm` if the macros use LPI pins.
- `sm6125-motorola-doha.dts`: `&q6afedai` primary MI2S lines, `i2c3` with two
  `cirrus,cs35l41` nodes, `spi8` with `cirrus,cs48l32`, the regulators/gpios
  above, `sound` card with dai-links, later `wcd937x`.
- Firmware to ship (userspace, not in the kernel): ADSP firmware
  (`adsp.mbn` + split files, `sm6125-adsp.md`), the `cs35l41`/`cs48l32`
  `.wmfw`/`.bin` files listed in 2.1, ADSP audio calibration (`acdbdata`,
  `vendor/etc/acdbdata`; downstream userspace loads it through the APR
  `audio_cal` interface; with q6adm/q6afe mainline there is no calibration
  path, so levels and EQ will be flat, guess).

### Userspace

- Mainline has ALSA UCM2 for qcom cards (`alsa-ucm-conf`:
  `Qualcomm/sm8250`, `Qualcomm/sdm845`), but Android's audio HAL does not
  use UCM. For Android use the AIDL audio HAL with tinyalsa and a
  hand-written mixer-path XML (`ANDROID-USERSPACE.md` section 5). The
  downstream `sku_doha/mixer_paths.xml` names (`ASP2TX1 Input 1`, etc.)
  are Cirrus tacna names; the mainline cs48l32 control names differ (check
  `amixer -c0 contents` on a live card, guess). `audio_platform_info.xml`
  (backend IDs, ACDB ids) is irrelevant.
- For a plain Linux test image (postmarketOS style), write a small UCM2
  profile `Motorola/doha` once step 6 works.

## 5. Call audio

Downstream voice goes through the ADSP voice service: `msm-pcm-voice`
(`sm6150.c:6282`, `MSM_FRONTEND_DAI_VOICEMMODE1/2`) and Qualcomm's
`q6voice.c` talk APR to the ADSP voice services (MVM, CVP, CVS). The modem
(MPSS) hands PCM to the ADSP internally; the AP only has to start the voice
session, route it to the codec backend (`PRI_MI2S_RX/TX` here) and set
mute/gain.

Mainline status:

- `sound/soc/qcom/qdsp6/` has no voice service: no q6mvm/q6cvp/q6cvs.
  `audioreach.h:472` has an `APM_SUB_GRAPH_SID_AUDIO_VOICE_CALL` constant
  for AudioReach, but that is not usable on this APR ADSP.
- Out-of-tree work exists: Stephan Gerhold and the msm8916-mainline /
  sdm670-mainline people carry a `q6voice` series (q6mvm, q6cvp, q6cvs,
  voice DAI with rx/tx port controls, TDM later), see the
  [sdm670 v6.12.3](https://gitlab.com/sdm670-mainline/linux/-/tags/sdm670-v6.12.3)
  and [v6.16.3](https://gitlab.com/sdm670-mainline/linux/-/tags/sdm670-v6.16.3)
  trees, and the user-space helper [q6voiced](https://gitlab.postmarketos.org/a-wai/q6voiced).
  The original apq8016 motivation thread is
  [lore](https://lore.kernel.org/linux-arm-msm/YaozGfiaL2RjeY9W@gerhold.net/T/).
  I found no upstream submission and no merged version (checked via web
  search only, guess that it is still out of tree in Dec 2026).
- Realistic path: backport those q6voice patches onto the SM6125 tree (they
  target the same APR/q6afe API generation as SM6115, so the effort is
  mostly rebasing, M-L), then add a `q6voiced`-style daemon in the Android
  userspace to start the voice stream when the RIL signals a call. Their
  cost: also needs the modem to run (separate item: IPA/QMI/RIL, see
  `ANDROID-USERSPACE.md` section 6), so calls are the last milestone anyway.
  Without q6voice, you get no call audio at all on this phone (the audio does
  not appear on any AP-visible port; the PCM stays inside the ADSP/MPSS).
  VoLTE (parked, owner 2026-12-15, #240) would need the same voice path for IMS audio (IMS
  media runs through the same ADSP voice services on Qualcomm; guess).

### The q6voice port: state and gaps (#266, 2026-12-22)

The port above was done (#266, 2026-12-14) and works in real 2G calls
(next section). Source: sdm670-mainline tag `sdm670-v6.16.3`, GPL-2.0,
authors and sign-offs kept (Stephan Gerhold, Vincent Knecht, Otto
Pflüger, Richard Acayan; patches 0094-0108). Ours: 0109 (uplink from
`TX_CODEC_DMA_TX_3`), 0110 (7.4 API), 0111 (APR services MVM @9, CVS @a,
CVP @b in `sm6125.dtsi`), 0112 (doha `VoiceMMode1` front end, PCM 3),
0116 (error pointer), 0119 (TX topology none), 0120 (real port format),
0150 (no 300 ms waits after an ADSP crash). Config
`CONFIG_SND_SOC_QDSP6_Q6VOICE=y`. CVD 2.3 (`qcom,cvd-v2.3`). The back-end
fixups stay at 48 kHz, so the CS48L32 FLL needs no change; the ADSP
converts from the 8 kHz voice stream. Research:
`~/doha/mainline/m5-orchestration/research/voice-266.md`.

#266's stop condition (voice session on the ADSP during a call) is met.
What is left, none of it a kernel blocker for 2G calls:

1. **Is 0119 needed?** The far side heard us only after 0119, 0120 and
   the mic supply 0122 together. With 0119 the ADSP does no echo
   cancelling or noise suppression (topology 0x10F70). Test in one call:
   set the mixer control `VoiceMMode1 TX Topology` to 69489 (0x10F71) before the
   call. If the far side still hears us, make 0x10F71 the default again
   (echo cancelling helps on the loudspeaker); if not, keep 0119 and drop
   its "not proven" note.
2. **Echo** over a longer loudspeaker call (#268): with 0x10F70 nothing
   cancels it. If the far side hears itself, item 1 is the fix to try.
3. **Playback during a call** (call-waiting tone, notifications): the
   voice mixer and the audio mixer then share `PRI_MI2S_RX`. Not tried.
4. **ADSP crash during a call**: 0150 is compiled but never hit. Test
   (no call needed): open both PCM 3 directions with `voice-hold`, then
   `echo stop > /sys/class/remoteproc/remoteproc<adsp>/state`; closing
   must return at once instead of after several 300 ms timeouts.
5. **Volume and mute** go through codec gains (`TX_DEC0 Volume`, the
   amp digital gain), not MVM/CVS commands. Stock has `Voice Rx Gain`
   and `Voice Tx Mute`; add them only if the codec route falls short.
6. **Start order**: the session starts on open, the ports in prepare.
   `research/callmic-268-3-start-order.patch` (start in prepare) stays
   unapplied unless a call loses sound at the start.
7. **Upstream**: the series is not ours to send (`UPSTREAM.md`). Our
   generic fixes 0116, 0120 and 0150 apply to the sdm670/msm8916 trees
   too; offering them to Richard Acayan (sdm670-mainline) needs the
   owner's go-ahead. The postmarketOS/Linaro codec2codec rewrite
   (announced 2026-05, no patches seen) would replace 0094-0108 when it
   lands; recheck before the next kernel rebase.

### Call audio on Android (#268, #224)

**Status (2026-12-16, image p1219c): calls work, with sound
both ways.** The owner heard the test phone's microphone on the other
phone (outgoing call, 14 s). A 69 s call on the loudspeaker had sound in
both directions. The earpiece is clear, the speakerphone button switches
to the loudspeaker and back, and hanging up on the phone ends the call.
The kernel side is in since #266 (patches 0094-0112): the ADSP voice
session runs while both directions of PCM `VoiceMMode1` (card 0 device 3)
are open.

What made the far side hear us: the microphone supply (patch 0122,
section 11; before it no recording or call held real sound) together with
the two voice fixes. Patch 0119 asks for no TX processing (topology
0x10F70, downstream's choice without calibration data) instead of 0x10F71.
Patch 0120 sends the real port format (it said 0 Hz, also for the
downlink). Which of 0119 and 0120 was needed besides 0122 is not known.
Research and fallback tests:
`~/doha/mainline/m5-orchestration/research/callmic-268.md`.

**Not tested yet:** echo and sound quality over a longer call; answering
an incoming call; rejecting a call; the order in which session and ports
start. `callmic.sh` restores the topology value it found at the start of
a run (it once put back 0x10F71 and undid 0119 for the next call).

- **Open is not enough.** Opening starts the voice session (MVM, CVP),
  but the ports behind it (`PRI_MI2S_RX`, `TX_CODEC_DMA_TX_3`), the codec
  and the amplifier only start in `.prepare`. So both PCMs need
  `hw_params` (8 kHz mono S16, the only format) and `prepare`. No
  samples are read or written.
- **In the audio HAL** (`patches/hardware/interfaces/0002-...`,
  `primary/DohaCallAudio.cpp`): `ITelephony.switchAudioMode(IN_CALL)`
  starts it and any other mode ends it, on a worker thread. Telecom sets
  the mode from dialing on (so ringback is heard) and for an answered
  call. `IModule.setMicMute()` sets `TX_DEC0 Volume` to 0. If the HAL
  dies the kernel closes the PCMs, and the next HAL process resets the
  routes. If the radio service dies, telephony drops its calls and the
  mode goes back.
- **Audio policy.** Without telephony devices the policy manager uses its
  legacy routing for calls, which only needs an output and an input on
  the primary module. Output: earpiece or loudspeaker, next section.
- **By hand:** `mainline/android/callaudio/call-audio.sh start|stop` does
  the same from the adb root shell, with the static helper `voice-hold`
  (`callaudio/build.sh`). Usage is in the script.
  `start [N]` holds the call for N seconds, default 600, 1 to 3600. The
  phone's shell is 32-bit (ANDROID-USERSPACE.md, "Shell arithmetic on the phone is 32-bit"), so N
  with 9 or more digits or a leading zero is refused with exit 2 (`bad time:
  <N> (1 to 3600, at most 8 digits, no leading zero)`), and a value outside
  1..3600 with `time: 1 to 3600 s` (PR 866, #328). `TMO` (the tinymix
  timeout, default 5 s) falls back to 5 when it is not a number, has 7 or
  more digits or a leading zero (PR 864).
  Quiet on purpose (#268, review of backlog 800, owner rule: no loud
  sounds): loudspeaker `SPK Digital PCM Volume` default 577 (-30 dB,
  about 3 % amplitude), cap 625 (-24 dB); earpiece `RCV Digital PCM Volume`
  default 625 (-24 dB), cap 673 (-18 dB). 625 was "too soft" on p1219c
  (see the earpiece section), but it stays the default because of the
  owner's no-loud-sounds rule: the earpiece test may therefore be softer
  than ideal, and the cap 673 is as far as `earpiece N` goes (769, the
  level that was good on p1219c, is refused).
  The caps are constants in the script (not environment settings); `vol`
  and `earpiece` refuse more with exit 2. The HAL's own defaults below
  (673 / 769) are a different path and unchanged. Every tinymix call runs
  under `timeout` (5 s). The script saves the gain controls it changes
  (`SPK`/`RCV` Analog and Digital, `TX_DEC0 Volume`) in `call-audio.state`
  at start and `stop` writes those values back, each write read back; a
  failure is listed ("NOT RESTORED") with exit 1 and the state file is
  kept for another `stop`. If a gain control can't be read at start,
  `start` refuses and changes nothing; a control with no saved value at
  `stop` is also listed as NOT RESTORED. Without a state file stop leaves
  the gains alone and says so. `stop` waits for the background shell's
  cleanup (up to 60 tinymix timeouts) before any `kill -9`, and the
  tinymix calls use `timeout -k` because the cleanup ignores TERM. Selftest: `mainline/android/tests/call-audio-selftest.sh`.

### Earpiece, call volume and the default route (#224)

The earpiece has its own CS35L41 (`RCV`, 0x40) on the speaker amp's link:
it plays the left slot, the speaker amp (`SPK`) the right one. Research:
`~/doha/mainline/m5-orchestration/research/earpiece-224.md`.

**Proven on p1219c** (owner listening, switched on with
`vendor.doha.callaudio.earpiece`, kernel patches 0117 and 0118, HAL 0003):
sound comes from the earpiece with the loudspeaker off; the speakerphone
button switches both ways; no amplifier errors in the kernel log. Digital
625 (-24 dB) was too soft (the p1219c observation; `call-audio.sh` still
defaults to 625 for the quiet-sound rule, see above); **769 (-6 dB, the kernel's limit) with analog
1 is good and clear.** Raised in 6 dB steps during the call.
In a longer VoLTE call on p1235-install that same level was **too quiet**
at full call volume (#982); see "Stock's gain" below.

**In image p1222b (and p1221z, p1222a), not run on a phone yet** (HAL patch 0006, kernel
patches 0127 and 0128; 0006 compiled and tested against a mock mixer, the
kernel patches compiled and checked with `dtc`). Everything below under
"Default and volume keys" and "Optional amplifier" is that.

- **Kernel, proven part.** Patch 0117 (machine driver) adds `Earpiece
  Switch` (default off) and `Speaker Switch` (default on), and limits the
  earpiece's gain: `RCV Analog PCM Volume` at most 4, `RCV Digital PCM
  Volume` at most 769 (817 with patch 0264, #982). Patch 0118 (DT) puts the amp in the card. **Never
  0118 without 0117**: both amps would play everything, the earpiece
  without a limit.
- **Policy.** Device port `Earpiece` with the speaker's address
  (`CARD_0_DEV_1`): the same PCM. That it exists makes Telecom offer
  earpiece and speakerphone. The policy engine prefers it for calls only;
  media, ringtones and alarms go to `Speaker`, also the default.
- **HAL** (`patches/hardware/interfaces/0003-...`, on top of 0002).
  `StreamPrimary::setConnectedDevices()` tells `DohaCallAudio` the device,
  `switchAudioMode()` the mode. Its worker selects the amp:
  - the earpiece only in `IN_CALL` or `IN_COMMUNICATION` (VoIP), whatever
    the policy says. So a voice message that an app plays "at the ear"
    without setting a mode comes from the loudspeaker;
  - the old switch off and read back first, then the new amp's gain, then
    its switch: never both on. If the earpiece's switch is stuck on, the
    speaker stays off, the earpiece's gain goes down, and it tries again
    (3 times, then at every next request);
  - the voice PCMs stay open during a switch;
  - speaker again at the end of a call, at HAL start, when the earpiece
    fails (the call goes on, on the speaker) and when call audio fails;
  - no `Earpiece Switch` or `Speaker Switch` in the card: neither the
    switches nor the `RCV` gains are written, all sound on the speaker.
    Telecom then still shows an earpiece that has no effect.
- **By hand:** `call-audio.sh earpiece [N]` and `call-audio.sh speaker`
  during a session of the script.

#### Default and volume keys (HAL 0006, not run)

- Calls start on the earpiece, VoIP calls too. `setprop
  vendor.doha.callaudio.earpiece false` keeps them on the loudspeaker,
  until the next reboot. (HAL patch 0004 used to keep calls on the
  loudspeaker unless this property was true; 0006 reverses it.)
- Full volume: earpiece 817 (0 dB) with analog 4 since #982 (HAL 0010 and
  kernel 0264, before that 769 with analog 1), loudspeaker 673 (-18 dB,
  12 dB below `doha-audio-init`'s cap).
- **A fresh install doesn't start there.** `ro.config.vc_call_vol_default=5`
  (`device.mk`) was meant as the highest of 5 steps, but the stream has 15
  (`dumpsys audio`: `Max: 15`, `Current: ... 5`), so calls start at a
  third. Not changed in #982: the value also sets the loudspeaker's level.
- Volume keys: the HAL applies the volume that the framework sends
  (`ITelephony.setTelecomConfig()`, index / 15) to the digital gain of
  the output in use. Loudspeaker: 20 dB range. Earpiece: 29 dB since #982,
  so that the softest levels stayed where they were. The framework sends it
  again when the output changes, if it differs from the last one.
- **Slow start on the earpiece (HAL 0010).** The framework connects the
  earpiece before it sends the earpiece's volume, so for a moment the HAL
  only knows the last output's: the speaker's, or 1 from a Bluetooth headset.
  A cellular call therefore enters the earpiece at a third at most (662). The
  next volume replaces that at once; if none comes within 500 ms, the last
  one applies. Also at the start of a call.
  Not covered: a cellular call that is on the earpiece when Bluetooth SCO is
  chosen. Nothing carries modem audio to the headset yet, so the policy
  manager leaves the primary output on the earpiece and sends it volume 1:
  the earpiece itself then plays at full volume, until SCO ends (found by
  reading, belongs to #233).
- **VoIP calls get the 9 dB too.** They don't use the volume above: the
  amplifier is at full volume (817, analog 4) and AudioFlinger scales the
  samples with the output's own volume, so there's no slow start either.

  | Index | Earpiece `RCV Digital PCM Volume` (analog 4) | Before #982 (analog 1) | Loudspeaker `SPK Digital PCM Volume` |
  | --- | --- | --- | --- |
  | 15 | 817 | 769 | 673 |
  | 12 | 771 | 737 | 641 |
  | 9 | 724 | 705 | 609 |
  | 6 | 678 | 673 | 577 |
  | 3 | 631 | 641 | 545 |

- Another full volume for tests, without a rebuild: `setprop
  vendor.doha.callaudio.spk_volume N` (loudspeaker) and
  `vendor.doha.callaudio.earpiece_volume N` (earpiece), at most 769 for
  the loudspeaker and 817 for the earpiece (769 before HAL 0010).
  The earpiece one is read at each switch to the earpiece and at each
  volume change.
- Screen off at the ear (#225) is not in the HAL. The dialer does it
  on the earpiece route; see `SENSORS.md` ("Proximity").

#### Stock's gain (#982, HAL 0010 and kernel 0264, not run)

At full call volume our amplifier gain was 9 dB below stock's:

| | Ours before | Ours now | Stock `handset` (= `voice-handset`) |
| --- | --- | --- | --- |
| Amp analog gain (`RCV Analog PCM Volume`, stock `RCV AMP PCM Gain`, same register field) | 1 (1.5 dB) | 4 (4.5 dB) | 4 (4.5 dB) |
| Amp digital gain (`RCV Digital PCM Volume`) | 769 (-6 dB) | 817 (0 dB) | never written, 0 dB after reset |
| Amp source (`RCV PCM Source`) | ASP | ASP | ASP: no protection firmware in this path either |
| Codec mixer (`ASP2TX1 Input 1 Volume`) | 0 dB, default | same | never written |
| ADSP voice volume and calibration | none | none | volume step 0 to 5 plus ACDB tables |

- Stock's values are from LineageOS's
  `device/motorola/amogus_doha/.../sku_doha/mixer_paths.xml`. The earpiece
  is on its CS35L41 alone: the WCD9370's ear output, `RX_RXn Digital
  Volume` and the companders aren't in the path, on stock neither.
- The call volume never reaches the ADSP. Our q6voice drivers send no
  `VSS_IVOLUME_CMD_SET_STEP` and register no volume or device calibration
  (`q6cvp.c`: `VSS_ICOMMON_CAL_NETWORK_ID_NONE`). The volume keys do work,
  through the amplifier's digital gain. Stock's step picks a row of the
  ACDB's volume table; what that table and the ACDB's receive processing add
  or take off at the highest step is **not known**. So equal amplifier gain
  doesn't prove equal loudness.
- **What the earlier 6 dB margin was for still partly holds.** The
  protection firmware doesn't run in this path, the level at the ear was
  never measured, and stock's ADSP may take some off before the amplifier
  (`research/earpiece-224.md`, section 3). Full scale can now reach the
  earpiece at +4.5 dB, about 1.7 V peak by that estimate: what stock's
  amplifier can give, which isn't proof that stock ever does. Hence the
  order of the first test below.
- HAL 0010 on a kernel without 0264 uses the control's maximum (769).
- `call-audio.sh` keeps its own, lower caps.
- Host test: `mainline/android/tests/doha-call-audio-hal-selftest.sh`.

**First test, phone off the ear, quiet room.** Before the call `setprop
vendor.doha.callaudio.earpiece_volume 769`: with analog 4 that is 3 dB more
than before #982. Call, volume to 15, listen from a distance, then near the
ear. Then 793 (+6 dB) and 817 (+9 dB), each time with the phone away from
the ear; the property is read at a volume change, so press volume down and up
after `setprop`. Stop at the first level that is loud or distorts. Then:
1. Speaker at 15, earpiece at 5, switch to the earpiece: no loud start.
2. A VoIP call on the earpiece, starting at a low volume: it is 9 dB louder
   than before at every step, clear at the highest.

#### Optional amplifier (kernel 0127 and 0128, not run)

Patch 0118 made the card wait for the earpiece's amplifier. On a phone
where it doesn't probe (another hardware variant, a defect) there would
be no sound card and no sound at all, calls included. Patch 0127 reads the
receiver amplifier from a property of the card and goes on with the
speaker alone if it is missing; the card then has no `Earpiece Switch`,
which is what the HAL looks for before it uses the earpiece. Patch 0128
names the amplifier in that property in the DT instead of the link's codec
list. With an older machine driver 0128 leaves only the speaker, so never
0128 without 0127.

**Check on the phone** (silent tests first, not at an ear): the kernel
refuses `RCV` analog 5 and digital 818 (770 before 0264); media and ringtone come only from
the bottom speaker; a call at full volume is on the earpiece at 817 (the mode arrives
before the device, so its first moment may come from the speaker); the
volume keys step the table above and the loudspeaker stays off; the
speakerphone button switches both ways without a loud click and without
the call audio stopping; after hanging up `Earpiece Switch` is off.

## 6. What can be tested without risk

Nothing below touches the phone's persistent state.

- Build-only: new DT passes `dtbs_check` against the cs35l41, cs48l32,
  q6afe/q6asm/q6adm and lpass-macro bindings (host only).
- `fastboot boot` of the mainline image (RAM only) once the ADSP boots:
  check `dmesg` for APR `q6core` service registration, `aplay -l` for the
  card, `i2c`/`spi` probe results for the amps and CS48L32. A bad CS48L32
  or amp power-up cannot brick (supplies and resets are only toggled), but
  the speaker amp with a wrong clock or without protection firmware can
  overdrive the speaker; keep the PCM gain low, no loud sine sweeps, and use
  the earpiece (`RCV`) path first (guess that it is the lower-risk path).
- Keep the stock Android 17 build as the default boot: all of the above is
  RAM-only boot tests.

## 7. Risks, ranked

1. ADSP does not boot or APR never comes up (blocks everything).
2. Codec-to-codec clocking: CS48L32 FLL and ASP master/slave settings are not
   expressible in DT; one wrong value and the amps stay silent with no error.
   Mitigation: read downstream `sm6150.c:4015-4050` and `:6139-6192` and
   copy the exact values (48 kHz, 16 bit, 2 slots, 1.536 MHz BCLK).
3. Amp protection firmware: without the `.wmfw`/`.bin` the speaker amp runs
   unprotected; with wrong tuning (guess) it can also be wrong. Use the
   files from the stock image only.
4. WCD937x on SM6125 has no mainline precedent (macros, SWR, MBHC).
5. No voice call audio without a q6voice port.
6. The headset jack and mic split between CS48L32 and WCD937x is guessed
   from the Android mixer XML only. Next check: dump the `dtbo.img` stock DT
   and the stock `mixer_paths.xml` of a retail unit; do not use the phone.

## 8. First concrete step

Step 4, host-only: write the doha DTS nodes (`i2c3` with two `cirrus,cs35l41`
nodes, `spi8` with `cirrus,cs48l32`, power regulators and pin states) in the
mainline tree and run `make dtbs_check` against the Cirrus bindings. It needs
no ADSP and gives the first probe test (`dmesg` on a `fastboot boot` image)
independent of the remoteproc work in `sm6125-adsp.md`.

## 9. Android: the example HAL on the card (M8a, #189)

The mainline Android product (`mainline/android/`,
`ANDROID-USERSPACE.md` section 20) plays and records through the
framework on the card from section 0. Kernel unchanged: the #155
drivers are already built in through `config-doha.fragment`.

Tested 2026-12-05 on `<test-unit>` (XT2019-1 reteu, Tianma panel) only,
unattended: `test-boot.sh run ~/doha/mainline/android/m8a-189b-adbkey
m8a-189b-run1 super`, then after `sys.boot_completed` `test-boot.sh
audio m8a-189b-run1` (runs `audio-check.sh` on the phone and
`audio-level.py` on the WAV files). Logs:
`~/doha/mainline/logs/m8a-189b-run1/` (`audio.txt`, `audio-levels.txt`,
`audio/*.wav`); the first image's run (which failed, see below) is
`m8a-189a-run1`. Not tested on other variants; the speaker path is the
same on all of them as far as the stock DT shows (section 2).

### What the product does

- **HAL**: AOSP's example AIDL HAL
  (`android.hardware.audio.service-aidl.example`, as Cuttlefish), its
  primary module now on real streams: the stub boot arguments
  (`androidboot.audio.tinyalsa.ignore_output=1`, `simulate_input=1`) are
  gone from `BoardConfig.mk`. Our own
  `rootdir/audio/primary_audio_policy_configuration.xml` replaces
  frameworks/av's generic one (44.1 kHz out, 8/16 kHz mono in): one
  output and one input mix port, both 48 kHz 16-bit stereo only (the
  machine driver clocks MI2S at a fixed 1.536 MHz, so any other rate
  fails `hw_params`; AudioFlinger resamples), devices Speaker and
  Built-In Mic. No fast, deep-buffer, MMAP or offload ports (the example
  HAL has stubs for those).
- **Two front ends.** Mainline `q6routing` keeps one back-end port per
  front-end session: routing MultiMedia1 to `PRI_MI2S_RX` and then to
  `PRI_MI2S_TX` left only TX, and every playback open failed in the
  ADSP (`m8a-189a`: `q6asm_open_write` `cmd = 0x10db4 returned error =
  0x9`, then `q6adm` "Failed to close copp"). So playback uses
  MultiMedia2 (card 0 device 1) and capture MultiMedia1 (device 0). The
  HAL takes card and device from a `CARD_<n>_DEV_<m>` device address but
  forces the built-in mic's address to `bottom`, so the mic keeps the
  default device 0 and only the Speaker port carries `CARD_0_DEV_1`.
- **ALSA period.** q6asm only accepts periods of a multiple of 480 frames,
  2 to 8 of them (capture at most 4096 bytes, i.e. 1024 frames of 16-bit
  stereo). libalsautils derives the period from the HAL's stream buffer
  (4096 frames, a power of two), and no
  `period_count`/`period_size_multiplier` pair turns that into a size
  q6asm takes. `mainline/android/patches/system/media/0001-...patch`
  adds `ro.hardware.audio.tinyalsa.period_size` (a fixed period size in
  frames) to `profile_fill_builtin_device_info()`; `device.mk` sets 960
  frames x 4 (80 ms) for both directions. The HAL's I/O threads move
  data through a pipe, so the period need not divide the 4096-frame
  buffer. `build.sh sync` applies `patches/<project>/*.patch` to the
  Android tree (once; it skips a patch that is already in), and
  `container-build.sh` refuses an image whose libalsautils lacks it.
- **`doha-audio-init`** (`rootdir/audio/doha-audio-init.sh`, started
  from `doha-audio.rc` on `post-fs`; a oneshot in #189, a running
  service since #194): the HAL never touches the mixer, so this sets it.
  (1) Starts the ADSP: its remoteproc tries at
  probe, ~1 s after power-on, before `/vendor/firmware` is mounted, and
  stays offline. The ADSP image (`adsp.mdt` + `.bNN`) comes from the
  modem partition image like the zap shader (`build.sh sync`,
  `FW_DSP=1 FW_SENSORS=0`) and goes to
  `/vendor/firmware/qcom/sm6125/motorola/doha/`. (2) Waits for the card
  `Motorola-doha`, found by its ALSA id (`/proc/asound/Motoroladoha` ->
  `cardN`: ALSA drops the `-` from the name; #194; ~3 s after the ADSP in practice). (3) Speaker gain
  cap first (#194): turns the gate `PRI_MI2S_RX Audio Mixer
  MultiMedia2` off, writes `SPK Analog PCM Volume` 10 (10.5 dB) and
  `SPK Digital PCM Volume` 769 (-6 dB: the amp's protection firmware
  still isn't loaded, so the gain stays capped; a full-scale signal
  gives about 1.5 V peak, ~0.14 W into 8 ohm, estimate) and reads both
  back. (4) Only if both took: `ASP2TX1/2 Input 1` = ASP1RX1/2, `SPK
  PCM Source` = ASP, and last the gate, MultiMedia2 = 1 ("speaker route
  on" in the log). If a cap write fails or reads back wrong, the route
  stays off and the state is `capfail`. The gate (step 4) reads
  `vendor.doha.audio.spkprot_final` (`<gen>:<state>`) and opens only on
  `<current spkprot_gen>:ready`; any other final state (`calfail`, `nofw`,
  `dspon`, ...), a final state of an older generation, and every timeout
  (apply never starts, or runs too long) keep the route off until the next setup (p1228,
  #254 c20507: calfail after an ADSP restart had opened it). (5) Capture: `MultiMedia1 Mixer
  PRI_MI2S_TX` = 1. (6) Stays running and polls every 2 s: when the
  card goes away (ADSP stopped or crashed) and comes back, or its
  control node is created anew, it sets the mixer again (#194; the
  oneshot left the card silent until a reboot). State in
  `vendor.doha.audio.mixer` (`ok`, `capfail`, `error`, `wrongcard`,
  `gone`, `nocard`), `vendor.doha.audio.card` and
  `vendor.doha.audio.setups` (count), lines in the kernel log. On
  adb-key test builds (`ro.vendor.doha.adbkey_build=1`, which
  `build.sh` sets only with `ADB_KEY`; they are `userdebug` builds that
  report `ro.debuggable=0`, so the first gate on that never fired, run 1 of
  2026-12-10) `vendor.doha.audio.test_cap_fail=1` plus a service
  restart forces the digital cap write to fail (it goes to a control
  name that doesn't exist, so nothing is written): the test of (4).
- **Card 0** (#194): the example HAL only takes card numbers (the
  Speaker's `CARD_0_DEV_1`, and card 0 for capture), so the script
  logs an error (state `wrongcard`) if `Motorola-doha` isn't card 0.
  Our card registers seconds after boot, after the ADSP, so a USB audio
  device present at boot would get card 0 first; the kernel command
  line has `snd_usb_audio.index=-2` (a slot mask without bit 0)
  so the first USB audio card never takes it (four entries until #302
  needed the room on the full 512-byte command line). snd-usb-audio is a
  module that the product doesn't ship yet, so this is for later.
- **`doha_audiotest`** (`audiotest/`, userdebug only): tone or recording
  through AAudio, i.e. through AudioFlinger and the HAL, from the shell
  (tinyplay/tinycap bypass all of that). `play` defaults to #155's tone:
  3 x 800 ms of 1 kHz at -20 dBFS, 400 ms apart, usage MEDIA (so the
  music volume scales it). `record SECONDS OUT.wav` needs root
  (RECORD_AUDIO).

### Results (`m8a-189b-run1`)

| Check | Result |
|---|---|
| Card, ADSP, mixer | `Motorola-doha` up, `adsp: running`, `doha-audio-init` mixer `ok`, all values as set |
| Policy | primary module with Speaker (`@:CARD_0_DEV_1`) and Built-In Mic (`@:bottom`), 48 kHz only |
| Framework playback | `doha_audiotest play`: 172800 of 172800 frames, 0 xruns, exit 0. AudioFlinger's MIXER thread on `AUDIO_DEVICE_OUT_SPEAKER`, 48 kHz, HAL frame count 4096, underrun counters 0. `pcm1p` RUNNING, `period_size: 960 buffer_size: 3840` |
| DAPM while playing | `MM_DL2`, `MultiMedia2 Playback`, `PRI_MI2S_RX Audio Mixer`, `PRI_MI2S_RX`, `Primary MI2S Playback`, `SPK AMP Playback` ... `SPK Main AMP`, `SPK SPK` |
| Speaker amp (I2C 0x41) | PWR_CTRL1 0x1, PWR_CTRL2 0x21 (amp and boost on), SP_ENABLES 0x10000 (ASPRX1), IRQ1_STATUS3 PLL locked, IRQ1_STATUS1 no error bits |
| IMON/VMON loopback of a framework tone (tinycap on MultiMedia1) | 94% of the energy at 1 kHz on both channels, rms per 100 ms `259 x 8, 185, 6 4 4, 169 259 ...`: exactly 0.8 s on, 0.4 s off. Current at 1 kHz flows through the speaker |
| Framework capture of that loopback (`doha_audiotest record`, MultiMedia1) | 192000 of 192000 frames, 0 xruns, 90% at 1 kHz, the beep pattern, but with dropouts (below). AudioFlinger's RECORD thread on `AUDIO_DEVICE_IN_BUILTIN_MIC`, `pcm0c` 960 x 4 |
| Framework capture of the mic route | peak 1: silence, as expected (nothing reaches MI2S TX from the mics, section 2.2) |
| Stability | audioserver and HAL pids unchanged over the test; `system_server`, `zygote64`, `surfaceflinger` kept their pids from boot to 232 s; no audio entries in the crash buffer |

The amp's monitor values are raw counts, not calibrated. Nobody listened
during these runs.

### Capture dropouts (found in M8a; cause and fix in "App recording" below)

The framework recording of the loopback has gaps of about 85 ms every
~0.6 s: rms per 100 ms `... 259 100 259 ...`, `... 249 123 ...`,
`... 220 169 ...` where the tinycap capture of the same tone stays at
259. The HAL logs `incomplete data received, inserting <N> frames of
silence` (`StreamAlsaMonoPipe::transfer`, `alsa/StreamAlsaMonoPipe.cpp:121`;
seen live during the run with N = 4096, not in the saved `logcat.txt`,
which was taken at boot). Cause: the input I/O thread reads one HAL
buffer (4096 frames, 85 ms) from ALSA at a time and writes it into a
`MonoPipe` only one buffer deep; `transfer()` reads that pipe without
waiting and pads whatever is missing with silence instead of blocking,
so whenever AudioFlinger's read comes before the ALSA read has finished
a whole 85 ms block of silence goes in. Playback has no such gap (the
output side's pipe is written by AudioFlinger and drained by the I/O
thread). A second candidate (from the review, not checked):
`StreamPrimary::transfer()` (`primary/StreamPrimary.cpp:100-130`) paces
the stream by its own clock and, when it falls behind real time, skips
the next transfer, which for input fills one whole buffer with zeros
(an emulator workaround, b/302587331, logged only at DEBUG). Fix both
when the HAL is forked (M8b, `m8-audio.md` option C): a deeper pipe or
a blocking read in `transfer()`, and no skip on real hardware. Not worth
patching the example HAL in place.

### Kernel oops in `q6asm_read` (upstream race, no change made)

In `m8a-189a-run1`, after many failed playback opens (above), the kernel
oopsed in the capture path and the phone rebooted
(`crash-console-ramoops-0.txt`):

```
Unable to handle kernel read from unreadable memory at virtual address 0000000000000040
Workqueue: qcom_apr_rx apr_rxwq
pc : _raw_spin_lock_irqsave+0x5c/0x7c
lr : q6asm_read+0x44/0x124
 q6asm_read <- event_handler <- q6asm_srvc_callback <- apr_rxwq
```

`q6asm_read` was called from the q6asm-dai event handler for a read-done
event and took a spinlock through a NULL pointer (address 0x40), most
likely the stream's `audio_client` after the stream had been closed
(guess: the HAL kept opening and closing streams on the failing card,
so a late read-done event could meet a freed client). It looks like a race
in upstream `q6asm-dai.c`/`q6asm.c` between the APR receive workqueue
and stream teardown, not something doha-specific (guess, not
reproduced). With the two-front-end layout no stream fails to open, and
`m8a-189b` ran the same captures without an oops. No kernel change in
#189; worth a look (and maybe an upstream report) if it shows up again.

### Owner listening check

Done 2026-12-11 with `m8a-194b`: the owner heard the three beeps of
each of the three tone plays of `test-boot.sh audio` (step 2), and a
song in Twelve played fine, no stutters (step 3; use AAC, `.m4a`: the
product has no MP3 decoder in its codec list yet). With the phone on
LineageOS, adb up:

1. `mainline/android/test-boot.sh run ~/doha/mainline/android/m8a-194b-adbkey <run> super`
   and wait for `sys.boot_completed` (`m8a-194b` or later, never `m8a-189b`:
   #189's init script turned the route on before the gain cap; run
   `test-boot.sh audioinit` on it first, #194). The image's bring-up timer
   reboots it 20 minutes after boot (`ro.boot.doha.timeout` 1200); `adb shell setprop
   debug.doha.timeout_stop 1` keeps it up longer.
2. Music volume to its maximum: `adb shell cmd audio set-volume 3 15`
   (`cmd audio get-max-volume 3` says 15), then
   `adb shell doha_audiotest play`: **3 quiet 1 kHz beeps, 0.8 s each,
   0.4 s apart, from the bottom loudspeaker**. Nothing from the earpiece
   (its amp isn't in the card).
3. Music at a moderate volume: `adb shell cmd audio set-volume 3 8`,
   `adb push <song>.mp3 /sdcard/Music/` (files written through
   `/sdcard` are indexed by the media store right away), then play it
   in Twelve (LineageOS's music app, in the product).
   It should play without breaks or crackle; expect it quiet and thin
   (gain capped at -6 dB, no amp protection firmware, no ADSP
   calibration).
4. `test-boot.sh back` returns to LineageOS (also after the timer's
   reboot: LineageOS can't use the mainline product's `/data`).

### Not done (M8b and later)

Built-in mics (WCD937x path, section 2.2 and step 9), earpiece (second
amp in the codec-to-codec link), headset and jack detect (WCD937x), the
amp protection firmware, a forked HAL with mixer paths per device and the
capture fix above, SELinux for the audio services, call audio (M11).

Left from #189's review: done in #194 (below); `doha-audio-init` runs the
vendor tinymix in its own SELinux domain since #231.

### #194: gain cap before the route, ADSP restart, card by name

Image `m8a-194a` (`~/doha/mainline/android/m8a-194a-adbkey`, kernel
unchanged, same command line as `m8a-189b` plus the USB audio index).
Changes, all from #189's review:
- `doha-audio-init`: gain cap set and read back before the speaker
  route; route left off if the cap fails; mixer set again after an ADSP
  restart; card found by name (items (2) to (6) and "Card 0" above).
- `audio-check.sh` finds the card by name too.
- PR 836 (#366, #256): `audio-check.sh` passes the start gain and music volume
  through `isnum` (digits only, at most 6, no leading zero) before any
  comparison and refuses before any tone is played; `audio-init-check.sh`
  flags such a value or ends INCONCLUSIVE. Reason: the phone's 32-bit `test`
  misreads 3000000000 as small, so the quiet-gain lowering was skipped.
- PR 815 (#194): `audio-init-check.sh` exits 0 PASS, 1 FAIL, 2 refused, 3
  INCONCLUSIVE, 4 NOT RESTORED (beats the others); SIGPIPE is trapped so the
  restore still runs when the host's `timeout` kills adb.
- `audio-init-check.sh` (`test-boot.sh audioinit <run>`): silent checks
  of the above, PASS/FAIL each. Opens no PCM, plays nothing: the order
  in the kernel log at boot, a forced cap-write failure (state
  `capfail`, route `Off`, no "speaker route on" line), a normal restart
  (route `On`, mixer values as set), then `echo stop`/`echo start` on
  the ADSP's remoteproc (card gone, back, set again, values as at
  boot).
- `build.sh sync` records the patches it applied per project in
  `$TREE/.doha-mainline-patches/` and undoes a removed or edited patch
  before applying the current series (tested on a scratch repo; the
  real tree's #189 patch was taken over as applied).
- `container-build.sh` fails an image whose kernel command line spills
  out of the boot header's 512-byte cmdline field (it is ~470 bytes
  now), one without the USB audio index, and one with an older
  `doha-audio-init`.

**Phone runs, 2026-12-10, test unit <test-unit> (silent checks only):**
- `m8a-194a` (run `m8a-194a-run1`): 13 pass, 4 fail. The boot-order
  check read the live `dmesg`, which AVC denials had wrapped past the
  boot lines by the time it ran; the boot log saved by `run` shows the
  right order (cap verified 22.29 s, route on 22.87 s). The three
  forced-failure checks failed because the hook was gated on
  `ro.debuggable=1`, and our adb-key test builds report
  `ro.debuggable=0` although they are `userdebug` builds: the failure was never forced and the route came on.
  The ADSP stop/start passed, no oops.
- Fixes: `build.sh` sets `ro.vendor.doha.adbkey_build=1` (vendor
  properties) only with `ADB_KEY`, `doha-audio-init` gates the hook on
  it, and `container-build.sh` fails a build where the marker doesn't
  match the key. `audio-init-check.sh` reads the boot lines from logd's
  kernel buffer (`logcat -b kernel -v tag`; `-v raw` drops the tag
  logd parsed out of the line) and requires the block to be setup 1.
- `m8a-194b` (`~/doha/mainline/android/m8a-194b-adbkey`, run
  `m8a-194b-run1`): **17 pass, 0 fail** (`audio-init.txt`; the first
  pass, `audio-init-1.txt`, still had the `-v raw` klog and failed only
  the boot check). The forced failure logged "gain cap not set; speaker
  route left off", state `capfail`, route `Off`; the normal restart
  and the ADSP restart set the mixer again with the cap before the
  route.
- Tone readback (step 5, with the owner's go-ahead, 2026-12-11, run
  `m8a-194b-run2`, `audio-levels.txt`): the same as #189 with the gain
  cap now set before the route. IMON/VMON 97% of the energy at 1 kHz,
  rms per 100 ms 258/392 (IMON/VMON; #189: 259), 0.8 s on and 0.4 s
  off three times; framework playback 172800 of 172800 frames, 0
  xruns; `SPK Digital PCM Volume` 769. Amp: PWR_CTRL1 0x1, PWR_CTRL2
  0x21, SP_ENABLES 0x10000, IRQ1_STATUS1 0x00400000 (bit 22, none of
  the error bits 6, 7, 8, 15, 17, 31; the same in both #189 runs).
  The framework capture of the loopback still has the known dropouts
  (M8b), the mic route is silent as expected. audioserver and HAL pids
  unchanged. **The owner heard all of it: three times three beeps**
  (the framework playback, the IMON/VMON loopback and the capture with
  the tone playing each play the three beeps). Step 2 of the owner
  listening check is done that way.
- Music (listening check step 3, 2026-12-11, run `m8a-194b-run3`):
  the owner played a song in Twelve at music volume 8 of 15 and heard
  it fine, no stutters. AudioFlinger at the time: 1 active track,
  1605632 frames written, underrun counters 0, `pcm1p` RUNNING, gain
  cap 769 (`af-music.txt`, `pcm-music.txt`). **The song had to be AAC
  (`.m4a`):** the product's codec list holds only
  `c2.android.inproc.aac.decoder`, so an MP3 "plays" in Twelve with no
  AudioTrack and no sound (ExoPlayer runs its clock without an audio
  renderer); #203.

### #203: software codecs (MP3 and the rest) on the mainline product

Cause: the framework's codec list (`dumpsys media.player`) held only
`c2.android.inproc.aac.decoder`. `media.swcodec` registers only the AIDL
software Codec2 store ("The HIDL software Codec2 service is deprecated
so it is not being registered"), but `Codec2Client` uses the HIDL HAL
unless `ro.vendor.api_level` is at least 202404 or
`media.c2.hal.selection=aidl` (`frameworks/av/media/codec2/hal/common/HalSelection.cpp`;
the `aidl_hal` flag is enabled in every release config). doha's vendor
API level is 28 (it launched on Pie), so the client found no store and
only the in-process APEX codec was left. ExoPlayer then has no MP3
decoder, drops the audio renderer and runs its clock in silence.

Fix: `device.mk` sets `media.c2.hal.selection=aidl` (vendor property,
as Cuttlefish and goldfish do); `container-build.sh` fails a build
without it. Checked 2026-12-11:
- by hand on `m8a-194b` (`setprop`, restart `media.swcodec` and
  `mediaserver`): 1 decoder before, 21 after;
- image `c203a` (`~/doha/mainline/android/c203a-adbkey`, based on
  #194's branch, same kernel as `m8a-194b`), run `c203a-run1`: 21
  decoders from boot (`c2.android.mp3.decoder`, aac, flac, opus,
  vorbis, amr, g711, raw, iamf, and the video decoders avc, hevc, vp8,
  vp9, av1, apv, h263, mpeg4). An MP3 in Twelve at music volume 0
  created its AudioTrack (48 kHz) and the mixer wrote frames
  (`mp3-silent.txt`); at volume 0 AudioFlinger mutes the port, so the
  track then shows inactive.
- Owner listening check, 2026-12-11, run `c203a-run2`: the MP3 played
  in Twelve at music volume 8, sounds fine (`af-mp3.txt`).
- Kernel: `~/android/doha-mainline-kernel-out-m1` no longer exists, and
  the kernel branch `doha` has moved on (PMI632 charger, QSEECOM test),
  so `m8a-194b` was built from a `KOUT` rebuilt out of the Android
  tree's own copy (`device/motorola/amogus_doha_mainline-kernel/`):
  `Image.gz` cut from `Image.gz-dtb` (sha256 `f2f0ebde...`, as in
  `kernel.mk`), the DTB, `.config` from the image's IKCONFIG, and
  `kernel.release`. Same kernel as `m8a-194a`. A new kernel needs
  `ANDROID=1 mainline/build.sh config kernel` again.

Test sequence, unattended, from LineageOS with USB adb (steps 1 to 4
and 6 play nothing):
1. `mainline/android/test-boot.sh run ~/doha/mainline/android/m8a-194b-adbkey <run> super`,
   wait for `sys.boot_completed`.
2. `mainline/android/test-boot.sh audioinit <run>`: all PASS in
   `~/doha/mainline/logs/<run>/audio-init.txt` (boot order,
   forced failure leaves the route off, normal restart, ADSP restart).
3. Read the boot block in that file: "gain cap set and verified" comes
   before "speaker route on", state `ok`, card 0.
4. If the ADSP stop/start oopsed (the `q6asm_read` race above) the
   phone reboots into LineageOS: keep `crash-console-ramoops-0.txt`.
5. **Sound, only with the owner's go-ahead:** `test-boot.sh audio
   <run>` (the #189 readback: 3 quiet tones, IMON/VMON at
   1 kHz), and after that the owner listening check below. Tones done
   2026-12-11 and heard by the owner, music checked by the owner
   (above).
6. `mainline/android/test-boot.sh back`, then CLAUDE.md's mobile-data
   steps.


### App recording: wrong port and buffer overrun (#224, 2026-12-16, p1218a)

Apps recorded zeros. Two causes, the first hiding the second:

1. **Wrong port.** `doha-audio-init.sh` connected MultiMedia1 to
   `PRI_MI2S_TX`, the speaker amplifier's monitor input (IMON/VMON, which
   is what the M8a tests above recorded). No microphone is on it. The
   mics are on `TX_CODEC_DMA_TX_3` (WCD9370 ADC1, SoundWire, TX macro
   decimator 0), which was a known gap since M8a. Now the script routes
   ADC1, its mixer, `TX DEC0 MUX`/`TX SMIC MUX0` and
   `TX_CODEC_DMA_TX_3` to MultiMedia1 (the old port off first, q6routing
   keeps one port per front end), with the values a call sets (ADC1
   volume 8, stock's). `call-audio.sh stop` used to turn ADC1 and DEC0
   off, which would have silenced a recording until reboot; it no longer
   does. The call's mute owns `TX_DEC0 Volume`; muting a call therefore
   also silences a concurrent recording (wanted).
2. **Buffer overrun.** `StreamAlsaMonoPipe::inputIoThread` wrote each
   buffer into a MonoPipe with blocking writes; MonoPipe sleeps 1.15 x
   the data's duration when the pipe holds more than 1.25 x its set
   point. The reader fell behind the card (backlog 9152-10112 frames in a
   3840-frame buffer, tinyalsa's stop threshold is off), and `transfer()`
   found the pipe empty and padded silence: 19-20 % zero frames, 11 gaps.
   HAL patch `0005` reads from the card directly in `transfer()`, as
   `StreamAlsa` does for USB; the card paces it. Backlog is at most 960
   frames and there were no gaps (longest zero run 7 frames). The clock
   emulation in `StreamPrimary` is now for outputs only. Patch 0005 also
   applies AudioManager's microphone mute to recordings.

Measured with the framework (`doha_audiotest`, AAudio) and the tone of
`micbias.sh`: 1 kHz at -52 dBFS during the tone, about -114 before it.
ADC1 volume 8 is a guess at a good level: no speech was recorded; a
quiet room reads -85 to -88 dBFS in the speech band, and the first
0.3-0.8 s after a pause can swing (bias settling).

Not tested: a real app with its own permission; enforcing with the new
script (same tool and device node as before, so the policy should allow
it); an ADSP restart; the second microphone (stock uses it for video);
whether the far end hears us while an app records (a real call; only
voice PCMs held, no gaps); the mic-mute change of patch 0005 (compiled
only); other hardware variants. Evidence: `m5-orchestration/research/
apprecord-224/`.

## 10. Built-in mics on mainline: second mic and hum (#224, m224-run8)

> **Everything in this section, and in the runs below it, was measured with
> no bias on the microphones (before patch 0122, section 11).** The "second
> mic gives no signal" finding of run8 is superseded: with bias it hears the
> test tone (-42.5 dBFS). The hum numbers are from an unpowered input and
> may not carry over; the run25 split of the hum is not yet repeated with
> bias. Old numbers are kept as measured. Do not use them as a baseline
> for microphone level, gain or noise.

Notes for the M8b mic bring-up (kernel branches are local; full write-up and
tables in `~/doha/mainline/m5-orchestration/research/mic-224.md` sections 9-12).

- Stock records the second mic only on WCD ADC2 INP3 (AMIC3) with Cirrus
  MICBIAS1B: `amic3`, `speaker-mic`, `voice-dmic-ef` and the camcorder and
  endfire paths (`sku_doha/mixer_paths.xml:949-957, 1171-1252`). INP2 is the
  headset mic with the WCD's MIC BIAS2 (`:940-947`, overlay `:624-625`). The
  mainline routing (SWR_MIC2, ADC2 INP3, BIAS1B) matches.
- m224-run8 (2026-12-15): with MICBIAS1B on, the second mic gives no signal
  on the WCD's AMIC3 or on the Cirrus IN1R, which is the other end of the same
  net: no vibration and no 60 Hz. The main mic shows both on both converters.
  So the second mic delivers no signal on this unit under mainline. Next
  check: record it on LineageOS (stock kernel), to tell a unit fault from an
  enable that stock sets outside the audio paths.
- The 60 Hz + harmonics on the main mic come from the display panel. With the
  panel off (`input keyevent 223`), the 60 Hz bin drops by ~40 dB and ADC1 at
  Volume 20 goes from about -50 to -58.6 dBFS. Backlight 0 with the panel on
  only takes off ~3 dB.
- Don't power up the Cirrus IN1L/IN1R PGAs while the WCD records. Enabling
  IN1L removes the main mic's signal from the WCD capture, and the Cirrus
  doesn't see it either. No stock path does that.
- The PRI_MI2S capture (device 0) only takes mono, and TX_CODEC_DMA_TX_3 is
  still one channel: a two-DEC capture returns DEC0 in both channels.

### Follow-up: same captures on stock LineageOS 24.0 (#224, section 13 of mic-224.md)

- Stock with the `amic3` path (tinymix + tinycap, audioserver stopped) does
  not hear the vibration on mic 2 either, but stock's vibration is weak (main
  mic only 2.4x at 205 Hz), so it does not separate a dead mic from a deaf one.
  Stock mic 2 has a higher noise floor (-73 dBFS settled) than mainline's
  (-80..-84), so ADC2 INP3 sees more on stock with identical controls.
- The 60 Hz hum is a mainline issue: stock main mic has 80x less 60 Hz (bin
  0.1-0.3 vs 20), screen on or off. Look at mainline's bias/ADC/SoundWire
  coupling rather than the panel alone.
- Stock regulators during capture: Cirrus `VOUT_MIC` on at 3.0 V; no GPIO or
  load switch for mic 2 in the pinmux. Never `cat /sys/kernel/debug/gpio` on
  the stock kernel: it panics with an SError.

> **Read runs 9-15 with run16 in mind.** In every one of them, "idle" meant the setup wizard on screen, which redraws at about 62 fps (about 70 GPU jobs/s). So the CPU-idle and WFI conclusions of runs 11-13, run13's "something busy loops change besides core idle", and run15's idle 6.6 / busy 0.15 are superseded by runs 16-17: the hum follows GPU jobs, and an idle launcher with no frames is at stock level. Busy big cores probably lowered it by changing the rail load the GPU pulses ride on. The measured numbers themselves still stand.

### #224 run9: L9A system load (section 15 of mic-224.md)

- Hypothesis: L9A (shared panel/WCD/Cirrus 1.8 V rail) gets no load vote on
  mainline and sits in low-power mode. Kernel branch `mic-224-l9a` (patch
  `docs/mainline/224-l9a-system-load.patch`, not in the product set) gives it
  `regulator-allow-set-load` and `regulator-system-load = <100000>`.
- Result: the 60 Hz bin on the main mic drops only about 2.6x (m1-ctl 19.75 to
  7.5, h1 147 to 56; stock 0.1-0.3), panel off still removes it. Not the main
  cause. PMIC regmap reads (0x4808 `87`, 0x4845 `07`) are the same on L9 and
  L14 and can't be read as a mode. Next: L14A/S6A, panel drive, grounding.

### #224 run10: L14A + S6A system loads on top of L9A (section 16 of mic-224.md)

- Kernel branch `mic-224-l14` (patch `docs/mainline/224-l14-s6a-system-load.patch`, not
  in the product set): L14A 650 mA (stock WCD buck vote), S6A 150 mA (no stock value
  found), on top of the L9A load. Image `m224i-adbkey`.
- Result: no change. 60 Hz bin m1-ctl 6.1 / 9.5 (two captures), h1 72.9 / 57.4, panel
  off 0.24; run9 7.5 / 55.6, stock 0.1-0.3. Run-to-run spread is about 1.5x. Hypothesis 2
  is ruled out; next: panel drive, grounding.

### #224 run11: touch unbind (section 18 of mic-224.md)

- Unbinding the FT8719 touch driver with the panel on does not change the hum: it is 0.2
  (stock level) for the first ~2 minutes after boot, touch bound or unbound, then steps to 6-10
  and stays, whatever the touch state. Touch scan is not the source.
- The hum vanishes (0.07) while all 8 CPUs run busy loops and returns when they idle: the source
  is the SoC idle/wake pattern at the frame rate, not the panel. cpu0 has no cpuidle states in
  mainline. Next: per-cluster loops, performance governor, idle states in DT.

### #224 run12: which CPU idle state (section 19 of mic-224.md)

- Image `m224i-adbkey` has no cpuidle driver (`current_driver` none, no `cpu*/cpuidle`): kernel
  patch 0083 is not in it, so the cluster/core idle-state toggle could not be run. Idle is plain WFI.
- Nothing switches on at ~130 s: the hum appears at uptime 142-153 s, when boot work ends and the
  CPUs go idle. Busy loops on all 4 CPUs of one cluster remove it (big 0.09, little 1.3, three
  little CPUs 3.2); one or two busy CPUs, or the performance governor, do not (7-9). Only cpu0 and
  cpu4 online: 1.0. So the hum follows CPUs sitting in WFI at the frame rate. Next: cpuidle
  states (0083 / PSCI domains) or `idle=poll`.

### #224 run13: deep idle on (section 20 of mic-224.md)

- Image `m224j-adbkey` = m224i plus kernel patch 0083 (branch `mic-224-idle`): `psci_idle`, CPU power
  collapse and both cluster domains entered. Hum with deep idle on: m1-ctl 4-8, h1 35; with the CPU
  states disabled 9 and 75. Not the fix (1.5-2x at most, near the spread); stock is 0.1-0.3. Busy
  cores still remove it (run12), so the cause is something busy loops change besides core idle.

### #224 run14: the idle wake storm is the NFC IRQ, not the hum (section 22 of mic-224.md)

- Mainline idle had ~95k interrupts/s: irq 159 `nxp-nci_i2c` (PN553, level GPIO, chip never brought up) 45-50k/s plus the
  matching IPIs; LineageOS ~3.5k/s. Unbinding the NFC driver removes it (cores sleep like on LineageOS) but the hum is
  unchanged (60 Hz bin 5.7-6.8 vs 4.9). Wake rate is not the cause. Fix the NFC node separately (disable in DT).

### #224 run15: DDR/bus votes do not follow the hum (section 23 of mic-224.md)

- Only the GPU has a devfreq node; the CPU bwmon has no knob. Interconnect votes are identical idle vs 4 busy big cores (bwmon
  stays at its lowest OPP), and the idle GPU already holds ebi peak 5.4 GB/s. Raising it to 14 GB/s via the GPU's `min_freq`
  leaves the hum at 8-11 (idle 6.6, busy 0.15). `0x2008` flickers 0x97/0x9f at random: not a vote. DDR/MX vote hypothesis dead.

### #224 run16: the hum exists only while an app redraws at 60 fps (section 24 of mic-224.md)

- The setup wizard (idle in all earlier runs, incl. the stock reference) redraws every frame: 62 fps composed on mainline
  (gpu-irq 70/s), 61 fps on LineageOS (kgsl 90/s). With the wizard disabled and an idle launcher (0 frames) the mainline hum is
  gone (60 Hz bin 0.1-0.3 vs 5-6, five transitions each way). GPU max_freq = 320 MHz changes nothing (idle GPU already there).
  Redraw is necessary, not sufficient (stock draws the same and is clean): next, split GPU render vs DPU commit/scanout.

### #224 run17: the hum follows GPU jobs per second, not commits, area or CPU work (section 25 of mic-224.md)

- Hum per GPU interrupt/s is constant (0.08-0.11 in 60 Hz bin): SurfaceFlinger GPU composition (overlays off) doubles gpu-irq
  70 -> 126/s at the same 62 fps and doubles the hum (5.8 -> 11.7); a 120x120 view hums as much as full-screen; CPU-drawn full-screen
  buffers (few GPU jobs) hum little; a powered but idle GPU hums not (0.8). Verdict: GPU job execution, not DPU commit or CPU.

### #224 run18: no per-job power transitions on mainline; no runtime knob removes the hum (section 26 of mic-224.md)

- ftrace at 71 GPU jobs/s: no clk, regulator, genpd-level or GPU interconnect change per job, GPU stays runtime-active, devfreq
  re-targets the same OPP (no-op; `idle_clamp` is off). Pinning 320/950 MHz, `userspace` governor, runtime-PM `control=on` and a
  CPU latency QoS left the hum at 6-11 (950 MHz and QoS 0 louder). The cause is the GPU's own load per job on its rail; next: skip the
  GMU_AO CGC writes for A610 (stock skips them), compare per-job GPU time with kgsl, GPU PLL MX vote.

### #224 run19: skipping the GMU_AO CGC writes on A610 does not change the hum (section 27 of mic-224.md)

- Kernel branch `mic-224-cgc` (local) skips the three GMU_AO CGC writes in `a6xx_set_hwcg()` for gmu-wrapper GPUs, as kgsl does
  (`adreno_a6xx.c:646`). Hum unchanged: wizard 6.2-6.7, overlays off 12.0, idle launcher 0.5-0.7. Next: GPU PLL MX vote, CX rail mode.

### #224 run20: stock LineageOS has no hum at the same GPU job rates (section 28 of mic-224.md)

- kgsl trace on stock 24.0 (root, `doha.anim`), 60 Hz bin:

| load | GPU jobs/s | per-job GPU time | stock | mainline (run17) |
|---|---|---|---|---|
| idle launcher | 0 | - | 0.13-0.16 | 0.2-0.5 |
| HwSmall | 70 | ~30 us | 0.13-0.18 | 5.2-5.6 |
| HwFull | 89 | 0.94 ms mean | 0.10 | 5.4-5.5 |
| HwFull, overlays off | 150 | 1.15 ms mean | 0.14-0.16 | ~12 |

- Stock runs 820 MHz and does one clock on/off (ACTIVE<->NAP) per job, 136-273/s, no SLUMBER, no per-job rail events. So stock does more
  per-job clock gating than mainline and has no hum: per-job power transitions are not the cause. Mainline's wizard jobs take
  2.76 ms at 320 MHz, about 100x stock's ~30 us for a small job. Next: measure mainline per-job GPU time per activity (HwSmall vs
  HwFull, `msm_gpu_submit_retired`).

### #224 run21: the hum barely follows GPU job length (mic-224.md sections 28-29)

- Mainline at 320 MHz, one app pid (`doha.anim`), no SurfaceFlinger GPU jobs, 60 Hz bin:

| load | GPU jobs/s | per-job GPU time | 60 Hz bin |
|---|---|---|---|
| idle | 0 | - | 0.36, 0.49 |
| HwSmall | 61 | 95 / 124 us | 4.57, 3.84 |
| HwFull | 61-62 | 5.49 / 5.63 ms | 5.69, 7.03 |

- 50x longer jobs give about 1.5x the hum (2 windows per state), so most of the hum does not follow GPU execution time.
  It is fixed per job or per frame: at one job per frame this run can't tell which (see run23). Mainline's small jobs are
  short (0.1 ms), so run20's "100x longer jobs" idea is refuted. Desk follow-up with ranked probes (CPU wake chain per job,
  per-frame GPU-SMMU unmap, clocked idle vs stock's NAP): mic-224.md section 29.

### #224 run22b: per-frame SMMU unmap seen (not the cause, see run24); CPU and autosuspend probes inconclusive (mic-224.md sections 29, 31)

- HwSmall at ~61 jobs/s, 60 Hz bin: baseline 4.16, 4.16, 4.86; busy loop on cpu4 6.91; the same loop with the GPU IRQ, `gpu-worker`
  and unbound workqueues moved to cpu4 4.90, 4.89; GPU `autosuspend_delay_ms=0` 9.98, 8.02.
- One or two windows per state with about +/-1 noise, and the autosuspend run sat at 950 MHz instead of 320, so these only exclude
  large effects. The busy loop alone did raise the hum by about 2.5 (one window); why is not known.
- Each app frame closes an imported buffer: `msm_gem_close` -> `put_iova_spaces` -> page-table unmap and TLB flush, with 7
  `rpm_usage` and 1 `rpm_resume` on the GPU SMMU (59a0000). kgsl keeps its mappings.

### #224 run23: void for the SMMU question; frames without GPU jobs still hum (mic-224.md section 31)

- Test kernel 44ab0f3a6 (local) skips that unmap with `msm.keep_iova_on_close=1`. In that state the trace had 121-126
  `msm_gpu_submit` per 2 s but **no flush and no retired events**: the app's jobs failed, so the lower hum (2.5-4.5, mean 3.1, n=5,
  against a mean of 5.1 with the param off, n=3) says nothing about the unmap. `msm_gpu_submit` fires before the ioctl can
  fail: count `msm_gpu_submit_retired` instead.
- The kept mappings also leak the buffers until reboot (GEM Active 309 MB to 1.08 GB), because the vm_bo holds a reference on the
  object. Don't use that kernel with the param on.
- 60 frames/s without app GPU jobs still hums at about 3, against 0.2-0.5 idle (run24 confirms it, at about 4). So part of the hum follows the frame, and run17's
  "follows jobs, not display commits" is weaker than written.
- Next, run24: 12 interleaved windows per state, comparing upstream, importing our own buffers without the foreign dma-buf path
  (missing in `msm_gpu_driver` with `separate_gpu_kms=1`), and that plus a bounded version of the kept mapping.

### #224 run24: the hum follows the frames, not the GPU jobs, the buffer import or the SMMU unmap (mic-224.md sections 31-33)

- Kernel mic-224-run24 (2e51a9835, local): `msm.gpu_self_import` (no foreign dma-buf import of our own buffers) and a bounded
  `msm.keep_iova_on_close`. Interleaved 10 s windows in one boot, HwSmall at 60 frames/s, GPU at 320 MHz, quiet room. Traces
  before (and for S2 also after) the main block confirmed each state: attach per job 0.87 / 0 / 0, SMMU `rpm_usage` per job 6 / 6 / 0.

| state | windows | 60 Hz hum, mean (SD) |
|---|---|---|
| S0 upstream | 12 | 4.02 (0.38) |
| S1 self-import | 12 | 4.03 (0.51) |
| S2 self-import + kept mapping | 12 | 4.13 (0.34) |
| C, control: frames whose app GPU jobs all fail | 6 | 3.97 (0.10) |
| S0 next to C | 6 | 3.98 (0.77) |
| idle launcher | 4 | 0.52 (0.02) |

- S0-S2 = -0.12 (95 % CI -0.46 to +0.23), S0-S1 = -0.01 (-0.41 to +0.39). The import and the unmap have no detectable effect on
  the hum: at most about 10 % of it.
- Without any completed app GPU job the hum is the same (the app still makes 60 failing submit calls per second): S0-C = +0.01 (-0.80 to +0.82, and that interval is optimistic: 2 app launches per
  state). So runs 17 and 21 blamed the GPU job for what follows the frame.
- **Deviation from the plan:** the rule set beforehand rejects windows with more than 3 SurfaceFlinger GPU jobs/s, and by it all 48
  app windows are invalid. SurfaceFlinger made 9.6-10.0 jobs/s (0.07 ms each) in every one of them, also in C; runs 18 and 22b had
  the same. The rule was meant for GPU composition (about 50/s). The table uses a limit of 15/s, chosen after seeing the data;
  no other rule was changed. These ~10 jobs/s are not excluded as a cause here (run25 below: refuted as sole cause).
- Next: split the frame itself: display commits, SurfaceFlinger and app CPU wakeups, and SurfaceFlinger's ~10 small GPU jobs/s.

### #224 run25: page flips are about a third of the hum, CPU wakeups a fifth; parked (mic-224.md sections 34-35)

- Run25 split the frame in states with the Android framework stopped (interleaved 10 s windows, two S blocks of 5 reps, between three blocks of idle and the HwSmall reference at 60 frames/s). 65 of 65 windows valid. Idle 0.58, reference 3.86 (D - I = 3.29); the stopped framework alone is as quiet as idle (A0 - I = -0.25).

| part (paired against the stopped framework, A0) | hum added | share of reference hum (95 % CI) | verdict |
|---|---|---|---|
| page flips 60/s, no Android UI or GPU | +1.03 | 31 % (28-35) | a part |
| CPU wakeups 60/s | +0.58 | 18 % (9-26) | a part |
| small GPU jobs 10/s | +0.07 | 2 % (-1 to 6) | refuted as sole cause |
| failing submits 60/s | +0.20 | 6 % (3-9) | refuted as sole cause |

- No single tested part gives most of the hum. If the parts simply add (not tested), about 40 % is not accounted for.
- Limit: the CPU wakeup state is one thread; total CPU use was 39 % of a core (23 % with nothing running) against 92 % for the reference, so total CPU load is not matched. Its share is also the least certain one (SD 0.38; the two blocks gave 1.03 and 0.78). No mechanism is claimed; a supply or ground coupling from load modulated at 60 Hz is only a hypothesis.
- **Parked** (owner, 2026-12-16): one fix attempt was allowed only if run25 named a cause, and it named none. The rest of #224 (mic 2 speech and tap test, earpiece, headset jack) stays open.
- If picked up again: match total CPU load in a state; combine flips and wakeups; the number of planes (A uses one, the composer possibly several); a stock comparison.

## 11. Microphone bias: the missing 32 kHz clock (#268, #224, patch 0122)

**Result (2026-12-16):** the microphones had no supply voltage on mainline.
The codec makes it with a charge pump that needs a 32 kHz clock, which the
mainline driver takes from MCLK1. Our device tree did not provide that
clock. Kernel patch 0122 (branch `combo-1217`, commit 7bf82fd, image
p1217c) switches PM6125 GPIO5 to the clock, with stock's pin settings, and
describes it as the codec's `mclk1`. Stock also switches GPIO5, which is
what pointed to it.

**Measured** (same test on both images: a very quiet 1 kHz tone from the
phone's own speaker, recording on the microphones; reports
`~/doha/mainline/logs/p1217c/micbias/{before,after}.txt`; dBFS):

| | before (p1217b, no clock) | after (p1217c, clock) | stock kernel |
|---|---|---|---|
| main mic, 1 kHz during the tone | -94.5 | **-34.3** | |
| second mic, 1 kHz during the tone | -98.6 | **-42.5** | not measured |
| main mic, 1 kHz before the tone | -98.3 | -94.3 | |
| main mic, quietest second | -98.3 | -85.3 | -87 to -88 |
| main mic, 60 Hz | -110.2 | -97.4 | -100 to -104 |
| second mic, quietest second | -93.3 | -83.7 | |
| second mic, 1 kHz before the tone | -106.5 | -103.9 | |

Both microphones pass the test only after the change (second mic: FAIL
before, PASS after). Old "no bias" numbers from earlier runs, for
comparison: main mic quietest second -84 to -100, 60 Hz -76 to -102,
1 kHz during a tone that was 24 dB louder -91. The script's one-line
verdict before: "the main microphone does not hear the speaker".

Codec registers read from the chip while recording, the same in both runs:
32 kHz clock register 0x1400 = 0x40, charge pump on and not bypassed,
VOUT_MIC 3.0 V, MICBIAS1 on at 2.8 V, outputs 1A and 1B on. So the
registers say "on" in the run with no clock too: they show what was
selected, not that a clock was running. What changed was the pin: PM6125
GPIO5 registers C440-C446 `00 00 00 00 00 01 80` before, `01 00 05 00 02
02 80` after, and `clk_summary` lists `clock-codec-mclk1` at 32768 Hz after
(the before run lists none). The pin's input level read high 40 of 40
times before and low 40 of 40 after; the script itself says this "says
nothing" (input buffer off, as on stock). One kernel line, `wcd9370-codec ... Parity error detected`, appears
in both runs.

**Proven:** the levels above, the missing clock in the old device tree, the
difference to stock, and that patch 0122 makes the clock exist. **Assumed:**
that the cause is the bias voltage itself (the capsule being unpowered) and
that GPIO5 carries the 32 kHz clock; the tone coming back 60 dB louder
fits, but the bias voltage was not measured with a meter or scope.

**What this invalidates** (all drawn from an unpowered input, to be
measured again with bias):

- "No mainline recording shows sound from the air", and the earlier tone
  test: a 1 kHz tone at -6 dBFS from the speaker came back at -89 dBFS.
- Microphone level, gain settings and gain-versus-level numbers
  (including the ADC1 volume 20 values in section 10).
- The noise floors and the second microphone's "no signal" (run8): with
  bias the second mic hears the tone.
- The 60 Hz hum and everything built on it: the comparison with stock
  ("80x less 60 Hz"), the panel-off test, runs 9 to 25 (GPU jobs, page
  flips, CPU wakeups). An unpowered input picks up far more electrical
  noise than a biased one. After bias the main mic's 60 Hz reads -97.4
  dBFS, close to stock's -100 to -104, so the hum may be mostly gone.
  Next step: one recording in a quiet room, screen on and off, on p1217c.
  The page-flip and CPU-wakeup shares of run25 may no longer apply. #224
  stays parked until that recording.

**Not tested:** speech through the microphones (a real call has the
main microphone heard, section 5); the headset microphone and the jack; other hardware variants (the DT is only tried on the test unit).

### Lessons

- **A test tool must be proven against a known-good signal before its
  result counts.** The earlier microphone "proof" (vibration and 60 Hz seen
  on the main mic) was electrical pickup on an unpowered input, not sound.
  The check that found the fault played a tone from the phone's speaker
  and compared before and after the fix; a tool that cannot fail on a bad
  setup proves nothing. Have the tool report FAIL on a case known to be
  bad (here: the run without the clock) before trusting a PASS.
- **Scripts must restore the value they found, not a fixed one.**
  `callmic.sh` put the TX topology back to 0x10F71, silently undoing a fix
  for the next call. The same goes for mixer controls, properties and
  brightness: read the value first, write it back after.
- A check that reads back what was set (registers saying "clock on") says
  nothing about the signal; measure the output that matters.

### Silent recordings: switching ADC2 off takes ADC1 down (#224, patch 0126, 2026-12-16)

Cause of recordings that were "a short transient and then zeros" (found
on the phone with the ADC mixer switches; the old runs were not re-read for
it): in
`wcd937x.c`, `wcd937x_enable_req()` powers all three TX channels up and
down together, and `wcd937x_codec_enable_adc()` clears the ADC clock that
all ADCs share, each without checking whether another ADC is still on.
Switching `ADC2_MIXER Switch` off while `ADC1_MIXER Switch` stays on turns
ADC1's enable bit and clocks off (ANA_TX_CH1 0xa8 -> 0x28, CDC_ANA_CLK_CTL
0x18 -> 0x10, CDC_DIG_CLK_CTL 0xf0 -> 0x60), but DAPM still counts ADC1 as
powered and never turns it on again. No stream has to be open: the mixer
switch alone powers the ADC. Only a power cycle of ADC1 itself recovers.

Patch 0126 counts powered ADCs and ADC REQ widgets and only does the shared
parts with the last one. It is in images from p1220a on.

Rule for scripts on images **without 0126** (p1219c and older): switch ADC2
off before ADC1 on, and don't switch ADC2 off while ADC1 is on and wanted.
The reverse order, or one ADC alone, is fine. Check a recording by its
zero count (`rec.sh`) before believing a level.

Hum with working microphones (2026-12-16, p1219c, main mic, ADC1 volume 8,
MultiMedia1 48 kHz S16 mono, 22 s per run, 3 repeats, quiet room; "on" =
static launcher at brightness 128/255, "off" = screen off; table in
`~/doha/mainline/logs/p1219c/hum/levels.txt`):

| | total dBFS | A-weighted | 60 Hz harmonics sum |
| --- | --- | --- | --- |
| on, 3 runs | -76.9 / -75.4 / -77.0 | -84.7 / -82.7 / -84.8 | -91.9 / -90.8 / -92.4 |
| off, 3 runs | -77.0 / -77.3 / -77.4 | -84.6 / -85.0 / -85.1 | -92.1 / -92.9 / -93.1 |

On a still screen there is **no clear hum**: on and off differ by no more
than the spread between repeats (the middle "on" run has one short room
noise). Gain 20 raises everything by about 17 dB, on and off alike
(on -59.5, off -58.7 total). The case that matters, an app drawing at
60 fps, was **not measured again** with working microphones: the run16-25
findings above (hum only while frames are drawn) are still from
unpowered inputs.

## Sources

- Downstream: `arch/arm64/boot/dts/qcom/trinket-doha-audio-overlay.dtsi`,
  `trinket-audio.dtsi`, `trinket-audio-overlay.dtsi`,
  `techpack/audio/asoc/sm6150.c`, vendor image `etc/audio/sku_doha/mixer_paths.xml`
  and `firmware/`.
- Mainline: `sound/soc/qcom/sm8250.c`, `sound/soc/qcom/qdsp6/`,
  `arch/arm64/boot/dts/qcom/sm6115.dtsi` and `qrb4210-rb2.dts`,
  `Documentation/devicetree/bindings/sound/cirrus,cs48l32.yaml`,
  `cirrus,cs35l41.yaml`.
- cs48l32 series: [lkml v4](https://lkml.iu.edu/hypermail/linux/kernel/2504.1/11997.html),
  [commit e2bcbf99d045](https://code.amethyst.name/public-mirrors/linux/commit/e2bcbf99d045).
- q6voice: see section 5 links.

## After an ADSP restart (#256, 2026-12-17)

An ADSP crash takes the sound card down; the ADSP starts again by itself and the
card comes back. Write-up and logs:
`~/doha/mainline/m5-orchestration/research/adsp-alarm-256.md` (sections 7 and 8),
`~/doha/mainline/logs/p1221c/` (before the fix) and `.../p1221d-restart/` (after).

### Before: the phone could freeze

Measured on p1221c, awake over USB, with the DSP crashed on purpose
(`tools/boot5.sh`):

- The RX, TX and VA macros lose their NPL and MCLK clocks. The DSP refuses
  to give them back: three times `cmd = 0x100f3 returned error = 0x2`.
- Nothing unbinds the macros. Their device link goes to the remoteproc, which
  stays bound through a restart, and not to the clock controller.
- Playing alone works without errors (8 times). Recording alone gives only
  zeros. **Recording while sound plays froze the phone, 3 of 3 times.** So did
  reading the RX SoundWire master's registers through debugfs during playback.
- All four freezes ended in a reset after about 20 s (WATCHDOG.md).

This is what hit the owner's alarm on p1221a. Patches 0129-0135 (0129-0134 are upstream in v7.4 and drop on the move, see KERNEL-74-MOVE.md; 0135 stays) removed the
trigger at suspend (SENSORS.md), 0136 gives the clocks a valid attribute.

### Kernel fix: no freeze (patches 0137-0142)

q6afe keeps its clock controller and asks for the clocks again after a restart
(0137, 0138). It tells the macros, the SoundWire controllers and the WCD9370
before the clocks go and when they are back; they leave their registers alone in
between, and restore them after that (0140-0142). 0139 stops a loop in the codec's
interrupt handler when its status can't be read.

Measured on p1221d-restart (test unit, one boot of 16 minutes, awake over USB):

- **No freeze in 14 forced crashes**: idle, while playing, while recording, at
  random moments, and while the mixer was being set.
- Recording during playback, 15 times, and reading the SoundWire registers
  during playback, 5 times: no hang. Both froze the phone before.
- The mixer is set again about 4 s after a crash when idle, about 10 s when
  something was playing or recording.
- Two faults were left, both below.

### Fixed after that, not yet run on the phone

0. **Register access in two windows** (review, not seen on the phone). Patch 0146:
   a crashed DSP's clocks are gone when the notifiers run, and the SoundWire
   controllers, last in the order, still accessed their registers until then. A
   second notifier, called first, now only stops the accesses; the order of the
   rest is as tested. Patch 0147: a restart during the SoundWire probe was missed.
   The accesses are protected from the first one on, and the probe is deferred and
   run again. The VA macro needs no SoundWire reset after a restart here, unlike RX
   and TX: the SM6125 has no SoundWire controller behind it (`has_swr_master`
   false). On SM8450 and SM8550 it has one, and this would be missing.
1. **Microphone silent after every restart** (6 of 6 checked). The TX macro
   remembered decimator 0 as connected, so `TX_AIF1_CAP Mixer DEC0` = 1 did nothing
   on the new card: the control read On, DAPM had no path. Switching it off and on
   brought the sound back each time (rms 6-7, as before the crash). Patch 0143
   clears that state for each new card. The RX and VA macros kept the same kind of
   state; there it made the channel count wrong, not the path. The WSA macro has
   the same code and isn't changed (not used here). The WCD9370 and
   CS35L41 drivers keep no routes of an old card.
2. **Playback silent for good** if a sound started while the card was gone or had
   no speaker route yet. The HAL's stream went to ERROR (`start failed: -19`),
   which by the AIDL contract it never leaves, and AudioFlinger doesn't reopen it.
   An alarm in that window would have been silent. HAL patch 0007: a missing
   device is no longer an error. The stream keeps its pace, drops the output (or
   records silence), and tries to open the PCM again after 250 ms, 500 ms and then
   every second.

Also from reading the code: the kernel builds the new card only after all
files of the old one are closed (`snd_card_disconnect_sync`). A stream kept its
dead PCM until standby, so a sound that went on, like an alarm, would have kept the
card away. That fits the 10 s above, against 4 s when idle. Patch 0007 closes the
PCM on the first error.

What should happen now:

| When the ADSP crashes | Output or recording |
|---|---|
| nothing open, a sound starts with the card gone | silent until the card and its route are there, then it plays from that point |
| card back, route not set yet | the same: the PCM can't be opened before `doha-audio-init` has set the gain cap and the route |
| a sound or recording is running | silent, its PCM is closed at once, goes on with the new card |
| cellular call | no sound until the new card is there; the call audio starts again by itself, at the call's gain and with the mute as it was (HAL patch 0008) |
| call begins with the card gone | the call audio waits for the card; it gave up after 2 s before |
| VoIP call on the earpiece | the earpiece is selected again within a second or so of the new card; until then a new card has the loudspeaker on |

What was lost meanwhile isn't played later.

The stream code was tested on the PC only, against a fake card (start without
one, card lost, new card, 60 starts and stops in between): right pace, no PCM left
open, no data races (ThreadSanitizer). The call part is only compiled.

### Commands fail at once when the DSP is gone (patches 0148-0150)

Built and reviewed, **not yet tested on the phone**.

- **What waited:** a command sent to a crashed DSP gets no reply, and each driver
  slept for its full timeout: 5 s in q6asm, 3 s in q6afe, 300 ms per command in
  q6voice. Closing a PCM between the crash and the removal of the card took
  that long, held up the new card, and once made audioserver abort itself (p1221f).
- **What happens now:** only the packet router (`apr.c`) learns that the DSP is
  gone. It marks all services of that DSP first, then removes them. A waiting
  command ends at once with `-ENODEV`, and new ones are refused. The services are
  new after a restart and start unmarked. That also holds when only the audio
  protection domain restarts.
- The waiters of a service share one queue, so a reply to one wakes the others.
  The callbacks therefore store the opcode a waiter checks last (`apr_set_result()`).
- 0148 also fixes an older fault: a service without a bound driver stayed in the
  router's table after it was freed.
- Not covered: a crash that the router hasn't been told about yet. Until the
  GLINK channel or the protection domain goes down, a command still waits.
- AudioReach (newer SoCs) still waits for its timeouts. A patch for it was
  dropped: the SM6125 can't test it, and a review found a missing barrier in it.

### Open

- Run 0148-0150 on the phone: close, start and stop a sound right after a crash, and
  end a call after one; no `CMD ... timeout` or `AFE close failed -110` in the log.
- Run 0143, 0146, 0147 and HAL patches 0007 and 0008 on the phone: recording after a restart
  without the workaround; a sound started within 3 s after a crash; a crash during
  a long sound; a crash during a call.
- Whether the modem and the ADSP pick up a call's voice session again after an
  ADSP restart. The HAL opens the PCMs again, more isn't known.
- `doha-audio-init` sets the gain for everything but calls on a new card, 12 dB
  above a call's. The HAL corrects it, up to a second later: that long the call can
  be louder. Both are within the cap.
- A real suspend and a real alarm with these kernel patches.
- Light and proximity sensors after a restart, headphones, other hardware
  variants.
- Speaker protection after a restart: the cs35l41 firmware controls
  (`CAL_*`) don't come back on the new card, so the gate ends in
  `calfail`. Cause and kernel draft 0250: "After an ADSP restart: the
  amp firmware controls don't come back" under "Amp protection
  firmware" below (#366).

## BT SCO (#233)

Call audio to a Bluetooth headset as SCO over HCI with a software datapath:
the stack moves PCM between the Bluetooth audio HAL and `HCI_SCO` packets on
the UART. No kernel driver, no slimbus/btfm (route B in
`research/bt-sco-233.md`). Product changes are edit-only, **not built and not
run on the phone yet**.

What changed (`mainline/android/device/motorola/amogus_doha_mainline/`):
- `device.mk`: `bluetooth.sco.managed_by_audio=true` (declared in
  `system/libsysprop/srcs/android/sysprop/BluetoothProperties.sysprop`;
  `AudioDeviceBroker` ANDs it with the aconfig flag
  `android.media.audio.scoManagedByAudio`, ENABLED in the 24.0 release
  configs) and `bluetooth.hfp.software_datapath.enabled=true` (read in
  `packages/modules/Bluetooth/system/bta/ag/bta_ag_sco.cc`). Both are
  needed: the second alone offers LC3-SWB with no data path (BLUETOOTH.md).
- `rootdir/audio/bluetooth_audio_policy_configuration_7_0.xml`: a local
  copy of AOSP's Bluetooth policy plus `BT SCO`, `BT SCO Headset`,
  `BT SCO Car Kit` sinks, `BT SCO Headset Mic` source, mix ports
  `sco output` and `sco input`, and routes. `device.mk` installs it in place
  of the frameworks/av file. Rates 8000/16000/32000 mono: the HAL's
  `DevicePortProxy.cpp` resamples to a fixed 32 kHz and accepts those three.
- The HAL needs nothing new: `BluetoothAudioProviderFactory.cpp` already
  serves `HFP_SOFTWARE_ENCODING/DECODING_DATAPATH` (`HfpSoftwareAudioProvider.cpp`)
  and the example audio HAL's bluetooth module has `setScoConfig`/`setHfpConfig`.
- `bt-profile-check.sh` and `container-build.sh` used to fail when the
  software datapath property was set; they now require both properties and
  the SCO ports.

Test steps (from the research file):
0. No peer: after the build, `bt-profile-check.sh` (properties, `dumpsys
   media.audio_policy` shows the BT SCO ports), `dumpsys
   android.hardware.bluetooth.audio` lists the HFP software sessions. Rerun
   the BLUETOOTH.md regression (`test-boot.sh bt`) and an A2DP smoke: the
   policy file is now ours, so media routing could regress.
1. Host dongle as peer (BlueZ container as in `boot8-152adv`, a small
   script as HFP-HF over RFCOMM, then a SCO socket): pair and connect HFP,
   trigger SCO on the phone (test app: `AudioManager.setCommunicationDevice`
   on BT SCO plus an `AudioTrack` with `USAGE_VOICE_COMMUNICATION`), with
   `persist.bluetooth.btsnooplogmode=full`. Evidence: HCI 0x0428 (Enhanced
   Setup Synchronous Connection) with data path 0, Synchronous Connection
   Complete status 0, H4 type 3 packets both ways, a tone (FFT) on the
   dongle. mSBC needs `BT_VOICE_TRANSPARENT` on the dongle's socket.
2. Owner, real HFP headset: speak and listen, both directions audible
   (stop condition of the ticket). The negotiated codec is in the snoop log
   (`AT+BCS`).

Peer script for step 1: `mainline/android/bt/hfp-hf-peer.py` (stdlib only; `selftest`
runs over a socketpair, `run` is the real RFCOMM/SCO mode) does the HFP-HF
handshake and prints SCO bytes per direction. Not run on hardware yet (backlog 705).

Snoop check (`mainline/android/btsnoop-sco-check.py`, stdlib only): the owner
enables the HCI snoop log (Developer options, "Enable Bluetooth HCI snoop log:
Enabled", or `persist.bluetooth.btsnooplogmode=full`), toggles Bluetooth, runs
the headset test, then `adb pull /data/misc/bluetooth/logs/btsnoop_hci.log`
(some builds keep it in `/data/misc/bluetooth/logs/btsnoop_hci.log.last` after
a toggle). Run `btsnoop-sco-check.py --expect-hci-path btsnoop_hci.log`. It
prints the 0x043D input/output data path (or 0x0428 voice setting), the
Synchronous Connection Complete (0x2C) status, link type and handle, and
counts H4 type 3 packets per direction on that handle. FAIL lines: data path
!= 0 (needs `--expect-hci-path`; a 0x0428 also fails then), non-zero complete
status, no SCO data in either direction. Also recognised: Accept
Synchronous Connection Request 0x0429 and Enhanced Accept 0x043E (incoming
calls). Exit status: 0 pass, 1 any FAIL (or unreadable file), 2 usage error,
3 no FAIL but SCO data uncountable (datalink 1001).
`btsnoop-sco-check.py selftest` checks the verdicts on synthetic logs.

### Scripted run brief, host dongle as headset (no owner, #233)

Audit 2026-12-24 (`owner-claims-2026-12-24.md` item 22): the headset step
does not need the owner for the HCI-level proof. The host plays the
headset; the owner stays optional for a real headset (speech, both
directions audible), which the dongle cannot judge. Edit-only brief, not
run.

Host facts (read-only look, 2026-12-24): `hci0` is a USB adapter, `13d3:3571`
"Bluetooth Radio" (Realtek, `btusb`+`btrtl`, interface 1 has the isochronous
endpoints), rfkill not blocked. Kernel has `CONFIG_BT_BREDR=y`, so SCO
sockets exist; `rfcomm` is a module (`modprobe rfcomm` in the container).
`bluetooth.service` is inactive and the host has no BlueZ userland
(`hciconfig`, `btmon`, `bluetoothctl`, `sdptool` are all missing), so run
it in a privileged Debian 12 container with BlueZ as `boot8-152adv` did
(BLUETOOTH.md). **Not verified: that this dongle accepts eSCO.** The
features bits are root-only (debugfs); step H2 reads them and the run
stops there if the eSCO bit is missing (then a different dongle or a real
headset is the only peer: that is the owner's or a purchase).

Web check of the eSCO doubt (2026-12-24, backlog 952): `13d3:3571` is a
Realtek RTW8852B Wi-Fi/Bluetooth combo's BT part (IMC Networks vendor
strings), added to `btusb` by Larry Finger in 2023 (commit `069f5342`,
"Add device 13d3:3571 to device tables", [mirror](https://lab.nexedi.com/kirr/linux/-/commit/069f534247bb6db4f8c2c2ea8e9155abf495c37e),
[thread](https://lore.kernel.org/all/20230323174604.30088-1-Larry.Finger@lwfinger.net/T/)).
Our v7.4 tree's `drivers/bluetooth/btusb_main.c:620` lists it as
`BTUSB_REALTEK | BTUSB_WIDEBAND_SPEECH`: that flag exists for mSBC over
transparent-data eSCO, and no quirk (`BTUSB_WRONG_SCO_MTU`, scofix) disables
SCO or eSCO for it. So the kernel treats it as eSCO capable; this is an inference, not a measurement. No
linux-hardware.org probe or `hciconfig` feature dump for this exact ID turned
up, so the bit itself is still unread: [oemdrivers](https://oemdrivers.com/devid/usb-vid_13d3-pid_3571)
only lists the ID. A sibling needing an ALT-6 quirk for eSCO is the
RTL8852BE-VT ([patch](https://lkml.rescloud.iu.edu/2507.0/00447.html)), not
this ID; one Arch report with this ID logs "Failed to read codec capabilities
(-22)" ([thread](https://bbs.archlinux.org/viewtopic.php?id=293326)), so
check the USB ALT settings (`lsusb -v`: interface 1 should list several alt
settings) as well as the bit.

Measured 2026-12-24 on the host, in a privileged Debian 12 container
(`hciconfig hci0 up; hciconfig hci0 features; hciconfig hci0 down`, hci0
left down as found): features page 0 is `0xff 0xff 0xff 0xfe 0xdb 0xfd
0x7b 0x87` and lists `<SCO link>`, `<transparent SCO>`, `<extended SCO>`,
`<EV4 packets>`, `<EV5 packets>`, `<EDR eSCO 2 Mbps>`, `<EDR eSCO 3 Mbps>`
and `<3-slot EDR eSCO>`; SCO MTU 255:12. So the eSCO bit is set: the H1
stop condition doesn't apply. Expect CVSD, and mSBC is possible (transparent
SCO is there); H2 stays the proof that audio actually flows.

Reading the bits without root on the host: not possible (HCI raw sockets and
`btmgmt` need CAP_NET_ADMIN, debugfs is root). Use the privileged Debian 12
container the brief already uses: `btmgmt info` and `hciconfig -a` (the
`Features:` line: LMP byte 3 bit 7 = eSCO EV3, byte 4 bits 5/6 = EV4/EV5;
it also prints the decoded names),
or `btmon` while `hciconfig hci0 reset` runs (shows Read Local Supported
Features). `lsusb -v -d 13d3:3571` needs no root for the alt settings.

Preconditions:
- Image with the stack and the #233 properties (the `device.mk` above: both
  properties), the BT profiles of #199, an
  `-adbkey` build, and `androidboot.slot_suffix=_b
  androidboot.doha.timeout=1200` in the boot.img command line (the
  bring-up timer; same size as the m7a-199c run: boot ~3 min, pairing
  ~2, SCO ~2, collection ~3, so 1200 s leaves 2x margin).
  `test-boot.sh run` refuses an image without the timer.
- `hfp-hf-peer.py selftest` and `btsnoop-sco-check.py selftest` pass on the
  host first; PR #863 (hardened peer) merged.
- Test unit `<test-unit>` on the cable, the data-plan SIM or none; mobile data off
  (CLAUDE.md rule). Himax unit untouched.
- Nothing else uses `hci0` on the host (it is inactive today).

Commands (host unless marked):
```
H1  docker run -d --name bt-peer --privileged --net=host -v /dev:/dev \
      -v ~/doha_android:/src:ro debian:12 sleep 1800   # 1800 s dead-man
    docker exec bt-peer sh -c 'apt-get update -qq && apt-get install -y -qq bluez python3 rfkill kmod'
    docker exec bt-peer sh -c 'modprobe rfcomm; bluetoothd & sleep 2; hciconfig hci0 up'
H2  docker exec bt-peer hciconfig -a hci0 | tee features.txt   # needs "eSCO link" in Features
    -> no eSCO: stop, report "dongle cannot do eSCO", go to cleanup
P1  phone: test-boot.sh run <imagedir> bt-sco-233-run1 super
    adb root; setprop persist.bluetooth.btsnooplogmode full; toggle BT off/on
    (cmd bluetooth_manager disable/enable); bt-profile-check.sh (needs the
    SCO ports and both properties); svc data disable, svc power stayon usb
H3  docker exec bt-peer bluetoothctl: agent NoInputNoOutput, default-agent,
    discoverable on, pairable on        # the dongle is the headset
P2  phone: start discovery from Settings' "Pair new device" via
    `am start -a android.settings.BLUETOOTH_PAIRING_SETTINGS`, then
    `uiautomator dump` and `input tap` on the dongle's entry and on
    the "Pair" button of the dialog (text match, not coordinates).
    NOTE: the dongle's name must be unique (`bluetoothctl system-alias doha-hf-peer`).
    Dialog not reachable by uiautomator: the only owner action (one tap).
H4  docker exec bt-peer sdptool browse <phone addr> | grep -B2 -A8 Handsfree
    # AG RFCOMM channel (the script's default is 7)
P3  phone: Test app or `am start`-driven helper:
    setCommunicationDevice(BT SCO) + AudioTrack USAGE_VOICE_COMMUNICATION
    (sine 1 kHz) for 15 s. If no helper exists yet, writing it is part of
    the PR that follows this brief.
H5  python3 -I /src/mainline/android/bt/hfp-hf-peer.py run <phone addr> \
      --channel <N> --sco-seconds 10 [--codec]   # CVSD first, then --codec (mSBC)
```
Run order is H5 first (it connects HFP and waits for the AG's SCO), then P3
within its 30 s handshake deadline; start both from one driver script with
the phone command backgrounded.

Checks, all from files (no listening):
- `hfp-hf-peer.py` prints `sco rx_bytes=N ... tx_bytes=N` with both
  non-zero, exit 0. rx is the phone's audio frames counted at the host.
  Expected rx for 10 s: CVSD 16000 B/s (8 kHz, 16 bit) allowing for
  dropped packets, mSBC about 4000 B/s of 60-byte frames; fail below 50 %.
- A tone check on the rx bytes is optional: the peer can write the raw
  stream to a file (add before relying on it) and FFT it for 1 kHz.
- Codec negotiated: `AT+BCS=<1|2>` in the peer's output and in the snoop
  log (1 CVSD, 2 mSBC); with `--codec` the AG must pick 2.
- `adb pull /data/misc/bluetooth/logs/btsnoop_hci.log*` then
  `btsnoop-sco-check.py --expect-hci-path btsnoop_hci.log`: PASS needs 0x043D
  data path 0 (or 0x0428), Synchronous Connection Complete status 0,
  H4 SCO packets in both directions. Exit 3 (datalink 1001) is not a pass:
  then the peer's byte counts decide and the finding is noted.
- Phone side: `logcat -b all` has no `FATAL`/`Abort` from the Bluetooth
  stack, audioserver or the audio HAL; dmesg has no `hci0` timeout lines.

Abort rule: any command above not finishing in its own `timeout`
(H1-H4 60 s each, P2 90 s, H5 45 s, P3 30 s) or a failed check before
H5 ends the run with no retry loop: collect logs once, clean up, report.
A stack crash, a phone that leaves adb, or the container's 1800 s
dead-man ends it the same way; the bring-up timer reboots the phone to
LineageOS on its own. A negative H5 (rx or tx zero, data path != 0)
is a result, not a reason to retry: it is the "firmware refuses HCI SCO"
risk below, which goes to the owner (route B is not started without them).

Cleanup, always (also after an abort): `bluetoothctl remove <phone addr>`
on the host; on the phone `cmd bluetooth_manager disable`, then drop the bond
(`test-boot.sh back` and a wipe do it: the unit holds no user data) and
reset `persist.bluetooth.btsnooplogmode` to its default;
host `docker rm -f bt-peer` (returns `hci0` to the
host). Save logs to `~/doha/mainline/logs/bt-sco-233-run1/`, and scrub
the phone's and the dongle's BD addresses from anything that is
committed.

What still needs the owner: only the ticket's stop condition (a real
headset, speak and listen), plus the pairing tap if P2's automation fails.
The scripted run proves the HCI path (setup, codec, frames); it cannot
say whether the sound is good.

Open risks: WCN3950 firmware may keep SCO on PCM/slimbus and refuse HCI data
path (shown by the snoop in step 1; then a vendor route command or route B);
mSBC over HCI; LC3-SWB is advertised with the datapath property (bound it with
the stack's codec config if the controller can't); `USAGE_VOICE_COMMUNICATION`
capture routing on a policy without voice is untested. Modem call audio is a
separate gate (calls tickets #240/#268); the BT leg is testable alone.

## Amp protection firmware (#366, desk research 2026-12-21)

Desk work only: nothing was loaded on the phone, no adb. The firmware
itself is proprietary (Cirrus Logic tuning from Lenovo/Motorola): it stays
out of the repo, out of `doha-mainline` and out of any GitHub sync, like
the other firmware (`FIRMWARE.md`).

### What exists on disk (read only)

Vendor tree `~/android/doha-24.0/vendor/motorola/amogus/proprietary/vendor/firmware/`
(the stock vendor image's files; `extract.sh` already stages them under
their stock names, `stage-firmware.sh` leaves them out of the images):

| File | Bytes | What it is |
|---|---|---|
| `cs35l41-dsp1-prot.wmfw` | 32876 | HALO "CSPL" protection firmware, built 25 Jul 2019. Header: magic `WMFW`, core 4 (`WMFW_HALO`), format 3: accepted by `cs_dsp_halo_validate_version`. One file for both amps. |
| `cs35l41-dsp1-{spk,rcv}-prot.bin` | 4260 each | `WMDR` coefficient files, one per amp (they differ), tuning project "SophiaPlus ... PilotTone2400" (Lenovo path strings). This is the speaker model/limits. |
| `cs35l41-dsp1-{spk,rcv}-cali.bin` | 1020 each | `WMDR` coefficients from the "DVT2_tuning_20191028" project (`spk-new-cali.bin`): the tuning for stock's calibration mode, loaded together with `prot.wmfw`. A default, not a per-phone result. |
| `cs35l41-dsp1-diag.wmfw` | 31360 | Diagnostic firmware (F0 / impedance measurement: it plays test tones). |

The firmware exports these controls (strings in `prot.wmfw`):
`CSPL_ENABLE`, `CSPL_STATE`, `CSPL_ERRORNO`, `CSPL_CAL_R`,
`CSPL_CAL_AMBIENT`, `CSPL_CAL_STATUS`, `CSPL_CAL_CHECKSUM`,
`CSPL_CAL_SET_STATUS`, `CSPL_CAL_R_SELECTED`, `CSPL_CHANNEL_BALANCE`,
`CSPL_REDUCE_POWER`, `CSPL_SPK_OUTPUT_POWER`, `CSPL_TEMPERATURE`,
`CSPL_OVERSIGHT_GAIN`, `CSPL_ATTENUATION`, plus `DIAG_F0*` and a logger.
Mainline's calibration layer (`cs-amp-lib.c`, used by `cs35l41_hda`)
asks for exactly `CAL_R`, `CAL_AMBIENT`, `CAL_STATUS`, `CAL_CHECKSUM`
(checksum = `CAL_R` + 1), so the stock firmware matches it.

Downstream used three states per amp (`trinket-doha-audio-overlay.dtsi`):
protection = `prot.wmfw` + `*-prot.bin`, calibration = `prot.wmfw` +
`*-cali.bin`, diagnostic = `diag.wmfw`. Only "protection" is wanted.
The cali and diag states are for the factory: do not load either.

### Per-phone calibration: where it is stored

Stock keeps the result of the factory calibration in the persist
partition, `/mnt/vendor/persist/factory/audio/` (not in `/data`, so a
wipe keeps it): `spk_cal_r`, `spk_f0`, `spk_ambient`, `rcv_cal_r`,
`rcv_f0`, `rcv_ambient`. Each is a tiny text file with a decimal number
and no newline (`cal_r`: 4 to 5 digits, `f0`: 3, `ambient`: 2, the
ambient temperature in degrees C). Checked in the test unit's
sha256-verified `persist.img` backup with `debugfs` (read only); all six
files exist, dated 2020 from Motorola's factory line. Values are per
phone and not quoted here. The unit of `cal_r` is unknown (assumption:
the raw integer the firmware's `CAL_R` control takes, as in Cirrus'
Android code; mainline's `cal_data.calR` is also a raw u16).
The files carry no checksum. Not checked on other units: the files
could be missing on a phone whose factory calibration was skipped.

How it gets to the DSP on mainline: the ASoC `cs35l41.c` in our tree
(v7.4) does **not** call `cs_amp_write_cal_coeffs()`; only the HDA
and cs35l56 drivers do. Options, simplest first:
1. Userspace after the firmware has loaded: write `CAL_R`, `CAL_AMBIENT`,
   `CAL_STATUS`=1 and `CAL_CHECKSUM`=`CAL_R`+1 through the ALSA controls
   `wm_adsp` creates for the firmware ("SPK DSP1 Protection cd CAL_R" and
   so on; exact names to be read from `amixer controls` on the phone, and
   whether these are visible controls is unconfirmed, they may be hidden).
   Per amp: `spk_*` to the SPK-prefixed amp (0x41), `rcv_*` to the RCV
   one (0x40).
2. A small kernel patch that reads the values from DT or a
   `request_firmware` text file and calls `cs_amp_write_cal_coeffs()`
   after boot. Heavier, better if option 1's controls are hidden.
Without calibration the firmware runs on the tuning's default
resistance and temperature: protection still works but is less exact
(assumption; the safe direction is not known, so test low).

### What the mainline driver needs

- Config: `FW_CS_DSP`, `SND_SOC_WM_ADSP`, `SND_SOC_CS35L41(_I2C)` are
  already `=y` in the current image config. Nothing to add.
- DT: nothing to add. `cirrus,subsystem-id = "doha"` is set on both amps,
  and `sound-name-prefix` is "SPK" / "RCV". `cs35l41_dsp_init()` sets
  firmware type 9 (`spk-prot`, "Protection"), part `cs35l41`, DSP name
  `dsp1`, so `wm_adsp_request_firmware_files()` asks for, in order (all
  lower case, under `cirrus/`):
  1. `cs35l41-dsp1-spk-prot-doha-spk.wmfw` (SPK amp) /
     `...-doha-rcv.wmfw` (RCV amp); if absent
  2. `cs35l41-dsp1-spk-prot-doha.wmfw` (the fallback used here: one wmfw
     for both amps);
  and for the coefficients `cs35l41-dsp1-spk-prot-doha-spk.bin` /
  `-doha-rcv.bin` (with a wmfw that has no suffix, the suffixed `.bin`
  is tried first, then the unsuffixed one). The names in the "Not done
  yet" list above are therefore right. Install mapping (done at image
  or `extract.sh` time, never committed):

  | Stock file | Install as |
  |---|---|
  | `cs35l41-dsp1-prot.wmfw` | `cirrus/cs35l41-dsp1-spk-prot-doha.wmfw` |
  | `cs35l41-dsp1-spk-prot.bin` | `cirrus/cs35l41-dsp1-spk-prot-doha-spk.bin` |
  | `cs35l41-dsp1-rcv-prot.bin` | `cirrus/cs35l41-dsp1-spk-prot-doha-rcv.bin` |
  | `*-cali.bin`, `diag.wmfw` | not installed |
- The files are found by the normal firmware search path: in the
  initramfs `/lib/firmware/cirrus/`, in Android `/vendor/firmware/cirrus/`
  if the kernel's firmware path covers it (the ADSP already loads from
  `/vendor/firmware/...`, so it does). The DSP is booted by DAPM when the
  "DSP1" widget powers up (stream start or the `DSP1 Preload Switch`),
  not at probe, so a late-mounted `/vendor` is fine. Check the load in
  `dmesg` ("cs35l41 ... DSP1: ...wmfw: format 3", algorithm list).
- If a file is missing the load fails with "Failed to request firmware"
  and the DSP stays off: `PCM Source` must stay on `ASP`, and then the
  existing gain cap (#194) is the only protection, exactly as today.
  Because `doha-audio-init` sets the cap first and only then the route,
  a missing or bad firmware changes nothing. The test below must keep
  that order.
- Risk to code: the DSP must be running before `SPK PCM Source` is set
  to `DSP`. With `PCM Source` = `DSP` and a dead DSP the speaker gets
  silence at best (assumption). Selecting DSP while it is not
  running is a state to avoid, not one to test.

### Phone test plan (not run; owner present, low volume, short)

Rules for every step: owner next to the phone, hand on the volume rail
of the host (`mixer` values, not the speaker), nothing louder than the
current capped level (`SPK Digital PCM Volume` 769, analog 10 as set by
`doha-audio-init`), each tone at most 3 s, at most 1 kHz and not at a
sweep, and stop at the first surprise (rattle, distortion, heat, a
`CSPL_ERRORNO` that is not 0). No `diag.wmfw`, no `cali.bin`, no
calibration run, no raising of the cap in this ticket's first session.

0. Before: image with the three files staged under the install names
   above (host side, `stage-firmware.sh` change), the cap in
   `doha-audio-init` unchanged, firmware **not yet** requested (route
   off). Record `dmesg` of both amps and `amixer -c Motorolad... controls`
   for the "DSP1" and "CAL" controls.
1. Load only, no sound: `DSP1 Preload Switch` on for the earpiece amp
   (RCV, lower risk: the earpiece cannot be driven loud). Check
   `dmesg` for the wmfw format line and no error. Read `CSPL_STATE`,
   `CSPL_ERRORNO`. Then the same for the SPK amp. Still no audio.
2. Calibration: write the six persist values as in "Per-phone
   calibration" (option 1) and read `CAL_R`, `CAL_STATUS`,
   `CAL_CHECKSUM` back. If the controls are hidden: stop, patch (option 2)
   in a later session.
3. Prove protection runs, quietly: with `PCM Source` still `ASP`, play
   the existing 3 s quiet tone through the unchanged route and read
   `CSPL_STATE`, `CSPL_TEMPERATURE` and `CSPL_SPK_OUTPUT_POWER`; the
   firmware monitors V and I even when it is not in the path. Compare
   the monitor with the existing raw counts (#194).
4. Select DSP: only if 1 to 3 were clean, set `SPK PCM Source` = `DSP`
   and play the same quiet tone for 3 s. Watch `CSPL_ERRORNO` and the
   output. Back to `ASP` right after.
5. Show that protection acts: this is the part that needs thought and
   the owner's decision. A safe way is not known yet. Candidates:
   read `CSPL_REDUCE_POWER` / `CSPL_ATTENUATION` while playing at the
   capped level (they stay at 0 dB when nothing needs limiting, so
   that proves nothing); or lower the firmware's own limits through the
   control it exposes for thresholds and see attenuation rise at a
   quiet level (needs the control list from step 0). Raising the volume
   to make it limit is NOT an option.
6. Fallback test (also required by the ticket): rename one file away in
   the image (or use a build without them), reboot, check that
   "Failed to request firmware" is logged, `PCM Source` stays `ASP`,
   the cap is set and read back, and the route works as today.
   Also a truncated `.bin` (wrong size) to see that a bad file fails to
   load and leaves the amp on `ASP`.
7. Only then, in a later session: whether to raise the cap, in steps of
   at most 3 dB with the owner listening, each step re-read from
   `CSPL_*`. Not part of the first session.

Needs from the owner: a slot with the phone, the images (staging change
and the three files in the build; no images go to the helper), a decision
on step 5's method, and permission to touch `doha-audio-init`'s order
only if the test shows it must change. Not testable on other variants.


### Exact load sequence from the driver code (#366, desk, 2026-12-22)

Read from our kernel branch `rebase-74-all` (`cs35l41.c`, `wm_adsp.c`,
`cs_dsp.c`, `cs-amp-lib.c`). Nothing run on the phone; no firmware copied
here, files are named by path only.

**1. File names asked for.** `wm_adsp_request_firmware_file()` builds
`cirrus/<part>-<dsp>-<fw>-<system>-<prefix>.<ext>` and then lower-cases it
and turns every character that is not alphanumeric or `.` into `-`.
For doha: part `cs35l41`, dsp `dsp1`, fw `spk-prot` (type 9), system
`doha`, prefix `SPK` or `RCV` (the component `sound-name-prefix`). Order
of tries per amp (first hit wins):
1. `cirrus/cs35l41-dsp1-spk-prot-doha-spk.wmfw` (RCV: `-rcv.wmfw`);
2. not found: `cirrus/cs35l41-dsp1-spk-prot-doha.wmfw`.
Then the `.bin`: `...-doha-spk.bin` / `...-doha-rcv.bin`; if the wmfw
was the unsuffixed fallback, the unsuffixed `...-doha.bin` is tried after
the suffixed one (if the wmfw had a suffix, only the suffixed `.bin`).
Last resorts if no system-name file exists: `<name>.wmfw` in the firmware
root, then `cirrus/cs35l41-dsp1-spk-prot.wmfw` (+ `.bin`): this one is the
stock name of the *`.wmfw`* only, so stock's unsuffixed `.bin` names must
not be left lying around under `cirrus/`. A `.bin` is optional for the
loader (`bin_mandatory` is not set): a missing tuning bin loads the bare
firmware with its default tuning, which is not the speaker model. So the
staging must fail the build if either `.bin` is absent. Same install table
as above. Search path: `/vendor/firmware/` (kernel firmware path), also
`/lib/firmware/` in the initramfs.

**2. System name.** `cs35l41_get_system_name()`: with no ACPI device it
reads the DT string property `cirrus,subsystem-id` (already `"doha"` on
both amps) into `dsp.system_name`; log line `Subsystem ID: doha`. There is
no `firmware-name` / `cirrus,dsp-name` DT property in this driver version
(`fwf_name`/`fwf_suffix` stay unset, so the DSP name `dsp1` and the
`SPK`/`RCV` prefix are fixed). No DT change needed.

**3. Order at runtime.** Probe: `cs35l41_dsp_init()` sets part, fw type 9,
`toggle_preload`, `wm_halo_init()`, routes DSP RX5/6/7/8 sources (VPMON
for the internal boost, VBSTMON, then monitor sources). No firmware file is
read at probe. Load happens in DAPM:
1. `DSP1 Preload Switch` on (or the first stream with the DSP in the
   path) powers the `DSP1` widget: `PRE_PMU` runs `wm_adsp_early_event()`:
   request the files above, `cs_dsp_power_up()` = enable memory and
   core, `cs_dsp_load` (wmfw), `setup_algs`, `cs_dsp_load_coeff` (bin),
   create/cache the controls. dmesg `DSP1: ... format 3`, algorithm list.
2. The DSP controls only exist after step 1, so calibration can only be
   written after it (see 4), before the core runs.
3. Audio start: `cs35l41_dsp_audio_ev` `POST_PMU` calls `wm_adsp_event()`
   -> `cs_dsp_run()`, then reads `CS35L41_DSP_MBOX_2`; status must be
   RUNNING or PAUSED, else `Firmware status is invalid` and the stream
   fails. That register read is the first proof the DSP is alive.
4. Only then `PCM Source` = `DSP` has data: `DSP1` is the DAPM source
   for the class-H input; on a dead DSP the speaker gets nothing.
On a failed request `wm_adsp_early_event()` returns an error, the DSP
stays off, and `PCM Source` = `ASP` plays as today.

**4. Calibration values and where they come from.** Mainline's only
source is x86 EFI (`CirrusSmartAmpCalibrationData` and vendor variants via
`cs_amp_get_efi_calibration_data()`), and only the HDA driver calls it;
the ASoC `cs35l41.c` calls nothing from `cs-amp-lib`, and doha has no EFI.
So on DT nothing applies the values today. Write set, as
`cs_amp_write_cal_coeffs()` does it, order fixed:
`CAL_AMBIENT` (s8, degrees C), `CAL_R` (u16, raw), `CAL_STATUS` (1 =
calibrated), `CAL_CHECKSUM` = `CAL_R` + 1. All four are in firmware
algorithm 0xCD (205), XM memory (type 5). Stock supplies the numbers from
the persist `factory/audio/{spk,rcv}_{cal_r,ambient}` text files (read
only, see above; `*_f0` is informational, not written). Downstream's
audio HAL reads them at boot; the factory tool (not us) writes them, and
we never write persist. ALSA names (HALO, wmfw v3, from `wm_adsp`'s
`"%s %.12s %x"` + prefix + subname): `SPK DSP1 Protection cd CAL_R`,
`... cd CAL_AMBIENT`, `... cd CAL_STATUS`, `... cd CAL_CHECKSUM`, and
`RCV ...` for the earpiece. Caveats: firmware controls flagged SYS are not
exposed at all, and ones flagged volatile are only writable while the
core runs (the `ctl->flags` checks in `cs_dsp_coeff_write_ctrl`). So
`CAL_*` may have to be written after `cs_dsp_run()`, i.e. with a stream
open. Read the control list first (`amixer -c <card> controls | grep -i
' cd '`). If `CAL_*` are not exposed: kernel patch, after
`cs_dsp_power_up` call `cs_amp_write_cal_coeffs()` with values from a
small `request_firmware` text file (generated host-side from persist at
staging, not committed).
Other exposed controls: `SPK DSP1 Preload Switch`, `SPK PCM Source`
(`ASP`/`DSP`), `SPK DSP1 Protection cd CSPL_*` (state, errorno,
temperature, output power, attenuation; the ones not SYS), and the
firmware-selection control `SPK DSP1 Firmware` (only "Protection" here).

**5. Fallback "gain cap" test plan** (extends step 6 above; stays at a few
percent volume, 3 s, owner present, speaker never loud):
- A (no files): image without the three files: expect `Failed to request
  firmware` x2 (SPK, RCV), `PCM Source` = `ASP`, cap read back equal to
  `doha-audio-init`'s, quiet 3 s tone plays as today.
- B (bin missing, wmfw present): the loader accepts it, so this case is
  the dangerous one. Expect the build to refuse it; on the phone do not
  select `DSP`. Check dmesg for the missing `.bin` line only.
- C (truncated `.bin`): load fails, DSP stays off, `ASP` plays as today.
- D (all present, no calibration written): `CSPL_STATE`/`ERRORNO` read,
  keep `ASP`, quiet tone, compare `CSPL_TEMPERATURE` with the board
  temperature.
- E (all present and calibrated): as D, then `DSP` for a 3 s quiet tone,
  back to `ASP`.
Cap rule throughout: `doha-audio-init` sets the cap before any route, and
no step here raises it; only after A to E pass and the owner agrees, raise
by at most 3 dB at a time.

### Userspace part in the image (#366, desk, 2026-12-22)

`doha_spk_prot.sh` (vendor/bin) and `doha_spk_prot.rc` (vendor/etc/init), domain
`doha_spk_prot` in `doha_helpers.te`. Written at the desk, nothing run on the
phone, no firmware in the repo. Host test: `mainline/android/spk-prot-selftest.sh`
(33 checks: firmware complete or missing, calibration valid, bad checksum,
missing, out of range, cap not verified, unwritable `CAL_*`).

- `check` at post-fs-data: both amps need wmfw and bin in
  `/vendor/firmware/cirrus/` by the loader's rules in step 1 (suffixed wmfw
  takes only the suffixed bin); stock-named `cs35l41-dsp1-spk-prot.*` there
  counts as an error. A miss is logged at error level (tag `doha-spk-prot`) and
  `vendor.doha.audio.spkprot` = `nofw`.
- `apply` when `vendor.doha.audio.mixer` becomes `ok` (not on `setups`:
  doha-audio-init bumps that before it sets the state), so also after an ADSP
  restart, with persist mounted read only for the run (the same
  `vendor.doha.ro.persist=1` gate and `context=` mount as the sensors; without
  the flag nothing is applied, and `check` says so). It reads
  `factory/audio/{spk,rcv}_{cal_r,ambient}`, needs both amps valid
  (CAL_R 1000..65535, ambient 0..60, digits only; the files have no checksum, so
  CAL_CHECKSUM = CAL_R+1 is computed, and an optional `<amp>_cal_checksum`
  file must equal it), then per amp: `DSP1 Preload Switch` 1 and `CAL_AMBIENT`,
  `CAL_R`, `CAL_STATUS` 1, `CAL_CHECKSUM`, each read back.
- Safe option on any refusal (`nofw`, `nocard`, `nocap`, `nocal`, `badcal`,
  `calfail`): `PCM Source` ASP and `DSP1 Preload Switch` 0 for SPK and RCV,
  so the amps run without the DSP under doha-audio-init's cap. Chosen
  because a bin-less load is the one failure the driver doesn't report, and
  because ASP is today's tested path. The script never touches the cap
  controls. (Superseded, backlog 1036: on success it now selects `DSP` for
  the SPK amp as its last step; see "Speaker playback through the
  protection DSP" below.)
  Fail-closed (#366): each DSP-off write is tried twice. If `PCM Source` ASP
  is still refused, the speaker route (`PRI_MI2S_RX Audio Mixer MultiMedia2`
  0, the control doha-audio-init turns off on a failed cap) is switched off
  and the state is `dspon` (unsafe, not just `calfail`); a refused Preload 0
  alone stays `calfail` plus a warning (Source ASP, DSP bypassed). Re-enabling
  the route is doha-audio-init's job on its next mixer=ok run. With
  `ready` the firmware is loaded and calibrated and (since backlog 1036) SPK
  `PCM Source` is DSP; the route opens only after that, so the HAL's first
  playback cannot reach the DSP before the calibration.
- Added after review: `nomount` (init's persist mount failed, logged apart
  from `nocal`); the umount is tried three times with `postcheck` (1 s wait,
  error log if still mounted) in between; every failed `tinymix` call is
  logged with control and exit code, and a control that doesn't exist is an
  `ERROR`. `vendor.doha.audio.spkprot` has its own type
  (`vendor_doha_spkprot_prop`), so the domain can't set the mixer gate
  `vendor_doha_audio_prop`. `audio_device:chr_file rw` stays: the 24.0 policy
  labels all of `/dev/snd/*` `audio_device`, no narrower type for `controlC*`.
- **`CAL_STATUS` = 1 means "calibration done, valid"** (#366). The kernel
  never interprets it for the CS35L41: `cs_amp_write_cal_coeffs()` writes
  the caller's value (`cs-amp-lib.c:155`), `cs35l41_hda.c:406-414`
  only writes the data it fetched from EFI (`:453`). The meaning comes from the
  sister chip's same flow: `CS35L56_CAL_STATUS_SUCCESS` = 1
  (`cs35l56.h:299`, 3 = out of range, `:300`), polled in
  `cs35l56-shared.c:1052-1056`. Not proven for the CS35L41 by source; the
  phone's dmesg (p1223d-1) shows 1 written and read back and the
  protection firmware completing. The script refuses (`calfail`) unless
  the value reads back.
- Assumptions to check: the persist audio files are readable by user
  `system` (it runs as system, group audio, like the sensors' prep); the RCV
  amp's controls are named `RCV ...` as for SPK; `CAL_*` are writable with the
  core stopped (else `calfail`, see step 4's kernel-patch option).

**Verify on the phone (owner present, volume at 5 to 10 percent, 3 s tones at
most, nothing loud).** Needs an image built with the product's
four `PRODUCT_COPY_FILES` lines (device.mk, 2026-12-22): they install the
vendor tree's `cs35l41-dsp1-prot.wmfw` as `-doha-spk.wmfw` and `-doha-rcv.wmfw`
and the two tuning bins as `-doha-{spk,rcv}.bin` under
`/vendor/firmware/cirrus/`. Not built or run yet. (The initramfs images still
leave cs35l41 out; this is for the Android product.)
1. Without the files (case A): `adb logcat -d -s doha-spk-prot` shows the
   `ERROR` lines, `getprop vendor.doha.audio.spkprot` = `nofw`,
   `tinymix -D 0 'SPK PCM Source'` = ASP, the cap reads as doha-audio-init's
   (`SPK Analog PCM Volume` 10, `SPK Digital PCM Volume` 769), a quiet tone plays
   as before.
2. With the files and persist valid: `spkprot` = `ready`; `dmesg | grep -i
   'cs35l41\|DSP1'` shows the firmware loaded, no `Failed to request`;
   `tinymix -D 0 | grep ' cd '` lists the controls; read `CAL_R`, `CAL_STATUS` (1),
   `CAL_CHECKSUM` (`CAL_R`+1) for SPK and RCV, and compare `CAL_R` and
   `CAL_AMBIENT` with the persist.img backup's files read with `debugfs` (persist is
   unmounted again after the run).
3. Bad data: not tested on the phone (no write to persist); the host test
   covers it.
4. Only then step E of the gain cap plan: `tinymix -D 0 'SPK PCM Source'
   DSP`, one 3 s tone at 5 percent, `CSPL_STATE`/`CSPL_ERRORNO` read, back to
   ASP. Any `Firmware status is invalid` in dmesg: back to ASP at once.

#### Enabling steps and expected dmesg (device.mk install, desk, 2026-12-22)

Nothing loads at probe: `cs35l41_dsp_init()` only sets up the DSP, and the
files are requested in `wm_adsp_early_event()` when DAPM powers `DSP1` (the
`DSP1 Preload Switch` or a stream with the DSP in the path). Nothing in the
audio HAL's mixer paths or in `doha-audio-init` sets either control; only
`doha_spk_prot.sh apply` does (Preload Switch, after the gain cap is
verified, with persist mounted read only), and it leaves `PCM Source` on ASP.
The `DSP1 Firmware` control has the single choice "Protection": no
selection needed. So the enabling sequence is the existing one: boot,
`vendor.doha.audio.mixer=ok`, `apply` runs by itself, then the manual step
(owner present, 5 to 10 percent volume, 3 s tones) `tinymix -D 0 'SPK PCM
Source' DSP`, and back to `ASP` afterwards. Until protection is proven,
tests stay at a few percent volume under the existing gain cap.
Expected `dmesg` per amp on Preload (RCV first in the plan): the wm_adsp
lines `cs35l41 0-004x: DSP1: Firmware version: 3`, `DSP1: ...-doha-spk.wmfw:
Fw ... ` / the algorithm list, then the `.bin` coefficient load line, and no
`Failed to request firmware` or `Direct firmware load ... failed`. (The exact
wording is from the driver source, not from a run; a missing bin shows only
as one failed `-doha-<amp>.bin` request, which `doha_spk_prot.sh check`
reports as `nofw`.) On the first stream: no `Firmware status is invalid`.
SELinux: `/vendor/firmware` files are `vendor_file`, readable by the kernel
loader; no new label is needed (the AW8695 and touch files use the same
directory with no file_contexts entry).

### Why p1222e ended in `calfail` and silent logs (#366, desk, 2026-12-22)

Run: `~/doha/mainline/logs/p1222e-a/` (dmesg-late, logcat) and `p1222e-run/step6.txt`.
Read from the kernel at v7.4 (`sound/soc/codecs/wm_adsp.c`, `cs35l41.c`) and the script.

**Cause 1 (calfail, `DSP1 Preload Switch` Off, no RCV load): the firmware loads
asynchronously, the script wrote the CAL controls at once.**
- `cs35l41_dsp_preload_ev()` (cs35l41.c:184) calls `wm_adsp_early_event()`, which only does
  `queue_work(system_dfl_wq, &dsp->boot_work)` (wm_adsp.c:1072). The Preload write returns
  immediately; `wm_adsp_power_up()` runs later and cs_dsp creates the `... DSP1 Protection cd
  CAL_*` ALSA controls while parsing the wmfw.
- dmesg-late.txt: `apply` started 28.604 and init says it finished 28.657 (53 ms); the first
  load line (`cs35l41 1-0041: DSP1: ...-doha-spk.wmfw: format 3`) is at 28.777, the bin at 29.51.
  So the CAL writes ran 100 to 800 ms before the controls existed (the firmware was still
  loading, or not even started).
- `write_cal SPK spk && write_cal RCV rcv`: the SPK write failed, `&&` skipped RCV, so RCV's
  Preload was never set (no RCV load line), and `dsp_off` then wrote Preload 0 and PCM Source
  ASP on both amps: `calfail`, Preload Off, exactly the observed end state. The SPK firmware
  that did load was the queued work running after `dsp_off`'s power-down.
- Fix (doha_spk_prot.sh, selftest 50/50): switch BOTH amps on first, then per amp wait up to
  10 s for the `CAL_R` control (`tinymix -v` succeeds), then write and read back. A control
  that never appears logs its name and gives `calfail` as before.
- Unverified on the phone: the control's exact name (`SPK DSP1 Protection cd CAL_R` is from
  the earlier desk reading; the new log line prints the `tinymix controls | grep CAL`
  command to check) and whether CAL_STATUS=1 is accepted. If the wait times out with the
  firmware loaded, list the controls; that is then candidate 2 (name or prefix differs).

**Cause 2 (candidate, silent logs): `log -t` from an init `exec` never reached logcat.**
No pid 656 (check) or 801 (apply) line in `logcat -b all`, no avc from `doha_spk_prot`,
although every failure path of the script logs. `doha_usb_bind` (an init service, same
toybox_vendor `log`) does reach logcat (p1215f), and the helpers run from `exec` that do show
up (doha_battery, doha-adbwifi, doha-audio-init) all write `/dev/kmsg` (pid 0 lines in
`logcat -b kernel` and dmesg). The mechanism was not found from logs alone; the script now
writes both (`log` and `/dev/kmsg`; the domain gets `kmsg_device:chr_file w_file_perms`), so
the next run shows the lines in dmesg whatever the reason. Read them there:
`dmesg | grep doha-spk-prot`.

### Why p1223b still ended in `calfail` (#366, desk, 2026-12-22)

Logs `~/doha/mainline/logs/p1223b/` (dmesg-late.txt, tinymix.txt, logcat.txt); tinyalsa
source `external/tinyalsa/tinymix.c` of the 24.0 tree; kernel `cs-amp-lib.c` read only.

- **apply ran.** `vendor.doha.audio.mixer=ok && vendor.doha.ro.persist=1` fired at 31.53 s,
  persist mounted read only (EXT4 mmcblk0p46 at 31.56), `exec 22 ... apply` pid 809 ran
  31.63 to 34.67 s and exited 1. Both amps loaded firmware meanwhile (SPK bin 32.49, RCV bin
  33.78), so the wait from the p1222e fix worked. The first umount succeeded (34.705); the
  two retries then fail with EINVAL (nothing mounted), harmless noise.
- **Cause of `calfail`: tinymix's BYTES handling.** The `CAL_*` controls are 4-byte BYTES
  controls holding one big-endian DSP word (`cs_amp_write_cal_coeff()` does `cpu_to_be32()`).
  tinymix takes one argument per byte (0..255), and after a successful byte write
  `tinymix_set_value()` still returns ENOENT, so tinymix exits 2. The script wrote
  `CAL_AMBIENT 28` = byte 0 only (`1c 00 00 00`, i.e. 0x1c000000), saw exit 2, called it a
  failure: `write_cal SPK` failed, `&&` skipped RCV, `dsp_off` set Preload 0 on both. Had
  the exit code been 0, `CAL_R` (> 255) would have been refused with exit 1, and the
  read-back compared ` 1c 00 00 00` with `28` anyway.
- **The byte-order difference** is not two writers disagreeing: SPK `1c 00 00 00` is the
  script's one-byte write; RCV `00 00 00 17` (23, big-endian) was never written by anyone (no
  kernel code writes CAL_* on a DT system), it is the firmware's default (0x00000017 is in
  both stock tuning bins).
- **Cause of the silent logs: DAC on /dev/kmsg.** First-stage init makes `/dev/kmsg` 0600
  root:root; the script runs as uid system (`exec - system audio`), so `echo > /dev/kmsg`
  got EACCES (a DAC refusal, hence no avc) and `2>/dev/null` hid it. The helpers whose lines
  do show run as root (doha_battery) or use `stdio_to_kmsg`, which opens `/dev/kmsg_debug`
  (0622 on debuggable builds; doha-audio-init). logcat is no evidence either way: its main
  buffer holds nothing older than 13:17:34.9 (after apply), while the system buffer keeps
  boot-time entries, so the `log -t` lines rolled out during first boot.
- **Fix (branch calfail2-366, selftest 66/66 in dash and bash):** `setword` writes the four
  big-endian bytes, ignores tinymix's exit code, reads the word back (`tinymix -v`, last two
  hex digits per byte since a byte >= 0x80 prints as ffffffXX) and compares; each CAL_*
  is read back right after its write, still in cs_amp order. `kmsg()` writes
  `/dev/kmsg_debug`, then `/dev/kmsg` (only existing nodes); sepolicy gets
  `kmsg_debug_device:chr_file w_file_perms`. The fake tinymix in the selftest now behaves
  like the real one on BYTES controls.
- Left after this run: SPK's cs_dsp cache holds 0x1c000000 for CAL_AMBIENT until the next
  apply rewrites it (the DSP is not in the path, PCM Source ASP). CAL_STATUS=1 is still
  unverified.
- **Next phone check:** `getprop vendor.doha.audio.spkprot` (expect `ready`);
  `dmesg | grep doha-spk-prot` (per amp a "CAL_AMBIENT t, CAL_R r, ... written and read back"
  line, or the line naming the control that read back wrong); `tinymix -D 0 -v '<P> DSP1
  Protection cd CAL_<X>'` for P in SPK RCV, X in AMBIENT R STATUS CHECKSUM (big-endian words
  matching persist's values, CHECKSUM = R+1); both Preload Switch On, both PCM Source ASP;
  `dmesg | grep -i 'cs35l41.*\(err\|fail\)'` for a DSP refusal of CAL_STATUS=1. Nothing in
  the check plays sound.

### CAL write: what the DSP does with it (#366, desk, 2026-12-22)

Question after p1223c: the script wrote and read back `CAL_R` (the unit's two
values), `CAL_CHECKSUM` (R+1), `CAL_AMBIENT` 0x1c, `CAL_STATUS` 1, and
`dmesg | grep -i 'cs35l41.*\(err\|fail\)'` was empty. Does the protection
firmware accept that? Sources are the GPL kernel only (tree
`~/android/doha-mainline-kernel`, branch p1223b); no firmware read for this.
The firmware's own logic is not in any open source, so the verdict below is
what the kernel can prove, and what it cannot.

**What the kernel does with a CAL write (all proven by source)**
- `cs_amp_write_cal_coeffs()` writes four 32-bit words, in this order:
  AMBIENT, R, STATUS, CHECKSUM (`cs-amp-lib.c:147,151,155,159`). Each word
  goes through `cs_amp_write_cal_coeff()` as `cpu_to_be32(val)`
  (`cs-amp-lib.c:80,94`), so a control holds one big-endian word.
- The value is not touched by any validation in the kernel: no range check on
  R, no check that CHECKSUM matches (`cs-amp-lib.c:133-163`). The checksum
  rule is the caller's: **CHECKSUM = CAL_R + 1**, literally `data->calR + 1`
  (`cs-amp-lib.c:159`). It is not R + STATUS (that is also R + 1 only because
  STATUS is 1; upstream writes R + 1 whatever STATUS is).
- Types of the source struct: `calAmbient` s8, `calStatus` u8, `calR` u16
  (`cs-amp-lib.h:15-20`). So upstream's valid R is 0..65535 and AMBIENT is a
  signed byte in degrees C (read back as `(s8)val`, `cs-amp-lib.c:183`).
  0x1c = 28 degrees C is a plausible room temperature. Our R values (4 and
  5 digits, not quoted) fit u16.
- Write path in `cs_dsp`: `cs_dsp_coeff_write_ctrl()` (`cs_dsp.c:809-843`)
  returns -EPERM for a non-writeable control, -EINVAL if too long, and always
  updates the control's cache (`ctl->set = 1`). Only if the control is enabled
  **and the core is running** does it touch DSP memory
  (`cs_dsp.c:837`, `ctl->enabled && dsp->running && !dsp->hibernating`).
  With the core stopped, the value sits in the cache and is pushed to DSP
  memory by `cs_dsp_coeff_sync_controls()` (`cs_dsp.c:997-1010`) from
  `cs_dsp_run()` (`cs_dsp.c:2938`). So our write/read-back proves only that
  the cache took the value (reads come from the cache while the core is
  stopped). The DSP has not seen it until the first `DSP1 Preload`/stream run.
- The upstream flow for CS35L41 (HDA driver, the only caller) does the same
  as ours: `cs_dsp_power_up()` then `cs35l41_hda_apply_calibration()`
  (`cs35l41_hda.c:593-598`), i.e. writes with the core stopped, to the cache,
  with the same four names in algorithm 205 (0xCD), XM
  (`cs35l41_hda.c:30-35,67-74`). That is the same layout as the control list
  of our firmware (`... DSP1 Protection cd CAL_*`). Source of the values there
  is EFI (`cs35l41_hda.c:444-465`); `calStatus` comes from that EFI record
  unmodified, the driver never writes a constant. The only place the kernel
  defines a status value is CS35L56: `CS35L56_CAL_STATUS_SUCCESS` = 1,
  `..._OUT_OF_RANGE` = 3 (`include/sound/cs35l56.h:299-300`), used in its
  calibration poll (`cs35l56-shared.c:1048-1066`, which waits for CAL_STATUS
  to become 1 and reports 3 as -ERANGE). So for CS35L56 firmware, STATUS 1 =
  "calibration done, valid" and 3 = "result out of range", and the status word
  is **written by the firmware** after a calibration run. For CS35L41 the
  kernel carries no constant at all.

**What the firmware does (not provable from the kernel)**
- Nothing in the kernel says the CS35L41 protection firmware validates
  CHECKSUM, or what it does on a mismatch. By analogy with the CS35L56 flow
  and from the name, the DSP most likely loads R/AMBIENT as the speaker's
  calibrated voice-coil resistance only if STATUS says "calibrated" and
  CHECKSUM == R + 1, and otherwise uses the defaults compiled into the
  tuning (`.bin`). The RCV default CAL_AMBIENT 0x17 (23 C) seen in p1223b is
  such a default. This is inference, not source.
- Nothing in the kernel reads a rejection. The cs35l41 ASoC driver calls no
  `cs-amp-lib` function and never reads `CSPL_ERRORNO`; the only firmware
  status it checks is the mailbox (`cs35l41-lib.c:1455-1500`: `CSPL error
  detected` for status 0xffffffff/0x00ffffff, and then only for mailbox
  commands, not for CAL). So the empty `cs35l41.*err|fail` grep in p1223c
  rules out a kernel-visible error (cs_dsp write error, mailbox error) and
  nothing more. A silent firmware-side rejection (CAL ignored, defaults kept)
  would show no dmesg line.

**Verdict on "does the DSP reject CAL_STATUS=1":** unproven, but no sign of it
and the write is what upstream does with a successful CS35L41 calibration
record (status is whatever the factory run stored, and on the CS35L56 sibling
success is 1). Our persist has no status file, so 1 is a reasoned guess. The
checksum rule is certain; R and AMBIENT are in the types' range. Nothing of
ours looks wrong: both R values and AMBIENT 28 are plausible, CHECKSUM = R+1
reads back right. The earlier byte-0 write (0x1c000000, SPK AMBIENT) was a
tinymix artefact (see the p1223b section); it was only in the cache with the
DSP not running, and p1223c's apply rewrote it as 0x0000001c, so it is not a
concern. One real gap: the values are in the cache only. A later `DSP1
Preload` cycle reloads the firmware (`cs_dsp_power_up`); whether the cache
survives a reload is by `ctl->set` (the control keeps `set` in the list), so
check that the value is still there after the next load, not only after apply.

**Readable on the next image (all exist as ALSA controls in the p1223b
tinymix dump, `SPK`/`RCV DSP1 Protection cd <name>`, 4-byte BYTES):**
1. `CSPL_ERRORNO` (should stay 0) and `CSPL_STATE` after the DSP has run
   (needs a run: select `PCM Source` DSP quietly, or any stream with Preload
   On; at the desk we know only that the controls exist).
2. `CAL_SET_STATUS` and `CAL_R_SELECTED`: names suggest "which calibration
   source the firmware picked" (default vs. set) and the R it actually uses.
   If `CAL_R_SELECTED` = the unit's own values after the run, the DSP took our CAL;
   if it shows the firmware default, it rejected it (bad status or checksum).
   Meaning not documented: confirm by first reading them on a reload without
   our write (baseline), then with it.
3. `CAL_STATUS` after the run: if the firmware rewrites it (e.g. to 0 or 3),
   it judged our data. Still 1 = untouched or accepted.
4. dmesg: `cs35l41.*\(err\|fail\)` (kernel errors only), and
   `CSPL Error Detected` (mailbox).
Keep the cap in place and the volume low for any run with the DSP selected.

### Is the amp temperature readable? (#366, desk, 2026-12-23)

Answer: yes, through one ALSA control per amp, not through hwmon or a
driver register.
- hwmon: none. The mainline `cs35l41` driver has no hwmon code
  (`grep -i hwmon` over `cs35l41.c`, `cs35l41-lib.c`, `include/sound/cs35l41.h`
  finds nothing; `drivers/hwmon` has no CS35L41 driver). Downstream
  (`~/android/doha-kernel/sound/soc/codecs/cs35l41-tables.c:61-62,178-180`)
  only lists the same DTEMP registers.
- Chip register: the driver touches `CS35L41_DTEMP_WARN_THLD` 0x4220,
  `DTEMP_CFG` 0x4224, `DTEMP_EN` 0x4308 (`include/sound/cs35l41.h:75-77`;
  readable `cs35l41-lib.c:129-131`, `DTEMP_EN` volatile at :391) but never
  reads a temperature value from them; the header names no result field.
  The driver also routes the temperature monitor to the DSP input RX7
  (`cs35l41.c:1140-1141`, `CS35L41_INPUT_SRC_TEMPMON` 0x3A,
  `cs35l41.h:652`; `TEMPMON` supply `cs35l41.c:568`, widgets :562, :574).
  Over-temperature only shows as the WARN/ERR interrupt (`cs35l41.c:432-440`).
- DSP firmware control: `prot.wmfw` exports `CSPL_TEMPERATURE` (strings in
  the firmware, see above), and `wm_adsp` exposes it as BYTE, 4 bytes:
  `SPK DSP1 Protection cd CSPL_TEMPERATURE` and the `RCV` twin, present in
  the p1223b tinymix dump
  (`~/doha/mainline/logs/p1223b/tinymix.txt`: control 1826 on line 1840, `RCV` control 1871 on line 1891). The stock dump
  has it too (`m224-stock/tinymix-a.txt`, as `DSP1X protection`).
- Needs: the DSP running (a stream with Preload on, or the amp in use).
  `cs_dsp_coeff_read_ctrl()` (`drivers/firmware/cirrus/cs_dsp.c:927-937`):
  a volatile control reads DSP memory only while the DSP runs, else it
  returns -EPERM. A non-volatile control returns the cache, and refreshes
  it from DSP memory only when `!ctl->flags` and the DSP runs (:933); with
  the DSP stopped it returns the stale cache (0 before the first run), no
  error. The control's flags are in the wmfw and not checked at the desk,
  so read it while a tone plays (`spkprot-play-check.sh` does). Firmware controls
  flagged SYS would not be exposed at all, but this one is listed.
- Safe to read: yes. The ALSA getter `wm_coeff_get`
  (`sound/soc/codecs/wm_adsp.c:466-475`) only calls
  `cs_dsp_coeff_lock_and_read_ctrl`: a read of DSP memory under the power
  lock, no register write, no state change. Do not write the control, and do
  not use the SYS/CAL write path for this.
- Unknown: the unit and format of the 4-byte value (probably a fixed-point
  degrees C, unverified: compare with the board temperature, plan D at
  :1903). `spkprot-play-check.sh go` prints the raw bytes for both amps.
  Web check (#366, 2026-12-25): not settled. No public source mentions
  `CSPL_TEMPERATURE`: searches of the web, GitHub, kernel.org and lore
  find only the Cirrus product page ("thermal and excursion limits"),
  generic speaker-temperature patents and `CSPL_MBOX_*` mailbox enums.
  Mainline v7.4 never touches it (`grep CSPL_TEMPERATURE sound/` empty). The wmfw
  of `doha-spk` only names the control (`CSPL_TEMPERATURE` and its
  `CSPL_CSPL_TEMPERATURE` alias, next to `CSPL_ERRORNO` and
  `CSPL_OVERSIGHT_GAIN`); no description, unit or type text, and no
  degree/Q-format wording anywhere in it. The only sourced neighbour:
  `CAL_AMBIENT` is `s8 calAmbient` in whole degrees C
  (`include/sound/cs-amp-lib.h:18`), which does not tell the format of
  the estimate. Decode kept honest: `spkprot-play-check.sh go` now prints,
  per amp, the 4 hex bytes read as little-endian and as big-endian
  integer (selftest `go_temp_decode`: `1c 00 00 00` gives `LE=28
  BE=469762048`); compare against the board temperature to pick the order
  and scale. Needs the phone run (plan D) to settle.

### p1223d-1: speaker protection on an enforcing image (#366, 2026-12-22)

Run `p1223d-1` (enforcing, `ro.boot.selinux=enforcing`, with PR 478): no
`doha-spk-prot` denial. The domain-denial count in `avc.out` is 0; the only
two denials are from the `shell` test harness (`dmesg` syslog_read, `ip`
net_data_file search), not product bugs. dmesg
(`~/doha/mainline/logs/p1223d-1/dmesg.txt`):

```
[   28.296778] doha-spk-prot: protection firmware complete for both amps
[   35.521227] doha-spk-prot: SPK: CAL_AMBIENT 28, CAL_R <r>, CAL_STATUS 1, CAL_CHECKSUM <r+1> written and read back
[   35.853758] doha-spk-prot: RCV: CAL_AMBIENT 28, CAL_R <r>, CAL_STATUS 1, CAL_CHECKSUM <r+1> written and read back
[   35.889545] doha-spk-prot: calibration written and verified for both amps (PCM Source unchanged)
```

`vendor.doha.audio.spkprot` was `ready` (as read on the phone, #366 comment
14591; the property is not in the saved `getprop.txt`). Nothing was played in
this run.

Still open: what the DSP does with the CAL during playback. That needs one
quiet tone through `spkprot-play-check.sh` (#520); the orchestrator decides on the GO (see below).

### After an ADSP restart: the amp firmware controls don't come back (#366, desk, 2026-12-24)

Seen in `p1228-1` (#254 comment 20507, PR 896 comment 20556; logs
`~/doha/mainline/logs/p1228-1/`): at boot the cs35l41 DSP1 firmware
loads (`dmesg-after-audioinit.txt` 28.09 SPK, 29.39 RCV) and the
gate writes the calibration. After `test-boot.sh audioinit` crashed
the ADSP (209.41) the card registers again (213.51), the gate writes
"DSP1 Preload Switch" 1, and `SPK DSP1 Protection cd CAL_R` never
appears (224.40, state `calfail`); the kernel log has no cs35l41
firmware load up to 266 s. Code references below are to the v7.4
tree `~/android/doha-mainline-kernel-p1227k`.

**Cause (from the code, settled on paper, not yet measured).** The
amps' DSP state and their firmware controls live in the cs35l41 I2C
device, which the ADSP restart doesn't touch; only the sound card is
torn down and rebuilt. Step by step:

1. The q6afe, q6asm and q6adm DAI/routing components are children of the
   APR services (`devm_of_platform_populate`, q6afe.c:2132,
   q6asm.c:1660, q6adm.c:582). The services go away with the ADSP,
   their components unregister, and `snd_soc_del_component_unlocked()`
   unbinds the card (soc-core.c:2264-2275). The card binds again when
   the components come back (soc-core.c:2349).
2. Unbinding runs `soc_cleanup_card_resources()` (soc-core.c:1623):
   `snd_card_disconnect_sync`, the DAPM shutdown, each component's
   `remove`, then `snd_card_free` (:1657), which frees **every control
   on the card**, the firmware's `CAL_*` controls included.
3. The cs35l41 `remove` is only `wm_adsp2_component_remove()`
   (cs35l41.c:949-954 -> wm_adsp.c), which clears debugfs and
   `dsp->component`. It doesn't power the DSP down and doesn't reset
   `dsp->preloaded`, and it can't drop cs_dsp's control list. The amp
   keeps its firmware: `cs_dsp.booted` stays true.
4. On the new card `wm_adsp2_component_probe()` disables the
   "DSP1 Preload" pin on the fresh DAPM widgets; nothing else.
5. The gate's `Preload Switch 1` write: `wm_adsp2_preloader_put()`
   returns 0 at once because `dsp->preloaded` is already 1
   (wm_adsp.c:995). Even if it went on, `cs35l41_dsp_preload_ev()`
   skips the load when `booted` is set (cs35l41.c:193). So no load and
   no dmesg line, which matches the log.
6. The deeper problem: the `CAL_*` ALSA controls are added only by
   `wm_adsp_control_add()` (wm_adsp.c:587, via `wm_adsp_ctl_work`
   :543-585), which cs_dsp calls only when it **creates** a control
   (`cs_dsp_create_control()`, cs_dsp.c:1044-1101). On a reload it
   finds each control already in `ctl_list`, sets `enabled` and returns
   before `control_add` (cs_dsp.c:1053-1063). `cs_dsp_power_down()`
   only disables controls (:2866-2885); only `cs_dsp_remove()` (driver
   unbind) frees them (:3103-3111).

So the hypothesis in PR 896 ("Preload still On, so writing 1 queues
nothing") is right about the load but not enough: **writing Preload 0
then 1 would reload the firmware and still not bring `CAL_R` back.**
The 0 write powers the DSP down (`cs35l41_dsp_preload_ev` PRE_PMD with
`preloaded` 0 -> `wm_adsp_power_down`), the 1 write loads it again, and
cs_dsp re-enables its old controls without adding them to the new card.
That is also what the gate's own fallback did in `p1228-1`: on
`calfail`, `dsp_off` wrote Preload 0 (hence "Preload Off" afterwards),
which unloaded the still-good firmware.

Side note: until that Preload 0 the amps were still protected in the
kernel's sense. The firmware stayed loaded, and the calibration written
at boot sits in the cs_dsp cache (`ctl->set`), which
`cs_dsp_coeff_sync_controls()` writes back to the DSP on each run
(cs_dsp.c:997-1012). Only userspace's view (the controls) was gone,
so the gate couldn't verify it and rightly refused.

No upstream report or fix found. Background: in the HDA cs35l41 driver
Richard Fitzgerald noted that the amp driver "doesn't clean up the
cs_dsp instance in its unbind()", so controls are not cleaned up
([LKML, 2024-05-03](https://lkml.iu.edu/hypermail/linux/kernel/2405.0/03000.html));
cs35l56's ASoC `component_remove` powers its DSP down
(`cs35l56.c:1598-1618`), which doesn't help here either (point 6).
Charles Keepax (Cirrus) described the wm_adsp practice as disabling the
controls when the firmware is unloaded, not removing them, and why
their creation runs from a work item
([LKML, 2022-05-30](https://lkml.iu.edu/hypermail/linux/kernel/2205.3/05851.html));
that disable-only rule is what bites after a card rebind. Most Cirrus
users have the DSP and the card on one device, where a card-only
rebind doesn't happen; a Qualcomm ADSP restart is exactly that case.

**Fix: kernel draft 0250** (`mainline/patches-draft/0250-ASoC-wm_adsp-add-the-firmware-controls-again-on-re-probe.patch`,
untested on hardware). `wm_adsp2_component_probe()` schedules each
existing control's add work again (a no-op on the first probe, when
the list is empty), and `wm_adsp2_component_remove()` flushes
`boot_work` and cancels that work, so it never runs against a removed
component (not under `pwr_lock`: a control put holds the card's
`controls_rwsem` while it waits for `pwr_lock`). After a restart the
new card then has the same `SPK`/`RCV DSP1 Protection cd CAL_*`
controls with the cached values, the firmware stays loaded, and the
gate's existing steps work: Preload 1 is accepted as no change,
`wait_cal` finds `CAL_R` (it appears a moment after the card,
from a work item, well within its 10 s), `write_cal` writes and reads
back. Checked: `git apply --check` on the p1227k tree, and
`wm_adsp.c` compiles clean with the p1228k build flags (clang r596125,
plus `-W`).

A userspace-only fix would be to unbind and bind the cs35l41 I2C driver
(`/sys/bus/i2c/drivers/cs35l41/{unbind,bind}`, `1-0040` and
`1-0041`) after the card is back: `cs_dsp_remove()` frees the
controls and the next Preload load creates them again. Not
recommended: it resets both amps, needs a sepolicy rule for sysfs
driver binding, and unbinds the card once more, which
`doha-audio-init` sees as another restart.

**Userspace after 0250** (doha_spk_prot.sh, owned by another branch,
see the #366 backlog note): no Preload 0/1 dance. On an apply after a
restart, read `<P> DSP1 Preload Switch` first; if it is On, log
"firmware still loaded from before the restart" and go straight to
`wait_cal`. If `CAL_R` is still missing then, log that the kernel
lacks 0250 and keep the state `calfail` **without** `dsp_off`'s
Preload 0 (PCM Source ASP alone keeps the DSP out of the path, and
unloading gains nothing).

**Phone check that settles it** (no tone, read only, an image without
0250): right after the card re-registers and before the gate's
fallback runs (within ~10 s of "registered again"), read
`/sys/kernel/debug/asoc/*/cs35l41.1-0041/DSP1/booted` (expected `Y`)
and `.../DSP1/controls` (expected to list `CAL_R`, enabled) while
`tinymix -D 0 controls | grep -c 'DSP1 Protection'` prints 0.
(debugfs may need `mount -t debugfs debugfs /sys/kernel/debug`
first.) With 0250 in the image, the same ADSP restart should end in
`vendor.doha.audio.spkprot` `ready` and a CAL_R read back.

### Speaker playback through the protection DSP (#366, backlog 1036, desk, 2026-12-24)

**Result (p1246-install, 2026-12-27, #366): PASS, very soft tones only.** Two
`spkprot-play-check.sh go` runs, one after the boot and one after 4 system
suspends: SPK `PCM Source` DSP, the DSP running, `CSPL_ERRORNO` 0 while the
tone played, no amplifier, q6 or avc errors. RCV stays on ASP with its DSP off,
as designed. The microphone doesn't hear the script's -40 dBFS beep; a separate
quiet tone was recorded 33 dB above silence. Not tested: normal and high
volume, the loudness comparison by ear, and an ADSP restart on this image
(steps 6 and 7 of the plan below). The rest of this section was written before
the test.

Finding from PR 900 (#366 comment 20832): with `PCM Source` = `ASP` the
protection firmware is loaded (Preload) and calibrated (state `ready`) but
**never runs**, so the speaker plays with no thermal or excursion
protection, only the gain cap. Fix on branch `spkprot-dsp-route-1036`: the
SPK amp's audio now goes through its DSP. Code references are to the
p1230k kernel (`~/android/doha-mainline-kernel-p1227k`, read only), not run
on the phone.

**Why ASP can't protect (from the code).** `cs_dsp_run()` is called only
from the `DSP1` DAPM widget's POST_PMU (`cs35l41_dsp_audio_ev`,
cs35l41.c:213-250; widget :545). `DSP1` is an output driver fed by
`DSP RX1/RX2 Source` (:598-599) and the V/I/temperature monitors
(:642-646); its only sinks are `PCM Source` = `DSP` (:671) and the ASP TX
muxes set to DSPTX (capture). With `ASP` it has no powered sink and stays
off. The Preload switch only loads the firmware (`booted`). Volatile
`CSPL_*` reads return -EPERM unless `running` and not `hibernating`
(cs_dsp.c:927-931).

**Control values for speaker playback** (written by `doha_spk_prot.sh
apply` after the calibration, each read back):

| Control | Value | Why |
|---|---|---|
| `SPK DSP RX1 Source` | `ASPRX1` | the amp's own slot into the DSP (kernel default too) |
| `SPK DSP RX2 Source` | `ASPRX1` | kernel default is `ASPRX2`; stock, the Steam Deck UCM and the HDA driver for a left/right amp all use the amp's own slot |
| `SPK PCM Source` | `DSP` (0x32, DSP1TX1) | DSP output to the class-D path; same value the HDA driver writes in DSP mode (`cs35l41_hda_config_dsp`) |
| `RCV PCM Source` | `ASP` (unchanged) | earpiece, calls only, kernel cap analog <= 4; stock's `handset` path is ASP too |
| `SPK`/`RCV DSP1 Preload Switch` | 1 (unchanged) | firmware loaded and kept |
| `SPK Analog`/`Digital PCM Volume` | 10 / 769 (unchanged) | the cap stays; the amp's digital volume follows the PCM source mux (assumption from the datasheet block diagram, not measured) |

References: stock `sku_doha/mixer_paths.xml` (`~/android/doha-24.0/device/motorola/amogus_doha/rootdir/vendor/etc/audio/sku_doha/`,
defaults :110-113 `DSP RX1/RX2 Source` ASPRX1, path `speaker` :967-985
`SPK/RCV PCM Source` DSP, `voice-speaker` :1058-1068 DSP, `handset`
:997-1002 RCV ASP); upstream's only UCM user of the ASoC cs35l41 DSP, the
Steam Deck ([alsa-ucm-conf `ucm2/AMD/acp5x/HiFi.conf`](https://github.com/alsa-project/alsa-ucm-conf/blob/master/ucm2/AMD/acp5x/HiFi.conf):
`Left/Right PCM Source` DSP in the verb, `DSP RX1/RX2 Source` the amp's own
slot and `DSP1 Preload Switch` 1 for the speaker device); HDA
`cs35l41_update_mixer` (cs35l41_hda.c:639-672).

**When the DSP starts and stops.**
1. Boot, `doha-audio-init` setup: route off, cap set and read back,
   `SPK PCM Source` ASP (at every setup), new generation.
2. `apply`: Preload 1 on both amps (load, controls appear), `CAL_*` written
   and read back. The core is stopped, so the values go to cs_dsp's control
   cache. Then the three controls above, read back. State `ready`.
3. The gate opens the route (only on this generation's `ready`).
4. First stream: DAPM powers ASPRX1 -> DSP RX1 Source -> DSP1 -> PCM Source
   -> CLASS H -> Main AMP. DSP1 POST_PMU with `running` false ->
   `wm_adsp_run` -> `cs_dsp_run()`: enable core, write the cached controls
   (`cs_dsp_coeff_sync_controls`, cs_dsp.c:2937, the CAL values included),
   start the core, `running` = Y.
5. Stream end: DSP1 PRE_PMD sends the CSPL `PAUSE` mailbox command; the core
   is not stopped, `running` stays Y. Next stream: POST_PMU reads
   `DSP_MBOX_2` (RUNNING or PAUSED, else `Firmware status is invalid` and
   -EINVAL) and sends `RESUME`.
6. 3 s after the last use the amp runtime-suspends (autosuspend 3000 ms,
   cs35l41.c:1338). With `running` Y it now **hibernates** (cs35l41.c:1395-1411:
   `wm_adsp_hibernate`, CSPL `HIBERNATE` mailbox); resume restores the
   registers and re-syncs the controls (cs_dsp.c:1143-1147). This path never
   ran on doha before (with ASP `running` was N, so suspend returned
   early). `CSPL_*` reads give -EPERM while hibernating, so read them during a
   tone.
7. Failure (`dsp_off`): `PCM Source` ASP, and Preload 0 except after a
   restart; Preload 0 stops and powers down the DSP.

**Calibration before run.** The rule is the upstream HDA flow:
`cs_dsp_power_up()`, then `cs35l41_hda_apply_calibration()` with the core
stopped, then `cs_dsp_run()` (cs35l41_hda.c:591-598, :1135). Ours is the
same through the cache: `apply` writes while stopped, `cs_dsp_run()` syncs
before `start_core`. Switching to DSP only after the read-back, and the
route opening only on `ready`, keeps the firmware from ever running
uncalibrated. Ambient: `CAL_AMBIENT` from persist, written once, as upstream
does. The firmware's live temperature comes from TEMPMON on DSP RX7
(cs35l41.c:1140), so there is no runtime ambient to feed.

**After an ADSP restart.** Only the card is rebuilt; the amps keep their
firmware and the core keeps `running` (paused). `doha-audio-init` writes
`SPK PCM Source` ASP at its setup (comment added there). `apply` sees
Preload On (restart), writes no Preload, waits for `CAL_R` (re-added by
kernel draft 0250, applied in p1230k as `aa7bbd0a6`), writes `CAL_*` again
and then selects DSP. With the core running and not hibernating those
writes go straight to DSP memory; the values are the same, so nothing
changes. Whether the firmware would pick up a *different* value without a
reload is unknown (the HDA flow suggests it reads them at start); persist
doesn't change, so it doesn't matter here. Without 0250: `calfail`, ASP,
route off, as before.

**Does the 896 gate need "DSP1 running"?** No; it can't have it. `DSP1`
runs only with a stream, and the gate decides before the route opens, so
there is no `running` to check yet. `ready` now also means `SPK PCM Source`
reads `DSP` (and both RX sources `ASPRX1`), checked by the script; any
refusal is the new state `routefail` (DSP off, route off). A first-playback
check in the product is not added: debugfs is not mounted or allowed for the
product domains, and volatile `CSPL_*` reads fail while the amp hibernates,
so it would need the HAL to read `CSPL_ERRORNO` during a stream. The failure
directions without it: (a) `cs_dsp_run()` fails at the first stream: DAPM
logs the DSP1 event error and the amp's input is a stopped DSP; the
expected result is silence, not unprotected sound (assumption, not to be
tested on purpose); (b) the firmware runs but works on defaults (CAL or
tuning not taken): plays normally, visible only in `CSPL_STATE`,
`CSPL_ERRORNO`, `CAL_R_SELECTED` during a stream. (b) is what the phone test
checks; a HAL-side check stays a possible follow-up. New state `stale`: a
newer setup started during `apply`; the old run leaves the amps to the newer
one (its final state carries its own, old generation, which the gate
ignores).

**Kernel change: none needed.** The ASoC driver already does DSP mode this
way for the Steam Deck. The DSP clock is on at reset (`DSP_CLK_CTRL` 0x3 in
the downstream reg defaults, `cs35l41-tables.c:36`); the RX5..RX8 monitor
sources are set at probe (`cs35l41_dsp_init`); the FS errata is written at
probe. No draft patch.

**Caveats.**
- Pop or click: the source switch happens with no stream open (route off).
  At stream edges the firmware gets PAUSE/RESUME; stock adds a 15 ms PCM soft
  ramp only for `voice-speaker`. Listen for a click at the start and end of
  the tone.
- Latency: the DSP adds its block processing to the speaker path (not
  measured; a few ms is assumed). Irrelevant for media, fine for calls.
- Pilot tone: the tuning project name "SophiaPlus ... PilotTone2400"
  suggests the firmware adds a pilot tone (for resistance or temperature
  tracking); frequency and level unknown. Listen for a faint tone or hiss
  while a stream is open.
- Loudness: the tuning may carry its own gain (the HDA driver reads a tuning
  gain); compare ASP and DSP at the same volume step by ear. The cap
  controls stay.
- System suspend: if the amp lost power in suspend its firmware would be
  gone; a Steam Deck S4 thread shows that case
  ([LKML 2026-06](https://lkml.iu.edu/2606.1/15061.html); the reply
  [2026-07](https://lkml.iu.edu/2607.2/16431.html) confirms the Deck runs the
  DSP firmware). On doha the amp supplies are assumed to stay on in suspend;
  the test below plays once after a screen-off suspend.
- Hibernate (step 6) is a new path on this phone; errors would show as
  `Failed to restore register cache` or a failed mailbox command in dmesg.

**spkprot-play-check.sh follow-up (needed before the tone test).** Its live
preflight wants `PCM Source = ASP` on both amps and refuses `go` otherwise,
so with this change it refuses. It must want `DSP` for SPK and `ASP` for RCV.
Not changed here because PR 900 rewrites the same script (it would conflict);
the change (one check plus four selftest cases, 84/84 on PR 900's branch
in a scratch copy) is in the #366 comment for backlog 1036, to apply once
PR 900 has merged.

**Phone test plan (next image; owner present, test unit `<test-unit>` only,
music volume step 1, one 1 s -40 dBFS tone per run, no loud sound).** Needs
an image with this branch and kernel p1230k (0250), and the play-check
follow-up above.
1. Silent, after boot: `getprop vendor.doha.audio.spkprot` = `ready`,
   `spkprot_final` = `<gen>:ready`; `dmesg | grep doha-spk-prot` shows
   `calibration written and verified for both amps; SPK PCM Source DSP`;
   `tinymix -D 0 -v` reads `SPK PCM Source` DSP, `SPK DSP RX1 Source` and
   `SPK DSP RX2 Source` ASPRX1, `RCV PCM Source` ASP, `SPK Analog PCM Volume`
   10, `SPK Digital PCM Volume` 769, `PRI_MI2S_RX Audio Mixer MultiMedia2`
   On. debugfs (`mount -t debugfs debugfs /sys/kernel/debug` if needed):
   `find /sys/kernel/debug -path '*cs35l41*/DSP1/*' -name booted -o -path '*cs35l41*/DSP1/*' -name running | xargs grep .`
   shows booted Y, running N for both amps (nothing played yet).
2. Tone: `spkprot-play-check.sh go` (owner writes the token). Expected:
   SPK `DSP1/running` = Y during the tone, `CSPL_ERRORNO` readable and 0,
   `CSPL_STATE` and `CSPL_TEMPERATURE` readable (record the raw bytes); RCV
   stays N (not in the path); dmesg after the tone has no `Firmware status is
   invalid`, no DSP1 event error, no `CSPL`/mailbox error. The owner hears the
   beep: `DSP` does not silence the speaker. A silent beep with running N
   is failure (a): note dmesg, then
   `tinymix -D 0 'SPK PCM Source' ASP` and stop.
3. Right after the tone, read `SPK DSP1 Protection cd CAL_R_SELECTED`,
   `CAL_SET_STATUS` and `CAL_STATUS` (`tinymix -D 0 -v`, within 3 s, before
   the amp hibernates, or during a second tone): `CAL_R_SELECTED` = the
   persist `spk_cal_r` (the unit's own value) would show the DSP took the
   calibration.
4. Wait 10 s (hibernate), play the same tone again: plays, `running` Y, no
   `Failed to restore register cache`.
5. Screen off for 2 minutes (system suspend), screen on, same tone: plays,
   no error in dmesg.
6. Loudness by ear: owner compares the step 2 beep with one played after
   `tinymix -D 0 'SPK PCM Source' ASP` (same volume step), then sets
   `DSP` again and checks it reads back. Any audible click at start/end or a
   constant faint tone while a stream is open: report.
7. ADSP restart (`test-boot.sh audioinit`, silent): ends with `spkprot`
   `ready`, `SPK PCM Source` DSP again; `audio-init-check.sh` now expects
   DSP with the route on.
Stop at the first surprise (rattle, distortion, heat, a non-zero
`CSPL_ERRORNO`).


`setenum`'s read-back format (PR 960 review): `tinymix -v` prints the plain
enum string, nothing else. Evidence: on image p1230 PR 900's run read the
control through `tinymix -v` and got plain `ASP`
(`~/doha/mainline/logs/p1230-1/spkprot-go.txt`: `PASS  live: SPK PCM Source
= ASP`, where `spkprot-play-check.sh` compares the `-v` output to `ASP`
exactly; #254 comment 20796, backlog 1001 PASS; `pcm-source.txt` lists the
control as `ENUM 1 SPK PCM Source ... ASP`). So `setenum` comparing the
first `-v` line (blanks stripped) to the written name is right.

`dsp_route` is not atomic (up to three tinymix calls of 3 s each), so it
re-reads the generation after the `DSP` write; if a newer setup bumped it
meanwhile, the apply writes `ASP` back and ends `stale` (no `ready`).

### Silent after the first sound: rev B0 can't hibernate (#366, patch 0265, 2026-12-26)

With `SPK PCM Source` = `DSP` the speaker plays once after boot and is then
silent until a reboot. dmesg has `Wake failed, re-enter hibernate: -42` five
times, `Timed out waking device` and `Enable(1) failed: -110` for 1-0041.
Mainline's runtime suspend puts an amp into hibernation 3 s after a stream,
but only if its DSP runs. So the earpiece amp (ASP) never gets there.

Seen in the logs:
- Hibernation alone is enough, no suspend is needed. In
  `~/doha/mainline/logs/p1232-drain-sleep2/sleep256/dmesg.txt` the first
  stream starts at 1021.4 s, the wake fails at 1040.3 s, and the first
  suspend of that boot is at 1095.3 s. `nosound-1226/` had a suspend in
  between, which misled us at first.
- Both amps are revision B0 in every doha log we have.

From the sources:
- Cirrus's own out-of-tree driver (Google's copy, link below) sets
  `CS35L41_HIBERNATE_INCOMPATIBLE` for A0 and B0. Only B2 may hibernate, and
  only with `cirrus,hibernate-enable` in the DT. Mainline has no such check.
- Motorola's driver (`sound/soc/codecs/cs35l41.c` in our 4.14 kernel) knows
  only A0 and B0. It has no hibernate commands (5 and 6) and no runtime PM:
  between streams it pauses the firmware and clears `GLOBAL_EN`.
- The firmware files in linux-firmware that laptops hibernate with are named
  `halo_cspl_RAM_revB2_29.*`. Ours is v0.3.0 from July 2019.
- `WAKESRC_CTL` (0x0088, then 0x0188) has no public description. By analogy
  with the CS35L45 it holds the wake source, its polarity and an update bit.
  Laptops use the same values for amps at 0x40 and 0x41, so the I2C address
  is not the problem. The DT is fine too: with the internal boost
  `cs35l41_safe_reset()` always allows hibernation.

Not known: whether the chip or the old firmware is what fails. Both point to
the same fix.

Patch 0265 hibernates only revision B2. On doha the amp then idles as under
the stock kernel: output stage and boost off, firmware paused. The extra idle
current compared to hibernation is not measured.

Not covered by 0265:
- A failed wake on a B2 part still needs a reboot. A recovery would have to
  reset the chip and load the firmware again. Stock's DT comment says that the
  two amps' reset lines are shorted on the board and that GPIO 119 is unused,
  so a hardware reset of one amp would also reset the other.
- That the amps keep their registers during s2idle is only inferred: both
  supplies are L9A, which the driver never switches off, and the reset GPIO is
  not touched. The phone test below checks it.

Workaround without 0265, as root after boot and before the first sound:
`echo on > /sys/bus/i2c/devices/1-0041/power/control`. This blocks runtime
suspend until the next reboot, also across a system suspend (the driver's
system sleep callbacks only touch the IRQ). It doesn't revive an amp that is
already silent. The idle state is the same as with 0265.

Phone test, at a low volume: play a sound, wait 10 s, play again, screen off
for 2 minutes with a suspend in dmesg, play again. All three must be heard,
and dmesg must have no `Wake failed` and no `Enable(1) failed`.

Sources: [Cirrus's driver in Google's tree](https://android.googlesource.com/kernel/google-modules/amplifiers/+/refs/heads/android-gs-shusky-udc-d1/cs35l41/cs35l41.c),
[mainline's hibernate on runtime suspend](https://lkml.iu.edu/2602.3/01204.html),
[Cirrus on what hibernation loses](https://lkml.iu.edu/2606.2/03599.html).

## Headphone jack and headset microphone (#224)

State 2026-12-26: p1243 has it and passes `jack-check.sh status` but for the
bus that never slept (0277, below). **No plug has been tested in the jack
yet.** Kernel patches 0266-0274 and 0277, audio HAL patch 0011,
`doha-audio-init.sh`, the audio policy, one overlay value. The test is
`mainline/android/jack-check.sh` plus a headset, below.

### What was there and what was missing

Already there since the built-in microphones (0122 and before): the WCD9370
with its supplies, reset and MBHC thresholds in the device tree, both
SoundWire buses, the RX, TX and VA macros, and the capture link that all WCD
microphones share. Missing:

| Part | What was missing | Now |
|---|---|---|
| Playback link | no `RX_CODEC_DMA_RX_0` link in the card | 0270, 0271; PCM **device 4** (MultiMedia4) |
| Jack detection | nothing called the codec's `set_jack` | 0270, `qcom_snd_wcd_jack_setup` |
| Jack detection on an idle phone | the TX bus stops its clock 3 s after the last use and the MBHC interrupt can't reach the CPU then | 0268, 0269: the codec pulls the data line, TLMM GPIO 107 as wake interrupt |
| Call on headphones | the voice front end could only play on `PRI_MI2S_RX` | 0266 |
| Framework | listened to the old `h2w` switch | `config_useDevInputEventForAudioJack=true`, as the regular build |
| Audio policy and HAL | no wired devices | headset, headphones, line out, headset microphone; HAL 0011 |

0267 fixes a wake interrupt that stays on if a resume fails, found while
reading the same code. 0272-0274 fix faults in the upstream jack detection,
found in the review of PR #1008 by reading, not seen on hardware:

- 0272: plugging in or pulling plain headphones could switch off the clock of
  a running built-in microphone (micbias off counted without an on).
- 0273: after an ADSP restart with a plug in, neither the plug nor its removal
  was reported.
- 0274: removing the card while a plug was handled could deadlock, and a
  button press just before it could run on freed memory. Upstream has the
  button half as 5f702565496d ("cancel button long-press work on deinit",
  November 2026); no fix for the rest was found in Linus's tree, ASoC
  for-next or linux-next on 2026-12-26 (lore's search blocks scripts).

### How it works

- Detection: the codec's MBHC measures the plug with MIC BIAS2. Thresholds
  are stock's (`~/android/doha-kernel`, facts from the device tree): buttons
  88, 138, 237 and 500 mV, headset microphone 2.7 V, headphones 116 mV. The
  kernel reports `SW_HEADPHONE_INSERT` and `SW_MICROPHONE_INSERT` on input
  device "Motorola-doha Headset Jack", and the keys `KEY_MEDIA` (answer,
  play), `KEY_VOICECOMMAND`, `KEY_VOLUMEUP`, `KEY_VOLUMEDOWN`.
- Playback: MultiMedia4, RX macro RX0 (left) and RX1 (right), SoundWire,
  HPHL and HPHR. `doha-audio-init.sh` sets the path once per card and reports
  in `vendor.doha.audio.hph`: `ok`, `off` (a gain wasn't confirmed),
  `error` (a path control failed) or `none` (kernel without the jack). In all
  but `ok` the headphones have no route; the speaker doesn't depend on it.
  It is `busy` during the setup, and `vendor.doha.audio.hph_card` says for
  which sound card it is.
- The HAL plays wired devices on device 4 and moves a running stream there
  and back. Speaker and headphones can play together: Android does that for
  a ringtone or an alarm.
- The headset microphone is AMIC2 on ADC2, the same PCM device 0 as the
  built-in one. The HAL switches the mixer before a capture opens.
- A cellular call takes its port when it starts, so a plug, an unplug or the
  speaker button during a call restarts the voice session: a short gap.
  Headphones without a microphone keep the built-in one.
- A call on headphones waits until their path is `ok` for the present card, up
  to 10 s. If it isn't then, or the setup failed, the call goes to the
  earpiece with the built-in microphone, and to the headphones once they work.

### Why the SoundWire buses never slept (0277, 2026-12-26)

First run on the phone (p1243): `jack-check.sh status` passed except for
`TX SoundWire bus is 'active' when idle`. Both buses, both codec devices and
the RX, TX and VA macros had been on since boot, with no PCM open.

- **Cause**: `ADC1` was on. With nothing recording, `asoc/Motorola-doha` in
  debugfs showed `audio-codec` at bias `On` with `AMIC1`, `ADC1`, `ADC1 REQ`,
  `ADC1_MIXER` and `ADC1_OUTPUT` on, and the CS48L32's `MICBIAS1` and
  `MICBIAS1A` with them; every other context was `Off`, or `Standby` for the
  CS48L32. `doha-audio-init.sh` sets `ADC1_MIXER Switch` once at boot, and
  `ADC1_OUTPUT` had no route in the device tree. DAPM takes such an output for
  the end of a path, so the path counted as in use. DAPM holds a runtime PM
  reference on the codec while its bias is on, and the codec's device links
  hold both buses and the macros.
- **Not from the jack patches**: p1221l lists the same five widgets while only
  the speaker played (`07-audio.txt`), and p1221c had both buses active before
  a speaker tone (`exp2-tone.txt`). It dates from the mixer setup of
  2026-12-16 (049ea958). No older log was found with
  the bus state on a phone that had been idle for a while.
- **Suspend works with it**: p1232-drain-sleep2 counted 29 suspends and no
  failure with the same mixer setup. It is not checked on p1243.
- **Battery**: it costs power awake and asleep. Nothing in the chain has system
  sleep callbacks, and the card has no `snd_soc_pm_ops`, so the ADC, its bias
  and the clocks stay on in s2idle. That follows from the code; how much it
  draws is **not measured**.
- **Fix**: 0277 routes `ADC1_OUTPUT` to `TX SWR_INPUT0` and `ADC2_OUTPUT` to
  `TX SWR_INPUT2`, as other boards do. The ADC is then on during a capture only.

**0277 works** (p1244): both buses are suspended when idle and again after each
recording. On p1243, `ADC1_MIXER Switch` 0 had put them to sleep and 1 woke
them, which proved the cause. It had two side effects, below. And a plug is now
seen only through the wake interrupt (0268, 0269), which has not been tested.

### The thump at the start of a recording (0279, 2026-12-26)

Since 0277 the microphone starts with the recording. All five recordings on
p1244 had noise in the first 0.02 to 0.1 s and, 0.3 s in, a step to about -2000
of 32768 that took a second to fade. Both causes are in `lpass-tx-macro.c`:

- **Step**: bias and coupling capacitor settle with a time constant of about
  0.3 s, over more than the ADC's full scale. The TX macro hides that with its
  high-pass at 150 Hz, and goes to 4 Hz after 300 ms, too early. Checked with
  numbers: the slope just before the change, put through a 4 Hz first-order
  high-pass, gives the measured peak in all five.

  | Recording | Predicted | Measured |
  |---|---|---|
  | first | -1902 at +92 ms | -1904 at +90 ms |
  | second | -1701 at +92 ms | -1694 at +90 ms |
  | r3 | -2158 at +92 ms | -2115 at +90 ms |
  | r4 | -1520 at +96 ms | -1501 at +90 ms |
  | r5 | -2074 at +90 ms | -2069 at +90 ms |

  Applied to the same recordings, a change at 1 s leaves 70 to 120, at 1.5 s
  up to 19, at 2 s 10 or less (the noise). 0279 waits 2 s. Until then sound
  below 150 Hz is weaker, no words are lost.
- **Noise**: the driver mutes the first 100 ms, but ASoC's `mute_stream` ends
  that mute at once. None of the recordings has a silent start, so it never
  worked. 0279 leaves the unmute to the delayed work. The start of a recording is
  silent for about 0.1 s now; the ADC is overloaded for most of that time.

4.14 has neither fault: no `mute_stream`, and it gives its 300 ms to the
workqueue as jiffies, which is 1 s with our config (HZ=300) and 3 s with
`trinket-perf_defconfig` (HZ=100). Upstream has both (master, 2026-12-26);
`lpass-va-macro.c` has the same `mute_stream`, not used here.

Calls go through the same path, so they have the same step. It should be less
audible there, because speech codecs filter out the lowest frequencies; not
measured.

**0279 has not run on a phone.** Test: a recording of 4 s in a quiet room. The
first 0.08 to 0.1 s is silent, then an offset of at most about 150 that fades, and
no step at 0.3 s or at 2 s. Then a call: is the first word complete.

### "link failed to connect" (0280, 2026-12-26)

On p1244 the TX bus sometimes didn't start: `link status not disconnected` (wrong
text, it means "not connected"), `link failed to connect`. It came back often:
once a 1 s recording was all zeros and the next openings failed with -61, until
the bus had rested for a minute.

**Cause: our own patches 0268 and 0269.** They gave the bus a `default` and a
`sleep` pin state, `sleep` handing its data pin (GPIO 107) to the wake interrupt.
But ASoC selects states with those names for every component: `soc_pcm_clean()` in
`soc-pcm.c` selects `sleep` when the last stream closes. The bus runs on for
3 s after that, without its data line:

- the codec doesn't hear that the clock is going to stop, so it is out of step
  at the next start;
- the wake interrupt is on while the bus runs, because its disable depth goes
  wrong too, and it can wake the bus 0.2 ms after the stop. That explains "3 to 4 s
  after a recording".

Seen in a trace of runtime PM and the interrupts, and in `/sys/kernel/debug/gpio`:
the pin goes to `func0` at the end of the recording, with the bus still `active`.

Runs of 50 s on p1244, autosuspend 100 ms instead of 3 s, with gaps of 0 to 0.6 s
after the bus was suspended and some without waiting for that:

| Test | Rounds | Failed starts |
|---|---|---|
| wake-ups, no stream | 144 | 0 |
| the same, pin set to GPIO just before the stop | 102 | 64 |
| recordings of 1 s | 91 | 112 (more than one a round) |
| recordings, pin set back at once at the end of each | 139 | 0 |
| recordings, 3 s autosuspend as usual | 10 | 5, and **5 recordings all zeros** |
| the same, pin set back at once | 16 | 0 |

"At once" is a loop that writes the pin all the time. Set back once, some tens of
ms after the end, it still failed in 1 of 41 recordings (2 failed starts). Logs:
`~/doha/mainline/logs/swr224-1226/`.

The pin was set through `pinmux-select` in debugfs. So wake-ups alone, the old
`bus` test, could never show it.

**Fix (0280)**: the states are called `bus-active` and `clock-stop`, which only the
driver selects. In case the link still doesn't start, for any reason:

- the driver resets the controller, up to three times, and sets up the devices
  again, as after a DSP restart (`link did not start, resetting the controller`).
  Only if that fails does it say `link failed to connect`; the resume fails then
  and the next one starts with a reset;
- a clock stop that fails no longer fails the suspend. Runtime PM keeps an error
  from a suspend and refuses all later resumes; one from a resume it doesn't
  keep in 7.4, unlike what was written here before;
- the suspend doesn't wait for the interrupt thread any more, which could be
  waiting for that suspend, and a resume that resets the controller leaves
  alerts to that thread (both found by reading, not seen);
- after a start that went wrong the wake interrupt stays off, because it could
  wake the bus over and over. The driver starts the bus again after 5 s, then with
  growing gaps up to a minute, until a start needs no reset. Until then a plug is
  noticed late, but not lost. While the bus stays bad that costs power: about 60
  starts an hour, each up to 3 s awake. The retries stop during suspend.

**0280 on the phone (p1245, 2026-12-27, after a night of 126 suspends):** `jack-check.sh bus`
PASS, 38 wake-ups and 11 recordings, 0 errors, 0 empty. The reset path (a bus that stays
bad) has not been seen on a phone. `mainline/tests/swr-link-test.sh` runs the driver's
functions, before and after the patch, on a model with injected faults. Whether
a controller reset brings a real bus back is not proven. Test, nothing plugged in,
no sound, 40 s:

    adb push mainline/android/jack-check.sh /data/local/tmp/
    adb shell sh /data/local/tmp/jack-check.sh bus

It must PASS with 0 errors at the recordings. On p1244 it fails: 0 errors in 38
wake-ups, 3 in 9 recordings. Then a
plug after 10 s idle: the wake interrupt still has to work.

`SWR bus clsh detected` comes at each start of the TX bus, also before 0277.
4.14 logs the same condition. The driver then masks that interrupt until the next
start; no effect on a recording was seen. `SWR read enable valid mismatch` was
seen once (64.3 s) and is not explained.

Sources: [lpass-tx-macro.c](https://raw.githubusercontent.com/torvalds/linux/master/sound/soc/codecs/lpass-tx-macro.c)
and [qcom.c](https://raw.githubusercontent.com/torvalds/linux/master/drivers/soundwire/qcom.c)
in Linus's tree; [runtime PM of the bus](https://lkml.iu.edu/2202.3/04746.html);
[bus clash workaround](https://lkml.iu.edu/hypermail/linux/kernel/2305.3/02087.html);
[clock stop on 1.3.0](https://lkml.iu.edu/hypermail/linux/kernel/2404.1/08833.html);
[ASoC's pin states per component](https://lore.kernel.org/r/87mubqjqr9.wl-kuninori.morimoto.gx@renesas.com).
Upstream's driver has no pin states, so it doesn't have this fault, but it doesn't
recover from a failed start either. No report of this link error with a WCD937x
was found.

### "unbalanced disables for codec_1p2" at each wake (0281, 2026-12-27)

At each wake from system sleep the kernel warned about `cs48l32_runtime_suspend`
(84 times in 83 suspends in the part of the night log of 2026-12-26 that was left).
It is old: `u195f-run2` has it too.

**Cause.** cs48l32 has runtime PM callbacks but none for system sleep. The PM core
turns "smart suspend" on for such a device (`power.no_pm_callbacks`), and
`device_resume_noirq()` then marks it active without calling `runtime_resume()`.
The codec was off, with its registers cache-only. After 100 ms the autosuspend turned
VDD_D off a second time. A sound that starts within those 100 ms would find the codec
off; that follows from the code, it was not heard or measured.

**Fix (0281)**: an empty `prepare()`, so the PM core leaves the runtime status alone.
Upstream has no fix for cs48l32 as far as a search on 2026-12-27 showed; cs42xx8 forces a runtime
suspend at system sleep, which would also cut off a codec that is in use.

**0281 passed on p1246-install** (2026-12-27: 4 suspends, no warning, #232). Test: a few suspends, then `dmesg | grep unbalanced`
must be empty and a sound must still play.

Sources: [the PM core commit](https://github.com/ctrliq/kernel-src-tree/commit/bca84a7b93fdc744d79d94423c2cb905b1832310),
[cs42xx8](https://lore.kernel.org/r/1566944026-18113-1-git-send-email-shengjiu.wang@nxp.com)

### The safe level

The amplifier can do far more than an ear wants, so the level is capped in
three places:

1. **Kernel limit**: digital gain at most 84 (0 dB) and amplifier at most 20
   (0 dB), which is what stock uses. Nothing in userspace can go above it.
   At boot the kernel starts at 44 (-40 dB) and 0 (-30 dB).
2. **`doha-audio-init`: digital gain 64, -20 dB.** This is the level that
   the test starts with. `setprop vendor.doha.audio.hph_volume N` (0-84) and a
   restart of the service change it. It is read back before the route opens.
3. Android's own music volume on top.

Derivation of 64. A WCD937x-class headphone output gives about 1 V rms for a
full-scale sine at 0 dB (**a guess** from its class, not measured here and
not from a data sheet): 31 mW into 32 ohm. A sensitive in-ear makes about
110 dB SPL from 1 mW, so that would be 125 dB: painful. 20 dB less is
0.1 V, 0.31 mW and **about 105 dB SPL for a full-scale sine at the top volume
step**. Music has its average 10 to 14 dB below full scale, so about
91-95 dB at the very top, and 14 dB less at step 10 of 15. EN 50332's
limit for a phone with its own headset is 150 mV with programme noise;
this cap stays under it. If the guess is 6 dB too low, all of these
rise by 6 dB, which is still no danger for a short test.

The test's beeps are at -40 dBFS and step 10: about 50 dB SPL, quiet speech.
Even so: **headset off the ears for the first beep.** Whether to go to stock's
level later is the owner's decision, after it is measured or compared with
the regular build.

### Test

Needs an image with kernel 0266-0274, 0277 and 0279 and the Android part, a headset with a
microphone and button (CTIA, the usual kind) and, if there is one, plain
headphones. `jack-check.sh` runs on the phone as root; each step ends in
`VERDICT: PASS` or `FAIL`.

    adb root; adb push mainline/android/jack-check.sh /data/local/tmp/
    adb shell sh /data/local/tmp/jack-check.sh status

| # | Owner does | Command (`sh /data/local/tmp/jack-check.sh ...`) | PASS |
|---|---|---|---|
| 1 | nothing, jack empty | `status` | controls, gain 64/64 and 20/20, 85 refused, framework, policy, wake interrupt quiet, bus asleep |
| 2 | plugs in when asked | `plug` | "headset" and both devices in the framework |
| 3 | headset beside the head; then on, and again | `tone` | script PASS, **and** the owner heard left, right, both |
| 4 | talks | `mic` | peak 512 or more, headset microphone selected |
| 5 | presses the button (and volume keys, if any) | `buttons` | `KEY_MEDIA` |
| 6 | music in an app from volume step 1 up | none | comes from the headset only, volume keys work |
| 7 | makes a call with the headset, then unplugs and plugs in during it | `call` while on the headset | both sides hear each other; the call goes on on the earpiece and back |
| 8 | pulls the plug when asked | `unplug` | the beeps go on on the speaker |
| 9 | unplugs while a music app plays | none | the app pauses (normal Android), then plays on the speaker |
| 10 | plain headphones, if any | `plug` | "headphones", no headset microphone |

Stop at a FAIL in step 1: the later ones make no sense then. After step 2
pull and plug again with the screen off for a minute: it must be seen
again (the wake interrupt). Also repeat the built-in microphone
(record something with nothing plugged in) and a call on the
earpiece: both go through changed code. During a recording with the built-in
microphone, plug plain headphones in and out: the recording must go on (0272).

### Known limits

- A plug or a headset button **doesn't wake a suspended phone**; it is seen
  when the phone wakes for another reason. Stock does wake. Left out until
  the wake interrupt has proved to be quiet.
- A recording and a call that want different microphones share one capture
  port: the later one gets silence.
- After an ADSP restart during a recording on the headset, that recording may
  go on with the built-in microphone.
- A plug that is pulled in the seconds in which the ADSP restarts isn't
  reported: the new input device starts without a plug and Android only looks
  at changes. Plug in and out once.
- Android plays a ringtone on the speaker and in the headset together.
- Only CTIA headsets have a microphone: the board has no ground/mic swap
  switch in stock's device tree. An OMTP one probably plays as headphones.
- **Other variants**: the values come from the 4.14 device tree, nothing in them
  was fitted to the test unit, but no unit of any variant has run this yet.
- No other SM6115, SM6125 or QCM2290 phone with a working WCD937x jack on
  mainline was found, and nobody who wakes the bus through TLMM.

### Sources

- RB2 (QRB4210, WCD937x) series, thresholds and links:
  [v3](https://patchew.org/linux/20250522-rb2._5Faudio._5Fv3-v3-0-9eeb08cab9dc@linaro.org/),
  [v2 cover](https://lkml.iu.edu/hypermail/linux/kernel/2412.1/06165.html)
- QCM6490 IDP, WCD937x with a jack:
  [device tree](https://raw.githubusercontent.com/torvalds/linux/master/arch/arm64/boot/dts/qcom/qcm6490-idp.dts)
- Mixer sequences for WCD937x and the RX macro:
  [alsa-ucm-conf](https://github.com/alsa-project/alsa-ucm-conf),
  `ucm2/codecs/wcd937x`, `ucm2/codecs/qcom-lpass/rx-macro`
- WCD937x driver [review](https://lkml.iu.edu/2406.2/00220.html) and
  [AUX amplifier fix](https://lkml.iu.edu/2604.2/05965.html)
- TLMM wake interrupts:
  [discussion](https://lore.kernel.org/all/20180910162822.GA5636@bogus/T/)

## voice-route-check.sh (usage)

`mainline/android/voice-route-check.sh` (#268): checks the voice-call route
while a call is up (call state, audio mode IN_CALL, communication device,
voice front-end mixers, earpiece/speaker switch matching the device), with
a PASS/FAIL/SKIP per item and a VERDICT line. Start the call by hand first.
It is read-only on the phone: it only runs `dumpsys audio`, `dumpsys
telecom` and `tinymix -D <card> contents`; it places no call and sets
nothing. Raw dumps go to the log dir. Header says it was written at the desk
and its dumpsys parsing was not yet verified against a real call dump.
Command: `voice-route-check.sh run <runname>` (logs in
`~/doha/mainline/logs/<runname>/`; env `DOHA_CARD`, default 0).
Selftest (fake adb, no phone): `voice-route-check.sh selftest`

### Speaker-protection playback check (#366, desk-written, not yet run on the phone)

`mainline/android/spkprot-play-check.sh` (modes `check`, `go`, `selftest`)
is the first DSP playback test with speaker protection active. The owner
rule (2026-12-15) is no loud sounds, speaker tests only at a few % volume,
short; the script enforces that itself and does not need the owner present.
The owner does not write in the mainline tickets, so the `go` decision is
the orchestrator's (skill "Stop and ask the owner"). `go` refuses unless a
one-shot token exists: after writing the reason, the protection state and
the build under test in a #366 comment, the orchestrator runs
`date +%F > ~/doha/mainline/spkprot-go-token`. `go` deletes it once the
preflight has passed, so each tone needs a fresh decision.

- `check`: read-only preflight. Serial must be the test unit
  `<test-unit>` (`<himax-unit>`, the borrowed phone, is refused), adb root,
  `vendor.doha.audio.spkprot=ready`, dmesg shows the calibration verified
  with `CAL_STATUS 1` and `CAL_CHECKSUM = CAL_R + 1` for SPK and RCV (as in
  #366 comment 14591), music stream volume readable, `doha_audiotest` present.
- `go`: preflight, then sets the music stream to 1 (the minimum non-zero
  step) and plays ONE `doha_audiotest play -n 1 -t 1000 -a -40` beep (1 kHz,
  1 s, -40 dBFS; the tool's default is -20 and it has no lower limit; the
  script refuses anything louder than -30). No loop. A trap on
  EXIT/INT/TERM puts the previous volume back. Then it reads dmesg and
  logcat since the start for `doha-spk-prot` / q6 / cs35l41 errors and new
  avc denials (PASS/FAIL each) and prints the raw `CSPL_TEMPERATURE` control of
  both amps (see "Is the amp temperature readable?" below).
  Review c18805 gaps closed: live control reads (preflight and again before
  the tone), HUP trap, second signal ignored during the restore, `timeout -k 2`
  on every adb call, no env override of token or serial, `mktemp -d`, and
  (this change) calibration lines older than the last `adsp is now up`
  refuse as stale.
  **Microphone verdict** (a frequency test, not a loudness test; an rms
  bump from a touch, a route click or electrical pickup is not the tone, the
  trap that misled #268 before kernel patch 0122): two `doha_audiotest record
  4` captures start 1.2 s before their play command. First a **route-off
  control**: the same record and play commands with the music volume at 0
  (same stream and route, silent, so it is no second tone); then the real one
  at volume 1. Both WAVs are pulled and analysed on the host: per 100 ms
  window (DC bias of patch 0122 removed) Goertzel at 1000 Hz and at 800/1200 Hz.
  A window passes when the 1 kHz bin is at least 2 counts, 10 dB over the
  median of the pre-tone floor (windows 0-4) and 10 dB over the larger of the
  800/1200 Hz bins. **PASS** needs at least 5 passing windows within windows
  10-30 (1.0-3.1 s), the loudest 1 kHz window of the capture inside that range,
  and the control showing no tone (fewer than 2 passing windows, and the real
  tone median 10 dB above the control's maximum bin). Why 10 dB and 5 windows:
  one noise-only bin reading is Rayleigh-spread, so the single loudest window can
  beat its neighbours by 10 dB or more by chance (a synthetic broadband bump
  did), but 5 windows doing it is not chance; a bump lifts the neighbours as
  much as the tone bin; a real tone is 20 dB or more. **INCONCLUSIVE**
  (exit 4; the mic bin test never gives a FAIL): not heard (p1230: the -40 dBFS
  beep at music volume 1 gave a 1 kHz bin of 0.2 counts, about -104 dBFS, under
  the test's 2 count floor and under the silent control's own noise bin 0.5;
  the louder tones of section 11 read -34 dBFS, so the quiet beep is expected to
  be below the mic's noise, and there is no known-good acoustic reference at
  this level, the #268 rule), the tone bin also present with the route off
  (pickup, not the speaker), a 1 kHz peak outside windows 10-30 (misaligned
  capture), a WAV that is not 16 bit with 1-2 channels, a too short capture.
  A real verdict on the mic path needs a louder reference, which the no-loud-sound
  rule forbids, or longer integration; the dmesg/logcat/avc checks stay separate.
  **CSPL_ERRORNO / CSPL_TEMPERATURE during the tone** (p1230, #366): both are
  volatile firmware controls, so `cs_dsp_coeff_read_ctrl` returns -EPERM unless
  `dsp->running` (`cs_dsp.c:927`). `running` is set by `cs_dsp_run`, which
  cs35l41.c calls from the `DSP1` widget (`cs35l41_dsp_audio_ev`, POST_PMU).
  That widget is powered only when it has an active sink: `PCM Source` = `DSP`
  or an `ASP TXn Source` on `DSPTXn` (cs35l41.c, routes of `DSP1`). The
  `DSP1 Preload Switch` only loads the firmware (`booted` = Y, as in the ADSP
  restart test), it does not run it. So with `PCM Source` = `ASP` the protection
  firmware is loaded but **does not run during playback**, the read is not on
  the wrong card, and the step-3 premise of the plan above ("firmware monitors V
  and I even when it is not in the path") is wrong for this driver. The script
  now reads debugfs `cs35l41*/DSP1/running` and reports INCONCLUSIVE with that
  reason (FAIL if `running` is Y yet the read fails). Protection can only be
  proven with `PCM Source` = `DSP`, the step the plan guards. The volume is restored right after the tone command
  ends, before the record wait and the pulls, and the token is deleted only
  after the preflight passed (a refused preflight plays nothing and keeps it).
- `selftest`: fake adb with a dmesg excerpt of run p1223d-1, no phone, no
  sound (83 cases).

#### nocal / badcal policy (#366 c19112, decided 2026-12-24)

Question: a speaker without valid calibration (`nocal`, `badcal`, also
`nofw`, `nomount`, `nocap`, `calfail`) plays without DSP protection, held
only by doha-audio-init's gain cap. Cap alone, or route off like `dspon`?
Decision (engineering, orchestrator): **keep the route open, but only under
the verified cap**, because (1) a gain-cap mechanism exists and is checked:
doha-audio-init writes `SPK Digital PCM Volume` <= 769 (-6 dB; 8 steps per
dB, 817 = 0 dB) and `SPK Analog PCM Volume` 10, reads both back and leaves
the route off if either write fails (`capfail`, #194); (2) that cap is the
path every image since #194 was tested on (music at volume 8 of 15 heard fine, "Music at a moderate volume" above; heat was not measured), whereas the DSP
is the untested part; (3) a closed route would also silence ringtone,
alarm and the earpiece, which share MultiMedia2 and is the wrong failure
for a calibration file that is missing on one hardware variant; (4) no
better fallback exists: the DSP cannot be used without a valid calibration
(a bin-less load is the one failure the driver doesn't report, see "Safe
option" above), so the cap is the only protection available.
`dspon` (Source ASP refused) stays route-off. The selftest now pins that
nocal/badcal write neither the route nor any volume control. Backlog (not
done, needs a loudness measurement first): a lower cap for unprotected
states only (e.g. 673 = -18 dB, the earpiece cap), written by
`doha_spk_prot.sh` before the route opens; it needs the route gate (PR
896) to see the state first, and the HAL's own volume writes must be shown
not to raise it.
