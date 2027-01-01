#!/bin/bash
# Host test of the front camera driver's firmware file (#87): the driver's own
# code from patches 0158 and 0159, and the file that s5k2x5-fw.py makes.
#   s5k2x5-fw-test.sh       (needs gcc and python3, no phone)
# 1. With a made-up file: each byte arrives in its place, bad files are
#    refused before the sensor has power, a missing file is looked for again.
# 2. With the real file, if the vendor tree is there (VENDOR_LIB=): all writes
#    of a stream start are those of the driver that had the code in its table
#    (checked on the phone, last in p1262). Only its checksum is in here.
set -eu
d=$(cd "$(dirname "$0")" && pwd)
make=$d/../android/camera/s5k2x5-fw.py
VENDOR_LIB=${VENDOR_LIB:-$HOME/android/doha-24.0-mainline/vendor/motorola/amogus/proprietary/vendor/lib/libmmcamera_mot_s5k2x5sp.so}
SEQUENCE=28a6f57dc6ff03ed7ca825503b158a5a953632a08551fb8fb6cdde59de4e00ea
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
fails=0
ok() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got '$2', expected '$3'"; fails=$((fails + 1)); fi; }

# the new file PATH of a patch
added() { sed -n "\\|^+++ b/$2\$|,/^-- \$/p" "$d"/../patches/$1-*.patch | sed -n 's/^+//p' | sed 1d; }
added 0158 drivers/media/i2c/s5k2x5-regs.h > "$w/regs.h"
added 0159 drivers/media/i2c/s5k2x5.c > "$w/s5k2x5.c"
{
	sed '/^#include/d' "$w/regs.h"
	grep -E '^#define S5K2X5_(REG_(CTRL_MODE|MEM_DATA)|MODE_STREAMING|FW_)' "$w/s5k2x5.c"
	sed -n '/^struct s5k2x5_fw_header {/,/^};/p' "$w/s5k2x5.c"
	for f in s5k2x5_load_firmware s5k2x5_write_regs s5k2x5_enable_streams; do
		sed -n "/^static int $f(/,/^}/p" "$w/s5k2x5.c" > "$w/f"
		[ "$(tail -1 "$w/f")" = "}" ] || { echo "FAIL $f not found in patch 0159"; exit 1; }
		cat "$w/f"
	done
} > "$w/driver.inc"
gcc -std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter -fsanitize=address,undefined -fno-sanitize-recover=all \
	-I"$w" "$d/s5k2x5-fw-test.c" -o "$w/t"

# a made-up file: the values count up from 0
python3 -I - "$w" <<'PY'
import struct, sys, zlib
w = sys.argv[1]
code = b"".join(struct.pack(">H", i) for i in range(5376))
def put(name, magic=b"S5K2X5FW", size=10752, crc=zlib.crc32(code), code=code):
    open(f"{w}/{name}", "wb").write(magic + struct.pack(">II", size, crc) + code)
put("good"); put("magic", magic=b"S5K2X5FV"); put("size", size=10750); put("crc", crc=1)
put("byte", code=code[:5000] + b"\x01" + code[5001:])
put("short", code=code[:-2]); put("long", code=code + b"\0\0")
open(f"{w}/empty", "wb"); open(f"{w}/tiny", "wb").write(b"S5K2X5FW")
PY
rc=0; "$w/t" "$w/good" > "$w/log" || rc=$?
ok "a good file: the stream starts, the file is read once" $rc 0
# the made-up code, by the address it goes to
blocks=$(awk 'function hex(s,  i, r) { s = tolower(s); for (i = 1; i <= length(s); i++) r = r * 16 + index("0123456789abcdef", substr(s, i, 1)) - 1; return r + 0 }
	$1 == "sleep" || $1 == "controls" { next }
	$2 == "6028" { page = $3 } $2 == "602a" { ptr = $3; n = 0 }
	$2 == "6f12" { v = hex($3); if (v == next_v) { if (!n) printf "%s:%s ", page, ptr; n++; next_v++; if (next_v == 112 || next_v == 2880 || next_v == 3452 || next_v == 5376) printf "%d ", 2 * n } }' "$w/log")
ok "each block goes to its address" "$blocks" "2001:2ca8 224 2000:ea60 5536 2001:0000 1144 2005:4000 3848 "
ok "streaming is the last write" "$(tail -2 "$w/log" | tr '\n' ' ')" "controls 1 0100 0001 "
for f in magic size crc byte short long empty tiny; do
	rc=0; "$w/t" "$w/$f" > "$w/out" 2> "$w/err" || rc=$?
	ok "refused, nothing sent: $f" "$rc $(wc -c < "$w/out") $(grep -c 's5k2x5.bin is not valid' "$w/err") $(tail -1 "$w/err")" "1 0 2 refused: -22"
done
rc=0; "$w/t" "$w/none" > "$w/out" 2> "$w/err" || rc=$?
ok "no file: refused, nothing sent, looked for again" "$rc $(wc -c < "$w/out") $(grep -c "no s5k2x5.bin" "$w/err") $(tail -1 "$w/err")" "1 0 2 refused: -2"

if [ -f "$VENDOR_LIB" ]; then
	python3 -I "$make" "$VENDOR_LIB" "$w/real" > /dev/null
	"$w/t" "$w/real" > "$w/log"
	ok "the real file: the same writes as with the code in the table" "$(sha256sum < "$w/log" | cut -d' ' -f1)" "$SEQUENCE"
else
	echo "not checked: the real file (no $VENDOR_LIB)"
fi
echo "s5k2x5-fw-test: $fails failed"
[ $fails = 0 ]
