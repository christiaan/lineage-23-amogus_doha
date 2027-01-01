#!/bin/bash
# Host test of the battery level in qcom_pmi632_charger (doha_android#302):
# learning the full capacity, the one point a minute limit and the recharge
# threshold (patches 0291-0293). The driver is put together from the patches
# in ../patches, and its own functions run on a fake battery and fake clocks.
#   pmi632-learn-test.sh                 simulated batteries (needs gcc, git)
#   pmi632-learn-test.sh before          the same batteries, driver without these patches
#   pmi632-learn-test.sh replay TRIAL29 TRIAL30
#       the charge log of 2026-12-29/30 through the driver before and after
#       these patches (dirs ~/doha/mainline/logs/trial-1229 and trial-1230)
#   PATCHES=dir ...                      take the patches from another directory
# Not tested here: locking, reading the QG registers, the charger hardware.
set -eu
d=$(cd "$(dirname "$0")" && pwd)
P=${PATCHES:-$d/../patches}
f=drivers/power/supply/qcom_pmi632_charger.c
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT

# driver UPTO DIR: the driver after the patches up to number UPTO
driver() {
	local p
	mkdir -p "$2"; git -C "$2" init -q .
	for p in "$P"/[0-9]*.patch; do
		n=$(basename "$p"); [ "${n%%-*}" -le "$1" ] || break
		grep -q "^+++ b/$f" "$p" || continue
		git -C "$2" apply --include="$f" "$(realpath "$p")" ||
			{ echo "FAIL $n does not apply to the driver"; exit 1; }
	done
}

# extract DIR: declarations, tables and the struct, then the level functions
extract() {
	local s=$1/$f o=$1/driver.inc n
	sed -n '/^\/\* Offsets from the charger/,/^struct pmi632_chg {/p' "$s" > "$o"
	sed -n '/^struct pmi632_chg {/,/^};/p' "$s" | tail -n +2 >> "$o"
	grep -E '^#define (BAT_DESIGN_|QG_RAW|QG_V_M|QG_I_M)' "$s" >> "$o"
	echo '#include "mock.h"' >> "$o"
	for n in pmi632_qg_uv pmi632_capacity pmi632_ocv_uv pmi632_ocv_select \
		pmi632_full_nah pmi632_nah_pct pmi632_cc_pct pmi632_cc_nah \
		pmi632_uv_plausible pmi632_s3_ref pmi632_cc_saved_check \
		pmi632_cc_pending_pct pmi632_cc_start pmi632_cc_stop \
		pmi632_set_full pmi632_learn pmi632_cc_count pmi632_cc_limit \
		pmi632_cc_resume_anchor pmi632_cc_update cc_saved_show \
		cc_saved_store cc_full_show cc_full_store pmi632_bat_capacity \
		pmi632_set_recharge; do
		awk -v n="$n" '
			!on && $0 ~ "^static [a-z_0-9 ]*[ *]" n "\\(" { buf = ""; on = 1 }
			on { buf = buf $0 "\n"
			     if (/;$/ && !body) { on = 0; next }	# a prototype
			     if (/^{/) body = 1
			     if (/^}/) { printf "%s\n", buf; exit } }' "$s" >> "$o"
	done
}

cc() { # DIR OUT flags...
	local dir=$1 out=$2; shift 2
	gcc -std=gnu11 -O1 -g -Wall -Wextra -Werror -Wno-unused-function \
		-Wno-unused-const-variable -Wno-unused-parameter -Wno-unused-variable -Wno-sign-compare \
		-fsanitize=address,undefined -fno-sanitize-recover=all \
		"$@" -I"$dir" "$d/pmi632-learn-test.c" -o "$out" -lm
}
sed -n '/^\/\* BEGIN mock/,/^\/\* END mock/p' "$d/pmi632-learn-test.c" > "$w/mock.h"

driver 293 "$w/new"; extract "$w/new"; cp "$w/mock.h" "$w/new"
for n in pmi632_learn pmi632_set_full cc_full_store pmi632_set_recharge pmi632_cc_update; do
	grep -q "$n(struct" "$w/new/driver.inc" || { echo "FAIL $n not found in the patches"; exit 1; }
done
# Nothing that controls the charger may look at the level or the capacity
for n in pmi632_apply pmi632_check pmi632_control_on pmi632_choose_input pmi632_get_source \
	pmi632_monitor pmi632_set_recharge pmi632_input_usb pmi632_input_wall; do
	b=$(awk -v n="$n" '$0 ~ "^static .*[ *]" n "\\(" { on = 1; buf = "" }
		on { buf = buf $0 "\n"; if (/;$/ && buf !~ /\n{/) on = 0
		     if (/^}/) { printf "%s", buf; exit } }' "$w/new/$f")
	[ -n "$b" ] || { echo "FAIL $n not found"; exit 1; }
	if grep -nE '>(cc|cl)_|full_uah|capacity|pmi632_(cc|learn|nah)|_pct' <<< "$b"; then
		echo "FAIL $n uses the level or the learned capacity"; exit 1
	fi
done
echo "ok   the charge control doesn't use the level or the capacity"
cc "$w/new" "$w/t" -DNEW
if [ -n "${1:-}" ]; then
	driver 290 "$w/old"; extract "$w/old"; cp "$w/mock.h" "$w/old"
	cc "$w/old" "$w/told"
fi
if [ "${1:-}" = before ]; then "$w/told" | grep before; exit 0; fi
if [ "${1:-}" = replay ]; then
	"$w/told" replay "$2" "$3" > "$w/o.txt"
	"$w/t" replay "$2" "$3" > "$w/n.txt"
	python3 -I - "$w/o.txt" "$w/n.txt" <<'P'
import sys
def rd(f):
    d = {}
    for l in open(f):
        p = l.split()
        if p and p[0] == "row":
            d.setdefault(int(p[1]), []).append(p[2:])
        elif p and p[0] == "night:":
            print("old" if f == sys.argv[1] else "new", l.strip())
        elif f == sys.argv[2]:
            print(l.strip())
    return d
o, n = rd(sys.argv[1]), rd(sys.argv[2])
c = sorted(n)
k = next(i for i, r in enumerate(o[1]) if r[1] == "Full")
d = max(abs(int(r[2]) - int(r[3])) for r in o[1][:k])
print("check: old driver replayed until the first Full: at most %d points from the log" % d)
# After it the log says when the level was corrected, a sample a minute does not
print("time status by-charge old(log) " + " ".join("new%d" % i for i in c))
for i, r in enumerate(o[1]):
    if r[-1] == "1" or i == k:
        print(r[0], r[1], r[4], r[2], *[n[j][i][3] for j in c])
def err(rows, x): return max(abs(int(r[x]) - float(r[4])) for r in rows)
def jump(rows, x): return max(abs(int(b[x]) - int(a[x])) for a, b in zip(rows, rows[1:]))
print("largest error, points: old %.0f, new" % err(o[1], 2), *["%.0f" % err(n[j], 3) for j in c])
print("largest step in a minute: old %d, new" % jump(o[1], 2), *[jump(n[j], 3) for j in c])
P
	exit 0
fi
"$w/t"
