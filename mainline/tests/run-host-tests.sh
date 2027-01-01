#!/bin/bash
# Every host selftest of mainline/ (doha_android#87), one PASS/FAIL/SKIP line
# each, a total line, exit 1 if any FAIL. Desk only: needs no phone.
#   bash mainline/tests/run-host-tests.sh        (run from anywhere)
#   TIMEOUT=600 ...                              per-test timeout, seconds (default 300; TERM, then KILL 10 s later,
#                                                so a test that traps or ignores TERM cannot stall the run)
#   ONLY=regex ...                               run only tests whose name matches
#   LIST=1 ...                                   print the test names (with ONLY= applied), one per line, run nothing
# Runtime: the full run takes about 26 minutes and has no total bound (the
# per-test TIMEOUT only bounds one test). Wrap it in an outer `timeout` of at
# least 2400 s. Killed by TERM/INT/HUP (e.g. by that timeout) it prints
# `INCOMPLETE: stopped after N of M tests` and exits 3, never 0. Exit codes:
# 0 all ran and no FAIL; 1 a FAIL; 3 stopped before the end. A caller should
# look for the `total:` line, not only for FAIL. To run halves: ONLY='^[a-m]'
# and ONLY='^[^a-m]' (regex on test names).
# Phone safety: a shim `adb` and `fastboot` come first on PATH and fail with a
# marker. A selftest that brings its own fake adb/fastboot puts it in front of
# the shim; one that reaches the shim is reported as FAIL "reached a real
# adb/fastboot". So no test here can talk to a device.
# Not run (listed at the end, with the reason): tests that need the Android
# tree, an image dir, a kernel build, a clip or a phone.
d=$(cd "$(dirname "$0")" && pwd)
A=$d/../android K=$d/../kernel
TIMEOUT=${TIMEOUT:-300}
w=$(mktemp -d "${TMPDIR:-/tmp}/host-tests.XXXXXX") || exit 1
trap 'rm -rf "$w"' EXIT
mkdir "$w/shim" "$w/log"
for c in adb fastboot; do
	printf '#!/bin/sh\necho "$0 $*" >> "%s/phone-touched"\necho "real %s refused by run-host-tests.sh" >&2\nexit 99\n' "$w" $c > "$w/shim/$c"
	chmod +x "$w/shim/$c"
done
export PATH=$w/shim:$PATH
pass=0 fail=0 skip=0 start=$(date +%s)
# count the tests this run will do (a `t`/`s` line), for the INCOMPLETE line
M=$(grep -cE '^[[:space:]]*(if need [a-z0-9]+; then )?t [^ ]+ ' "$d/run-host-tests.sh" 2> /dev/null || echo '?')
done_n=0
stopped() {
	[ -z "${cp:-}" ] || kill "$cp" 2> /dev/null
	echo "INCOMPLETE: stopped after $done_n of about $M tests (signal $1); $pass PASS, $fail FAIL, $skip SKIP in $(( $(date +%s) - start )) s"
	exit 3
}
trap 'stopped TERM' TERM
trap 'stopped INT' INT
trap 'stopped HUP' HUP

# t NAME CMD...: run one test with a timeout
t() {
	local n=$1 rc=0 t0; shift
	[ -z "${ONLY:-}" ] || [[ $n =~ $ONLY ]] || return 0
	[ -z "${LIST:-}" ] || { echo "$n"; return 0; }
	t0=$(date +%s); rm -f "$w/phone-touched"
	# background + wait, so a signal reaches the trap at once, not after the test
	timeout -k 10 "$TIMEOUT" "$@" > "$w/log/${n////_}" 2>&1 < /dev/null & cp=$!
	wait $cp || rc=$?
	done_n=$((done_n+1))
	if [ -e "$w/phone-touched" ]; then
		# a test may probe adb on purpose, expecting a refusal: only a fake is fine
		echo "FAIL $n (reached a real adb/fastboot: $(head -1 "$w/phone-touched"))"; fail=$((fail+1))
	elif [ $rc = 0 ] && grep -q '^SKIP:' "$w/log/${n////_}"; then
		echo "SKIP $n ($(grep -m1 '^SKIP:' "$w/log/${n////_}" | cut -c7-))"; skip=$((skip+1))
	elif [ $rc = 0 ]; then echo "PASS $n ($(( $(date +%s) - t0 )) s)"; pass=$((pass+1))
	else
		echo "FAIL $n (exit $rc$([ $rc = 124 ] || [ $rc = 137 ] && echo ', timeout'))"; fail=$((fail+1))
		{ grep -E 'FAIL|[1-9][0-9]* failed' "$w/log/${n////_}" | head -8; tail -3 "$w/log/${n////_}"; } | sed 's/^/     | /'
	fi
}
# s NAME REASON: not run
s() { [ -z "${ONLY:-}" ] || [[ $1 =~ $ONLY ]] || return 0; [ -z "${LIST:-}" ] || { echo "$1"; return 0; }; echo "SKIP $1 ($2)"; skip=$((skip+1)); }
need() { command -v "$1" > /dev/null 2>&1; }

# --- C, built here (needs gcc) ---
if need gcc; then
	t qg-saved-level-test bash -c "gcc -std=gnu11 -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all '$d/qg-saved-level-test.c' -o '$w/qg' && '$w/qg'"
else s qg-saved-level-test "no gcc"; fi
if need gcc; then
	t pmi632-pause-test bash -c "bash '$d/pmi632-pause-drift.sh' && gcc -std=gnu11 -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all '$d/pmi632-pause-test.c' -o '$w/pp' && '$w/pp'"
else s pmi632-pause-test "no gcc"; fi
# The wall charger limits of patch 0275 (#302): never above 500 mA on a PC port
if need gcc; then t pmi632-wall-test bash "$d/pmi632-wall-test.sh"
else s pmi632-wall-test "no gcc"; fi
# Battery level and capacity learning, patches 0291-0293 (#302)
if need gcc; then t pmi632-learn-test bash "$d/pmi632-learn-test.sh"
else s pmi632-learn-test "no gcc"; fi
# The front camera's firmware file: the driver of 0158/0159 with s5k2x5-fw.py (#87)
if need gcc && need python3; then t s5k2x5-fw-test bash "$d/s5k2x5-fw-test.sh"
else s s5k2x5-fw-test "no gcc or python3"; fi
if need gcc; then t swr-link-test bash "$d/swr-link-test.sh"
else s swr-link-test "no gcc"; fi
# mbn_fallback (#240): one modem profile switch per boot, never in a call
if need gcc; then t mbn-fallback-test bash "$d/mbn-fallback-test.sh"
else s mbn-fallback-test "no gcc"; fi
# The Gatekeeper HAL's child process (#130): a hang there never holds up a PIN check
if need g++; then t gatekeeper-tz-child-test bash "$d/gatekeeper-tz-child-test.sh"
else s gatekeeper-tz-child-test "no g++"; fi
if need g++; then
	t ssc-core-test bash -c "g++ -std=c++17 -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all -I'$A/sensors' -I'$d/../sensors' '$A/sensors/ssc_core.cpp' '$A/sensors/ssc_core_test.cpp' -o '$w/ssc' && '$w/ssc'"
else s ssc-core-test "no g++"; fi
# Fuzz the DSP message parser (#232): seeded mutation loop (no clang here for libFuzzer), fixed seed
if need g++; then
	t ssc-core-fuzz bash -c "g++ -std=c++17 -O1 -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all -I'$A/sensors' -I'$d/../sensors' '$A/sensors/ssc_core.cpp' '$A/sensors/ssc_core_fuzz.cpp' -o '$w/sscf' && '$w/sscf' 1000000 1"
else s ssc-core-fuzz "no g++"; fi

# --- sh and bash selftests ---
t doha_battery-test          sh "$d/doha_battery-test.sh"
t c620-selftest              bash "$d/c620-selftest.sh"
t thermal-throttle-check-selftest bash "$d/thermal-throttle-check-selftest.sh"
t package-selftest             bash "$A/package/selftest.sh"
t sideload-selftest            bash "$A/package/selftest-sideload.sh"
t plug-log-selftest         bash "$d/plug-log-selftest.sh"
t lib/doha-test              bash "$A/lib/doha-test.sh" selftest
t check                      bash "$A/check.sh" selftest
t charge-check               bash "$A/charge-check.sh" selftest
t wall-charge                bash "$A/wall-charge.sh" selftest
t discharge-phone-selftest   bash "$A/tests/discharge-phone-selftest.sh"
t thermal-load-check        bash "$A/thermal-load-check.sh" selftest
t thermal-hal-check          bash "$A/thermal-hal-check.sh" selftest
t tsens-crit-check           bash "$A/tsens-crit-check.sh" selftest
t doze-check                 bash "$A/doze-check.sh" selftest
t bt-s2idle-check            bash "$A/bt-s2idle-check.sh" selftest
t pwrkey-wake-check           bash "$A/pwrkey-wake-check.sh" selftest
t emergency-check            bash "$A/emergency-check.sh" selftest
t nfc-check                  bash "$A/nfc-check.sh" selftest
t fpc-sideband-check         bash "$A/fpc-sideband-check.sh" selftest
t nfc-tag-check              bash "$A/nfc-tag-check.sh" selftest
t sd-check                   bash "$A/sd-check.sh" selftest
t usb-mode-check             bash "$A/usb-mode-check.sh" selftest
t usb-unbind-check           bash "$A/usb-unbind-check.sh" selftest
t queue-plan                 bash "$A/queue-plan.sh" selftest
t usb-host-check             bash "$A/usb-host-check.sh" selftest
t otg-check                  bash "$A/otg-check.sh" selftest
t voice-route-check          bash "$A/voice-route-check.sh" selftest
t gnss-fix-check             bash "$A/gnss-fix-check.sh" selftest
t hardening-check            bash "$A/hardening-check.sh" selftest
t move74-recheck             bash "$A/move74-recheck.sh" selftest
t p1223e-check               bash "$A/p1223e-check.sh" selftest
t p1223e-check-bare-path     bash -c 'cd "$1" && bash p1223e-check.sh selftest' _ "$A"
t sleep-check                bash "$A/sleep-check.sh" selftest
t spkprot-play-check         bash "$A/spkprot-play-check.sh" selftest
t ssr-check                  bash "$A/ssr-check.sh" selftest
t vib-vts-check              bash "$A/vib-vts-check.sh" selftest
t test-boot                  bash "$A/test-boot.sh" selftest
t return-probe               bash "$A/tools/return-probe.sh" selftest
t return-host                bash "$d/return-host-selftest.sh"
t camera-video-check         bash "$A/camera-video-check.sh" selftest
t video-long-238             bash "$A/video-long-238.sh" selftest
t slot-fallback              bash "$A/slot-fallback.sh" selftest
t install-slotb              bash "$A/install-slotb.sh" selftest
t himax-move-selftest        bash "$A/tests/himax-move-selftest.sh"
t eas-ab-365                 bash "$A/eas-ab-365.sh" selftest
t prox-screenoff-test        bash "$A/prox-screenoff-test.sh" selftest
t tools-syntax               bash -c 'for f in "$0"/tools/*.sh; do head -1 "$f" | grep -q "bin/bash" && bash -n "$f" || sh -n "$f" || exit 1; done' "$A"
t android-syntax            bash "$d/android-syntax.sh" selftest
t android-syntax-tree       bash "$d/android-syntax.sh" "$A"
t simswap-251                bash "$A/test/simswap-251.sh" selftest
t vdec-dmabuf/run            bash "$A/vdec-dmabuf/run.sh" selftest
# the three below start no container: docker is only asked (image inspect), the rest is shimmed
if need docker; then
	t usb-tether/run-tether  bash "$A/usb-tether/run-tether.sh" selftest
	t wifi-ap/run-p2p        bash "$A/wifi-ap/run-p2p.sh" selftest
else s usb-tether/run-tether "no docker"; s wifi-ap/run-p2p "no docker"; fi
t audio-selftest             bash "$A/tests/audio-selftest.sh" all
t bt-profile-check-selftest  bash "$A/tests/bt-profile-check-selftest.sh"
t mic-test-selftest          bash "$A/tests/mic-test-selftest.sh"
t jack-check-selftest        bash "$A/tests/jack-check-selftest.sh"
t doha-rtc-selftest          bash "$A/tests/doha-rtc-selftest.sh"
t smoke-test-serial-selftest bash "$d/smoke-test-serial-selftest.sh"
t install-set-selftest      bash "$d/../flash/install-set-selftest.sh"
t doha-timeout-selftest      bash "$A/tests/doha-timeout-selftest.sh"
t doha-cycles-selftest       bash "$A/tests/doha-cycles-selftest.sh"
t doha-stayon-selftest       bash "$A/tests/doha-stayon-selftest.sh"
t modem-helpers-selftest     bash "$A/tests/modem-helpers-selftest.sh"
t doha-init-helpers-selftest  bash "$A/tests/doha-init-helpers-selftest.sh"
t doha-usb-bind-selftest     bash "$A/tests/doha-usb-bind-selftest.sh"
t himax-check-selftest     bash "$A/tests/himax-check-selftest.sh"
t himax-check              bash "$A/himax-check.sh" selftest
# wifi-selftest runs ~40 sub-scripts: 271 s at machine load ~48 (timed 2026-12-24, backlog 846a; it timed
# out at 300 s in 2 of 3 runs there), so it gets 3x the per-test timeout
TIMEOUT=$((TIMEOUT*3)) t wifi-selftest bash "$A/wifi-selftest.sh"
t h234-diag-selftest         bash "$A/h234-diag-selftest.sh"
t spk-prot-selftest          bash "$A/spk-prot-selftest.sh"
t doha-wifi-hal-selftest   bash "$A/tests/doha-wifi-hal-selftest.sh"
t doha-audio-init-selftest   bash "$A/tests/doha-audio-init-selftest.sh"
t doha-camera-selftest       bash "$A/tests/doha-camera-selftest.sh"
t doha-fingerprint-selftest  bash "$A/tests/doha-fingerprint-selftest.sh"
t doha-firmware-selftest     bash "$A/tests/doha-firmware-selftest.sh"
t camera-ui-selftest        bash "$A/tests/camera-ui-selftest.sh"
t doha-return-selftest       bash "$A/tests/doha-return-selftest.sh"
t doha-recovery-start-selftest bash "$A/tests/doha-recovery-start-selftest.sh"
t doha-slot-selftest         bash "$A/tests/doha-slot-selftest.sh"
t camera/loader-test         bash "$A/camera/test/loader-test.sh"
t build.sh                   bash "$d/../build.sh" selftest
t mesa-build-selftest        bash "$d/mesa-build-selftest.sh"
t build-userspace-selftest   bash "$d/build-userspace-selftest.sh"
# Not in the public copy: docs/public-sync-guard.sh stays here
if [ -f "$d/../../docs/public-sync-guard-selftest.sh" ]; then
	t public-sync-guard-selftest bash "$d/../../docs/public-sync-guard-selftest.sh"
else s public-sync-guard-selftest "no docs/public-sync-guard.sh here"; fi
t kernel/patch-number-check  bash "$K/patch-number-check.sh" --selftest
t kernel/patch-header-check  bash "$K/patch-header-check.sh" --selftest
t kernel/upstream-prep       bash "$K/upstream-prep.sh" --selftest
t sensors-helpers-selftest bash "$A/tests/sensors-helpers-selftest.sh"
t wifi-helpers-selftest    bash "$A/tests/wifi-helpers-selftest.sh"
t rootdir-test-helpers-selftest bash "$A/tests/rootdir-test-helpers-selftest.sh"
t camera/scripts-selftest      bash "$d/../camera/test/camera-scripts-selftest.sh"
t call-audio-selftest        bash "$A/tests/call-audio-selftest.sh"
t doha-call-audio-hal-selftest bash "$A/tests/doha-call-audio-hal-selftest.sh"
t stage-firmware-selftest    bash "$d/stage-firmware-selftest.sh"
t extract-selftest           bash "$d/extract-selftest.sh"
t wifi-ap-run-selftest       bash "$A/tests/wifi-ap-run-selftest.sh"
t wifi-ap/wow-trigger         bash "$A/wifi-ap/wow-trigger.sh" selftest
# needs the kernel checkout and doha_android's origin/p1222d-product
if [ -d "${KERNEL:-$HOME/android/doha-mainline-kernel}/.git" ] && git -C "$d" rev-parse -q --verify origin/p1222d-product > /dev/null 2>&1; then
	t kernel/move-74-verify  bash "$K/move-74-verify.sh" --selftest
else s kernel/move-74-verify "needs the kernel checkout (KERNEL=, default ~/android/doha-mainline-kernel) and origin/p1222d-product"; fi

# --- python ---
if need python3; then
	t avc-triage             python3 -I "$A/avc-triage.py" --selftest
	t km-vts-expect          python3 -I "$A/km-vts-expect.py" --selftest
	t ril-error-grep         python3 -I "$A/ril-error-grep.py" --selftest
	t camera/s5k2x5-fw       python3 -I "$A/camera/s5k2x5-fw.py" selftest
	t camera/chroma-check    python3 -I "$A/camera/chroma-check.py" --selftest
	t btsnoop-sco-check      python3 -I "$A/btsnoop-sco-check.py" selftest
	t hfp-hf-peer            python3 -I "$A/bt/hfp-hf-peer.py" selftest
	t sleep-wakes-compare    python3 -I "$A/sleep-wakes-compare.py" selftest
	t video-long-238-check   python3 -I "$A/video-long-238-check.py" selftest
	t rc-lint                python3 -I "$d/rc-lint.py" --selftest
	t kernel/pinctrl-check   python3 -I "$K/pinctrl-check.py" --selftest
	t rc-lint/product        python3 -I "$d/rc-lint.py"
	t doc-anchor-check/selftest python3 -I "$d/doc-anchor-check.py" --selftest
	t doc-anchor-check       python3 -I "$d/doc-anchor-check.py"
	t wow-packet-decode      python3 -I "$A/wifi-ap/tests/test-wow-packet-decode.py"
	# unittest suites (test_*.py); each directory once
	t android/tests-unittest python3 -I -m unittest discover -s "$A/tests" -p 'test_*.py'
	t tests-unittest         python3 -I -m unittest discover -s "$d" -p 'test_*.py'
	t wifi-ap/tests-unittest python3 -I -m unittest discover -s "$A/wifi-ap/tests" -p 'test_*.py'
else for n in kernel/pinctrl-check android/tests-unittest tests-unittest wifi-ap/tests-unittest wow-packet-decode avc-triage km-vts-expect ril-error-grep camera/s5k2x5-fw camera/chroma-check btsnoop-sco-check sleep-wakes-compare video-long-238-check; do s $n "no python3"; done; fi

# --- not run here ---
if [ -d "${SELFTEST_SRC:-$HOME/doha/mainline/android/p1223e-deepsleep}" ]; then
	t repack-timeout         bash "$A/repack-timeout.sh" selftest
else s repack-timeout "needs an image dir (SELFTEST_SRC=, default ~/doha/mainline/android/p1223e-deepsleep)"; fi
t container-build-selftest  bash "$A/container-build-selftest.sh"
t discharge-run             bash "$A/discharge-run.sh" selftest
t resume-latency-check      bash "$A/resume-latency-check.sh" selftest
if ls ~/android/doha-24.0/system/tools/mkbootimg/mkbootimg.py ~/android/doha-24.0-mainline/system/tools/mkbootimg/mkbootimg.py > /dev/null 2>&1 || [ -f "${MKBOOTIMG_DIR:-/nonexistent}/mkbootimg.py" ]; then
	t repack-cmdline         bash "$A/repack-cmdline.sh" selftest
else s repack-cmdline "needs mkbootimg.py (MKBOOTIMG_DIR=, default ~/android/doha-24.0/system/tools/mkbootimg)"; fi
t acm-capture-selftest      bash "$d/acm-capture-selftest.sh"
# thermal HAL (#232): host cargo tests of the crate in the qcom-open-daemons
# checkout (QOD=, default ~/qcom-open-daemons; must have daemons/thermal-hal,
# i.e. the pinned commit or later) with the Android tree's Rust toolchain
# when cargo isn't on PATH. Needs cargo's registry offline for the workspace.
qod=${QOD:-$HOME/qcom-open-daemons}
cargo_bin=$(command -v cargo || ls -d ~/android/doha-24.0/prebuilts/rust-toolchain/linux-x86/1.*/bin/cargo 2> /dev/null | sort -V | tail -1)
if [ -d "$qod/daemons/thermal-hal" ] && [ -n "$cargo_bin" ]; then
	t thermal-hal-open-test  env PATH="$(dirname "$cargo_bin"):$PATH" CARGO_TARGET_DIR="$w/cargo-target" cargo test --offline --manifest-path "$qod/Cargo.toml" -p thermal-hal-open
else s thermal-hal-open-test "needs a qcom-open-daemons checkout with daemons/thermal-hal (QOD=) and cargo"; fi
s camera/test/run.sh "builds hal-test.cpp against the camera tree that build.sh sync made (TREE=)"
s camera/test/colour-start.sh "builds libcamera in docker from the same camera tree (TREE=)"
s camera/test/focus-scan.sh "builds libcamera in docker from the same camera tree (TREE=)"
# sepolicy-hostcheck (#231): checkpolicy from CHECKPOLICY=, PATH or the cache dir
# (CHECKPOLICY_CACHE=, default ~/android/doha-selinux-host; build it with
# build-checkpolicy.sh), and system/sepolicy (SEPOLICY=, default in the 24.0 tree).
cp_bin=${CHECKPOLICY:-$(command -v checkpolicy || true)}
[ -n "$cp_bin" ] || { [ -x "${CHECKPOLICY_CACHE:-$HOME/android/doha-selinux-host}/bin/checkpolicy" ] && cp_bin=${CHECKPOLICY_CACHE:-$HOME/android/doha-selinux-host}/bin/checkpolicy; }
if [ -n "$cp_bin" ] && [ -x "$cp_bin" ] && [ -d "${SEPOLICY:-$HOME/android/doha-24.0/system/sepolicy}/public" ] && command -v m4 > /dev/null; then
	# the script ends with `tail`, so its exit code says nothing: both m4 and checkpolicy must report exit 0
	t sepolicy-hostcheck     env PATH="$(dirname "$cp_bin"):$PATH" bash -c 'o=$(bash "$1/sepolicy-hostcheck.sh" "$1/../.." "$2"); echo "$o"; echo "$o" | grep -qx "m4 exit 0" && echo "$o" | grep -qx "checkpolicy exit 0"' _ "$d" "$w/sepolicy-out"
else s sepolicy-hostcheck "needs checkpolicy (CHECKPOLICY=, PATH or bash mainline/tests/build-checkpolicy.sh ~/android/doha-selinux-host), m4 and system/sepolicy (docs/mainline/SEPOLICY.md)"; fi
t build-checkpolicy-selftest bash "$d/build-checkpolicy.sh" selftest
s vdec-dmabuf/--selftest "needs the vdec-dmabuf binary built for the host and a clip (CLIP.h264)"
s tools/debug/smoke-test "drives a real phone over adb; only its serial guard is tested (smoke-test-serial-selftest)"

[ -z "${LIST:-}" ] || exit 0
# --- coverage: a script with a `selftest)` case label must have a runner line ---
# (or a line with a reason in selftest-allow.txt), so a new check script cannot
# ship a selftest that nothing runs (#302, #232). Runs even when ONLY= is set.
unc=0 nchk=0
for f in "$A"/*.sh "$A"/*/*.sh; do
	[ -f "$f" ] || continue
	grep -qE '^[[:space:]]*("?--?)?selftest[|")]*\)' "$f" || continue
	rel=${f#"$A"/}; nchk=$((nchk+1))
	grep -qF "$rel" "$d/run-host-tests.sh" && continue
	grep -qE "^$rel([[:space:]]|\$)" "$d/selftest-allow.txt" 2> /dev/null && continue
	echo "FAIL uncovered selftest: $rel"; unc=$((unc+1)); fail=$((fail+1))
done
echo "coverage: $nchk scripts with a selftest, $unc uncovered"

echo "total: $pass PASS, $fail FAIL, $skip SKIP in $(( $(date +%s) - start )) s"
[ $fail = 0 ]
