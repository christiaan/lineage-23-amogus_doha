#!/bin/bash
# Host selftest of rootdir/camera/doha-camera.sh (doha_android#239/#87, backlog
# 508): the script that loads the front camera's drivers on a mainline kernel.
# Its marker file keeps the camera off after a hang, hal_failures counts HAL
# stops in the first minute (MAX_FAILS=3), then a 60 s HAL watch. It runs under
# `sh` with its DOHA_CAMERA_* overrides (marker, counter, module dir, /sys, /dev,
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
# insmod FILE [rear=1]; INSMOD_FAIL = module name that fails
m=$(basename "$1" .ko); echo "$m $2" >> "$TD/insmod"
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
# run: variables PERSIST (default 1), BOOTOFF, LOADED, MARKER0 (marker exists at
# start), COUNT0 (counter file content; unset = no file), KEEP (keep /data of
# the last run: the next boot), REAR, KID (build ID, default abc123), NOTES,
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
	[ -z "$LOADED" ] || mkdir -p sys/module/motorola_doha_camera
	[ -z "$MARKER0" ] || echo 1 > data/loading
	[ -z "${COUNT0+x}" ] || printf '%s' "$COUNT0" > data/hal_failures
	[ "${HAL-running}" = none ] || echo running > prop/init.svc.vendor.camera.provider-libcamera
	( TD=$t PATH=$t/bin:$PATH INSMOD_FAIL=$INSMOD_FAIL NO_SENSOR=$NO_SENSOR NO_CAMSS=$NO_CAMSS NO_MEDIA=$NO_MEDIA \
	  NO_REAR_NODE=$NO_REAR_NODE FSYNC_FAIL=$FSYNC_FAIL HAL_DIE_AT=$HAL_DIE_AT HAL_RESTART_AT=$HAL_RESTART_AT \
	  TERM_AT=$TERM_AT DOHA_CAMERA_MARKER=$t/data/loading DOHA_CAMERA_FAILS=$t/data/hal_failures \
	  DOHA_CAMERA_M=$t/mod DOHA_CAMERA_SYS=$t/sys DOHA_CAMERA_DEV=$t/dev DOHA_CAMERA_WATCH=${WATCH-60} \
	  sh "$script" > "$t/out" 2>&1 ); rc=$?
	touch insmod setprops
}
clr() { unset PERSIST BOOTOFF LOADED MARKER0 COUNT0 KEEP REAR KID NOTES VID HAL HAL_DIE_AT HAL_RESTART_AT TERM_AT \
	INSMOD_FAIL NO_SENSOR NO_CAMSS NO_MEDIA NO_REAR_NODE FSYNC_FAIL NODIR WATCH; }
state() { grep '^vendor.doha.camera.state ' "$t/setprops" | tail -1 | cut -d' ' -f2; }
marker() { [ -e "$t/data/loading" ] && echo yes || echo no; }
count() { cat "$t/data/hal_failures" 2>/dev/null || echo none; }
mods() { cut -d' ' -f1 "$t/insmod" | tr '\n' ' '; }
nlines() { grep -c "$1" "$t/out"; }
# summary: rc, state, marker, counter
sum() { echo "$rc $(state) $(marker) $(count)"; }

# 1. clean boot: front modules in order, the CCI module last, CAMSS enabled,
# state ready, HAL runs the whole 60 s: marker and old counter gone, exit 0
clr; COUNT0=2 run
doha_expect ok_rc $rc 0
doha_expect ok_modules "$(mods)" "v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5 motorola-doha-camera "
doha_expect ok_no_rear_arg "$(grep -c rear=1 "$t/insmod")" 0
doha_expect ok_camss_enabled "$(cat "$t/sys/module/motorola_doha_camera/parameters/camss")" 1
doha_expect ok_state "$(state)" ready
doha_expect ok_marker_gone "$(marker)" no
doha_expect ok_counter_cleared "$(count)" none
doha_expect ok_slept_61 "$(cat "$t/n1")" 61   # 1 s before "ready" + 60 s watch
doha_expect ok_no_waiting "$(cat "$t/n02" 2>/dev/null || echo 0)" 0
doha_expect ok_done_logged "$(nlines 'run for 60 s: done')" 1
doha_expect ok_marker_synced "$(grep -c "loading$" "$t/fsync")" 1
doha_expect ok_no_failed_state "$(grep -c ' failed' "$t/setprops")" 0
# the marker is on the disk before the first insmod: a hang in it leaves it
clr; INSMOD_FAIL=v4l2-cci run
doha_expect marker_before_first_insmod "$(marker)" yes
# watch length follows the override
clr; WATCH=5 run
doha_expect watch5_sleeps "$(cat "$t/n1")" 6

# 2. marker present: camera stays off, nothing loaded, marker and counter kept
clr; MARKER0=1 COUNT0=2 run
doha_expect blocked "$(sum)" "0 blocked yes 2"
doha_expect blocked_no_insmod "$(mods)" ""
doha_expect blocked_logged "$(nlines 'not loading: the last attempt')" 1

# 3. switched off: persist prop not 1, kernel command line 0, already loaded
clr; PERSIST=0 run
doha_expect off_prop "$rc [$(state)] [$(mods)] $(marker)" "0 [] [] no"
clr; PERSIST= run
doha_expect off_empty_prop "$rc [$(state)] [$(mods)]" "0 [] []"
clr; BOOTOFF=1 run
doha_expect off_cmdline "$rc [$(mods)] $(nlines 'kernel command line')" "0 [] 1"
clr; LOADED=1 run
doha_expect loaded "$rc [$(mods)] $(marker) $(nlines 'already loaded')" "0 [] no 1"
# these exits come before the marker check: a marker is left as it is, no state
clr; BOOTOFF=1 MARKER0=1 run
doha_expect off_before_marker "$rc [$(state)] $(marker)" "0 [] yes"

# 4. rear camera: s5kgm1 loaded, rear=1 passed, graph needs its node
clr; REAR=1 run
doha_expect rear_modules "$(mods)" "v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5 s5kgm1 motorola-doha-camera "
doha_expect rear_arg "$(grep '^motorola' "$t/insmod")" "motorola-doha-camera rear=1"
doha_expect rear_state "$rc $(state)" "0 ready"
clr; REAR=1 NO_REAR_NODE=1 run
doha_expect rear_graph_incomplete "$(sum) $(nlines 'no complete media graph') $(cat "$t/n02")" "1 failed yes none 1 25"
clr; REAR=1 INSMOD_FAIL=s5kgm1 run
doha_expect rear_insmod_fail "$(sum)" "1 failed yes none"
clr; REAR=1 INSMOD_FAIL=motorola-doha-camera run
doha_expect rear_cci_insmod_fail "$(sum) $(nlines 'insmod motorola-doha-camera rear=1')" "1 failed yes none 1"

# 5. checks before the marker: no marker, nothing loaded, state failed
clr; KID= run
doha_expect noid "$(sum) [$(mods)] $(nlines 'no build ID')" "1 failed no none [] 1"
clr; NOTES=zzz run
doha_expect wrongkernel "$(sum) [$(mods)] $(nlines 'for another kernel')" "1 failed no none [] 1"
clr; VID="0 1 2" run
doha_expect videonodes_extra "$(sum) [$(mods)] $(nlines 'unexpected video nodes')" "1 failed no none [] 1"
clr; VID=0 run
doha_expect videonodes_missing "$(sum) [$(mods)]" "1 failed no none []"
doha_expect die_without_marker_no_hint "$(nlines 'staying off')" 0

# 6. marker can't be written (no dir) or not synced: die, no marker left
clr; NODIR=1 run
doha_expect nowrite "$(sum) [$(mods)] $(nlines "can't write")" "1 failed no none [] 1"
clr; FSYNC_FAIL=loading run
doha_expect nosync "$(sum) [$(mods)]" "1 failed no none []"

# 7. a failing step after the marker: die, marker STAYS, "staying off" logged
for m in v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5 motorola-doha-camera; do
	clr; INSMOD_FAIL=$m run
	doha_expect "insmod_${m}_fail" "$(sum) $(nlines "FAILED: insmod $m") $(nlines 'staying off at the next boots')" "1 failed yes none 1 1"
done
clr; NO_SENSOR=1 run
doha_expect nosensor "$(sum) $(nlines 'sensor does not answer') $(cat "$t/n02")" "1 failed yes none 1 25"
clr; NO_CAMSS=1 run
doha_expect nocamss "$(sum) $(nlines 'enable CAMSS')" "1 failed yes none 1"
clr; NO_MEDIA=1 run
doha_expect nomedia "$(sum) $(nlines 'no complete media graph') $(cat "$t/n02")" "1 failed yes none 1 25"

# 8. HAL fails: counted, marker removed (retry next boot) below MAX_FAILS
clr; HAL=none run
doha_expect nohal "$(sum) $(nlines 'the HAL does not start') $(cat "$t/n02")" "1 failed no 1 1 50"
doha_expect nohal_counter_synced "$(grep -c hal_failures "$t/fsync")" 1
clr; HAL_DIE_AT=1 run
doha_expect died_before_watch "$(sum)" "1 failed no 1"
clr; HAL_DIE_AT=5 run
doha_expect died_in_watch "$(sum) $(nlines 'the HAL stopped') $(nlines '(1 of 3 boots') $(cat "$t/n1")" "1 failed no 1 1 1 5"
clr; HAL_DIE_AT=61 run
doha_expect died_at_last_second "$(sum)" "1 failed no 1"
clr; HAL_DIE_AT=62 run
doha_expect no_death_after_watch "$(sum)" "0 ready no none"
clr; HAL_RESTART_AT=3 run
doha_expect restarted_counts "$(sum) $(nlines 'the HAL stopped')" "1 failed no 1 1"
clr; HAL_DIE_AT=5 COUNT0=1 run
doha_expect second_in_a_row "$(sum) $(nlines '(2 of 3 boots')" "1 failed no 2 1"
# the third in a row: marker stays, counter reset, "staying off" logged
clr; HAL_DIE_AT=5 COUNT0=2 run
doha_expect third_in_a_row "$(sum) $(nlines 'at 3 boots in a row') $(nlines 'staying off at the next boots')" "1 failed yes none 1 1"
clr; HAL=none COUNT0=2 run
doha_expect third_nohal "$(sum)" "1 failed yes none"
# the counter can't be written: die, marker stays (it can't be a retry)
clr; HAL_DIE_AT=5 FSYNC_FAIL=hal_failures run
doha_expect uncountable "$(marker) $rc $(state) $(nlines "can't be counted")" "yes 1 failed 1"

# 9. garbage in the counter file counts as 0; a count past MAX_FAILS is a die.
# A valid 1-3 digit number (123) is a real count, not garbage: past MAX_FAILS,
# so a die (the script's case in hal_failed; the old test lumped it in with
# the garbage and expected a retry).
for c in abc "" 1234 -1 "1 2" 0x1 08 01; do
	clr; COUNT0=$c HAL_DIE_AT=5 run
	doha_expect "garbage_[$c]" "$(sum)" "1 failed no 1"
done
clr; COUNT0=123 HAL_DIE_AT=5 run
doha_expect big_counter_3_digits "$(sum)" "1 failed yes none"
clr; COUNT0=7 HAL_DIE_AT=5 run
doha_expect big_counter "$(sum)" "1 failed yes none"
clr; COUNT0=0 HAL_DIE_AT=5 run
doha_expect zero_counter "$(sum)" "1 failed no 1"

# 10. HAL runs the whole watch: counter reset, also after earlier failures
clr; COUNT0=1 run
doha_expect survive_resets "$(sum)" "0 ready no none"
clr; COUNT0=abc run
doha_expect survive_garbage_removed "$(count)" none

# 11. TERM during the watch (shutdown): no hang, marker removed, counter kept, exit 0
clr; COUNT0=1 TERM_AT=5 run
doha_expect term "$(sum) $(nlines 'stopped while the HAL was starting or running')" "0 ready no 1 1"
doha_expect term_stopped_early "$(cat "$t/n1")" 5

# 12. whole sequence over boots (/data kept): two stops count 1, 2 and retry,
# the third keeps the camera off, the one after is blocked until the marker is
# removed, then MAX_FAILS new tries
clr; HAL_DIE_AT=5 run
doha_expect seq1 "$(sum)" "1 failed no 1"
KEEP=1 HAL_DIE_AT=5 run
doha_expect seq2 "$(sum)" "1 failed no 2"
KEEP=1 HAL_DIE_AT=5 run
doha_expect seq3 "$(sum)" "1 failed yes none"
KEEP=1 HAL_DIE_AT= run
doha_expect seq4_blocked "$(sum) [$(mods)]" "0 blocked yes none []"
rm -f "${t:?}/data/loading"
KEEP=1 HAL_DIE_AT=5 run
doha_expect seq5_after_marker_removed "$(sum)" "1 failed no 1"
KEEP=1 HAL_DIE_AT= run
doha_expect seq6_good_boot "$(sum)" "0 ready no none"

doha_summary "doha-camera.sh selftest"
