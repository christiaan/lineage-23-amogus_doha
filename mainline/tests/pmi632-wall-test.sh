#!/bin/bash
# Host test of the wall charger limits in qcom_pmi632_charger (patches 0275 and
# 0278, doha_android#302): the driver's own functions, taken from the patches, run on
# fake registers. A PC must never get more than 500 mA.
#   pmi632-wall-test.sh        (needs gcc and patch, no phone)
# Not tested here: locking, the notifier and everything outside the three
# groups of functions listed below.
set -eu
d=$(cd "$(dirname "$0")" && pwd)
p=$(ls "$d"/../patches/0275-*.patch)
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
# the patch's new side, one column stripped
sed -n '/^diff --git/,$p' "$p" | sed '/^-/d;/^@@/d;/^diff\|^index\|^+++/d;s/^.//' > "$w/new.c"
# 0278 only changes lines that 0275 added, so it applies to that side
patch -s --no-backup-if-mismatch "$w/new.c" "$(ls "$d"/../patches/0278-*.patch)" ||
	{ echo "FAIL 0278 does not apply to 0275's side"; exit 1; }
{
	# defines the patch adds; those it only has as context are in the harness
	grep -E '^#define +(USBIN_(APSD|HVDCP|AICL|SUSPEND_ON|UV_RT|COLLAPSE_RT)|TYPEC_|WALL_|FCC_MAX_UA|FCC_USB_UA)' "$w/new.c"
	sed -n '/^enum pmi632_source {/,/^};/p;/^static const char \*const pmi632_source_names/,/^};/p' "$w/new.c"
	for f in pmi632_input_usb pmi632_input_wall pmi632_choose_input; do
		sed -n "/^static .*$f(struct/,/^}/p" "$w/new.c"
	done
	sed -n '/^static enum pmi632_source pmi632_get_source(/,/^}/p' "$w/new.c"
} > "$w/raw.inc"
# get_source is used by choose_input: put it in front
{ sed -n '/^#define/p;/^enum/,/^};/p;/^static const char/,/^};/p' "$w/raw.inc"
  echo '#include "glue.h"'
  sed -n '/^static enum pmi632_source pmi632_get_source(/,/^}/p' "$w/raw.inc"
  sed '/^static enum pmi632_source pmi632_get_source(/,/^}/d;/^#define/d;/^enum/,/^};/d;/^static const char/,/^};/d' "$w/raw.inc"
} > "$w/driver.inc"
for f in pmi632_get_source pmi632_choose_input pmi632_input_usb pmi632_input_wall; do
	grep -q "$f(struct pmi632_chg" "$w/driver.inc" || { echo "FAIL $f not found in the patch"; exit 1; }
done
sed -n '/^\/\* BEGIN glue/,/^\/\* END glue/p' "$d/pmi632-wall-test.c" > "$w/glue.h"
gcc -std=gnu11 -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
	-I"$w" "$d/pmi632-wall-test.c" -o "$w/t"
"$w/t"
