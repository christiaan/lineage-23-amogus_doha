#!/bin/bash
# Host selftest of mainline/camera/camera-phone.sh and camera-host.sh
# (doha_android#239/#347/#87, backlog 522). camera-phone.sh runs as root on the
# mainline test image: module load order, enabling the CCI and CAMSS, the media
# graph, capture, the CSID test generator. camera-host.sh pushes the files and
# starts a step over adb. Here camera-phone.sh runs under `sh` in a temp dir
# with its DOHA_CAMERA_* overrides (proc, kmsg, dev, sys, debugfs) and fake
# insmod, media-ctl, v4l2-ctl, dmesg, mount, sleep, sync, which log their argv;
# camera-host.sh runs with a fake adb and python3 and KOUT/TOOLS in the temp dir.
# Touches no phone and loads no module.
# Run: bash mainline/camera/test/camera-scripts-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
phone_src=$here/../camera-phone.sh host_src=$here/../camera-host.sh
cam=$(cd "$here/.." && pwd)
. "$here/../../android/lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "${t:?}"' EXIT
mkdir "$t/bin" "$t/phone"
export TD=$t
# ---- fakes for the phone side ----
cat > "$t/bin/insmod" <<'D'
#!/bin/sh
# insmod FILE [args]: logs, "loads" it into the fake /proc/modules; INSMOD_FAIL = module that fails
m=$(basename "$1" .ko); echo "$m $2" >> "$TD/insmod"
[ "$m" = "$INSMOD_FAIL" ] && exit 1
echo "$m 16384 0 - Live 0x0" | sed 's/^[^ ]*/\L&/; s/-/_/g; s/_ 0 _ Live/ 0 - Live/' >> "$TD/proc/modules"
exit 0
D
cat > "$t/bin/media-ctl" <<'D'
#!/bin/sh
echo "$*" >> "$TD/mc.log"
case $MC_FAIL in ?*) case " $* " in *" $MC_FAIL "*) exit 1 ;; esac ;; esac
case "$3" in
-p) cat "$TD/graph" ;;
-e) echo /dev/null ;;
esac
exit 0
D
cat > "$t/bin/v4l2-ctl" <<'D'
#!/bin/sh
echo "$*" >> "$TD/v4.log"
case $V4_FAIL in ?*) case " $* " in *"$V4_FAIL"*) exit 1 ;; esac ;; esac
n=0 out=
for a in "$@"; do
	case $a in
	--get-fmt-video) echo "	Size Image       : ${FSIZE:-1000}" ;;
	--stream-count=*) n=${a#*=} ;;
	--stream-to=*) out=${a#*=} ;;
	esac
done
[ -n "$out" ] && head -c "${STREAM_BYTES:-$((n * ${FSIZE:-1000}))}" /dev/zero > "$out"
exit 0
D
printf '#!/bin/sh\ncat "$TD/dmesg"\n' > "$t/bin/dmesg"
printf '#!/bin/sh\necho "$*" >> "$TD/mount.log"\n[ -n "$DBG_MOUNTED" ] && echo "debugfs on $DOHA_CAMERA_DBG type debugfs (rw)"\nexit 0\n' > "$t/bin/mount"
printf '#!/bin/sh\nexit 0\n' > "$t/bin/sleep"; cp "$t/bin/sleep" "$t/bin/sync"
chmod +x "$t"/bin/*
cp "$phone_src" "$t/phone/camera-phone.sh"
cp "$t/bin/media-ctl" "$t/bin/v4l2-ctl" "$t/phone/"
export PATH=$t/bin:$PATH

export DOHA_CAMERA_PROC=$t/proc DOHA_CAMERA_KMSG=$t/kmsg DOHA_CAMERA_DEV=$t/dev \
	DOHA_CAMERA_SYS=$t/sys DOHA_CAMERA_DBG=$t/dbg
reset() { # fresh phone: nothing loaded, a doha, no media device
	rm -rf "${t:?}/proc" "${t:?}/dev" "${t:?}/sys" "${t:?}/dbg"
	rm -f "${t:?}"/{insmod,mc.log,v4.log,mount.log,kmsg,out,dmesg,graph} "${t:?}/phone/frames.raw"
	mkdir -p "$t/proc/device-tree" "$t/dev" "$t/sys/module/motorola_doha_camera/parameters" "$t/dbg/clk" "$t/dbg/pm_genpd" "$t/dbg/regulator"
	echo "motorola,doha" > "$t/proc/device-tree/compatible"; : > "$t/proc/modules"; : > "$t/kmsg"; : > "$t/dmesg"
	: > "$t/sys/module/motorola_doha_camera/parameters/camss"
	unset INSMOD_FAIL MC_FAIL V4_FAIL FSIZE STREAM_BYTES DBG_MOUNTED CAM SIZE
}
media() { : > "$t/dev/media0"; graph "${1:-s5k2x5}"; }
graph() { printf -- '- entity 1: msm_csiphy2 (2 pads, 1 link)\n- entity 9: %s 10-0010 (1 pad, 1 link)\n' "$1" > "$t/graph"; }
ph() { rc=0; sh "$t/phone/camera-phone.sh" "$@" > "$t/out" 2>&1 < /dev/null || rc=$?; }
mods() { cut -d' ' -f1 "$t/insmod" 2>/dev/null | tr '\n' ' '; }
has() { grep -cF -- "$1" "$2" 2>/dev/null || true; }

# ---- camera-phone.sh ----
reset; ph
doha_expect usage "$rc $(has 'load        insert the drivers' "$t/out")" "2 1"
reset; ph bogus; doha_expect unknown_step_usage "$rc $(has 'state       clocks' "$t/out")" "2 1"
reset; CAM=side ph load; doha_expect bad_cam "$rc $(has 'CAM is front or rear' "$t/out") [$(mods)]" "1 1 []"
reset; SIZE=big ph load; doha_expect bad_size_syntax "$rc $(has 'SIZE is WxH' "$t/out")" "1 1"
reset; SIZE=1920x1080 ph load; doha_expect front_no_1080p "$rc $(has 'front has no 1920x1080 mode' "$t/out")" "1 1"
reset; CAM=rear SIZE=800x600 ph load; doha_expect rear_no_800x600 "$rc $(has 'rear has no 800x600 mode' "$t/out")" "1 1"

reset; ph load
doha_expect load_front "$rc [$(mods)]" "0 [v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5 ]"
doha_expect load_front_ok_line "$(has 'ok: loaded, nothing enabled' "$t/out")" 1
doha_expect load_debugfs_mounted "$(has "-t debugfs debugfs $t/dbg" "$t/mount.log")" 1
doha_expect load_last_step_in_kmsg "$(cat "$t/kmsg")" "doha-camera-step: insmod s5k2x5"   # each say overwrites the file
ph load; doha_expect load_again_nothing_new "$rc [$(mods)]" "0 [v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5k2x5 ]"
rm "$t/mount.log"; DBG_MOUNTED=1 ph load; doha_expect load_debugfs_not_remounted "$(has debugfs "$t/mount.log")" 0
reset; CAM=rear ph load
doha_expect load_rear "$rc [$(mods)]" "0 [v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss s5kgm1 s5k2x5 ]"
reset; echo "amlogic,other" > "$t/proc/device-tree/compatible"; ph load
doha_expect load_not_doha "$rc $(has 'FAILED: not doha' "$t/out") [$(mods)]" "1 1 []"
reset; INSMOD_FAIL=qcom-camss ph load
doha_expect load_insmod_fails_stops "$rc [$(mods)] $(has 'FAILED: insmod qcom-camss' "$t/out") $(has 'loaded, nothing' "$t/out")" "1 [v4l2-cci videobuf2-dma-sg i2c-qcom-cci qcom-camss ] 1 0"
doha_expect load_fail_in_kmsg "$(has 'doha-camera-step: FAILED: insmod qcom-camss' "$t/kmsg")" 1

# cci
reset; ph cci; doha_expect cci_needs_load "$rc $(has 'FAILED: run load first' "$t/out") [$(mods)]" "1 1 []"
reset; ph load
echo "[ 9.1] s5k2x5 10-0010: chip ID 0x2185" > "$t/dmesg"; rm "$t/insmod"
ph cci; doha_expect cci_front "$rc [$(mods)] [$(cat "$t/insmod")] $(has 'ok: sensor answers' "$t/out")" "0 [motorola-doha-camera ] [motorola-doha-camera ] 1"
ph cci; doha_expect cci_twice "$rc $(has 'FAILED: already enabled' "$t/out")" "1 1"
reset; export CAM=rear; ph load; echo "[ 9.1] s5kgm1 10-0010: chip ID 0x08d1" > "$t/dmesg"; rm "$t/insmod"; ph cci
doha_expect cci_rear_param "$rc $(cat "$t/insmod")" "0 motorola-doha-camera rear=1"
reset; ph load; echo "[ 9.1] s5k2x5 10-0010: chip ID 0x08d1" > "$t/dmesg"; ph cci
doha_expect cci_wrong_chip "$rc $(has 'FAILED: no chip ID' "$t/out")" "1 1"
reset; ph load; : > "$t/dmesg"; INSMOD_FAIL=motorola-doha-camera ph cci
doha_expect cci_insmod_fails "$rc $(has 'FAILED: insmod motorola-doha-camera' "$t/out")" "1 1"

# camss
reset; ph camss; doha_expect camss_needs_cci "$rc $(has 'FAILED: run cci first' "$t/out")" "1 1"
reset; echo "motorola_doha_camera 1 0 - Live 0x0" > "$t/proc/modules"; echo 0 > "$t/sys/module/motorola_doha_camera/parameters/camss"; ph camss
doha_expect camss_no_media "$rc $(has 'FAILED: no CAMSS media device' "$t/out") $(cat "$t/sys/module/motorola_doha_camera/parameters/camss")" "1 1 1"
media; ph camss; doha_expect camss_ok "$rc $(has "ok: $t/dev/media0, s5k2x5 10-0010" "$t/out")" "0 1"
graph s5kgm1; ph camss; doha_expect camss_wrong_sensor "$rc $(has 'FAILED: the sensor is not in the media graph' "$t/out")" "1 1"
CAM=rear ph camss; doha_expect camss_rear_sensor "$rc $(has "ok: $t/dev/media0, s5kgm1 10-0010" "$t/out")" "0 1"

# setup
reset; ph setup; doha_expect setup_needs_camss "$rc $(has 'FAILED: run camss first' "$t/out")" "1 1"
reset; media; ph setup; m=$t/dev/media0
doha_expect setup_front_links "$(grep -- ' -l ' "$t/mc.log" | tr '\n' ';')" \
"-d $m -l 'msm_csiphy2':1->'msm_csid2':0[1];-d $m -l 'msm_csid2':1->'msm_ispif0':0[1];-d $m -l 'msm_ispif0':1->'msm_vfe0_rdi0':0[1];"
doha_expect setup_front_resets_first "$(grep -- ' -r' "$t/mc.log")" "-d $m -r"
doha_expect setup_front_format_count "$(grep -c -- ' -V ' "$t/mc.log")" 8
doha_expect setup_front_first_format "$(grep -- ' -V ' "$t/mc.log" | head -1)" "-d $m -V 's5k2x5 10-0010':0[fmt:SGRBG10_1X10/2880x2160 field:none]"
doha_expect setup_front_last_format "$(grep -- ' -V ' "$t/mc.log" | tail -1)" "-d $m -V 'msm_vfe0_rdi0':0[fmt:SGRBG10_1X10/2880x2160 field:none]"
doha_expect setup_ok "$rc $(has 'ok: graph set' "$t/out")" "0 1"
reset; media s5kgm1; CAM=rear ph setup
doha_expect setup_rear_phy0 "$(grep -c "msm_csiphy0" "$t/mc.log") $(grep -c "msm_csid0" "$t/mc.log") $(grep -c msm_csiphy2 "$t/mc.log")" "3 4 0"
doha_expect setup_rear_format "$(grep -- ' -V ' "$t/mc.log" | head -1 | grep -o "fmt:[^ ]*")" "fmt:SGRBG10_1X10/4000x3000"
reset; media s5kgm1; CAM=rear SIZE=1920x1080 ph setup
doha_expect setup_rear_1080p "$rc $(grep -- ' -V ' "$t/mc.log" | tail -1 | grep -o "fmt:[^ ]*")" "0 fmt:SGRBG10_1X10/1920x1080"
reset; media; MC_FAIL=-r ph setup; doha_expect setup_reset_fails "$rc $(has 'FAILED: reset links' "$t/out")" "1 1"
reset; media; MC_FAIL="'msm_ispif0':1->'msm_vfe0_rdi0':0[1]" ph setup
doha_expect setup_last_link_fails "$rc $(has 'FAILED: link ispif0' "$t/out") $(grep -c -- ' -V ' "$t/mc.log")" "1 1 0"

# capture
reset; ph capture; doha_expect capture_needs_camss "$rc $(has 'FAILED: run camss first' "$t/out")" "1 1"
reset; media; ph capture
doha_expect capture_front_default "$rc $(has 'ok: 5 frames of 1000 bytes' "$t/out") $(stat -c %s "$t/phone/frames.raw")" "0 1 5000"
doha_expect capture_front_argv "$(sed -n 1p "$t/v4.log")|$(grep -- --stream-mmap "$t/v4.log")" \
"-d /dev/null --set-fmt-video=width=2880,height=2160,pixelformat=pgAA|-d /dev/null --stream-mmap=4 --stream-count=5 --stream-to=frames.raw --verbose"
reset; media; ph capture 3; doha_expect capture_n "$rc $(stat -c %s "$t/phone/frames.raw")" "0 3000"
reset; media s5kgm1; CAM=rear ph capture 2
doha_expect capture_rear_size "$rc $(sed -n 1p "$t/v4.log" | grep -o 'width=[0-9]*,height=[0-9]*')" "0 width=4000,height=3000"
reset; media; STREAM_BYTES=10 ph capture 2
doha_expect capture_short_file "$rc $(has 'FAILED: frames.raw is 10 bytes, expected 2000' "$t/out")" "1 1"
# frame count 1..99, refused before the stream (phone sh is 32-bit: n * fsize wraps from 144)
for a in 0 100 144 007 x 3000000000; do
	reset; media; ph capture "$a"
	doha_expect "capture_n_refused_${a:-empty}" "$rc $(has 'FAILED: usage: capture' "$t/out") $(test -e "$t/v4.log" && grep -c stream "$t/v4.log" || echo 0)" "1 1 0"
done
reset; media; ph capture 99; doha_expect capture_n_99 "$rc" 0
reset; media; V4_FAIL=--set-fmt-video ph capture; doha_expect capture_format_fails "$rc $(has 'FAILED: format' "$t/out")" "1 1"

# tpg
reset; media; for a in "" "4" "1 2" "x"; do ph tpg $a; doha_expect "tpg_usage[$a]" "$rc $(has 'usage: tpg CSID(0-3) [VFE(0-1)]' "$t/out")" "1 1"; done
reset; media; STREAM_BYTES=12960000 ph tpg 1
doha_expect tpg_links "$(grep -- ' -l ' "$t/mc.log" | tr '\n' ';')" \
"-d $m -l 'msm_csid1':1->'msm_ispif0':0[1];-d $m -l 'msm_ispif0':1->'msm_vfe0_rdi0':0[1];"
doha_expect tpg_pattern_on_then_off "$(grep -- ' -c ' "$t/v4.log" | tr '\n' ';')" "-d /dev/null -c test_pattern=1;-d /dev/null -c test_pattern=0;"
doha_expect tpg_ok "$rc $(has 'ok: 5 frames' "$t/out")" "0 1"
doha_expect tpg_1080p_format "$(grep -c 'fmt:SGRBG10_1X10/1920x1080' "$t/mc.log")" 4
reset; media; STREAM_BYTES=12960000 ph tpg 3 1
doha_expect tpg_vfe1 "$rc $(grep -c "msm_vfe1_rdi0" "$t/mc.log") $(grep -c "msm_vfe0" "$t/mc.log")" "0 2 0"
reset; media; STREAM_BYTES=5 ph tpg 0; doha_expect tpg_short "$rc $(has 'FAILED: frames.raw is 5 bytes' "$t/out")" "1 1"
reset; media; V4_FAIL=test_pattern=1 ph tpg 0; doha_expect tpg_pattern_fails "$rc $(has 'FAILED: test pattern' "$t/out")" "1 1"

# ctrl, state
reset; media; ph ctrl exposure=100
doha_expect ctrl_set_then_list "$rc|$(tr '\n' ';' < "$t/v4.log")" "0|-d /dev/null -c exposure=100;-d /dev/null -L;"
ph ctrl; doha_expect ctrl_list_only "$rc $(tail -1 "$t/v4.log")" "0 -d /dev/null -L"
V4_FAIL=exposure=1 ph ctrl exposure=1; doha_expect ctrl_fails "$rc $(has 'FAILED: control exposure=1' "$t/out")" "1 1"
reset; ph ctrl; doha_expect ctrl_needs_camss "$rc $(has 'FAILED: run camss first' "$t/out")" "1 1"
reset
echo "camss_ahb 1 1 19200000 0" > "$t/dbg/clk/clk_summary"
printf 'camss_pd\n x\n y\n' > "$t/dbg/pm_genpd/pm_genpd_summary"
printf ' cam_vio 1\n  c\n d\n' > "$t/dbg/regulator/regulator_summary"
ph state; doha_expect state_reads_debugfs "$rc $(has 'camss_ahb 1 1 0' "$t/out") $(has camss_pd "$t/out") $(has cam_vio "$t/out")" "0 1 1 1"

# ---- camera-host.sh ----
kout=$t/kout tools=$t/tools
mkdir -p "$kout/doha-camera-modules" "$tools"
: > "$kout/doha-camera-modules/a.ko"; : > "$kout/doha-camera-modules/b.ko"
id=0123456789abcdef0123456789abcdef01234567
echo $id > "$kout/doha-camera-modules/kernel-build-id"
cat > "$t/bin/adb" <<'D'
#!/bin/bash
# logs every call as |-separated argv; exec-out prints an ELF note with build ID $HAVE_ID
{ printf '%s|' "$@"; echo; } >> "$TD/adb.log"
case "$*" in
*"exec-out cat /sys/kernel/notes"*)
	printf 'junk'; printf '\x04\0\0\0\x14\0\0\0\x03\0\0\0GNU\0'
	[ -n "$HAVE_ID" ] && for ((i = 0; i < 40; i += 2)); do printf "\\x${HAVE_ID:$i:2}"; done ;;
*" pull "*) for last; do :; done; : > "$last" ;;
esac
exit 0
D
printf '#!/bin/sh\necho "$*" >> "$TD/py.log"\n' > "$t/bin/python3"
chmod +x "$t/bin/adb" "$t/bin/python3"
hs() { rc=0; rm -f "$t/adb.log" "$t/py.log"; KOUT=$kout TOOLS=$tools SERIAL=${SERIAL-S1} bash "$host_src" "$@" > "$t/out" 2>&1 < /dev/null || rc=$?; }
D=/data/local/tmp/camera
export HAVE_ID=$id
hs push
doha_expect host_push_argv "$rc|$(tr '\n' ' ' < "$t/adb.log")" \
"0|-s|S1|root| -s|S1|wait-for-device| -s|S1|exec-out|cat|/sys/kernel/notes| -s|S1|shell|mkdir|-p|$D| -s|S1|push|$kout/doha-camera-modules/a.ko|$kout/doha-camera-modules/b.ko|$tools/media-ctl|$tools/v4l2-ctl|$cam/camera-phone.sh|$D/| -s|S1|shell|chmod|755|$D/media-ctl|$D/v4l2-ctl|$D/camera-phone.sh| "
HAVE_ID=ffffffffffffffffffffffffffffffffffffffff hs push
doha_expect host_push_wrong_kernel_refused "$rc $(has REFUSED "$t/out") $(has '|push|' "$t/adb.log")" "1 1 0"
HAVE_ID=ffffffffffffffffffffffffffffffffffffffff FORCE=1 hs push
doha_expect host_push_force "$rc $(has '|push|' "$t/adb.log")" "0 1"
HAVE_ID= hs push; doha_expect host_push_phone_id_unknown "$rc $(has 'build ID unknown' "$t/out")" "1 1"
mv "$kout/doha-camera-modules/kernel-build-id" "$t/id.bak"; hs push
doha_expect host_push_no_id_file "$rc $(has "modules are for unknown" "$t/out")" "1 1"
FORCE=1 hs push; doha_expect host_push_no_id_file_force "$rc" 0
mv "$t/id.bak" "$kout/doha-camera-modules/kernel-build-id"
SERIAL= hs push; doha_expect host_no_serial_no_s_flag "$rc $(has '|-s|' "$t/adb.log") $(head -1 "$t/adb.log")" "0 0 root|"

for s in load cci camss setup state; do
	hs $s; doha_expect "host_step_$s" "$rc $(cat "$t/adb.log")" "0 -s|S1|shell|CAM=front SIZE= $D/camera-phone.sh|$s|"
done
hs capture 3; doha_expect host_capture_arg "$(cat "$t/adb.log")" "-s|S1|shell|CAM=front SIZE= $D/camera-phone.sh|capture|3|"
hs tpg 2 1; doha_expect host_tpg_args "$(cat "$t/adb.log")" "-s|S1|shell|CAM=front SIZE= $D/camera-phone.sh|tpg|2|1|"
hs ctrl exposure=5; doha_expect host_ctrl_arg "$(cat "$t/adb.log")" "-s|S1|shell|CAM=front SIZE= $D/camera-phone.sh|ctrl|exposure=5|"
CAM=rear SIZE=1920x1080 hs capture; doha_expect host_cam_size "$(cat "$t/adb.log")" "-s|S1|shell|CAM=rear SIZE=1920x1080 $D/camera-phone.sh|capture|"
SERIAL= hs load; doha_expect host_step_no_serial "$(cat "$t/adb.log")" "shell|CAM=front SIZE= $D/camera-phone.sh|load|"

hs pull "$t/o" --width 4000
doha_expect host_pull "$rc|$(cat "$t/adb.log")|$(cat "$t/py.log")" \
"0|-s|S1|pull|$D/frames.raw|$t/o/frames.raw||$cam/raw10.py $t/o/frames.raw $t/o/frame --width 4000"
hs pull; doha_expect host_pull_needs_outdir "$([ $rc != 0 ] && echo fail) $(has 'usage:' "$t/out") $(test -e "$t/adb.log" && echo adb)" "fail 1 "

hs; doha_expect host_usage "$rc $(has 'Usage: camera-host.sh push' "$t/out") $(test -e "$t/adb.log" && echo adb)" "2 1 "
hs frobnicate; doha_expect host_unknown_step "$rc $(has 'Host side of the front camera' "$t/out")" "2 1"

doha_summary "camera-phone.sh and camera-host.sh selftest"
