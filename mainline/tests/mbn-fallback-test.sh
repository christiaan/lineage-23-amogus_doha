#!/bin/bash
# Host test of mbn_fallback (doha_android#240): the service's own source on a
# fake modem (mbn-fallback-test.c). Needs gcc, no phone.
#   mbn-fallback-test.sh
# Not tested here: SELinux, init's triggers, and what a real modem does
# when a profile is activated.
set -eu
d=$(cd "$(dirname "$0")" && pwd)
s=$d/../android/device/motorola/amogus_doha_mainline
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
# bionic's header, as far as the service uses it
mkdir "$w/sys"
cat > "$w/sys/system_properties.h" <<'H'
#define PROP_VALUE_MAX 92
#define PROP_NAME_MAX 32
int __system_property_get(const char *name, char *value);
int __system_property_set(const char *name, const char *value);
H
gcc -std=gnu11 -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
	-DMBN_FALLBACK_NO_LIBLOG -I"$w" -I"$s/mbn_fallback" "$d/mbn-fallback-test.c" -o "$w/t"
"$w/t" 2> "$w/log" || { cat "$w/log"; exit 1; }
# Every network in the service's table must be allowed its IMS connection.
plmn=$(sed -n 's/.*persist\.vendor\.radio\.open\.ims_plmn=\([0-9,]*\).*/\1/p' "$s/device.mk")
for n in $(sed -n 's/^    { "\([0-9]*\)", ".*\.mbn" },$/\1/p' "$s/mbn_fallback/mbn_fallback.c"); do
	case ,$plmn, in *,$n,*) echo "PASS $n is in ims_plmn" ;; *) echo "FAIL $n is not in ims_plmn ($plmn)"; exit 1 ;; esac
	found=1
done
[ "${found:-}" = 1 ] || { echo "FAIL no network found in the table"; exit 1; }
