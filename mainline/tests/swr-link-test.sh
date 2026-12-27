#!/bin/bash
# Host test of patch 0280 (doha_android#224): the SoundWire controller driver's
# own suspend, resume and reset functions, taken from the patch, on a model of
# the data pin, the wake irq and the link. The TX bus must never stay dead.
# The old side of the patch runs too and has to fail, or the model is no good.
#   swr-link-test.sh        (needs gcc, no phone)
# Not tested here: the probe, the hardware's answer to a reset, locking, and everything
# outside the functions listed below.
set -eu
d=$(cd "$(dirname "$0")" && pwd)
p=$(ls "$d"/../patches/0280-*.patch)
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
# one side of the patch, one column stripped; it was made with whole functions
side() { sed -n '/^diff --git/,$p' "$p" | sed "/^$1/d;/^@@/d;/^diff\|^index\|^+++\|^---/d;/^-- \$/,\$d;s/^.//"; }
build() { # old|new marker-to-drop
	local f
	mkdir "$w/$1"; side "$2" > "$w/$1/side"
	for f in swrm_wait_for_frame_gen_enabled qcom_swrm_reset qcom_swrm_restart_link \
		 qcom_swrm_get_pins qcom_swrm_retry_later qcom_swrm_retry_work \
		 swrm_runtime_resume swrm_runtime_suspend; do
		sed -n "/^static .*\\b$f(struct [^;]*\$/,/^}/p" "$w/$1/side" > "$w/$1/f"
		if [ ! -s "$w/$1/f" ] || [ "$(tail -1 "$w/$1/f")" != "}" ]; then
			case $1:$f in old:qcom_swrm_restart_link | old:qcom_swrm_get_pins | old:qcom_swrm_retry_*) continue ;; esac
			echo "FAIL $f not found on the $1 side of the patch"; exit 1
		fi
		cat "$w/$1/f" >> "$w/$1/driver.inc"
	done
	# the names of the pin states, from the device tree part
	set -- "$1" $(sed -n 's/^\t*pinctrl-names = "\(.*\)", "\(.*\)";/\1 \2/p' "$w/$1/side")
	[ $# = 3 ] || { echo "FAIL no pin state names on the $1 side"; exit 1; }
	gcc -std=gnu11 -Wall -Wextra -Werror -Wno-pointer-sign -fsanitize=address,undefined -fno-sanitize-recover=all \
		$([ "$1" = old ] || echo -DNEW) -DPIN_RUN="\"$2\"" -DPIN_STOP="\"$3\"" \
		-I"$w/$1" "$d/swr-link-test.c" -o "$w/$1/t"
}
build old '+'
build new '-'
"$w/old/t" > "$w/old.txt" && { echo "FAIL the old driver passes: the model misses the fault"; exit 1; }
for t in "100 recordings: the microphone" "the wake irq is off while" "back after reset 1:" "no lasting runtime PM error" "a start with a reset: no deadlock"; do
	grep -q "^FAIL .*$t" "$w/old.txt" || { echo "FAIL the old driver should fail '$t'"; cat "$w/old.txt"; exit 1; }
done
echo "PASS the driver before 0280 shows the faults ($(grep -c ^FAIL "$w/old.txt") checks fail)"
"$w/new/t"
