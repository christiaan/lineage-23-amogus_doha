# Remote branch audit, 2026-12-24 (#87, backlog 957)

Desk audit of `origin/*` after `git fetch --prune`, against origin/master 8d990de7.
Nothing was deleted; the deletion list is a proposal only
(`~/doha/mainline/m5-orchestration/research/branch-delete-proposal.txt`, not run).

Classes (527 remote branches, origin/HEAD excluded; the 12-22 audit had 43 unmerged, the backlog’s 486 figure does not match this fetch):

| class | count | note |
|---|---|---|
| fully merged into origin/master | 468 | none has an open PR; proposal list |
| unmerged, open PR | 11 | keep (PRs 914, 911, 902, 900, 896, 729, 675, 672, 474, 431, 326) |
| unmerged, closed PR | 2 | one PR merged (branch tip not an ancestor of master), one closed unmerged |
| unmerged, no PR | 46 | owner decides; list below |

Fully merged branches whose name also appears in BACKLOG.md (mostly in DONE rows) are commented out in the proposal file; check them by hand.

### Unmerged, closed PR

| branch | ahead | PR |
|---|---|---|
| `deepsleep-mpm-marker-232` | 6 | #705 merged |
| `docs-v74-base-87` | 2 | #582 |

### Unmerged, no PR

| branch | ahead | newest commit | subject |
|---|---|---|---|
| `bt-sco-233` | 3 | 2026-12-22 | btsnoop-sco-check: datalink 2001, 1001 reports UNKNOWN, truncation warn, multiple setup... |
| `calfail2-366` | 2 | 2026-12-22 | spk-prot: write CAL_* as big-endian bytes, trust the read-back, log via kmsg_debug (Ref... |
| `calfail-366` | 1 | 2026-12-22 | spk-prot: wait for the async firmware load before writing CAL_*, log to kmsg too (Refs ... |
| `camera-ccm-239` | 4 | 2026-12-22 | Mainline camera: host test that the NEON colour matrix equals the scalar one (#239) |
| `camera-modeb-347` | 7 | 2026-12-22 | libcamera pin: backport gen-formats multi-header support (patch 0042) |
| `capture2-347` | 3 | 2026-12-21 | Rear camera capture 2 (#347): second sensor mode (1920x1080) and actuator moves |
| `combo-1222` | 16 | 2026-12-22 | Merge remote-tracking branch 'origin/usb-tether-254' into combo-1222 |
| `data-no-sim-guard-229-rebased` | 6 | 2026-12-23 | Merge master into data-no-sim-guard-229, take master's qcom-open-daemons pin |
| `deepsleep-232` | 7 | 2026-12-23 | Merge pull request 'deepsleep-check.sh: stage A MPM and CPU PM checks that hold on this... |
| `deepsleep-232-rebased` | 4 | 2026-12-22 | mainline: rename the sm6125 system sleep idle state node to domain-sleep |
| `enforcing-default-231` | 3 | 2026-12-22 | Docs: section 24 opening still said permissive is the default (#231) |
| `himax-237` | 3 | 2026-12-22 | HIMAX-TEST-PLAN: panel init compared with downstream, minute-by-minute loan checklist (... |
| `install-set-257-minors` | 4 | 2026-12-23 | install-set.sh: warn when the set has no MANIFEST, selftest the case (Refs #257) |
| `int-p1221v` | 6 | 2026-12-18 | Mainline: integration pin for p1221v (camera colour matrix #239, SIM approval #306, eme... |
| `int-p1221w` | 7 | 2026-12-18 | Merge remote-tracking branch 'origin/gpu-isp-317' into int-p1221w |
| `int-p1221x` | 9 | 2026-12-18 | Docs: renumber the drop-period section of CAMERA.md to 6.1.5 |
| `int-p1221y` | 9 | 2026-12-18 | Camera: 6 internal buffers in the simple pipeline (0034, #239) |
| `int-p1221z` | 4 | 2026-12-18 | Mainline: p1221z result: crash fix holds, but the sim-approval app runs in platform_app... |
| `int-p1222a` | 8 | 2026-12-18 | Merge branch 'sim-dialog-306' into int-p1222a |
| `int-p1222b` | 5 | 2026-12-18 | Merge branch 'data-no-sim-guard-229' into int-p1222b |
| `ipa-ssr-328` | 4 | 2026-12-22 | MODEM.md: compile and locking review of 0222 (backlog 133); 0222 gets the mutex comment... |
| `kernel-74-363` | 2 | 2026-12-22 | Docs: note that 0129-0134 are upstream, fix the patch count |
| `keystore-feature-293` | 2 | 2026-12-22 | docs/mainline: record that hardware_keystore version 500 matches KeyMint V5 (#293) |
| `merge-queue` | 5 | 2026-12-22 | MERGE-QUEUE: state after the 2026-12-22 merges, new branches, duplicate check, apply-ch... |
| `mic-224` | 4 | 2026-12-14 | Mainline mic: SoundWire port params from downstream, mic test script (#224) |
| `nfc-hal-235` | 6 | 2026-12-22 | 0214: drop the stale first copy of the patch; the file held two mbox messages so git am... |
| `p1223b-product` | 7 | 2026-12-22 | Merge aw8695-order-234 into p1223b-product (Refs #87) |
| `p1223c-product` | 9 | 2026-12-22 | Merge remote-tracking branch 'origin/calfail2-366' into p1223c-product |
| `p1223d-product` | 7 | 2026-12-22 | Merge remote-tracking branch 'origin/qg-firstmin-302-impl' into p1223d-product |
| `p1223e2-232` | 14 | 2026-12-23 | mainline: patch 0239, fix sm6125 pinctrl SDC/UFS reset offsets (Refs #232) |
| `p1223f-product` | 6 | 2026-12-22 | Merge ipa-ssr-328 into p1223f-product: take its 0222 (comment-only refresh), keep both ... |
| `p1223h-product` | 7 | 2026-12-22 | Merge remote-tracking branch 'origin/move74-drop-363' into p1223h-product |
| `p1223i-product` | 10 | 2026-12-22 | Merge remote-tracking branch 'origin/qod-pin-main-87' into p1223i-product |
| `pack-257` | 1 | 2026-12-21 | Mainline packaging: image-set assembler and slot-B install scripts (#257) |
| `pack-257b` | 8 | 2026-12-22 | install.sh, return-to-lineage.sh: require product doha, pick the device explicitly (Ref... |
| `qg-warm-302` | 5 | 2026-12-22 | Host test of the cc_saved write handler and saved-level check of 0215 |
| `radio-1222-pin` | 2 | 2026-12-22 | mainline: move the qcom-open-daemons pin to a5b7f1d (Refs #360 #87) |
| `sd-367` | 2 | 2026-12-22 | sepolicy: label the SD slot by its controller path, not mmc1 (#367) |
| `sensors-hal-225` | 1 | 2026-12-15 | Sensors HAL sepolicy: allow the memfd fd and tmpfs file from system_server (#225) |
| `sim-dialog-306` | 4 | 2026-12-18 | DohaSimApproval: drop mlstrustedsubject from the app's domain (#306) |
| `spk-prot-366` | 6 | 2026-12-22 | spk-prot: create persist's mount point at post-fs, let the domain read /proc/mounts (#366) |
| `ssr-328` | 2 | 2026-12-19 | Mainline #328: patch 0176, ath10k Wi-Fi on works after an SSR taken with Wi-Fi off |
| `tzmem-exp-258` | 2 | 2026-12-22 | Warn against applying debug patch 9001 in the shared kernel checkout |
| `usb-254` | 6 | 2026-12-15 | Docs: #254 p1215b USB analysis, changes and test order |
| `video-long-238` | 2 | 2026-12-22 | video-long-238: gap limit 120 ms, Aperture-lost-camera check, lifecycle finding |
| `wow-dbg-256` | 7 | 2026-12-22 | mainline: wow-packet-decode fixtures, one-line summary and unittest runner (#256) |
