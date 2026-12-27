# Merge queue (#87), 2026-12-22 (refreshed for p1223j and p1223k); state section 2026-12-24 below

Replaces the p1222e dry-run notes (p1222e-product merged 2026-12-22 via
`merge-p1222e`; the dropped test-lib hunks are in git history of this file).
Sources: `docs/mainline/BRANCH-AUDIT.md` (patch-id audit against
ab1532f), `git branch -r --no-merged origin/master`, open Forgejo PRs, and the
p1223d plan (backlog item 337). "Superseded" is by patch-id plus a content
check; the delete candidates are on master under other hashes. **Nothing is
deleted until the owner says so** (OK pending).

States: merged / PR n / needs hardware test / waits on owner / superseded.
Images: p1223f (combined image, enforcing, ADB_KEY; master was p1223f
content, now history; p1223g to k follow, see Images), p1223e (deep sleep), own image, none (host scripts,
docs, pins). The `p1223d` marks on old rows are history (the earlier image).

| branch | ticket | what | state | image |
|---|---|---|---|---|
| `aw8695-order-234` | #234 | patch 0223 (looped waveform order) + HAPTICS.md | merged (PR 529, 2026-12-22); p1223d phone run passed (#87 c14589) | p1223f |
| `ipa-ssr-328`, `ipa-ssr-328-rebased` | #328 | patch 0222 (IPA power for the modem at every restart) + MODEM.md; replaced master's old 0222 | merged (PR 530 via `ipa-ssr-328-rebased`, 2026-12-22); p1223d phone run passed (#87 c14589) | p1223f |
| `qg-firstmin-302-impl` | #302 | patch 0224 (PMI632 charger keeps the saved level through the first minute) + doha_battery.sh | on master (PR 487, 2026-12-22) | p1223f |
| `charge-inconclusive-302` | #302 | charge-check.sh: INCONCLUSIVE when the driver refused on abort | merged (PR 489, 2026-12-22) | none |
| `h234-diag-ram-234` | #234 | h234-diag: corrected idle/gain/SYSINT expectations | merged (PR 490, 2026-12-22) | none |
| `ril-unsupported-360` | #360 | RIL-WORKLIST.md: QUERY_NETWORK_SELECTION_MODE and verdicts | merged (PR 491, 2026-12-22) | none |
| `deepsleep-plan-232` | #232 | SLEEP.md: p1223e test plan for patches 0178-0183 (the patches stay on `deepsleep-232`) | merged (PR 492, 2026-12-22) | none |
| `video-fps-347` | #347 | camera-video-check: open Aperture's Pro settings bar to reach the fps button | merged (PR 493, 2026-12-22) | none |
| `selinux-p1223c-231` | #231 | SELINUX-ENFORCING: p1223c census rows | merged (PR 494, 2026-12-22) | none |
| `hardening-next-364` | #364 | HARDENING.md: CFI/SCS from permissive to enforcing | merged (PR 496, 2026-12-22) | none |
| `ssr-check-328` | #328 | ssr-check.sh: guarded modem restart check with 0222 | merged (PR 497, 2026-12-22) | none |
| `p1223e-check-232` | #232 | p1223e-check.sh: host-side R1 baseline for the deep-sleep image | merged (PR 498, 2026-12-22) | none |
| `nfc-tag-check-235` | #235 | nfc-tag-check.sh: NFC tag test per screen state | merged (PR 499, 2026-12-22) | none |
| `video-long-opts-238` | #238 | video-long-238.sh: --player/WINMODE, mobile data off after the test | merged (PR 500, 2026-12-22) | none |
| `charge-check-cases-302`, `enforcing-table-231`, `sim-swap-check-251`, `spkprot-play-check-366`, `usb-host-check-254`, `repack-timeout-232`, `p1223e-8400-232`, `emergency-check-295`, `avc-classify-231`, `move74-recheck-363`, `move74-result-363`, `recorder-app-238` | #302 #231 #251 #366 #254 #232 #295 #363 #238 | host checks, repack timeout, 8400 image, v7.4 rechecks, recorder test app (PRs 517-523, 525-528) | merged (2026-12-22) | none |
| `cfi1-docs-364`, `kernel74-docs-363`, `libcamera-0042-347`, `merge-queue-1222d` | #364 #363 #347 #87 | CFI stage 1 docs, v7.4 docs, libcamera patch 0042 (multiple fourcc headers), queue refresh (PRs 531, 533, 532, 516) | merged (2026-12-22) | none |
| `merge-queue-1222b` | #87 | this file's first version | merged (PR 488) | none |
| `merge-queue-1222c` | #87 | this file, refresh after PRs 488-500 | merged (PR 501) | none |
| `ssr-doc-328`, `doze-doc-256`, `doc-gaps-87`, `avc-census-231`, `hardening-parse-364`, `build-w1-87`, `p1223e-consistency-232` | #328 #256 #87 #231 #364 #232 | doc and host-script fixes (PRs 502, 507, 504, 508, 506, 503, 505) | merged (2026-12-22) | none |
| `audio-selftest-87`, `bt-mic-selftest-87`, `wifi-selftest-87` | #87 | host selftests of the audio, BT, mic and Wi-Fi scripts (PRs 509, 510, 511) | merged (2026-12-22) | none |
| `ssr-328` | #328 | patches 0175/0176 (ath10k snoc restart) | superseded: its 0176 is master's 0175 (same patch-id), its 0175 was dropped on purpose, nothing to merge (MODEM.md, #328); stale, delete OK pending | none |
| `wow-dbg-256` | #256 | ath10k WoW debug 0212/0213 | patches on master (0212/0213 identical); d376159's WIFI.md text differs, delete OK pending | none |
| `mic-224` | #224 | mic patches | superseded: all on master (mic-test.sh via PR 486); stale, delete OK pending | none |
| `usb-254` | #254 | USB work | superseded: on master (7888970+); re-checked 2026-12-22, nothing to merge (#254 c14314); stale, delete OK pending | none |
| `qg-host-test-302` | #302 | host test for the saved level (0215) and the first-minute rule | merged (PR 495, 2026-12-22) | none |
| `qg-latch-302` | #302 | patch 0225 (PMI632 charger latches the shown saved level) | on master (PR 512, 2026-12-22) | p1223f |
| `camera-lib-347` | #347 | lib/camera-ui.sh: shared ui_dump/tap_label of the Aperture camera scripts | merged (PR 513, 2026-12-22) | none |
| `p1223f-plan-87` | #87 | P1223F.md: scope of the next combined image p1223f | merged (PR 514, 2026-12-22) | none |
| `qg-warm-302` | #302 | older saved-level patches 0215/0216 | patches 0215/0216 identical to master; its host-test commit 2e03d74 went to master as PR 495 (cherry-pick, then extended for 0224 and 0225 in PRs 495/512); superseded, stale, delete OK pending | none |
| `deepsleep-232` | #232 | deep sleep patches 0178-0183 | needs hardware test | p1223e |
| `radio-1222-pin` | #360 | `pins.txt`: qcom-open-daemons fc1f283 -> a5b7f1d | no-op: checked 2026-12-22, it is a downgrade of the pin (#360 c14315); do not merge; stale, delete OK pending | none |
| `data-no-sim-guard-229` | #229 | mobile data follows Android's switch (drop per-SIM consent) | PR 326 merged 2026-12-24 (owner decision 12-18; review fixes d576f329; re-pinned qcom-open-daemons 007f306); a phone test on an image is still the open check | none (Android side; p1223d rebuilt without sim-dialog if it merges) |
| `sim-dialog-306` | #306 | DohaSimApproval sepolicy | obsolete: PR 326 merged 2026-12-24 | none |
| `himax-237` | #237 | patch 0220 variant (doha.panel tianma override) | needs hardware test (Himax loan phone) | own image |
| `himax-237-pr` | #237 | HIMAX-TEST-PLAN, patch 0220 NULL fix | PR 474 merged 2026-12-24; the Himax loan test (daily-use phone) is still an owner item | none |
| `himax-check-237` | #237 | himax-check.sh (branch himax-check-237) | PR 431 merged 2026-12-24; running himax-check.sh on the Himax loan (daily-use phone) is still an owner item | none |
| `install-set-257` | #257 | install-set.sh (boot_b-only installer, dry run default) | merged (PR 461, 2026-12-24); selftest in the host runner since the runner-docs-950 PR; next step: nothing (a real flash is an image-test item) | none (host script) |
| `pack-257b` | #257 | the installer, 7 commits; overlaps PR 461 (flashes system_b/vendor_b, set_active undecided, serial not pinned) | not an owner hold: 8 commits not on master, scope overlaps the merged PR 461 (owner decided 12-22: any doha, no serial pin); next step: orchestrator diffs it against master, ports what is missing or marks it superseded | none (host script) |
| `pack-257` | #257 | earlier packaging scripts | superseded by pack-257b | none |
| `slot-helper-design-252` | #252 | slot helper design | merged (PR 460, 2026-12-24, design only); next step: nothing until phase 3 of #252 is picked | none |
| `camera-ccm-239` | #239 | camera CCM | inconclusive test result | none |
| `camera-modeb-347` | #347 | camera mode B (1 of 6 commits new) | needs hardware test | own image |
| `capture2-347` | #347 | camera-raw-rear tables | waits on owner (Forgejo only, never public-sync) | none |
| `bt-sco-233` | #233 | SCO checker scripts + AUDIO.md | PR candidate, none yet | none |
| `sensors-hal-225` | #225 | one sepolicy rule | superseded: rule dead (#225 c14250) | none |
| `calfail-366` | #366 | CAL_* write (ancestor of calfail2) | its one commit (1106ccf) is on master; only the hardware test remains (CAL PASS on p1223c) | p1223c pin |
| `calfail2-366` | #366 | spk-prot CAL_* write | on master (PR 478 via calfail2-366-pr, which adds the getattr sepolicy fix on top); delete OK pending | none |
| `kernel-74-363` | #363 | kernel base move to v7.4 | PR 515 merged (p1223d chain, v7.4 final out 2026-12-20); compile check on v7.4 running; the move itself waits on owner | none |
| `tzmem-exp-258` | #258 | DEBUG patch 9001, an experiment | waits on owner, never merge | none |
| `combo-1222` | #236 #256 | test pin | superseded (content on master); stale, delete OK pending | none |
| `p1223b-product`, `p1223c-product` | #87 | test pins of the earlier images | test-pin, keep until retired | none |
| `int-p1221v/w/x/y/z`, `int-p1222a/b` (7 branches) | #239 #306 #229 | cumulative integration pins | test-pin, keep until retired | none |
| `enforcing-default-231` | #231 | enforcing default | superseded (delete OK pending) | none |
| `keystore-feature-293` | #293 | keystore feature | superseded (delete OK pending) | none |
| `nfc-hal-235` | #235 | NFC HAL | superseded (delete OK pending) | none |
| `sd-367` | #367 | SD check | superseded (delete OK pending) | none |
| `spk-prot-366` | #366 | speaker protection | superseded (delete OK pending) | none |
| `video-long-238` | #238 | long video test | superseded (delete OK pending) | none |
| `merge-queue` | - | older 407-line queue, conflicts with this file | superseded by this rewrite (delete OK pending) | none |

## State 2026-12-24

Refreshed 2026-12-24 after the merges of that morning (backlog item 932);
the older tables below are unchanged history. Image p1226 = master +
PRs 777, 729, 861, 671, 877, 878, 887, 881, 886, 889 (built; states in
#254 and #87 comments). Image p1227 (planned) = master + PRs 326, 896,
900 and kernel patch 0226 from PR 672. PR 902 (candidate patch 0243) is for
the image after p1227. "Waits on owner" = title starts "DO NOT MERGE
(owner)" or the PR is a design or loan item the owner decides. States come
from each PR's latest comments. PRs 460, 461, 673 and 674 are merged and
541 is closed (not merged), so they are no longer in the table.

### Open PRs

| PR | ticket | what | state | image |
|---|---|---|---|---|
| 902 | #328 | MODEM.md: SSR result p1226-ssr1, Wi-Fi after modem restart; candidate patch 0243 | review fixes pushed 12-24 (60e82b22); needs phone test | image after p1227 |
| 900 | #366 | spkprot-play-check: mic verdict, stale-calibration check, orchestrator GO token | review fixes pushed 12-24 (131b7bf6); needs phone test | next image p1227 |
| 896 | #366 | doha-audio-init: speaker route waits for doha_spk_prot's state | review fixes pushed 12-24 (3287ffe0); needs phone test | next image p1227 |
| 729 | #254 | draft UDC unbind on the HAL none step (reworked 12-23) | needs phone test | p1226 |
| 675 | #232 | candidate patch 0238, PM6125 thermistors and skin thermal zone | needs phone test (pre-image review 12-24: no blockers; kernel patch) | none yet |
| 672 | #232 | re-apply 550: patch 0226, camss_top_gdsc as GDSC parent (rebased 12-24, head 75e92d9e, review c18734 addressed) | needs phone test (kernel patch) | next image p1227 |
| 474 | #237 | HIMAX-TEST-PLAN: panel init review, loan checklist, patch 0220 NULL fix | waits on owner (Himax loan) | none |
| 431 | #237 | himax-check.sh, guarded panel/touch check | waits on owner (needs the Himax loan; merges cleanly, selftest passes, review 12-23) | none |
| 326 | #229 | mobile data follows Android's switch, drop per-SIM consent | needs phone test (review fixes d576f329, 12-24; owner decision 12-18) | next image p1227 |

### Merged since 2026-12-22

486 PRs merged between PR 399 and PR 901 (state of 2026-12-24, origin/master c739e950). The full
list: `git log --merges --since=2026-12-22 origin/master --format='%h %s'`.
Merges that matter for the next image or for open tickets (product and
kernel changes; docs and host tools left out):

- 402 opt-in SCS and CFI-permissive kernel fragments (#364)
- 487, 512, 696, 702 PMI632 charger patches 0224, 0225, 0241, 0242
- 529, 620 AW8695 vibrator: 0223 looped waveform, 0231 usleep_range
- 530 refreshed 0222 IPA modem power patch
- 574 nq-nci patch 0228, writes fail while VEN is low (needs image test)
- 601 CONFIG_DPM_WATCHDOG=y (needs image test)
- 603, 613 audio-init route stays off on ASP failure; fingerprint HAL prop read silenced
- 622, 625 q6voice patches 0232/0233; hwrng patch 0235 (needs image test)
- 688, 693 patches 0239 (pinctrl SDC/UFS reset offsets) and 0240 (tsens critical read)
- 721, 826 doha_usb_bind unbind mode; spk-prot tinymix under timeout
- 861, 671, 877, 878, 881, 886, 887, 889 sensors HAL, thermal HAL product wiring, backlight 0660, sepolicy narrowing, audiotest (p1226 content)
- 777, 894 USB watchdog as init service doha_usb_wd, usb checks
- 673 (with 674) re-apply 541: drop fastrpc 0129-0134, base pin v7.4; 460, 461 slot helper design, install-set.sh
- 735 DRAFT LMh patches 0244/0245 (not for images)
- 905, 906, 907, 908, 909, 910 (2026-12-24, origin/master a74cedab): phone-state traps in charge-check and p1223e-check, sepolicy-hostcheck in the runner, usb-host-check heredoc fix, `timeout -k` in scripts, ssc_core_test parser cases, orchestrator skill web search; host tests and docs only, no image needed

## Images

| image | path | contents | ticket |
|---|---|---|---|
| p1223d | `~/doha/mainline/android/p1223d-enforcing-adbkey` | enforcing, ADB_KEY; product branch `p1223d-product`; kernel branch `p1223d` at 98f098e9a | passed on the phone, #87 c14589 |
| p1223f-enforcing-adbkey | `~/doha/mainline/android/p1223f-enforcing-adbkey` | master = p1223f content (0222 PR 530, 0223 PR 529, 0224, 0225 all on master), enforcing, ADB_KEY; boot.img sha256 51348472...; built, phone run in progress | #87 c14796 |
| p1223g-enforcing-adbkey | `~/doha/mainline/android/p1223g-enforcing-adbkey` | p1223f + rc5 + patch 0226 (PR 550); boot.img sha256 7bb67149...; built, phone run in progress | #87 c15128 |
| p1223h-enforcing-adbkey | `~/doha/mainline/android/p1223h-enforcing-adbkey` | first v7.4 final image: kernel `move74-p1223f` + 0226 + 0227; product branch `p1223h-product` with PRs 541, 558, 560, 550 (562 config dropped), 565; boot.img sha256 a0da1d85...; built | #87 c15206 |
| p1223i-enforcing-adbkey | `~/doha/mainline/android/p1223i-enforcing-adbkey` | p1223h + kernel 0228 + PRs 568, 570 + master; product branch `p1223i-product` at 4ec0da3; boot.img sha256 1482d389...; built; phone run p1223i-1 14 PASS / 1 FAIL / 2 SKIP, stuck at the return (c15711) | #87 c15362 |
| p1223j-enforcing-adbkey | `~/doha/mainline/android/p1223j-enforcing-adbkey` | p1223i + kernel 0229-0236 + PRs 582, 625, 601, 613, 615, 623, 632, 618, 620, 621, 622, 624; product branch `p1223j-product` at f9427a5; boot.img sha256 6bac2843...; phone run p1223j-1: 15 PASS / 0 FAIL / 2 SKIP, stuck at the return | #87 c15827, c15854 |
| p1223k-enforcing-adbkey | `~/doha/mainline/android/p1223k-enforcing-adbkey` | p1223j + PR 633 (return-sb-ro-232) + qod pin 06661aab; product branch `p1223k-product`; same boot.img as j; phone run p1223k-1: 15/0/2, return stuck, superblocks back | #87 c15901, c15907 |
| p1223q-chg | `~/doha/mainline/android/p1223q-chg` | kernel `p1223q` (0237, 0239-0242), enforcing, ADB_KEY, `allow_control=1` + 5400 s timer by repack; boot.img sha256 ccd4ee2a...; phone run p1223q-1 | #302 c17821 |
| p1223q-base-enforcing-adbkey | `~/doha/mainline/android/p1223q-base-enforcing-adbkey` | same product side, no charger repack; boot.img sha256 899f65e5...; built, not run (no log of it) | #302 |
| p1223d-cfi | `~/doha/mainline/android/p1223d-cfi` | p1223d kernel + SCS + CFI permissive fragments, kernel-only | boot test PASS, #364 c14773 |
| p1223f-cfi | `~/doha/mainline/android/p1223f-cfi` | p1223f kernel + SCS + CFI permissive fragments, kernel-only; sha256 a22a59a9...; the camera modules sit alongside; booted 2026-12-22, PASS (CFI failures 0, `logs/p1223f-cfi-1`) | #364 c14828, c15156 |
| p1223e-deepsleep | `~/doha/mainline/android/p1223e-deepsleep` | p1223d kernel + patches 0178-0183, kernel-only, timeout 7800; built, not run | #232 c14435 |
| p1223e-deepsleep-9000 | `~/doha/mainline/android/p1223e-deepsleep-9000` | same, repacked with `repack-timeout.sh` to timeout 9000 (boot.img sha256 15154412d9804b77b4f19cebde528af4fd0d13cc6daa951bbacd41dd2a42add8); **recommended** for the 120-minute R1; built, not run | #232 c14754 |
| p1223e-deepsleep-8400 | `~/doha/mainline/android/p1223e-deepsleep-8400` | same, repacked to timeout 8400; **fallback** only (about 11 min margin); built, not run | #232 c14741 |

## Image candidates after p1223p (2026-12-23, #232/#302, backlog 686)

One plan so the follow-ups of the charger cooling (#302), the thermal work
and patch 0239 (#232) share images instead of each asking for a rebuild.
State at 2026-12-23: PRs 688 (0239), 693 (0240), 696 and 700 (0241) merged;
PR 702 (0242) and 704/705 (MPM marker fix) merged; PR 675 (0238 + `CONFIG_QCOM_SPMI_ADC_TM5=y`) merged 2026-12-24 (was open when this state was written); p1223e2
booted clean with 0239 (#232 c17471) but its stageA failed on the MPM check
(item 687, still open); image `p1223q-chg` was built and run once (p1223q-1, items 673/676, 2026-12-23; logs `~/doha/mainline/logs/p1223q-1*`).

Where each patch is (kernel tree `~/android/doha-mainline-kernel`, by commit
subject, `git log --oneline --grep='<subject>' <branch>`, 1 = in the branch):

| patch | `p1223e2` | `p1223o-th` (= p1223p kernel) | `p1223q` | master patch file |
|---|---|---|---|---|
| 0237 poll the CPU and GPU zones while throttling | no | yes | yes | yes |
| 0238 PM6125 thermistor zones (ADC_TM5) | **not in any kernel branch** | no | no | no: only on PR 675's branch `adc-tm5-thermistors-232` (with `config-doha.fragment`) |
| 0239 pinctrl SDC/UFS reset offsets | yes (`b14f2b7ae`) | no | yes (`811d181c4`) | yes (PR 688) |
| 0240 tsens critical threshold in debugfs | no | no | yes (`a4f627f86`) | yes (PR 693) |
| 0241 pause, don't latch, above the float voltage | no | no | yes (`fdf61711a`) | yes (PRs 696, 700) |
| 0242 pet the charger watchdog while paused | no | no | yes (`78728333c`) | yes (PR 702, `8982bdf`; patch file on master) |
| 0178-0183 deep sleep (MPM, PSCI domains, sleep state) | yes | no | no | no: on `deepsleep-232` only |
| `qcom_pmi632_charger.allow_control` (module parameter, patch 0144 era) | yes | yes | yes | yes; switched on by `repack-cmdline.sh`, not by a patch |
| 5400 s bring-up timer | n/a | n/a | n/a | set by `repack-cmdline.sh` per image, no rebuild |

Differences that matter: `p1223e2` is `p1223d` + 0178-0183 + 0239 and lacks
everything from 0226 to 0237 and 0240-0242 (241 commits behind `p1223j`);
`p1223q` is `p1223o-th` + 0239, 0240, 0241, 0242 (4 commits) and has no deep
sleep. They are not one lineage, so deep sleep and the charger work are
separate images until patch 0179's MPM wiring is fixed (item 687) and the
deep-sleep patches are rebased onto the p1223q line.

| candidate | kernel branch | patches in | product branch | phone checks it serves | depends on |
|---|---|---|---|---|---|
| **A: `p1223q-chg`** (built; booted and run once, p1223q-1: pause 196.10 s to resume 436.71 s with 0242, `pause.log`; 657 `tsens-crit-check.sh` OK 16 of 16 sensors, critical 204.7 C on all, no driver change needed (#232 c17822; `p1223q-1-tsens/verdict.txt`; its parser's one ERR on the `-----` row is fixed, PR 731); 673 discharge 95 to 90 % done, `p1223q-1-dis`; a second short-pause run, p1223q-2, is recorded in PR 742) | `p1223q` | 0237, 0239, 0240, 0241, 0242; `allow_control` + 5400 s timer by repack | `p1223p-product` (thermal HAL, PR 671) | 676 (charge back across 4.3 V, pause/resume, restart after a pause longer than the watchdog bite: 0242 should make it restart), 673 (discharge 95 -> 90 %), 657 (TSENS critical read, 0240), 670 as a regression check of 0239 (already proved on p1223e2) | PR 702 (merged, `8982bdf`) for 0242: the patch file is on master, so A is reproducible from master |
| **B: A + 0238** | `p1223q` + one commit (patch 0238 applied) | A + 0238 | `p1223p-product` + PR 675's `config-doha.fragment` hunk | 656 (adc5/adc-tm5 probe, skin/pa/quiet/xo-thermal zones, 8-entry cpufreq tables, `thermal-throttle-check.sh` crossing 42 C); also 652 (thermal HAL against the zone) | PR 675 (0238 is in no kernel branch yet); a kernel and config rebuild, so A cannot serve 656 |
| **C: deep sleep** (name not chosen, `p1223e3` if 0179 changes) | `p1223e2` today; a new commit on it for item 687, later a rebase onto the p1223q line | 0178-0183 + 0239 (e2); + the 0179 fix | `p1223e2-232` | 659 R1: the 120-minute cable-out deep-sleep run (timer 9000 s via `repack-timeout.sh`; `p1223e2-deepsleep-9000-enforcing-adbkey` exists) | 687 (stageA MPM FAIL) fixed first; 670 is already satisfied by e2's clean boot |

Order of phone runs, given the owner's cable limits (adb needs the cable;
`discharge-phone.sh` runs on the phone while adb is gone; R1 needs the cable
out for 120 minutes):

1. **A, cable in:** boot, `check.sh`, 657 (`tsens-crit-check.sh`), 670 regression (dmesg, `mmc1`, no oops). No owner step.
2. **A, 673:** discharge 95 -> 90 % (cable in, the script cuts charging itself and adb drops; pull the log when it returns). Then 676 charge back across 4.3 V, cable in. These two are one sitting: 673 ends where 676 starts.
3. **B, cable in:** 656 with the owner at the phone for the 42 C load run; also 652. Needs one reflash, no wipe.
4. **C, cable out:** 659 R1 last, because it needs 120 minutes unplugged and the owner's own time; it also waits on 687, so it may slip behind 1-3 without blocking them.

Rebuild saving: building B instead of A would serve 656 in the same image as
676, but A is already building and B needs PR 675's decision (0238 has no
phone result yet); if PR 675 merges before A's phone run ends, build B once
and skip A's reflash.

Open candidate PRs, refreshed 2026-12-22 evening for p1223j and p1223k.
Sources: open Forgejo PRs; image contents #87 c15827 (p1223j, product branch
`p1223j-product`) and c15901 (p1223k = p1223j + PR 633 + qod pin
`06661aab`); phone runs c15711 (p1223i-1), c15854 (p1223j-1), c15907
(p1223k-1); `docs/mainline/P1223K.md`. As of 2026-12-23 only PR 541 (do not merge, owner) was still open from this table (later closed unmerged and re-applied as PR 673, merged 2026-12-24); 582, 550, 623, 632 and 633 are closed, the rest merged (checked with `fj pr view`). The rows keep the state at the time of the p1223j/k runs where the verdict column does not say otherwise. "First
image" is the first image that contained the PR's code. Owner decisions
2026-12-22: build on v7.4 final; the #295 guard allows NAS 0x45;
install-set.sh for any doha (PR 461); PDC send parked.

Merged 2026-12-22 and dropped from this table: 591 (doha_timeout.sh), 634
(patch commit messages rewrapped), 636 (why netmgrd is in no image), 637
(keystore2 triage), 638 (p1223j/k run results).

Phone state: all three runs (p1223i-1, j-1, k-1) booted and passed `check.sh`
(i: 14/1/2, the FAIL being the vendor_init denials; j and k: 15/0/2), but
**each stopped at `doha_return.sh`**: the phone left USB and did not come back
(c15711, c15854, c15907). So no PR's "return" behaviour is verified, and the
return PRs (623, 632, 633, since closed: their branches are in master) were the open problem (#232).

| PR | what | first image | result | merge verdict |
|---|---|---|---|---|
| 541 | DO NOT MERGE (owner): drop fastrpc 0129-0134, flip base pin to v7.4 (#363) | p1223h | v7.4 boots; p1223i-1 `move74-recheck` 22 pass / 0 fail / 2 skip, no Oops/WARN (c15711); same in j-1 | do not merge (owner's call), the v7.4 base pin |
| 582 | docs: v7.4 final as build base | p1223j (with 541) | boots as 541 | closed 2026-12-23, superseded by PR 674 (stacked on PR 673), both merged 2026-12-24 |
| 550 | patch 0226, `camss_top_gdsc` as parent of the VFE/CPP GDSCs | p1223g | boots in g, h, i, j, k; check.sh sees 1 camera; no capture test in these runs | closed 2026-12-23 (no diff after the PR 666/669 revert); re-applied as PR 672 (merged 2026-12-24) |
| 558 | config: Qualcomm PRNG driver built in | p1223h | p1223i-1: not fixed, `prng_seeder` hangs, `rng_current` none (c15711; cause c15734) | merged 2026-12-23 |
| 625 | patch 0236 (was 0235): register `qcom,prng-ee` as hwrng, no entropy credited (cmdline `rng_core.default_quality=0`) | p1223j | p1223j-1 PASS: `rng_current=qcom_hwrng`, `/dev/hw_random` returns data, no "Hanging forever" (c15854); same in k-1 | merged 2026-12-23 |
| 560 | CAP_SYS_NICE may move tasks between cgroup v1 groups (0227) | p1223h | p1223i-1 PASS: 0 EACCES in logcat (c15711) | merged 2026-12-23 |
| 562 | BPF load failures, kernel BTF | none (config dropped from p1223h, not in i/j/k) | BTF blocked: host lacks libelf headers | merged 2026-12-23 (config dropped, no image) |
| 565 | init.doha.rc: create /data/nfc; label `nfc_data_file` | p1223h | p1223i-1 partly: directory exists, NfcEventLog still failed (c15711); p1223j-1 PASS after the relabel: event_log written, 0 errors, no vendor_init denials (c15854) | merged 2026-12-23 |
| 568 | wpa_supplicant: country code and MAC without a private driver lib | p1223i | p1223i-1 PASS: no COUNTRY/MACADDR driver command failure (c15711); Wi-Fi itself not run (no network) | merged 2026-12-23 (Wi-Fi path run on the host test AP in p1223m2-2 (2026-12-23): WPA2 and open connects fine, 18 REGDOM-CHANGE lines alpha2=NL, 0 failures; no MACADDR log lines at this level (see WIFI.md "Connecting")) |
| 570 | pins: qcom-open-daemons fc1f283 -> 8f45f29 (main with PRs 17-24) | p1223i | p1223i/j booted, qod tests 574 passed at sync (c15827); on k the pin is `06661aab`: gnss, radio and vibrator daemons up, no restarts, 0 tombstones (c15907) | merged 2026-12-23 with the pin bumped to 06661aab (PR 570, a1e21ba) |
| 574 | nq-nci: fail writes at once while VEN is low, patch 0228 | p1223i | p1223i-1 PASS: `nfc-check` 8/0/0, no nq-nci error in dmesg (c15711); j-1 8/0/0 | merged 2026-12-23 |
| 601 | CONFIG_DPM_WATCHDOG=y (60 s) | p1223j | p1223j-1 PASS: config on, 60 s (c15854); no hung suspend seen | merged 2026-12-23 |
| 613 | silence fingerprint HAL `build_bootimage_prop` read | p1223j | p1223j-1: `avc_denials` 0 uncovered (c15854) | merged 2026-12-23 |
| 615 | SELinux rows 9, 11, 22, 24 closed or dontaudit | p1223j | p1223j-1: `avc_denials` 0 uncovered, the 3 vendor_init groups of i-1 gone (c15854; rows 31-33 in SELINUX-ENFORCING.md) | merged 2026-12-23 |
| 618 | wcd937x binding: TX master port 5 (patch 0229) | p1223j | p1223j-1: boots, audio card up, wcd937x bound, no macro errors (c15854); a binding-only change, `dtbs_check` is the real check | merged 2026-12-23 |
| 620 | AW8695: `usleep_range()` for the reset waits, patch 0231 | p1223j | p1223j-1: aw8695-haptics bound to i2c 0-005a, vibrator HAL up; no vibration tested (c15854) | merged 2026-12-23 |
| 621 | patch 0230: `motorola,earpiece-dai` in the sm8250 card binding | p1223j | p1223j-1: card 0 `Motoroladoha` up (c15854) | merged 2026-12-23 |
| 622 | q6voice APR service and DAI bindings (0232/0233) | p1223j | p1223j-1: boots, audio ADSP running (c15854) | merged 2026-12-23 |
| 624 | LPASS macro bindings, SM6125 compatibles (0234/0235) | p1223j | p1223j-1: rx/tx/va_macro bound; only the `va_macro` "qcom,dmic-sample-rate dt entry missing" line (c15854) | merged 2026-12-23 |
| 623 | keep test logs in /metadata before the return wipe, cycle lines to kmsg | p1223j | return stuck (c15854); `/metadata` empty afterwards in recovery (P1223K.md), so the log copy is unproven | closed 2026-12-23 without merge: branch already an ancestor of master, ran in p1223m2 (#87 c16527) |
| 632 | `doha_return`: zero the superblocks last, verify all 64 MiB | p1223j (first test p1223j-1; k also has it) | p1223j-1: phone did not come back. p1223k-1 log: verify read 0 non-zero bytes, then the phone still did not come back (c15907) | closed 2026-12-23 without merge: branch already an ancestor of master, ran in p1223m2 (#87 c16527) |
| 633 | `doha_return`: set userdata read-only after the wipe so f2fs cannot restore its superblock | p1223k | **failed on p1223k-1 (superblocks back), do not merge as is; cause under investigation #232.** The BLKROSET step and verify (0 non-zero bytes) ran, yet the recovery dump shows both superblocks present and the phone never returned (c15907, P1223K.md) | closed 2026-12-23 without merge: branch already an ancestor of master, ran in p1223m2 (#87 c16527) |
| 635 | DTBS-CHECK.md: Other warnings table | none (docs only) | n/a | merged 2026-12-23 (after 618, 621, 622, 624) |
| 628 | mechanical checkpatch fixes in voice/DSP and clock patches | none | not built into any image | merged 2026-12-23 (still needs an image test) |
| 631 | patches: wrap long C lines, comment memory barriers | none | not built into any image | merged 2026-12-23 (still needs an image test) |
| 617 | docs: fastrpc 0129-0134 upstream in v7.4 | none (docs only) | n/a | merged 2026-12-23 |
| 460, 461, 431, 474, 326 | slot helper design, install-set.sh, himax-check.sh (branch himax-check-237, PR 431), Himax test plan, mobile data guard | none | see their rows above | 460 and 461 merged 2026-12-24; 431 and 474 wait on the Himax loan; 326 needs the p1227 phone test |
| 671, 672, 673, 674, 675, 729, 777 | thermal HAL wiring, 0226 re-apply, 541 re-apply (DO NOT MERGE, owner) and its stacked docs PR, 0238 thermistors, UDC unbind draft, USB watchdog service (reviewed, held for the combined 777+729 image) | none | see each PR | open 2026-12-23; checked again 2026-12-24 with `fj api`: 671, 672, 673, 674, 675 and 777 merged, only 729 still open |

PRs with no image result yet: 628, 631 (never in an image), 562 (config dropped),
623/632/633 (closed; they ran in p1223m2), 635 and 617
(docs only).

The p1223f plan is in `docs/mainline/P1223F.md` (PR 514).

qcom-open-daemons PRs (all of 17, 18 and 19 merged, checked 2026-12-24; they were open when this was written, the owner merging): 17 (stacked on doha_android
PR 326's pin), 18 (mdmdetect test fix), 19 (scan decode on main).

Not on any branch yet: `pdc-go-240` (qod send needs the owner), `cfi364` (own
boot image, item 339), `usb-254` kernel part (see above).

## Kernel patch numbers in use (mainline/patches)

| number | owner |
|---|---|
| 0212, 0213 | master (ath10k WoW debug; also in wow-dbg-256, combo-1222) |
| 0214 | master (NFC /dev/nq-nci) |
| 0215, 0216 | master (PMI632 saved level; older variants on qg-warm-302) |
| 0217 | master (dynamic power coefficients) |
| 0218, 0219 | unused gaps, no branch carries them |
| 0220 | master (doha.panel variant); himax-237 and himax-237-pr have changes to it |
| 0221 | master (s5kgm1 old mode set) |
| 0222 | master (`ipa-ssr-328-rebased`, PR 530) |
| 0223 | master (`aw8695-order-234`, PR 529) |
| 0224 | master (`qg-firstmin-302-impl`, PR 487) |
| 0225 | master (`qg-latch-302`, PR 512) |
| 0226 | PR 672 (`reapply-550-after-669`, merged 2026-12-24; PR 550 is closed, not merged) |
| 0227 | master (`cgroup-profiles-87`, PR 560) |
| 0228 | master (`nfc-enxio-fix-235`, PR 574) |
| 0239 | `sm6125-pinctrl-offsets-232`: sm6125 pinctrl SDC/UFS reset offsets. **Goes into the p1223e rebuild and every image after it** (see UPSTREAM.md, "Upstream fix candidates after the table") |
| 0241 | master (`charge-float-fault-302`, PR 696); 0237-0240 are taken by master (PRs 688, 693 and earlier) and PR 675 (0238, merged 2026-12-24) |
| 0242 | master (PR 702, `8982bdf`, `charger-wdog-pause-302`: PMI632 watchdog pet while paused) |

| 0243 | PR 902 (`wifi-after-ssr-938`, #328): ath10k_snoc waits for FW_READY before power-up after a modem restart. **Candidate, needs phone test** |
| 0244 | `lmh-patch-232` (`patches-draft/`) (PR, Refs #232): `lmh.c` SM6125 shared two-cluster domain. **Draft in `mainline/patches-draft/`, not applied to images** (THERMAL.md "LMh": only after the thermal HAL) |
| 0245 | `lmh-patch-232` (`patches-draft/`): SM6125 LMh binding + DT node + `cpufreq_hw` `dcvsh-irq-0/1`; needs 0244 and `CONFIG_QCOM_LMH=y` (`patches-draft/lmh.fragment`). **Draft in `mainline/patches-draft/`, not applied to images** |

| 0246 | `patches-draft/` (PR 749): SM6125 SNOC QoS. **Draft, not applied to images** |
| 0247 | `patches-draft/` (PR 754): SM6125 MM virt QoS. **Draft, not applied to images** |

Next free number: 0247 (use 0218/0219 only if a gap must be filled).
Patches 0129-0134 drop on the v7.4 move (#363).

## Branches safe to delete

Checked 2026-12-22 against `origin/master` (1313aa9 plus later merges): `git branch -r
--merged`, `git cherry origin/master origin/<b>` and the Forgejo PR list. **Nothing
has been deleted; the owner decides.** A branch is listed when it is an ancestor of master
or all its commits are on master (`-` in cherry), or a `+` commit was checked by hand
(second group). Local-only branches (`power-334`: ancestor of master via PR 401, so safe
locally) and the other local branches without an origin copy were not audited.

| branch | why safe | evidence |
|---|---|---|
| `audio-selftest-87` | merged into master | ancestor of origin/master; PR 509 merged |
| `avc-census-231` | merged into master | ancestor of origin/master; PR 508 merged |
| `avc-classify-231` | merged into master | ancestor of origin/master; PR 526 merged |
| `avc-rest-231` | merged into master | ancestor of origin/master; PR 445 merged |
| `aw8695-order-234` | merged into master | ancestor of origin/master; PR 529 merged |
| `branch-audit-1222` | merged into master | ancestor of origin/master; PR 466 merged |
| `bt-mic-selftest-87` | merged into master | ancestor of origin/master; PR 510 merged |
| `bt-sco-233` | every commit is on master under other hashes | `git cherry`: all 3 '-' (patch-ids on master) |
| `bt-sco-233-pr` | merged into master | ancestor of origin/master; PR 482 merged |
| `build-w1-87` | merged into master | ancestor of origin/master; PR 503 merged |
| `cal-semantics-366` | merged into master | ancestor of origin/master; PR 481 merged |
| `calfail-366` | every commit is on master under other hashes | `git cherry`: all 1 '-' (patch-ids on master) |
| `calfail2-366` | every commit is on master under other hashes | `git cherry`: all 2 '-' (patch-ids on master) |
| `calfail2-366-pr` | merged into master | ancestor of origin/master; PR 478 merged |
| `cam-long-238-results` | merged into master | ancestor of origin/master, no PR |
| `camera-doc-347-pr` | merged into master | ancestor of origin/master; PR 479 merged |
| `camera-lib-347` | merged into master | ancestor of origin/master; PR 513 merged |
| `camvid-fps-347` | merged into master | ancestor of origin/master; PR 448 merged |
| `cfi-gate-364` | merged into master | ancestor of origin/master; PR 458 merged |
| `cfi1-docs-364` | merged into master | ancestor of origin/master; PR 531 merged |
| `charge-check-302` | merged into master | ancestor of origin/master; PR 444 merged |
| `charge-check-cases-302` | merged into master | ancestor of origin/master; PR 517 merged |
| `charge-inconclusive-302` | merged into master | ancestor of origin/master; PR 489 merged |
| `charge-reasons-302` | merged into master | ancestor of origin/master; PR 471 merged |
| `check-keystore-293` | merged into master | ancestor of origin/master; PR 455 merged |
| `combo-1222` | its one unmerged commit d526c1e (LED, lights HAL) is on master as PR 381 (`lights-236`), later rewritten for one white LED | `git show d526c1e` vs master `docs/mainline/LIGHTS.md` (differs only by later edits); queue row `combo-1222` |
| `d1b-checklist-281` | merged into master | ancestor of origin/master; PR 459 merged |
| `dataenc-87` | merged into master | ancestor of origin/master; PR 463 merged |
| `deepsleep-plan-232` | merged into master | ancestor of origin/master; PR 492 merged |
| `diffconfig-74-363` | merged into master | ancestor of origin/master; PR 449 merged |
| `doc-gaps-87` | merged into master | ancestor of origin/master; PR 504 merged |
| `docs-74-verify-363` | merged into master | ancestor of origin/master; PR 438 merged |
| `doze-check-256` | merged into master | ancestor of origin/master; PR 462 merged |
| `doze-doc-256` | merged into master | ancestor of origin/master; PR 507 merged |
| `doze-silent-256` | merged into master | ancestor of origin/master; PR 468 merged |
| `dtbs-74-363` | merged into master | ancestor of origin/master; PR 441 merged |
| `emergency-check-295` | merged into master | ancestor of origin/master; PR 525 merged |
| `enforcing-default-231` | every commit is on master under other hashes | `git cherry`: all 3 '-' (patch-ids on master) |
| `enforcing-table-231` | merged into master | ancestor of origin/master; PR 518 merged |
| `h234-diag-ram-234` | merged into master | ancestor of origin/master; PR 490 merged |
| `hardening-compile-364` | merged into master | ancestor of origin/master; PR 470 merged |
| `hardening-next-364` | merged into master | ancestor of origin/master; PR 496 merged |
| `hardening-parse-364` | merged into master | ancestor of origin/master; PR 506 merged |
| `ipa-ssr-328` | its commits 107575a, 68ad93a are on master (PR 530); e9d119b MODEM.md tree is master's 8fd2404 | `git cherry`: 3 '-', the 1 '+' matches master 8fd2404 by subject |
| `ipa-ssr-328-rebased` | merged into master | ancestor of origin/master; PR 530 merged |
| `kernel-74-363` | every commit is on master under other hashes | `git cherry`: all 2 '-' (patch-ids on master) |
| `kernel74-docs-363` | merged into master | ancestor of origin/master; PR 533 merged |
| `keystore-293-pr` | merged into master | ancestor of origin/master; PR 464 merged |
| `keystore-feature-293` | every commit is on master under other hashes | `git cherry`: all 2 '-' (patch-ids on master) |
| `km-rot-230` | merged into master | ancestor of origin/master; PR 454 merged |
| `km-vts-230` | merged into master | ancestor of origin/master; PR 450 merged |
| `km-vts-expect-230` | merged into master | ancestor of origin/master; PR 456 merged |
| `libcamera-0042-347` | merged into master | ancestor of origin/master; PR 532 merged |
| `lint-87` | merged into master | ancestor of origin/master; PR 440 merged |
| `merge-p1222e` | merged into master | ancestor of origin/master; PR 437 merged |
| `merge-queue` | older 407-line queue, replaced by this file | its 5 commits are MERGE-QUEUE drafts and a branch-delete proposal; superseded by PRs 488, 501, 516 |
| `merge-queue-1222b` | merged into master | ancestor of origin/master; PR 488 merged |
| `merge-queue-1222c` | merged into master | ancestor of origin/master; PR 501 merged |
| `merge-queue-1222d` | merged into master | ancestor of origin/master; PR 516 merged |
| `mic-224` | its 4 patch commits are master's 0085-0093 (mic-test.sh via PR 486) | `git ls-tree origin/master` lists 0085-0093 and `mic-test.sh`; PR 486 |
| `mic-test-224` | merged into master | ancestor of origin/master; PR 486 merged |
| `move74-gaps-363` | merged into master | ancestor of origin/master; PR 476 merged |
| `move74-p1223d-363` | merged into master | ancestor of origin/master; PR 515 merged |
| `move74-recheck-363` | merged into master | ancestor of origin/master; PR 527 merged |
| `move74-result-363` | merged into master | ancestor of origin/master; PR 523 merged |
| `nfc-fwdl-235` | merged into master | ancestor of origin/master; PR 442 merged |
| `nfc-hal-235` | every commit is on master under other hashes | `git cherry`: all 5 '-' (patch-ids on master) |
| `nfc-tag-check-235` | merged into master | ancestor of origin/master; PR 499 merged |
| `p1222e-owner` | merged into master | ancestor of origin/master; PR 436 merged |
| `p1222e-product` | merged into master | ancestor of origin/master, no PR |
| `p1223e-8400-232` | merged into master | ancestor of origin/master; PR 524 merged |
| `p1223e-check-232` | merged into master | ancestor of origin/master; PR 498 merged |
| `p1223e-consistency-232` | merged into master | ancestor of origin/master; PR 505 merged |
| `p1223f-plan-87` | merged into master | ancestor of origin/master; PR 514 merged |
| `pdc-go-240` | merged into master | ancestor of origin/master; PR 472 merged |
| `prox-test-268` | merged into master | ancestor of origin/master, no PR |
| `qg-firstmin-302` | merged into master | ancestor of origin/master; PR 485 merged |
| `qg-firstmin-302-impl` | merged into master | ancestor of origin/master; PR 487 merged |
| `qg-host-test-302` | merged into master | ancestor of origin/master; PR 495 merged |
| `qg-latch-302` | merged into master | ancestor of origin/master; PR 512 merged |
| `qg-warm-302` | every commit is on master under other hashes | `git cherry`: all 5 '-' (patch-ids on master) |
| `radio-1222-pin` | a downgrade of the qcom-open-daemons pin, no-op | #360 c14315; master moved on to radio-1223-pin (PR 453) |
| `radio-1223-pin` | merged into master | ancestor of origin/master; PR 453 merged |
| `recorder-app-238` | merged into master | ancestor of origin/master; PR 528 merged |
| `repack-timeout-232` | merged into master | ancestor of origin/master; PR 522 merged |
| `return-wipe-check-215` | merged into master | ancestor of origin/master; PR 469 merged |
| `ril-grep-alias2-360` | merged into master | ancestor of origin/master; PR 439 merged |
| `ril-unsupported-360` | merged into master | ancestor of origin/master; PR 491 merged |
| `rilgrep-incomplete-360` | merged into master | ancestor of origin/master; PR 465 merged |
| `sd-367` | every commit is on master under other hashes | `git cherry`: all 2 '-' (patch-ids on master) |
| `sd-ro-367` | merged into master | ancestor of origin/master, no PR |
| `sd-write-367` | merged into master | ancestor of origin/master; PR 473 merged |
| `selinux-enforce-231` | merged into master | ancestor of origin/master; PR 467 merged |
| `selinux-p1223c-231` | merged into master | ancestor of origin/master; PR 494 merged |
| `sensors-hal-225` | the one sepolicy rule is dead | #225 c14250 |
| `sepolicy-avc-231` | merged into master | ancestor of origin/master, no PR |
| `sepolicy-hostcheck-231` | merged into master | ancestor of origin/master; PR 447 merged |
| `sim-swap-check-251` | merged into master | ancestor of origin/master; PR 519 merged |
| `sleep-silent-334` | merged into master | ancestor of origin/master; PR 475 merged |
| `spk-fw-366` | merged into master | ancestor of origin/master, no PR |
| `spk-prot-366` | every commit is on master under other hashes | `git cherry`: all 6 '-' (patch-ids on master) |
| `spkprot-play-check-366` | merged into master | ancestor of origin/master; PR 520 merged |
| `ssr-328` | 0176 is master's 0175 (same added lines); its 0175 was dropped on purpose | diff of added lines cbf4db7 vs master `0175-...recover-cleanly...` empty; MODEM.md, #328 |
| `ssr-check-328` | merged into master | ancestor of origin/master; PR 497 merged |
| `ssr-doc-328` | merged into master | ancestor of origin/master; PR 502 merged |
| `ssr-reconcile-328` | merged into master | ancestor of origin/master; PR 477 merged |
| `superseded-check-87` | merged into master | ancestor of origin/master; PR 480 merged |
| `test-lib-87` | merged into master | ancestor of origin/master, no PR |
| `usb-254` | its one commit ca969e0 (UsbService, MTP fallback) is on master in later form | master has `doha_usb_bind.sh`, `device.mk` entry; re-checked #254 c14314 |
| `usb-host-check-254` | merged into master | ancestor of origin/master; PR 521 merged |
| `usb-tether-254` | merged into master | ancestor of origin/master, no PR |
| `vbstate-230` | merged into master | ancestor of origin/master, no PR |
| `video-fps-347` | merged into master | ancestor of origin/master; PR 493 merged |
| `video-long-238` | every commit is on master under other hashes | `git cherry`: all 2 '-' (patch-ids on master) |
| `video-long-opts-238` | merged into master | ancestor of origin/master; PR 500 merged |
| `video-solo-238` | merged into master | ancestor of origin/master; PR 446 merged |
| `video-winmode-238` | merged into master | ancestor of origin/master; PR 483 merged |
| `voice-route-268` | merged into master | ancestor of origin/master; PR 457 merged |
| `wifi-selftest-87` | merged into master | ancestor of origin/master; PR 511 merged |
| `worklist-1222-360` | merged into master | ancestor of origin/master; PR 443 merged |
| `wow-dbg-256` | 0212/0213 are on master; only d376159 (debug_mask gating text) differs | cherry: 6 '-', 1 '+'; the '+' is a wording change of WIFI.md and the two patches; PR 484 and master carry 0212/0213; queue row `wow-dbg-256` (check d376159 first if the wording matters) |
| `wow-scripts-256` | merged into master | ancestor of origin/master; PR 484 merged |

123 safe branches.

## Newly deletable since 2026-12-24 (backlog 1053; proposal, nothing deleted)

The five branches below are ancestors of `origin/master` now (their PRs merged
2026-12-24, checked with `fj api` and `git branch -r --merged origin/master`);
their rows are gone from the table below (removed 2026-12-24):
`data-no-sim-guard-229` (PR 326), `himax-237-pr` (PR 474), `himax-check-237`
(PR 431), `install-set-257` (PR 461), `slot-helper-design-252` (PR 460).
`git cherry origin/master origin/<b>` shows every commit already on master (no
`+`) for two more: `camera-modeb-347` (7 of 7) and `himax-237` (3 of 3); the
rows below say otherwise, so check by hand before deleting. `recorder-apk-238`
is already gone from the remote. `p1222d-product` stays (script default, see its
row). `git branch -r --no-merged origin/master` lists 58 branches today, not counting the two refill branches of PRs 963 and 965 (59 when
the item was written).

## Branches NOT safe to delete (unmerged work)

| branch | why |
|---|---|
| `camera-ccm-239` | 3 commits, inconclusive test |
| `camera-modeb-347` | 7 commits, 1 of 6 new, needs hardware test |
| `capture2-347` | 2 commits, camera-raw tables, Forgejo only |
| `deepsleep-232` | 4 commits, patches 0178-0183, p1223e still not run as of 2026-12-23 (`~/doha/mainline/logs/` has only p1223e-{kconfig,kernel,w1}.log; no run dir; #232 c14435, c14741) |
| `himax-237` | 1 unmerged commit, Himax loan-phone test |
| `int-p1221v` | cumulative integration pin. Audit 2026-12-22, unmerged: none. 85c2be8/73a2fa6 (CPU colour matrix, CAMERA.md) are superseded by PR 341 (reworked 0035/0036, `ccm-239b`) and also sit on `camera-ccm-239`; 7a521ab is pins.txt only. Retire OK once the image is no longer referenced |
| `int-p1221w` | cumulative integration pin. Audit 2026-12-22, unmerged: none (same three commits as p1221v: colour matrix superseded by PR 341, pins.txt). Retire OK once the image is no longer referenced |
| `int-p1221x` | cumulative integration pin. Audit 2026-12-22, unmerged: none (p1221v's commits plus 2569551, a CAMERA.md/VIDEO.md renumber that master's 6.1.5 has overtaken). Retire OK once the image is no longer referenced |
| `int-p1221y` | cumulative integration pin. Audit 2026-12-22, unmerged: no work of its own. 1cacc74 (0034, 6 buffers) is on master (PR 325); 63e5a1f is the SIM approval app (#306), the same patch as `sim-dialog-306`; 1da64b3 (NEON colour matrix) is the same patch as `camera-ccm-239`. Retire OK once the image is no longer referenced, if `camera-ccm-239` stays |
| `int-p1221z` | cumulative integration pin. Audit 2026-12-22, unmerged: the SIM approval app (#306) commits 63e5a1f, 176f568 are `sim-dialog-306` patches; 8dda302 is only a result note in ANDROID-USERSPACE.md/CAMERA.md (p1221z result, no PR). Retire OK once the image is no longer referenced |
| `int-p1222a` | cumulative integration pin. Audit 2026-12-22, unmerged: the five #306 SIM approval commits (63e5a1f, 176f568, 79b6185, 41658b8 are the same patches as `sim-dialog-306`; 8dda302 a result note only, no PR). Retire OK once the image is no longer referenced |
| `int-p1222b` | cumulative integration pin. Audit 2026-12-22, unmerged: 4000ce2, 3fe9866, 49e1e17 (#229 drop per-SIM consent) are the same patches as `data-no-sim-guard-229` (PR 326 merged 2026-12-24). Retire OK once the image is no longer referenced, if that branch stays |
| `p1223b-product` | test pin of an earlier image. Audit 2026-12-22, unmerged: none (its one '+', 628b1fe, the hardware_keystore feature file #293, is in master's device.mk). Retire OK once the image is no longer referenced |
| `p1223c-product` | test pin of an earlier image. Audit 2026-12-22, unmerged: none (same 628b1fe, keystore feature file, on master). Retire OK once the image is no longer referenced |
| `p1223d-product` | test pin of the p1223d image. Audit 2026-12-22, unmerged: none (107575a, 68ad93a, e9d119b are 0222 and MODEM.md, on master via PR 530). Retire OK once the image is no longer referenced; P1223F.md still names it |
| `p1223f-product` | test pin (not the master build). Audit 2026-12-22, unmerged: none (same 107575a, 68ad93a, e9d119b, on master via PR 530). Retire OK once the image is no longer referenced; P1223F.md and SELINUX-ENFORCING.md still name it |
| `pack-257` | 1 commit, superseded by pack-257b but unmerged |
| `pack-257b` | 8 commits, scope question to owner |
| `recorder-apk-238` | merged as PR 534; safe to delete once this list is updated |
| `p1222d-product` | keep: default reference of `mainline/kernel/move-74-verify.sh` (REF=origin/p1222d-product) and KERNEL-74-MOVE.md; an ancestor of master, so no work is at stake, but deleting it breaks the script default |
| `sim-dialog-306` | 4 commits, obsolete now: PR 326 merged 2026-12-24 (#229 dropped the per-SIM consent); not yet deleted |
| `tzmem-exp-258` | 2 commits, DEBUG experiment, never merge |

26 branches kept.

Test-pin audit (2026-12-22, #87): none of the eleven test-pin branches above holds work that is not on master or on a named branch. Docs that still reference them, so the names must keep resolving until those docs change: `p1223b-product` (BRANCH-AUDIT, KERNEL-74-MOVE, MODEM, SELINUX-ENFORCING), `p1223c-product` (BRANCH-AUDIT, KERNEL-74-MOVE, SELINUX-ENFORCING), `p1223d-product` and `p1223f-product` (P1223F; `p1223f-product` also SELINUX-ENFORCING), `int-p1221v/w/x/y` (BRANCH-AUDIT), `int-p1221z` and `int-p1222a` (BRANCH-AUDIT, SELINUX-ENFORCING), `int-p1222b` (BRANCH-AUDIT).
