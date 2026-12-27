#!/bin/bash
# Drift lock for pmi632-pause-test.c (doha_android#302): every BEGIN/END block
# of the test must equal the driver text in patch 0241 or 0242 (added + context
# lines), and the "apply writes" block the same in the kernel file when
# ~/android/doha-mainline-kernel has it (else that block is not checked).
#   pmi632-pause-drift.sh [selftest]
d=$(cd "$(dirname "$0")" && pwd)
t=$d/pmi632-pause-test.c
p=$(ls "$d"/../patches/0241-*.patch)
p2=$(ls "$d"/../patches/0242-*.patch)
K=${KERNEL_TREE:-$HOME/android/doha-mainline-kernel}
f=drivers/power/supply/qcom_pmi632_charger.c

# blk NAME: lines of the test block
blk() { sed -n "/^\/\* ---- BEGIN $1 ---- \*\//,/^\/\* ---- END $1/{//!p}" "$t"; }
# the patch's new side: no removed lines, no hunk headers, one column stripped
new=$(mktemp); new2=$(mktemp); trap 'rm -rf "$w" "$new" "$new2"' EXIT
newside() { sed -n '/^diff --git/,$p' "$1" | sed '/^-/d;/^@@/d;/^\\/d;/^diff\|^index\|^+++/d;s/^.//'; }
newside "$p" > "$new"
newside "$p2" > "$new2"
# ext NTH START END: nth START line of the new side through the next END line
ext() {
	local n=$1 s=$(grep -n -m"$1" -e "$2" "$new" | tail -1 | cut -d: -f1)
	[ -n "$s" ] || return 0
	tail -n +"$s" "$new" | sed "/$3/q"
}
# ext2: the same on patch 0242's new side (first START line through END)
ext2() {
	local s=$(grep -n -m1 -e "$1" "$new2" | cut -d: -f1)
	[ -n "$s" ] || return 0
	tail -n +"$s" "$new2" | sed "/$2/q"
}
rc=0
cmp_blk() { # NAME expected-file
	if blk "$1" | diff -u "$2" - > /dev/null; then echo "ok   $1"
	else echo "DRIFT $1: test copy differs from the source"; blk "$1" | diff -u "$2" - | head -20; rc=1; fi
}
w=$(mktemp -d)
ext 1 'Above the float voltage: pause' 'ZZZ' | sed '/^$/,$d' > "$w/h"
{ ext 1 '^	if (vbat > VBAT_OV_FAULT_UV) {$' '^	}$'; cat "$w/h"; } > "$w/fp"
cmp_blk "0241 fault+pause" "$w/fp"
ext 2 '^	if (vbat > VBAT_OV_FAULT_UV) {$' '^	}$' > "$w/on"
cmp_blk "0241 on" "$w/on"
ext 1 '^	chg->control = CTRL_ON;$' 'reason\[0\] = 0;' > "$w/rs"
cmp_blk "0241 on resets" "$w/rs"
ext2 'WARN_ON_ONCE(!allow_control' 'WARN_ON_ONCE' > "$w/pg"
cmp_blk "0242 pet guard" "$w/pg"
ext2 'Charging is off (read back)' 'pmi632_wdog_pet(chg);' > "$w/pp"
cmp_blk "0242 pause pet" "$w/pp"
if [ -r "$K/$f" ] && git -C "$K" rev-parse -q --verify p1223q > /dev/null; then
	git -C "$K" show "p1223q:$f" | sed -n '/^static int pmi632_apply(/,/^}/p' |
		sed -n '/^\tint fv = /p;/^\tint fcc = /p;/Limits before the enable/,/CHGR_CHARGING_ENABLE_BIT);/p' |
		sed 's/FCC_MAX_UA/1000000/' > "$w/ap"
	cmp_blk "apply writes" "$w/ap"
else echo "skip apply writes (no kernel tree)"; fi
exit $rc
