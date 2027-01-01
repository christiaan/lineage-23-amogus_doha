# checkpatch ledger for the newest kernel patches

Ticket #232, recorded under #258. Owner decision (#258, 2026-12-22): no
upstream prep until it is reopened, so this file only records what
`checkpatch.pl` says; it fixes nothing except the one commit-body re-wrap
below.

Command, run on an export of `origin/master` (`git archive`; not from a
checkout inside a tree whose path looks like a patch, which gives false
"trailing whitespace" errors), with the kernel tree's own script:

    perl ~/android/doha-kernel/scripts/checkpatch.pl --strict --no-tree <patch>

Scope: the 24 newest patches of `mainline/patches/` (0221-0243 and 0250) and
the drafts in `mainline/patches-draft/` (0244-0249 and 0251-0253; 0251 and 0252 are in
`mainline/patches/` now). Rows
0248-0253 were added 2026-12-24 (backlog 1060) from a `git archive` of
`origin/master` (5c25747b), with the script of
`~/android/doha-mainline-kernel-p1227k`. 0226 (PR 672), 0238 (PR 675) and 0243 (PR 902) merged 2026-12-24 and are on
master now, but their rows still come from `git archive` of the PR branches
(heads 75e92d9e, 07de8147, d80903cc), not from master: re-check them against
master. The drafts 0244-0247 were only renamed (PR 904), not
changed, so their rows stand. State of 2026-12-24. Counts are checkpatch messages per class:
"signature form" is the pair "Non-standard signature: Co-Authored-By:" plus
"'Co-authored-by:' is the preferred form" (2 per patch with the trailer);
"other" is listed under the table.

| patch | dir | missing SoB | signature form | body over 75 cols | unknown commit id | diff line over 100 cols | other |
|---|---|---|---|---|---|---|---|
| 0221 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0222 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0223 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0224 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0225 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0226 | patches (PR 672, merged; branch archive) | 1 | 2 | 0 | 0 | 0 | 0 |
| 0227 | patches | 1 | 0 | 0 | 0 | 0 | 0 |
| 0228 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0229 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0230 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0231 | patches | 1 | 0 | 0 | 0 | 0 | 0 |
| 0232 | patches | 1 | 2 | 0 | 0 | 0 | 1 |
| 0233 | patches | 1 | 2 | 0 | 0 | 0 | 1 |
| 0234 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0235 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0236 | patches | 1 | 0 | 0 | 0 | 0 | 0 |
| 0237 | patches | 1 | 2 | 0 | 0 | 0 | 0 |
| 0238 | patches (PR 675, merged; branch archive) | 0 | 0 | 0 | 0 | 0 | 0 |
| 0239 | patches | 0 | 0 | 0 | 1 | 0 | 0 |
| 0240 | patches | 1 | 0 | 0 | 0 | 0 | 0 |
| 0241 | patches | 0 | 0 | 0 | 0 | 0 | 0 |
| 0242 | patches | 0 | 0 | 0 | 0 | 0 | 0 |
| 0243 | patches (PR 902, merged; branch archive) | 0 | 2 | 0 | 0 | 0 | 4 |
| 0244 | draft | 1 | 0 | 0 | 0 | 0 | 0 |
| 0245 | draft | 1 | 0 | 0 | 0 | 0 | 1 |
| 0246 | draft | 1 | 0 | 0 | 0 | 0 | 0 |
| 0247 | draft | 1 | 0 | 0 | 0 | 0 | 0 |
| 0248 | draft | 1 | 0 | 0 | 0 | 0 | 0 |
| 0249 | draft | 1 | 0 | 0 | 0 | 0 | 0 |
| 0250 | patches | 1 | 0 | 0 | 0 | 0 | 0 |
| 0251 | patches | 1 | 0 | 0 | 0 | 0 | 2 |
| 0252 | patches | 1 | 2 | 0 | 0 | 0 | 2 |
| 0253 | draft | 1 | 0 | 1 | 0 | 0 | 0 |

Other: 0243 four times "networking block comments don't use an empty /*
line" (the comment style of `drivers/net/wireless`, a real finding, not
fixed here). 0232 and 0233 "added, moved or deleted file(s), does MAINTAINERS need
updating?" (new binding files); 0245 "DT binding docs and includes should be
a separate patch". 0251 and 0252 each have the MAINTAINERS and the "DT binding
docs and includes should be a separate patch" warning (new driver, binding and
DTS in one patch). 0253 has one body line over 75 columns (the debug-switch
description), not re-wrapped here. 0239 warns about commit id
`0c3ae641a27a` in the body (not found in the kernel tree
checked, "maybe rebased or not pulled"). 0241 had one 75-column warning in
its body; it was re-wrapped in the PR that added this file (the line
"0.1 V plus what one 5 s check lets in ..."), and now has 0 messages. The
re-wrap is body-only: `git patch-id --stable` is the same before and after
(`bed598603188bfb8b930fbb3ea898563a509aee9`). 0242 is clean.

## Rule

- Missing Signed-off-by and `Co-Authored-By:` (signature form) are expected
  and left to the owner: the patches are written by Claude for the owner,
  who adds the sign-off when (if) they go upstream.
- Everything else (body width, unknown commit id, long lines, MAINTAINERS,
  binding/DTS split) is a real finding. A new patch should have none of
  them; fix it in its own PR, and re-wrap a body only when `git patch-id
  --stable` stays the same.
- Update this table when new patches land; do not rewrite old rows.
