# dt-schema check of the doha DTB (#232, #237)

Run 2026-12-22 on the host, dtschema 2026.12 and yamllint in a venv outside
any repo, kernel 7.4-rc5 base, `ARCH=arm64 LLVM=1`, arm64 `defconfig`,
clang-r596125 from `~/android/doha-24.0`.

- `make dt_binding_check DT_SCHEMA_FILES=a.yaml:b.yaml` (colon-separated,
  substring match on the file name) on every binding our branches touch:
  videocc, i2c-cci, aw8695, qcom,mpm, s5k2x5, s5kgm1, sc7180-venus, camss,
  ipa, cs48l32, pmic-typec, qcom-wdt, pm8916-wdt, spmi-flash-led.
  **No warnings** on `deepsleep-232` (f8ce338c8) or `himax-237` (7b3691f89).
- `make CHECK_DTBS=y qcom/sm6125-motorola-doha.dtb` on both branches.

## #232 (deepsleep-232): MPM, PMIC watchdog, cpuidle / power domains

| Warning | File:node | Ours / upstream | Suggested fix |
|---|---|---|---|
| `psci: power-domain-system: Unevaluated properties are not allowed ('qcom,suspend-only')` | sm6125.dtsi:493 `power-domain-system` | ours, **deliberate** out-of-tree property (test patch 0cdfeb60c "domains that only go off in suspend") | Keep for the test build. For upstream, drop it and gate the behaviour another way, or add it to `arm,psci.yaml` as a vendor property with its own review. Not a defect. |
| `domain-idle-states: 'system-sleep' does not match '^(cpu\|cluster\|domain)-'` | sm6125.dtsi:293 `system_sleep: system-sleep` | ours | **Fixed** in deepsleep-232 816d88c (node renamed to `domain-sleep`, CHECK_DTBS no longer warns). |
| none | sm6125.dtsi:514 `mpm: interrupt-controller` (`qcom,mpm`) | n/a | binding and node validate clean |
| none | pm6125.dtsi:78 `pm6125_wdt` (PON watchdog) and pon@800 | n/a | validate clean |
| none | sm6125.dtsi:3331 `apss_wdt` | n/a | validate clean |

## #237 (himax-237): HX83112A panel and touch

No warnings for the panel (`motorola,doha-ds-hx83112a` and the other doha
panel nodes) or for `touchscreen-hx83112a@0` (`himax,hx83112a-ts`). The
bindings `himax,hx83112a.yaml`, `himax,hx83112a-ts.yaml` and
`motorola,doha-panel.yaml` pass `dt_binding_check`.

## Other warnings in the same DTB (both branches unless noted)

Not part of #232 or #237, listed so the next pass doesn't re-triage them.
Re-run 2026-12-22 (#258, backlog 563) on `v7.4` with master's
`mainline/patches/` (minus 0129-0134) plus the patches of the then still open PRs
618 (0229), 621 (0230), 622 (0232, 0233) and 624 (0234, 0235): 217 commits.
`CHECK_DTBS=y qcom/sm6125-motorola-doha.dtb` prints **2 lines** (one warning
and its `from schema` line), down from 71. Log:
`~/doha/mainline/logs/dtbs-recheck/dtbs-check-20261222.log`. Struck rows are
fixed; PRs 618, 621, 622 and 624 are merged (2026-12-23), so on the v7.4 base the check prints only the dtbo-sink line.

| Warning | File:node | Ours / upstream | Suggested fix |
|---|---|---|---|
| ~~pmi632 charger: `compatible 'qcom,pmi632-charger'` not in `qcom,spmi-pmic.yaml`~~ (the `io-channels`, `interrupts`, `monitored-battery` and `qcom,fast-charge-safe-*` lines were only the other `charger@` schemas of the `oneOf` failing) | pmi632.dtsi `charger@1000` | ours (our own driver `qcom_pmi632_charger`) | **Fixed** in patch 0054 (#302): it now also references `qcom,pmi632-charger.yaml` from `qcom,spmi-pmic.yaml`. No property was added: the driver reads only `reg` and the five ADC channels, and the DT sets nothing else. |
| ~~`qcom,sm6115-lpass-rx-macro` / `-tx-macro` / `-va-macro`: clock-names `mclk, npl, fsgen` too short, clocks too short; va-macro compatible not allowed (10 lines)~~ | sm6125.dtsi `codec@a440000`, `codec@a460000`, `codec@a4a0000` | ours | **Fixed** by PR 624 (patches 0234 bindings, 0235 DTS compatibles). |
| ~~`codec@0,3: qcom,tx-port-mapping:3: 5 is not one of [1, 2, 3, 4]`~~ | sm6125-motorola-doha.dts, wcd937x-sdw | ours | **Fixed** by PR 618 (patch 0229: any host port allowed). |
| ~~`qcom,q6mvm`, `q6cvs`, `q6cvp`, `q6voice-dais` not in `qcom,apr-v2` service list~~ | sm6125.dtsi `apr/service@9`, `@a`, `@b` | ours (voice DSP patches) | **Fixed** by PR 622 (patches 0232 DAI binding, 0233 APR services). |
| ~~`sound: 'motorola,earpiece-dai' does not match '.*-dai-link$'`~~ | sm6125-motorola-doha.dts `sound` | ours | **Fixed** by PR 621 (patch 0230: property allowed in the sm8250 card binding). |
| `dtbo-sink: motorola,dtbo-stubs` is not of a valid type (1 warning + 1 `from schema` line, the only output left) | sm6125-motorola-doha-dtbo-sink.dtsi | ours, by design (Motorola dtbo stubs, phandle blob) | Ignore; keep out of any upstream submission. |

No finding beyond `dtbo-sink`: nothing new appeared in the re-run.

The `sm6125-motorola-doha` board DTB is out of tree anyway, so only the
rows marked "upstream" would matter for an upstream series, and none of the
rows is.

## Bindings (series A/B/B2/C) (#258, 2026-12-22)

Desk check of the upstream series in `~/doha/mainline/upstream/` (see SEND.md),
kernel base `693c2e04e3f1`, dtschema and yamllint from the venv, in a throwaway
worktree per series. The host has no flex/bison, so the dtc lexer and parser
sources were taken from an earlier build tree (wrapper scripts on PATH); dtc
itself is unchanged. Checks: `make dt_binding_check DT_SCHEMA_FILES=<yamls>`
(colon-separated), `yamllint -c Documentation/devicetree/bindings/.yamllint`,
and `tools/docs/documentation-file-ref-check` before/after (this tree has
`refcheckdocs`; it only prints a pre-existing list, so the diff is what counts).
Series C patches were applied only for their binding hunks: the DTS patches
need other groups and do not apply alone. `qcom,sm6125-camss.yaml` needs the
`qcom,sm6125.h` header of group E patch 1, so it was checked with that patch
applied first (a cross-group dependency, not a binding error).

| Series | yaml file | dt_binding_check | yamllint | refcheckdocs | Fix |
|---|---|---|---|---|---|
| A (bt-258-v1) | none | n/a | n/a | n/a | n/a |
| B | remoteproc/qcom,sm6115-pas.yaml | pass | pass | no new refs | none |
| B2 | none (DTS only) | n/a | n/a | n/a | n/a |
| C c-soc-nodes | thermal/qcom-tsens.yaml, cpufreq/cpufreq-qcom-hw.yaml | pass | pass | no new refs | none |
| C e-interconnect | interconnect/qcom,sm6125.yaml (new, with header), interconnect/qcom,msm8998-bwmon.yaml | pass | pass | no new refs | none |
| C h-board | arm/qcom.yaml | pass | pass | no new refs | none |
| C k-camss-cci | media/qcom,sm6125-camss.yaml (new), i2c/qcom,i2c-cci.yaml | pass (with E patch 1 applied) | pass | no new refs | none |
| C u-usb | usb/qcom,pmic-typec.yaml | pass | pass | no new refs | none |
| C v-venus | clock/qcom,sm6125-videocc.yaml (new, with header), media/qcom,sc7180-venus.yaml | pass | pass | no new refs | none |

No style findings, so no patch file was changed. The other C groups touch no
binding yaml. Not checked here: `dtbs_check` of the DTS patches (they need the
groups they depend on; series B2 needs B).

## Re-run on v7.4 (#363, 2026-12-22)

The same `make CHECK_DTBS=y qcom/sm6125-motorola-doha.dtb` (`ARCH=arm64
LLVM=1`, arm64 `defconfig`, clang-r596125, dtschema 2026.12 and yamllint from
the venv, `-j4`), on `v7.4` (87b69755cfd3) with `mainline/patches/` applied
by `git am` minus 0129-0134 (fastrpc, upstream in v7.4): 208 commits. flex and
bison came from `prebuilts/build-tools` of an Android tree (the host has none).
For a like-for-like baseline the rc5 run was repeated on `v7.4-rc5` with the
whole current series (214 commits, 0129-0134 included), not taken from the
branch results above, which predate the merged series.

| | rc5 + series | v7.4 + series |
|---|---|---|
| Output lines of `CHECK_DTBS` | 71 | 71 |
| Warnings that **appeared** in v7.4 | | **0** |
| Warnings that **vanished** in v7.4 | | **0** |

The two logs are byte-identical (`diff` empty). So the schemas that v7.4 added
or changed (rc5..v7.4) touch none of the doha nodes. The 71 lines are exactly
the rows of "Other warnings in the same DTB" above: pmi632 charger, the three
lpass macro nodes (`clock-names`, `clocks`, va-macro compatible), wcd937x
`qcom,tx-port-mapping` 5, `qcom,q6mvm/q6cvs/q6cvp/q6voice-dais` in the apr
service list, `sound` `motorola,earpiece-dai`, and `dtbo-sink`. The two
#232 rows are gone from the full series: no `qcom,suspend-only`
or `system-sleep` warning. Nothing is new, so no patch file was changed.
This is a schema check only: it says nothing about whether a v7.4 image boots.

## PMI632 charger binding (#302, #153, 2026-12-22)

Patch 0054 (`qcom,pmi632-charger.yaml`) already described the node, but
`qcom,spmi-pmic.yaml` did not list it under `^charger@`, so the `oneOf` there
failed for `charger@1000` (the `interrupts`, `monitored-battery` and
`qcom,fast-charge-safe-*` lines belonged to the pm8941 and pmi8998 schemas
failing in that `oneOf`, not to ours). 0054 now adds the one-line `$ref`.
Checked on `v7.4` (p1223h) with `ARCH=arm64 LLVM=1`, dtschema/yamllint venv:
`make dt_binding_check DT_SCHEMA_FILES=qcom,pmi632-charger.yaml:qcom,spmi-pmic.yaml`
passes, and `CHECK_DTBS=y qcom/sm6125-motorola-doha.dtb` goes from 71 to 43
warning lines with none left for `charger@1000`; the rest are the other rows
above. The other patches are untouched (0055 driver, 0207, 0208).

## LPASS macro bindings (#258, #232, backlog 547, 2026-12-22)

The 10 `codec@a4x0000` lines came from the sm6115 schema, which wants a
`dcodec` clock (`LPASS_HW_DCODEC_VOTE`). On SM6125 that clock cannot be
used: the ADSP answers the LPASS core hardware vote (AFE 0x100f4) with
"unsupported", which made the VA macro and the whole card fail to probe
on the first boot (patch 0089, run m224-run1). `dcodec` (and `macro`) are
`devm_clk_get_optional()` in all three drivers for every compatible, so
the driver never needs it. **Choice: binding patch (a), not the sm6115
clock set (b)**, since (b) would break audio.

| Macro | Compatible (0235) | Clocks (unchanged) | Driver data used |
|---|---|---|---|
| RX `codec@a440000` | `qcom,sm6125-lpass-rx-macro`, `qcom,sm6115-lpass-rx-macro` | `mclk` (RX_CORE_MCLK), `npl` (RX_CORE_NPL_MCLK), `fsgen` (VA macro output) | sm6115 entry via the fallback (no sm6125 entry in the driver), as before |
| TX `codec@a460000` | `qcom,sm6125-lpass-tx-macro`, `qcom,sm6115-lpass-tx-macro` | `mclk` (TX_CORE_MCLK), `npl` (TX_CORE_NPL_MCLK), `fsgen` | sm6115 entry via the fallback, as before |
| VA `codec@a4a0000` | `qcom,sm6125-lpass-va-macro` only | `mclk` (TX_CORE_MCLK), `npl` (TX_CORE_NPL_MCLK) | `sm6125_va_data` (patch 0091), as before: it is the first compatible, so `of_match` already picked it |

- Patch 0234 (bindings): rx/tx get an `items` pair (sm6125 + sm6115
  fallback) and an `if contains sm6125` block with `mclk, npl, fsgen`; va
  gets `qcom,sm6125-lpass-va-macro` in the single-compatible enum and a
  block with `mclk, npl`. The existing sm6115 rx/tx blocks use `enum`, so
  they do not match the pair.
- VA compatible pair: the sm6115 fallback was wrong, not just unlisted.
  The sm6115 data (`sm8450_va_data`) reads the version from CORE_ID
  registers that read 0 here and expects a VA SoundWire master SM6125
  lacks, so a driver without the sm6125 entry would fail on it anyway.
  0235 drops the fallback instead of allowing the pair.
- Runtime impact: none expected. Clocks and the driver data each macro
  binds to are unchanged; only the compatible strings differ. Module
  autoload still matches (`of:N*T*C<compat>` aliases match anywhere in
  the modalias). Not tested on hardware, hence "needs image test".
- Check, in a `git archive` scratch copy of `rebase-74-all` (57af6fe5b,
  v7.4 + series to 0225), venv dtschema 2026.12 / yamllint 1.38.0:
  `make ARCH=arm64 dt_binding_check
  DT_SCHEMA_FILES=qcom,lpass-rx-macro.yaml:qcom,lpass-tx-macro.yaml:qcom,lpass-va-macro.yaml`
  passes (examples and schemas), `yamllint -c
  Documentation/devicetree/bindings/.yamllint` on the three files passes.
  The doha DTB (cpp + `scripts/dtc/dtc`, then `dt-validate` against the
  `processed-schema.json` of that run) went from 10 `codec@a4x0000` lines
  to **0**; the 12 lines left are the apr, wcd937x port 5, dtbo-sink,
  `sound` and pmi632 rows above (that tree predates the amended 0054).
- checkpatch `--strict --no-tree`: only the usual missing Signed-off-by
  and `Co-Authored-By:` trailer.

## Binding check of the doha-specific bindings on v7.4 (#87, backlog 457, 2026-12-22)

Desk check on `p1223h` (v7.4 plus the series up to 0227, 86b21f2c6), venv
(dtschema 2026.12, yamllint), `ARCH=arm64 LLVM=1`, clang-r596125. `p1223h`
predates the amended 0054 (PR 580, the `$ref` in `qcom,spmi-pmic.yaml`), so
that one hunk was applied on top in the throwaway worktree; nothing else
differs from `origin/master`'s patches.

Binding yaml in the patches: 0001, 0004, 0006, 0007, 0013, 0016, 0024, 0026,
0028, 0041, 0048, 0054, 0062, 0067, 0069, 0078, 0113, 0153, 0155, 0157,
0190, 0195 (the rest are earlier checks above). **None** in 0212-0228 (the
open 0226-0228 are clk, cgroup and driver patches), and **0210 is DTS only**:
its `nxp,pn553` compatible is already in upstream `net/nfc/nxp,nci.yaml`.

| Patch | yaml | dt_binding_check | yamllint |
|---|---|---|---|
| 0013 | display/panel/motorola,doha-panel.yaml (with the sibling motorola,mot-panel.yaml) | pass | pass |
| 0026 | input/touchscreen/focaltech,ft8719-ts.yaml | pass | pass |
| 0054 | power/supply/qcom,pmi632-charger.yaml and mfd/qcom,spmi-pmic.yaml | pass | pass |
| 0210 | net/nfc/nxp,nci.yaml (the binding its node uses; unmodified by us) | pass | n/a |

- `tools/docs/documentation-file-ref-check` (this tree's `refcheckdocs`):
  16 lines, 4 mention `Documentation/devicetree`, all pre-existing upstream
  (sm5703 regulator, megachips bridge, xen, mpic). None names a doha, FT8719
  or PMI632 file, so our patches add no broken reference.
- `make CHECK_DTBS=y qcom/sm6125-motorola-doha.dtb` with the amended 0054:
  **43 warning lines** (22 `dtb:` lines), identical to the figure after PR
  580. None for `charger@1000`, the FT8719 touch node, the Tianma panel or
  the `nxp,pn553` NFC node; the rest are the rows of the table above.

No warning, so no patch file was changed.

## q6voice bindings, patches 0232 and 0233 (#258, #232, backlog 545)

Desk check 2026-12-22 on a `git archive` copy of `Documentation/devicetree`,
`scripts/dtc`, `include/dt-bindings` and the Makefile of the v7.4 tree (the
shared kernel tree was only read), venv dtschema 2026.12. A full `make
dt_binding_check` was **not run** (no flex/bison on the host to build dtc);
the same steps by hand with the kernel's prebuilt dtc: `dt-doc-validate` and
`yamllint -c .yamllint` on `qcom,q6voice.yaml`, `qcom,q6voice-dais.yaml`,
`qcom,apr.yaml` (all clean), then `dt-mk-schema`, `dt-extract-example`,
cpp + `dtc -@` and `dt-validate` on the three examples (no output = pass).
Negative checks: an apr-v2 node with service@9/@a/@b fails against v7.4's
`qcom,apr.yaml` with `'qcom,q6mvm' is not one of [...]` (the DTBS warning)
and passes with 0233; an unknown property in `dais` is rejected. `dtbs_check`
on the doha DTB was not re-run (needs a built tree); the three warning lines
for the services and the DAIs should go. Only the DT usage in 0111 and the
drivers 0095-0099 and 0105 define the binding: the q6voice patch headers
link only the msm8916/msm8953-mainline git trees, no lore posting.
