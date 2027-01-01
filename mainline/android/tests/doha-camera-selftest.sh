#!/bin/bash
# Host selftest of rootdir/camera/doha-camera.sh (doha_android#239/#87, backlog
# 508): the script that loads the front camera's drivers on a mainline kernel.
# Its marker file counts the attempts without a good run (doha_android#347): a
# hang, a failed step or a HAL that stops in its first minute. At MAX_FAILS=3
# the camera stays off, until another build or BLOCKED_BOOTS=10 boots. It runs
# under `sh` with its DOHA_CAMERA_* overrides (marker, module dir, /sys, /dev,
# watch length) in a temp dir. Fake insmod (makes the nodes the real drivers
# would), getprop/setprop (files), fsync, xxd, sync; a fake `sleep` is the clock:
# `sleep 1` calls are counted (the watch loop's seconds) and a scripted event
# runs at a given count (HAL stops, HAL restarts, TERM); `sleep 0.2` (wait_for)
# is counted apart. Touches no phone and loads no module.
# Run: bash mainline/android/tests/doha-camera-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../device/motorola/amogus_doha_mainline/rootdir/camera/doha-camera.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "${t:?}"' EXIT
mkdir "$t/bin"
cat > "$t/bin/getprop" <<'D'
#!/bin/sh
cat "$TD/prop/$1" 2>/dev/null
exit 0
D
cat > "$t/bin/setprop" <<'D'
#!/bin/sh
echo "$2" > "$TD/prop/$1"; echo "$1 $2" >> "$TD/setprops"
D
cat > "$t/bin/insmod" <<'D'
#!/bin/sh
# insmod FILE [rear=1 [lens=1]]; INSMOD_FAIL = module name that fails
m=$(basename "$1" .ko); echo "$m $2${3:+ $3}" >> "$TD/insmod"
[ "$m" = "$INSMOD_FAIL" ] && exit 1
case $m in
s5k2x5) [ -n "$NO_SENSOR" ] || mkdir -p "$TD/sys/bus/i2c/drivers/s5k2x5/0-0010" ;;
s5kgm1) mkdir -p "$TD/sys/bus/i2c/drivers/s5kgm1/0-0010" ;;
motorola-doha-camera)
	mkdir -p "$TD/sys/module/motorola_doha_camera/parameters" "$TD/sys/class/video4linux/v4l-subdev0"
	if [ -n "$NO_CAMSS" ]; then mkdir -p "$TD/sys/module/motorola_doha_camera/parameters/camss"; else : > "$TD/sys/module/motorola_doha_camera/parameters/camss"; fi
	echo s5k2x5 > "$TD/sys/class/video4linux/v4l-subdev0/name"
	if [ "$2" = rear=1 ] && [ -z "$NO_REAR_NODE" ]; then
		mkdir -p "$TD/sys/class/video4linux/v4l-subdev1"; echo s5kgm1 > "$TD/sys/class/video4linux/v4l-subdev1/name"
	fi
	[ -n "$NO_MEDIA" ] || ln -sfn /dev/null "$TD/dev/media0" ;;
esac
exit 0
D
cat > "$t/bin/fsync" <<'D'
#!/bin/sh
echo "$1" >> "$TD/fsync"
[ -n "$FSYNC_FAIL" ] && case $1 in *"$FSYNC_FAIL") exit 1 ;; esac
exit 0
D
cat > "$t/bin/xxd" <<'D'
#!/bin/sh
cat "$2"
D
printf '#!/bin/sh\nexit 0\n' > "$t/bin/sync"
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
if [ "$1" = 1 ]; then
	n=$(cat "$TD/n1" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$TD/n1"
	case $HAL_DIE_AT in "$n") echo stopped > "$TD/prop/init.svc.vendor.camera.provider-libcamera" ;; esac
	case $HAL_RESTART_AT in "$n") echo 1 > "$TD/prop/vendor.doha.camera.hal_restarted" ;; esac
	case $TERM_AT in "$n") kill -TERM $PPID ;; esac
else
	n=$(cat "$TD/n02" 2>/dev/null || echo 0); echo $((n+1)) > "$TD/n02"
fi
exit 0
D
chmod +x "$t/bin"/*
# run: variables PERSIST (default 1), BOOTOFF, LOADED, MARKER0 (marker file
# content at start; unset = no file), BUILD (build date, default 100), STATE
# (state property already set), KEEP (keep /data of
# the last run: the next boot), REAR, LENS, KID (build ID, default abc123), NOTES,
# VID (video node numbers, default "0 1"), HAL (running|none), HAL_DIE_AT,
# HAL_RESTART_AT, TERM_AT (the Nth `sleep 1`), INSMOD_FAIL, NO_SENSOR, NO_CAMSS,
# NO_MEDIA, NO_REAR_NODE, FSYNC_FAIL (path suffix), NODIR (no /data dir), WATCH.
# Results: $rc and the files in $t.
run() {
	local keep=$KEEP v
	cd "${t:?}" && rm -rf sys dev prop mod insmod setprops fsync n1 n02 out
	[ -n "$keep" ] || rm -rf data
	mkdir -p prop dev mod sys/kernel sys/module
	[ -n "$NODIR" ] || mkdir -p data
	for v in ${VID-0 1}; do ln -sfn /dev/null "dev/video$v"; done
	echo "${KID-abc123}" > mod/kernel-build-id
	echo "00${NOTES-xxabc123yy}" > sys/kernel/notes
	echo "${PERSIST-1}" > prop/persist.vendor.doha.camera
	[ -z "$BOOTOFF" ] || echo 0 > prop/ro.boot.doha.camera
	[ -z "$REAR" ] || echo 1 > prop/persist.vendor.doha.camera.rear
	[ -z "$LENS" ] || echo 1 > prop/persist.vendor.doha.camera.lens
	[ -z "$LOADED" ] || mkdir -p sys/module/motorola_doha_camera
	[ -z "${MARKER0+x}" ] || printf '%s' "$MARKER0" > data/loading
	echo "${BUILD-100}" > prop/ro.vendor.build.date.utc
	[ -z "$STATE" ] || echo "$STATE" > prop/vendor.doha.camera.state
	[ "${HAL-running}" = none ] || echo running > prop/init.svc.vendor.camera.provider-libcamera
	( TD=$t PATH=$t/bin:$PATH INSMOD_FAIL=$INSMOD_FAIL NO_SENSOR=$NO_SENSOR NO_CAMSS=$NO_CAMSS NO_MEDIA=$NO_MEDIA \
	  NO_REAR_NODE=$NO_REAR_NODE FSYNC_FAIL=$FSYNC_FAIL HAL_DIE_AT=$HAL_DIE_AT HAL_RESTART_AT=$HAL_RESTART_AT \
	  TERM_AT=$TERM_AT DOHA_CAMERA_MARKER=$t/data/loading \
	  DOHA_CAMERA_M=$t/mod DOHA_CAMERA_SYS=$t/sys DOHA_CAMERA_DEV=$t/dev DOHA_CAMERA_WATCH=${WATCH-60} \
	  sh "$script" > "$t/out" 2>&1 ); rc=$?
	touch insmod setprops
}
clr() { unset PERSIST BOOTOFF LOADED MARKER0 BUILD STATE KEEP REAR LENS KID NOTES VID HAL HAL_DIE_AT HAL_RESTART_AT TERM_AT \
	INSMOD_FAIL NO_SENSOR NO_CAMSS NO_MEDIA NO_REAR_NODE FSYNC_FAIL NODIR WATCH; }
state() { grep '^vendor.doha.camera.state ' "$t/setprops" | tail -1 | cut -d' ' -f2; }
# the marker's content with "," for the space, or "none"
marker() { [ -e "$t/data/loading" ] && tr ' ' , < "$t/data/loading" || echo none; }
mods() { cut -d' ' -f1 "$t/insmod" | tr '\n' ' '; }
nlines() { grep -c "$1" "$t/out"; }
# summary: rc, state, marker
sum() { echo "$rc $(state) $(marker)"; }

# 1. clean boot: front modules in order, the CCI module last, CAMSS enabled,
# state ready, HAL runs the whole 60 s: the marker of two earlier attempts gone,
# exit 0
clr; MARKER0='2 100' run
doha_expect ok_rc $rc 0
doha_expect ok_modules "$(mods)" "v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5 motorola-doha-camera "
doha_expect ok_no_rear_arg "$(grep -c rear=1 "$t/insmod")" 0
doha_expect ok_camss_enabled "$(cat "$t/sys/module/motorola_doha_camera/parameters/camss")" 1
doha_expect ok_state "$(state)" ready
doha_expect ok_marker_gone "$(marker)" none
doha_expect ok_slept_61 "$(cat "$t/n1")" 61   # 1 s before "ready" + 60 s watch
doha_expect ok_no_waiting "$(cat "$t/n02" 2>/dev/null || echo 0)" 0
doha_expect ok_done_logged "$(nlines 'run for 60 s: done')" 1
doha_expect ok_marker_synced "$(grep -c "loading.new$" "$t/fsync")" 1
doha_expect ok_no_failed_state "$(grep -c ' failed' "$t/setprops")" 0
# the marker is on the disk before the first insmod: a hang in it leaves it
clr; INSMOD_FAIL=v4l2-cci run
doha_expect marker_before_first_insmod "$(marker)" 1,100
# watch length follows the override
clr; WATCH=5 run
doha_expect watch5_sleeps "$(cat "$t/n1")" 6

# 2. three attempts in this build: camera stays off, nothing loaded, this boot
# counted
clr; MARKER0='3 100' run
doha_expect blocked "$(sum)" "0 blocked 4,100"
doha_expect blocked_no_insmod "$(mods)" ""
doha_expect blocked_logged "$(nlines '10 more boots')" 1
doha_expect blocked_synced "$(grep -c "loading.new$" "$t/fsync")" 1
# ten boots left off, then one more attempt
clr; MARKER0='12 100' run
doha_expect blocked_last "$(sum) [$(mods)]" "0 blocked 13,100 []"
clr; MARKER0='13 100' run
doha_expect retry_after_boots "$(sum) $(nlines 'after 10 boots')" "0 ready none 1"
clr; MARKER0='13 100' INSMOD_FAIL=v4l2-cci run
doha_expect retry_fails "$(sum)" "1 failed 3,100"
clr; MARKER0='999 100' run
doha_expect big_count "$(sum)" "0 ready none"
# another build: one more attempt at once
clr; MARKER0='5 100' BUILD=200 run
doha_expect update_retries "$(sum) $(nlines 'another build')" "0 ready none 1"
clr; MARKER0='3 100' BUILD=200 INSMOD_FAIL=v4l2-cci run
doha_expect update_retry_fails "$(sum)" "1 failed 3,200"
# below the limit an update changes nothing about the count
clr; MARKER0='1 100' BUILD=200 INSMOD_FAIL=v4l2-cci run
doha_expect update_below_limit "$(sum)" "1 failed 2,200"
# a second run in one boot counts and loads nothing
clr; MARKER0='1 100' STATE=failed run
doha_expect second_run "$rc [$(mods)] $(marker)" "0 [] 1,100"

# 2b. a corrupt marker counts as one attempt and is rewritten: never stuck
for c in "" abc 0 08 01 1234 -1 0x1 99999999999999999999; do
	clr; MARKER0=$c INSMOD_FAIL=v4l2-cci run
	doha_expect "corrupt_[$c]" "$(sum)" "1 failed 2,100"
done
clr; MARKER0=$'x y z\n3 100' run
doha_expect corrupt_lines "$(sum)" "0 ready none"
# the marker of an older image ("1"), and a blocked count without a build
clr; MARKER0=1 run
doha_expect old_marker "$(sum)" "0 ready none"
clr; MARKER0=3 run
doha_expect count_without_build "$(sum)" "0 ready none"

# 3. switched off: persist prop not 1, kernel command line 0, already loaded
clr; PERSIST=0 run
doha_expect off_prop "$rc [$(state)] [$(mods)] $(marker)" "0 [] [] none"
clr; PERSIST= run
doha_expect off_empty_prop "$rc [$(state)] [$(mods)]" "0 [] []"
clr; BOOTOFF=1 run
doha_expect off_cmdline "$rc [$(mods)] $(nlines 'kernel command line')" "0 [] 1"
clr; LOADED=1 run
doha_expect loaded "$rc [$(mods)] $(marker) $(nlines 'already loaded')" "0 [] none 1"
# these exits come before the marker check: a marker is left as it is, no state
clr; BOOTOFF=1 MARKER0='3 100' run
doha_expect off_before_marker "$rc [$(state)] $(marker)" "0 [] 3,100"

# 4. rear camera: s5kgm1 loaded, rear=1 passed, graph needs its node
clr; REAR=1 run
doha_expect rear_modules "$(mods)" "v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5 s5kgm1 motorola-doha-camera "
doha_expect rear_arg "$(grep '^motorola' "$t/insmod")" "motorola-doha-camera rear=1"
doha_expect rear_state "$rc $(state)" "0 ready"
clr; REAR=1 NO_REAR_NODE=1 run
doha_expect rear_graph_incomplete "$(sum) $(nlines 'no complete media graph') $(cat "$t/n02")" "1 failed 1,100 1 25"
clr; REAR=1 INSMOD_FAIL=s5kgm1 run
doha_expect rear_insmod_fail "$(sum)" "1 failed 1,100"
clr; REAR=1 INSMOD_FAIL=motorola-doha-camera run
doha_expect rear_cci_insmod_fail "$(sum) $(nlines 'insmod motorola-doha-camera rear=1')" "1 failed 1,100 1"

# the focus motor: only with the rear camera, its driver before the CCI module
clr; REAR=1 LENS=1 run
doha_expect lens_modules "$(mods)" "v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5 s5kgm1 dw9768 motorola-doha-camera "
doha_expect lens_arg "$(grep '^motorola' "$t/insmod")" "motorola-doha-camera rear=1 lens=1"
doha_expect lens_state "$rc $(state)" "0 ready"
clr; LENS=1 run
doha_expect lens_without_rear "$(mods) $(grep -c lens "$t/insmod")" "v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5 motorola-doha-camera  0"
clr; REAR=1 LENS=1 INSMOD_FAIL=dw9768 run
doha_expect lens_insmod_fail "$(sum)" "1 failed 1,100"

# 5. checks before the marker: no marker, nothing loaded, state failed
clr; KID= run
doha_expect noid "$(sum) [$(mods)] $(nlines 'no build ID')" "1 failed none [] 1"
clr; NOTES=zzz run
doha_expect wrongkernel "$(sum) [$(mods)] $(nlines 'for another kernel')" "1 failed none [] 1"
clr; VID="0 1 2" run
doha_expect videonodes_extra "$(sum) [$(mods)] $(nlines 'unexpected video nodes')" "1 failed none [] 1"
clr; VID=0 run
doha_expect videonodes_missing "$(sum) [$(mods)]" "1 failed none []"
doha_expect die_without_marker_no_hint "$(nlines 'without a good run')" 0

# 6. marker can't be written (no dir) or not synced: die, no marker left
clr; NODIR=1 run
doha_expect nowrite "$(sum) [$(mods)] $(nlines "can't write")" "1 failed none [] 1"
clr; FSYNC_FAIL=loading.new run
doha_expect nosync "$(sum) [$(mods)]" "1 failed none []"

# 6b. can't be written with attempts already counted: they stay
clr; MARKER0='2 100' FSYNC_FAIL=loading.new run
doha_expect nosync_keeps_count "$(sum) [$(mods)]" "1 failed 2,100 []"
doha_expect nosync_no_leftover "$(ls "$t/data")" loading
clr; MARKER0='3 100' FSYNC_FAIL=loading.new run
doha_expect nosync_keeps_block "$(sum) [$(mods)]" "0 blocked 3,100 []"

# 7. a failing step after the marker: die, the attempt counted
for m in v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5 motorola-doha-camera; do
	clr; INSMOD_FAIL=$m run
	doha_expect "insmod_${m}_fail" "$(sum) $(nlines "FAILED: insmod $m") $(nlines 'attempt 1 of 3')" "1 failed 1,100 1 1"
done
clr; NO_SENSOR=1 run
doha_expect nosensor "$(sum) $(nlines 'sensor does not answer') $(cat "$t/n02")" "1 failed 1,100 1 25"
clr; NO_CAMSS=1 run
doha_expect nocamss "$(sum) $(nlines 'enable CAMSS')" "1 failed 1,100 1"
clr; NO_MEDIA=1 run
doha_expect nomedia "$(sum) $(nlines 'no complete media graph') $(cat "$t/n02")" "1 failed 1,100 1 25"

# 8. HAL fails: the attempt stays counted, the next boot tries again
clr; HAL=none run
doha_expect nohal "$(sum) $(nlines 'the HAL does not start') $(cat "$t/n02")" "1 failed 1,100 1 50"
clr; HAL_DIE_AT=1 run
doha_expect died_before_watch "$(sum)" "1 failed 1,100"
clr; HAL_DIE_AT=5 run
doha_expect died_in_watch "$(sum) $(nlines 'the HAL stopped') $(nlines 'attempt 1 of 3') $(cat "$t/n1")" "1 failed 1,100 1 1 5"
clr; HAL_DIE_AT=61 run
doha_expect died_at_last_second "$(sum)" "1 failed 1,100"
clr; HAL_DIE_AT=62 run
doha_expect no_death_after_watch "$(sum)" "0 ready none"
clr; HAL_RESTART_AT=3 run
doha_expect restarted_counts "$(sum) $(nlines 'the HAL stopped')" "1 failed 1,100 1"

# 9. TERM during the watch (shutdown): no hang, this attempt not counted, exit 0
clr; TERM_AT=5 run
doha_expect term "$(sum) $(nlines 'stopped while the HAL was starting or running')" "0 ready none 1"
doha_expect term_stopped_early "$(cat "$t/n1")" 5
clr; MARKER0='2 100' TERM_AT=5 run
doha_expect term_keeps_count "$(sum)" "0 ready 2,100"

# 10. whole sequence over boots (/data kept): one interrupted boot tries again,
# the third blocks, ten boots later one attempt, an update another, a good run
# resets the count
clr; INSMOD_FAIL=qcom-camss run
doha_expect seq1 "$(sum)" "1 failed 1,100"
KEEP=1 INSMOD_FAIL= HAL_DIE_AT=5 run
doha_expect seq2_tries_again "$(sum)" "1 failed 2,100"
KEEP=1 run
doha_expect seq3_good_run_resets "$(sum)" "0 ready none"
for b in 1 2 3; do KEEP=1 INSMOD_FAIL=qcom-camss run; done
KEEP=1 INSMOD_FAIL= run
doha_expect seq4_third_blocks "$(sum) [$(mods)]" "0 blocked 4,100 []"
for b in 2 3 4 5 6 7 8 9 10; do KEEP=1 run; done
doha_expect seq5_ten_blocked "$(sum) [$(mods)]" "0 blocked 13,100 []"
KEEP=1 HAL_DIE_AT=5 run
doha_expect seq6_one_attempt "$(sum)" "1 failed 3,100"
KEEP=1 HAL_DIE_AT= run
doha_expect seq7_blocked_again "$(sum)" "0 blocked 4,100"
KEEP=1 BUILD=200 run
doha_expect seq8_update "$(sum)" "0 ready none"

doha_summary "doha-camera.sh selftest"
