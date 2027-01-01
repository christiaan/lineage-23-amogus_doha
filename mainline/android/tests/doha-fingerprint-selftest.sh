#!/bin/bash
# Host selftest of rootdir/fingerprint/doha-fingerprint.sh (doha_android#130):
# the drivers' order, the kernel check, the report on every way out, and that
# doha-fingerprint.rc starts nothing without fps_id=fpc. Fake insmod, getprop,
# setprop and xxd; touches no phone and loads no module.
# Run: bash mainline/android/tests/doha-fingerprint-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
r=$here/../device/motorola/amogus_doha_mainline/rootdir/fingerprint
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "${t:?}"' EXIT
mkdir "$t/bin"
printf '#!/bin/sh\ncat "$TD/prop.$1" 2>/dev/null; exit 0\n' > "$t/bin/getprop"
printf '#!/bin/sh\necho "$1=$2" >> "$TD/set"\n' > "$t/bin/setprop"
printf '#!/bin/sh\ncat "$2"\n' > "$t/bin/xxd"
cat > "$t/bin/insmod" <<'D'
#!/bin/sh
echo "${1##*/}" >> "$TD/insmod"
[ "${1##*/}" != "$FAIL" ] || exit 1
case $1 in
*fpc1020*) [ -n "$NO_SENSOR" ] || { mkdir -p "$TD/sys/class/fingerprint/fpc1020"; : > "$TD/sys/class/fingerprint/fpc1020/irq"; } ;;
*qseecom*) [ -n "$NO_NODE" ] || ln -s /dev/null "$TD/node" ;;
esac
D
chmod +x "$t"/bin/*
# go NAME WANT_SET WANT_INSMOD [ENV=...]
go() {
	local n=$1 set=$2 ins=$3; shift 3
	export TD=$t/d; rm -rf "$TD"; mkdir -p "$TD/m" "$TD/sys/kernel"; : > "$TD/set"; : > "$TD/insmod"
	echo abcd > "$TD/m/kernel-build-id"; echo 00abcd00 > "$TD/sys/kernel/notes"
	echo fpc > "$TD/prop.ro.boot.product.hardware.sku"
	mkdir "$TD/ta"; : > "$TD/ta/fpctzapp.mdt"; : > "$TD/ta/cmnlib.mdt"
	[ -z "${PRE:-}" ] || eval "$PRE"
	env PATH="$t/bin:$PATH" DOHA_FP_M="$TD/m" DOHA_FP_SYS="$TD/sys" DOHA_FP_NODE="$TD/node" DOHA_FP_TA="$TD/ta" DOHA_FP_WAIT=1 "$@" \
		sh "$r/doha-fingerprint.sh" > "$TD/out" 2>&1
	doha_expect "$n" "$(tr '\n' ' ' < "$TD/set")/ $(tr '\n' ' ' < "$TD/insmod")" "$set/ $ins"
}
P=vendor.doha.fp.modules
B="fpc1020-tee.ko qcom_qseecom_app.ko "
go "both drivers, the sensor's first" "$P=1 " "$B" X=1
go "the first one fails" "$P=failed " "fpc1020-tee.ko " FAIL=fpc1020-tee.ko
go "the second one fails" "$P=failed " "$B" FAIL=qcom_qseecom_app.ko
go "no node" "$P=failed " "$B" NO_NODE=1
go "the sensor's driver doesn't probe" "$P=failed " "$B" NO_SENSOR=1
PRE='echo ffff > "$TD/sys/kernel/notes"' go "another kernel" "$P=failed " "" X=1
PRE='rm "$TD/m/kernel-build-id"' go "no build ID" "$P=failed " "" X=1
PRE='rm -r "$TD/ta"' go "modem partition not mounted" "$P=failed " "" X=1
PRE='rm "$TD/ta/cmnlib.mdt"' go "a trustlet is missing" "$P=failed " "" X=1
PRE='echo XT2019 > "$TD/prop.ro.boot.product.hardware.sku"' go "the boot loader's own SKU" "$P=failed " "" X=1
PRE='rm "$TD/prop.ro.boot.product.hardware.sku"' go "no SKU" "$P=failed " "" X=1
PRE='echo 0 > "$TD/prop.ro.boot.doha.fingerprint"' go "off on the command line" "" "" X=1
PRE='mkdir -p "$TD/sys/module/fpc1020_tee" "$TD/sys/module/qcom_qseecom_app" "$TD/sys/class/fingerprint/fpc1020"; : > "$TD/sys/class/fingerprint/fpc1020/irq"; ln -s /dev/null "$TD/node"' \
	go "already loaded" "$P=1 " "" X=1

# The chain in the rc: only fps_id=fpc starts the drivers, only their report
# the listeners, only both listeners the HAL.
starts() { awk -v s="$1" '/^(on|service) / { a = $0 } $1 == "start" && $2 == s { print a }' "$r/doha-fingerprint.rc"; }
doha_expect "what starts the drivers" "$(starts vendor.doha_fingerprint)" "on property:ro.vendor.hw.fps_id=fpc && property:vendor.doha.fp.data=1"
for s in tz_rpmb tz_time; do doha_expect "what starts $s" "$(starts vendor.$s)" "on property:$P=1"; done
doha_expect "what starts the HAL" "$(starts vendor.fps_hal)" "on property:vendor.doha.tz.rpmb=1 && property:vendor.doha.tz.time=1"
# The SKU: settled at "on init", without a property trigger, which init looks at
# only after "on boot"; and nothing sets one on other phones.
m=$r/../init.doha.rc
doha_expect "fps_id at init" "$(awk '/^(on|service) / { a = $0; next } a == "on init" && /fps/ { $1 = $1; print }' "$m" | grep -v '^#')" "exec_start doha_fps_id
setprop ro.vendor.hw.fps_id \${vendor.doha.fps_id:-none}
trigger doha-fps-id"
doha_expect "the wait for it ends" "$(awk '/^(on|service) / { a = $2 } a == "doha_fps_id" && $1 == "timeout_period" { print $2 }' "$m")" 5
doha_expect "what sets the SKU" "$(awk '/^(on|service) / { a = $0 } /setprop ro.boot.product.hardware.sku/ { print a ": " $3 }' "$m" "$r/doha-fingerprint.rc")" "on doha-fps-id && property:ro.vendor.hw.fps_id=fpc: fpc"
# prints the services that have an option
with() { awk -v o="$1" '/^(on|service) / { s = $2 } $0 ~ "^ +" o "$" { print s }' "$r/doha-fingerprint.rc" | tr '\n' ' '; }
doha_expect "listeners stay to the end of a shutdown" "$(with 'shutdown critical')" "vendor.tz_rpmb vendor.tz_time "
doha_expect "no restart of the drivers and the HAL" "$(with oneshot)" "vendor.doha_fingerprint vendor.fps_hal "
doha_expect "services that aren't disabled" "$(awk '/^service / { if (s && !d) print s; s = $2; d = 0 } /^ +disabled/ { d = 1 } END { if (s && !d) print s }' "$r/doha-fingerprint.rc")" ""
doha_summary doha-fingerprint-selftest
