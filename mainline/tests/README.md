# mainline/tests

Host-side tests of `mainline/` (doha_android#87). They need no phone: a shim
`adb`/`fastboot` fails any test that reaches a device.

## run-host-tests.sh

    bash mainline/tests/run-host-tests.sh            # everything
    ONLY=regex bash mainline/tests/run-host-tests.sh # tests whose name matches
    TIMEOUT=600 ...                                  # per-test timeout (default 300 s)

- `LIST=1` prints the test names (one per line, `ONLY=` applied) and runs
  nothing; see "Which tests exist" below.
- Runtime: the full run takes about 26 minutes and has no total bound; the
  longest tests are discharge-run (~155 s), nfc-tag-check (~100 s),
  eas-ab-365 (~70 s), call-audio-selftest (~67 s) and video-long-238 (~61 s).
- Use an outer `timeout` of at least 2400 s, e.g. `timeout 2400 bash ...`.
  On a heavily loaded machine (load average ~50) one run took 2965 s, so use
  3600 s there.
- One PASS/FAIL/SKIP line per test, then `total: P PASS, F FAIL, S SKIP in T s`.
- Exit codes: 0 = the run completed and F = 0; 1 = at least one FAIL;
  3 = stopped early by TERM/INT/HUP (e.g. the outer timeout). A stopped run
  prints `INCOMPLETE: stopped after N of about M tests ...` and no `total:`
  line. A caller must treat a missing `total:` line as a failed run, and must
  not only grep for FAIL.
- Halves: `ONLY='^[a-m]'` then `ONLY='^[^a-m]'` (regex on test names) split the
  run in two shorter ones; run them one after the other.
- On a `git archive` export (no `.git`) the tests that need a checkout print
  `SKIP:` and are counted as SKIP.

## Which tests exist

The runner's own entry table is the only list (a copy here would drift):

    LIST=1 bash mainline/tests/run-host-tests.sh                 # all names, exit 0
    ONLY='^ssc-core' bash mainline/tests/run-host-tests.sh       # run a subset (regex on names)

`LIST` is on when set to anything non-empty. The list follows the same
branches as a run: on a desk without a tool (gcc, python3, docker) or checkout,
some tests appear as their SKIP name and a few not at all, so compare lists
only between machines with the same tools. List mode skips the coverage check.

Adding a selftest:
- Give the script a `selftest)` case label (a `--selftest` or `selftest` argument).
- Add a `t NAME bash "$A/script.sh" selftest` line to `run-host-tests.sh`; the
  coverage check at its end fails the run for a script with the label and no line.
- If it cannot run on a desk, add a line with the reason to `selftest-allow.txt`
  (and an `s NAME REASON` line in the runner so it is listed).

sepolicy-hostcheck (#231): the runner runs `sepolicy-hostcheck.sh` when it finds
`checkpolicy` (env `CHECKPOLICY=`, then `PATH`, then
`$CHECKPOLICY_CACHE/bin/checkpolicy`, default `~/android/doha-selinux-host`), `m4`
and system/sepolicy (`SEPOLICY=`, default in the 24.0 tree); otherwise it prints
SKIP with the reason. Build the cache once (about 5 s with 8+ cores, source read-only
from `SELINUX_SRC=`, default `~/android/doha-24.0/external/selinux`):
`bash mainline/tests/build-checkpolicy.sh ~/android/doha-selinux-host`. It is a no-op
while the binary is newer than the source. Its refusals are tested by the runner
line `build-checkpolicy-selftest`.
